import 'package:core_models/core_models.dart';

import 'package:dio/dio.dart';

import 'client_certificate.dart';

/// Whether HTTP goes through the Atrium Gateway (web build only).
const bool usesGateway = false;

/// No-op off the web: the app talks to services directly.
void routeThroughGateway(Dio dio) {}

/// Web only: makes sure the gateway will forward to [instance]. A no-op here.
Future<void> ensureGatewayAllows(Instance instance) async {}

/// Web only: the gateway-backed certificate store. Null here.
ClientCertificateStore? gatewayCertificateStore() => null;

/// Web only: what the app keeps after a certificate import. Unchanged here.
ClientCertificate certificateKeptAfterImport(ClientCertificate c) => c;

/// The URL to open in the browser for an instance address the resolver
/// picked. Unchanged off the web: the phone made the choice itself.
String browserUrl(String resolvedUrl) => resolvedUrl;
