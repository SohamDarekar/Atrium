import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:atrium_gateway/atrium_gateway.dart';
import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  test('magic packet: 6 x FF then the MAC 16 times', () {
    final List<int> p = buildMagicPacket('aa-bb-cc-dd-ee-ff');
    expect(p, hasLength(102));
    expect(p.sublist(0, 6), everyElement(0xFF));
    expect(p.sublist(6, 12), <int>[0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]);
    expect(p.sublist(96), <int>[0xAA, 0xBB, 0xCC, 0xDD, 0xEE, 0xFF]);
    expect(() => buildMagicPacket('nope'), throwsFormatException);
  });

  test('/gw/wol needs a session and passes the device through', () async {
    final List<String> sent = <String>[];
    final Gateway g = makeGateway(sendWol: ({
      required String mac,
      required String broadcastAddress,
      required int port,
    }) async {
      sent.add('$mac $broadcastAddress $port');
    },);
    final Response anon = await g.handler(gwRequest('POST', '/gw/wol', body: '{}'));
    expect(anon.statusCode, 401);
    final ({String cookie, String csrf}) s = signIn(g);
    final Response ok = await g.handler(gwRequest('POST', '/gw/wol',
        headers: <String, String>{'cookie': s.cookie, GatewayProtocol.csrfHeader: s.csrf},
        body: jsonEncode(<String, Object>{
          'mac': 'AA:BB:CC:DD:EE:FF',
          'broadcast': '192.168.1.255',
          'port': 9,
        }),),);
    expect(ok.statusCode, 200);
    expect(sent, <String>['AA:BB:CC:DD:EE:FF 192.168.1.255 9']);
  });

  test('nothing in the data dir is plaintext', () async {
    final Gateway g = makeGateway();
    g.registry.replace(<GatewayInstance>[
      GatewayInstance.fromJson(<String, dynamic>{
        'id': 'a',
        'name': 'Sonarr',
        'kind': 'sonarr',
        'localUrl': 'http://user:pw@sonarr-secret-host.lan:8989',
        'externalUrl': '',
        'urlMode': 'auto',
      }),
    ]);
    g.auth.proxySession('someone');
    expect(g.registry.all.single.localUrl, 'http://sonarr-secret-host.lan:8989');
    for (final FileSystemEntity f in Directory(g.config.dataDir).listSync()) {
      final String raw = File(f.path).readAsStringSync();
      expect(raw, isNot(contains('sonarr-secret-host')));
      expect(raw, isNot(contains('pw@')));
      expect(raw, isNot(contains('someone')));
    }
  });

  test('a wrong data key refuses to open the store rather than wipe it', () {
    final Gateway g = makeGateway();
    g.auth.proxySession('x');
    final JsonStore other =
        JsonStore(g.config.dataDir, DataBox(List<int>.filled(32, 9)));
    expect(() => other.read('sessions'), throwsStateError);
  });

  test('app is served with security headers; /link routes get index.html', () async {
    final Gateway g = makeGateway();
    final Response app = await g.handler(gwRequest('GET', '/'));
    expect(await app.readAsString(), '<html>app</html>');
    expect(app.headers['content-security-policy'], contains("default-src 'self'"));
    expect(app.headers['content-security-policy'], isNot(contains('http')));
    expect(app.headers['referrer-policy'], 'no-referrer');
    expect(app.headers['x-content-type-options'], 'nosniff');
    expect(app.headers['strict-transport-security'], isNotNull);
    expect(app.headers['permissions-policy'], contains('publickey-credentials-get=(self)'));
    final Response link = await g.handler(gwRequest('GET', '/link/sonarr/series?tvdb=1'));
    expect(await link.readAsString(), '<html>app</html>');
    expect(
      await (await g.handler(gwRequest('GET', '/../etc/passwd'))).readAsString(),
      '<html>app</html>',
    );
    expect(
      await (await g.handler(gwRequest('GET', '/%2e%2e/%2e%2e/etc/passwd')))
          .readAsString(),
      '<html>app</html>',
    );
    expect((await g.handler(gwRequest('GET', '/missing.js'))).statusCode, 404);
  });

  test('sign-in endpoints are rate limited', () async {
    final Gateway g = makeGateway(authBurst: 3);
    final List<int> codes = <int>[
      for (int i = 0; i < 5; i++)
        (await g.handler(gwRequest('POST', '/gw/auth/login/options',
                headers: <String, String>{'origin': testOrigin},),))
            .statusCode,
    ];
    expect(codes.last, 429);
  });

  test('unknown /gw route is a JSON 404, not the app', () async {
    final Gateway g = makeGateway();
    final Response r = await g.handler(gwRequest('GET', '/gw/nope'));
    expect(r.statusCode, 404);
  });

  test('address classification', () {
    expect(isPublicAddress(InternetAddress('8.8.8.8')), isTrue);
    for (final String a in <String>[
      '10.1.2.3',
      '192.168.0.1',
      '172.20.0.1',
      '127.0.0.1',
      '169.254.169.254',
      '100.100.1.1',
      '::1',
      'fd12::1',
      'fe80::1',
      '::ffff:10.0.0.1',
    ]) {
      expect(isPublicAddress(InternetAddress(a)), isFalse, reason: a);
    }
    expect(isLinkLocalOrMetadata(InternetAddress('169.254.169.254')), isTrue);
    expect(Cidr.parse('100.64.0.0/10').contains(InternetAddress('100.101.1.1')), isTrue);
  });

  group('resolver', () {
    GatewayInstance inst(String mode) => GatewayInstance.fromJson(<String, dynamic>{
          'id': 'x',
          'name': 'x',
          'kind': 'sonarr',
          'localUrl': 'http://10.0.0.2:8989',
          'externalUrl': 'https://sonarr.example.com',
          'urlMode': mode,
        });

    test('force modes are honoured without probing', () async {
      int probes = 0;
      final Gateway g = makeGateway();
      final GatewayResolver r = GatewayResolver(
        registry: g.registry,
        clients: g.clients,
        probe: (Uri _, GatewayInstance __) async {
          probes++;
          return true;
        },
      );
      expect((await r.resolve(inst('forceExternal'))).url.toString(),
          'https://sonarr.example.com',);
      expect((await r.resolve(inst('forceLocal'))).local, isTrue);
      expect(probes, 0);
    });

    test('auto probes LAN once, caches, falls back to WAN', () async {
      int probes = 0;
      bool up = false;
      DateTime now = DateTime.utc(2026);
      final Gateway g = makeGateway();
      final GatewayResolver r = GatewayResolver(
        registry: g.registry,
        clients: g.clients,
        clock: () => now,
        probe: (Uri _, GatewayInstance __) async {
          probes++;
          return up;
        },
      );
      expect((await r.resolve(inst('auto'))).local, isFalse);
      up = true;
      expect((await r.resolve(inst('auto'))).local, isFalse, reason: 'cached');
      expect(probes, 1);
      now = now.add(const Duration(minutes: 6));
      expect((await r.resolve(inst('auto'))).local, isTrue);
      expect(probes, 2);
    });

    test('a real probe counts any HTTP answer as reachable', () async {
      final HttpServer s = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      s.listen((HttpRequest q) {
        q.response.statusCode = 401;
        q.response.close();
      });
      final Gateway g = makeGateway();
      final GatewayInstance i = GatewayInstance.fromJson(<String, dynamic>{
        'id': 'y',
        'name': 'y',
        'kind': 'sonarr',
        'localUrl': 'http://127.0.0.1:${s.port}',
        'externalUrl': 'https://sonarr.example.com',
        'urlMode': 'auto',
      });
      expect((await g.resolver.resolve(i)).local, isTrue);
      await s.close(force: true);
    });
  });

  test('fonts: bundled served, unsafe paths refused, proxy off means 404', () async {
    final Gateway g = makeGateway();
    final String root = g.config.webRoot;
    Directory('$root/fonts/gstatic/roboto/v32').createSync(recursive: true);
    File('$root/fonts/gstatic/roboto/v32/a.woff2').writeAsStringSync('font');
    final FontProxy p = FontProxy(webRoot: root, cacheDir: '$root/../fc', enabled: false);
    final Response ok = await p.handle(gwRequest('GET', '/x'), 'roboto/v32/a.woff2');
    expect(await ok.readAsString(), 'font');
    expect((await p.handle(gwRequest('GET', '/x'), '../../etc/passwd')).statusCode, 404);
    expect((await p.handle(gwRequest('GET', '/x'), 'roboto/v32/x.js')).statusCode, 404);
    expect((await p.handle(gwRequest('GET', '/x'), 'noto/v1/missing.woff2')).statusCode, 404);
    final Response viaApp = await g.handler(gwRequest('GET', '/fonts/gstatic/roboto/v32/a.woff2'));
    expect(await viaApp.readAsString(), 'font');
  });

  test('CBOR refuses truncated input', () {
    expect(() => decodeCbor(Uint8ListOf(<int>[0x5A, 0, 0, 0, 9])), throwsFormatException);
  });
}

// ignore: non_constant_identifier_names
Uint8List Uint8ListOf(List<int> b) => Uint8List.fromList(b);
