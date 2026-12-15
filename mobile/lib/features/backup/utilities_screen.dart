import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/storage/cache_manager.dart';
import '../../services/media_service/media_service.dart';
import '../../services/telegram_service/telegram_media_cache.dart';

String _bytes(int n) {
  if (n < 1024) return '$n B';
  if (n < 1048576) return '${(n / 1024).toStringAsFixed(1)} KiB';
  if (n < 1073741824) return '${(n / 1048576).toStringAsFixed(1)} MiB';
  return '${(n / 1073741824).toStringAsFixed(2)} GiB';
}

Future<bool> _confirm(
  BuildContext context,
  String title,
  String body,
  String action,
) async =>
    await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        content: SingleChildScrollView(child: Text(body)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(action),
          ),
        ],
      ),
    ) ==
    true;

final _managerProvider = FutureProvider.autoDispose<VaultCacheManager>((
  ref,
) async {
  return VaultCacheManager(
    await ref.watch(storagePathsProvider.future),
    await ref.watch(appDatabaseProvider.future),
    await ref.watch(telegramMediaCacheProvider.future),
  );
});

final _totals = StreamProvider.autoDispose<List<CacheSummary>>((ref) async* {
  final manager = await ref.watch(_managerProvider.future);
  Completer<void>? pending;
  Timer? timer;
  ref.onDispose(() {
    timer?.cancel();
    if (pending != null && !pending!.isCompleted) pending!.complete();
  });
  while (ref.mounted) {
    yield await manager.scan();
    if (!ref.mounted) return;
    final refresh = pending = Completer<void>();
    timer = Timer(const Duration(seconds: 20), refresh.complete);
    await refresh.future;
  }
});

class UtilitiesScreen extends ConsumerStatefulWidget {
  const UtilitiesScreen({super.key});

  @override
  ConsumerState<UtilitiesScreen> createState() => _UtilitiesScreenState();
}

class _UtilitiesScreenState extends ConsumerState<UtilitiesScreen> {
  bool _busy = false;
  String? _notice;
  Future<void> _run(Future<String?> Function() action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _notice = null;
    });
    String? result;
    try {
      result = await action();
    } catch (error) {
      result = 'Could not finish. $error';
    } finally {
      if (mounted) {
        setState(() {
          _busy = false;
          _notice = result;
        });
        ref.invalidate(_totals);
        if (result != null) {
          ScaffoldMessenger.of(context)
              .showSnackBar(SnackBar(content: Text(result)));
        }
      }
    }
  }

  Future<String?> _clear(CacheSummary group) async {
    final warning = switch (group.kind) {
      CacheKind.originals =>
        'You may need to download the originals again to view them offline.',
      CacheKind.previews =>
        'Video previews will need to be generated again from the originals.',
      CacheKind.thumbnails => 'Some gallery tiles may stay blank offline until previews download again.',
      CacheKind.tdlib => '',
    };
    if (!await _confirm(
      context,
      'Clear ${group.kind.label.toLowerCase()}?',
      'Up to ${_bytes(group.reclaimable)} can be removed. $warning Active files are kept.',
      'Clear cache',
    )) {
      return null;
    }
    if (!mounted) return null;
    final manager = await ref.read(_managerProvider.future);
    final freed = await manager.clear(group);
    return 'Cleared ${_bytes(freed)}';
  }

  Future<String?> _integrity() async {
    final service = await ref.read(integrityAndBackupServiceProvider.future);
    final report = await service.checkIntegrity();
    return '${report.okCount} messages found · ${report.missingCount} missing. This checks message availability only.';
  }

  Future<String?> _backup() async {
    if (!await _confirm(
      context,
      'Back up metadata?',
      'Send a library metadata snapshot to your Telegram Saved Messages?',
      'Back up',
    )) {
      return null;
    }
    if (!mounted) return null;
    final service = await ref.read(integrityAndBackupServiceProvider.future);
    final result = await service.backupMetadataToTelegram();
    return 'Saved metadata for ${result.mediaCount} items and ${result.albumCount} albums.';
  }

  Future<String?> _restore() async {
    final service = await ref.read(integrityAndBackupServiceProvider.future);
    final scan = await service.scanSavedMessagesForRestore();
    if (!mounted) return null;
    if (scan.totalNewMediaCount == 0 && scan.snapshot == null) {
      return 'No new media found.';
    }
    if (!await _confirm(
      context,
      'Restore library?',
      'Scanned ${scan.scannedMessagesCount} messages. Found ${scan.totalNewMediaCount} new items and ${scan.snapshotAlbumCount} albums in the snapshot. Originals download when opened.',
      'Restore',
    )) {
      return null;
    }
    final result = await service.applyRestore(scan);
    return 'Restored ${result.restoredMediaCount} items · ${result.skippedExistingCount} already present';
  }

  @override
  Widget build(BuildContext context) {
    final summaries = ref.watch(_totals);
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: const Text('Utilities & Recovery'),
        actions: [
          IconButton(
            tooltip: 'Refresh storage',
            icon: const Icon(Icons.refresh),
            onPressed: _busy ? null : () => ref.invalidate(_totals),
          ),
        ],
      ),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          if (_busy) const LinearProgressIndicator(),
          if (_notice != null)
            Padding(padding: const EdgeInsets.all(8), child: Text(_notice!)),
          Text('Storage on this device', style: theme.textTheme.titleLarge),
          summaries.when(
            loading: () => const LinearProgressIndicator(),
            error: (_, _) =>
                const Text('Storage unavailable. Refresh to try again.'),
            data: (groups) => Column(
              children: [
                for (final group in groups)
                  Card(
                    child: ListTile(
                      title: Text(group.kind.label),
                      subtitle: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(_bytes(group.bytes)),
                          if (group.kind == CacheKind.originals) ...[
                            LinearProgressIndicator(
                              value:
                                  (group.bytes /
                                          TelegramMediaCache
                                              .defaultMaxCacheBytes)
                                      .clamp(0.0, 1.0),
                            ),
                            const Text('500 MiB automatic cache limit'),
                          ],
                          Text(
                            group.kind == CacheKind.tdlib
                                ? 'Managed separately by Telegram'
                                : '${_bytes(group.reclaimable)} available to clear',
                          ),
                        ],
                      ),
                      trailing: group.kind == CacheKind.tdlib
                          ? null
                          : TextButton(
                              onPressed: _busy || group.reclaimable == 0
                                  ? null
                                  : () => _run(() => _clear(group)),
                              child: const Text('Clear'),
                            ),
                    ),
                  ),
              ],
            ),
          ),
          ListTile(
            leading: const Icon(Icons.storage_outlined),
            title: const Text('Large files'),
            subtitle: const Text('Browse by original file size'),
            onTap: _busy ? null : () => context.push('/large-files'),
          ),
          ListTile(
            leading: const Icon(Icons.cleaning_services_outlined),
            title: const Text('Free Up Device Space'),
            subtitle: const Text('Verify app-owned uploads first'),
            onTap: _busy
                ? null
                : () async {
                    await context.push('/free-space');
                    if (mounted) ref.invalidate(_totals);
                  },
          ),
          const Divider(),
          Text('Backup and recovery', style: theme.textTheme.titleLarge),
          ListTile(
            leading: const Icon(Icons.cloud_outlined),
            title: const Text('Backup status'),
            onTap: () => context.push('/backup-status'),
          ),
          for (final (label, icon, action) in [
            ('Check message integrity', Icons.fact_check_outlined, _integrity),
            ('Back up metadata', Icons.backup_outlined, _backup),
            ('Restore from Telegram', Icons.restore, _restore),
          ])
            ListTile(
              leading: Icon(icon),
              title: Text(label),
              onTap: _busy ? null : () => _run(action),
            ),
        ],
      ),
    );
  }
}

