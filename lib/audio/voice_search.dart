import '../api/models.dart';

/// What Google said the person asked for ("Play X on Pudim"), from the MEDIA_PLAY_FROM_SEARCH
/// extras. [any] = no focus (or "audio/*"): search everything and pick the best match.
enum VoiceFocus { any, artist, album, song, playlist }

class VoiceRequest {
  final VoiceFocus focus;
  final String query;
  final String? artist;
  final String? album;
  final String? title;
  final String? playlist;
  const VoiceRequest(
    this.query, {
    this.focus = VoiceFocus.any,
    this.artist,
    this.album,
    this.title,
    this.playlist,
  });

  static const _focusKey = 'android.intent.extra.focus';

  factory VoiceRequest.parse(String query, Map<String, dynamic>? extras) {
    String? get(String k) {
      final v = extras?['android.intent.extra.$k'];
      final s = v is String ? v.trim() : '';
      return s.isEmpty ? null : s;
    }

    final focus = switch (extras?[_focusKey]) {
      'vnd.android.cursor.item/artist' => VoiceFocus.artist,
      'vnd.android.cursor.item/album' => VoiceFocus.album,
      'vnd.android.cursor.item/audio' => VoiceFocus.song,
      'vnd.android.cursor.item/playlist' => VoiceFocus.playlist,
      _ => VoiceFocus.any,
    };
    return VoiceRequest(
      query.trim(),
      focus: focus,
      artist: get('artist'),
      album: get('album'),
      title: get('title'),
      playlist: get('playlist'),
    );
  }

  /// Name to search for under the focus (the specific extra, else the spoken text).
  String get term => switch (focus) {
    VoiceFocus.artist => artist ?? query,
    VoiceFocus.album => album ?? query,
    VoiceFocus.song => title ?? query,
    VoiceFocus.playlist => playlist ?? query,
    VoiceFocus.any => query,
  };
}

const _accents = {
  'á': 'a', 'à': 'a', 'â': 'a', 'ã': 'a', 'ä': 'a', 'å': 'a', //
  'é': 'e', 'è': 'e', 'ê': 'e', 'ë': 'e', //
  'í': 'i', 'ì': 'i', 'î': 'i', 'ï': 'i', //
  'ó': 'o', 'ò': 'o', 'ô': 'o', 'õ': 'o', 'ö': 'o', 'ø': 'o', //
  'ú': 'u', 'ù': 'u', 'û': 'u', 'ü': 'u', //
  'ç': 'c', 'ñ': 'n', 'ý': 'y', 'ÿ': 'y', 'ß': 'ss', 'æ': 'ae', 'œ': 'oe',
  '&': ' and ',
};

/// Lower case, no accents, punctuation as spaces, no leading article: "Beyoncé" == "beyonce",
/// "The Beatles" == "beatles", "AC/DC" == "ac dc".
String foldName(String s) {
  final b = StringBuffer();
  for (final ch in s.toLowerCase().split('')) {
    b.write(_accents[ch] ?? ch);
  }
  var out = b
      .toString()
      .replaceAll(RegExp(r'[^a-z0-9]+'), ' ')
      .trim()
      .replaceAll(RegExp(r'\s+'), ' ');
  for (final article in const ['the ', 'os ', 'as ', 'o ', 'a ']) {
    if (out.startsWith(article) && out.length > article.length) {
      out = out.substring(article.length);
      break;
    }
  }
  return out;
}

/// How well [name] matches what was said: 1 = same name (accents, case and punctuation aside),
/// 0.9 = same without spaces ("acdc"), otherwise the share of spoken words found in the name.
double nameScore(String name, String spoken) {
  final n = foldName(name), q = foldName(spoken);
  if (n.isEmpty || q.isEmpty) return 0;
  if (n == q) return 1;
  if (n.replaceAll(' ', '') == q.replaceAll(' ', '')) return 0.9;
  final nw = n.split(' ').toSet();
  final qw = q.split(' ');
  final hit = qw.where(nw.contains).length;
  // Half the weight for words in the name that were not said ("Live at Budokan" vs "Budokan").
  final extra = nw.length - hit;
  return (hit / qw.length) * (1 - 0.5 * extra / (nw.length + qw.length)) * 0.85;
}

/// From this score on, a name counts as "what was asked for".
const nearExact = 0.9;

class VoicePick {
  final ItemKind kind;
  final Item item;
  const VoicePick(this.kind, this.item);
}

/// No focus: an exact (or near-exact) name wins, in the order artist > album > playlist > song;
/// otherwise the first song result, then any other result. Null = nothing found.
VoicePick? pickBest(
  String spoken, {
  List<Item> artists = const [],
  List<Item> albums = const [],
  List<Item> playlists = const [],
  List<Item> songs = const [],
}) {
  final groups = [
    (ItemKind.artist, artists),
    (ItemKind.album, albums),
    (ItemKind.playlist, playlists),
    (ItemKind.track, songs),
  ];
  for (final (kind, list) in groups) {
    final best = bestOf(list, spoken);
    if (best != null && nameScore(best.name, spoken) >= nearExact) {
      return VoicePick(kind, best);
    }
  }
  if (songs.isNotEmpty) return VoicePick(ItemKind.track, songs.first);
  VoicePick? top;
  var topScore = 0.0;
  for (final (kind, list) in groups) {
    final best = bestOf(list, spoken);
    if (best == null) continue;
    final s = nameScore(best.name, spoken);
    if (top == null || s > topScore) {
      top = VoicePick(kind, best);
      topScore = s;
    }
  }
  return top;
}

/// The item whose name matches best (the first one on a tie: the server's own order). When
/// [artist] is given, items by that artist come first.
Item? bestOf(List<Item> list, String spoken, {String? artist}) {
  Item? best;
  var bestScore = -1.0;
  for (final it in list) {
    var s = nameScore(it.name, spoken);
    if (artist != null && nameScore(it.artistLine, artist) >= nearExact) {
      s += 1;
    }
    if (s > bestScore) {
      best = it;
      bestScore = s;
    }
  }
  return best;
}

/// "Metropolis by Dream Theater" → ("Metropolis", "Dream Theater"); null without " by ".
(String, String)? splitBy(String spoken) {
  final m = RegExp(
    r'^(.+?)\s+by\s+(.+)$',
    caseSensitive: false,
  ).firstMatch(spoken.trim());
  return m == null ? null : (m.group(1)!.trim(), m.group(2)!.trim());
}
