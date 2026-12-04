import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

import '../../api/models.dart';
import '../../api/response_cache.dart';
import '../../state/offline.dart';
import '../../state/session.dart';
import '../player.dart';
import 'envelope.dart';
import 'fx_platform.dart';
import 'music_frame.dart';

// How the visualizer follows the music (decision record).
//
// 1. Default, no permission: each track is decoded once, on the device, into a time-indexed
//    envelope (loudness, 8 bands, attack strength) plus beat times from beat tracking
//    (envelope.dart), cached on disk, and read at the player's position on every frame. Downloaded
//    tracks are decoded from the file (works offline); streamed ones from a light mono copy Jellyfin
//    converts on the fly (~2 MB), the original stream if converting is not allowed. Android decodes
//    with MediaExtractor/MediaCodec (MusicFx.kt), desktop with a silent second mpv (fx_platform.dart).
//    Beat-accurate (look-ahead, not reaction) and works the same on every platform that can decode.
// 2. Opt-in, Android: "live audio" reads the player's own output through android.media.audiofx.
//    Visualizer (needs RECORD_AUDIO; asked only when turned on, and nothing is recorded). Reacts to
//    exactly what plays (EQ, crossfades, radio), at ~20 updates per second.
// 3. Fallback (casting, podcasts, catalog tracks, iOS, battery saver, analysis pending or failed):
//    a steady tempo pulse locked to the playback position. Jellyfin has no per-track tempo, and
//    AudioMuse's analysis is not exposed to clients without a server change, so the tempo is a
//    per-track pick; the effects are calmer in this mode.

/// Where a track can be analyzed from.
typedef FxInput = ({String? path, String? url, String? fallbackUrl});

/// Envelopes already computed: a few in memory, up to [diskMax] on disk (~100 KB each, in the
/// app's cache folder, which the system may clear).
class FxStore {
  final Future<Directory?> Function() _dir;
  final _mem = <String, AudioEnvelope>{};
  static const memMax = 8, diskMax = 200;
  Directory? _resolved;
  bool _looked = false;

  FxStore(this._dir);

  /// In memory only (no I/O).
  AudioEnvelope? peek(String id) => _mem[id];

  void _remember(String id, AudioEnvelope e) {
    _mem.remove(id);
    _mem[id] = e;
    while (_mem.length > memMax) {
      _mem.remove(_mem.keys.first);
    }
  }

  Future<Directory?> _folder() async {
    if (_looked) return _resolved;
    _looked = true;
    try {
      final base = await _dir();
      if (base == null) return null;
      final d = Directory('${base.path}${Platform.pathSeparator}fx');
      await d.create(recursive: true);
      _resolved = d;
    } catch (_) {}
    return _resolved;
  }

  File _file(Directory d, String id) => File(
    '${d.path}${Platform.pathSeparator}'
    '${id.replaceAll(RegExp(r'[^A-Za-z0-9_-]'), '_')}.pfx',
  );

  Future<AudioEnvelope?> load(String id) async {
    final m = peek(id);
    if (m != null) return m;
    final d = await _folder();
    if (d == null) return null;
    try {
      final f = _file(d, id);
      if (!await f.exists()) return null;
      final e = AudioEnvelope.fromBytes(await f.readAsBytes());
      if (e == null) {
        await f.delete();
        return null;
      }
      _remember(id, e);
      unawaited(f.setLastModified(DateTime.now()).catchError((_) {}));
      return e;
    } catch (_) {
      return null;
    }
  }

  Future<void> save(String id, AudioEnvelope e) async {
    _remember(id, e);
    final d = await _folder();
    if (d == null) return;
    try {
      await _file(d, id).writeAsBytes(e.toBytes(), flush: true);
      final files = d.listSync().whereType<File>().toList();
      if (files.length > diskMax) {
        files.sort(
          (a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()),
        );
        for (final f in files.take(files.length - diskMax)) {
          await f.delete();
        }
      }
    } catch (_) {}
  }
}

final fxStoreProvider = Provider<FxStore>(
  (ref) => FxStore(() async {
    try {
      return await getApplicationCacheDirectory();
    } catch (_) {
      return null;
    }
  }),
);

/// Decodes and analyzes tracks, one at a time; the same track asked twice shares the work.
class FxAnalyzer {
  final FxStore store;
  final Future<Uint8List?> Function({
    String? path,
    String? url,
    Future<void>? cancel,
  })
  decode;
  final _inFlight = <String, Future<AudioEnvelope?>>{};
  Future<void> _queue = Future.value();

