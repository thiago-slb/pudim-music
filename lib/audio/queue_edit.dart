// Queue edits (move, remove, clear and their undo) as pure functions on [QueueState], so the
// rules can be tested without a player. [PlayerController] applies the results.
//
// Sections: after the current track come the songs queued by hand ("Next in queue", the first
// [QueueState.manualCount] ones) and then the rest of the list that was playing ("Next from").
// A track moved across the boundary takes the section it lands in: a context track dropped into
// "Next in queue" becomes a queued song (it plays next and survives turning shuffle off), and a
// queued song dropped among the context tracks becomes part of that list.
import 'dart:math';

import '../api/models.dart';
import 'player.dart';

/// One track taken out of the queue, with what is needed to put it back.
class QueueRemoval {
  final Item item;

  /// Queue position it had.
  final int pos;

  /// It was a queued song ("Next in queue").
  final bool manual;

  /// Position in the order before shuffling (-1 = not there).
  final int unshuffledPos;

  const QueueRemoval(this.item, this.pos, this.manual, this.unshuffledPos);
}

/// Undo of a removal or a clear. Only valid while the queue is still the one the edit left
/// ([after]): anything else that changed the list (a new album, shuffle, Jam) drops it.
class QueueUndo {
  final List<QueueRemoval> removed;
  final List<Item> after;
  const QueueUndo(this.removed, this.after);
  int get count => removed.length;
}

class QueueEditResult {
  final QueueState state;

  /// Order before shuffling (only meaningful with shuffle on).
  final List<Item> unshuffled;
  final List<QueueRemoval> removed;
  const QueueEditResult(this.state, this.unshuffled, [this.removed = const []]);
}

/// Index of [t] in [list]: the same object first, otherwise the same id.
int _find(List<Item> list, Item t) {
  final same = list.indexWhere((x) => identical(x, t));
  return same >= 0 ? same : list.indexWhere((x) => x.id == t.id);
}

/// Moves the upcoming track at [from] so that it ends up at queue position [to] (the position
/// after the move). [manual] picks the section when [to] sits right on the boundary between
/// "Next in queue" and "Next from" (null keeps the section it had); inside a section, the section
/// is the one it lands in. The current and earlier tracks cannot move, nor can anything go
/// before the current one.
QueueEditResult moveInQueue(
  QueueState st,
  List<Item> unshuffled,
  int from,
  int to, {
  bool? manual,
}) {
  final n = st.queue.length;
  if (from <= st.index || from >= n) return QueueEditResult(st, unshuffled);
  final wasManual = from <= st.index + st.manualCount;
  final mLeft = st.manualCount - (wasManual ? 1 : 0);
  final p = to.clamp(st.index + 1, n - 1);
  final boundary = st.index + 1 + mLeft;
  final nowManual = p < boundary || (p == boundary && (manual ?? wasManual));
  if (p == from && nowManual == wasManual) {
    return QueueEditResult(st, unshuffled);
  }
  final q = List<Item>.of(st.queue);
  final t = q.removeAt(from);
  q.insert(p, t);
  var un = unshuffled;
  if (st.shuffle && wasManual && !nowManual && _find(unshuffled, t) < 0) {
    // A queued song joins the list: it also has a place when shuffle is turned off (right after
    // the track that now comes before it, when that one is in the list).
    un = List<Item>.of(unshuffled);
    final before = p > 0 ? _find(un, q[p - 1]) : -1;
    un.insert(before < 0 ? un.length : before + 1, t);
  }
  return QueueEditResult(
    st.copyWith(queue: q, manualCount: mLeft + (nowManual ? 1 : 0)),
    un,
  );
}

