import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;
import 'package:flutter/services.dart';
import 'package:just_audio/just_audio.dart';
import 'package:just_audio_media_kit/just_audio_media_kit.dart';
import 'package:media_kit/media_kit.dart' show NativePlayer, Player;
import 'package:shared_preferences/shared_preferences.dart';

import 'equalizer.dart';
import 'loudness.dart';

/// Android 13+ spatial audio, as the system reports it (Pudim only shows it).
class SpatializerInfo {
  /// Device can render spatial audio at all (immersive level above "none").
  final bool supported;

  /// Usable with the current output (e.g. headphones connected).
  final bool available;
  final bool enabled;
  const SpatializerInfo({
    required this.supported,
    required this.available,
    required this.enabled,
  });

  static SpatializerInfo? fromMap(Object? m) {
    if (m is! Map) return null;
    final level = m['level'];
    return SpatializerInfo(
      supported: level is int && level > 0,
      available: m['available'] == true,
      enabled: m['enabled'] == true,
    );
  }
}

/// What the sound page can offer on this device.
class SoundCaps {
  final bool equalizer;

  /// Band center frequencies (Hz) and gain range (dB) of the device's equalizer.
  final List<double> bands;
  final double minDb;
  final double maxDb;
  final bool bassBoost;
  final bool surround;

  /// Positive normalization gain really raises the level (Android enhancer, mpv volume).
  final bool positiveGain;

  /// Android: a link to the system sound settings (vendor effects, spatial audio).
  final bool systemSettings;
  final SpatializerInfo? spatializer;

  const SoundCaps({
    this.equalizer = false,
    this.bands = const [],
    this.minDb = -12,
    this.maxDb = 12,
    this.bassBoost = false,
    this.surround = false,
    this.positiveGain = false,
    this.systemSettings = false,
    this.spatializer,
  });

  static const none = SoundCaps();
}

/// Applies the sound settings to the platform player: equalizer, bass boost, surround and the
/// loudness enhancer. One per [AudioPlayer]; created before it, since Android's effects must be
/// in the player's [AudioPipeline] from the start.
abstract class SoundEngine {
  /// Picks the engine for this platform (tests and iOS/macOS get one that does nothing).
  factory SoundEngine.create(SharedPreferences prefs) {
    if (kIsWeb) return _NoEngine();
    if (Platform.isAndroid) return AndroidSoundEngine(prefs);
    if (JustAudioMediaKit.registered) return MpvSoundEngine();
    return _NoEngine();
  }

  /// Effects to build the [AudioPlayer] with (Android), or null.
  AudioPipeline? get pipeline;

  /// How gain reaches the speaker (see [planGain]).
  GainBackend get backend;

  /// The equalizer can be applied here (its pre-amp then counts in the player's gain).
  bool get hasEqualizer;

  Future<SoundCaps> caps();

  /// Follows [eq] (called on every change; cheap to call often).
  void apply(EqSettings eq);

  /// Android loudness enhancer target (dB, 0 = off).
  void setEnhancer(double db);

  /// The player's Android audio session changed (null = none).
  void onSession(int? id);

  Future<SpatializerInfo?> spatializer() async => null;

  Future<void> openSystemSettings() async {}

  void dispose();
}

class _NoEngine implements SoundEngine {
  @override
  AudioPipeline? get pipeline => null;
  @override
  GainBackend get backend => GainBackend.linear;
  @override
  bool get hasEqualizer => false;
  @override
  Future<SoundCaps> caps() async => SoundCaps.none;
  @override
  void apply(EqSettings eq) {}
  @override
  void setEnhancer(double db) {}
  @override
  void onSession(int? id) {}
  @override
  Future<SpatializerInfo?> spatializer() async => null;
  @override
  Future<void> openSystemSettings() async {}
  @override
  void dispose() {}
}

/// Android: equalizer and loudness enhancer through just_audio's pipeline; bass boost and the
/// virtualizer on the same audio session through the "pudim/audiofx" channel (AudioFx.kt).
class AndroidSoundEngine implements SoundEngine {
  static const _ch = MethodChannel('pudim/audiofx');

  /// What the device supports, saved by the last probe. An effect that failed to create is left
  /// out of the pipeline from then on: just_audio creates every pipeline effect when it loads a
  /// track, and one that throws there would stop playback altogether.
  static const probeKey = 'soundFxProbe';

  final SharedPreferences _prefs;
  AndroidEqualizer? _eq;
  AndroidLoudnessEnhancer? _le;
  @override
  late final AudioPipeline? pipeline;

