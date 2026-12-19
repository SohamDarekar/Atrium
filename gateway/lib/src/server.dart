import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:shelf/shelf.dart';
import 'package:shelf_router/shelf_router.dart';

import 'auth.dart';
import 'config.dart';
import 'crypto_box.dart';
import 'font_proxy.dart';
import 'forwarder.dart';
import 'instances.dart';
import 'net_policy.dart';
import 'rate_limit.dart';
import 'resolver.dart';
import 'share_inbox.dart';
import 'static_site.dart';
import 'store.dart';
import 'upstream.dart';
import 'webauthn.dart';

/// The gateway's version, reported by `/gw/health`.
const String gatewayVersion = '0.1.0';

/// Everything the gateway is made of, wired together. Tests build one with
/// fakes; `bin/atrium_gateway.dart` builds the real one.
class Gateway {
  Gateway(
    this.config, {
    void Function(String line)? log,
    Future<List<InternetAddress>> Function(String host)? lookup,
    DateTime Function()? clock,
    int authBurst = 10,
    SecurityContext Function()? upstreamTrustRoots,
  })  : _log = log ?? _stdoutLog,
        _clock = clock,
        _authLimit = RateLimiter(capacity: authBurst.toDouble(), refillPerSecond: 0.2) {
    store = JsonStore(config.dataDir, DataBox(config.dataKey));
    registry = InstanceRegistry(store);
    vault = CertificateVault(store);
    clients = UpstreamClients(
      registry,
      vault,
      overrides: config.upstreamOverrides,
      trustRoots: upstreamTrustRoots,
    );
    auth = AuthService(
      store: store,
      verifier: WebAuthnVerifier(rpId: config.rpId, origin: config.origin),
      envSetupToken: config.setupToken,
      clock: clock,
      log: _log,
    );
    resolver = GatewayResolver(registry: registry, clients: clients, clock: clock);
    forwarder = Forwarder(
      registry: registry,
      clients: clients,
      gatewayHost: config.publicUrl.host,
      maxUploadBytes: config.maxUploadBytes,
      maxDownloadBytes: config.maxDownloadBytes,
      extraPublicHosts: config.extraPublicHosts,
      lookup: lookup,
      log: (String m, String? id, String host, int status, int ms) =>
          _log('fwd $m ${id ?? '-'} $host $status ${ms}ms'),
    );
  }

  final GatewayConfig config;
  final void Function(String) _log;
  final DateTime Function()? _clock;

  late final JsonStore store;
  late final InstanceRegistry registry;
  late final CertificateVault vault;
  late final UpstreamClients clients;
  late final AuthService auth;
  late final GatewayResolver resolver;
  late final Forwarder forwarder;

  /// Sign-in endpoints: 10 at once, then one every 5 seconds per address.
  final RateLimiter _authLimit;
  final RateLimiter _apiLimit = RateLimiter(capacity: 400, refillPerSecond: 60);
  final RateLimiter _fontLimit = RateLimiter(capacity: 60, refillPerSecond: 2);
  final RateLimiter _shareLimit = RateLimiter(capacity: 20, refillPerSecond: 0.2);
  late final ShareInbox shares = ShareInbox(store, clock: _clock);

  static void _stdoutLog(String line) =>
      stdout.writeln('${DateTime.now().toUtc().toIso8601String()} $line');

