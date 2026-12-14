import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';
import '../../core/storage/storage_paths.dart';
import '../thumbnail_service/thumbnail_service.dart';
import 'telegram_gateway.dart';
import 'telegram_models.dart';

/// Resolves original media files and grid thumbnails either from local storage
/// (`uploads/` / `thumbnails/`), from cached Telegram downloads
/// (`telegram_cache/`), or on-demand from Telegram Saved Messages.
class TelegramMediaCache {
  TelegramMediaCache(
    this._paths,
    this._gateway, {
    this.thumbnailService,
    this.maxCacheBytes = defaultMaxCacheBytes,
  });

  final StoragePaths _paths;
  final TelegramGateway _gateway;
  final ThumbnailService? thumbnailService;
  final int maxCacheBytes;

  static const int defaultMaxCacheBytes = 500 * 1024 * 1024; // 500 MB cap

  final Map<String, Future<File>> _inFlightDownloads = {};
  final Set<String> _queuedOrActiveThumbs = {};
  final Set<String> _failedThumbIds = {};
  final _pendingThumbQueue = ListQueue<({MediaItem item, bool visibleOnly})>();
  final StreamController<String> _thumbReadyController =
      StreamController<String>.broadcast();

  static const int maxConcurrentThumbDownloads = 4;
  int _activeThumbWorkers = 0;

  /// Emits `mediaId` whenever a micro or 400px thumbnail becomes ready on disk.
  Stream<String> get thumbnailReadyStream => _thumbReadyController.stream;

  /// Returns an existing local or cached copy synchronously without hitting
  /// Telegram, or `null` if the original must be fetched remotely.
  File? findCachedOriginal(MediaItem item) {
    final local = _paths.resolveLocal(item.localPath);
    if (local.existsSync()) return local;

    final cached = _cacheFileFor(item);
    if (cached.existsSync()) {
      try {
        cached.setLastModifiedSync(DateTime.now());
      } catch (_) {
        // Ignore timestamp update errors on read-only filesystems.
      }
      return cached;
    }
    return null;
  }

  /// Schedules a remote thumbnail fetch for [item] prioritizing newly visible
  /// items at the front of the queue (LIFO) with up to 4 concurrent downloads.
  void requestThumbnail(MediaItem item, {bool visibleOnly = false}) {
    if (item.telegramMessageId == null) return;
    if (_failedThumbIds.contains(item.id)) return;
    if (_paths.thumbnailIndex.lookup(item.id) != null) return;
    if (_queuedOrActiveThumbs.contains(item.id)) return;

    _queuedOrActiveThumbs.add(item.id);
    // Visible tiles pushed last get priority so fast scrolling loads what is
    // currently on screen first.
    _pendingThumbQueue.addFirst((item: item, visibleOnly: visibleOnly));
    _pumpThumbWorkers();
  }

  void _pumpThumbWorkers() {
    while (_activeThumbWorkers < maxConcurrentThumbDownloads &&
        _pendingThumbQueue.isNotEmpty) {
      final request = _pendingThumbQueue.removeFirst();
      final item = request.item;
      if (request.visibleOnly && !_paths.thumbnailIndex.isObserved(item.id)) {
        _queuedOrActiveThumbs.remove(item.id);
        continue;
      }
      _activeThumbWorkers += 1;
      unawaited(_fetchThumbnailForItem(item));
    }
  }

  Future<void> _fetchThumbnailForItem(MediaItem item) async {
    try {
      final msgId = item.telegramMessageId;
      if (msgId == null) return;

      final thumbOut = _paths.thumbnailFile(item.id);
      if (await thumbOut.exists()) {
        _emitThumbReady(item.id);
        return;
      }

      // If local or cached original already exists, build thumbnail locally
      // without touching Telegram network.
      final local = _paths.resolveLocal(item.localPath);
      final cached = _cacheFileFor(item);
      final existingLocal = await local.exists()
          ? local
          : await cached.exists()
          ? cached
          : null;
      if (existingLocal != null && thumbnailService != null) {
        final ok = await thumbnailService!.generateFromFile(
          source: existingLocal,
          thumbOut: thumbOut,
          microOut: _paths.microThumbnailFile(item.id),
          mediaType: item.mediaType,
        );
        if (ok) {
          _emitThumbReady(item.id);
        } else {
          _failedThumbIds.add(item.id);
        }
        return;
      }

      final microOut = _paths.microThumbnailFile(item.id);
      final stage = await _gateway.getCurrentStage();
      if (stage != TelegramAuthStage.ready) return;

      final result = await _gateway.downloadThumbnailFromSavedMessages(
        messageId: msgId,
        destinationThumbFile: thumbOut,
        destinationMicroFile: microOut,
        fallbackOriginalFile: _cacheFileFor(item),
      );

      if (result.wroteMicro && result.thumbFile == null) {
        _failedThumbIds.add(item.id);
        _emitThumbReady(item.id, microOnly: true);
      }

      if (result.thumbFile != null && await result.thumbFile!.exists()) {
        _emitThumbReady(item.id);
        return;
      }

      final fallback = result.sourceOriginalFile;
      if (fallback != null &&
          await fallback.exists() &&
          thumbnailService != null) {
        final ok = await thumbnailService!.generateFromFile(
          source: fallback,
          thumbOut: thumbOut,
          microOut: microOut,
          mediaType: item.mediaType,
        );
        if (ok) {
          _emitThumbReady(item.id);
        } else {
          _failedThumbIds.add(item.id);
        }
      } else if (!result.hasAnyResult) {
        _failedThumbIds.add(item.id);
      }
    } catch (_) {
      // Transient network errors shouldn't permanently blacklist unless retry
      // fails repeatedly; keep simple for this session and allow pull-refresh.
      _failedThumbIds.add(item.id);
    } finally {
      _queuedOrActiveThumbs.remove(item.id);
      _activeThumbWorkers -= 1;
      _pumpThumbWorkers();
    }
  }

