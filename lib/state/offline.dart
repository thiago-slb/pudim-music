import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart' show visibleForTesting;
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../api/jellyfin.dart';
import '../api/models.dart';
import '../api/response_cache.dart';
import 'disk_space.dart';
import 'download_quality.dart';
import 'session.dart';
import 'notify.dart';
import '../l10n/l10n.dart';
import '../diag/diag.dart';

/// Album, playlist or "Liked Songs" stored on the device (or the tracks downloaded one by one).
class OfflineCollection {
  final String id;
  final String name;
  final Item? head; // cover and name of the album/playlist
  final List<String> trackIds;
  const OfflineCollection(this.id, this.name, this.head, this.trackIds);

  Map<String, dynamic> toJson() => {
    'id': id,
    'name': name,
    'head': ?head?.toStore(),
    'ids': trackIds,
  };

  factory OfflineCollection.fromJson(Map<String, dynamic> j) =>
      OfflineCollection(
        j['id'] as String,
        j['name'] as String? ?? '',
        j['head'] == null
            ? null
            : Item.fromStore(j['head'] as Map<String, dynamic>),
        [for (final x in (j['ids'] as List? ?? const [])) '$x'],
      );
}

class OfflineState {
  /// Tracks already on the device (the file exists).
  final Map<String, Item> tracks;
  final Map<String, OfflineCollection> collections;

  /// Stored covers (image id).
  final Set<String> covers;

  /// Tracks in the download queue -> progress 0..1.
  final Map<String, double> pending;

  /// File name of each track on the device (its extension is the real format; missing = the old
  /// `<id>.audio`).
  final Map<String, String> files;

  const OfflineState({
    this.tracks = const {},
    this.collections = const {},
    this.covers = const {},
    this.pending = const {},
    this.files = const {},
  });

  bool has(String id) => tracks.containsKey(id);
  bool saved(String collectionId) => collections.containsKey(collectionId);

  /// Tracks of a collection that are already on the device, in its order.
  List<Item> tracksOf(String collectionId) => [
    for (final id in collections[collectionId]?.trackIds ?? const <String>[])
      ?tracks[id],
  ];

  /// File name of a downloaded track.
  String fileOf(String id) => files[id] ?? '$id.audio';

  /// Quality a downloaded track was saved with (0 = original).
  int qualityOf(String id) => DiskAudio.parse(fileOf(id))?.kbps ?? 0;

  OfflineState copyWith({
    Map<String, Item>? tracks,
    Map<String, OfflineCollection>? collections,
    Set<String>? covers,
    Map<String, double>? pending,
    Map<String, String>? files,
  }) => OfflineState(
    tracks: tracks ?? this.tracks,
    collections: collections ?? this.collections,
    covers: covers ?? this.covers,
    pending: pending ?? this.pending,
    files: files ?? this.files,
  );
}

/// Songs on the device to listen to without internet. The files live in the app folder
/// (`<app support>/offline`), with no storage permission needed.
class OfflineNotifier extends Notifier<OfflineState> {
  /// Collection of the tracks downloaded one by one through the menu.
  static const loose = '_avulsas';

  /// Tests point the folder somewhere temporary.
  @visibleForTesting
  static Directory? testDir;

  Directory? _dir;
  final _queue = <Item>[];

  /// Quality each queued track is downloaded with, and the ones that replace a copy already on
  /// the device ("Re-download in the new quality": the old file plays until the new one is in).
  final _queueQ = <String, int>{};
  final _redo = <String>{};

  /// Collections removed a moment ago whose files wait a few seconds for Undo.
  final _held = <String, OfflineCollection>{};
  final _heldQueue = <String, List<Item>>{};
  final _heldTimers = <String, Timer>{};

  bool _working = false;
  int _batchDone =
      0; // downloaded in this batch (for the "3 of 20" notification)
  /// Without timeouts a connection that stalls (network change, Doze, the LAN address while on
  /// mobile data) waited forever and held the whole queue.
  final _dio = Dio(
    BaseOptions(
      connectTimeout: const Duration(seconds: 15),
      receiveTimeout: const Duration(seconds: 60),
    ),
  );

  /// Dart downloader (desktop/iOS): the track being downloaded, to stop it when it is removed.
  String? _currentId;
  CancelToken? _currentCancel;

  /// Next try after a failure (only one at a time).
  Timer? _retry;

  /// Failures per track: one that keeps failing on the server goes to the end of the line and,
  /// after [_maxTries], is skipped so it does not hold the others.
  final _tries = <String, int>{};
  static const _maxTries = 5;

