import 'dart:io';

import 'package:atrium_gateway/atrium_gateway.dart';
import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'helpers.dart';

const String _rules =
    'pulse.sohamdarekar.dev=direct;*.sohamdarekar.dev=coolify-proxy:443';

void main() {
  group('matching', () {
    final UpstreamOverrides o = UpstreamOverrides.parse(_rules);

    test('wildcard catches service names; the direct rule exempts pulse', () {
      expect(o.targetFor('sonarr.sohamdarekar.dev').toString(), 'coolify-proxy:443');
      expect(o.targetFor('QBIT.sohamdarekar.dev').toString(), 'coolify-proxy:443');
      expect(o.targetFor('pulse.sohamdarekar.dev'), isNull);
    });

    test('other names, and the bare domain, are left alone', () {
      expect(o.targetFor('sohamdarekar.dev'), isNull);
      expect(o.targetFor('api.github.com'), isNull);
      expect(o.targetFor('evilsohamdarekar.dev'), isNull);
    });

    test('exact beats wildcard; the longest wildcard wins', () {
      final UpstreamOverrides p = UpstreamOverrides.parse(
        '*.example.dev=a:1;*.lab.example.dev=b:2;x.lab.example.dev=c:3',
      );
      expect(p.targetFor('y.example.dev').toString(), 'a:1');
      expect(p.targetFor('y.lab.example.dev').toString(), 'b:2');
      expect(p.targetFor('x.lab.example.dev').toString(), 'c:3');
    });

    test('bad rules are refused at start-up', () {
      for (final String bad in <String>[
        'sonarr.sohamdarekar.dev',
        'sonarr.sohamdarekar.dev=coolify-proxy',
        'sonarr.sohamdarekar.dev=coolify-proxy:99999',
        '*=coolify-proxy:443',
        '*.dev=coolify-proxy:443',
        'a.example=b:1;a.example=c:2',
      ]) {
        expect(() => UpstreamOverrides.parse(bad), throwsFormatException, reason: bad);
      }
      expect(
        () => GatewayConfig.fromEnvironment(<String, String>{
          'ATRIUM_PUBLIC_URL': 'https://atrium.test',
          'ATRIUM_DATA_KEY': 'a' * 44,
          'ATRIUM_UPSTREAM_OVERRIDES': 'nonsense',
        }),
        throwsStateError,
      );
    });
  });

  group('through the forwarder', () {
    late HttpServer server;
    late List<String> hostsSeen;
    late Gateway gw;
    late ({String cookie, String csrf}) session;
    final String cert = File('test/fixtures/upstream_tls_cert.pem').readAsStringSync();
    final String key = File('test/fixtures/upstream_tls_key.pem').readAsStringSync();

    SecurityContext trust() =>
        SecurityContext()..setTrustedCertificatesBytes(cert.codeUnits);

    Map<String, String> fwd(String target) => <String, String>{
          'cookie': session.cookie,
          GatewayProtocol.csrfHeader: session.csrf,
          GatewayProtocol.target: target,
        };

    GatewayInstance inst(String id, String url) => GatewayInstance.fromJson(<String, dynamic>{
          'id': id,
          'name': id,
          'kind': 'sonarr',
          'localUrl': '',
          'externalUrl': url,
          'urlMode': 'external',
        });

    setUp(() async {
      hostsSeen = <String>[];
      server = await HttpServer.bindSecure(
        InternetAddress.loopbackIPv4,
        0,
        SecurityContext()
          ..useCertificateChainBytes(cert.codeUnits)
          ..usePrivateKeyBytes(key.codeUnits),
      );
      server.listen((HttpRequest r) {
        hostsSeen.add(r.headers.value('host') ?? '');
        if (r.uri.path == '/redirect') {
          r.response.statusCode = 302;
          r.response.headers.set('location', 'https://unregistered.example.test/x');
        } else {
          r.response.write('pong');
        }
        r.response.close();
      });
      final String to = '127.0.0.1:${server.port}';
      gw = makeGateway(
        // What the wildcard DNS says: the server's own Tailscale address,
        // which the gateway must not need to reach.
        lookup: (String host) async => <InternetAddress>[InternetAddress('100.113.39.24')],
        overrides: UpstreamOverrides.parse(
          'pulse.example.test=direct;svc.example.test=$to;'
          'other.example.test=$to;*.example.test=$to',
        ),
        upstreamTrustRoots: trust,
      );
      gw.registry.replace(<GatewayInstance>[
        inst('svc', 'https://svc.example.test'),
        inst('other', 'https://other.example.test'),
        inst('pulse', 'https://pulse.example.test'),
      ]);
      session = signIn(gw);
    });

    tearDown(() => server.close(force: true));

    test('a registered name reaches the override, with its own Host and TLS name',
        () async {
      final Response r = await gw.handler(
        gwRequest('GET', '/gw/fwd', headers: fwd('https://svc.example.test/ping')),
      );
      expect(r.statusCode, 200);
      expect(await r.readAsString(), 'pong');
      expect(hostsSeen, <String>['svc.example.test']);
    });

    test('the certificate is still checked against the original name', () async {
      // other.example.test goes to the same server, whose certificate only
      // covers svc.example.test: the handshake must fail.
      final Response r = await gw.handler(
        gwRequest('GET', '/gw/fwd', headers: fwd('https://other.example.test/ping')),
      );
      expect(r.statusCode, 502);
      expect(r.headers[GatewayProtocol.error], GatewayError.tls);
      expect(hostsSeen, isEmpty);
    });

    test('a direct rule is not overridden', () async {
      // pulse "resolves" to 100.113.39.24 and is not redirected to the
      // local server, so the test server never sees it.
      final Response r = await gw.handler(
        gwRequest('GET', '/gw/fwd', headers: fwd('https://pulse.example.test/ping')),
      );
      expect(r.statusCode, anyOf(502, 504));
      expect(hostsSeen, isEmpty);
    }, timeout: const Timeout(Duration(seconds: 60)),);

    test('the wildcard does not register anything: unregistered names stay refused',
        () async {
      final Response r = await gw.handler(
        gwRequest('GET', '/gw/fwd', headers: fwd('https://unregistered.example.test/')),
      );
      expect(r.statusCode, 403);
      expect(r.headers[GatewayProtocol.error], GatewayError.forbiddenTarget);
      expect(hostsSeen, isEmpty);
    });

    test('the gateway itself and metadata stay refused', () async {
      gw.registry.replace(<GatewayInstance>[
        inst('self', 'https://atrium.test'),
        inst('meta', 'http://169.254.169.254'),
      ]);
      expect(
        (await gw.handler(gwRequest('GET', '/gw/fwd', headers: fwd('https://atrium.test/gw/health'))))
            .statusCode,
        403,
      );
      final Gateway named = makeGateway(
        lookup: (String host) async => <InternetAddress>[InternetAddress('169.254.169.254')],
        overrides: UpstreamOverrides.parse('*.example.test=127.0.0.1:${server.port}'),
      );
      named.registry.replace(<GatewayInstance>[inst('m', 'https://meta.example.test')]);
      final ({String cookie, String csrf}) s = signIn(named);
      final Response r = await named.handler(gwRequest('GET', '/gw/fwd', headers: <String, String>{
        'cookie': s.cookie,
        GatewayProtocol.csrfHeader: s.csrf,
        GatewayProtocol.target: 'https://meta.example.test/',
      },),);
      expect(r.statusCode, 403);
      expect(hostsSeen, isEmpty);
    });

    test('a redirect to an unregistered host is handed back, not followed', () async {
      final Response r = await gw.handler(
        gwRequest('GET', '/gw/fwd', headers: fwd('https://svc.example.test/redirect')),
      );
      expect(r.statusCode, GatewayProtocol.wrappedStatus);
      expect(r.headers[GatewayProtocol.location], 'https://unregistered.example.test/x');
      expect(hostsSeen, <String>['svc.example.test']);
    });
  });
}
