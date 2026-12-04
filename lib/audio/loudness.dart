import 'dart:math';

/// Volume normalization (Jellyfin's loudness analysis, "NormalizationGain").
///
/// Jellyfin measures each track (and each album as a whole) and stores the gain in dB that brings
/// it to its reference loudness (about -18 LUFS). Almost every commercial master is louder than
/// that, so the gain is nearly always negative; only very quiet recordings need a positive gain.
enum NormalizationMode {
  off,

  /// Every track at the same loudness.
  track,

  /// Each album keeps its internal dynamics (quiet intros stay quiet); albums match each other.
  album,

  /// Album gain while an album plays in order from its own page, track gain otherwise
  /// (playlists, radio, shuffle, songs queued by hand).
  auto,
}

NormalizationMode normalizationModeFromName(String? name) =>
    NormalizationMode.values.where((m) => m.name == name).firstOrNull ??
    NormalizationMode.auto;

/// Gain for a track that was never analysed (and whose album was not either).
///
/// Jellyfin's analysis brings tracks to about -18 LUFS, and typical masters sit around -11 LUFS,
/// so an analysed track is usually turned down by about 7 dB. Using the same amount for an
/// unanalysed one keeps it from jumping out louder than its neighbours (0 dB would make it
/// about 7 dB louder than the rest of the queue). The pre-amp still applies on top.
const kFallbackGainDb = -7.0;

/// Pre-amp range offered in the settings (dB).
const kPreampMinDb = -6.0;
const kPreampMaxDb = 6.0;

/// Most the Android loudness enhancer is asked for. It is a limiter, so it does not clip, but more
/// than this squashes the music audibly.
const kMaxEnhancerDb = 12.0;

/// mpv's default `volume-max` is 130 % and its volume curve is cubic, so 1.3 on the just_audio
/// side is 1.3³ ≈ +6.8 dB: the most a desktop track can be raised.
const kMpvMaxVolume = 1.3;

/// Normalization gain (dB) for one track, pre-amp included. 0 when normalization is off.
///
/// [inAlbumContext]: the queue is the track's own album played in order (used by
/// [NormalizationMode.auto]). Whichever gain the mode wants, the other one is the fallback
/// (an album gain is a fair estimate for a track of that album, and vice versa), then
/// [kFallbackGainDb].
double normalizationDb({
  required NormalizationMode mode,
  required double? trackDb,
  required double? albumDb,
  required bool inAlbumContext,
  double preampDb = 0,
}) {
  if (mode == NormalizationMode.off) return 0;
  final useAlbum =
      mode == NormalizationMode.album ||
      (mode == NormalizationMode.auto && inAlbumContext);
  final g = useAlbum ? (albumDb ?? trackDb) : (trackDb ?? albumDb);
  return (_finite(g) ?? kFallbackGainDb) +
      preampDb.clamp(kPreampMinDb, kPreampMaxDb);
}

double? _finite(double? v) => v == null || v.isNaN || v.isInfinite ? null : v;

/// How a gain reaches the speaker on this platform.
enum GainBackend {
  /// Player volume is a linear amplitude capped at 1.0 and there is nothing to raise the level
  /// (iOS, macOS): positive gains are clamped to 0 dB.
  linear,

  /// Linear volume up to 1.0 plus Android's LoudnessEnhancer for anything above 0 dB.
  linearWithEnhancer,

  /// mpv (Windows, Linux): just_audio's volume goes to mpv as a percentage on a cubic curve,
  /// up to [kMpvMaxVolume] (+6.8 dB).
  mpvCubic,
}

/// What to set on the player for one track.
class GainPlan {
  /// Value for `AudioPlayer.setVolume`.
  final double volume;

  /// Target gain for the Android loudness enhancer (0 = off).
  final double enhancerDb;

  const GainPlan(this.volume, this.enhancerDb);

  @override
  bool operator ==(Object other) =>
      other is GainPlan &&
      (other.volume - volume).abs() < 1e-9 &&
      (other.enhancerDb - enhancerDb).abs() < 1e-9;

  @override
  int get hashCode => Object.hash(volume, enhancerDb);

  @override
  String toString() => 'GainPlan(volume: $volume, enhancer: $enhancerDb dB)';
}

/// Splits [gainDb] (normalization + equalizer pre-amp) between the player's volume and, on
/// Android, the loudness enhancer.
///
/// [userVolume] is the on-screen slider (0..1) and [fade] the sleep timer's fade (0..1); both
/// keep the meaning they always had on each platform (the slider is not re-curved). Attenuation
/// always goes through the volume. Positive gain:
/// - Android: the volume stays at the slider and the enhancer adds the gain (up to
///   [kMaxEnhancerDb]), so a quiet track really gets louder.
/// - mpv: the volume may go above 1.0 up to [kMpvMaxVolume].
/// - iOS/macOS: clamped at 1.0. A global headroom would keep the few quiet tracks level with the
///   rest, but it would turn every other track down too; since Jellyfin's gains are almost always
///   negative, clamping loses less.
GainPlan planGain({
  required double userVolume,
  required double fade,
  required double gainDb,
  required GainBackend backend,
}) {
  final base = (userVolume * fade).clamp(0.0, 1.0);
  final g = _finite(gainDb) ?? 0;
  switch (backend) {
    case GainBackend.linear:
      return GainPlan((base * dbToAmplitude(g)).clamp(0.0, 1.0), 0);
    case GainBackend.linearWithEnhancer:
      if (g <= 0) return GainPlan(base * dbToAmplitude(g), 0);
      // Nothing to raise when silent; otherwise the slider stays as is and the enhancer adds the gain.
      return GainPlan(base, base == 0 ? 0 : min(g, kMaxEnhancerDb));
    case GainBackend.mpvCubic:
      // mpv: amplitude = (volume)³, so a linear factor f needs volume × f^(1/3).
      final f = pow(dbToAmplitude(g), 1 / 3).toDouble();
      return GainPlan((base * f).clamp(0.0, kMpvMaxVolume), 0);
  }
}

double dbToAmplitude(double db) => pow(10, db / 20).toDouble();
