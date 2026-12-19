import 'package:core_networking/core_networking.dart';
import 'package:http/http.dart' as http;

/// The browser cannot present a client certificate; in the web build the
/// Atrium Gateway does, for every request it forwards to an opted-in
/// instance, artwork included. So this is a plain client.
http.Client certificateHttpClient(ClientCertificate certificate) =>
    http.Client();
