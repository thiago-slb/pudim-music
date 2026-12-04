import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pudim_music/l10n/delegates.dart';
import 'package:pudim_music/l10n/l10n.dart';
import 'package:pudim_music/router.dart';
import 'package:pudim_music/state/session.dart';
import 'package:pudim_music/ui/theme.dart';
import 'package:pudim_music/ui/widgets/disk_image.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_app.dart';

/// Opens every section of the app on a phone, in every theme, with a fake server, and checks
/// that nothing throws. With PUDIM_SHOTS=folder it saves a PNG per section and theme, to look
/// for parts that do not follow the theme.

const _sections = [
  '/',
  '/search',
  '/library',
  '/album/al1',
  '/artist/ar1',
  '/playlist/pl1',
  '/collection/tracks',
  '/collection/offline',
  '/shows',
  '/recap',
  '/history',
  '/settings',
  '/profile',
  '/chat',
  '/queue',
  '/playing',
  '/lyrics',
];

void main() {
  final shots = Platform.environment['PUDIM_SHOTS'];
  setUpAll(() async {
    if (shots == null) return;
    Future<void> load(String family, List<String> files) async {
      final l = FontLoader(family);
      for (final f in files) {
        if (File(f).existsSync()) {
          l.addFont(
            Future.value(ByteData.sublistView(File(f).readAsBytesSync())),
          );
        }
      }
      await l.load();
    }

    const win = r'C:\Windows\Fonts';
    await load('Segoe UI', ['$win/segoeui.ttf', '$win/segoeuib.ttf']);
    await load('Consolas', ['$win/consola.ttf']);
    await load('MaterialIcons', [
      '${Platform.environment['FLUTTER_ROOT']}/bin/cache/artifacts/material_fonts/materialicons-regular.otf',
    ]);
  });

  for (final t in appThemes) {
    testWidgets('every section renders in ${t.id}', (tester) async {
      addTearDown(() => Pm.current = appThemes.first);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      SharedPreferences.setMockInitialValues({'theme': t.id, 'extrasUrl': ''});
      final prefs = await SharedPreferences.getInstance();
      Pm.current = t;
      const k = Key('shot');
      DiskImage.adapter = FakeServer();
      final container = ProviderContainer(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          sessionProvider.overrideWith(FakeSession.new),
        ],
      );
      addTearDown(container.dispose);
      await container.read(sessionProvider.future);
      final router = container.read(routerProvider);
      await tester.pumpWidget(
        UncontrolledProviderScope(
          container: container,
          child: RepaintBoundary(
            key: k,
            child: MaterialApp.router(
              debugShowCheckedModeBanner: false,
              theme: buildTheme(t),
              locale: const Locale('en'),
              localizationsDelegates: appLocalizationsDelegates,
              supportedLocales: L10n.supportedLocales,
              routerConfig: router,
            ),
          ),
        ),
      );
      final errors = <String>[];
      for (final s in _sections) {
        router.go(s);
        for (var i = 0; i < 6; i++) {
          await tester.runAsync(
            () => Future<void>.delayed(const Duration(milliseconds: 30)),
          );
          await tester.pump(const Duration(milliseconds: 100));
        }
        final e = tester.takeException();
        if (e != null) errors.add('$s: $e');
        if (shots != null) {
          await tester.runAsync(() async {
            final ro = tester.renderObject<RenderRepaintBoundary>(
              find.byKey(k),
            );
            final img = await ro.toImage();
            final png = await img.toByteData(format: ui.ImageByteFormat.png);
            final name = s == '/'
                ? 'home'
                : s.substring(1).replaceAll('/', '_');
            Directory(shots).createSync(recursive: true);
            File('$shots/sec_${t.id}_$name.png')
                .writeAsBytesSync(png!.buffer.asUint8List());
          });
        }
      }
      // Leaves pending timers (retries, refresh) behind before the tree goes.
      await tester.pumpWidget(const SizedBox());
      await tester.pump(const Duration(minutes: 5));
      expect(errors, isEmpty);
    });
  }
}
