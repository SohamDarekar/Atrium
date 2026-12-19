import 'dart:async';
import 'dart:io';

import 'instances.dart';
import 'upstream.dart';

/// The LAN/WAN decision, taken where the connection is made.
///
/// Same algorithm as `ConnectionResolver` in core_networking: Force modes
/// are honoured as they are; Auto with both URLs probes the LAN URL with a
/// 1.5 s limit, counts any HTTP answer (even 401 or 404) as reachable,
/// caches the verdict for 5 minutes, and otherwise uses the external URL.
/// The cache is per instance only, since the gateway sits on one network.
class GatewayResolver {
  GatewayResolver({
    required this.registry,
    required this.clients,
    this.probeTimeout = const Duration(milliseconds: 1500),
    this.cacheTtl = const Duration(minutes: 5),
    DateTime Function()? clock,
    Future<bool> Function(Uri url, GatewayInstance instance)? probe,
  })  : _now = clock ?? DateTime.now,
        _probeOverride = probe;

  final InstanceRegistry registry;
  final UpstreamClients clients;
  final Duration probeTimeout;
  final Duration cacheTtl;
  final DateTime Function() _now;
  final Future<bool> Function(Uri, GatewayInstance)? _probeOverride;
  final Map<String, (bool, DateTime)> _cache = <String, (bool, DateTime)>{};

  /// The URL to use for [instance] and whether it is the LAN one.
  Future<({Uri? url, bool local})> resolve(GatewayInstance instance) async {
    final Uri? local = instance.local;
    final Uri? external = instance.external;
    switch (instance.urlMode) {
      case 'forceLocal':
        return (url: local ?? external, local: local != null);
      case 'forceExternal':
        return (url: external ?? local, local: external == null && local != null);
    }
    if (local == null) return (url: external, local: false);
    if (external == null) return (url: local, local: true);
    final String key =
        '${instance.id}|${instance.localUrl}|${instance.useClientCertificate ? clients.certRevision : 0}';
    final (bool, DateTime)? hit = _cache[key];
    if (hit != null && _now().isBefore(hit.$2)) {
      return (url: hit.$1 ? local : external, local: hit.$1);
    }
    final bool reachable =
        await (_probeOverride?.call(local, instance) ?? _probe(local, instance));
    _cache[key] = (reachable, _now().add(cacheTtl));
    return (url: reachable ? local : external, local: reachable);
  }

  /// Drops cached verdicts for [instanceId], as `ConnectionResolver.invalidate`.
  void invalidate(String instanceId) =>
      _cache.removeWhere((String k, _) => k.startsWith('$instanceId|'));

  Future<bool> _probe(Uri url, GatewayInstance instance) async {
    final HttpClient client = clients.forInstance(instance);
    try {
      final HttpClientRequest req =
          await client.getUrl(url).timeout(probeTimeout);
      req.followRedirects = false;
      final HttpClientResponse res = await req.close().timeout(probeTimeout);
      unawaited(res.drain<void>().catchError((Object _) {}));
      return true;
    } on Object {
      return false;
    }
  }
}
