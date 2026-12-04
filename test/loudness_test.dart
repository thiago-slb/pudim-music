import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/audio/loudness.dart';

double amp(double db) => pow(10, db / 20).toDouble();

void main() {
  group('normalizationDb', () {
    test('off ignores gains and pre-amp', () {
      expect(
        normalizationDb(
          mode: NormalizationMode.off,
          trackDb: -9,
          albumDb: -6,
          inAlbumContext: true,
          preampDb: 3,
        ),
        0,
      );
    });

    test('track mode uses the track gain, album gain as fallback', () {
      double g(double? t, double? a) => normalizationDb(
        mode: NormalizationMode.track,
        trackDb: t,
        albumDb: a,
        inAlbumContext: true,
      );
      expect(g(-9, -6), -9);
      expect(g(null, -6), -6);
      expect(g(null, null), kFallbackGainDb);
    });

    test('album mode uses the album gain, track gain as fallback', () {
      double g(double? t, double? a, bool ctx) => normalizationDb(
        mode: NormalizationMode.album,
        trackDb: t,
        albumDb: a,
        inAlbumContext: ctx,
      );
      expect(
        g(-9, -6, false),
        -6,
      ); // album mode does not need the album context
      expect(g(-9, null, true), -9);
      expect(g(null, null, true), kFallbackGainDb);
    });

    test('auto: album gain only in the album context', () {
      double g(bool ctx) => normalizationDb(
        mode: NormalizationMode.auto,
        trackDb: -9,
        albumDb: -6,
        inAlbumContext: ctx,
      );
      expect(g(true), -6);
      expect(g(false), -9);
    });

    test('pre-amp is added and clamped to its range', () {
      double g(double pre) => normalizationDb(
        mode: NormalizationMode.track,
        trackDb: -8,
        albumDb: null,
        inAlbumContext: false,
        preampDb: pre,
      );
      expect(g(2.5), -5.5);
      expect(g(40), -8 + kPreampMaxDb);
      expect(g(-40), -8 + kPreampMinDb);
    });

    test('broken analysis values fall back', () {
      expect(
        normalizationDb(
          mode: NormalizationMode.track,
          trackDb: double.nan,
          albumDb: null,
          inAlbumContext: false,
        ),
        kFallbackGainDb,
      );
    });

    test('mode names round-trip; unknown means auto', () {
      for (final m in NormalizationMode.values) {
        expect(normalizationModeFromName(m.name), m);
      }
      expect(normalizationModeFromName('nope'), NormalizationMode.auto);
      expect(normalizationModeFromName(null), NormalizationMode.auto);
    });
  });

  group('planGain', () {
    test('linear: attenuation through the volume, positive gain clamped', () {
      final p = planGain(
        userVolume: 0.8,
        fade: 1,
        gainDb: -6,
        backend: GainBackend.linear,
      );
      expect(p.volume, closeTo(0.8 * amp(-6), 1e-9));
      expect(p.enhancerDb, 0);
      final up = planGain(
        userVolume: 0.9,
        fade: 1,
        gainDb: 6,
        backend: GainBackend.linear,
      );
      expect(up.volume, 1.0);
      expect(up.enhancerDb, 0);
    });

    test('enhancer: negative gain in the volume, positive in the enhancer', () {
      final down = planGain(
        userVolume: 0.5,
        fade: 1,
        gainDb: -3,
        backend: GainBackend.linearWithEnhancer,
      );
      expect(down.volume, closeTo(0.5 * amp(-3), 1e-9));
      expect(down.enhancerDb, 0);
      final up = planGain(
        userVolume: 0.5,
        fade: 1,
        gainDb: 4,
        backend: GainBackend.linearWithEnhancer,
      );
      expect(up.volume, 0.5); // the slider is not touched
      expect(up.enhancerDb, 4);
    });

    test('enhancer is capped and stays off when silent', () {
      expect(
        planGain(
          userVolume: 1,
          fade: 1,
          gainDb: 30,
          backend: GainBackend.linearWithEnhancer,
        ).enhancerDb,
        kMaxEnhancerDb,
      );
      expect(
        planGain(
          userVolume: 0,
          fade: 1,
          gainDb: 6,
          backend: GainBackend.linearWithEnhancer,
        ),
        const GainPlan(0, 0),
      );
      // Sleep timer faded out completely: no boost either.
      expect(
        planGain(
          userVolume: 1,
          fade: 0,
          gainDb: 6,
          backend: GainBackend.linearWithEnhancer,
        ).enhancerDb,
        0,
      );
    });

    test('mpv: cubic volume curve, up to +6.8 dB', () {
      // mpv plays volume³: -9 dB needs a cube root.
      final p = planGain(
        userVolume: 1,
        fade: 1,
        gainDb: -9,
        backend: GainBackend.mpvCubic,
      );
      expect(pow(p.volume, 3), closeTo(amp(-9), 1e-9));
      final up = planGain(
        userVolume: 1,
        fade: 1,
        gainDb: 3,
        backend: GainBackend.mpvCubic,
      );
      expect(pow(up.volume, 3), closeTo(amp(3), 1e-9));
      expect(up.volume, greaterThan(1));
      final cap = planGain(
        userVolume: 1,
        fade: 1,
        gainDb: 20,
        backend: GainBackend.mpvCubic,
      );
      expect(cap.volume, kMpvMaxVolume);
      expect(cap.enhancerDb, 0);
    });

    test('relative levels survive on mpv below the cap', () {
      double v(double db) => planGain(
        userVolume: 0.7,
        fade: 1,
        gainDb: db,
        backend: GainBackend.mpvCubic,
      ).volume;
      // Amplitude ratio between two tracks equals their gain difference.
      expect(pow(v(-4) / v(-10), 3), closeTo(amp(6), 1e-9));
    });

    test('fade multiplies, never boosts', () {
      final p = planGain(
        userVolume: 0.8,
        fade: 0.5,
        gainDb: 0,
        backend: GainBackend.linear,
      );
      expect(p.volume, closeTo(0.4, 1e-9));
    });
  });
}
