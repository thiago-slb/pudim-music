import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/audio/fx/envelope.dart';
import 'package:pudim_music/audio/fx/music_frame.dart';
import 'package:pudim_music/audio/fx/music_fx.dart';

/// [seconds] of clicks at [bpm] (short decaying 1 kHz + 60 Hz bursts), first click at [first].
Float32List clicks(
  double bpm,
  double seconds, {
  double first = 0.5,
  double amp = 0.8,
}) {
  const sr = kAnalysisRate;
  final out = Float32List((seconds * sr).round());
  for (var t = first; t < seconds; t += 60 / bpm) {
    final s0 = (t * sr).round();
    for (var i = 0; i < (0.03 * sr).round() && s0 + i < out.length; i++) {
      final x = i / sr;
      final env = math.exp(-x / 0.006);
      out[s0 + i] +=
          amp *
          env *
          (0.6 * math.sin(2 * math.pi * 1000 * x) +
              0.4 * math.sin(2 * math.pi * 60 * x));
    }
  }
  return out;
}

void expectBeatsAt(
  AudioEnvelope env,
  double bpm,
  double first,
  double seconds,
) {
  final period = 60 / bpm;
  expect(env.bpm, closeTo(bpm, bpm * 0.03));
  expect(
    env.beats.length,
    greaterThanOrEqualTo(((seconds - first) / period).floor() - 2),
  );
  for (final b in env.beats) {
    final k = ((b - first) / period).round();
    expect(
      (b - (first + k * period)).abs(),
      lessThan(0.03),
      reason: 'beat at $b',
    );
  }
}

