import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// Top-level screens reachable from the top-bar quick nav.
enum AppScreen {
  dashboard('Dashboard', Icons.rocket_outlined),
  flights('Recorded flights', Icons.history),
  monitor('Channel health', Icons.monitor_heart_outlined),
  settings('Settings', Icons.settings_outlined),
  flightAnalysis('Signal analysis', Icons.timeline);

  const AppScreen(this.label, this.icon);

  final String label;
  final IconData icon;
}

/// Currently displayed screen.
final appRouterProvider = NotifierProvider<AppRouter, AppScreen>(AppRouter.new);

class AppRouter extends Notifier<AppScreen> {
  @override
  AppScreen build() => AppScreen.dashboard;

  void go(AppScreen screen) => state = screen;
}
