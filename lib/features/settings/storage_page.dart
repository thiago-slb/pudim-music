import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../l10n/l10n.dart';
import '../../state/download_quality.dart';
import '../../state/offline.dart';
import '../../state/storage.dart';
import '../../ui/responsive.dart';
import '../../ui/theme.dart';
import '../../ui/widgets/actions.dart';
import '../../ui/widgets/common.dart';
import '../../ui/widgets/page_header.dart';
import '../../ui/widgets/themed.dart';
import '../playlist/playlist_page.dart' show OfflineCover;

/// "1.4 GB" in the reader's language ([units] is "B,KB,MB,GB,TB" translated).
String formatBytes(int bytes, List<String> units, String locale) {
  var v = bytes.toDouble();
  var i = 0;
  while (v >= 1024 && i < units.length - 1) {
    v /= 1024;
    i++;
  }
  final pattern = i >= 2 && v < 10 ? '0.#' : '0';
  return '${NumberFormat(pattern, locale).format(v)} ${units[i]}';
}

extension on BuildContext {
  String fmtSize(int bytes) => formatBytes(
    bytes,
    l10n.storageSizeUnits.split(','),
    Localizations.localeOf(this).toString(),
  );
}

/// Settings > Storage: what the downloads take, free space, download quality, each downloaded
/// collection (biggest first) and the caches that can be cleared.
class StoragePage extends ConsumerWidget {
  const StoragePage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final report = ref.watch(storageReportProvider);
    final r = report.value;
    final pending = ref.watch(offlineProvider.select((s) => s.pending));
    final compact = isCompact(context);
    return Container(
      color: Pm.base,
      child: ListView(
        padding: compact
            ? const EdgeInsets.fromLTRB(16, 64, 16, 32)
            : const EdgeInsets.fromLTRB(32, 24, 32, 64),
        children: [
          pageTitle(l.storageTitle, 32, maxLines: 1),
          const SizedBox(height: 16),
          if (r == null)
            report.hasError
                ? ErrorBox(
                    report.error!,
                    onRetry: () => ref.invalidate(storageReportProvider),
                  )
                : Padding(
                    padding: const EdgeInsets.symmetric(vertical: 24),
                    child: Text(
                      l.storageCalculating,
                      style: TextStyle(color: Pm.subdued),
                    ),
                  )
          else ...[
            _UsageBar(r),
            if (r.lowSpace) _LowSpace(),
            _heading(l.storageQuality),
            const _QualityRow(),
            const _RedownloadRow(),
            _heading(l.commonDownloads),
            if (r.collections.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Text(
                  l.storageNoDownloads,
                  style: TextStyle(color: Pm.subdued, fontSize: 13),
                ),
              )
            else ...[
              for (final c in r.collections)
                _CollectionRow(c, pending: pending),
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerLeft,
                child: OutlinedButton.icon(
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.redAccent,
                    side: const BorderSide(color: Colors.redAccent),
                  ),
                  icon: const Icon(Icons.delete_outline, size: 18),
                  label: Text(l.storageRemoveAll),
                  onPressed: () => _removeAll(context, ref, r),
                ),
              ),
            ],
            _heading(l.storageCacheTitle),
            _CacheRow(
              title: l.storageImageCache,
              subtitle: l.storageImageCacheSubtitle,
              bytes: r.imageCacheBytes,
              clear: clearImageCache,
            ),
            _CacheRow(
              title: l.storagePageCache,
              subtitle: l.storagePageCacheSubtitle,
              bytes: r.pageCacheBytes,
              clear: clearPageCache,
            ),
          ],
        ],
      ),
    );
  }

  static Widget _heading(String text) => Padding(
    padding: const EdgeInsets.only(top: 28, bottom: 8),
    child: SmallHeading(text, size: 18),
  );

  Future<void> _removeAll(
    BuildContext context,
    WidgetRef ref,
    StorageReport r,
  ) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.storageRemoveAll),
        content: Text(
          ctx.l10n.storageRemoveAllBody(
            r.trackCount,
            ctx.fmtSize(r.downloadBytes),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(ctx.l10n.commonCancel),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Colors.redAccent,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ctx.l10n.storageRemoveAllConfirm),
          ),
        ],
      ),
    );
    if (ok != true) return;
    await ref.read(offlineProvider.notifier).clearAll();
    if (context.mounted) toast(context, context.l10n.storageRemovedAll);
  }
}

