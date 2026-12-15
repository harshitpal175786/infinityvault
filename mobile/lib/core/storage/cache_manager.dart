import 'dart:io';

import 'package:path/path.dart' as p;

import '../../services/telegram_service/telegram_media_cache.dart';
import '../database/app_database.dart';
import '../database/repositories/media_repository.dart';
import 'storage_paths.dart';

enum CacheKind {
  originals('Downloaded originals'),
  thumbnails('Offline thumbnails'),
  previews('720p video previews'),
  tdlib('TDLib database and media');

  const CacheKind(this.label);
  final String label;
}

typedef CacheEntry = ({File file, String id, int bytes, DateTime modified});

class CacheSummary {
  CacheSummary(this.kind);
  final CacheKind kind;
  int bytes = 0;
  int reclaimable = 0;
  final files = <CacheEntry>[];
}

/// Only known, completed cache files are candidates. Never delete an entire
/// directory, a source path referenced in Drift, or a TDLib-managed file.
class VaultCacheManager {
  VaultCacheManager(this.paths, this.db, this.cache);
  final StoragePaths paths;
  final AppDatabase db;
  final TelegramMediaCache cache;

  Directory _directory(CacheKind kind) => switch (kind) {
    CacheKind.originals => paths.telegramCacheDir,
    CacheKind.thumbnails => paths.thumbnailsDir,
    CacheKind.previews => paths.videoProxiesDir,
    CacheKind.tdlib => paths.tdlibDir,
  };

  String? _id(CacheKind kind, String name) {
    if (name.endsWith('.part') || name.endsWith('.part.mp4')) return null;
    return switch (kind) {
      CacheKind.originals => p.basenameWithoutExtension(name),
      CacheKind.thumbnails => RegExp(
        r'^(.+)_(?:thumb|micro)\.jpg$',
      ).firstMatch(name)?.group(1),
      CacheKind.previews =>
        name.endsWith('.mp4') ? p.basenameWithoutExtension(name) : null,
      CacheKind.tdlib => null,
    };
  }

  bool _busy(CacheKind kind, String id) =>
      cache.isBusy(id) ||
      (kind == CacheKind.thumbnails &&
          (paths.thumbnailIndex.isObserved(id) ||
              (cache.thumbnailService?.isProcessing ?? false)));

  Future<({Set<String> sources, Set<String> backedUp})> _index() async {
    final rows = await db
        .customSelect(
          'SELECT id, local_path, telegram_message_id FROM media_items',
        )
        .get();
    return (
      sources: {
        for (final r in rows)
          p.normalize(paths.resolveLocal(r.read<String>('local_path')).path),
      },
      backedUp: {
        for (final r in rows)
          if (r.readNullable<int>('telegram_message_id') != null)
            r.read<String>('id'),
      },
    );
  }

  Future<List<CacheSummary>> scan() async {
    final index = await _index();
    final result = <CacheSummary>[];
    for (final kind in CacheKind.values) {
      final dir = _directory(kind);
      final summary = CacheSummary(kind);
      result.add(summary);
      if (await FileSystemEntity.type(dir.path, followLinks: false) !=
          FileSystemEntityType.directory) {
        continue;
      }
      await for (final file in dir.list(
        followLinks: false,
        recursive: kind == CacheKind.tdlib,
      )) {
        if (file is! File) continue;
        final stat = await file.stat();
        if (stat.type != FileSystemEntityType.file) continue;
        summary.bytes += stat.size;
        final id = _id(kind, p.basename(file.path));
        if (id == null ||
            index.sources.contains(p.normalize(file.path)) ||
            _busy(kind, id) ||
            (kind == CacheKind.thumbnails && !index.backedUp.contains(id))) {
          continue;
        }
        summary.reclaimable += stat.size;
        summary.files.add((
          file: file,
          id: id,
          bytes: stat.size,
          modified: stat.modified,
        ));
      }
    }
    return result;
  }

  Future<int> clear(CacheSummary reviewed) async {
    final kind = reviewed.kind;
    if (kind == CacheKind.tdlib) return 0;
    final dir = _directory(kind);
    if (await FileSystemEntity.type(dir.path, followLinks: false) !=
        FileSystemEntityType.directory) {
      return 0;
    }
    final index = await _index();
    final repo = MediaRepository(db);
    var freed = 0;
    for (final entry in reviewed.files) {
      final file = entry.file;
      if (file.parent.path != dir.path ||
          index.sources.contains(p.normalize(file.path)) ||
          _id(kind, p.basename(file.path)) != entry.id ||
          (kind == CacheKind.thumbnails &&
              !index.backedUp.contains(entry.id))) {
        continue;
      }
      try {
        if (await FileSystemEntity.type(file.path, followLinks: false) !=
            FileSystemEntityType.file) {
          continue;
        }
        final stat = await file.stat();
        if (stat.size != entry.bytes ||
            stat.modified != entry.modified ||
            _busy(kind, entry.id)) {
          continue;
        }
        await file.delete();
        freed += entry.bytes;
        if (kind == CacheKind.thumbnails) cache.resetThumbnail(entry.id);
        if (kind == CacheKind.previews) {
          await repo.setVideoProxyState(entry.id, 'pending');
        }
      } on FileSystemException {
        // Concurrent Android cache reclamation is harmless.
      }
    }
    return freed;
  }
}
