import 'package:gateway_protocol/gateway_protocol.dart';

import 'store.dart';

/// What the gateway knows about one of the app's instances: where it lives
/// and how to talk TLS to it. Never credentials: those stay on the phone and
/// ride each request as they do on Android.
class GatewayInstance {
  GatewayInstance({
    required this.id,
    required this.name,
    required this.kind,
    required this.localUrl,
    required this.externalUrl,
    required this.urlMode,
    required this.allowSelfSigned,
    required this.useClientCertificate,
  });

  factory GatewayInstance.fromJson(Map<String, dynamic> j) => GatewayInstance(
        id: _str(j['id'], 64),
        name: _str(j['name'], 80),
        kind: _str(j['kind'], 40),
        localUrl: _url(j['localUrl']),
        externalUrl: _url(j['externalUrl']),
        urlMode: switch (j['urlMode']) {
          'forceLocal' => 'forceLocal',
          'forceExternal' => 'forceExternal',
          _ => 'auto',
        },
        allowSelfSigned: j['allowSelfSignedCerts'] == true,
        useClientCertificate: j['useClientCertificate'] == true,
      );

  final String id;
  final String name;
  final String kind;
  final String localUrl;
  final String externalUrl;

  /// `auto`, `forceLocal` or `forceExternal`, as `UrlMode` names them.
  final String urlMode;
  final bool allowSelfSigned;
  final bool useClientCertificate;

  Uri? get local => _parse(localUrl);
  Uri? get external => _parse(externalUrl);

  Map<String, dynamic> toJson() => <String, dynamic>{
        'id': id,
        'name': name,
        'kind': kind,
        'localUrl': localUrl,
        'externalUrl': externalUrl,
        'urlMode': urlMode,
        'allowSelfSignedCerts': allowSelfSigned,
        'useClientCertificate': useClientCertificate,
      };

  static String _str(Object? v, int max) {
    final String s = v is String ? v.trim() : '';
    if (s.isEmpty) throw const FormatException('missing field');
    return s.length > max ? s.substring(0, max) : s;
  }

  /// Keeps an http(s) URL without user info (credentials have no business
  /// on the gateway's disk; the client sends them per request).
  static String _url(Object? v) {
    if (v is! String || v.trim().isEmpty) return '';
    final Uri? u = Uri.tryParse(v.trim());
    if (u == null || originOf(u) == null) return '';
    return u.replace(userInfo: '').toString();
  }

  static Uri? _parse(String raw) {
    if (raw.isEmpty) return null;
    final Uri? u = Uri.tryParse(raw);
    return u == null || originOf(u) == null ? null : u;
  }
}

/// Which instance a request target belongs to, and through which of its URLs.
class InstanceMatch {
  InstanceMatch(this.instance, {required this.viaLocal});
  final GatewayInstance instance;

  /// Matched the LAN URL (else the external one).
  final bool viaLocal;
}

/// The allow-list: every instance the app registered.
class InstanceRegistry {
  InstanceRegistry(this._store);

  final JsonStore _store;

  List<GatewayInstance> get all => <GatewayInstance>[
        for (final Object? v
            in (_store.read('instances')['items'] as List?) ?? <Object?>[])
          GatewayInstance.fromJson((v! as Map).cast<String, dynamic>()),
      ];

  /// Replaces the registered set. At most 500 instances.
  void replace(List<GatewayInstance> items) {
    if (items.length > 500) throw const FormatException('too many instances');
    _store.write('instances', <String, dynamic>{
      'items': <Map<String, dynamic>>[
        for (final GatewayInstance i in items) i.toJson(),
      ],
    });
  }

  GatewayInstance? byId(String id) =>
      all.where((GatewayInstance i) => i.id == id).firstOrNull;

  /// The instance [target] belongs to: same scheme, host and port as one of
  /// its URLs (the allow-list is by origin, as on Android). Among those, the
  /// one whose base path the target is under wins, longest first, so two
  /// services under one host on different sub-paths keep their own TLS
  /// settings (the rule `ArtworkHeaders` applies on the phone).
  InstanceMatch? match(Uri target) {
    final String? origin = originOf(target);
    if (origin == null) return null;
    InstanceMatch? best;
    int bestLen = -2;
    for (final GatewayInstance i in all) {
      for (final (Uri? base, bool local) in <(Uri?, bool)>[
        (i.local, true),
        (i.external, false),
      ]) {
        if (base == null || originOf(base) != origin) continue;
        final String basePath =
            base.path.endsWith('/') ? base.path : '${base.path}/';
        final String path = target.path.isEmpty ? '/' : target.path;
        final bool under = basePath == '/' ||
            path == base.path ||
            path.startsWith(basePath);
        final int score = under ? basePath.length : -1;
        if (score > bestLen) {
          bestLen = score;
          best = InstanceMatch(i, viaLocal: local);
        }
      }
    }
    return best;
  }
}