  Map<String, dynamic>? _probe;
  Future<Map<String, dynamic>?>? _probing;
  EqSettings _want = const EqSettings();
  AndroidEqualizerParameters? _params;
  final _sentBands = <int, double>{};
  bool? _sentEqOn;
  double _leDb = 0;
  int? _session;

  // Bass boost / virtualizer: one call in flight, the latest values win.
  bool _fxBusy = false, _fxAgain = false;

  AndroidSoundEngine(this._prefs) {
    _probe = _cachedProbe();
    final p = _probe;
    // No saved probe means ensureProbe() failed or timed out at startup: leave the pipeline effects
    // out for this run rather than risk a device that can't create them stopping playback.
    if (p != null && p['equalizer'] is Map) _eq = AndroidEqualizer();
    if (p != null && p['loudness'] != false) _le = AndroidLoudnessEnhancer();
    pipeline = _eq == null && _le == null
        ? null
        : AudioPipeline(androidAudioEffects: [?_eq, ?_le]);
    _eq?.parameters.then((p) {
      _params = p;
      _sentBands.clear();
      _applyEq();
    });
    unawaited(_refreshProbe());
  }

  /// Runs the device probe once before the player exists (called from main), so even the first
  /// launch after an update knows which effects this device can create. Capped at 2 s.
  static Future<void> ensureProbe(SharedPreferences prefs) async {
    if (prefs.getString(probeKey) != null) return;
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('probe').timeout(const Duration(seconds: 2));
      if (r != null) await prefs.setString(probeKey, jsonEncode(r));
    } catch (e) {
      debugPrint('sound: startup probe failed: $e');
    }
  }

  Map<String, dynamic>? _cachedProbe() {
    try {
      final raw = _prefs.getString(probeKey);
      return raw == null ? null : jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {
      return null;
    }
  }

  Future<Map<String, dynamic>?> _refreshProbe() => _probing ??= () async {
    try {
      final r = await _ch.invokeMapMethod<String, dynamic>('probe');
      if (r != null) {
        _probe = r;
        await _prefs.setString(probeKey, jsonEncode(r));
      }
    } catch (e) {
      debugPrint('sound: probe failed: $e');
    }
    return _probe;
  }();

  @override
  GainBackend get backend =>
      _le == null ? GainBackend.linear : GainBackend.linearWithEnhancer;

  @override
  bool get hasEqualizer => _eq != null;

  @override
  Future<SoundCaps> caps() async {
    final p = await _refreshProbe();
    final eqInfo = p?['equalizer'];
    var bands = <double>[];
    var minDb = -15.0, maxDb = 15.0;
    final params = _params;
    if (params != null && params.bands.isNotEmpty) {
      bands = [for (final b in params.bands) b.centerFrequency];
      minDb = params.minDecibels;
      maxDb = params.maxDecibels;
    } else if (eqInfo is Map) {
      bands = [
        for (final c in (eqInfo['centers'] as List? ?? const []))
          if (c is num) c.toDouble(),
      ];
      minDb = (eqInfo['min'] as num?)?.toDouble() ?? minDb;
      maxDb = (eqInfo['max'] as num?)?.toDouble() ?? maxDb;
    }
    return SoundCaps(
      equalizer: _eq != null && bands.isNotEmpty,
      bands: bands,
      minDb: minDb,
      maxDb: maxDb,
      bassBoost: p?['bassBoost'] == true,
      surround: p?['virtualizer'] == true,
      positiveGain: _le != null,
      systemSettings: true,
      spatializer: SpatializerInfo.fromMap(p?['spatializer']),
    );
  }

  @override
  void apply(EqSettings eq) {
    _want = eq;
    _applyEq();
    unawaited(_applyFx());
  }

  void _applyEq() {
    final eq = _eq;
    if (eq == null) return;
    final on = _want.enabled;
    if (_sentEqOn != on) {
      _sentEqOn = on;
      unawaited(eq.setEnabled(on).catchError((Object e) => _log('eq', e)));
    }
    final p = _params;
    if (p == null) return; // applied as soon as the player reports its bands
    final centers = [for (final b in p.bands) b.centerFrequency];
    final gains = gainsForBands(
      on ? _want.curve : const [],
      centers,
      minDb: p.minDecibels,
      maxDb: p.maxDecibels,
    );
    for (var i = 0; i < p.bands.length; i++) {
      if (_sentBands[i] == gains[i]) continue;
      _sentBands[i] = gains[i];
      unawaited(
        p.bands[i].setGain(gains[i]).catchError((Object e) => _log('band', e)),
      );
    }
  }

  Future<void> _applyFx() async {
    if (_fxBusy) {
      _fxAgain = true;
      return;
    }
    _fxBusy = true;
    try {
      do {
        _fxAgain = false;
        final w = _want;
        await _ch.invokeMethod('set', {
          'bass': w.enabled && w.bassBoost > 0.005,
          'bassStrength': (w.bassBoost * 1000).round(),
          'surround': w.enabled && w.surround,
          'surroundStrength': (w.surroundStrength * 1000).round(),
        });
      } while (_fxAgain);
    } catch (e) {
      _log('fx', e);
    } finally {
      _fxBusy = false;
    }
  }

  @override
  void setEnhancer(double db) {
    final le = _le;
    if (le == null || (db - _leDb).abs() < 0.01) return;
    final wasOn = _leDb > 0;
    _leDb = db;
    unawaited(() async {
      try {
        await le.setTargetGain(db);
        if (wasOn != db > 0) await le.setEnabled(db > 0);
      } catch (e) {
        _log('enhancer', e);
      }
    }());
  }

  @override
  void onSession(int? id) {
    if (id == _session) return;
    _session = id;
    unawaited(() async {
      try {
        if (id == null || id == 0) {
          await _ch.invokeMethod('release');
          return;
        }
        await _ch.invokeMethod('attach', {'session': id});
        // just_audio recreates its effects with the settings they had when the player started:
        // send the current ones again.
        _sentEqOn = null;
        _sentBands.clear();
        _applyEq();
        final le = _le;
        if (le != null) {
          await le.setTargetGain(_leDb);
          await le.setEnabled(_leDb > 0);
        }
        await _applyFx();
      } catch (e) {
        _log('session', e);
      }
    }());
  }

  @override
  Future<SpatializerInfo?> spatializer() async {
    try {
      return SpatializerInfo.fromMap(await _ch.invokeMethod('spatializer'));
    } catch (_) {
      return null;
    }
  }

  @override
  Future<void> openSystemSettings() async {
    try {
      await _ch.invokeMethod('openSoundSettings');
    } catch (e) {
      _log('settings', e);
    }
  }

  @override
  void dispose() {
    unawaited(_ch.invokeMethod('release').catchError((_) => null));
  }

  static void _log(String what, Object e) => debugPrint('sound: $what: $e');
}

