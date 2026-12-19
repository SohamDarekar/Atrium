import 'dart:async';
import 'dart:convert';
import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'package:core_models/core_models.dart';
import 'package:dio/dio.dart';
import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:web/web.dart' as web;

import 'gateway_transport_web.dart' show readCsrfCookie;

/// What `/gw/health` reports.
class GatewayHealth {
  const GatewayHealth({
    required this.reachable,
    required this.enrolled,
    required this.version,
  });

  final bool reachable;
  final bool enrolled;
  final String version;
}

/// An enrolled device, as Settings lists them.
class GatewayDevice {
  const GatewayDevice({
    required this.id,
    required this.name,
    required this.created,
    required this.lastUsed,
    required this.current,
  });

  final String id;
  final String name;
  final DateTime? created;
  final DateTime? lastUsed;
  final bool current;
}

/// Sign-in options fetched ahead of the tap, so the passkey prompt can be
/// raised straight from the button press (Safari wants WebAuthn called
/// within a user gesture, and a network round trip first can lose it).
class PreparedLogin {
  PreparedLogin(this.options, this.fetchedAt);
  final Map<String, dynamic> options;
  final DateTime fetchedAt;

  bool get fresh =>
      DateTime.now().difference(fetchedAt) < const Duration(minutes: 4);
}

/// Thrown when the gateway refuses, with its error code.
class GatewayClientException implements Exception {
  const GatewayClientException(this.code, [this.status]);
  final String code;
  final int? status;
  @override
  String toString() => 'GatewayClientException($code)';
}

/// The gateway API on this page's origin.
class GatewayClient {
  GatewayClient({Dio? dio})
      : _dio = dio ??
            Dio(
              BaseOptions(
                baseUrl: web.window.location.origin,
                connectTimeout: const Duration(seconds: 10),
                receiveTimeout: const Duration(seconds: 30),
                validateStatus: (_) => true,
                contentType: 'application/json',
              ),
            ) {
    _dio.interceptors.add(
      InterceptorsWrapper(
        onRequest: (RequestOptions o, RequestInterceptorHandler h) {
          final String? csrf = readCsrfCookie();
          if (csrf != null) o.headers[GatewayProtocol.csrfHeader] = csrf;
          h.next(o);
        },
      ),
    );
  }

  final Dio _dio;

  Future<Map<String, dynamic>> _call(
    String method,
    String path, [
    Object? body,
  ]) async {
    final Response<dynamic> r = await _dio.request<dynamic>(
      path,
      data: body,
      options: Options(method: method),
    );
    final Map<String, dynamic> map = _asMap(r.data);
    if ((r.statusCode ?? 0) >= 400) {
      throw GatewayClientException(
        '${map['error'] ?? r.headers.value(GatewayProtocol.error) ?? 'http-${r.statusCode}'}',
        r.statusCode,
      );
    }
    return map;
  }

  Future<GatewayHealth> health() async {
    try {
      final Map<String, dynamic> j = await _call('GET', '/gw/health');
      return GatewayHealth(
        reachable: true,
        enrolled: j['enrolled'] == true,
        version: '${j['version'] ?? ''}',
      );
    } on Object {
      return const GatewayHealth(reachable: false, enrolled: true, version: '');
    }
  }

  /// Whether this browser holds a live session.
  Future<bool> hasSession() async {
    try {
      await _call('GET', '/gw/auth/session');
      return true;
    } on GatewayClientException {
      return false;
    }
  }

  /// Spends the setup (or enrolment) code; returns the enrolment ticket.
  Future<String> redeemCode(String code) async =>
      (await _call('POST', '/gw/auth/setup', <String, String>{'code': code}))[
          'ticket'] as String;

  /// Creates this device's passkey (Face ID) and signs in.
  Future<void> enrol({
    required String ticket,
    required String deviceName,
    required bool persist,
  }) async {
    final Map<String, dynamic> opts = await _call(
      'POST',
      '/gw/auth/register/options',
      <String, String>{'ticket': ticket, 'deviceName': deviceName},
    );
    final web.PublicKeyCredential cred = await _create(opts);
    final web.AuthenticatorAttestationResponse res =
        cred.response as web.AuthenticatorAttestationResponse;
    await _call('POST', '/gw/auth/register/verify', <String, Object>{
      'ticket': ticket,
      'challenge': opts['challenge'] as String,
      'deviceName': deviceName,
      'persist': persist,
      'clientDataJSON': _b64(res.clientDataJSON),
      'attestationObject': _b64(res.attestationObject),
    });
  }

  Future<PreparedLogin> prepareLogin() async =>
      PreparedLogin(await _call('POST', '/gw/auth/login/options'), DateTime.now());

