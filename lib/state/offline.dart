import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/services.dart' show MethodChannel;
import 'package:flutter/widgets.dart' show AppLifecycleListener;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../api/jellyfin.dart';
import '../api/models.dart';
import '../api/response_cache.dart';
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

  const OfflineState({
    this.tracks = const {},
    this.collections = const {},
    this.covers = const {},
    this.pending = const {},
  });

  bool has(String id) => tracks.containsKey(id);
  bool saved(String collectionId) => collections.containsKey(collectionId);

  /// Tracks of a collection that are already on the device, in its order.
  List<Item> tracksOf(String collectionId) => [
    for (final id in collections[collectionId]?.trackIds ?? const <String>[])
      ?tracks[id],
  ];

  OfflineState copyWith({
    Map<String, Item>? tracks,
    Map<String, OfflineCollection>? collections,
    Set<String>? covers,
    Map<String, double>? pending,
  }) => OfflineState(
    tracks: tracks ?? this.tracks,
    collections: collections ?? this.collections,
    covers: covers ?? this.covers,
    pending: pending ?? this.pending,
  );
}

/// Songs on the device to listen to without internet. The files live in the app folder
/// (`<app support>/offline`), with no storage permission needed.
class OfflineNotifier extends Notifier<OfflineState> {
  /// Collection of the tracks downloaded one by one through the menu.
  static const loose = '_avulsas';

  Directory? _dir;
  final _queue = <Item>[];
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

  /// Next try after a failure (only one at a time).
  Timer? _retry;

