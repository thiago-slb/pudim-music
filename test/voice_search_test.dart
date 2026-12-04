import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/api/models.dart';
import 'package:pudim_music/audio/voice_search.dart';

Item _it(String name, ItemKind kind, {String? artist}) => Item(
  id: '${kind.name}:$name',
  name: name,
  kind: kind,
  artists: artist == null ? const [] : [NameId(artist, artist)],
);

void main() {
  group('foldName', () {
    test('ignores accents, case, punctuation and a leading article', () {
      expect(foldName('Beyoncé'), 'beyonce');
      expect(foldName('The Beatles'), 'beatles');
      expect(foldName('AC/DC'), 'ac dc');
      expect(foldName('  Caetano   VELOSO '), 'caetano veloso');
      expect(foldName('Os Mutantes'), 'mutantes');
    });
  });

  group('nameScore', () {
    test('same name scores 1, spacing-only differences 0.9', () {
      expect(nameScore('Dream Theater', 'dream theater'), 1);
      expect(nameScore('Beyoncé', 'beyonce'), 1);
      expect(nameScore('AC/DC', 'acdc'), 0.9);
    });

    test('partial matches stay below near-exact', () {
      expect(
        nameScore('Dream Theater Live', 'dream theater'),
        lessThan(nearExact),
      );
      expect(nameScore('Metropolis', 'dream theater'), 0);
    });
  });

  group('VoiceRequest.parse', () {
    test('reads the focus and the extras', () {
      final r = VoiceRequest.parse('play metropolis', {
        'android.intent.extra.focus': 'vnd.android.cursor.item/album',
        'android.intent.extra.album': 'Metropolis Pt. 2',
        'android.intent.extra.artist': 'Dream Theater',
      });
      expect(r.focus, VoiceFocus.album);
      expect(r.term, 'Metropolis Pt. 2');
      expect(r.artist, 'Dream Theater');
    });

    test('audio/* or no extras means search everything', () {
      expect(
        VoiceRequest.parse('x', {
          'android.intent.extra.focus': 'audio/*',
        }).focus,
        VoiceFocus.any,
      );
      expect(VoiceRequest.parse(' x ', null).term, 'x');
    });

    test('song focus uses the title, playlist focus the playlist', () {
      expect(
        VoiceRequest.parse('q', {
          'android.intent.extra.focus': 'vnd.android.cursor.item/audio',
          'android.intent.extra.title': 'Pull Me Under',
        }).term,
        'Pull Me Under',
      );
      expect(
        VoiceRequest.parse('q', {
          'android.intent.extra.focus': 'vnd.android.cursor.item/playlist',
          'android.intent.extra.playlist': 'Road trip',
        }).term,
        'Road trip',
      );
    });
  });

  group('pickBest', () {
    test('"Dream Theater" picks the artist over songs and albums', () {
      final p = pickBest(
        'Dream Theater',
        artists: [_it('Dream Theater', ItemKind.artist)],
        albums: [_it('Dream Theater', ItemKind.album, artist: 'Dream Theater')],
        songs: [_it('Pull Me Under', ItemKind.track, artist: 'Dream Theater')],
      );
      expect(p!.kind, ItemKind.artist);
      expect(p.item.name, 'Dream Theater');
    });

    test('an exact album beats a song with a similar name', () {
      final p = pickBest(
        'images and words',
        albums: [_it('Images and Words', ItemKind.album)],
        songs: [_it('Images and Words (Demo)', ItemKind.track)],
      );
      expect(p!.kind, ItemKind.album);
    });

    test('playlist beats song when both match exactly', () {
      final p = pickBest(
        'road trip',
        playlists: [_it('Road Trip', ItemKind.playlist)],
        songs: [_it('Road Trip', ItemKind.track)],
      );
      expect(p!.kind, ItemKind.playlist);
    });

    test('an exact song is picked even when it is not the first result', () {
      final p = pickBest(
        'pull me under',
        artists: [_it('Pull', ItemKind.artist)],
        songs: [
          _it('Under a Glass Moon', ItemKind.track),
          _it('Pull Me Under', ItemKind.track),
        ],
      );
      expect(p!.kind, ItemKind.track);
      expect(p.item.name, 'Pull Me Under');
    });

    test('no exact match: the first song result', () {
      final p = pickBest(
        'something vague',
        artists: [_it('Some Band', ItemKind.artist)],
        songs: [_it('Vague Song', ItemKind.track)],
      );
      expect(p!.kind, ItemKind.track);
      expect(p.item.name, 'Vague Song');
    });

    test('nothing found gives null', () {
      expect(pickBest('x'), isNull);
    });
  });

  group('bestOf and splitBy', () {
    test('prefers the item by the named artist', () {
      final best = bestOf(
        [
          _it('Home', ItemKind.track, artist: 'Someone'),
          _it('Home', ItemKind.track, artist: 'Dream Theater'),
        ],
        'home',
        artist: 'dream theater',
      );
      expect(best!.artistLine, 'Dream Theater');
    });

    test('splits "song by artist"', () {
      expect(splitBy('Metropolis by Dream Theater'), (
        'Metropolis',
        'Dream Theater',
      ));
      expect(splitBy('Dream Theater'), isNull);
    });
  });

  group('parseIntent', () {
    VoiceIntentKind k(String q) => parseIntent(q).kind;

    test('generic requests resume', () {
      for (final q in [
        '',
        'music',
        'some music',
        'play music on Pudim',
        'música',
        'toca uma música',
      ]) {
        expect(k(q), VoiceIntentKind.resume, reason: q);
      }
    });

    test('liked songs, in English and Portuguese', () {
      for (final q in [
        'my liked songs',
        'my favorites',
        'Músicas curtidas',
        'minhas favoritas',
      ]) {
        expect(k(q), VoiceIntentKind.liked, reason: q);
      }
    });

    test('new releases and made-for-me', () {
      expect(k('new music'), VoiceIntentKind.newReleases);
      expect(k('lançamentos'), VoiceIntentKind.newReleases);
      expect(k('Radar de Novidades'), VoiceIntentKind.newReleases);
      expect(k('my mix'), VoiceIntentKind.madeForMe);
      expect(k('feito para mim'), VoiceIntentKind.madeForMe);
      expect(k('descobertas da semana'), VoiceIntentKind.madeForMe);
    });

    test('radio / something like X', () {
      for (final (q, term) in [
        ('something like Dream Theater', 'dream theater'),
        ('Dream Theater radio', 'dream theater'),
        ('rádio de Caetano Veloso', 'caetano veloso'),
        ('algo parecido com Djavan', 'djavan'),
        ('songs similar to Metropolis', 'metropolis'),
      ]) {
        final i = parseIntent(q);
        expect(i.kind, VoiceIntentKind.radio, reason: q);
        expect(i.term, term, reason: q);
      }
    });

    test('shuffle X', () {
      final i = parseIntent('shuffle Dream Theater');
      expect(i.kind, VoiceIntentKind.shuffle);
      expect(i.term, 'dream theater');
      expect(parseIntent('Pink Floyd on shuffle').term, 'pink floyd');
      expect(k('aleatório Djavan'), VoiceIntentKind.shuffle);
      expect(k('shuffle my liked songs'), VoiceIntentKind.liked);
    });

    test('playlist X', () {
      final i = parseIntent('my playlist Road Trip');
      expect(i.kind, VoiceIntentKind.playlist);
      expect(i.term, 'road trip');
      expect(parseIntent('minha playlist de viagem').term, 'viagem');
      expect(parseIntent('road trip playlist').term, 'road trip');
    });

    test('years and decades', () {
      expect(parseIntent('music from the 90s').years.first, 1990);
      expect(parseIntent('music from the 90s').years.length, 10);
      expect(parseIntent('eighties').years.first, 1980);
      expect(parseIntent('músicas dos anos 2000').years.first, 2000);
      expect(parseIntent('anos 70').years.last, 1979);
      expect(parseIntent('songs from 1999').years, [1999]);
    });

    test('moods map to genres', () {
      final i = parseIntent('relaxing music');
      expect(i.kind, VoiceIntentKind.mood);
      expect(i.genres, contains('Chill'));
      expect(k('música relaxante'), VoiceIntentKind.mood);
      expect(k('something for a party'), VoiceIntentKind.mood);
    });

    test('names and genres stay a search, without the filler words', () {
      final i = parseIntent('play Dream Theater on Pudim');
      expect(i.kind, VoiceIntentKind.search);
      expect(i.term, 'dream theater');
      expect(parseIntent('some rock music').term, 'rock');
      expect(parseIntent('Beyoncé').term, 'beyonce');
    });
  });

  test('VoiceRequest reads the genre focus', () {
    final r = VoiceRequest.parse('jazz', {
      'android.intent.extra.focus': 'vnd.android.cursor.item/genre',
      'android.intent.extra.genre': 'Jazz',
    });
    expect(r.focus, VoiceFocus.genre);
    expect(r.term, 'Jazz');
  });

  test('madeForYouOf keeps the Home order and skips other playlists', () {
    final pls = [
      for (final n in [
        'Road trip',
        'Radar de Novidades',
        'daylist · cowpunk',
        'Descobertas da semana',
      ])
        _it(n, ItemKind.playlist),
    ];
    expect(madeForYouOf(pls).map((p) => p.name), [
      'daylist · cowpunk',
      'Descobertas da semana',
      'Radar de Novidades',
    ]);
  });
}
