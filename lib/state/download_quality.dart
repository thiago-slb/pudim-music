/// Download quality and the on-disk names of downloaded tracks.
///
/// Shared by both downloaders: the Dart one (desktop/iOS, `offline.dart`) and the Android
/// WorkManager one (`Downloads.kt`), which gets the path built here through queue.json and names
/// the file with the same rule.
library;

/// Preference key: 0 = original file (default), otherwise AAC at that many kbps.
const dlQualityPref = 'dlQuality';

/// Options offered in Storage > Download quality (same bitrates as the streaming quality).
const downloadQualities = [0, 320, 256, 192, 128];

/// Containers kept as they are when converting: a lossy file already at or below the chosen
/// bitrate is downloaded untouched instead of being re-encoded bigger and worse. Anything else
/// (FLAC, WAV, Ogg, a file above the bitrate) is converted to AAC.
const _directContainers = 'mp3,aac,m4a|aac,m4b|aac,mp4|aac';

/// Path and query (no server address, no token) of the file to download for [trackId].
///
/// [kbps] 0 = the original file; otherwise Jellyfin's universal endpoint converts it to AAC
/// (ADTS, plain HTTP: a single file that plays and seeks from disk on every platform).
String downloadPath(
  String trackId,
  int kbps, {
  required String deviceId,
  String? userId,
}) {
  final dev = Uri.encodeQueryComponent(deviceId);
  if (kbps <= 0) return '/Audio/$trackId/stream?static=true&deviceId=$dev';
  final bps = kbps * 1000;
  return '/Audio/$trackId/universal?deviceId=$dev'
      '${userId == null || userId.isEmpty ? '' : '&userId=$userId'}'
      '&container=$_directContainers'
      '&transcodingContainer=aac&transcodingProtocol=http&audioCodec=aac'
      '&maxStreamingBitrate=$bps&transcodingAudioChannels=2&maxAudioChannels=2';
}

/// Approximate size of one hour at [kbps] (null for the original: it depends on the file).
int? bytesPerHour(int kbps) => kbps <= 0 ? null : kbps * 1000 ~/ 8 * 3600;

/// File extension for the Content-Type the server answered with. Unknown types keep the old
/// neutral `.audio` (the players sniff the content anyway).
String extForMime(String? contentType) {
  final t = (contentType ?? '').split(';').first.trim().toLowerCase();
  return switch (t) {
    'audio/mpeg' || 'audio/mp3' || 'audio/mpeg3' => 'mp3',
    'audio/aac' || 'audio/aacp' || 'audio/x-aac' => 'aac',
    'audio/mp4' || 'audio/x-m4a' || 'audio/m4a' || 'audio/m4b' => 'm4a',
    'audio/flac' || 'audio/x-flac' => 'flac',
    'audio/ogg' || 'application/ogg' || 'audio/vorbis' => 'ogg',
    'audio/opus' => 'opus',
    'audio/webm' => 'webm',
    'audio/wav' || 'audio/x-wav' || 'audio/wave' || 'audio/vnd.wave' => 'wav',
    _ => 'audio',
  };
}

/// Extensions a downloaded track may have (`audio` = downloads from before the quality setting).
const audioExts = {
  'audio',
  'mp3',
  'aac',
  'm4a',
  'flac',
  'ogg',
  'opus',
  'webm',
  'wav',
};

/// Name of a downloaded track: `<id>.<ext>` for the original, `<id>.q<kbps>.<ext>` when it was
/// downloaded with a converted quality (the tag tells "Re-download in the new quality" what to
/// redo, and the downloaders which file a queued re-download is waiting for).
String audioFileName(String id, int kbps, String ext) =>
    kbps > 0 ? '$id.q$kbps.$ext' : '$id.$ext';

/// A downloaded track file found in the folder.
class DiskAudio {
  final String id;

  /// Quality it was downloaded with (0 = original, also the old `.audio` files).
  final int kbps;
  final String name;
  const DiskAudio(this.id, this.kbps, this.name);

  /// Parses a file name; null when it is not a finished track (cover, index, `.part`, `.tmp`).
  static DiskAudio? parse(String name) {
    final dot = name.lastIndexOf('.');
    if (dot <= 0) return null;
    final ext = name.substring(dot + 1).toLowerCase();
    if (!audioExts.contains(ext)) return null;
    final base = name.substring(0, dot);
    final m = RegExp(r'^(.+)\.q(\d+)$').firstMatch(base);
    if (m != null) return DiskAudio(m[1]!, int.parse(m[2]!), name);
    if (base.contains('.')) return null;
    return DiskAudio(base, 0, name);
  }

  @override
  String toString() => name;
}

/// Groups the folder's file names by track.
Map<String, List<DiskAudio>> groupAudio(Iterable<String> names) {
  final out = <String, List<DiskAudio>>{};
  for (final n in names) {
    final a = DiskAudio.parse(n);
    if (a != null) (out[a.id] ??= []).add(a);
  }
  return out;
}

/// The file that satisfies a queued download: when it is a re-download ([redo]) only a file with
/// the requested quality counts, otherwise any copy of the track does.
DiskAudio? satisfying(List<DiskAudio>? files, int kbps, {bool redo = false}) {
  if (files == null || files.isEmpty) return null;
  for (final f in files) {
    if (f.kbps == kbps) return f;
  }
  return redo ? null : files.first;
}
