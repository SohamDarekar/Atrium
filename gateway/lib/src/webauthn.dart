import 'dart:convert';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

import 'cbor.dart';

/// Why a WebAuthn ceremony was refused.
class WebAuthnException implements Exception {
  const WebAuthnException(this.reason);
  final String reason;
  @override
  String toString() => 'WebAuthnException($reason)';
}

/// A registered passkey: what the gateway keeps to verify sign-ins.
class StoredCredential {
  StoredCredential({
    required this.id,
    required this.x,
    required this.y,
    required this.signCount,
  });

  factory StoredCredential.fromJson(Map<String, dynamic> j) =>
      StoredCredential(
        id: j['id'] as String,
        x: _b64(j['x'] as String),
        y: _b64(j['y'] as String),
        signCount: j['signCount'] as int? ?? 0,
      );

  /// Credential id, base64url.
  final String id;

  /// P-256 public key coordinates.
  final Uint8List x;
  final Uint8List y;
  int signCount;

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'x': _enc(x),
        'y': _enc(y),
        'signCount': signCount,
      };
}

/// Verifies passkey registrations and assertions for one relying party.
///
/// Supports what platform passkeys (Face ID / iCloud Keychain, Android,
/// Windows Hello) produce: ES256 keys and `none` attestation. The gateway
/// asks for `attestation: "none"`, so an attestation statement, if any, is
/// not checked: trust comes from the one-time setup code, not the
/// authenticator's make.
class WebAuthnVerifier {
  WebAuthnVerifier({required this.rpId, required this.origin});

  final String rpId;
  final String origin;

  List<int> get _rpIdHash => sha256.convert(utf8.encode(rpId)).bytes;

  /// Checks a `navigator.credentials.create()` result against [challenge]
  /// and returns the credential to store.
  StoredCredential verifyRegistration({
    required String challenge,
    required String clientDataJson,
    required String attestationObject,
  }) {
    _checkClientData(clientDataJson, 'webauthn.create', challenge);
    final Object? att = decodeCbor(_b64(attestationObject));
    if (att is! Map) throw const WebAuthnException('attestation object');
    final Object? authData = att['authData'];
    if (authData is! Uint8List) throw const WebAuthnException('authData');
    final _AuthData ad = _parseAuthData(authData, expectCredential: true);
    final Map<Object?, Object?> key = ad.coseKey!;
    if (key[1] != 2 || key[3] != -7 || key[-1] != 1) {
      throw const WebAuthnException('only ES256 (P-256) passkeys');
    }
    final Object? x = key[-2];
    final Object? y = key[-3];
    if (x is! Uint8List || y is! Uint8List || x.length != 32 || y.length != 32) {
      throw const WebAuthnException('public key');
    }
    if (!_onCurve(x, y)) throw const WebAuthnException('public key');
    return StoredCredential(
      id: _enc(ad.credentialId!),
      x: x,
      y: y,
      signCount: ad.signCount,
    );
  }

  /// Checks a `navigator.credentials.get()` result for [credential] and
  /// updates its counter. Throws [WebAuthnException] when it does not hold.
  void verifyAssertion({
    required StoredCredential credential,
    required String challenge,
    required String clientDataJson,
    required String authenticatorData,
    required String signature,
  }) {
    final Uint8List clientData =
        _checkClientData(clientDataJson, 'webauthn.get', challenge);
    final Uint8List authData = _b64(authenticatorData);
    final _AuthData ad = _parseAuthData(authData, expectCredential: false);
    final Uint8List msg = Uint8List.fromList(
      <int>[...authData, ...sha256.convert(clientData).bytes],
    );
    if (!_verifyEs256(credential, msg, _b64(signature))) {
      throw const WebAuthnException('signature');
    }
    // Synced passkeys (iCloud Keychain) always report 0; a counter that
    // runs backwards means a cloned authenticator.
    if (ad.signCount != 0 || credential.signCount != 0) {
      if (ad.signCount <= credential.signCount) {
        throw const WebAuthnException('sign counter went backwards');
      }
    }
    credential.signCount = ad.signCount;
  }

  Uint8List _checkClientData(String b64, String type, String challenge) {
    final Uint8List raw = _b64(b64);
    final Object? j;
    try {
      j = jsonDecode(utf8.decode(raw));
    } on FormatException {
      throw const WebAuthnException('clientDataJSON');
    }
    if (j is! Map) throw const WebAuthnException('clientDataJSON');
    if (j['type'] != type) throw const WebAuthnException('type');
    if (j['challenge'] is! String ||
        _strip(j['challenge'] as String) != _strip(challenge)) {
      throw const WebAuthnException('challenge');
    }
    if (j['origin'] != origin) throw const WebAuthnException('origin');
    if (j['crossOrigin'] == true) throw const WebAuthnException('crossOrigin');
    return raw;
  }

