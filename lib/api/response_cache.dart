import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/foundation.dart';

import '../diag/diag.dart';

/// Stores the server's GET responses on the device: without internet the app shows the last version
/// of everything it has already opened (library, playlists, albums, home, artists, lyrics).
///
/// With internet it fetches again and updates the copy (network first), except for requests marked
/// with [swrKey] (Home and Your Library): the first time each one is asked for in a run, the
/// device copy answers right away and a fresh copy is fetched in the background
/// (stale-while-revalidate). When that copy differs, [revalidated] fires and the screens re-read it.
///
/// The copies are capped at [maxBytes]; the least recently used ones go first.
class ResponseCache {
  ResponseCache(this.dir, {this.maxBytes = defaultMaxBytes});

  /// Cache used by the app (created in main; null in tests).
  static ResponseCache? instance;

  static const defaultMaxBytes = 50 * 1024 * 1024;

  /// `RequestOptions.extra` flag: this GET may be answered from the device copy at launch.
  static const swrKey = 'pudim.swr';
  static const _revalidating = 'pudim.swrRevalidate';

  /// How long a freshly revalidated response answers without asking the server again (covers the
  /// screens re-reading it after [revalidated]).
  static const freshFor = Duration(seconds: 20);

  /// Copies older than this are not shown before the server answers.
  static const maxStale = Duration(days: 30);

  final Directory dir;

  /// Size cap for the copies on disk (trimmed to 80% when exceeded).
  final int maxBytes;

  /// No connection to the server right now (the UI shows the "No internet" notice).
  final offline = ValueNotifier<bool>(false);
  DateTime _retryAt = DateTime.fromMillisecondsSinceEpoch(0);
  Timer? _probeTimer;

  /// Checks whether the server is back (set by the session).
  Future<bool> Function()? probe;

  /// Increments when a background refresh brought data different from what was shown. Providers
  /// that ask with [swrKey] listen to it and re-read (see `refreshOnRevalidate`).
  final revalidated = ValueNotifier<int>(0);
  Timer? _notify;

  /// Keys already fetched from the server (or served stale once) in this run: from then on they
  /// are network first like everything else.
  final _confirmed = <String>{};

  /// Revalidated responses, served without the network until the time given.
  final _fresh = <String, (DateTime, Object?)>{};
  final _inflight = <String>{};

  /// Bytes per cached key (filled by the first [trim] and by [put]).
  final _sizes = <String, int>{};
  bool _scanned = false;
  Future<void>? _trimming;

  static final _entryName = RegExp(r'^[0-9a-f]{16}\.json$');

  static Future<ResponseCache> open(
    String basePath, {
    int maxBytes = defaultMaxBytes,
  }) async {
    final d = Directory('$basePath${Platform.pathSeparator}apicache');
    await d.create(recursive: true);
    final c = ResponseCache(d, maxBytes: maxBytes);
    // In the background: the first screen does not wait for the folder scan.
    unawaited(c.trim());
    return c;
  }

  /// Marks as offline: for 30 s responses come straight from the device, without waiting for the server.
  void markOffline() {
    if (!offline.value) Diag.i('cache', 'offline');
    offline.value = true;
    _retryAt = DateTime.now().add(const Duration(seconds: 30));
    _probeTimer ??= Timer.periodic(const Duration(seconds: 20), (_) async {
      final p = probe;
      if (p != null && await p()) markOnline();
    });
  }

  void markOnline() {
    if (offline.value) Diag.i('cache', 'online');
    offline.value = false;
    _retryAt = DateTime.fromMillisecondsSinceEpoch(0);
    _probeTimer?.cancel();
    _probeTimer = null;
  }

  bool get _skipNetwork => DateTime.now().isBefore(_retryAt);

  /// Forgets the revalidated copies held for [freshFor] (as if that time had passed).
  @visibleForTesting
  void debugExpireHeld() => _fresh.clear();

  /// Stable key: path + parameters in order (64-bit FNV-1a, hex).
  static String keyOf(String path, Map<String, dynamic> query) {
    final keys = query.keys.toList()..sort();
    final s = '$path?${[for (final k in keys) '$k=${query[k]}'].join('&')}';
    var h = 0xcbf29ce484222325;
    for (final b in utf8.encode(s)) {
      h ^= b;
      h = (h * 0x100000001b3) & 0xFFFFFFFFFFFFFFFF;
    }
    return h.toUnsigned(64).toRadixString(16).padLeft(16, '0');
  }

  File _file(String key) =>
      File('${dir.path}${Platform.pathSeparator}$key.json');

  /// Total bytes of the copies known so far (complete after the first [trim]).
  @visibleForTesting
  int get knownBytes => _sizes.values.fold(0, (a, b) => a + b);

  Future<void> put(String key, Object? data) async {
    try {
      final f = _file(key);
      final tmp = File('${f.path}.tmp');
      final bytes = utf8.encode(jsonEncode(data));
      await tmp.writeAsBytes(bytes);
      await tmp.rename(f.path);
      _sizes[key] = bytes.length;
      if (_scanned && knownBytes > maxBytes) unawaited(trim());
    } catch (e) {
      Diag.w('cache', 'write failed', e);
    }
  }

  Future<String?> _getRaw(String key, {Duration? maxAge}) async {
    try {
      final f = _file(key);
      if (!await f.exists()) return null;
      if (maxAge != null &&
          DateTime.now().difference(await f.lastModified()) > maxAge) {
        return null;
      }
      final raw = await f.readAsString();
      // The least recently used copies go first when trimming: reading counts as a use.
      unawaited(f.setLastModified(DateTime.now()).catchError((Object _) {}));
      return raw;
    } catch (e) {
      Diag.w('cache', 'read failed', e);
      return null;
    }
  }

