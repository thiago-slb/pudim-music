import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/api/server_address.dart';

DioException dio(DioExceptionType t, {Object? error, int? status}) =>
    DioException(
      requestOptions: RequestOptions(path: '/'),
      type: t,
      error: error,
      response: status == null
          ? null
          : Response(
              requestOptions: RequestOptions(path: '/'),
              statusCode: status,
            ),
    );

void main() {
  group('candidates', () {
    // What the user types → addresses tried, in order.
    final table = <String, List<String>?>{
      // public names: https only, unless http is typed
      'jellyfin.example.com': [
        'https://jellyfin.example.com',
        'https://jellyfin.example.com:8920',
      ],
      '  Jellyfin.Example.com/  ': [
        'https://jellyfin.example.com',
        'https://jellyfin.example.com:8920',
      ],
      'example.com:8096': ['https://example.com:8096'],
      'http://example.com': ['http://example.com'],
      'https://example.com/jellyfin/': ['https://example.com/jellyfin'],
      'https://example.com:443/jellyfin//': ['https://example.com/jellyfin'],
      'example.com/jellyfin': [
        'https://example.com/jellyfin',
        'https://example.com:8920/jellyfin',
      ],
      // a pasted web client link
      'https://example.com/jellyfin/web/index.html#!/home.html': [
        'https://example.com/jellyfin',
      ],
      'https://example.com/web/#/details?id=1': ['https://example.com'],
      // home addresses: http first, Jellyfin's port first
      '192.168.1.20': [
        'http://192.168.1.20:8096',
        'http://192.168.1.20',
        'https://192.168.1.20',
        'https://192.168.1.20:8920',
      ],
      '10.0.0.5:8096': ['http://10.0.0.5:8096', 'https://10.0.0.5:8096'],
      '172.16.0.1:8920': ['https://172.16.0.1:8920', 'http://172.16.0.1:8920'],
      'nas.local:8096/': ['http://nas.local:8096', 'https://nas.local:8096'],
      'nas': [
        'http://nas:8096',
        'http://nas',
        'https://nas',
        'https://nas:8920',
      ],
      'http://192.168.1.20': [
        'http://192.168.1.20',
        'http://192.168.1.20:8096',
      ],
      'https://192.168.1.20': [
        'https://192.168.1.20',
        'https://192.168.1.20:8920',
      ],
      '[fd00::5]:8096': ['http://[fd00::5]:8096', 'https://[fd00::5]:8096'],
      'localhost:8096': ['http://localhost:8096', 'https://localhost:8096'],
      // documentation range (public): https only
      '192.0.2.10:8096': ['https://192.0.2.10:8096'],
      // user:pass@ is dropped
      'https://me:secret@example.com': ['https://example.com'],
      // unusable
      '': null,
      '   ': null,
      'http://': null,
      'ftp://example.com': null,
      'example.com:99999': null,
      'example.com:abc': null,
      'exa mple.com': ['https://example.com', 'https://example.com:8920'],
      'bad\$host': null,
    };
    table.forEach((typed, want) {
      test('"$typed"', () => expect(serverCandidates(typed), want));
    });
  });

  test('home host detection', () {
    for (final h in [
      'localhost',
      'nas',
      'server.lan',
      'media.home.arpa',
      'box.local',
      '127.0.0.1',
      '10.1.2.3',
      '172.31.255.1',
      '192.168.0.1',
      '100.100.1.1',
      '169.254.1.1',
      'fd12::1',
      'fe80::1',
      '::1',
    ]) {
      expect(isLocalHost(h), isTrue, reason: h);
    }
    for (final h in [
      'example.com',
      '192.0.2.1',
      '198.51.100.7',
      '172.32.0.1',
      '2001:db8::1',
    ]) {
      expect(isLocalHost(h), isFalse, reason: h);
    }
  });

  group('error classification', () {
    test('timeouts', () {
      for (final t in [
        DioExceptionType.connectionTimeout,
        DioExceptionType.receiveTimeout,
        DioExceptionType.sendTimeout,
      ]) {
        expect(classifyDioError(dio(t)).kind, ServerFailure.timeout);
      }
    });

    test('TLS', () {
      expect(
        classifyDioError(dio(DioExceptionType.badCertificate)).kind,
        ServerFailure.tls,
      );
      expect(
        classifyDioError(
          dio(
            DioExceptionType.connectionError,
            error: const HandshakeException('CERTIFICATE_VERIFY_FAILED'),
          ),
        ).kind,
        ServerFailure.tls,
      );
    });

    test('DNS, refused, unreachable network', () {
      ServerFailure sock(String msg, [int? code]) => classifyDioError(
        dio(
          DioExceptionType.connectionError,
          error: SocketException(
            msg,
            osError: code == null ? null : OSError('', code),
          ),
        ),
      ).kind;
      expect(
        sock('Failed host lookup: \'nope.example.com\''),
        ServerFailure.hostNotFound,
      );
      expect(sock('x', 11001), ServerFailure.hostNotFound);
      expect(sock('Connection refused', 111), ServerFailure.refused);
      expect(sock('x', 10061), ServerFailure.refused);
      expect(sock('x', 61), ServerFailure.refused);
      expect(sock('Network is unreachable', 101), ServerFailure.offline);
      expect(sock('x', 10060), ServerFailure.timeout);
      expect(sock('something else', 5), ServerFailure.unreachable);
    });

    test('HTTP statuses', () {
      ServerError bad(int s, {bool auth = false}) => classifyDioError(
        dio(DioExceptionType.badResponse, status: s),
        auth: auth,
      );
      expect(bad(401, auth: true).kind, ServerFailure.badCredentials);
      expect(bad(403, auth: true).kind, ServerFailure.forbidden);
      expect(bad(401).kind, ServerFailure.notJellyfin);
      expect(bad(404).kind, ServerFailure.notJellyfin);
      final e = bad(503);
      expect(e.kind, ServerFailure.serverError);
      expect(e.status, 503);
    });

    test('anything else', () {
      expect(
        classifyDioError(dio(DioExceptionType.unknown, error: 'boom')).kind,
        ServerFailure.unreachable,
      );
      expect(
        classifyIoError(TimeoutException('t')).kind,
        ServerFailure.timeout,
      );
    });
  });

  group('public info', () {
    test('accepts Jellyfin', () {
      final i = parsePublicInfo(
        'https://example.com',
        '{"Id":"abc","Version":"10.10.7","ServerName":"Home","ProductName":"Jellyfin Server"}',
      );
      expect(i?.id, 'abc');
      expect(i?.name, 'Home');
      expect(i?.url, 'https://example.com');
    });

    test('rejects other answers', () {
      for (final body in [
        '<html>Router login</html>',
        '{}',
        '[]',
        '{"Id":"","Version":"1"}',
        '{"Id":"x"}',
        '{"Id":"x","Version":"4.8","ProductName":"Emby Server"}',
        null,
      ]) {
        expect(parsePublicInfo('u', body), isNull, reason: '$body');
      }
    });
  });

  group('resolve', () {
    ServerInfo ok(String url) =>
        ServerInfo(url: url, id: 'id', name: 'n', version: '10.10.0');

    test(
      'takes the first candidate that answers, in preference order',
      () async {
        final r = await resolveServer(
          '192.168.1.20',
          probe: (u) async {
            if (u == 'http://192.168.1.20:8096') {
              await Future<void>.delayed(const Duration(milliseconds: 30));
              return ok(u);
            }
            if (u == 'http://192.168.1.20') return ok(u); // answers faster
            throw const ServerError(ServerFailure.refused);
          },
        );
        expect(r.url, 'http://192.168.1.20:8096');
      },
    );

    test('falls through to later candidates', () async {
      final r = await resolveServer(
        'nas',
        probe: (u) async => u == 'https://nas'
            ? ok(u)
            : throw const ServerError(ServerFailure.refused),
      );
      expect(r.url, 'https://nas');
    });

    test('reports the most telling failure', () async {
      await expectLater(
        resolveServer(
          'nas',
          probe: (u) async => throw ServerError(
            u == 'https://nas' ? ServerFailure.tls : ServerFailure.refused,
          ),
        ),
        throwsA(
          isA<ServerError>().having((e) => e.kind, 'kind', ServerFailure.tls),
        ),
      );
      await expectLater(
        resolveServer(
          'example.com',
          probe: (u) async =>
              throw const ServerError(ServerFailure.notJellyfin, status: 404),
        ),
        throwsA(
          isA<ServerError>().having(
            (e) => e.kind,
            'kind',
            ServerFailure.notJellyfin,
          ),
        ),
      );
    });

    test('unexpected errors are classified too', () async {
      await expectLater(
        resolveServer(
          'example.com',
          probe: (u) async =>
              throw const SocketException('Failed host lookup: x'),
        ),
        throwsA(
          isA<ServerError>().having(
            (e) => e.kind,
            'kind',
            ServerFailure.hostNotFound,
          ),
        ),
      );
    });

    test('bad address', () async {
      await expectLater(
        resolveServer('http://'),
        throwsA(
          isA<ServerError>().having(
            (e) => e.kind,
            'kind',
            ServerFailure.badAddress,
          ),
        ),
      );
    });
  });
}
