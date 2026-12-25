// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

class Destination {
  const Destination(this.path, this.label, this.icon, this.selectedIcon);

  final String path;
  final String label;
  final IconData icon;
  final IconData selectedIcon;
}

const destinations = <Destination>[
  Destination('/import', 'Import', Icons.playlist_add_outlined, Icons.playlist_add),
  Destination('/queue', 'Queue', Icons.download_outlined, Icons.download),
  Destination(
    '/subscriptions',
    'Subscriptions',
    Icons.subscriptions_outlined,
    Icons.subscriptions,
  ),
  Destination(
    '/library',
    'Library',
    Icons.library_music_outlined,
    Icons.library_music,
  ),
  Destination('/sync', 'Sync', Icons.swap_horiz_outlined, Icons.swap_horiz),
  Destination('/settings', 'Settings', Icons.settings_outlined, Icons.settings),
];

class AppShell extends StatelessWidget {
  const AppShell({super.key, required this.location, required this.child});

  final String location;
  final Widget child;

  int get _index {
    if (_under(location, '/queue')) return 1;
    if (_under(location, '/subscriptions')) return 2;
    if (_under(location, '/library')) return 3;
    if (_under(location, '/sync')) return 4;
    if (_under(location, '/settings')) return 5;
    return 0;
  }

  static bool _under(String location, String path) =>
      location == path || location.startsWith('$path/');

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    if (width >= 760) {
      return Scaffold(
        body: Row(
          children: [
            NavigationRail(
              extended: width >= 1180,
              selectedIndex: _index,
              labelType: width >= 1180
                  ? NavigationRailLabelType.none
                  : NavigationRailLabelType.all,
              onDestinationSelected: (index) =>
                  context.go(destinations[index].path),
              leading: const Padding(
                padding: EdgeInsets.symmetric(vertical: 12),
                child: Icon(Icons.graphic_eq, size: 28),
              ),
              destinations: [
                for (final destination in destinations)
                  NavigationRailDestination(
                    icon: Icon(destination.icon),
                    selectedIcon: Icon(destination.selectedIcon),
                    label: Text(destination.label),
                  ),
              ],
            ),
            const VerticalDivider(width: 1),
            Expanded(child: child),
          ],
        ),
      );
    }

    return Scaffold(
      body: child,
      bottomNavigationBar: NavigationBar(
        selectedIndex: _index,
        labelBehavior: NavigationDestinationLabelBehavior.onlyShowSelected,
        onDestinationSelected: (index) => context.go(destinations[index].path),
        destinations: [
          for (final destination in destinations)
            NavigationDestination(
              icon: Icon(destination.icon),
              selectedIcon: Icon(destination.selectedIcon),
              label: destination.label,
            ),
        ],
      ),
    );
  }
}
