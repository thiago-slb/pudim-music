import 'dart:async';
import 'dart:io';

import 'package:audio_service/audio_service.dart';
import 'package:just_audio/just_audio.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../api/jellyfin.dart';
import '../api/models.dart';
import 'player.dart';
import 'voice_search.dart';
import '../l10n/l10n.dart';
import '../diag/diag.dart';

/// Phone media session: notification, lock screen, Bluetooth headphones, widget
/// and Android Auto (browsing the library in the car).
///
/// The real player is [PlayerController]; this class only mirrors its state to the
/// system and forwards the buttons. In Android Auto, the folders come from Jellyfin.
class MediaSession extends BaseAudioHandler with SeekHandler {
  MediaSession._();

  static MediaSession? instance;

  static Future<void> init() async {
    instance = await AudioService.init(
      builder: MediaSession._,
      config: AudioServiceConfig(
        androidNotificationChannelId: 'io.github.thiagoslb.pudim.audio',
        androidNotificationChannelName: appL10n.audioPlaybackChannel,
        androidNotificationIcon: 'drawable/ic_stat_pudim',
        androidNotificationOngoing: true,
        androidStopForegroundOnPause: true,
        fastForwardInterval: Duration(seconds: 15),
        rewindInterval: Duration(seconds: 15),
        // The car offers search; folders show as lists unless they ask for a grid.
        androidBrowsableRootExtras: {
          'android.media.browse.SEARCH_SUPPORTED': true,
          'android.media.browse.CONTENT_STYLE_SUPPORTED': true,
          'android.media.browse.CONTENT_STYLE_BROWSABLE_HINT': 1,
          'android.media.browse.CONTENT_STYLE_PLAYABLE_HINT': 1,
        },
      ),
    );
  }

  PlayerController? _c;
  final _subs = <StreamSubscription>[];

  /// Tracks of each folder already opened in the car (to play the whole folder from the chosen one).
  final _lists = <String, List<Item>>{};
  final _titles = <String, String>{};

  void attach(PlayerController c) {
    for (final s in _subs) {
      s.cancel();
    }
    _subs.clear();
    _c = c;
    final a = c.audio;
    _subs
      ..add(
        a.playbackEventStream.listen((_) => _broadcast(), onError: (_, _) {}),
      )
      ..add(a.playingStream.listen((_) => _broadcast()))
      ..add(a.speedStream.listen((_) => _broadcast()))
      ..add(a.durationStream.listen((_) => _pushItem()))
      // Gapless advance changes the playing source before the queue catches up.
      ..add(a.currentIndexStream.listen((_) => _pushItem()));
    _pushItem();
    _pushQueue(c.queue);
    _broadcast();
  }

  /// Called on every queue change.
  void update(QueueState? prev, QueueState next) {
    final a = prev?.current, b = next.current;
    // Also when the system has no track or a stale one (an earlier send failed): otherwise the car
    // plays with an empty mini player until the track changes.
    if (a?.id != b?.id ||
        a?.favorite != b?.favorite ||
        (_c != null && mediaItem.value?.id != _nowPlaying(_c!)?.id)) {
      _pushItem();
    }
    if (!identical(prev?.queue, next.queue) ||
        prev?.index != next.index ||
        prev?.contextName != next.contextName) {
      _pushQueue(next);
    }
    if (prev?.playing != next.playing ||
        prev?.buffering != next.buffering ||
        prev?.castingTo != next.castingTo ||
        prev?.index != next.index ||
        prev?.shuffle != next.shuffle ||
        prev?.repeat != next.repeat ||
        a?.favorite != b?.favorite) {
      _broadcast();
    }
  }

  /// Sends the track and the queue again (for example once the login loads, for the covers).
  void refresh() {
    final c = _c;
    if (c == null) return;
    _pushItem();
    _pushQueue(c.queue);
  }

  void _pushItem() {
    final c = _c;
    final t = c == null ? null : _nowPlaying(c);
    if (c == null || t == null) {
      if (mediaItem.value != null) mediaItem.add(null);
      return;
    }
    try {
      mediaItem.add(c.mediaItemOf(t, duration: c.duration));
      Diag.recovered('aa:item', 'auto', 'media item');
    } catch (e) {
      // no session yet: the cover and the rest arrive on the next change
      Diag.changed('aa:item', DiagLevel.warn, 'auto', 'media item failed', e);
    }
  }

  /// Position of the first queue track sent to the car: only a window around the current one
  /// goes, since a long queue does not fit in one message to the system.
  int _queueOffset = 0;