  late Future<void> _ready;

  /// Completes when the index was read at launch.
  Future<void> get ready => _ready;

  @override
  OfflineState build() {
    // Back to the app: resume right away instead of waiting for the next try.
    final life = AppLifecycleListener(
      onResume: () {
        if (_native) {
          unawaited(_sync());
          _watch();
        } else if (_queue.isNotEmpty) {
          _pump();
        }
      },
    );
    ref.onDispose(() {
      life.dispose();
      _retry?.cancel();
      _poll?.cancel();
      for (final t in _heldTimers.values) {
        t.cancel();
      }
    });
    _ready = _init();
    return const OfflineState();
  }

  /// Jellyfin client, waiting for the session when the app is still starting (downloads left from
  /// last time resume at launch, before the sign-in loads). Null = signed out.
  Future<Jellyfin?> _api() async {
    try {
      return (await ref.read(sessionProvider.future))?.api;
    } catch (e) {
      Diag.w('downloads', 'session not available', e);
      return null;
    }
  }

  void _retryIn(Duration d) {
    _retry?.cancel();
    _retry = Timer(d, _pump);
  }

  Future<Directory> _folder() async {
    if (_dir != null) return _dir!;
    final base = testDir?.path ?? (await getApplicationSupportDirectory()).path;
    _dir = Directory('$base${Platform.pathSeparator}offline');
    await _dir!.create(recursive: true);
    return _dir!;
  }

  /// The offline folder (null until it is opened at launch).
  Directory? get folder => _dir;

  String _path(String name) => '${_dir!.path}${Platform.pathSeparator}$name';
  String _cover(String id) => _path('$id.jpg');
  File get _index => File(_path('index.json'));

  /// Path of the track local file, if it is already on the device.
  String? audioPath(String id) =>
      _dir != null && state.has(id) ? _path(state.fileOf(id)) : null;

  /// Stored cover (to open without internet).
  File? coverFile(String? imageId) =>
      _dir != null && imageId != null && state.covers.contains(imageId)
      ? File(_cover(imageId))
      : null;

  /// Names of the files in the folder (one listing instead of a check per track).
  Future<List<String>> _names() async {
    final out = <String>[];
    try {
      await for (final f in _dir!.list()) {
        if (f is File) out.add(f.uri.pathSegments.last);
      }
    } catch (_) {}
    return out;
  }

  Future<void> _init() async {
    try {
      await _folder();
      if (!await _index.exists()) return;
      final j = jsonDecode(await _index.readAsString()) as Map<String, dynamic>;
      final names = await _names();
      final disk = groupAudio(names);
      final known = {
        for (final e in (j['files'] as Map? ?? const {}).entries)
          '${e.key}': '${e.value}',
      };
      final tracks = <String, Item>{};
      final files = <String, String>{};
      (j['tracks'] as Map? ?? const {}).forEach((k, v) {
        final id = '$k';
        final f = _pickFile(disk[id], known[id]);
        if (f != null) {
          tracks[id] = Item.fromStore(v as Map<String, dynamic>);
          files[id] = f.name;
        }
      });
      final cols = <String, OfflineCollection>{};
      (j['collections'] as Map? ?? const {}).forEach((k, v) {
        cols['$k'] = OfflineCollection.fromJson(v as Map<String, dynamic>);
      });
      final nameSet = names.toSet();
      final covers = {
        for (final c in (j['covers'] as List? ?? const []))
          if (nameSet.contains('$c.jpg')) '$c',
      };
      state = OfflineState(
        tracks: tracks,
        collections: cols,
        covers: covers,
        files: files,
      );
      final pq = j['pq'] as Map? ?? const {};
      final redo = {for (final x in (j['redo'] as List? ?? const [])) '$x'};
      // Some download was left unfinished last time: resume.
      final wanted = usedTracks(cols.values);
      final missing = <String>{
        for (final id in wanted)
          if (!tracks.containsKey(id) || redo.contains(id)) id,
      };
      final pending = <String, double>{};
      final finished = <String, Item>{};
      final finishedFiles = <String, String>{};
      if (missing.isNotEmpty) {
        // Pending ones are kept in the index with the track data.
        final pend = (j['pending'] as Map? ?? const {});
        for (final id in missing) {
          final raw = pend[id];
          if (raw is! Map<String, dynamic>) continue;
          final t = Item.fromStore(raw);
          final q = (pq[id] as num?)?.toInt() ?? downloadQuality;
          final isRedo = redo.contains(id) && tracks.containsKey(id);
          // Downloaded in the background while the app was closed.
          final f = satisfying(disk[id], q, redo: isRedo);
          if (f != null && (!isRedo || f.name != files[id])) {
            finished[id] = t;
            finishedFiles[id] = f.name;
          } else {
            _queue.add(t);
            _queueQ[id] = q;
            if (isRedo) _redo.add(id);
            pending[id] = 0;
          }
        }
      }
      state = state.copyWith(
        pending: pending,
        tracks: {...state.tracks, ...finished},
        files: {...state.files, ...finishedFiles},
      );
      // Files nothing points to any more (removed while a download was finishing, a crash
      // between two writes, half-downloaded `.part` files).
      await _deleteOrphans(names, disk, wanted, pending.keys.toSet());
      if (finished.isNotEmpty) await _saveIndex();
      if (_queue.isNotEmpty) {
        if (_native) {
          await _sync();
          // The downloader keeps its own schedule (WorkManager); this only makes sure it exists,
          // without undoing a pause from the notification.
          if (_queue.isNotEmpty) unawaited(_startNative(resume: false));
        } else {
          _pump();
        }
      }
    } catch (e) {
      // Corrupted index: start empty (the files stay and get overwritten).
      Diag.w('downloads', 'index unreadable, starting empty', e);
    }
  }

