import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../core/database/app_database.dart';
import '../../core/database/repositories/media_repository.dart';
import '../../core/errors/app_exception.dart';
import '../../core/storage/storage_paths.dart';
import '../../core/utilities/hash_utils.dart';
import '../thumbnail_service/thumbnail_service.dart';
import 'exif_service.dart';

class ImportMediaResult {
  const ImportMediaResult({required this.item, required this.isDuplicate});

  final MediaItem item;
  final bool isDuplicate;
}

class MediaService {
  MediaService(
    this._mediaRepo,
    this._paths,
    this._exifService,
    this._thumbnailService, {
    this.deleteRemoteMessage,
    this.verifyOriginal,
    this.inUse,
    this.onMediaQueuedForUpload,
  });

  final MediaRepository _mediaRepo;
  final StoragePaths _paths;
  final ExifService _exifService;
  final ThumbnailService _thumbnailService;
  final Future<void> Function(int telegramMessageId)? deleteRemoteMessage;
  final VoidCallback? onMediaQueuedForUpload;
  final Future<bool> Function(MediaItem)? verifyOriginal;
  final bool Function(MediaItem)? inUse;
  bool _cleaning = false;

  static const _uuid = Uuid();

  Future<ImportMediaResult> importFile(
    File sourceFile, {
    required String mediaType,
    required String mimeType,
    String? originalName,
    DateTime? fallbackTimestamp,
    int? width,
    int? height,
    double? duration,
    String? folderPath,
  }) {
    return _registerLocalFile(
      sourceFile,
      mediaType: mediaType,
      mimeType: mimeType,
      copyIntoVault: true,
      originalName: originalName,
      fallbackTimestamp: fallbackTimestamp,
      width: width,
      height: height,
      duration: duration,
      folderPath: folderPath,
    );
  }

  /// Registers an existing device file (e.g. from Android MediaStore) without
  /// duplicating it inside app-private `uploads/`, avoiding storage bloat.
  Future<ImportMediaResult> registerDeviceFile(
    File deviceFile, {
    required String mediaType,
    required String mimeType,
    String? originalName,
    DateTime? fallbackTimestamp,
    int? width,
    int? height,
    double? duration,
    String? folderPath,
    bool triggerBackgroundWorkers = true,
  }) {
    return _registerLocalFile(
      deviceFile,
      mediaType: mediaType,
      mimeType: mimeType,
      copyIntoVault: false,
      originalName: originalName,
      fallbackTimestamp: fallbackTimestamp,
      width: width,
      height: height,
      duration: duration,
      folderPath: folderPath,
      triggerBackgroundWorkers: triggerBackgroundWorkers,
    );
  }

  Future<ImportMediaResult> _registerLocalFile(
    File sourceFile, {
    required String mediaType,
    required String mimeType,
    required bool copyIntoVault,
    String? originalName,
    DateTime? fallbackTimestamp,
    int? width,
    int? height,
    double? duration,
    String? folderPath,
    bool triggerBackgroundWorkers = true,
  }) async {
    if (mediaType != 'photo' && mediaType != 'video') {
      throw const MediaException('Only photos and videos can be imported.');
    }
    if (!sourceFile.existsSync()) {
      throw const MediaException('Selected file does not exist.');
    }

    final sizeBytes = await sourceFile.length();
    if (sizeBytes <= 0) {
      throw const MediaException('Selected file is empty or unreadable.');
    }

    final checksum = await HashUtils.sha256File(sourceFile);
    final duplicate = await _mediaRepo.findByChecksum(checksum);
    if (duplicate != null) {
      return ImportMediaResult(item: duplicate, isDuplicate: true);
    }

    final fileName = originalName ?? p.basename(sourceFile.path);
    File targetFile = sourceFile;
    String storedLocalPath = p.normalize(sourceFile.path);

    if (copyIntoVault) {
      final rawExt = p.extension(fileName).toLowerCase();
      final safeExt = rawExt.length > 12 ? rawExt.substring(0, 12) : rawExt;
      targetFile = File(
        p.join(_paths.uploadsDir.path, '${_uuid.v4()}$safeExt'),
      );
      await _paths.uploadsDir.create(recursive: true);
      await sourceFile.copy(targetFile.path);
      storedLocalPath = _paths.toRelative(targetFile.path);
    }

    try {
      ExtractedPhotoMetadata photoMeta = const ExtractedPhotoMetadata();
      if (mediaType == 'photo') {
        photoMeta = await _exifService.extractFromPhoto(targetFile);
      }

      final fallbackTime = (fallbackTimestamp ?? sourceFile.lastModifiedSync())
          .toUtc();
      final capturedAt = (photoMeta.capturedAt ?? fallbackTime).toUtc();
      final sourceLabel = photoMeta.capturedAt != null
          ? 'Original capture time'
          : 'File date fallback';

      final created = await _mediaRepo.createMedia(
        originalName: fileName,
        mediaType: mediaType,
        mimeType: mimeType,
        sizeBytes: sizeBytes,
        captureTime: capturedAt.toIso8601String(),
        captureSource: sourceLabel,
        localPath: storedLocalPath,
        checksum: checksum,
        width: photoMeta.width ?? width,
        height: photoMeta.height ?? height,
        duration: mediaType == 'video' ? duration : null,
        latitude: photoMeta.latitude,
        longitude: photoMeta.longitude,
        cameraMake: photoMeta.cameraMake,
        cameraModel: photoMeta.cameraModel,
        lensModel: photoMeta.lensModel,
        folderPath: folderPath,
      );

      if (triggerBackgroundWorkers) {
        unawaited(_thumbnailService.processPendingJobs());
        onMediaQueuedForUpload?.call();
      }
      return ImportMediaResult(item: created, isDuplicate: false);
    } catch (error) {
      if (copyIntoVault && targetFile.existsSync()) {
        await targetFile.delete();
      }
      rethrow;
    }
  }

