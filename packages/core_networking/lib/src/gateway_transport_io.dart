import 'package:core_models/core_models.dart';

import 'package:dio/dio.dart';

/// Whether HTTP goes through the Atrium Gateway (web build only).
const bool usesGateway = false;

/// No-op off the web: the app talks to services directly.
void routeThroughGateway(Dio dio) {}

/// Web only: makes sure the gateway will forward to [instance]. A no-op here.
Future<void> ensureGatewayAllows(Instance instance) async {}
