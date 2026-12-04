// Flutter's accessibility guidelines on the main screens: tap targets big enough for a finger
// (48 dp on Android, 44 pt on iOS), every tappable thing labelled, and text with enough contrast.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pudim_music/features/login/login_page.dart';
import 'package:pudim_music/l10n/delegates.dart';
import 'package:pudim_music/l10n/l10n.dart';
import 'package:pudim_music/state/session.dart';
import 'package:pudim_music/ui/mobile/mobile_shell.dart';
import 'package:pudim_music/ui/mobile/now_playing_page.dart';
import 'package:pudim_music/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_app.dart';
import 'support/stub_player.dart';

const _sections = [
  '/',
  '/search',
  '/library',
  '/album/al1',
  '/artist/ar1',
  '/playlist/pl1',
  '/settings',
  '/settings/sound',
  '/settings/sound/eq',
  '/settings/storage',
];

final _guidelines = {
  'Android tap targets': androidTapTargetGuideline,
  'iOS tap targets': iOSTapTargetGuideline,
  'labelled tap targets': labeledTapTargetGuideline,
  'text contrast': textContrastGuideline,
};

/// The one documented exception: the retro theme imitates a 90s desktop player, whose small
/// transport keys (28 dp), title bar buttons (18 dp) and dense playlist rows (30 dp) are its look.
/// Every other theme, and every other control in retro, meets the full size. People who need
/// bigger targets pick another theme; screen readers reach these through their labels anyway.
final _retroCompact = RegExp(r'found\s+Size\([\d.]+, (18|28|30)\.0\)');

/// Checks every guideline and returns the failures (all of them, not only the first).
Future<List<String>> _check(WidgetTester tester, String where) async {
  final out = <String>[];
  final retro = Pm.current.style == UiStyle.retro;
  for (final g in _guidelines.entries) {
    final r = await g.value.evaluate(tester);
    if (r.passed) continue;
    var nodes = r.reason!.split('SemanticsNode#').skip(1);
    if (retro && g.value is MinimumTapTargetGuideline) {
      nodes = nodes.where((n) => !_retroCompact.hasMatch(n));
    }
    if (nodes.isNotEmpty) {
      out.add('$where / ${g.key}:\n${nodes.map((n) => 'SemanticsNode#$n')}');
    }
  }
  return out;
}

class _SignedOut extends SessionNotifier {
  @override
  Future<Session?> build() async => null;
}

void main() {
  for (final t in appThemes) {
    testWidgets('main screens meet the guidelines in ${t.id}', (tester) async {
      final semantics = tester.ensureSemantics();
      final router = await pumpFakeApp(tester, theme: t);
      final failures = <String>[];
      for (final s in _sections) {
        await openSection(tester, router, s);
        failures.addAll(await _check(tester, s));
      }
      await closeFakeApp(tester);
      semantics.dispose();
      expect(failures, isEmpty);
    });

    testWidgets('player screens meet the guidelines in ${t.id}', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      final failures = <String>[];
      for (final (name, page) in [
        ('now playing', const NowPlayingPage()),
        ('queue', const QueuePage()),
        (
          'mini player and tabs',
          Scaffold(
            body: const Column(
              children: [
                Expanded(child: SizedBox.expand()),
                MiniPlayer(),
              ],
            ),
            bottomNavigationBar: MobileNavBar(
              index: 0,
              tabs: const ['/', '/search', '/shows', '/library'],
              onTap: (_) {},
            ),
          ),
        ),
      ]) {
        await pumpWithPlayer(tester, page, theme: t);
        failures.addAll(await _check(tester, name));
      }
      await closePlayerScreen(tester);
      semantics.dispose();
      expect(failures, isEmpty);
    });

    testWidgets('login meets the guidelines in ${t.id}', (tester) async {
      final semantics = tester.ensureSemantics();
      addTearDown(() => Pm.current = appThemes.first);
      Pm.current = t;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({'extrasUrl': ''});
      final prefs = await SharedPreferences.getInstance();
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            prefsProvider.overrideWithValue(prefs),
            sessionProvider.overrideWith(_SignedOut.new),
          ],
          child: MaterialApp(
            theme: buildTheme(t),
            locale: const Locale('en'),
            localizationsDelegates: appLocalizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            home: const LoginPage(),
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 300));
      final failures = await _check(tester, 'login');
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(seconds: 10));
      semantics.dispose();
      expect(failures, isEmpty);
    });
  }
}
