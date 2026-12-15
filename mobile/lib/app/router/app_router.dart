import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import '../../features/albums/album_detail_screen.dart';
import '../../features/albums/albums_screen.dart';
import '../../features/backup/device_backup_screen.dart';
import '../../features/dashboard/dashboard_shell.dart';
import '../../features/gallery/collection_view_screen.dart';
import '../../features/gallery/gallery_screen.dart';
import '../../features/locked/locked_folder_screen.dart';
import '../../features/onboarding/onboarding_screen.dart';
import '../../features/onboarding/splash_screen.dart';
import '../../features/search/search_screen.dart';
import '../../features/organization/people_screen.dart';
import '../../features/organization/places_screen.dart';
import '../../features/organization/library_groups.dart';
import '../../features/settings/settings_screen.dart';
import '../../features/telegram/telegram_connect_screen.dart';
import '../../shared/models/media_filter.dart';
import '../../features/backup/backup_status_screen.dart';
import '../../features/backup/utilities_screen.dart';

final rootNavigatorKey = GlobalKey<NavigatorState>(debugLabel: 'root');

GoRouter createAppRouter({String initialLocation = '/splash'}) {
  return GoRouter(
    navigatorKey: rootNavigatorKey,
    initialLocation: initialLocation,
    routes: [
      GoRoute(
        path: '/splash',
        builder: (context, state) => const SplashScreen(),
      ),
      GoRoute(
        path: '/onboarding',
        builder: (context, state) => const OnboardingScreen(),
      ),
      GoRoute(
        path: '/telegram',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const TelegramConnectScreen(),
      ),
      GoRoute(
        path: '/device-backup',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const DeviceBackupScreen(),
      ),
      GoRoute(
        path: '/locked',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const LockedFolderScreen(),
      ),
      GoRoute(
        path: '/backup-status',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const BackupStatusScreen(),
      ),
      GoRoute(
        path: '/free-space',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const FreeSpaceScreen(),
      ),
      GoRoute(
        path: '/utilities',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const UtilitiesScreen(),
      ),
      GoRoute(
        path: '/favorites',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) =>
            const CollectionViewScreen(view: MediaLibraryView.favorites),
      ),
      GoRoute(
        path: '/archive',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) =>
            const CollectionViewScreen(view: MediaLibraryView.archive),
      ),
      GoRoute(
        path: '/trash',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) =>
            const CollectionViewScreen(view: MediaLibraryView.trash),
      ),
      GoRoute(
        path: '/settings',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const SettingsScreen(),
      ),
      GoRoute(
        path: '/albums/:albumId',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => AlbumDetailScreen(
          albumId: state.pathParameters['albumId']!,
          albumName: (state.extra as String?) ?? 'Album',
        ),
      ),
      GoRoute(path: '/explore', redirect: (_, _) => '/albums'),
      GoRoute(path: '/people', builder: (_, _) => const PeopleScreen()),
      GoRoute(path: '/places', builder: (_, _) => const PlacesScreen()),
      GoRoute(
        path: '/trips',
        builder: (_, _) => const LibraryGroups(LibraryGroup.trips),
      ),
      GoRoute(
        path: '/cameras',
        builder: (_, _) => const LibraryGroups(LibraryGroup.cameras),
      ),
      GoRoute(
        path: '/large-files',
        builder: (_, _) => const LargeFilesScreen(),
      ),
      StatefulShellRoute.indexedStack(
        builder: (context, state, navigationShell) {
          return DashboardShell(navigationShell: navigationShell);
        },
        branches: [
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/gallery',
                builder: (context, state) => const GalleryScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/albums',
                builder: (context, state) => const AlbumsScreen(),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/search',
                builder: (context, state) => const SearchScreen(),
              ),
            ],
          ),
        ],
      ),
    ],
  );
}

final appRouterProvider = Provider<GoRouter>((ref) {
  final router = createAppRouter();
  ref.onDispose(router.dispose);
  return router;
});