  /// Asks for Face ID and signs in. False when the user cancels.
  Future<bool> login(PreparedLogin prepared, {required bool persist}) async {
    final Map<String, dynamic> opts = prepared.options;
    final web.PublicKeyCredential cred;
    try {
      cred = await _get(opts);
    } on _Cancelled {
      return false;
    }
    final web.AuthenticatorAssertionResponse res =
        cred.response as web.AuthenticatorAssertionResponse;
    await _call('POST', '/gw/auth/login/verify', <String, Object>{
      'challenge': opts['challenge'] as String,
      'id': cred.id,
      'persist': persist,
      'clientDataJSON': _b64(res.clientDataJSON),
      'authenticatorData': _b64(res.authenticatorData),
      'signature': _b64(res.signature),
    });
    return true;
  }

  Future<void> logout() async => _call('POST', '/gw/auth/logout');

  Future<List<GatewayDevice>> devices() async {
    final Map<String, dynamic> j = await _call('GET', '/gw/auth/devices');
    final String current = '${j['current']}';
    return <GatewayDevice>[
      for (final Map<dynamic, dynamic> d
          in ((j['devices'] as List?) ?? <Object?>[]).whereType<Map<dynamic, dynamic>>())
        GatewayDevice(
          id: '${d['id']}',
          name: '${d['name']}',
          created: DateTime.tryParse('${d['created']}'),
          lastUsed: DateTime.tryParse('${d['lastUsed']}'),
          current: d['id'] == current,
        ),
    ];
  }

  Future<void> revoke(String deviceId) =>
      _call('DELETE', '/gw/auth/devices/${Uri.encodeComponent(deviceId)}');

  /// A 15-minute code for enrolling another device.
  Future<String> newEnrolmentCode() async =>
      (await _call('POST', '/gw/auth/enrol-code'))['code'] as String;

  /// Registers every instance (no credentials) as the forwarder's allow-list.
  Future<void> putInstances(Iterable<Instance> instances) =>
      _call('PUT', '/gw/instances', <String, Object>{
        'instances': <Map<String, Object>>[
          for (final Instance i in instances)
            <String, Object>{
              'id': i.id,
              'name': i.name,
              'kind': i.kind.name,
              'localUrl': i.localUrl,
              'externalUrl': i.externalUrl,
              'urlMode': i.urlMode.name,
              'allowSelfSignedCerts': i.allowSelfSignedCerts,
              'useClientCertificate': i.useClientCertificate,
            },
        ],
      });

  /// Whether the gateway can reach [instance]'s LAN URL.
  Future<bool> lanReachable(Instance instance) async {
    final Map<String, dynamic> j = await _call(
      'POST',
      '/gw/resolve',
      <String, String>{'instanceId': instance.id},
    );
    return j['resolved'] == 'local';
  }

  /// Shares sent from the iOS Shortcut since the last call, oldest first.
  /// The gateway forgets them once they are handed over.
  Future<List<Map<String, dynamic>>> takeShares() async {
    final Map<String, dynamic> j = await _call('POST', '/gw/share/take');
    return <Map<String, dynamic>>[
      for (final Map<dynamic, dynamic> i
          in ((j['items'] as List?) ?? <Object?>[]).whereType<Map<dynamic, dynamic>>())
        i.cast<String, dynamic>(),
    ];
  }

  /// Share tokens (names and dates only).
  Future<List<Map<String, dynamic>>> shareTokens() async {
    final Map<String, dynamic> j = await _call('GET', '/gw/share/tokens');
    return <Map<String, dynamic>>[
      for (final Map<dynamic, dynamic> i
          in ((j['tokens'] as List?) ?? <Object?>[]).whereType<Map<dynamic, dynamic>>())
        i.cast<String, dynamic>(),
    ];
  }

  /// A new share token for the iOS Shortcut. Shown once; the gateway keeps
  /// only its hash.
  Future<String> createShareToken(String name) async =>
      (await _call('POST', '/gw/share/tokens', <String, String>{'name': name}))[
          'token'] as String;

  Future<void> revokeShareToken(String id) =>
      _call('DELETE', '/gw/share/tokens/${Uri.encodeComponent(id)}');

  /// The gateway's client certificate, metadata only.
  Future<Map<String, dynamic>> certificate() => _call('GET', '/gw/certs');

  /// Sends a PKCS#12 file to the gateway, which proves the password.
  Future<Map<String, dynamic>> uploadCertificate({
    required Uint8List bytes,
    required String password,
    required String fileName,
  }) =>
      _call('PUT', '/gw/certs', <String, String>{
        'bytes': base64.encode(bytes),
        'password': password,
        'fileName': fileName,
      });

