import 'dart:convert';
import 'dart:math';

/// Equalizer model: presets, the user's curve and named profiles, independent of the platform.
///
/// A curve is a list of (frequency, gain) points. Devices have different bands (Android phones
/// usually 5, sometimes 10; the desktop uses 10), so a curve is never stored as "band 3 = +2 dB":
/// it is sampled at whatever band frequencies the device has ([gainsForBands]). A curve made on a
/// 10-band desktop therefore still makes sense on a 5-band phone and back.

/// One point of an equalizer curve.
class EqPoint {
  final double hz;
  final double db;
  const EqPoint(this.hz, this.db);

  List<double> toJson() => [_round(hz), _round(db)];

  static EqPoint? fromJson(Object? j) {
    if (j is! List || j.length != 2) return null;
    final hz = j[0], db = j[1];
    if (hz is! num || db is! num) return null;
    if (!hz.isFinite || !db.isFinite || hz <= 0) return null;
    return EqPoint(hz.toDouble(), db.toDouble().clamp(-kEqMaxDb, kEqMaxDb));
  }

  @override
  bool operator ==(Object other) =>
      other is EqPoint && other.hz == hz && other.db == db;
  @override
  int get hashCode => Object.hash(hz, db);
  @override
  String toString() => '$hz Hz: $db dB';
}

double _round(double v) => (v * 100).roundToDouble() / 100;

/// Largest gain a stored curve can hold; each device then clamps to its own range.
const kEqMaxDb = 15.0;

/// The 10 octave bands presets are written for (and the desktop equalizer uses).
const kOctaveBands = <double>[
  31,
  62,
  125,
  250,
  500,
  1000,
  2000,
  4000,
  8000,
  16000,
];

/// Built-in presets (gains for [kOctaveBands]). Names are localized in the UI by [id].
enum EqPreset {
  flat([0, 0, 0, 0, 0, 0, 0, 0, 0, 0]),
  bassBoost([6, 5, 4, 2, 0.5, 0, 0, 0, 0, 0]),
  bassReducer([-6, -5, -4, -2, -0.5, 0, 0, 0, 0, 0]),
  trebleBoost([0, 0, 0, 0, 0, 0.5, 2, 3.5, 5, 6]),
  trebleReducer([0, 0, 0, 0, 0, -0.5, -2, -3.5, -5, -6]),
  vocal([-2, -2, -1, 0.5, 2.5, 4, 3.5, 2, 0, -1]),
  rock([5, 4, 2.5, 1, -1, -1, 1, 2.5, 3.5, 4.5]),
  pop([-1, 0, 1.5, 3.5, 4.5, 3.5, 1.5, 0, -0.5, -1]),
  jazz([3.5, 2.5, 1, 2, -1.5, -1.5, 0, 1.5, 3, 3.5]),
  classical([4, 3, 2, 1, -1, -1, 0, 2, 3, 3.5]),
  electronic([5.5, 4.5, 1.5, 0, -2, 1.5, 0.5, 1.5, 4.5, 5]),
  hipHop([5, 4.5, 1.5, 3, -1, -1, 1.5, -0.5, 2, 3]),
  acoustic([4, 4, 3, 1, 2, 1.5, 3, 3.5, 3, 2]),
  piano([2.5, 1.5, 0, 2.5, 3, 1.5, 3.5, 4.5, 3, 3.5]),
  loudness([6, 4, 1, 0, -1.5, -1, 0, 1.5, 4, 5]),
  smallSpeakers([-6, -3, 2, 3.5, 2.5, 1, 1.5, 3, 2.5, 0]),
  spokenWord([-5, -3.5, -1, 1, 3, 4, 4, 2.5, 0.5, -2]),
  lateNight([3, 2, 1, 0, -0.5, -1, -2, -2.5, -3, -4]);

  final List<double> gains;
  const EqPreset(this.gains);

  List<EqPoint> get curve => [
    for (var i = 0; i < kOctaveBands.length; i++)
      EqPoint(kOctaveBands[i], gains[i]),
  ];

  static EqPreset? byName(String name) =>
      values.where((p) => p.name == name).firstOrNull;
}

