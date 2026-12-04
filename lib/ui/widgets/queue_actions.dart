import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../audio/player.dart';
import '../../audio/queue_edit.dart';
import '../../features/playlist/playlist_edit.dart';
import '../../l10n/l10n.dart';
import 'actions.dart';

/// Snack bar with "Undo" for a queue removal or clear. The messenger and the player are taken
/// now: the row that started it may be gone by the time Undo is pressed.
void showQueueUndo(
  BuildContext context,
  WidgetRef ref,
  QueueUndo? undo,
  String message,
) {
  if (undo == null) return;
  final player = ref.read(playerProvider.notifier);
  final l = context.l10n;
  ScaffoldMessenger.of(context)
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(message),
        width: 360,
        duration: const Duration(seconds: 5),
        action: SnackBarAction(
          label: l.queueUndo,
          onPressed: () => player.undo(undo),
        ),
      ),
    );
}

/// "Remove from queue" (menu or swipe), with Undo.
void removeFromQueueWithUndo(
  BuildContext context,
  WidgetRef ref,
  int queueIndex,
) {
  final undo = ref.read(playerProvider.notifier).removeAt(queueIndex);
  showQueueUndo(context, ref, undo, context.l10n.queueRemoved);
}

/// Clears what comes after the current track (only the queued songs with [queuedOnly]), with Undo.
void clearQueueWithUndo(
  BuildContext context,
  WidgetRef ref, {
  bool queuedOnly = false,
}) {
  final undo = ref
      .read(playerProvider.notifier)
      .clearQueue(queuedOnly: queuedOnly);
  if (undo == null) return;
  showQueueUndo(context, ref, undo, context.l10n.queueClearedCount(undo.count));
}

/// "Save queue as playlist": the current track and everything after it, in queue order, into a
/// new playlist (asks for the name, with today's date as the default). Tracks Jellyfin does not
/// have (catalog, podcasts) are left out and counted in the message, which can open the playlist.
Future<void> saveQueueAsPlaylist(BuildContext context, WidgetRef ref) async {
  final q = ref.read(playerProvider);
  final List<Item> tracks = q.index < 0
      ? const []
      : q.queue.skip(q.index).toList();
  final keep = [
    for (final t in tracks)
      if (!t.isCatalog && !t.isPodcast) t,
  ];
  final l = context.l10n;
  if (keep.isEmpty) {
    toast(context, l.playlistDownloadFirst);
    return;
  }
  final skipped = tracks.length - keep.length;
  final messenger = ScaffoldMessenger.of(context);
  final router = GoRouter.maybeOf(context);
  final made = await newPlaylistDialog(
    context,
    ref,
    tracks: keep,
    initialName: l.queuePlaylistName(DateTime.now()),
    open: false,
  );
  if (made == null) return;
  final (pid, name) = made;
  messenger
    ..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(
        content: Text(
          skipped > 0 ? l.queueSavedPartial(name, skipped) : l.queueSaved(name),
        ),
        width: 360,
        duration: const Duration(seconds: 6),
        action: router == null
            ? null
            : SnackBarAction(
                label: l.queueOpen,
                onPressed: () => router.go('/playlist/$pid'),
              ),
      ),
    );
}
