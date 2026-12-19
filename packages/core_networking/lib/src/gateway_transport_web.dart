import 'dart:async';
import 'dart:typed_data';

import 'package:core_models/core_models.dart';
import 'package:dio/dio.dart';
import 'package:dio_web_adapter/dio_web_adapter.dart';
import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:web/web.dart' as web;

import 'client_certificate.dart';
import 'gateway_allow_list_web.dart';
import 'gateway_certificate_store_web.dart';
import 'gateway_codec.dart';
import 'relay_cookie_jar.dart';

/// Whether HTTP goes through the Atrium Gateway (web build only).
const bool usesGateway = true;

/// Installs [GatewayHttpClientAdapter] on [dio]. Idempotent.
void routeThroughGateway(Dio dio) {
  if (dio.httpClientAdapter is GatewayHttpClientAdapter) return;
  dio.httpClientAdapter = GatewayHttpClientAdapter();
}

/// Notified when the gateway answers that the session is gone, so the app
/// can show the lock screen and sign in again with the passkey.
final StreamController<void> gatewayUnauthenticated =
    StreamController<void>.broadcast();

/// The browser's stand-in for dart:io's `HttpClient`.
///
/// Sends every request to `/gw/fwd` on the page's own origin with the real
/// target in headers (see `gateway_protocol`), then restores the upstream's
/// status, Location, WWW-Authenticate and Set-Cookie before Dio's
/// interceptors run, so Transmission's 409 handshake sees the real 409 and
/// code reading `set-cookie` sees it. Session cookies are kept by the
/// adapter itself in a [RelayCookieJar] (one per client, as each client has
/// its own jar on Android), because `cookie_jar` stores nothing under
/// dart2js.
///
/// Requests to the page's own origin (the gateway's own API) pass through
/// untouched.
class GatewayHttpClientAdapter implements HttpClientAdapter {
  GatewayHttpClientAdapter({HttpClientAdapter? inner})
      : _inner = inner ?? BrowserHttpClientAdapter();

  final HttpClientAdapter _inner;
  final RelayCookieJar _jar = RelayCookieJar();

  static String get _origin => web.window.location.origin;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    final Uri target = options.uri;
    if (target.hasScheme && '${target.scheme}://${target.authority}' == _origin) {
      return _inner.fetch(options, requestStream, cancelFuture);
    }
    // Dio's own `cookie` header (from code that sets one itself), plus this
    // client's session cookies.
    String? callerCookie;
    options.headers.removeWhere((String k, dynamic v) {
      if (k.toLowerCase() != 'cookie') return false;
      if (v != null && '$v'.isNotEmpty) callerCookie = '$v';
      return true;
    });
    final String? cookie = _jar.merge(target, callerCookie);
    final RequestOptions withCookies =
        cookie == null ? options : (options.copyWith()..headers['cookie'] = cookie);
    final RequestOptions viaGateway = toGatewayRequest(
      withCookies,
      gatewayOrigin: _origin,
      csrfToken: readCsrfCookie(),
    );
    final ResponseBody raw =
        await _inner.fetch(viaGateway, requestStream, cancelFuture);
    try {
      final ResponseBody body = fromGatewayResponse(raw);
      final List<String>? set = body.headers['set-cookie'];
      if (set != null && set.isNotEmpty) {
        // The gateway followed any same-origin redirects itself; cookies
        // from them belong to the same origin and paths under it.
        _jar.save(target, set);
      }
      return body;
    } on GatewayFailure catch (failure) {
      if (failure.code == GatewayError.unauthenticated) {
        gatewayUnauthenticated.add(null);
      }
      throw gatewayFailureToDio(failure, options);
    }
  }

  @override
  void close({bool force = false}) => _inner.close(force: force);
}

/// The CSRF token the gateway set in its readable cookie, or null.
String? readCsrfCookie() {
  final String all = web.document.cookie;
  for (final String part in all.split(';')) {
    final int eq = part.indexOf('=');
    if (eq < 0) continue;
    if (part.substring(0, eq).trim() == GatewayProtocol.csrfCookie) {
      return Uri.decodeComponent(part.substring(eq + 1).trim());
    }
  }
  return null;
}

/// Makes sure the gateway will forward to [instance] before a request to it.
Future<void> ensureGatewayAllows(Instance instance) =>
    GatewayAllowList.ensure(instance);

/// The gateway keeps the client certificate in the web build.
ClientCertificateStore? gatewayCertificateStore() => GatewayCertificateStore();

/// After an import the browser keeps only a stand-in (no file, no password).
ClientCertificate certificateKeptAfterImport(ClientCertificate c) =>
    GatewayCertificateStore.standInFor(c);

/// The URL to open in the browser for an instance address the resolver
/// picked. On the web the resolver's choice is what the gateway can reach,
/// often the LAN address, which the phone cannot open when it is away from
/// home: so the instance's external URL wins when it has one.
String browserUrl(String resolvedUrl) =>
    GatewayAllowList.externalFor(resolvedUrl) ?? resolvedUrl;
