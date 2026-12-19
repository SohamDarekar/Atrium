/// Which device the app runs on, in a form that also works in the web build.
///
/// `dart:io`'s `Platform` throws in a browser, and the web build still needs
/// to know whether it is on an iPhone (to open the Plex, Jellyfin or Emby
/// iOS app rather than the Android one).
library;

export 'atrium_platform_io.dart'
    if (dart.library.js_interop) 'atrium_platform_web.dart';
