/// Where the custom-theme wallpaper is kept: a copied file on dart:io
/// platforms, the image bytes in the settings box on web.
library;

export 'theme_image_store_io.dart'
    if (dart.library.js_interop) 'theme_image_store_web.dart';
