import 'package:flutter/semantics.dart';

import 'dart:math';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../audio/player.dart';
import '../../l10n/l10n.dart';
import '../../state/offline.dart';
import '../responsive.dart';
import '../theme.dart';
import 'a11y.dart';
import 'actions.dart';
import 'common.dart';
import 'offline_button.dart';
import 'page_header.dart' show PageSlivers, GradientPage;
import 'theme_bits.dart';

/// Spotify-style track table: # / Title / Album / (Added on) / duration.
///
/// As a box (the default) it builds every row, which suits short lists (an artist's top five,
/// search results). [TrackTable.sliver] builds only the rows on screen, for long pages (albums,
/// playlists, Liked Songs with thousands of tracks): place it in a [PageSlivers] of a
/// [GradientPage] (or any [CustomScrollView]).
class TrackTable extends ConsumerWidget {
  final List<Item> tracks;
  final String contextName;
  final String? contextRoute;
  final bool showAlbum;
  final bool showCover;
  final bool showDateAdded;
  final bool useTrackNumbers;
  final bool showHeader;
  final int? limit;

  /// Built as a sliver, lazily (see the class comment).
  final bool sliver;

  /// Editable playlist the tracks come from ("Remove from this playlist" in the menu).
  final String? playlistId;

  /// Collaborative: name of who added each track.
  final String? Function(Item)? addedBy;

  /// What a tap plays when the table shows only part of it (one disc of an album): the whole
  /// list, starting at the tapped track. Defaults to [tracks].
  final List<Item>? playTracks;

  const TrackTable({
    super.key,
    required this.tracks,
    required this.contextName,
    this.contextRoute,
    this.showAlbum = true,
    this.showCover = true,
    this.showDateAdded = false,
    this.useTrackNumbers = false,
    this.showHeader = true,
    this.limit,
    this.playlistId,
    this.addedBy,
    this.playTracks,
  }) : sliver = false;

  const TrackTable.sliver({
    super.key,
    required this.tracks,
    required this.contextName,
    this.contextRoute,
    this.showAlbum = true,
    this.showCover = true,
    this.showDateAdded = false,
    this.useTrackNumbers = false,
    this.showHeader = true,
    this.limit,
    this.playlistId,
    this.addedBy,
    this.playTracks,
  }) : sliver = true;

  Widget _header(BuildContext context, bool wide) =>
      _Header(showAlbum: showAlbum && wide, showDate: showDateAdded && wide);

  Widget _row(WidgetRef ref, List<Item> shown, int i, bool wide) => TrackRow(
    track: shown[i],
    number: useTrackNumbers ? (shown[i].index ?? i + 1) : i + 1,
    showAlbum: showAlbum && wide,
    showCover: showCover,
    showDate: showDateAdded && wide,
    playlistId: playlistId,
    addedBy: addedBy?.call(shown[i]),
    onPlay: () {
      final all = playTracks ?? tracks;
      final at = identical(all, tracks)
          ? i
          : all.indexWhere((t) => t.id == shown[i].id);
      ref
          .read(playerProvider.notifier)
          .playList(
            all,
            start: max(0, at),
            contextName: contextName,
            contextRoute: contextRoute,
          );
    },
  );

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final shown = limit == null ? tracks : tracks.take(limit!).toList();
    final header = showHeader && !isCompact(context);
    if (sliver) {
      return SliverLayoutBuilder(
        builder: (context, c) {
          final wide = c.crossAxisExtent > 760;
          return SliverMainAxisGroup(
            slivers: [
              if (header) SliverToBoxAdapter(child: _header(context, wide)),
              // Every row has the same height: with a prototype the list knows where any row
              // is, so a jump (scroll bar, the remembered position on Back) lands right away
              // instead of laying out every row on the way.
              if (shown.isNotEmpty)
                SliverPrototypeExtentList.builder(
                  itemCount: shown.length,
                  prototypeItem: _row(ref, shown, 0, wide),
                  itemBuilder: (_, i) => _row(ref, shown, i, wide),
                ),
            ],
          );
        },
      );
    }
    return LayoutBuilder(
      builder: (context, c) {
        final wide = c.maxWidth > 760;
        return Column(
          children: [
            if (header) _header(context, wide),
            for (var i = 0; i < shown.length; i++) _row(ref, shown, i, wide),
          ],
        );
      },
    );
  }
}

