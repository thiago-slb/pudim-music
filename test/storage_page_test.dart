import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pudim_music/api/models.dart';
import 'package:pudim_music/features/settings/storage_page.dart';
import 'package:pudim_music/l10n/delegates.dart';
import 'package:pudim_music/l10n/l10n.dart';
import 'package:pudim_music/state/offline.dart';
import 'package:pudim_music/state/session.dart';
import 'package:pudim_music/state/storage.dart';
import 'package:pudim_music/ui/theme.dart';
import 'package:shared_preferences/shared_preferences.dart';

Item _t(String id) => Item(id: id, name: 'Song $id', kind: ItemKind.track);

const _gb = 1024 * 1024 * 1024;
const _mb = 1024 * 1024;

/// Offline state from fixed data; records what the page asks for.
class _FakeOffline extends OfflineNotifier {
  final calls = <String>[];

  @override
  OfflineState build() => OfflineState(
    tracks: {
      for (final id in ['a', 'b', 'c']) id: _t(id),
    },
    collections: {
      'liked': const OfflineCollection('liked', '', null, ['a', 'b']),
      'alb': const OfflineCollection('alb', 'Big Album', null, ['b', 'c']),
      OfflineNotifier.loose: const OfflineCollection(
        OfflineNotifier.loose,
        '',
        null,
        ['c'],
      ),
    },
    // b was downloaded at 128 kbps, the others are originals.
    files: {'a': 'a.mp3', 'b': 'b.q128.aac', 'c': 'c.flac'},
  );

  @override
  Future<void> removeCollection(String id, {Duration? undoFor}) async =>
      calls.add('remove $id ${undoFor != null}');

  @override
  Future<void> undoRemove(String id) async => calls.add('undo $id');

  @override
  Future<void> clearAll() async => calls.add('clear');

  @override
  Future<int> redownloadOtherQuality() async {
    calls.add('redo');
    return 1;
  }
}

StorageReport _report(OfflineState st) => StorageReport(
  downloadBytes: (1.5 * _gb).round(),
  trackCount: 3,
  freeBytes: 20 * _gb,
  imageCacheBytes: 120 * _mb,
  pageCacheBytes: 3 * _mb,
  collections: collectionUsage(st, {
    'a.mp3': 100 * _mb,
    'b.q128.aac': 50 * _mb,
    'c.flac': 900 * _mb,
  }),
);

void main() {
  late _FakeOffline fake;

  Future<void> pump(WidgetTester tester, {StorageReport? report}) async {
    tester.view.physicalSize = const Size(1200, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    fake = _FakeOffline();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          prefsProvider.overrideWithValue(prefs),
          offlineProvider.overrideWith(() => fake),
          storageReportProvider.overrideWith(
            (ref) async => report ?? _report(ref.read(offlineProvider)),
          ),
        ],
        child: MaterialApp(
          theme: buildTheme(),
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: const Scaffold(body: StoragePage()),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets('shows totals, free space, caches and collections by size', (
    tester,
  ) async {
    await pump(tester);
    expect(find.text('Storage'), findsOneWidget);
    expect(find.text('1.5 GB'), findsWidgets);
    expect(find.text('20 GB'), findsOneWidget);
    expect(find.text('Free on this device'), findsOneWidget);
    expect(
      find.text('120 MB · Covers kept so pages open faster'),
      findsOneWidget,
    );
    // Big Album (950 MB) before Downloaded one by one (900 MB) before Liked Songs (150 MB).
    final album = tester.getTopLeft(find.text('Big Album')).dy;
    final loose = tester.getTopLeft(find.text('Downloaded one by one')).dy;
    final liked = tester.getTopLeft(find.text('Liked Songs')).dy;
    expect(album < loose && loose < liked, isTrue);
    expect(find.text('2 songs · 950 MB'), findsOneWidget);
    // Original quality: b (128 kbps) is offered for re-download.
    expect(
      find.text('1 song was downloaded in another quality'),
      findsOneWidget,
    );
    await tester.tap(find.text('Re-download'));
    await tester.pump();
    expect(fake.calls, ['redo']);
  });

  testWidgets(
    'removing one asks first, frees only unshared tracks and can be undone',
    (tester) async {
      await pump(tester);
      await tester.tap(find.byTooltip('Remove from device').first);
      await tester.pumpAndSettle();
      expect(find.text('Remove “Big Album” from this device?'), findsOneWidget);
      // b is also in Liked Songs; c is also downloaded one by one: nothing is freed alone.
      expect(find.textContaining('Frees 0 B'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(fake.calls, isEmpty);

      await tester.tap(find.byTooltip('Remove from device').first);
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Remove'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(fake.calls, ['remove alb true']);
      expect(find.text('“Big Album” removed from device'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await tester.pump();
      expect(fake.calls.last, 'undo alb');
      await tester.pumpAndSettle(const Duration(seconds: 7));
    },
  );

  testWidgets('remove all says it cannot be undone', (tester) async {
    await pump(tester);
    await tester.tap(find.text('Remove all downloads'));
    await tester.pumpAndSettle();
    expect(find.textContaining("can't be undone"), findsOneWidget);
    expect(find.textContaining('3 songs (1.5 GB)'), findsOneWidget);
    await tester.tap(find.text('Remove all'));
    await tester.pumpAndSettle();
    expect(fake.calls, ['clear']);
    await tester.pumpAndSettle(const Duration(seconds: 3));
  });

  testWidgets('quality subtitle shows the size of an hour', (tester) async {
    await pump(tester);
    expect(find.textContaining("server's original file"), findsOneWidget);
    await tester.tap(find.text('Original'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('AAC 128 kbps').last);
    await tester.pumpAndSettle();
    expect(
      find.text('Converted to AAC: about 55 MB per hour of music'),
      findsOneWidget,
    );
    await tester.pumpAndSettle(const Duration(seconds: 3));
  });

  testWidgets('low storage warns and nothing downloaded says so', (
    tester,
  ) async {
    await pump(tester, report: const StorageReport(freeBytes: 100 * _mb));
    expect(find.textContaining('Low storage'), findsOneWidget);
    expect(find.textContaining('Nothing downloaded yet'), findsOneWidget);
    expect(find.text('Remove all downloads'), findsNothing);
  });
}
