import 'dart:io';

import 'package:meta/meta.dart';

import 'self_signed_cert_trust.dart';

/// Global [HttpOverrides] that permits self-signed TLS certificates for hosts
/// registered in [SelfSignedCertTrust].
class AtriumHttpOverrides extends HttpOverrides {
  AtriumHttpOverrides();

  @override
  HttpClient createHttpClient(SecurityContext? context) {
    // No client certificate here: only clients built for an instance that
    // opted in present it, never a default client.
    final HttpClient client = super.createHttpClient(context);
    client.badCertificateCallback = badCertificateCallback;
    return client;
  }

  /// Verification callback applied to [HttpClient.badCertificateCallback].
  ///
  /// Exposed for testing because `badCertificateCallback` on `dart:io`'s
  /// [HttpClient] is a write-only setter without a getter in the Dart SDK.
  @visibleForTesting
  static bool badCertificateCallback(
    X509Certificate cert,
    String host,
    int port,
  ) {
    return SelfSignedCertTrust.allows(host: host, port: port);
  }
}
