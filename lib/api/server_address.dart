import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';

/// Turning what the user typed into a Jellyfin address, and explaining why one does not work.

/// Why a server address or a sign-in failed. The login page shows a different message for each.
enum ServerFailure {
  /// Nothing usable was typed (spaces, a lone "http://", a bad port).
  badAddress,

  /// The host name does not resolve.
  hostNotFound,

  /// The host answers, but nothing listens on that port.
  refused,

  /// No answer in time.
  timeout,

  /// TLS: invalid, expired or self-signed certificate, or https to a plain-http port.
  tls,

  /// Something answered, but it is not Jellyfin (wrong path, a router page, another app).
  notJellyfin,

  /// Jellyfin answered with a 5xx error.
  serverError,

  /// Wrong user name or password (401).
  badCredentials,

  /// The account may not sign in (403: disabled, locked out).
  forbidden,

  /// This device has no network at all.
  offline,

  /// Anything else that kept us from talking to the server.
  unreachable,
}

/// A failure, with the HTTP status when there was one.
class ServerError implements Exception {
  final ServerFailure kind;
  final int? status;
  const ServerError(this.kind, {this.status});
  @override
  String toString() => 'ServerError($kind${status == null ? '' : ', $status'})';
}

/// Classifies a Dio failure. [auth] = the request was a sign-in (401/403 then mean the
/// credentials, not the address).
ServerError classifyDioError(DioException e, {bool auth = false}) {
  final status = e.response?.statusCode;
  switch (e.type) {
    case DioExceptionType.connectionTimeout:
    case DioExceptionType.sendTimeout:
    case DioExceptionType.receiveTimeout:
    case DioExceptionType.transformTimeout:
      return const ServerError(ServerFailure.timeout);
    case DioExceptionType.badCertificate:
      return const ServerError(ServerFailure.tls);
    case DioExceptionType.badResponse:
      if (status == 401 && auth) {
        return const ServerError(ServerFailure.badCredentials, status: 401);
      }
      if (status == 403 && auth) {
        return const ServerError(ServerFailure.forbidden, status: 403);
      }
      if (status != null && status >= 500) {
        return ServerError(ServerFailure.serverError, status: status);
      }
      return ServerError(ServerFailure.notJellyfin, status: status);
    case DioExceptionType.cancel:
      return const ServerError(ServerFailure.unreachable);
    case DioExceptionType.connectionError:
    case DioExceptionType.unknown:
      return classifyIoError(e.error);
  }
}

/// Classifies the low-level error behind a failed connection (socket, TLS, DNS).
ServerError classifyIoError(Object? err) {
  if (err is HandshakeException || err is TlsException) {
    return const ServerError(ServerFailure.tls);
  }
  if (err is TimeoutException) return const ServerError(ServerFailure.timeout);
  if (err is SocketException) {
    final code = err.osError?.errorCode;
    final msg = '${err.message} ${err.osError?.message ?? ''}'.toLowerCase();
    // DNS: "Failed host lookup" (Dart), EAI_* codes, WSAHOST_NOT_FOUND (11001), WSANO_DATA (11004).
    if (msg.contains('failed host lookup') ||
        msg.contains('no address associated') ||
        msg.contains('name or service not known') ||
        msg.contains('nodename nor servname') ||
        code == 11001 ||
        code == 11004) {
      return const ServerError(ServerFailure.hostNotFound);
    }
    // ECONNREFUSED: 111 Linux/Android, 61 macOS/iOS, 10061 Windows.
    if (code == 111 ||
        code == 61 ||
        code == 10061 ||
        msg.contains('connection refused')) {
      return const ServerError(ServerFailure.refused);
    }
    // ETIMEDOUT: 110 Linux, 60 macOS, 10060 Windows.
    if (code == 110 ||
        code == 60 ||
        code == 10060 ||
        msg.contains('timed out')) {
      return const ServerError(ServerFailure.timeout);
    }
    // ENETUNREACH: 101 Linux, 51 macOS, 10051 Windows; "Network is unreachable".
    if (code == 101 ||
        code == 51 ||
        code == 10051 ||
        msg.contains('network is unreachable')) {
      return const ServerError(ServerFailure.offline);
    }
    return const ServerError(ServerFailure.unreachable);
  }
  return const ServerError(ServerFailure.unreachable);
}

/// Parts of an address the user typed.
class TypedAddress {
  /// "http" / "https", or null when not typed.
  final String? scheme;
  final String host;

  /// Null when not typed.
  final int? port;

  /// Base path without the trailing slash ("" or e.g. "/jellyfin").
  final String path;

  const TypedAddress({
    required this.scheme,
    required this.host,
    required this.port,
    required this.path,
  });

  /// Host as it goes into a URL (IPv6 in brackets).
  String get urlHost => host.contains(':') ? '[$host]' : host;