  /// The queue the car shows under "Up next" (tap one to jump to it).
  void _pushQueue(QueueState st) {
    final c = _c;
    if (c == null) return;
    try {
      final w = queueWindow(st.index, st.queue.length);
      _queueOffset = w.from;
      queue.add([
        for (var i = w.from; i < w.to; i++)
          c.mediaItemOf(st.queue[i]).copyWith(id: 'q|$i|${st.queue[i].id}'),
      ]);
      queueTitle.add(st.contextName);
      Diag.recovered('aa:queue', 'auto', 'queue');
    } catch (e) {
      // no session yet: goes with the next change
      Diag.changed(
        'aa:queue',
        DiagLevel.warn,
        'auto',
        'queue update failed',
        e,
      );
    }
  }

  /// Part of the queue sent to the car: 10 before the current track and up to 100 in all.
  static ({int from, int to}) queueWindow(int index, int length) {
    final from = (index - 10).clamp(0, length);
    return (from: from, to: (from + 100).clamp(0, length));
  }

  /// The track the car and the notification should show: the queue's current one, unless the player
  /// already moved on by itself to the next one and the queue has not caught up yet.
  Item? _nowPlaying(PlayerController c) {
    final st = c.queue;
    final cur = st.current;
    if (st.casting) return cur;
    final i = c.audio.currentIndex;
    final seq = c.audio.sequence;
    if (i == null || i >= seq.length) return cur;
    final tag = seq[i].tag;
    if (tag is Item && tag.id != cur?.id && tag.id == st.next?.id) return tag;
    return cur;
  }

  void _broadcast() {
    final c = _c;
    if (c == null) return;
    final a = c.audio;
    final st = c.queue;
    final playing = c.isPlaying;
    playbackState.add(
      playbackState.value.copyWith(
        controls: [
          MediaControl.skipToPrevious,
          if (playing) MediaControl.pause else MediaControl.play,
          MediaControl.skipToNext,
          ...extraControls(st),
        ],
        systemActions: const {
          MediaAction.seek,
          MediaAction.seekForward,
          MediaAction.seekBackward,
          MediaAction.skipToQueueItem,
          MediaAction.setShuffleMode,
          MediaAction.setRepeatMode,
        },
        androidCompactActionIndices: const [0, 1, 2],
        processingState: st.current == null || !c.sourceReady
            ? AudioProcessingState.idle
            : st.casting
            ? (st.buffering
                  ? AudioProcessingState.buffering
                  : AudioProcessingState.ready)
            : switch (a.processingState) {
                ProcessingState.loading => AudioProcessingState.loading,
                ProcessingState.buffering => AudioProcessingState.buffering,
                _ => AudioProcessingState.ready,
              },
        playing: playing,
        errorCode: null,
        errorMessage: null,
        updatePosition: c.position,
        bufferedPosition: st.casting ? c.position : a.bufferedPosition,
        speed: st.casting ? 1.0 : a.speed,
        queueIndex: st.index < 0 ? null : st.index - _queueOffset,
        shuffleMode: st.shuffle
            ? AudioServiceShuffleMode.all
            : AudioServiceShuffleMode.none,
        repeatMode: switch (st.repeat) {
          RepeatMode.off => AudioServiceRepeatMode.none,
          RepeatMode.all => AudioServiceRepeatMode.all,
          RepeatMode.one => AudioServiceRepeatMode.one,
        },
      ),
    );
  }

  /// Like, shuffle and repeat: extra buttons in the car (and the expanded notification). The
  /// icon shows the current state; the label says what a tap does.
  static List<MediaControl> extraControls(QueueState st) {
    final cur = st.current;
    final l = appL10n;
    return [
      if (cur != null && !cur.isCatalog)
        MediaControl.custom(
          androidIcon: cur.favorite
              ? 'drawable/ic_car_liked'
              : 'drawable/ic_car_like',
          label: cur.favorite ? l.commonRemoveFromLiked : l.commonAddToLiked,
          name: 'like',
        ),
      MediaControl.custom(
        androidIcon: st.shuffle
            ? 'drawable/ic_car_shuffle_on'
            : 'drawable/ic_car_shuffle',
        label: st.shuffle ? l.playerBarShuffleOff : l.playerBarShuffleOn,
        name: 'shuffle',
      ),
      MediaControl.custom(
        androidIcon: switch (st.repeat) {
          RepeatMode.off => 'drawable/ic_car_repeat',
          RepeatMode.all => 'drawable/ic_car_repeat_on',
          RepeatMode.one => 'drawable/ic_car_repeat_one',
        },
        label: switch (st.repeat) {
          RepeatMode.off => l.playerBarRepeatOn,
          RepeatMode.all => l.playerBarRepeatOne,
          RepeatMode.one => l.playerBarRepeatOff,
        },
        name: 'repeat',
      ),
    ];
  }

  // ---------- buttons ----------

