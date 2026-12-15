import 'dart:async';
import 'dart:collection';
import 'dart:io';

import 'package:flutter/foundation.dart' show ValueNotifier;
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

  final _inFlightDownloads = <String, _OriginalTransfer>{};
  final _protectedPaths = <String, int>{};
  bool _deferredEviction = false;
  Future<void> _evictionTail = Future.value();
  bool _disposed = false;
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

  bool isBusy(String id) =>
      _inFlightDownloads.containsKey(id) ||
      _queuedOrActiveThumbs.contains(id) ||
      _protectedPaths.keys.any(
        (path) => p.basenameWithoutExtension(path) == id,
      );

  void resetThumbnail(String id) {
    _failedThumbIds.remove(id);
    _paths.thumbnailIndex.invalidate(id);
  }

  /// Protect the original for the entire time a viewer or editor needs it,
  /// including the interval between a download and Flutter opening the file.
  void Function() protectOriginal(MediaItem item) {
    final path = _cacheFileFor(item).path;
    _protectedPaths[path] = (_protectedPaths[path] ?? 0) + 1;
    var released = false;
    return () {
      if (released) return;
      released = true;
      final count = _protectedPaths[path]!;
      if (count > 1) {
        _protectedPaths[path] = count - 1;
      } else {
        _protectedPaths.remove(path);
        if (_deferredEviction && !_disposed) {
          _deferredEviction = false;
          unawaited(evictLeastRecentlyUsed());
        }
      }
    };
  }

  /// Prefetch never queues behind another transfer. A newly selected photo
  /// starts immediately, or raises the priority of the same transfer.
  Future<void> prefetchPhoto(MediaItem item) async {
    if (_disposed ||
        item.mediaType != 'photo' ||
        item.trashedAt != null ||
        item.telegramMessageId == null ||
        item.sizeBytes <= 0 ||
        item.sizeBytes > 32 * 1024 * 1024 ||
        item.sizeBytes > maxCacheBytes ||
        _inFlightDownloads.isNotEmpty ||
        findCachedOriginal(item) != null) {
      return;
    }
    try {
      await _startTransfer(item, priority: 1);
    } on Exception {
      // A speculative miss must never mark an item failed or interrupt paging.
    }
  }

  Future<File> ensureLocalOriginal(
    MediaItem item, {
    TelegramProgressCallback? onProgress,
  }) {
    final running = _inFlightDownloads[item.id];
    if (running != null) {
      if (onProgress != null) running.listeners.add(onProgress);
      running.priority.value = 32;
      return running.result;
    }
    final existing = findCachedOriginal(item);
    if (existing != null) return Future.value(existing);
    if (item.telegramMessageId == null) {
      return Future.error(
        const TelegramGatewayException(
          'Original file is missing locally and has no Telegram backup message ID.',
          code: 404,
        ),
      );
    }
    return _startTransfer(item, priority: 32, onProgress: onProgress);
  }

  Future<File> _startTransfer(
    MediaItem item, {
    required int priority,
    TelegramProgressCallback? onProgress,
  }) {
    final transfer = _OriginalTransfer(priority);
    if (onProgress != null) transfer.listeners.add(onProgress);
    _inFlightDownloads[item.id] = transfer;
    transfer.result =
        Future.sync(
              () => _gateway.downloadMediaFromSavedMessages(
                messageId: item.telegramMessageId!,
                destinationFile: _cacheFileFor(item),
                priority: transfer.priority,
                onProgress: transfer.progress,
              ),
            )
            .then((file) {
              if (!_disposed) {
                unawaited(evictLeastRecentlyUsed(protectPath: file.path));
              }
              return file;
            })
            .whenComplete(() {
              _inFlightDownloads.remove(item.id);
              transfer.priority.dispose();
              transfer.listeners.clear();
            });
    return transfer.result;
  }

  void stopProgress(String id, TelegramProgressCallback listener) {
    _inFlightDownloads[id]?.listeners.remove(listener);
  }

  /// Evicts oldest files in `telegram_cache/` when total size exceeds
  /// [maxCacheBytes], shrinking down to ~85% of the cap while leaving
  /// [protectPath] (the just-downloaded file) untouched.
  Future<int> evictLeastRecentlyUsed({String? protectPath}) {
    if (_disposed || maxCacheBytes <= 0) return Future.value(0);
    // Serialize disk scans so concurrent completions cannot both evict from
    // the same stale size snapshot. Dispose waits for this queue to drain.
    final result = _evictionTail.then((_) async {
      try {
        return await _evict(protectPath);
      } on FileSystemException {
        // Android may reclaim the cache directory during enumeration.
        return 0;
      }
    });
    _evictionTail = result.then<void>((_) {});
    return result;
  }

  Future<int> _evict(String? protectPath) async {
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

    _deferredEviction = false;
    if (totalBytes <= maxCacheBytes) return 0;
    final targetBytes = (maxCacheBytes * 0.85).round();
    files.sort((a, b) => a.modified.compareTo(b.modified));

    var freed = 0;
    for (final entry in files) {
      if (totalBytes - freed <= targetBytes) break;
      if (isBusy(p.basenameWithoutExtension(entry.file.path))) {
        continue;
      }
      if (entry.file.path == protectPath) continue;
      try {
        await entry.file.delete();
        freed += entry.bytes;
      } catch (_) {
        // Ignore deletion race.
      }
    }
    _deferredEviction =
        totalBytes - freed > maxCacheBytes && _protectedPaths.isNotEmpty;
    return freed;
  }

  File _cacheFileFor(MediaItem item) {
    final ext = p.extension(item.originalName).toLowerCase();
    final safeExt = ext.length > 12 ? ext.substring(0, 12) : ext;
    return _paths.telegramCacheFile(item.id, safeExt);
  }

  Future<void> dispose() async {
    _disposed = true;
    _pendingThumbQueue.clear();
    await _evictionTail;
    await _thumbReadyController.close();
  }
}

class _OriginalTransfer {
  _OriginalTransfer(int value) : priority = ValueNotifier(value);
  final ValueNotifier<int> priority;
  final listeners = <TelegramProgressCallback>{};
  late final Future<File> result;

  void progress(int bytes, int total) {
    for (final listener in listeners.toList()) {
      listener(bytes, total);
    }
  }
}
