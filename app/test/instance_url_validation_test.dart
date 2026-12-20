import 'package:atrium/src/screens/instance_form_screen.dart';
import 'package:flutter_test/flutter_test.dart';

/// The instance form's URL check. Tailscale `*.ts.net` names with a port
/// (served by `tailscale serve`) must be accepted like any other host.
void main() {
  test('accepts ts.net URLs with a port, with or without a trailing slash', () {
    for (final String url in <String>[
      'https://elitedesk-node2.tail2b2da0.ts.net:3116/',
      'https://elitedesk-node2.tail2b2da0.ts.net:3116',
      '  https://elitedesk-node2.tail2b2da0.ts.net:3116/  ',
      'https://homelab.tail2b2da0.ts.net',
      'https://homelab.tail2b2da0.ts.net/',
      'https://sonarr.sohamdarekar.dev',
      'http://192.168.0.94:61208/',
      'http://100.115.104.40:3116',
      'https://seedbox.test/user/rutorrent',
    ]) {
      expect(isValidInstanceUrl(url), isTrue, reason: url);
    }
  });

  test('refuses what is not a URL, or has no host, or a port out of range', () {
    for (final String url in <String>[
      '',
      '   ',
      'elitedesk-node2.tail2b2da0.ts.net:3116',
      'https://',
      'https://:3116/',
      'https://elitedesk-node2.tail2b2da0.ts.net:99999/',
      'not a url',
    ]) {
      expect(isValidInstanceUrl(url), isFalse, reason: url);
    }
  });
}