/// Gain of [curve] at [hz], interpolated linearly on a logarithmic frequency axis (how hearing
/// and equalizer bands are spaced). Outside the curve the end points hold.
double curveAt(List<EqPoint> curve, double hz) {
  if (curve.isEmpty || hz <= 0) return 0;
  final pts = List.of(curve)..sort((a, b) => a.hz.compareTo(b.hz));
  if (hz <= pts.first.hz) return pts.first.db;
  if (hz >= pts.last.hz) return pts.last.db;
  final x = log(hz);
  for (var i = 1; i < pts.length; i++) {
    final b = pts[i];
    if (hz <= b.hz) {
      final a = pts[i - 1];
      final xa = log(a.hz), xb = log(b.hz);
      if (xb == xa) return b.db;
      return a.db + (b.db - a.db) * (x - xa) / (xb - xa);
    }
  }
  return pts.last.db;
}

/// Gains for a device's bands (center frequencies in Hz), clamped to the device's range.
///
/// Each band takes the curve's value at its center frequency. That keeps a curve edited on this
/// device exact (its points sit on the band centers, so a slider stays where it was let go),
/// and presets are smooth enough that a 5-band phone loses nothing audible by sampling a
/// 10-point curve.
List<double> gainsForBands(
  List<EqPoint> curve,
  List<double> centers, {
  double minDb = -kEqMaxDb,
  double maxDb = kEqMaxDb,
}) => [
  for (final c in centers)
    c <= 0 ? 0.0 : _round(curveAt(curve, c).clamp(minDb, maxDb)),
];

/// A named curve saved by the user.
class EqProfile {
  final String id;
  final String name;
  final List<EqPoint> curve;
  const EqProfile({required this.id, required this.name, required this.curve});

  EqProfile copyWith({String? name, List<EqPoint>? curve}) =>
      EqProfile(id: id, name: name ?? this.name, curve: curve ?? this.curve);

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'curve': [for (final p in curve) p.toJson()],
  };

  static EqProfile? fromJson(Object? j) {
    if (j is! Map) return null;
    final id = j['id'], name = j['name'];
    if (id is! String || id.isEmpty || name is! String) return null;
    return EqProfile(id: id, name: name, curve: _curveFrom(j['curve']));
  }
}

List<EqPoint> _curveFrom(Object? j) => [
  if (j is List)
    for (final p in j) ?EqPoint.fromJson(p),
];

/// What the equalizer is following.
sealed class EqSelection {
  const EqSelection();
  String get key;

  static EqSelection parse(String? s) {
    if (s != null && s.startsWith('preset:')) {
      final p = EqPreset.byName(s.substring(7));
      if (p != null) return PresetSelection(p);
    }
    if (s != null && s.startsWith('profile:') && s.length > 8) {
      return ProfileSelection(s.substring(8));
    }
    if (s == 'custom') return const CustomSelection();
    return const PresetSelection(EqPreset.flat);
  }

  @override
  bool operator ==(Object other) => other is EqSelection && other.key == key;
  @override
  int get hashCode => key.hashCode;
}

class PresetSelection extends EqSelection {
  final EqPreset preset;
  const PresetSelection(this.preset);
  @override
  String get key => 'preset:${preset.name}';
}

class ProfileSelection extends EqSelection {
  final String id;
  const ProfileSelection(this.id);
  @override
  String get key => 'profile:$id';
}

/// The unsaved curve the user is editing.
class CustomSelection extends EqSelection {
  const CustomSelection();
  @override
  String get key => 'custom';
}

/// Equalizer pre-amp range (dB). Mostly for headroom: boosting bands can clip, so it goes lower
/// than it goes higher.
const kEqPreampMinDb = -12.0;
const kEqPreampMaxDb = 6.0;

/// Everything the user set on the equalizer and its companion effects.
class EqSettings {
  final bool enabled;
  final EqSelection selection;

  /// The unsaved "Custom" curve.
  final List<EqPoint> custom;
  final List<EqProfile> profiles;

  /// Pre-amp while the equalizer is on (dB).
  final double preampDb;

  /// Bass boost strength, 0 (off) to 1.
  final double bassBoost;