  /// The copy to use when a track has more than one file (the one the index names, else any).
  static DiskAudio? _pickFile(List<DiskAudio>? files, String? known) {
    if (files == null || files.isEmpty) return null;
    for (final f in files) {
      if (f.name == known) return f;
    }
    return files.first;
  }

  Future<void> _deleteOrphans(
    List<String> names,
    Map<String, List<DiskAudio>> disk,
    Set<String> wanted,
    Set<String> pending,
  ) async {
    final inUse = state.files.values.toSet();
    final doomed = <String>[
      for (final e in disk.entries)
        for (final f in e.value)
          // Not in any collection, or a leftover second copy of a track that is not mid-download.
          if (!wanted.contains(e.key) ||
              (state.files.containsKey(e.key) &&
                  !inUse.contains(f.name) &&
                  !pending.contains(e.key)))
            f.name,
      // Half-downloaded files: the Android downloader may still be writing a pending one.
      for (final n in names)
        if (n.endsWith('.part') &&
            !(_native && pending.contains(n.split('.').first)))
          n,
    ];
    for (final n in doomed) {
      try {
        await File(_path(n)).delete();
      } catch (_) {}
    }
  }

  Future<void> _saveIndex() async {
    await _folder();
    final pend = {for (final t in _queue) t.id: t.toStore()};
    if (_native) {
      await _atomicWrite(
        File(_path('queue.json')),
        jsonEncode(
          nativeQueue(
            _queue,
            quality: _queueQ,
            redo: _redo,
            deviceId: ref.read(prefsProvider).getString('deviceId') ?? '',
          ),
        ),
      );
    }
    await _atomicWrite(
      _index,
      jsonEncode({
        'tracks': {
          for (final e in state.tracks.entries) e.key: e.value.toStore(),
        },
        'collections': {
          for (final e in state.collections.entries) e.key: e.value.toJson(),
        },
        'covers': state.covers.toList(),
        'files': state.files,
        'pending': pend,
        'pq': {for (final t in _queue) t.id: _queueQ[t.id] ?? 0},
        'redo': [
          for (final t in _queue)
            if (_redo.contains(t.id)) t.id,
        ],
      }),
    );
  }

