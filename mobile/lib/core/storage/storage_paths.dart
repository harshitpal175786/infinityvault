import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import '../errors/app_exception.dart';
import 'thumbnail_index.dart';

/// Resolves persistent app data, support files, and disposable cache folders.
///
/// Mirrors the Python backend's relative-path contract (`DATA_DIR`): paths
/// persisted in SQLite are stored relative to [documentsDir] so data survives
/// container/sandbox path changes across app updates.
class StoragePaths {
  StoragePaths({
    required this.documentsDir,
    required this.supportDir,
    required this.temporaryDir,
  });

  final thumbnailIndex = ThumbnailIndex();
  final Directory documentsDir;
  final Directory supportDir;
  final Directory temporaryDir;

  Directory get databaseDir => Directory(p.join(documentsDir.path, 'db'));
  File get databaseFile => File(p.join(databaseDir.path, 'infinityvault.db'));

  Directory get uploadsDir => Directory(p.join(documentsDir.path, 'uploads'));
  Directory get thumbnailsDir =>
      Directory(p.join(supportDir.path, 'thumbnails'));
  Directory get videoProxiesDir =>
      Directory(p.join(supportDir.path, 'video_proxies'));
  Directory get tdlibDir => Directory(p.join(supportDir.path, 'tdlib'));
  Directory get telegramCacheDir =>
      Directory(p.join(temporaryDir.path, 'telegram_cache'));

  File thumbnailFile(String mediaId) =>
      File(p.join(thumbnailsDir.path, '${mediaId}_thumb.jpg'));

  File microThumbnailFile(String mediaId) =>
      File(p.join(thumbnailsDir.path, '${mediaId}_micro.jpg'));

  File proxyFile(String mediaId) =>
      File(p.join(videoProxiesDir.path, '$mediaId.mp4'));

  File telegramCacheFile(String mediaId, String extension) =>
      File(p.join(telegramCacheDir.path, '$mediaId$extension'));

  static Future<StoragePaths> initialize() async {
    try {
      final docs = await getApplicationDocumentsDirectory();
      final support = await getApplicationSupportDirectory();
      final temp = await getTemporaryDirectory();
      final paths = StoragePaths(
        documentsDir: docs,
        supportDir: support,
        temporaryDir: temp,
      );
      await paths.ensureDirectories();
      return paths;
    } catch (error) {
      throw StorageException(
        'Could not initialize application storage directories.',
        cause: error,
      );
    }
  }

  Future<void> ensureDirectories() async {
    await Future.wait([
      databaseDir.create(recursive: true),
      uploadsDir.create(recursive: true),
      thumbnailsDir.create(recursive: true),
      videoProxiesDir.create(recursive: true),
      tdlibDir.create(recursive: true),
      telegramCacheDir.create(recursive: true),
    ]);
  }

  /// Converts an absolute file path inside [documentsDir] into a portable
  /// relative path (e.g. `uploads/abc.jpg`).
  String toRelative(String path) {
    final normalizedRoot = p.normalize(documentsDir.path);
    final normalizedTarget = p.normalize(path);
    if (p.isWithin(normalizedRoot, normalizedTarget)) {
      return p.relative(normalizedTarget, from: normalizedRoot);
    }
    return p.basename(normalizedTarget);
  }

  /// Resolves a stored relative path back to a [File] under [documentsDir].
  File resolveLocal(String storedPath) {
    if (storedPath.isEmpty) {
      return File(p.join(uploadsDir.path, '__missing__'));
    }
    if (p.isAbsolute(storedPath)) {
      return File(storedPath);
    }
    return File(p.join(documentsDir.path, storedPath));
  }
}
