import 'package:flutter/widgets.dart';

/// Android: there is no gateway; the app talks to services directly.
class GatewayShell extends StatelessWidget {
  const GatewayShell({required this.child, super.key});

  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
