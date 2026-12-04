import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/equalizer.dart';
import '../../audio/loudness.dart';
import '../../audio/player.dart';
import '../../audio/sound_engine.dart';
import '../../audio/sound_settings.dart';
import '../../l10n/l10n.dart';
import '../../ui/responsive.dart';
import '../../ui/theme.dart';
import '../../ui/widgets/common.dart';
import '../../ui/widgets/page_header.dart';

/// What this device's player can do (equalizer bands, bass boost, surround…).
final soundCapsProvider = FutureProvider<SoundCaps>(
  (ref) => ref.watch(playerProvider.notifier).sound.caps(),
);

/// Android 13+ spatial audio state (read again each time the page opens).
final spatializerProvider = FutureProvider.autoDispose<SpatializerInfo?>(
  (ref) => ref.watch(playerProvider.notifier).sound.spatializer(),
);

/// "+1.5 dB", "0 dB", "−3 dB".
String formatDb(double db) {
  final r = (db * 10).round() / 10;
  if (r == 0) return '0 dB';
  final s = r == r.roundToDouble()
      ? r.abs().toInt().toString()
      : r.abs().toStringAsFixed(1);
  return '${r > 0 ? '+' : '−'}$s dB';
}

/// Settings > Sound: volume normalization, the equalizer entry and the system's sound options.
class SoundPage extends ConsumerWidget {
  const SoundPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final s = ref.watch(soundProvider);
    final n = ref.read(soundProvider.notifier);
    final caps = ref.watch(soundCapsProvider).value;
    final casting = ref.watch(playerProvider.select((q) => q.casting));
    final hints = {
      NormalizationMode.off: l.soundNormOffHint,
      NormalizationMode.track: l.soundNormTrackHint,
      NormalizationMode.album: l.soundNormAlbumHint,
      NormalizationMode.auto: l.soundNormAutoHint,
    };
    final labels = {
      NormalizationMode.off: l.soundNormOff,
      NormalizationMode.track: l.soundNormTrack,
      NormalizationMode.album: l.soundNormAlbum,
      NormalizationMode.auto: l.soundNormAuto,
    };
    final on = s.mode != NormalizationMode.off;
    return Container(
      color: Pm.base,
      child: ListView(
        padding: isCompact(context)
            ? const EdgeInsets.fromLTRB(16, 64, 16, 32)
            : const EdgeInsets.fromLTRB(32, 24, 32, 64),
        children: [
          pageTitle(l.soundTitle, 32, maxLines: 1),
          if (casting) ...[
            const SizedBox(height: 16),
            SoundNote(l.soundCastNote, icon: Icons.cast_connected),
          ],
          SoundSection(l.soundNormalization),
          PillBar(
            padding: EdgeInsets.zero,
            children: [
              for (final m in NormalizationMode.values)
                Chip2(
                  labels[m]!,
                  selected: s.mode == m,
                  onTap: () => n.setMode(m),
                ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            hints[s.mode]!,
            style: TextStyle(color: Pm.subdued, fontSize: 13),
          ),
          const SizedBox(height: 12),
          AnimatedOpacity(
            duration: const Duration(milliseconds: 150),
            opacity: on ? 1 : 0.45,
            child: IgnorePointer(
              ignoring: !on,
              child: DbSlider(
                label: l.soundPreamp,
                hint: l.soundPreampHint,
                value: s.preampDb,
                min: kPreampMinDb,
                max: kPreampMaxDb,
                onChanged: n.setPreamp,
              ),
            ),
          ),
          if (on && s.preampDb > 0 && caps != null && !caps.positiveGain)
            SoundNote(l.soundPreampCapped),
          if (on)
            Padding(
              padding: const EdgeInsets.only(top: 4),
              child: Text(
                l.soundNormFallback,
                style: TextStyle(color: Pm.muted, fontSize: 12),
              ),
            ),
          SoundSection(l.soundEqualizer),
          if (caps == null)
            const Padding(
              padding: EdgeInsets.all(16),
              child: Center(child: CircularProgressIndicator()),
            )
          else if (caps.equalizer)
            SoundRow(
              title: l.soundEqualizer,
              subtitle: s.eq.enabled
                  ? eqSelectionName(context, s.eq)
                  : l.soundEqOff,
              onTap: () => context.go('/settings/sound/eq'),
              trailing: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  // Its own node (the row opens the equalizer page).
                  Semantics(
                    container: true,
                    label: l.soundEqualizer,
                    child: Switch(
                      value: s.eq.enabled,
                      activeTrackColor: Pm.accent,
                      onChanged: (v) =>
                          n.updateEq((e) => e.copyWith(enabled: v)),
                    ),
                  ),
                  ExcludeSemantics(
                    child: Icon(Icons.chevron_right, color: Pm.subdued),
                  ),
                ],
              ),
            )
          else
            SoundNote(
              Platform.isIOS ? l.soundEqUnavailableIos : l.soundEqUnavailable,
            ),
          if (caps?.systemSettings ?? false) ...[
            SoundSection(l.soundSystem),
            const _SpatializerRow(),
            SoundRow(
              title: l.soundSystemSettings,
              subtitle: l.soundSystemSettingsHint,
              onTap: () =>
                  ref.read(playerProvider.notifier).sound.openSystemSettings(),
              trailing: Icon(Icons.open_in_new, color: Pm.subdued, size: 20),
            ),
          ],
        ],
      ),
    );
  }
}

