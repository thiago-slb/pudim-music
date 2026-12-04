import 'dart:convert';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import '../../api/response_cache.dart';
import '../../config.dart';
import '../../diag/diag.dart';
import '../../diag/report.dart';
import '../../l10n/l10n.dart';
import '../../state/app_theme.dart';
import '../../state/locale.dart';
import '../../state/offline.dart';
import '../../state/session.dart';
import '../../ui/theme.dart';
import '../../ui/widgets/actions.dart';
import '../../version.dart';

/// Builds one settings row (the settings page passes its own, so these look like the others).
typedef SettingsRowBuilder = Widget Function({
  required String title,
  String? subtitle,
  Widget? trailing,
  VoidCallback? onTap,
});

/// Settings > About: "Share diagnostics" and "Copy diagnostics". The report is built only when
/// tapped, redacted on the device, and goes nowhere unless the person shares it.
class DiagnosticsRows extends ConsumerStatefulWidget {
  const DiagnosticsRows({super.key, required this.row});
  final SettingsRowBuilder row;

  @override
  ConsumerState<DiagnosticsRows> createState() => _DiagnosticsRowsState();
}

class _DiagnosticsRowsState extends ConsumerState<DiagnosticsRows> {
  bool _busy = false;

  Future<void> _run(Future<void> Function(String report) action) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await action(await diagnosticsReport(ref, context));
    } catch (e, st) {
      Diag.e('diag', 'report failed', e, st);
      if (mounted) toast(context, context.l10n.settingsDiagnosticsFailed('$e'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _copy(String report) async {
    await Clipboard.setData(ClipboardData(text: report));
    if (mounted) toast(context, context.l10n.settingsDiagnosticsCopied);
  }

  Future<void> _share(String report) async {
    final l10n = context.l10n;
    final stamp = DateTime.now()
        .toIso8601String()
        .replaceAll(RegExp(r'[:.]'), '-')
        .substring(0, 19);
    final name = 'pudim-diagnostics-$stamp.txt';
    final bytes = utf8.encode(report);
    // Phones and macOS have a share sheet; on Windows and Linux the report is saved to a file.
    if (Platform.isAndroid || Platform.isIOS || Platform.isMacOS) {
      final dir = await getTemporaryDirectory();
      final f = File('${dir.path}${Platform.pathSeparator}$name');
      await f.writeAsBytes(bytes, flush: true);
      await SharePlus.instance.share(
        ShareParams(
          files: [XFile(f.path, mimeType: 'text/plain')],
          subject: l10n.settingsDiagnosticsSubject,
          title: l10n.settingsDiagnosticsSubject,
        ),
      );
      return;
    }
    final saved = await FilePicker.saveFile(
      dialogTitle: l10n.settingsDiagnosticsSaveDialog,
      fileName: name,
      bytes: bytes,
      mimeType: 'text/plain',
    );
    if (saved != null && mounted) {
      toast(context, l10n.settingsDiagnosticsSaved);
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final icon = _busy
        ? SizedBox(
            width: 20,
            height: 20,
            child: CircularProgressIndicator(strokeWidth: 2, color: Pm.accent),
          )
        : null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        widget.row(
          title: l.settingsDiagnosticsShare,
          subtitle: l.settingsDiagnosticsShareSubtitle,
          trailing: icon ?? Icon(Icons.ios_share, color: Pm.subdued),
          onTap: _busy ? null : () => _run(_share),
        ),
        widget.row(
          title: l.settingsDiagnosticsCopy,
          subtitle: l.settingsDiagnosticsCopySubtitle,
          trailing: icon ?? Icon(Icons.copy, color: Pm.subdued),
          onTap: _busy ? null : () => _run(_copy),
        ),
      ],
    );
  }
}

/// The redacted diagnostics report: app and device info, settings, and the log.
Future<String> diagnosticsReport(WidgetRef ref, BuildContext context) async {
  final prefs = ref.read(prefsProvider);
  final notifier = ref.read(sessionProvider.notifier);
  final session = ref.read(sessionProvider).value;
  final urls = notifier.urls;
  final locale = ref.read(localeProvider);
  final theme = ref.read(appThemeProvider);
  final offline = ref.read(offlineProvider);
  final media = MediaQuery.maybeOf(context);
  final accounts = notifier.accounts;

  String yes(bool v) => v ? 'yes' : 'no';
  final base = session?.api.baseUrl;
  final server = base == null
      ? '-'
      : base == urls.lan
      ? 'local network address'
      : 'main address';

  // Only switches and numbers: text settings may hold addresses or names.
  final flags = <String>[
    for (final k in prefs.getKeys().toList()..sort())
      if (prefs.get(k) case final v? when v is bool || v is num) '$k=$v',
  ];

  final info = <String, Object?>{
    'App': 'Pudim build $appBuild${playStoreBuild ? ' (Play Store)' : ''}',
    'OS': '${Platform.operatingSystem} ${Platform.operatingSystemVersion}',
    'Dart': Platform.version.split(' ').first,
    'Device locale': PlatformDispatcher.instance.locale.toLanguageTag(),
    'App language': locale?.toLanguageTag() ?? 'system',
    'Theme': theme.id,
    if (media != null)
      'Screen':
          '${media.size.width.round()}x${media.size.height.round()} '
          '@${media.devicePixelRatio.toStringAsFixed(2)}x, '
          'text x${media.textScaler.scale(1).toStringAsFixed(2)}',
    'Signed in': yes(session != null),
    'Server in use': server,
    'Local address set': yes(urls.lan.isNotEmpty),
    'Extras server set': yes(ref.read(extrasUrlProvider).isNotEmpty),
    'Accounts': accounts.length,
    'Offline mode': yes(ResponseCache.instance?.offline.value ?? false),
    'Downloaded tracks': offline.tracks.length,
    'Downloads pending': offline.pending.length,
    'Settings': flags.isEmpty ? '-' : flags.join(', '),
  };

  final secrets = <String>{
    for (final a in accounts) ...[a.userName, a.userId],
    ...?session == null ? null : [session.userName, session.userId],
    ?session?.api.token,
    ?prefs.getString('deviceId'),
    ?prefs.getString('userName'),
    ?prefs.getString('lastUser'),
  };
  final hosts = <String>{
    for (final a in accounts) ...[
      ..._addresses(a.lan),
      ..._addresses(a.wan),
      ..._addresses(a.extras),
    ],
    ..._addresses(base ?? ''),
    ..._addresses(urls.lan),
    ..._addresses(urls.wan),
    ..._addresses(ref.read(extrasUrlProvider)),
    // Part of the device name sent to the server ("Pudim <computer name>").
    Platform.localHostname,
  };

  await Diag.flush();
  return buildDiagnosticsReport(
    info: info,
    log: Diag.lines(),
    previousRun: await Diag.previousRun(),
    secrets: secrets,
    hosts: hosts,
  );
}

/// A server address and its host name (both must disappear from the report).
Iterable<String> _addresses(String url) sync* {
  if (url.trim().isEmpty) return;
  yield url;
  final host = Uri.tryParse(url)?.host ?? '';
  if (host.isNotEmpty) yield host;
}
