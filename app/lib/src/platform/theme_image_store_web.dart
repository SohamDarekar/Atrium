import 'dart:convert';
import 'dart:typed_data';

import 'package:core_storage/core_storage.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';

const String _prefix = 'web-image:';
const String _boxKeyPrefix = 'theme.image.';

Box<String> get _box => Hive.box<String>(AtriumBoxes.settings);

/// Keeps [picked]'s bytes in the settings box (IndexedDB) and returns the
/// reference to save in preferences.
Future<String?> storeThemeImage(PlatformFile picked) async {
  final Uint8List bytes = await picked.readAsBytes();
  if (bytes.isEmpty) return null;
  final String stored = '$_prefix${picked.name}';
  await _box.put('$_boxKeyPrefix${picked.name}', base64Encode(bytes));
  return stored;
}

String _key(String stored) =>
    '$_boxKeyPrefix${stored.startsWith(_prefix) ? stored.substring(_prefix.length) : stored}';

/// Deletes a previously stored image.
Future<void> deleteThemeImage(String stored) => _box.delete(_key(stored));

/// Whether [stored] is still kept.
Future<bool> themeImageExists(String stored) async =>
    _box.containsKey(_key(stored));

/// The image for [stored]; an empty image if it is gone.
ImageProvider themeImageProvider(String stored) {
  final String? b64 = _box.get(_key(stored));
  return MemoryImage(b64 == null ? Uint8List(0) : base64Decode(b64));
}

/// The file name to show for [stored].
String themeImageName(String stored) =>
    stored.startsWith(_prefix) ? stored.substring(_prefix.length) : stored;
