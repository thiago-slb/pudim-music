// Queue screen and long track pages on the real player (fake audio engine): rows are built lazily
// (thousands of tracks), and the queue can be reordered by dragging, swiped away with Undo and
// cleared with Undo.
import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pudim_music/features/playlist/playlist_page.dart';
import 'package:pudim_music/l10n/delegates.dart';
import 'package:pudim_music/l10n/l10n.dart';
import 'package:pudim_music/ui/shell/right_panel.dart';
import 'package:pudim_music/ui/theme.dart';
import 'package:pudim_music/ui/widgets/disk_image.dart';
import 'package:pudim_music/ui/widgets/track_table.dart';

import 'support/fake_player.dart';

const _png =
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';

/// Every cover is a 1x1 picture.
class _NoImages implements HttpClientAdapter {
  @override
  Future<ResponseBody> fetch(
    RequestOptions o,
    Stream<Uint8List>? body,
    Future<void>? cancel,
  ) async => ResponseBody.fromBytes(base64Decode(_png), 200);
  @override
  void close({bool force = false}) {}
}

void main() {
  late Rig r;

  Future<void> setUpRig(WidgetTester tester, Size size) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    DiskImage.adapter = _NoImages();
    r = (await tester.runAsync(makeRig))!;
  }

  Future<void> pumpApp(WidgetTester tester, Widget home) async {
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: r.box,
        child: MaterialApp(
          theme: buildTheme(),
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: Scaffold(body: home),
        ),
      ),
    );
    await tester.pump();
  }

  Future<void> play(WidgetTester tester, int n, {int queued = 0}) async {
    await tester.runAsync(() async {
      await r.player.playList(tracks('p', n), contextName: 'Mix');
      if (queued > 0) r.player.addToQueue(tracks('a', queued));
      await r.settle();
    });
  }

  Future<void> tearDownRig(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox());
    await tester.pump(
      const Duration(minutes: 1),
    ); // snack bars, scroll bar fade
    await tester.runAsync(() async => r.dispose());
  }

  /// Lets animations finish (pumpAndSettle would wait forever on the playing equalizer).
  Future<void> settle(WidgetTester tester) async {
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }

  ScrollPosition mainScroll(WidgetTester tester) =>
      tester.state<ScrollableState>(find.byType(Scrollable).first).position;

  group('lazy lists', () {
    for (final size in const [Size(390, 844), Size(1280, 800)]) {
      final label = size.width < 700 ? 'phone' : 'desktop';
      testWidgets('5000 liked songs build only the rows on screen ($label)', (
        tester,
      ) async {
        await setUpRig(tester, size);
        final liked = tracks('t', 5000);
        await pumpApp(
          tester,
          TracksPage(
            title: 'Liked Songs',
            type: 'Playlist',
            cover: const SizedBox(width: 232, height: 232),
            owner: 'me',
            tracks: liked,
            route: '/collection/tracks',
          ),
        );
        expect(find.byType(TrackRow), findsWidgets);
        expect(
          find.byType(TrackRow).evaluate().length,
          lessThan(40),
          reason: 'rows are built as they scroll into view',
        );
        // Straight to the end: the last track is there, still with few rows built.
        final pos = mainScroll(tester);
        for (var i = 0; i < 5 && pos.pixels < pos.maxScrollExtent; i++) {
          pos.jumpTo(pos.maxScrollExtent);
          await tester.pump();
        }
        expect(find.text('Song t4999'), findsOneWidget);
        expect(find.byType(TrackRow).evaluate().length, lessThan(40));
        // Tapping a row far down plays the list from it.
        await tester.tap(find.text('Song t4999'));
        await tester.pump();
        if (label == 'desktop') {
          await tester.pump(const Duration(milliseconds: 50));
          await tester.tap(find.text('Song t4999'));
          await tester.pump();
        }
        await tester.runAsync(() => r.settle());
        expect(r.current, 't4999');
        expect(r.q.contextName, 'Liked Songs');
        await tearDownRig(tester);
      });
    }

    testWidgets('a 3000-track queue is lazy and goes past the old 200 cap', (
      tester,
    ) async {
      await setUpRig(tester, const Size(1280, 800));
      await play(tester, 3000);
      await pumpApp(tester, const QueueView());
      expect(find.byType(TrackRow).evaluate().length, lessThan(40));
      mainScroll(tester).jumpTo(260 * 56.0);
      await tester.pump();
      final shown = [
        for (final e in find.byType(TrackRow).evaluate())
          (e.widget as TrackRow).number,
      ];
      expect(shown.any((n) => n > 220), isTrue, reason: 'no 200 cap');
      expect(shown.length, lessThan(40));
      await tearDownRig(tester);
    });
  });

  group('queue editing', () {
    testWidgets('phone: drag a track by its handle to play it next', (
      tester,
    ) async {
      await setUpRig(tester, const Size(390, 844));
      await play(tester, 8);
      await pumpApp(tester, const QueueView());
      final handle = find.descendant(
        of: find.ancestor(
          of: find.text('Song p4'),
          matching: find.byType(TrackRow),
        ),
        matching: find.byIcon(Icons.drag_handle),
      );
      final from = tester.getCenter(handle);
      final to = tester.getCenter(find.text('Song p1'));
      final g = await tester.startGesture(from);
      await tester.pump(const Duration(milliseconds: 50));
      for (var i = 1; i <= 10; i++) {
        await g.moveTo(
          Offset(from.dx, from.dy + (to.dy - 20 - from.dy) * i / 10),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await settle(tester);
      expect(r.ids.take(3), ['p0', 'p4', 'p1']);
      await tearDownRig(tester);
    });

    testWidgets('phone: dragging above "Next from" makes the track queued', (
      tester,
    ) async {
      await setUpRig(tester, const Size(390, 844));
      await play(tester, 8);
      await pumpApp(tester, const QueueView());
      final handle = find.descendant(
        of: find.ancestor(
          of: find.text('Song p3'),
          matching: find.byType(TrackRow),
        ),
        matching: find.byIcon(Icons.drag_handle),
      );
      final from = tester.getCenter(handle);
      final header = tester.getTopLeft(find.text('Next from: Mix'));
      final g = await tester.startGesture(from);
      await tester.pump(const Duration(milliseconds: 50));
      for (var i = 1; i <= 12; i++) {
        await g.moveTo(
          Offset(from.dx, from.dy + (header.dy - 30 - from.dy) * i / 12),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await settle(tester);
      expect(r.q.manualNext.map((t) => t.id), ['p3']);
      expect(find.text('Next in queue'), findsOneWidget);
      await tearDownRig(tester);
    });

    testWidgets('phone: swipe removes, Undo puts it back in place', (
      tester,
    ) async {
      await setUpRig(tester, const Size(390, 844));
      await play(tester, 6);
      await pumpApp(tester, const QueueView());
      await tester.drag(find.text('Song p2'), const Offset(-500, 0));
      await settle(tester);
      expect(r.ids, ['p0', 'p1', 'p3', 'p4', 'p5']);
      expect(find.text('Removed from queue'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(r.ids, ['p0', 'p1', 'p2', 'p3', 'p4', 'p5']);
      expect(find.text('Song p2'), findsOneWidget);
      await tearDownRig(tester);
    });

    testWidgets('"Clear" empties the queued songs only, with Undo', (
      tester,
    ) async {
      await setUpRig(tester, const Size(390, 844));
      await play(tester, 4, queued: 2);
      await pumpApp(tester, const QueueView());
      expect(find.text('Next in queue'), findsOneWidget);
      await tester.tap(find.text('Clear'));
      await settle(tester);
      expect(r.ids, ['p0', 'p1', 'p2', 'p3']);
      expect(find.text('Next in queue'), findsNothing);
      expect(find.text('2 songs removed from the queue'), findsOneWidget);
      await tester.tap(find.text('Undo'));
      await settle(tester);
      expect(r.q.manualNext.map((t) => t.id), ['a0', 'a1']);
      await tearDownRig(tester);
    });

    testWidgets(
      'menu: "Clear queue" keeps the current track; save asks for a name',
      (tester) async {
        await setUpRig(tester, const Size(1280, 800));
        await play(tester, 5);
        await pumpApp(tester, const QueueView());
        await tester.tap(find.byIcon(Icons.more_horiz).first);
        await settle(tester);
        await tester.tap(find.text('Clear queue'));
        await settle(tester);
        expect(r.ids, ['p0']);
        expect(r.current, 'p0');
        expect(find.text('Song p0'), findsOneWidget);
        await tester.tap(find.text('Undo'));
        await settle(tester);
        expect(r.ids.length, 5);

        await tester.tap(find.byIcon(Icons.more_horiz).first);
        await settle(tester);
        await tester.tap(find.text('Save queue as playlist'));
        await settle(tester);
        final field = tester.widget<TextField>(find.byType(TextField));
        expect(field.controller!.text, startsWith('Queue from '));
        await tester.tap(find.text('Cancel'));
        await settle(tester);
        await tearDownRig(tester);
      },
    );

    testWidgets('desktop: drag a row with the mouse', (tester) async {
      await setUpRig(tester, const Size(1280, 800));
      await play(tester, 6);
      await pumpApp(tester, const QueueView());
      final from = tester.getCenter(find.text('Song p5'));
      final to = tester.getCenter(find.text('Song p1'));
      final g = await tester.startGesture(from, kind: PointerDeviceKind.mouse);
      for (var i = 1; i <= 10; i++) {
        await g.moveTo(
          Offset(from.dx, from.dy + (to.dy - 20 - from.dy) * i / 10),
        );
        await tester.pump(const Duration(milliseconds: 16));
      }
      await g.up();
      await settle(tester);
      expect(r.ids, ['p0', 'p5', 'p1', 'p2', 'p3', 'p4']);
      await tearDownRig(tester);
    });
  });
}
