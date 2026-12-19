import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';

import 'net_policy.dart';
import 'overrides.dart';

/// Gateway settings, read from the environment (see `.env.example`).
class GatewayConfig {
  GatewayConfig({
    required this.publicUrl,
    required this.dataDir,
    required this.dataKey,
    required this.webRoot,
    this.port = 8080,
    this.bindAddress = '0.0.0.0',
    this.setupToken,
    this.allowedCidrs = const <Cidr>[],
    this.trustedProxies = const <Cidr>[],
    this.trustedProxyAuthHeader,
    this.extraPublicHosts = const <String>{},
    this.maxUploadBytes = 64 * 1024 * 1024,
    this.maxDownloadBytes = 256 * 1024 * 1024,
    this.fontProxy = true,
    UpstreamOverrides? upstreamOverrides,
  }) : upstreamOverrides = upstreamOverrides ?? UpstreamOverrides.none;

  /// Reads the environment. Throws [StateError] naming what is missing.
  factory GatewayConfig.fromEnvironment([Map<String, String>? env]) {
    final Map<String, String> e = env ?? Platform.environment;
    String? get(String k) {
      final String? v = e[k]?.trim();
      return v == null || v.isEmpty ? null : v;
    }

    final String? publicUrl = get('ATRIUM_PUBLIC_URL');
    if (publicUrl == null) {
      throw StateError('ATRIUM_PUBLIC_URL is required, e.g. '
          'https://atrium.example.com');
    }
    final Uri public = Uri.parse(publicUrl);
    if (public.scheme != 'https' && public.host != 'localhost') {
      throw StateError('ATRIUM_PUBLIC_URL must be https (passkeys and '
          'Secure cookies need it)');
    }
    final String? key = get('ATRIUM_DATA_KEY');
    if (key == null || key.length < 16) {
      throw StateError('ATRIUM_DATA_KEY is required: 32 random bytes, '
          'base64 (openssl rand -base64 32)');
    }
    List<Cidr> cidrs(String? raw) => raw == null
        ? const <Cidr>[]
        : raw
            .split(RegExp(r'[,\s]+'))
            .where((String s) => s.isNotEmpty)
            .map(Cidr.parse)
            .toList();
    final String? proxyAuth = get('ATRIUM_TRUSTED_PROXY_AUTH')?.toLowerCase();
    if (proxyAuth != null && get('ATRIUM_TRUSTED_PROXIES') == null) {
      // An identity header is only as trustworthy as the list of who may
      // send it, so that list must be spelled out rather than defaulted.
      throw StateError('ATRIUM_TRUSTED_PROXY_AUTH needs ATRIUM_TRUSTED_PROXIES '
          '(the address of the proxy that sets the header)');
    }
    final UpstreamOverrides overrides;
    try {
      overrides = UpstreamOverrides.parse(get('ATRIUM_UPSTREAM_OVERRIDES'));
    } on FormatException catch (e) {
      throw StateError('ATRIUM_UPSTREAM_OVERRIDES: ${e.message} '
          '(${e.source})');
    }
    int mb(String k, int fallback) =>
        (int.tryParse(get(k) ?? '') ?? fallback) * 1024 * 1024;

    return GatewayConfig(
      publicUrl: Uri.parse('${public.scheme}://${public.authority}'),
      dataDir: get('ATRIUM_DATA_DIR') ?? '/data',
      dataKey: deriveDataKey(key),
      webRoot: get('ATRIUM_WEB_ROOT') ?? '/app/web',
      port: int.tryParse(get('PORT') ?? '') ?? 8080,
      bindAddress: get('ATRIUM_BIND') ?? '0.0.0.0',
      setupToken: get('ATRIUM_SETUP_TOKEN'),
      allowedCidrs: cidrs(get('ATRIUM_ALLOWED_CIDRS')),
      // Traefik on the same host or on a Docker network, by default.
      trustedProxies: cidrs(
        get('ATRIUM_TRUSTED_PROXIES') ?? '127.0.0.0/8,::1/128,172.16.0.0/12',
      ),
      trustedProxyAuthHeader: proxyAuth,
      extraPublicHosts: (get('ATRIUM_PUBLIC_HOSTS') ?? '')
          .split(RegExp(r'[,\s]+'))
          .where((String s) => s.isNotEmpty)
          .map((String s) => s.toLowerCase())
          .toSet(),
      maxUploadBytes: mb('ATRIUM_MAX_UPLOAD_MB', 64),
      maxDownloadBytes: mb('ATRIUM_MAX_DOWNLOAD_MB', 256),
      fontProxy: get('ATRIUM_FONT_PROXY') != 'off',
      upstreamOverrides: overrides,
    );
  }

  /// Origin the app is served from: the WebAuthn origin and relying party.
  final Uri publicUrl;
  final String dataDir;

  /// 32-byte key for data at rest.
  final List<int> dataKey;
  final String webRoot;
  final int port;
  final String bindAddress;
  final String? setupToken;

  /// When non-empty, only clients from these ranges are served at all.
  final List<Cidr> allowedCidrs;

  /// Peers whose `X-Forwarded-For` (and identity header) are believed.
  final List<Cidr> trustedProxies;

  /// Header carrying an identity set by Authelia / Cloudflare Access, which
  /// then replaces the passkey session. Only honoured from [trustedProxies].
  final String? trustedProxyAuthHeader;

  final Set<String> extraPublicHosts;
  final int maxUploadBytes;
  final int maxDownloadBytes;

  /// Fetch Flutter's fallback fonts from fonts.gstatic.com server-side
  /// (`ATRIUM_FONT_PROXY=off` to disable: missing glyphs then stay blank).
  final bool fontProxy;

  /// Where to connect for some upstream names (`ATRIUM_UPSTREAM_OVERRIDES`).
  final UpstreamOverrides upstreamOverrides;

  /// The WebAuthn relying party id: the public host.
  String get rpId => publicUrl.host;

  /// The origin string browsers put in clientDataJSON and `Origin`.
  String get origin =>
      '${publicUrl.scheme}://${publicUrl.host}${publicUrl.hasPort && publicUrl.port != 443 && publicUrl.port != 80 ? ':${publicUrl.port}' : ''}';
}

/// 32 bytes from [raw]: base64 of exactly 32 bytes is used as is, anything
/// else is hashed, so a passphrase also works.
List<int> deriveDataKey(String raw) {
  try {
    final List<int> b = base64.decode(raw);
    if (b.length == 32) return b;
  } on FormatException {
    // Not base64: hash it below.
  }
  return sha256.convert(utf8.encode('atrium-data-key:$raw')).bytes;
}
