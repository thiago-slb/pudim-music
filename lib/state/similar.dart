import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../api/catalog.dart';
import '../api/models.dart';
import 'session.dart';

/// Artists similar to an artist (id and name), for the artist and album pages. With the extras
/// server: Deezer, AudioMuse and more, combined by the panel, the ones in the library first plus
/// some to discover. Without it (or if it fails): Jellyfin's similar artists (by genre).
final similarArtistsProvider = FutureProvider.autoDispose
    .family<SimilarArtists, (String, String)>((ref, a) async {
      final (id, name) = a;
      final cat = ref.watch(catalogProvider);
      if (cat.enabled && name.isNotEmpty) {
        try {
          final s = await cat.similarArtists(id, name);
          if (s.library.isNotEmpty || s.discover.isNotEmpty) return s;
        } catch (_) {}
      }
      try {
        final j = await ref.watch(apiProvider).similar(id);
        return SimilarArtists(
          j.where((x) => x.kind == ItemKind.artist && x.id != id).toList(),
          const [],
        );
      } catch (_) {
        return SimilarArtists.empty;
      }
    });
