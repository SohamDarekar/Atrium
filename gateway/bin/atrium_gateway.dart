import 'dart:io';

import 'package:atrium_gateway/atrium_gateway.dart';
import 'package:shelf/shelf_io.dart' as io;

Future<void> main(List<String> args) async {
  if (args.contains('--healthcheck')) {
    // For the container healthcheck: the image has no shell or curl.
    final int port = int.tryParse(Platform.environment['PORT'] ?? '') ?? 8080;
    try {
      final HttpClient c = HttpClient()
        ..connectionTimeout = const Duration(seconds: 3);
      final HttpClientResponse r =
          await (await c.get('127.0.0.1', port, '/gw/health')).close();
      exit(r.statusCode == 200 ? 0 : 1);
    } on Object {
      exit(1);
    }
  }
  final GatewayConfig config;
  try {
    config = GatewayConfig.fromEnvironment();
  } on StateError catch (e) {
    stderr.writeln('Atrium Gateway: ${e.message}');
    exit(64);
  }
  final Gateway gateway = Gateway(config);
  if (args.contains('--reset-devices')) {
    // Lost every device: run once with the gateway stopped, then start it
    // and take the new setup code from the log.
    gateway.auth.resetDevices();
    stdout.writeln('Atrium Gateway: all devices, sessions and share tokens '
        'removed. Start the gateway for a new setup code.');
    exit(0);
  }
  gateway.auth.ensureSetupCode();
  final HttpServer server = await io.serve(
    gateway.handler,
    config.bindAddress,
    config.port,
    poweredByHeader: null,
  );
  server.autoCompress = true;
  if (!config.upstreamOverrides.isEmpty) {
    stdout.writeln('Upstream overrides: ${config.upstreamOverrides}');
  }
  stdout.writeln('Atrium Gateway $gatewayVersion on '
      '${config.bindAddress}:${config.port} for ${config.origin}');
  ProcessSignal.sigterm.watch().listen((_) async {
    await server.close();
    gateway.clients.closeAll();
    exit(0);
  });
}
