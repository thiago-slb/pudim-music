import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:media_kit/media_kit.dart';
import 'package:path_provider/path_provider.dart';

import 'envelope.dart';

/// Result of asking for the live-audio permission.
enum FxPermission { granted, denied, blocked, unsupported }

/// Native side of the reactive effects: decoding a track to PCM for analysis and, on Android,
/// the live Visualizer. Every call fails soft (null / false): the effects then fall back.
class FxPlatform {
  static const _ch = MethodChannel('pudim/audiofx');
  static const _live = EventChannel('pudim/audiofx/live');
  static var _nextId = 1;

  /// Whether this platform can decode tracks for analysis.
  static bool get canDecode =>
      Platform.isAndroid ||
      Platform.isWindows ||
      Platform.isLinux ||
      Platform.isMacOS;

  /// Whether live analysis (Android Visualizer) exists here.
  static bool get canLive => Platform.isAndroid;

  /// Decodes [path] (a local file) or [url] to mono 16-bit PCM at [kAnalysisRate]. Null when it
  /// can't (format, network, too long) or [cancel] completes first.
  static Future<Uint8List?> decode({
    String? path,
    String? url,
    Future<void>? cancel,
    int maxSeconds = 1200,
  }) async {
    if (Platform.isAndroid) {
      final id = _nextId++;
      unawaited(
        cancel
            ?.then((_) => _ch.invokeMethod('cancel', {'id': id}))
            .catchError((_) => null),
      );
      try {
        return await _ch.invokeMethod<Uint8List>('decode', {
          'id': id,
          'path': ?path,
          'url': ?url,
          'rate': kAnalysisRate,
          'maxSeconds': maxSeconds,
        });
      } catch (_) {
        return null;
      }
    }
    if (canDecode) {
      return MpvDecoder.decode(path ?? url!, cancel: cancel);
    }
    return null;
  }

  /// Android battery saver (false elsewhere or when unknown).
  static Future<bool> powerSave() async {
    if (!Platform.isAndroid) return false;
    try {
      return await _ch.invokeMethod<bool>('powerSave') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<bool> hasLivePermission() async {
    if (!canLive) return false;
    try {
      return await _ch.invokeMethod<bool>('hasPermission') ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<FxPermission> requestLivePermission() async {
    if (!canLive) return FxPermission.unsupported;
    try {
      final r = await _ch.invokeMethod<String>('requestPermission');
      return switch (r) {
        'granted' => FxPermission.granted,
        'blocked' => FxPermission.blocked,
        _ => FxPermission.denied,
      };
    } catch (_) {
      return FxPermission.unsupported;
    }
  }

  static Future<void> openAppSettings() async {
    try {
      await _ch.invokeMethod('openSettings');
    } catch (_) {}
  }

  /// Band levels of the player's audio [session], live. Errors when unavailable.
  static Stream<Float32List> live(int session) => _live
      .receiveBroadcastStream({'session': session})
      .map((e) => e as Float32List);
}

/// Desktop decoding through a second, silent mpv instance (the same libmpv the player uses):
/// `ao=pcm` writes the decoded audio to a temporary file instead of a sound card, as fast as it
/// can decode (ao_pcm is not real-time), resampled by mpv to mono 16-bit at [kAnalysisRate].
///
/// Reading levels from the playing instance (lavfi astats metadata) would need its private mpv
/// handle inside just_audio_media_kit, and would mean adding a filter to the user's audio chain;
/// decoding a separate copy keeps the playback path untouched.
class MpvDecoder {
  /// Where the temporary PCM goes (tests); the system temp folder otherwise.
  @visibleForTesting
  static Directory? tempDir;

  static Future<Uint8List?> decode(String uri, {Future<void>? cancel}) async {
    Player? player;
    File? out;
    try {
      final dir = tempDir ?? await getTemporaryDirectory();
      out = File(
        '${dir.path}${Platform.pathSeparator}pudim_fx_'
        '${DateTime.now().microsecondsSinceEpoch}.pcm',
      );
      player = Player(
        configuration: const PlayerConfiguration(
          title: 'Pudim analysis',
          bufferSize: 4 * 1024 * 1024,
          logLevel: MPVLogLevel.error,
        ),
      );
      final np = player.platform as NativePlayer;
      for (final p in {
        'ao': 'pcm',
        'ao-pcm-file': out.path,
        'ao-pcm-waveheader': 'no',
        'audio-channels': 'mono',
        'audio-samplerate': '$kAnalysisRate',
        'audio-format': 's16',
        'vid': 'no',
        'cache-on-disk': 'no',
        'replaygain': 'no',
        'volume': '100',
      }.entries) {
        await np.setProperty(p.key, p.value);
      }
      final done = Completer<bool>();
      final subs = [
        player.stream.completed.listen((c) {
          if (c && !done.isCompleted) done.complete(true);
        }),
        player.stream.error.listen((_) {
          if (!done.isCompleted) done.complete(false);
        }),
      ];
      unawaited(
        cancel?.then((_) {
          if (!done.isCompleted) done.complete(false);
        }),
      );
      await player.open(Media(uri), play: true);
      final ok = await done.future.timeout(
        const Duration(minutes: 2),
        onTimeout: () => false,
      );
      for (final s in subs) {
        await s.cancel();
      }
      await player.dispose();
      player = null;
      if (!ok || !await out.exists()) return null;
      final bytes = await out.readAsBytes();
      return bytes.length < kAnalysisRate
          ? null
          : bytes; // under half a second: nothing usable
    } catch (_) {
      return null;
    } finally {
      try {
        await player?.dispose();
      } catch (_) {}
      try {
        if (out != null && await out.exists()) await out.delete();
      } catch (_) {}
    }
  }
}
