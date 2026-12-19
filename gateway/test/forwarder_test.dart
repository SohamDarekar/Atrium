import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:atrium_gateway/atrium_gateway.dart';
import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'helpers.dart';

/// A tiny upstream on loopback that records what it got.
class Upstream {
  late HttpServer server;
  final List<HttpRequest> seen = <HttpRequest>[];
  final List<Map<String, String>> seenHeaders = <Map<String, String>>[];
  final List<String> bodies = <String>[];
  late void Function(HttpRequest r) respond;

  String get base => 'http://127.0.0.1:${server.port}';

  Future<void> start() async {
    server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    server.listen((HttpRequest r) async {
      seen.add(r);
      final Map<String, String> h = <String, String>{};
      r.headers.forEach((String k, List<String> v) => h[k] = v.join(', '));
      seenHeaders.add(h);
      bodies.add(await utf8.decodeStream(r));
      respond(r);
    });
  }
}

void main() {
  late Upstream up;
  late Gateway gw;
  late Handler h;
  late ({String cookie, String csrf}) session;

  Map<String, String> fwd(String target, [Map<String, String> extra = const <String, String>{}]) =>
      <String, String>{
        'cookie': '${session.cookie}; other=1',
        GatewayProtocol.csrfHeader: session.csrf,
        GatewayProtocol.target: target,
        ...extra,
      };

  setUp(() async {
    up = Upstream();
    await up.start();
    gw = makeGateway(lookup: (String host) async => switch (host) {
          'image.tmdb.org' => <InternetAddress>[InternetAddress('203.0.113.9')],
          'evil.example' => <InternetAddress>[InternetAddress('8.8.8.8')],
          'meta.lan' => <InternetAddress>[InternetAddress('169.254.169.254')],
          _ => throw const SocketException('nx'),
        },);
    gw.registry.replace(<GatewayInstance>[
      GatewayInstance.fromJson(<String, dynamic>{
        'id': 'qb',
        'name': 'qBit',
        'kind': 'qbittorrent',
        'localUrl': up.base,
        'externalUrl': 'https://qb.example.com',
        'urlMode': 'auto',
      }),
      GatewayInstance.fromJson(<String, dynamic>{
        'id': 'meta',
        'name': 'meta',
        'kind': 'sonarr',
        'localUrl': 'http://meta.lan:8989',
        'externalUrl': '',
        'urlMode': 'auto',
      }),
    ]);
    h = gw.handler;
    session = signIn(gw);
  });

  tearDown(() => up.server.close(force: true));

  test('no session: refused before anything is forwarded', () async {
    final Response r = await h(gwRequest('GET', '/gw/fwd', headers: <String, String>{
      GatewayProtocol.target: '${up.base}/api',
    },),);
    expect(r.statusCode, 401);
    expect(r.headers[GatewayProtocol.error], GatewayError.unauthenticated);
    expect(up.seen, isEmpty);
  });

  test('missing or wrong CSRF token is refused', () async {
    final Response r = await h(gwRequest('GET', '/gw/fwd', headers: <String, String>{
      'cookie': session.cookie,
      GatewayProtocol.csrfHeader: 'nope',
      GatewayProtocol.target: '${up.base}/api',
    },),);
    expect(r.statusCode, 403);
    expect(up.seen, isEmpty);
  });

  test('unregistered host refused', () async {
    final Response r = await h(gwRequest('GET', '/gw/fwd',
        headers: fwd('http://192.168.1.50:8080/'),),);
    expect(r.statusCode, 403);
    expect(r.headers[GatewayProtocol.error], GatewayError.forbiddenTarget);
  });

  test('another port on a registered host is a different origin', () async {
    final Response r = await h(gwRequest('GET', '/gw/fwd',
        headers: fwd('http://127.0.0.1:1/'),),);
    expect(r.headers[GatewayProtocol.error], GatewayError.forbiddenTarget);
  });

  test('public allow-list host refused over http and at private address', () async {
    expect(
      (await h(gwRequest('GET', '/gw/fwd', headers: fwd('http://image.tmdb.org/t/p/x.jpg'))))
          .headers[GatewayProtocol.error],
      GatewayError.forbiddenTarget,
    );
    final Gateway g2 = makeGateway(
      lookup: (String _) async => <InternetAddress>[InternetAddress('10.0.0.1')],
    );
    final ({String cookie, String csrf}) s2 = signIn(g2);
    final Response r = await g2.handler(gwRequest('GET', '/gw/fwd', headers: <String, String>{
      'cookie': s2.cookie,
      GatewayProtocol.csrfHeader: s2.csrf,
      GatewayProtocol.target: 'https://image.tmdb.org/t/p/x.jpg',
    },),);
    expect(r.headers[GatewayProtocol.error], GatewayError.forbiddenTarget);
  });

  test('hostname resolving to cloud metadata refused even when registered', () async {
    final Response r = await h(gwRequest('GET', '/gw/fwd',
        headers: fwd('http://meta.lan:8989/latest/meta-data'),),);
    expect(r.headers[GatewayProtocol.error], GatewayError.forbiddenTarget);
  });

  test('gateway own host refused', () async {
    final Response r = await h(gwRequest('GET', '/gw/fwd',
        headers: fwd('https://atrium.test/gw/auth/devices'),),);
    expect(r.headers[GatewayProtocol.error], GatewayError.forbiddenTarget);
  });

  test('cookie relay both ways, gateway cookies never leave', () async {
    up.respond = (HttpRequest r) {
      r.response.headers.add('set-cookie', 'SID=new; HttpOnly; path=/');
      r.response.headers.add('set-cookie', 'b=2');
      r.response.write('Ok.');
      r.response.close();
    };
    final Response r = await h(gwRequest('POST', '/gw/fwd',
        headers: fwd('${up.base}/api/v2/auth/login', <String, String>{
          GatewayProtocol.fwdHeaders: encodeHeaderJson(<String, String>{
            'cookie': 'SID=old',
            'origin': up.base,
            'referer': '${up.base}/',
          }),
          'content-type': 'application/x-www-form-urlencoded',
          'origin': testOrigin,
        },),
        body: 'username=a&password=b',),);
    expect(r.statusCode, 200);
    expect(await r.readAsString(), 'Ok.');
    expect(r.headers['set-cookie'], isNull);
    expect(
      decodeHeaderJson(r.headers[GatewayProtocol.setCookie]!),
      <String>['SID=new; HttpOnly; path=/', 'b=2'],
    );
    expect(r.headers[GatewayProtocol.resolved], 'local');
    final Map<String, String> got = up.seenHeaders.single;
    expect(got['cookie'], 'SID=old');
    expect(got['origin'], up.base);
    expect(got['referer'], '${up.base}/');
    expect(got.keys.where((String k) => k.startsWith('x-atrium')), isEmpty);
    expect(up.bodies.single, 'username=a&password=b');
  });

  test('transmission 409 and session id pass unchanged', () async {
    up.respond = (HttpRequest r) {
      r.response.statusCode = 409;
      r.response.headers.set('X-Transmission-Session-Id', 'abc');
      r.response.close();
    };
    final Response r = await h(gwRequest('POST', '/gw/fwd',
        headers: fwd('${up.base}/transmission/rpc', <String, String>{
          'X-Transmission-Session-Id': 'stale',
        },),
        body: '{}',),);
    expect(r.statusCode, 409);
    expect(r.headers['x-transmission-session-id'], 'abc');
    expect(up.seenHeaders.single['x-transmission-session-id'], 'stale');
  });

  test('same-origin redirect followed, cross-origin returned wrapped', () async {
    up.respond = (HttpRequest r) {
      if (r.uri.path == '/a') {
        r.response.statusCode = 302;
        r.response.headers.set('location', '/b');
      } else if (r.uri.path == '/b') {
        r.response.statusCode = 302;
        r.response.headers.set('location', 'http://elsewhere.example/c');
      }
      r.response.close();
    };
    final Response r = await h(gwRequest('GET', '/gw/fwd', headers: fwd('${up.base}/a')));
    expect(up.seen.map((HttpRequest x) => x.uri.path), <String>['/a', '/b']);
    expect(r.statusCode, GatewayProtocol.wrappedStatus);
    expect(r.headers[GatewayProtocol.status], '302');
    expect(r.headers[GatewayProtocol.location], 'http://elsewhere.example/c');
    expect(r.headers['location'], isNull);
  });

  test('follow off returns the first 3xx wrapped', () async {
    up.respond = (HttpRequest r) {
      r.response.statusCode = 301;
      r.response.headers.set('location', '/b');
      r.response.close();
    };
    final Response r = await h(gwRequest('GET', '/gw/fwd',
        headers: fwd('${up.base}/a', <String, String>{GatewayProtocol.follow: '0'}),),);
    expect(up.seen, hasLength(1));
    expect(r.headers[GatewayProtocol.status], '301');
  });

  test('basic-auth challenge wrapped so the browser shows no dialog', () async {
    up.respond = (HttpRequest r) {
      r.response.statusCode = 401;
      r.response.headers.set('www-authenticate', 'Basic realm="nzbget"');
      r.response.close();
    };
    final Response r = await h(gwRequest('GET', '/gw/fwd', headers: fwd('${up.base}/jsonrpc')));
    expect(r.statusCode, 200);
    expect(r.headers['www-authenticate'], isNull);
    expect(r.headers[GatewayProtocol.status], '401');
    expect(r.headers[GatewayProtocol.wwwAuthenticate], 'Basic realm="nzbget"');
  });

  test('HSTS and Clear-Site-Data from upstream never reach the origin', () async {
    up.respond = (HttpRequest r) {
      r.response.headers.set('strict-transport-security', 'max-age=999; includeSubDomains');
      r.response.headers.set('clear-site-data', '"*"');
      r.response.close();
    };
    final Response r = await h(gwRequest('GET', '/gw/fwd', headers: fwd('${up.base}/')));
    expect(r.headers['clear-site-data'], isNull);
    expect(r.headers['strict-transport-security'], 'max-age=31536000');
  });

  test('upload over the limit refused with 413', () async {
    final Gateway small = makeGateway(maxUpload: 10);
    small.registry.replace(gw.registry.all);
    final ({String cookie, String csrf}) s = signIn(small);
    final Response r = await small.handler(gwRequest('POST', '/gw/fwd', headers: <String, String>{
      'cookie': s.cookie,
      GatewayProtocol.csrfHeader: s.csrf,
      GatewayProtocol.target: '${up.base}/upload',
    }, body: 'x' * 100,),);
    expect(r.statusCode, 413);
    expect(up.seen, isEmpty);
  });

  test('connection refused maps to connect error', () async {
    final int port = up.server.port;
    await up.server.close(force: true);
    final Response r = await h(gwRequest('GET', '/gw/fwd',
        headers: fwd('http://127.0.0.1:$port/'),),);
    expect(r.statusCode, 502);
    expect(r.headers[GatewayProtocol.error], GatewayError.connect);
    up.server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
  });

  test('logs never carry the query string (Tautulli/SABnzbd keys live there)', () async {
    final List<String> logs = <String>[];
    final Gateway g = makeGateway(logs: logs);
    g.registry.replace(gw.registry.all);
    final ({String cookie, String csrf}) s = signIn(g);
    up.respond = (HttpRequest r) => r.response.close();
    await g.handler(gwRequest('GET', '/gw/fwd', headers: <String, String>{
      'cookie': s.cookie,
      GatewayProtocol.csrfHeader: s.csrf,
      GatewayProtocol.target: '${up.base}/api?apikey=SECRET123&cmd=x',
      'x-api-key': 'HEADERSECRET',
    },),);
    expect(logs.join('\n'), isNot(contains('SECRET123')));
    expect(logs.join('\n'), isNot(contains('HEADERSECRET')));
    expect(logs.any((String l) => l.startsWith('fwd GET qb 127.0.0.1 200')), isTrue);
  });
}
