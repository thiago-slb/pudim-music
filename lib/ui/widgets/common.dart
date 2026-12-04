import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../api/models.dart';
import '../../state/offline.dart';
import '../../state/session.dart';
import '../../l10n/l10n.dart';
import '../theme.dart';
import 'a11y.dart';
import 'offline_button.dart';
import 'theme_bits.dart';
import 'themed.dart';
import 'disk_image.dart';
import 'user_photo.dart';

/// Cover (square) or photo (round) of an item, with a placeholder.
class Cover extends ConsumerWidget {
  final Item? item;
  final double size;
  final bool round;
  final double radius;
  final String type;
  const Cover(
    this.item, {
    super.key,
    this.size = 48,
    this.round = false,
    this.radius = 4,
    this.type = 'Primary',
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final api = ref.watch(apiProvider);
    final it = item;
    final url = it == null
        ? null
        : api.imageUrl(
            it.imageItemId,
            type: type,
            size: (size * 2).clamp(64, 800).round(),
          );
    final icon = switch (it?.kind) {
      ItemKind.artist => Icons.person_outline,
      ItemKind.playlist => Icons.queue_music,
      ItemKind.album => Icons.album_outlined,
      _ => Icons.music_note_outlined,
    };
    final placeholder = Container(
      color: Pm.highlight,
      alignment: Alignment.center,
      child: Icon(icon, color: Pm.muted, size: size * 0.4),
    );
    ref.watch(offlineProvider.select((o) => o.covers.length));
    final saved = it == null || type != 'Primary'
        ? null
        : ref.read(offlineProvider.notifier).coverFile(it.imageItemId);
    // Decoded at the size it is drawn (offline covers are 600 px files; a 40 px row thumbnail
    // would otherwise hold a full-size bitmap). Width only, so the aspect ratio is kept; never
    // scaled up.
    final px = (size * MediaQuery.devicePixelRatioOf(context)).ceil();
    final img = saved != null
        ? Image(
            image: ResizeImage(FileImage(saved), width: px),
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => placeholder,
          )
        : url == null
        ? placeholder
        : Image(
            image: ResizeImage(DiskImage(url), width: px),
            width: size,
            height: size,
            fit: BoxFit.cover,
            gaplessPlayback: true,
            errorBuilder: (_, _, _) => placeholder,
          );
    return SizedBox(
      width: size,
      height: size,
      child: round
          ? ClipOval(child: img)
          : ClipRRect(borderRadius: BorderRadius.circular(radius), child: img),
    );
  }
}

/// Small album quality label ("FLAC" in green, the rest muted).
class QualityChip extends StatelessWidget {
  final String label;
  const QualityChip(this.label, {super.key});
  @override
  Widget build(BuildContext context) {
    final flac = label == 'FLAC';
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: flac ? const Color(0xFF246240) : Pm.highlight,
        borderRadius: BorderRadius.circular(4),
      ),
      child: Text(
        label,
        style: TextStyle(
          fontSize: 12,
          fontWeight: FontWeight.w700,
          color: flac ? Colors.white : Pm.subdued,
        ),
      ),
    );
  }
}

/// The theme's play/pause button (round accent, bevelled key or glossy orb).
class GreenPlayButton extends StatelessWidget {
  final double size;
  final bool playing;
  final VoidCallback onPressed;

  /// What a screen reader says instead of "Play"/"Pause".
  final String? semanticLabel;
  const GreenPlayButton({
    super.key,
    this.size = 56,
    this.playing = false,
    this.semanticLabel,
    required this.onPressed,
  });

  @override
  Widget build(BuildContext context) => HoverScale(
    child: ThemedPlayButton(
      size: size,
      playing: playing,
      semanticLabel: semanticLabel,
      onPressed: onPressed,
    ),
  );
}

class HoverScale extends StatefulWidget {
  final Widget child;
  final double scale;
  const HoverScale({super.key, required this.child, this.scale = 1.04});
  @override
  State<HoverScale> createState() => _HoverScaleState();
}

class _HoverScaleState extends State<HoverScale> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) => MouseRegion(
    onEnter: (_) => setState(() => _hover = true),
    onExit: (_) => setState(() => _hover = false),
    child: AnimatedScale(
      scale: _hover ? widget.scale : 1,
      duration: const Duration(milliseconds: 120),
      child: widget.child,
    ),
  );
}

