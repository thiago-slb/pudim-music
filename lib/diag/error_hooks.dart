import 'dart:isolate';

import 'package:flutter/foundation.dart';

import 'diag.dart';

RawReceivePort? _isolatePort;

/// Sends every uncaught error to the [Diag] log.
///
/// - Framework errors (build, layout, paint, gestures): [FlutterError.onError]. The previous
///   handler still runs, so debug builds keep printing the usual red error report.
/// - Uncaught async errors (futures, timers, platform channels): [PlatformDispatcher.onError].
/// - Anything that still reaches the isolate: an error listener on [Isolate.current].
///
/// No `runZonedGuarded`: [PlatformDispatcher.onError] catches the same errors without a custom
/// zone, and a zone would have to wrap `WidgetsFlutterBinding.ensureInitialized` to avoid
/// "zone mismatch" warnings.
void installErrorHooks() {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    final where = details.context?.toDescription();
    Diag.add(
      DiagLevel.error,
      'flutter',
      [if (details.library != null) details.library!, ?where].join(' / '),
      error: details.exception,
      stack: details.stack,
      // The previous handler prints the full report in debug builds.
      print: previous == null,
    );
    previous?.call(details);
  };

  PlatformDispatcher.instance.onError = (error, stack) {
    Diag.e('uncaught', 'uncaught error', error, stack);
    // Handled: release builds carry on as before (the engine would only print it).
    return true;
  };

  _isolatePort?.close();
  _isolatePort = RawReceivePort((Object? pair) {
    if (pair is List && pair.length == 2) {
      Diag.e(
        'isolate',
        'uncaught error',
        pair[0] ?? 'unknown',
        pair[1] is String ? StackTrace.fromString(pair[1] as String) : null,
      );
    }
  }, 'pudim-diag-errors');
  Isolate.current.addErrorListener(_isolatePort!.sendPort);
}
