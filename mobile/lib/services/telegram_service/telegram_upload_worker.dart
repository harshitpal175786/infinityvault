import 'dart:async';

import 'package:drift/drift.dart';

import '../../core/database/app_database.dart';
import '../../core/database/repositories/media_repository.dart';
import '../../core/database/repositories/upload_repository.dart';
import '../../core/logging/app_logger.dart';
import '../../core/storage/storage_paths.dart';
import 'telegram_gateway.dart';
import 'telegram_models.dart';

class UploadWorkerProgress {
  const UploadWorkerProgress({
    required this.mediaId,
    required this.fileName,
    required this.uploadedBytes,
    required this.totalBytes,
  });

  final String mediaId;
  final String fileName;
  final int uploadedBytes;
  final int totalBytes;

  double get fraction =>
      totalBytes > 0 ? (uploadedBytes / totalBytes).clamp(0.0, 1.0) : 0.0;
}

/// Serial background upload queue pushing local media files to Telegram Saved
/// Messages without recompression and guarding against duplicate uploads.
class TelegramUploadWorker {
  TelegramUploadWorker(
    this._db,
    this._mediaRepo,
    this._uploadRepo,
    this._paths,
    this._gateway,
    this._logger, {
    this.onAutoBackupThresholdReached,
    this.shouldYield,
    this.canUpload,
  });

  final AppDatabase _db;
  final MediaRepository _mediaRepo;
  final UploadRepository _uploadRepo;
  final StoragePaths _paths;
  final TelegramGateway _gateway;
  final AppLogger _logger;
  final Future<void> Function()? onAutoBackupThresholdReached;
  final bool Function()? shouldYield;
  final Future<bool> Function()? canUpload;

  final StreamController<UploadWorkerProgress?> _progressController =
      StreamController<UploadWorkerProgress?>.broadcast();

  Stream<UploadWorkerProgress?> get progressStream =>
      _progressController.stream;

  Future<int>? _inFlight;

  bool get isProcessing => _inFlight != null;

  String buildUploadCaption(MediaItem item) {
    final buffer = StringBuffer()
      ..writeln('InfinityVault backup')
      ..writeln('Original: ${item.originalName}')
      ..writeln('Type: ${item.mediaType}')
      ..writeln('Captured: ${item.captureTime}')
      ..write('Vault ID: ${item.id}');
    return buffer.toString();
  }

  /// Processes queued upload jobs serially. Concurrent callers coalesce onto
  /// the active drain future so manual sync triggers wait for completion.
  Future<int> processPendingUploads() {
    if (_inFlight != null) return _inFlight!;
    final future = _drainQueue();
    _inFlight = future;
    return future.whenComplete(() {
      if (identical(_inFlight, future)) {
        _inFlight = null;
      }
    });
  }

