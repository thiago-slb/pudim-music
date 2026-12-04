// Queue power tools: drag to reorder (across "Next in queue" / "Next from"), remove, clear and
// undo, as pure rules and on the real player (preload, shuffle, repeat, saved state).
import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/api/models.dart';
import 'package:pudim_music/audio/player.dart';
import 'package:pudim_music/audio/queue_edit.dart';

import 'support/fake_player.dart';

List<String> ids(QueueState s) => [for (final t in s.queue) t.id];
List<String> idsOf(List<Item> l) => [for (final t in l) t.id];

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  // c0 playing, then queued a b, then context c1..c4
  final base = QueueState(
    queue: [
      track('c0'),
      track('a'),
      track('b'),
      track('c1'),
      track('c2'),
      track('c3'),
      track('c4'),
    ],
    index: 0,
    manualCount: 2,
  );

  group('move rules', () {
    test('within the context list', () {
      final r = moveInQueue(base, const [], 6, 3);
      expect(ids(r.state), ['c0', 'a', 'b', 'c4', 'c1', 'c2', 'c3']);
      expect(r.state.manualCount, 2);
    });

    test('within the queued songs', () {
      final r = moveInQueue(base, const [], 2, 1);
      expect(ids(r.state), ['c0', 'b', 'a', 'c1', 'c2', 'c3', 'c4']);
      expect(r.state.manualCount, 2);
    });

    test('a context track dropped into "Next in queue" becomes queued', () {
      final r = moveInQueue(base, const [], 5, 1);
      expect(ids(r.state), ['c0', 'c3', 'a', 'b', 'c1', 'c2', 'c4']);
      expect(r.state.manualNext.map((t) => t.id), ['c3', 'a', 'b']);
    });

    test('a queued song dropped among the context tracks joins the list', () {
      final r = moveInQueue(base, const [], 1, 5);
      expect(ids(r.state), ['c0', 'b', 'c1', 'c2', 'c3', 'a', 'c4']);
      expect(r.state.manualNext.map((t) => t.id), ['b']);
      expect(r.state.contextNext.first.id, 'c1');
    });

    test('on the boundary the section decides', () {
      // c1 right after b: the end of "Next in queue" or the start of "Next from".
      final toQueue = moveInQueue(base, const [], 3, 3, manual: true);
      expect(ids(toQueue.state), ids(base));
      expect(toQueue.state.manualCount, 3);
      final toList = moveInQueue(base, const [], 2, 2, manual: false);
      expect(toList.state.manualCount, 1);
      expect(toList.state.contextNext.first.id, 'b');
      // Without a choice the track keeps its section.
      expect(moveInQueue(base, const [], 3, 3).state, same(base));
    });

    test(
      'with nothing queued, dropping right after the current one queues it',
      () {
        final st = base.copyWith(
          queue: [track('c0'), track('c1'), track('c2'), track('c3')],
          manualCount: 0,
        );
        final r = moveInQueue(st, const [], 3, 1, manual: true);
        expect(ids(r.state), ['c0', 'c3', 'c1', 'c2']);
        expect(r.state.manualCount, 1);
      },
    );

    test(
      'the current and earlier tracks do not move, nothing goes before them',
      () {
        final st = base.copyWith(index: 2, manualCount: 0);
        expect(moveInQueue(st, const [], 2, 5).state, same(st));
        expect(moveInQueue(st, const [], 0, 5).state, same(st));
        final r = moveInQueue(st, const [], 6, 0);
        expect(ids(r.state), ['c0', 'a', 'b', 'c4', 'c1', 'c2', 'c3']);
        expect(r.state.index, 2);
      },
    );

    test('with shuffle on, a queued song moved into the list also gets an unshuffled place', () {
      final st = base.copyWith(shuffle: true);
      final un = [base.queue[0], ...base.queue.skip(3)]; // c0 c1 c2 c3 c4
      final r = moveInQueue(st, un, 1, 4); // a after c2
      expect(idsOf(r.unshuffled), ['c0', 'c1', 'c2', 'a', 'c3', 'c4']);
    });
  });

  group('remove and undo rules', () {
    test('remove a context track and put it back', () {
      final r = removeFromQueue(base, const [], 4);
      expect(ids(r.state), ['c0', 'a', 'b', 'c1', 'c3', 'c4']);
      expect(r.state.manualCount, 2);
      final u = restoreRemoved(r.state, r.unshuffled, r.removed);
      expect(ids(u.state), ids(base));
      expect(u.state.manualCount, 2);
    });

    test('remove a queued song and put it back queued', () {
      final r = removeFromQueue(base, const [], 2);
      expect(r.state.manualCount, 1);
      final u = restoreRemoved(r.state, r.unshuffled, r.removed);
      expect(ids(u.state), ids(base));
      expect(u.state.manualCount, 2);
    });

    test('the current track cannot be removed', () {
      expect(removeFromQueue(base, const [], 0).removed, isEmpty);
    });

    test('undo after playback moved past the spot: comes back right after the current one', () {
      final r = removeFromQueue(base, const [], 3); // c1
      // c2 started playing meanwhile (index 3 in the new list), the queued songs played.
      final moved = r.state.copyWith(index: 3, manualCount: 0);
      final u = restoreRemoved(moved, r.unshuffled, r.removed);
      expect(ids(u.state), ['c0', 'a', 'b', 'c2', 'c1', 'c3', 'c4']);
      expect(u.state.current!.id, 'c2');
    });

    test('with shuffle on, a removed track does not come back when shuffle is turned off', () {
      final st = base.copyWith(shuffle: true);
      final un = [base.queue[0], ...base.queue.skip(3)];
      final r = removeFromQueue(st, un, 5); // c3
      expect(idsOf(r.unshuffled), ['c0', 'c1', 'c2', 'c4']);
      final u = restoreRemoved(r.state, r.unshuffled, r.removed);
      expect(idsOf(u.unshuffled), ['c0', 'c1', 'c2', 'c3', 'c4']);
    });

    test('duplicates: the exact entry removed is the one restored', () {
      final dup = track('a');
      final st = base.copyWith(
        queue: [base.queue[0], dup, track('x'), dup, track('y')],
        manualCount: 0,
      );
      final r = removeFromQueue(st, const [], 3);
      expect(ids(r.state), ['c0', 'a', 'x', 'y']);
      final u = restoreRemoved(r.state, r.unshuffled, r.removed);
      expect(ids(u.state), ['c0', 'a', 'x', 'a', 'y']);
    });
  });

  group('clear rules', () {
    test('clear everything after the current track, then undo', () {
      final r = clearUpcoming(base, const []);
      expect(ids(r.state), ['c0']);
      expect(r.state.manualCount, 0);
      expect(r.state.index, 0);
      final u = restoreRemoved(r.state, r.unshuffled, r.removed);
      expect(ids(u.state), ids(base));
      expect(u.state.manualCount, 2);
    });

    test('clear only the queued songs, then undo', () {
      final r = clearUpcoming(base, const [], queuedOnly: true);
      expect(ids(r.state), ['c0', 'c1', 'c2', 'c3', 'c4']);
      expect(r.state.manualCount, 0);
      final u = restoreRemoved(r.state, r.unshuffled, r.removed);
      expect(ids(u.state), ids(base));
      expect(u.state.manualCount, 2);
    });

    test('keeps history before the current track', () {
      final st = base.copyWith(index: 3, manualCount: 0);
      final r = clearUpcoming(st, const []);
      expect(ids(r.state), ['c0', 'a', 'b', 'c1']);
      expect(r.state.current!.id, 'c1');
    });

    test('nothing to clear: no change', () {
      final st = base.copyWith(index: 6, manualCount: 0);
      expect(clearUpcoming(st, const []).state, same(st));
      expect(
        clearUpcoming(
          base.copyWith(manualCount: 0),
          const [],
          queuedOnly: true,
        ).removed,
        isEmpty,
      );
    });

    test(
      'clear with shuffle on removes the tracks from the unshuffled order too',
      () {
        final st = base.copyWith(shuffle: true);
        final un = [base.queue[0], ...base.queue.skip(3)];
        final r = clearUpcoming(st, un);
        expect(idsOf(r.unshuffled), ['c0']);
        final u = restoreRemoved(r.state, r.unshuffled, r.removed);
        expect(idsOf(u.unshuffled), ['c0', 'c1', 'c2', 'c3', 'c4']);
      },
    );
  });

  group('on the player', () {
    late Rig r;
    setUp(() async => r = await makeRig());
    tearDown(() => r.dispose());
    final pl = tracks('p', 6);

    Future<void> play({bool shuffle = false}) async {
      await r.player.playList(pl, contextName: 'L', shuffle: shuffle);
      await r.settle();
    }

    test('moving a track to be next swaps the preloaded track', () async {
      await play();
      expect(r.audio.ids, ['p0', 'p1']);
      r.player.moveTo(4, 1);
      await r.settle();
      expect(r.audio.ids, [
        'p0',
        'p4',
      ], reason: 'gapless preload follows the move');
      r.audio.finishTrack();
      await r.settle();
      expect(r.current, 'p4');
      expect(r.ids, ['p0', 'p4', 'p1', 'p2', 'p3', 'p5']);
    });

    test('removing the next track and undoing restores the preload', () async {
      await play();
      final u = r.player.removeAt(1)!;
      await r.settle();
      expect(r.audio.ids, ['p0', 'p2']);
      expect(r.player.undo(u), isTrue);
      await r.settle();
      expect(r.ids, pl.map((t) => t.id));
      expect(r.audio.ids, ['p0', 'p1']);
    });

    test(
      'clear keeps the current track playing; undo brings everything back',
      () async {
        await play();
        r.player.addToQueue([track('a')]);
        final u = r.player.clearQueue()!;
        await r.settle();
        expect(r.ids, ['p0']);
        expect(r.current, 'p0');
        expect(r.audio.current, 'p0');
        expect(r.audio.ids, ['p0'], reason: 'nothing left to preload');
        expect(u.count, 6);
        r.player.undo(u);
        await r.settle();
        expect(r.ids, ['p0', 'a', 'p1', 'p2', 'p3', 'p4', 'p5']);
        expect(r.q.manualNext.map((t) => t.id), ['a']);
        expect(r.audio.ids, ['p0', 'a']);
      },
    );

    test('clear with repeat all preloads the current track again', () async {
      await play();
      r.player.cycleRepeat(); // all
      r.player.clearQueue();
      await r.settle();
      expect(r.q.repeat, RepeatMode.all);
      expect(r.ids, ['p0']);
      // A one-track queue on repeat all: nothing distinct to preload, the track restarts at the end.
      expect(r.audio.ids.first, 'p0');
    });

    test('undo is refused once the queue was replaced', () async {
      await play();
      final u = r.player.removeAt(2)!;
      await r.player.playList(tracks('z', 3), contextName: 'Z');
      await r.settle();
      expect(r.player.undo(u), isFalse);
      expect(r.ids, ['z0', 'z1', 'z2']);
    });

    test(
      'undo after the track ended puts the song back after the new current one',
      () async {
        await play();
        final u = r.player.removeAt(3)!; // p3
        r.audio.finishTrack(); // p1 starts
        await r.settle();
        r.audio.finishTrack(); // p2 starts
        await r.settle();
        expect(r.current, 'p2');
        expect(r.player.undo(u), isTrue);
        expect(r.ids, ['p0', 'p1', 'p2', 'p3', 'p4', 'p5']);
        expect(r.current, 'p2');
      },
    );

    test(
      'shuffle on: remove + turning shuffle off does not bring it back',
      () async {
        await play(shuffle: true);
        final victim = r.ids[3];
        r.player.removeAt(3);
        r.player.toggleShuffle(smartStep: false); // off
        expect(r.ids, isNot(contains(victim)));
        expect(r.ids.length, 5);
        expect(r.current, 'p0');
      },
    );

    test(
      'shuffle on: undo keeps the current index and shuffled order',
      () async {
        await play(shuffle: true);
        final before = List.of(r.ids);
        final u = r.player.removeAt(4)!;
        r.player.undo(u);
        expect(r.ids, before);
        expect(r.q.index, 0);
      },
    );

    test(
      'edits are saved right away (resume and cross-device start from them)',
      () async {
        await play();
        r.player.moveTo(5, 1);
        final prefs = r.box.read(prefsProviderForTest);
        final again = await makeRig(prefs: prefs);
        addTearDown(again.dispose);
        expect(again.ids, ['p0', 'p5', 'p1', 'p2', 'p3', 'p4']);
        expect(again.q.manualCount, 0);
      },
    );

    test('a moved-in queued song is saved as queued', () async {
      await play();
      r.player.moveTo(4, 1, manual: true);
      expect(r.q.manualCount, 1);
      final again = await makeRig(prefs: r.box.read(prefsProviderForTest));
      addTearDown(again.dispose);
      expect(again.q.manualNext.map((t) => t.id), ['p4']);
    });

    test('a Jam guest cannot edit the host queue', () async {
      await play();
      r.player.remote = (a, {index, items}) => true;
      expect(r.player.canEditQueue, isFalse);
      expect(r.player.removeAt(2), isNull);
      r.player.moveTo(4, 1);
      expect(r.player.clearQueue(), isNull);
      expect(r.ids, pl.map((t) => t.id));
      r.player.remote = null;
    });
  });
}