  /// The full handler: security headers, client filtering, API, app.
  Handler get handler {
    final Router api = Router()
      ..get('/gw/health', _health)
      ..post('/gw/auth/setup', _limited(_authLimit, _sameOrigin(_setup)))
      ..post('/gw/auth/register/options',
          _limited(_authLimit, _sameOrigin(_registerOptions)),)
      ..post('/gw/auth/register/verify',
          _limited(_authLimit, _sameOrigin(_registerVerify)),)
      ..post('/gw/auth/login/options',
          _limited(_authLimit, _sameOrigin(_loginOptions)),)
      ..post('/gw/auth/login/verify',
          _limited(_authLimit, _sameOrigin(_loginVerify)),)
      ..get('/gw/auth/session', _session)
      ..post('/gw/auth/logout', _authed(_logout))
      ..get('/gw/auth/devices', _authed(_devices, csrf: false))
      ..delete(
        '/gw/auth/devices/<id>',
        (Request r, String id) =>
            _authed((Request inner) => _revoke(inner, id))(r),
      )
      ..post('/gw/auth/enrol-code', _authed(_enrolCode))
      ..get('/gw/instances', _authed(_listInstances, csrf: false))
      ..put('/gw/instances', _authed(_putInstances))
      ..post('/gw/resolve', _authed(_resolve))
      ..get('/gw/certs', _authed(_certInfo, csrf: false))
      ..put('/gw/certs', _authed(_certPut))
      ..delete('/gw/certs', _authed(_certDelete))
      ..all('/gw/fwd', _limited(_apiLimit, _authed(forwarder.handle)))
      // The iOS Shortcut: a share token, no session (see ShareInbox).
      ..post('/gw/share', _limited(_shareLimit, _shareAdd))
      ..post('/gw/share/take', _authed(_shareTake))
      ..get('/gw/share/tokens', _authed(_shareTokens, csrf: false))
      ..post('/gw/share/tokens', _authed(_shareTokenCreate))
      ..delete(
        '/gw/share/tokens/<id>',
        (Request r, String id) =>
            _authed((Request inner) => _shareTokenRevoke(id))(r),
      )
      ..all('/gw/<rest|.*>', (Request _) => _json(404, <String, String>{'error': 'not-found'}));

    final Handler site = staticSite(config.webRoot);
    final FontProxy fonts = FontProxy(
      webRoot: config.webRoot,
      cacheDir: '${config.dataDir}/fontcache',
      enabled: config.fontProxy,
    );
    final Handler fontHandler = _limited(
      _fontLimit,
      (Request r) => fonts.handle(r, r.url.path.substring('fonts/gstatic/'.length)),
    );
    return const Pipeline()
        .addMiddleware(securityHeadersMiddleware())
        .addMiddleware(_clientFilter())
        .addHandler((Request r) {
      if (r.url.path == 'gw' || r.url.path.startsWith('gw/')) return api.call(r);
      if (r.url.path.startsWith('fonts/gstatic/')) return fontHandler(r);
      return site(r);
    });
  }

  // --- client address ---------------------------------------------------

  /// The client's address: the socket peer, or the right-most untrusted
  /// `X-Forwarded-For` entry when the peer is a trusted proxy.
  InternetAddress? clientAddress(Request r) {
    final Object? info = r.context['shelf.io.connection_info'];
    if (info is! HttpConnectionInfo) return null;
    InternetAddress addr = info.remoteAddress;
    if (!inAny(addr, config.trustedProxies)) return addr;
    final String? xff = r.headers['x-forwarded-for'];
    if (xff == null) return addr;
    for (final String hop in xff.split(',').reversed) {
      final InternetAddress? a = InternetAddress.tryParse(hop.trim());
      if (a == null) break;
      addr = a;
      if (!inAny(a, config.trustedProxies)) break;
    }
    return addr;
  }

  bool _fromTrustedProxy(Request r) {
    final Object? info = r.context['shelf.io.connection_info'];
    return info is HttpConnectionInfo &&
        inAny(info.remoteAddress, config.trustedProxies);
  }

  Middleware _clientFilter() => (Handler inner) => (Request r) {
        if (config.allowedCidrs.isNotEmpty) {
          final InternetAddress? a = clientAddress(r);
          if (a == null || !inAny(a, config.allowedCidrs)) {
            return Response.forbidden('Forbidden');
          }
        }
        return inner(r);
      };

  Handler _limited(RateLimiter limiter, Handler inner) => (Request r) {
        final String key = clientAddress(r)?.address ?? 'unknown';
        if (!limiter.allow(key)) {
          return Response(
            429,
            body: GatewayError.rateLimited,
            headers: <String, String>{
              GatewayProtocol.error: GatewayError.rateLimited,
              'retry-after': '10',
            },
          );
        }
        return inner(r);
      };

