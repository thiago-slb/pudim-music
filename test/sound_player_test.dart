// Normalization reaching the player: modes, album gain fetched once per album, live changes.
import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/audio/equalizer.dart';
import 'package:pudim_music/audio/loudness.dart';
import 'package:pudim_music/audio/sound_settings.dart';

import 'support/fake_player.dart';

double amp(double db) => pow(10, db / 20).toDouble();

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<Rig> rig() async {
    final r = await makeRig();
    r.http.itemsById['alb'] = {
      'Id': 'alb',
      'Name': 'Album',
      'Type': 'MusicAlbum',
      'NormalizationGain': -9.0,
    };
    return r;
  }

  final album = [
    track('t0', album: 'alb', gain: -3),
    track('t1', album: 'alb', gain: -5),
  ];

  test('auto: album gain when the album plays in order', () async {
    final r = await rig();
    await r.player.playList(album, contextRoute: '/album/alb');
    await r.until(() => (r.audio.volume - 0.8 * amp(-9)).abs() < 1e-6);
    expect(r.audio.volume, closeTo(0.8 * amp(-9), 1e-6));
    // fetched once for the album, not per track
    await r.player.next();
    await r.settle();
    expect(r.audio.volume, closeTo(0.8 * amp(-9), 1e-6));
    expect(r.http.requested.where((p) => p == '/Items/alb').length, 1);
    r.dispose();
  });

  test('auto: track gain from a playlist or when shuffled', () async {
    final r = await rig();
    await r.player.playList(album, contextRoute: '/playlist/p1');
    await r.settle();
    expect(r.audio.volume, closeTo(0.8 * amp(-3), 1e-6));
    expect(r.http.requested, isNot(contains('/Items/alb')));
    r.dispose();
  });

  test('switching modes applies live', () async {
    final r = await rig();
    await r.player.playList(album, contextRoute: '/playlist/p1');
    await r.settle();
    final n = r.box.read(soundProvider.notifier);
    n.setMode(NormalizationMode.album);
    await r.until(() => (r.audio.volume - 0.8 * amp(-9)).abs() < 1e-6);
    expect(r.audio.volume, closeTo(0.8 * amp(-9), 1e-6));
    n.setMode(NormalizationMode.off);
    await r.settle(50);
    expect(r.audio.volume, closeTo(0.8, 1e-6));
    n.setMode(NormalizationMode.track);
    n.setPreamp(2);
    await r.settle(50);
    expect(r.audio.volume, closeTo(0.8 * amp(-1), 1e-6));
    r.dispose();
  });

  test('unanalysed tracks use the fallback gain', () async {
    final r = await rig();
    r.box.read(soundProvider.notifier).setMode(NormalizationMode.track);
    await r.player.playList([track('x')]);
    await r.settle();
    expect(r.audio.volume, closeTo(0.8 * amp(kFallbackGainDb), 1e-6));
    r.dispose();
  });

  test('no equalizer here: its pre-amp does not touch the volume', () async {
    final r = await rig();
    final n = r.box.read(soundProvider.notifier);
    n.setMode(NormalizationMode.off);
    n.updateEq((e) => e.copyWith(enabled: true, preampDb: -6));
    await r.player.playList([track('x')]);
    await r.settle();
    expect(r.audio.volume, closeTo(0.8, 1e-6));
    expect(r.box.read(soundProvider).eq.selection, isA<PresetSelection>());
    r.dispose();
  });
}
