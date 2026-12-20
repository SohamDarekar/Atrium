import 'package:flutter/widgets.dart';

/// Pass-through: on Android and other dart:io platforms Flutter already
/// reports the system insets.
class WebViewport extends StatelessWidget {
  const WebViewport({required this.background, required this.child, super.key});

  final Color background;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
