/// Web build: no HttpOverrides (the browser makes no direct connections).
void installPlatformHooks() {}

/// Web build: no home-screen widgets (out of scope, see docs/PWA.md).
Future<void> startHomeWidgets() async {}
