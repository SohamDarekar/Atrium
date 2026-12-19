import 'package:dio/dio.dart';
import 'package:gateway_protocol/gateway_protocol.dart';

/// `RequestOptions.extra` key holding the id of the instance a client
/// belongs to. Set by `DioFactory`; advisory for the gateway.
const String instanceIdExtra = 'atrium.instanceId';

/// Thrown by [fromGatewayResponse] when the gateway itself refused or
/// failed, as opposed to relaying an upstream answer.
class GatewayFailure implements Exception {
  const GatewayFailure(this.code, this.statusCode);

  /// One of [GatewayError].
  final String code;
  final int statusCode;

  @override
  String toString() => 'GatewayFailure($code, $statusCode)';
}

/// Rewrites [options], a request meant for an upstream service, into the
/// request the browser sends to the gateway's forwarder on [gatewayOrigin].
///
/// Pure (no browser APIs), so it is tested on the VM.
RequestOptions toGatewayRequest(
  RequestOptions options, {
  required String gatewayOrigin,
  String? csrfToken,
}) {
  final Uri target = options.uri;
  final Map<String, String> flat = <String, String>{};
  options.headers.forEach((String name, dynamic value) {
    if (value == null) return;
    flat[name] = value is List ? value.join(', ') : value.toString();
  });
  // A caller-set content type lives on the options, not always in headers.
  final String? contentType = options.contentType;
  if (contentType != null &&
      !flat.keys.any((String k) => k.toLowerCase() == 'content-type')) {
    flat['content-type'] = contentType;
  }
  final ({Map<String, String> plain, Map<String, String> relayed}) split =
      splitHeaders(flat);
  final Map<String, dynamic> headers = <String, dynamic>{
    ...split.plain,
    GatewayProtocol.target: target.toString(),
    GatewayProtocol.follow: options.followRedirects ? '1' : '0',
    GatewayProtocol.maxRedirects: '${options.maxRedirects}',
    if (split.relayed.isNotEmpty)
      GatewayProtocol.fwdHeaders: encodeHeaderJson(split.relayed),
    if (options.extra[instanceIdExtra] case final String id)
      GatewayProtocol.instance: id,
    if (options.connectTimeout case final Duration t when t > Duration.zero)
      GatewayProtocol.timeoutMs: '${t.inMilliseconds}',
    if (csrfToken != null && csrfToken.isNotEmpty)
      GatewayProtocol.csrfHeader: csrfToken,
  };
  return options.copyWith(
    baseUrl: '',
    path: '$gatewayOrigin${GatewayProtocol.fwdPath}',
    queryParameters: <String, dynamic>{},
    headers: headers,
    // The gateway follows redirects itself; the browser must not.
    followRedirects: false,
  );
}

/// Turns the gateway's answer back into what the upstream said.
///
/// Throws [GatewayFailure] when the gateway, not the upstream, answered.
ResponseBody fromGatewayResponse(ResponseBody body) {
  final Map<String, List<String>> headers = <String, List<String>>{};
  body.headers.forEach((String name, List<String> values) {
    headers[name.toLowerCase()] = values;
  });
  String? first(String name) {
    final List<String>? v = headers[name];
    return v == null || v.isEmpty ? null : v.first;
  }

  final String? error = first(GatewayProtocol.error);
  if (error != null) {
    throw GatewayFailure(error, body.statusCode);
  }

  int status = body.statusCode;
  final String? wrapped = first(GatewayProtocol.status);
  if (wrapped != null) {
    status = int.tryParse(wrapped) ?? status;
  }
  final String? location = first(GatewayProtocol.location);
  if (location != null) headers['location'] = <String>[location];
  final String? challenge = first(GatewayProtocol.wwwAuthenticate);
  if (challenge != null) headers['www-authenticate'] = <String>[challenge];

  final String? cookies = first(GatewayProtocol.setCookie);
  if (cookies != null) {
    try {
      final Object? decoded = decodeHeaderJson(cookies);
      if (decoded is List) {
        headers['set-cookie'] = <String>[
          for (final Object? c in decoded)
            if (c is String) c,
        ];
      }
    } on FormatException {
      // A malformed relay is dropped rather than half-applied.
    }
  }
  for (final String name in <String>[
    GatewayProtocol.status,
    GatewayProtocol.location,
    GatewayProtocol.wwwAuthenticate,
    GatewayProtocol.setCookie,
  ]) {
    headers.remove(name);
  }
  return ResponseBody(
    body.stream,
    status,
    headers: headers,
    statusMessage: body.statusMessage,
    isRedirect: status >= 300 && status < 400,
  );
}

/// Maps a [GatewayFailure] to the [DioException] a direct connection would
/// have produced, so service code reports "offline", "timed out" or
/// "certificate refused" the same way it does on Android.
DioException gatewayFailureToDio(
  GatewayFailure failure,
  RequestOptions original,
) {
  final DioExceptionType type = switch (failure.code) {
    GatewayError.timeout => DioExceptionType.connectionTimeout,
    GatewayError.tls => DioExceptionType.badCertificate,
    _ => DioExceptionType.connectionError,
  };
  final String message = switch (failure.code) {
    GatewayError.unauthenticated => 'Atrium Gateway session expired',
    GatewayError.csrf => 'Atrium Gateway refused the request (CSRF)',
    GatewayError.forbiddenTarget =>
      'Atrium Gateway refused this address: it is not one of your instances',
    GatewayError.connect => 'Could not connect',
    GatewayError.timeout => 'Connection timed out',
    GatewayError.tls => 'The server certificate was refused',
    GatewayError.tooLarge => 'Too large for the Atrium Gateway',
    GatewayError.rateLimited => 'Atrium Gateway rate limit',
    _ => 'Atrium Gateway error (${failure.code})',
  };
  return DioException(
    requestOptions: original,
    type: type,
    error: failure,
    message: message,
  );
}
