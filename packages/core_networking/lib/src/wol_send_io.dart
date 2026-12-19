import 'dart:io';

import 'wol.dart';

/// Sends the Wake-on-LAN magic packet for [mac] to
/// [broadcastAddress]:[port] over UDP.
///
/// WOL is fire-and-forget: there is no acknowledgement, and consumer
/// networks drop broadcast frames often enough that a single datagram is
/// unreliable, so the packet is sent three times with a short gap.
/// Exceptions (invalid MAC, socket errors) propagate to the caller; the UI
/// layer turns them into a snackbar.
Future<void> sendWol({
  required String mac,
  String broadcastAddress = '255.255.255.255',
  int port = 9,
}) async {
  final List<int> packet = buildMagicPacket(mac);
  final RawDatagramSocket socket =
      await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  try {
    socket.broadcastEnabled = true;
    final InternetAddress target = InternetAddress(broadcastAddress);
    for (int i = 0; i < 3; i++) {
      socket.send(packet, target, port);
      if (i < 2) {
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
  } finally {
    socket.close();
  }
}
