/// Removes what could identify the person or their server from a diagnostics text: server
/// addresses (URLs, host names, IPv4/IPv6), tokens and API keys, Jellyfin ids, user names,
/// e-mail addresses and the user name inside file paths.
///
/// Values known to the app must disappear wherever they show up: [hosts] (server URLs and host
/// names, the device name) become `<host>`, [secrets] (user names and ids, the token) become
/// `<redacted>`. Values shorter than 3 characters are ignored (they would match everywhere).
String redact(
  String input, {
  Iterable<String> secrets = const [],
  Iterable<String> hosts = const [],
}) {
  var s = input;

  // 1. Known values, longest first (a URL before its host).
  final known = <String, String>{
    for (final h in hosts) h.trim(): '<host>',
    for (final k in secrets) k.trim(): '<redacted>',
  }..removeWhere((k, _) => k.length < 3);
  final order = known.keys.toList()
    ..sort((a, b) => b.length.compareTo(a.length));
  for (final k in order) {
    s = s.replaceAll(
      RegExp(
        // Whole words only, so a short user name does not eat parts of other words.
        r'(?<![\w])' + RegExp.escape(k) + r'(?![\w])',
        caseSensitive: false,
      ),
      known[k]!,
    );
  }

  // 2. Header-style secrets: the whole value goes, up to the end of the line.
  s = s.replaceAllMapped(_headers, (m) => '${m[1]}${m[2]}<redacted>');

  // 3. Token="…" (inside the MediaBrowser Authorization value) and Bearer tokens.
  s = s.replaceAllMapped(_quotedToken, (m) => '${m[1]}<redacted>${m[3]}');
  s = s.replaceAllMapped(_bearer, (m) => '${m[1]} <redacted>');

  // 4. key=value and "key": "value" pairs with secret names (query strings, JSON, maps).
  s = s.replaceAllMapped(_secretPairs, (m) => '${m[1]}${m[2]}<redacted>');
  s = s.replaceAllMapped(_secretJson, (m) => '${m[1]}<redacted>${m[3]}');

  // 5. URLs: scheme kept, user info + host + port removed (path is cleaned by the next rules).
  s = s.replaceAllMapped(_url, (m) {
    final host = m[3]!;
    if (_isPublicHost(host)) return m[0]!;
    return '${m[1]}://<host>';
  });

  // 6. E-mail addresses.
  s = s.replaceAll(_email, '<email>');

  // 7. IP addresses (v6 first: an IPv4-mapped one has a v4 tail).
  s = s.replaceAllMapped(_ipv6Candidate, (m) {
    var core = m[2]!;
    var tail = '';
    while (core.endsWith('.')) {
      core = core.substring(0, core.length - 1);
      tail = '.$tail';
    }
    if (':'.allMatches(core).length < 2) return m[0]!;
    try {
      Uri.parseIPv6Address(core);
    } on FormatException {
      return m[0]!;
    }
    final open = m[1] ?? '';
    final close = m[4] ?? '';
    return '$open<ip>$close$tail';
  });
  s = s.replaceAllMapped(_ipv4, (m) {
    final ok = [for (var i = 1; i <= 4; i++) int.parse(m[i]!)]
        .every((n) => n <= 255);
    return ok ? '<ip>' : m[0]!;
  });

  // 8. Jellyfin ids (32 hex digits, with or without dashes) and other long hex strings (tokens).
  s = s.replaceAll(_guid, '<id>');
  s = s.replaceAll(_longHex, '<id>');

  // 9. User name inside file paths (C:\Users\name, /Users/name, /home/name).
  s = s.replaceAllMapped(_userPath, (m) => '${m[1]}<user>');

  // 10. Host names without a scheme: in known error shapes, and anything with a common TLD.
  s = s.replaceAllMapped(_hostContext, (m) => '${m[1]}<host>${m[3] ?? ''}');
  s = s.replaceAllMapped(_domain, (m) {
    final host = m[1]!;
    return _isPublicHost(host) ? host : '<host>';
  });
  return s;
}

/// Public hosts that may appear in framework error messages and identify nobody.
const _publicHosts = [
  'flutter.dev',
  'dart.dev',
  'pub.dev',
  'github.com',
  'jellyfin.org',
];

bool _isPublicHost(String host) {
  final h = host.toLowerCase();
  return _publicHosts.any((p) => h == p || h.endsWith('.$p'));
}

final _headers = RegExp(
  r'''(authorization|proxy-authorization|x-emby-authorization|x-emby-token|x-mediabrowser-token|cookie|set-cookie)(["']?\s*[:=]\s*)[^\r\n]+''',
  caseSensitive: false,
);

final _quotedToken = RegExp(
  r'''(\btoken\s*=\s*")([^"]*)(")''',
  caseSensitive: false,
);

final _bearer = RegExp(
  r'\b(bearer)\s+[A-Za-z0-9._~+/=-]+',
  caseSensitive: false,
);

const _secretKeys =
    r'(?:api_?key|access_?token|refresh_?token|token|x-emby-token|password|passwd|pw|secret|deviceid|device_id|userid|user_id|username|user_name)';

final _secretPairs = RegExp(
  r'(?<![\w-])(' + _secretKeys + r''')(\s*=\s*)[^&\s"',;)}\]]+''',
  caseSensitive: false,
);

final _secretJson = RegExp(
  r'("' + _secretKeys + r'"\s*:\s*")([^"]*)(")',
  caseSensitive: false,
);

final _url = RegExp(
  r'''\b([a-zA-Z][a-zA-Z0-9+.-]{1,15})://([^\s/?#"'<>@]*@)?(\[[0-9A-Fa-f:.%\w-]+\]|[^\s/?#:"'<>\[\]]+)(:\d{1,5})?''',
);

final _email = RegExp(
  r'[A-Za-z0-9._%+-]+@[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)*\.[A-Za-z]{2,}',
);

final _ipv6Candidate = RegExp(
  r'(?<![\w:.])(\[)?([0-9A-Fa-f]*:[0-9A-Fa-f:.]*)(%[\w.-]+)?(\])?(?![\w])',
);

final _ipv4 = RegExp(
  r'(?<![\w.])(\d{1,3})\.(\d{1,3})\.(\d{1,3})\.(\d{1,3})(?!\.?\d)(?![\w])',
);

final _guid = RegExp(
  r'(?<![0-9A-Fa-f-])[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}(?![0-9A-Fa-f-])',
);

final _longHex = RegExp(r'(?<![0-9A-Za-z])[0-9A-Fa-f]{32,}(?![0-9A-Za-z])');

final _userPath = RegExp(
  r'''((?:[A-Za-z]:)?(?:\\+|/)(?:Users|home)(?:\\+|/))(?!<)[^\\/\s"']+''',
  caseSensitive: false,
);

/// "host lookup: 'x'", "address = x", "host: x" (the separator is required, so the plain word
/// "host" in a sentence stays).
final _hostContext = RegExp(
  r'''((?:host lookup|hostname|host|address)\s*[:=]\s*'?)([^\s',)<]+)('?)''',
  caseSensitive: false,
);

final _domain = RegExp(
  r'(?<![\w@.-])((?:[A-Za-z0-9](?:[A-Za-z0-9-]{0,61}[A-Za-z0-9])?\.)+'
  r'(?:com|net|org|io|dev|app|info|xyz|cloud|online|site|tech|me|tv|fm|co|br|pt|es|fr|de|it|nl|pl|ru|se|tr|ua|uk|jp|kr|cn|us|ca|au|eu|ch|at|be|local|lan|home|internal|arpa|duckdns))(?![\w-])',
  caseSensitive: false,
);
