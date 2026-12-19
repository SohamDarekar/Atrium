import 'dart:io';

/// Builds the 102-byte magic packet for [mac]. Copied from core_networking's
/// `wol.dart` (which needs Flutter's package graph); keep the two in step.
List<int> buildMagicPacket(String mac) {
  final String hex = mac.replaceAll(RegExp(r'[:.\-]'), '');
  if (!RegExp(r'^[0-9A-Fa-f]{12}$').hasMatch(hex)) {
    throw const FormatException('Invalid MAC address');
  }
  final List<int> macBytes = <int>[
    for (int i = 0; i < 12; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];
  return <int>[
    ...List<int>.filled(6, 0xFF),
    for (int i = 0; i < 16; i++) ...macBytes,
  ];
}

/// Sends the packet three times 50 ms apart, as the Android app does.
///
/// [bindAddress] picks the interface (`ATRIUM_WOL_INTERFACE`); the
/// container needs `network_mode: host` (or macvlan) for a broadcast to
/// reach the LAN at all.
Future<void> sendWol({
  required String mac,
  String broadcastAddress = '255.255.255.255',
  int port = 9,
  String? bindAddress,
}) async {
  final List<int> packet = buildMagicPacket(mac);
  final InternetAddress? target = InternetAddress.tryParse(broadcastAddress);
  if (target == null || target.type != InternetAddressType.IPv4) {
    throw const FormatException('Broadcast address must be IPv4');
  }
  if (port < 1 || port > 65535) throw const FormatException('Bad port');
  final RawDatagramSocket socket = await RawDatagramSocket.bind(
    bindAddress == null ? InternetAddress.anyIPv4 : InternetAddress(bindAddress),
    0,
  );
  try {
    socket.broadcastEnabled = true;
    for (int i = 0; i < 3; i++) {
      socket.send(packet, target, port);
      if (i < 2) await Future<void>.delayed(const Duration(milliseconds: 50));
    }
  } finally {
    socket.close();
  }
}
