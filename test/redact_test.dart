import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/diag/redact.dart';

void main() {
  group('URLs and hosts', () {
    test('URL with port and path keeps the scheme only', () {
      expect(
        redact('GET https://music.example.com:8920/Items?x=1 failed'),
        'GET https://<host>/Items?x=1 failed',
      );
      expect(redact('http://jellyfin.local:8096'), 'http://<host>');
    });

    test('user info in a URL goes too', () {
      expect(
        redact('ws://alice:hunter2@media.example.org/socket'),
        'ws://<host>/socket',
      );
    });

    test('IPv4 URL', () {
      expect(
        redact('http://192.168.1.20:8096/System/Info/Public'),
        'http://<host>/System/Info/Public',
      );
    });

    test('IPv6 URL with brackets and port', () {
      expect(redact('http://[2001:db8::1]:8096/web'), 'http://<host>/web');
    });

    test('host names without a scheme', () {
      expect(
        redact("SocketException: Failed host lookup: 'jf.home' (OS Error)"),
        "SocketException: Failed host lookup: '<host>' (OS Error)",
      );
      expect(
        redact('connecting to music.example.com now'),
        'connecting to <host> now',
      );
      expect(redact('nas.lan answered'), '<host> answered');
      expect(
        redact('Connection refused, address = myserver, port = 5000'),
        'Connection refused, address = <host>, port = 5000',
      );
    });

    test('code and file names are not mistaken for hosts', () {
      const s =
          '#0 Jellyfin.reachable (package:pudim_music/api/jellyfin.dart:102:7)';
      expect(redact(s), s);
      expect(redact('the host is down'), 'the host is down');
      expect(
        redact('player.dart and cache.json'),
        'player.dart and cache.json',
      );
    });

    test('public documentation hosts stay', () {
      const s = 'See https://docs.flutter.dev/testing/errors for more';
      expect(redact(s), s);
    });
  });

  group('IP addresses', () {
    test('IPv4', () {
      expect(redact('from 10.0.0.7 to 172.16.254.1.'), 'from <ip> to <ip>.');
      expect(redact('peer=8.8.8.8,'), 'peer=<ip>,');
    });

    test('not IPv4: versions, out-of-range octets, longer dotted numbers', () {
      expect(redact('version 1.2.3'), 'version 1.2.3');
      expect(redact('999.1.1.1'), '999.1.1.1');
      expect(redact('1.2.3.4.5'), '1.2.3.4.5');
      expect(redact('v1.2.3.4'), 'v1.2.3.4');
    });

    test('IPv6 full, compressed, loopback, link-local with zone', () {
      expect(redact('a 2001:0db8:85a3:0000:0000:8a2e:0370:7334 b'), 'a <ip> b');
      expect(redact('a 2001:db8::8a2e:370:7334 b'), 'a <ip> b');
      expect(redact('loopback ::1 ok'), 'loopback <ip> ok');
      expect(redact('fe80::1ff:fe23:4567:890a%wlan0 up'), '<ip> up');
      expect(redact('[fd00::5]:8096'), '[<ip>]:8096');
    });

    test('IPv4-mapped IPv6', () {
      expect(redact('::ffff:192.168.0.10'), '<ip>');
    });

    test('not IPv6: times, durations, MAC-like and stack positions', () {
      expect(redact('at 12:34:56.789'), 'at 12:34:56.789');
      expect(
        redact('2026-12-04T10:11:12.345 I app: hi'),
        '2026-12-04T10:11:12.345 I app: hi',
      );
      expect(redact('0:03:25.000000'), '0:03:25.000000');
      expect(redact('player.dart:418:7'), 'player.dart:418:7');
    });
  });

  group('tokens and keys', () {
    test('api_key and other secret query parameters', () {
      expect(
        redact('/Audio/x/stream?static=true&api_key=abcdef0123&foo=1'),
        '/Audio/x/stream?static=true&api_key=<redacted>&foo=1',
      );
      expect(redact('?ApiKey=XYZ'), '?ApiKey=<redacted>');
      expect(
        redact('access_token=eyJhbGci.payload.sig;'),
        'access_token=<redacted>;',
      );
      expect(redact('password=hunter2 user'), 'password=<redacted> user');
      expect(redact('DeviceId=a1b2c3'), 'DeviceId=<redacted>');
    });

    test('X-Emby-Token header', () {
      expect(
        redact('X-Emby-Token: 0123456789abcdef'),
        'X-Emby-Token: <redacted>',
      );
      expect(
        redact('{X-Emby-Token=abc, Accept=json}'),
        '{X-Emby-Token=<redacted>',
      );
    });

    test('Authorization header (MediaBrowser and Bearer)', () {
      expect(
        redact(
          'Authorization: MediaBrowser Client="Pudim", Device="Phone", '
          'DeviceId="d1", Version="1", Token="secret123"',
        ),
        'Authorization: <redacted>',
      );
      expect(
        redact('authorization=Bearer abc.def'),
        'authorization=<redacted>',
      );
      expect(redact('sent Bearer abc.def.ghi'), 'sent Bearer <redacted>');
    });

    test('Token="..." on its own', () {
      expect(
        redact('MediaBrowser Token="s3cr3t", Client="x"'),
        'MediaBrowser Token="<redacted>", Client="x"',
      );
    });

    test('JSON secrets', () {
      expect(
        redact('{"AccessToken":"abc","User":{"Name":"x"}}'),
        '{"AccessToken":"<redacted>","User":{"Name":"x"}}',
      );
      expect(redact('{"Pw": "hunter2"}'), '{"Pw": "<redacted>"}');
      expect(redact('{"Username": "alice"}'), '{"Username": "<redacted>"}');
    });
  });

  group('ids, e-mails, paths', () {
    test('Jellyfin ids (32 hex) and GUIDs', () {
      expect(
        redact('/Users/5f2b8c0d9e1a4b3c8d7e6f5a4b3c2d1e/Items'),
        '/Users/<id>/Items',
      );
      expect(redact('item 5F2B8C0D9E1A4B3C8D7E6F5A4B3C2D1E'), 'item <id>');
      expect(redact('id=5f2b8c0d-9e1a-4b3c-8d7e-6f5a4b3c2d1e!'), 'id=<id>!');
    });

    test('short hex (cache keys, colors) stays', () {
      expect(redact('key cbf29ce484222325'), 'key cbf29ce484222325');
    });

    test('e-mail addresses', () {
      expect(
        redact('mail alice.smith+pudim@example.co.uk now'),
        'mail <email> now',
      );
    });

    test('user name inside file paths', () {
      expect(
        redact(r'C:\Users\alice\AppData\Roaming\Pudim\x.log'),
        r'C:\Users\<user>\AppData\Roaming\Pudim\x.log',
      );
      expect(
        redact(r'C:\\Users\\alice\\AppData'),
        r'C:\\Users\\<user>\\AppData',
      );
      expect(
        redact('/Users/bob/Library/Caches'),
        '/Users/<user>/Library/Caches',
      );
      expect(
        redact('/home/carol/.local/share/pudim'),
        '/home/<user>/.local/share/pudim',
      );
    });
  });

  group('known secrets', () {
    test('server addresses, user name and token given by the app', () {
      final out = redact(
        'user Alice on my-nas (https://my-nas:8096) token tok_9f8e7d',
        hosts: ['https://my-nas:8096', 'my-nas'],
        secrets: ['Alice', 'tok_9f8e7d'],
      );
      expect(out, 'user <redacted> on <host> (<host>) token <redacted>');
    });

    test('whole words only, case-insensitive', () {
      expect(
        redact('Ann annotated ANN', secrets: ['ann']),
        '<redacted> annotated <redacted>',
      );
    });

    test('very short values are ignored', () {
      expect(redact('a b c', secrets: ['a', 'b']), 'a b c');
    });
  });

  test('a realistic log line comes out clean', () {
    const line =
        '2026-12-04T10:11:12.345 W net: playback report failed | '
        'DioException(connectionError) POST /Sessions/Playing/Progress '
        'The connection errored: Failed host lookup: \'music.example.com\' '
        'SocketException: Failed host lookup: \'music.example.com\' '
        '(OS Error: No address associated with hostname, errno = 7)';
    final out = redact(line);
    expect(out, isNot(contains('music.example.com')));
    expect(out, contains('/Sessions/Playing/Progress'));
    expect(out, contains('2026-12-04T10:11:12.345 W net'));
  });
}
