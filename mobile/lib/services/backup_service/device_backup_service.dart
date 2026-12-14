import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:path/path.dart' as p;
import 'package:photo_manager/photo_manager.dart';

import '../../core/database/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../media_service/media_service.dart';
import '../thumbnail_service/thumbnail_service.dart';
import 'backup_notification_service.dart';

class DeviceAlbumSummary {
  const DeviceAlbumSummary({
    required this.id,
    required this.name,
    required this.assetCount,
    this.isAll = false,
  });

  final String id;
  final String name;
  final int assetCount;
  final bool isAll;
}

class DeviceMediaCandidate {
  const DeviceMediaCandidate({
    required this.assetId,
    required this.file,
    required this.originalName,
    required this.mediaType,
    required this.mimeType,
    required this.capturedAtUtc,
    this.width,
    this.height,
    this.durationSeconds,
    this.relativeFolder,
  });

  final String assetId;
  final File file;
  final String originalName;
  final String mediaType; // 'photo' | 'video'
  final String mimeType;
  final DateTime capturedAtUtc;
  final int? width;
  final int? height;
  final double? durationSeconds;
  final String? relativeFolder;
}

class DeviceBackupSettings {
  const DeviceBackupSettings({
    this.enabled = false,
    this.selectedAlbumIds = const [],
    this.wifiOnly = true,
    this.chargingOnly = false,
  });

  final bool enabled;
  final List<String> selectedAlbumIds;
  final bool wifiOnly;
  final bool chargingOnly;

  DeviceBackupSettings copyWith({
    bool? enabled,
    List<String>? selectedAlbumIds,
    bool? wifiOnly,
    bool? chargingOnly,
  }) {
    return DeviceBackupSettings(
      enabled: enabled ?? this.enabled,
      selectedAlbumIds: selectedAlbumIds ?? this.selectedAlbumIds,
      wifiOnly: wifiOnly ?? this.wifiOnly,
      chargingOnly: chargingOnly ?? this.chargingOnly,
    );
  }
}

enum DeviceBackupStage {
  idle,
  scanning,
  registering,
  uploading,
  waitingForWifi,
  completed,
  cancelled,
  error,
}

class DeviceBackupProgress {
  const DeviceBackupProgress({
    this.stage = DeviceBackupStage.idle,
    this.scannedCount = 0,
    this.importedCount = 0,
    this.duplicateCount = 0,
    this.failedCount = 0,
    this.uploadedCount = 0,
    this.currentFileName,
    this.message,
  });

  final DeviceBackupStage stage;
  final int scannedCount;
  final int importedCount;
  final int duplicateCount;
  final int failedCount;
  final int uploadedCount;
  final String? currentFileName;
  final String? message;

  bool get isActive =>
      stage == DeviceBackupStage.scanning ||
      stage == DeviceBackupStage.registering ||
      stage == DeviceBackupStage.uploading;
}

class DeviceBackupSummary {
  const DeviceBackupSummary({
    required this.scannedCount,
    required this.importedCount,
    required this.duplicateCount,
    required this.failedCount,
    required this.uploadedCount,
    this.waitingForWifi = false,
    this.cancelled = false,
  });

  final int scannedCount;
  final int importedCount;
  final int duplicateCount;
  final int failedCount;
  final int uploadedCount;
  final bool waitingForWifi;
  final bool cancelled;
}

abstract interface class DeviceGalleryGateway {
  Future<bool> requestPermission();
  Future<List<DeviceAlbumSummary>> listAlbums();
  Future<List<DeviceMediaCandidate>> listAlbumAssetsPaged(
    String albumId, {
    required int page,
    required int pageSize,
  });
}

abstract interface class NetworkConnectivityGateway {
  Future<bool> isOnUnmeteredWifi();
  Future<bool> hasNetworkConnection();
}

class ConnectivityPlusGateway implements NetworkConnectivityGateway {
  ConnectivityPlusGateway({Connectivity? connectivity})
    : _connectivity = connectivity ?? Connectivity();

  final Connectivity _connectivity;

  @override
  Future<bool> isOnUnmeteredWifi() async {
    try {
      final results = await _connectivity.checkConnectivity();
      return results.contains(ConnectivityResult.wifi) ||
          results.contains(ConnectivityResult.ethernet);
    } catch (_) {
      return true;
    }
  }

  @override
  Future<bool> hasNetworkConnection() async {
    try {
      final results = await _connectivity.checkConnectivity();
      return results.any((r) => r != ConnectivityResult.none);
    } catch (_) {
      return true;
    }
  }
}

class PhotoManagerDeviceGalleryGateway implements DeviceGalleryGateway {
  final Map<String, AssetPathEntity> _albumCache = {};