class _Header extends StatelessWidget {
  final bool showAlbum;
  final bool showDate;
  const _Header({required this.showAlbum, required this.showDate});

  @override
  Widget build(BuildContext context) {
    final t = Pm.current;
    final retro = t.style == UiStyle.retro;
    final st = TextStyle(
      color: switch (t.style) {
        UiStyle.retro => t.accent,
        UiStyle.glass => Colors.white,
        _ => Pm.subdued,
      },
      fontSize: retro ? 12 : 13.5,
      letterSpacing: retro ? 1.2 : null,
      fontWeight: t.style == UiStyle.glass ? FontWeight.w700 : null,
    );
    // Retro: raised column keys; glass: a glossy table header; others a hairline.
    final Decoration deco = switch (t.style) {
      UiStyle.retro => bevel(),
      UiStyle.glass => glass(
        radius: BorderRadius.circular(6),
      ).copyWith(boxShadow: const []),
      UiStyle.ruby => const BoxDecoration(),
      _ => const BoxDecoration(
        border: Border(bottom: BorderSide(color: Colors.white12)),
      ),
    };
    return Container(
      height: scaledHeight(context, retro ? 28 : 36, text: 16),
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      decoration: deco,
      child: Row(
        children: [
          SizedBox(
            width: 32,
            child: Text('#', style: st, textAlign: TextAlign.center),
          ),
          const SizedBox(width: 16),
          Expanded(
            flex: 4,
            child: Text(
              retro
                  ? context.l10n.widgetTracksTitle.toUpperCase()
                  : context.l10n.widgetTracksTitle,
              style: st,
            ),
          ),
          if (showAlbum)
            Expanded(
              flex: 3,
              child: Text(
                retro
                    ? context.l10n.commonAlbum.toUpperCase()
                    : context.l10n.commonAlbum,
                style: st,
              ),
            ),
          if (showDate)
            Expanded(
              flex: 2,
              child: Text(context.l10n.widgetTracksDateAdded, style: st),
            ),
          const SizedBox(width: 40),
          SizedBox(
            width: 56,
            child: Icon(Icons.schedule, size: 16, color: st.color),
          ),
          const SizedBox(width: 32),
        ],
      ),
    );
  }
}

class TrackRow extends ConsumerStatefulWidget {
  final Item track;
  final int number;
  final bool showAlbum;
  final bool showCover;
  final bool showDate;
  final VoidCallback onPlay;
  final int? queueIndex;
  final String? playlistId;
  final String? addedBy;

  /// Phone queue: handle that drags the row (shown at the end). Long press then drags too
  /// (the list's own listener), so it no longer opens the menu; the "⋯" button still does.
  final Widget? dragHandle;

  /// Screen reader actions besides play and "More options" (queue: move up, move down,
  /// remove), so what dragging and swiping do can be done without them.
  final Map<CustomSemanticsAction, VoidCallback>? extraActions;
  const TrackRow({
    super.key,
    required this.track,
    required this.number,
    required this.onPlay,
    this.showAlbum = true,
    this.showCover = true,
    this.showDate = false,
    this.queueIndex,
    this.playlistId,
    this.addedBy,
    this.dragHandle,
    this.extraActions,
  });

  @override
  ConsumerState<TrackRow> createState() => _TrackRowState();
}

