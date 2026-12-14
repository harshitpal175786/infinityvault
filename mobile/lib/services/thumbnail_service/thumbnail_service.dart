import 'dart:async';
import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;

import '../../core/database/app_database.dart';
import '../../core/logging/app_logger.dart';
import '../../core/storage/storage_paths.dart';

/// Optional platform hook plugged in during Phase 7 for extracting video frames.
typedef VideoFrameExtractor = Future<File?> Function(
  File videoFile,
  File targetFrameFile,
);

class ThumbnailService {
  ThumbnailService(
    this._db,
    this._paths,
    this._logger, {
    this.videoFrameExtractor,
  });

  final AppDatabase _db;
  final StoragePaths _paths;
  final AppLogger _logger;
  final VideoFrameExtractor? videoFrameExtractor;

  static const MethodChannel _mediaToolsChannel = MethodChannel(
    'dev.infinityvault/media_tools',
  );

  static const int thumbLongestEdge = 400;
  static const int microLongestEdge = 32;
  static const int thumbQuality = 80;
  static const int microQuality = 45;

  Future<int>? _inFlight;

  bool get isProcessing => _inFlight != null;

  /// Processes queued thumbnail jobs serially so heavy decoding never starves
  /// UI threads or exhausts mobile memory. Callers arriving mid-run await the
  /// active drain instead of returning prematurely.
  Future<int> processPendingJobs() {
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
    var processed = 0;
    while (true) {
      final job = await _nextQueuedJob();
      if (job == null) break;
      await _runSingleJob(job);
      processed++;
    }
    return processed;
  }

  /// Generates 400px + 32px thumbnails directly from [source] into [thumbOut]
  /// and [microOut]. Uses Android native BitmapFactory/MediaMetadataRetriever
  /// when available (~20 ms) and falls back to pure Dart in unit tests.
  Future<bool> generateFromFile({
    required File source,
    required File thumbOut,
    required File microOut,
    required String mediaType,
  }) async {
    if (!source.existsSync()) return false;
    if (!Platform.isAndroid &&
        mediaType == 'video' &&
        videoFrameExtractor == null) {
      throw UnsupportedError(
        'Video thumbnail extraction is enabled in Phase 7.',
      );
    }
    if (!_paths.thumbnailsDir.existsSync()) {
      await _paths.thumbnailsDir.create(recursive: true);
    }

    if (Platform.isAndroid) {
      try {
        final method = mediaType == 'video'
            ? 'createVideoThumbnail'
            : 'createImageThumbnail';
        final ok = await _mediaToolsChannel.invokeMethod<bool>(method, {
          'sourcePath': source.path,
          'thumbPath': thumbOut.path,
          'microPath': microOut.path,
          'maxEdge': thumbLongestEdge,
          'microEdge': microLongestEdge,
          'thumbQuality': thumbQuality,
          'microQuality': microQuality,
        });
        if (ok == true && thumbOut.existsSync()) {
          return true;
        }
        if (ok == false) {
          return false;
        }
      } on MissingPluginException {
        // Test environment without Android channel: fall through to Dart fallback.
      } on PlatformException catch (err) {
        _logger.debug('Thumbnail', 'Native thumbnailer error: ${err.message}');
      } catch (_) {
        // Uninitialized ServicesBinding in pure-Dart host tests: fall through.
      }
    }

    // Pure-Dart fallback (unit tests / desktop host).
    File frameFile = source;
    File? tempFrame;
    if (mediaType == 'video') {
      if (videoFrameExtractor == null) {
        throw UnsupportedError(
          'Video thumbnail extraction is enabled in Phase 7.',
        );
      }
      final candidate = File('${thumbOut.path}.frame.jpg');
      final extracted = await videoFrameExtractor!(source, candidate);
      if (extracted == null || !extracted.existsSync()) {
        throw StateError('Could not extract frame from video');
      }
      frameFile = extracted;
      tempFrame = extracted;
    }

    try {
      final sourcePath = frameFile.path;
      final thumbPath = thumbOut.path;
      final microPath = microOut.path;

      await Isolate.run(() {
        final bytes = File(sourcePath).readAsBytesSync();
        var decoded = img.decodeImage(bytes);
        if (decoded == null) {
          throw const FormatException('Unable to decode image');
        }
        decoded = img.bakeOrientation(decoded);

        final thumb = _resizeMaxEdge(decoded, thumbLongestEdge);
        File(thumbPath).writeAsBytesSync(
          img.encodeJpg(thumb, quality: thumbQuality),
          flush: true,
        );

        final micro = img.gaussianBlur(
          _resizeMaxEdge(decoded, microLongestEdge),
          radius: 2,
        );
        File(microPath).writeAsBytesSync(
          img.encodeJpg(micro, quality: microQuality),
          flush: true,
        );
      });
      return thumbOut.existsSync();
    } finally {
      if (tempFrame != null && tempFrame.existsSync()) {
        await tempFrame.delete();
      }
    }
  }

