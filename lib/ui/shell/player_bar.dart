import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../l10n/l10n.dart';
import '../../audio/player.dart';
import '../../state/ui.dart';
import '../theme.dart';
import '../widgets/theme_bits.dart';
import '../widgets/a11y.dart';
import '../widgets/actions.dart';
import '../widgets/common.dart';
import '../../features/jam/jam_sheet.dart';
import '../widgets/sleep_speed.dart';
import '../widgets/eq_button.dart';
import '../widgets/cast_button.dart';

/// Player bar in the footer: track on the left, controls in the center, extras on the right.
class PlayerBar extends ConsumerWidget {
  const PlayerBar({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = ref.watch(playerProvider);
    final cur = q.current;
    return Container(
      height: scaledHeight(context, 80, text: 12),
      decoration: playerBarDecoration(),
      padding: const EdgeInsets.symmetric(horizontal: 8),
      child: Row(
        children: [
          // Left: cover, title, artist, like.
          Expanded(
            flex: 3,
            child: cur == null
                ? const SizedBox.shrink()
                : Row(
                    children: [
                      // Same as the "Now playing view" button on the right.
                      ExcludeSemantics(
                        child: GestureDetector(
                          onTap: () => ref
                              .read(rightPanelProvider.notifier)
                              .toggle(RightPanel.nowPlaying),
                          child: Cover(cur, size: 56),
                        ),
                      ),
                      const SizedBox(width: 12),
                      Flexible(
                        child: LcdPanel(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              TextLink(
                                cur.name,
                                style: const TextStyle(
                                  fontSize: 14,
                                  fontWeight: FontWeight.w500,
                                ),
                                onTap: cur.albumId == null
                                    ? null
                                    : () => context.go(routeFor(cur)),
                              ),
                              ArtistLinks(
                                cur,
                                style: TextStyle(
                                  color: lcdTextColor() ?? Pm.subdued,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      LevelBars(playing: q.playing),
                      IconBtn(
                        cur.favorite
                            ? Icons.check_circle
                            : Icons.add_circle_outline,
                        tooltip: cur.favorite
                            ? context.l10n.commonRemoveFromLiked
                            : context.l10n.commonAddToLiked,
                        active: cur.favorite,
                        toggleLabel: context.l10n.a11yLike,
                        size: 18,
                        onPressed: () => toggleFavorite(context, ref, cur),
                      ),
                    ],
                  ),
          ),
          // Center: controls + progress.
          Expanded(flex: 4, child: _Controls(q: q)),
          // Right.
          Expanded(flex: 3, child: _Extras()),
        ],
      ),
    );
  }
}

class _Controls extends ConsumerWidget {
  final QueueState q;
  const _Controls({required this.q});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final c = ref.read(playerProvider.notifier);
    final hasTrack = q.current != null;
    final l10n = context.l10n;
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            IconBtn(
              q.smart ? Icons.auto_awesome : Icons.shuffle,
              tooltip: q.smart
                  ? l10n.playerBarSmartShuffleOff
                  : q.shuffle
                  ? (q.contextPlaylistId != null
                        ? l10n.playerBarSmartShuffleOn
                        : l10n.playerBarShuffleOff)
                  : l10n.playerBarShuffleOn,
              active: q.shuffle,
              toggleLabel: q.smart ? l10n.a11ySmartShuffle : l10n.a11yShuffle,
              size: 18,
              onPressed: c.toggleShuffle,
            ),
            IconBtn(
              Icons.skip_previous_rounded,
              tooltip: l10n.a11yPrevious,
              size: 26,
              onPressed: hasTrack ? c.previous : null,
            ),
            const SizedBox(width: 8),
            Tooltip(
              message: q.playing ? l10n.commonPause : l10n.playerBarPlay,
              excludeFromSemantics: true,
              child: ThemedPlayButton(
                size: 34,
                light: true,
                playing: q.playing,
                busy: q.buffering,
                onPressed: hasTrack ? c.togglePlay : null,
              ),
            ),
            const SizedBox(width: 8),
            IconBtn(
              Icons.skip_next_rounded,
              tooltip: l10n.playerBarForward,
              size: 26,
              onPressed: hasTrack ? c.next : null,
            ),
            IconBtn(
              q.repeat == RepeatMode.one ? Icons.repeat_one : Icons.repeat,
              tooltip: switch (q.repeat) {
                RepeatMode.off => l10n.playerBarRepeatOn,
                RepeatMode.all => l10n.playerBarRepeatOne,
                RepeatMode.one => l10n.playerBarRepeatOff,
              },
              active: q.repeat != RepeatMode.off,
              toggleLabel: repeatLabel(l10n, q.repeat),
              size: 18,
              onPressed: c.cycleRepeat,
            ),
          ],
        ),
        const _Progress(),
      ],
    );
  }
}

