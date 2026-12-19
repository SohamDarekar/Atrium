import 'package:core_networking/core_networking.dart'
    show browserUrl, isAndroidApp, isWebBuild;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import 'jellyfin_client.dart';

/// Launches the Jellyfin app for a given item.
Future<void> launchJellyfinDeepLink(
  BuildContext context,
  JellyfinClient client,
  String itemId,
) async {
  if (isAndroidApp) {
    try {
      const MethodChannel channel = MethodChannel('app.atrium/launcher');

      // Try official mobile app
      bool launched =
          await channel.invokeMethod<bool>('launchPackage', <String, dynamic>{
                'package': 'org.jellyfin.mobile',
              }) ??
              false;

      if (launched) return;

      // Try official Android TV app
      launched =
          await channel.invokeMethod<bool>('launchPackage', <String, dynamic>{
                'package': 'org.jellyfin.androidtv',
              }) ??
              false;

      if (launched) return;

      // If both fail, show error
      if (context.mounted) {
        _showNotInstalled(context);
      }
      return;
    } catch (e) {
      if (context.mounted) {
        _showNotInstalled(context);
      }
      return;
    }
  }

  // Web (the iPhone app): open the item in Jellyfin's own web player. The
  // phone has no package to launch, and Jellyfin's web UI plays anything
  // the server can serve.
  if (isWebBuild) {
    final String base = browserUrl(client.baseUrl.toString());
    final String root = base.endsWith('/') ? base : '$base/';
    final Uri page = Uri.parse(
      '${root}web/#/details?id=${Uri.encodeComponent(itemId)}',
    );
    if (await launchUrl(page, mode: LaunchMode.externalApplication)) return;
  }

  if (context.mounted) {
    _showNotInstalled(context);
  }
}

void _showNotInstalled(BuildContext context) {
  ScaffoldMessenger.of(context).showSnackBar(
    const SnackBar(
      content: Text('Could not open the Jellyfin item.'),
      behavior: SnackBarBehavior.floating,
      duration: Duration(seconds: 3),
    ),
  );
}
