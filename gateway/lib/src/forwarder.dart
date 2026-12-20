import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:shelf/shelf.dart';

import 'instances.dart';
import 'net_policy.dart';
import 'overrides.dart';
import 'upstream.dart';

/// Hosts the app talks to that are not one of the user's instances: TMDB /
/// TheTVDB / fanart.tv artwork (Seerr, Radarr, Sonarr posters), the update
/// check, and Letterboxd links shared to Atrium. Plex is not used in this
/// deployment, so plex.tv is not listed (add it with ATRIUM_PUBLIC_HOSTS). Reached without any instance credential or
/// custom header, over https, at public addresses only.
const Set<String> defaultPublicHosts = <String>{
  'image.tmdb.org',
  'artworks.thetvdb.com',
  'assets.fanart.tv',
  'api.github.com',
  'boxd.it',
  'letterboxd.com',
};

/// Request headers that describe the hop to the gateway, never forwarded.
const Set<String> _hopRequest = <String>{
  'connection',
  'keep-alive',
  'transfer-encoding',
  'te',
  'trailer',
  'upgrade',
  'host',
  'content-length',
  'cookie', // the gateway's own cookies; upstream ones ride the relay
  'origin',
  'referer',
  'user-agent',
  'accept-encoding',
  'forwarded',
  'x-forwarded-for',
  'x-forwarded-host',
  'x-forwarded-proto',
  'x-forwarded-port',
  'x-forwarded-server',
  'x-real-ip',
  'cf-connecting-ip',
  'priority',
};

/// Response headers that must not reach the gateway's own origin, or that
/// describe the upstream hop. `set-cookie` is relayed instead; HSTS,
/// Clear-Site-Data and Alt-Svc would act on the gateway's origin.
const Set<String> _dropResponse = <String>{
  'connection',
  'keep-alive',
  'transfer-encoding',
  'trailer',
  'upgrade',
  'content-length',
  'content-encoding',
  'set-cookie',
  'set-cookie2',
  'strict-transport-security',
  'clear-site-data',
  'alt-svc',
  'public-key-pins',
  'expect-ct',
  'content-security-policy',
  'content-security-policy-report-only',
  'access-control-allow-origin',
  'access-control-allow-credentials',
  'access-control-allow-headers',
  'access-control-allow-methods',
  'access-control-expose-headers',
  'location',
  'www-authenticate',
  'refresh',
  'server-timing',
};

/// One line per forward, with nothing secret in it.
typedef ForwardLog = void Function(
  String method,
  String? instanceId,
  String host,
  int status,
  int ms,
);

/// `/gw/fwd`: re-issues the browser's request upstream. See docs/PWA.md 2.1.
class Forwarder {
  Forwarder({
    required this.registry,
    required this.clients,
    required this.gatewayHost,
    required this.maxUploadBytes,
    required this.maxDownloadBytes,
    Set<String> extraPublicHosts = const <String>{},
    Future<List<InternetAddress>> Function(String host)? lookup,
    this.log,
  })  : publicHosts = <String>{...defaultPublicHosts, ...extraPublicHosts},
        _lookup = lookup ?? InternetAddress.lookup;

  final InstanceRegistry registry;
  final UpstreamClients clients;
  final String gatewayHost;
  final int maxUploadBytes;
  final int maxDownloadBytes;
  final Set<String> publicHosts;
  final Future<List<InternetAddress>> Function(String host) _lookup;
  final ForwardLog? log;

  static Response _fail(int status, String code) => Response(
        status,
        body: code,
        headers: <String, String>{
          GatewayProtocol.error: code,
          'content-type': 'text/plain',
          'cache-control': 'no-store',
        },
      );

