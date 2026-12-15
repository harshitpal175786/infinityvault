import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/database/repositories/media_repository.dart';
import 'package:infinityvault/core/errors/app_exception.dart';
import 'package:infinityvault/core/logging/app_logger.dart';
import 'package:infinityvault/core/storage/file_reconciler.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/core/utilities/hash_utils.dart';
import 'package:infinityvault/services/media_service/exif_service.dart';
import 'package:infinityvault/services/media_service/media_service.dart';
import 'package:infinityvault/services/thumbnail_service/thumbnail_service.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempRoot;
  late StoragePaths paths;
  late AppDatabase db;
  late MediaRepository mediaRepo;
  late ExifService exifService;
  late ThumbnailService thumbnailService;
  late MediaService mediaService;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('iv_media_svc_');
    paths = StoragePaths(
      documentsDir: Directory(p.join(tempRoot.path, 'docs')),
      supportDir: Directory(p.join(tempRoot.path, 'support')),
      temporaryDir: Directory(p.join(tempRoot.path, 'temp')),
    );
    await paths.ensureDirectories();
    db = AppDatabase.inMemory();
    mediaRepo = MediaRepository(db);
    exifService = ExifService();
    thumbnailService = ThumbnailService(db, paths, AppLogger());
    mediaService = MediaService(
      mediaRepo,
      paths,
      exifService,
      thumbnailService,
    );
  });

  tearDown(() async {
    await db.close();
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  File createSampleJpg(
    String name, {
    int width = 800,
    int height = 600,
    int seed = 0,
  }) {
    final image = img.Image(width: width, height: height);
    img.fill(image, color: img.ColorRgb8((40 + seed) % 255, 120, 200));
    final file = File(p.join(tempRoot.path, name));
    file.writeAsBytesSync(img.encodeJpg(image, quality: 85));
    return file;
  }

  test(
    'imports photo, detects duplicate, builds thumbnails, and deletes cleanly',
    () async {
      final sample = createSampleJpg('sunset.jpg');
      final expectedHash = await HashUtils.sha256File(sample);

      final first = await mediaService.importFile(
        sample,
        mediaType: 'photo',
        mimeType: 'image/jpeg',
      );
      expect(first.isDuplicate, isFalse);
      expect(first.item.checksum, expectedHash);
      expect(first.item.width, 800);
      expect(first.item.height, 600);
      expect(first.item.localPath, startsWith('uploads${p.separator}'));

      // Wait briefly or run serial worker explicitly to assert outputs.
      await thumbnailService.processPendingJobs();
      final updated = await mediaRepo.getMedia(first.item.id);
      expect(
        paths.thumbnailIndex.lookup(first.item.id)?.path,
        paths.thumbnailFile(first.item.id).path,
      );
      expect(updated!.thumbState, 'ready');
      expect(paths.thumbnailFile(first.item.id).existsSync(), isTrue);
      expect(paths.microThumbnailFile(first.item.id).existsSync(), isTrue);

      // Importing exact same file returns duplicate without creating a second copy.
      final dup = await mediaService.importFile(
        sample,
        mediaType: 'photo',
        mimeType: 'image/jpeg',
      );
      expect(dup.isDuplicate, isTrue);
      expect(dup.item.id, first.item.id);

      // Permanent delete removes DB record, upload, and thumbnails.
      expect(await mediaService.permanentlyDelete(first.item.id), isTrue);
      expect(paths.thumbnailIndex.lookup(first.item.id), isNull);
      expect(await mediaRepo.getMedia(first.item.id), isNull);
      expect(paths.resolveLocal(first.item.localPath).existsSync(), isFalse);
      expect(paths.thumbnailFile(first.item.id).existsSync(), isFalse);
    },
  );

  test('rejects invalid, missing, and empty files on import', () async {
    final missing = File(p.join(tempRoot.path, 'does_not_exist.jpg'));
    await expectLater(
      mediaService.importFile(
        missing,
        mediaType: 'photo',
        mimeType: 'image/jpeg',
      ),
      throwsA(isA<MediaException>()),
    );

    final empty = File(p.join(tempRoot.path, 'empty.jpg'))
      ..writeAsBytesSync([]);
    await expectLater(
      mediaService.importFile(
        empty,
        mediaType: 'photo',
        mimeType: 'image/jpeg',
      ),
      throwsA(isA<MediaException>()),
    );

    final sample = createSampleJpg('ok.jpg');
    await expectLater(
      mediaService.importFile(
        sample,
        mediaType: 'audio',
        mimeType: 'audio/mp3',
      ),
      throwsA(isA<MediaException>()),
    );
  });

  test('startup pages through remote placeholders and repairs a returning original', () async {
    await db.customStatement("""
      WITH RECURSIVE series(i) AS (
        VALUES(1) UNION ALL SELECT i+1 FROM series WHERE i<513
      )
      INSERT INTO media_items (id,original_name,media_type,mime_type,size_bytes,
        capture_time,capture_source,local_path,telegram_message_id,upload_status,
        file_state,created_at,updated_at)
      SELECT 'id'||i, i||'.jpg','photo','image/jpeg',1,
        '2025-01-01','fixture','id'||i||'.jpg',i,'backed_up',
        'remote_only','2025-01-01','2025-01-01'
      FROM series
    """);
    final camera = File(p.join(tempRoot.path, 'returned.jpg'))
      ..writeAsBytesSync([1]);
    await db.customStatement(
      "UPDATE media_items SET id = 'z', local_path = ?, file_state = 'missing' WHERE id = 'id1'",
      [camera.path],
    );
    final cached = paths.telegramCacheFile('id2', '.jpg')
      ..writeAsBytesSync([2]);
    final stats = await FileReconciler(db, paths).reconcile();
    expect(stats.ok, 512);
    expect(stats.restored, 1);
    expect((await mediaRepo.getMedia('z'))!.fileState, 'present');
    expect((await mediaRepo.getMedia('id2'))!.fileState, 'remote_only');
    expect(await cached.exists(), isTrue);
    expect(await camera.exists(), isTrue);
  });

  test('reconciles absolute and missing file paths on boot', () async {
    final file = File(p.join(paths.uploadsDir.path, 'relocated.jpg'))
      ..writeAsBytesSync([1, 2, 3, 4]);
    final absItem = await mediaRepo.createMedia(
      originalName: 'relocated.jpg',
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      sizeBytes: 4,
      captureTime: '2026-01-01T00:00:00Z',
      captureSource: 'File date fallback',
      localPath: file.path,
    );
    final missingItem = await mediaRepo.createMedia(
      originalName: 'gone.jpg',
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      sizeBytes: 4,
      captureTime: '2026-01-01T00:00:00Z',
      captureSource: 'File date fallback',
      localPath: 'uploads/gone.jpg',
    );
    await (db.update(db.mediaItems)..where((t) => t.id.equals(absItem.id)))
        .write(MediaItemsCompanion(localPath: Value(file.path)));

    final stats = await FileReconciler(db, paths).reconcile();
    expect(stats.rebased, 1);
    expect(stats.missing, 1);

    final fixed = await mediaRepo.getMedia(absItem.id);
    final gone = await mediaRepo.getMedia(missingItem.id);
    expect(fixed!.localPath, p.join('uploads', 'relocated.jpg'));
    expect(gone!.fileState, 'missing');
  });
}
