import 'package:flutter/material.dart';

/// Pushes [screen] as a full-screen page on the ROOT navigator.
///
/// Atrium's bottom-nav shell gives every tab its own branch navigator, and
/// GoRouter rebuilds those declaratively - a page pushed imperatively onto a
/// branch navigator is not in GoRouter's route table, so the next shell
/// rebuild sweeps it away (the screen opens, then vanishes). The root
/// navigator is not managed declaratively, so imperative pushes are safe
/// there - and a root-level page covers the bottom nav bar, which is exactly
/// what Atrium's detail screens want.
///
/// Use this instead of raw `Navigator.of(context).push(...)`. For sheets and
/// dialogs, pass `useRootNavigator: true` for the same reason (showDialog
/// already defaults to it; showModalBottomSheet and showSearch do not).
/// Set [fullscreenDialog] for a screen the user dismisses rather than backs
/// out of, such as a map opened to fill the display. It only changes the
/// transition and the close affordance; the route still goes to the root
/// navigator, which is the part that matters. Having it here means a caller
/// that wants one never has to reach for `Navigator.push` and lose that.
Future<T?> pushScreen<T>(
  BuildContext context,
  Widget screen, {
  bool fullscreenDialog = false,
}) =>
    Navigator.of(context, rootNavigator: true).push<T>(
      MaterialPageRoute<T>(
        builder: (_) => screen,
        fullscreenDialog: fullscreenDialog,
      ),
    );

/// Finds the nearest ancestor ScaffoldState that has a drawer, and opens it.
/// Used in multi-Scaffold nesting (e.g. inner screen Scaffold nested inside
/// an outer bottom nav Scaffold that owns the drawer).
void openDrawer(BuildContext context) {
  ScaffoldState? scaffold = Scaffold.maybeOf(context);
  while (scaffold != null && !scaffold.hasDrawer) {
    scaffold = scaffold.context.findAncestorStateOfType<ScaffoldState>();
  }
  scaffold?.openDrawer();
}

/// [showModalBottomSheet], with the sheet's content kept above the bottom
/// system inset (the iPhone home indicator in the web build) while the
/// sheet's surface still runs to the screen's edge. On Android the app root
/// has already taken that inset, so the extra SafeArea pads nothing.
Future<T?> showAtriumModalBottomSheet<T>({
  required BuildContext context,
  required WidgetBuilder builder,
  Color? backgroundColor,
  String? barrierLabel,
  double? elevation,
  ShapeBorder? shape,
  Clip? clipBehavior,
  BoxConstraints? constraints,
  Color? barrierColor,
  bool isScrollControlled = false,
  double scrollControlDisabledMaxHeightRatio = 9.0 / 16.0,
  bool useRootNavigator = false,
  bool isDismissible = true,
  bool enableDrag = true,
  bool? showDragHandle,
  bool useSafeArea = false,
  RouteSettings? routeSettings,
  AnimationController? transitionAnimationController,
  Offset? anchorPoint,
  AnimationStyle? sheetAnimationStyle,
  bool? requestFocus,
}) =>
    showModalBottomSheet<T>(
      context: context,
      builder: (BuildContext context) =>
          SafeArea(top: false, child: Builder(builder: builder)),
      backgroundColor: backgroundColor,
      barrierLabel: barrierLabel,
      elevation: elevation,
      shape: shape,
      clipBehavior: clipBehavior,
      constraints: constraints,
      barrierColor: barrierColor,
      isScrollControlled: isScrollControlled,
      scrollControlDisabledMaxHeightRatio: scrollControlDisabledMaxHeightRatio,
      useRootNavigator: useRootNavigator,
      isDismissible: isDismissible,
      enableDrag: enableDrag,
      showDragHandle: showDragHandle,
      useSafeArea: useSafeArea,
      routeSettings: routeSettings,
      transitionAnimationController: transitionAnimationController,
      anchorPoint: anchorPoint,
      sheetAnimationStyle: sheetAnimationStyle,
      requestFocus: requestFocus,
    );
