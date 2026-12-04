import 'dart:async';

import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../api/models.dart';
import '../../audio/player.dart';
import '../../l10n/l10n.dart';
import '../../ui/theme.dart';

/// Auto-follow of the current lyric line: following until the user scrolls by hand, then paused
/// until [resumeAfter] without touching (or [resume], the "back to current line" button).
class LyricsFollow {
  final Duration resumeAfter;
  final DateTime Function() _now;
  bool _touching = false;
  DateTime? _touchedAt;

  LyricsFollow({
    this.resumeAfter = const Duration(seconds: 5),
    DateTime Function()? now,
  }) : _now = now ?? DateTime.now;

  /// The user started (or keeps) scrolling: drag, fling, mouse wheel.
  void userScroll() {
    _touching = true;
    _touchedAt = _now();
  }

  /// The user's scroll came to rest: the resume countdown starts now. Ignored when the user
  /// wasn't scrolling (a fling that ends after "back to current line" was pressed).
  void userScrollEnd() {
    if (!_touching) return;
    _touching = false;
    _touchedAt = _now();
  }

  void resume() {
    _touching = false;
    _touchedAt = null;
  }

  bool get following =>
      !_touching &&
      (_touchedAt == null || _now().difference(_touchedAt!) >= resumeAfter);

  /// Time left until following again by itself (null when following or still touching).
  Duration? get resumesIn {
    if (following || _touching || _touchedAt == null) return null;
    final left = resumeAfter - _now().difference(_touchedAt!);
    return left.isNegative ? Duration.zero : left;
  }
}

/// Lyrics that scroll freely. Synced ones follow the song (the current line highlighted, kept a
/// bit above the middle), pause while the user scrolls and come back after a few seconds or with
/// the "back to current line" button; tapping a line jumps there. Unsynced ones just scroll.
class ScrollingLyrics extends ConsumerStatefulWidget {
  final Lyrics lyrics;

  /// Base size of the lines (before the user's text scale).
  final double fontSize;
  const ScrollingLyrics({super.key, required this.lyrics, this.fontSize = 22});

  @override
  ConsumerState<ScrollingLyrics> createState() => _ScrollingLyricsState();
}

class _ScrollingLyricsState extends ConsumerState<ScrollingLyrics> {
  final _scroll = ScrollController();
  final _keys = <int, GlobalKey>{};
  final _follow = LyricsFollow();
  Timer? _resume;
  int _shown = -2; // line last scrolled to (-2 = none: re-center)
  bool _first = true; // opening: jump to the line instead of gliding

  GlobalKey _key(int i) => _keys.putIfAbsent(i, GlobalKey.new);

