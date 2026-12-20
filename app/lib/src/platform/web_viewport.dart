/// The browser viewport, as the web build needs it: the device's safe-area
/// insets fed into [MediaQuery], and the page background kept in step with
/// the app's theme. A pass-through on dart:io platforms.
library;

export 'web_viewport_io.dart' if (dart.library.js_interop) 'web_viewport_web.dart';