void main() {
  test('clicks at 120 BPM give beats every 0.5 s on the clicks', () {
    final env = analyzePcm(clicks(120, 20), kAnalysisRate);
    expectBeatsAt(env, 120, 0.5, 20);
  });

  test('clicks at 90 BPM (non-integer frame period)', () {
    final env = analyzePcm(clicks(90, 24, first: 0.3), kAnalysisRate);
    expectBeatsAt(env, 90, 0.3, 24);
  });

  test('clicks at 140 BPM with a quiet level still track', () {
    final env = analyzePcm(
      clicks(140, 20, first: 1.0, amp: 0.05),
      kAnalysisRate,
    );
    expectBeatsAt(env, 140, 1.0, 20);
  });

  test('silence gives no beats and no energy', () {
    final env = analyzePcm(Float32List(kAnalysisRate * 10), kAnalysisRate);
    expect(env.beats, isEmpty);
    expect(env.bpm, 0);
    expect(env.energy.every((e) => e == 0), isTrue);
  });

  test('a steady tone gives no beats', () {
    final s = Float32List(kAnalysisRate * 10);
    for (var i = 0; i < s.length; i++) {
      s[i] = 0.5 * math.sin(2 * math.pi * 440 * i / kAnalysisRate);
    }
    final env = analyzePcm(s, kAnalysisRate);
    expect(env.beats.length, lessThan(3));
  });

  test('silent intro and outro carry no beats', () {
    final body = clicks(120, 10, first: 0.25);
    final s = Float32List(kAnalysisRate * 16)
      ..setRange(kAnalysisRate * 3, kAnalysisRate * 13, body);
    final env = analyzePcm(s, kAnalysisRate);
    expect(env.beats, isNotEmpty);
    expect(env.beats.first, greaterThan(3.0));
    expect(env.beats.last, lessThan(13.1));
  });

  test('position lookup interpolates and finds the last beat', () {
    final env = AudioEnvelope(
      frameRate: 10,
      energy: Uint8List.fromList([0, 255, 0, 0, 0, 0]),
      onset: Uint8List(6),
      bands: Uint8List(6 * kFxBands),
      beats: Float32List.fromList([0.125, 0.375]),
      bpm: 240,
    );
    final f = MusicFrame();
    env.sample(0.05, f);
    expect(f.energy, closeTo(0.5, 0.01));
    expect(f.beat, 0); // before the first beat
    env.sample(0.125, f);
    expect(f.energy, closeTo(0.75, 0.01));
    expect(f.beat, closeTo(1, 0.01));
    expect(f.beatCount, 1);
    env.sample(0.25, f);
    expect(f.beatPhase, closeTo(0.5, 0.01));
    expect(f.beat, lessThan(0.5));
    env.sample(0.38, f);
    expect(f.beatCount, 2);
    expect(env.beatIndexAt(0.0), -1);
    expect(env.beatIndexAt(0.125), 0);
    expect(env.beatIndexAt(10), 1);
    // Outside the track: silence.
    env.sample(-1, f);
    expect(f.energy, 0);
    env.sample(0.6, f);
    expect(f.energy, 0);
    expect(f.beat, 0);
  });

  test('envelope survives the cache format', () {
    final env = analyzePcm(clicks(120, 6), kAnalysisRate);
    final back = AudioEnvelope.fromBytes(env.toBytes())!;
    expect(back.frames, env.frames);
    expect(back.frameRate, closeTo(env.frameRate, 1e-3));
    expect(back.bpm, closeTo(env.bpm, 1e-3));
    expect(back.energy, env.energy);
    expect(back.bands, env.bands);
    expect(back.beats, env.beats);
    expect(AudioEnvelope.fromBytes(Uint8List.fromList([1, 2, 3])), isNull);
    final bad = env.toBytes()..[0] = 0;
    expect(AudioEnvelope.fromBytes(bad), isNull);
  });

  test('16-bit PCM converts to floats', () {
    final b = Uint8List(4);
    ByteData.sublistView(b)
      ..setInt16(0, 16384, Endian.little)
      ..setInt16(2, -32768, Endian.little);
    expect(pcm16ToFloat(b), [0.5, -1.0]);
  });

  group('live analyzer', () {
    test('periodic kicks become beats, at the kicks', () {
      final a = LiveAnalyzer();
      final beats = <double>[];
      // 20 updates per second, a kick every 0.5 s.
      for (var i = 0; i < 200; i++) {
        final t = i * 0.05;
        final kick = i % 10 == 0;
        final levels = [
          for (var b = 0; b < 8; b++) (kick ? 120.0 : 20.0) * (b < 2 ? 1 : 0.4),
        ];
        if (a.feed(levels, t)) beats.add(t);
      }
      expect(beats.length, greaterThanOrEqualTo(17));
      for (final b in beats) {
        expect((b / 0.5 - (b / 0.5).round()).abs(), lessThan(0.01));
      }
      expect(a.beatInterval, closeTo(0.5, 0.01));
      final f = MusicFrame();
      a.sample(0, 9.5, f);
      expect(f.beat, greaterThan(0.9));
      expect(f.energy, greaterThan(0));
    });

    test('silence gives no beats and reads as quiet', () {
      final a = LiveAnalyzer();
      for (var i = 0; i < 100; i++) {
        expect(a.feed(List.filled(8, 0.0), i * 0.05), isFalse);
      }
      final f = MusicFrame();
      a.sample(0, 5, f);
      expect(f.energy, 0);
      expect(f.beat, 0);
    });

    test('stale data reads as silence', () {
      final a = LiveAnalyzer();
      a.feed(List.filled(8, 100.0), 0);
      final f = MusicFrame();
      a.sample(0, 2, f);
      expect(f.energy, 0);
    });
  });

  group('analyzer', () {
    Uint8List pcm(Float32List f) {
      final b = Uint8List(f.length * 2);
      final bd = ByteData.sublistView(b);
      for (var i = 0; i < f.length; i++) {
        bd.setInt16(i * 2, (f[i] * 32767).round(), Endian.little);
      }
      return b;
    }

    const input = (path: '/music/a.mp3', url: null, fallbackUrl: null);

    test(
      'decodes once, analyzes, caches; the same track shares the work',
      () async {
        var calls = 0;
        final a = FxAnalyzer(
          store: FxStore(() async => null),
          decode: ({path, url, cancel}) async {
            calls++;
            await Future<void>.delayed(const Duration(milliseconds: 20));
            return pcm(clicks(120, 8));
          },
        );
        final r = await Future.wait([
          a.analyze('a', input),
          a.analyze('a', input),
        ]);
        expect(calls, 1);
        expect(r[0], same(r[1]));
        expect(r[0]!.bpm, closeTo(120, 4));
        expect(a.store.peek('a'), same(r[0]));
        await a.analyze('a', input);
        expect(calls, 1); // from the cache
      },
    );

    test(
      'falls back to the original stream when the light copy fails',
      () async {
        final urls = <String?>[];
        final a = FxAnalyzer(
          store: FxStore(() async => null),
          decode: ({path, url, cancel}) async {
            urls.add(url);
            return url == 'orig' ? pcm(clicks(100, 8)) : null;
          },
        );
        final e = await a.analyze('b', (
          path: null,
          url: 'light',
          fallbackUrl: 'orig',
        ));
        expect(urls, ['light', 'orig']);
        expect(e, isNotNull);
      },
    );

    test('cancelled: no result, and asking again starts afresh', () async {
      final a = FxAnalyzer(
        store: FxStore(() async => null),
        decode: ({path, url, cancel}) async {
          await Future<void>.delayed(const Duration(milliseconds: 30));
          return pcm(clicks(120, 6));
        },
      );
      final c = Completer<void>();
      final first = a.analyze('c', input, cancel: c.future);
      c.complete();
      expect(await first, isNull);
      expect(await a.analyze('c', input), isNotNull);
    });

    test('undecodable track gives null', () async {
      final a = FxAnalyzer(
        store: FxStore(() async => null),
        decode: ({path, url, cancel}) async => null,
      );
      expect(await a.analyze('d', input), isNull);
    });
  });

  test('tempo fallback pulses on its beat grid', () {
    final s = TempoSource(bpm: 120);
    final f = MusicFrame();
    s.sample(1.0, 0, f);
    expect(f.beatPhase, closeTo(0, 1e-9));
    expect(f.beat, greaterThan(0.6));
    s.sample(1.25, 0, f);
    expect(f.beatPhase, closeTo(0.5, 1e-9));
    expect(f.beat, lessThan(0.2));
  });
}
