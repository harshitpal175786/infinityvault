import 'dart:io';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:infinityvault/app/providers/app_providers.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/database/repositories/media_repository.dart';
import 'package:infinityvault/core/logging/app_logger.dart';
import 'package:infinityvault/core/security/secure_vault.dart';
import 'package:infinityvault/core/storage/cache_manager.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/features/organization/places_screen.dart';
import 'package:infinityvault/core/utilities/hash_utils.dart';
import 'package:infinityvault/features/locked/locked_folder_screen.dart';
import 'package:infinityvault/features/media_viewer/photo_editor_screen.dart';
import 'package:infinityvault/services/media_service/exif_service.dart';
import 'package:infinityvault/services/media_service/media_service.dart';
import 'package:infinityvault/services/media_service/ocr_service.dart';
import 'package:infinityvault/services/security/locked_folder_service.dart';
import 'package:infinityvault/services/telegram_service/telegram_gateway.dart';
import 'package:infinityvault/services/telegram_service/telegram_media_cache.dart';
import 'package:infinityvault/services/telegram_service/telegram_models.dart';
import 'package:infinityvault/services/thumbnail_service/thumbnail_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

class _NoopTelegramGateway implements TelegramGateway {
  @override
  Future<TelegramAuthStage> getCurrentStage() async =>
      TelegramAuthStage.unconfigured;

  @override
  Future<TelegramUserProfile?> getConnectedUser() async => null;

  @override
  Future<void> configureAndInitialize({
    required int apiId,
    required String apiHash,
    required String tdlibDirectory,
    required String databaseEncryptionKey,
  }) async {}

  @override
  Future<TelegramAuthResult> requestCode(String phoneNumber) async =>
      throw UnimplementedError();

  @override
  Future<TelegramAuthResult> verifyCode(String code) async =>
      throw UnimplementedError();

  @override
  Future<TelegramAuthResult> verifyPassword(String password) async =>
      throw UnimplementedError();

  @override
  Future<void> disconnect() async {}

  @override
  Future<TelegramUploadResult> uploadToSavedMessages({
    required File file,
    required String fileName,
    required String caption,
    TelegramProgressCallback? onProgress,
  }) async => throw UnimplementedError();

  @override
  Future<File> downloadMediaFromSavedMessages({
    required int messageId,
    required File destinationFile,
    TelegramDownloadPriority? priority,
    TelegramProgressCallback? onProgress,
  }) async => destinationFile;

  @override
  Future<TelegramThumbnailFetchResult> downloadThumbnailFromSavedMessages({
    required int messageId,
    required File destinationThumbFile,
    File? destinationMicroFile,
    File? fallbackOriginalFile,
    int maxFallbackDownloadBytes = 20 * 1024 * 1024,
  }) async => const TelegramThumbnailFetchResult();

  @override
  Future<Map<int, bool>> checkMessagesExist(List<int> messageIds) async => {};

  @override
  Future<void> deleteSavedMessages(List<int> messageIds) async {}

  @override
  Future<List<TelegramSavedMessage>> iterSavedMessages({
    int limit = 200,
  }) async => const [];
}

File _writeJpg(
  Directory dir,
  String name, {
  int r = 100,
  int w = 160,
  int h = 120,
}) {
  final image = img.Image(width: w, height: h);
  img.fill(image, color: img.ColorRgb8(r, 140, 200));
  final file = File(p.join(dir.path, name));
  file.writeAsBytesSync(img.encodeJpg(image, quality: 85));
  return file;
}