  String url(String scheme, {int? port}) {
    final p = port ?? this.port;
    final defaultPort = scheme == 'https' ? 443 : 80;
    final portPart = p == null || p == defaultPort ? '' : ':$p';
    return '$scheme://$urlHost$portPart$path';
  }
}

/// Reads an address typed in any of the usual ways: "host", "host:8096", "http(s)://host/path",
/// with spaces, trailing slashes, a pasted web-client link ("…/web/#/home") or Jellyfin's own
/// "/web/index.html". Null when there is no usable host.
TypedAddress? parseServerAddress(String raw) {
  var s = raw.trim().replaceAll(RegExp(r'\s+'), '');
  if (s.isEmpty) return null;
  String? scheme;
  final m = RegExp(r'^([a-zA-Z][a-zA-Z0-9+.-]*)://').firstMatch(s);
  if (m != null) {
    scheme = m.group(1)!.toLowerCase();
    if (scheme != 'http' && scheme != 'https') return null;
    s = s.substring(m.end);
  }
  // Fragment and query never belong to the base address.
  s = s.split('#').first.split('?').first;
  final slash = s.indexOf('/');
  final authority = slash < 0 ? s : s.substring(0, slash);
  var path = slash < 0 ? '' : s.substring(slash);
  // user:pass@ is not supported by Jellyfin clients; drop it rather than leak it in a URL.
  final hostPort = authority.contains('@')
      ? authority.substring(authority.lastIndexOf('@') + 1)
      : authority;
  String host;
  int? port;
  if (hostPort.startsWith('[')) {
    final end = hostPort.indexOf(']');
    if (end < 0) return null;
    host = hostPort.substring(1, end);
    final rest = hostPort.substring(end + 1);
    if (rest.isNotEmpty) {
      if (!rest.startsWith(':')) return null;
      port = int.tryParse(rest.substring(1));
      if (port == null) return null;
    }
  } else {
    final colon = hostPort.lastIndexOf(':');
    if (colon >= 0 && hostPort.indexOf(':') == colon) {
      host = hostPort.substring(0, colon);
      final ps = hostPort.substring(colon + 1);
      if (ps.isNotEmpty) {
        port = int.tryParse(ps);
        if (port == null) return null;
      }
    } else if (colon >= 0) {
      host = hostPort; // bare IPv6 without brackets
    } else {
      host = hostPort;
    }
  }
  host = host.toLowerCase();
  while (host.endsWith('.')) {
    host = host.substring(0, host.length - 1);
  }
  if (host.isEmpty || (port != null && (port <= 0 || port > 65535))) {
    return null;
  }
  if (!RegExp(r'^[a-z0-9.\-_:%]+$').hasMatch(host)) return null;
  // Path: no trailing slashes, and no web-client page at the end.
  path = path.replaceAll(RegExp(r'/{2,}'), '/');
  final web = RegExp(r'/web(/.*)?$').firstMatch(path);
  if (web != null) path = path.substring(0, web.start);
  path = path.replaceFirst(RegExp(r'/(index\.html?)$'), '');
  while (path.endsWith('/')) {
    path = path.substring(0, path.length - 1);
  }
  return TypedAddress(scheme: scheme, host: host, port: port, path: path);
}

