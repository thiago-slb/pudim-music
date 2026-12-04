import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

/// Severity of a [Diag] line.
enum DiagLevel {
  debug('D'),
  info('I'),
  warn('W'),
  error('E');

  const DiagLevel(this.letter);
  final String letter;
}

/// One line of the diagnostics log.
class DiagEntry {
  DiagEntry(this.at, this.level, this.tag, this.message);
  final DateTime at;
  final DiagLevel level;
  final String tag;
  final String message;

  /// How many times in a row the same line was logged (shown as "(xN)").
  int repeat = 1;

  String format() {
    final t = at.toIso8601String();
    final times = repeat > 1 ? ' (x$repeat)' : '';
    return '$t ${level.letter} $tag: $message$times';
  }
}

/// On-device diagnostics log: the last [capacity] lines in memory, written to a file in the app
/// support folder on errors, every few minutes and when the app goes to the background.
///
/// Nothing leaves the device: the log is only read by Settings > About > Diagnostics, which
/// redacts it and lets the person copy or share it.
class Diag {
  Diag._();

  static const capacity = 500;

  /// Longest message kept (a huge response body must not fill the buffer).
  static const maxMessage = 2000;

  /// Stack frames kept per error.
  static const maxFrames = 12;

  static const fileName = 'diagnostics.log';
  static const previousFileName = 'diagnostics.prev.log';

  static final _buf = ListQueue<DiagEntry>();
  static File? _file;
  static File? _previous;
  static bool _dirty = false;
  static Timer? _errorFlush;
  static Timer? _periodic;
  static Future<void> _writing = Future.value();

  /// Where debug builds print each line (tests replace it).
  @visibleForTesting
  static void Function(String line)? printer = kDebugMode ? debugPrint : null;

  /// Clock (tests replace it).
  @visibleForTesting
  static DateTime Function() now = DateTime.now;

  static void d(String tag, String message) =>
      add(DiagLevel.debug, tag, message);
  static void i(String tag, String message) =>
      add(DiagLevel.info, tag, message);
  static void w(String tag, String message, [Object? error, StackTrace? st]) =>
      add(DiagLevel.warn, tag, message, error: error, stack: st);
  static void e(String tag, String message, [Object? error, StackTrace? st]) =>
      add(DiagLevel.error, tag, message, error: error, stack: st);

  /// Adds a line. Identical consecutive lines are folded into one with a counter, so a failure
  /// that repeats every few seconds does not push everything else out of the buffer.
  static void add(
    DiagLevel level,
    String tag,
    String message, {
    Object? error,
    StackTrace? stack,
    bool print = true,
  }) {
    var text = message;
    if (error != null) text = '$text | ${_describe(error)}';
    if (text.length > maxMessage) {
      text = '${text.substring(0, maxMessage)}… [${text.length} chars]';
    }
    if (stack != null) {
      final frames = stack
          .toString()
          .split('\n')
          .where((l) => l.trim().isNotEmpty)
          .take(maxFrames);
      text = '$text\n  ${frames.join('\n  ')}';
    }
    final last = _buf.isEmpty ? null : _buf.last;
    if (last != null &&
        last.level == level &&
        last.tag == tag &&
        last.message == text) {
      last.repeat++;
    } else {
      _buf.add(DiagEntry(now(), level, tag, text));
      while (_buf.length > capacity) {
        _buf.removeFirst();
      }
    }
    _dirty = true;
    if (print) printer?.call('[$tag] $text');
    if (level == DiagLevel.error && _file != null) {
      _errorFlush ??= Timer(const Duration(seconds: 1), () {
        _errorFlush = null;
        unawaited(flush());
      });
    }
  }

  static final _lastByKey = <String, String>{};

  /// For something that is retried on a timer (probes, playback reports): logs only when the
  /// outcome for [key] changes, so a failure that repeats every few seconds is one line.
  /// Call [recovered] when it works again.
  static void changed(
    String key,
    DiagLevel level,
    String tag,
    String message, [
    Object? error,
  ]) {
    final sig = error == null ? message : '$message | ${_describe(error)}';
    if (_lastByKey[key] == sig) return;
    _lastByKey[key] = sig;
    add(level, tag, message, error: error);
  }

  /// See [changed]. Logs "[what] ok again" if [key] had failed.
  static void recovered(String key, String tag, String what) {
    if (_lastByKey.remove(key) != null) i(tag, '$what ok again');
  }

  static String _describe(Object error) {
    if (error is DioException) {
      final o = error.requestOptions;
      final status = error.response?.statusCode;
      final first = (error.message ?? '').split('\n').first;
      final cause = error.error;
      return [
        'DioException(${error.type.name}${status == null ? '' : ' $status'})',
        '${o.method} ${o.path}',
        if (first.isNotEmpty) first,
        if (cause != null) cause.toString().split('\n').first,
      ].join(' ');
    }
    final s = error.toString();
    final type = error.runtimeType.toString();
    return s.startsWith(type) || s.startsWith('Instance of') ? s : '$type: $s';
  }

  /// Lines currently in memory, oldest first.
  static List<String> lines() => [for (final e in _buf) e.format()];

  /// Starts writing the log to [dir]. The file from the previous run is kept aside (it may hold
  /// what happened right before a crash) and goes into the report too.
  static Future<void> attach(Directory dir) async {
    final file = File('${dir.path}${Platform.pathSeparator}$fileName');
    final prev = File('${dir.path}${Platform.pathSeparator}$previousFileName');
    try {
      if (await file.exists()) await file.rename(prev.path);
    } catch (e) {
      w('diag', 'could not keep the previous log', e);
    }
    _file = file;
    _previous = prev;
    _dirty = true;
    _periodic?.cancel();
    _periodic = Timer.periodic(const Duration(minutes: 2), (_) {
      if (_dirty) unawaited(flush());
    });
    await flush();
  }

  /// Writes the buffer to the file (at most [capacity] lines, so the file stays small).
  static Future<void> flush() {
    final f = _file;
    if (f == null || !_dirty) return _writing;
    _dirty = false;
    final text = '${lines().join('\n')}\n';
    return _writing = _writing.then((_) async {
      try {
        final tmp = File('${f.path}.tmp');
        await tmp.writeAsString(text, flush: true);
        await tmp.rename(f.path);
      } catch (e) {
        // Logged in memory only (writing again would loop).
        add(DiagLevel.warn, 'diag', 'could not write the log | $e');
        _dirty = false;
      }
    });
  }

  /// Log of the previous run (null when there is none).
  static Future<String?> previousRun() async {
    final f = _previous;
    if (f == null) return null;
    try {
      if (!await f.exists()) return null;
      final lines = (await f.readAsString()).trimRight().split('\n');
      // The file is written by this class, but cap it anyway in case it was not.
      final keep = lines.length > capacity * 4
          ? lines.sublist(lines.length - capacity * 4)
          : lines;
      return keep.join('\n');
    } catch (e) {
      w('diag', 'could not read the previous log', e);
      return null;
    }
  }

  @visibleForTesting
  static Future<void> reset() async {
    await _writing;
    _buf.clear();
    _lastByKey.clear();
    _file = null;
    _previous = null;
    _dirty = false;
    _errorFlush?.cancel();
    _errorFlush = null;
    _periodic?.cancel();
    _periodic = null;
  }
}
