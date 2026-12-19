import 'dart:io';
import 'dart:typed_data';

/// An IPv4 or IPv6 range.
class Cidr {
  Cidr(this.network, this.prefix);

  /// Parses `10.0.0.0/8`, `fd00::/8` or a bare address (a /32 or /128).
  factory Cidr.parse(String raw) {
    final List<String> parts = raw.trim().split('/');
    final InternetAddress addr = InternetAddress(parts.first);
    final int max = addr.rawAddress.length * 8;
    final int prefix = parts.length > 1 ? int.parse(parts[1]) : max;
    if (prefix < 0 || prefix > max) {
      throw FormatException('Bad prefix in $raw');
    }
    return Cidr(addr, prefix);
  }

  final InternetAddress network;
  final int prefix;

  bool contains(InternetAddress address) {
    final Uint8List a = _normalise(address).rawAddress;
    final Uint8List n = network.rawAddress;
    if (a.length != n.length) return false;
    int bits = prefix;
    for (int i = 0; i < n.length && bits > 0; i++) {
      final int take = bits >= 8 ? 8 : bits;
      final int mask = (0xFF << (8 - take)) & 0xFF;
      if ((a[i] & mask) != (n[i] & mask)) return false;
      bits -= take;
    }
    return true;
  }

  @override
  String toString() => '${network.address}/$prefix';
}

/// An IPv4-mapped IPv6 address (`::ffff:10.0.0.1`) as plain IPv4.
InternetAddress _normalise(InternetAddress a) {
  final Uint8List r = a.rawAddress;
  if (r.length == 16 &&
      r.sublist(0, 10).every((int b) => b == 0) &&
      r[10] == 0xFF &&
      r[11] == 0xFF) {
    return InternetAddress.fromRawAddress(r.sublist(12));
  }
  return a;
}

final List<Cidr> _nonPublic = <String>[
  '0.0.0.0/8',
  '10.0.0.0/8',
  '100.64.0.0/10', // CGNAT, Tailscale
  '127.0.0.0/8',
  '169.254.0.0/16', // link-local, cloud metadata
  '172.16.0.0/12',
  '192.0.0.0/24',
  '192.0.2.0/24',
  '192.168.0.0/16',
  '198.18.0.0/15',
  '198.51.100.0/24',
  '203.0.113.0/24',
  '224.0.0.0/4',
  '240.0.0.0/4',
  '::/128',
  '::1/128',
  'fc00::/7', // ULA
  'fe80::/10', // link-local
  'ff00::/8',
  '64:ff9b::/96',
  '2001:db8::/32',
].map(Cidr.parse).toList();

final List<Cidr> _linkLocal = <String>[
  '169.254.0.0/16',
  'fe80::/10',
  'fd00:ec2::/32', // AWS IMDS over IPv6
].map(Cidr.parse).toList();

/// Whether [a] is a routable public address.
bool isPublicAddress(InternetAddress a) =>
    !_nonPublic.any((Cidr c) => c.contains(a));

/// Link-local and cloud-metadata addresses (169.254.169.254 lives here).
bool isLinkLocalOrMetadata(InternetAddress a) =>
    _linkLocal.any((Cidr c) => c.contains(a));

/// Whether [a] falls in any of [ranges].
bool inAny(InternetAddress a, List<Cidr> ranges) =>
    ranges.any((Cidr c) => c.contains(a));