  Future<Map<String, dynamic>> removeCertificate() =>
      _call('DELETE', '/gw/certs');

  /// Whether a platform authenticator (Face ID, Touch ID) can verify the
  /// user. The Face ID toggle is greyed out without one.
  static Future<bool> platformAuthenticatorAvailable() async {
    try {
      if (!web.window.has('PublicKeyCredential')) return false;
      final JSBoolean ok = await web.PublicKeyCredential
          .isUserVerifyingPlatformAuthenticatorAvailable()
          .toDart;
      return ok.toDart;
    } on Object {
      return false;
    }
  }
}

class _Cancelled implements Exception {}

Map<String, dynamic> _asMap(Object? data) {
  if (data is Map) return data.cast<String, dynamic>();
  if (data is String && data.isNotEmpty) {
    try {
      final Object? j = jsonDecode(data);
      if (j is Map) return j.cast<String, dynamic>();
    } on FormatException {
      // Not JSON (a plain-text refusal): the status and error header say it.
    }
  }
  return <String, dynamic>{};
}

Uint8List _unb64(String s) {
  final String t = s.replaceAll('=', '');
  return base64Url.decode(t.padRight((t.length + 3) ~/ 4 * 4, '='));
}

String _b64(JSArrayBuffer b) =>
    base64Url.encode(b.toDart.asUint8List()).replaceAll('=', '');

List<JSObject> _descriptors(Object? list) => <JSObject>[
      for (final Object? d in (list as List?) ?? <Object?>[])
        (JSObject()
          ..setProperty('type'.toJS, 'public-key'.toJS)
          ..setProperty('id'.toJS, _unb64('${(d! as Map)['id']}').toJS)),
    ];

Future<web.PublicKeyCredential> _create(Map<String, dynamic> o) async {
  final Map<String, dynamic> user = (o['user'] as Map).cast<String, dynamic>();
  final JSObject pk = <String, Object?>{
    'rp': o['rp'],
    'user': <String, Object?>{
      'name': user['name'],
      'displayName': user['displayName'],
    },
    'pubKeyCredParams': o['pubKeyCredParams'],
    'authenticatorSelection': o['authenticatorSelection'],
    'attestation': o['attestation'],
    'timeout': o['timeout'],
  }.jsify()! as JSObject;
  pk.setProperty('challenge'.toJS, _unb64(o['challenge'] as String).toJS);
  (pk.getProperty('user'.toJS) as JSObject)
      .setProperty('id'.toJS, _unb64(user['id'] as String).toJS);
  pk.setProperty('excludeCredentials'.toJS, _descriptors(o['excludeCredentials']).toJS);
  final JSObject options = JSObject()..setProperty('publicKey'.toJS, pk);
  try {
    final web.Credential? c = await web.window.navigator.credentials
        .create(options as web.CredentialCreationOptions)
        .toDart;
    if (c == null) throw const GatewayClientException('cancelled');
    return c as web.PublicKeyCredential;
  } on GatewayClientException {
    rethrow;
  } on Object catch (e) {
    throw GatewayClientException(_domName(e));
  }
}

Future<web.PublicKeyCredential> _get(Map<String, dynamic> o) async {
  final JSObject pk = <String, Object?>{
    'rpId': o['rpId'],
    'userVerification': o['userVerification'],
    'timeout': o['timeout'],
  }.jsify()! as JSObject;
  pk.setProperty('challenge'.toJS, _unb64(o['challenge'] as String).toJS);
  pk.setProperty('allowCredentials'.toJS, _descriptors(o['allowCredentials']).toJS);
  final JSObject options = JSObject()..setProperty('publicKey'.toJS, pk);
  try {
    final web.Credential? c = await web.window.navigator.credentials
        .get(options as web.CredentialRequestOptions)
        .toDart;
    if (c == null) throw _Cancelled();
    return c as web.PublicKeyCredential;
  } on _Cancelled {
    rethrow;
  } on Object catch (e) {
    if (_domName(e) == 'NotAllowedError' || _domName(e) == 'AbortError') {
      throw _Cancelled();
    }
    throw GatewayClientException(_domName(e));
  }
}

/// The DOMException name in a WebAuthn failure. A DOMException's string
/// form is `Name: message` in both the JS and the Wasm build.
String _domName(Object e) {
  final String s = '$e';
  for (final String n in <String>[
    'NotAllowedError',
    'AbortError',
    'InvalidStateError',
    'SecurityError',
    'NotSupportedError',
  ]) {
    if (s.contains(n)) return n;
  }
  return 'webauthn-error';
}
