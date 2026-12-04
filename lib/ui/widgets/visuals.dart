import 'dart:math';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:material_ui/material_ui.dart';
import 'package:flutter/scheduler.dart';

import '../../audio/fx/music_frame.dart';
import '../theme.dart';

/// Animated visualizations for the Now Playing screen (glass theme) and its full-screen view.
///
/// They follow the music through a [MusicSource] read at the playback position on every frame
/// (lib/audio/fx): loudness and bass swell sizes and glow, beats fire pulses and shock rings,
/// attacks kick the particles, band levels raise the bars. Without a source they pulse at a tempo
/// picked per track. Paused, they settle into a calm drift; with "reduce motion" on, they only
/// breathe slowly with the loudness (no pulses or flashes).
enum VisualKind { waves, swirl, bars, nebula }

class AmbientVisual extends StatefulWidget {
  final bool playing;
  final VisualKind kind;

  /// Changes the shapes (and the fallback tempo) per track (any stable value, e.g. the track id).
  final String seed;

  /// What the music is doing; null = tempo pulse picked from [seed].
  final MusicSource? source;

  /// Playback position in seconds (read every frame); null = the visual's own clock.
  final double Function()? position;

  /// Battery saver: draws at half the frame rate.
  final bool lowPower;

  const AmbientVisual({
    super.key,
    required this.playing,
    required this.kind,
    this.seed = '',
    this.source,
    this.position,
    this.lowPower = false,
  });

  @override
  State<AmbientVisual> createState() => _AmbientVisualState();
}

/// What the painter reads: smoothed music plus the animation clock.
class _FxState extends ChangeNotifier {
  final music = MusicFrame();
  double time = 0;
  bool odd = false; // flips on every beat (alternating colors)

  /// Falling caps of the bars (one per bar, resized by the painter).
  Float64List peaks = Float64List(0);
  double peaksAt = 0;

  /// Shock rings: start time and strength of the last two beats.
  double ringAt = -10, ringPower = 0, ringAt2 = -10, ringPower2 = 0;

  void tick() => notifyListeners();
}

class _AmbientVisualState extends State<AmbientVisual>
    with SingleTickerProviderStateMixin {
  late final Ticker _ticker = createTicker(_tick);
  final _fx = _FxState();
  final _raw = MusicFrame();
  Duration _last = Duration.zero;
  double _speed = 0.15;
  double _play = 0; // eases 0 (paused) .. 1 (playing)
  bool _calm = false;
  int _lastBeat = 0;
  int _frame = 0;
  TempoSource? _fallback;

  @override
  void initState() {
    super.initState();
    _speed = widget.playing ? 1 : 0.15;
    _play = widget.playing ? 1 : 0;
    _ticker.start();
  }

  MusicSource get _source {
    final s = widget.source;
    if (s != null) return s;
    final f = _fallback;
    if (f != null && f.seed == widget.seed.hashCode) return f;
    return _fallback = TempoSource.seeded(widget.seed);
  }

  void _tick(Duration now) {
    final dt = ((now - _last).inMicroseconds / 1e6).clamp(0.0, 0.1);
    _last = now;
    final playing = widget.playing;
    // Eases between full motion (playing) and a slow drift (paused).
    final want = playing ? 1.0 : 0.15;
    _speed += (want - _speed) * min(1, dt * 2.5);
    _play += ((playing ? 1.0 : 0.0) - _play) * min(1, dt * 3);
    _fx.time += dt * _speed * (_calm ? 0.3 : 1);

    final pos = widget.position?.call() ?? _fx.time;
    _source.sample(pos, fxClock(), _raw);

    // Smoothing: quick to rise, slower to fall (no jitter); much slower in calm mode.
    final up = 1 - exp(-dt / (_calm ? 0.8 : 0.035));
    final down = 1 - exp(-dt / (_calm ? 1.6 : 0.22));
    double ease(double cur, double target) =>
        cur + (target - cur) * (target > cur ? up : down);
    final m = _fx.music;
    final level = 0.25 + 0.75 * _play; // paused: quiet, not frozen loud
    m.energy = ease(m.energy, _raw.energy * level);
    m.bass = ease(m.bass, _raw.bass * level);
    m.mid = ease(m.mid, _raw.mid * level);
    m.treble = ease(m.treble, _raw.treble * level);
    for (var i = 0; i < m.bands.length; i++) {
      m.bands[i] = ease(m.bands[i], _raw.bands[i] * level);
    }
    if (_calm) {
      m.beat = 0;
      m.onset = 0;
      m.beatPhase = 0;
    } else {
      m.beat = _raw.beat * _play;
      m.onset = ease(m.onset, _raw.onset * _play);
      m.beatPhase = _raw.beatPhase;
      if (_raw.beatCount != _lastBeat && _raw.beat > 0.5 && _play > 0.5) {
        // A new beat: a shock ring, as strong as the attack behind it.
        _fx.odd = !_fx.odd;
        _fx.ringAt2 = _fx.ringAt;
        _fx.ringPower2 = _fx.ringPower;
        _fx.ringAt = _fx.time;
        _fx.ringPower = (0.45 + 0.55 * max(_raw.onset, _raw.bass)).clamp(
          0.0,
          1.0,
        );
      }
    }
    _lastBeat = _raw.beatCount;
    m.beatCount = _raw.beatCount;

    // Battery saver: every other frame.
    if (widget.lowPower && (_frame++).isOdd) return;
    _fx.tick();
  }

  @override
  void dispose() {
    _ticker.dispose();
    _fx.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    _calm = MediaQuery.maybeDisableAnimationsOf(context) ?? false;
    // Decorative: nothing for a screen reader (the panel or screen around it is labelled).
    return ExcludeSemantics(
      child: RepaintBoundary(
        child: CustomPaint(
          painter: _VisualPainter(
            fx: _fx,
            kind: widget.kind,
            seed: widget.seed.hashCode,
            accent: Pm.accent,
          ),
          size: Size.infinite,
        ),
      ),
    );
  }
}