/// Windows/Linux (mpv through media_kit): the equalizer and bass boost as an mpv `af` filter
/// chain set on every media_kit player ([mpvAudioFilter]). Surround is not available there.
class MpvSoundEngine implements SoundEngine {
  final _players = <Player>{};
  String _af = '';
  Timer? _soon;

  MpvSoundEngine() {
    JustAudioMediaKit.onPlayerReady = (p) {
      _players.add(p);
      if (_af.isNotEmpty) unawaited(_set(p, _af));
    };
    JustAudioMediaKit.onPlayerReleased = _players.remove;
  }

  @override
  AudioPipeline? get pipeline => null;
  @override
  GainBackend get backend => GainBackend.mpvCubic;
  @override
  bool get hasEqualizer => true;

  @override
  Future<SoundCaps> caps() async => const SoundCaps(
    equalizer: true,
    bands: kOctaveBands,
    minDb: -12,
    maxDb: 12,
    bassBoost: true,
    positiveGain: true,
  );

  @override
  void apply(EqSettings eq) {
    final af = mpvAudioFilter(eq);
    if (af == _af) return;
    _af = af;
    // Each change rebuilds mpv's filter chain (a tiny gap): follow a dragged slider at most
    // about 8 times a second.
    _soon ??= Timer(const Duration(milliseconds: 120), () {
      _soon = null;
      for (final p in _players) {
        unawaited(_set(p, _af));
      }
    });
  }

  static Future<void> _set(Player p, String af) async {
    try {
      final pl = p.platform;
      if (pl is NativePlayer) await pl.setProperty('af', af);
    } catch (e) {
      debugPrint('sound: af: $e');
    }
  }

  @override
  void setEnhancer(double db) {}
  @override
  void onSession(int? id) {}
  @override
  Future<SpatializerInfo?> spatializer() async => null;
  @override
  Future<void> openSystemSettings() async {}

  @override
  void dispose() {
    _soon?.cancel();
    JustAudioMediaKit.onPlayerReady = null;
    JustAudioMediaKit.onPlayerReleased = null;
  }
}
