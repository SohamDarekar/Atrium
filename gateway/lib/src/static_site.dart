import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';

/// Security headers on every response, the app's included.
///
/// The CSP allows only this origin. CanvasKit is bundled
/// (`--no-web-resources-cdn`) and compiles WebAssembly, hence
/// `'wasm-unsafe-eval'`; Flutter sets inline styles on its host elements,
/// hence `style-src 'unsafe-inline'`. No third-party script, font or
/// analytics origin is listed, so none can load.
const Map<String, String> securityHeaders = <String, String>{
  'content-security-policy': "default-src 'self'; "
      "script-src 'self' 'wasm-unsafe-eval'; "
      "style-src 'self' 'unsafe-inline'; "
      "img-src 'self' blob: data:; "
      "font-src 'self' data:; "
      "connect-src 'self'; "
      "worker-src 'self' blob:; "
      "manifest-src 'self'; "
      "media-src 'self' blob:; "
      "object-src 'none'; "
      "base-uri 'self'; "
      "form-action 'self'; "
      "frame-ancestors 'none'",
  'x-content-type-options': 'nosniff',
  'referrer-policy': 'no-referrer',
  'permissions-policy': 'camera=(), microphone=(), geolocation=(), '
      'payment=(), usb=(), interest-cohort=(), '
      'publickey-credentials-get=(self), publickey-credentials-create=(self)',
  'strict-transport-security': 'max-age=31536000',
  'cross-origin-opener-policy': 'same-origin',
  'cross-origin-resource-policy': 'same-origin',
  'x-frame-options': 'DENY',
};

/// Adds [securityHeaders] to every response.
Middleware securityHeadersMiddleware() => (Handler inner) => (Request r) async {
      final Response res = await inner(r);
      return res.change(
        headers: <String, Object>{
          ...securityHeaders,
          ...res.headersAll,
        },
      );
    };

const Map<String, String> _types = <String, String>{
  'html': 'text/html; charset=utf-8',
  'js': 'text/javascript; charset=utf-8',
  'mjs': 'text/javascript; charset=utf-8',
  'json': 'application/json',
  'webmanifest': 'application/manifest+json',
  'wasm': 'application/wasm',
  'css': 'text/css; charset=utf-8',
  'png': 'image/png',
  'jpg': 'image/jpeg',
  'svg': 'image/svg+xml',
  'ico': 'image/x-icon',
  'ttf': 'font/ttf',
  'otf': 'font/otf',
  'woff2': 'font/woff2',
  'shortcut': 'application/octet-stream',
  'txt': 'text/plain; charset=utf-8',
  'map': 'application/json',
  'bin': 'application/octet-stream',
  'frag': 'application/octet-stream',
  'symbols': 'text/plain',
};

/// Serves the Flutter web build from [root].
///
/// Paths that are not files get `index.html`, so `/link/sonarr/...` and
/// other app routes load the app. `index.html`, the service worker, the
/// manifest and `version.json` are never cached; everything else may be
/// cached and revalidated.
Handler staticSite(String root) {
  final String base = Directory(root).absolute.path;
  final String build = buildId(base);
  return (Request request) async {
    if (request.method != 'GET' && request.method != 'HEAD') {
      return Response(405);
    }
    String path = Uri.decodeComponent(request.url.path);
    if (path.isEmpty || path.endsWith('/')) path = '${path}index.html';
    if (path.split('/').any((String seg) => seg == '..' || seg.startsWith('.'))) {
      return Response.notFound('Not found');
    }
    File file = File('$base/$path');
    if (!file.existsSync() || !file.absolute.path.startsWith(base)) {
      if (path.contains('.') && !path.startsWith('link/')) {
        return Response.notFound('Not found');
      }
      path = 'index.html';
      file = File('$base/index.html');
      if (!file.existsSync()) return Response.notFound('App not built');
    }
    final String ext = path.contains('.') ? path.split('.').last.toLowerCase() : '';
    final String name = path.split('/').last;
    final bool noCache = name == 'index.html' ||
        name == 'sw.js' ||
        name == 'flutter_service_worker.js' ||
        name == 'manifest.json' ||
        name == 'version.json' ||
        name == 'flutter_bootstrap.js';
    final FileStat stat = file.statSync();
    final String etag = '"${stat.size.toRadixString(16)}-${stat.modified.millisecondsSinceEpoch.toRadixString(16)}"';
    final Map<String, String> headers = <String, String>{
      'content-type': _types[ext] ?? 'application/octet-stream',
      'cache-control': noCache ? 'no-cache' : 'public, max-age=3600, must-revalidate',
      'etag': etag,
      if (name == 'sw.js') 'service-worker-allowed': '/',
    };
    if (name == 'sw.js' && path == 'sw.js') {
      // The service worker names its cache after the build, so a deploy
      // replaces the cached app shell.
      final String body =
          file.readAsStringSync().replaceAll('__ATRIUM_BUILD__', build);
      final String swTag = '"sw-$build"';
      final Map<String, String> h = <String, String>{...headers, 'etag': swTag};
      if (request.headers['if-none-match'] == swTag) {
        return Response.notModified(headers: h);
      }
      return Response.ok(request.method == 'HEAD' ? null : body, headers: h);
    }
    if (request.headers['if-none-match'] == etag) {
      return Response.notModified(headers: headers);
    }
    return Response.ok(
      request.method == 'HEAD' ? null : file.openRead(),
      headers: <String, String>{...headers, 'content-length': '${stat.size}'},
    );
  };
}

/// A short hash of the files that make up the web build, so a new deploy
/// gets a new id (the service worker's cache name).
String buildId(String root) {
  final List<int> seed = <int>[];
  for (final String f in <String>[
    'main.dart.js',
    'flutter_bootstrap.js',
    'index.html',
    'main.dart.wasm',
  ]) {
    final File file = File('$root/$f');
    if (file.existsSync()) seed.addAll(file.readAsBytesSync());
  }
  return sha256.convert(seed).toString().substring(0, 16);
}
