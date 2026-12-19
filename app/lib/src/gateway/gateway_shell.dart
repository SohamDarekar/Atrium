/// The web build's gate in front of the app: gateway setup, sign-in, and
/// keeping the gateway's allow-list in step with the profiles. On Android
/// it is the app itself.
library;

export 'gateway_shell_io.dart'
    if (dart.library.js_interop) 'gateway_shell_web.dart';
