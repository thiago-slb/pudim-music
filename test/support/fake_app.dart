// A fake Jellyfin server and a logged-in session for screen tests: every section of the app can
// open with a few items, no network.
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pudim_music/api/jellyfin.dart';
import 'package:pudim_music/l10n/delegates.dart';
import 'package:pudim_music/l10n/l10n.dart';
import 'package:pudim_music/router.dart';
import 'package:pudim_music/state/session.dart';
import 'package:pudim_music/ui/theme.dart';
import 'package:pudim_music/ui/widgets/disk_image.dart';
import 'package:shared_preferences/shared_preferences.dart';

Map<String, dynamic> fakeItem(String id, String type, String name) => {
  'Id': id,
  'Name': name,
  'Type': type,
  'AlbumId': 'al1',
  'Album': 'Album Name',
  'ArtistItems': [
    {'Id': 'ar1', 'Name': 'Artist Name'},
  ],
  'AlbumArtists': [
    {'Id': 'ar1', 'Name': 'Artist Name'},
  ],
  'RunTimeTicks': 2000000000,
  'ProductionYear': 2024,
  'IndexNumber': 1,
  'ChildCount': 10,
  'UserData': {'IsFavorite': true, 'PlayCount': 3},
  'Overview': 'Short text about it.',
  'DateCreated': '2026-01-01T00:00:00Z',
};

final fakeItems = [
  for (var i = 0; i < 6; i++) fakeItem('t$i', 'Audio', 'Song $i'),
  fakeItem('al1', 'MusicAlbum', 'Album Name'),
  fakeItem('ar1', 'MusicArtist', 'Artist Name'),
  fakeItem('pl1', 'Playlist', 'Playlist Name'),
];

/// A 1x1 colored pixel for every cover.
const fakePng =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

/// Answers the Jellyfin calls with the items above; the extras server is left out.
class FakeServer implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions o,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final p = o.uri.path;
    if (p.contains('/Images/')) {
      return ResponseBody.fromBytes(base64Decode(fakePng), 200);
    }
    Object? body;
    final single = RegExp(r'/Items/(\w+)$').firstMatch(p);
    if (single != null) {
      body = fakeItems.firstWhere(
        (i) => i['Id'] == single.group(1),
        orElse: () => fakeItems.first,
      );
    } else if (p.contains('Lyrics')) {
      body = {
        'Lyrics': [
          {'Text': 'First line', 'Start': 0},
          {'Text': 'Second line', 'Start': 20000000},
        ],
      };
    } else if (p.endsWith('/Views')) {
      body = {
        'Items': [
          {'Id': 'v1', 'Name': 'Music', 'CollectionType': 'music'},
        ],
      };
    } else if (p.startsWith('/Users/u') && !p.contains('Items')) {
      body = {'Id': 'u', 'Name': 'Tester'};
    } else {
      body = {'Items': fakeItems, 'TotalRecordCount': fakeItems.length};
    }
    if (o.uri.host != 'jf') {
      return ResponseBody.fromString('{}', 404);
    }
    return ResponseBody.fromString(
      jsonEncode(body),
      200,
      headers: {
        Headers.contentTypeHeader: ['application/json'],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

class FakeSession extends SessionNotifier {
  @override
  Future<Session?> build() async => Session(
    Jellyfin(
      baseUrl: 'http://jf',
      deviceId: 'd',
      deviceName: 'test',
      token: 't',
      userId: 'u',
      adapter: FakeServer(),
    ),
    'Tester',
  );
}

/// Opens the app (router, fake server, logged in) on a 390x844 phone in [theme], with the
/// system text size at [textScale]. Returns the router to move between sections.
Future<GoRouter> pumpFakeApp(
  WidgetTester tester, {
  AppTheme? theme,
  double textScale = 1,
  Size size = const Size(390, 844),
}) async {
  final t = theme ?? appThemes.first;
  addTearDown(() => Pm.current = appThemes.first);
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  SharedPreferences.setMockInitialValues({'theme': t.id, 'extrasUrl': ''});
  final prefs = await SharedPreferences.getInstance();
  Pm.current = t;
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
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: buildTheme(t),
        locale: const Locale('en'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        routerConfig: router,
      ),
    ),
  );
  return router;
}

/// Goes to [section] and lets its requests to the fake server finish.
Future<void> openSection(
  WidgetTester tester,
  GoRouter router,
  String section,
) async {
  router.go(section);
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 30)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Leaves pending timers (retries, refresh) behind before the tree goes.
Future<void> closeFakeApp(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(minutes: 5));
}
