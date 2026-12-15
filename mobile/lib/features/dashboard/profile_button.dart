import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../backup/backup_status_screen.dart';

class ProfileButton extends ConsumerWidget {
  const ProfileButton({super.key});

  Future<void> _openProfile(BuildContext context) async {
    final route = await showModalBottomSheet<String>(
      context: context,
      useRootNavigator: true,
      useSafeArea: true,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (context) => const _ProfileSheet(),
    );
    if (route != null && context.mounted) context.push(route);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final name = ref
        .watch(telegramConnectionProvider)
        .value
        ?.displayName
        .trim();
    final colors = Theme.of(context).colorScheme;
    return IconButton(
      tooltip: 'Profile and settings',
      onPressed: () => _openProfile(context),
      icon: CircleAvatar(
        radius: 17,
        backgroundColor: colors.primaryContainer,
        foregroundColor: colors.onPrimaryContainer,
        child: name == null || name.isEmpty
            ? Image.asset('assets/branding/infinityvault_mark.png', width: 25)
            : Text(
                name.characters.first.toUpperCase(),
                style: const TextStyle(
                  fontWeight: FontWeight.w600,
                  fontSize: 16,
                ),
              ),
      ),
    );
  }
}

class _ProfileSheet extends ConsumerWidget {
  const _ProfileSheet();

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final account = ref.watch(telegramConnectionProvider);
    final status = ref.watch(backupStatusProvider).value;
    return SafeArea(
      top: false,
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(12, 0, 12, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ListTile(
              leading: Image.asset(
                'assets/branding/infinityvault_mark.png',
                width: 44,
              ),
              title: const Text('InfinityVault'),
              subtitle: Text(
                account.when(
                  data: (value) =>
                      value?.displayName ?? 'Telegram disconnected',
                  loading: () => 'Checking connection…',
                  error: (_, _) => 'Connection status unavailable',
                ),
              ),
            ),
            const Divider(),
            for (final (icon, title, route) in [
              (Icons.cloud_done_outlined, 'Backup status', '/backup-status'),
              (Icons.cloud_outlined, 'Telegram Saved Messages', '/telegram'),
              (Icons.backup_outlined, 'Device folder backup', '/device-backup'),
              (Icons.settings_outlined, 'Settings', '/settings'),
            ])
              ListTile(
                leading: Icon(icon),
                title: Text(title),
                subtitle: route == '/backup-status' && status != null
                    ? Text(status.label)
                    : null,
                trailing: const Icon(Icons.chevron_right),
                onTap: () => Navigator.pop(context, route),
              ),
          ],
        ),
      ),
    );
  }
}
