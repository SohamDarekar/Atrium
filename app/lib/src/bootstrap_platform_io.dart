import 'dart:io';

import 'package:core_networking/core_networking.dart';
import 'package:home_widget/home_widget.dart';
import 'package:workmanager/workmanager.dart';

import 'home_widget/home_widget_background.dart';

/// dart:io-only start-up: self-signed trust for clients built outside Dio
/// (artwork).
void installPlatformHooks() {
  HttpOverrides.global = AtriumHttpOverrides();
}

/// Schedules the home-screen widgets' background refresh and wires their
/// refresh button. A failure here never holds up the app.
Future<void> startHomeWidgets() async {
  if (!Platform.isAndroid) {
    return;
  }
  try {
    await Workmanager().initialize(homeWidgetCallbackDispatcher);
    await Workmanager().registerPeriodicTask(
      upcomingWidgetTask,
      upcomingWidgetTask,
      frequency: const Duration(minutes: 30),
      constraints: Constraints(networkType: NetworkType.connected),
      existingWorkPolicy: ExistingPeriodicWorkPolicy.keep,
    );
    await HomeWidget.registerInteractivityCallback(homeWidgetInteractivity);
  } catch (_) {
    // Without it the widget still refreshes whenever the app opens.
  }
}
