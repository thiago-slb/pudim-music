// window_manager legacy bridge, like the rest of the app (the 0.7 native API is still recent).
// ignore_for_file: deprecated_member_use
import 'dart:async';

import 'package:material_ui/material_ui.dart' hide RepeatMode;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:window_manager/legacy.dart';

import '../../api/models.dart';
import '../../audio/fx/envelope.dart';
import '../../audio/fx/fx_platform.dart';
import '../../audio/fx/music_fx.dart';
import '../../audio/player.dart';
import '../../features/lyrics/lyrics_data.dart';
import '../../features/lyrics/scrolling_lyrics.dart';
import '../../l10n/l10n.dart';
import '../../state/session.dart';
import '../responsive.dart';
import '../theme.dart';
import 'visuals.dart';

/// Visualization picked last (kept between sessions).
final visualKindProvider = NotifierProvider<VisualKindNotifier, VisualKind>(
  VisualKindNotifier.new,
);

class VisualKindNotifier extends Notifier<VisualKind> {
  @override
  VisualKind build() {
    final i = ref.read(prefsProvider).getInt('visualKind') ?? 0;
    return VisualKind.values[i.clamp(0, VisualKind.values.length - 1)];
  }

  void step(int by) {
    final n = VisualKind.values.length;
    state = VisualKind.values[(state.index + by) % n];
    ref.read(prefsProvider).setInt('visualKind', state.index);
  }
}

String visualName(BuildContext context, VisualKind k) => switch (k) {
  VisualKind.waves => context.l10n.visualsWaves,
  VisualKind.swirl => context.l10n.visualsSwirl,
  VisualKind.bars => context.l10n.visualsBars,
  VisualKind.nebula => context.l10n.visualsNebula,
};

/// Opens the visualization full screen.
Future<void> openVisuals(BuildContext context) =>
    Navigator.of(context, rootNavigator: true).push(
      PageRouteBuilder<void>(
        opaque: true,
        transitionDuration: const Duration(milliseconds: 280),
        pageBuilder: (_, _, _) => const VisualScreen(),
        transitionsBuilder: (_, a, _, child) =>
            FadeTransition(opacity: a, child: child),
      ),
    );

/// Playback position in seconds, read on every frame (the player extrapolates between updates).
double Function() _positionOf(WidgetRef ref) {
  final p = ref.read(playerProvider.notifier);
  return () => p.position.inMicroseconds / 1e6;
}

