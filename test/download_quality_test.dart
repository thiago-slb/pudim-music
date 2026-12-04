import 'package:flutter_test/flutter_test.dart';
import 'package:pudim_music/state/download_quality.dart';
import 'package:pudim_music/state/offline.dart';

void main() {
  group('download URL', () {
    test('original quality fetches the file as it is', () {
      expect(
        downloadPath('t1', 0, deviceId: 'my dev'),
        '/Audio/t1/stream?static=true&deviceId=my+dev',
      );
    });

    test('a bitrate converts to AAC through the universal endpoint', () {
      final p = downloadPath('t1', 256, deviceId: 'd', userId: 'u1');
      final u = Uri.parse('http://x$p');
      expect(u.path, '/Audio/t1/universal');
      final q = u.queryParameters;
      expect(q['audioCodec'], 'aac');
      expect(q['transcodingContainer'], 'aac');
      expect(q['transcodingProtocol'], 'http');
      expect(q['maxStreamingBitrate'], '256000');
      expect(q['userId'], 'u1');
      expect(q['deviceId'], 'd');
      // Lossy files already small enough are not re-encoded bigger.
      expect(q['container'], contains('mp3'));
      expect(q['container'], isNot(contains('flac')));
      expect(p, isNot(contains('api_key')));
    });

    test('no user id when the native downloader builds it', () {
      expect(downloadPath('t1', 128, deviceId: 'd'), isNot(contains('userId')));
    });

    test('size per hour for the setting subtitle', () {
      expect(bytesPerHour(0), isNull);
      expect(bytesPerHour(128), 57600000);
      expect(bytesPerHour(320), 144000000);
    });
  });

  group('file names', () {
    test('extension follows the Content-Type', () {
      expect(extForMime('audio/mpeg'), 'mp3');
      expect(extForMime('audio/aac'), 'aac');
      expect(extForMime('audio/mp4; charset=binary'), 'm4a');
      expect(extForMime('AUDIO/FLAC'), 'flac');
      expect(extForMime('audio/ogg'), 'ogg');
      expect(extForMime('application/octet-stream'), 'audio');
      expect(extForMime(null), 'audio');
    });

    test('quality is part of the name and parses back', () {
      expect(audioFileName('abc', 0, 'flac'), 'abc.flac');
      expect(audioFileName('abc', 192, 'aac'), 'abc.q192.aac');
      final a = DiskAudio.parse('abc.q192.aac')!;
      expect((a.id, a.kbps), ('abc', 192));
      final o = DiskAudio.parse('abc.mp3')!;
      expect((o.id, o.kbps), ('abc', 0));
      // Downloads from before the setting.
      final old = DiskAudio.parse('abc.audio')!;
      expect((old.id, old.kbps), ('abc', 0));
    });

    test('covers, the index and partial files are not tracks', () {
      for (final n in [
        'img1.jpg',
        'index.json',
        'queue.json',
        'abc.part',
        'abc.audio.part',
        'index.json.tmp',
        'dl_cancelled',
        'abc.x.mp3',
      ]) {
        expect(DiskAudio.parse(n), isNull, reason: n);
      }
    });

    test('files are grouped per track', () {
      final g = groupAudio(['a.mp3', 'a.q128.aac', 'b.audio', 'c.jpg']);
      expect(g.keys, unorderedEquals(['a', 'b']));
      expect(g['a']!.map((f) => f.kbps), unorderedEquals([0, 128]));
    });
  });

  group('when a queued download is finished', () {
    final files = groupAudio(['a.mp3', 'b.q128.aac']);

    test('a new download takes any copy', () {
      expect(satisfying(files['a'], 256)?.name, 'a.mp3');
      expect(doneFile(files['a'], 256)?.name, 'a.mp3');
      expect(doneFile(files['x'], 0), isNull);
    });

    test('a re-download waits for the requested quality', () {
      expect(doneFile(files['a'], 128, redo: true, current: 'a.mp3'), isNull);
      expect(
        doneFile(files['b'], 128, redo: true, current: 'a.mp3')?.name,
        'b.q128.aac',
      );
      // The copy it replaces never counts, even with the same tag.
      expect(
        doneFile(files['b'], 128, redo: true, current: 'b.q128.aac'),
        isNull,
      );
    });
  });

  group('progress and truncation', () {
    const d = Duration(minutes: 4);

    test('converted files are measured against duration × bitrate', () {
      expect(expectedBytes(5000, 256, d), 5000);
      expect(expectedBytes(-1, 256, d), 240 * 256 * 125);
      expect(expectedBytes(-1, 0, d), 0);
    });

    test(
      'a file shorter than announced, or far under the estimate, is incomplete',
      () {
        expect(looksTruncated(900, '1000', 0, d), isTrue);
        expect(looksTruncated(1000, '1000', 0, d), isFalse);
        final est = expectedBytes(-1, 128, d);
        expect(looksTruncated(est ~/ 4, null, 128, d), isTrue);
        expect(looksTruncated(est ~/ 2, null, 128, d), isFalse);
        // Unknown length and no estimate: trust it.
        expect(looksTruncated(10, null, 0, Duration.zero), isFalse);
      },
    );
  });
}
