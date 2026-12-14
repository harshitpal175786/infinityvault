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
import '../../features/settings/settings_screen.dart';
import '../../features/telegram/telegram_connect_screen.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/section_placeholder_screen.dart';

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
        path: '/utilities',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const SectionPlaceholderScreen(
          title: 'Utilities & Recovery',
          icon: Icons.shield_outlined,
          description: 'Library integrity checks, metadata backup, Saved Messages restore, and cache tools.',
          targetPhase: 'Phase 9',
        ),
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
        path: '/search',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => const SearchScreen(),
      ),
      GoRoute(
        path: '/albums/:albumId',
        parentNavigatorKey: rootNavigatorKey,
        builder: (context, state) => AlbumDetailScreen(
          albumId: state.pathParameters['albumId']!,
          albumName: (state.extra as String?) ?? 'Album',
        ),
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
                path: '/explore',
                builder: (context, state) => const SectionPlaceholderScreen(
                  title: 'Explore',
                  icon: Icons.explore_outlined,
                  description: 'Memories, recently added, offline clustered map, places, tags, and duplicates.',
                  targetPhase: 'Phase 8',
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/people',
                builder: (context, state) => const SectionPlaceholderScreen(
                  title: 'People',
                  icon: Icons.face_outlined,
                  description:
                      'Optional on-device face detection, naming, and merging.',
                  targetPhase: 'Phase 8',
                ),
              ),
            ],
          ),
          StatefulShellBranch(
            routes: [
              GoRoute(
                path: '/settings',
                builder: (context, state) => const SettingsScreen(),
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