  /// Unauthenticated state-changing calls must come from the app's own
  /// page: a matching `Origin`, and `Sec-Fetch-Site` when sent.
  Handler _sameOrigin(Handler inner) => (Request r) {
        final String? origin = r.headers['origin'];
        final String? site = r.headers['sec-fetch-site'];
        if (origin != config.origin ||
            (site != null && site != 'same-origin')) {
          return _json(403, <String, String>{'error': GatewayError.csrf},
              error: GatewayError.csrf,);
        }
        return inner(r);
      };

  // --- sessions ---------------------------------------------------------

  String? _cookie(Request r, String name) {
    final String? all = r.headers['cookie'];
    if (all == null) return null;
    for (final String part in all.split(';')) {
      final int eq = part.indexOf('=');
      if (eq > 0 && part.substring(0, eq).trim() == name) {
        return part.substring(eq + 1).trim();
      }
    }
    return null;
  }

  Session? _sessionOf(Request r) =>
      auth.sessionFor(_cookie(r, GatewayProtocol.sessionCookie));

  Handler _authed(Handler inner, {bool csrf = true}) => (Request r) async {
        final Session? s = _sessionOf(r);
        if (s == null) {
          return _json(401, <String, String>{'error': GatewayError.unauthenticated},
              error: GatewayError.unauthenticated,);
        }
        if (csrf) {
          final String? given = r.headers[GatewayProtocol.csrfHeader];
          final String? site = r.headers['sec-fetch-site'];
          if (given == null ||
              !constantTimeEquals(given, s.csrf) ||
              (site != null && site != 'same-origin')) {
            return _json(403, <String, String>{'error': GatewayError.csrf},
                error: GatewayError.csrf,);
          }
        }
        return inner(r.change(context: <String, Object>{'atrium.session': s}));
      };

  Map<String, String> _cookieHeaders(IssuedSession issued) {
    final int maxAge = issued.session.mode.absolute.inSeconds;
    return <String, String>{
      'set-cookie': '${GatewayProtocol.sessionCookie}=${issued.token}; Path=/; '
          'Secure; HttpOnly; SameSite=Strict; Max-Age=$maxAge',
    };
  }

  Response _signedIn(IssuedSession issued) {
    final int maxAge = issued.session.mode.absolute.inSeconds;
    return Response(
      200,
      body: jsonEncode(<String, Object>{
        'ok': true,
        'mode': issued.session.mode.name,
        'csrf': issued.session.csrf,
      }),
      headers: <String, Object>{
        'content-type': 'application/json',
        'cache-control': 'no-store',
        'set-cookie': <String>[
          _cookieHeaders(issued)['set-cookie']!,
          '${GatewayProtocol.csrfCookie}=${issued.session.csrf}; Path=/; '
              'Secure; SameSite=Strict; Max-Age=$maxAge',
        ],
      },
    );
  }

  // --- handlers ---------------------------------------------------------

  Response _health(Request r) => _json(200, <String, Object>{
        'ok': true,
        'version': gatewayVersion,
        'enrolled': auth.hasDevices,
        'proxyAuth': config.trustedProxyAuthHeader != null,
      });

  Future<Response> _setup(Request r) async {
    final Map<String, dynamic> body = await _body(r);
    try {
      return _json(200, <String, String>{
        'ticket': auth.redeemCode('${body['code'] ?? ''}'),
      });
    } on AuthException catch (e) {
      return _authError(e);
    }
  }

  Future<Response> _registerOptions(Request r) async {
    final Map<String, dynamic> body = await _body(r);
    try {
      return _json(200, auth.registrationOptions(
        ticket: '${body['ticket'] ?? ''}',
        deviceName: '${body['deviceName'] ?? ''}',
      ),);
    } on AuthException catch (e) {
      return _authError(e);
    }
  }

