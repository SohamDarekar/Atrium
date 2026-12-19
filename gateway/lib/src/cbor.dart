import 'dart:convert';
import 'dart:typed_data';

/// Just enough CBOR (RFC 8949) to read WebAuthn attestation objects and
/// COSE keys: unsigned/negative ints, byte and text strings, arrays, maps,
/// simple values. Indefinite lengths, tags and floats are refused, since
/// authenticators do not use them there.
Object? decodeCbor(Uint8List bytes) {
  final _Reader r = _Reader(bytes);
  final Object? v = r.value();
  return v;
}

/// Decodes one CBOR item at the start of [bytes] and returns it with the
/// number of bytes it took (authData ends with a COSE key followed by
/// optional extensions).
(Object?, int) decodeCborPrefix(Uint8List bytes) {
  final _Reader r = _Reader(bytes);
  final Object? v = r.value();
  return (v, r.pos);
}

class _Reader {
  _Reader(this.b);

  final Uint8List b;
  int pos = 0;
  int depth = 0;

  int _byte() {
    if (pos >= b.length) throw const FormatException('CBOR: truncated');
    return b[pos++];
  }

  int _uint(int info) {
    if (info < 24) return info;
    final int n = switch (info) {
      24 => 1,
      25 => 2,
      26 => 4,
      27 => 8,
      _ => throw const FormatException('CBOR: unsupported length'),
    };
    int v = 0;
    for (int i = 0; i < n; i++) {
      v = (v << 8) | _byte();
    }
    return v;
  }

  Uint8List _take(int n) {
    if (n < 0 || pos + n > b.length) {
      throw const FormatException('CBOR: truncated');
    }
    final Uint8List out = Uint8List.sublistView(b, pos, pos + n);
    pos += n;
    return Uint8List.fromList(out);
  }

  Object? value() {
    if (++depth > 16) throw const FormatException('CBOR: too deep');
    try {
      final int head = _byte();
      final int major = head >> 5;
      final int info = head & 0x1F;
      switch (major) {
        case 0:
          return _uint(info);
        case 1:
          return -1 - _uint(info);
        case 2:
          return _take(_uint(info));
        case 3:
          return utf8.decode(_take(_uint(info)));
        case 4:
          final int n = _uint(info);
          if (n > 1024) throw const FormatException('CBOR: array too long');
          return <Object?>[for (int i = 0; i < n; i++) value()];
        case 5:
          final int n = _uint(info);
          if (n > 1024) throw const FormatException('CBOR: map too long');
          final Map<Object?, Object?> m = <Object?, Object?>{};
          for (int i = 0; i < n; i++) {
            final Object? k = value();
            m[k] = value();
          }
          return m;
        case 7:
          return switch (info) {
            20 => false,
            21 => true,
            22 => null,
            _ => throw const FormatException('CBOR: unsupported simple'),
          };
        default:
          throw const FormatException('CBOR: unsupported type');
      }
    } finally {
      depth--;
    }
  }
}
