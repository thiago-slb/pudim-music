import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../state/session.dart';
import 'equalizer.dart';
import 'loudness.dart';

/// Settings > Sound: normalization and the equalizer.
class SoundSettings {
  final NormalizationMode mode;

  /// Normalization pre-amp (dB), only while normalization is on.
  final double preampDb;
  final EqSettings eq;

  const SoundSettings({
    this.mode = NormalizationMode.auto,
    this.preampDb = 0,
    this.eq = const EqSettings(),
  });

  SoundSettings copyWith({
    NormalizationMode? mode,
    double? preampDb,
    EqSettings? eq,
  }) => SoundSettings(
    mode: mode ?? this.mode,
    preampDb: (preampDb ?? this.preampDb).clamp(kPreampMinDb, kPreampMaxDb),
    eq: eq ?? this.eq,
  );

  // Preference keys.
  static const modeKey = 'soundNormMode';
  static const preampKey = 'soundPreamp';
  static const eqKey = 'soundEq';

  /// The old on/off switch ("normalize", on by default) still decides for installs that never
  /// opened the new page: off stays off, on becomes Auto.
  static const legacyKey = 'normalize';

  static SoundSettings read(SharedPreferences p) {
    final m = p.getString(modeKey);
    final mode = m != null
        ? normalizationModeFromName(m)
        : (p.getBool(legacyKey) == false
              ? NormalizationMode.off
              : NormalizationMode.auto);
    final pre = p.getDouble(preampKey) ?? 0;
    return SoundSettings(
      mode: mode,
      preampDb: pre.isFinite ? pre.clamp(kPreampMinDb, kPreampMaxDb) : 0,
      eq: EqSettings.decode(p.getString(eqKey)),
    );
  }

  Future<void> write(SharedPreferences p) async {
    await p.setString(modeKey, mode.name);
    await p.setBool(legacyKey, mode != NormalizationMode.off);
    await p.setDouble(preampKey, preampDb);
    await p.setString(eqKey, eq.encode());
  }
}

class SoundSettingsNotifier extends Notifier<SoundSettings> {
  Timer? _saveSoon;
  late SharedPreferences _prefs;
  SoundSettings? _pending; // changed but not saved yet

  @override
  SoundSettings build() {
    _prefs = ref.read(prefsProvider);
    ref.onDispose(() {
      final pending = _pending;
      if (_saveSoon?.isActive ?? false) _saveSoon!.cancel();
      if (pending != null) unawaited(pending.write(_prefs));
    });
    return SoundSettings.read(_prefs);
  }

  void _set(SoundSettings s) {
    state = s;
    _pending = s;
    // Sliders send many changes per second: the sound follows each one, the disk only the last.
    _saveSoon?.cancel();
    _saveSoon = Timer(const Duration(milliseconds: 400), () {
      _pending = null;
      unawaited(s.write(_prefs));
    });
  }

  void setMode(NormalizationMode m) => _set(state.copyWith(mode: m));

  void setPreamp(double db) => _set(state.copyWith(preampDb: db));

  void updateEq(EqSettings Function(EqSettings) f) =>
      _set(state.copyWith(eq: f(state.eq)));

  /// Saves now (tests; the app saves on its own shortly after each change).
  Future<void> flush() async {
    _saveSoon?.cancel();
    _pending = null;
    await state.write(_prefs);
  }
}

final soundProvider = NotifierProvider<SoundSettingsNotifier, SoundSettings>(
  SoundSettingsNotifier.new,
);
