import 'package:dio/dio.dart';
import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:web/web.dart' as web;

import 'gateway_transport_web.dart' show readCsrfCookie;
import 'wol.dart';

/// Web build: a browser has no UDP, so the Atrium Gateway, which sits on the
/// LAN, sends the packet with the same code (`wol.dart`). The MAC is
/// checked here first so a typo fails the same way it does on Android.
Future<void> sendWol({
  required String mac,
  String broadcastAddress = '255.255.255.255',
  int port = 9,
}) async {
  buildMagicPacket(mac);
  final Dio dio = Dio();
  try {
    await dio.post<dynamic>(
      '${web.window.location.origin}/gw/wol',
      data: <String, Object>{
        'mac': mac,
        'broadcast': broadcastAddress,
        'port': port,
      },
      options: Options(
        headers: <String, String>{
          if (readCsrfCookie() case final String t) GatewayProtocol.csrfHeader: t,
        },
      ),
    );
  } finally {
    dio.close();
  }
}
