import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../app/providers/app_providers.dart';
import '../../services/backup_service/device_backup_service.dart';
import '../../services/backup_service/workmanager_dispatcher.dart';

class DeviceBackupScreen extends ConsumerStatefulWidget {
  const DeviceBackupScreen({super.key});

  @override
  ConsumerState<DeviceBackupScreen> createState() => _DeviceBackupScreenState();
}

class _DeviceBackupScreenState extends ConsumerState<DeviceBackupScreen> {
  bool _loading = true;
  bool _permissionGranted = false;
  DeviceBackupSettings _settings = const DeviceBackupSettings();
  List<DeviceAlbumSummary> _albums = const [];
  String? _error;
  String? _lastSyncText;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load({bool requestPerm = true}) async {
    setState(() {
      _loading = true;
      _error = null;
    });
    try {
      final service = await ref.read(deviceBackupServiceProvider.future);
      final db = await ref.read(appDatabaseProvider.future);
      final settings = await service.loadSettings();
      final lastSync = await db.getSetting(DeviceBackupService.lastSyncAtKey);

      final granted = requestPerm ? await service.requestPermission() : false;
      var albums = const <DeviceAlbumSummary>[];
      if (granted) {
        albums = await service.listDeviceAlbums();
      }

      if (!mounted) return;
      setState(() {
        _settings = settings;
        _permissionGranted = granted;
        _albums = albums;
        _lastSyncText = lastSync;
        _loading = false;
      });
    } catch (err) {
      if (!mounted) return;
      setState(() {
        _error = err.toString();
        _loading = false;
      });
    }
  }

  Future<void> _updateSettings(DeviceBackupSettings next) async {
    setState(() => _settings = next);
    final service = await ref.read(deviceBackupServiceProvider.future);
    await service.saveSettings(next);
    await DeviceBackupScheduler.syncSchedule(next);
  }

  Future<void> _toggleAlbum(String albumId, bool selected) async {
    final nextIds = Set<String>.from(_settings.selectedAlbumIds);
    if (selected) {
      nextIds.add(albumId);
    } else {
      nextIds.remove(albumId);
    }
    await _updateSettings(
      _settings.copyWith(selectedAlbumIds: nextIds.toList()),
    );
  }

