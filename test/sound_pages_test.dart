// Settings > Sound and the equalizer page render with a device's real bands and react to taps.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pudim_music/audio/equalizer.dart';
import 'package:pudim_music/audio/loudness.dart';
import 'package:pudim_music/audio/player.dart';
import 'package:pudim_music/audio/sound_engine.dart';
import 'package:pudim_music/audio/sound_settings.dart';
import 'package:pudim_music/features/settings/equalizer_page.dart';
import 'package:pudim_music/features/settings/sound_page.dart';
import 'package:pudim_music/l10n/delegates.dart';
import 'package:pudim_music/l10n/l10n.dart';
import 'package:pudim_music/state/session.dart';
import 'package:pudim_music/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// A player that does nothing (the pages only read whether it is casting).
class _IdlePlayer extends PlayerController {
  final bool cast;
  _IdlePlayer({this.cast = false});
  @override
  QueueState build() => QueueState(castingTo: cast ? 'TV' : '');
}

const _phone = SoundCaps(
  equalizer: true,
  bands: [60, 230, 910, 3600, 14000],
  minDb: -15,
  maxDb: 15,
  bassBoost: true,
  surround: true,
  positiveGain: true,
  systemSettings: true,
);

Future<ProviderContainer> _pump(
  WidgetTester tester,
  Widget page, {
  SoundCaps caps = _phone,
  bool cast = false,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final c = ProviderContainer(
    overrides: [
      prefsProvider.overrideWithValue(prefs),
      playerProvider.overrideWith(() => _IdlePlayer(cast: cast)),
      soundCapsProvider.overrideWith((ref) async => caps),
      spatializerProvider.overrideWith(
        (ref) async => const SpatializerInfo(
          supported: true,
          available: true,
          enabled: false,
        ),
      ),
    ],
  );
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp(
        theme: buildTheme(),
        locale: const Locale('en'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: Scaffold(body: page),
      ),
    ),
  );
  await tester.pump();
  await tester.pump();
  return c;
}

Future<void> _done(WidgetTester tester, ProviderContainer c) async {
  await tester.pumpWidget(const SizedBox());
  await c.read(soundProvider.notifier).flush();
  c.dispose();
  await tester.pump(const Duration(seconds: 1));
}

void main() {
  setUp(() {
    final b = TestWidgetsFlutterBinding.ensureInitialized();
    b.platformDispatcher.views.first.physicalSize = const Size(400, 2600);
    b.platformDispatcher.views.first.devicePixelRatio = 1;
  });

  testWidgets('sound page: modes, pre-amp, equalizer row, system rows', (
    tester,
  ) async {
    final c = await _pump(tester, const SoundPage());
    expect(find.text('Sound'), findsOneWidget);
    expect(find.text('Auto'), findsOneWidget);
    await tester.tap(find.text('Album'));
    await tester.pump();
    expect(c.read(soundProvider).mode, NormalizationMode.album);
    expect(
      find.text(
        'Albums match each other, and each keeps its own quiet and loud moments.',
      ),
      findsOneWidget,
    );
    expect(find.text('Equalizer'), findsWidgets);
    expect(find.text('Spatial audio'), findsOneWidget);
    expect(find.text('Off in system settings'), findsOneWidget);
    expect(find.text('System sound settings'), findsOneWidget);
    // Turning normalization off greys out the pre-amp.
    await tester.tap(find.text('Off').first);
    await tester.pump();
    expect(c.read(soundProvider).mode, NormalizationMode.off);
    await _done(tester, c);
  });

  testWidgets('no equalizer: an explanation instead of the controls', (
    tester,
  ) async {
    final c = await _pump(tester, const SoundPage(), caps: SoundCaps.none);
    expect(
      find.text("The equalizer isn't available on this device."),
      findsOneWidget,
    );
    expect(find.text('System sound settings'), findsNothing);
    await _done(tester, c);
  });

  testWidgets('casting shows the note', (tester) async {
    final c = await _pump(tester, const SoundPage(), cast: true);
    expect(find.textContaining('While casting'), findsOneWidget);
    await _done(tester, c);
  });

  testWidgets('equalizer page: switch, presets, device bands, extras', (
    tester,
  ) async {
    final c = await _pump(tester, const EqualizerPage());
    // one vertical slider per device band + pre-amp + bass boost
    expect(find.byType(Slider), findsNWidgets(5 + 2));
    for (final f in ['60', '230', '910', '3.6k', '14k']) {
      expect(find.text(f), findsOneWidget, reason: f);
    }
    expect(c.read(soundProvider).eq.enabled, isFalse);
    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    expect(c.read(soundProvider).eq.enabled, isTrue);
    await tester.tap(find.text('Rock'));
    await tester.pump();
    expect(
      c.read(soundProvider).eq.selection,
      const PresetSelection(EqPreset.rock),
    );
    // Rock boosts bands above 0 dB: the clipping hint offers a fix.
    expect(find.text('Fix'), findsOneWidget);
    await tester.tap(find.text('Fix'));
    await tester.pump();
    expect(c.read(soundProvider).eq.preampDb, lessThan(0));
    // Surround reveals its strength slider.
    expect(find.text('Surround'), findsOneWidget);
    await tester.tap(find.byType(Switch).last);
    await tester.pump();
    expect(c.read(soundProvider).eq.surround, isTrue);
    expect(find.text('Strength'), findsOneWidget);
    await _done(tester, c);
  });

  testWidgets('equalizer page: save, rename and delete a profile', (
    tester,
  ) async {
    final c = await _pump(tester, const EqualizerPage());
    await tester.tap(find.byType(Switch).first);
    await tester.pump();
    await tester.tap(find.text('Save as profile'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Car');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    var eq = c.read(soundProvider).eq;
    expect(eq.profiles.single.name, 'Car');
    expect(eq.selectedProfile?.name, 'Car');
    await tester.tap(find.text('Rename'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'Car stereo');
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(c.read(soundProvider).eq.profiles.single.name, 'Car stereo');
    await tester.tap(find.text('Delete'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    eq = c.read(soundProvider).eq;
    expect(eq.profiles, isEmpty);
    expect(eq.selection, const CustomSelection());
    await _done(tester, c);
  });
}