  /// Surround / spatial (virtualizer), with its strength 0..1.
  final bool surround;
  final double surroundStrength;

  const EqSettings({
    this.enabled = false,
    this.selection = const PresetSelection(EqPreset.flat),
    this.custom = const [],
    this.profiles = const [],
    this.preampDb = 0,
    this.bassBoost = 0,
    this.surround = false,
    this.surroundStrength = 0.5,
  });

  /// The curve currently applied (a missing profile falls back to the custom curve).
  List<EqPoint> get curve => switch (selection) {
    PresetSelection(:final preset) => preset.curve,
    ProfileSelection(:final id) =>
      profiles.where((p) => p.id == id).firstOrNull?.curve ?? custom,
    CustomSelection() => custom,
  };

  EqProfile? get selectedProfile => switch (selection) {
    ProfileSelection(:final id) =>
      profiles.where((p) => p.id == id).firstOrNull,
    _ => null,
  };

  /// True when nothing changes the sound (lets the platform skip the effects).
  bool get isNeutral =>
      !enabled ||
      (curve.every((p) => p.db.abs() < 0.05) &&
          preampDb.abs() < 0.05 &&
          bassBoost < 0.005 &&
          !surround);

  EqSettings copyWith({
    bool? enabled,
    EqSelection? selection,
    List<EqPoint>? custom,
    List<EqProfile>? profiles,
    double? preampDb,
    double? bassBoost,
    bool? surround,
    double? surroundStrength,
  }) => EqSettings(
    enabled: enabled ?? this.enabled,
    selection: selection ?? this.selection,
    custom: custom ?? this.custom,
    profiles: profiles ?? this.profiles,
    preampDb: (preampDb ?? this.preampDb).clamp(kEqPreampMinDb, kEqPreampMaxDb),
    bassBoost: (bassBoost ?? this.bassBoost).clamp(0.0, 1.0),
    surround: surround ?? this.surround,
    surroundStrength: (surroundStrength ?? this.surroundStrength).clamp(
      0.0,
      1.0,
    ),
  );

  // ---------- editing ----------

  EqSettings selectPreset(EqPreset p) =>
      copyWith(selection: PresetSelection(p));

  EqSettings selectProfile(String id) => profiles.any((p) => p.id == id)
      ? copyWith(selection: ProfileSelection(id))
      : this;

  EqSettings selectCustom() => copyWith(selection: const CustomSelection());

  /// Sets one band of the device ([centers] = all band frequencies of the device, [index] = the
  /// band) to [db]. Editing a saved profile updates that profile; editing a preset turns the
  /// current curve into the custom one first (the preset itself never changes).
  EqSettings setBand(List<double> centers, int index, double db) {
    if (index < 0 || index >= centers.length) return this;
    final gains = gainsForBands(curve, centers);
    gains[index] = _round(db.clamp(-kEqMaxDb, kEqMaxDb));
    final next = [
      for (var i = 0; i < centers.length; i++) EqPoint(centers[i], gains[i]),
    ];
    final prof = selectedProfile;
    if (prof != null) {
      return copyWith(
        profiles: [
          for (final p in profiles)
            p.id == prof.id ? p.copyWith(curve: next) : p,
        ],
      );
    }
    return copyWith(custom: next, selection: const CustomSelection());
  }

  /// Saves the current curve as a new profile named [name] and selects it.
  EqSettings saveProfile(String name, {required String id}) {
    final n = cleanProfileName(name);
    if (n.isEmpty) return this;
    final p = EqProfile(id: id, name: n, curve: List.of(curve));
    return copyWith(
      profiles: [...profiles, p],
      selection: ProfileSelection(id),
    );
  }

  EqSettings renameProfile(String id, String name) {
    final n = cleanProfileName(name);
    if (n.isEmpty) return this;
    return copyWith(
      profiles: [
        for (final p in profiles) p.id == id ? p.copyWith(name: n) : p,
      ],
    );
  }

