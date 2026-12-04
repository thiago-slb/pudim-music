import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:material_ui/material_ui.dart';
import 'package:pudim_music/api/models.dart';
import 'package:pudim_music/audio/fx/music_fx.dart';
import 'package:pudim_music/audio/player.dart';
import 'package:pudim_music/features/lyrics/lyrics_data.dart';
import 'package:pudim_music/features/lyrics/scrolling_lyrics.dart';
import 'package:pudim_music/l10n/delegates.dart';
import 'package:pudim_music/l10n/l10n.dart';
import 'package:pudim_music/state/session.dart';
import 'package:pudim_music/ui/theme.dart';
import 'package:pudim_music/ui/widgets/visual_screen.dart';
import 'package:pudim_music/ui/widgets/visuals.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_player.dart';

/// A player that only holds a queue: records seeks, reports a fixed position.
class _StubPlayer extends PlayerController {
  final QueueState initial;
  final seeks = <Duration>[];
  _StubPlayer(this.initial);
  @override
  QueueState build() => initial;
  @override
  Future<void> seek(Duration d) async => seeks.add(d);
  @override
  Duration get position => const Duration(seconds: 10);
}

/// Effects engine without platform work.
class _StubFx extends MusicFx {
  @override
  FxStatus build() => const FxStatus();
}

final _song = track('t1');

Lyrics _synced(int n) => Lyrics([
  for (var i = 0; i < n; i++)
    LyricLine(
      Duration(seconds: i * 4),
      i == 3
          ? 'A very long line that keeps going and going so that it has to wrap '
                'over several rows on a narrow phone screen without being cut'
          : 'Line $i',
    ),
]);

Future<_StubPlayer> _pump(
  WidgetTester t, {
  required Size size,
  required Lyrics lyrics,
  Duration position = const Duration(seconds: 10),
  double textScale = 1,
  Widget? home,
}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  JustAudioPlatform.instance = FakeJustAudio();
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1;
  addTearDown(t.view.reset);
  final player = _StubPlayer(QueueState(queue: [_song], index: 0));
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        playerProvider.overrideWith(() => player),
        positionProvider.overrideWith((ref) => Stream.value(position)),
        lyricsProvider.overrideWith((ref, id) async => lyrics),
        musicFxProvider.overrideWith(_StubFx.new),
      ],
      child: MediaQuery(
        data: MediaQueryData(
          size: size,
          textScaler: TextScaler.linear(textScale),
        ),
        child: MaterialApp(
          theme: buildTheme(),
          locale: const Locale('en'),
          localizationsDelegates: appLocalizationsDelegates,
          supportedLocales: L10n.supportedLocales,
          home: home ?? const VisualScreen(),
        ),
      ),
    ),
  );
  // Lyrics load, the split animates in (the visual keeps ticking: no pumpAndSettle).
  for (var i = 0; i < 10; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  return player;
}