class _TrackRowState extends ConsumerState<TrackRow> {
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final t = widget.track;
    final q = ref.watch(playerProvider);
    final isCurrent = q.current?.id == t.id;
    final titleColor = isCurrent ? Pm.accent : Pm.text;
    // Smart Shuffle recommendation (queue only)
    final rec = widget.queueIndex != null && q.recommended.contains(t.id);
    final saved = ref.watch(offlineProvider.select((o) => o.has(t.id)));
    return _semantics(
      t,
      isCurrent: isCurrent,
      playing: q.playing,
      rec: rec,
      saved: saved,
      child: isCompact(context)
          ? _compact(t, isCurrent, q.playing, rec)
          : _wide(t, isCurrent, q.playing, rec, titleColor),
    );
  }

  void _menu(Offset at) => showItemMenu(
    context,
    ref,
    widget.track,
    at,
    queueIndex: widget.queueIndex,
    playlistId: widget.playlistId,
  );

  /// The whole row is one node for screen readers: "Song, Artist, 3:45, playing now, liked,
  /// downloaded"; a double tap plays it, and "More options" (plus [TrackRow.extraActions]) are
  /// actions instead of separate small buttons.
  Widget _semantics(
    Item t, {
    required bool isCurrent,
    required bool playing,
    required bool rec,
    required bool saved,
    required Widget child,
  }) {
    final l = context.l10n;
    final label = [
      t.name,
      if (t.artistLine.isNotEmpty) t.artistLine,
      if (widget.addedBy != null) l.widgetTracksAddedBy(widget.addedBy!),
      if (t.duration > Duration.zero) formatDuration(t.duration),
      if (isCurrent) l.a11yPlayingNow,
      if (t.favorite) l.a11yLiked,
      if (saved) l.a11yDownloaded,
      if (t.cloud) l.a11yFromCatalog,
      if (rec) l.a11yRecommended,
    ].join(', ');
    final VoidCallback play = isCurrent
        ? () => ref.read(playerProvider.notifier).togglePlay()
        : widget.onPlay;
    return Semantics(
      container: true,
      button: true,
      selected: isCurrent,
      label: label,
      onTap: play,
      onTapHint: isCurrent && playing ? l.commonPause : l.commonPlay,
      customSemanticsActions: {
        CustomSemanticsAction(label: l.widgetTracksMoreOptions): () =>
            _menu(Offset.zero),
        ...?widget.extraActions,
      },
      excludeSemantics: true,
      child: child,
    );
  }

  Widget _wide(
    Item t,
    bool isCurrent,
    bool playing,
    bool rec,
    Color titleColor,
  ) {
    Widget numberCell;
    if (_hover) {
      numberCell = InkWell(
        onTap: isCurrent
            ? () => ref.read(playerProvider.notifier).togglePlay()
            : widget.onPlay,
        child: Icon(
          isCurrent && playing ? Icons.pause : Icons.play_arrow,
          color: Pm.text,
          size: 20,
        ),
      );
    } else if (isCurrent && playing) {
      numberCell = const _Equalizer();
    } else {
      numberCell = Text(
        '${widget.number}',
        textAlign: TextAlign.center,
        style: TextStyle(
          color: isCurrent ? Pm.accent : Pm.subdued,
          fontSize: 15,
        ),
      );
    }

    return MouseRegion(
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      child: GestureDetector(
        onDoubleTap: widget.onPlay,
        onSecondaryTapDown: (d) => showItemMenu(
          context,
          ref,
          t,
          d.globalPosition,
          queueIndex: widget.queueIndex,
          playlistId: widget.playlistId,
        ),
        child: Container(
          height: scaledHeight(context, 56, text: 34),
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: _hover ? Colors.white10 : Colors.transparent,
            borderRadius: BorderRadius.circular(4),
          ),
          child: Row(
            children: [
              SizedBox(width: 32, child: Center(child: numberCell)),
              const SizedBox(width: 16),
              Expanded(
                flex: 4,
                child: Row(
                  children: [
                    if (widget.showCover) ...[
                      Cover(t, size: 40),
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            t.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: titleColor,
                              fontSize: 15.5,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          Row(
                            children: [
                              if (rec) ...[
                                Icon(
                                  Icons.auto_awesome,
                                  size: 13,
                                  color: Pm.accent,
                                ),
                                const SizedBox(width: 4),
                              ],
                              Flexible(child: ArtistLinks(t)),
                              if (widget.addedBy != null)
                                Flexible(
                                  child: Text(
                                    '  •  ${context.l10n.widgetTracksAddedBy(widget.addedBy!)}',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Pm.muted,
                                      fontSize: 13,
                                    ),
                                  ),
                                ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
              if (widget.showAlbum)
                Expanded(
                  flex: 3,
                  child: TextLink(
                    t.album ?? '',
                    style: TextStyle(color: Pm.subdued, fontSize: 14),
                    onTap: t.albumId == null
                        ? null
                        : () => context.go('/album/${t.albumId}'),
                  ),
                ),
              if (widget.showDate)
                Expanded(
                  flex: 2,
                  child: Text(
                    _date(context, t.dateCreated),
                    style: TextStyle(color: Pm.subdued, fontSize: 14),
                  ),
                ),
              SizedBox(
                width: 40,
                child: (t.favorite || _hover)
                    ? InkWell(
                        onTap: () => toggleFavorite(context, ref, t),
                        child: Icon(
                          t.favorite
                              ? Icons.check_circle
                              : Icons.add_circle_outline,
                          size: 18,
                          color: t.favorite ? Pm.accent : Pm.subdued,
                        ),
                      )
                    : null,
              ),
              SizedBox(
                width: 56,
                child: Text(
                  formatDuration(t.duration),
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Pm.subdued, fontSize: 14),
                ),
              ),
              SizedBox(
                width: 32,
                child: _hover
                    ? Builder(
                        builder: (bctx) => InkWell(
                          onTapDown: (d) => showItemMenu(
                            context,
                            ref,
                            t,
                            d.globalPosition,
                            queueIndex: widget.queueIndex,
                            playlistId: widget.playlistId,
                          ),
                          child: Icon(
                            Icons.more_horiz,
                            size: 20,
                            color: Pm.text,
                          ),
                        ),
                      )
                    : null,
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Phone: cover, title/artist and "⋯"; tap plays, long press opens the menu.
  /// Retro: one line of monospace text per track, like a text playlist.
  /// Glass: table rows with columns (number, title, artist, time) and zebra stripes.
  Widget _dense(Item t, bool isCurrent, bool retro) {
    final n = widget.number;
    final color = isCurrent ? Pm.accent : (retro ? Pm.text : Pm.text);
    void menu() => showItemMenu(
      context,
      ref,
      t,
      Offset.zero,
      queueIndex: widget.queueIndex,
      playlistId: widget.playlistId,
    );
    final time = t.duration > Duration.zero ? formatDuration(t.duration) : '';
    if (retro) {
      return InkWell(
        onTap: isCurrent
            ? () => ref.read(playerProvider.notifier).togglePlay()
            : widget.onPlay,
        onLongPress: widget.dragHandle == null ? menu : null,
        child: Container(
          height: scaledHeight(context, 30, text: 16),
          color: isCurrent ? Pm.accent.withValues(alpha: 0.15) : null,
          padding: const EdgeInsets.symmetric(horizontal: 10),
          child: Row(
            children: [
              Expanded(
                child: Text(
                  '${n.toString().padLeft(2, '0')}. ${t.artistLine} - ${t.name}',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(color: color, fontSize: 13),
                ),
              ),
              const SizedBox(width: 8),
              Text(time, style: TextStyle(color: color, fontSize: 13)),
              ?widget.dragHandle,
            ],
          ),
        ),
      );
    }
    return InkWell(
      onTap: isCurrent
          ? () => ref.read(playerProvider.notifier).togglePlay()
          : widget.onPlay,
      onLongPress: widget.dragHandle == null ? menu : null,
      child: Container(
        height: scaledHeight(context, 48, text: 17),
        padding: const EdgeInsets.symmetric(horizontal: 10),
        decoration: BoxDecoration(
          color: n.isOdd
              ? Colors.transparent
              : Pm.elevated.withValues(alpha: 0.6),
          border: Border(
            bottom: BorderSide(color: Pm.highlight.withValues(alpha: 0.5)),
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 26,
              child: Text(
                '$n',
                style: TextStyle(
                  color: isCurrent ? Pm.accent : Pm.muted,
                  fontSize: 12,
                ),
              ),
            ),
            Expanded(
              flex: 5,
              child: Text(
                t.name,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: color,
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  shadows: isCurrent
                      ? [Shadow(color: Pm.accent, blurRadius: 8)]
                      : null,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              flex: 4,
              child: Text(
                t.artistLine,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Pm.subdued, fontSize: 12.5),
              ),
            ),
            SizedBox(
              width: 44,
              child: Text(
                time,
                textAlign: TextAlign.right,
                style: TextStyle(color: Pm.subdued, fontSize: 12.5),
              ),
            ),
            GestureDetector(
              onTap: menu,
              child: Padding(
                padding: const EdgeInsets.only(left: 6),
                child: Icon(Icons.more_vert, color: Pm.muted, size: 18),
              ),
            ),
            ?widget.dragHandle,
          ],
        ),
      ),
    );
  }

  Widget _compact(Item t, bool isCurrent, bool playing, bool rec) {
    final style = Pm.current.style;
    if (style == UiStyle.retro || style == UiStyle.glass) {
      return _dense(t, isCurrent, style == UiStyle.retro);
    }
    return InkWell(
      onTap: isCurrent
          ? () => ref.read(playerProvider.notifier).togglePlay()
          : widget.onPlay,
      onLongPress: widget.dragHandle != null
          ? null
          : () => showItemMenu(
              context,
              ref,
              t,
              Offset.zero,
              queueIndex: widget.queueIndex,
              playlistId: widget.playlistId,
            ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        child: Row(
          children: [
            if (widget.showCover) ...[
              Cover(
                t,
                size: Pm.current.style == UiStyle.ruby ? 56 : 48,
                radius: Pm.current.coverRadius,
              ),
              const SizedBox(width: 12),
            ] else ...[
              SizedBox(
                width: 28,
                child: isCurrent && playing
                    ? const _Equalizer()
                    : Text(
                        '${widget.number}',
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: isCurrent ? Pm.accent : Pm.subdued,
                          fontSize: 14,
                        ),
                      ),
              ),
              const SizedBox(width: 12),
            ],
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    t.name,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isCurrent ? Pm.accent : Pm.text,
                      fontSize: 15.5,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      if (t.favorite) ...[
                        Icon(Icons.check_circle, size: 13, color: Pm.accent),
                        const SizedBox(width: 4),
                      ],
                      if (rec) ...[
                        Icon(Icons.auto_awesome, size: 13, color: Pm.accent),
                        const SizedBox(width: 4),
                      ],
                      if (t.cloud) const CloudBadge(size: 13),
                      OfflineBadge(t.id, size: 13),
                      Expanded(
                        child: Text(
                          widget.addedBy == null
                              ? t.artistLine
                              : '${t.artistLine}  •  ${context.l10n.widgetTracksAddedBy(widget.addedBy!)}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Pm.subdued, fontSize: 13),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            IconButton(
              icon: Icon(Icons.more_vert, color: Pm.subdued, size: 20),
              tooltip: context.l10n.widgetTracksMoreOptions,
              onPressed: () => showItemMenu(
                context,
                ref,
                t,
                Offset.zero,
                queueIndex: widget.queueIndex,
                playlistId: widget.playlistId,
              ),
            ),
            ?widget.dragHandle,
          ],
        ),
      ),
    );
  }

  String _date(BuildContext context, DateTime? d) {
    if (d == null) return '';
    return context.l10n.widgetTracksAddedDate(d);
  }
}

/// Animated equalizer of the track that is playing.
class _Equalizer extends StatefulWidget {
  const _Equalizer();
  @override
  State<_Equalizer> createState() => _EqualizerState();
}

class _EqualizerState extends State<_Equalizer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _c = AnimationController(
    vsync: this,
    duration: const Duration(milliseconds: 900),
  )..repeat();

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AnimatedBuilder(
    animation: _c,
    builder: (_, _) {
      final v = _c.value;
      double h(double phase) =>
          4 + 10 * (0.5 + 0.5 * (((v + phase) * 2 % 2) - 1).abs());
      return Row(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          for (final p in [0.0, 0.35, 0.7, 0.15])
            Container(
              width: 2.5,
              height: h(p),
              margin: const EdgeInsets.symmetric(horizontal: 1),
              color: Pm.accent,
            ),
        ],
      );
    },
  );
}