  FxAnalyzer({required this.store, this.decode = _platformDecode});

  static Future<Uint8List?> _platformDecode({
    String? path,
    String? url,
    Future<void>? cancel,
  }) => FxPlatform.decode(path: path, url: url, cancel: cancel);

  Future<AudioEnvelope?> analyze(
    String id,
    FxInput input, {
    Future<void>? cancel,
  }) {
    final running = _inFlight[id];
    if (running != null) return running;
    late final Future<AudioEnvelope?> job;
    void forget() {
      if (identical(_inFlight[id], job)) _inFlight.remove(id);
    }

    job = _run(id, input, cancel).whenComplete(forget);
    _inFlight[id] = job;
    // A cancelled job is not shared any more: asking again starts afresh.
    unawaited(cancel?.then((_) => forget()));
    return job;
  }

  Future<AudioEnvelope?> _run(
    String id,
    FxInput input,
    Future<void>? cancel,
  ) async {
    final cached = await store.load(id);
    if (cached != null) return cached;
    // One decode at a time: they are heavy and the current track goes first anyway.
    final prev = _queue;
    final done = Completer<void>();
    _queue = done.future;
    try {
      await prev;
      var stop = false;
      unawaited(cancel?.then((_) => stop = true));
      if (stop) return null;
      var pcm = await decode(path: input.path, url: input.url, cancel: cancel);
      if (pcm == null && !stop && input.fallbackUrl != null) {
        pcm = await decode(url: input.fallbackUrl, cancel: cancel);
      }
      if (pcm == null || stop || pcm.length < kAnalysisRate) return null;
      final env = await _analyzeInIsolate(pcm);
      if (stop) return null;
      await store.save(id, env);
      return env;
    } catch (_) {
      return null;
    } finally {
      done.complete();
    }
  }
}

/// Top level so the isolate closure carries only the PCM bytes.
Future<AudioEnvelope> _analyzeInIsolate(Uint8List pcm) =>
    Isolate.run(() => analyzePcm(pcm16ToFloat(pcm), kAnalysisRate));

final fxAnalyzerProvider = Provider<FxAnalyzer>(
  (ref) => FxAnalyzer(store: ref.watch(fxStoreProvider)),
);

/// Where [t] can be analyzed from, or null (podcasts, catalog tracks, long mixes, offline and
/// not downloaded).
FxInput? fxInputFor(Ref ref, Item t) {
  if (t.isCatalog || t.streamUrl != null) return null;
  if (t.duration > const Duration(minutes: 20)) return null;
  final local = ref.read(offlineProvider.notifier).audioPath(t.id);
  if (local != null) return (path: local, url: null, fallbackUrl: null);
  if (ResponseCache.instance?.offline.value ?? false) return null;
  final api = ref.read(apiProvider);
  if (api.token == null) return null;
  return (
    path: null,
    // Mono MP3 at 64 kbps converted by Jellyfin: about 2 MB for a 4-minute song.
    url:
        '${api.baseUrl}/Audio/${t.id}/stream.mp3?static=false'
        '&audioCodec=mp3&audioBitRate=64000&audioChannels=1&maxAudioChannels=1'
        '&deviceId=${api.deviceId}&api_key=${api.token}',
    fallbackUrl: api.streamUrl(t.id),
  );
}

/// What drives the effects right now (shown in the effects sheet).
enum FxMode {
  /// Synced to the track's analysis.
  beat,

  /// Live audio (Android Visualizer).
  live,

  /// Analysis in progress (tempo pulse meanwhile).
  analyzing,

  /// Steady tempo pulse (nothing measured).
  tempo,
}

/// Why the effects are in tempo mode, when it isn't simply the user's choice.
enum FxLimit { none, casting, powerSave, unsupported, failed, liveUnavailable }

@immutable
class FxStatus {
  final FxMode mode;
  final FxLimit limit;
  final MusicSource? source;
  final bool analysisOn;
  final bool liveOn;

  /// Battery saver is on (draw at a lower frame rate).
  final bool lowPower;
  const FxStatus({
    this.mode = FxMode.tempo,
    this.limit = FxLimit.none,
    this.source,
    this.analysisOn = true,
    this.liveOn = false,
    this.lowPower = false,
  });