class _Progress extends ConsumerStatefulWidget {
  const _Progress();
  @override
  ConsumerState<_Progress> createState() => _ProgressState();
}

class _ProgressState extends ConsumerState<_Progress> {
  double? _dragging;
  bool _hover = false;

  @override
  Widget build(BuildContext context) {
    final pos = ref.watch(positionProvider).value ?? Duration.zero;
    final cur = ref.watch(playerProvider).current;
    final dur =
        ref.watch(durationProvider).value ?? cur?.duration ?? Duration.zero;
    final total = dur.inMilliseconds.toDouble();
    final value =
        _dragging ??
        (total <= 0 ? 0.0 : (pos.inMilliseconds / total).clamp(0.0, 1.0));
    final shown = _dragging != null
        ? Duration(milliseconds: (_dragging! * total).round())
        : pos;
    final st = TextStyle(color: Pm.subdued, fontSize: 12);
    final player = ref.read(playerProvider.notifier);
    return Row(
      children: [
        SizedBox(
          width: 44,
          child: Text(
            formatDuration(shown),
            style: st,
            textAlign: TextAlign.right,
            semanticsLabel: '',
          ),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: SeekSemantics(
            position: shown,
            duration: dur,
            onSeek: cur == null ? null : player.seek,
            child: MouseRegion(
              onEnter: (_) => setState(() => _hover = true),
              onExit: (_) => setState(() => _hover = false),
              child: SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: _hover ? Pm.accent : Pm.text,
                  thumbShape: RoundSliderThumbShape(
                    enabledThumbRadius: _hover ? 6 : 0,
                  ),
                ),
                child: SizedBox(
                  height: 16,
                  child: Slider(
                    value: value,
                    onChanged: cur == null
                        ? null
                        : (v) => setState(() => _dragging = v),
                    onChangeEnd: (v) {
                      player.seek(Duration(milliseconds: (v * total).round()));
                      setState(() => _dragging = null);
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
        SizedBox(
          width: 44,
          child: Text(formatDuration(dur), style: st, semanticsLabel: ''),
        ),
      ],
    );
  }
}

class _Extras extends ConsumerStatefulWidget {
  @override
  ConsumerState<_Extras> createState() => _ExtrasState();
}

class _ExtrasState extends ConsumerState<_Extras> {
  double? _beforeMute;

  @override
  Widget build(BuildContext context) {
    final panel = ref.watch(rightPanelProvider);
    final loc = GoRouterState.of(context).uri.path;
    final vol = ref.watch(volumeProvider).value ?? 0.8;
    final c = ref.read(playerProvider.notifier);
    final l10n = context.l10n;
    return Row(
      mainAxisAlignment: MainAxisAlignment.end,
      children: [
        IconBtn(
          Icons.slideshow_outlined,
          tooltip: l10n.playerBarNowPlayingView,
          size: 18,
          active: panel == RightPanel.nowPlaying,
          toggleLabel: l10n.playerBarNowPlayingView,
          onPressed: () => ref
              .read(rightPanelProvider.notifier)
              .toggle(RightPanel.nowPlaying),
        ),
        IconBtn(
          Icons.mic_none_rounded,
          tooltip: l10n.playerBarLyrics,
          size: 18,
          active: loc == '/lyrics',
          toggleLabel: l10n.playerBarLyrics,
          onPressed: () {
            if (loc == '/lyrics') {
              context.pop();
            } else {
              context.push('/lyrics');
            }
          },
        ),
        const SpeedButton(),
        const SleepTimerButton(),
        const EqualizerButton(),
        const JamButton(),
        const CastButton(),
        IconBtn(
          Icons.queue_music,
          tooltip: l10n.commonQueue,
          size: 18,
          active: panel == RightPanel.queue,
          toggleLabel: l10n.commonQueue,
          onPressed: () =>
              ref.read(rightPanelProvider.notifier).toggle(RightPanel.queue),
        ),
        IconBtn(
          vol == 0
              ? Icons.volume_off_outlined
              : vol < 0.5
              ? Icons.volume_down_outlined
              : Icons.volume_up_outlined,
          tooltip: vol == 0 ? l10n.playerBarUnmute : l10n.playerBarMute,
          size: 18,
          onPressed: () {
            if (vol == 0) {
              c.setVolume(_beforeMute ?? 0.8);
            } else {
              _beforeMute = vol;
              c.setVolume(0);
            }
          },
        ),
        SizedBox(
          width: 100,
          child: SizedBox(
            height: 16,
            child: Semantics(
              container: true,
              label: l10n.a11yVolume,
              child: Slider(
                value: vol,
                onChanged: c.setVolume,
                semanticFormatterCallback: (v) => '${(v * 100).round()}%',
              ),
            ),
          ),
        ),
        const SizedBox(width: 8),
      ],
    );
  }
}