class _VisualPainter extends CustomPainter {
  final _FxState fx;
  final VisualKind kind;
  final int seed;
  final Color accent;
  _VisualPainter({
    required this.fx,
    required this.kind,
    required this.seed,
    required this.accent,
  }) : super(repaint: fx);

  double get t => fx.time;
  MusicFrame get m => fx.music;

  /// Level of bar [i] of [n]: the band levels spread across the bars (low to high, like a
  /// spectrum), with a small per-bar shimmer that the attacks stir.
  double barLevel(int i, int n) {
    final nb = m.bands.length;
    final x = i / max(1, n - 1) * (nb - 1);
    final b0 = x.floor().clamp(0, nb - 1);
    final b1 = min(b0 + 1, nb - 1);
    final base = m.bands[b0] + (m.bands[b1] - m.bands[b0]) * (x - b0);
    final s = seed % 97;
    final shimmer =
        sin(t * (2.1 + (i % 7) * 0.37) + i * 1.7 + s) * (0.04 + 0.12 * m.onset);
    final kick = m.beat * (1 - i / n) * 0.12;
    return (base * 0.92 + shimmer + kick).clamp(0.02, 1.0);
  }

  /// A color around the accent, [shift] turns the hue (degrees).
  Color tone(double shift, {double light = 0.6, double alpha = 1}) {
    final h = HSLColor.fromColor(accent);
    return h
        .withHue((h.hue + shift) % 360)
        .withSaturation(max(0.55, h.saturation))
        .withLightness(light.clamp(0.0, 1.0))
        .toColor()
        .withValues(alpha: alpha.clamp(0.0, 1.0));
  }

  @override
  void paint(Canvas canvas, Size size) {
    if (size.isEmpty) return;
    canvas.drawRect(Offset.zero & size, Paint()..color = Colors.black);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    switch (kind) {
      case VisualKind.waves:
        _waves(canvas, size);
      case VisualKind.swirl:
        _swirl(canvas, size);
        _rings(canvas, size);
      case VisualKind.bars:
        _bars(canvas, size);
      case VisualKind.nebula:
        _nebula(canvas, size);
        _rings(canvas, size);
    }
    canvas.restore();
  }

