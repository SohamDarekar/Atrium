import 'dart:convert';

/// Header and route names of the gateway protocol.
///
/// The web app cannot reach a service itself (no `dart:io`, CORS, mixed
/// content, forbidden headers), so every request it would have sent upstream
/// goes to [fwdPath] on its own origin instead, with the real target and the
/// headers a browser may not set carried in the headers below. The gateway
/// re-issues it upstream and returns the answer with the parts a browser may
/// not read (Set-Cookie, a redirect's Location, Basic-auth challenges)
/// moved into headers it can.
abstract final class GatewayProtocol {
  /// Route prefix of every gateway endpoint.
  static const String prefix = '/gw';

  /// The forwarder.
  static const String fwdPath = '/gw/fwd';

  /// The full upstream URL the client chose.
  static const String target = 'x-atrium-target';

  /// The instance the request belongs to, when the client knows it.
  /// Advisory: the gateway decides by matching [target] against the
  /// registered instances.
  static const String instance = 'x-atrium-instance';

  /// Base64 JSON object of headers a browser refuses to set.
  static const String fwdHeaders = 'x-atrium-fwd-headers';

  /// `1` to have the gateway follow same-origin redirects, `0` to get the
  /// 3xx back as it is.
  static const String follow = 'x-atrium-follow';

  /// Maximum redirects to follow.
  static const String maxRedirects = 'x-atrium-max-redirects';

  /// Connect timeout in milliseconds the client wants upstream.
  static const String timeoutMs = 'x-atrium-timeout-ms';

  /// Response: base64 JSON list of the upstream's Set-Cookie values.
  static const String setCookie = 'x-atrium-set-cookie';

  /// Response: the upstream status, when it differs from the HTTP status
  /// (3xx and 401 are wrapped so the browser neither follows nor prompts).
  static const String status = 'x-atrium-status';

  /// Response: the upstream Location of a wrapped redirect.
  static const String location = 'x-atrium-location';

  /// Response: the upstream WWW-Authenticate of a wrapped 401.
  static const String wwwAuthenticate = 'x-atrium-www-authenticate';

  /// Response: which of the instance's URLs the target matched
  /// (`local`, `external`, or `public` for an allow-listed public host).
  static const String resolved = 'x-atrium-resolved';

  /// Response: set when the gateway itself refused or failed, never by the
  /// upstream. One of [GatewayError].
  static const String error = 'x-atrium-error';

  /// Request: CSRF token, echoed from the [csrfCookie] cookie.
  static const String csrfHeader = 'x-atrium-csrf';

  /// Readable (not HttpOnly) cookie carrying the CSRF token.
  static const String csrfCookie = 'atrium_csrf';

  /// HttpOnly session cookie. `__Host-` pins it to this origin, path `/`,
  /// Secure, no Domain.
  static const String sessionCookie = '__Host-atrium_s';

  /// HTTP status the gateway answers with when it wraps an upstream status.
  static const int wrappedStatus = 200;
}

/// Why the gateway itself refused or could not complete a forward.
abstract final class GatewayError {
  /// No valid session.
  static const String unauthenticated = 'unauthenticated';

  /// CSRF token missing or wrong.
  static const String csrf = 'csrf';

  /// Target is not a registered instance origin nor an allow-listed host.
  static const String forbiddenTarget = 'forbidden-target';

  /// Could not connect upstream (DNS, refused, unreachable).
  static const String connect = 'connect';

  /// Upstream did not answer in time.
  static const String timeout = 'timeout';

  /// The upstream certificate was refused.
  static const String tls = 'tls';

  /// Request or response over the size limit.
  static const String tooLarge = 'too-large';

  /// Rate limited by the gateway.
  static const String rateLimited = 'rate-limited';

  /// The request to the gateway was malformed.
  static const String badRequest = 'bad-request';
}

/// Headers a browser will not let script set (Fetch "forbidden request
/// header names" that matter upstream). They travel in
/// [GatewayProtocol.fwdHeaders] instead and the gateway puts them back.
///
/// `Content-Length`, `Connection`, `Keep-Alive`, `Transfer-Encoding`, `TE`,
/// `Upgrade`, `Trailer` are deliberately absent: they describe the hop, not
/// the request, and the gateway sets its own.
const Set<String> relayedRequestHeaders = <String>{
  'cookie',
  'cookie2',
  'origin',
  'referer',
  'host',
  'user-agent',
  'accept-charset',
  'accept-encoding',
  'date',
  'dnt',
  'expect',
  'via',
};

/// Whether [name] must ride in [GatewayProtocol.fwdHeaders] rather than as
/// an ordinary header.
bool isRelayedRequestHeader(String name) {
  final String lower = name.toLowerCase();
  return relayedRequestHeaders.contains(lower) ||
      lower.startsWith('proxy-') && lower != 'proxy-authorization' ||
      lower.startsWith('sec-');
}

/// Encodes a JSON value as base64url without padding, safe in a header.
String encodeHeaderJson(Object value) =>
    base64Url.encode(utf8.encode(jsonEncode(value))).replaceAll('=', '');

/// Decodes [encodeHeaderJson]. Throws [FormatException] on bad input.
Object? decodeHeaderJson(String raw) {
  final String padded = raw.padRight((raw.length + 3) ~/ 4 * 4, '=');
  return jsonDecode(utf8.decode(base64Url.decode(padded)));
}

/// Splits [headers] into those sent as-is and those relayed.
({Map<String, String> plain, Map<String, String> relayed}) splitHeaders(
  Map<String, String> headers,
) {
  final Map<String, String> plain = <String, String>{};
  final Map<String, String> relayed = <String, String>{};
  headers.forEach((String name, String value) {
    if (isRelayedRequestHeader(name)) {
      relayed[name.toLowerCase()] = value;
    } else {
      plain[name] = value;
    }
  });
  return (plain: plain, relayed: relayed);
}

/// Reads [GatewayProtocol.fwdHeaders] back into a map. Unknown or
/// malformed content yields an empty map; only names that really are
/// relayed are accepted, so the field cannot smuggle `x-atrium-*` or hop
/// headers.
Map<String, String> readRelayedHeaders(String? raw) {
  if (raw == null || raw.isEmpty) return const <String, String>{};
  final Object? decoded;
  try {
    decoded = decodeHeaderJson(raw);
  } on FormatException {
    return const <String, String>{};
  }
  if (decoded is! Map) return const <String, String>{};
  final Map<String, String> out = <String, String>{};
  decoded.forEach((Object? k, Object? v) {
    if (k is String && v is String && isRelayedRequestHeader(k)) {
      out[k.toLowerCase()] = v;
    }
  });
  return out;
}

/// Normalised origin (`scheme://host:port`, lower case, explicit port) of
/// [uri], or null when it has no host or is not http(s).
String? originOf(Uri uri) {
  final String scheme = uri.scheme.toLowerCase();
  if ((scheme != 'http' && scheme != 'https') || uri.host.isEmpty) {
    return null;
  }
  return '$scheme://${uri.host.toLowerCase()}:${uri.port}';
}