  /// Write then rename: the background downloader never reads half a file.
  static Future<void> _atomicWrite(File f, String text) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(f.path);
  }

  // ---------- download quality ----------

  /// Quality of new downloads (0 = original file).
  int get downloadQuality {
    final v = ref.read(prefsProvider).getInt(dlQualityPref) ?? 0;
    return downloadQualities.contains(v) ? v : 0;
  }

  /// Changes the quality of new downloads; tracks still waiting in the queue follow it too
  /// (what is already on the device stays as it is).
  Future<void> setDownloadQuality(int kbps) async {
    await ref.read(prefsProvider).setInt(dlQualityPref, kbps);
    var changed = false;
    for (final t in _queue) {
      if (_redo.contains(t.id) || _queueQ[t.id] == kbps) continue;
      _queueQ[t.id] = kbps;
      changed = true;
    }
    if (changed) await _saveIndex();
  }

  /// Downloaded tracks saved with a different quality than the current one.
  List<Item> otherQuality() {
    final q = downloadQuality;
    return [
      for (final e in state.tracks.entries)
        if (state.qualityOf(e.key) != q && !state.pending.containsKey(e.key))
          e.value,
    ];
  }

  /// Downloads those tracks again in the current quality; each old file keeps playing until its
  /// replacement is complete. Returns how many were queued.
  Future<int> redownloadOtherQuality() async {
    final list = otherQuality();
    if (list.isEmpty) return 0;
    _enqueue(list, redo: true);
    await _saveIndex();
    return list.length;
  }

  // ---------- collections ----------

  /// Stores an album/playlist/liked songs on the device (and downloads what is missing).
  Future<void> saveCollection(
    String id,
    String name,
    Item? head,
    List<Item> tracks,
  ) async {
    final ok = tracks.where((t) => !t.isCatalog).toList();
    final before = state.collections[id]?.trackIds ?? const <String>[];
    _forgetHeld(id);
    state = state.copyWith(
      collections: {
        ...state.collections,
        id: OfflineCollection(id, name, head, [for (final t in ok) t.id]),
      },
    );
    if (head != null) {
      unawaited(
        _api().then((api) {
          if (api != null) _fetchCover(api, head.imageItemId);
        }),
      );
    }
    _enqueue(ok);
    // Tracks taken out of the playlist since the last save go away (unless another needs them).
    final now = {for (final t in ok) t.id};
    if (before.any((x) => !now.contains(x))) {
      await _prune();
    } else {
      await _saveIndex();
    }
  }

  /// Downloads individual tracks (menu ⋯ "Download to device").
  Future<void> saveTracks(List<Item> tracks) async {
    final ok = tracks.where((t) => !t.isCatalog).toList();
    _forgetHeld(loose);
    final cur = state.collections[loose];
    final ids = [...?cur?.trackIds];
    for (final t in ok) {
      if (!ids.contains(t.id)) ids.add(t.id);
    }
    state = state.copyWith(
      collections: {
        ...state.collections,
        loose: OfflineCollection(loose, appL10n.stateOfflineLoose, null, ids),
      },
    );
    _enqueue(ok);
    await _saveIndex();
  }

  /// Takes a collection off the device. Its tracks stay while another downloaded collection has
  /// them. With [undoFor] the files wait that long so [undoRemove] can bring it back at once.
  Future<void> removeCollection(String id, {Duration? undoFor}) async {
    final c = state.collections[id];
    if (c == null) return;
    if (undoFor != null) {
      final ids = c.trackIds.toSet();
      _held[id] = c;
      _heldQueue[id] = [
        for (final t in _queue)
          if (ids.contains(t.id)) t,
      ];
      _heldTimers.remove(id)?.cancel();
      _heldTimers[id] = Timer(undoFor, () {
        _forgetHeld(id);
        unawaited(_prune());
      });
    }
    final cols = {...state.collections}..remove(id);
    state = state.copyWith(collections: cols);
    await _prune();
  }

  /// Brings back a collection removed with `undoFor` (its files were kept) and resumes what was
  /// still downloading.
  Future<void> undoRemove(String id) async {
    final c = _held[id];
    if (c == null) return;
    final queued = _heldQueue[id] ?? const <Item>[];
    _forgetHeld(id);
    state = state.copyWith(collections: {...state.collections, id: c});
    _enqueue(queued);
    await _saveIndex();
  }

  void _forgetHeld(String id) {
    _held.remove(id);
    _heldQueue.remove(id);
    _heldTimers.remove(id)?.cancel();
  }

  /// Removes a track from the device (from all collections).
  Future<void> removeTrack(String id) async {
    final cols = {
      for (final e in state.collections.entries)
        e.key: OfflineCollection(
          e.value.id,
          e.value.name,
          e.value.head,
          e.value.trackIds.where((x) => x != id).toList(),
        ),
    };
    state = state.copyWith(collections: cols);
    await _prune();
  }

  /// Deletes the files no collection uses anymore and stops their downloads.
  Future<void> _prune() async {
    await _folder();
    final used = usedTracks(state.collections.values);
    // Files of a collection waiting for Undo stay; its downloads stop all the same.
    final keep = {...used, ...usedTracks(_held.values)};
    for (final n in filesToDelete(await _names(), keep)) {
      try {
        await File(_path(n)).delete();
      } catch (err) {
        Diag.w('downloads', 'could not delete a removed file', err);
      }
    }
    final tracks = <String, Item>{};
    final files = <String, String>{};
    for (final e in state.tracks.entries) {
      if (!keep.contains(e.key)) continue;
      tracks[e.key] = e.value;
      final f = state.files[e.key];
      if (f != null) files[e.key] = f;
    }
    _queue.removeWhere((t) => !used.contains(t.id));
    _queueQ.removeWhere((id, _) => !used.contains(id));
    _redo.removeWhere((id) => !used.contains(id));
    if (_currentId != null && !used.contains(_currentId)) {
      _currentCancel?.cancel();
    }
    if (_queue.isEmpty) Notify.cancel(Notify.offlineId);
    final pending = {
      for (final e in state.pending.entries)
        if (used.contains(e.key)) e.key: e.value,
    };
    state = state.copyWith(tracks: tracks, files: files, pending: pending);
    // queue.json drops the removed tracks: the Android downloader stops the one in progress.
    await _saveIndex();
  }

  void _enqueue(List<Item> tracks, {bool redo = false}) {
    final pending = {...state.pending};
    final q = downloadQuality;
    for (final t in tracks) {
      if (pending.containsKey(t.id)) continue;
      if (state.has(t.id) && !redo) continue;
      pending[t.id] = 0;
      _queue.add(t);
      _queueQ[t.id] = q;
      if (redo && state.has(t.id)) _redo.add(t.id);
    }
    state = state.copyWith(pending: pending);
    _pump();
  }

  Future<void> _pump() async {
    if (_native) return _startNative();
    if (_working || _queue.isEmpty) return;
    _working = true;
    _retry?.cancel();
    try {
      await _folder();
      final api = await _api();
      if (api == null) {
        // Signed out or the session did not load: try again later, keeping the queue.
        _retryIn(const Duration(minutes: 1));
        return;
      }
      while (_queue.isNotEmpty) {
        final free = await freeBytes(_dir!.path);
        if (free != null && free < minFreeBytes) {
          await Notify.cancel(Notify.offlineId);
          await Notify.show(
            Notify.offlineId + 100,
            appL10n.dlErrorTitle,
            appL10n.dlLowStorage,
          );
          _retryIn(const Duration(minutes: 5));
          return;
        }
        final t = _queue.first;
        _notifyProgress();
        final (r, name) = await _download(api, t);
        if (!_queue.contains(t)) {
          // Removed while it was downloading: no orphan file is left behind.
          if (name != null && !state.has(t.id)) {
            try {
              await File(_path(name)).delete();
            } catch (_) {}
          }
          continue;
        }
        _queue.remove(t);
        if (r == DownloadResult.ok && name != null) {
          _batchDone++;
          _tries.remove(t.id);
          _queueQ.remove(t.id);
          _redo.remove(t.id);
          state = state.copyWith(
            pending: {...state.pending}..remove(t.id),
            tracks: {...state.tracks, t.id: t},
            files: {...state.files, t.id: name},
          );
          await _saveIndex();
          continue;
        }
        final n = (_tries[t.id] ?? 0) + 1;
        _tries[t.id] = n;
        if (r == DownloadResult.gone || n >= _maxTries) {
          // Not on the server any more, or keeps failing: skip it so the rest goes on.
          _tries.remove(t.id);
          _queueQ.remove(t.id);
          _redo.remove(t.id);
          state = state.copyWith(pending: {...state.pending}..remove(t.id));
          await _saveIndex();
          continue;
        }
        // Back of the line (keeps its place in the index), then decide whether to wait.
        _queue.add(t);
        state = state.copyWith(pending: {...state.pending, t.id: 0});
        await _saveIndex();
        if (r == DownloadResult.serverError && _queue.length > 1) continue;
        // No network or no access: look for the other address (home Wi-Fi vs. outside) and wait.
        final probe = ResponseCache.instance?.probe;
        if (probe != null) {
          try {
            await probe();
          } catch (e) {
            Diag.w('downloads', 'server probe failed', e);
          }
        }
        _retryIn(Duration(seconds: r == DownloadResult.denied ? 120 : 30));
        return;
      }
      if (_batchDone > 0) {
        await Notify.cancel(Notify.offlineId);
        await Notify.show(
          Notify.offlineId + 100,
          appL10n.stateOfflineDoneTitle,
          appL10n.stateOfflineDoneBody(_batchDone),
        );
      }
      _batchDone = 0;
    } catch (e, st) {
      Diag.e('downloads', 'download queue failed, retrying in 30 s', e, st);
      _retryIn(const Duration(seconds: 30));
    } finally {
      _working = false;
    }
  }

  // ---------- Android: background downloader (Downloads.kt) ----------

  /// On Android the files are downloaded by WorkManager (keeps going with the app closed, the
  /// screen off and after a reboot); this side keeps the index and picks the files up.
  static bool get _native => Platform.isAndroid;
  static const _ch = MethodChannel('pudim/downloads');
  Timer? _poll;

  /// Download only on Wi-Fi (on by default, like the big apps).
  bool get wifiOnly => ref.read(prefsProvider).getBool('dlWifiOnly') ?? true;

  Future<void> setWifiOnly(bool v) async {
    await ref.read(prefsProvider).setBool('dlWifiOnly', v);
    if (_native && _queue.isNotEmpty) await _startNative(replace: true);
  }

  Future<void> _startNative({bool replace = false, bool resume = true}) async {
    try {
      await _folder();
      await _saveIndex(); // writes queue.json
      final p = ref.read(prefsProvider);
      final l = appL10n;
      await Notify.askPermission();
      await _ch.invokeMethod('start', {
        'dir': _dir!.path,
        'lan': p.getString('lanUrl') ?? '',
        'wan': p.getString('wanUrl') ?? '',
        'account': p.getString('account') ?? '',
        'deviceId': p.getString('deviceId') ?? '',
        'wifiOnly': wifiOnly,
        'replace': replace,
        'resume': resume,
        'strings': {
          'channel': l.stateOfflineProgressTitle,
          'progressTitle': l.stateOfflineProgressTitle,
          // Placeholders the downloader fills in (keeps each language's word order).
          'progressBody': l.stateOfflineProgressBody(111111, 222222, '§n'),
          'doneTitle': l.stateOfflineDoneTitle,
          'doneOne': l.stateOfflineDoneBody(1),
          'doneMany': l.stateOfflineDoneBody(333333),
          'errorTitle': l.dlErrorTitle,
          'signIn': l.dlSignIn,
          'lowStorage': l.dlLowStorage,
          'waitingWifi': l.dlWaitingWifi,
          'paused': l.dlPaused,
          'pause': l.dlPause,
          'resume': l.dlResume,
          'cancel': l.dlCancel,
          'retry': l.dlRetry,
        },
      });
    } catch (e) {
      Diag.w('downloads', 'native downloader did not start', e);
    }
    _watch();
  }

  /// While the app is open, follows the downloader every second.
  void _watch() {
    if (_queue.isEmpty || (_poll?.isActive ?? false)) return;
    _poll = Timer.periodic(const Duration(seconds: 1), (_) async {
      await _sync();
      if (_queue.isEmpty) _poll?.cancel();
    });
  }

  /// Picks up what the downloader finished, skipped or was told to cancel.
  Future<void> _sync() async {
    if (_dir == null) return;
    Set<String> skipped = const {};
    Map<String, dynamic>? progress;
    try {
      final f = File(_path('dl_skipped.json'));
      if (f.existsSync()) {
        skipped = {
          for (final x in jsonDecode(f.readAsStringSync()) as List) '$x',
        };
      }
    } catch (_) {}
    try {
      final f = File(_path('dl_progress.json'));
      if (f.existsSync()) {
        progress = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      }
    } catch (_) {}
    final cancelFile = File(_path('dl_cancelled'));
    final cancelled = cancelFile.existsSync();
    final disk = groupAudio(await _names());
    final found = <String, String>{};
    final r = reconcile(
      queue: _queue,
      exists: (id) {
        final f = doneFile(
          disk[id],
          _queueQ[id] ?? 0,
          redo: _redo.contains(id),
          current: state.files[id],
        );
        if (f == null) return false;
        found[id] = f.name;
        return true;
      },
      skipped: skipped,
      cancelled: cancelled,
    );
    if (cancelled) {
      try {
        cancelFile.deleteSync();
      } catch (_) {}
    }
    final covers = {
      for (final t in r.done)
        if (t.imageItemId != null &&
            !state.covers.contains(t.imageItemId) &&
            File(_cover(t.imageItemId!)).existsSync())
          t.imageItemId!,
    };
    final changed = r.done.isNotEmpty || r.dropped.isNotEmpty;
    if (changed) {
      final gone = {
        for (final t in [...r.done, ...r.dropped]) t.id,
      };
      _queue.removeWhere((t) => gone.contains(t.id));
      _queueQ.removeWhere((id, _) => gone.contains(id));
      _redo.removeWhere(gone.contains);
    }
    final pending = {for (final t in _queue) t.id: state.pending[t.id] ?? 0.0};
    final cur = progress?['current'];
    final frac = progress?['fraction'];
    if (cur is String && frac is num && pending.containsKey(cur)) {
      pending[cur] = frac.toDouble();
    }
    state = state.copyWith(
      pending: pending,
      tracks: {...state.tracks, for (final t in r.done) t.id: t},
      files: {
        ...state.files,
        for (final t in r.done) t.id: found[t.id] ?? state.fileOf(t.id),
      },
      covers: {...state.covers, ...covers},
    );
    if (changed) await _saveIndex();
  }

  void _notifyProgress() {
    final total = _batchDone + _queue.length;
    final t = _queue.first;
    Notify.progress(
      Notify.offlineId,
      appL10n.stateOfflineProgressTitle,
      appL10n.stateOfflineProgressBody(_batchDone + 1, total, t.name),
      done: _batchDone,
      total: total,
    );
  }

  /// Downloads one track (Dart downloader); on success returns the file name it got.
  Future<(DownloadResult, String?)> _download(Jellyfin api, Item t) async {
    final tmp = _path('${t.id}.part');
    final q = _queueQ[t.id] ?? 0;
    final cancel = CancelToken();
    _currentId = t.id;
    _currentCancel = cancel;
    try {
      final path = downloadPath(
        t.id,
        q,
        deviceId: api.deviceId,
        userId: api.userId,
      );
      final r = await _dio.download(
        '${api.baseUrl}$path&api_key=${api.token}',
        tmp,
        cancelToken: cancel,
        onReceiveProgress: (got, total) {
          final size = expectedBytes(total, q, t.duration);
          if (size > 0 && state.pending.containsKey(t.id)) {
            state = state.copyWith(
              pending: {
                ...state.pending,
                t.id: (got / size).clamp(0.0, 0.99).toDouble(),
              },
            );
          }
        },
      );
      final got = await File(tmp).length();
      if (looksTruncated(
        got,
        r.headers.value(Headers.contentLengthHeader),
        q,
        t.duration,
      )) {
        throw const FileSystemException('incomplete download');
      }
      final ext = extForMime(r.headers.value(Headers.contentTypeHeader));
      final name = audioFileName(t.id, q, ext);
      await File(tmp).rename(_path(name));
      // Old copies of the track (another quality or format) give way to the new one, once it is
      // in place (the player never finds the track missing).
      for (final n in await _names()) {
        final a = DiskAudio.parse(n);
        if (a != null && a.id == t.id && n != name) {
          try {
            await File(_path(n)).delete();
          } catch (_) {}
        }
      }
      await _fetchCover(api, t.imageItemId);
      return (DownloadResult.ok, name);
    } catch (e) {
      Diag.w('downloads', 'track download failed', e);
      try {
        await File(tmp).delete();
      } catch (_) {}
      return (resultOf(e), null);
    } finally {
      _currentId = null;
      _currentCancel = null;
    }
  }

  /// What a failed download means for the queue.
  static DownloadResult resultOf(Object e) {
    if (e is DioException) {
      final code = e.response?.statusCode;
      if (code == 404 || code == 400 || code == 410) return DownloadResult.gone;
      if (code == 401 || code == 403) return DownloadResult.denied;
      if (code != null && code >= 500) return DownloadResult.serverError;
    }
    if (e is FileSystemException) return DownloadResult.serverError;
    return DownloadResult.network;
  }

  Future<void> _fetchCover(Jellyfin api, String? imageId) async {
    if (imageId == null || state.covers.contains(imageId)) return;
    final url = api.imageUrl(imageId, size: 600);
    if (url == null) return;
    try {
      await _folder();
      await _dio.download(url, _cover(imageId));
      state = state.copyWith(covers: {...state.covers, imageId});
    } catch (e) {
      Diag.w('downloads', 'cover download failed', e);
    }
  }

  // ---------- storage ----------

  /// Space used on the device, in bytes.
  Future<int> usedBytes() async {
    final sizes = await fileSizes();
    return sizes.values.fold<int>(0, (a, b) => a + b);
  }

  /// Size of every file in the folder, read on another isolate (thousands of stats would make
  /// the screen stutter).
  Future<Map<String, int>> fileSizes() async {
    final d = await _folder();
    final path = d.path;
    return Isolate.run(() => dirSizes(path));
  }

  /// Deletes everything that was downloaded (and stops what is downloading).
  Future<void> clearAll() async {
    _queue.clear();
    _queueQ.clear();
    _redo.clear();
    for (final id in [..._held.keys]) {
      _forgetHeld(id);
    }
    _currentCancel?.cancel();
    _retry?.cancel();
    _poll?.cancel();
    if (_native) {
      try {
        await _ch.invokeMethod('cancel');
      } catch (e) {
        Diag.w('downloads', 'native cancel failed', e);
      }
    }
    await Notify.cancel(Notify.offlineId);
    final d = await _folder();
    await for (final f in d.list()) {
      try {
        await f.delete(recursive: true);
      } catch (e) {
        Diag.w('downloads', 'could not delete a downloaded file', e);
      }
    }
    state = const OfflineState();
    await _saveIndex();
  }
}

