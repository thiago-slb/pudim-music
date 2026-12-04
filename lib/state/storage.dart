import 'dart:io';
import 'dart:isolate';

import 'package:flutter/painting.dart' show PaintingBinding;
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/response_cache.dart';
import '../ui/widgets/disk_image.dart';
import 'disk_space.dart';
import 'download_quality.dart';
import 'offline.dart';

/// One downloaded collection on the Storage screen.
class CollectionUsage {
  final OfflineCollection collection;

  /// Size of its downloaded tracks (shared tracks counted in every collection that has them).
  final int bytes;

  /// Tracks of it already on the device.
  final int tracks;

  /// What removing it frees: the tracks no other downloaded collection has.
  final int freed;

  const CollectionUsage(this.collection, this.bytes, this.tracks, this.freed);
}

/// Everything the Storage screen shows.
class StorageReport {
  /// The whole offline folder (tracks, covers, index).
  final int downloadBytes;
  final int trackCount;

  /// Free space on the device; null where it cannot be read.
  final int? freeBytes;
  final int imageCacheBytes;
  final int pageCacheBytes;

  /// Biggest first.
  final List<CollectionUsage> collections;

  const StorageReport({
    this.downloadBytes = 0,
    this.trackCount = 0,
    this.freeBytes,
    this.imageCacheBytes = 0,
    this.pageCacheBytes = 0,
    this.collections = const [],
  });

  bool get lowSpace => freeBytes != null && freeBytes! < minFreeBytes;
}

/// Size of each downloaded collection from the folder's file sizes, biggest first.
List<CollectionUsage> collectionUsage(OfflineState st, Map<String, int> sizes) {
  // Every copy of a track counts (a re-download keeps the old one until the new is in).
  final perTrack = <String, int>{};
  sizes.forEach((name, size) {
    final a = DiskAudio.parse(name);
    if (a != null && st.has(a.id)) {
      perTrack[a.id] = (perTrack[a.id] ?? 0) + size;
    }
  });
  final refs = <String, int>{};
  for (final c in st.collections.values) {
    for (final id in c.trackIds.toSet()) {
      refs[id] = (refs[id] ?? 0) + 1;
    }
  }
  final out = <CollectionUsage>[];
  for (final c in st.collections.values) {
    var bytes = 0, tracks = 0, freed = 0;
    for (final id in c.trackIds.toSet()) {
      if (!st.has(id)) continue;
      final b = perTrack[id] ?? 0;
      tracks++;
      bytes += b;
      if (refs[id] == 1) freed += b;
    }
    out.add(CollectionUsage(c, bytes, tracks, freed));
  }
  out.sort((a, b) {
    final s = b.bytes.compareTo(a.bytes);
    return s != 0
        ? s
        : a.collection.name.toLowerCase().compareTo(
            b.collection.name.toLowerCase(),
          );
  });
  return out;
}

/// Total size of the files in a folder (background isolate).
int dirTotal(String? path) {
  if (path == null) return 0;
  var total = 0;
  try {
    for (final f in Directory(path).listSync(followLinks: false)) {
      if (f is File) {
        try {
          total += f.lengthSync();
        } catch (_) {}
      }
    }
  } catch (_) {}
  return total;
}

/// Deletes the files of a folder, leaving the folder itself.
Future<void> clearDir(Directory? d) async {
  if (d == null || !await d.exists()) return;
  await for (final f in d.list()) {
    try {
      await f.delete(recursive: true);
    } catch (_) {}
  }
}

/// Measured once per change of the downloads (not on every progress tick), off the UI thread.
final storageReportProvider = FutureProvider.autoDispose<StorageReport>((
  ref,
) async {
  ref.watch(
    offlineProvider.select(
      (s) => (
        s.tracks.length,
        s.collections,
        Object.hashAllUnordered(s.files.values),
      ),
    ),
  );
  final n = ref.read(offlineProvider.notifier);
  final sizes = await n.fileSizes();
  final st = ref.read(offlineProvider);
  final img = DiskImage.directory?.path;
  final pages = ResponseCache.instance?.dir.path;
  final (imgBytes, pageBytes) = await Isolate.run(
    () => (dirTotal(img), dirTotal(pages)),
  );
  final folder = n.folder;
  return StorageReport(
    downloadBytes: sizes.values.fold<int>(0, (a, b) => a + b),
    trackCount: st.tracks.length,
    freeBytes: folder == null ? null : await freeBytes(folder.path),
    imageCacheBytes: imgBytes,
    pageCacheBytes: pageBytes,
    collections: collectionUsage(st, sizes),
  );
});

/// Clears the cover cache (on disk and in memory). Downloads keep their own covers.
Future<void> clearImageCache() async {
  await clearDir(DiskImage.directory);
  PaintingBinding.instance.imageCache
    ..clear()
    ..clearLiveImages();
}

/// Clears the saved server answers used to open pages without internet. The downloads and
/// their index live elsewhere and are not touched.
Future<void> clearPageCache() => clearDir(ResponseCache.instance?.dir);