void main() {
  late Directory tempRoot;
  late Directory externalDir;
  late StoragePaths storagePaths;
  late AppDatabase db;
  late MediaRepository mediaRepo;
  late ThumbnailService thumbnailService;
  late MediaService mediaService;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('iv_upgrades_test_');
    externalDir = await Directory(p.join(tempRoot.path, 'DCIM')).create();
    storagePaths = StoragePaths(
      documentsDir: Directory(p.join(tempRoot.path, 'docs')),
      supportDir: Directory(p.join(tempRoot.path, 'support')),
      temporaryDir: Directory(p.join(tempRoot.path, 'temp')),
    );
    await storagePaths.ensureDirectories();
    db = AppDatabase.inMemory();
    mediaRepo = MediaRepository(db);
    thumbnailService = ThumbnailService(db, storagePaths, AppLogger());
    mediaService = MediaService(
      mediaRepo,
      storagePaths,
      ExifService(),
      thumbnailService,
    );
  });

  tearDown(() async {
    await db.close();
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test('timelineDateBuckets and onThisDayMemories query accurately', () async {
    final now = DateTime.utc(2026, 12, 12);
    final f1 = _writeJpg(externalDir, 'm1.jpg', r: 10);
    final f2 = _writeJpg(externalDir, 'm2.jpg', r: 30);
    final f3 = _writeJpg(externalDir, 'm3.jpg', r: 50);

    await mediaService.registerDeviceFile(
      f1,
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      fallbackTimestamp: DateTime.utc(2025, 12, 12, 10),
      triggerBackgroundWorkers: false,
    );
    await mediaService.registerDeviceFile(
      f2,
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      fallbackTimestamp: DateTime.utc(2025, 12, 12, 15),
      triggerBackgroundWorkers: false,
    );
    await mediaService.registerDeviceFile(
      f3,
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      fallbackTimestamp: DateTime.utc(2026, 12, 12, 9),
      triggerBackgroundWorkers: false,
    );

    final buckets = await mediaRepo.timelineDateBuckets();
    expect(buckets, hasLength(2));
    expect(buckets.first.yearMonth, '2026-12');
    expect(buckets.first.count, 1);
    expect(buckets.last.yearMonth, '2025-12');
    expect(buckets.last.count, 2);

    final memories = await mediaRepo.onThisDayMemories(referenceDate: now);
    expect(memories, hasLength(2));
    expect(
      memories.every((m) => m.captureTime.startsWith('2025-12-12')),
      isTrue,
    );
  });

  test('freeUpDeviceSpace removes backed-up vault copies and protects external files', () async {
    final vaultSrc = _writeJpg(tempRoot, 'vault_copy.jpg', r: 70);
    final extSrc = _writeJpg(externalDir, 'ext_cam.jpg', r: 90);
    final localOnlySrc = _writeJpg(tempRoot, 'local_only.jpg', r: 110);

    final vaultRes = await mediaService.importFile(
      vaultSrc,
      mediaType: 'photo',
      mimeType: 'image/jpeg',
    );
    await thumbnailService.processPendingJobs();
    final extRes = await mediaService.registerDeviceFile(
      extSrc,
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      triggerBackgroundWorkers: false,
    );
    final localOnlyRes = await mediaService.importFile(
      localOnlySrc,
      mediaType: 'photo',
      mimeType: 'image/jpeg',
    );
    await thumbnailService.processPendingJobs();

    await (db.update(
      db.mediaItems,
    )..where((t) => t.id.equals(vaultRes.item.id))).write(
      const MediaItemsCompanion(
        telegramMessageId: Value(101),
        uploadStatus: Value('backed_up'),
      ),
    );
    await (db.update(
      db.mediaItems,
    )..where((t) => t.id.equals(extRes.item.id))).write(
      const MediaItemsCompanion(
        telegramMessageId: Value(102),
        uploadStatus: Value('backed_up'),
      ),
    );

    final preview = await mediaService.previewFreeUpSpace();
    expect(preview.freedCount, 1);
    expect(preview.externalSkippedCount, 1);

    // A stored message ID alone must never authorize cleanup.
    final refused = await mediaService.freeUpDeviceSpace(preview: preview);
    expect(refused.freedCount, 0);
    expect(
      storagePaths.resolveLocal(vaultRes.item.localPath).existsSync(),
      isTrue,
    );
    final verifiedService = MediaService(
      mediaRepo,
      storagePaths,
      ExifService(),
      thumbnailService,
      verifyOriginal: (item) async => item.id == vaultRes.item.id,
    );
    final freed = await verifiedService.freeUpDeviceSpace(preview: preview);
    expect(freed.freedCount, 1);
    expect(freed.freedBytes, greaterThan(0));
    expect(
      storagePaths.resolveLocal(vaultRes.item.localPath).existsSync(),
      isFalse,
    );
    expect(extSrc.existsSync(), isTrue);
    expect(
      storagePaths.resolveLocal(localOnlyRes.item.localPath).existsSync(),
      isTrue,
    );
    expect(
      (await mediaRepo.getMedia(vaultRes.item.id))!.fileState,
      'remote_only',
    );
  });

  test(
    'TelegramMediaCache evicts least recently used files over cap',
    () async {
      final cache = TelegramMediaCache(
        storagePaths,
        _NoopTelegramGateway(),
        maxCacheBytes: 1000,
      );
      addTearDown(cache.dispose);

      final oldFile =
          File(p.join(storagePaths.telegramCacheDir.path, 'old.bin'))
            ..writeAsBytesSync(List<int>.filled(600, 1))
            ..setLastModifiedSync(DateTime(2024, 1, 1));
      final newFile =
          File(p.join(storagePaths.telegramCacheDir.path, 'new.bin'))
            ..writeAsBytesSync(List<int>.filled(600, 2))
            ..setLastModifiedSync(DateTime(2026, 1, 1));

      final freed = await cache.evictLeastRecentlyUsed(
        protectPath: newFile.path,
      );
      expect(freed, 600);
      expect(oldFile.existsSync(), isFalse);
      expect(newFile.existsSync(), isTrue);
    },
  );

  test('cache cleanup skips active files, changed files, links and partial downloads', () async {
    final cache = TelegramMediaCache(storagePaths, _NoopTelegramGateway());
    addTearDown(cache.dispose);
    final manager = VaultCacheManager(storagePaths, db, cache);
    final original = _writeJpg(externalDir, 'camera.jpg', r: 123);
    final media = (await mediaService.registerDeviceFile(
      original,
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      triggerBackgroundWorkers: false,
    )).item;
    File file(String id) =>
        storagePaths.telegramCacheFile(id, '.jpg')..writeAsBytesSync([1, 2, 3]);
    final active = file(media.id);
    final stale = file('changed');
    final disposable = file('unused');
    final partial = storagePaths.telegramCacheFile('loading', '.part')
      ..writeAsBytesSync([1]);
    final link = Link(storagePaths.telegramCacheFile('alias', '.jpg').path)
      ..createSync(original.path);
    final reviewed = (await manager.scan()).firstWhere(
      (s) => s.kind == CacheKind.originals,
    );
    expect(reviewed.reclaimable, 9);
    final release = cache.protectOriginal(media);
    addTearDown(release);
    await stale.writeAsBytes([4, 5, 6, 7]);
    expect(await manager.clear(reviewed), 3);
    expect(await disposable.exists(), isFalse);
    for (final keep in [active, stale, partial, original, link]) {
      expect(await keep.exists(), isTrue);
    }
    expect(await manager.clear(reviewed), 0);
  });

  testWidgets(
    'Places loads offline map data and zooms around a visible group',
    (tester) async {
      await mediaRepo.createMedia(
        originalName: 'map.jpg',
        mediaType: 'photo',
        mimeType: 'image/jpeg',
        sizeBytes: 12,
        captureTime: '2025-12-01T12:00:00Z',
        captureSource: 'test',
        localPath: 'uploads/map.jpg',
        latitude: 28.6139,
        longitude: 77.209,
      );
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            appDatabaseProvider.overrideWith((_) async => db),
            secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
          ],
          child: const MaterialApp(home: PlacesScreen()),
        ),
      );
      for (
        var i = 0;
        i < 50 && find.byTooltip('Center and zoom').evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 50));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(find.byTooltip('Center and zoom'), findsOneWidget);
      await tester.pumpAndSettle();
      double scale() => tester
          .widget<InteractiveViewer>(find.byType(InteractiveViewer))
          .transformationController!
          .value
          .getMaxScaleOnAxis();
      expect(scale(), 1);
      await tester.tap(find.byTooltip('Center and zoom'));
      await tester.pumpAndSettle();
      expect(scale(), 4);
      await tester.tap(find.byTooltip('Reset map'));
      await tester.pumpAndSettle();
      expect(scale(), 1);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('OcrService saves, retrieves, and searches indexed text', () async {
    final ocr = OcrService(db);
    await ocr.saveText('item-1', 'Receipt Total INR 1,450 at Cafe Coffee Day');
    await ocr.saveText('item-2', 'Flight Boarding Pass DEL to BLR');

    expect(await ocr.getText('item-1'), contains('INR 1,450'));
    final matches = await ocr.searchMediaIds('boarding pass');
    expect(matches, equals({'item-2'}));
    expect(await ocr.searchMediaIds('receipt'), equals({'item-1'}));
  });

  testWidgets(
    'LockedFolderScreen creates PIN, unlocks, and displays locked item',
    (tester) async {
      final file = _writeJpg(externalDir, 'secret.jpg', r: 150);
      final res = await tester.runAsync(() async {
        final imported = await mediaService.registerDeviceFile(
          file,
          mediaType: 'photo',
          mimeType: 'image/jpeg',
        );
        await thumbnailService.processPendingJobs();
        return imported;
      });
      final keyStore = InMemorySecureKeyStore();
      final lockService = LockedFolderService(db, keyStore);
      addTearDown(lockService.dispose);
      await lockService.lockItems([res!.item.id]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storagePathsProvider.overrideWith((ref) async => storagePaths),
            appDatabaseProvider.overrideWith((ref) async => db),
            secureKeyStoreProvider.overrideWithValue(keyStore),
            thumbnailServiceProvider.overrideWith(
              (ref) async => thumbnailService,
            ),
            lockedFolderServiceProvider.overrideWith(
              (ref) async => lockService,
            ),
          ],
          child: const MaterialApp(home: LockedFolderScreen()),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.text('Create a Locked Folder PIN'), findsOneWidget);
      await tester.enterText(
        find.byKey(const Key('locked_folder_pin_field')),
        '2580',
      );
      await tester.tap(find.byKey(const Key('locked_folder_unlock_button')));
      await tester.pumpAndSettle();

      expect(await lockService.verifyPin('2580'), isTrue);
      expect(await lockService.verifyPin('0000'), isFalse);
      expect(find.byTooltip('Lock now'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'PhotoEditorScreen rotates, crops, and saves copy non-destructively',
    (tester) async {
      final file = _writeJpg(
        externalDir,
        'edit_me.jpg',
        r: 200,
        w: 200,
        h: 100,
      );
      final imported = (await tester.runAsync(() async {
        final res = await mediaService.registerDeviceFile(
          file,
          mediaType: 'photo',
          mimeType: 'image/jpeg',
        );
        await thumbnailService.processPendingJobs();
        return res.item;
      }))!;

      final originalHash = HashUtils.sha256Bytes(file.readAsBytesSync());
      MediaItem? savedCopy;
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storagePathsProvider.overrideWith((ref) async => storagePaths),
            appDatabaseProvider.overrideWith((ref) async => db),
            secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
            thumbnailServiceProvider.overrideWith(
              (ref) async => thumbnailService,
            ),
          ],
          child: MaterialApp(
            home: Builder(
              builder: (context) => Scaffold(
                body: ElevatedButton(
                  onPressed: () async {
                    savedCopy = await Navigator.of(context).push<MediaItem>(
                      MaterialPageRoute<MediaItem>(
                        builder: (_) =>
                            PhotoEditorScreen(item: imported, sourceFile: file),
                      ),
                    );
                  },
                  child: const Text('Open Editor'),
                ),
              ),
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.text('Open Editor'));
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Rotate left'));
      await tester.pump();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(savedCopy, isNull);
      expect(HashUtils.sha256Bytes(file.readAsBytesSync()), originalHash);
      await tester.tap(find.text('Open Editor'));
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('Rotate right'));
      await tester.tap(find.byTooltip('Flip horizontal'));
      tester.widget<Slider>(find.byType(Slider).first).onChanged!(.1);
      tester.widget<Slider>(find.byType(Slider).last).onChanged!(1.2);
      await tester.pump();
      await tester.tap(find.text('1:1'));
      await tester.pump();

      await tester.runAsync(() async {
        await tester.tap(find.text('Save copy'));
        for (var i = 0; i < 60; i++) {
          if (savedCopy != null) break;
          await Future<void>.delayed(const Duration(milliseconds: 50));
          await tester.pump(const Duration(milliseconds: 50));
        }
        await thumbnailService.processPendingJobs();
      });
      await tester.pump(const Duration(milliseconds: 300));

      if (savedCopy == null) {
        final texts = tester
            .widgetList<Text>(find.byType(Text))
            .map((t) => t.data)
            .whereType<String>()
            .toList();
        fail('Expected savedCopy != null. Visible texts: $texts');
      }
      expect(savedCopy!.originalName, 'edit_me_edited.jpg');
      expect(savedCopy!.id, isNot(imported.id));
      final result = img.decodeJpg(
        storagePaths.resolveLocal(savedCopy!.localPath).readAsBytesSync(),
      )!;
      expect((result.width, result.height), (100, 100));
      expect(result.getPixel(50, 50).r, closeTo(240, 5));
      expect(HashUtils.sha256Bytes(file.readAsBytesSync()), originalHash);
      expect(file.existsSync(), isTrue);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
