import 'dart:io';
import 'dart:typed_data';

import 'client_certificate.dart';

/// Opens [bytes] with [password] in a TLS context to prove they work.
/// Throws [ClientCertificateException] when they don't.
void verifyPkcs12(Uint8List bytes, String password) {
  try {
    SecurityContext()
      ..useCertificateChainBytes(bytes, password: password)
      ..usePrivateKeyBytes(bytes, password: password);
  } on Object catch (e) {
    // TlsException for a wrong password or a non-PKCS#12 file; Dart throws
    // ArgumentError for a password it can't pass to the TLS library at all
    // (over 1023 bytes).
    if (e is! TlsException && e is! ArgumentError) rethrow;
    throw const ClientCertificateException(
      ClientCertificateError.wrongPasswordOrFormat,
    );
  }
}

/// The dart:io half of [ClientCertificate].
extension ClientCertificateContext on ClientCertificate {
  /// A context that presents this certificate. Uses the platform's trusted
  /// roots unless [withTrustedRoots] is false.
  SecurityContext context({bool withTrustedRoots = true}) =>
      SecurityContext(withTrustedRoots: withTrustedRoots)
        ..useCertificateChainBytes(bytes, password: password)
        ..usePrivateKeyBytes(bytes, password: password);
}