/// Takes the upcoming track at [pos] out of the queue.
QueueEditResult removeFromQueue(QueueState st, List<Item> unshuffled, int pos) {
  if (pos <= st.index || pos >= st.queue.length) {
    return QueueEditResult(st, unshuffled);
  }
  final q = List<Item>.of(st.queue);
  final t = q.removeAt(pos);
  final manual = pos <= st.index + st.manualCount;
  var un = unshuffled;
  var uPos = -1;
  if (st.shuffle && !manual) {
    uPos = _find(unshuffled, t);
    if (uPos >= 0) un = List<Item>.of(unshuffled)..removeAt(uPos);
  }
  return QueueEditResult(
    st.copyWith(
      queue: q,
      manualCount: manual ? st.manualCount - 1 : st.manualCount,
    ),
    un,
    [QueueRemoval(t, pos, manual, uPos)],
  );
}

/// Empties what comes after the current track, which keeps playing: only the queued songs
/// ([queuedOnly]) or everything.
QueueEditResult clearUpcoming(
  QueueState st,
  List<Item> unshuffled, {
  bool queuedOnly = false,
}) {
  if (st.current == null) return QueueEditResult(st, unshuffled);
  final end = queuedOnly ? st.index + 1 + st.manualCount : st.queue.length;
  final removed = <QueueRemoval>[];
  // Unshuffled positions are taken in the list before any removal (like the queue positions).
  final gone = <int>{};
  for (var i = st.index + 1; i < min(end, st.queue.length); i++) {
    final t = st.queue[i];
    final manual = i <= st.index + st.manualCount;
    var uPos = -1;
    if (st.shuffle && !manual) {
      uPos = unshuffled.indexWhere((x) => identical(x, t));
      if (uPos < 0 || gone.contains(uPos)) {
        uPos = -1;
        for (var j = 0; j < unshuffled.length; j++) {
          if (unshuffled[j].id == t.id && !gone.contains(j)) {
            uPos = j;
            break;
          }
        }
      }
      if (uPos >= 0) gone.add(uPos);
    }
    removed.add(QueueRemoval(t, i, manual, uPos));
  }
  if (removed.isEmpty) return QueueEditResult(st, unshuffled);
  final un = gone.isEmpty
      ? unshuffled
      : [
          for (var j = 0; j < unshuffled.length; j++)
            if (!gone.contains(j)) unshuffled[j],
        ];
  final q = [
    ...st.queue.take(st.index + 1),
    ...st.queue.skip(min(end, st.queue.length)),
  ];
  return QueueEditResult(st.copyWith(queue: q, manualCount: 0), un, removed);
}

/// Puts removed tracks back where they were (in the order they were taken out of an ascending
/// list). If playback moved on meanwhile, a track whose place was already passed comes back
/// right after the current one; each one returns to its own section.
QueueEditResult restoreRemoved(
  QueueState st,
  List<Item> unshuffled,
  List<QueueRemoval> removed,
) {
  if (st.current == null || removed.isEmpty) {
    return QueueEditResult(st, unshuffled);
  }
  final q = List<Item>.of(st.queue);
  var m = st.manualCount;
  var un = unshuffled;
  // Undo of several (a clear): their positions were taken from the list before any of them left,
  // so putting them back in ascending order lands each one on its old position.
  final sorted = List<QueueRemoval>.of(removed)
    ..sort((a, b) => a.pos.compareTo(b.pos));
  for (final r in sorted) {
    var at = max(r.pos, st.index + 1);
    final manualEnd = st.index + 1 + m;
    at = r.manual ? min(at, manualEnd) : max(at, manualEnd);
    q.insert(min(at, q.length), r.item);
    if (r.manual) m++;
  }
  if (st.shuffle) {
    final back =
        removed
            .where((r) => r.unshuffledPos >= 0 && _find(unshuffled, r.item) < 0)
            .toList()
          ..sort((a, b) => a.unshuffledPos.compareTo(b.unshuffledPos));
    if (back.isNotEmpty) un = List<Item>.of(unshuffled);
    for (final r in back) {
      un.insert(min(r.unshuffledPos, un.length), r.item);
    }
  }
  return QueueEditResult(st.copyWith(queue: q, manualCount: m), un);
}
