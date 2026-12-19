import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:test/test.dart';

void main() {
  test('cookie, origin and referer are relayed; auth headers are not', () {
    final split = splitHeaders(<String, String>{
      'Cookie': 'SID=abc',
      'Origin': 'http://10.0.0.2:8080',
      'Referer': 'http://10.0.0.2:8080/',
      'X-Api-Key': 'k',
      'Authorization': 'Basic x',
      'Proxy-Authorization': 'Basic y',
      'X-Transmission-Session-Id': 's',
    });
    expect(split.relayed.keys, containsAll(<String>['cookie', 'origin', 'referer']));
    expect(
      split.plain.keys,
      containsAll(<String>[
        'X-Api-Key',
        'Authorization',
        'Proxy-Authorization',
        'X-Transmission-Session-Id',
      ]),
    );
  });

  test('header json round-trips and is header safe', () {
    final String enc = encodeHeaderJson(<String>['a=1; Path=/', 'b=2']);
    expect(enc, matches(RegExp(r'^[A-Za-z0-9_-]+$')));
    expect(decodeHeaderJson(enc), <String>['a=1; Path=/', 'b=2']);
  });

  test('relayed header field cannot smuggle other names', () {
    final String raw = encodeHeaderJson(<String, String>{
      'cookie': 'a=b',
      'x-atrium-target': 'http://169.254.169.254/',
      'connection': 'close',
    });
    expect(readRelayedHeaders(raw), <String, String>{'cookie': 'a=b'});
    expect(readRelayedHeaders('%%%'), isEmpty);
  });

  test('originOf normalises and refuses non-http', () {
    expect(originOf(Uri.parse('HTTP://Sonarr.LAN/x')), 'http://sonarr.lan:80');
    expect(originOf(Uri.parse('https://a.b:8443')), 'https://a.b:8443');
    expect(originOf(Uri.parse('file:///etc/passwd')), isNull);
  });
}
