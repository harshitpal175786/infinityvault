import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';

class SettingsScreen extends ConsumerWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeMode = ref.watch(themeModeProvider).value ?? ThemeMode.system;
    final telegramAsync = ref.watch(telegramConnectionProvider);
    final pathsAsync = ref.watch(storagePathsProvider);
    final dbAsync = ref.watch(appDatabaseProvider);
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Settings')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Text(
            'Appearance',
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Theme',
                    style: TextStyle(fontWeight: FontWeight.w600),
                  ),
                  const SizedBox(height: 12),
                  SegmentedButton<ThemeMode>(
                    segments: const [
                      ButtonSegment(
                        value: ThemeMode.system,
                        label: Text('System'),
                        icon: Icon(Icons.brightness_auto_outlined),
                      ),
                      ButtonSegment(
                        value: ThemeMode.light,
                        label: Text('Light'),
                        icon: Icon(Icons.light_mode_outlined),
                      ),
                      ButtonSegment(
                        value: ThemeMode.dark,
                        label: Text('Dark'),
                        icon: Icon(Icons.dark_mode_outlined),
                      ),
                    ],
                    selected: {themeMode},
                    onSelectionChanged: (selection) {
                      ref
                          .read(themeModeProvider.notifier)
                          .setThemeMode(selection.first);
                    },
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Vault & Backup',
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.send_outlined),
                  title: const Text('Telegram Saved Messages'),
                  subtitle: Text(
                    telegramAsync.when(
                      data: (conn) => conn == null
                          ? 'Not connected yet'
                          : 'Connected as ${conn.displayName}',
                      loading: () => 'Checking connection…',
                      error: (_, _) => 'Unable to read connection status',
                    ),
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/telegram'),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.folder_copy_outlined),
                  title: const Text('Device Folder Auto-Backup'),
                  subtitle: const Text(
                    'Select phone folders & back up previous/new files',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/device-backup'),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.lock_outline_rounded),
                  title: const Text('Locked Folder'),
                  subtitle: const Text(
                    'Hide private photos & videos behind biometric/PIN lock',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/locked'),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.cleaning_services_outlined),
                  title: const Text('Free Up Device Space'),
                  subtitle: const Text(
                    'Check Telegram originals before removing local copies',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/free-space'),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.shield_outlined),
                  title: const Text('Utilities & Diagnostics'),
                  subtitle: const Text(
                    'Integrity, backup, restore, and caches',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => context.push('/utilities'),
                ),
              ],
            ),
          ),
          const SizedBox(height: 20),
          Text(
            'Local Engine',
            style: theme.textTheme.titleSmall?.copyWith(
              color: theme.colorScheme.primary,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 8),
          Card(
            child: Column(
              children: [
                ListTile(
                  leading: const Icon(Icons.storage_outlined),
                  title: const Text('Local SQLite Database'),
                  subtitle: Text(
                    dbAsync.when(
                      data: (db) => 'Ready (schema v${db.schemaVersion})',
                      loading: () => 'Initializing…',
                      error: (err, _) => 'Error: $err',
                    ),
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.folder_outlined),
                  title: const Text('Vault Storage Directory'),
                  subtitle: Text(
                    pathsAsync.when(
                      data: (paths) => paths.documentsDir.path,
                      loading: () => 'Resolving…',
                      error: (err, _) => 'Unavailable: $err',
                    ),
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
                const Divider(height: 1),
                ListTile(
                  leading: const Icon(Icons.replay_outlined),
                  title: const Text('View onboarding again'),
                  onTap: () async {
                    await ref
                        .read(onboardingCompletedProvider.notifier)
                        .reset();
                    if (context.mounted) context.go('/onboarding');
                  },
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