  FxStatus copyWith({
    FxMode? mode,
    FxLimit? limit,
    MusicSource? source,
    bool clearSource = false,
    bool? analysisOn,
    bool? liveOn,
    bool? lowPower,
  }) => FxStatus(
    mode: mode ?? this.mode,
    limit: limit ?? this.limit,
    source: clearSource ? null : (source ?? this.source),
    analysisOn: analysisOn ?? this.analysisOn,
    liveOn: liveOn ?? this.liveOn,
    lowPower: lowPower ?? this.lowPower,
  );
}

/// The reactive-effects engine of the full-screen visualizer. Lives only while that screen is
/// open (auto-dispose): closing it stops analysis and live capture. Pauses while the app is in
/// the background, skips work on battery saver and while casting.
final musicFxProvider = NotifierProvider.autoDispose<MusicFx, FxStatus>(
  MusicFx.new,
);

class MusicFx extends Notifier<FxStatus> {
  static const _kAnalysis = 'fxAnalysis', _kLive = 'fxLive';

  Completer<void>? _cancel; // current track's analysis
  Completer<void>? _prefetchCancel;
  StreamSubscription<Float32List>? _liveSub;
  StreamSubscription<int?>? _sessionSub;
  int? _liveSession;
  LiveAnalyzer? _live;
  AppLifecycleListener? _lifecycle;
  bool _foreground = true;
  bool _powerSave = false;
  String? _forTrack; // track the current state was resolved for
  int _epoch = 0;

  @override
  FxStatus build() {
    final prefs = ref.read(prefsProvider);
    ref.listen(
      playerProvider.select((s) => (s.current?.id, s.casting)),
      (_, _) => _resolve(),
    );
    _lifecycle = AppLifecycleListener(
      onStateChange: (s) {
        final fg = s == AppLifecycleState.resumed;
        if (fg == _foreground) return;
        _foreground = fg;
        if (fg) unawaited(_checkPowerSave());
        _resolve();
      },
    );
    ref.onDispose(() {
      _lifecycle?.dispose();
      _stopLive();
      _cancel?.complete();
      _prefetchCancel?.complete();
      _epoch++;
    });
    unawaited(_checkPowerSave());
    final initial = FxStatus(
      analysisOn: prefs.getBool(_kAnalysis) ?? true,
      liveOn: (prefs.getBool(_kLive) ?? false) && FxPlatform.canLive,
    );
    Future.microtask(_resolve);
    return initial;
  }

  PlayerController get _player => ref.read(playerProvider.notifier);

  Future<void> _checkPowerSave() async {
    final p = await FxPlatform.powerSave();
    if (p != _powerSave && ref.mounted) {
      _powerSave = p;
      state = state.copyWith(lowPower: p);
      _resolve();
    }
  }

  /// Turns track analysis on/off (kept between sessions).
  void setAnalysis(bool on) {
    ref.read(prefsProvider).setBool(_kAnalysis, on);
    state = state.copyWith(analysisOn: on);
    _forTrack = null;
    _resolve();
  }

  /// Turns live audio on (asking for the permission first) or off.
  Future<FxPermission> setLive(bool on) async {
    if (!on) {
      await ref.read(prefsProvider).setBool(_kLive, false);
      state = state.copyWith(liveOn: false);
      _forTrack = null;
      _resolve();
      return FxPermission.denied;
    }
    _liveBroken = false;
    final r = await FxPlatform.requestLivePermission();
    if (!ref.mounted) return r;
    if (r == FxPermission.granted) {
      await ref.read(prefsProvider).setBool(_kLive, true);
      state = state.copyWith(liveOn: true);
      _forTrack = null;
      _resolve();
    }
    return r;
  }

  void _stopLive() {
    unawaited(_liveSub?.cancel());
    unawaited(_sessionSub?.cancel());
    _liveSub = null;
    _sessionSub = null;
    _liveSession = null;
    _live = null;
  }

