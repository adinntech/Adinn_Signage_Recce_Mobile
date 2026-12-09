import 'package:flutter/material.dart';
import 'package:provider/provider.dart';

import '../data/live_services.dart';
import '../data/notifications_controller.dart';
import '../data/recce_models.dart' show ShopFilter;
import 'live_dashboard_screen.dart';
import 'live_profile_screen.dart';
import '../../../l10n/l10n.dart';
import 'live_projects_screen.dart';
import 'live_shops_screen.dart';
import 'notifications_screen.dart';

/// Home of a signed-in VENDOR / RECCE_EXECUTIVE: Home, Projects, Submitted, Activity, Profile. Each has the notification bell in its top bar. While
/// the app is in front, the bell's unread count is read about every minute; in the background nothing is read.
class LiveHomeShell extends StatefulWidget {
  const LiveHomeShell({super.key});

  @override
  State<LiveHomeShell> createState() => _LiveHomeShellState();
}

class _LiveHomeShellState extends State<LiveHomeShell> with WidgetsBindingObserver {
  int _index = 0;
  late final NotificationsController _notes;

  void _go(int i) => setState(() => _index = i);

  @override
  void initState() {
    super.initState();
    _notes = context.read<NotificationsController>()
      ..load(silent: true)
      ..startPolling();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _notes
        ..load(silent: true)
        ..startPolling();
      // A review decision may have come while the app was away: read the statuses again (no timer, once per return).
      final live = context.read<LiveServices>();
      live.shops.load(silent: true);
      live.dashboard.load(silent: true);
    } else {
      _notes.stopPolling();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _notes.stopPolling();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: IndexedStack(index: _index, children: [
        LiveDashboardScreen(onOpenTab: _go),
        const LiveProjectsScreen(),
        const LiveShopsScreen(title: 'Submitted', initialFilter: ShopFilter.submitted),
        const NotificationsScreen(title: 'Activity'),
        const LiveProfileScreen(),
      ]),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        onDestinationSelected: _go,
        destinations: [
          NavigationDestination(icon: const Icon(Icons.home_outlined), selectedIcon: const Icon(Icons.home), label: context.ui('Home')),
          NavigationDestination(icon: const Icon(Icons.folder_open_outlined), selectedIcon: const Icon(Icons.folder), label: context.ui('Projects')),
          NavigationDestination(icon: const Icon(Icons.outbox_outlined), selectedIcon: const Icon(Icons.outbox), label: context.ui('Submitted')),
          NavigationDestination(icon: const Icon(Icons.timeline_outlined), selectedIcon: const Icon(Icons.timeline), label: context.ui('Activity')),
          NavigationDestination(icon: const Icon(Icons.person_outline), selectedIcon: const Icon(Icons.person), label: context.ui('Profile')),
        ],
      ),
    );
  }
}
