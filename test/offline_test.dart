import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/api/models.dart';
import 'package:pudim_music/state/download_quality.dart';
import 'package:pudim_music/state/offline.dart';

void main() {
  Item track(String id) =>
      Item(id: id, name: 'Faixa $id', kind: ItemKind.track);

  test('downloaded collection round-trips unchanged from the index', () {
    final c = OfflineCollection('alb1', 'Álbum', track('h'), ['a', 'b']);
    final back = OfflineCollection.fromJson(c.toJson());
    expect(back.id, 'alb1');
    expect(back.name, 'Álbum');
    expect(back.head?.id, 'h');
    expect(back.trackIds, ['a', 'b']);
  });

  test(
    'tracksOf follows the collection order and skips what was not downloaded',
    () {
      final st = OfflineState(
        tracks: {'b': track('b'), 'c': track('c')},
        collections: {
          'p': const OfflineCollection('p', 'P', null, ['c', 'a', 'b']),
        },
      );
      expect(st.tracksOf('p').map((t) => t.id), ['c', 'b']);
      expect(st.saved('p'), isTrue);
      expect(st.has('a'), isFalse);
    },
  );

  group('a failed download', () {
    DioException http(int code) {
      final req = RequestOptions(path: '/Audio/x/stream');
      return DioException(
        requestOptions: req,
        response: Response(requestOptions: req, statusCode: code),
        type: DioExceptionType.badResponse,
      );
    }

    test('missing on the server is skipped', () {
      expect(OfflineNotifier.resultOf(http(404)), DownloadResult.gone);
    });

    test('no access waits longer and keeps the queue', () {
      expect(OfflineNotifier.resultOf(http(401)), DownloadResult.denied);
    });

    test('a server error moves on to the next track', () {
      expect(OfflineNotifier.resultOf(http(500)), DownloadResult.serverError);
      expect(
        OfflineNotifier.resultOf(const FileSystemException('disk full')),
        DownloadResult.serverError,
      );
    });

    test('timeouts and lost connections count as no network', () {
      final req = RequestOptions(path: '/Audio/x/stream');
      for (final type in [
        DioExceptionType.connectionTimeout,
        DioExceptionType.receiveTimeout,
        DioExceptionType.connectionError,
      ]) {
        expect(
          OfflineNotifier.resultOf(
            DioException(requestOptions: req, type: type),
          ),
          DownloadResult.network,
        );
      }
    });
  });

  group('background downloader hand-off', () {
    test('queue.json carries the id, name and cover of each track', () {
      final t = Item(
        id: 't1',
        name: 'Song',
        kind: ItemKind.track,
        albumId: 'al1',
        albumPrimaryTag: 'tag',
        artists: const [NameId('a1', 'Artist')],
      );
      expect(nativeQueue([t], deviceId: 'dev'), [
        {
          'id': 't1',
          'n': 'Song',
          'ar': 'Artist',
          'img': 'al1',
          'q': 0,
          'p': '/Audio/t1/stream?static=true&deviceId=dev',
          'd': 0,
        },
      ]);
    });

    test(
      'queue.json carries the quality, its path, the duration and re-downloads',
      () {
        final a = Item(
          id: 'a',
          name: 'A',
          kind: ItemKind.track,
          duration: const Duration(minutes: 3),
        );
        final b = Item(id: 'b', name: 'B', kind: ItemKind.track);
        final q = nativeQueue(
          [a, b],
          quality: {'a': 256, 'b': 0},
          redo: {'a'},
          deviceId: 'dev',
        );
        expect(q[0]['q'], 256);
        expect(q[0]['p'], downloadPath('a', 256, deviceId: 'dev'));
        expect(q[0]['p'], contains('/universal?'));
        expect(q[0]['d'], 180);
        expect(q[0]['re'], isTrue);
        expect(q[1]['q'], 0);
        expect(q[1].containsKey('re'), isFalse);
      },
    );

    test(
      'finished files are picked up, skipped ones dropped, the rest stays',
      () {
        final q = [track('a'), track('b'), track('c')];
        final r = reconcile(
          queue: q,
          exists: (id) => id == 'a',
          skipped: {'b'},
        );
        expect(r.done.map((t) => t.id), ['a']);
        expect(r.dropped.map((t) => t.id), ['b']);
      },
    );

    test('Cancel from the notification drops everything not downloaded', () {
      final r = reconcile(
        queue: [track('a'), track('b')],
        exists: (id) => id == 'a',
        cancelled: true,
      );
      expect(r.done.map((t) => t.id), ['a']);
      expect(r.dropped.map((t) => t.id), ['b']);
    });
  });
}
