import 'dart:convert';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/api/models.dart';
import 'package:pudim_music/features/settings/storage_page.dart';
import 'package:pudim_music/state/offline.dart';
import 'package:pudim_music/state/session.dart';
import 'package:pudim_music/state/storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

Item _t(String id) => Item(id: id, name: 'Song $id', kind: ItemKind.track);

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  group('size per collection', () {
    final st = OfflineState(
      tracks: {
        for (final id in ['a', 'b', 'c', 'd']) id: _t(id),
      },
      collections: {
        'album': const OfflineCollection('album', 'Album', null, ['a', 'b']),
        'liked': const OfflineCollection('liked', '', null, ['b', 'c', 'x']),
        'small': const OfflineCollection('small', 'Small', null, ['d']),
      },
      files: {'a': 'a.mp3', 'b': 'b.q128.aac', 'c': 'c.flac', 'd': 'd.audio'},
    );
    final sizes = {
      'a.mp3': 100,
      'b.q128.aac': 50,
      'c.flac': 400,
      'd.audio': 10,
      'img.jpg': 999, // covers count in the total, not per collection
      'index.json': 5,
    };

    test('biggest first, shared tracks counted in each', () {
      final u = collectionUsage(st, sizes);
      expect(u.map((e) => e.collection.id), ['liked', 'album', 'small']);
      final liked = u.first;
      expect(liked.bytes, 450);
      expect(liked.tracks, 2, reason: 'x is not on the device');
      final album = u[1];
      expect(album.bytes, 150);
    });

    test('removing frees only what no other collection has', () {
      final u = {
        for (final e in collectionUsage(st, sizes)) e.collection.id: e,
      };
      expect(u['album']!.freed, 100); // b stays for Liked Songs
      expect(u['liked']!.freed, 400);
      expect(u['small']!.freed, 10);
    });

    test('a track being re-downloaded counts both copies', () {
      final u = collectionUsage(st, {...sizes, 'a.q256.aac': 30});
      expect(u.firstWhere((e) => e.collection.id == 'album').bytes, 180);
    });
  });

  group('shared tracks', () {
    test('a track in an album and Liked Songs stays while one has it', () {
      final cols = [
        const OfflineCollection('liked', '', null, ['b', 'c']),
      ];
      final keep = usedTracks(cols);
      final del = filesToDelete([
        'a.mp3',
        'b.mp3',
        'c.q128.aac',
        'a.part',
        'c.part',
        'img.jpg',
        'index.json',
        'queue.json',
      ], keep);
      expect(del, unorderedEquals(['a.mp3', 'a.part']));
    });
  });

  group('byte labels', () {
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    test('in the reader\'s language', () {
      expect(formatBytes(512, units, 'en'), '512 B');
      expect(formatBytes(1536 * 1024 * 1024, units, 'en'), '1.5 GB');
      expect(formatBytes(1536 * 1024 * 1024, units, 'pt'), '1,5 GB');
      expect(formatBytes(300 * 1024 * 1024, units, 'en'), '300 MB');
      expect(
        formatBytes(2 * 1024 * 1024, ['o', 'Ko', 'Mo', 'Go', 'To'], 'fr'),
        '2 Mo',
      );
    });
  });

  group('removing downloads on disk', () {
    late Directory tmp;
    late Directory off;
    late ProviderContainer box;

    void file(String name, [int size = 10]) =>
        File('${off.path}/$name').writeAsBytesSync(List.filled(size, 1));
    bool exists(String name) => File('${off.path}/$name').existsSync();

    Future<OfflineNotifier> open() async {
      SharedPreferences.setMockInitialValues({});
      final prefs = await SharedPreferences.getInstance();
      box = ProviderContainer(
        overrides: [prefsProvider.overrideWithValue(prefs)],
      );
      box.read(offlineProvider);
      final n = box.read(offlineProvider.notifier);
      await n.ready;
      return n;
    }

    setUp(() {
      tmp = Directory.systemTemp.createTempSync('pudim_storage');
      off = Directory('${tmp.path}/offline')..createSync();
      OfflineNotifier.testDir = tmp;
      for (final n in ['a.mp3', 'b.q128.aac', 'c.audio']) {
        file(n);
      }
      file('orphan.mp3'); // finished after its collection was removed
      file('b.part'); // a download cut short
      file('img.jpg');
      File('${off.path}/index.json').writeAsStringSync(
        jsonEncode({
          'tracks': {
            for (final id in ['a', 'b', 'c']) id: _t(id).toStore(),
          },
          'collections': {
            'album': const OfflineCollection('album', 'Album', null, [
              'a',
              'b',
            ]).toJson(),
            'liked': const OfflineCollection('liked', '', null, [
              'b',
              'c',
            ]).toJson(),
          },
          'covers': ['img'],
          'files': {'b': 'b.q128.aac'},
        }),
      );
    });

    tearDown(() {
      box.dispose();
      OfflineNotifier.testDir = null;
      try {
        tmp.deleteSync(recursive: true);
      } catch (_) {}
    });

    test('opening cleans orphans and reads the real file names', () async {
      final n = await open();
      final st = box.read(offlineProvider);
      expect(st.tracks.keys, unorderedEquals(['a', 'b', 'c']));
      expect(st.fileOf('a'), 'a.mp3');
      expect(st.qualityOf('b'), 128);
      expect(n.audioPath('c'), endsWith('c.audio'));
      expect(exists('orphan.mp3'), isFalse);
      expect(exists('b.part'), isFalse);
      expect(exists('img.jpg'), isTrue);
    });

    test('removing the album keeps the track Liked Songs also has', () async {
      final n = await open();
      await n.removeCollection('album');
      expect(exists('a.mp3'), isFalse);
      expect(exists('b.q128.aac'), isTrue);
      expect(box.read(offlineProvider).has('b'), isTrue);
      await n.removeCollection('liked');
      expect(exists('b.q128.aac'), isFalse);
      expect(exists('c.audio'), isFalse);
      expect(box.read(offlineProvider).tracks, isEmpty);
      // The index on disk agrees.
      final j = jsonDecode(File('${off.path}/index.json').readAsStringSync());
      expect((j['collections'] as Map), isEmpty);
    });

    test('undo brings the collection back with its files', () async {
      final n = await open();
      await n.removeCollection('album', undoFor: const Duration(seconds: 30));
      expect(box.read(offlineProvider).saved('album'), isFalse);
      expect(exists('a.mp3'), isTrue, reason: 'kept while Undo is possible');
      await n.undoRemove('album');
      final st = box.read(offlineProvider);
      expect(st.saved('album'), isTrue);
      expect(st.has('a'), isTrue);
    });

    test('remove all leaves an empty folder', () async {
      final n = await open();
      await n.clearAll();
      expect(box.read(offlineProvider).tracks, isEmpty);
      final left = off.listSync().map((f) => f.uri.pathSegments.last).toSet();
      expect(left, {'index.json'});
    });

    test('sizes are read off the UI thread', () async {
      final n = await open();
      final sizes = await n.fileSizes();
      expect(sizes['a.mp3'], 10);
      expect(await n.usedBytes(), sizes.values.reduce((a, b) => a + b));
    });

    test('download quality changes the re-download list', () async {
      final n = await open();
      // a and c are originals, b is 128 kbps.
      expect(n.otherQuality().map((t) => t.id), ['b']);
      await n.setDownloadQuality(128);
      expect(n.otherQuality().map((t) => t.id), unorderedEquals(['a', 'c']));
    });
  });
}
