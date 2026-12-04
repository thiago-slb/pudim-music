import 'package:flutter/semantics.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../l10n/l10n.dart';
import '../../api/models.dart';
import '../../audio/player.dart';
import '../../features/lyrics/find_lyrics_button.dart';
import '../../features/lyrics/lyrics_data.dart';
import '../../state/session.dart';
import '../../state/ui.dart';
import '../colors.dart';
import '../responsive.dart';
import '../theme.dart';
import '../widgets/actions.dart';
import '../widgets/common.dart';
import '../widgets/track_table.dart';
import '../widgets/disk_image.dart';
import '../widgets/queue_actions.dart';
import '../widgets/theme_bits.dart';
import '../widgets/themed.dart';

class RightPanelView extends ConsumerWidget {
  const RightPanelView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final panel = ref.watch(rightPanelProvider);
    return Container(
      decoration: Pm.current.style == UiStyle.retro
          ? bevel(color: Pm.base)
          : BoxDecoration(
              color: Pm.base,
              borderRadius: BorderRadius.circular(Pm.radius),
            ),
      clipBehavior: Pm.current.style == UiStyle.retro
          ? Clip.none
          : Clip.antiAlias,
      child: switch (panel) {
        RightPanel.queue => const QueueView(),
        _ => const _NowPlayingPanel(),
      },
    );
  }
}

class _PanelHeader extends ConsumerWidget {
  final String title;
  final List<Widget> actions;
  const _PanelHeader(this.title, {this.actions = const []});
  @override
  Widget build(BuildContext context, WidgetRef ref) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 4, 4),
    child: Row(
      children: [
        Expanded(child: SmallHeading(title)),
        ...actions,
        IconBtn(
          Icons.close,
          tooltip: context.l10n.commonClose,
          size: 18,
          onPressed: () {
            if (isCompact(context)) {
              Navigator.of(context).maybePop();
            } else {
              ref.read(rightPanelProvider.notifier).set(RightPanel.none);
            }
          },
        ),
      ],
    ),
  );
}

class _NowPlayingPanel extends ConsumerWidget {
  const _NowPlayingPanel();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = ref.watch(playerProvider);
    final cur = q.current;
    if (cur == null) {
      return Column(
        children: [
          const _PanelHeader(''),
          Expanded(
            child: EmptyState(
              icon: Icons.music_note_rounded,
              title: context.l10n.rightPanelNothingPlaying,
            ),
          ),
        ],
      );
    }
    return Column(
      children: [
        _PanelHeader(q.contextName),
        Expanded(
          child: ListView(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 16),
            children: [
              LayoutBuilder(
                builder: (_, c) => Cover(cur, size: c.maxWidth, radius: 8),
              ),
              const SizedBox(height: 16),
              Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        TextLink(
                          cur.name,
                          style: const TextStyle(
                            fontSize: 24,
                            fontWeight: FontWeight.w800,
                          ),
                          onTap: cur.albumId == null
                              ? null
                              : () => context.go(routeFor(cur)),
                        ),
                        ArtistLinks(
                          cur,
                          style: TextStyle(color: Pm.subdued, fontSize: 15),
                        ),
                      ],
                    ),
                  ),
                  IconBtn(
                    cur.favorite
                        ? Icons.check_circle
                        : Icons.add_circle_outline,
                    tooltip: cur.favorite
                        ? context.l10n.commonRemoveFromLiked
                        : context.l10n.commonAddToLiked,
                    active: cur.favorite,
                    size: 24,
                    onPressed: () => toggleFavorite(context, ref, cur),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              LyricsPreview(cur),
              const SizedBox(height: 16),
              if (cur.mainArtist != null) AboutArtistCard(cur.mainArtist!),
              const SizedBox(height: 16),
              if (q.next != null) NextUpCard(q.next!),
            ],
          ),
        ),
      ],
    );
  }
}

