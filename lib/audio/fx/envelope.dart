import 'dart:math' as math;
import 'dart:typed_data';

import 'music_frame.dart';

/// Sample rate (mono) the decoders hand to [analyzePcm]. 11 kHz keeps everything up to 5.5 kHz,
/// plenty for loudness, bass and attacks, at a quarter of the work of 44.1 kHz.
const kAnalysisRate = 11025;

/// Frequency bands kept per frame (log-spaced, low to high).
const kFxBands = 8;

/// Band edges in Hz (one more than [kFxBands]); the last one is capped at Nyquist.
const _bandEdges = [25.0, 60, 120, 250, 500, 1000, 2000, 3500, 5512];

/// Below this level (dBFS) a frame counts as silence: no beats, no energy.
const _silenceDb = -55.0;

/// Time-indexed description of a track's sound, computed once per track (see [analyzePcm]) and
/// looked up at the playback position on every frame by the visualizer.
///
/// Per frame (about 43 per second): loudness, attack strength and [kFxBands] band levels, all
/// 0..255 relative to the track itself (a quiet song still moves). Plus the beat times found by
/// beat tracking, in seconds, and the tempo.
class AudioEnvelope {
  final double frameRate;
  final Uint8List energy;
  final Uint8List onset;

  /// frames × [kFxBands], frame-major.
  final Uint8List bands;

  /// Beat times in seconds, ascending.
  final Float32List beats;

  /// Beats per minute, 0 when the track has no steady beat (or is silent).
  final double bpm;

  AudioEnvelope({
    required this.frameRate,
    required this.energy,
    required this.onset,
    required this.bands,
    required this.beats,
    required this.bpm,
  }) : assert(energy.length == onset.length),
       assert(bands.length == energy.length * kFxBands);

  int get frames => energy.length;
  double get seconds => frames / frameRate;

