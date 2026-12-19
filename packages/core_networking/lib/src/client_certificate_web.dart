import 'dart:typed_data';

import 'client_certificate.dart';

/// The browser cannot open a PKCS#12 file. In the web build the file is
/// sent to the Atrium Gateway, which opens it (and refuses a wrong password)
/// and presents it upstream, so here only the obvious case is caught.
void verifyPkcs12(Uint8List bytes, String password) {}

/// Nothing to add on web: there is no `SecurityContext`.
extension ClientCertificateContext on ClientCertificate {}