  /// Shock rings from the center on each beat.
  void _rings(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    for (final (at, power) in [
      (fx.ringAt, fx.ringPower),
      (fx.ringAt2, fx.ringPower2),
    ]) {
      final age = t - at;
      if (age < 0 || age > 0.9 || power <= 0) continue;
      final k = age / 0.9;
      final r = s.shortestSide * (0.12 + 0.5 * Curves.easeOut.transform(k));
      canvas.drawCircle(
        c,
        r,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 2 + 6 * (1 - k) * power
          ..color = tone(
            fx.odd ? 25 : -25,
            light: 0.7,
            alpha: 0.5 * (1 - k) * power,
          )
          ..blendMode = BlendMode.plus,
      );
    }
  }

  /// Glowing ribbons across the screen, mirrored around the middle: the loudness sets the
  /// height, the bass the glow, the highs the fine ripples; beats flash them.
  void _waves(Canvas canvas, Size s) {
    final mid = s.height / 2;
    final e = m.energy;
    for (var k = 0; k < 5; k++) {
      final path = Path();
      final amp = s.height * (0.06 + 0.3 * e + 0.06 * m.beat) * (1 - k * 0.14);
      final freq = 1.5 + k * 0.7;
      final ripple = 0.2 + 0.5 * m.treble;
      for (var x = 0.0; x <= s.width; x += 4) {
        final u = x / s.width;
        final env = sin(pi * u); // calm at the edges
        final y =
            mid +
            env *
                amp *
                (sin(u * freq * 2 * pi + t * (1.2 + k * 0.45) + k) * 0.7 +
                    sin(u * freq * 5.3 + t * 2.1 - k) * ripple * 0.6);
        x == 0 ? path.moveTo(x, y) : path.lineTo(x, y);
      }
      final color = tone(k * 18.0 - 30, light: 0.55 + k * 0.06 + 0.1 * m.beat);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 5 - k * 0.8 + 6 * m.bass
          ..color = color.withValues(alpha: 0.25 + 0.3 * m.bass)
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8)
          ..blendMode = BlendMode.plus,
      );
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.4 + 1.2 * m.beat
          ..color = color.withValues(alpha: 0.75 + 0.25 * m.beat)
          ..blendMode = BlendMode.plus,
      );
      // Reflection
      canvas.save();
      canvas.translate(0, 2 * mid);
      canvas.scale(1, -1);
      canvas.drawPath(
        path,
        Paint()
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.2
          ..color = color.withValues(alpha: 0.18)
          ..blendMode = BlendMode.plus,
      );
      canvas.restore();
    }
  }

  /// Particles turning around the center: the loudness widens the orbits, beats push them out,
  /// attacks make them sparkle; the core glows with the bass.
  void _swirl(Canvas canvas, Size s) {
    final c = s.center(Offset.zero);
    final maxR = s.shortestSide * 0.48;
    final rnd = Random(seed);
    const n = 180;
    final specs = [
      for (var i = 0; i < n; i++)
        (
          ring: rnd.nextDouble(),
          a0: rnd.nextDouble() * 2 * pi,
          sz: rnd.nextDouble(),
        ),
    ];
    final e = m.energy;
    final push = 1 + 0.1 * m.beat;
    for (var ghost = 3; ghost >= 0; ghost--) {
      final tt = t - ghost * 0.035;
      final alpha = ghost == 0 ? 0.95 : 0.16 / ghost;
      for (final p in specs) {
        final r = maxR * (0.12 + 0.88 * p.ring) * (0.78 + 0.3 * e) * push;
        final speed = 0.25 + (1 - p.ring) * 0.9;
        final a = p.a0 + tt * speed * (p.ring > 0.5 ? 1 : -1);
        final wob = sin(tt * 2 + p.a0 * 3) * 6 * e;
        final o = c + Offset(cos(a) * (r + wob), sin(a) * (r + wob) * 0.82);
        // Attacks light up the outer particles, more so with bright (treble) sounds.
        final spark = m.onset * p.ring * (0.5 + m.treble);
        canvas.drawCircle(
          o,
          0.8 + p.sz * 2.4 * (0.6 + e) + 1.5 * spark,
          Paint()
            ..color = tone(
              p.ring * 120 - 40,
              light: 0.6 + 0.2 * spark,
              alpha: alpha,
            )
            ..blendMode = BlendMode.plus,
        );
      }
    }
    // Soft core that glows with the bass and pulses on the beat.
    final pe = 0.6 * m.bass + 0.5 * m.beat;
    final cr = maxR * (0.2 + 0.12 * pe);
    canvas.drawCircle(
      c,
      cr,
      Paint()
        ..shader = ui.Gradient.radial(c, cr, [
          tone(0, light: 0.75, alpha: 0.45 + 0.4 * pe),
          tone(0, alpha: 0),
        ])
        ..blendMode = BlendMode.plus,
    );
  }

  /// Spectrum bars from the band levels, with falling peak caps and a floor reflection.
  void _bars(Canvas canvas, Size s) {
    final n = (s.width / 14).clamp(16, 64).round();
    final w = s.width / n;
    final floor = s.height * 0.72;
    final top = floor - s.height * 0.06;
    if (fx.peaks.length != n) fx.peaks = Float64List(n);
    final dt = (t - fx.peaksAt).clamp(0.0, 0.1);
    fx.peaksAt = t;
    for (var i = 0; i < n; i++) {
      final lv = barLevel(i, n);
      final h = top * lv;
      final x = i * w + w * 0.15;
      final bw = w * 0.7;
      final rect = Rect.fromLTWH(x, floor - h, bw, h);
      final colors = [
        tone(-40, light: 0.45),
        tone(20, light: 0.65 + 0.15 * m.beat),
      ];
      canvas.drawRect(
        rect,
        Paint()
          ..shader = ui.Gradient.linear(
            rect.bottomLeft,
            Offset(x, floor - top),
            colors,
          ),
      );
      // Peak: jumps up with the bar, then falls slowly.
      final p = fx.peaks[i] = max(lv, fx.peaks[i] - dt * 0.35);
      final py = floor - top * p - 4;
      canvas.drawRect(
        Rect.fromLTWH(x, py, bw, 3),
        Paint()..color = tone(30, light: 0.8),
      );
      // Reflection on the floor.
      final rh = min(h * 0.45, s.height - floor);
      canvas.drawRect(
        Rect.fromLTWH(x, floor + 2, bw, rh),
        Paint()
          ..shader = ui.Gradient.linear(
            Offset(x, floor),
            Offset(x, floor + rh),
            [tone(0, alpha: 0.35), tone(0, alpha: 0)],
          ),
      );
    }
  }

  /// Colored clouds drifting and blending (swelling with the bass), with a star in the middle
  /// that turns faster when it's loud and flares on the beat.
  void _nebula(Canvas canvas, Size s) {
    final e = m.energy;
    for (var k = 0; k < 6; k++) {
      final o = Offset(
        s.width * (0.5 + 0.38 * sin(t * (0.21 + k * 0.05) + k * 1.3)),
        s.height * (0.5 + 0.36 * cos(t * (0.17 + k * 0.04) + k * 2.1)),
      );
      final r =
          s.shortestSide *
          (0.33 + 0.12 * sin(t * 0.5 + k)) *
          (0.75 + 0.35 * e + 0.25 * m.bass);
      canvas.drawCircle(
        o,
        r,
        Paint()
          ..shader = ui.Gradient.radial(o, r, [
            tone(k * 35.0 - 60, light: 0.55, alpha: 0.35 + 0.2 * m.mid),
            tone(k * 35.0 - 60, alpha: 0),
          ])
          ..blendMode = BlendMode.plus,
      );
    }
    final c = s.center(Offset.zero);
    final pe = 0.7 * m.beat + 0.3 * m.onset;
    final arms = 6 + seed.abs() % 4;
    final star = Path();
    for (var i = 0; i <= arms * 2; i++) {
      final a = i * pi / arms + t * (0.2 + 0.25 * e);
      final r = s.shortestSide * (i.isEven ? 0.15 + 0.12 * pe : 0.05);
      final p = c + Offset(cos(a) * r, sin(a) * r);
      i == 0 ? star.moveTo(p.dx, p.dy) : star.lineTo(p.dx, p.dy);
    }
    star.close();
    canvas.drawPath(
      star,
      Paint()
        ..color = tone(20, light: 0.8, alpha: 0.3 + 0.45 * pe)
        ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 6)
        ..blendMode = BlendMode.plus,
    );
  }

  @override
  bool shouldRepaint(_VisualPainter old) =>
      old.fx != fx ||
      old.kind != kind ||
      old.seed != seed ||
      old.accent != accent;
}
