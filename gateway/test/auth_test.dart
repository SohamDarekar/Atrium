import 'dart:convert';
import 'dart:io';

import 'package:atrium_gateway/atrium_gateway.dart';
import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'helpers.dart';

Map<String, String> _post = <String, String>{
  'origin': testOrigin,
  'sec-fetch-site': 'same-origin',
  'content-type': 'application/json',
};

Future<Map<String, dynamic>> _json(Response r) async =>
    (jsonDecode(await r.readAsString()) as Map).cast<String, dynamic>();

String? _sessionCookie(Response r) {
  final List<String> all = r.headersAll['set-cookie'] ?? <String>[];
  for (final String c in all) {
    if (c.startsWith('${GatewayProtocol.sessionCookie}=')) {
      return c.split(';').first;
    }
  }
  return null;
}

/// Setup code from the log, then enrols [key]; returns the sign-in response.
Future<Response> enrol(Gateway g, Handler h, SoftPasskey key, String code,
    {bool persist = false,}) async {
  final Response setup = await h(gwRequest('POST', '/gw/auth/setup',
      headers: _post, body: jsonEncode(<String, String>{'code': code}),),);
  final Map<String, dynamic> setupBody = await _json(setup);
  expect(setup.statusCode, 200, reason: '$setupBody');
  final String ticket = setupBody['ticket'] as String;
  final Map<String, dynamic> opts = await _json(await h(gwRequest(
    'POST',
    '/gw/auth/register/options',
    headers: _post,
    body: jsonEncode(<String, String>{'ticket': ticket, 'deviceName': 'iPhone'}),
  ),),);
  expect((opts['authenticatorSelection'] as Map)['userVerification'], 'required');
  final String challenge = opts['challenge'] as String;
  return h(gwRequest('POST', '/gw/auth/register/verify',
      headers: _post,
      body: jsonEncode(<String, Object>{
        'ticket': ticket,
        'challenge': challenge,
        'deviceName': 'iPhone',
        'persist': persist,
        ...key.register(challenge),
      }),),);
}

Future<Response> login(Handler h, SoftPasskey key, {String? origin}) async {
  final Map<String, dynamic> opts = await _json(
      await h(gwRequest('POST', '/gw/auth/login/options', headers: _post)),);
  final String challenge = opts['challenge'] as String;
  return h(gwRequest('POST', '/gw/auth/login/verify',
      headers: _post,
      body: jsonEncode(<String, Object>{
        'challenge': challenge,
        ...key.assert_(challenge, originOverride: origin),
      }),),);
}

String _codeFrom(List<String> logs) =>
    RegExp(r'([A-Z0-9]{5}-[A-Z0-9]{5})').firstMatch(logs.join('\n'))!.group(1)!;

