// SPDX-License-Identifier: GPL-3.0-or-later
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../features/import/import_screen.dart';
import '../features/library/library_screen.dart';
import '../features/queue/queue_screen.dart';
import '../features/settings/settings_screen.dart';
import '../features/subscriptions/subscriptions_screen.dart';
import '../features/sync/sync_screen.dart';
import '../features/track/track_screen.dart';
import 'shell.dart';

final routerProvider = Provider<GoRouter>((ref) {
  final router = GoRouter(
    initialLocation: '/import',
    routes: [
      ShellRoute(
        builder: (context, state, child) =>
            AppShell(location: state.uri.path, child: child),
        routes: [
          GoRoute(path: '/import', builder: (c, s) => const ImportScreen()),
          GoRoute(path: '/queue', builder: (c, s) => const QueueScreen()),
          GoRoute(
            path: '/subscriptions',
            builder: (c, s) => const SubscriptionsScreen(),
          ),
          GoRoute(
            path: '/library',
            builder: (c, s) => const LibraryScreen(),
            routes: [
              GoRoute(
                path: 'track/:id',
                builder: (c, s) => TrackScreen(trackId: s.pathParameters['id']!),
              ),
            ],
          ),
          GoRoute(path: '/sync', builder: (c, s) => const SyncScreen()),
          GoRoute(path: '/settings', builder: (c, s) => const SettingsScreen()),
        ],
      ),
    ],
  );
  ref.onDispose(router.dispose);
  return router;
});