/// The small panel on Now Playing: tap opens it full screen. It follows the music when the track
/// was already analyzed (no analysis of its own: that only runs with the full screen open).
class VisualPanel extends ConsumerWidget {
  final double height;
  const VisualPanel({super.key, this.height = 96});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final q = ref.watch(playerProvider);
    final kind = ref.watch(visualKindProvider);
    final env = q.current == null || q.casting
        ? null
        : ref.read(fxStoreProvider).peek(q.current!.id);
    return Semantics(
      button: true,
      label: context.l10n.visualsFullscreen,
      child: GestureDetector(
        onTap: () => openVisuals(context),
        child: ClipRRect(
          borderRadius: BorderRadius.circular(12),
          child: SizedBox(
            height: height,
            child: Stack(
              fit: StackFit.expand,
              children: [
                AmbientVisual(
                  playing: q.playing,
                  kind: kind,
                  seed: q.current?.id ?? '',
                  source: env == null ? null : EnvelopeSource(env),
                  position: _positionOf(ref),
                ),
                const Positioned(
                  right: 6,
                  bottom: 6,
                  child: Icon(
                    Icons.fullscreen,
                    size: 20,
                    color: Colors.white70,
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// How the full screen is split between the effects and the lyrics: lyrics take [fraction] of
/// it, below the effects on portrait screens, beside them (on the right) on wide ones.
({Rect effects, Rect lyrics, bool side}) splitVisualScreen(
  Size size,
  double fraction,
) {
  final f = fraction.clamp(0.0, 1.0);
  final side = size.width >= 600 && size.width > size.height * 1.15;
  if (side) {
    final w = size.width * (1 - f);
    return (
      effects: Rect.fromLTWH(0, 0, w, size.height),
      lyrics: Rect.fromLTWH(w, 0, size.width - w, size.height),
      side: true,
    );
  }
  final h = size.height * (1 - f);
  return (
    effects: Rect.fromLTWH(0, 0, size.width, h),
    lyrics: Rect.fromLTWH(0, h, size.width, size.height - h),
    side: false,
  );
}

/// Full screen: the visualization in one half and the lyrics, scrolling, in the other (the whole
/// screen when the track has none). A tap on the visualization shows the controls (close,
/// effects, switch, previous / play / next); a swipe switches.
class VisualScreen extends ConsumerStatefulWidget {
  const VisualScreen({super.key});

  @override
  ConsumerState<VisualScreen> createState() => _VisualScreenState();
}

class _VisualScreenState extends ConsumerState<VisualScreen> {
  bool _controls = true;
  Timer? _hide;
  String? _toast;
  Timer? _toastTimer;
  bool _wasFullScreen = false;
  bool _split = false; // last known: does the track have lyrics?

  @override
  void initState() {
    super.initState();
    _scheduleHide();
    if (isDesktop) {
      unawaited(() async {
        try {
          _wasFullScreen = await windowManager.isFullScreen();
          await windowManager.setFullScreen(true);
        } catch (_) {}
      }());
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    }
  }

  @override
  void dispose() {
    _hide?.cancel();
    _toastTimer?.cancel();
    if (isDesktop) {
      if (!_wasFullScreen) {
        unawaited(windowManager.setFullScreen(false).catchError((_) {}));
      }
    } else {
      SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    }
    super.dispose();
  }

  void _scheduleHide() {
    _hide?.cancel();
    _hide = Timer(const Duration(seconds: 4), () {
      // With a screen reader on the controls stay: hidden ones could not be reached.
      if (!mounted || MediaQuery.accessibleNavigationOf(context)) return;
      setState(() => _controls = false);
    });
  }

  void _toggleControls() {
    setState(() => _controls = !_controls);
    if (_controls) _scheduleHide();
  }

  void _switch(int by) {
    ref.read(visualKindProvider.notifier).step(by);
    _toastTimer?.cancel();
    setState(() => _toast = visualName(context, ref.read(visualKindProvider)));
    _toastTimer = Timer(const Duration(milliseconds: 1400), () {
      if (mounted) setState(() => _toast = null);
    });
    if (_controls) _scheduleHide();
  }

  Future<void> _openSettings() async {
    _hide?.cancel();
    await showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xF0101012),
      showDragHandle: true,
      isScrollControlled: true,
      builder: (_) => const _FxSheet(),
    );
    if (mounted && _controls) _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    final q = ref.watch(playerProvider);
    final cur = q.current;
    final kind = ref.watch(visualKindProvider);
    final fx = ref.watch(musicFxProvider);
    final lyricsAsync = cur == null ? null : ref.watch(lyricsProvider(cur.id));
    final lyrics = lyricsAsync?.value;
    // While the lyrics load, keep the layout the previous track had (no flicker on skip).
    if (cur == null) {
      _split = false;
    } else if (lyricsAsync!.hasValue || lyricsAsync.hasError) {
      _split = lyrics != null && !lyrics.isEmpty;
    }
    final noLyrics =
        cur != null &&
        (lyricsAsync!.hasError || (lyrics != null && lyrics.isEmpty));
    final calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final player = ref.read(playerProvider.notifier);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.escape): () =>
            Navigator.of(context).maybePop(),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _switch(1),
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _switch(-1),
        const SingleActivator(LogicalKeyboardKey.space): () =>
            unawaited(player.togglePlay()),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: Colors.black,
          body: TweenAnimationBuilder<double>(
            tween: Tween(end: _split ? 0.5 : 0.0),
            duration: calm ? Duration.zero : const Duration(milliseconds: 380),
            curve: Curves.easeInOutCubic,
            builder: (context, f, _) => LayoutBuilder(
              builder: (context, box) {
                final split = splitVisualScreen(box.biggest, f);
                final e = split.effects;
                final showLyrics =
                    _split && lyrics != null && !lyrics.isEmpty && cur != null;
                return Stack(
                  children: [
                    Positioned.fromRect(
                      rect: e,
                      child: Semantics(
                        container: true,
                        button: !_controls,
                        label: _controls ? null : context.l10n.a11yShowControls,
                        onTap: _controls ? null : _toggleControls,
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: _toggleControls,
                          onHorizontalDragEnd: (d) {
                            final v = d.primaryVelocity ?? 0;
                            if (v.abs() > 200) _switch(v < 0 ? 1 : -1);
                          },
                          child: AmbientVisual(
                            playing: q.playing,
                            kind: kind,
                            seed: cur?.id ?? '',
                            source: fx.source,
                            position: _positionOf(ref),
                            lowPower: fx.lowPower,
                          ),
                        ),
                      ),
                    ),
                    if (showLyrics && split.lyrics.shortestSide > 1)
                      Positioned.fromRect(
                        rect: split.lyrics,
                        child: _LyricsPane(
                          key: ValueKey(cur.id),
                          lyrics: lyrics,
                          side: split.side,
                        ),
                      ),
                    if (noLyrics)
                      Positioned(
                        left: e.left,
                        width: e.width,
                        bottom: 0,
                        child: IgnorePointer(
                          child: AnimatedOpacity(
                            opacity: _controls ? 0 : 1,
                            duration: const Duration(milliseconds: 250),
                            child: SafeArea(
                              top: false,
                              child: Padding(
                                padding: const EdgeInsets.only(bottom: 20),
                                child: Center(
                                  child: _Note(context.l10n.lyricsNone),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ),
                    // Switch name, shown for a moment.
                    Positioned(
                      left: e.left,
                      width: e.width,
                      top: e.top + e.height * 0.12,
                      child: IgnorePointer(
                        child: AnimatedOpacity(
                          opacity: _toast == null ? 0 : 1,
                          duration: const Duration(milliseconds: 200),
                          child: Center(
                            child: Text(
                              _toast ?? '',
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 18,
                                fontWeight: FontWeight.w700,
                                shadows: [
                                  Shadow(color: Pm.accent, blurRadius: 14),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ),
                    Positioned.fromRect(
                      rect: e,
                      child: ExcludeSemantics(
                        excluding: !_controls,
                        child: IgnorePointer(
                          ignoring: !_controls,
                          child: AnimatedOpacity(
                            opacity: _controls ? 1 : 0,
                            duration: const Duration(milliseconds: 250),
                            child: _Controls(
                              track: cur,
                              playing: q.playing,
                              onClose: () => Navigator.of(context).maybePop(),
                              onSettings: _openSettings,
                              onSwitch: () => _switch(1),
                              onPrevious: () {
                                unawaited(player.previous());
                                _scheduleHide();
                              },
                              onPlay: () {
                                unawaited(player.togglePlay());
                                _scheduleHide();
                              },
                              onNext: () {
                                unawaited(player.next());
                                _scheduleHide();
                              },
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                );
              },
            ),
          ),
        ),
      ),
    );
  }
}

/// The lyrics half: a dark panel that fades into the effects at the shared edge.
class _LyricsPane extends StatelessWidget {
  final Lyrics lyrics;
  final bool side;
  const _LyricsPane({super.key, required this.lyrics, required this.side});

  @override
  Widget build(BuildContext context) {
    return DecoratedBox(
      decoration: BoxDecoration(
        gradient: LinearGradient(
          begin: side ? Alignment.centerLeft : Alignment.topCenter,
          end: side ? Alignment.centerRight : Alignment.bottomCenter,
          colors: const [Color(0xE6000000), Color(0xFA000000)],
        ),
      ),
      child: Stack(
        clipBehavior: Clip.none,
        children: [
          // Soft edge into the effects.
          Positioned(
            left: side ? -40 : 0,
            right: side ? null : 0,
            top: side ? 0 : -40,
            bottom: side ? 0 : null,
            width: side ? 40 : null,
            height: side ? null : 40,
            child: IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: side ? Alignment.centerLeft : Alignment.topCenter,
                    end: side ? Alignment.centerRight : Alignment.bottomCenter,
                    colors: const [Color(0x00000000), Color(0xE6000000)],
                  ),
                ),
              ),
            ),
          ),
          Positioned.fill(
            child: SafeArea(
              left: !side,
              top: side,
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 720),
                  child: ScrollingLyrics(
                    lyrics: lyrics,
                    fontSize: side ? 26 : 22,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _Note extends StatelessWidget {
  final String text;
  const _Note(this.text);

  @override
  Widget build(BuildContext context) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
    decoration: BoxDecoration(
      color: Colors.black.withValues(alpha: 0.55),
      borderRadius: BorderRadius.circular(20),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        const Icon(Icons.lyrics_outlined, size: 16, color: Colors.white70),
        const SizedBox(width: 8),
        Flexible(
          child: Text(
            text,
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(color: Colors.white70, fontSize: 13),
          ),
        ),
      ],
    ),
  );
}

class _Controls extends StatelessWidget {
  final Item? track;
  final bool playing;
  final VoidCallback onClose, onSettings, onSwitch, onPrevious, onPlay, onNext;
  const _Controls({
    required this.track,
    required this.playing,
    required this.onClose,
    required this.onSettings,
    required this.onSwitch,
    required this.onPrevious,
    required this.onPlay,
    required this.onNext,
  });

  @override
  Widget build(BuildContext context) {
    final t = track;
    return DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [Color(0xAA000000), Colors.transparent, Color(0x88000000)],
          stops: [0, 0.4, 1],
        ),
      ),
      child: SafeArea(
        child: Column(
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(4, 4, 4, 0),
              child: Row(
                children: [
                  IconButton(
                    tooltip: context.l10n.commonClose,
                    icon: const Icon(Icons.close, color: Colors.white),
                    onPressed: onClose,
                  ),
                  Expanded(
                    child: Column(
                      children: [
                        Text(
                          t?.name ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                          ),
                        ),
                        Text(
                          t?.artistLine ?? '',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white70,
                            fontSize: 13,
                          ),
                        ),
                      ],
                    ),
                  ),
                  IconButton(
                    tooltip: context.l10n.fxTitle,
                    icon: const Icon(Icons.graphic_eq, color: Colors.white),
                    onPressed: onSettings,
                  ),
                  IconButton(
                    tooltip: context.l10n.visualsSwitch,
                    icon: const Icon(Icons.auto_awesome, color: Colors.white),
                    onPressed: onSwitch,
                  ),
                ],
              ),
            ),
            const Spacer(),
            Padding(
              padding: const EdgeInsets.only(bottom: 16),
              child: FittedBox(
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      iconSize: 36,
                      tooltip: context.l10n.a11yPrevious,
                      icon: const Icon(
                        Icons.skip_previous,
                        color: Colors.white,
                      ),
                      onPressed: onPrevious,
                    ),
                    const SizedBox(width: 16),
                    IconButton(
                      iconSize: 56,
                      tooltip: playing
                          ? context.l10n.commonPause
                          : context.l10n.commonPlay,
                      icon: Icon(
                        playing ? Icons.pause_circle : Icons.play_circle,
                        color: Colors.white,
                      ),
                      onPressed: onPlay,
                    ),
                    const SizedBox(width: 16),
                    IconButton(
                      iconSize: 36,
                      tooltip: context.l10n.playerBarForward,
                      icon: const Icon(Icons.skip_next, color: Colors.white),
                      onPressed: onNext,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Effects settings: follow the music (track analysis), live audio (Android, opt-in with the
/// permission explained), and what is driving the effects right now.
class _FxSheet extends ConsumerStatefulWidget {
  const _FxSheet();

  @override
  ConsumerState<_FxSheet> createState() => _FxSheetState();
}

class _FxSheetState extends ConsumerState<_FxSheet> {
  FxPermission?
  _answer; // what the permission prompt said last (shown under the switch)

  Future<void> _toggleLive(bool on) async {
    final r = await ref.read(musicFxProvider.notifier).setLive(on);
    if (mounted) setState(() => _answer = on ? r : null);
  }

  @override
  Widget build(BuildContext context) {
    final fx = ref.watch(musicFxProvider);
    final l10n = context.l10n;
    final calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    final env = fx.source;
    final bpm = env is EnvelopeSource ? env.envelope.bpm.round() : 0;
    final status = switch (fx.mode) {
      FxMode.beat => bpm > 0 ? l10n.fxStatusBeatBpm(bpm) : l10n.fxStatusBeat,
      FxMode.live => l10n.fxStatusLive,
      FxMode.analyzing => l10n.fxStatusAnalyzing,
      FxMode.tempo => l10n.fxStatusTempo,
    };
    final limit = switch (fx.limit) {
      FxLimit.none => null,
      FxLimit.casting => l10n.fxLimitCasting,
      FxLimit.powerSave => l10n.fxLimitPowerSave,
      FxLimit.unsupported => l10n.fxLimitUnsupported,
      FxLimit.failed => l10n.fxLimitFailed,
      FxLimit.liveUnavailable => l10n.fxLimitLive,
    };
    const white = TextStyle(color: Colors.white);
    const dim = TextStyle(color: Colors.white70, fontSize: 13);
    return SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(8, 0, 8, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Text(
                l10n.fxTitle,
                style: const TextStyle(
                  color: Colors.white,
                  fontSize: 20,
                  fontWeight: FontWeight.w800,
                ),
              ),
            ),
            SwitchListTile(
              value: fx.analysisOn,
              onChanged: (v) =>
                  ref.read(musicFxProvider.notifier).setAnalysis(v),
              title: Text(l10n.fxFollowMusic, style: white),
              subtitle: Text(l10n.fxFollowMusicHint, style: dim),
            ),
            if (FxPlatform.canLive)
              SwitchListTile(
                value: fx.liveOn,
                onChanged: (v) => unawaited(_toggleLive(v)),
                title: Text(l10n.fxLiveAudio, style: white),
                subtitle: Text(l10n.fxLiveAudioHint, style: dim),
              ),
            if (_answer == FxPermission.denied ||
                _answer == FxPermission.blocked)
              Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: Row(
                  children: [
                    const Icon(
                      Icons.info_outline,
                      size: 18,
                      color: Colors.white70,
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: Text(
                        _answer == FxPermission.blocked
                            ? l10n.fxLiveBlocked
                            : l10n.fxLiveDenied,
                        style: dim,
                      ),
                    ),
                    if (_answer == FxPermission.blocked)
                      TextButton(
                        onPressed: () =>
                            unawaited(FxPlatform.openAppSettings()),
                        child: Text(l10n.fxOpenSettings),
                      ),
                  ],
                ),
              ),
            const Divider(color: Colors.white12),
            ListTile(
              leading: Icon(switch (fx.mode) {
                FxMode.beat => Icons.graphic_eq,
                FxMode.live => Icons.sensors,
                FxMode.analyzing => Icons.hourglass_top,
                FxMode.tempo => Icons.speed,
              }, color: Pm.accent),
              title: Text(status, style: white),
              subtitle: limit == null && !calm
                  ? null
                  : Text(
                      [?limit, if (calm) l10n.fxCalm].join('\n'),
                      style: dim,
                    ),
            ),
          ],
        ),
      ),
    );
  }
}
