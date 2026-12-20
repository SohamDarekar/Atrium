import 'package:core_router/core_router.dart';
import 'package:core_ui/core_ui.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';

/// The web build runs edge to edge on iPhone: the page covers the whole
/// screen and WebViewport hands Flutter the safe-area insets. With those
/// insets in MediaQuery, the shell's bottom nav must paint its background to
/// the very bottom of the screen (behind the home indicator) and keep its
/// destinations above the inset; the app bar must run under the status bar
/// with its title below it.
const double _top = 59; // iPhone with a Dynamic Island, portrait.
const double _bottom = 34; // Home indicator.
const Size _screen = Size(393, 852);

Widget _page(String title) => Scaffold(
      appBar: AppBar(title: Text(title)),
      body: ListView(
        children: <Widget>[for (int i = 0; i < 40; i++) ListTile(title: Text('Row $i'))],
      ),
    );

GoRouter _router() => GoRouter(
      initialLocation: '/dashboard',
      routes: <RouteBase>[
        StatefulShellRoute.indexedStack(
          builder: (BuildContext context, GoRouterState state,
                  StatefulNavigationShell shell) =>
              ScaffoldWithNavBar(navigationShell: shell),
          branches: <StatefulShellBranch>[
            for (final String name in <String>[
              'dashboard',
              'calendar',
              'activity',
              'settings',
            ])
              StatefulShellBranch(
                routes: <RouteBase>[
                  GoRoute(
                    path: '/$name',
                    builder: (BuildContext _, GoRouterState __) => _page(name),
                  ),
                ],
              ),
          ],
        ),
      ],
    );

Widget _app(EdgeInsets insets) => MaterialApp.router(
      routerConfig: _router(),
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(padding: insets, viewPadding: insets),
        child: child!,
      ),
    );

Future<void> _pump(WidgetTester tester, EdgeInsets insets) async {
  tester.view.physicalSize = _screen;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(_app(insets));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('nav bar background reaches the bottom edge, destinations sit above the inset',
      (WidgetTester tester) async {
    await _pump(tester, const EdgeInsets.only(top: _top, bottom: _bottom));

    final Rect bar = tester.getRect(find.byType(NavigationBar));
    expect(bar.bottom, _screen.height, reason: 'bar must paint under the home indicator');
    expect(bar.height, 80 + _bottom, reason: 'bar keeps its own 80 above the inset');

    // The Material that paints the bar's surface covers the bar's full rect.
    final Finder surface = find.descendant(
      of: find.byType(NavigationBar),
      matching: find.byType(Material),
    );
    expect(tester.getRect(surface.first).bottom, _screen.height);

    for (final String label in <String>['Dashboard', 'Calendar', 'Activity', 'Settings']) {
      final Rect dest = tester.getRect(
        find.ancestor(of: find.text(label), matching: find.byType(NavigationDestination)),
      );
      expect(dest.bottom, lessThanOrEqualTo(_screen.height - _bottom),
          reason: '$label must not sit under the home indicator');
      expect(dest.height, greaterThanOrEqualTo(80 - 1),
          reason: '$label keeps the bar\'s full height');
    }
  });

  testWidgets('app bar runs under the status bar, title below it',
      (WidgetTester tester) async {
    await _pump(tester, const EdgeInsets.only(top: _top, bottom: _bottom));

    final Rect appBar = tester.getRect(find.byType(AppBar));
    expect(appBar.top, 0);
    expect(tester.getRect(find.text('dashboard')).top, greaterThanOrEqualTo(_top));
  });

  testWidgets('without insets (Android, under the app root SafeArea) the bar stays 80',
      (WidgetTester tester) async {
    await _pump(tester, EdgeInsets.zero);

    final Rect bar = tester.getRect(find.byType(NavigationBar));
    expect(bar.height, 80);
    expect(bar.bottom, _screen.height);
  });

  testWidgets('FAB, snackbar and sheets stay clear of the home indicator',
      (WidgetTester tester) async {
    tester.view.physicalSize = _screen;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    const EdgeInsets insets = EdgeInsets.only(top: _top, bottom: _bottom);
    await tester.pumpWidget(MaterialApp(
      builder: (BuildContext context, Widget? child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(padding: insets, viewPadding: insets),
        child: child!,
      ),
      home: Builder(
        builder: (BuildContext context) => Scaffold(
          appBar: AppBar(title: const Text('Detail')),
          floatingActionButton: FloatingActionButton(
            onPressed: () {
              ScaffoldMessenger.of(context)
                  .showSnackBar(const SnackBar(content: Text('Saved')));
              showAtriumModalBottomSheet<void>(
                context: context,
                builder: (BuildContext _) => const Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[ListTile(title: Text('Last action'))],
                ),
              );
            },
            child: const Icon(Icons.add),
          ),
        ),
      ),
    ));

    final Rect fab = tester.getRect(find.byType(FloatingActionButton));
    expect(fab.bottom, lessThanOrEqualTo(_screen.height - _bottom));

    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();

    expect(tester.getRect(find.text('Saved')).bottom,
        lessThanOrEqualTo(_screen.height - _bottom));
    // The sheet's surface reaches the edge; its content sits above the inset.
    expect(tester.getRect(find.byType(BottomSheet)).bottom, _screen.height);
    expect(tester.getRect(find.text('Last action')).bottom,
        lessThanOrEqualTo(_screen.height - _bottom));
  });
}
