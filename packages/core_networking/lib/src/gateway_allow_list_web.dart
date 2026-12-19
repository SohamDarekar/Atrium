import 'dart:async';

import 'package:core_models/core_models.dart';

import 'gateway_client_web.dart';

/// The gateway's forwarding allow-list, kept in step from the browser.
///
/// The gateway forwards only to origins of instances registered with it
/// (`PUT /gw/instances`, URLs and flags, no credentials). The app shell
/// registers every profile's instances with [setAll]; [ensure] covers an
/// instance the profiles do not hold yet, such as one being added whose
/// connection is being tested, or one whose URLs were just edited. It runs
/// from `ConnectionResolver.resolve`, which every request to an instance
/// goes through first.
class GatewayAllowList {
  GatewayAllowList._();

  static GatewayClient client = GatewayClient();

  static Map<String, Instance> _profiles = <String, Instance>{};
  static final Map<String, Instance> _extra = <String, Instance>{};
  static Map<String, String> _pushed = <String, String>{};
  static Future<void> _last = Future<void>.value();

  static String _signature(Instance i) => <Object>[
        i.kind.name,
        i.localUrl,
        i.externalUrl,
        i.urlMode.name,
        i.allowSelfSignedCerts,
        i.useClientCertificate,
      ].join('\u0000');

  /// Replaces the registered set with [instances] (every profile's).
  static Future<void> setAll(Iterable<Instance> instances) {
    _profiles = <String, Instance>{for (final Instance i in instances) i.id: i};
    _extra.removeWhere((String id, _) => _profiles.containsKey(id));
    return _push();
  }

  /// Registers [instance] if the gateway does not know it as it is now.
  static Future<void> ensure(Instance instance) {
    if (_pushed[instance.id] == _signature(instance)) return _last;
    if (_profiles[instance.id] != null &&
        _signature(_profiles[instance.id]!) == _signature(instance)) {
      return _last;
    }
    _extra[instance.id] = instance;
    return _push();
  }

  /// Forgets what was pushed, e.g. after signing in again on a gateway that
  /// was reset.
  static void reset() => _pushed = <String, String>{};

  static Future<void> _push() {
    final Future<void> next = _last.catchError((Object _) {}).then((_) async {
      final Map<String, Instance> all = <String, Instance>{..._profiles, ..._extra};
      final Map<String, String> sig = <String, String>{
        for (final MapEntry<String, Instance> e in all.entries)
          e.key: _signature(e.value),
      };
      if (_sameMap(sig, _pushed)) return;
      await client.putInstances(all.values);
      _pushed = sig;
    });
    _last = next;
    return next;
  }

  static bool _sameMap(Map<String, String> a, Map<String, String> b) {
    if (a.length != b.length) return false;
    for (final MapEntry<String, String> e in a.entries) {
      if (b[e.key] != e.value) return false;
    }
    return true;
  }
}