  Future<bool> permanentlyDelete(String mediaId) async {
    final existing = await _mediaRepo.getMedia(mediaId);
    if (existing == null) return false;

    final remoteMsgId = existing.telegramMessageId;
    if (remoteMsgId != null &&
        deleteRemoteMessage != null &&
        !await _mediaRepo.hasOtherReference(existing, remote: true)) {
      await deleteRemoteMessage!.call(remoteMsgId);
    }

    final localPath = await _mediaRepo.deleteMedia(mediaId);
    if (localPath != null) {
      final file = _paths.resolveLocal(localPath);
      final normalizedDocs = p.normalize(_paths.documentsDir.path);
      final normalizedFile = p.normalize(file.path);
      if (p.isWithin(normalizedDocs, normalizedFile) && file.existsSync()) {
        await file.delete();
      }
    }

    final ext = p.extension(existing.originalName).toLowerCase();
    final safeExt = ext.length > 12 ? ext.substring(0, 12) : ext;
    for (final file in [
      _paths.thumbnailFile(mediaId),
      _paths.microThumbnailFile(mediaId),
      _paths.proxyFile(mediaId),
      _paths.telegramCacheFile(mediaId, safeExt),
    ]) {
      if (file.existsSync()) {
        await file.delete();
      }
    }
    _paths.thumbnailIndex.invalidate(mediaId);
    return true;
  }

  Future<bool> retryProcessing(String mediaId) async {
    final ok = await _mediaRepo.retryMedia(mediaId);
    if (ok) {
      unawaited(_thumbnailService.processPendingJobs());
      onMediaQueuedForUpload?.call();
    }
    return ok;
  }

  Future<bool> _owned(File file) async {
    if (file.parent.path != _paths.uploadsDir.path ||
        await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
      return false;
    }
    final docs = await _paths.documentsDir.resolveSymbolicLinks();
    return p.dirname(await file.resolveSymbolicLinks()) ==
        p.join(docs, 'uploads');
  }

  Future<FreeUpSpaceResult> previewFreeUpSpace() async {
    final candidates = await _mediaRepo.listBackedUpWithLocalCopy();
    final items = <MediaItem>[];
    var external = 0;
    for (final item in candidates) {
      final file = _paths.resolveLocal(item.localPath);
      if (!await _owned(file)) {
        external++;
        continue;
      }
      items.add(item);
    }
    return FreeUpSpaceResult(
      freedCount: items.length,
      freedBytes: items.fold<int>(0, (n, m) => n + m.sizeBytes),
      externalSkippedCount: external,
      candidates: List.unmodifiable(items),
    );
  }

  /// Only evaluate the records shown in the confirmation. Missing network,
  /// account, fresh remote proof or local identity all mean keep the file.
  Future<FreeUpSpaceResult> freeUpDeviceSpace({
    FreeUpSpaceResult? preview,
    bool Function()? cancelled,
    void Function(int, int)? progress,
  }) async {
    if (_cleaning) throw StateError('Cleanup already running');
    _cleaning = true;
    try {
      final plan = preview ?? await previewFreeUpSpace();
      final outcomes = <({String name, String result})>[];
      var bytes = 0;
      var count = 0;
      for (final item in plan.candidates) {
        if (cancelled?.call() == true) break;
        progress?.call(outcomes.length + 1, plan.candidates.length);
        var status = 'Kept · verification unavailable';
        try {
          final file = _paths.resolveLocal(item.localPath);
          final digest = item.checksum;
          if (digest == null ||
              !RegExp(r'^[0-9a-f]{64}$').hasMatch(digest) ||
              item.sizeBytes <= 0 ||
              !await _owned(file) ||
              (inUse?.call(item) ?? false) ||
              !await _mediaRepo.isVisible(item.id)) {
            status = 'Kept · unavailable or in use';
          } else if (verifyOriginal != null) {
            final before = await file.stat();
            if (before.size != item.sizeBytes ||
                !await _owned(file) ||
                await HashUtils.sha256File(file) != digest) {
              status = 'Kept · local content changed';
            } else if (await verifyOriginal!(item)
                .timeout(const Duration(minutes: 6))) {
              final removed = await _mediaRepo.releaseVerifiedUpload(
                item,
                () async {
                  if (!await _owned(file)) return false;
                  final now = await file.stat();
                  if (now.size != before.size ||
                      now.modified != before.modified ||
                      now.changed != before.changed ||
                      (cancelled?.call() ?? false) ||
                      (inUse?.call(item) ?? false)) {
                    return false;
                  }
                  await file.delete();
                  return true;
                },
              );
              if (removed) {
                bytes += item.sizeBytes;
                count++;
              }
              status = removed
                  ? 'Verified · local copy removed'
                  : 'Kept · changed or in use';
            }
          }
        } on TimeoutException {
          status = 'Kept · verification timed out';
        } catch (_) {
          status = 'Could not complete verification or cleanup';
        }
        outcomes.add((name: item.originalName, result: status));
      }
      return FreeUpSpaceResult(
        freedCount: count,
        freedBytes: bytes,
        externalSkippedCount: plan.externalSkippedCount,
        outcomes: outcomes,
      );
    } finally {
      _cleaning = false;
    }
  }
}

class FreeUpSpaceResult {
  const FreeUpSpaceResult({
    required this.freedCount,
    required this.freedBytes,
    this.externalSkippedCount = 0,
    this.candidates = const [],
    this.outcomes = const [],
  });

  final int freedCount;
  final int freedBytes;
  final int externalSkippedCount;
  final List<MediaItem> candidates;
  final List<({String name, String result})> outcomes;
}