  Future<Response> _registerVerify(Request r) async {
    final Map<String, dynamic> b = await _body(r);
    try {
      return _signedIn(auth.completeRegistration(
        ticket: '${b['ticket'] ?? ''}',
        challenge: '${b['challenge'] ?? ''}',
        clientDataJson: '${b['clientDataJSON'] ?? ''}',
        attestationObject: '${b['attestationObject'] ?? ''}',
        deviceName: '${b['deviceName'] ?? ''}',
        mode: b['persist'] == true ? SessionMode.long : SessionMode.short,
      ),);
    } on AuthException catch (e) {
      return _authError(e);
    }
  }

  Response _loginOptions(Request r) {
    try {
      return _json(200, auth.loginOptions());
    } on AuthException catch (e) {
      return _authError(e);
    }
  }

  Future<Response> _loginVerify(Request r) async {
    final Map<String, dynamic> b = await _body(r);
    try {
      return _signedIn(auth.completeLogin(
        challenge: '${b['challenge'] ?? ''}',
        credentialId: '${b['id'] ?? ''}',
        clientDataJson: '${b['clientDataJSON'] ?? ''}',
        authenticatorData: '${b['authenticatorData'] ?? ''}',
        signature: '${b['signature'] ?? ''}',
        mode: b['persist'] == true ? SessionMode.long : SessionMode.short,
      ),);
    } on AuthException catch (e) {
      _log('login refused: ${e.code}');
      return _authError(e);
    }
  }

  /// The current session, or a new one vouched for by a trusted proxy.
  Response _session(Request r) {
    final Session? s = _sessionOf(r);
    if (s != null) {
      return _json(200, <String, Object>{
        'ok': true,
        'mode': s.mode.name,
        'device': s.deviceId,
      });
    }
    final String? header = config.trustedProxyAuthHeader;
    final String? identity = header == null ? null : r.headers[header];
    if (identity != null && identity.isNotEmpty && _fromTrustedProxy(r)) {
      return _signedIn(auth.proxySession(identity));
    }
    return _json(401, <String, String>{'error': GatewayError.unauthenticated},
        error: GatewayError.unauthenticated,);
  }

  Response _logout(Request r) {
    auth.logout(_cookie(r, GatewayProtocol.sessionCookie));
    return Response(200, body: '{"ok":true}', headers: <String, Object>{
      'content-type': 'application/json',
      'set-cookie': <String>[
        '${GatewayProtocol.sessionCookie}=; Path=/; Secure; HttpOnly; SameSite=Strict; Max-Age=0',
        '${GatewayProtocol.csrfCookie}=; Path=/; Secure; SameSite=Strict; Max-Age=0',
      ],
    },);
  }

  Response _devices(Request r) {
    final Session s = r.context['atrium.session']! as Session;
    return _json(200, <String, Object>{
      'current': s.deviceId,
      'devices': auth.devices(),
    });
  }

  Response _revoke(Request r, String id) {
    try {
      auth.revoke(id);
      return _json(200, <String, bool>{'ok': true});
    } on AuthException catch (e) {
      return _authError(e);
    }
  }

  Future<Response> _shareAdd(Request r) async {
    final String? auth = r.headers['authorization'];
    final String? token = auth != null && auth.toLowerCase().startsWith('bearer ')
        ? auth.substring(7).trim()
        : null;
    if (!shares.tokenValid(token)) {
      _log('share refused: bad token');
      return _json(401, <String, String>{'error': 'unauthenticated'});
    }
    final Map<String, dynamic> body;
    final String type = r.headers['content-type'] ?? '';
    if (type.startsWith('text/plain')) {
      final String text = await r.readAsString();
      body = <String, dynamic>{'text': text.length > 16 * 1024 ? '' : text};
    } else {
      body = await _body(r, max: ShareInbox.maxBytes * 4 ~/ 3 + 4096);
    }
    try {
      shares.add(body);
    } on ShareException catch (e) {
      return _json(e.status, <String, String>{'error': e.code});
    }
    _log('share received');
    return _json(200, <String, bool>{'ok': true});
  }

  Response _shareTake(Request r) =>
      _json(200, <String, Object>{'items': shares.take()});

  Response _shareTokens(Request r) =>
      _json(200, <String, Object>{'tokens': shares.tokens()});

