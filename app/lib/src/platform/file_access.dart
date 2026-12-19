/// File-system access the app needs on dart:io platforms, with web
/// equivalents (a browser has no paths: files arrive as bytes, and what the
/// app keeps it keeps in IndexedDB).
library;

export 'file_access_io.dart' if (dart.library.js_interop) 'file_access_web.dart';
