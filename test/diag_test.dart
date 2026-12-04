import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/diag/diag.dart';
import 'package:pudim_music/diag/error_hooks.dart';
import 'package:pudim_music/diag/report.dart';

void main() {
  final printed = <String>[];
  setUp(() async {
    await Diag.reset();
    printed.clear();
    Diag.printer = printed.add;
    Diag.now = () => DateTime(2026, 12, 4, 10, 11, 12);
  });
  tearDown(() async {
    await Diag.reset();
    Diag.now = DateTime.now;
  });

  group('ring buffer', () {
    test('keeps the last lines, timestamped, with level and tag', () {
      for (var i = 0; i < Diag.capacity + 20; i++) {
        Diag.i('t', 'line $i');
      }
      final lines = Diag.lines();
      expect(lines.length, Diag.capacity);
      expect(lines.first, '2026-12-04T10:11:12.000 I t: line 20');
      expect(lines.last, endsWith('I t: line ${Diag.capacity + 19}'));
    });

    test('repeated lines fold into one with a counter', () {
      Diag.w('net', 'down');
      Diag.w('net', 'down');
      Diag.w('net', 'down');
      Diag.i('net', 'up');
      expect(Diag.lines(), [
        '2026-12-04T10:11:12.000 W net: down (x3)',
        '2026-12-04T10:11:12.000 I net: up',
      ]);
    });

    test('long messages are cut and stacks keep a few frames', () {
      Diag.e('x', 'a' * (Diag.maxMessage + 500));
      expect(Diag.lines().single.length, lessThan(Diag.maxMessage + 100));
      final st = StackTrace.fromString(
        List.generate(40, (i) => '#$i frame$i').join('\n'),
      );
      Diag.e('x', 'boom', StateError('bad'), st);
      final last = Diag.lines().last;
      expect(last, contains('boom | StateError: Bad state: bad'));
      expect(last, contains('#${Diag.maxFrames - 1} frame'));
      expect(last, isNot(contains('#${Diag.maxFrames} frame')));
    });

    test('Dio errors are summarized on one line', () {
      Diag.w(
        'net',
        'failed',
        DioException.connectionError(
          requestOptions: RequestOptions(path: '/Items', method: 'GET'),
          reason: 'no route',
          error: const SocketException('Network is unreachable'),
        ),
      );
      final line = Diag.lines().single;
      expect(line, contains('DioException(connectionError) GET /Items'));
      expect(line, contains('Network is unreachable'));
      expect(line.split('\n').length, 1);
    });

    test('debug printing goes through the printer', () {
      Diag.i('t', 'hello');
      expect(printed, ['[t] hello']);
    });
  });

  group('changed / recovered', () {
    test('a failure repeated on a timer is logged once until it recovers', () {
      for (var i = 0; i < 5; i++) {
        Diag.changed('k', DiagLevel.warn, 'jam', 'sync failed', 'timeout');
        Diag.i('other', 'line $i'); // interleaved lines do not break it
      }
      expect(Diag.lines().where((l) => l.contains('sync failed')).length, 1);
      Diag.recovered('k', 'jam', 'sync');
      expect(Diag.lines().last, endsWith('I jam: sync ok again'));
      Diag.changed('k', DiagLevel.warn, 'jam', 'sync failed', 'timeout');
      expect(Diag.lines().where((l) => l.contains('sync failed')).length, 2);
    });

    test('a different failure is logged again', () {
      Diag.changed('k', DiagLevel.warn, 't', 'failed', 'A');
      Diag.changed('k', DiagLevel.warn, 't', 'failed', 'B');
      expect(Diag.lines().length, 2);
    });

    test('recovered without a failure logs nothing', () {
      Diag.recovered('nothing', 't', 'x');
      expect(Diag.lines(), isEmpty);
    });
  });

  group('file', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('pudim_diag');
    });
    tearDown(() async {
      await Diag.reset();
      await tmp.delete(recursive: true);
    });

    File log() => File('${tmp.path}${Platform.pathSeparator}${Diag.fileName}');

    test('flush writes the buffer; the previous run is kept aside', () async {
      await Diag.attach(tmp);
      Diag.i('t', 'first run');
      await Diag.flush();
      expect(log().readAsStringSync(), contains('first run'));

      // Next launch.
      await Diag.reset();
      Diag.i('t', 'second run');
      await Diag.attach(tmp);
      expect(await Diag.previousRun(), contains('first run'));
      expect(log().readAsStringSync(), contains('second run'));
      expect(log().readAsStringSync(), isNot(contains('first run')));
    });

    test('errors reach the disk on their own', () async {
      await Diag.attach(tmp);
      Diag.e('t', 'crash soon');
      await Future<void>.delayed(const Duration(milliseconds: 1500));
      expect(log().readAsStringSync(), contains('crash soon'));
    });

    test('the file stays small (at most the buffer)', () async {
      await Diag.attach(tmp);
      for (var i = 0; i < Diag.capacity * 3; i++) {
        Diag.i('t', 'line $i ${'x' * 100}');
      }
      await Diag.flush();
      final lines = log().readAsStringSync().trim().split('\n');
      expect(lines.length, Diag.capacity);
    });

    test('no previous run: null', () async {
      await Diag.attach(tmp);
      expect(await Diag.previousRun(), isNull);
    });
  });

  group('error hooks', () {
    test('framework errors are logged and still reach the old handler', () {
      final before = FlutterError.onError;
      final dispatcherBefore = PlatformDispatcher.instance.onError;
      final seen = <FlutterErrorDetails>[];
      FlutterError.onError = seen.add;
      try {
        installErrorHooks();
        FlutterError.reportError(
          FlutterErrorDetails(
            exception: StateError('layout broke'),
            library: 'rendering library',
          ),
        );
        expect(seen.length, 1);
        expect(Diag.lines().last, contains('E flutter: rendering library'));
        expect(Diag.lines().last, contains('layout broke'));

        final handled = PlatformDispatcher.instance.onError!(
          ArgumentError('async boom'),
          StackTrace.current,
        );
        expect(handled, isTrue);
        expect(Diag.lines().last, contains('E uncaught'));
        expect(Diag.lines().last, contains('async boom'));
      } finally {
        FlutterError.onError = before;
        PlatformDispatcher.instance.onError = dispatcherBefore;
      }
    });
  });

  group('report', () {
    test('header, settings and both logs, redacted', () {
      final r = buildDiagnosticsReport(
        info: {'App': 'Pudim build 1', 'Theme': 'night'},
        log: [
          '2026-12-04T10:11:12.000 W net: GET https://music.example.com/Users/'
              '0123456789abcdef0123456789abcdef/Items failed',
          '2026-12-04T10:11:12.000 I app: user Alice signed in',
        ],
        previousRun: '2026-12-03T09:00:00.000 E uncaught: token=abc123',
        secrets: ['Alice'],
        hosts: ['music.example.com'],
        at: DateTime(2026, 12, 4, 10, 30),
      );
      expect(r, startsWith('Pudim diagnostics\n'));
      expect(r, contains('App    Pudim build 1'));
      expect(r, contains('Theme  night'));
      expect(r, contains('--- Log (this run, 2 lines'));
      expect(r, contains('--- Log (previous run) ---'));
      expect(r, contains('https://<host>/Users/<id>/Items failed'));
      expect(r, contains('user <redacted> signed in'));
      expect(r, contains('token=<redacted>'));
      for (final leak in [
        'music.example.com',
        'Alice',
        'abc123',
        '0123456789abcdef',
      ]) {
        expect(r, isNot(contains(leak)));
      }
    });

    test('empty log says so; no previous section without one', () {
      final r = buildDiagnosticsReport(info: const {}, log: const []);
      expect(r, contains('(empty)'));
      expect(r, isNot(contains('previous run')));
    });
  });
}
