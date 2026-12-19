import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:atrium_gateway/atrium_gateway.dart';
import 'package:crypto/crypto.dart';
import 'package:gateway_protocol/gateway_protocol.dart';
import 'package:pointycastle/export.dart';
import 'package:shelf/shelf.dart';

const String testOrigin = 'https://atrium.test';

/// A gateway on a temp data dir, with a web root holding an index.html.
Gateway makeGateway({
  Future<List<InternetAddress>> Function(String host)? lookup,
  List<String>? logs,
  String? setupToken,
  int maxUpload = 1024 * 1024,
  DateTime Function()? clock,
  int authBurst = 1000,
  UpstreamOverrides? overrides,
  SecurityContext Function()? upstreamTrustRoots,
}) {
  final Directory dir = Directory.systemTemp.createTempSync('atrium_gw_');
  Directory('${dir.path}/web').createSync();
  File('${dir.path}/web/index.html').writeAsStringSync('<html>app</html>');
  File('${dir.path}/web/main.dart.js').writeAsStringSync('// js');
  return Gateway(
    GatewayConfig(
      publicUrl: Uri.parse(testOrigin),
      dataDir: '${dir.path}/data',
      dataKey: List<int>.filled(32, 7),
      webRoot: '${dir.path}/web',
      setupToken: setupToken,
      maxUploadBytes: maxUpload,
      upstreamOverrides: overrides,
    ),
    log: (String l) => logs?.add(l),
    lookup: lookup,
    clock: clock,
    authBurst: authBurst,
    upstreamTrustRoots: upstreamTrustRoots,
  );
}

/// A session for tests: the proxy path issues one without a passkey.
({String cookie, String csrf}) signIn(Gateway g) {
  final IssuedSession s = g.auth.proxySession('test');
  return (
    cookie: '${GatewayProtocol.sessionCookie}=${s.token}',
    csrf: s.session.csrf,
  );
}

Request gwRequest(
  String method,
  String path, {
  Map<String, String> headers = const <String, String>{},
  Object? body,
}) =>
    Request(
      method,
      Uri.parse('$testOrigin$path'),
      headers: headers,
      body: body,
    );

// --- a software passkey ----------------------------------------------------

/// Minimal CBOR encoder for the test authenticator.
List<int> cbor(Object? v) {
  List<int> head(int major, int n) {
    if (n < 24) return <int>[(major << 5) | n];
    if (n < 256) return <int>[(major << 5) | 24, n];
    return <int>[(major << 5) | 25, n >> 8, n & 0xFF];
  }

  if (v is int) return v >= 0 ? head(0, v) : head(1, -1 - v);
  if (v is String) {
    final List<int> b = utf8.encode(v);
    return <int>[...head(3, b.length), ...b];
  }
  if (v is List<int>) return <int>[...head(2, v.length), ...v];
  if (v is Map) {
    return <int>[
      ...head(5, v.length),
      for (final MapEntry<dynamic, dynamic> e in v.entries) ...<int>[
        ...cbor(e.key),
        ...cbor(e.value),
      ],
    ];
  }
  throw ArgumentError(v);
}

String b64u(List<int> b) => base64Url.encode(b).replaceAll('=', '');

List<int> _be(BigInt v, int len) {
  final List<int> out = List<int>.filled(len, 0);
  for (int i = len - 1; i >= 0; i--) {
    out[i] = (v & BigInt.from(0xFF)).toInt();
    v = v >> 8;
  }
  return out;
}

List<int> _derInt(BigInt v) {
  List<int> b = _be(v, 32);
  while (b.length > 1 && b[0] == 0 && b[1] < 0x80) {
    b = b.sublist(1);
  }
  if (b[0] >= 0x80) b = <int>[0, ...b];
  return <int>[0x02, b.length, ...b];
}

/// A platform authenticator in software: ES256 key, UV flag set.
class SoftPasskey {
  SoftPasskey({this.rpId = 'atrium.test', this.origin = testOrigin}) {
    final ECKeyGenerator gen = ECKeyGenerator()
      ..init(
        ParametersWithRandom<ECKeyGeneratorParameters>(
          ECKeyGeneratorParameters(ECDomainParameters('secp256r1')),
          FortunaRandom()..seed(KeyParameter(Uint8List.fromList(randomBytes(32)))),
        ),
      );
    final AsymmetricKeyPair<PublicKey, PrivateKey> kp = gen.generateKeyPair();
    _pub = kp.publicKey as ECPublicKey;
    _priv = kp.privateKey as ECPrivateKey;
  }

  final String rpId;
  final String origin;
  late final ECPublicKey _pub;
  late final ECPrivateKey _priv;
  final List<int> credentialId = randomBytes(16);
  int counter = 0;
  int flags = 0x05; // UP | UV

  List<int> get _rpHash => sha256.convert(utf8.encode(rpId)).bytes;

  String clientData(String type, String challenge, {String? originOverride}) {
    final Map<String, Object> data = <String, Object>{
      'type': type,
      'challenge': challenge,
      'origin': originOverride ?? origin,
      'crossOrigin': false,
    };
    return b64u(utf8.encode(jsonEncode(data)));
  }

  Map<String, String> register(String challenge) {
    final List<int> cose = cbor(<int, Object>{
      1: 2,
      3: -7,
      -1: 1,
      -2: _be(_pub.Q!.x!.toBigInteger()!, 32),
      -3: _be(_pub.Q!.y!.toBigInteger()!, 32),
    });
    final List<int> authData = <int>[
      ..._rpHash,
      flags | 0x40,
      ...List<int>.filled(4, 0),
      ...List<int>.filled(16, 0),
      credentialId.length >> 8,
      credentialId.length & 0xFF,
      ...credentialId,
      ...cose,
    ];
    final List<int> att = cbor(<String, Object>{
      'fmt': 'none',
      'attStmt': <String, Object>{},
      'authData': authData,
    });
    return <String, String>{
      'clientDataJSON': clientData('webauthn.create', challenge),
      'attestationObject': b64u(att),
    };
  }

  Map<String, String> assert_(String challenge, {String? originOverride}) {
    final List<int> authData = <int>[
      ..._rpHash,
      flags,
      0,
      0,
      0,
      counter,
    ];
    final String cd =
        clientData('webauthn.get', challenge, originOverride: originOverride);
    final List<int> msg = <int>[
      ...authData,
      ...sha256.convert(base64Url.decode(base64Url.normalize(cd))).bytes,
    ];
    final Signer signer = Signer('SHA-256/DET-ECDSA')
      ..init(true, PrivateKeyParameter<ECPrivateKey>(_priv));
    final ECSignature sig =
        signer.generateSignature(Uint8List.fromList(msg)) as ECSignature;
    final List<int> r = _derInt(sig.r);
    final List<int> s = _derInt(sig.s);
    return <String, String>{
      'id': b64u(credentialId),
      'clientDataJSON': cd,
      'authenticatorData': b64u(authData),
      'signature': b64u(<int>[0x30, r.length + s.length, ...r, ...s]),
    };
  }
}