  /// Index of the last beat at or before [t] seconds, -1 when none.
  int beatIndexAt(double t) {
    var lo = 0, hi = beats.length - 1, ans = -1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      if (beats[mid] <= t) {
        ans = mid;
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return ans;
  }

  /// Fills [out] with the sound at [t] seconds (interpolated between frames). Before the start and
  /// after the end it reads as silence.
  void sample(double t, MusicFrame out) {
    final f = t * frameRate;
    if (frames == 0 || f < 0 || f > frames - 1 || t.isNaN) {
      out.clear();
      return;
    }
    final i0 = f.floor().clamp(0, frames - 1);
    final i1 = math.min(i0 + 1, frames - 1);
    final w = f - i0;
    double lerp(Uint8List a, int s0, int s1) =>
        (a[s0] + (a[s1] - a[s0]) * w) / 255.0;
    out.energy = lerp(energy, i0, i1);
    out.onset = lerp(onset, i0, i1);
    for (var b = 0; b < kFxBands; b++) {
      out.bands[b] = lerp(bands, i0 * kFxBands + b, i1 * kFxBands + b);
    }
    out.deriveRanges();
    final bi = beatIndexAt(t);
    if (bi < 0) {
      out.beat = 0;
      out.beatPhase = 0;
      out.beatCount = 0;
      return;
    }
    final since = t - beats[bi];
    out.beat = beatPulse(since);
    out.beatCount = bi + 1;
    final next = bi + 1 < beats.length ? beats[bi + 1] : null;
    final gap = next != null
        ? next - beats[bi]
        : (bpm > 0 ? 60 / bpm : double.infinity);
    out.beatPhase = gap.isFinite && gap > 0 ? (since / gap).clamp(0.0, 1.0) : 0;
    // A long stretch without beats (a break) fades the pulse instead of holding the phase.
    if (since > 2.5 * (gap.isFinite ? gap : 1)) out.beatPhase = 0;
  }

  static const _magic = 0x31584650; // "PFX1"

  /// Compact binary form for the on-disk cache.
  Uint8List toBytes() {
    final headLen = 4 * 5;
    final len = headLen + frames * (2 + kFxBands) + beats.length * 4;
    final out = Uint8List(len);
    final bd = ByteData.sublistView(out);
    bd.setUint32(0, _magic, Endian.little);
    bd.setFloat32(4, frameRate, Endian.little);
    bd.setUint32(8, frames, Endian.little);
    bd.setFloat32(12, bpm, Endian.little);
    bd.setUint32(16, beats.length, Endian.little);
    var o = headLen;
    out.setRange(o, o += frames, energy);
    out.setRange(o, o += frames, onset);
    out.setRange(o, o += frames * kFxBands, bands);
    for (final b in beats) {
      bd.setFloat32(o, b, Endian.little);
      o += 4;
    }
    return out;
  }

  /// Reads [toBytes]; null when the data is damaged or from another version.
  static AudioEnvelope? fromBytes(Uint8List data) {
    try {
      if (data.length < 20) return null;
      final bd = ByteData.sublistView(data);
      if (bd.getUint32(0, Endian.little) != _magic) return null;
      final rate = bd.getFloat32(4, Endian.little);
      final n = bd.getUint32(8, Endian.little);
      final bpm = bd.getFloat32(12, Endian.little);
      final nb = bd.getUint32(16, Endian.little);
      if (data.length != 20 + n * (2 + kFxBands) + nb * 4) return null;
      if (!(rate > 0) || !bpm.isFinite) return null;
      var o = 20;
      final e = Uint8List.fromList(data.sublist(o, o += n));
      final on = Uint8List.fromList(data.sublist(o, o += n));
      final bands = Uint8List.fromList(data.sublist(o, o += n * kFxBands));
      final beats = Float32List(nb);
      for (var i = 0; i < nb; i++) {
        beats[i] = bd.getFloat32(o, Endian.little);
        o += 4;
      }
      return AudioEnvelope(
        frameRate: rate,
        energy: e,
        onset: on,
        bands: bands,
        beats: beats,
        bpm: bpm,
      );
    } catch (_) {
      return null;
    }
  }
}

/// Pulse shape after a beat: 1 right on it, fading out within about 0.4 s.
double beatPulse(double since) {
  if (since < 0 || since > 0.6) return 0;
  return math.exp(-since / 0.12);
}

/// 16-bit little-endian PCM (what the native decoders return) to floats in -1..1.
Float32List pcm16ToFloat(Uint8List bytes) {
  final n = bytes.length ~/ 2;
  final bd = ByteData.sublistView(bytes);
  final out = Float32List(n);
  for (var i = 0; i < n; i++) {
    out[i] = bd.getInt16(i * 2, Endian.little) / 32768.0;
  }
  return out;
}

/// Analyzes a whole track: mono [samples] at [sampleRate] (normally [kAnalysisRate]).
///
/// Per frame (window 512 at 11 kHz, hop 256, ~43 frames/s): RMS loudness, band levels from an
/// FFT, and spectral flux (how much the log spectrum grew since the previous frame: the classic
/// onset strength). The tempo comes from the autocorrelation of the onset strength (with a mild
/// preference for ~120 BPM to settle double/half ambiguity), and the beats from dynamic
/// programming over it (Ellis 2007, the method librosa's beat tracker uses): the beat sequence
/// that best lands on strong onsets while keeping a steady period. Silence gives no beats.
///
/// Pure Dart and synchronous: run it in an isolate (`Isolate.run`).
AudioEnvelope analyzePcm(Float32List samples, int sampleRate) {
  // Window ~46 ms (512 at 11 kHz): fine time detail for attacks, 21.5 Hz bins for the bass.
  var win = 1;
  while (win < sampleRate * 0.046) {
    win <<= 1;
  }
  final hop = win ~/ 2;
  final frameRate = sampleRate / hop;
  final nFrames = samples.isEmpty ? 0 : (samples.length / hop).ceil();
  final nBins = win ~/ 2 + 1;

  final fft = _Fft(win);
  final hann = Float64List(win);
  for (var i = 0; i < win; i++) {
    hann[i] = 0.5 - 0.5 * math.cos(2 * math.pi * i / win);
  }
  // Band of each FFT bin (-1 = outside every band).
  final binBand = Int32List(nBins)..fillRange(0, nBins, -1);
  final binHz = sampleRate / win;
  final bandBins = Int32List(kFxBands);
  for (var k = 1; k < nBins; k++) {
    final hz = k * binHz;
    for (var b = 0; b < kFxBands; b++) {
      if (hz >= _bandEdges[b] &&
          (hz < _bandEdges[b + 1] || b == kFxBands - 1)) {
        if (hz <= sampleRate / 2) {
          binBand[k] = b;
          bandBins[b]++;
        }
        break;
      }
    }
  }

  final energyDb = Float64List(nFrames);
  final bandDb = Float64List(nFrames * kFxBands);
  final flux = Float64List(nFrames);
  final re = Float64List(win), im = Float64List(win);
  var prevLog = Float64List(nBins), curLog = Float64List(nBins);
  final bandSum = Float64List(kFxBands);

  for (var f = 0; f < nFrames; f++) {
    // Frame f is centred on sample f*hop (zero padding past both ends).
    final start = f * hop - win ~/ 2;
    var sq = 0.0;
    for (var i = 0; i < win; i++) {
      final s = start + i;
      final v = s >= 0 && s < samples.length ? samples[s] : 0.0;
      sq += v * v;
      re[i] = v * hann[i];
      im[i] = 0;
    }
    energyDb[f] = 10 * math.log(sq / win + 1e-12) / math.ln10;
    fft.transform(re, im);
    bandSum.fillRange(0, kFxBands, 0);
    var fl = 0.0;
    for (var k = 0; k < nBins; k++) {
      // Magnitude relative to a full-scale sine (window gain win/4).
      final mag = math.sqrt(re[k] * re[k] + im[k] * im[k]) / (win / 4);
      final lg = math.log(1 + 1000 * mag);
      curLog[k] = lg;
      if (f > 0) {
        final d = lg - prevLog[k];
        if (d > 0) fl += d;
      }
      final b = binBand[k];
      if (b >= 0) bandSum[b] += mag * mag;
    }
    flux[f] = fl;
    for (var b = 0; b < kFxBands; b++) {
      final p = bandBins[b] == 0 ? 0.0 : bandSum[b] / bandBins[b];
      bandDb[f * kFxBands + b] = 10 * math.log(p + 1e-12) / math.ln10;
    }
    final t = prevLog;
    prevLog = curLog;
    curLog = t;
  }

  // Silent frames carry no attack (avoids beats on dither noise and fade tails).
  final silent = List<bool>.generate(nFrames, (f) => energyDb[f] < _silenceDb);
  for (var f = 0; f < nFrames; f++) {
    if (silent[f]) flux[f] = 0;
  }

  final energy = Uint8List(nFrames);
  final onset = Uint8List(nFrames);
  final bands = Uint8List(nFrames * kFxBands);
  final loud = [
    for (var f = 0; f < nFrames; f++)
      if (!silent[f]) energyDb[f],
  ];
  if (loud.isEmpty) {
    return AudioEnvelope(
      frameRate: frameRate,
      energy: energy,
      onset: onset,
      bands: bands,
      beats: Float32List(0),
      bpm: 0,
    );
  }

  // Loudness: the top (95th percentile) maps to 1, 30 dB below it to 0.
  final ref = _percentile(loud, 0.95);
  for (var f = 0; f < nFrames; f++) {
    if (silent[f]) continue;
    energy[f] = _byte((energyDb[f] - (ref - 30)) / 30);
  }
  for (var b = 0; b < kFxBands; b++) {
    final vals = [
      for (var f = 0; f < nFrames; f++)
        if (!silent[f]) bandDb[f * kFxBands + b],
    ];
    final bref = _percentile(vals, 0.95);
    for (var f = 0; f < nFrames; f++) {
      if (silent[f]) continue;
      bands[f * kFxBands + b] = _byte(
        (bandDb[f * kFxBands + b] - (bref - 30)) / 30,
      );
    }
  }
  final fluxRef = _percentile(flux.toList(), 0.99);
  if (fluxRef > 0) {
    for (var f = 0; f < nFrames; f++) {
      onset[f] = _byte(flux[f] / fluxRef);
    }
  }

  final tempo = estimateTempo(flux, frameRate);
  final beats = tempo == null
      ? Float32List(0)
      : trackBeats(flux, frameRate, tempo.period, silent: silent);
  return AudioEnvelope(
    frameRate: frameRate,
    energy: energy,
    onset: onset,
    bands: bands,
    beats: beats,
    bpm: beats.isEmpty || tempo == null ? 0 : 60 * frameRate / tempo.period,
  );
}

int _byte(double v) => (v.clamp(0.0, 1.0) * 255).round();

double _percentile(List<double> v, double p) {
  if (v.isEmpty) return 0;
  final s = List<double>.of(v)..sort();
  return s[((s.length - 1) * p).round()];
}

/// Tempo from the autocorrelation of the onset strength: the period, in frames, with the best
/// (prior-weighted) self-similarity between 50 and 220 BPM. Null when nothing repeats (silence,
/// steady tones, noise).
({double period, double confidence})? estimateTempo(
  Float64List onset,
  double frameRate,
) {
  final n = onset.length;
  if (n < frameRate * 2) return null; // under two seconds: not enough to tell
  // Light smoothing so a click landing on frame k or k+1 still lines up.
  final o = Float64List(n);
  var mean = 0.0;
  for (var i = 0; i < n; i++) {
    final a = i > 0 ? onset[i - 1] : onset[i];
    final c = i < n - 1 ? onset[i + 1] : onset[i];
    o[i] = 0.25 * a + 0.5 * onset[i] + 0.25 * c;
    mean += o[i];
  }
  mean /= n;
  for (var i = 0; i < n; i++) {
    o[i] -= mean;
  }
  var ac0 = 0.0;
  for (var i = 0; i < n; i++) {
    ac0 += o[i] * o[i];
  }
  if (ac0 <= 1e-9) return null;
  final minLag = math.max(2, (60 * frameRate / 220).floor());
  final maxLag = math.min(n ~/ 2, (60 * frameRate / 50).ceil());
  if (maxLag <= minLag + 1) return null;
  final ac = Float64List(maxLag + 2);
  for (var lag = minLag - 1; lag <= maxLag + 1; lag++) {
    var s = 0.0;
    for (var i = 0; i + lag < n; i++) {
      s += o[i] * o[i + lag];
    }
    // Unbiased: longer lags have fewer terms.
    ac[lag] = s * n / (n - lag);
  }
  var best = -1, bestScore = double.negativeInfinity;
  for (var lag = minLag; lag <= maxLag; lag++) {
    if (ac[lag] <= 0) continue;
    final bpm = 60 * frameRate / lag;
    final l2 = math.log(bpm / 120) / math.ln2;
    final prior = math.exp(
      -0.5 * l2 * l2,
    ); // log-normal around 120 BPM, one octave wide
    final score = ac[lag] * prior;
    if (score > bestScore) {
      bestScore = score;
      best = lag;
    }
  }
  if (best < 0) return null;
  final confidence = ac[best] / ac0;
  if (confidence < 0.08) return null;
  // Parabolic interpolation for a fractional period.
  var period = best.toDouble();
  final a = ac[best - 1], b = ac[best], c = ac[best + 1];
  final den = a - 2 * b + c;
  if (den.abs() > 1e-12) {
    final d = 0.5 * (a - c) / den;
    if (d.abs() < 1) period += d;
  }
  return (period: period, confidence: confidence);
}

/// Beat times (seconds) by dynamic programming over the onset strength [onset] with a steady
/// [period] (frames). Leading and trailing beats over weak or [silent] stretches are dropped.
Float32List trackBeats(
  Float64List onset,
  double frameRate,
  double period, {
  List<bool>? silent,
  double tightness = 100,
}) {
  final n = onset.length;
  if (n == 0 || period <= 1) return Float32List(0);
  // Onset strength scaled to unit deviation.
  var mean = 0.0, sq = 0.0;
  for (final v in onset) {
    mean += v;
  }
  mean /= n;
  for (final v in onset) {
    sq += (v - mean) * (v - mean);
  }
  final std = math.sqrt(sq / n);
  if (std <= 1e-9) return Float32List(0);
  // Local score: onset smoothed with a short Gaussian (about a sixteenth of a beat).
  final local = Float64List(n);
  final rad = math.max(1, (period / 16).round());
  final sigma = math.max(0.5, period / 32);
  final kern = [
    for (var j = -rad; j <= rad; j++)
      math.exp(-0.5 * (j / sigma) * (j / sigma)),
  ];
  for (var i = 0; i < n; i++) {
    var s = 0.0;
    for (var j = -rad; j <= rad; j++) {
      final k = i + j;
      if (k >= 0 && k < n) s += kern[j + rad] * onset[k] / std;
    }
    local[i] = s;
  }
  var maxLocal = 0.0;
  for (final v in local) {
    if (v > maxLocal) maxLocal = v;
  }
  final score = Float64List(n);
  final back = Int32List(n)..fillRange(0, n, -1);
  final lo = (period / 2).round(), hi = (2 * period).round();
  var started = false;
  for (var i = 0; i < n; i++) {
    var best = double.negativeInfinity, arg = -1;
    for (var p = i - hi; p <= i - lo; p++) {
      if (p < 0) continue;
      final r = math.log((i - p) / period);
      final s = score[p] - tightness * r * r;
      if (s > best) {
        best = s;
        arg = p;
      }
    }
    if (!started || arg < 0) {
      score[i] = local[i];
      back[i] = -1;
      if (local[i] > 0.01 * maxLocal) started = true;
    } else {
      score[i] = local[i] + best;
      back[i] = arg;
    }
  }
  // Last beat: the latest local maximum of the cumulative score above half their median.
  final peaks = <int>[];
  for (var i = 1; i < n - 1; i++) {
    if (score[i] > score[i - 1] && score[i] >= score[i + 1]) peaks.add(i);
  }
  if (peaks.isEmpty) return Float32List(0);
  final med = _percentile([for (final p in peaks) score[p]], 0.5);
  var last = peaks.last;
  for (var k = peaks.length - 1; k >= 0; k--) {
    if (score[peaks[k]] >= 0.5 * med) {
      last = peaks[k];
      break;
    }
  }
  final frames = <int>[];
  for (var i = last; i >= 0; i = back[i]) {
    frames.add(i);
    if (back[i] == -1) break;
  }
  final beats = frames.reversed.toList();

  // Trim weak beats at both ends (librosa's rule: half the RMS of the smoothed local score).
  final smooth = Float64List(n);
  const hw = [0.25, 0.75, 1.0, 0.75, 0.25];
  for (var i = 0; i < n; i++) {
    var s = 0.0;
    for (var j = -2; j <= 2; j++) {
      final k = i + j;
      if (k >= 0 && k < n) s += hw[j + 2] * local[k];
    }
    smooth[i] = s;
  }
  var ms = 0.0;
  for (final b in beats) {
    ms += smooth[b] * smooth[b];
  }
  final th = beats.isEmpty ? 0 : 0.5 * math.sqrt(ms / beats.length);
  bool weak(int b) => smooth[b] <= th || (silent != null && silent[b]);
  var a = 0, z = beats.length;
  while (a < z && weak(beats[a])) {
    a++;
  }
  while (z > a && weak(beats[z - 1])) {
    z--;
  }
  final kept = [
    for (var k = a; k < z; k++)
      if (silent == null || !silent[beats[k]]) beats[k],
  ];
  // Sub-frame timing: the peak of the onset curve near each beat (parabolic fit).
  final out = Float32List(kept.length);
  for (var k = 0; k < kept.length; k++) {
    var f = kept[k];
    // Nudge to the strongest onset within one frame.
    if (f > 0 && onset[f - 1] > onset[f]) f--;
    if (f < n - 1 && onset[f + 1] > onset[f]) f++;
    var pos = f.toDouble();
    if (f > 0 && f < n - 1) {
      final y0 = onset[f - 1], y1 = onset[f], y2 = onset[f + 1];
      final den = y0 - 2 * y1 + y2;
      if (den.abs() > 1e-12) {
        final d = 0.5 * (y0 - y2) / den;
        if (d.abs() <= 0.5) pos += d;
      }
    }
    out[k] = pos / frameRate;
  }
  return out;
}

/// Iterative radix-2 FFT of a fixed size.
class _Fft {
  final int n;
  final Int32List _rev;
  final Float64List _cos, _sin;
  _Fft(this.n)
    : _rev = Int32List(n),
      _cos = Float64List(n ~/ 2),
      _sin = Float64List(n ~/ 2) {
    final bits = (math.log(n) / math.ln2).round();
    for (var i = 0; i < n; i++) {
      var r = 0, x = i;
      for (var b = 0; b < bits; b++) {
        r = (r << 1) | (x & 1);
        x >>= 1;
      }
      _rev[i] = r;
    }
    for (var i = 0; i < n ~/ 2; i++) {
      _cos[i] = math.cos(2 * math.pi * i / n);
      _sin[i] = -math.sin(2 * math.pi * i / n);
    }
  }

