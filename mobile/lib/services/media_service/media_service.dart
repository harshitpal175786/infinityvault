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
    this.onMediaQueuedForUpload,
  });

  final MediaRepository _mediaRepo;
  final StoragePaths _paths;
  final ExifService _exifService;
  final ThumbnailService _thumbnailService;
  final Future<void> Function(int telegramMessageId)? deleteRemoteMessage;
  final VoidCallback? onMediaQueuedForUpload;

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
    if (remoteMsgId != null && deleteRemoteMessage != null) {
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

  /// Estimates how much app-private `uploads/` storage can be freed safely
  /// (items with a verified Telegram Saved Messages `telegramMessageId`).
  Future<FreeUpSpaceResult> previewFreeUpSpace() async {
    final candidates = await _mediaRepo.listBackedUpWithLocalCopy();
    final normalizedDocs = p.normalize(_paths.documentsDir.path);
    var bytes = 0;
    var count = 0;
    var externalSkipped = 0;

    for (final item in candidates) {
      final file = _paths.resolveLocal(item.localPath);
      if (!file.existsSync()) continue;
      final normalizedFile = p.normalize(file.path);
      if (!p.isWithin(normalizedDocs, normalizedFile)) {
        externalSkipped += 1;
        continue;
      }
      bytes += file.lengthSync();
      count += 1;
    }

    return FreeUpSpaceResult(
      freedCount: count,
      freedBytes: bytes,
      externalSkippedCount: externalSkipped,
    );
  }

  /// Deletes app-private local copies inside `uploads/` for items already
  /// verified in Telegram Saved Messages, keeping thumbnails on disk so the
  /// timeline remains fast offline.
  Future<FreeUpSpaceResult> freeUpDeviceSpace() async {
    final candidates = await _mediaRepo.listBackedUpWithLocalCopy();
    final normalizedDocs = p.normalize(_paths.documentsDir.path);
    var bytes = 0;
    var count = 0;
    var externalSkipped = 0;

    for (final item in candidates) {
      if (item.telegramMessageId == null) continue;
      final file = _paths.resolveLocal(item.localPath);
      if (!file.existsSync()) {
        await _mediaRepo.setFileState(item.id, 'remote_only');
        continue;
      }
      final normalizedFile = p.normalize(file.path);
      if (!p.isWithin(normalizedDocs, normalizedFile)) {
        externalSkipped += 1;
        continue;
      }
      final len = file.lengthSync();
      await file.delete();
      await _mediaRepo.setFileState(item.id, 'remote_only');
      bytes += len;
      count += 1;
    }

    return FreeUpSpaceResult(
      freedCount: count,
      freedBytes: bytes,
      externalSkippedCount: externalSkipped,
    );
  }
}

class FreeUpSpaceResult {
  const FreeUpSpaceResult({
    required this.freedCount,
    required this.freedBytes,
    this.externalSkippedCount = 0,
  });

  final int freedCount;
  final int freedBytes;
  final int externalSkippedCount;
}