final offlineProvider = NotifierProvider<OfflineNotifier, OfflineState>(
  OfflineNotifier.new,
);

/// Outcome of one download: what the queue does next.
enum DownloadResult { ok, network, denied, serverError, gone }

/// What the background downloader needs per track (queue.json): what to show in the notification
/// (`n`, `ar`), the cover (`img`), the quality (`q`, 0 = original), the server path to fetch
/// (`p`), the duration in seconds (`d`, to estimate progress of converted files, which have no
/// length) and `re` when it replaces a copy that is already on the device.
List<Map<String, Object?>> nativeQueue(
  List<Item> queue, {
  Map<String, int> quality = const {},
  Set<String> redo = const {},
  String deviceId = '',
}) => [
  for (final t in queue)
    {
      'id': t.id,
      'n': t.name,
      'ar': t.artistLine,
      'img': t.imageItemId,
      'q': quality[t.id] ?? 0,
      'p': downloadPath(t.id, quality[t.id] ?? 0, deviceId: deviceId),
      'd': t.duration.inSeconds,
      if (redo.contains(t.id)) 're': true,
    },
];

/// Splits the queue into tracks the downloader finished (the file is there) and tracks to drop
/// (skipped by the downloader, or everything when the notification's Cancel was tapped).
({List<Item> done, List<Item> dropped}) reconcile({
  required List<Item> queue,
  required bool Function(String id) exists,
  Set<String> skipped = const {},
  bool cancelled = false,
}) {
  final done = <Item>[], dropped = <Item>[];
  for (final t in queue) {
    if (exists(t.id)) {
      done.add(t);
    } else if (cancelled || skipped.contains(t.id)) {
      dropped.add(t);
    }
  }
  return (done: done, dropped: dropped);
}

