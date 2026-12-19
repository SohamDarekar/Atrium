/// Web build: Wake-on-LAN is not offered (a browser has no UDP, and this
/// deployment's gateway does not send packets for it). The screen and the
/// dashboard widget are hidden on the web, so this is never reached.
Future<void> sendWol({
  required String mac,
  String broadcastAddress = '255.255.255.255',
  int port = 9,
}) async {
  throw UnsupportedError('Wake-on-LAN is not available in the web app');
}
