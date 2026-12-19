import 'dart:typed_data';

import 'package:core_storage/core_storage.dart';

import 'client_certificate.dart';
import 'gateway_client_web.dart';

/// The web build's client-certificate store: the Atrium Gateway.
///
/// The browser cannot present a certificate, so the gateway does, and it
/// needs the file. [save] sends the file and its password to the gateway,
/// which opens it (refusing a wrong password), seals it at rest and from
/// then on presents it to the instances that opted in. Neither the file nor
/// the password is kept in the browser. [load] returns a stand-in carrying
/// only the file name and import time, which is all the app shows and all
/// `ClientCertificateTrust` needs to know a certificate exists.
class GatewayCertificateStore extends ClientCertificateStore {
  GatewayCertificateStore({GatewayClient? client})
      : _client = client ?? GatewayClient(),
        super(AtriumSecureStorage());

  final GatewayClient _client;

  @override
  Future<ClientCertificate?> load() async {
    final Map<String, dynamic> d = await _client.certificate();
    if (d['present'] != true) return null;
    return _standIn(d);
  }

  @override
  Future<void> save(ClientCertificate certificate) async {
    try {
      await _client.uploadCertificate(
        bytes: certificate.bytes,
        password: certificate.password,
        fileName: certificate.fileName,
      );
    } on GatewayClientException catch (e) {
      if (e.status == 400) {
        throw const ClientCertificateException(
          ClientCertificateError.wrongPasswordOrFormat,
        );
      }
      rethrow;
    }
  }

  @override
  Future<void> remove() async => _client.removeCertificate();

  static ClientCertificate _standIn(Map<String, dynamic> d) =>
      ClientCertificate.validate(
        // Never used on the web (no SecurityContext); non-empty so the
        // shared validate accepts it.
        bytes: Uint8List(1),
        password: '',
        fileName: '${d['fileName'] ?? 'certificate.p12'}',
        now: DateTime.tryParse('${d['importedAt']}') ?? DateTime.now(),
      );

  /// What [save] leaves the app holding: the same stand-in, without the
  /// file or password.
  static ClientCertificate standInFor(ClientCertificate c) =>
      ClientCertificate.validate(
        bytes: Uint8List(1),
        password: '',
        fileName: c.fileName,
        now: c.importedAt,
      );
}