/// The finished file of a queued track: for a re-download, a new file in the requested quality
/// (not the copy it replaces, [current]); otherwise any copy of it.
DiskAudio? doneFile(
  List<DiskAudio>? files,
  int kbps, {
  bool redo = false,
  String? current,
}) {
  final f = satisfying(files, kbps, redo: redo);
  if (f == null || (redo && f.name == current)) return null;
  return f;
}

/// Tracks some collection still needs (a track in an album and in Liked Songs counts once and
/// stays until neither has it).
Set<String> usedTracks(Iterable<OfflineCollection> cols) => {
  for (final c in cols) ...c.trackIds,
};

/// Track files in [names] that no collection in [keep] needs, plus their half-downloaded
/// `.part` files. Covers, the index and the downloader's files are never touched.
List<String> filesToDelete(Iterable<String> names, Set<String> keep) => [
  for (final n in names)
    if (DiskAudio.parse(n) case final a? when !keep.contains(a.id))
      n
    else if (n.endsWith('.part') && !keep.contains(n.split('.').first))
      n,
];

/// Size to measure progress against: the server's length, or for converted files (sent without
/// one) the duration at the requested bitrate. 0 = unknown.
int expectedBytes(int contentLength, int kbps, Duration duration) {
  if (contentLength > 0) return contentLength;
  if (kbps > 0 && duration > Duration.zero) {
    return duration.inSeconds * kbps * 125;
  }
  return 0;
}

/// A download that ended early without an error: shorter than the length the server announced,
/// or (converted files have none) under a third of what the duration and bitrate predict.
bool looksTruncated(
  int got,
  String? contentLength,
  int kbps,
  Duration duration,
) {
  final len = int.tryParse(contentLength ?? '') ?? -1;
  if (len > 0) return got < len;
  final est = expectedBytes(0, kbps, duration);
  return est > 0 && got < est ~/ 3;
}

/// Sizes of the files in [path] (runs on a background isolate).
Map<String, int> dirSizes(String path) {
  final out = <String, int>{};
  try {
    for (final f in Directory(path).listSync(followLinks: false)) {
      if (f is File) {
        try {
          out[f.uri.pathSegments.last] = f.lengthSync();
        } catch (_) {}
      }
    }
  } catch (_) {}
  return out;
}
