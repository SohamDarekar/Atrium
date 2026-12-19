import 'dart:typed_data';

import 'package:core_networking/core_networking.dart';
import 'package:dio/dio.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:gateway_protocol/gateway_protocol.dart';

ResponseBody _body(int status, Map<String, List<String>> headers) =>
    ResponseBody(
      Stream<Uint8List>.value(Uint8List(0)),
      status,
      headers: headers,
    );

void main() {
  const String gw = 'https://atrium.example';

  test('request goes to the forwarder with the real target and relays', () {
    final RequestOptions upstream = RequestOptions(
      baseUrl: 'http://10.0.0.5:8080/',
      path: 'api/v2/torrents/info',
      queryParameters: <String, dynamic>{'filter': 'all'},
      headers: <String, dynamic>{
        'Cookie': 'SID=abc',
        'Referer': 'http://10.0.0.5:8080',
        'X-Api-Key': 'k',
      },
      extra: <String, dynamic>{instanceIdExtra: 'i1'},
      connectTimeout: const Duration(seconds: 10),
    );
    final RequestOptions out =
        toGatewayRequest(upstream, gatewayOrigin: gw, csrfToken: 't');
    expect(out.uri.toString(), '$gw/gw/fwd');
    expect(out.followRedirects, isFalse);
    expect(
      out.headers[GatewayProtocol.target],
      'http://10.0.0.5:8080/api/v2/torrents/info?filter=all',
    );
    expect(out.headers['X-Api-Key'], 'k');
    expect(out.headers.containsKey('Cookie'), isFalse);
    expect(
      readRelayedHeaders(out.headers[GatewayProtocol.fwdHeaders] as String),
      <String, String>{'cookie': 'SID=abc', 'referer': 'http://10.0.0.5:8080'},
    );
    expect(out.headers[GatewayProtocol.instance], 'i1');
    expect(out.headers[GatewayProtocol.timeoutMs], '10000');
    expect(out.headers[GatewayProtocol.csrfHeader], 't');
    expect(out.headers[GatewayProtocol.follow], '1');
  });

  test('wrapped redirect, challenge and cookies are restored', () {
    final ResponseBody back = fromGatewayResponse(
      _body(200, <String, List<String>>{
        'X-Atrium-Status': <String>['302'],
        'x-atrium-location': <String>['/login'],
        'x-atrium-www-authenticate': <String>['Basic realm="x"'],
        'x-atrium-set-cookie': <String>[
          encodeHeaderJson(<String>['SID=new; HttpOnly', 'b=2']),
        ],
        'content-type': <String>['text/html'],
      }),
    );
    expect(back.statusCode, 302);
    expect(back.isRedirect, isTrue);
    expect(back.headers['location'], <String>['/login']);
    expect(back.headers['www-authenticate'], <String>['Basic realm="x"']);
    expect(back.headers['set-cookie'], <String>['SID=new; HttpOnly', 'b=2']);
    expect(back.headers.keys.where((String k) => k.startsWith('x-atrium-')),
        isEmpty,);
  });

  test('transmission 409 passes unchanged', () {
    final ResponseBody back = fromGatewayResponse(
      _body(409, <String, List<String>>{
        'x-transmission-session-id': <String>['s1'],
      }),
    );
    expect(back.statusCode, 409);
    expect(back.headers['x-transmission-session-id'], <String>['s1']);
  });

  test('gateway failures become the DioException a direct call gives', () {
    expect(
      () => fromGatewayResponse(
        _body(502, <String, List<String>>{
          'x-atrium-error': <String>[GatewayError.connect],
        }),
      ),
      throwsA(isA<GatewayFailure>()),
    );
    final RequestOptions o = RequestOptions(path: 'http://x/');
    expect(
      gatewayFailureToDio(const GatewayFailure(GatewayError.timeout, 504), o)
          .type,
      DioExceptionType.connectionTimeout,
    );
    expect(
      gatewayFailureToDio(const GatewayFailure(GatewayError.tls, 502), o).type,
      DioExceptionType.badCertificate,
    );
  });

  test('off the web nothing is routed', () {
    expect(usesGateway, isFalse);
    final Dio dio = Dio();
    final HttpClientAdapter before = dio.httpClientAdapter;
    routeThroughGateway(dio);
    expect(identical(dio.httpClientAdapter, before), isTrue);
  });
}
