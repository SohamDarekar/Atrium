import 'package:flutter/foundation.dart';
import 'package:flutter/widgets.dart';

/// Keeps a single-column page (settings, forms, pickers) to a readable
/// width on large windows such as an iPad in landscape, centred, instead of
/// stretching rows across the screen. Web build only: Android keeps its
/// layout as it is.
class ReadableWidth extends StatelessWidget {
  const ReadableWidth({required this.child, super.key});

  /// Material's "expanded" window class starts here.
  static const double maxWidth = 840;

  final Widget child;

  @override
  Widget build(BuildContext context) {
    if (!kIsWeb) return child;
    return Align(
      alignment: Alignment.topCenter,
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: maxWidth),
        child: child,
      ),
    );
  }
}
