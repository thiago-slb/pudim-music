import 'dart:math' as math;
import 'dart:typed_data';

/// Monotonic clock in seconds, shared by live data and drawing.
final _clock = Stopwatch()..start();
double fxClock() => _clock.elapsedMicroseconds / 1e6;

/// What the music sounds like right now, as the visualizer reads it on every frame. All values
/// 0..1 unless noted. Mutable and reused (no allocation per frame).
class MusicFrame {
  /// Overall loudness.
  double energy = 0;

  /// Low (up to ~120 Hz), middle and high parts of the spectrum.
  double bass = 0, mid = 0, treble = 0;

  /// Attack strength (a drum hit, a strum): spikes and drops quickly.
  double onset = 0;

  /// Beat pulse: 1 right on a beat, fading out before the next one.
  double beat = 0;

  /// Where we are between the last beat and the next (0 on a beat, rising to 1).
  double beatPhase = 0;

  /// Beats so far (alternating effects use its parity). 0 = none yet.
  int beatCount = 0;

  /// Band levels, low to high.
  final Float64List bands;

  MusicFrame([int nBands = 8]) : bands = Float64List(nBands);

  void clear() {
    energy = bass = mid = treble = onset = beat = beatPhase = 0;
    beatCount = 0;
    bands.fillRange(0, bands.length, 0);
  }

  /// [bass]/[mid]/[treble] from [bands] (8 bands: 25-120 Hz, 120-1000 Hz, 1-5.5 kHz).
  void deriveRanges() {
    final n = bands.length;
    double avg(int a, int b) {
      var s = 0.0;
      for (var i = a; i < b; i++) {
        s += bands[i];
      }
      return b > a ? s / (b - a) : 0;
    }

    final lo = math.max(1, n * 2 ~/ 8), hi = math.max(lo + 1, n * 5 ~/ 8);
    bass = avg(0, lo);
    mid = avg(lo, hi);
    treble = avg(hi, n);
  }

  void copyFrom(MusicFrame o) {
    energy = o.energy;
    bass = o.bass;
    mid = o.mid;
    treble = o.treble;
    onset = o.onset;
    beat = o.beat;
    beatPhase = o.beatPhase;
    beatCount = o.beatCount;
    for (var i = 0; i < bands.length && i < o.bands.length; i++) {
      bands[i] = o.bands[i];
    }
  }
}

/// Where the visualizer's music comes from: it fills a [MusicFrame] for a playback position.
abstract class MusicSource {
  /// [position] in seconds of the current track; [now] is a monotonic clock in seconds.
  void sample(double position, double now, MusicFrame out);
}

/// Fallback when there's nothing measured (casting, a podcast, analysis still running or not
/// possible): a steady pulse at [bpm] locked to the playback position, with a slow loudness
/// swell. Honest about being an estimate: softer than the measured sources.
class TempoSource implements MusicSource {
  final double bpm;
  final int seed;
  TempoSource({required this.bpm, this.seed = 0});

  /// Tempo picked per track when nothing better is known (96 to 128 BPM).
  factory TempoSource.seeded(String seed) =>
      TempoSource(bpm: 96.0 + (seed.hashCode.abs() % 33), seed: seed.hashCode);

  @override
  void sample(double position, double now, MusicFrame out) {
    final t = position;
    final beatLen = 60 / bpm;
    final count = (t / beatLen).floor();
    final phase = t / beatLen - count;
    out.beatPhase = phase;
    out.beatCount = count + 1;
    out.beat = math.pow(1 - phase, 3).toDouble() * 0.7;
    final slow =
        0.5 + 0.25 * math.sin(t * 0.37 + seed) + 0.15 * math.sin(t * 0.91);
    out.energy = (0.3 + 0.35 * slow + 0.2 * out.beat).clamp(0.0, 1.0);
    out.onset = out.beat * 0.6;
    final s = seed % 97;
    for (var i = 0; i < out.bands.length; i++) {
      final f = i / out.bands.length;
      final wobble =
          (math.sin(t * (1.3 + f * 3.1) + i * 1.7 + s) *
                  math.cos(t * (0.7 + f * 1.9) + i * 0.6) +
              1) /
          2;
      out.bands[i] =
          (0.15 + 0.5 * wobble * (0.85 - f * 0.35) + out.beat * (1 - f) * 0.5)
              .clamp(0.0, 1.0);
    }
    out.deriveRanges();
  }
}

