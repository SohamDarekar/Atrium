import 'dart:async';

import 'package:core_networking/gateway_client.dart';
import 'package:core_storage/core_storage.dart';

/// The web build's biometric lock: signing in to the gateway with this
/// device's passkey, which iOS guards with Face ID (or the passcode).
///
/// Unlocking therefore also starts a fresh short session (15 minutes idle,
/// 12 hours at most): with the lock on, a stolen session cookie is good for
/// minutes, not a month. A sign-in made a few seconds earlier by the gateway
/// sign-in screen counts, so launching does not ask twice.
class PasskeyUnlock implements UnlockDelegate {
  PasskeyUnlock._();

  static final PasskeyUnlock instance = PasskeyUnlock._();

  GatewayClient client = GatewayClient();
  DateTime? _signedInAt;
  Future<PreparedLogin>? _prepared;

  /// Called by the sign-in screen after a passkey sign-in.
  void noteSignedIn() => _signedInAt = DateTime.now();

  /// Fetches the next sign-in challenge ahead of time: Safari wants the
  /// passkey prompt raised straight from a tap, with no network wait first.
  void prefetch() {
    _prepared ??= client.prepareLogin()
      ..then((_) {}, onError: (Object _) => _prepared = null);
  }

  @override
  Future<bool> isAvailable() => GatewayClient.platformAuthenticatorAvailable();

  @override
  Future<bool> authenticate(String reason) async {
    final DateTime? at = _signedInAt;
    if (at != null && DateTime.now().difference(at) < const Duration(seconds: 30)) {
      _signedInAt = null;
      return true;
    }
    try {
      PreparedLogin p = await (_prepared ?? client.prepareLogin());
      _prepared = null;
      if (!p.fresh) p = await client.prepareLogin();
      final bool ok = await client.login(p, persist: false);
      prefetch();
      return ok;
    } on Object {
      _prepared = null;
      prefetch();
      return false;
    }
  }
}
