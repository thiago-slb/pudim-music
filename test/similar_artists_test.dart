import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/api/catalog.dart';
import 'package:pudim_music/api/models.dart';
import 'package:pudim_music/audio/voice_search.dart';
import 'package:pudim_music/features/home/home_page.dart';
import 'package:pudim_music/features/playlist/playlist_edit.dart';

class _Fake implements HttpClientAdapter {
  final Map<String, Object> responses;
  final requests = <RequestOptions>[];
  _Fake(this.responses);

  @override
  Future<ResponseBody> fetch(
    RequestOptions o,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(o);
    return ResponseBody.fromString(
      jsonEncode(responses[o.path] ?? {}),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

Item _pl(String name, [String? id]) =>
    Item(id: id ?? name, name: name, kind: ItemKind.playlist);

void main() {
  group('panel API', () {
    test(
      'because: seeds with their playlists, library and discover artists',
      () async {
        final fake = _Fake({
          '/api/player/because': {
            'slots': [
              {
                'seed': {'id': 'a1', 'name': 'Alcest'},
                'like': 'p1',
                'radio': 'p2',
                'similar': [
                  {'id': 'a2', 'name': 'Les Discrets'},
                  {'id': 'a3', 'name': 'Katatonia'},
                ],
                'discover': [
                  {
                    'kind': 'artist',
                    'deezer_id': 77,
                    'title': 'Sylvaine',
                    'cover': 'https://example.com/s.jpg',
                  },
                ],
              },
              {'seed': null}, // broken slot: skipped
            ],
          },
        });
        final cat = Catalog('t', baseUrl: 'http://x', adapter: fake);
        final slots = await cat.because();
        expect(slots, hasLength(1));
        final s = slots.single;
        expect(s.seed.name, 'Alcest');
        expect(s.seed.kind, ItemKind.artist);
        expect((s.likeId, s.radioId), ('p1', 'p2'));
        expect(s.similar.library.map((a) => a.id), ['a2', 'a3']);
        expect(s.similar.discover.single.isCatalog, isTrue);
        expect(s.similar.discover.single.name, 'Sylvaine');
      },
    );

    test('similarArtists sends id and name', () async {
      final fake = _Fake({
        '/api/player/similar': {
          'library': [
            {'id': 'a2', 'name': 'Les Discrets'},
            {'id': 5, 'name': 'bad'},
          ],
          'discover': [],
        },
      });
      final cat = Catalog('t', baseUrl: 'http://x', adapter: fake);
      final s = await cat.similarArtists('a1', 'Alcest');
      expect(s.library.map((a) => a.name), ['Les Discrets']);
      expect(s.discover, isEmpty);
      expect(fake.requests.single.queryParameters, {
        'id': 'a1',
        'name': 'Alcest',
      });
    });
  });

  group('similar-artist playlists', () {
    final pls = [
      _pl('Road trip'),
      _pl('Rádio de Alcest'),
      _pl('Se você gosta de Dream Theater'),
      _pl('Se você gosta de Alcest'),
      _pl('Rádio de Dream Theater'),
      _pl('Radar de Novidades'),
    ];

    test('seedOf reads the artist and ignores other playlists', () {
      expect(seedOf('Se você gosta de Alcest'), 'Alcest');
      expect(seedOf('Rádio de Os Mutantes'), 'Os Mutantes');
      expect(seedOf('Radar de Novidades'), isNull);
      expect(seedOf('Rádio de '), isNull);
    });

    test('Home pairs each "Se você gosta de" with its "Rádio de"', () {
      expect(becausePlaylists(pls).map((p) => p.name), [
        'Se você gosta de Dream Theater',
        'Rádio de Dream Theater',
        'Se você gosta de Alcest',
        'Rádio de Alcest',
      ]);
    });

    test('they are generated playlists, after the other mixes', () {
      expect(isGeneratedPlaylist('Se você gosta de Alcest'), isTrue);
      expect(isGeneratedPlaylist('Rádio de Alcest'), isTrue);
      expect(isGeneratedPlaylist('Road trip'), isFalse);
      expect(madeForYouOf(pls).map((p) => p.name).first, 'Radar de Novidades');
      expect(madeForYouOf(pls), hasLength(5));
    });

    test('voice radio finds the panel radio, then the "Se você gosta"', () {
      expect(similarMixFor(pls, 'alcest')!.name, 'Rádio de Alcest');
      expect(
        similarMixFor(pls, 'Dream theater')!.name,
        'Rádio de Dream Theater',
      );
      expect(
        similarMixFor([_pl('Se você gosta de Djavan')], 'djavan')!.name,
        'Se você gosta de Djavan',
      );
      expect(similarMixFor(pls, 'dream'), isNull); // not close enough
      expect(similarMixFor(pls, 'Opeth'), isNull);
    });
  });

  group('voice phrases for similar artists', () {
    for (final (q, term) in [
      ('artists like Alcest', 'alcest'),
      ('bands similar to Opeth', 'opeth'),
      ('artistas parecidos com Djavan', 'djavan'),
      ('bandas parecidas com Os Mutantes', 'os mutantes'),
      ('if you like Alcest', 'alcest'),
      ('fans of Dream Theater', 'dream theater'),
      ('se você gosta de Caetano Veloso', 'caetano veloso'),
      ('pra quem gosta de Pitty', 'pitty'),
    ]) {
      test(q, () {
        final i = parseIntent(q);
        expect(i.kind, VoiceIntentKind.radio);
        expect(i.term, term);
      });
    }
  });
}