  Future<Response> handle(Request request) async {
    final Stopwatch sw = Stopwatch()..start();
    final String? rawTarget = request.headers[GatewayProtocol.target];
    final Uri? target = rawTarget == null ? null : Uri.tryParse(rawTarget);
    if (target == null || originOf(target) == null || target.userInfo.isNotEmpty) {
      return _fail(400, GatewayError.badRequest);
    }
    final String host = target.host.toLowerCase();

    final InstanceMatch? match = registry.match(target);
    final bool public = match == null;
    if (public && !(target.scheme == 'https' && publicHosts.contains(host))) {
      return _fail(403, GatewayError.forbiddenTarget);
    }
    if (host == gatewayHost.toLowerCase()) {
      return _fail(403, GatewayError.forbiddenTarget);
    }
    final String? refusal = await _checkAddresses(target, public: public);
    if (refusal != null) return _fail(403, refusal);

    final int? declared = int.tryParse(request.headers['content-length'] ?? '');
    if (declared != null && declared > maxUploadBytes) {
      return _fail(413, GatewayError.tooLarge);
    }
    final Uint8List body;
    try {
      body = await _readCapped(request.read(), maxUploadBytes);
    } on _TooLarge {
      return _fail(413, GatewayError.tooLarge);
    }

    final Map<String, String> headers = _upstreamHeaders(request, public: public, host: host);
    final bool follow = request.headers[GatewayProtocol.follow] != '0';
    final int maxHops =
        (int.tryParse(request.headers[GatewayProtocol.maxRedirects] ?? '') ?? 5)
            .clamp(0, 10);
    final int timeoutMs =
        (int.tryParse(request.headers[GatewayProtocol.timeoutMs] ?? '') ?? 10000)
            .clamp(500, 60000);

    final HttpClient client = clients.forInstance(match?.instance);

    String method = request.method.toUpperCase();
    Uri current = target;
    Uint8List? sendBody = body;
    int hops = 0;
    try {
      while (true) {
        final HttpClientRequest up = await client
            .openUrl(method, current)
            .timeout(Duration(milliseconds: timeoutMs));
        up.followRedirects = false;
        headers.forEach(
          (String k, String v) => up.headers.set(k, v, preserveHeaderCase: true),
        );
        if (sendBody != null && sendBody.isNotEmpty) {
          up.contentLength = sendBody.length;
          up.add(sendBody);
        } else if (method != 'GET' && method != 'HEAD') {
          up.contentLength = 0;
        }
        final HttpClientResponse res =
            await up.close().timeout(const Duration(seconds: 120));
        final String? location = res.headers.value('location');
        final bool redirect =
            res.statusCode >= 300 && res.statusCode < 400 && location != null;
        if (redirect && follow && hops < maxHops) {
          final Uri next = current.resolve(location);
          // Same scheme, host and port only: the rule of
          // SameHostRedirectInterceptor, applied to every forward so a
          // redirect can never walk the gateway to an address nobody
          // registered. Public requests carry none of the user's headers,
          // so they may also move between allow-listed public hosts (a
          // boxd.it short link to letterboxd.com), each hop checked again.
          final String nextHost = next.host.toLowerCase();
          final bool publicHop = public &&
              next.scheme == 'https' &&
              publicHosts.contains(nextHost) &&
              nextHost != gatewayHost.toLowerCase() &&
              await _checkAddresses(next, public: true) == null;
          if (originOf(next) == originOf(current) || publicHop) {
            await res.drain<void>();
            final int s = res.statusCode;
            final bool toGet = (s == 303 && method != 'HEAD') ||
                ((s == 301 || s == 302) && method == 'POST');
            if (toGet) {
              method = 'GET';
              sendBody = null;
              headers.removeWhere((String k, _) => k.toLowerCase() == 'content-type');
            }
            current = next;
            hops++;
            continue;
          }
        }
        final Response out = _relayResponse(res, match: match);
        log?.call(request.method, match?.instance.id, host, res.statusCode,
            sw.elapsedMilliseconds,);
        return out;
      }
    } on TimeoutException {
      log?.call(request.method, match?.instance.id, host, 504, sw.elapsedMilliseconds);
      return _fail(504, GatewayError.timeout);
    } on HandshakeException {
      log?.call(request.method, match?.instance.id, host, 502, sw.elapsedMilliseconds);
      return _fail(502, GatewayError.tls);
    } on TlsException {
      log?.call(request.method, match?.instance.id, host, 502, sw.elapsedMilliseconds);
      return _fail(502, GatewayError.tls);
    } on SocketException catch (e) {
      final bool timedOut = e.message.toLowerCase().contains('timed out');
      log?.call(request.method, match?.instance.id, host, timedOut ? 504 : 502,
          sw.elapsedMilliseconds,);
      return timedOut
          ? _fail(504, GatewayError.timeout)
          : _fail(502, GatewayError.connect);
    } on HttpException {
      log?.call(request.method, match?.instance.id, host, 502, sw.elapsedMilliseconds);
      return _fail(502, GatewayError.connect);
    }
  }

  /// Null when [target]'s addresses may be reached, else the error code.
  Future<String?> _checkAddresses(Uri target, {required bool public}) async {
    // Overrides apply to registered instances only; public hosts always
    // connect as DNS says and must resolve to public addresses.
    final UpstreamTarget? via =
        public ? null : clients.overrides.targetFor(target.host);
    if (via != null) return _checkOverride(target, via);
    final InternetAddress? literal = InternetAddress.tryParse(target.host);
    final List<InternetAddress> addrs;
    if (literal != null) {
      addrs = <InternetAddress>[literal];
    } else {
      try {
        addrs = await _lookup(target.host).timeout(const Duration(seconds: 5));
      } on Object {
        return GatewayError.connect;
      }
    }
    if (addrs.isEmpty) return GatewayError.connect;
    for (final InternetAddress a in addrs) {
      if (public && !isPublicAddress(a)) return GatewayError.forbiddenTarget;
      // Link-local and cloud metadata only when the instance names that
      // literal address itself; a hostname that resolves there is refused.
      if (!public && isLinkLocalOrMetadata(a) && literal == null) {
        return GatewayError.forbiddenTarget;
      }
    }
    return null;
  }

