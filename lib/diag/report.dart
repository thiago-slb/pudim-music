import 'diag.dart';
import 'redact.dart';

/// Builds the diagnostics text: an info header ([info], e.g. app build, OS, locale, settings),
/// this run's log and the previous run's log, all passed through [redact] with [secrets] and
/// [hosts].
String buildDiagnosticsReport({
  required Map<String, Object?> info,
  required List<String> log,
  String? previousRun,
  Iterable<String> secrets = const [],
  Iterable<String> hosts = const [],
  DateTime? at,
}) {
  final now = at ?? DateTime.now();
  final b = StringBuffer()
    ..writeln('Pudim diagnostics')
    ..writeln('Generated: ${now.toIso8601String()} (UTC${_offset(now)})')
    ..writeln();
  final width = info.keys.fold<int>(0, (w, k) => k.length > w ? k.length : w);
  for (final e in info.entries) {
    b.writeln('${e.key.padRight(width)}  ${e.value ?? '-'}');
  }
  b
    ..writeln()
    ..writeln(
      '--- Log (this run, ${log.length} lines, max ${Diag.capacity}) ---',
    )
    ..writeln(log.isEmpty ? '(empty)' : log.join('\n'));
  if (previousRun != null && previousRun.trim().isNotEmpty) {
    b
      ..writeln()
      ..writeln('--- Log (previous run) ---')
      ..writeln(previousRun.trimRight());
  }
  return redact(b.toString(), secrets: secrets, hosts: hosts);
}

String _offset(DateTime t) {
  final o = t.timeZoneOffset;
  final sign = o.isNegative ? '-' : '+';
  final m = o.inMinutes.abs();
  return '$sign${(m ~/ 60).toString().padLeft(2, '0')}:${(m % 60).toString().padLeft(2, '0')}';
}
