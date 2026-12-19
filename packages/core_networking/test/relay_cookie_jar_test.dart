import 'package:core_networking/src/relay_cookie_jar.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  final Uri login = Uri.parse('http://qbittorrent:8080/api/v2/auth/login');
  final Uri data =
      Uri.parse('http://qbittorrent:8080/api/v2/sync/maindata?rid=0');

  test('host-only session cookie on a dotless LAN host', () {
    final RelayCookieJar jar = RelayCookieJar()
      ..save(login,
          <String>['QBT_SID_8080=abc; HttpOnly; SameSite=Strict; path=/'],);
    expect(jar.headerFor(data), 'QBT_SID_8080=abc');
    expect(jar.headerFor(Uri.parse('http://other:8080/')), isNull);
    expect(jar.headerFor(Uri.parse('http://sub.qbittorrent:8080/')), isNull);
  });

  test('replaces by name, expires, honours path and Secure', () {
    DateTime now = DateTime.utc(2026);
    final RelayCookieJar jar = RelayCookieJar(clock: () => now)
      ..save(login, <String>[
        'a=1; Path=/',
        'b=2; Path=/api/v2/torrents; Max-Age=60',
        's=3; Secure',
      ])
      ..save(login, <String>['a=9; Path=/']);
    expect(jar.headerFor(data), 'a=9');
    expect(
        jar.headerFor(
            Uri.parse('http://qbittorrent:8080/api/v2/torrents/info'),),
        'b=2; a=9',);
    expect(jar.headerFor(Uri.parse('https://qbittorrent:8080/api/v2/auth/x')),
        contains('s=3'),);
    expect(jar.headerFor(Uri.parse('http://qbittorrent:8080/api/v2/auth/x')),
        isNot(contains('s=3')),);
    now = now.add(const Duration(minutes: 2));
    expect(
        jar.headerFor(
            Uri.parse('http://qbittorrent:8080/api/v2/torrents/info'),),
        'a=9',);
    jar.save(login, <String>['a=; Path=/; Max-Age=0']);
    expect(jar.headerFor(data), isNull);
  });

  test('Domain attribute: parent allowed, foreign refused', () {
    final Uri u = Uri.parse('https://deluge.home.lan/json');
    final RelayCookieJar jar = RelayCookieJar()
      ..save(u, <String>[
        '_session_id=x; Domain=.home.lan; Path=/',
        'evil=1; Domain=plex.tv',
      ]);
    expect(
        jar.headerFor(Uri.parse('https://other.home.lan/')), '_session_id=x',);
    expect(jar.headerFor(Uri.parse('https://plex.tv/')), isNull);
  });

  test('merge keeps the caller cookie on a name clash', () {
    final RelayCookieJar jar = RelayCookieJar()
      ..save(login, <String>['a=jar; Path=/', 'b=jar; Path=/']);
    expect(jar.merge(data, 'a=caller'), 'a=caller; b=jar');
    expect(jar.merge(data, null), 'a=jar; b=jar');
    expect(RelayCookieJar().merge(data, 'x=1'), 'x=1');
  });
}
