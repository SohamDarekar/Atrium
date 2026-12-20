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

    test('an address-only rule keeps the request port', () {
      final UpstreamOverrides t = UpstreamOverrides.parse(
        '$_rules;elitedesk-node2.tail2b2da0.ts.net=100.115.104.40',
      );
      final UpstreamTarget? to = t.targetFor('elitedesk-node2.tail2b2da0.ts.net');
      expect(to.toString(), '100.115.104.40');
      expect(to!.portFor(3116), 3116);
      expect(to.portFor(443), 443);
      // The other rules are unchanged next to it.
      expect(t.targetFor('sonarr.sohamdarekar.dev')!.portFor(8443), 443);
      expect(t.targetFor('pulse.sohamdarekar.dev'), isNull);
      // IPv6 works the same way.
      final UpstreamTarget? v6 = UpstreamOverrides.parse('n.example.dev=fd7a:115c:a1e0::1')
          .targetFor('n.example.dev');
      expect(v6!.portFor(8080), 8080);
    });

    test('bad rules are refused at start-up', () {
      for (final String bad in <String>[
        'sonarr.sohamdarekar.dev',
        'sonarr.sohamdarekar.dev=coolify-proxy',
        'sonarr.sohamdarekar.dev=coolify-proxy:99999',
        '*=coolify-proxy:443',
        '*.dev=coolify-proxy:443',
        'a.example=b:1;a.example=c:2',
        'n.tail2b2da0.ts.net=100.115.104',
        'n.tail2b2da0.ts.net=',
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

    test('a name DNS cannot resolve reaches its address rule, on its own port',
        () async {
      // As inside the container: no MagicDNS, so the ts.net-style name
      // is NXDOMAIN. Certificate and Host stay on the name.
      final Gateway ts = makeGateway(
        lookup: (String host) async =>
            throw SocketException('Failed host lookup: $host'),
        overrides: UpstreamOverrides.parse('svc.example.test=127.0.0.1'),
        upstreamTrustRoots: trust,
      );
      final String url = 'https://svc.example.test:${server.port}';
      ts.registry.replace(<GatewayInstance>[inst('node2', '$url/')]);
      final ({String cookie, String csrf}) s = signIn(ts);
      final Response r = await ts.handler(gwRequest('GET', '/gw/fwd', headers: <String, String>{
        'cookie': s.cookie,
        GatewayProtocol.csrfHeader: s.csrf,
        GatewayProtocol.target: '$url/ping',
      },),);
      expect(r.statusCode, 200);
      expect(await r.readAsString(), 'pong');
      expect(hostsSeen, <String>['svc.example.test:${server.port}']);
    });

    test('without a rule, an unresolvable name fails to connect', () async {
      final Gateway ts = makeGateway(
        lookup: (String host) async =>
            throw SocketException('Failed host lookup: $host'),
        upstreamTrustRoots: trust,
      );
      ts.registry.replace(<GatewayInstance>[
        inst('node2', 'https://elitedesk-node2.tail2b2da0.ts.net:3116/'),
      ]);
      final ({String cookie, String csrf}) s = signIn(ts);
      final Response r = await ts.handler(gwRequest('GET', '/gw/fwd', headers: <String, String>{
        'cookie': s.cookie,
        GatewayProtocol.csrfHeader: s.csrf,
        GatewayProtocol.target: 'https://elitedesk-node2.tail2b2da0.ts.net:3116/api/4/status',
      },),);
      expect(r.headers[GatewayProtocol.error], GatewayError.connect);
    });

    test('an address rule cannot point at link-local or metadata', () async {
      final Gateway m = makeGateway(
        lookup: (String host) async =>
            throw SocketException('Failed host lookup: $host'),
        overrides: UpstreamOverrides.parse('svc.example.test=169.254.169.254'),
      );
      m.registry.replace(<GatewayInstance>[inst('svc', 'https://svc.example.test')]);
      final ({String cookie, String csrf}) s = signIn(m);
      final Response r = await m.handler(gwRequest('GET', '/gw/fwd', headers: <String, String>{
        'cookie': s.cookie,
        GatewayProtocol.csrfHeader: s.csrf,
        GatewayProtocol.target: 'https://svc.example.test/',
      },),);
      expect(r.statusCode, 403);
      expect(r.headers[GatewayProtocol.error], GatewayError.forbiddenTarget);
    });

    test('100.64.0.0/10 only for registered instances: a public host there is refused',
        () async {
      // api.github.com is on the public allow-list, but here it "resolves"
      // into the tailnet: refused, and no override applies to public hosts.
      final Gateway p = makeGateway(
        lookup: (String host) async => <InternetAddress>[InternetAddress('100.115.104.40')],
        overrides: UpstreamOverrides.parse('api.github.com=127.0.0.1;*.github.com=127.0.0.1:1'),
      );
      final ({String cookie, String csrf}) s = signIn(p);
      final Response r = await p.handler(gwRequest('GET', '/gw/fwd', headers: <String, String>{
        'cookie': s.cookie,
        GatewayProtocol.csrfHeader: s.csrf,
        GatewayProtocol.target: 'https://api.github.com/',
      },),);
      expect(r.statusCode, 403);
      expect(r.headers[GatewayProtocol.error], GatewayError.forbiddenTarget);
      // An unregistered tailnet address is refused outright.
      final Response raw = await p.handler(gwRequest('GET', '/gw/fwd', headers: <String, String>{
        'cookie': s.cookie,
        GatewayProtocol.csrfHeader: s.csrf,
        GatewayProtocol.target: 'https://100.115.104.40:3116/',
      },),);
      expect(raw.statusCode, 403);
      expect(raw.headers[GatewayProtocol.error], GatewayError.forbiddenTarget);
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
