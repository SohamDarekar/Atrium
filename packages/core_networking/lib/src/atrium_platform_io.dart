import 'dart:io';

/// True on Android.
bool get isAndroidDevice => Platform.isAndroid;

/// True on iOS and iPadOS.
bool get isIOSDevice => Platform.isIOS;

/// Always false off the web.
const bool isWebBuild = false;

/// Whether running under `flutter test`.
bool get isFlutterTest => Platform.environment.containsKey('FLUTTER_TEST');

/// True in the native Android app (where Atrium's own platform channels
/// exist). False in the web build even on an Android browser.
bool get isAndroidApp => Platform.isAndroid;
