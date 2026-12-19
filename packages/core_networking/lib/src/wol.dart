export 'wol_send_io.dart' if (dart.library.js_interop) 'wol_send_web.dart';

/// Builds the 102-byte Wake-on-LAN magic packet for [mac].
///
/// Accepts the common MAC notations: `AA:BB:CC:DD:EE:FF`,
/// `aa-bb-cc-dd-ee-ff`, `aabb.ccdd.eeff`, or bare 12-hex `aabbccddeeff`
/// (case-insensitive). Anything else throws a [FormatException].
///
/// The packet is 6 bytes of `0xFF` followed by the 6 MAC bytes repeated
/// 16 times.
List<int> buildMagicPacket(String mac) {
  final String hex = mac.replaceAll(RegExp(r'[:.\-]'), '');
  if (!RegExp(r'^[0-9A-Fa-f]{12}$').hasMatch(hex)) {
    throw const FormatException('Invalid MAC address');
  }
  final List<int> macBytes = <int>[
    for (int i = 0; i < 12; i += 2)
      int.parse(hex.substring(i, i + 2), radix: 16),
  ];
  return <int>[
    ...List<int>.filled(6, 0xFF),
    for (int i = 0; i < 16; i++) ...macBytes,
  ];
}
