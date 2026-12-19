import 'dart:convert';
import 'dart:io';

import 'package:atrium_gateway/atrium_gateway.dart';
import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// Every route that needs a session, with the method it answers.
const List<(String, String)> _protected = <(String, String)>[
  ('POST', '/gw/auth/logout'),
  ('GET', '/gw/auth/devices'),
  ('DELETE', '/gw/auth/devices/abc'),
  ('POST', '/gw/auth/enrol-code'),
  ('GET', '/gw/instances'),
  ('PUT', '/gw/instances'),
  ('POST', '/gw/resolve'),
  ('GET', '/gw/certs'),
  ('PUT', '/gw/certs'),
  ('DELETE', '/gw/certs'),
  ('GET', '/gw/fwd'),
  ('POST', '/gw/fwd'),
  ('POST', '/gw/share/take'),
  ('GET', '/gw/share/tokens'),
  ('POST', '/gw/share/tokens'),
  ('DELETE', '/gw/share/tokens/abc'),
];

/// State-changing routes: a session alone is not enough, they need the
/// CSRF header too.
const List<(String, String)> _stateChanging = <(String, String)>[
  ('POST', '/gw/auth/logout'),
  ('DELETE', '/gw/auth/devices/abc'),
  ('POST', '/gw/auth/enrol-code'),
  ('PUT', '/gw/instances'),
  ('POST', '/gw/resolve'),
  ('PUT', '/gw/certs'),
  ('DELETE', '/gw/certs'),
  ('POST', '/gw/fwd'),
  ('POST', '/gw/share/take'),
  ('POST', '/gw/share/tokens'),
  ('DELETE', '/gw/share/tokens/abc'),
];

class _Conn implements HttpConnectionInfo {
  _Conn(String ip) : remoteAddress = InternetAddress(ip);
  @override
  final InternetAddress remoteAddress;
  @override
  int get remotePort => 40000;
  @override
  int get localPort => 8080;
}

Request _from(String ip, String path, {Map<String, String>? headers}) =>
    Request(
      'GET',
      Uri.parse('$testOrigin$path'),
      headers: headers,
      context: <String, Object>{'shelf.io.connection_info': _Conn(ip)},
    );

void main() {
  test('every protected /gw route refuses a request with no session', () async {
    final Gateway g = makeGateway();
    for (final (String method, String path) in _protected) {
      final Response r =
          await g.handler(gwRequest(method, path, headers: <String, String>{
        'origin': testOrigin,
        'x-atrium-csrf': 'anything',
        'cookie': '${GatewayProtocol.csrfCookie}=anything',
      },),);
      expect(r.statusCode, 401, reason: '$method $path');
    }
  });

  test('a made-up or revoked session cookie is no session', () async {
    final Gateway g = makeGateway();
    final ({String cookie, String csrf}) s = signIn(g);
    final String forged = '${GatewayProtocol.sessionCookie}=${'A' * 43}';
    for (final String cookie in <String>[forged, '${s.cookie}x']) {
      final Response r = await g.handler(gwRequest('GET', '/gw/instances',
          headers: <String, String>{'cookie': cookie},),);
      expect(r.statusCode, 401);
    }
    // Signing out ends the session for good.
    final Response out = await g
        .handler(gwRequest('POST', '/gw/auth/logout', headers: <String, String>{
      'origin': testOrigin,
      'cookie': '${s.cookie}; ${GatewayProtocol.csrfCookie}=${s.csrf}',
      'x-atrium-csrf': s.csrf,
    },),);
    expect(out.statusCode, lessThan(300));
    final Response after = await g.handler(gwRequest('GET', '/gw/instances',
        headers: <String, String>{'cookie': s.cookie},),);
    expect(after.statusCode, 401);
  });

  test('state-changing routes need the CSRF header as well as the session',
      () async {
    final Gateway g = makeGateway();
    final ({String cookie, String csrf}) s = signIn(g);
    for (final (String method, String path) in _stateChanging) {
      final Response r =
          await g.handler(gwRequest(method, path, headers: <String, String>{
        'origin': testOrigin,
        'cookie': '${s.cookie}; ${GatewayProtocol.csrfCookie}=${s.csrf}',
      },),);
      expect(r.statusCode, 403, reason: '$method $path');
    }
  });

  test('ATRIUM_ALLOWED_CIDRS refuses everyone else, app included', () async {
    final Directory dir = Directory.systemTemp.createTempSync('atrium_gw_');
    Directory('${dir.path}/web').createSync();
    File('${dir.path}/web/index.html').writeAsStringSync('<html>app</html>');
    final Gateway g = Gateway(
      GatewayConfig(
        publicUrl: Uri.parse(testOrigin),
        dataDir: '${dir.path}/data',
        dataKey: List<int>.filled(32, 7),
        webRoot: '${dir.path}/web',
        allowedCidrs: <Cidr>[Cidr.parse('100.64.0.0/10')],
      ),
      log: (_) {},
    );
    for (final String path in <String>['/', '/gw/health', '/gw/auth/session']) {
      expect((await g.handler(_from('203.0.113.9', path))).statusCode, 403,
          reason: path,);
    }
    // A forged X-Forwarded-For from an untrusted peer changes nothing.
    expect(
      (await g.handler(_from('203.0.113.9', '/',
              headers: <String, String>{'x-forwarded-for': '100.64.1.2'},),))
          .statusCode,
      403,
    );
    expect((await g.handler(_from('100.64.1.2', '/'))).statusCode, 200);
  });

  test('a registered URL with a secret in it never leaves in a response',
      () async {
    final Gateway g = makeGateway();
    final ({String cookie, String csrf}) s = signIn(g);
    final Map<String, String> h = <String, String>{
      'origin': testOrigin,
      'cookie': '${s.cookie}; ${GatewayProtocol.csrfCookie}=${s.csrf}',
      'x-atrium-csrf': s.csrf,
      'content-type': 'application/json',
    };
    await g.handler(gwRequest('PUT', '/gw/instances',
        headers: h,
        body: jsonEncode(<String, Object>{
          'instances': <Map<String, String>>[
            <String, String>{
              'id': 'a',
              'name': 'qBit',
              'kind': 'qbittorrent',
              'localUrl': 'http://admin:hunter2@qbit.lan:8080',
              'externalUrl': '',
              'urlMode': 'auto',
            },
          ],
        }),),);
    final Response list = await g.handler(gwRequest('GET', '/gw/instances',
        headers: <String, String>{'cookie': s.cookie},),);
    expect(await list.readAsString(), isNot(contains('hunter2')));
  });
}