  Future<Response> _shareTokenCreate(Request r) async {
    final Map<String, dynamic> b = await _body(r);
    try {
      final ({String id, String token}) t =
          shares.createToken('${b['name'] ?? ''}');
      _log('share token created');
      return _json(200, <String, String>{'id': t.id, 'token': t.token});
    } on ShareException catch (e) {
      return _json(e.status, <String, String>{'error': e.code});
    }
  }

  Response _shareTokenRevoke(String id) {
    try {
      shares.revokeToken(id);
    } on ShareException catch (e) {
      return _json(e.status, <String, String>{'error': e.code});
    }
    _log('share token revoked');
    return _json(200, <String, bool>{'ok': true});
  }

  Response _enrolCode(Request r) =>
      _json(200, <String, String>{'code': auth.newEnrolmentCode()});

  Response _listInstances(Request r) => _json(200, <String, Object>{
        'instances': <Map<String, Object>>[
          for (final GatewayInstance i in registry.all)
            <String, Object>{'id': i.id, 'name': i.name, 'kind': i.kind},
        ],
      });

  Future<Response> _putInstances(Request r) async {
    final Map<String, dynamic> b = await _body(r, max: 512 * 1024);
    final Object? list = b['instances'];
    if (list is! List) return _json(400, <String, String>{'error': 'bad-request'});
    final List<GatewayInstance> items = <GatewayInstance>[];
    try {
      for (final Object? v in list) {
        items.add(GatewayInstance.fromJson((v! as Map).cast<String, dynamic>()));
      }
      registry.replace(items);
    } on Object {
      return _json(400, <String, String>{'error': 'bad-request'});
    }
    for (final GatewayInstance i in items) {
      resolver.invalidate(i.id);
    }
    return _json(200, <String, int>{'count': items.length});
  }

  Future<Response> _resolve(Request r) async {
    final Map<String, dynamic> b = await _body(r);
    final GatewayInstance? i = registry.byId('${b['instanceId'] ?? ''}');
    if (i == null) return _json(404, <String, String>{'error': 'unknown-instance'});
    if (b['invalidate'] == true) resolver.invalidate(i.id);
    final ({Uri? url, bool local}) res = await resolver.resolve(i);
    return _json(200, <String, Object?>{
      'url': res.url?.toString(),
      'resolved': res.local ? 'local' : 'external',
    });
  }

  Response _certInfo(Request r) => _json(200, vault.describe());

  Future<Response> _certPut(Request r) async {
    final Map<String, dynamic> b = await _body(r, max: 1024 * 1024);
    try {
      vault.save(
        base64.decode('${b['bytes'] ?? ''}'),
        '${b['password'] ?? ''}',
        '${b['fileName'] ?? 'certificate.p12'}',
      );
    } on FormatException {
      return _json(400, <String, String>{'error': 'wrongPasswordOrFormat'});
    }
    _log('client certificate imported');
    return _json(200, vault.describe());
  }

  Response _certDelete(Request r) {
    vault.remove();
    _log('client certificate removed');
    return _json(200, vault.describe());
  }

  // --- helpers ----------------------------------------------------------

  static Future<Map<String, dynamic>> _body(Request r, {int max = 64 * 1024}) async {
    final BytesBuilder b = BytesBuilder(copy: false);
    await for (final List<int> chunk in r.read()) {
      b.add(chunk);
      if (b.length > max) return <String, dynamic>{};
    }
    try {
      final Object? j = jsonDecode(utf8.decode(b.takeBytes()));
      return j is Map ? j.cast<String, dynamic>() : <String, dynamic>{};
    } on FormatException {
      return <String, dynamic>{};
    }
  }

  static Response _authError(AuthException e) =>
      _json(e.status, <String, String>{'error': e.code},
          error: e.status == 401 ? GatewayError.unauthenticated : null,);

  static Response _json(int status, Object body, {String? error}) => Response(
        status,
        body: jsonEncode(body),
        headers: <String, String>{
          'content-type': 'application/json',
          'cache-control': 'no-store',
          if (error != null) GatewayProtocol.error: error,
        },
      );
}
