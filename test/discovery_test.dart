import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/api/discovery.dart';

List<int> reply(Object j) => utf8.encode(jsonEncode(j));

void main() {
  group('reply parsing', () {
    test('a normal Jellyfin answer', () {
      final s = parseDiscoveryReply(
        reply({
          'Address': 'http://192.0.2.10:8096/',
          'Id': 'abc123',
          'Name': 'Living room',
          'EndpointAddress': null,
        }),
      );
      expect(s, isNotNull);
      expect(s!.id, 'abc123');
      expect(s.name, 'Living room');
      expect(s.address, 'http://192.0.2.10:8096');
      expect(s.hostLabel, '192.0.2.10:8096');
    });

    test('keeps a base path; nameless servers show their host', () {
      final s = parseDiscoveryReply(
        reply({'Address': 'https://media.example.com/jellyfin', 'Id': 'x'}),
      );
      expect(s!.address, 'https://media.example.com/jellyfin');
      expect(s.name, 'media.example.com');
      expect(s.hostLabel, 'media.example.com');
    });

    test('malformed replies are ignored', () {
      for (final bytes in [
        <int>[],
        utf8.encode('Who is JellyfinServer?'), // our own broadcast echoed back
        utf8.encode('{not json'),
        [0xff, 0xfe, 0x00],
        reply([1, 2]),
        reply({'Id': 'x'}),
        reply({'Address': 'http://192.0.2.1:8096'}),
        reply({'Address': 'http://192.0.2.1:8096', 'Id': ''}),
        reply({'Address': 'ftp://192.0.2.1', 'Id': 'x'}),
        reply({'Address': 'not a url', 'Id': 'x'}),
        reply({'Address': 42, 'Id': 'x'}),
        List<int>.filled(9000, 32),
      ]) {
        expect(parseDiscoveryReply(bytes), isNull, reason: '$bytes');
      }
    });
  });

  group('merging', () {
    const a = DiscoveredServer(id: '1', name: 'Beta', address: 'http://a');
    const b = DiscoveredServer(id: '2', name: 'alpha', address: 'http://b');

    test('one entry per server, sorted by name', () {
      var l = mergeDiscovered(const [], a);
      l = mergeDiscovered(l, b);
      expect(l.map((s) => s.name), ['alpha', 'Beta']);
    });

    test('the same answer twice changes nothing', () {
      final l = mergeDiscovered([a], a);
      expect(l, [a]);
      expect(identical(mergeDiscovered(l, a), l), isTrue);
    });

    test('a new address for the same id replaces the old one', () {
      const a2 = DiscoveredServer(id: '1', name: 'Beta', address: 'http://c');
      expect(mergeDiscovered([a, b], a2), [a2, b]);
    });
  });
}
