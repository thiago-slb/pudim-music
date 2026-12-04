import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/audio/equalizer.dart';
import 'package:pudim_music/audio/loudness.dart';
import 'package:pudim_music/audio/sound_settings.dart';
import 'package:pudim_music/state/session.dart';
import 'package:shared_preferences/shared_preferences.dart';

Future<ProviderContainer> box(Map<String, Object> prefs) async {
  SharedPreferences.setMockInitialValues(prefs);
  final p = await SharedPreferences.getInstance();
  return ProviderContainer(overrides: [prefsProvider.overrideWithValue(p)]);
}

void main() {
  test('defaults: auto normalization, no pre-amp, equalizer off', () async {
    final c = await box({});
    final s = c.read(soundProvider);
    expect(s.mode, NormalizationMode.auto);
    expect(s.preampDb, 0);
    expect(s.eq.enabled, isFalse);
    c.dispose();
  });

  test(
    'the old "normalize" switch decides until the new setting exists',
    () async {
      var c = await box({'normalize': false});
      expect(c.read(soundProvider).mode, NormalizationMode.off);
      c.dispose();
      c = await box({'normalize': true});
      expect(c.read(soundProvider).mode, NormalizationMode.auto);
      c.dispose();
      c = await box({'normalize': false, SoundSettings.modeKey: 'album'});
      expect(c.read(soundProvider).mode, NormalizationMode.album);
      c.dispose();
    },
  );

  test('changes are saved and come back after a restart', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    var c = ProviderContainer(
      overrides: [prefsProvider.overrideWithValue(prefs)],
    );
    final n = c.read(soundProvider.notifier);
    n.setMode(NormalizationMode.track);
    n.setPreamp(2.5);
    n.updateEq(
      (e) => e
          .copyWith(enabled: true, bassBoost: 0.4)
          .selectPreset(EqPreset.vocal)
          .saveProfile('Car', id: 'car'),
    );
    await n.flush();
    c.dispose();

    c = ProviderContainer(overrides: [prefsProvider.overrideWithValue(prefs)]);
    final s = c.read(soundProvider);
    expect(s.mode, NormalizationMode.track);
    expect(s.preampDb, 2.5);
    expect(s.eq.enabled, isTrue);
    expect(s.eq.bassBoost, 0.4);
    expect(s.eq.selection, const ProfileSelection('car'));
    expect(s.eq.curve, EqPreset.vocal.curve);
    // the old key follows, for older builds reading the same prefs
    expect(prefs.getBool(SoundSettings.legacyKey), isTrue);
    c.dispose();
  });

  test('saving is debounced but not lost on dispose', () async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final c = ProviderContainer(
      overrides: [prefsProvider.overrideWithValue(prefs)],
    );
    c.read(soundProvider.notifier).setMode(NormalizationMode.off);
    expect(prefs.getString(SoundSettings.modeKey), isNull); // not yet
    c.dispose();
    await Future<void>.delayed(Duration.zero);
    expect(prefs.getString(SoundSettings.modeKey), 'off');
    expect(prefs.getBool(SoundSettings.legacyKey), isFalse);
  });

  test('stored values out of range are clamped', () async {
    final c = await box({SoundSettings.preampKey: 40.0});
    expect(c.read(soundProvider).preampDb, kPreampMaxDb);
    c.dispose();
  });
}