  /// For a registered instance whose name an override sends elsewhere.
  ///
  /// The name need not resolve here (a Tailscale name inside a container
  /// does not); when it does, a link-local or metadata answer is still
  /// refused, as without the override. The socket goes to [via], so that
  /// is what must not be link-local or metadata.
  Future<String?> _checkOverride(Uri target, UpstreamTarget via) async {
    if (InternetAddress.tryParse(target.host) == null) {
      List<InternetAddress> named = const <InternetAddress>[];
      try {
        named = await _lookup(target.host).timeout(const Duration(seconds: 5));
      } on Object {
        // Unresolvable here: the override says where to connect.
      }
      if (named.any(isLinkLocalOrMetadata)) return GatewayError.forbiddenTarget;
    }
    final InternetAddress? literal = InternetAddress.tryParse(via.host);
    final List<InternetAddress> addrs;
    if (literal != null) {
      addrs = <InternetAddress>[literal];
    } else {
      try {
        addrs = await _lookup(via.host).timeout(const Duration(seconds: 5));
      } on Object {
        return GatewayError.connect;
      }
    }
    if (addrs.isEmpty) return GatewayError.connect;
    if (addrs.any(isLinkLocalOrMetadata)) return GatewayError.forbiddenTarget;
    return null;
  }

  Map<String, String> _upstreamHeaders(
    Request request, {
    required bool public,
    required String host,
  }) {
    final Map<String, String> out = <String, String>{};
    if (public) {
      // Nothing of the user's: only what the public API needs.
      final bool plex = host.endsWith('plex.tv');
      request.headers.forEach((String k, String v) {
        final String l = k.toLowerCase();
        if (l == 'accept' ||
            l == 'accept-language' ||
            l == 'content-type' ||
            (plex && l.startsWith('x-plex-'))) {
          out[k] = v;
        }
      });
      return out;
    }
    request.headers.forEach((String k, String v) {
      final String l = k.toLowerCase();
      if (_hopRequest.contains(l) || l.startsWith('x-atrium-') || l.startsWith('sec-')) {
        return;
      }
      out[k] = v;
    });
    readRelayedHeaders(request.headers[GatewayProtocol.fwdHeaders])
        .forEach((String k, String v) {
      if (k == 'host' || k == 'accept-encoding') return;
      out[k] = v;
    });
    return out;
  }

  Response _relayResponse(HttpClientResponse res, {InstanceMatch? match}) {
    final Map<String, Object> headers = <String, Object>{};
    final List<String> cookies = <String>[];
    res.headers.forEach((String name, List<String> values) {
      final String l = name.toLowerCase();
      if (l == 'set-cookie') cookies.addAll(values);
      if (_dropResponse.contains(l)) return;
      headers[l] = values.length == 1 ? values.single : values;
    });
    final String? location = res.headers.value('location');
    final List<String>? challenge = res.headers['www-authenticate'];
    int status = res.statusCode;
    // The browser would follow a 3xx itself (to a LAN address it cannot
    // reach) and pop its own dialog on a 401 challenge, so both are
    // wrapped and the adapter unwraps them.
    final bool wrap = (status >= 300 && status < 400) ||
        (challenge != null && challenge.isNotEmpty) ||
        status == 407;
    if (wrap) {
      headers[GatewayProtocol.status] = '$status';
      status = GatewayProtocol.wrappedStatus;
    }
    if (location != null) headers[GatewayProtocol.location] = location;
    if (challenge != null && challenge.isNotEmpty) {
      headers[GatewayProtocol.wwwAuthenticate] = challenge.join(', ');
    }
    if (cookies.isNotEmpty) {
      headers[GatewayProtocol.setCookie] = encodeHeaderJson(cookies);
    }
    headers[GatewayProtocol.resolved] = match == null
        ? 'public'
        : (match.viaLocal ? 'local' : 'external');
    headers['x-content-type-options'] = 'nosniff';
    headers.putIfAbsent('cache-control', () => 'no-store');
    return Response(
      status,
      body: _capStream(res, maxDownloadBytes),
      headers: headers,
    );
  }
}

class _TooLarge implements Exception {}

Future<Uint8List> _readCapped(Stream<List<int>> s, int max) async {
  final BytesBuilder b = BytesBuilder(copy: false);
  await for (final List<int> chunk in s) {
    b.add(chunk);
    if (b.length > max) throw _TooLarge();
  }
  return b.takeBytes();
}

/// Passes [s] through, ending it with an error past [max] bytes.
Stream<List<int>> _capStream(Stream<List<int>> s, int max) async* {
  int seen = 0;
  await for (final List<int> chunk in s) {
    seen += chunk.length;
    if (seen > max) {
      throw const HttpException('response over the gateway size limit');
    }
    yield chunk;
  }
}
