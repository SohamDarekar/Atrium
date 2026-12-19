import 'package:dio/dio.dart';

/// Whether HTTP goes through the Atrium Gateway (web build only).
const bool usesGateway = false;

/// No-op off the web: the app talks to services directly.
void routeThroughGateway(Dio dio) {}
