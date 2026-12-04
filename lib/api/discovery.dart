import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart' show debugPrint, kIsWeb;

/// Jellyfin servers on the local network, found the way Jellyfin's own clients do: a UDP
/// broadcast of "Who is JellyfinServer?" to port 7359, answered by each server with
/// {"Address": "http://…:8096", "Id": "…", "Name": "…", "EndpointAddress": …}.
///
/// Only a convenience on the login page: any failure (no Wi-Fi, broadcast blocked, no
/// permission) just finds nothing. Android needs no extra permission or multicast lock: the
/// request is a broadcast we send and the answers come back unicast to our socket. iOS only lets
/// apps send broadcasts with Apple's multicast entitlement, so it is not offered there.
class DiscoveredServer {
  final String id;
  final String name;

  /// Base URL the server announces (may include a base path).
  final String address;

  const DiscoveredServer({
    required this.id,
    required this.name,
    required this.address,
  });

  /// Host and port for display ("192.0.2.10:8096").
  String get hostLabel {
    final u = Uri.tryParse(address);
    if (u == null || u.host.isEmpty) return address;
    final host = u.host.contains(':') ? '[${u.host}]' : u.host;
    return u.hasPort ? '$host:${u.port}' : host;
  }

  @override
  bool operator ==(Object other) =>
      other is DiscoveredServer &&
      other.id == id &&
      other.name == name &&
      other.address == address;
  @override
  int get hashCode => Object.hash(id, name, address);
  @override
  String toString() => 'DiscoveredServer($name, $address)';
}

const kDiscoveryPort = 7359;
const kDiscoveryMessage = 'Who is JellyfinServer?';

/// Reads one reply (null when it is not a valid Jellyfin answer).
DiscoveredServer? parseDiscoveryReply(List<int> bytes) {
  if (bytes.isEmpty || bytes.length > 8192) return null;
  Object? j;
  try {
    j = jsonDecode(utf8.decode(bytes, allowMalformed: false));
  } catch (_) {
    return null;
  }
  if (j is! Map) return null;
  final id = j['Id'], address = j['Address'], name = j['Name'];
  if (id is! String || id.trim().isEmpty) return null;
  if (address is! String) return null;
  final a = address.trim();
  final u = Uri.tryParse(a);
  if (u == null ||
      (u.scheme != 'http' && u.scheme != 'https') ||
      u.host.isEmpty) {
    return null;
  }
  var base = a;
  while (base.endsWith('/')) {
    base = base.substring(0, base.length - 1);
  }
  final n = name is String && name.trim().isNotEmpty ? name.trim() : u.host;
  return DiscoveredServer(id: id.trim(), name: n, address: base);
}

/// Adds [s] to [list], one entry per server id (a server answers once per broadcast address,
/// and once per network interface). A later answer for the same id replaces the earlier one only
/// when it brings a different address, keeping the list stable.
List<DiscoveredServer> mergeDiscovered(
  List<DiscoveredServer> list,
  DiscoveredServer s,
) {
  final i = list.indexWhere((x) => x.id == s.id);
  if (i < 0) {
    return [...list, s]
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
  }
  if (list[i] == s) return list;
  return [...list]..[i] = s;
}

/// Broadcast addresses to send to: the limited broadcast plus each IPv4 interface's /24
/// broadcast (some Android Wi-Fi drivers drop 255.255.255.255; Dart does not expose the real
/// prefix length, and /24 is what nearly every home network uses).
Future<List<InternetAddress>> _targets() async {
  final out = <String>{'255.255.255.255'};
  try {
    for (final ni in await NetworkInterface.list(
      type: InternetAddressType.IPv4,
    )) {
      for (final a in ni.addresses) {
        final b = a.rawAddress;
        if (a.isLoopback || a.isLinkLocal || b.length != 4) continue;
        out.add('${b[0]}.${b[1]}.${b[2]}.255');
      }
    }
  } catch (_) {}
  return [for (final s in out) InternetAddress(s)];
}

/// Whether discovery is offered on this platform.
bool get discoveryAvailable => !kIsWeb && !Platform.isIOS;

/// Finds servers for [timeout], emitting the growing list (deduplicated, sorted by name).
/// Sends the question twice, a second apart, since UDP can drop it. Never throws.
Stream<List<DiscoveredServer>> discoverServers({
  Duration timeout = const Duration(seconds: 3),
}) {
  final out = StreamController<List<DiscoveredServer>>();
  RawDatagramSocket? sock;
  Timer? resend, stop;
  var found = <DiscoveredServer>[];

  Future<void> close() async {
    resend?.cancel();
    stop?.cancel();
    sock?.close();
    sock = null;
    if (!out.isClosed) await out.close();
  }

  Future<void> start() async {
    if (!discoveryAvailable) return close();
    try {
      final s = sock = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
      s.broadcastEnabled = true;
      final targets = await _targets();
      final msg = utf8.encode(kDiscoveryMessage);
      void send() {
        for (final t in targets) {
          try {
            s.send(msg, t, kDiscoveryPort);
          } catch (_) {
            // this address is not reachable from here: the others may be
          }
        }
      }

      s.listen(
        (ev) {
          if (ev != RawSocketEvent.read) return;
          final d = s.receive();
          if (d == null) return;
          final srv = parseDiscoveryReply(d.data);
          if (srv == null) return;
          final next = mergeDiscovered(found, srv);
          if (!identical(next, found) && !out.isClosed) {
            found = next;
            out.add(found);
          }
        },
        onError: (Object e) => debugPrint('discovery: $e'),
        cancelOnError: false,
      );
      send();
      resend = Timer(const Duration(seconds: 1), send);
      stop = Timer(timeout, close);
    } catch (e) {
      debugPrint('discovery: $e');
      await close();
    }
  }

  out.onListen = () => unawaited(start());
  out.onCancel = close;
  return out.stream;
}