  @override
  Future<void> play() async {
    final c = _c;
    if (c == null) return;
    final prepared = _prepared;
    if (prepared != null) {
      _prepared = null;
      return prepared();
    }
    // "Play" with nothing queued (a fresh install, Assistant's "play music"): liked songs.
    if (c.queue.current == null) return playFromSearch('');
    if (!c.isPlaying) await c.togglePlay();
  }

  @override
  Future<void> pause() async => _c?.pause();

  @override
  Future<void> stop() async => _c?.pause();

  @override
  Future<void> skipToNext() async => _c?.next();

  @override
  Future<void> skipToPrevious() async => _c?.previous();

  @override
  Future<void> seek(Duration position) async => _c?.seek(position);

  @override
  Future<void> skipToQueueItem(int index) async =>
      _c?.jumpTo(index + _queueOffset);

  @override
  Future<dynamic> customAction(
    String name, [
    Map<String, dynamic>? extras,
  ]) async {
    final c = _c;
    if (c == null) return;
    switch (name) {
      case 'like':
        await c.toggleCurrentFavorite();
      case 'shuffle':
        c.toggleShuffle(smartStep: false);
      case 'repeat':
        c.cycleRepeat();
    }
  }

  @override
  Future<void> setShuffleMode(AudioServiceShuffleMode shuffleMode) async {
    final c = _c;
    if (c == null) return;
    final on = shuffleMode != AudioServiceShuffleMode.none;
    if (c.queue.shuffle != on) c.toggleShuffle(smartStep: false);
  }

  @override
  Future<void> setRepeatMode(AudioServiceRepeatMode repeatMode) async {
    final c = _c;
    if (c == null) return;
    final want = switch (repeatMode) {
      AudioServiceRepeatMode.none => RepeatMode.off,
      AudioServiceRepeatMode.one => RepeatMode.one,
      _ => RepeatMode.all,
    };
    for (var i = 0; i < 3 && c.queue.repeat != want; i++) {
      c.cycleRepeat();
    }
  }

  // ---------- Android Auto: folders ----------

  static const _hintGrid = {
    'android.media.browse.CONTENT_STYLE_BROWSABLE_HINT': 2,
    'android.media.browse.CONTENT_STYLE_PLAYABLE_HINT': 1,
  };

  MediaItem _folder(
    String id,
    String title, {
    String? art,
    bool grid = false,
  }) => MediaItem(
    id: id,
    title: title,
    playable: false,
    artUri: _carArt(art),
    extras: grid ? _hintGrid : null,
  );

  /// Server the car covers come from (see [carArtUri]).
  String? _base;
  static String? _appId;

  /// The car only loads content:// covers: server covers go through CarArtProvider.
  Uri? _carArt(String? url) {
    if (url == null) return null;
    if (!Platform.isAndroid) return Uri.parse(url);
    try {
      _appId ??= File('/proc/self/cmdline')
          .readAsStringSync()
          .split('\u0000')
          .first
          .split(':')
          .first
          .trim();
    } catch (e) {
      Diag.changed('aa:appid', DiagLevel.warn, 'auto', 'app id unknown', e);
      return Uri.parse(url);
    }
    return carArtUri(url, base: _base, appId: _appId!);
  }

  /// `content://APP_ID.carart/img?u=URL` for covers on [base], `?f=PATH` for covers saved with
  /// downloads (the car cannot open the app's files); others stay as they are.
  static Uri carArtUri(String url, {String? base, required String appId}) {
    final file = url.startsWith('file://');
    if (appId.isEmpty ||
        (!file && (base == null || !url.startsWith('$base/')))) {
      return Uri.parse(url);
    }
    return Uri(
      scheme: 'content',
      host: '$appId.carart',
      path: '/img',
      queryParameters: file
          ? {'f': Uri.parse(url).toFilePath(windows: false)}
          : {'u': url},
    );
  }

  /// Tells CarArtProvider which server it may fetch covers from.
  Future<void> _allowCovers(Jellyfin api) async {
    if (_base == api.baseUrl) return;
    _base = api.baseUrl;
    try {
      final p = await SharedPreferences.getInstance();
      await p.setString('carArtBase', api.baseUrl);
    } catch (e) {
      Diag.w('auto', 'could not allow car covers', e);
    }
  }

  static const _group = 'android.media.browse.CONTENT_STYLE_GROUP_TITLE_HINT';
  static const _pageKey = 'android.media.browse.extra.PAGE';
  static const _pageSizeKey = 'android.media.browse.extra.PAGE_SIZE';

  MediaItem _grouped(MediaItem m, String group) =>
      m.copyWith(extras: {...?m.extras, _group: group});

  /// Playable "Shuffle" / "Radio" rows at the top of an artist, album or playlist.
  MediaItem _action(String id, String title, {String? art}) =>
      MediaItem(id: id, title: title, playable: true, artUri: _carArt(art));

