import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/repositories/upload_repository.dart';
import '../../services/backup_service/backup_notification_service.dart';
import '../../services/backup_service/device_backup_service.dart';
import '../../services/telegram_service/telegram_models.dart';

class BackupStatus {
  const BackupStatus(
    this.queue,
    this.ready,
    this.block,
    this.active,
    this.settings,
    this.last,
  );
  final UploadQueueSnapshot queue;
  final bool ready;
  final String? block;
  final bool active;
  final DeviceBackupSettings settings;
  final DateTime? last;
  bool get paused => block == 'Paused';

  String get label {
    if (paused) return 'Paused';
    if (!ready) return 'Telegram disconnected';
    if (queue.uploading > 0) return 'Uploading';
    if (block != null && (queue.queued > 0 || settings.enabled)) return block!;
    if (active) return 'Checking folders';
    if (queue.failed > 0) return 'Some uploads failed';
    if (queue.queued > 0) return 'Uploads pending';
    return queue.backedUp == 0
        ? 'No files queued'
        : 'All vault items backed up';
  }
}

// WorkManager uses a separate database connection. Refresh while the sheet
// or dashboard is open even when there is no local Drift invalidation.
final backupStatusProvider = StreamProvider.autoDispose<BackupStatus>((
  ref,
) async* {
  final db = await ref.watch(appDatabaseProvider.future);
  final uploads = await ref.watch(uploadRepositoryProvider.future);
  final folders = await ref.watch(deviceBackupServiceProvider.future);
  final gateway = ref.watch(telegramGatewayProvider);
  final session = await ref.watch(backupSessionProvider.future);
  Completer<void>? pending;
  Timer? timer;
  ref.onDispose(() {
    timer?.cancel();
    if (pending != null && !pending!.isCompleted) pending!.complete();
  });
  while (ref.mounted) {
    final settings = await folders.loadSettings();
    final queue = await uploads.getQueueSnapshot();
    final connected =
        await uploads.getConnection() != null &&
        await gateway.getCurrentStage() == TelegramAuthStage.ready;
    final block = await backupBlock(db, scan: settings.enabled);
    final last = await db.getSetting(DeviceBackupService.lastSyncAtKey);
    if (!ref.mounted) return;
    yield BackupStatus(
      queue,
      connected,
      block,
      folders.isSyncing || session.active,
      settings,
      DateTime.tryParse(last ?? '')?.toLocal(),
    );
    if (!ref.mounted) return;
    final refresh = pending = Completer<void>();
    timer = Timer(const Duration(seconds: 2), refresh.complete);
    await refresh.future;
  }
});

class BackupStatusScreen extends ConsumerWidget {
  const BackupStatusScreen({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final status = ref.watch(backupStatusProvider);
    final progress = ref.watch(uploadProgressProvider).value;
    final scan = ref.watch(deviceBackupProgressProvider).value;
    final theme = Theme.of(context);

    Future<void> action(Future<void> Function(BackupSession) job) async {
      try {
        final session = await ref.read(backupSessionProvider.future);
        await job(session);
      } catch (e) {
        if (context.mounted) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text('Backup stopped. $e')));
        }
      } finally {
        if (context.mounted) ref.invalidate(backupStatusProvider);
      }
    }

    return Scaffold(
      appBar: AppBar(title: const Text('Backup status')),
      body: status.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (_, _) => Center(
          child: TextButton(
            onPressed: () => ref.invalidate(backupStatusProvider),
            child: const Text('Retry'),
          ),
        ),
        data: (state) {
          final q = state.queue;
          final working = state.active || q.uploading > 0;
          return ListView(
            padding: const EdgeInsets.all(16),
            children: [
              Card(
                color: theme.colorScheme.secondaryContainer,
                child: Padding(
                  padding: const EdgeInsets.all(20),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Icon(
                        !state.ready
                            ? Icons.cloud_off_outlined
                            : Icons.cloud_outlined,
                        size: 34,
                      ),
                      const SizedBox(height: 12),
                      Text(state.label, style: theme.textTheme.headlineSmall),
                      const SizedBox(height: 12),
                      if (progress != null) ...[
                        LinearProgressIndicator(value: progress.fraction),
                        Text(
                          '${(progress.fraction * 100).round()}% of current file',
                        ),
                      ] else if (working && !state.paused)
                        const LinearProgressIndicator(),
                      if (scan?.isActive == true)
                        Text(
                          '${scan!.scannedCount} scanned · ${scan.importedCount} added',
                        ),
                      if (state.paused && working)
                        const Text(
                          'The current transfer may finish before pausing.',
                        ),
                      const SizedBox(height: 12),
                      for (final (label, count) in [
                        ('Backed up', q.backedUp),
                        ('Pending', q.queued),
                        ('Uploading', q.uploading),
                        ('Failed', q.failed),
                      ])
                        Padding(
                          padding: const EdgeInsets.symmetric(vertical: 3),
                          child: Row(
                            children: [
                              Expanded(child: Text(label)),
                              Text('$count'),
                            ],
                          ),
                        ),
                    ],
                  ),
                ),
              ),
              Wrap(
                spacing: 8,
                children: [
                  if (!state.ready)
                    FilledButton(
                      onPressed: () => context.push('/telegram'),
                      child: const Text('Connect Telegram'),
                    ),
                  if (state.ready && !working)
                    FilledButton(
                      onPressed: () => action((s) async {
                        final scan = state.paused
                            ? await s.resumeScan()
                            : state.settings.enabled;
                        await s.run(
                          scan:
                              state.settings.selectedAlbumIds.isNotEmpty &&
                              scan,
                        );
                      }),
                      child: Text(state.paused ? 'Resume' : 'Back up now'),
                    ),
                  if (!state.paused &&
                      (working || q.queued > 0 || state.settings.enabled))
                    OutlinedButton(
                      onPressed: () => action((s) => s.pause()),
                      child: const Text('Pause'),
                    ),
                  if (state.ready && !working && q.failed > 0)
                    OutlinedButton(
                      onPressed: () => action((s) async {
                        await s.run(scan: false, retry: true);
                      }),
                      child: const Text('Retry failed'),
                    ),
                ],
              ),
              ListTile(
                leading: const Icon(Icons.folder_outlined),
                title: const Text('Device folder backup'),
                subtitle: Text(
                  [
                    state.settings.enabled ? 'Automatic' : 'Manual',
                    '${state.settings.selectedAlbumIds.length} folders',
                    if (state.settings.wifiOnly) 'Wi-Fi only',
                    if (state.settings.chargingOnly) 'Charging only',
                  ].join(' · '),
                ),
                onTap: () => context.push('/device-backup'),
              ),
              if (state.last != null)
                Text(
                  'Last folder scan · ${state.last!.toString().split(".").first}',
                ),
              ListTile(
                leading: const Icon(Icons.storage_outlined),
                title: const Text('Storage and recovery'),
                onTap: () => context.push('/utilities'),
              ),
            ],
          );
        },
      ),
    );
  }
}
