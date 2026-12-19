/// Settings entries for the Atrium Gateway (web build only; none on
/// Android).
library;

export 'gateway_settings_io.dart'
    if (dart.library.js_interop) 'gateway_settings_web.dart';