  /// The car asks for long lists a page at a time (when it says so).
  static List<T> page<T>(List<T> all, Map<String, dynamic>? options) {
    final p = options?[_pageKey], size = options?[_pageSizeKey];
    if (p is! int || size is! int || size <= 0) return all;
    final from = p * size;
    if (from >= all.length) return const [];
    return all.sublist(from, (from + size).clamp(0, all.length));
  }

  @override
  Future<List<MediaItem>> getChildren(
    String parentMediaId, [
    Map<String, dynamic>? options,
  ]) async {
    final c = _c;
    if (c == null) return const [];
    if (parentMediaId == AudioService.recentRootId) {
      final t = c.queue.current;
      return t == null ? const [] : [_track('now', t, c)];
    }
    // Downloaded songs work without the server (no signal on the road).
    if (parentMediaId == 'offline') {
      final list = await _tracksOf('offline', null, c);
      return page([for (final t in list) _track('offline', t, c)], options);
    }
    final api = await c.apiReady();
    if (api == null) {
      if (parentMediaId != AudioService.browsableRootId) return const [];
      // Signed out (or the session could not load): say so instead of an empty screen.
      _fail(appL10n.carSignIn, code: 3);
      return [
        if (c.offlineTracks().isNotEmpty)
          _folder('offline', appL10n.commonDownloaded),
        MediaItem(id: 'signin', title: appL10n.carSignIn, playable: false),
      ];
    }
    await _allowCovers(api);
    try {
      return page(await _children(parentMediaId, api, c), options);
    } catch (e) {
      Diag.w('auto', 'browse $parentMediaId failed', e);
      _fail(appL10n.carServerDown);
      return const [];
    }
  }

  Future<List<MediaItem>> _children(
    String id,
    Jellyfin api,
    PlayerController c,
  ) async {
    final l = appL10n;
    // Root: up to four tabs in the car.
    if (id == AudioService.browsableRootId) {
      return [
        _folder('home', l.commonHome),
        _folder('made', l.carMadeForYou, grid: true),
        _folder('pl', l.commonPlaylists, grid: true),
        _folder('lib', l.commonYourLibrary),
      ];
    }
    switch (id) {
      case 'home':
        final r = await Future.wait([
          api.playlists(),
          api.recentlyPlayedTracks(limit: 60),
        ]);
        final made = madeForYouOf(r[0]).take(6);
        final albums = <String, Item>{};
        for (final t in r[1]) {
          final a = t.albumId;
          if (a != null && a.isNotEmpty) {
            albums.putIfAbsent(
              a,
              () => Item(
                id: a,
                name: t.album ?? '',
                kind: ItemKind.album,
                artists: t.albumArtists.isNotEmpty ? t.albumArtists : t.artists,
                primaryTag: t.albumPrimaryTag,
              ),
            );
          }
        }
        return [
          _action('act:shuffle:liked', l.commonLikedSongs),
          _folder('recent', l.commonRecentlyPlayed),
          for (final p in made) _grouped(_playlist(p, api), l.carMadeForYou),
          for (final a in albums.values.take(12))
            _grouped(_album(a, api), l.audioRecentAlbums),
        ];
      case 'made':
        return [
          for (final p in madeForYouOf(await api.playlists()))
            _playlist(p, api),
        ];
      case 'pl':
        return [for (final p in await api.playlists()) _playlist(p, api)];
      case 'lib':
        return [
          _folder('liked', l.commonLikedSongs),
          _folder('artists', l.commonArtists, grid: true),
          _folder('allartists', l.carAllArtists, grid: true),
          _folder('albums', l.audioRecentAlbums, grid: true),
          _folder('genres', l.carGenres),
          if (c.offlineTracks().isNotEmpty)
            _folder('offline', l.commonDownloaded),
        ];
      case 'albums':
        return [
          for (final a in await api.latestAlbums(limit: 100)) _album(a, api),
        ];
      case 'artists':
        return [for (final a in await api.favoriteArtists()) _artist(a, api)];
      case 'allartists':
        return [
          for (final a in await api.albumArtists(limit: 2000)) _artist(a, api),
        ];
      case 'genres':
        return [
          for (final g in await api.genres())
            _folder(
              _named('ge:${g.id}', g.name),
              g.name,
              art: api.imageUrl(g.imageItemId),
            ),
        ];
    }
    if (id.startsWith('ar:')) {
      final artistId = id.substring(3);
      return [
        _action('act:shuffle:$id', l.commonShufflePlay),
        _action('act:radio:$artistId', l.carRadio),
        for (final a in await api.artistAlbums(artistId)) _album(a, api),
      ];
    }
    final tracks = await _tracksOf(id, api, c);
    return [
      if (tracks.length > 1 &&
          (id.startsWith('al:') ||
              id.startsWith('pl:') ||
              id.startsWith('ge:') ||
              id == 'liked'))
        _action('act:shuffle:$id', l.commonShufflePlay),
      for (final t in tracks) _track(id, t, c),
    ];
  }

