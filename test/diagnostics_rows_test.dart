import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pudim_music/api/jellyfin.dart';
import 'package:pudim_music/diag/diag.dart';
import 'package:pudim_music/features/settings/diagnostics_rows.dart';
import 'package:pudim_music/l10n/delegates.dart';
import 'package:pudim_music/l10n/l10n.dart';
import 'package:pudim_music/state/session.dart';
import 'package:pudim_music/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _server = 'https://jellyfin-box.example.net:8920';
const _userId = '0123456789abcdef0123456789abcdef';

class _FakeSession extends SessionNotifier {
  @override
  Future<Session?> build() async => Session(
    Jellyfin(
      baseUrl: _server,
      deviceId: 'device-123',
      deviceName: 'test',
      token: 'secret-token-xyz',
      userId: _userId,
    ),
    'Marjorie',
  );
}

void main() {
  testWidgets('Copy diagnostics puts a redacted report on the clipboard', (
    tester,
  ) async {
    await Diag.reset();
    Diag.printer = null;
    Diag.w('net', 'GET $_server/Users/$_userId/Items failed for Marjorie');

    SharedPreferences.setMockInitialValues({
      'wanUrl': _server,
      'lanUrl': 'http://192.168.0.5:8096',
      'extrasUrl': '',
      'userName': 'Marjorie',
      'normalize': true,
      'qWifi': 320,
    });
    final prefs = await SharedPreferences.getInstance();

    String? copied;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
      SystemChannels.platform,
      (call) async {
        if (call.method == 'Clipboard.setData') {
          copied = (call.arguments as Map)['text'] as String?;
        }
        return null;
      },
    );
    addTearDown(
      () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
        SystemChannels.platform,
        null,
      ),
    );

    final container = ProviderContainer(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        sessionProvider.overrideWith(_FakeSession.new),
      ],
    );
    addTearDown(container.dispose);
    await container.read(sessionProvider.future);

    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: MaterialApp(
          theme: buildTheme(appThemes.first),
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(
            body: DiagnosticsRows(
              row: ({required title, subtitle, trailing, onTap}) => ListTile(
                title: Text(title),
                subtitle: subtitle == null ? null : Text(subtitle),
                trailing: trailing,
                onTap: onTap,
              ),
            ),
          ),
        ),
      ),
    );
    expect(find.text('Share diagnostics'), findsOneWidget);
    await tester.tap(find.text('Copy diagnostics'));
    for (var i = 0; i < 10 && copied == null; i++) {
      await tester.pump(const Duration(milliseconds: 50));
    }

    expect(copied, isNotNull, reason: Diag.lines().join('\n'));
    final r = copied!;
    expect(r, startsWith('Pudim diagnostics'));
    expect(r, contains('Signed in'));
    expect(r, contains('normalize=true'));
    expect(r, contains('qWifi=320'));
    expect(
      r,
      contains('GET <host>/Users/<redacted>/Items failed for <redacted>'),
    );
    for (final leak in [
      'jellyfin-box',
      '192.168.0.5',
      'Marjorie',
      _userId,
      'secret-token-xyz',
      'device-123',
    ]) {
      expect(r, isNot(contains(leak)), reason: leak);
    }
    await tester.pump(const Duration(milliseconds: 500));
    expect(find.text('Diagnostics copied'), findsOneWidget);
    // Let the snack bar go away (no timers left behind).
    await tester.pump(const Duration(seconds: 5));
  });
}
