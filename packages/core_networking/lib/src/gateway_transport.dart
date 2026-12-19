/// Routing of HTTP clients through the Atrium Gateway in the web build.
///
/// On dart:io platforms [routeThroughGateway] does nothing and
/// [usesGateway] is false, so Android is untouched.
library;

export 'gateway_codec.dart';
export 'gateway_transport_io.dart'
    if (dart.library.js_interop) 'gateway_transport_web.dart';