/// Text link that underlines on mouse hover (artist name, album...).
class TextLink extends StatefulWidget {
  final String text;
  final VoidCallback? onTap;
  final TextStyle? style;
  const TextLink(this.text, {super.key, this.onTap, this.style});
  @override
  State<TextLink> createState() => _TextLinkState();
}

class _TextLinkState extends State<TextLink> {
  bool _hover = false;
  @override
  Widget build(BuildContext context) {
    final style = (widget.style ?? DefaultTextStyle.of(context).style).copyWith(
      decoration: _hover && widget.onTap != null
          ? TextDecoration.underline
          : TextDecoration.none,
      color: _hover && widget.onTap != null ? Pm.text : null,
    );
    return MouseRegion(
      cursor: widget.onTap != null
          ? SystemMouseCursors.click
          : MouseCursor.defer,
      onEnter: (_) => setState(() => _hover = true),
      onExit: (_) => setState(() => _hover = false),
      // Read as a link (an inline text link, which the tap target size rules exempt).
      child: Semantics(
        link: widget.onTap != null,
        child: GestureDetector(
          onTap: widget.onTap,
          child: Text(
            widget.text,
            style: style,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
      ),
    );
  }
}

/// "Artist 1, Artist 2" with each name clickable.
/// Cloud: it is in the catalog, not yet in the library (plays through the panel and downloads along).
class CloudBadge extends StatelessWidget {
  final double size;
  const CloudBadge({super.key, this.size = 14});

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(right: 4),
    child: Tooltip(
      message: context.l10n.widgetCommonCatalogBadge,
      child: Icon(Icons.cloud_outlined, size: size, color: Pm.subdued),
    ),
  );
}

class ArtistLinks extends StatelessWidget {
  final Item item;
  final TextStyle? style;
  const ArtistLinks(this.item, {super.key, this.style});

  @override
  Widget build(BuildContext context) {
    final list = item.artists.isNotEmpty ? item.artists : item.albumArtists;
    final st = style ?? TextStyle(color: Pm.subdued, fontSize: 13.5);
    if (list.isEmpty) return const SizedBox.shrink();
    return DefaultTextStyle(
      style: st,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      child: Wrap(
        clipBehavior: Clip.hardEdge,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (item.cloud) const CloudBadge(),
          OfflineBadge(item.id, size: st.fontSize ?? 14),
          for (var i = 0; i < list.length; i++) ...[
            TextLink(
              list[i].name,
              style: st,
              onTap: list[i].id.isEmpty
                  ? null
                  : () => context.go('/artist/${list[i].id}'),
            ),
            if (i < list.length - 1) Text(', ', style: st),
          ],
        ],
      ),
    );
  }
}

/// Section title with "Show all".
class SectionHeader extends StatelessWidget {
  final String title;
  final String? overline;
  final String? subtitle;
  final VoidCallback? onShowAll;
  const SectionHeader(
    this.title, {
    super.key,
    this.overline,
    this.subtitle,
    this.onShowAll,
  });

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 8, 0, 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.end,
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                if (overline != null)
                  Text(
                    overline!,
                    style: TextStyle(color: Pm.subdued, fontSize: 13),
                  ),
                Text(
                  // Retro: uppercase labels; wave: heavier, tighter type.
                  Pm.current.style == UiStyle.retro
                      ? title.toUpperCase()
                      : title,
                  style: TextStyle(
                    fontSize:
                        (MediaQuery.sizeOf(context).width < 700 ? 20 : 24) +
                        (Pm.current.style == UiStyle.wave ? 4 : 0),
                    fontWeight: Pm.current.style == UiStyle.wave
                        ? FontWeight.w900
                        : FontWeight.w800,
                    letterSpacing: switch (Pm.current.style) {
                      UiStyle.wave => -0.6,
                      UiStyle.retro => 1.5,
                      _ => null,
                    },
                    color: Pm.current.style == UiStyle.retro ? Pm.accent : null,
                  ),
                ),
                if (subtitle != null)
                  Text(
                    subtitle!,
                    style: TextStyle(color: Pm.subdued, fontSize: 13),
                  ),
              ],
            ),
          ),
          if (onShowAll != null)
            TextLink(
              context.l10n.widgetCommonShowAll,
              onTap: onShowAll,
              style: TextStyle(
                color: Pm.subdued,
                fontSize: 14,
                fontWeight: FontWeight.w700,
              ),
            ),
        ],
      ),
    );
  }
}