  /// Deletes a profile. If it was in use, its curve stays as the custom curve (the sound does not
  /// change under the user's feet).
  EqSettings deleteProfile(String id) {
    final p = profiles.where((x) => x.id == id).firstOrNull;
    if (p == null) return this;
    final inUse = selection == ProfileSelection(id);
    return copyWith(
      profiles: [
        for (final x in profiles)
          if (x.id != id) x,
      ],
      custom: inUse ? p.curve : null,
      selection: inUse ? const CustomSelection() : null,
    );
  }

  /// Back to a flat curve with no pre-amp, bass boost or surround. Saved profiles stay, and so
  /// does the on/off switch.
  EqSettings reset() => EqSettings(enabled: enabled, profiles: profiles);

  // ---------- storage ----------

  Map<String, Object?> toJson() => {
    'v': 1,
    'on': enabled,
    'sel': selection.key,
    'custom': [for (final p in custom) p.toJson()],
    'profiles': [for (final p in profiles) p.toJson()],
    'pre': _round(preampDb),
    'bass': _round(bassBoost),
    'sur': surround,
    'surS': _round(surroundStrength),
  };

  String encode() => jsonEncode(toJson());

  /// Reads what [toJson] wrote; anything missing or damaged falls back to the default.
  static EqSettings fromJson(Object? j) {
    if (j is! Map) return const EqSettings();
    double num0(Object? v, double d) =>
        v is num && v.isFinite ? v.toDouble() : d;
    final seen = <String>{};
    final profiles = [
      if (j['profiles'] is List)
        for (final p in j['profiles'] as List)
          if (EqProfile.fromJson(p) case final prof?)
            if (seen.add(prof.id)) prof,
    ];
    final s = EqSettings(
      enabled: j['on'] == true,
      selection: EqSelection.parse(j['sel'] as String?),
      custom: _curveFrom(j['custom']),
      profiles: profiles,
    );
    return s.copyWith(
      preampDb: num0(j['pre'], 0),
      bassBoost: num0(j['bass'], 0),
      surround: j['sur'] == true,
      surroundStrength: num0(j['surS'], 0.5),
      // A profile that no longer exists: keep playing its curve as "custom" if we have nothing else.
      selection: s.selection is ProfileSelection && s.selectedProfile == null
          ? const CustomSelection()
          : null,
    );
  }

  static EqSettings decode(String? raw) {
    if (raw == null || raw.isEmpty) return const EqSettings();
    try {
      return fromJson(jsonDecode(raw));
    } catch (_) {
      return const EqSettings();
    }
  }
}

/// Profile names: trimmed, single-line, at most 40 characters.
String cleanProfileName(String s) {
  final t = s.replaceAll(RegExp(r'\s+'), ' ').trim();
  return t.length > 40 ? t.substring(0, 40).trimRight() : t;
}

/// mpv `af` value for the desktop equalizer (empty = no filter).
///
/// The audio build of libmpv shipped by media_kit has a reduced FFmpeg: of the audio filters only
/// `equalizer` is there (no `volume`, `bass`, `crossfeed`, `extrastereo`, not even `aresample`),
/// so the chain converts to planar float with mpv's own `format` filter first (otherwise the
/// filter graph cannot be configured), and the pre-amp goes through the player volume instead.
/// Bass boost is a wide peaking band at 60 Hz. Surround has no filter there.
String mpvAudioFilter(EqSettings s, {List<double> bands = kOctaveBands}) {
  if (!s.enabled) return '';
  final parts = <String>[];
  final gains = gainsForBands(s.curve, bands, minDb: -12, maxDb: 12);
  for (var i = 0; i < bands.length; i++) {
    if (gains[i].abs() < 0.05) continue;
    parts.add('equalizer=f=${_num(bands[i])}:t=o:w=1:g=${_num(gains[i])}');
  }
  final bass = bassBoostDb(s.bassBoost);
  if (bass >= 0.05) parts.add('equalizer=f=60:t=o:w=2:g=${_num(bass)}');
  if (parts.isEmpty) return '';
  return 'format=floatp,lavfi=[${parts.join(',')}]';
}

/// Bass boost strength (0..1) as a low-band gain in dB, for the desktop.
double bassBoostDb(double strength) => _round(strength.clamp(0.0, 1.0) * 10);

String _num(double v) =>
    v == v.roundToDouble() ? v.toInt().toString() : v.toStringAsFixed(2);