  @override
  Future<bool> requestPermission() async {
    final PermissionState state = await PhotoManager.requestPermissionExtend(
      requestOption: const PermissionRequestOption(
        androidPermission: AndroidPermission(
          type: RequestType.common,
          mediaLocation: true,
        ),
      ),
    );
    return state.isAuth || state.hasAccess;
  }

  @override
  Future<List<DeviceAlbumSummary>> listAlbums() async {
    final paths = await PhotoManager.getAssetPathList(
      type: RequestType.common,
      hasAll: true,
    );
    _albumCache.clear();
    final summaries = <DeviceAlbumSummary>[];
    for (final path in paths) {
      final count = await path.assetCountAsync;
      if (count <= 0) continue;
      _albumCache[path.id] = path;
      summaries.add(
        DeviceAlbumSummary(
          id: path.id,
          name: path.isAll ? 'All Photos & Videos' : path.name,
          assetCount: count,
          isAll: path.isAll,
        ),
      );
    }
    return summaries;
  }

  @override
  Future<List<DeviceMediaCandidate>> listAlbumAssetsPaged(
    String albumId, {
    required int page,
    required int pageSize,
  }) async {
    var album = _albumCache[albumId];
    if (album == null) {
      await listAlbums();
      album = _albumCache[albumId];
    }
    if (album == null) return const [];

    final entities = await album.getAssetListPaged(page: page, size: pageSize);
    final candidates = <DeviceMediaCandidate>[];
    for (final asset in entities) {
      if (asset.type != AssetType.image && asset.type != AssetType.video) {
        continue;
      }
      final file = await asset.originFile;
      if (file == null || !file.existsSync()) continue;

      final mediaType = asset.type == AssetType.video ? 'video' : 'photo';
      final title = (asset.title ?? '').trim();
      final name = title.isNotEmpty ? title : p.basename(file.path);
      final mime = _inferMime(asset.mimeType, name, mediaType);

      candidates.add(
        DeviceMediaCandidate(
          assetId: asset.id,
          file: file,
          originalName: name,
          mediaType: mediaType,
          mimeType: mime,
          capturedAtUtc: asset.createDateTime.toUtc(),
          width: asset.width > 0 ? asset.width : null,
          height: asset.height > 0 ? asset.height : null,
          durationSeconds: asset.type == AssetType.video && asset.duration > 0
              ? asset.duration.toDouble()
              : null,
          relativeFolder: asset.relativePath,
        ),
      );
    }
    return candidates;
  }

  static String _inferMime(
    String? explicitMime,
    String fileName,
    String mediaType,
  ) {
    if (explicitMime != null && explicitMime.trim().isNotEmpty) {
      return explicitMime.trim();
    }
    final ext = p.extension(fileName).toLowerCase();
    if (mediaType == 'video') {
      return switch (ext) {
        '.mov' => 'video/quicktime',
        '.mkv' => 'video/x-matroska',
        '.webm' => 'video/webm',
        '.3gp' => 'video/3gpp',
        _ => 'video/mp4',
      };
    }
    return switch (ext) {
      '.png' => 'image/png',
      '.webp' => 'image/webp',
      '.gif' => 'image/gif',
      '.heic' || '.heif' => 'image/heic',
      _ => 'image/jpeg',
    };
  }
}

/// Immich-style device camera-roll & folder backup coordinator. Scans selected
/// device folders (previous + new media), deduplicates by asset ID + SHA-256,
/// registers external paths without duplicating files, and triggers Telegram
/// uploads in foreground or background.
class DeviceBackupService {
  DeviceBackupService(
    this._db,
    this._mediaService,
    this._thumbnailService,
    this._gallery,
    this._network,
    this._logger, {
    this.onProcessUploads,
  });

  final AppDatabase _db;
  final MediaService _mediaService;
  final ThumbnailService _thumbnailService;
  final DeviceGalleryGateway _gallery;
  final NetworkConnectivityGateway _network;
  final AppLogger _logger;
  final Future<int> Function()? onProcessUploads;

  static const String enabledKey = 'device_backup_enabled';
  static const String albumIdsKey = 'device_backup_album_ids';
  static const String wifiOnlyKey = 'device_backup_wifi_only';
  static const String chargingOnlyKey = 'device_backup_charging_only';
  static const String seenAssetsKey = 'device_backup_seen_assets';
  static const String lastSyncAtKey = 'device_backup_last_sync_at';

  final StreamController<DeviceBackupProgress> _progressController =
      StreamController<DeviceBackupProgress>.broadcast();

  Stream<DeviceBackupProgress> get progressStream => _progressController.stream;

