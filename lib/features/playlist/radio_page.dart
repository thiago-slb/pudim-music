import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../api/models.dart';
import '../../l10n/l10n.dart';
import '../../state/session.dart';
import '../../ui/widgets/common.dart';
import 'playlist_page.dart';

/// Route of an artist's radio page ("Recommended radios" on Home opens it instead of playing).
String radioRoute(Item artist) =>
    '/radio/${Uri.encodeComponent(artist.id)}?name=${Uri.encodeQueryComponent(artist.name)}';

/// The songs of an artist's radio (Jellyfin instant mix). Kept for the session, so the list shown
/// is the list that plays.
final radioTracksProvider = FutureProvider.family<List<Item>, String>(
  (ref, artistId) => ref.watch(apiProvider).instantMix(artistId),
);

/// Background color of a radio, the same one its card on Home uses.
Color radioColor(String name) {
  const colors = [
    Color(0xFFF37B67),
    Color(0xFFF59BB6),
    Color(0xFF9CF0C3),
    Color(0xFFE8F57A),
    Color(0xFFA8A4F8),
    Color(0xFF7FC8F8),
  ];
  return colors[name.hashCode.abs() % colors.length];
}

/// An artist's radio as a page: the songs, the green play button, shuffle and the usual menus.
/// Its title is the playback context name, so the card on Home shows it as playing.
class RadioPage extends ConsumerWidget {
  final String artistId;
  final String name;
  const RadioPage(this.artistId, this.name, {super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final data = ref.watch(radioTracksProvider(artistId));
    final userName = ref.watch(sessionProvider).value?.userName ?? '';
    final artist = Item(id: artistId, name: name, kind: ItemKind.artist);
    return data.when(
      loading: () => const LoadingBox(),
      error: (e, _) => ErrorBox(
        e,
        onRetry: () => ref.invalidate(radioTracksProvider(artistId)),
      ),
      data: (tracks) => TracksPage(
        title: context.l10n.audioRadioContext(name),
        type: context.l10n.homeRadioBadge,
        cover: Container(
          width: 232,
          height: 232,
          color: radioColor(name),
          alignment: Alignment.center,
          child: Cover(artist, size: 150, round: true),
        ),
        color: radioColor(name).withValues(alpha: 0.55),
        description: Text(context.l10n.homeRadioWith(name)),
        owner: userName,
        tracks: tracks,
        route: radioRoute(artist),
      ),
    );
  }
}