  Future<int> _drainQueue() async {
    var uploadedCount = 0;

    try {
      if (canUpload != null && !await canUpload!()) return 0;
      final stage = await _gateway.getCurrentStage();
      if (stage != TelegramAuthStage.ready) {
        return 0;
      }

      // Backfill any un-backed-up previous media rows that lack an upload_jobs
      // row (for example items imported before Telegram was connected).
      await _uploadRepo.ensureUploadJobsForUnbackedUpMedia(
        includeFailed: false,
      );

      while (true) {
        final pending = await _uploadRepo.listPendingJobs(limit: 50);
        if (pending.isEmpty) break;

        var madeProgress = false;
        for (final job in pending) {
          if ((shouldYield?.call() ?? false) ||
              (canUpload != null && !await canUpload!())) {
            return uploadedCount;
          }
          final item = await _mediaRepo.getMedia(job.mediaId);
          if (item == null || item.trashedAt != null) {
            await (_db.delete(
              _db.uploadJobs,
            )..where((t) => t.mediaId.equals(job.mediaId))).go();
            continue;
          }

          // Duplicate upload protection:
          // 1) Same media row already has a Telegram message ID.
          if (item.telegramMessageId != null) {
            await _uploadRepo.markUploadSucceeded(
              item.id,
              telegramMessageId: item.telegramMessageId!,
            );
            madeProgress = true;
            continue;
          }

          // 2) Another active row with the same SHA-256 already backed up.
          final duplicateMsgId = await _findExistingBackupMessageId(item);
          if (duplicateMsgId != null) {
            await _uploadRepo.markUploadSucceeded(
              item.id,
              telegramMessageId: duplicateMsgId,
            );
            uploadedCount += 1;
            madeProgress = true;
            continue;
          }

          final file = _paths.resolveLocal(item.localPath);
          if (!file.existsSync()) {
            await _uploadRepo.markUploadFailed(
              item.id,
              'Local file is missing before upload.',
            );
            continue;
          }

          await _uploadRepo.markUploadStarted(item.id);
          try {
            final result = await _gateway.uploadToSavedMessages(
              file: file,
              fileName: item.originalName,
              caption: buildUploadCaption(item),
              onProgress: (sent, total) {
                if (!_progressController.isClosed) {
                  _progressController.add(
                    UploadWorkerProgress(
                      mediaId: item.id,
                      fileName: item.originalName,
                      uploadedBytes: sent,
                      totalBytes: total > 0 ? total : item.sizeBytes,
                    ),
                  );
                }
              },
            );

            await _uploadRepo.markUploadSucceeded(
              item.id,
              telegramMessageId: result.messageId,
            );
            uploadedCount += 1;
            madeProgress = true;

            final rawChanges = await _db.getSetting(
              AppDatabase.changesSinceBackupKey,
            );
            final changes = int.tryParse(rawChanges ?? '0') ?? 0;
            if ((canUpload == null || await canUpload!()) &&
                changes >= AppDatabase.autoBackupThreshold &&
                onAutoBackupThresholdReached != null) {
              try {
                await onAutoBackupThresholdReached!.call();
              } catch (err, st) {
                _logger.warning(
                  'UploadWorker',
                  'Auto metadata backup skipped',
                  err,
                );
                _logger.error(
                  'UploadWorker',
                  'Auto backup error details',
                  err,
                  st,
                );
              }
            }
          } on TelegramGatewayException catch (err) {
            await _uploadRepo.markUploadFailed(item.id, err.message);
            if (err.isAuthExpired) {
              _logger.warning(
                'UploadWorker',
                'Stopping upload queue: Telegram auth expired.',
              );
              return uploadedCount;
            }
            if (err.isNetworkError) {
              _logger.warning(
                'UploadWorker',
                'Stopping upload queue on network error.',
              );
              return uploadedCount;
            }
          } catch (err, st) {
            _logger.error(
              'UploadWorker',
              'Unexpected upload failure for ${item.id}',
              err,
              st,
            );
            await _uploadRepo.markUploadFailed(item.id, err.toString());
          } finally {
            if (!_progressController.isClosed) {
              _progressController.add(null);
            }
          }
        }
        if (!madeProgress) break;
      }
    } finally {
      if (!_progressController.isClosed) {
        _progressController.add(null);
      }
    }
    return uploadedCount;
  }

  Future<int?> _findExistingBackupMessageId(MediaItem item) async {
    final checksum = item.checksum;
    if (checksum == null || checksum.isEmpty) return null;
    final rows =
        await (_db.select(_db.mediaItems)
              ..where(
                (t) =>
                    t.clientId.equals(AppDatabase.ownerClientId) &
                    t.checksum.equals(checksum) &
                    t.telegramMessageId.isNotNull() &
                    t.trashedAt.isNull(),
              )
              ..limit(1))
            .get();
    if (rows.isEmpty) return null;
    return rows.first.telegramMessageId;
  }

  Future<void> dispose() async {
    await _progressController.close();
  }
}
