import '../api/models.dart';

/// What Google said the person asked for ("Play X on Pudim"), from the MEDIA_PLAY_FROM_SEARCH
/// extras. [any] = no focus (or "audio/*"): search everything and pick the best match.
enum VoiceFocus { any, artist, album, song, playlist, genre }

class VoiceRequest {
  final VoiceFocus focus;
  final String query;
  final String? artist;
  final String? album;
  final String? title;
  final String? playlist;
  final String? genre;
  const VoiceRequest(
    this.query, {
    this.focus = VoiceFocus.any,
    this.artist,
    this.album,
    this.title,
    this.playlist,
    this.genre,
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
      'vnd.android.cursor.item/genre' => VoiceFocus.genre,
      _ => VoiceFocus.any,
    };
    return VoiceRequest(
      query.trim(),
      focus: focus,
      artist: get('artist'),
      album: get('album'),
      title: get('title'),
      playlist: get('playlist'),
      genre: get('genre'),
    );
  }

  /// Name to search for under the focus (the specific extra, else the spoken text).
  String get term => switch (focus) {
    VoiceFocus.artist => artist ?? query,
    VoiceFocus.album => album ?? query,
    VoiceFocus.song => title ?? query,
    VoiceFocus.playlist => playlist ?? query,
    VoiceFocus.genre => genre ?? query,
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

// ---------- spoken requests that are not a name ----------

enum VoiceIntentKind {
  /// "Play music": resume, otherwise liked songs shuffled.
  resume,
  liked,
  recent,

  /// Radar de Novidades (new releases).
  newReleases,

  /// The "Feito para" playlists (daylist, Descobertas, Mistura…).
  madeForMe,

  /// Instant mix from [VoiceIntent.term] ("something like X", "X radio").
  radio,

  /// Shuffle [VoiceIntent.term].
  shuffle,

  /// A playlist called [VoiceIntent.term].
  playlist,

  /// Songs from [VoiceIntent.years].
  years,

  /// Genres for a mood ([VoiceIntent.genres]): "relaxing music".
  mood,

  /// Anything else: search [VoiceIntent.term] (a name or a genre).
  search,
}

class VoiceIntent {
  final VoiceIntentKind kind;
  final String term;
  final List<int> years;
  final List<String> genres;
  const VoiceIntent(
    this.kind, {
    this.term = '',
    this.years = const [],
    this.genres = const [],
  });
}

/// Folded phrases (see [foldName], so no accents or leading article) that mean the same request,
/// in English and Portuguese, the languages the car is most likely set to.
const _generic = {
  'music', 'some music', 'songs', 'something', 'anything', 'my music', //
  'musica', 'musicas', 'uma musica', 'alguma musica', 'algo', 'qualquer coisa',
  'pudim', 'on pudim', 'no pudim',
};
const _liked = {
  'my liked songs',
  'liked songs',
  'my likes',
  'likes',
  'my favorites',
  'favorites',
  'my favourite songs',
  'my favorite songs',
  'favorite songs',
  'my favourites',
  'favourites',
  'songs i like',
  'my loved songs',
  'musicas curtidas',
  'minhas musicas curtidas',
  'minhas curtidas',
  'curtidas',
  'favoritas',
  'minhas favoritas',
  'musicas favoritas',
  'minhas musicas favoritas',
  'minhas musicas preferidas',
  'preferidas',
};
const _recent = {
  'recently played',
  'recent songs',
  'what i played recently',
  'my recent songs',
  'tocadas recentemente',
  'musicas recentes',
  'recentes',
  'ultimas tocadas',
};
const _newReleases = {
  'new music',
  'new releases',
  'new songs',
  'new stuff',
  'release radar',
  'radar',
  'novidades',
  'lancamentos',
  'musicas novas',
  'radar de novidades',
  'novos lancamentos',
  'coisas novas',
};
const _madeForMe = {
  'my mix',
  'my mixes',
  'made for me',
  'mix for me',
  'my daily mix',
  'daily mix',
  'discover weekly',
  'my discover weekly',
  'my discoveries',
  'discoveries',
  'weekly mix',
  'my weekly mix',
  'daylist',
  'my daylist',
  'for me',
  'meu mix',
  'meus mixes',
  'feito para mim',
  'feito pra mim',
  'mix pra mim',
  'mix para mim',
  'descobertas',
  'descobertas da semana',
  'minhas descobertas',
  'mistura da semana',
  'minha mistura',
  'minha daylist',
  'pra mim',
  'para mim',
};

/// Moods → genre names to try (the ones the library has are used).
const _moods = <String, List<String>>{
  'relaxing': ['Chill', 'Ambient', 'Lo-Fi', 'Acoustic', 'Jazz', 'Bossa Nova'],
  'chill': ['Chill', 'Lo-Fi', 'Ambient', 'Acoustic', 'Jazz'],
  'calm': ['Ambient', 'Acoustic', 'Classical', 'Chill'],
  'focus': ['Ambient', 'Classical', 'Lo-Fi', 'Instrumental'],
  'study': ['Lo-Fi', 'Classical', 'Ambient', 'Instrumental'],
  'sleep': ['Ambient', 'Classical'],
  'party': ['Dance', 'Pop', 'Electronic', 'Funk', 'Hip-Hop'],
  'happy': ['Pop', 'Dance', 'Funk', 'Reggae'],
  'workout': ['Rock', 'Metal', 'Electronic', 'Hip-Hop', 'Dance'],
  'energetic': ['Rock', 'Metal', 'Punk', 'Electronic', 'Dance'],
  'sad': ['Indie', 'Folk', 'Blues', 'Singer-Songwriter'],
  'romantic': ['Soul', 'R&B', 'MPB', 'Bossa Nova'],
  'relaxante': ['Chill', 'Ambient', 'Lo-Fi', 'Acoustic', 'Jazz', 'Bossa Nova'],
  'tranquila': ['Ambient', 'Acoustic', 'Chill', 'Bossa Nova', 'MPB'],
  'calma': ['Ambient', 'Acoustic', 'Classical', 'Chill'],
  'para relaxar': ['Chill', 'Ambient', 'Lo-Fi', 'Acoustic', 'Bossa Nova'],
  'pra relaxar': ['Chill', 'Ambient', 'Lo-Fi', 'Acoustic', 'Bossa Nova'],
  'para estudar': ['Lo-Fi', 'Classical', 'Ambient', 'Instrumental'],
  'pra estudar': ['Lo-Fi', 'Classical', 'Ambient', 'Instrumental'],
  'para dormir': ['Ambient', 'Classical'],
  'animada': ['Pop', 'Dance', 'Funk', 'Axe', 'Pagode'],
  'festa': ['Dance', 'Pop', 'Electronic', 'Funk', 'Pagode'],
  'de festa': ['Dance', 'Pop', 'Electronic', 'Funk', 'Pagode'],
  'treino': ['Rock', 'Metal', 'Electronic', 'Hip-Hop', 'Funk'],
  'para treinar': ['Rock', 'Metal', 'Electronic', 'Hip-Hop', 'Funk'],
  'triste': ['Indie', 'Folk', 'Blues', 'MPB'],
  'romantica': ['Soul', 'R&B', 'MPB', 'Bossa Nova', 'Sertanejo'],
};

String _strip(String folded, List<String> words) {
  var s = folded;
  var changed = true;
  while (changed) {
    changed = false;
    for (final w in words) {
      if (s.startsWith('$w ') && s.length > w.length + 1) {
        s = s.substring(w.length + 1);
        changed = true;
      }
      if (s.endsWith(' $w') && s.length > w.length + 1) {
        s = s.substring(0, s.length - w.length - 1);
        changed = true;
      }
    }
  }
  return s;
}

/// Words around the request that say nothing about what to play.
const _filler = [
  'play',
  'start',
  'put on',
  'listen to',
  'some',
  'me',
  'please',
  'on pudim',
  'in pudim',
  'from pudim',
  'on pujin',
  'pudim',
  'pujin',
  'toca',
  'tocar',
  'toque',
  'coloca',
  'colocar',
  'coloque',
  'bota',
  'ouvir',
  'por favor',
  'no pudim',
  'do pudim',
  'no pujin',
  'uma',
  'umas',
  'um',
];

/// Years for "the 90s", "nineties", "anos 90", "1999", "from 1985".
List<int> spokenYears(String folded) {
  const words = {
    'sixties': 1960,
    'seventies': 1970,
    'eighties': 1980,
    'nineties': 1990,
  };
  for (final e in words.entries) {
    if (RegExp('\\b${e.key}\\b').hasMatch(folded)) {
      return [for (var y = e.value; y < e.value + 10; y++) y];
    }
  }
  var m =
      RegExp(r'\b(19|20)?(\d)0 ?s\b').firstMatch(folded) ??
      RegExp(r'\banos (19|20)?(\d)0\b').firstMatch(folded) ??
      RegExp(r'\bdecada de (19|20)?(\d)0\b').firstMatch(folded);
  if (m != null) {
    final d = int.parse(m.group(2)!);
    final century = m.group(1) ?? (d <= 2 ? '20' : '19');
    final start = int.parse('$century${d}0');
    return [for (var y = start; y < start + 10; y++) y];
  }
  m = RegExp(r'\b(19[5-9]\d|20[0-3]\d)\b').firstMatch(folded);
  if (m != null) return [int.parse(m.group(1)!)];
  return const [];
}

/// What a spoken request (without Google's focus extras) asks for.
VoiceIntent parseIntent(String spoken) {
  final raw = spoken.trim();
  final folded = _strip(foldName(raw), _filler);
  if (folded.isEmpty || _generic.contains(folded)) {
    return const VoiceIntent(VoiceIntentKind.resume);
  }
  if (_liked.contains(folded)) return const VoiceIntent(VoiceIntentKind.liked);
  if (_recent.contains(folded)) {
    return const VoiceIntent(VoiceIntentKind.recent);
  }
  if (_newReleases.contains(folded)) {
    return const VoiceIntent(VoiceIntentKind.newReleases);
  }
  if (_madeForMe.contains(folded)) {
    return const VoiceIntent(VoiceIntentKind.madeForMe);
  }

  // Shuffle X / X on shuffle / aleatório X.
  var m = RegExp(
    r'^(?:shuffle|shuffled|embaralhar|embaralha|aleatorio|modo aleatorio)\s+(?:de |do |da |dos |das )?(.+)$',
  ).firstMatch(folded);
  m ??= RegExp(
    r'^(.+?)\s+(?:on shuffle|shuffled|shuffle|no aleatorio|aleatorio|em modo aleatorio|embaralhado)$',
  ).firstMatch(folded);
  if (m != null) {
    final inner = parseIntent(m.group(1)!);
    // "shuffle my liked songs" stays liked (played shuffled anyway).
    if (inner.kind != VoiceIntentKind.search) return inner;
    return VoiceIntent(VoiceIntentKind.shuffle, term: m.group(1)!);
  }

  // Something like X / X radio / rádio de X / parecido com X.
  m =
      RegExp(
        r'^(?:something|music|songs|stuff|more)\s+(?:like|similar to)\s+(.+)$',
      ).firstMatch(folded) ??
      RegExp(r'^(?:similar to|like)\s+(.+)$').firstMatch(folded) ??
      RegExp(
        r'^(?:radio|mix|estacao)\s+(?:de |do |da |dos |das |of |for )?(.+)$',
      ).firstMatch(folded) ??
      RegExp(
        r'^(?:algo|musicas?|coisas?)\s+(?:parecid[ao]s?|similar(?:es)?|como)\s+(?:com |a |ao |de )?(.+)$',
      ).firstMatch(folded) ??
      RegExp(r'^parecid[ao]s?\s+com\s+(.+)$').firstMatch(folded) ??
      // Artists like X / artistas parecidos com X / if you like X / se você gosta de X / fãs de X.
      RegExp(r'^(?:artists?|bands?)\s+(?:like|similar to)\s+(.+)$')
          .firstMatch(folded) ??
      RegExp(
        r'^(?:artistas?|bandas?)\s+(?:parecid[ao]s?|similar(?:es)?|como)\s+(?:com |a |ao )?(.+)$',
      ).firstMatch(folded) ??
      RegExp(r'^(?:if you like|if i like|for fans of|fans of)\s+(.+)$')
          .firstMatch(folded) ??
      RegExp(
        r'^(?:se (?:voce|eu) gost[ao] de|pra quem gosta de|para quem gosta de|fas de)\s+(.+)$',
      ).firstMatch(folded);
  m ??= RegExp(r'^(.+?)\s+(?:radio|mix|station)$').firstMatch(folded);
  if (m != null) return VoiceIntent(VoiceIntentKind.radio, term: m.group(1)!);

  // (My) playlist X / X playlist / minha playlist X.
  m =
      RegExp(
        r'^(?:my |minha |a )?(?:playlist|lista)\s+(?:de |do |da |called |chamada )?(.+)$',
      ).firstMatch(folded) ??
      RegExp(r'^(?:my\s+)?(.+?)\s+playlist$').firstMatch(folded);
  if (m != null) {
    return VoiceIntent(VoiceIntentKind.playlist, term: m.group(1)!);
  }

  // Years and decades: "music from the 90s", "anos 80", "songs from 1999".
  final years = spokenYears(folded);
  if (years.isNotEmpty) return VoiceIntent(VoiceIntentKind.years, years: years);

  // Moods: "relaxing music", "música relaxante", "something for a party".
  final moodWords = _strip(folded, const [
    'music',
    'songs',
    'something',
    'for',
    'a',
    'musica',
    'musicas',
    'algo',
    'para',
    'pra',
    'de',
  ]);
  for (final key in [folded, moodWords]) {
    final g = _moods[key];
    if (g != null) {
      return VoiceIntent(VoiceIntentKind.mood, genres: g, term: key);
    }
  }
  for (final e in _moods.entries) {
    if (moodWords.split(' ').contains(e.key)) {
      return VoiceIntent(VoiceIntentKind.mood, genres: e.value, term: e.key);
    }
  }

  // A name, or a genre ("some rock", "rock music"): the original words, without the filler.
  final term = _strip(folded, const ['music', 'songs', 'musica', 'musicas']);
  return VoiceIntent(
    VoiceIntentKind.search,
    term: term.isEmpty ? folded : term,
  );
}

/// Names of the panel's similar-artist playlists ("Se você gosta de X", "Rádio de X").
const likePrefix = 'Se você gosta de ';
const radioPrefix = 'Rádio de ';

/// The seed artist of a similar-artist playlist, or null for any other playlist.
String? seedOf(String playlistName) {
  for (final p in const [likePrefix, radioPrefix]) {
    if (playlistName.startsWith(p) && playlistName.length > p.length) {
      return playlistName.substring(p.length);
    }
  }
  return null;
}

/// The panel's "Rádio de X" (or else "Se você gosta de X") for the artist [spoken], if there is one.
Item? similarMixFor(List<Item> playlists, String spoken) {
  for (final p in const [radioPrefix, likePrefix]) {
    final hit = bestOf([
      for (final pl in playlists)
        if (pl.name.startsWith(p))
          Item(id: pl.id, name: pl.name.substring(p.length), kind: pl.kind),
    ], spoken);
    if (hit != null && nameScore(hit.name, spoken) >= nearExact) {
      return playlists.firstWhere((x) => x.id == hit.id);
    }
  }
  return null;
}

/// The generated playlists that count as "made for you", in the Home order.
List<Item> madeForYouOf(List<Item> playlists) => [
  for (final test in <bool Function(String)>[
    (n) => n.startsWith('daylist · '),
    (n) => n.startsWith('Descobertas da semana'),
    (n) => n == 'Radar de Novidades',
    (n) => n == 'Mistura da semana',
    (n) => n.startsWith('Blend · '),
    (n) => n.startsWith(likePrefix),
    (n) => n.startsWith(radioPrefix),
    (n) => n.endsWith('_automatic'),
  ])
    ...playlists.where((p) => test(p.name)),
];
