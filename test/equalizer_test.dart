import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/audio/equalizer.dart';

/// Typical 5-band Android equalizer centers (Hz).
const phone5 = [60.0, 230.0, 910.0, 3600.0, 14000.0];

void main() {
  group('curve sampling', () {
    test('interpolates on a log axis and holds the ends', () {
      const c = [EqPoint(100, 0), EqPoint(400, 6)];
      expect(
        curveAt(c, 200),
        closeTo(3, 1e-9),
      ); // 200 Hz is half way in octaves
      expect(curveAt(c, 50), 0);
      expect(curveAt(c, 1000), 6);
      expect(curveAt(const [], 1000), 0);
    });

    test('unsorted curves work', () {
      const c = [EqPoint(400, 6), EqPoint(100, 0)];
      expect(curveAt(c, 200), closeTo(3, 1e-9));
    });

    test('flat preset maps to zeros on any band count', () {
      for (final bands in [
        phone5,
        kOctaveBands,
        [1000.0],
        [31.0, 16000.0],
      ]) {
        expect(gainsForBands(EqPreset.flat.curve, bands), everyElement(0));
      }
    });

    test('presets keep their shape on 5 phone bands', () {
      final bass = gainsForBands(EqPreset.bassBoost.curve, phone5);
      expect(bass.length, 5);
      expect(bass[0], greaterThan(4)); // lows up
      expect(bass[4], closeTo(0, 0.01)); // highs untouched
      for (var i = 1; i < 5; i++) {
        expect(bass[i], lessThanOrEqualTo(bass[i - 1]));
      }
      final treble = gainsForBands(EqPreset.trebleBoost.curve, phone5);
      expect(treble.first, closeTo(0, 0.01));
      expect(treble.last, greaterThan(4));
    });

    test('10 octave bands reproduce a preset exactly enough', () {
      final g = gainsForBands(EqPreset.rock.curve, kOctaveBands);
      for (var i = 0; i < kOctaveBands.length; i++) {
        expect(g[i], closeTo(EqPreset.rock.gains[i], 1.0));
      }
    });

    test('clamps to the device range', () {
      const loud = [EqPoint(100, 15), EqPoint(10000, -15)];
      final g = gainsForBands(loud, phone5, minDb: -10, maxDb: 10);
      expect(g.first, 10);
      expect(g.last, -10);
    });

    test('odd inputs do not crash', () {
      expect(gainsForBands(EqPreset.pop.curve, const []), isEmpty);
      expect(gainsForBands(EqPreset.pop.curve, const [0, -5]), [0, 0]);
    });

    test('every preset has one gain per octave band', () {
      for (final p in EqPreset.values) {
        expect(p.gains.length, kOctaveBands.length, reason: p.name);
        expect(p.gains.every((g) => g.abs() <= kEqMaxDb), isTrue);
      }
    });
  });

  group('editing', () {
    test('editing a preset band creates the custom curve', () {
      final s = const EqSettings(enabled: true)
          .selectPreset(EqPreset.rock)
          .setBand(phone5, 2, 4);
      expect(s.selection, const CustomSelection());
      final g = gainsForBands(s.curve, phone5);
      expect(g[2], 4);
      // the other bands keep the preset's values
      expect(g[0], gainsForBands(EqPreset.rock.curve, phone5)[0]);
      // the preset itself never changes
      expect(s.selectPreset(EqPreset.rock).curve, EqPreset.rock.curve);
    });

    test('editing a selected profile updates that profile', () {
      var s = const EqSettings().saveProfile('Car', id: 'a');
      s = s.setBand(phone5, 0, 7);
      expect(s.selection, const ProfileSelection('a'));
      expect(gainsForBands(s.profiles.single.curve, phone5)[0], 7);
      expect(s.custom, isEmpty);
    });

    test('out of range band index is ignored', () {
      const s = EqSettings();
      expect(identical(s.setBand(phone5, 9, 3), s), isTrue);
    });

    test('profile create, rename, select and delete', () {
      var s = const EqSettings().selectPreset(EqPreset.vocal);
      s = s.saveProfile('  Head\nphones  ', id: 'p1');
      expect(s.profiles.single.name, 'Head phones');
      expect(s.selection, const ProfileSelection('p1'));
      expect(s.curve, EqPreset.vocal.curve);
      s = s.saveProfile('Car', id: 'p2').renameProfile('p1', 'Studio');
      expect(s.profiles.map((p) => p.name), ['Studio', 'Car']);
      expect(
        s.saveProfile('   ', id: 'x').profiles.length,
        2,
      ); // empty name refused
      s = s.selectProfile('p1');
      expect(s.selectedProfile?.name, 'Studio');
      expect(identical(s.selectProfile('missing'), s), isTrue);
      // Deleting the profile in use keeps its sound as the custom curve.
      final d = s.deleteProfile('p1');
      expect(d.profiles.map((p) => p.id), ['p2']);
      expect(d.selection, const CustomSelection());
      expect(d.curve, EqPreset.vocal.curve);
      // Deleting another one does not change the selection.
      expect(s.deleteProfile('p2').selection, const ProfileSelection('p1'));
    });

    test('long names are cut at 40 characters', () {
      expect(cleanProfileName('x' * 60).length, 40);
    });

    test('reset keeps profiles and the switch', () {
      final s = const EqSettings(
        enabled: true,
        bassBoost: 0.5,
        preampDb: -3,
      ).saveProfile('Mine', id: 'm').reset();
      expect(s.enabled, isTrue);
      expect(s.profiles.single.id, 'm');
      expect(s.bassBoost, 0);
      expect(s.preampDb, 0);
      expect(s.selection, const PresetSelection(EqPreset.flat));
    });

    test('values are clamped', () {
      final s = const EqSettings().copyWith(
        preampDb: 99,
        bassBoost: -1,
        surroundStrength: 3,
      );
      expect(s.preampDb, kEqPreampMaxDb);
      expect(s.bassBoost, 0);
      expect(s.surroundStrength, 1);
    });

    test('neutral when off or flat', () {
      expect(const EqSettings().isNeutral, isTrue);
      expect(const EqSettings(enabled: true).isNeutral, isTrue);
      expect(
        const EqSettings(enabled: true).selectPreset(EqPreset.pop).isNeutral,
        isFalse,
      );
      expect(
        const EqSettings(enabled: true, surround: true).isNeutral,
        isFalse,
      );
    });
  });

  group('storage', () {
    test('round trip', () {
      final s = const EqSettings(enabled: true)
          .selectPreset(EqPreset.jazz)
          .setBand(phone5, 1, -2.5)
          .saveProfile('Night', id: 'n')
          .copyWith(
            preampDb: -4.5,
            bassBoost: 0.3,
            surround: true,
            surroundStrength: 0.7,
          );
      final back = EqSettings.decode(s.encode());
      expect(back.enabled, isTrue);
      expect(back.selection, const ProfileSelection('n'));
      expect(back.profiles.single.name, 'Night');
      expect(back.curve, s.curve);
      expect(back.custom, s.custom);
      expect(back.preampDb, -4.5);
      expect(back.bassBoost, 0.3);
      expect(back.surround, isTrue);
      expect(back.surroundStrength, 0.7);
    });

    test('damaged or missing data falls back to defaults', () {
      for (final raw in [null, '', 'not json', '[]', '{"on": "yes"}']) {
        final s = EqSettings.decode(raw);
        expect(s.enabled, isFalse, reason: '$raw');
        expect(s.selection, const PresetSelection(EqPreset.flat));
      }
    });

    test('bad entries are skipped, duplicates dropped', () {
      final s = EqSettings.decode(
        jsonEncode({
          'on': true,
          'sel': 'preset:doesNotExist',
          'custom': [
            [100, 3],
            ['x', 1],
            [-5, 2],
            [1000],
            [2000, 99],
          ],
          'profiles': [
            {
              'id': 'a',
              'name': 'A',
              'curve': [
                [60, 1],
              ],
            },
            {'id': 'a', 'name': 'dup', 'curve': []},
            {'name': 'no id'},
            'junk',
          ],
          'pre': 'loud',
          'bass': double.maxFinite,
        }),
      );
      expect(s.selection, const PresetSelection(EqPreset.flat));
      expect(s.custom, const [EqPoint(100, 3), EqPoint(2000, kEqMaxDb)]);
      expect(s.profiles.map((p) => p.name), ['A']);
      expect(s.preampDb, 0);
      expect(s.bassBoost, 1);
    });

    test('a selected profile that is gone falls back to custom', () {
      final s = EqSettings.decode(
        jsonEncode({
          'sel': 'profile:gone',
          'custom': [
            [1000, 2],
          ],
        }),
      );
      expect(s.selection, const CustomSelection());
      expect(s.curve, const [EqPoint(1000, 2)]);
    });
  });

  group('mpv filter', () {
    test('off or flat means no filter', () {
      expect(mpvAudioFilter(const EqSettings()), '');
      expect(mpvAudioFilter(const EqSettings(enabled: true)), '');
      expect(
        mpvAudioFilter(
          const EqSettings(enabled: false).selectPreset(EqPreset.rock),
        ),
        '',
      );
    });

    test('bands and bass boost become equalizer filters in planar float', () {
      final s = const EqSettings(
        enabled: true,
        bassBoost: 0.5,
      ).selectPreset(EqPreset.bassBoost);
      final af = mpvAudioFilter(s);
      expect(af, startsWith('format=floatp,lavfi=['));
      expect(af, endsWith(']'));
      expect(af, contains('equalizer=f=31:t=o:w=1:g='));
      expect(af, contains('equalizer=f=60:t=o:w=2:g=5'));
      expect(af, isNot(contains('f=16000'))); // 0 dB bands are left out
      // Only filters the media_kit libmpv build has.
      final graph = af.substring(af.indexOf('[') + 1, af.length - 1);
      final names = graph.split(',').map((f) => f.split('=').first).toSet();
      expect(names, {'equalizer'});
    });

    test('pre-amp is not in the filter (it goes through the volume)', () {
      final s = const EqSettings(enabled: true, preampDb: -6);
      expect(mpvAudioFilter(s), '');
    });
  });
}