/// Downloads, caches and free space as one bar, with the numbers under it.
class _UsageBar extends StatelessWidget {
  final StorageReport r;
  const _UsageBar(this.r);

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final caches = r.imageCacheBytes + r.pageCacheBytes;
    final free = r.freeBytes;
    final total = r.downloadBytes + caches + (free ?? 0);
    // Each line read as one: "Downloads, 1.4 GB".
    Widget legend(Color c, String label, String value) => MergeSemantics(
      child: Padding(
        padding: const EdgeInsets.only(top: 8),
        child: Row(
          children: [
            Container(
              width: 10,
              height: 10,
              decoration: BoxDecoration(color: c, shape: BoxShape.circle),
            ),
            const SizedBox(width: 8),
            Expanded(child: Text(label, style: const TextStyle(fontSize: 14))),
            Text(value, style: TextStyle(color: Pm.subdued, fontSize: 13)),
          ],
        ),
      ),
    );
    final cacheColor = Pm.accent.withValues(alpha: 0.45);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        // "1.4 GB, 320 songs" in one reading.
        MergeSemantics(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                context.fmtSize(r.downloadBytes),
                style: const TextStyle(
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                ),
              ),
              Text(
                l.commonSongCount(r.trackCount),
                style: TextStyle(color: Pm.subdued, fontSize: 13),
              ),
            ],
          ),
        ),
        if (free != null && total > 0) ...[
          const SizedBox(height: 12),
          // The bar only draws the lines below it, which are read instead.
          ExcludeSemantics(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(4),
              child: SizedBox(
                height: 8,
                child: Row(
                  children: [
                    _segment(r.downloadBytes, total, Pm.accent),
                    _segment(caches, total, cacheColor),
                    _segment(free, total, Pm.highlight),
                  ],
                ),
              ),
            ),
          ),
        ],
        legend(
          Pm.accent,
          l.storageDownloadsTitle,
          context.fmtSize(r.downloadBytes),
        ),
        legend(
          cacheColor,
          l.storageImageCache,
          context.fmtSize(r.imageCacheBytes),
        ),
        legend(
          cacheColor,
          l.storagePageCache,
          context.fmtSize(r.pageCacheBytes),
        ),
        if (free != null)
          legend(Pm.highlight, l.storageFree, context.fmtSize(free)),
      ],
    );
  }

  static Widget _segment(int part, int total, Color c) {
    // Something always shows (a 2 MB cache next to 100 GB free still gets a sliver).
    final flex = part <= 0 ? 0 : (part * 1000 ~/ total).clamp(4, 1000);
    if (flex == 0) return const SizedBox.shrink();
    return Expanded(
      flex: flex,
      child: Container(color: c),
    );
  }
}

class _LowSpace extends StatelessWidget {
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.only(top: 12),
    child: Row(
      children: [
        const Icon(Icons.warning_amber_rounded, color: Colors.orangeAccent),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            context.l10n.storageLowSpace,
            style: const TextStyle(color: Colors.orangeAccent, fontSize: 13),
          ),
        ),
      ],
    ),
  );
}

/// Title and subtitle on the left, a control on the right (same look as the settings rows).
class _Row extends StatelessWidget {
  final Widget leading;
  final String title;
  final String? subtitle;
  final Widget? trailing;
  final VoidCallback? onTap;
  const _Row({
    this.leading = const SizedBox.shrink(),
    required this.title,
    this.subtitle,
    this.trailing,
    this.onTap,
  });

  // The row's text is one node (a button when it opens something); the control beside it is
  // read on its own.
  @override
  Widget build(BuildContext context) =>
      Semantics(container: true, button: onTap != null, child: _ink());

  Widget _ink() => InkWell(
    onTap: onTap,
    borderRadius: BorderRadius.circular(6),
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        children: [
          leading,
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 14),
                ),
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
    ),
  );
}

/// Download quality: original or AAC, with the size of an hour under it.
class _QualityRow extends ConsumerStatefulWidget {
  const _QualityRow();
  @override
  ConsumerState<_QualityRow> createState() => _QualityRowState();
}

class _QualityRowState extends ConsumerState<_QualityRow> {
  late int _v = ref.read(offlineProvider.notifier).downloadQuality;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final perHour = bytesPerHour(_v);
    return _Row(
      title: l.storageQuality,
      subtitle: perHour == null
          ? l.storageQualityOriginalHint
          : l.storageQualityPerHour(context.fmtSize(perHour)),
      trailing: DropdownButton<int>(
        value: _v,
        dropdownColor: Pm.elevated,
        underline: const SizedBox.shrink(),
        borderRadius: BorderRadius.circular(8),
        items: [
          for (final q in downloadQualities)
            DropdownMenuItem(
              value: q,
              child: Text(q == 0 ? l.settingsQualityOriginal : 'AAC $q kbps'),
            ),
        ],
        onChanged: (v) async {
          if (v == null || v == _v) return;
          setState(() => _v = v);
          await ref.read(offlineProvider.notifier).setDownloadQuality(v);
          // The re-download row depends on it.
          ref.invalidate(storageReportProvider);
          if (context.mounted) toast(context, l.storageQualityChanged);
        },
      ),
    );
  }
}

