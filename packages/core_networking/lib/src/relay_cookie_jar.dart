import 'package:http_parser/http_parser.dart';
import 'package:meta/meta.dart';

/// The cookie store the web build's gateway adapter keeps for one client.
///
/// On Android each service client keeps its session cookies (qBittorrent's
/// `SID`, Deluge's `_session_id`, ...) in a `cookie_jar` `CookieJar` driven
/// by `dio_cookie_manager`. Under dart2js that jar stores nothing (it
/// returns no cookies for any URL), and the browser itself cannot hold them:
/// they arrive relayed from the gateway, never as real cookies on the
/// upstream's origin. So the adapter keeps them here, per client as on
/// Android, in memory only, and adds them to the requests they belong to.
///
/// Matching follows RFC 6265 closely enough for service APIs: host-only
/// unless a `Domain` is given, path prefix, `Max-Age` / `Expires`, `Secure`.
/// Pure Dart, so it is tested on the VM.
class RelayCookieJar {
  RelayCookieJar({DateTime Function()? clock}) : _now = clock ?? DateTime.now;

  final DateTime Function() _now;
  final List<_StoredCookie> _cookies = <_StoredCookie>[];

  /// Stores the cookies from [setCookies] (raw `Set-Cookie` values) sent in
  /// answer to a request for [uri].
  void save(Uri uri, Iterable<String> setCookies) {
    for (final String raw in setCookies) {
      final _StoredCookie? c = _parse(uri, raw);
      if (c == null) continue;
      _cookies.removeWhere(
        (_StoredCookie o) =>
            o.name == c.name && o.domain == c.domain && o.path == c.path,
      );
      if (c.expires == null || c.expires!.isAfter(_now())) _cookies.add(c);
    }
  }

  /// The `Cookie` header value for a request to [uri], or null.
  String? headerFor(Uri uri) {
    final DateTime now = _now();
    _cookies.removeWhere(
      (_StoredCookie c) => c.expires != null && !c.expires!.isAfter(now),
    );
    final String host = uri.host.toLowerCase();
    final String path = uri.path.isEmpty ? '/' : uri.path;
    final List<_StoredCookie> match = _cookies.where((_StoredCookie c) {
      if (c.secure && uri.scheme != 'https') return false;
      final bool hostOk = c.hostOnly
          ? host == c.domain
          : host == c.domain || host.endsWith('.${c.domain}');
      return hostOk && _pathMatches(path, c.path);
    }).toList()
      ..sort(
          (_StoredCookie a, _StoredCookie b) => b.path.length - a.path.length,);
    if (match.isEmpty) return null;
    return match.map((_StoredCookie c) => '${c.name}=${c.value}').join('; ');
  }

  /// Merges this jar's cookies for [uri] into a header the caller may have
  /// set itself; the caller's own cookies win on a name clash.
  String? merge(Uri uri, String? callerHeader) {
    final String? mine = headerFor(uri);
    if (mine == null) return callerHeader;
    if (callerHeader == null || callerHeader.trim().isEmpty) return mine;
    final Set<String> taken = <String>{
      for (final String p in callerHeader.split(';'))
        if (p.contains('=')) p.substring(0, p.indexOf('=')).trim(),
    };
    final List<String> extra = <String>[
      for (final String p in mine.split('; '))
        if (!taken.contains(p.substring(0, p.indexOf('=')))) p,
    ];
    return extra.isEmpty ? callerHeader : '$callerHeader; ${extra.join('; ')}';
  }

  void clear() => _cookies.clear();

  @visibleForTesting
  int get length => _cookies.length;

  static bool _pathMatches(String requestPath, String cookiePath) {
    if (requestPath == cookiePath) return true;
    if (!requestPath.startsWith(cookiePath)) return false;
    return cookiePath.endsWith('/') || requestPath[cookiePath.length] == '/';
  }

  static String _defaultPath(Uri uri) {
    final String p = uri.path;
    if (p.isEmpty || !p.startsWith('/')) return '/';
    final int slash = p.lastIndexOf('/');
    return slash <= 0 ? '/' : p.substring(0, slash);
  }

  _StoredCookie? _parse(Uri uri, String raw) {
    final List<String> parts = raw.split(';');
    final String pair = parts.first;
    final int eq = pair.indexOf('=');
    if (eq <= 0) return null;
    final String name = pair.substring(0, eq).trim();
    String value = pair.substring(eq + 1).trim();
    if (value.length >= 2 && value.startsWith('"') && value.endsWith('"')) {
      value = value.substring(1, value.length - 1);
    }
    if (name.isEmpty) return null;
    final String host = uri.host.toLowerCase();
    String domain = host;
    bool hostOnly = true;
    String path = _defaultPath(uri);
    DateTime? expires;
    DateTime? maxAgeExpires;
    bool secure = false;
    for (final String attr in parts.skip(1)) {
      final int i = attr.indexOf('=');
      final String k =
          (i < 0 ? attr : attr.substring(0, i)).trim().toLowerCase();
      final String v = i < 0 ? '' : attr.substring(i + 1).trim();
      switch (k) {
        case 'domain':
          String d = v.toLowerCase();
          if (d.startsWith('.')) d = d.substring(1);
          if (d.isEmpty) break;
          // A cookie may only be set for the host itself or a parent of it.
          if (host != d && !host.endsWith('.$d')) return null;
          domain = d;
          hostOnly = false;
        case 'path':
          if (v.startsWith('/')) path = v;
        case 'max-age':
          final int? s = int.tryParse(v);
          if (s != null) maxAgeExpires = _now().add(Duration(seconds: s));
        case 'expires':
          try {
            expires = parseHttpDate(v);
          } on FormatException {
            // Ignored, as browsers do.
          }
        case 'secure':
          secure = true;
      }
    }
    return _StoredCookie(
      name: name,
      value: value,
      domain: domain,
      hostOnly: hostOnly,
      path: path,
      expires: maxAgeExpires ?? expires,
      secure: secure,
    );
  }
}

class _StoredCookie {
  _StoredCookie({
    required this.name,
    required this.value,
    required this.domain,
    required this.hostOnly,
    required this.path,
    required this.expires,
    required this.secure,
  });

  final String name;
  final String value;
  final String domain;
  final bool hostOnly;
  final String path;
  final DateTime? expires;
  final bool secure;
}
