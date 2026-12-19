/// The web app's client for the Atrium Gateway's own API: setup, passkeys,
/// sessions, devices, the instance allow-list, the resolver and the client
/// certificate. Web only: import it from `_web.dart` files.
library;

export 'src/gateway_allow_list_web.dart';
export 'src/gateway_certificate_store_web.dart';
export 'src/gateway_client_web.dart';
export 'src/gateway_transport_web.dart' show gatewayUnauthenticated;