  Future<void> _syncNow() async {
    final service = await ref.read(deviceBackupServiceProvider.future);
    try {
      final summary = await service.syncSelectedFolders(
        ignoreWifiConstraint: false,
      );
      if (!mounted) return;
      if (summary.waitingForWifi) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Paused: Wi-Fi-only backup is enabled. Connect to Wi-Fi or turn off Wi-Fi only.',
            ),
          ),
        );
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Scanned ${summary.scannedCount} · Added ${summary.importedCount} · Uploaded ${summary.uploadedCount}',
            ),
          ),
        );
      }
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Backup failed: $err')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final progress =
        ref.watch(deviceBackupProgressProvider).value ??
        const DeviceBackupProgress();
    final telegramConn = ref.watch(telegramConnectionProvider).value;
    final theme = Theme.of(context);

    return Scaffold(
      appBar: AppBar(title: const Text('Device Folder Backup')),
      body: _loading
          ? const Center(child: CircularProgressIndicator())
          : ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error != null)
                  Card(
                    color: theme.colorScheme.errorContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        _error!,
                        style: TextStyle(
                          color: theme.colorScheme.onErrorContainer,
                        ),
                      ),
                    ),
                  ),
                if (telegramConn == null)
                  Card(
                    child: ListTile(
                      leading: const Icon(Icons.send_outlined),
                      title: const Text('Telegram not connected'),
                      subtitle: const Text(
                        'Connect Telegram Saved Messages so indexed phone files upload automatically.',
                      ),
                      trailing: TextButton(
                        onPressed: () => context.push('/telegram'),
                        child: const Text('Connect'),
                      ),
                    ),
                  ),
                Card(
                  child: Column(
                    children: [
                      SwitchListTile(
                        title: const Text('Auto-backup device folders'),
                        subtitle: const Text(
                          'Continuously index & back up previous and new photos/videos without duplicating local storage',
                        ),
                        value: _settings.enabled,
                        onChanged: (v) =>
                            _updateSettings(_settings.copyWith(enabled: v)),
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        title: const Text('Back up over Wi-Fi only'),
                        subtitle: const Text('Avoid cellular data charges'),
                        value: _settings.wifiOnly,
                        onChanged: (v) =>
                            _updateSettings(_settings.copyWith(wifiOnly: v)),
                      ),
                      const Divider(height: 1),
                      SwitchListTile(
                        title: const Text(
                          'Background sync only while charging',
                        ),
                        subtitle: const Text('Preserves battery in background'),
                        value: _settings.chargingOnly,
                        onChanged: (v) => _updateSettings(
                          _settings.copyWith(chargingOnly: v),
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 16),
                if (progress.isActive) ...[
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              const Expanded(
                                child: Text(
                                  'Backing up device media…',
                                  style: TextStyle(fontWeight: FontWeight.w600),
                                ),
                              ),
                              TextButton(
                                onPressed: () async {
                                  final s = await ref.read(
                                    deviceBackupServiceProvider.future,
                                  );
                                  s.cancelSync();
                                },
                                child: const Text('Pause'),
                              ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          const LinearProgressIndicator(),
                          const SizedBox(height: 8),
                          Text(
                            progress.message ??
                                'Scanned ${progress.scannedCount} · New ${progress.importedCount} · Uploaded ${progress.uploadedCount}',
                            style: theme.textTheme.bodySmall,
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                ] else if (progress.message != null) ...[
                  Card(
                    color: theme.colorScheme.secondaryContainer,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        progress.message!,
                        style: TextStyle(
                          color: theme.colorScheme.onSecondaryContainer,
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(height: 16),
                ],
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        'Select Folders to Back Up',
                        style: theme.textTheme.titleSmall?.copyWith(
                          color: theme.colorScheme.primary,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                    TextButton.icon(
                      onPressed: () => _load(requestPerm: true),
                      icon: const Icon(Icons.refresh, size: 18),
                      label: const Text('Refresh'),
                    ),
                  ],
                ),
                const SizedBox(height: 8),
                if (!_permissionGranted)
                  Card(
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          const Text(
                            'Media Permission Needed',
                            style: TextStyle(fontWeight: FontWeight.w600),
                          ),
                          const SizedBox(height: 6),
                          const Text(
                            'Grant photo and video access so InfinityVault can list your device folders (Camera, Screenshots, Pictures) and back up previous files.',
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            children: [
                              FilledButton(
                                onPressed: () => _load(requestPerm: true),
                                child: const Text('Grant Access'),
                              ),
                              OutlinedButton(
                                onPressed: openAppSettings,
                                child: const Text('Open Android Settings'),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  )
                else if (_albums.isEmpty)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(16),
                      child: Text('No device media folders found.'),
                    ),
                  )
                else
                  Card(
                    child: Column(
                      children: [
                        for (var i = 0; i < _albums.length; i++) ...[
                          if (i > 0) const Divider(height: 1),
                          CheckboxListTile(
                            value: _settings.selectedAlbumIds.contains(
                              _albums[i].id,
                            ),
                            onChanged: (checked) =>
                                _toggleAlbum(_albums[i].id, checked ?? false),
                            title: Text(_albums[i].name),
                            subtitle: Text('${_albums[i].assetCount} item(s)'),
                          ),
                        ],
                      ],
                    ),
                  ),
                const SizedBox(height: 16),
                FilledButton.icon(
                  onPressed:
                      (!_permissionGranted ||
                          _settings.selectedAlbumIds.isEmpty ||
                          progress.isActive)
                      ? null
                      : _syncNow,
                  icon: const Icon(Icons.cloud_upload_outlined),
                  label: const Text('Back Up Previous & New Files Now'),
                ),
                if (_lastSyncText != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    'Last sync: $_lastSyncText',
                    textAlign: TextAlign.center,
                    style: theme.textTheme.bodySmall?.copyWith(
                      color: theme.colorScheme.onSurfaceVariant,
                    ),
                  ),
                ],
              ],
            ),
    );
  }
}
