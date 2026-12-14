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
                    'Remove local vault copies already verified in Telegram',
                  ),
                  trailing: const Icon(Icons.chevron_right),
                  onTap: () => _handleFreeUpSpace(context, ref),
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

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }

  Future<void> _handleFreeUpSpace(BuildContext context, WidgetRef ref) async {
    final service = await ref.read(mediaServiceProvider.future);
    final preview = await service.previewFreeUpSpace();
    if (!context.mounted) return;
    if (preview.freedCount == 0) {
      final extra = preview.externalSkippedCount > 0
          ? ' (${preview.externalSkippedCount} external camera-roll files are kept safe.)'
          : '';
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'No backed-up vault copies available to clean up.$extra',
          ),
        ),
      );
      return;
    }

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Free Up Device Space?'),
        content: Text(
          'Remove ${preview.freedCount} local vault copy(ies) '
          '(${_formatBytes(preview.freedBytes)})? Originals stay safely in '
          'Telegram Saved Messages and thumbnails remain offline.'
          '${preview.externalSkippedCount > 0 ? '\n\n${preview.externalSkippedCount} external device folder file(s) will not be deleted.' : ''}',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(dialogContext).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(true),
            child: const Text('Free up'),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;

    final result = await service.freeUpDeviceSpace();
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          'Freed ${_formatBytes(result.freedBytes)} from ${result.freedCount} backed-up item(s).',
        ),
      ),
    );
  }
}
