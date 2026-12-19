import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/widgets.dart';
import 'package:path_provider/path_provider.dart';

/// Copies [picked] into app storage and returns what to save in
/// preferences, or null when the pick has nothing to copy.
Future<String?> storeThemeImage(PlatformFile picked) async {
  final String? from = picked.path;
  if (from == null) return null;
  final Directory appDir = await getApplicationSupportDirectory();
  // Preserve the original name in the copied wallpaper path.
  final String localPath = '${appDir.path}/${picked.name}';
  await File(from).copy(localPath);
  return localPath;
}

/// Deletes a previously stored image. Best effort.
Future<void> deleteThemeImage(String stored) async {
  try {
    final File old = File(stored);
    if (await old.exists()) await old.delete();
  } catch (_) {}
}

/// Whether [stored] still exists.
Future<bool> themeImageExists(String stored) => File(stored).exists();

/// The image for [stored].
ImageProvider themeImageProvider(String stored) => FileImage(File(stored));

/// The file name to show for [stored].
String themeImageName(String stored) =>
    stored.split(Platform.pathSeparator).last;
