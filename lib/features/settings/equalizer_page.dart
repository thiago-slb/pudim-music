import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/equalizer.dart';
import '../../audio/player.dart';
import '../../audio/sound_engine.dart';
import '../../audio/sound_settings.dart';
import '../../l10n/l10n.dart';
import '../../ui/responsive.dart';
import '../../ui/theme.dart';
import '../../ui/widgets/a11y.dart';
import '../../ui/widgets/actions.dart';
import '../../ui/widgets/common.dart';
import '../../ui/widgets/page_header.dart';
import 'sound_page.dart';

/// Settings > Sound > Equalizer: presets, the device's real bands, pre-amp, bass boost,
/// surround and saved profiles. Every change is heard right away.
class EqualizerPage extends ConsumerWidget {
  const EqualizerPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final eq = ref.watch(soundProvider.select((s) => s.eq));
    final n = ref.read(soundProvider.notifier);
    final caps = ref.watch(soundCapsProvider).value;
    final casting = ref.watch(playerProvider.select((q) => q.casting));
    final pad = isCompact(context)
        ? const EdgeInsets.fromLTRB(16, 64, 16, 32)
        : const EdgeInsets.fromLTRB(32, 24, 32, 64);
    final header = Row(
      children: [
        Expanded(child: pageTitle(l.soundEqualizer, 32, maxLines: 1)),
        if (caps?.equalizer ?? false)
          Semantics(
            container: true,
            label: l.soundEqualizer,
            child: Switch(
              value: eq.enabled,
              activeTrackColor: Pm.accent,
              onChanged: (v) => n.updateEq((e) => e.copyWith(enabled: v)),
            ),
          ),
      ],
    );
    if (caps == null) {
      return Container(
        color: Pm.base,
        child: const Center(child: CircularProgressIndicator()),
      );
    }
    if (!caps.equalizer) {
      return Container(
        color: Pm.base,
        child: ListView(
          padding: pad,
          children: [
            header,
            const SizedBox(height: 16),
            SoundNote(
              Platform.isIOS ? l.soundEqUnavailableIos : l.soundEqUnavailable,
            ),
          ],
        ),
      );
    }
    final gains = gainsForBands(
      eq.curve,
      caps.bands,
      minDb: caps.minDb,
      maxDb: caps.maxDb,
    );
    final peak = [...gains, 0.0].reduce(max);
    final headroom = peak + eq.preampDb;
    return Container(
      color: Pm.base,
      child: ListView(
        padding: pad,
        children: [
          header,
          if (casting) ...[
            const SizedBox(height: 8),
            SoundNote(l.soundCastNote, icon: Icons.cast_connected),
          ],
          const SizedBox(height: 8),
          AnimatedOpacity(
            duration: const Duration(milliseconds: 150),
            opacity: eq.enabled ? 1 : 0.45,
            child: IgnorePointer(
              ignoring: !eq.enabled,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  SoundSection(l.eqPresets),
                  _Choices(eq: eq),
                  const SizedBox(height: 16),
                  _Bands(caps: caps, gains: gains, eq: eq),
                  const SizedBox(height: 8),
                  _ProfileActions(eq: eq),
                  const SizedBox(height: 16),
                  DbSlider(
                    label: l.eqPreamp,
                    value: eq.preampDb,
                    min: kEqPreampMinDb,
                    max: kEqPreampMaxDb,
                    onChanged: (v) =>
                        n.updateEq((e) => e.copyWith(preampDb: v)),
                  ),
                  if (headroom > 0.5)
                    _ClipWarning(
                      fixTo: (-peak * 2).floor() / 2,
                      onFix: (v) => n.updateEq((e) => e.copyWith(preampDb: v)),
                    ),
                  if (caps.bassBoost) ...[
                    const SizedBox(height: 16),
                    DbSlider(
                      label: l.eqBassBoost,
                      value: eq.bassBoost * 100,
                      min: 0,
                      max: 100,
                      format: (v) => '${v.round()}%',
                      onChanged: (v) =>
                          n.updateEq((e) => e.copyWith(bassBoost: v / 100)),
                    ),
                  ],
                  if (caps.surround) ...[
                    const SizedBox(height: 16),
                    SoundRow(
                      title: l.eqSurround,
                      subtitle: l.eqSurroundHint,
                      trailing: Switch(
                        value: eq.surround,
                        activeTrackColor: Pm.accent,
                        onChanged: (v) =>
                            n.updateEq((e) => e.copyWith(surround: v)),
                      ),
                    ),
                    if (eq.surround)
                      DbSlider(
                        label: l.eqStrength,
                        value: eq.surroundStrength * 100,
                        min: 0,
                        max: 100,
                        format: (v) => '${v.round()}%',
                        onChanged: (v) => n.updateEq(
                          (e) => e.copyWith(surroundStrength: v / 100),
                        ),
                      ),
                  ],
                  const SizedBox(height: 24),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: Pm.text,
                        side: BorderSide(color: Pm.muted),
                      ),
                      icon: const Icon(Icons.restart_alt, size: 18),
                      label: Text(l.eqReset),
                      onPressed: () => _reset(context, ref),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _reset(BuildContext context, WidgetRef ref) async {
    final l = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(l.eqReset),
        content: Text(l.eqResetConfirm),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.eqReset),
          ),
        ],
      ),
    );
    if (ok == true) ref.read(soundProvider.notifier).updateEq((e) => e.reset());
  }
}

