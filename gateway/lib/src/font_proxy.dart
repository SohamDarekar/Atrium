import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';

/// `/fonts/gstatic/<path>`: Flutter's fallback fonts from this origin.
///
/// The web engine loads Roboto and, for glyphs no bundled font has (emoji,
/// CJK, ...), Noto fonts from `fontFallbackBaseUrl`, which
/// `web/flutter_bootstrap.js` points here instead of fonts.gstatic.com.
/// Files shipped in the web build (Roboto) are served as they are; anything
/// else is fetched once by the gateway from fonts.gstatic.com and kept on
/// disk, so the browser never talks to a third party and Google never sees
/// the phone. Fonts are public, so the cache is not sealed.
class FontProxy {
  FontProxy({
    required this.webRoot,
    required this.cacheDir,
    this.enabled = true,
    HttpClient? client,
  }) : _client = client ?? (HttpClient()..connectionTimeout = const Duration(seconds: 10));

  final String webRoot;
  final String cacheDir;
  final bool enabled;
  final HttpClient _client;
  final Map<String, Future<Uint8List?>> _inflight = <String, Future<Uint8List?>>{};

  static final RegExp _safe =
      RegExp(r'^[a-z0-9_\-]+(/[A-Za-z0-9_\-.]+){1,4}\.(woff2|woff|ttf|otf)$');
  static const int _maxBytes = 20 * 1024 * 1024;

  Future<Response> handle(Request request, String path) async {
    if (request.method != 'GET' && request.method != 'HEAD') return Response(405);
    if (!_safe.hasMatch(path) || path.contains('..')) return Response.notFound('');
    final Map<String, String> headers = <String, String>{
      'content-type': path.endsWith('.ttf') ? 'font/ttf' : 'font/woff2',
      'cache-control': 'public, max-age=31536000, immutable',
    };
    final File bundled = File('$webRoot/fonts/gstatic/$path');
    if (bundled.existsSync()) {
      return Response.ok(bundled.openRead(), headers: headers);
    }
    if (!enabled) return Response.notFound('');
    final File cached =
        File('$cacheDir/${sha256.convert(path.codeUnits).toString().substring(0, 32)}');
    if (cached.existsSync()) {
      return Response.ok(cached.openRead(), headers: headers);
    }
    final Uint8List? bytes = await (_inflight[path] ??= _fetch(path));
    _inflight.removeWhere((String k, _) => k == path);
    if (bytes == null) return Response.notFound('');
    Directory(cacheDir).createSync(recursive: true);
    final File tmp = File('${cached.path}.tmp')..writeAsBytesSync(bytes, flush: true);
    tmp.renameSync(cached.path);
    return Response.ok(bytes, headers: headers);
  }

  Future<Uint8List?> _fetch(String path) async {
    try {
      final HttpClientRequest req = await _client
          .getUrl(Uri.parse('https://fonts.gstatic.com/s/$path'))
          .timeout(const Duration(seconds: 10));
      final HttpClientResponse res =
          await req.close().timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) {
        await res.drain<void>();
        return null;
      }
      final BytesBuilder b = BytesBuilder(copy: false);
      await for (final List<int> chunk in res) {
        b.add(chunk);
        if (b.length > _maxBytes) return null;
      }
      return b.takeBytes();
    } on Object {
      return null;
    }
  }
}