/// Name of what the equalizer follows (preset, profile or "Custom").
String eqSelectionName(BuildContext context, EqSettings eq) =>
    switch (eq.selection) {
      PresetSelection(:final preset) => eqPresetName(context.l10n, preset),
      ProfileSelection() => eq.selectedProfile?.name ?? context.l10n.eqCustom,
      CustomSelection() => context.l10n.eqCustom,
    };

String eqPresetName(L10n l, EqPreset p) => switch (p) {
  EqPreset.flat => l.eqPresetFlat,
  EqPreset.bassBoost => l.eqPresetBassBoost,
  EqPreset.bassReducer => l.eqPresetBassReducer,
  EqPreset.trebleBoost => l.eqPresetTrebleBoost,
  EqPreset.trebleReducer => l.eqPresetTrebleReducer,
  EqPreset.vocal => l.eqPresetVocal,
  EqPreset.rock => l.eqPresetRock,
  EqPreset.pop => l.eqPresetPop,
  EqPreset.jazz => l.eqPresetJazz,
  EqPreset.classical => l.eqPresetClassical,
  EqPreset.electronic => l.eqPresetElectronic,
  EqPreset.hipHop => l.eqPresetHipHop,
  EqPreset.acoustic => l.eqPresetAcoustic,
  EqPreset.piano => l.eqPresetPiano,
  EqPreset.loudness => l.eqPresetLoudness,
  EqPreset.smallSpeakers => l.eqPresetSmallSpeakers,
  EqPreset.spokenWord => l.eqPresetSpokenWord,
  EqPreset.lateNight => l.eqPresetLateNight,
};

/// Android 13+: whether the system's spatial audio is on. Pudim only shows it; the system
/// settings row next to it is where it is changed.
class _SpatializerRow extends ConsumerWidget {
  const _SpatializerRow();
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final sp = ref.watch(spatializerProvider).value;
    if (sp == null || !sp.supported) return const SizedBox.shrink();
    final l = context.l10n;
    return SoundRow(
      title: l.soundSpatial,
      subtitle: !sp.available
          ? l.soundSpatialUnavailable
          : sp.enabled
          ? l.soundSpatialOn
          : l.soundSpatialOff,
      trailing: Icon(
        Icons.spatial_audio_off_outlined,
        color: sp.available && sp.enabled ? Pm.accent : Pm.subdued,
      ),
    );
  }
}

// ---------- small building blocks shared with the equalizer page ----------

class SoundSection extends StatelessWidget {
  final String title;
  const SoundSection(this.title, {super.key});
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 28, bottom: 10),
    child: Text(
      title,
      style: const TextStyle(fontSize: 18, fontWeight: FontWeight.w800),
    ),
  );
}

class SoundRow extends StatelessWidget {
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  const SoundRow({
    super.key,
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final body = Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: const TextStyle(fontSize: 14)),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    style: TextStyle(color: Pm.subdued, fontSize: 13),
                  ),
              ],
            ),
          ),
          ?trailing,
        ],
      ),
    );
    // A switch is read with its row ("Surround, …, switch, on"); other controls stay separate.
    Widget node(Widget w) => trailing is Switch
        ? MergeSemantics(child: w)
        : Semantics(container: true, button: onTap != null, child: w);
    if (onTap == null) return node(body);
    return node(
      Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(6),
          onTap: onTap,
          child: body,
        ),
      ),
    );
  }
}

/// A short explanation in a tinted box.
class SoundNote extends StatelessWidget {
  final String text;
  final IconData icon;
  const SoundNote(this.text, {super.key, this.icon = Icons.info_outline});
  @override
  Widget build(BuildContext context) => Container(
    margin: const EdgeInsets.symmetric(vertical: 6),
    padding: const EdgeInsets.all(12),
    decoration: BoxDecoration(
      color: Pm.elevated,
      borderRadius: BorderRadius.circular(8),
    ),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 18, color: Pm.subdued),
        const SizedBox(width: 10),
        Expanded(
          child: Text(text, style: TextStyle(color: Pm.subdued, fontSize: 13)),
        ),
      ],
    ),
  );
}

/// A labelled horizontal slider in dB (0.5 dB steps), with the value shown and announced.
class DbSlider extends StatelessWidget {
  final String label;
  final String? hint;
  final double value;
  final double min;
  final double max;
  final ValueChanged<double> onChanged;
  final String Function(double)? format;
  const DbSlider({
    super.key,
    required this.label,
    this.hint,
    required this.value,
    required this.min,
    required this.max,
    required this.onChanged,
    this.format,
  });

  @override
  Widget build(BuildContext context) {
    final f = format ?? formatDb;
    final v = value.clamp(min, max);
    final steps = ((max - min) * 2).round();
    // One node: "Pre-amp, +0.0 dB, slider" (with the hint), adjusted half a dB at a time.
    return MergeSemantics(
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(label, style: const TextStyle(fontSize: 14)),
              ),
              ExcludeSemantics(
                child: Text(
                  f(v),
                  style: TextStyle(
                    color: Pm.subdued,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              ),
            ],
          ),
          Slider(
            value: v,
            min: min,
            max: max,
            divisions: steps > 0 ? steps : null,
            label: f(v),
            semanticFormatterCallback: f,
            activeColor: Pm.accent,
            onChanged: onChanged,
          ),
          if (hint != null)
            Text(hint!, style: TextStyle(color: Pm.subdued, fontSize: 12)),
        ],
      ),
    );
  }
}