/// Host that only makes sense at home: private/loopback/link-local IPs, "localhost", names
/// without a dot ("nas") and the usual home suffixes (.local, .lan, .home, .home.arpa,
/// .internal, .localdomain).
bool isLocalHost(String host) {
  final h = host.toLowerCase();
  if (h == 'localhost' || !h.contains('.') && !h.contains(':')) return true;
  for (final suf in const [
    '.local',
    '.lan',
    '.home',
    '.home.arpa',
    '.internal',
    '.localdomain',
    '.localhost',
  ]) {
    if (h.endsWith(suf)) return true;
  }
  final ip = InternetAddress.tryParse(h.split('%').first);
  if (ip == null) return false;
  if (ip.isLoopback || ip.isLinkLocal) return true;
  final b = ip.rawAddress;
  if (ip.type == InternetAddressType.IPv4) {
    return b[0] == 10 ||
        (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
        (b[0] == 192 && b[1] == 168) ||
        (b[0] == 100 && b[1] >= 64 && b[1] <= 127); // CGNAT / Tailscale
  }
  return (b[0] & 0xfe) == 0xfc; // IPv6 unique local fc00::/7
}

/// Jellyfin's default ports.
const kJellyfinHttpPort = 8096;
const kJellyfinHttpsPort = 8920;

/// Addresses to try for what the user typed, best guess first (null = nothing usable).
///
/// - Scheme typed: used as is. Without a port at home, Jellyfin's default port is tried after
///   the plain one (people type "http://192.0.2.10" meaning 8096).
/// - No scheme, home address (private IP, .local, a bare name): http first, since home servers
///   rarely have a certificate, then https. Without a port: http://host:8096 first.
/// - No scheme, public name: https only. Falling back to http on the internet would send the
///   password in clear text whenever https fails (or is blocked on purpose); to use plain http
///   there the user types "http://".
List<String>? serverCandidates(String raw) {
  final a = parseServerAddress(raw);
  if (a == null) return null;
  final local = isLocalHost(a.host);
  final out = <String>[];
  void add(String u) {
    if (!out.contains(u)) out.add(u);
  }

  final scheme = a.scheme;
  if (scheme != null) {
    add(a.url(scheme));
    if (a.port == null && local) {
      add(
        a.url(
          scheme,
          port: scheme == 'https' ? kJellyfinHttpsPort : kJellyfinHttpPort,
        ),
      );
    }
    return out;
  }
  if (local) {
    if (a.port == null) {
      add(a.url('http', port: kJellyfinHttpPort));
      add(a.url('http'));
      add(a.url('https'));
      add(a.url('https', port: kJellyfinHttpsPort));
    } else if (a.port == kJellyfinHttpsPort || a.port == 443) {
      add(a.url('https'));
      add(a.url('http'));
    } else {
      add(a.url('http'));
      add(a.url('https'));
    }
    return out;
  }
  add(a.url('https'));
  if (a.port == null) add(a.url('https', port: kJellyfinHttpsPort));
  return out;
}

/// A server that answered as Jellyfin.
class ServerInfo {
  final String url;
  final String id;
  final String name;
  final String version;
  const ServerInfo({
    required this.url,
    required this.id,
    required this.name,
    required this.version,
  });
}

/// Reads /System/Info/Public: a Jellyfin server answers JSON with its Id and Version (and,
/// unlike Emby, a ProductName with "Jellyfin" in it when present).
ServerInfo? parsePublicInfo(String url, Object? data) {
  Object? j = data;
  if (j is String) {
    try {
      j = jsonDecode(j);
    } catch (_) {
      return null;
    }
  }
  if (j is! Map) return null;
  final id = j['Id'], version = j['Version'], product = j['ProductName'];
  if (id is! String || id.isEmpty || version is! String) return null;
  if (product is String && !product.toLowerCase().contains('jellyfin')) {
    return null;
  }
  final name = j['ServerName'];
  return ServerInfo(
    url: url,
    id: id,
    name: name is String ? name : '',
    version: version,
  );
}

/// Checks one address. Returns the server or throws [ServerError].
Future<ServerInfo> probeServer(
  String url, {
  Duration timeout = const Duration(seconds: 6),
  HttpClientAdapter? adapter,
}) async {
  final dio = Dio(
    BaseOptions(
      connectTimeout: timeout,
      receiveTimeout: timeout,
      sendTimeout: timeout,
      responseType: ResponseType.plain,
      // Every status is read here, to tell "not Jellyfin" from "server error".
      validateStatus: (_) => true,
    ),
  );
  if (adapter != null) dio.httpClientAdapter = adapter;
  try {
    final r = await dio.get<String>('$url/System/Info/Public');
    final code = r.statusCode ?? 0;
    if (code >= 500) {
      throw ServerError(ServerFailure.serverError, status: code);
    }
    if (code != 200) throw ServerError(ServerFailure.notJellyfin, status: code);
    final info = parsePublicInfo(url, r.data);
    if (info == null) throw const ServerError(ServerFailure.notJellyfin);
    return info;
  } on DioException catch (e) {
    throw classifyDioError(e);
  } finally {
    dio.close(force: true);
  }
}

/// How telling a failure is, when several addresses were tried: "it is not Jellyfin" or "bad
/// certificate" says more than "nothing answered" on another guess.
int _rank(ServerFailure f) => switch (f) {
  ServerFailure.notJellyfin => 6,
  ServerFailure.serverError => 5,
  ServerFailure.tls => 4,
  ServerFailure.refused => 3,
  ServerFailure.timeout => 2,
  ServerFailure.hostNotFound => 1,
  _ => 0,
};

/// Finds the Jellyfin address for what the user typed: tries every candidate at once and takes
/// the first, in order of preference, that answers as Jellyfin. Throws the most telling
/// [ServerError] when none does.
Future<ServerInfo> resolveServer(
  String raw, {
  Duration timeout = const Duration(seconds: 6),
  Future<ServerInfo> Function(String url)? probe,
}) async {
  final cands = serverCandidates(raw);
  if (cands == null || cands.isEmpty) {
    throw const ServerError(ServerFailure.badAddress);
  }
  final run = probe ?? (u) => probeServer(u, timeout: timeout);
  // Started together; read in order of preference.
  final futures = [
    for (final c in cands)
      run(c).then<Object>((v) => v, onError: (Object e) => e),
  ];
  ServerError? best;
  for (final f in futures) {
    final r = await f;
    if (r is ServerInfo) return r;
    final e = r is ServerError ? r : classifyIoError(r);
    if (best == null || _rank(e.kind) > _rank(best.kind)) best = e;
  }
  throw best!;
}