  void transform(Float64List re, Float64List im) {
    for (var i = 0; i < n; i++) {
      final j = _rev[i];
      if (j > i) {
        final tr = re[i];
        re[i] = re[j];
        re[j] = tr;
        final ti = im[i];
        im[i] = im[j];
        im[j] = ti;
      }
    }
    for (var size = 2; size <= n; size <<= 1) {
      final half = size >> 1;
      final step = n ~/ size;
      for (var i = 0; i < n; i += size) {
        for (var j = 0; j < half; j++) {
          final k = j * step;
          final wr = _cos[k], wi = _sin[k];
          final a = i + j, b = a + half;
          final xr = re[b] * wr - im[b] * wi;
          final xi = re[b] * wi + im[b] * wr;
          re[b] = re[a] - xr;
          im[b] = im[a] - xi;
          re[a] += xr;
          im[a] += xi;
        }
      }
    }
  }
}

/// Reads a precomputed [AudioEnvelope] at the playback position.
class EnvelopeSource implements MusicSource {
  final AudioEnvelope envelope;
  EnvelopeSource(this.envelope);

  /// Drawing lands on screen a frame or two after it is computed: looking this far ahead keeps
  /// the pulses on the beat as heard (the player's position already accounts for output latency).
  static const lead = 0.03;

  @override
  void sample(double position, double now, MusicFrame out) =>
      envelope.sample(position + lead, out);
}