void main() {
  test('setup code is printed once, enrols a passkey, then is burned', () async {
    final List<String> logs = <String>[];
    final Gateway g = makeGateway(logs: logs);
    g.auth.ensureSetupCode();
    final String code = _codeFrom(logs);
    final Handler h = g.handler;
    final SoftPasskey key = SoftPasskey();
    final Response signedIn = await enrol(g, h, key, code);
    expect(signedIn.statusCode, 200);
    final List<String> cookies = signedIn.headersAll['set-cookie']!;
    expect(cookies.first, contains('HttpOnly'));
    expect(cookies.first, contains('SameSite=Strict'));
    expect(cookies.first, contains('Secure'));
    expect(cookies.first, startsWith('__Host-'));
    final Response again = await h(gwRequest('POST', '/gw/auth/setup',
        headers: _post, body: jsonEncode(<String, String>{'code': code}),),);
    expect(again.statusCode, 403);
    // A restart with a device enrolled prints no new code.
    logs.clear();
    g.auth.ensureSetupCode();
    expect(logs, isEmpty);
  });

  test('env setup token works once and only before the first device', () async {
    final Gateway g = makeGateway(setupToken: 'abcde-fghij');
    final Handler h = g.handler;
    expect((await enrol(g, h, SoftPasskey(), 'ABCDE-FGHIJ')).statusCode, 200);
    final Response r = await h(gwRequest('POST', '/gw/auth/setup',
        headers: _post, body: jsonEncode(<String, String>{'code': 'abcde-fghij'}),),);
    expect(r.statusCode, 403);
  });

  test('five wrong codes burn the setup code', () async {
    final List<String> logs = <String>[];
    final Gateway g = makeGateway(logs: logs);
    g.auth.ensureSetupCode();
    final String code = _codeFrom(logs);
    for (int i = 0; i < 5; i++) {
      expect(() => g.auth.redeemCode('WRONG-CODE$i'), throwsA(isA<AuthException>()));
    }
    expect(() => g.auth.redeemCode(code), throwsA(isA<AuthException>()));
  });

  test('passkey sign-in works, wrong origin and missing UV refused', () async {
    final List<String> logs = <String>[];
    final Gateway g = makeGateway(logs: logs);
    g.auth.ensureSetupCode();
    final Handler h = g.handler;
    final SoftPasskey key = SoftPasskey();
    await enrol(g, h, key, _codeFrom(logs));

    final Response ok = await login(h, key);
    expect(ok.statusCode, 200);
    final String cookie = _sessionCookie(ok)!;
    final Response me = await h(gwRequest('GET', '/gw/auth/session',
        headers: <String, String>{'cookie': cookie},),);
    expect(me.statusCode, 200);

    expect((await login(h, key, origin: 'https://evil.test')).statusCode, 401);
    key.flags = 0x01; // presence without verification
    expect((await login(h, key)).statusCode, 401);
    key.flags = 0x05;
    expect((await login(h, SoftPasskey())).statusCode, 401);
  });

  test('unauthenticated sign-in calls need the app origin', () async {
    final Gateway g = makeGateway();
    final Response r = await g.handler(gwRequest('POST', '/gw/auth/setup',
        headers: <String, String>{'origin': 'https://evil.test'},
        body: '{"code":"x"}',),);
    expect(r.statusCode, 403);
  });

  test('a second device enrols with a code from the first; revoke kills its sessions',
      () async {
    final List<String> logs = <String>[];
    final Gateway g = makeGateway(logs: logs);
    g.auth.ensureSetupCode();
    final Handler h = g.handler;
    final SoftPasskey phone = SoftPasskey();
    final Response first = await enrol(g, h, phone, _codeFrom(logs));
    final String c1 = _sessionCookie(first)!;
    final String csrf1 = (await _json(first))['csrf'] as String;

    final Response codeRes = await h(gwRequest('POST', '/gw/auth/enrol-code',
        headers: <String, String>{'cookie': c1, GatewayProtocol.csrfHeader: csrf1},),);
    final String code2 = (await _json(codeRes))['code'] as String;
    final SoftPasskey ipad = SoftPasskey();
    final Response second = await enrol(g, h, ipad, code2);
    final String c2 = _sessionCookie(second)!;

    final Map<String, dynamic> list = await _json(await h(gwRequest(
        'GET', '/gw/auth/devices', headers: <String, String>{'cookie': c1},),),);
    final List<dynamic> devices = list['devices'] as List<dynamic>;
    expect(devices, hasLength(2));
    final String ipadId = (devices.firstWhere(
            (dynamic d) => (d as Map)['id'] != list['current'],) as Map)['id']
        as String;

    final Response del = await h(gwRequest('DELETE', '/gw/auth/devices/$ipadId',
        headers: <String, String>{'cookie': c1, GatewayProtocol.csrfHeader: csrf1},),);
    expect(del.statusCode, 200);
    expect((await h(gwRequest('GET', '/gw/auth/session',
            headers: <String, String>{'cookie': c2},),))
        .statusCode, 401,);
    expect((await login(h, ipad)).statusCode, 401);
    // The last device cannot be removed.
    final String phoneId = list['current'] as String;
    final Response last = await h(gwRequest('DELETE', '/gw/auth/devices/$phoneId',
        headers: <String, String>{'cookie': c1, GatewayProtocol.csrfHeader: csrf1},),);
    expect(last.statusCode, 409);
  });

  test('short sessions expire after 15 idle minutes; long ones last', () {
    DateTime now = DateTime.utc(2026);
    final Gateway g = makeGateway(clock: () => now);
    final IssuedSession s = g.auth.proxySession('x');
    now = now.add(const Duration(minutes: 14));
    expect(g.auth.sessionFor(s.token), isNotNull);
    now = now.add(const Duration(minutes: 14));
    expect(g.auth.sessionFor(s.token), isNotNull, reason: 'renewed by use');
    now = now.add(const Duration(minutes: 16));
    expect(g.auth.sessionFor(s.token), isNull);
  });

  test('trusted proxy identity only from a trusted peer', () async {
    final Directory dir = Directory.systemTemp.createTempSync('atrium_gw_');
    final Gateway g = Gateway(GatewayConfig(
      publicUrl: Uri.parse(testOrigin),
      dataDir: dir.path,
      dataKey: List<int>.filled(32, 2),
      webRoot: dir.path,
      trustedProxyAuthHeader: 'remote-user',
      trustedProxies: <Cidr>[Cidr.parse('10.9.9.9')],
    ),);
    // No connection info (not from a trusted peer): refused.
    final Response r = await g.handler(gwRequest('GET', '/gw/auth/session',
        headers: <String, String>{'remote-user': 'soham'},),);
    expect(r.statusCode, 401);
  });

  test('reset-devices forgets every passkey and session, then a new code works',
      () async {
    final List<String> logs = <String>[];
    final Gateway g = makeGateway(logs: logs);
    final ({String cookie, String csrf}) s = signIn(g);
    g.auth.resetDevices();
    expect(g.auth.hasDevices, isFalse);
    final Response r = await g.handler(gwRequest('GET', '/gw/instances',
        headers: <String, String>{'cookie': s.cookie},),);
    expect(r.statusCode, 401);
    g.auth.ensureSetupCode();
    expect(logs.last, contains('Setup code'));
  });

  test('config refuses proxy auth without an explicit proxy list', () {
    expect(
      () => GatewayConfig.fromEnvironment(<String, String>{
        'ATRIUM_PUBLIC_URL': testOrigin,
        'ATRIUM_DATA_KEY': base64.encode(List<int>.filled(32, 3)),
        'ATRIUM_TRUSTED_PROXY_AUTH': 'Remote-User',
      }),
      throwsStateError,
    );
  });
}