  @override
  void dispose() {
    _resume?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  bool get _calm => MediaQuery.maybeDisableAnimationsOf(context) ?? false;

  void _center(int i, {bool animate = true}) {
    if (i < 0) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final ctx = _keys[i]?.currentContext;
      if (ctx == null || !ctx.mounted || !_follow.following) return;
      final quick = !animate || _calm;
      unawaited(
        Scrollable.ensureVisible(
          ctx,
          alignment: 0.4,
          duration: quick ? Duration.zero : const Duration(milliseconds: 450),
          curve: Curves.easeOutCubic,
        ),
      );
    });
  }

  bool _onScroll(UserScrollNotification n) {
    if (n.direction == ScrollDirection.idle) {
      if (_follow.following) return false;
      _follow.userScrollEnd();
      _resume?.cancel();
      _resume = Timer(_follow.resumeAfter, () {
        if (!mounted) return;
        _follow.resume(); // the countdown is over (the timer is the clock here)
        setState(() => _shown = -2); // re-center on the current line
      });
    } else {
      _resume?.cancel();
      _follow.userScroll();
    }
    setState(() {});
    return false;
  }

  void _backToCurrent() {
    _resume?.cancel();
    _follow.resume();
    setState(() => _shown = -2);
  }

  @override
  Widget build(BuildContext context) {
    final l = widget.lyrics;
    final synced = l.synced;
    // Rebuilds only when the current line changes, not on every position tick.
    final idx = synced
        ? ref.watch(
            positionProvider.select((p) => l.indexAt(p.value ?? Duration.zero)),
          )
        : -1;
    if (synced && _follow.following && idx != _shown) {
      _center(idx, animate: !_first);
      _shown = idx;
      _first = false;
    }
    final scaler = MediaQuery.textScalerOf(context)
        .clamp(minScaleFactor: 0.8, maxScaleFactor: 2);
    final dur = _calm ? Duration.zero : const Duration(milliseconds: 220);
    return LayoutBuilder(
      builder: (context, box) {
        // Room above and below so the first and last lines can reach the middle.
        final pad = synced ? box.maxHeight * 0.4 : 24.0;
        final list = NotificationListener<UserScrollNotification>(
          onNotification: _onScroll,
          child: ShaderMask(
            shaderCallback: (r) => const LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [
                Colors.transparent,
                Colors.white,
                Colors.white,
                Colors.transparent,
              ],
              stops: [0, 0.12, 0.88, 1],
            ).createShader(r),
            blendMode: BlendMode.dstIn,
            child: MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: scaler),
              child: SingleChildScrollView(
                controller: _scroll,
                padding: EdgeInsets.fromLTRB(24, pad, 24, pad),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    for (var i = 0; i < l.lines.length; i++)
                      _line(i, idx, synced, dur),
                  ],
                ),
              ),
            ),
          ),
        );
        final paused = synced && !_follow.following;
        return Stack(
          children: [
            Positioned.fill(child: list),
            if (synced)
              Positioned(
                left: 0,
                right: 0,
                bottom: 12,
                child: Center(
                  // Hidden: not read either (it only shows while following is paused).
                  child: ExcludeSemantics(
                    excluding: !paused,
                    child: IgnorePointer(
                      ignoring: !paused,
                      child: AnimatedOpacity(
                        opacity: paused ? 1 : 0,
                        duration: dur,
                        child: FilledButton.tonalIcon(
                          onPressed: _backToCurrent,
                          icon: const Icon(Icons.my_location, size: 18),
                          label: Text(context.l10n.lyricsBackToCurrent),
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.black.withValues(
                              alpha: 0.6,
                            ),
                            foregroundColor: Colors.white,
                            visualDensity: VisualDensity.compact,
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }

  Widget _line(int i, int idx, bool synced, Duration dur) {
    final line = widget.lyrics.lines[i];
    final text = line.text.trim().isEmpty ? '♪' : line.text.trim();
    // -1 sung, 0 current (or unsynced), 1 still to come.
    final state = !synced || i == idx ? 0 : (i < idx ? -1 : 1);
    final current = synced && i == idx;
    final style = TextStyle(
      fontSize: widget.fontSize,
      height: 1.3,
      fontWeight: current ? FontWeight.w800 : FontWeight.w600,
      color: Colors.white.withValues(
        alpha: switch (state) {
          0 => synced ? 1.0 : 0.9,
          -1 => 0.4,
          _ => 0.62,
        },
      ),
      shadows: current
          ? [Shadow(color: Pm.accent.withValues(alpha: 0.9), blurRadius: 18)]
          : const [],
    );
    final body = Padding(
      key: _key(i),
      padding: const EdgeInsets.symmetric(vertical: 7),
      child: AnimatedDefaultTextStyle(
        duration: dur,
        style: style,
        textAlign: TextAlign.center,
        child: Text(text, softWrap: true),
      ),
    );
    final start = line.start;
    if (!synced || start == null) return body;
    // Each line its own node ("…, selected" on the one being sung); a double tap jumps there. The
    // current line is not a live region: it changes every few seconds and would talk over
    // everything else.
    return Semantics(
      container: true,
      button: true,
      selected: current,
      onTapHint: context.l10n.a11yJumpToLine,
      child: MouseRegion(
        cursor: SystemMouseCursors.click,
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: () {
            unawaited(ref.read(playerProvider.notifier).seek(start));
            _backToCurrent();
          },
          child: body,
        ),
      ),
    );
  }
}