/// Presets, saved profiles and the custom curve as pills.
class _Choices extends ConsumerWidget {
  final EqSettings eq;
  const _Choices({required this.eq});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.read(soundProvider.notifier);
    final l = context.l10n;
    return PillBar(
      children: [
        for (final p in eq.profiles)
          Chip2(
            p.name,
            icon: const Icon(Icons.person_outline, size: 16),
            selected: eq.selection == ProfileSelection(p.id),
            onTap: () => n.updateEq((e) => e.selectProfile(p.id)),
          ),
        if (eq.custom.isNotEmpty || eq.selection is CustomSelection)
          Chip2(
            l.eqCustom,
            icon: const Icon(Icons.tune, size: 16),
            selected: eq.selection is CustomSelection,
            onTap: () => n.updateEq((e) => e.selectCustom()),
          ),
        for (final p in EqPreset.values)
          Chip2(
            eqPresetName(l, p),
            selected: eq.selection == PresetSelection(p),
            onTap: () => n.updateEq((e) => e.selectPreset(p)),
          ),
      ],
    );
  }
}

/// One vertical slider per device band, at the device's own frequencies and range.
class _Bands extends ConsumerWidget {
  final SoundCaps caps;
  final List<double> gains;
  final EqSettings eq;
  const _Bands({required this.caps, required this.gains, required this.eq});

