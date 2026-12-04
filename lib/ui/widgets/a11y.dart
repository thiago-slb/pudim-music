import 'package:material_ui/material_ui.dart' hide RepeatMode;

import '../../audio/player.dart' show RepeatMode;

import '../../l10n/l10n.dart';
import '../theme.dart';

/// How much the system text size grows text, clamped to [max] (the app itself caps text at 2x,
/// see main.dart). 1.0 at the default size.
double textGrowth(BuildContext context, {double max = 2}) =>
    (MediaQuery.textScalerOf(context).scale(14) / 14).clamp(1.0, max);

/// A fixed height whose [text] part (the lines of text in it, in logical pixels at 1x) grows with
/// the system text size, so rows, bars and headers never clip large text. Exactly [base] at 1x.
double scaledHeight(
  BuildContext context,
  double base, {
  required double text,
}) => base + text * (textGrowth(context) - 1);

/// Screen reader node for an icon button that is on or off (shuffle, repeat, like): read as
/// "[label], switch, on/off", toggled with a double tap. The visible tooltip, if any, describes
/// the action instead and is left out of the reading.
class ToggleSemantics extends StatelessWidget {
  final String label;
  final bool toggled;
  final VoidCallback? onTap;
  final Widget child;
  const ToggleSemantics({
    super.key,
    required this.label,
    required this.toggled,
    required this.onTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    enabled: onTap != null,
    toggled: toggled,
    label: label,
    onTap: onTap,
    excludeSemantics: true,
    child: child,
  );
}

/// Screen reader node for a button drawn without a Material button (theme keys, orbs): one
/// labelled button, nothing inside it read separately.
class ButtonSemantics extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final Widget child;
  const ButtonSemantics({
    super.key,
    required this.label,
    required this.onTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) => Semantics(
    container: true,
    button: true,
    enabled: onTap != null,
    label: label,
    onTap: onTap,
    excludeSemantics: true,
    child: child,
  );
}

/// How far a screen reader's "increase" and "decrease" move a seek bar.
const seekStep = Duration(seconds: 10);

/// Reads a seek bar as "Track position, 1:23 of 3:45, slider"; swiping up or down (TalkBack) or
/// adjusting (VoiceOver) seeks 10 seconds forward or back. [onSeek] null: not seekable (nothing
/// playing).
class SeekSemantics extends StatelessWidget {
  final Duration position;
  final Duration duration;
  final ValueChanged<Duration>? onSeek;
  final Widget child;
  const SeekSemantics({
    super.key,
    required this.position,
    required this.duration,
    required this.onSeek,
    required this.child,
  });

  Duration _clamp(Duration d) => d < Duration.zero
      ? Duration.zero
      : (duration > Duration.zero && d > duration ? duration : d);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    String value(Duration d) =>
        l.a11ySeekValue(formatDuration(_clamp(d)), formatDuration(duration));
    final seek = onSeek;
    final canSeek = seek != null && duration > Duration.zero;
    return Semantics(
      container: true,
      slider: true,
      enabled: canSeek,
      label: l.a11yTrackPosition,
      value: value(position),
      increasedValue: value(position + seekStep),
      decreasedValue: value(position - seekStep),
      onIncrease: canSeek ? () => seek(_clamp(position + seekStep)) : null,
      onDecrease: canSeek ? () => seek(_clamp(position - seekStep)) : null,
      excludeSemantics: true,
      child: child,
    );
  }
}

/// "60 Hz" / "1.5 kHz", for screen readers and labels.
String spokenHz(L10n l, double hz) {
  if (hz >= 1000) {
    final k = hz / 1000;
    final s = k >= 10 || k == k.roundToDouble()
        ? '${k.round()}'
        : k.toStringAsFixed(1);
    return l.a11yKilohertz(s);
  }
  return l.a11yHertz('${hz.round()}');
}

/// "Repeat: off" / "Repeat: all" / "Repeat: one", the repeat button's name with its mode.
String repeatLabel(L10n l, RepeatMode mode) => switch (mode) {
  RepeatMode.off => l.a11yRepeatOff,
  RepeatMode.all => l.a11yRepeatAll,
  RepeatMode.one => l.a11yRepeatOne,
};

/// A row's text and its control side by side. With large system text a wide control (a button,
/// a menu) moves under the text instead of pushing it off screen; switches and icons stay beside.
class TextAndControl extends StatelessWidget {
  final Widget text;
  final Widget? control;
  const TextAndControl({super.key, required this.text, this.control});

  /// Whether wide controls go under the text at this text size (a menu can then take the full
  /// width: `isExpanded` on a DropdownButton).
  static bool stacks(BuildContext context) => textGrowth(context) >= 1.3;

  @override
  Widget build(BuildContext context) {
    final c = control;
    if (c == null) return Row(children: [Expanded(child: text)]);
    final small = c is Switch || c is Icon;
    if (small || !stacks(context)) {
      return Row(
        children: [
          Expanded(child: text),
          c,
        ],
      );
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [text, const SizedBox(height: 8), c],
    );
  }
}
