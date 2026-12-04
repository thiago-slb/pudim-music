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
}