class FreeSpaceScreen extends ConsumerStatefulWidget {
  const FreeSpaceScreen({super.key});
  @override
  ConsumerState<FreeSpaceScreen> createState() => _FreeSpaceScreenState();
}

class _FreeSpaceScreenState extends ConsumerState<FreeSpaceScreen> {
  FreeUpSpaceResult? _plan;
  FreeUpSpaceResult? _result;
  bool _busy = false;
  bool _cancel = false;
  String? _status;

  @override
  void initState() {
    super.initState();
    _preview();
  }

  Future<void> _preview() async {
    try {
      final service = await ref.read(mediaServiceProvider.future);
      final plan = await service.previewFreeUpSpace();
      if (mounted) {
        setState(() {
          _plan = plan;
          _status = null;
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _status = 'Could not read the local library.');
      }
    }
  }

  Future<void> _clean(FreeUpSpaceResult plan) async {
    if (!await _confirm(
      context,
      'Verify and remove local copies?',
      'Check ${plan.freedCount} files using Telegram. Verification can download up to ${_bytes(plan.freedBytes)} and increase TDLib storage. Only matching app-owned originals will be removed. Camera-roll files and thumbnails stay on your device.',
      'Verify and free up',
    )) {
      return;
    }
    if (!mounted) return;
    setState(() {
      _busy = true;
      _cancel = false;
    });
    try {
      final service = await ref.read(mediaServiceProvider.future);
      if (!mounted) return;
      final result = await service.freeUpDeviceSpace(
        preview: plan,
        cancelled: () => !mounted || _cancel,
        progress: (i, total) {
          if (mounted) setState(() => _status = 'Verifying $i of $total');
        },
      );
      if (mounted) {
        setState(() {
          _result = result;
          _status =
              'Removed ${_bytes(result.freedBytes)} from ${result.freedCount} local copies. ${plan.freedCount - result.outcomes.length} unchecked.';
        });
      }
    } catch (_) {
      if (mounted) {
        setState(() => _status = 'Cleanup interrupted. Reopen to refresh.');
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final plan = _plan;
    final result = _result;
    return Scaffold(
      appBar: AppBar(title: const Text('Free Up Device Space')),
      body: Column(
        children: [
          if (_busy || (plan == null && _status == null))
            const LinearProgressIndicator(),
          if (_status != null)
            Padding(padding: const EdgeInsets.all(16), child: Text(_status!)),
          if (plan != null) ...[
            if (result == null)
              ListTile(
                title: Text(
                  '${plan.freedCount} candidates · ${_bytes(plan.freedBytes)}',
                ),
                subtitle: Text(
                  'Up to 500 records per batch. ${plan.externalSkippedCount} external or unavailable files excluded. Unverified copies stay on this device.',
                ),
              ),
            if (_busy)
              TextButton(
                onPressed: _cancel
                    ? null
                    : () => setState(() => _cancel = true),
                child: Text(_cancel ? 'Stopping…' : 'Stop verification'),
              ),
            if (!_busy && result == null && plan.freedCount > 0)
              FilledButton(
                onPressed: () => _clean(plan),
                child: const Text('Review cleanup'),
              ),
            Expanded(
              child: ListView.builder(
                itemCount: result?.outcomes.length ?? plan.candidates.length,
                itemBuilder: (_, i) => result == null
                    ? ListTile(
                        title: Text(plan.candidates[i].originalName),
                        trailing: Text(_bytes(plan.candidates[i].sizeBytes)),
                      )
                    : ListTile(
                        title: Text(result.outcomes[i].name),
                        subtitle: Text(result.outcomes[i].result),
                      ),
              ),
            ),
          ],
        ],
      ),
    );
  }
}
