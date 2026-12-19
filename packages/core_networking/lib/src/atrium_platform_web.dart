import 'package:web/web.dart' as web;

/// True when the browser reports Android.
bool get isAndroidDevice =>
    web.window.navigator.userAgent.toLowerCase().contains('android');

/// True on an iPhone, iPod or iPad, including iPadOS, which reports itself
/// as a Mac but has a touch screen.
bool get isIOSDevice {
  final web.Navigator nav = web.window.navigator;
  final String ua = nav.userAgent;
  if (RegExp('iPhone|iPad|iPod').hasMatch(ua)) return true;
  return ua.contains('Macintosh') && nav.maxTouchPoints > 1;
}

/// Always true in the web build.
const bool isWebBuild = true;

/// `flutter test --platform chrome` sets no environment the page can read.
const bool isFlutterTest = false;

/// False: the web build has none of the Android app's platform channels.
const bool isAndroidApp = false;
