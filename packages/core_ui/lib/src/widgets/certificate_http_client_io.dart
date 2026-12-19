import 'dart:io';

import 'package:core_networking/core_networking.dart';
import 'package:http/http.dart' as http;
import 'package:http/io_client.dart';

/// An HTTP client that presents [certificate].
http.Client certificateHttpClient(ClientCertificate certificate) =>
    IOClient(HttpClient(context: certificate.context()));

/// The client for artwork from hosts that get no certificate.
http.Client plainHttpClient() => http.Client();
