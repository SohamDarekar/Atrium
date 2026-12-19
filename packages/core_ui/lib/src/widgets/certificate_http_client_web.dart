import 'dart:async';
import 'dart:typed_data';

import 'package:core_networking/core_networking.dart';
import 'package:dio/dio.dart';
import 'package:http/http.dart' as http;

/// The browser cannot present a client certificate; in the web build the
/// Atrium Gateway does, for every request it forwards to an opted-in
/// instance, artwork included. So this is the same client as any other.
http.Client certificateHttpClient(ClientCertificate certificate) =>
    plainHttpClient();

/// Artwork in the web build: fetched through the Atrium Gateway like every
/// other request, so it reaches LAN hosts, keeps the page's strict CSP
/// (`img-src 'self'`), and the instance's artwork headers go only through
/// the gateway, never into an `<img>` URL.
http.Client plainHttpClient() => _GatewayHttpClient();

class _GatewayHttpClient extends http.BaseClient {
  _GatewayHttpClient()
      : _dio = Dio(
          BaseOptions(
            connectTimeout: const Duration(seconds: 15),
            receiveTimeout: const Duration(seconds: 60),
            responseType: ResponseType.stream,
            validateStatus: (_) => true,
          ),
        ) {
    routeThroughGateway(_dio);
  }

  final Dio _dio;

  @override
  Future<http.StreamedResponse> send(http.BaseRequest request) async {
    final Uint8List body = await request.finalize().toBytes();
    final Response<ResponseBody> res = await _dio.requestUri<ResponseBody>(
      request.url,
      data: body.isEmpty ? null : body,
      options: Options(
        method: request.method,
        headers: request.headers,
        followRedirects: request.followRedirects,
        maxRedirects: request.maxRedirects,
        responseType: ResponseType.stream,
      ),
    );
    final ResponseBody rb = res.data!;
    final Map<String, String> headers = <String, String>{
      for (final MapEntry<String, List<String>> e in rb.headers.entries)
        e.key.toLowerCase(): e.value.join(', '),
    };
    return http.StreamedResponse(
      rb.stream,
      res.statusCode ?? 0,
      contentLength: int.tryParse(headers['content-length'] ?? ''),
      request: request,
      headers: headers,
      isRedirect: rb.isRedirect,
      reasonPhrase: res.statusMessage,
    );
  }

  @override
  void close() => _dio.close(force: true);
}