  Future<Object?> get(String key) async {
    final raw = await _getRaw(key);
    if (raw == null) return null;
    try {
      return jsonDecode(raw);
    } catch (e) {
      Diag.w('cache', 'corrupt copy ignored', e);
      return null;
    }
  }

  /// When the copy was last updated or used (null if it does not exist).
  Future<DateTime?> savedAt(String key) async {
    try {
      final f = _file(key);
      return await f.exists() ? await f.lastModified() : null;
    } catch (_) {
      return null;
    }
  }

  /// Deletes the least recently used copies until the total is at most 80% of [maxBytes]
  /// (only when it is over [maxBytes]). Safe to call at any time; runs one at a time.
  Future<void> trim() =>
      _trimming ??= _trim().whenComplete(() => _trimming = null);

  Future<void> _trim() async {
    try {
      final entries = <(File, String, FileStat)>[];
      await for (final e in dir.list(followLinks: false)) {
        if (e is! File) continue;
        final name = e.uri.pathSegments.last;
        if (!_entryName.hasMatch(name)) continue;
        entries.add((e, name.substring(0, 16), await e.stat()));
      }
      for (final (_, key, st) in entries) {
        _sizes[key] = st.size;
      }
      _scanned = true;
      var total = knownBytes;
      if (total <= maxBytes) return;
      entries.sort((a, b) => a.$3.modified.compareTo(b.$3.modified));
      var removed = 0;
      for (final (f, key, _) in entries) {
        if (total <= maxBytes * 0.8) break;
        try {
          await f.delete();
        } catch (e) {
          Diag.w('cache', 'could not delete an old copy', e);
          continue;
        }
        total -= _sizes.remove(key) ?? 0;
        _confirmed.remove(key);
        _fresh.remove(key);
        removed++;
      }
      Diag.i('cache', 'trimmed $removed old copies, ${total ~/ 1024} KB left');
    } catch (e) {
      Diag.w('cache', 'trim failed', e);
    }
  }

  static bool _isNetworkError(DioException e) => switch (e.type) {
    DioExceptionType.connectionError ||
    DioExceptionType.connectionTimeout ||
    DioExceptionType.receiveTimeout ||
    DioExceptionType.sendTimeout => true,
    DioExceptionType.unknown => e.error is SocketException,
    _ => false,
  };

  Response<dynamic> _answer(RequestOptions o, Object? data) =>
      Response(requestOptions: o, data: data, statusCode: 200);

  void _scheduleNotify() {
    _notify ??= Timer(const Duration(milliseconds: 300), () {
      _notify = null;
      revalidated.value++;
    });
  }

  /// Fetches a fresh copy of a request that was answered from the device ([served] = what was
  /// shown). The interceptor stores it; if it differs, the screens are told to re-read.
  Future<void> _revalidate(
    Dio dio,
    RequestOptions o,
    String key,
    String served,
  ) async {
    if (!_inflight.add(key)) return;
    try {
      final r = await dio.fetch<dynamic>(
        o.copyWith(extra: {...o.extra, _revalidating: true}),
      );
      if (r.statusCode != 200 || r.data is String) return;
      if (jsonEncode(r.data) == served) return;
      _fresh[key] = (DateTime.now().add(freshFor), r.data);
      _scheduleNotify();
    } catch (e) {
      // Offline or server error: the copy on screen stays; the next read goes to the server.
      Diag.d('cache', 'background refresh failed | $e');
    } finally {
      _inflight.remove(key);
    }
  }

  /// Interceptor for the Jellyfin Dio ([dio] runs the background refreshes; without it, requests
  /// marked with [swrKey] are simply network first).
  Interceptor interceptor([Dio? dio]) => InterceptorsWrapper(
    onRequest: (o, h) async {
      if (o.method != 'GET') {
        // A change on the server (like, playlist edit...): stop serving held copies. Playback
        // reports do not change what the lists show.
        if (!o.path.startsWith('/Sessions/Playing')) _fresh.clear();
        return h.next(o);
      }
      final key = keyOf(o.path, o.queryParameters);
      final background = o.extra[_revalidating] == true;
      if (!background) {
        final held = _fresh[key];
        if (held != null) {
          if (DateTime.now().isBefore(held.$1)) {
            return h.resolve(_answer(o, held.$2));
          }
          _fresh.remove(key);
        }
      }
      if (_skipNetwork) {
        final hit = await get(key);
        if (hit != null) return h.resolve(_answer(o, hit));
      } else if (dio != null &&
          !background &&
          o.extra[swrKey] == true &&
          _confirmed.add(key)) {
        // First time in this run: show the device copy now, refresh behind it.
        final raw = await _getRaw(key, maxAge: maxStale);
        if (raw != null) {
          try {
            final data = jsonDecode(raw);
            unawaited(_revalidate(dio, o, key, raw));
            return h.resolve(_answer(o, data));
          } catch (e) {
            Diag.w('cache', 'corrupt copy ignored', e);
          }
        }
      }
      h.next(o);
    },
    onResponse: (r, h) {
      final o = r.requestOptions;
      if (offline.value) markOnline();
      if (o.method == 'GET' && r.statusCode == 200 && r.data is! String) {
        final key = keyOf(o.path, o.queryParameters);
        _confirmed.add(key);
        unawaited(put(key, r.data));
      }
      h.next(r);
    },
    onError: (e, h) async {
      final o = e.requestOptions;
      if (_isNetworkError(e)) {
        markOffline();
        if (o.method == 'GET') {
          final hit = await get(keyOf(o.path, o.queryParameters));
          if (hit != null) return h.resolve(_answer(o, hit));
        }
      }
      h.next(e);
    },
  );
}
