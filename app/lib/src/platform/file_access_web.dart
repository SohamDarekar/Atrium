import 'dart:async';
import 'dart:js_interop';
import 'dart:typed_data';

import 'package:web/web.dart' as web;

/// No paths in a browser.
Future<String?> readPathAsString(String path) async => null;

/// The web picker hands over bytes and keeps nothing.
const bool pickerKeepsCopies = false;

/// Hands [bytes] to the user as a file. True when it went somewhere.
///
/// On iPhone the share sheet ("Save to Files", AirDrop, ...) is the natural
/// place, and a download from a home-screen app only opens a preview, so
/// the share sheet is tried first where the browser can share files. If it
/// is refused (Safari wants a fresh tap), a download link is used instead,
/// with the blob URL released a minute later rather than at once, which
/// Safari would treat as a cancelled download.
Future<bool> offerDownload(String fileName, List<int> bytes, String mime) async {
  final web.Blob blob = web.Blob(
    <JSAny>[Uint8List.fromList(bytes).toJS].toJS,
    web.BlobPropertyBag(type: mime),
  );
  final web.File file =
      web.File(<JSAny>[blob].toJS, fileName, web.FilePropertyBag(type: mime));
  final web.ShareData data = web.ShareData(files: <web.File>[file].toJS);
  try {
    if (web.window.navigator.canShare(data)) {
      await web.window.navigator.share(data).toDart;
      return true;
    }
  } on Object catch (e) {
    // The user closing the sheet is a choice, not a failure.
    if ('$e'.contains('AbortError')) return false;
  }
  final String url = web.URL.createObjectURL(blob);
  (web.HTMLAnchorElement()
        ..href = url
        ..download = fileName)
      .click();
  Timer(const Duration(minutes: 1), () => web.URL.revokeObjectURL(url));
  return true;
}
