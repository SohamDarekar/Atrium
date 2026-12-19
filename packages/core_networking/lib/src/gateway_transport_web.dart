import 'dart:async';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:dio_web_adapter/dio_web_adapter.dart';
import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:web/web.dart' as web;

import 'gateway_codec.dart';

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
/// interceptors run. So `CookieManager` keeps reading `set-cookie` and
/// writing `cookie` exactly as on Android, and Transmission's 409 handshake
/// sees the real 409.
///
/// Requests to the page's own origin (the gateway's own API) pass through
/// untouched.
class GatewayHttpClientAdapter implements HttpClientAdapter {
  GatewayHttpClientAdapter({HttpClientAdapter? inner})
      : _inner = inner ?? BrowserHttpClientAdapter();

  final HttpClientAdapter _inner;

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
    final RequestOptions viaGateway = toGatewayRequest(
      options,
      gatewayOrigin: _origin,
      csrfToken: readCsrfCookie(),
    );
    final ResponseBody raw =
        await _inner.fetch(viaGateway, requestStream, cancelFuture);
    try {
      return fromGatewayResponse(raw);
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
