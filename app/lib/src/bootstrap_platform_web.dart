import 'package:core_storage/core_storage.dart';

import 'gateway/passkey_unlock_web.dart';

/// Web build: no HttpOverrides (the browser makes no direct connections);
/// the biometric lock is a Face ID passkey sign-in with the gateway.
void installPlatformHooks() {
  BiometricGate.webDelegate = PasskeyUnlock.instance;
}

/// Web build: no home-screen widgets (out of scope, see docs/PWA.md).
Future<void> startHomeWidgets() async {}