  String _named(String id, String title) {
    _titles[id] = title;
    return id;
  }

  MediaItem _album(Item a, Jellyfin api) => MediaItem(
    id: _named('al:${a.id}', a.name),
    title: a.name,
    artist: a.artistLine,
    playable: false,
    artUri: _carArt(api.imageUrl(a.imageItemId)),
  );

  MediaItem _artist(Item a, Jellyfin api) => _folder(
    _named('ar:${a.id}', a.name),
    a.name,
    art: api.imageUrl(a.imageItemId),
    grid: true,
  );

  MediaItem _playlist(Item p, Jellyfin api) => _folder(
    _named('pl:${p.id}', p.name),
    p.name,
    art: api.imageUrl(p.imageItemId),
  );

  MediaItem _track(String ctx, Item t, PlayerController c) {
    final m = c.mediaItemOf(t);
    return m.copyWith(
      id: '$ctx|${t.id}',
      playable: true,
      artUri: _carArt(m.artUri?.toString()),
    );
  }

  Future<List<Item>> _tracksOf(
    String ctx,
    Jellyfin? api,
    PlayerController c,
  ) async {
    final List<Item> list;
    if (ctx == 'offline') {
      list = c.offlineTracks();
    } else if (api == null) {
      list = const [];
    } else if (ctx.startsWith('search:')) {
      list = await api.search(ctx.substring(7), 'Audio', limit: 30);
    } else if (ctx == 'recent') {
      list = await api.recentlyPlayedTracks(limit: 50);
    } else if (ctx == 'liked') {
      list = await api.favoriteTracks();
    } else if (ctx.startsWith('pl:')) {
      list = await api.playlistTracks(ctx.substring(3));
    } else if (ctx.startsWith('al:')) {
      list = await api.albumTracks(ctx.substring(3));
    } else if (ctx.startsWith('ge:')) {
      list = await api.genreTracks(ctx.substring(3));
    } else if (ctx.startsWith('ar:')) {
      list = await api.artistAllTracks(ctx.substring(3));
    } else {
      list = const [];
    }
    _lists[ctx] = list;
    return list;
  }

  static Map<String, String> get _ctxNames => {
    'recent': appL10n.commonRecentlyPlayed,
    'liked': appL10n.commonLikedSongs,
    'offline': appL10n.commonDownloaded,
  };

  static String? _routeOf(String ctx) => ctx.startsWith('pl:')
      ? '/playlist/${ctx.substring(3)}'
      : ctx.startsWith('al:')
      ? '/album/${ctx.substring(3)}'
      : ctx.startsWith('ar:')
      ? '/artist/${ctx.substring(3)}'
      : null;

  // ---------- errors the car shows ----------

  /// Shows [message] in the car (and lets Assistant say it) instead of doing nothing. Codes are
  /// PlaybackStateCompat's: 1 app error, 3 sign-in needed, 7 not available.
  void _fail(String message, {int code = 1}) {
    if (_c?.isPlaying ?? false) return; // music is playing: do not cover it
    playbackState.add(
      playbackState.value.copyWith(
        processingState: AudioProcessingState.error,
        errorCode: code,
        errorMessage: message,
      ),
    );
  }

  /// Network calls for the car: an answer within 15 s, or the error message.
  static Future<T> _timed<T>(Future<T> f) =>
      f.timeout(const Duration(seconds: 15));

  // ---------- playing from the car and from Assistant ----------

  /// prepareFrom…: Assistant or the car may ask to get something ready before "play".
  Future<void> Function()? _prepared;

