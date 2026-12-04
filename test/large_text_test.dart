// Large system text (#7): the main screens at 1x, 1.5x and 2x text, in every theme, must lay out
// without a RenderFlex overflow (text cut off or striped warning bars).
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

/// Runs [body] collecting every layout error (not only the first, as the test binding does) with
/// the widget that caused it, prefixed with [where].
Future<List<String>> collectLayoutErrors(
  String Function() where,
  Future<void> Function() body,
) async {
  final errors = <String>[];
  final old = FlutterError.onError;
  FlutterError.onError = (d) {
    final cause = RegExp(
      r'The relevant error-causing widget was:\s*\n\s*(.*)\n\s*(.*)',
    ).firstMatch(d.toString());
    errors.add(
      '${where()}: ${d.exceptionAsString().split('\n').first} @ ${cause?.group(1)} ${cause?.group(2)?.split('/lib/').last}',
    );
  };
  try {
    await body();
  } finally {
    FlutterError.onError = old;
  }
  return errors.toSet().toList();
}

class _SignedOut extends SessionNotifier {
  @override
  Future<Session?> build() async => null;
}

/// Phone shell bits around a page: mini player above the tabs.
Widget _shell() => Scaffold(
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
);

void main() {
  for (final scale in const [1.0, 1.5, 2.0]) {
    for (final t in appThemes) {
      testWidgets('player screens fit at ${scale}x text in ${t.id}', (
        tester,
      ) async {
        var at = '';
        final errors = await collectLayoutErrors(() => at, () async {
          for (final (name, page) in [
            ('now playing', const NowPlayingPage()),
            ('queue', const QueuePage()),
            ('lyrics', const LyricsFullPage()),
            ('mini player and tabs', _shell()),
          ]) {
            at = name;
            await pumpWithPlayer(tester, page, theme: t, textScale: scale);
          }
          await closePlayerScreen(tester);
        });
        expect(errors, isEmpty);
      });

      testWidgets('login fits at ${scale}x text in ${t.id}', (tester) async {
        addTearDown(() => Pm.current = appThemes.first);
        Pm.current = t;
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        tester.platformDispatcher.textScaleFactorTestValue = scale;
        addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
        SharedPreferences.setMockInitialValues({'extrasUrl': ''});
        final prefs = await SharedPreferences.getInstance();
        final errors = await collectLayoutErrors(() => 'login', () async {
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
          await tester.pumpWidget(const SizedBox());
          await tester.pump(const Duration(seconds: 10));
        });
        expect(errors, isEmpty);
      });

      testWidgets('main screens fit at ${scale}x text in ${t.id}', (
        tester,
      ) async {
        final router = await pumpFakeApp(tester, theme: t, textScale: scale);
        var at = '';
        final errors = await collectLayoutErrors(() => at, () async {
          for (final s in _sections) {
            at = s;
            await openSection(tester, router, s);
          }
          await closeFakeApp(tester);
        });
        expect(errors, isEmpty);
      });
    }
  }
}
