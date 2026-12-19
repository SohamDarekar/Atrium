import 'dart:convert';
import 'dart:math';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:pointycastle/export.dart';

final Random _rng = Random.secure();

/// [n] cryptographically random bytes.
Uint8List randomBytes(int n) =>
    Uint8List.fromList(List<int>.generate(n, (_) => _rng.nextInt(256)));

/// A random token, base64url without padding.
String randomToken([int bytes = 32]) =>
    base64Url.encode(randomBytes(bytes)).replaceAll('=', '');

/// SHA-256 of [s], hex. Tokens are stored only as this.
String hashToken(String s) => sha256.convert(utf8.encode(s)).toString();

/// Compares in time independent of where the strings differ.
bool constantTimeEquals(String a, String b) {
  final List<int> x = utf8.encode(a);
  final List<int> y = utf8.encode(b);
  int diff = x.length ^ y.length;
  for (int i = 0; i < x.length && i < y.length; i++) {
    diff |= x[i] ^ y[i];
  }
  return diff == 0;
}

/// AES-256-GCM with a random 96-bit nonce per message, for data at rest.
/// Output is `nonce || ciphertext || tag`, base64.
class DataBox {
  DataBox(List<int> key) : _key = Uint8List.fromList(key) {
    if (_key.length != 32) throw ArgumentError('key must be 32 bytes');
  }

  final Uint8List _key;

  String seal(List<int> plain, {String aad = ''}) {
    final Uint8List nonce = randomBytes(12);
    final GCMBlockCipher c = GCMBlockCipher(AESEngine())
      ..init(
        true,
        AEADParameters(
          KeyParameter(_key),
          128,
          nonce,
          Uint8List.fromList(utf8.encode(aad)),
        ),
      );
    final Uint8List out = c.process(Uint8List.fromList(plain));
    return base64.encode(<int>[...nonce, ...out]);
  }

  /// Throws [ArgumentError] / [InvalidCipherTextException] when tampered
  /// with or sealed under another key.
  Uint8List open(String sealed, {String aad = ''}) {
    final Uint8List all = base64.decode(sealed);
    if (all.length < 28) throw ArgumentError('too short');
    final GCMBlockCipher c = GCMBlockCipher(AESEngine())
      ..init(
        false,
        AEADParameters(
          KeyParameter(_key),
          128,
          all.sublist(0, 12),
          Uint8List.fromList(utf8.encode(aad)),
        ),
      );
    return c.process(all.sublist(12));
  }
}