  /// Failures per track: one that keeps failing on the server goes to the end of the line and,
  /// after [_maxTries], is skipped so it does not hold the others.
  final _tries = <String, int>{};
  static const _maxTries = 5;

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
    });
    _init();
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
    final base = await getApplicationSupportDirectory();
    _dir = Directory('${base.path}${Platform.pathSeparator}offline');
    await _dir!.create(recursive: true);
    return _dir!;
  }

  String _audio(String id) => '${_dir!.path}${Platform.pathSeparator}$id.audio';
  String _cover(String id) => '${_dir!.path}${Platform.pathSeparator}$id.jpg';
  File get _index => File('${_dir!.path}${Platform.pathSeparator}index.json');

  /// Path of the track local file, if it is already on the device.
  String? audioPath(String id) =>
      _dir != null && state.has(id) ? _audio(id) : null;

  /// Stored cover (to open without internet).
  File? coverFile(String? imageId) =>
      _dir != null && imageId != null && state.covers.contains(imageId)
      ? File(_cover(imageId))
      : null;

  Future<void> _init() async {
    try {
      await _folder();
      if (!await _index.exists()) return;
      final j = jsonDecode(await _index.readAsString()) as Map<String, dynamic>;
      final tracks = <String, Item>{};
      (j['tracks'] as Map? ?? const {}).forEach((k, v) {
        if (File(_audio('$k')).existsSync()) {
          tracks['$k'] = Item.fromStore(v as Map<String, dynamic>);
        }
      });
      final cols = <String, OfflineCollection>{};
      (j['collections'] as Map? ?? const {}).forEach((k, v) {
        cols['$k'] = OfflineCollection.fromJson(v as Map<String, dynamic>);
      });
      final covers = {
        for (final c in (j['covers'] as List? ?? const []))
          if (File(_cover('$c')).existsSync()) '$c',
      };
      state = OfflineState(tracks: tracks, collections: cols, covers: covers);
      // Some download was left unfinished last time: resume.
      final missing = <String>{
        for (final c in cols.values)
          for (final id in c.trackIds)
            if (!tracks.containsKey(id)) id,
      };
      if (missing.isNotEmpty) {
        // Pending ones are kept in the index with the track data.
        final pend = (j['pending'] as Map? ?? const {});
        final pending = <String, double>{};
        final finished = <String, Item>{};
        for (final id in missing) {
          final raw = pend[id];
          if (raw is Map<String, dynamic>) {
            final t = Item.fromStore(raw);
            // Downloaded in the background while the app was closed.
            if (File(_audio(id)).existsSync()) {
              finished[id] = t;
            } else {
              _queue.add(t);
              pending[id] = 0;
            }
          }
        }
        state = state.copyWith(
          pending: pending,
          tracks: {...state.tracks, ...finished},
        );
        if (finished.isNotEmpty) await _saveIndex();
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

  Future<void> _saveIndex() async {
    await _folder();
    final pend = {for (final t in _queue) t.id: t.toStore()};
    if (_native) {
      await _atomicWrite(
        File('${_dir!.path}${Platform.pathSeparator}queue.json'),
        jsonEncode(nativeQueue(_queue)),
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
        'pending': pend,
      }),
    );
  }

  /// Write then rename: the background downloader never reads half a file.
  static Future<void> _atomicWrite(File f, String text) async {
    final tmp = File('${f.path}.tmp');
    await tmp.writeAsString(text, flush: true);
    await tmp.rename(f.path);
  }

  /// Stores an album/playlist/liked songs on the device (and downloads what is missing).
  Future<void> saveCollection(
    String id,
    String name,
    Item? head,
    List<Item> tracks,
  ) async {
    final ok = tracks.where((t) => !t.isCatalog).toList();
    state = state.copyWith(
      collections: {
        ...state.collections,
        id: OfflineCollection(id, name, head, [for (final t in ok) t.id]),
      },
    );
    if (head != null) {
      unawaited(_fetchCover(ref.read(apiProvider), head.imageItemId));
    }
    _enqueue(ok);
    await _saveIndex();
  }

  /// Downloads individual tracks (menu ⋯ "Download to device").
  Future<void> saveTracks(List<Item> tracks) async {
    final ok = tracks.where((t) => !t.isCatalog).toList();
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

  Future<void> removeCollection(String id) async {
    final cols = {...state.collections}..remove(id);
    state = state.copyWith(collections: cols);
    await _prune();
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

  /// Deletes the files no collection uses anymore.
  Future<void> _prune() async {
    final used = {for (final c in state.collections.values) ...c.trackIds};
    final keep = <String, Item>{};
    for (final e in state.tracks.entries) {
      if (used.contains(e.key)) {
        keep[e.key] = e.value;
      } else {
        try {
          await File(_audio(e.key)).delete();
        } catch (err) {
          Diag.w('downloads', 'could not delete a removed track', err);
        }
      }
    }
    _queue.removeWhere((t) => !used.contains(t.id));
    if (_queue.isEmpty) Notify.cancel(Notify.offlineId);
    final pending = {
      for (final e in state.pending.entries)
        if (used.contains(e.key)) e.key: e.value,
    };
    state = state.copyWith(tracks: keep, pending: pending);
    await _saveIndex();
  }

  void _enqueue(List<Item> tracks) {
    final pending = {...state.pending};
    for (final t in tracks) {
      if (state.has(t.id) || pending.containsKey(t.id)) continue;
      pending[t.id] = 0;
      _queue.add(t);
    }
    state = state.copyWith(pending: pending);
    _pump();
  }

  Future<void> _pump() async {
    if (_native) return _startNative();
    if (_working) return;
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
        final t = _queue.first;
        _notifyProgress();
        final r = await _download(api, t);
        _queue.remove(t);
        if (r == DownloadResult.ok) {
          _batchDone++;
          _tries.remove(t.id);
          state = state.copyWith(
            pending: {...state.pending}..remove(t.id),
            tracks: {...state.tracks, t.id: t},
          );
          await _saveIndex();
          continue;
        }
        final n = (_tries[t.id] ?? 0) + 1;
        _tries[t.id] = n;
        if (r == DownloadResult.gone || n >= _maxTries) {
          // Not on the server any more, or keeps failing: skip it so the rest goes on.
          _tries.remove(t.id);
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
    final sep = Platform.pathSeparator;
    Set<String> skipped = const {};
    Map<String, dynamic>? progress;
    try {
      final f = File('${_dir!.path}${sep}dl_skipped.json');
      if (f.existsSync()) {
        skipped = {
          for (final x in jsonDecode(f.readAsStringSync()) as List) '$x',
        };
      }
    } catch (_) {}
    try {
      final f = File('${_dir!.path}${sep}dl_progress.json');
      if (f.existsSync()) {
        progress = jsonDecode(f.readAsStringSync()) as Map<String, dynamic>;
      }
    } catch (_) {}
    final cancelFile = File('${_dir!.path}${sep}dl_cancelled');
    final cancelled = cancelFile.existsSync();
    final r = reconcile(
      queue: _queue,
      exists: (id) => File(_audio(id)).existsSync(),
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

  Future<DownloadResult> _download(Jellyfin api, Item t) async {
    final tmp = '${_audio(t.id)}.part';
    try {
      await _dio.download(
        api.streamUrl(t.id),
        tmp,
        onReceiveProgress: (got, total) {
          if (total > 0 && state.pending.containsKey(t.id)) {
            state = state.copyWith(
              pending: {...state.pending, t.id: got / total},
            );
          }
        },
      );
      await File(tmp).rename(_audio(t.id));
      await _fetchCover(api, t.imageItemId);
      return DownloadResult.ok;
    } catch (e) {
      Diag.w('downloads', 'track download failed', e);
      try {
        await File(tmp).delete();
      } catch (_) {}
      return resultOf(e);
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

  /// Space used on the device, in bytes.
  Future<int> usedBytes() async {
    final d = await _folder();
    var total = 0;
    await for (final f in d.list()) {
      if (f is File) total += await f.length();
    }
    return total;
  }

  /// Deletes everything that was downloaded.
  Future<void> clearAll() async {
    _queue.clear();
    if (_native) {
      try {
        await _ch.invokeMethod('cancel');
      } catch (e) {
        Diag.w('downloads', 'native cancel failed', e);
      }
    }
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

/// What the background downloader needs per track (queue.json).
List<Map<String, Object?>> nativeQueue(List<Item> queue) => [
  for (final t in queue)
    {'id': t.id, 'n': t.name, 'ar': t.artistLine, 'img': t.imageItemId},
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