  void _resolve() {
    if (!ref.mounted) return;
    final q = ref.read(playerProvider);
    final cur = q.current;
    final epoch = ++_epoch;
    if (cur == null) {
      _stopLive();
      state = state.copyWith(
        mode: FxMode.tempo,
        limit: FxLimit.none,
        clearSource: true,
      );
      return;
    }
    if (_forTrack != cur.id) {
      _cancel?.complete();
      _cancel = null;
    }
    _forTrack = cur.id;
    final tempo = TempoSource.seeded(cur.id);
    if (q.casting) {
      _stopLive();
      state = state.copyWith(
        mode: FxMode.tempo,
        limit: FxLimit.casting,
        source: tempo,
      );
      return;
    }
    if (!_foreground) {
      // Background: nothing to draw, so nothing to capture or decode (resumes when back).
      _stopLive();
      _cancel?.complete();
      _cancel = null;
      _prefetchCancel?.complete();
      _prefetchCancel = null;
      _forTrack = null;
      return;
    }
    if (state.liveOn && !_powerSave && _startLive()) {
      state = state.copyWith(
        mode: FxMode.live,
        limit: FxLimit.none,
        source: _live,
      );
      return;
    }
    final liveFailed = state.liveOn && !_powerSave;
    _stopLive();
    final store = ref.read(fxStoreProvider);
    final mem = store.peek(cur.id);
    if (mem != null) {
      state = state.copyWith(
        mode: FxMode.beat,
        limit: liveFailed ? FxLimit.liveUnavailable : FxLimit.none,
        source: EnvelopeSource(mem),
      );
      _prefetchNext();
      return;
    }
    final input = fxInputFor(ref, cur);
    final can = state.analysisOn && FxPlatform.canDecode && input != null;
    if (!can || _powerSave) {
      // A copy analyzed earlier is still free to use.
      unawaited(
        store.load(cur.id).then((e) {
          if (e != null && epoch == _epoch && ref.mounted) {
            state = state.copyWith(
              mode: FxMode.beat,
              source: EnvelopeSource(e),
            );
          }
        }),
      );
      state = state.copyWith(
        mode: FxMode.tempo,
        limit: _powerSave
            ? FxLimit.powerSave
            : (!state.analysisOn ? FxLimit.none : FxLimit.unsupported),
        source: tempo,
      );
      return;
    }
    state = state.copyWith(
      mode: FxMode.analyzing,
      limit: liveFailed ? FxLimit.liveUnavailable : FxLimit.none,
      source: tempo,
    );
    // Prefetch of this very track: share it instead of cancelling.
    final cancel = _cancel ??= Completer<void>();
    unawaited(
      ref
          .read(fxAnalyzerProvider)
          .analyze(cur.id, input, cancel: cancel.future)
          .then((env) {
            if (!ref.mounted || epoch != _epoch) return;
            if (env == null) {
              state = state.copyWith(mode: FxMode.tempo, limit: FxLimit.failed);
              return;
            }
            state = state.copyWith(
              mode: FxMode.beat,
              source: EnvelopeSource(env),
            );
            _prefetchNext();
          }),
    );
  }

  /// The next track gets analyzed while this one plays, so it starts in sync.
  void _prefetchNext() {
    if (!state.analysisOn || _powerSave || !_foreground) return;
    final q = ref.read(playerProvider);
    final i = q.index + 1;
    if (i <= 0 || i >= q.queue.length) return;
    final next = q.queue[i];
    if (ref.read(fxStoreProvider).peek(next.id) != null) return;
    final input = fxInputFor(ref, next);
    if (input == null) return;
    _prefetchCancel?.complete();
    final c = _prefetchCancel = Completer<void>();
    unawaited(
      ref.read(fxAnalyzerProvider).analyze(next.id, input, cancel: c.future),
    );
  }

  bool _startLive() {
    if (!FxPlatform.canLive || _liveBroken) return false;
    final audio = _player.audio;
    final session = audio.androidAudioSessionId;
    if (session == null || session <= 0) return false;
    if (_liveSub != null && _liveSession == session) return true;
    _stopLive();
    final live = _live = LiveAnalyzer();
    _liveSession = session;
    _liveSub = FxPlatform.live(session).listen(
      (levels) => live.feed(levels, fxClock()),
      onError: (_) {
        // Visualizer busy or unsupported: back to the track analysis.
        if (!ref.mounted) return;
        _liveBroken = true;
        _stopLive();
        _forTrack = null;
        _resolve();
      },
    );
    // The player may get a new audio session (rare): follow it.
    _sessionSub = audio.androidAudioSessionIdStream.listen((s) {
      if (s != null && s != _liveSession && ref.mounted) _resolve();
    });
    return true;
  }

  /// Live capture failed on this screen (busy, unsupported): not retried until turned on again.
  bool _liveBroken = false;
}