  Future<DeviceBackupSummary>? _inFlight;
  bool _cancelRequested = false;

  bool get isSyncing => _inFlight != null;

  Future<DeviceBackupSettings> loadSettings() async {
    final enabledRaw = await _db.getSetting(enabledKey);
    final albumsRaw = await _db.getSetting(albumIdsKey);
    final wifiRaw = await _db.getSetting(wifiOnlyKey);
    final chargingRaw = await _db.getSetting(chargingOnlyKey);

    List<String> albumIds = const [];
    if (albumsRaw != null && albumsRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(albumsRaw);
        if (decoded is List) {
          albumIds = decoded.whereType<String>().toList();
        }
      } catch (_) {}
    }

    return DeviceBackupSettings(
      enabled: enabledRaw == 'true',
      selectedAlbumIds: albumIds,
      wifiOnly: wifiRaw != 'false',
      chargingOnly: chargingRaw == 'true',
    );
  }

  Future<void> saveSettings(DeviceBackupSettings settings) async {
    await _db.setSetting(enabledKey, settings.enabled.toString());
    await _db.setSetting(albumIdsKey, jsonEncode(settings.selectedAlbumIds));
    await _db.setSetting(wifiOnlyKey, settings.wifiOnly.toString());
    await _db.setSetting(chargingOnlyKey, settings.chargingOnly.toString());
  }

  Future<Set<String>> _loadSeenAssetIds() async {
    final raw = await _db.getSetting(seenAssetsKey);
    if (raw == null || raw.isEmpty) return <String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.whereType<String>().toSet();
      }
    } catch (_) {}
    return <String>{};
  }

  Future<void> _saveSeenAssetIds(Set<String> ids) async {
    await _db.setSetting(seenAssetsKey, jsonEncode(ids.toList()));
  }

  Future<bool> requestPermission() => _gallery.requestPermission();

  Future<List<DeviceAlbumSummary>> listDeviceAlbums() => _gallery.listAlbums();

  void cancelSync() {
    _cancelRequested = true;
  }

  /// Scans all selected device albums (newest-to-oldest, catching both recent
  /// and previous device photos/videos), registers unseen files, generates
  /// thumbnails, and triggers Telegram Saved Messages uploads.
  Future<DeviceBackupSummary> syncSelectedFolders({
    int? maxNewItemsPerRun,
    bool processUploads = true,
    bool ignoreWifiConstraint = false,
  }) {
    if (_inFlight != null) return _inFlight!;
    _cancelRequested = false;
    final future = _runSync(
      maxNewItemsPerRun: maxNewItemsPerRun,
      processUploads: processUploads,
      ignoreWifiConstraint: ignoreWifiConstraint,
    );
    _inFlight = future;
    return future.whenComplete(() {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    });
  }

  Future<DeviceBackupSummary> _runSync({
    int? maxNewItemsPerRun,
    required bool processUploads,
    required bool ignoreWifiConstraint,
  }) async {
    var scanned = 0;
    var imported = 0;
    var duplicates = 0;
    var failed = 0;
    var uploaded = 0;

    try {
      final settings = await loadSettings();
      if (settings.selectedAlbumIds.isEmpty) {
        _emit(
          const DeviceBackupProgress(
            stage: DeviceBackupStage.idle,
            message: 'Select at least one device folder to back up.',
          ),
        );
        return const DeviceBackupSummary(
          scannedCount: 0,
          importedCount: 0,
          duplicateCount: 0,
          failedCount: 0,
          uploadedCount: 0,
        );
      }

      if (settings.wifiOnly && !ignoreWifiConstraint) {
        final onWifi = await _network.isOnUnmeteredWifi();
        if (!onWifi) {
          _emit(
            const DeviceBackupProgress(
              stage: DeviceBackupStage.waitingForWifi,
              message: 'Paused: waiting for Wi-Fi connection.',
            ),
          );
          return const DeviceBackupSummary(
            scannedCount: 0,
            importedCount: 0,
            duplicateCount: 0,
            failedCount: 0,
            uploadedCount: 0,
            waitingForWifi: true,
          );
        }
      }

      _emit(
        const DeviceBackupProgress(
          stage: DeviceBackupStage.scanning,
          message: 'Scanning device folders…',
        ),
      );

      final seenIds = await _loadSeenAssetIds();
      var dirtySeen = false;
      var newInBatch = 0;
      const pageSize = 50;

      for (final albumId in settings.selectedAlbumIds) {
        if (_cancelRequested) break;
        var page = 0;
        while (!_cancelRequested) {
          final candidates = await _gallery.listAlbumAssetsPaged(
            albumId,
            page: page,
            pageSize: pageSize,
          );
          if (candidates.isEmpty) break;

          for (final item in candidates) {
            if (_cancelRequested) break;
            if (maxNewItemsPerRun != null && imported >= maxNewItemsPerRun) {
              break;
            }
            scanned += 1;

            if (seenIds.contains(item.assetId)) {
              continue;
            }

            _emit(
              DeviceBackupProgress(
                stage: DeviceBackupStage.registering,
                scannedCount: scanned,
                importedCount: imported,
                duplicateCount: duplicates,
                failedCount: failed,
                uploadedCount: uploaded,
                currentFileName: item.originalName,
                message: 'Indexing ${item.originalName}…',
              ),
            );

            try {
              final res = await _mediaService.registerDeviceFile(
                item.file,
                mediaType: item.mediaType,
                mimeType: item.mimeType,
                originalName: item.originalName,
                fallbackTimestamp: item.capturedAtUtc,
                width: item.width,
                height: item.height,
                duration: item.durationSeconds,
                folderPath: item.relativeFolder,
                triggerBackgroundWorkers: false,
              );
              seenIds.add(item.assetId);
              dirtySeen = true;

              if (res.isDuplicate) {
                duplicates += 1;
              } else {
                imported += 1;
                newInBatch += 1;
              }

              if (newInBatch >= 15) {
                newInBatch = 0;
                await _saveSeenAssetIds(seenIds);
                dirtySeen = false;
                await _thumbnailService.processPendingJobs();
                if (processUploads && onProcessUploads != null) {
                  uploaded += await onProcessUploads!();
                }
              }
            } catch (err) {
              failed += 1;
              _logger.warning(
                'DeviceBackup',
                'Skipping ${item.originalName}: $err',
              );
            }
          }

          if (maxNewItemsPerRun != null && imported >= maxNewItemsPerRun) {
            break;
          }
          if (candidates.length < pageSize) break;
          page += 1;
        }
        if (maxNewItemsPerRun != null && imported >= maxNewItemsPerRun) {
          break;
        }
      }

      if (dirtySeen) {
        await _saveSeenAssetIds(seenIds);
      }

      if (!_cancelRequested) {
        await _thumbnailService.processPendingJobs();
        if (processUploads && onProcessUploads != null) {
          _emit(
            DeviceBackupProgress(
              stage: DeviceBackupStage.uploading,
              scannedCount: scanned,
              importedCount: imported,
              duplicateCount: duplicates,
              failedCount: failed,
              uploadedCount: uploaded,
              message: 'Uploading queued files to Telegram Saved Messages…',
            ),
          );
          uploaded += await onProcessUploads!();
        }
      }

      await _db.setSetting(
        lastSyncAtKey,
        DateTime.now().toUtc().toIso8601String(),
      );

      _emit(
        DeviceBackupProgress(
          stage: _cancelRequested
              ? DeviceBackupStage.cancelled
              : DeviceBackupStage.completed,
          scannedCount: scanned,
          importedCount: imported,
          duplicateCount: duplicates,
          failedCount: failed,
          uploadedCount: uploaded,
          message: _cancelRequested
              ? 'Backup paused.'
              : 'Synced $imported new item(s) ($duplicates already in vault, $uploaded uploaded).',
        ),
      );

      return DeviceBackupSummary(
        scannedCount: scanned,
        importedCount: imported,
        duplicateCount: duplicates,
        failedCount: failed,
        uploadedCount: uploaded,
        cancelled: _cancelRequested,
      );
    } catch (error) {
      _emit(
        DeviceBackupProgress(
          stage: DeviceBackupStage.error,
          scannedCount: scanned,
          importedCount: imported,
          duplicateCount: duplicates,
          failedCount: failed,
          uploadedCount: uploaded,
          message: error.toString(),
        ),
      );
      rethrow;
    }
  }

  void _emit(DeviceBackupProgress progress) {
    if (!_progressController.isClosed) {
      _progressController.add(progress);
    }
    if (progress.isActive) {
      unawaited(
        BackupNotificationService.showProgress(
          title: 'InfinityVault Backup',
          body:
              progress.message ??
              'Scanned ${progress.scannedCount} · New ${progress.importedCount}',
          progress:
              progress.importedCount +
              progress.duplicateCount +
              progress.failedCount,
          max: progress.scannedCount,
          ongoing: true,
        ),
      );
    } else if (progress.stage == DeviceBackupStage.completed ||
        progress.stage == DeviceBackupStage.cancelled ||
        progress.stage == DeviceBackupStage.waitingForWifi) {
      unawaited(BackupNotificationService.dismiss());
    }
  }

  Future<void> dispose() async {
    await _progressController.close();
  }
}
