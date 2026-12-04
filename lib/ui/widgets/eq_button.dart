import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../audio/sound_settings.dart';
import '../../features/settings/sound_page.dart';
import '../../l10n/l10n.dart';
import '../theme.dart';

/// Shortcut to the equalizer (Now Playing, player bar). Accent-colored while it is on; hidden
/// where there is no equalizer (iOS, macOS).
class EqualizerButton extends ConsumerWidget {
  final double size;
  const EqualizerButton({super.key, this.size = 18});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final caps = ref.watch(soundCapsProvider).value;
    if (caps == null || !caps.equalizer) return const SizedBox.shrink();
    final on = ref.watch(soundProvider.select((s) => s.eq.enabled));
    return IconButton(
      tooltip: context.l10n.soundEqualizer,
      isSelected: on,
      icon: Icon(
        Icons.equalizer_rounded,
        size: size,
        color: on ? Pm.accent : Pm.subdued,
      ),
      onPressed: () => context.go('/settings/sound/eq'),
    );
  }
}
