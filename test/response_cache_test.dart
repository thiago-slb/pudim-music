import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/api/jellyfin.dart';
import 'package:pudim_music/api/response_cache.dart';

/// Answers with a playlist while `up`; afterwards pretends the network went down.
class FlakyAdapter implements HttpClientAdapter {
  bool up = true;
  int calls = 0;
  @override
  Future<ResponseBody> fetch(
    RequestOptions o,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    calls++;
    if (!up) {
      throw DioException.connectionError(
        requestOptions: o,
        reason: 'no network',
      );
    }
    return ResponseBody.fromString(
      jsonEncode({
        'Items': [
          {'Id': 'p1', 'Name': 'Rock', 'Type': 'Playlist'},
        ],
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Answers every request with one playlist called [name] (after [delay]); [up] false = no network.
class NamedAdapter implements HttpClientAdapter {
  NamedAdapter(this.name, {this.delay = Duration.zero, this.up = true});
  String name;
  final Duration delay;
  final bool up;
  int calls = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions o,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    if (!up) {
      throw DioException.connectionError(
        requestOptions: o,
        reason: 'no network',
      );
    }
    if (o.method != 'GET') return ResponseBody.fromString('', 204);
    calls++;
    await Future<void>.delayed(delay);
    return ResponseBody.fromString(
      jsonEncode({
        'Items': [
          {'Id': 'p1', 'Name': name, 'Type': 'Playlist'},
        ],
      }),
      200,
      headers: {
        Headers.contentTypeHeader: [Headers.jsonContentType],
      },
    );
  }

  @override
  void close({bool force = false}) {}
}

/// Lets background writes (unawaited) finish.
Future<void> settle() =>
    Future<void>.delayed(const Duration(milliseconds: 100));

/// Deletes a temp folder once background writes let go of it (Windows locks open files).
Future<void> removeLater(Directory d) async {
  for (var i = 0; i < 20; i++) {
    await settle();
    try {
      await d.delete(recursive: true);
      return;
    } on FileSystemException {
      // still in use
    }
  }
}

void main() {
  test(
    'without internet the library comes from the copy on the device',
    () async {
      final tmp = await Directory.systemTemp.createTemp('pudim_cache');
      addTearDown(() => tmp.delete(recursive: true));
      final cache = await ResponseCache.open(tmp.path);
      final net = FlakyAdapter();
      final api = Jellyfin(
        baseUrl: 'http://jf',
        deviceId: 'd',
        deviceName: 'teste',
        token: 't',
        userId: 'u',
        adapter: net,
        cache: cache,
      );

      expect((await api.playlists()).single.name, 'Rock');
      await Future<void>.delayed(
        const Duration(milliseconds: 100),
      ); // written in the background

      net.up = false;
      expect((await api.playlists()).single.name, 'Rock');
      expect(cache.offline.value, isTrue);

      // During the 30 s without network it does not even try the server.
      final before = net.calls;
      expect((await api.playlists()).single.name, 'Rock');
      expect(net.calls, before);
      cache.markOnline();
    },
  );

  group('stale-while-revalidate', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('pudim_swr');
    });
    tearDown(() => removeLater(tmp));

    Jellyfin client(ResponseCache cache, HttpClientAdapter net) => Jellyfin(
      baseUrl: 'http://jf',
      deviceId: 'd',
      deviceName: 'teste',
      token: 't',
      userId: 'u',
      adapter: net,
      cache: cache,
    );

    /// First run: stores "Old" on the device and lets the write finish.
    Future<void> firstRun() async {
      final cache = await ResponseCache.open(tmp.path);
      final api = client(cache, NamedAdapter('Old'));
      expect((await api.playlists(swr: true)).single.name, 'Old');
      await settle();
    }

    test('at launch the device copy answers first, then fresh data '
        'arrives and listeners are told', () async {
      await firstRun();
      // Next launch: the server now says "New" and takes a while.
      final cache = await ResponseCache.open(tmp.path);
      final net = NamedAdapter('New', delay: const Duration(milliseconds: 150));
      final api = client(cache, net);
      final told = Completer<void>();
      cache.revalidated.addListener(() {
        if (!told.isCompleted) told.complete();
      });

      final sw = Stopwatch()..start();
      expect((await api.playlists(swr: true)).single.name, 'Old');
      expect(
        sw.elapsedMilliseconds,
        lessThan(140),
      ); // did not wait for the server
      await told.future.timeout(const Duration(seconds: 3));
      expect(net.calls, 1); // the background refresh

      // The screens re-read: fresh data, no second trip to the server.
      expect((await api.playlists(swr: true)).single.name, 'New');
      expect(net.calls, 1);
      // And the device copy was updated for the next launch / offline.
      await settle();
      final again = await ResponseCache.open(tmp.path);
      final offline = client(again, NamedAdapter('X', up: false));
      expect((await offline.playlists()).single.name, 'New');
      again.markOnline();
    });

    test('unchanged data does not make the screens reload', () async {
      await firstRun();
      final cache = await ResponseCache.open(tmp.path);
      final net = NamedAdapter('Old');
      final api = client(cache, net);
      var told = 0;
      cache.revalidated.addListener(() => told++);
      expect((await api.playlists(swr: true)).single.name, 'Old');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      expect(net.calls, 1);
      expect(told, 0);
    });

    test('only the first request of a run is served stale', () async {
      await firstRun();
      final cache = await ResponseCache.open(tmp.path);
      final net = NamedAdapter('New');
      final api = client(cache, net);
      expect((await api.playlists(swr: true)).single.name, 'Old');
      await Future<void>.delayed(const Duration(milliseconds: 500));
      // Past the "fresh" hold: network first again.
      cache.debugExpireHeld();
      net.name = 'Newer';
      expect((await api.playlists(swr: true)).single.name, 'Newer');
    });

    test('requests without the flag stay network first', () async {
      await firstRun();
      final cache = await ResponseCache.open(tmp.path);
      final net = NamedAdapter('New');
      final api = client(cache, net);
      expect((await api.playlists()).single.name, 'New');
      expect(net.calls, 1);
    });

    test('a change on the server drops the held fresh copies', () async {
      await firstRun();
      final cache = await ResponseCache.open(tmp.path);
      final net = NamedAdapter('New');
      final api = client(cache, net);
      final told = Completer<void>();
      cache.revalidated.addListener(() {
        if (!told.isCompleted) told.complete();
      });
      await api.playlists(swr: true);
      await told.future.timeout(const Duration(seconds: 3));
      await api.setFavorite('x', true); // a POST
      net.name = 'AfterLike';
      expect((await api.playlists(swr: true)).single.name, 'AfterLike');
    });

    test('no device copy: goes to the server', () async {
      final cache = await ResponseCache.open(tmp.path);
      final net = NamedAdapter('New');
      expect(
        (await client(cache, net).playlists(swr: true)).single.name,
        'New',
      );
      expect(net.calls, 1);
    });

    test(
      'offline at launch: the copy answers and no refresh is tried',
      () async {
        await firstRun();
        final cache = await ResponseCache.open(tmp.path);
        cache.markOffline();
        final net = NamedAdapter('New');
        expect(
          (await client(cache, net).playlists(swr: true)).single.name,
          'Old',
        );
        await Future<void>.delayed(const Duration(milliseconds: 100));
        expect(net.calls, 0);
        cache.markOnline();
      },
    );
  });

  group('size cap', () {
    late Directory tmp;
    setUp(() async {
      tmp = await Directory.systemTemp.createTemp('pudim_cap');
    });
    tearDown(() => removeLater(tmp));

    String key(int i) => i.toRadixString(16).padLeft(16, '0');
    final blob = 'x' * 1000; // ~1 KB per entry once JSON-encoded

    Future<void> age(ResponseCache c, String k, int minutesAgo) => File(
      '${c.dir.path}${Platform.pathSeparator}$k.json',
    ).setLastModified(DateTime.now().subtract(Duration(minutes: minutesAgo)));

    bool exists(ResponseCache c, String k) =>
        File('${c.dir.path}${Platform.pathSeparator}$k.json').existsSync();

    test('trims the least recently used copies to 80% of the cap', () async {
      final c = ResponseCache(Directory(tmp.path), maxBytes: 5000);
      for (var i = 0; i < 8; i++) {
        await c.put(key(i), blob);
        await age(c, key(i), 100 - i); // 0 is the oldest
      }
      // Not a cache entry: never deleted.
      File('${tmp.path}${Platform.pathSeparator}prefetch.json')
          .writeAsStringSync('{}');
      await c.trim();
      expect(c.knownBytes, lessThanOrEqualTo(4000));
      for (var i = 0; i < 5; i++) {
        expect(exists(c, key(i)), isFalse, reason: 'entry $i is old');
      }
      for (var i = 5; i < 8; i++) {
        expect(exists(c, key(i)), isTrue, reason: 'entry $i is recent');
      }
      expect(
        File('${tmp.path}${Platform.pathSeparator}prefetch.json').existsSync(),
        isTrue,
      );
    });

    test('reading a copy counts as a use', () async {
      final c = ResponseCache(Directory(tmp.path), maxBytes: 5000);
      for (var i = 0; i < 8; i++) {
        await c.put(key(i), blob);
        await age(c, key(i), 100 - i);
      }
      expect(await c.get(key(0)), blob); // the oldest, used now
      await settle();
      await c.trim();
      expect(exists(c, key(0)), isTrue);
      expect(exists(c, key(1)), isFalse);
    });

    test('under the cap nothing is deleted', () async {
      final c = ResponseCache(Directory(tmp.path), maxBytes: 50000);
      for (var i = 0; i < 8; i++) {
        await c.put(key(i), blob);
      }
      await c.trim();
      for (var i = 0; i < 8; i++) {
        expect(exists(c, key(i)), isTrue);
      }
    });

    test(
      'writes past the cap trim on their own (after the first scan)',
      () async {
        final c = await ResponseCache.open(tmp.path, maxBytes: 5000);
        await c.trim(); // the scan started by open
        for (var i = 0; i < 12; i++) {
          await c.put(key(i), blob);
          await age(c, key(i), 100 - i);
        }
        await settle();
        await c.trim(); // waits for the one already running, if any
        expect(c.knownBytes, lessThanOrEqualTo(5000));
        expect(exists(c, key(11)), isTrue);
        expect(exists(c, key(0)), isFalse);
      },
    );

    test('the default cap is 50 MB', () {
      expect(ResponseCache.defaultMaxBytes, 50 * 1024 * 1024);
    });
  });

  test('key does not depend on parameter order', () {
    expect(
      ResponseCache.keyOf('/Items', {'a': 1, 'b': 2}),
      ResponseCache.keyOf('/Items', {'b': 2, 'a': 1}),
    );
    expect(
      ResponseCache.keyOf('/Items', {'a': 1}),
      isNot(ResponseCache.keyOf('/Items', {'a': 2})),
    );
  });
}