/// Transparent space above and below a [Chip2] pill, so its tap target is 48 dp tall.
const double _pillTapPad = 8;

class Chip2 extends StatelessWidget {
  final String label;
  final bool selected;
  final VoidCallback onTap;

  /// Space on the right; 0 inside a [PillBar], which spaces its pills itself.
  final double gap;

  /// Optional icon before the label (action pills such as "Find lyrics").
  final Widget? icon;
  const Chip2(
    this.label, {
    super.key,
    required this.selected,
    required this.onTap,
    this.gap = 0,
    this.icon,
  });

  @override
  Widget build(BuildContext context) {
    final t = Pm.current;
    final (deco, fg) = switch (t.style) {
      UiStyle.retro => (bevel(pressed: selected), selected ? t.accent : t.text),
      UiStyle.ruby => (
        BoxDecoration(
          color: selected ? t.text : const Color(0x1FFFFFFF),
          borderRadius: BorderRadius.circular(8),
        ),
        selected ? Colors.black : t.text,
      ),
      UiStyle.wave => (
        BoxDecoration(
          borderRadius: BorderRadius.circular(32),
          gradient: selected
              ? LinearGradient(
                  colors: [t.accent, Color.lerp(t.accent, Colors.pink, 0.45)!],
                )
              : null,
          border: selected ? null : Border.all(color: t.muted, width: 1.5),
        ),
        selected ? t.onAccent : t.text,
      ),
      UiStyle.glass => (
        glassPill(selected: selected),
        glassPillText(selected: selected),
      ),
      UiStyle.night => (
        BoxDecoration(
          color: selected ? t.text : t.highlight,
          borderRadius: BorderRadius.circular(32),
        ),
        selected ? Colors.black : t.text,
      ),
    };
    final retro = t.style == UiStyle.retro;
    return Padding(
      padding: EdgeInsets.only(right: gap),
      // A filter or choice: read as "Label, selected, button".
      child: Semantics(
        container: true,
        button: true,
        selected: selected,
        label: label,
        onTap: onTap,
        excludeSemantics: true,
        child: MouseRegion(
          cursor: SystemMouseCursors.click,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onTap,
            // A 48 dp tap target: transparent space above and below the 32 dp pill (as Material
            // chips do); [PillBar] overlaps its rows by that space so they look as before.
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: _pillTapPad),
              // As wide as the label: no alignment here, which made the pill take the whole line
              // inside a Wrap (pills stacked one under the other). Grows with large system fonts.
              child: Container(
                constraints: const BoxConstraints(minHeight: 32),
                padding: const EdgeInsets.symmetric(
                  horizontal: 14,
                  vertical: 6,
                ),
                decoration: deco,
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    if (icon != null) ...[
                      IconTheme(
                        data: IconThemeData(color: fg, size: 18),
                        child: icon!,
                      ),
                      const SizedBox(width: 6),
                    ],
                    Flexible(
                      child: Text(
                        retro ? label.toUpperCase() : label,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: fg,
                          fontSize: retro ? 12.5 : 14,
                          fontWeight: t.style == UiStyle.wave && selected
                              ? FontWeight.w800
                              : FontWeight.w500,
                          letterSpacing: retro ? 1 : null,
                          height: 1.2,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// The one way to lay out a group of pills: each pill as wide as its label, 8 px apart.
/// [scroll] keeps them on one line that scrolls sideways; otherwise they wrap onto more lines
/// when the screen is narrow. Never stretches a pill to the full width.
class PillBar extends StatelessWidget {
  final List<Widget> children;
  final bool scroll;
  final EdgeInsetsGeometry padding;
  const PillBar({
    super.key,
    required this.children,
    this.scroll = false,
    this.padding = EdgeInsets.zero,
  });

  @override
  Widget build(BuildContext context) => Padding(
    padding: padding,
    child: scroll
        // Starts at the left even inside a Column that centers its children.
        ? Align(
            alignment: Alignment.centerLeft,
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.center,
                children: [
                  for (var i = 0; i < children.length; i++) ...[
                    if (i > 0) const SizedBox(width: 8),
                    children[i],
                  ],
                ],
              ),
            ),
          )
        : Wrap(
            spacing: 8,
            // 8 between pills as drawn: their transparent tap space overlaps.
            runSpacing: 8 - 2 * _pillTapPad,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: children,
          ),
  );
}

/// Pills on one sideways-scrolling line with breathing room below (artist, search filters).
class ChipBar extends StatelessWidget {
  final List<Widget> children;
  final EdgeInsets padding;
  const ChipBar({
    super.key,
    required this.children,
    // The pills' own tap space (8 above and below) counts towards this.
    this.padding = const EdgeInsets.only(bottom: 16 - _pillTapPad),
  });

  @override
  Widget build(BuildContext context) =>
      PillBar(scroll: true, padding: padding, children: children);
}

class LoadingBox extends StatelessWidget {
  const LoadingBox({super.key});
  @override
  Widget build(BuildContext context) => const Center(
    child: Padding(padding: EdgeInsets.all(48), child: ThemedLoading()),
  );
}

class ErrorBox extends ConsumerWidget {
  final Object error;
  final VoidCallback? onRetry;
  const ErrorBox(this.error, {super.key, this.onRetry});
  @override
  Widget build(BuildContext context, WidgetRef ref) => Center(
    child: Padding(
      padding: const EdgeInsets.all(48),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          const ThemedBadgeIcon(Icons.cloud_off_rounded),
          const SizedBox(height: 16),
          Text(
            Pm.current.style == UiStyle.retro
                ? context.l10n.widgetCommonSomethingWentWrong.toUpperCase()
                : context.l10n.widgetCommonSomethingWentWrong,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 20,
              fontWeight: FontWeight.w700,
              color: Pm.current.style == UiStyle.retro ? Pm.accent : null,
            ),
          ),
          const SizedBox(height: 8),
          Text(
            '$error',
            style: TextStyle(color: Pm.subdued),
            textAlign: TextAlign.center,
          ),
          if (onRetry != null) ...[
            const SizedBox(height: 16),
            OutlinedButton(
              onPressed: onRetry,
              child: Text(context.l10n.commonRetry),
            ),
          ],
          // No internet: what is on the device keeps playing.
          if (ref.watch(
            offlineProvider.select((o) => o.tracks.isNotEmpty),
          )) ...[
            const SizedBox(height: 12),
            TextButton.icon(
              onPressed: () => context.go('/collection/offline'),
              icon: Icon(Icons.arrow_circle_down, color: Pm.accent),
              label: Text(context.l10n.widgetCommonListenDownloaded),
            ),
          ],
        ],
      ),
    ),
  );
}

/// Small icon with no background, which lights up on mouse hover.
class IconBtn extends StatelessWidget {
  final IconData icon;
  final String tooltip;
  final VoidCallback? onPressed;
  final double size;
  final Color? color;
  final bool active;

  /// On/off buttons (shuffle, repeat, like): a screen reader reads [toggleLabel] as a switch that
  /// is on when [active], instead of the tooltip (which names the action).
  final String? toggleLabel;
  const IconBtn(
    this.icon, {
    super.key,
    required this.tooltip,
    this.onPressed,
    this.size = 20,
    this.color,
    this.active = false,
    this.toggleLabel,
  });

  @override
  Widget build(BuildContext context) {
    final btn = _button();
    final label = toggleLabel;
    if (label == null) return btn;
    return ToggleSemantics(
      label: label,
      toggled: active,
      onTap: onPressed,
      child: btn,
    );
  }

  Widget _button() {
    final c = color ?? (active ? Pm.accent : Pm.subdued);
    // The button's own tooltip: also its label for screen readers (a Tooltip around it would
    // label the parent instead).
    return IconButton(
      tooltip: tooltip,
      onPressed: onPressed,
      icon: Icon(icon, size: size),
      color: c,
      hoverColor: Colors.transparent,
      style: ButtonStyle(
        foregroundColor: WidgetStateProperty.resolveWith(
          (s) => s.contains(WidgetState.hovered) && !active ? Pm.text : c,
        ),
      ),
    );
  }
}

/// Bubble with the user initial (opens Settings), as in the Spotify phone app.
class UserAvatar extends ConsumerWidget {
  final double size;
  const UserAvatar({super.key, this.size = 32});
  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void open() => context.go('/settings');
    return ButtonSemantics(
      label: context.l10n.commonSettings,
      onTap: open,
      // A 48 dp tap target (Android and iOS guidelines) around the smaller photo, which stays at
      // the start of the box; callers leave no extra gap after it.
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onTap: open,
        child: SizedBox.square(
          dimension: size < 48 ? 48 : size,
          child: Align(
            alignment: AlignmentDirectional.centerStart,
            child: MyPhoto(size: size),
          ),
        ),
      ),
    );
  }
}
