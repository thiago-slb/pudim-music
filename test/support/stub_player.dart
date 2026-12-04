// A player that only holds a queue (no audio engine) and records what the screens ask of it, to
// pump the player screens (Now Playing, queue, mini player) in widget tests.
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:just_audio_platform_interface/just_audio_platform_interface.dart';
import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:pudim_music/api/jellyfin.dart';
import 'package:pudim_music/api/models.dart';
import 'package:pudim_music/audio/fx/music_fx.dart';
import 'package:pudim_music/audio/player.dart';
import 'package:pudim_music/audio/queue_edit.dart';
import 'package:pudim_music/l10n/delegates.dart';
import 'package:pudim_music/l10n/l10n.dart';
import 'package:pudim_music/state/session.dart';
import 'package:pudim_music/ui/theme.dart';
import 'package:pudim_music/ui/widgets/disk_image.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'fake_app.dart';
import 'fake_player.dart';

class StubPlayer extends PlayerController {
  final QueueState initial;
  StubPlayer(this.initial);

  /// Calls received, e.g. 'togglePlay', 'seek 0:01:33', 'moveTo 3 2'.
  final calls = <String>[];

  @override
  QueueState build() => initial;
  @override
  bool get canEditQueue => true;
  @override
  Duration get position => const Duration(seconds: 83);
  @override
  Future<void> seek(Duration d) async => calls.add('seek ${d.inSeconds}');
  @override
  Future<void> togglePlay() async {
    calls.add('togglePlay');
    state = state.copyWith(playing: !state.playing);
  }

  @override
  Future<void> next() async => calls.add('next');
  @override
  Future<void> previous() async => calls.add('previous');
  @override
  Future<void> jumpTo(int queueIndex) async => calls.add('jumpTo $queueIndex');
  @override
  void toggleShuffle({bool smartStep = true}) {
    calls.add('toggleShuffle');
    state = state.copyWith(shuffle: !state.shuffle);
  }

  @override
  void cycleRepeat() {
    calls.add('cycleRepeat');
    state = state.copyWith(
      repeat: RepeatMode.values[(state.repeat.index + 1) % 3],
    );
  }

  @override
  void moveTo(int from, int to, {bool? manual}) =>
      calls.add('moveTo $from $to');
  @override
  QueueUndo? removeAt(int queueIndex) {
    calls.add('removeAt $queueIndex');
    return null;
  }
}

/// Eight songs of 3:45, the third playing, one queued by hand.
QueueState stubQueue({bool playing = true}) => QueueState(
  queue: [
    for (var i = 0; i < 8; i++)
      Item(
        id: 't$i',
        name: 'Song $i',
        kind: ItemKind.track,
        artists: const [NameId('ar1', 'Artist Name')],
        duration: const Duration(minutes: 3, seconds: 45),
      ),
  ],
  index: 2,
  manualCount: 1,
  contextName: 'Album Name',
  playing: playing,
);

class _StubFx extends MusicFx {
  @override
  FxStatus build() => const FxStatus();
}

/// Pumps [home] on a 390x844 phone in [theme] with a [StubPlayer] at 1:23 of 3:45.
Future<StubPlayer> pumpWithPlayer(
  WidgetTester tester,
  Widget home, {
  AppTheme? theme,
  double textScale = 1,
  QueueState? state,
  Size size = const Size(390, 844),
}) async {
  final t = theme ?? appThemes.first;
  addTearDown(() => Pm.current = appThemes.first);
  Pm.current = t;
  SharedPreferences.setMockInitialValues({'extrasUrl': ''});
  final prefs = await SharedPreferences.getInstance();
  JustAudioPlatform.instance = FakeJustAudio();
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  tester.platformDispatcher.textScaleFactorTestValue = textScale;
  addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
  DiskImage.adapter = FakeServer();
  final player = StubPlayer(state ?? stubQueue());
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        prefsProvider.overrideWithValue(prefs),
        apiProvider.overrideWithValue(
          Jellyfin(
            baseUrl: 'http://jf',
            deviceId: 'd',
            deviceName: 'test',
            token: 't',
            userId: 'u',
            adapter: FakeServer(),
          ),
        ),
        playerProvider.overrideWith(() => player),
        positionProvider.overrideWith(
          (ref) => Stream.value(const Duration(seconds: 83)),
        ),
        durationProvider.overrideWith(
          (ref) => Stream.value(const Duration(minutes: 3, seconds: 45)),
        ),
        musicFxProvider.overrideWith(_StubFx.new),
      ],
      child: MaterialApp(
        theme: buildTheme(t),
        locale: const Locale('en'),
        localizationsDelegates: appLocalizationsDelegates,
        supportedLocales: L10n.supportedLocales,
        home: home,
      ),
    ),
  );
  for (var i = 0; i < 6; i++) {
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 20)),
    );
    await tester.pump(const Duration(milliseconds: 100));
  }
  return player;
}

/// Leaves timers and animations behind before the tree goes.
Future<void> closePlayerScreen(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump(const Duration(minutes: 1));
}