  Future<void> generateForMedia(String mediaId) async {
    final media = await (_db.select(
      _db.mediaItems,
    )..where((t) => t.id.equals(mediaId))).getSingleOrNull();
    if (media == null) {
      throw StateError('Media $mediaId not found');
    }

    final source = _paths.resolveLocal(media.localPath);
    if (!source.existsSync()) {
      throw FileSystemException('Local original is missing', source.path);
    }

    final thumbOut = _paths.thumbnailFile(mediaId);
    final microOut = _paths.microThumbnailFile(mediaId);
    final ok = await generateFromFile(
      source: source,
      thumbOut: thumbOut,
      microOut: microOut,
      mediaType: media.mediaType,
    );
    if (!ok) {
      throw const FormatException('Unable to generate thumbnail from source');
    }
    _paths.thumbnailIndex.publish(mediaId, thumbOut);
  }

  static img.Image _resizeMaxEdge(img.Image source, int maxEdge) {
    if (source.width <= maxEdge && source.height <= maxEdge) {
      return source;
    }
    if (source.width >= source.height) {
      return img.copyResize(
        source,
        width: maxEdge,
        interpolation: img.Interpolation.average,
      );
    }
    return img.copyResize(
      source,
      height: maxEdge,
      interpolation: img.Interpolation.average,
    );
  }

  Future<ThumbnailJob?> _nextQueuedJob() {
    return (_db.select(_db.thumbnailJobs)
          ..where((t) => t.status.equals('queued'))
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)])
          ..limit(1))
        .getSingleOrNull();
  }

  Future<void> _runSingleJob(ThumbnailJob job) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await _db.transaction(() async {
      await (_db.update(
        _db.thumbnailJobs,
      )..where((t) => t.id.equals(job.id))).write(
        ThumbnailJobsCompanion(
          status: const Value('running'),
          attempts: Value(job.attempts + 1),
          updatedAt: Value(now),
        ),
      );
      await (_db.update(
        _db.mediaItems,
      )..where((t) => t.id.equals(job.mediaId))).write(
        MediaItemsCompanion(
          thumbState: const Value('running'),
          updatedAt: Value(now),
        ),
      );
    });

    try {
      await generateForMedia(job.mediaId);
      final doneAt = DateTime.now().toUtc().toIso8601String();
      await _db.transaction(() async {
        await (_db.update(
          _db.thumbnailJobs,
        )..where((t) => t.id.equals(job.id))).write(
          ThumbnailJobsCompanion(
            status: const Value('done'),
            lastError: const Value(null),
            updatedAt: Value(doneAt),
          ),
        );
        await (_db.update(
          _db.mediaItems,
        )..where((t) => t.id.equals(job.mediaId))).write(
          MediaItemsCompanion(
            thumbState: const Value('ready'),
            updatedAt: Value(doneAt),
          ),
        );
      });
    } catch (error, stackTrace) {
      _logger.warning(
        'Thumbnail',
        'Failed thumbnail for ${job.mediaId}',
        error,
      );
      _logger.debug('Thumbnail', stackTrace.toString());
      final failedAt = DateTime.now().toUtc().toIso8601String();
      await _db.transaction(() async {
        await (_db.update(
          _db.thumbnailJobs,
        )..where((t) => t.id.equals(job.id))).write(
          ThumbnailJobsCompanion(
            status: const Value('failed'),
            lastError: Value(error.toString()),
            updatedAt: Value(failedAt),
          ),
        );
        await (_db.update(
          _db.mediaItems,
        )..where((t) => t.id.equals(job.mediaId))).write(
          MediaItemsCompanion(
            thumbState: const Value('failed'),
            updatedAt: Value(failedAt),
          ),
        );
      });
    }
  }
}