  _AuthData _parseAuthData(Uint8List d, {required bool expectCredential}) {
    if (d.length < 37) throw const WebAuthnException('authData length');
    final List<int> rp = d.sublist(0, 32);
    final List<int> want = _rpIdHash;
    for (int i = 0; i < 32; i++) {
      if (rp[i] != want[i]) throw const WebAuthnException('rpId');
    }
    final int flags = d[32];
    if (flags & 0x01 == 0) throw const WebAuthnException('user presence');
    if (flags & 0x04 == 0) {
      throw const WebAuthnException('user verification (Face ID) required');
    }
    final int count = ByteData.sublistView(d, 33, 37).getUint32(0);
    if (!expectCredential) return _AuthData(count, null, null);
    if (flags & 0x40 == 0) throw const WebAuthnException('no credential');
    if (d.length < 55) throw const WebAuthnException('authData length');
    final int idLen = ByteData.sublistView(d, 53, 55).getUint16(0);
    if (idLen == 0 || idLen > 1023 || d.length < 55 + idLen) {
      throw const WebAuthnException('credential id');
    }
    final Uint8List id = Uint8List.fromList(d.sublist(55, 55 + idLen));
    final (Object? key, _) =
        decodeCborPrefix(Uint8List.sublistView(d, 55 + idLen));
    if (key is! Map) throw const WebAuthnException('credential key');
    return _AuthData(count, id, key.cast<Object?, Object?>());
  }
}

class _AuthData {
  _AuthData(this.signCount, this.credentialId, this.coseKey);
  final int signCount;
  final Uint8List? credentialId;
  final Map<Object?, Object?>? coseKey;
}

final ECDomainParameters _p256 = ECDomainParameters('secp256r1');

/// The P-256 field prime, 2^256 - 2^224 + 2^192 + 2^96 - 1.
final BigInt _p256Prime = (BigInt.one << 256) -
    (BigInt.one << 224) +
    (BigInt.one << 192) +
    (BigInt.one << 96) -
    BigInt.one;

BigInt _int(List<int> b) =>
    b.fold(BigInt.zero, (BigInt v, int x) => (v << 8) | BigInt.from(x));

bool _onCurve(Uint8List x, Uint8List y) {
  final BigInt p = _p256Prime;
  final BigInt a = _p256.curve.a!.toBigInteger()!;
  final BigInt b = _p256.curve.b!.toBigInteger()!;
  final BigInt xi = _int(x);
  final BigInt yi = _int(y);
  if (xi >= p || yi >= p) return false;
  return (yi * yi - (xi * xi * xi + a * xi + b)) % p == BigInt.zero;
}

bool _verifyEs256(StoredCredential c, Uint8List msg, Uint8List der) {
  final ECSignature? sig = _parseDer(der);
  if (sig == null) return false;
  final ECPoint q = _p256.curve.createPoint(_int(c.x), _int(c.y));
  final Signer signer = Signer('SHA-256/ECDSA')
    ..init(false, PublicKeyParameter<ECPublicKey>(ECPublicKey(q, _p256)));
  try {
    return signer.verifySignature(msg, sig);
  } on Object {
    return false;
  }
}

/// `SEQUENCE { INTEGER r, INTEGER s }` with short-form lengths, which is
/// all a P-256 signature needs.
ECSignature? _parseDer(Uint8List d) {
  if (d.length < 8 || d[0] != 0x30 || d[1] != d.length - 2) return null;
  int i = 2;
  BigInt? readInt() {
    if (i + 2 > d.length || d[i] != 0x02) return null;
    final int len = d[i + 1];
    if (len == 0 || len > 33 || i + 2 + len > d.length) return null;
    final BigInt v = _int(d.sublist(i + 2, i + 2 + len));
    i += 2 + len;
    return v;
  }

  final BigInt? r = readInt();
  final BigInt? s = readInt();
  if (r == null || s == null || i != d.length) return null;
  final BigInt n = _p256.n;
  if (r <= BigInt.zero || r >= n || s <= BigInt.zero || s >= n) return null;
  return ECSignature(r, s);
}

String _strip(String s) => s.replaceAll('=', '');

Uint8List _b64(String s) {
  final String t = s.replaceAll('+', '-').replaceAll('/', '_').replaceAll('=', '');
  try {
    return base64Url.decode(t.padRight((t.length + 3) ~/ 4 * 4, '='));
  } on FormatException {
    throw const WebAuthnException('base64');
  }
}

String _enc(List<int> b) => base64Url.encode(b).replaceAll('=', '');