  bool hasFailedThumbnail(String id) => _failedThumbIds.contains(id);

  void clearFailedCache() {
    _failedThumbIds.clear();
    _paths.thumbnailIndex.clear();
  }

  void _emitThumbReady(String mediaId, {bool microOnly = false}) {
    if (microOnly) {
      _paths.thumbnailIndex.invalidate(mediaId);
    } else {
      _failedThumbIds.remove(mediaId);
      _paths.thumbnailIndex.publish(mediaId, _paths.thumbnailFile(mediaId));
    }
    if (!_thumbReadyController.isClosed) {
      _thumbReadyController.add(mediaId);
    }
  }

  /// Ensures the original file is available on disk, downloading from Telegram
  /// Saved Messages into `telegram_cache/` if needed. Concurrent callers for the
  /// same `mediaId` share a single download.
  Future<File> ensureLocalOriginal(
    MediaItem item, {
    TelegramProgressCallback? onProgress,
  }) {
    final existing = findCachedOriginal(item);
    if (existing != null) return Future.value(existing);

    final msgId = item.telegramMessageId;
    if (msgId == null) {
      return Future.error(
        const TelegramGatewayException(
          'Original file is missing locally and has no Telegram backup message ID.',
          code: 404,
        ),
      );
    }

    final inFlight = _inFlightDownloads[item.id];
    if (inFlight != null) return inFlight;

    final destination = _cacheFileFor(item);
    final future = _downloadWithCleanup(
      item.id,
      msgId,
      destination,
      onProgress,
    );
    _inFlightDownloads[item.id] = future;
    return future;
  }

  Future<File> _downloadWithCleanup(
    String mediaId,
    int msgId,
    File destination,
    TelegramProgressCallback? onProgress,
  ) async {
    try {
      final downloaded = await _gateway.downloadMediaFromSavedMessages(
        messageId: msgId,
        destinationFile: destination,
        onProgress: onProgress,
      );
      unawaited(evictLeastRecentlyUsed(protectPath: downloaded.path));
      return downloaded;
    } finally {
      _inFlightDownloads.remove(mediaId);
    }
  }

  /// Evicts oldest files in `telegram_cache/` when total size exceeds
  /// [maxCacheBytes], shrinking down to ~85% of the cap while leaving
  /// [protectPath] (the just-downloaded file) untouched.
  Future<int> evictLeastRecentlyUsed({String? protectPath}) async {
    final dir = _paths.telegramCacheDir;
    if (!dir.existsSync() || maxCacheBytes <= 0) return 0;

    final files = <({File file, int bytes, DateTime modified})>[];
    var totalBytes = 0;
    await for (final entity in dir.list(followLinks: false)) {
      if (entity is! File) continue;
      if (entity.path.endsWith('.part')) continue;
      try {
        final stat = await entity.stat();
        totalBytes += stat.size;
        files.add((file: entity, bytes: stat.size, modified: stat.modified));
      } catch (_) {
        // File vanished concurrently.
      }
    }

    if (totalBytes <= maxCacheBytes) return 0;
    final targetBytes = (maxCacheBytes * 0.85).round();
    files.sort((a, b) => a.modified.compareTo(b.modified));

    var freed = 0;
    for (final entry in files) {
      if (totalBytes - freed <= targetBytes) break;
      if (protectPath != null && entry.file.path == protectPath) continue;
      try {
        await entry.file.delete();
        freed += entry.bytes;
      } catch (_) {
        // Ignore deletion race.
      }
    }
    return freed;
  }

  File _cacheFileFor(MediaItem item) {
    final ext = p.extension(item.originalName).toLowerCase();
    final safeExt = ext.length > 12 ? ext.substring(0, 12) : ext;
    return _paths.telegramCacheFile(item.id, safeExt);
  }

  Future<void> dispose() async {
    _pendingThumbQueue.clear();
    await _thumbReadyController.close();
  }
}