  @override
  Future<void> prepareFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) async => _prepared = () => playFromMediaId(mediaId, extras);

  @override
  Future<void> prepareFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async => _prepared = () => playFromSearch(query, extras);

  @override
  Future<void> playFromMediaId(
    String mediaId, [
    Map<String, dynamic>? extras,
  ]) async {
    final c = _c;
    if (c == null) return;
    _prepared = null;
    try {
      await _timed(_playMediaId(c, mediaId));
    } on TimeoutException {
      Diag.w('auto', 'play from car timed out');
      _fail(appL10n.carServerDown);
    } catch (e) {
      Diag.w('auto', 'play from car failed', e);
      _fail(appL10n.carServerDown);
    }
  }

  Future<void> _playMediaId(PlayerController c, String mediaId) async {
    if (mediaId.startsWith('act:')) {
      final api = await c.apiReady();
      if (api == null) return _fail(appL10n.carSignIn, code: 3);
      if (mediaId.startsWith('act:radio:')) {
        final id = mediaId.substring(10);
        await _playRadio(api, c, id, _titles['ar:$id'] ?? '');
        return;
      }
      final ctx = mediaId.substring('act:shuffle:'.length);
      final tracks = _lists[ctx] ?? await _tracksOf(ctx, api, c);
      return c.shufflePlay(
        tracks,
        contextName: _titles[ctx] ?? _ctxNames[ctx] ?? '',
        contextRoute: _routeOf(ctx),
      );
    }
    final cut = mediaId.lastIndexOf('|');
    if (cut < 0) return;
    final ctx = mediaId.substring(0, cut);
    final id = mediaId.substring(cut + 1);
    if (ctx == 'now') return play();
    final tracks =
        _lists[ctx] ??
        await _tracksOf(ctx, ctx == 'offline' ? null : await c.apiReady(), c);
    final i = tracks.indexWhere((t) => t.id == id);
    if (i < 0) return;
    await c.playList(
      tracks,
      start: i,
      contextName:
          _titles[ctx] ??
          _ctxNames[ctx] ??
          (ctx.startsWith('search:')
              ? appL10n.audioSearchContext(ctx.substring(7))
              : ''),
      contextRoute: _routeOf(ctx),
    );
  }

  /// Search typed or spoken in the car's search screen: artists, albums and playlists (each under
  /// its heading, browsable), then songs (tapping one plays the results from it).
  @override
  Future<List<MediaItem>> search(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    final c = _c;
    final q = query.trim();
    if (c == null || q.isEmpty) return const [];
    final api = await c.apiReady();
    if (api == null) {
      _fail(appL10n.carSignIn, code: 3);
      return const [];
    }
    await _allowCovers(api);
    final l = appL10n;
    try {
      final ctx = 'search:$q';
      final r = await _timed(
        Future.wait([
          _quiet(api.searchArtists(q, limit: 5)),
          _quiet(api.search(q, 'MusicAlbum', limit: 8)),
          _quiet(api.search(q, 'Playlist', limit: 5)),
          _tracksOf(ctx, api, c),
        ]),
      );
      return [
        for (final a in r[0]) _grouped(_artist(a, api), l.commonArtists),
        for (final a in r[1]) _grouped(_album(a, api), l.commonAlbums),
        for (final p in r[2]) _grouped(_playlist(p, api), l.commonPlaylists),
        for (final t in r[3]) _grouped(_track(ctx, t, c), l.commonSongs),
      ];
    } catch (e) {
      Diag.w('auto', 'car search failed', e);
      _fail(l.carServerDown);
      return const [];
    }
  }

  /// One failed search must not hide the others.
  static Future<List<Item>> _quiet(Future<List<Item>> f) =>
      f.catchError((Object _) => const <Item>[]);

  /// "Ok Google, play … on Pudim" (in the car, or on the phone through MainActivity). Google may
  /// say (focus extra) whether it heard an artist, an album, a song, a playlist or a genre; without
  /// it, the words are read for requests like "my liked songs", "something like X", "the 90s",
  /// and anything else is searched across artists, albums, playlists, genres and songs.
  @override
  Future<void> playFromSearch(
    String query, [
    Map<String, dynamic>? extras,
  ]) async {
    final c = _c;
    if (c == null) return;
    _prepared = null;
    final api = await c.apiReady();
    if (api == null) return _fail(appL10n.carSignIn, code: 3);
    await _allowCovers(api);
    try {
      final ok = await _timed(_voice(api, c, query, extras));
      if (!ok) _fail(appL10n.carNotFound(query.trim()), code: 7);
    } on TimeoutException {
      Diag.w('auto', 'voice request timed out');
      _fail(appL10n.carServerDown);
    } catch (e) {
      Diag.w('auto', 'voice request failed', e);
      _fail(appL10n.carServerDown);
    }
  }

  /// Plays what was asked for; false when nothing matched.
  Future<bool> _voice(
    Jellyfin api,
    PlayerController c,
    String query,
    Map<String, dynamic>? extras,
  ) async {
    final req = VoiceRequest.parse(query, extras);
    switch (req.focus) {
      case VoiceFocus.artist:
        final a = bestOf(
          await api.searchArtists(req.term, limit: 10),
          req.term,
        );
        if (a != null) return _playArtist(api, c, a);
      case VoiceFocus.album:
        final a = bestOf(
          await api.search(req.term, 'MusicAlbum', limit: 20),
          req.term,
          artist: req.artist,
        );
        if (a != null) return _playAlbum(api, c, a);
      case VoiceFocus.playlist:
        final p = await _findPlaylist(api, req.term);
        if (p != null) return _playPlaylist(api, c, p);
      case VoiceFocus.song:
        final songs = await api.search(req.term, 'Audio', limit: 30);
        final t = bestOf(songs, req.term, artist: req.artist);
        if (t != null) return _playSong(api, c, t, query);
      case VoiceFocus.genre:
        final g = bestOf(await api.genres(term: req.term), req.term);
        if (g != null) return _playGenre(api, c, g);
      case VoiceFocus.any:
        break;
    }

    final intent = parseIntent(
      req.focus == VoiceFocus.any ? req.query : req.term,
    );
    switch (intent.kind) {
      case VoiceIntentKind.resume:
        if (c.queue.current != null) {
          await play();
          return true;
        }
        return _playLiked(api, c);
      case VoiceIntentKind.liked:
        return _playLiked(api, c);
      case VoiceIntentKind.recent:
        final t = await api.recentlyPlayedTracks(limit: 50);
        if (t.isEmpty) return false;
        await c.playList(t, contextName: appL10n.commonRecentlyPlayed);
        return true;
      case VoiceIntentKind.newReleases:
        final pls = await api.playlists();
        final radar = pls.where((p) => p.name == 'Radar de Novidades');
        if (radar.isNotEmpty) return _playPlaylist(api, c, radar.first);
        final albums = await api.latestAlbums(limit: 30);
        final tracks = <Item>[];
        for (final a in albums.take(8)) {
          tracks.addAll(await api.albumTracks(a.id));
        }
        if (tracks.isEmpty) return false;
        await c.playList(tracks, contextName: appL10n.homeRecentlyAdded);
        return true;
      case VoiceIntentKind.madeForMe:
        final made = madeForYouOf(await api.playlists());
        if (made.isEmpty) return false;
        return _playPlaylist(api, c, made.first);
      case VoiceIntentKind.radio:
        // The panel's "Rádio de X" (similar artists from the library) beats Jellyfin's instant mix.
        final mix = similarMixFor(await api.playlists(), intent.term);
        if (mix != null) return _playPlaylist(api, c, mix);
        final pick = await _searchAll(api, intent.term);
        if (pick == null) return false;
        return _playRadio(api, c, pick.pick.item.id, pick.pick.item.name);
      case VoiceIntentKind.shuffle:
        final pick = await _searchAll(api, intent.term);
        if (pick == null) return false;
        return _playPick(api, c, pick, query, shuffle: true);
      case VoiceIntentKind.playlist:
        final p = await _findPlaylist(api, intent.term);
        if (p == null) return false;
        return _playPlaylist(api, c, p);
      case VoiceIntentKind.years:
        final t = await api.yearTracks(intent.years);
        if (t.isEmpty) return false;
        final y = intent.years;
        await c.playList(
          t,
          contextName: y.length == 1 ? '${y.first}' : "${y.first}–${y.last}",
        );
        return true;
      case VoiceIntentKind.mood:
        final all = await api.genres();
        final wanted = {for (final g in intent.genres) foldName(g)};
        final hits = all.where((g) => wanted.contains(foldName(g.name)));
        final tracks = <Item>[];
        for (final g in hits.take(4)) {
          tracks.addAll(await api.genreTracks(g.id, limit: 40));
        }
        // No such genres here: search the words instead.
        if (tracks.isEmpty) break;
        await c.shufflePlay(tracks, contextName: intent.term);
        return true;
      case VoiceIntentKind.search:
        break;
    }

    final term = intent.kind == VoiceIntentKind.search
        ? intent.term
        : req.query;
    final by = splitBy(req.query);
    if (by != null) {
      // "Song by Artist": that artist's song, if there is one.
      final songs = await _quiet(api.search(by.$1, 'Audio', limit: 30));
      final t = bestOf(songs, by.$1, artist: by.$2);
      if (t != null &&
          nameScore(t.name, by.$1) >= nearExact &&
          nameScore(t.artistLine, by.$2) >= nearExact) {
        return _playSong(api, c, t, query);
      }
    }
    final pick = await _searchAll(api, term);
    if (pick == null) return false;
    return _playPick(api, c, pick, query);
  }

  /// Artists, albums, playlists, genres and songs at once; the best name wins (voice_search).
  Future<_Found?> _searchAll(Jellyfin api, String term) async {
    final r = await Future.wait([
      _quiet(api.searchArtists(term, limit: 10)),
      _quiet(api.search(term, 'MusicAlbum', limit: 20)),
      _quiet(_playlistsNamed(api, term)),
      _quiet(api.search(term, 'Audio', limit: 30)),
      _quiet(api.genres(term: term, limit: 10)),
    ]);
    // A genre only when its name is what was said ("rock"), before songs.
    final g = bestOf(r[4], term);
    final pick = pickBest(
      term,
      artists: r[0],
      albums: r[1],
      playlists: r[2],
      songs: r[3],
    );
    if (g != null &&
        nameScore(g.name, term) >= nearExact &&
        (pick == null ||
            pick.kind == ItemKind.track ||
            nameScore(pick.item.name, term) < nearExact)) {
      return _Found(VoicePick(ItemKind.other, g), r[3]);
    }
    return pick == null ? null : _Found(pick, r[3]);
  }

  Future<bool> _playPick(
    Jellyfin api,
    PlayerController c,
    _Found f,
    String query, {
    bool shuffle = false,
  }) async {
    final item = f.pick.item;
    switch (f.pick.kind) {
      case ItemKind.artist:
        return _playArtist(api, c, item);
      case ItemKind.album:
        return _playAlbum(api, c, item, shuffle: shuffle);
      case ItemKind.playlist:
        return _playPlaylist(api, c, item, shuffle: shuffle);
      case ItemKind.other:
        return _playGenre(api, c, item);
      case ItemKind.track:
        if (shuffle) {
          await c.shufflePlay(
            f.songs,
            contextName: appL10n.audioSearchContext(query),
          );
          return true;
        }
        final i = f.songs.indexWhere((t) => t.id == item.id);
        if (i < 0) return _playSong(api, c, item, query);
        await c.playList(
          f.songs,
          start: i,
          contextName: appL10n.audioSearchContext(query),
        );
        return true;
    }
  }

  /// User playlists whose name matches (Jellyfin's search can miss them).
  Future<List<Item>> _playlistsNamed(Jellyfin api, String term) async {
    final all = await api.playlists();
    final q = foldName(term);
    return all.where((p) {
      final n = foldName(p.name);
      return n.contains(q) || nameScore(p.name, term) >= 0.5;
    }).toList();
  }

  Future<Item?> _findPlaylist(Jellyfin api, String term) async =>
      bestOf(await _playlistsNamed(api, term), term);

  Future<bool> _playLiked(Jellyfin api, PlayerController c) async {
    final liked = await api.favoriteTracks();
    if (liked.isEmpty) return false;
    await c.shufflePlay(liked, contextName: appL10n.commonLikedSongs);
    return true;
  }

  Future<bool> _playArtist(Jellyfin api, PlayerController c, Item a) async {
    final t = await api.artistAllTracks(a.id);
    if (t.isEmpty) return false;
    await c.shufflePlay(
      t,
      contextName: a.name,
      contextRoute: '/artist/${a.id}',
    );
    return true;
  }

  Future<bool> _playAlbum(
    Jellyfin api,
    PlayerController c,
    Item a, {
    bool shuffle = false,
  }) async {
    final t = await api.albumTracks(a.id);
    if (t.isEmpty) return false;
    final route = '/album/${a.id}';
    if (shuffle) {
      await c.shufflePlay(t, contextName: a.name, contextRoute: route);
    } else {
      await c.playList(
        t,
        contextName: a.name,
        contextRoute: route,
        shuffle: false,
      );
    }
    return true;
  }

  Future<bool> _playPlaylist(
    Jellyfin api,
    PlayerController c,
    Item p, {
    bool shuffle = false,
  }) async {
    final t = await api.playlistTracks(p.id);
    if (t.isEmpty) return false;
    final route = '/playlist/${p.id}';
    if (shuffle) {
      await c.shufflePlay(t, contextName: p.name, contextRoute: route);
    } else {
      await c.playList(t, contextName: p.name, contextRoute: route);
    }
    return true;
  }

  Future<bool> _playGenre(Jellyfin api, PlayerController c, Item g) async {
    final t = await api.genreTracks(g.id);
    if (t.isEmpty) return false;
    await c.shufflePlay(t, contextName: g.name);
    return true;
  }

  /// Instant mix from an artist, album, playlist or song (Jellyfin picks similar songs).
  Future<bool> _playRadio(
    Jellyfin api,
    PlayerController c,
    String itemId,
    String name,
  ) async {
    final mix = await api.instantMix(itemId, limit: 80);
    if (mix.isEmpty) return false;
    await c.playList(mix, contextName: appL10n.audioRadioContext(name));
    return true;
  }

  /// The song, then similar ones (Jellyfin's instant mix).
  Future<bool> _playSong(
    Jellyfin api,
    PlayerController c,
    Item t,
    String query,
  ) async {
    final mix = await _quiet(api.instantMix(t.id, limit: 40));
    await c.playList([
      t,
      ...mix.where((x) => x.id != t.id),
    ], contextName: appL10n.audioSearchContext(query));
    return true;
  }
}

class _Found {
  final VoicePick pick;
  final List<Item> songs;
  const _Found(this.pick, this.songs);
}
