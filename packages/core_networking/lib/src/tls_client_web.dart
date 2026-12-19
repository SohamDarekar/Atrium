import 'package:dio/dio.dart';

import 'client_certificate.dart';
import 'gateway_transport_web.dart';

/// Web half of `tls_client.dart`.

/// Same rule as on dart:io; on web it only decides nothing, because every
/// instance client goes through the gateway regardless.
bool needsTlsHttpClient({required bool allowSelfSigned}) =>
    allowSelfSigned || ClientCertificateTrust.current != null;

/// Routes [dio] through the Atrium Gateway.
///
/// Called by `DioFactory` and by every service that builds its own client,
/// which makes it the one seam all instance traffic already passes. The
/// TLS flags are not sent: the gateway applies the flags registered for the
/// instance whose URL the request targets, as `SelfSignedCertTrust` and
/// `ClientCertificateTrust.presentsTo` do on Android. Redirects are followed
/// by the gateway, same origin only.
void configureTlsAdapter(
  Dio dio, {
  required bool allowSelfSigned,
  required bool presentClientCertificate,
}) {
  routeThroughGateway(dio);
}