/// Live analysis of band levels arriving in real time (Android's Visualizer, ~20 per second):
/// automatic gain per band, spectral flux, and an adaptive threshold that turns flux spikes into
/// beats. Silence (or a paused player, which reports zeros) gives no beats.
class LiveAnalyzer implements MusicSource {
  final int nBands;
  final Float64List _ref; // running peak per band (automatic gain)
  final Float64List _norm, _prevNorm;
  final _fluxHist = <double>[];
  double _lastBeat = -1e9;
  double _lastFeed = -1e9;
  final _intervals = <double>[];
  int _beats = 0;
  double _energy = 0, _onset = 0;

  /// Raw level below which a band counts as silent (Visualizer magnitudes are 0..~180).
  static const floor = 1.5;

  LiveAnalyzer({this.nBands = 8})
    : _ref = Float64List(nBands)..fillRange(0, nBands, floor * 4),
      _norm = Float64List(nBands),
      _prevNorm = Float64List(nBands);

  /// Seconds since the last beat that counts as "the beat stopped".
  static const _stale = 2.0;

  /// New measurement: linear band magnitudes [levels] at monotonic time [t] seconds.
  /// Returns true when it is a beat.
  bool feed(List<double> levels, double t) {
    final dt = (_lastFeed < -1e8 ? 0.05 : t - _lastFeed).clamp(0.0, 1.0);
    _lastFeed = t;
    // Peaks decay by half in about 4 s, so the gain follows quieter passages.
    final decay = math.pow(0.5, dt / 4).toDouble();
    var flux = 0.0, sum = 0.0, raw = 0.0;
    for (var b = 0; b < nBands; b++) {
      final v = b < levels.length ? levels[b] : 0.0;
      raw += v;
      _ref[b] = math.max(math.max(_ref[b] * decay, v), floor * 4);
      // Log scale over 30 dB below the running peak.
      final db = 20 * math.log((v + 1e-6) / _ref[b]) / math.ln10;
      final x = v < floor ? 0.0 : ((db + 30) / 30).clamp(0.0, 1.0);
      _prevNorm[b] = _norm[b];
      _norm[b] = x;
      final d = x - _prevNorm[b];
      // Low bands weigh more: kicks and basslines carry the beat.
      if (d > 0) flux += d * (b < nBands / 4 ? 2 : 1);
      sum += x;
    }
    _energy = raw < floor ? 0 : sum / nBands;
    // Adaptive threshold: mean + 1.5 deviations of the last ~1.5 s of flux.
    final hist = _fluxHist;
    var mean = 0.0, sd = 0.0;
    if (hist.isNotEmpty) {
      for (final h in hist) {
        mean += h;
      }
      mean /= hist.length;
      for (final h in hist) {
        sd += (h - mean) * (h - mean);
      }
      sd = math.sqrt(sd / hist.length);
    }
    hist.add(flux);
    if (hist.length > 30) hist.removeAt(0);
    _onset = (flux / math.max(0.6, mean + 3 * sd)).clamp(0.0, 1.0);
    final beat =
        hist.length >= 4 &&
        flux > mean + 1.5 * sd &&
        flux > 0.35 &&
        t - _lastBeat >= 0.28; // at most ~210 BPM
    if (beat) {
      final gap = t - _lastBeat;
      if (gap < _stale) {
        _intervals.add(gap);
        if (_intervals.length > 8) _intervals.removeAt(0);
      } else {
        _intervals.clear();
      }
      _lastBeat = t;
      _beats++;
    }
    return beat;
  }

  /// Typical time between beats lately (median), null until a few beats came in.
  double? get beatInterval {
    if (_intervals.length < 3) return null;
    final s = List<double>.of(_intervals)..sort();
    return s[s.length ~/ 2];
  }

  @override
  void sample(double position, double now, MusicFrame out) {
    // No data for a while (stream stopped): read as silence.
    if (now - _lastFeed > 0.5) {
      out.clear();
      return;
    }
    out.energy = _energy;
    out.onset = _onset;
    for (var b = 0; b < out.bands.length && b < nBands; b++) {
      out.bands[b] = _norm[b];
    }
    out.deriveRanges();
    final since = now - _lastBeat;
    out.beat = since < 0 || since > 0.6 ? 0 : math.exp(-since / 0.12);
    out.beatCount = _beats;
    final ibi = beatInterval;
    out.beatPhase = ibi == null || since > _stale
        ? 0
        : (since / ibi).clamp(0.0, 1.0);
  }
}