void main() {
  group('auto-follow', () {
    test('pauses while the user scrolls and resumes after the delay', () {
      var now = DateTime(2026);
      final f = LyricsFollow(
        resumeAfter: const Duration(seconds: 5),
        now: () => now,
      );
      expect(f.following, isTrue);
      f.userScroll();
      expect(f.following, isFalse);
      expect(f.resumesIn, isNull); // still touching
      now = now.add(const Duration(seconds: 30));
      expect(f.following, isFalse); // a long drag never resumes by itself
      f.userScrollEnd();
      expect(f.following, isFalse);
      expect(f.resumesIn, const Duration(seconds: 5));
      now = now.add(const Duration(seconds: 4));
      expect(f.following, isFalse);
      expect(f.resumesIn, const Duration(seconds: 1));
      now = now.add(const Duration(seconds: 1));
      expect(f.following, isTrue);
      expect(f.resumesIn, isNull);
    });

    test('scrolling again restarts the countdown; resume is immediate', () {
      var now = DateTime(2026);
      final f = LyricsFollow(now: () => now);
      f.userScroll();
      f.userScrollEnd();
      now = now.add(const Duration(seconds: 4));
      f.userScroll();
      f.userScrollEnd();
      now = now.add(const Duration(seconds: 4));
      expect(f.following, isFalse);
      f.resume();
      expect(f.following, isTrue);
      // A fling coming to rest after the resume doesn't pause it again.
      f.userScrollEnd();
      expect(f.following, isTrue);
    });
  });

  group('split', () {
    test('portrait: lyrics in the bottom half', () {
      final s = splitVisualScreen(const Size(400, 800), 0.5);
      expect(s.side, isFalse);
      expect(s.effects, const Rect.fromLTWH(0, 0, 400, 400));
      expect(s.lyrics, const Rect.fromLTWH(0, 400, 400, 400));
    });

    test('landscape: lyrics in the right half', () {
      final s = splitVisualScreen(const Size(1200, 700), 0.5);
      expect(s.side, isTrue);
      expect(s.effects, const Rect.fromLTWH(0, 0, 600, 700));
      expect(s.lyrics, const Rect.fromLTWH(600, 0, 600, 700));
    });

    test('no lyrics: the effects take everything', () {
      final s = splitVisualScreen(const Size(400, 800), 0);
      expect(s.effects, const Rect.fromLTWH(0, 0, 400, 800));
      expect(s.lyrics.height, 0);
    });

    test('a small landscape phone still splits top/bottom', () {
      expect(splitVisualScreen(const Size(560, 320), 0.5).side, isFalse);
    });
  });

  group('screen', () {
    testWidgets('portrait: effects on top, lyrics in the bottom half', (
      t,
    ) async {
      await _pump(t, size: const Size(400, 800), lyrics: _synced(20));
      final visual = t.getRect(find.byType(AmbientVisual));
      expect(visual.height, closeTo(400, 1));
      final lyrics = t.getRect(find.byType(ScrollingLyrics));
      expect(lyrics.top, greaterThanOrEqualTo(399));
      expect(find.text('Line 2'), findsOneWidget);
      expect(find.text('No lyrics for this song'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWidgets('landscape: lyrics beside the effects', (t) async {
      await _pump(t, size: const Size(1280, 720), lyrics: _synced(20));
      final visual = t.getRect(find.byType(AmbientVisual));
      expect(visual.width, closeTo(640, 1));
      expect(visual.height, 720);
      expect(t.getRect(find.byType(ScrollingLyrics)).left, greaterThan(639));
      expect(t.takeException(), isNull);
    });

    testWidgets('no lyrics: full-screen effects and a small note', (t) async {
      await _pump(t, size: const Size(400, 800), lyrics: const Lyrics([]));
      expect(find.byType(ScrollingLyrics), findsNothing);
      expect(t.getRect(find.byType(AmbientVisual)).height, 800);
      // The note shows once the controls hide.
      await t.pump(const Duration(seconds: 5));
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('No lyrics for this song'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('long lines wrap and large text scales without overflow', (
      t,
    ) async {
      await _pump(
        t,
        size: const Size(360, 700),
        lyrics: _synced(30),
        textScale: 2,
      );
      expect(t.takeException(), isNull);
      final long = find.textContaining('A very long line');
      expect(long, findsOneWidget);
      expect(t.getSize(long).height, greaterThan(60)); // wrapped, not cut
    });

    testWidgets('the effects sheet opens from the controls', (t) async {
      await _pump(t, size: const Size(400, 800), lyrics: _synced(5));
      await t.tap(find.byIcon(Icons.graphic_eq));
      await t.pump();
      await t.pump(const Duration(milliseconds: 400));
      expect(find.text('Follow the music'), findsOneWidget);
      expect(find.text('Estimated tempo'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('unsynced lyrics just scroll (no tap to seek)', (t) async {
      final p = await _pump(
        t,
        size: const Size(400, 800),
        lyrics: Lyrics([
          for (var i = 0; i < 40; i++) LyricLine(null, 'Plain $i'),
        ]),
      );
      await t.tap(find.text('Plain 1'));
      await t.pump();
      expect(p.seeks, isEmpty);
      await t.drag(
        find.text('Plain 3'),
        const Offset(0, -300),
        warnIfMissed: false,
      );
      await t.pump(const Duration(milliseconds: 500));
      expect(find.text('Back to current line'), findsNothing);
      expect(t.takeException(), isNull);
    });
  });

  group('synced lyrics', () {
    testWidgets('the current line is brought to just above the middle', (
      t,
    ) async {
      await _pump(
        t,
        size: const Size(400, 800),
        lyrics: _synced(40),
        position: const Duration(seconds: 121), // line 30
        home: const Scaffold(
          backgroundColor: Colors.black,
          body: _LyricsHost(),
        ),
      );
      final y = t.getCenter(find.text('Line 30')).dy;
      expect(y, closeTo(800 * 0.4, 60));
      expect(t.takeException(), isNull);
    });

    testWidgets('tap a line to seek; scrolling pauses follow, then resumes', (
      t,
    ) async {
      final p = await _pump(
        t,
        size: const Size(400, 800),
        lyrics: _synced(40),
        home: const Scaffold(
          backgroundColor: Colors.black,
          body: _LyricsHost(),
        ),
      );
      // Position 10 s: line 2 is current and was scrolled into view.
      expect(find.text('Line 2'), findsOneWidget);
      await t.tap(find.text('Line 4'));
      await t.pump();
      expect(p.seeks, [const Duration(seconds: 16)]);

      final button = find.text('Back to current line');
      double shown() => t
          .widget<FadeTransition>(
            find
                .ancestor(of: button, matching: find.byType(FadeTransition))
                .first,
          )
          .opacity
          .value;
      expect(shown(), 0);

      await t.drag(
        find.text('Line 5'),
        const Offset(0, -400),
        warnIfMissed: false,
      );
      await t.pump(const Duration(milliseconds: 300));
      await t.pump(const Duration(milliseconds: 300));
      expect(shown(), 1);

      // The button brings it back right away.
      await t.tap(button);
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(shown(), 0);

      // Scrolling again, then waiting: it resumes by itself.
      await t.drag(
        find.text('Line 6'),
        const Offset(0, -400),
        warnIfMissed: false,
      );
      await t.pump(const Duration(milliseconds: 300));
      await t.pump(const Duration(milliseconds: 300));
      expect(shown(), 1);
      await t.pump(const Duration(seconds: 6));
      await t.pump(const Duration(milliseconds: 300));
      expect(shown(), 0);
      expect(t.takeException(), isNull);
    });
  });
}

/// The scrolling lyrics alone, filling the screen.
class _LyricsHost extends ConsumerWidget {
  const _LyricsHost();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = ref.watch(lyricsProvider('t1')).value;
    return l == null ? const SizedBox() : ScrollingLyrics(lyrics: l);
  }
}