/// "Re-download in the new quality" when some downloads were made with another setting.
class _RedownloadRow extends ConsumerWidget {
  const _RedownloadRow();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.watch(storageReportProvider);
    ref.watch(offlineProvider.select((s) => (s.files, s.pending.length)));
    final n = ref.read(offlineProvider.notifier).otherQuality().length;
    if (n == 0) return const SizedBox.shrink();
    final l = context.l10n;
    return _Row(
      title: l.storageRedownloadTitle,
      subtitle: l.storageRedownloadSubtitle(n),
      trailing: TextButton(
        onPressed: () async {
          await ref.read(offlineProvider.notifier).redownloadOtherQuality();
          if (context.mounted) toast(context, l.storageRedownloadStarted);
        },
        child: Text(l.storageRedownload),
      ),
    );
  }
}

/// One downloaded collection: cover, name, songs and size; tap opens it, the bin removes it.
class _CollectionRow extends ConsumerWidget {
  final CollectionUsage u;
  final Map<String, double> pending;
  const _CollectionRow(this.u, {required this.pending});

  OfflineCollection get c => u.collection;

  String _name(BuildContext context) => switch (c.id) {
    'liked' => context.l10n.commonLikedSongs,
    OfflineNotifier.loose => context.l10n.stateOfflineLoose,
    _ => c.name.isNotEmpty ? c.name : (c.head?.name ?? ''),
  };

  String get _route => switch (c.id) {
    'liked' => '/collection/tracks',
    OfflineNotifier.loose => '/collection/offline',
    _ => c.head != null ? routeFor(c.head!) : '/collection/offline',
  };

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = context.l10n;
    final name = _name(context);
    final total = c.trackIds.toSet().length;
    final waiting = c.trackIds.where(pending.containsKey).toSet().length;
    final Widget cover = switch (c.id) {
      'liked' => Container(
        width: 48,
        height: 48,
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(4),
          gradient: const LinearGradient(
            colors: [Color(0xFF450AF5), Color(0xFFC4EFD9)],
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
          ),
        ),
        child: const Icon(Icons.favorite, color: Colors.white, size: 20),
      ),
      _ when c.head != null => Cover(c.head, size: 48),
      _ => const OfflineCover(),
    };
    final subtitle = [
      l.commonSongCount(u.tracks),
      context.fmtSize(u.bytes),
      if (waiting > 0)
        l.widgetOfflineDownloadingProgress(total - waiting, total),
    ].join(' · ');
    return _Row(
      leading: Padding(padding: const EdgeInsets.only(right: 12), child: cover),
      title: name,
      subtitle: subtitle,
      onTap: () => context.go(_route),
      trailing: IconButton(
        tooltip: l.commonRemoveFromDevice,
        icon: Icon(Icons.delete_outline, color: Pm.subdued),
        onPressed: () => _remove(context, ref, name),
      ),
    );
  }

  Future<void> _remove(BuildContext context, WidgetRef ref, String name) async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(ctx.l10n.storageRemoveTitle(name)),
        content: Text(ctx.l10n.storageRemoveBody(ctx.fmtSize(u.freed))),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(ctx.l10n.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(ctx.l10n.commonRemove),
          ),
        ],
      ),
    );
    if (ok != true || !context.mounted) return;
    final notifier = ref.read(offlineProvider.notifier);
    const undoFor = Duration(seconds: 6);
    final messenger = ScaffoldMessenger.of(context);
    final l = context.l10n;
    await notifier.removeCollection(c.id, undoFor: undoFor);
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(l.storageRemoved(name)),
          width: 360,
          duration: undoFor - const Duration(milliseconds: 500),
          action: SnackBarAction(
            label: l.storageUndo,
            onPressed: () => notifier.undoRemove(c.id),
          ),
        ),
      );
  }
}

/// A cache with its size and a Clear button (downloads are never part of it).
class _CacheRow extends ConsumerStatefulWidget {
  final String title;
  final String subtitle;
  final int bytes;
  final Future<void> Function() clear;
  const _CacheRow({
    required this.title,
    required this.subtitle,
    required this.bytes,
    required this.clear,
  });
  @override
  ConsumerState<_CacheRow> createState() => _CacheRowState();
}

class _CacheRowState extends ConsumerState<_CacheRow> {
  bool _busy = false;

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    return _Row(
      title: widget.title,
      subtitle: '${context.fmtSize(widget.bytes)} · ${widget.subtitle}',
      trailing: TextButton(
        onPressed: _busy || widget.bytes == 0
            ? null
            : () async {
                setState(() => _busy = true);
                await widget.clear();
                ref.invalidate(storageReportProvider);
                if (!mounted) return;
                setState(() => _busy = false);
                if (context.mounted) toast(context, l.storageCleared);
              },
        child: Text(l.storageClear),
      ),
    );
  }
}
