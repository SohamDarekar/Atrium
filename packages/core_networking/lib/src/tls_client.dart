/// TLS setup for an instance's Dio client.
///
/// On dart:io platforms this is today's code ([tls_client_io.dart]): a custom
/// `HttpClient` for self-signed trust and the client certificate. In the web
/// build ([tls_client_web.dart]) the browser can do neither, and cannot reach
/// the services at all, so every instance client is routed through the Atrium
/// Gateway, which applies the same TLS rules upstream.
library;

export 'same_host_redirect.dart';
export 'tls_client_io.dart' if (dart.library.js_interop) 'tls_client_web.dart';
