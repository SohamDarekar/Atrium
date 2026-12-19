import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'crypto_box.dart';
import 'instances.dart';
import 'store.dart';

/// The client certificate, kept sealed in the store and presented to the
/// instances that opted in. Same role as `ClientCertificateTrust` on Android.
class CertificateVault {
  CertificateVault(this._store) {
    _load();
  }

  final JsonStore _store;
  Uint8List? _bytes;
  String? _password;
  int revision = 0;

  bool get loaded => _bytes != null;

  /// Short stable id of the loaded certificate ('none' without one).
  String get fingerprint =>
      _bytes == null ? 'none' : hashToken(base64.encode(_bytes!)).substring(0, 16);

  void _load() {
    final Map<String, dynamic> doc = _store.read('clientCert');
    if (doc['bytes'] is String && doc['password'] is String) {
      _bytes = base64.decode(doc['bytes'] as String);
      _password = doc['password'] as String;
    }
  }

  /// Metadata only, never the file or password.
  Map<String, dynamic> describe() {
    final Map<String, dynamic> doc = _store.read('clientCert');
    if (!loaded) return <String, dynamic>{'present': false};
    return <String, dynamic>{
      'present': true,
      'fileName': doc['fileName'],
      'importedAt': doc['importedAt'],
      'fingerprint': fingerprint,
    };
  }

  /// Opens the file to prove the password, then keeps it. Throws
  /// [FormatException] when the file or password is wrong.
  void save(Uint8List bytes, String password, String fileName) {
    if (bytes.isEmpty) throw const FormatException('empty');
    try {
      _contextFor(bytes, password);
    } on Object {
      throw const FormatException('wrong password or not PKCS#12');
    }
    _store.write('clientCert', <String, dynamic>{
      'bytes': base64.encode(bytes),
      'password': password,
      'fileName': fileName,
      'importedAt': DateTime.now().toUtc().toIso8601String(),
    });
    _bytes = bytes;
    _password = password;
    revision++;
  }

  void remove() {
    _store.write('clientCert', <String, dynamic>{});
    _bytes = null;
    _password = null;
    revision++;
  }

  SecurityContext? context() =>
      _bytes == null ? null : _contextFor(_bytes!, _password!);

  static SecurityContext _contextFor(Uint8List b, String p) =>
      SecurityContext(withTrustedRoots: true)
        ..useCertificateChainBytes(b, password: p)
        ..usePrivateKeyBytes(b, password: p);
}

/// `HttpClient`s for upstream calls, one per TLS configuration.
///
/// Mirrors `buildTlsHttpClient` in core_networking's `tls_client_io.dart`:
/// an instance that allows self-signed certificates accepts any; otherwise a
/// bad certificate is accepted only for a host some instance trusts
/// (`SelfSignedCertTrust` is host-scoped too). The certificate is presented
/// only by clients built for an instance that opted in.
class UpstreamClients {
  UpstreamClients(this._registry, this._vault);

  final InstanceRegistry _registry;
  final CertificateVault _vault;
  final Map<String, HttpClient> _clients = <String, HttpClient>{};
  int _builtFor = -1;

  /// Changes whenever the client certificate does.
  int get certRevision => _vault.revision;

  HttpClient forInstance(GatewayInstance? instance) {
    final bool selfSigned = instance?.allowSelfSigned ?? false;
    final bool cert =
        (instance?.useClientCertificate ?? false) && _vault.loaded;
    if (_builtFor != _vault.revision) {
      for (final HttpClient c in _clients.values) {
        c.close(force: true);
      }
      _clients.clear();
      _builtFor = _vault.revision;
    }
    final String key = '${instance == null ? 'public' : 'inst'}|$selfSigned|$cert';
    return _clients[key] ??= _build(
      public: instance == null,
      selfSigned: selfSigned,
      cert: cert,
    );
  }

  HttpClient _build({
    required bool public,
    required bool selfSigned,
    required bool cert,
  }) {
    final HttpClient c = HttpClient(
      context: cert ? _vault.context() : SecurityContext(withTrustedRoots: true),
    )
      ..autoUncompress = true
      ..idleTimeout = const Duration(seconds: 15)
      ..userAgent = null;
    if (public) {
      c.badCertificateCallback = (X509Certificate _, String __, int ___) => false;
    } else if (selfSigned) {
      c.badCertificateCallback = (X509Certificate _, String __, int ___) => true;
    } else {
      c.badCertificateCallback = (X509Certificate _, String host, int __) =>
          _trustedHosts().contains(host.toLowerCase());
    }
    return c;
  }

  Set<String> _trustedHosts() => <String>{
        for (final GatewayInstance i in _registry.all)
          if (i.allowSelfSigned)
            for (final Uri? u in <Uri?>[i.local, i.external])
              if (u != null) u.host.toLowerCase(),
      };

  void closeAll() {
    for (final HttpClient c in _clients.values) {
      c.close(force: true);
    }
    _clients.clear();
  }
}
