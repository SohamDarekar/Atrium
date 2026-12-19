import 'dart:convert';

import 'package:atrium_gateway/atrium_gateway.dart';
import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:shelf/shelf.dart';
import 'package:test/test.dart';

import 'helpers.dart';

void main() {
  Map<String, String> session(Gateway g) {
    final ({String cookie, String csrf}) s = signIn(g);
    return <String, String>{'cookie': s.cookie, GatewayProtocol.csrfHeader: s.csrf};
  }

  Future<Map<String, dynamic>> json(Response r) async =>
      (jsonDecode(await r.readAsString()) as Map).cast<String, dynamic>();

  test('a share token can only add to the inbox, and the app takes it', () async {
    final List<String> logs = <String>[];
    final Gateway g = makeGateway(logs: logs);
    final Map<String, String> s = session(g);

    // Tokens are made only with a session.
    expect((await g.handler(gwRequest('POST', '/gw/share/tokens', body: '{}'))).statusCode, 401);
    final Map<String, dynamic> t = await json(await g.handler(
        gwRequest('POST', '/gw/share/tokens', headers: s, body: '{"name":"iPhone"}'),),);
    final String token = t['token'] as String;

    // No token, a wrong one: refused.
    expect((await g.handler(gwRequest('POST', '/gw/share', body: '{"text":"x"}'))).statusCode, 401);
    expect((await g.handler(gwRequest('POST', '/gw/share',
        headers: <String, String>{'authorization': 'Bearer ats_nope'}, body: '{"text":"x"}',),)).statusCode, 401,);

    final Map<String, String> bearer = <String, String>{'authorization': 'Bearer $token'};
    expect((await g.handler(gwRequest('POST', '/gw/share', headers: bearer,
        body: jsonEncode(<String, String>{'text': 'magnet:?xt=urn:btih:abc'}),),)).statusCode, 200,);
    expect((await g.handler(gwRequest('POST', '/gw/share', headers: bearer,
        body: jsonEncode(<String, String>{'file': base64.encode(<int>[1, 2, 3]), 'name': 'a.torrent'}),),)).statusCode, 200,);

    // The token cannot read the inbox or reach anything else.
    expect((await g.handler(gwRequest('POST', '/gw/share/take', headers: bearer))).statusCode, 401);
    expect((await g.handler(gwRequest('GET', '/gw/fwd', headers: bearer))).statusCode, 401);

    final Map<String, dynamic> taken =
        await json(await g.handler(gwRequest('POST', '/gw/share/take', headers: s)));
    final List<dynamic> items = taken['items'] as List<dynamic>;
    expect(items, hasLength(2));
    expect((items[0] as Map)['value'], 'magnet:?xt=urn:btih:abc');
    expect((items[1] as Map)['name'], 'a.torrent');
    expect((await json(await g.handler(gwRequest('POST', '/gw/share/take', headers: s))))['items'] as List, isEmpty);

    // Listing never shows the token; revoking stops it.
    final Map<String, dynamic> list =
        await json(await g.handler(gwRequest('GET', '/gw/share/tokens', headers: s)));
    expect(jsonEncode(list), isNot(contains(token)));
    await g.handler(gwRequest('DELETE', '/gw/share/tokens/${t['id']}', headers: s));
    expect((await g.handler(gwRequest('POST', '/gw/share', headers: bearer, body: '{"text":"x"}'))).statusCode, 401);
    expect(logs.join('\n'), isNot(contains(token)));
    expect(logs.join('\n'), isNot(contains('btih')));
  });

  test('inbox expires, caps items and sizes', () async {
    DateTime now = DateTime.utc(2026);
    final Gateway g = makeGateway(clock: () => now);
    final String token = g.shares.createToken('x').token;
    final Map<String, String> bearer = <String, String>{'authorization': 'Bearer $token'};
    for (int i = 0; i < ShareInbox.maxItems; i++) {
      g.shares.add(<String, dynamic>{'text': 'item $i'});
    }
    expect((await g.handler(gwRequest('POST', '/gw/share', headers: bearer, body: '{"text":"x"}'))).statusCode, 429);
    expect((await g.handler(gwRequest('POST', '/gw/share', headers: bearer, body: '{}'))).statusCode, 400);
    now = now.add(const Duration(hours: 25));
    expect(g.shares.take(), isEmpty);
  });
}