  static String _hz(double hz) {
    if (hz >= 1000) {
      final k = hz / 1000;
      return '${k >= 10 || k == k.roundToDouble() ? k.round() : k.toStringAsFixed(1)}k';
    }
    return '${hz.round()}';
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final n = ref.read(soundProvider.notifier);
    final l = context.l10n;
    return SizedBox(
      height: scaledHeight(context, 240, text: 30),
      child: Row(
        children: [
          for (var i = 0; i < caps.bands.length; i++)
            Expanded(
              child: Column(
                children: [
                  // The slider reads the band and its value; these labels are for the eye.
                  ExcludeSemantics(
                    child: Text(
                      formatDb(gains[i]).replaceAll(' dB', ''),
                      maxLines: 1,
                      style: TextStyle(
                        color: Pm.subdued,
                        fontSize: 12,
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                  ),
                  Expanded(
                    // "60 Hz, +3.0 dB, slider"; up and down move it half a dB.
                    child: Semantics(
                      container: true,
                      label: spokenHz(l, caps.bands[i]),
                      child: RotatedBox(
                        quarterTurns: 3,
                        child: SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            trackHeight: 3,
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 14,
                            ),
                          ),
                          child: Slider(
                            value: gains[i].clamp(caps.minDb, caps.maxDb),
                            min: caps.minDb,
                            max: caps.maxDb,
                            divisions: ((caps.maxDb - caps.minDb) * 2).round(),
                            activeColor: Pm.accent,
                            semanticFormatterCallback: formatDb,
                            onChanged: (v) {
                              HapticFeedback.selectionClick();
                              n.updateEq((e) => e.setBand(caps.bands, i, v));
                            },
                          ),
                        ),
                      ),
                    ),
                  ),
                  ExcludeSemantics(
                    child: Text(
                      _hz(caps.bands[i]),
                      maxLines: 1,
                      style: TextStyle(color: Pm.subdued, fontSize: 12),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}

/// Save the curve as a profile; rename or delete the selected profile.
class _ProfileActions extends ConsumerWidget {
  final EqSettings eq;
  const _ProfileActions({required this.eq});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final prof = eq.selectedProfile;
    final style = TextButton.styleFrom(foregroundColor: Pm.text);
    return Wrap(
      spacing: 4,
      children: [
        TextButton.icon(
          style: style,
          icon: const Icon(Icons.bookmark_add_outlined, size: 18),
          label: Text(l.eqSaveProfile),
          onPressed: () => _save(context, ref),
        ),
        if (prof != null) ...[
          TextButton.icon(
            style: style,
            icon: const Icon(Icons.edit_outlined, size: 18),
            label: Text(l.eqRename),
            onPressed: () => _rename(context, ref, prof),
          ),
          TextButton.icon(
            style: style,
            icon: const Icon(Icons.delete_outline, size: 18),
            label: Text(l.eqDelete),
            onPressed: () => _delete(context, ref, prof),
          ),
        ],
      ],
    );
  }

  Future<void> _save(BuildContext context, WidgetRef ref) async {
    final l = context.l10n;
    final name = await _askName(context, l.eqSaveProfile, '');
    if (name == null || !context.mounted) return;
    final id = DateTime.now().microsecondsSinceEpoch.toRadixString(36);
    ref
        .read(soundProvider.notifier)
        .updateEq((e) => e.saveProfile(name, id: id));
    toast(context, l.eqProfileSaved);
  }

  Future<void> _rename(BuildContext context, WidgetRef ref, EqProfile p) async {
    final name = await _askName(context, context.l10n.eqRename, p.name);
    if (name == null) return;
    ref
        .read(soundProvider.notifier)
        .updateEq((e) => e.renameProfile(p.id, name));
  }

  Future<void> _delete(BuildContext context, WidgetRef ref, EqProfile p) async {
    final l = context.l10n;
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(l.eqDeleteConfirm(p.name)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.eqDelete),
          ),
        ],
      ),
    );
    if (ok == true) {
      ref.read(soundProvider.notifier).updateEq((e) => e.deleteProfile(p.id));
    }
  }

  /// Asks for a profile name; null when cancelled or left empty.
  static Future<String?> _askName(
    BuildContext context,
    String title,
    String initial,
  ) async {
    final name = await showDialog<String>(
      context: context,
      builder: (_) => _NameDialog(title: title, initial: initial),
    );
    final n = cleanProfileName(name ?? '');
    return n.isEmpty ? null : n;
  }
}

/// Asks for a profile name. Owns its text controller, so it is disposed only after the dialog's
/// closing animation (disposing it right after `showDialog` returns breaks that animation).
class _NameDialog extends StatefulWidget {
  final String title;
  final String initial;
  const _NameDialog({required this.title, required this.initial});
  @override
  State<_NameDialog> createState() => _NameDialogState();
}

class _NameDialogState extends State<_NameDialog> {
  late final _c = TextEditingController(text: widget.initial);

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(widget.title),
    content: TextField(
      controller: _c,
      autofocus: true,
      maxLength: 40,
      textCapitalization: TextCapitalization.sentences,
      decoration: InputDecoration(labelText: context.l10n.eqProfileName),
      onSubmitted: (v) => Navigator.pop(context, v),
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context),
        child: Text(context.l10n.commonCancel),
      ),
      FilledButton(
        onPressed: () => Navigator.pop(context, _c.text),
        child: Text(context.l10n.commonSave),
      ),
    ],
  );
}

/// Bands above 0 dB plus the pre-amp can clip: offers the pre-amp that avoids it.
class _ClipWarning extends StatelessWidget {
  final double fixTo;
  final ValueChanged<double> onFix;
  const _ClipWarning({required this.fixTo, required this.onFix});
  @override
  Widget build(BuildContext context) {
    final v = fixTo.clamp(kEqPreampMinDb, 0.0);
    return Row(
      children: [
        Expanded(
          child: Text(
            context.l10n.eqClipWarning(formatDb(v)),
            style: TextStyle(color: Pm.subdued, fontSize: 12),
          ),
        ),
        TextButton(
          onPressed: () => onFix(v),
          child: Text(context.l10n.eqFixClipping),
        ),
      ],
    );
  }
}
