import 'dart:io';

/// Reads the file at [path] as UTF-8, or null when it cannot be read.
Future<String?> readPathAsString(String path) async {
  try {
    return await File(path).readAsString();
  } on FileSystemException {
    return null;
  }
}

/// Whether the file picker keeps copies of picked files that should be
/// cleared (Android cache, iOS temp).
bool get pickerKeepsCopies => Platform.isAndroid || Platform.isIOS;

/// Web only (the save sheet covers dart:io platforms). Never called here.
Future<bool> offerDownload(String fileName, List<int> bytes, String mime) async =>
    false;