/// "Lyrics preview" card in the cover color.
class LyricsPreview extends ConsumerWidget {
  final Item track;
  const LyricsPreview(this.track, {super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final lyr = ref.watch(lyricsProvider(track.id)).value;
    if (lyr == null) return const SizedBox.shrink();
    if (lyr.isEmpty) {
      // No lyrics yet: offer to look them up, in the card's place.
      return Align(
        alignment: Alignment.centerLeft,
        child: FindLyricsButton(track, key: ValueKey(track.id)),
      );
    }
    final api = ref.watch(apiProvider);
    final url = api.imageUrl(track.imageItemId, size: 64);
    final color = url == null
        ? fallbackColor
        : (ref.watch(coverColorProvider(url)).value ?? fallbackColor);
    final pos = ref.watch(positionProvider).value ?? Duration.zero;
    final idx = lyr.synced
        ? lyr.indexAt(pos).clamp(0, lyr.lines.length - 1)
        : 0;
    final lines = lyr.lines
        .skip(idx)
        .where((l) => l.text.isNotEmpty)
        .take(3)
        .toList();
    return GestureDetector(
      onTap: () =>
          context.push(isCompact(context) ? '/lyrics-full' : '/lyrics'),
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Container(
          height: 180,
          padding: const EdgeInsets.all(16),
          decoration: BoxDecoration(
            color: color,
            borderRadius: BorderRadius.circular(Pm.radius),
          ),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.l10n.rightPanelLyricsPreview,
                style: const TextStyle(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 12),
              for (var i = 0; i < lines.length; i++)
                Text(
                  lines[i].text,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 20,
                    height: 1.6,
                    fontWeight: FontWeight.w800,
                    color: i == 0
                        ? Colors.white
                        : Colors.black.withValues(alpha: 0.6),
                  ),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class AboutArtistCard extends ConsumerWidget {
  final NameId artist;
  const AboutArtistCard(this.artist, {super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final it = ref.watch(itemProvider(artist.id)).value;
    if (it == null) return const SizedBox.shrink();
    final api = ref.watch(apiProvider);
    final hasBackdrop = it.backdropTags.isNotEmpty;
    return GestureDetector(
      onTap: () {
        final router = GoRouter.of(context);
        if (isCompact(context)) router.pop();
        router.go('/artist/${artist.id}');
      },
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: Container(
          decoration: panelDecoration(),
          clipBehavior: Clip.antiAlias,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SizedBox(
                height: 200,
                width: double.infinity,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image(
                      image: DiskImage(
                        api.imageUrl(
                          it.id,
                          type: hasBackdrop ? 'Backdrop' : 'Primary',
                          size: 600,
                        )!,
                      ),
                      fit: BoxFit.cover,
                      alignment: Alignment.topCenter,
                      errorBuilder: (_, _, _) => Container(color: Pm.highlight),
                    ),
                    Positioned(
                      left: 16,
                      top: 12,
                      child: Text(
                        context.l10n.rightPanelAboutArtist,
                        style: const TextStyle(
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          shadows: [Shadow(blurRadius: 8)],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(16),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      it.name,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if ((it.overview ?? '').isNotEmpty) ...[
                      const SizedBox(height: 8),
                      Text(
                        _strip(it.overview!),
                        maxLines: 4,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: Pm.subdued, fontSize: 14),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  String _strip(String s) => s.replaceAll(RegExp(r'<[^>]*>'), '');
}

class NextUpCard extends ConsumerWidget {
  final Item next;
  const NextUpCard(this.next, {super.key});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: panelDecoration(),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  context.l10n.rightPanelNextUp,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
              TextLink(
                context.l10n.rightPanelOpenQueue,
                style: TextStyle(
                  color: Pm.subdued,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
                onTap: () => isCompact(context)
                    ? context.push('/queue')
                    : ref
                          .read(rightPanelProvider.notifier)
                          .set(RightPanel.queue),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Cover(next, size: 48),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      next.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(fontSize: 15),
                    ),
                    Text(
                      next.artistLine,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(color: Pm.subdued, fontSize: 13),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ],
      ),
    );
  }
}

/// "Queue" panel: Now Playing, Up next in queue, Next from: `<context>`.
/// Built lazily (any queue length). What comes next can be dragged to reorder (phone: the handle
/// or a long press; computer: drag the row with the mouse), swiped away on the phone, removed from
/// the menu, cleared and saved as a playlist; removals and clears can be undone.
class QueueView extends ConsumerWidget {
  const QueueView({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = ref.watch(playerProvider);
    final c = ref.read(playerProvider.notifier);
    final cur = q.current;
    if (cur == null) {
      return Column(
        children: [
          _PanelHeader(context.l10n.commonQueue),
          Expanded(
            child: EmptyState(
              icon: Icons.queue_music,
              title: context.l10n.rightPanelQueueEmptyTitle,
              subtitle: context.l10n.rightPanelQueueEmptyHint,
            ),
          ),
        ],
      );
    }
    final editable = c.canEditQueue;
    final hasNext = q.queue.length > q.index + 1;
    return Column(
      children: [
        _PanelHeader(
          context.l10n.commonQueue,
          actions: [_QueueMenu(canClear: editable && hasNext)],
        ),
        Expanded(
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                sliver: SliverList.list(
                  children: [
                    _QueueTitle(context.l10n.rightPanelNowPlaying),
                    TrackRow(
                      key: ValueKey('q${q.index}-${cur.id}'),
                      track: cur,
                      number: q.index,
                      showAlbum: false,
                      queueIndex: q.index,
                      onPlay: () => c.jumpTo(q.index),
                    ),
                  ],
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(8, 0, 8, 24),
                sliver: _UpcomingList(q: q, editable: editable),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _QueueTitle extends StatelessWidget {
  final String text;
  final Widget? trailing;
  const _QueueTitle(this.text, {super.key, this.trailing});
  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(8, trailing == null ? 20 : 8, 0, 8),
    child: Row(
      children: [
        Expanded(child: SmallHeading(text)),
        ?trailing,
      ],
    ),
  );
}

/// "⋯" of the queue: save as playlist, clear.
class _QueueMenu extends ConsumerWidget {
  final bool canClear;
  const _QueueMenu({required this.canClear});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    return PopupMenuButton<void Function()>(
      tooltip: l.widgetTracksMoreOptions,
      icon: Icon(Icons.more_horiz, size: 20, color: Pm.subdued),
      onSelected: (f) => f(),
      itemBuilder: (_) => [
        PopupMenuItem(
          value: () => saveQueueAsPlaylist(context, ref),
          child: Row(
            children: [
              Icon(Icons.playlist_add, size: 18, color: Pm.subdued),
              const SizedBox(width: 12),
              Flexible(child: Text(l.queueSaveAsPlaylist)),
            ],
          ),
        ),
        PopupMenuItem(
          enabled: canClear,
          value: () => clearQueueWithUndo(context, ref),
          child: Row(
            children: [
              Icon(Icons.clear_all, size: 18, color: Pm.subdued),
              const SizedBox(width: 12),
              Flexible(child: Text(l.queueClear)),
            ],
          ),
        ),
      ],
    );
  }
}

/// One line of the upcoming list: a section title or a track at [queueIndex].
class _Entry {
  final Item? track;
  final int queueIndex;

  /// Title of "Next in queue" (true) or "Next from" (false), when [track] is null.
  final bool manualTitle;
  final Key key;
  const _Entry.track(this.track, this.queueIndex, this.key)
    : manualTitle = false;
  const _Entry.title(this.manualTitle, this.key)
    : track = null,
      queueIndex = -1;
  bool get isTitle => track == null;
}

/// What comes after the current track, as one reorderable list with the section titles inside it,
/// so a track can be dragged from one section to the other.
class _UpcomingList extends ConsumerWidget {
  final QueueState q;
  final bool editable;
  const _UpcomingList({required this.q, required this.editable});

  /// Titles and tracks in display order. A track's key is its id; a track that appears more than
  /// once also gets its occurrence and the queue length, so a removed (swiped) row's key is never
  /// handed to another row.
  List<_Entry> _entries() {
    final m = q.manualCount;
    final start = q.index + 1;
    final n = q.queue.length;
    final seen = <String, int>{};
    final dup = <String>{};
    for (var i = start; i < n; i++) {
      final id = q.queue[i].id;
      if (seen.containsKey(id)) dup.add(id);
      seen[id] = 0;
    }
    final out = <_Entry>[];
    for (var i = start; i < n; i++) {
      if (i == start && m > 0) {
        out.add(const _Entry.title(true, ValueKey('t:manual')));
      }
      if (i == start + m) {
        out.add(const _Entry.title(false, ValueKey('t:context')));
      }
      final id = q.queue[i].id;
      final k = dup.contains(id)
          ? ValueKey('q:$id#${seen[id] = seen[id]! + 1}#$n')
          : ValueKey('q:$id');
      out.add(_Entry.track(q.queue[i], i, k));
    }
    return out;
  }

  /// Turns a drop in the list (entry [from] ends up at entry index [to], counted after taking it
  /// out) into a queue move: the section is the title above the drop point (above every title =
  /// "Next in queue").
  void _reorder(PlayerController c, List<_Entry> e, int from, int to) {
    final moving = e[from];
    if (moving.isTitle) return;
    final rest = List.of(e)..removeAt(from);
    final at = to.clamp(0, rest.length);
    var manual = true;
    var pos = 0;
    for (var i = 0; i < at; i++) {
      final x = rest[i];
      if (x.isTitle) {
        manual = x.manualTitle;
        pos = 0;
      } else {
        pos++;
      }
    }
    final wasManual = moving.queueIndex <= q.index + q.manualCount;
    final mLeft = q.manualCount - (wasManual ? 1 : 0);
    c.moveTo(
      moving.queueIndex,
      q.index + 1 + (manual ? pos : mLeft + pos),
      manual: manual,
    );
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.read(playerProvider.notifier);
    final l = context.l10n;
    final e = _entries();
    final compact = isCompact(context);

    Widget title(_Entry x) => x.manualTitle
        ? _QueueTitle(
            key: x.key,
            l.rightPanelNextInQueue,
            trailing: editable
                ? TextButton(
                    onPressed: () =>
                        clearQueueWithUndo(context, ref, queuedOnly: true),
                    child: Text(
                      l.queueClearQueued,
                      style: TextStyle(color: Pm.subdued),
                    ),
                  )
                : null,
          )
        : _QueueTitle(
            key: x.key,
            q.contextName.isEmpty
                ? l.rightPanelNextUp
                : l.rightPanelNextFrom(q.contextName),
          );

    Widget row(_Entry x, int i) {
      final t = x.track!;
      final qi = x.queueIndex;
      final base = TrackRow(
        track: t,
        number: qi,
        showAlbum: false,
        queueIndex: qi,
        onPlay: () => c.jumpTo(qi),
        // Reorder and remove without dragging or swiping (screen readers, switch access).
        extraActions: editable
            ? {
                if (qi > q.index + 1)
                  CustomSemanticsAction(label: l.a11yMoveUp): () =>
                      c.moveTo(qi, qi - 1),
                if (qi < q.queue.length - 1)
                  CustomSemanticsAction(label: l.a11yMoveDown): () =>
                      c.moveTo(qi, qi + 1),
                CustomSemanticsAction(
                  label: l.widgetActionsRemoveFromQueue,
                ): () =>
                    removeFromQueueWithUndo(context, ref, qi),
              }
            : null,
        dragHandle: editable && compact
            ? ReorderableDragStartListener(
                index: i,
                child: Tooltip(
                  message: l.queueDragHandle,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                    child: Icon(Icons.drag_handle, color: Pm.muted, size: 22),
                  ),
                ),
              )
            : null,
      );
      if (!editable) return KeyedSubtree(key: x.key, child: base);
      if (!compact) {
        // Computer: the whole row drags with the mouse (a click or double click still plays).
        return ReorderableDragStartListener(key: x.key, index: i, child: base);
      }
      return Dismissible(
        key: x.key,
        direction: DismissDirection.endToStart,
        background: Container(
          alignment: AlignmentDirectional.centerEnd,
          padding: const EdgeInsets.symmetric(horizontal: 24),
          color: Colors.red.shade700,
          child: const Icon(Icons.delete_outline, color: Colors.white),
        ),
        onDismissed: (_) => removeFromQueueWithUndo(context, ref, qi),
        child: ReorderableDelayedDragStartListener(index: i, child: base),
      );
    }

    return SliverReorderableList(
      itemCount: e.length,
      onReorderItem: (from, to) => _reorder(c, e, from, to),
      proxyDecorator: (child, _, anim) => AnimatedBuilder(
        animation: anim,
        builder: (_, child) => Material(
          color: Pm.elevated,
          elevation: 6 * anim.value,
          borderRadius: BorderRadius.circular(6),
          child: child,
        ),
        child: child,
      ),
      itemBuilder: (_, i) => e[i].isTitle ? title(e[i]) : row(e[i], i),
    );
  }
}

/// Full item (for "About the artist").
final itemProvider = FutureProvider.family<Item, String>(
  (ref, id) => ref.watch(apiProvider).item(id),
);
