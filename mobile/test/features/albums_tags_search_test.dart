import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:infinityvault/app/app.dart';
import 'package:infinityvault/app/providers/app_providers.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/database/repositories/album_repository.dart';
import 'package:infinityvault/core/database/repositories/media_repository.dart';
import 'package:infinityvault/core/database/repositories/tag_repository.dart';
import 'package:infinityvault/core/logging/app_logger.dart';
import 'package:infinityvault/core/security/secure_vault.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/features/gallery/gallery_controller.dart';
import 'package:infinityvault/services/thumbnail_service/thumbnail_service.dart';
import 'package:infinityvault/shared/widgets/media_tile.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempRoot;
  late StoragePaths storagePaths;
  late AppDatabase db;
  late MediaRepository mediaRepo;
  late AlbumRepository albumRepo;
  late TagRepository tagRepo;
  late ThumbnailService thumbnailService;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('iv_phase5_test_');
    storagePaths = StoragePaths(
      documentsDir: Directory(p.join(tempRoot.path, 'docs')),
      supportDir: Directory(p.join(tempRoot.path, 'support')),
      temporaryDir: Directory(p.join(tempRoot.path, 'temp')),
    );
    await storagePaths.ensureDirectories();
    db = AppDatabase.inMemory();
    await db.setSetting(AppDatabase.onboardingCompletedKey, 'true');
    mediaRepo = MediaRepository(db);
    albumRepo = AlbumRepository(db);
    tagRepo = TagRepository(db);
    thumbnailService = ThumbnailService(db, storagePaths, AppLogger());
  });

  tearDown(() async {
    await db.close();
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Future<MediaItem> seedItem(
    String name, {
    String mediaType = 'photo',
    String description = '',
    double? lat,
    double? lon,
    String? cameraModel,
    bool favorite = false,
  }) async {
    final file = File(p.join(storagePaths.uploadsDir.path, name));
    if (mediaType == 'photo') {
      final image = img.Image(width: 120, height: 90);
      img.fill(image, color: img.ColorRgb8(50, 110, 200));
      file.writeAsBytesSync(img.encodeJpg(image));
    } else {
      file.writeAsBytesSync(List<int>.filled(256, 4));
    }

    final item = await mediaRepo.createMedia(
      originalName: name,
      mediaType: mediaType,
      mimeType: mediaType == 'photo' ? 'image/jpeg' : 'video/mp4',
      sizeBytes: 256,
      captureTime: '2026-08-15T10:00:00Z',
      captureSource: 'Original capture time',
      localPath: storagePaths.toRelative(file.path),
      description: description,
      latitude: lat,
      longitude: lon,
      cameraModel: cameraModel,
    );
    if (favorite) {
      return (await mediaRepo.updateMedia(item.id, isFavorite: true))!;
    }
    return item;
  }

  Widget buildApp() {
    return ProviderScope(
      overrides: [
        storagePathsProvider.overrideWith((ref) async => storagePaths),
        appDatabaseProvider.overrideWith((ref) async => db),
        secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
        thumbnailServiceProvider.overrideWith((ref) async => thumbnailService),
      ],
      child: const InfinityVaultApp(),
    );
  }

  testWidgets('Photos and Collections retain independent scroll positions', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 700);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.runAsync(() async {
      for (var i = 0; i < 24; i++) {
        await seedItem('photo$i.jpg');
        if (i < 10) await albumRepo.createAlbum('Album $i');
      }
    });
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    Future<void> select(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    double offset() => tester
        .state<ScrollableState>(
          find
              .descendant(
                of: find.byType(CustomScrollView),
                matching: find.byType(Scrollable),
              )
              .first,
        )
        .position
        .pixels;

    await tester.drag(find.byType(CustomScrollView), const Offset(0, -220));
    await tester.pumpAndSettle();
    final photos = offset();
    expect(photos, greaterThan(0));
    await select('Collections');
    await tester.drag(find.byType(CustomScrollView), const Offset(0, -310));
    await tester.pumpAndSettle();
    final albums = offset();
    expect(albums, greaterThan(0));
    await select('Photos');
    expect(offset(), photos);
    await select('Collections');
    expect(offset(), albums);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('retained tabs hide a newly locked photo and keep the query', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final photo = (await tester.runAsync(
      () => seedItem('private.jpg', favorite: true),
    ))!;
    final album = await albumRepo.createAlbum('Trip');
    await albumRepo.addMedia(album.id, [photo.id]);
    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    Future<void> tap(String label) async {
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    await tap('Search');
    await tester.enterText(find.byType(TextField), 'private');
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.byType(MediaTile), findsOneWidget);
    await tap('Photos');
    await tester.longPress(find.byType(MediaTile));
    await tester.pumpAndSettle();
    await tap('Lock');
    expect(find.byType(MediaTile), findsNothing);
    await tap('Search');
    expect(find.text('private'), findsOneWidget);
    expect(find.text('No matching media'), findsOneWidget);
    await tap('Collections');
    await tap('Favorites');
    expect(find.text('No Favorites'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    // Let the confirmation snackbar leave before tapping the bottom row.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.text('Trip'));
    await tester.pumpAndSettle();
    await tap('Trip');
    expect(find.text('Album is empty'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  test('pagination skips a locked photo in the next gallery page', () async {
    final oldSize = GalleryController.pageSize;
    GalleryController.pageSize = 2;
    addTearDown(() => GalleryController.pageSize = oldSize);
    for (var i = 0; i < 4; i++) {
      await seedItem('page$i.jpg');
    }
    final container = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWith((ref) async => db),
        secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
      ],
    );
    addTearDown(container.dispose);
    final first = await container.read(galleryControllerProvider.future);
    final ids = first.items.map((item) => item.id).toSet();
    final other = (await (db.select(
      db.mediaItems,
    )).get()).firstWhere((item) => !ids.contains(item.id));
    final service = await container.read(lockedFolderServiceProvider.future);
    await service.lockItems([other.id]);
    final controller = container.read(galleryControllerProvider.notifier);
    await controller.refresh();
    await controller.loadMore();
    final items = container.read(galleryControllerProvider).requireValue.items;
    expect(items, hasLength(3));
    expect(items.map((item) => item.id), isNot(contains(other.id)));
  });

  testWidgets(
    'creates, renames, populates, removes from, and deletes albums + batch tags',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final m1 = (await tester.runAsync(() => seedItem('alps_1.jpg')))!;
      await tester.runAsync(() => seedItem('alps_2.jpg'));

      await tester.pumpWidget(buildApp());
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 50)),
      );
      await tester.pumpAndSettle();

      // Multi-select both items -> Add to Album ("Summer Trip").
      await tester.longPress(find.byType(MediaTile).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Select all'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Album'));
      await tester.pumpAndSettle();

      await tester.enterText(
        find.widgetWithText(TextField, 'New album name'),
        'Summer Trip',
      );
      await tester.tap(find.text('Create'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Added 2 to "Summer Trip"'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // Multi-select first item -> Tag ("mountain").
      await tester.longPress(find.byType(MediaTile).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Tag'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Tag name'),
        'mountain',
      );
      await tester.tap(find.text('Apply'));
      await tester.pumpAndSettle();
      expect(find.textContaining('#mountain'), findsOneWidget);

      // Open Collections -> verify card -> open AlbumDetail -> remove 1 item -> back -> rename -> delete.
      await tester.tap(find.text('Collections'));
      await tester.pumpAndSettle();
      expect(find.text('Summer Trip'), findsOneWidget);
      expect(find.text('2 items'), findsOneWidget);

      // Let the confirmation snackbar leave before tapping the bottom row.
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('Summer Trip'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Summer Trip'));
      await tester.pumpAndSettle();
      expect(find.byType(MediaTile), findsNWidgets(2));

      await tester.longPress(find.byType(MediaTile).first);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Remove from album'));
      await tester.pumpAndSettle();
      expect(find.byType(MediaTile), findsOneWidget);

      // Go back to Albums list, rename, then delete album (media remains in DB).
      await tester.tap(find.byIcon(Icons.arrow_back));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.more_vert).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Rename'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Album name'),
        'Alpine',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();
      expect(find.text('Alpine'), findsOneWidget);

      await tester.tap(find.byIcon(Icons.more_vert).last);
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
      await tester.pumpAndSettle();
      expect(find.text('No albums yet'), findsOneWidget);
      expect(await mediaRepo.getMedia(m1.id), isNotNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('searches and applies combined filters across large dataset', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.runAsync(() async {
      final target = await seedItem(
        'sunrise_kyoto.jpg',
        description: 'Golden pavilion sunrise',
        lat: 35.0394,
        lon: 135.7292,
        cameraModel: 'Pixel 9',
        favorite: true,
      );
      final tag = await tagRepo.createOrGetTag('travel');
      await tagRepo.addTagToMedia(tag.id, [target.id]);

      await seedItem('clip_demo.mp4', mediaType: 'video');
      for (var i = 0; i < 30; i++) {
        await seedItem('bulk_$i.jpg', cameraModel: 'OldCam');
      }
      await albumRepo.createAlbum('Misc');
    });

    await tester.pumpWidget(buildApp());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Show filters'));
    await tester.pumpAndSettle();

    // Filter by query + Favorites + Has GPS + Camera.
    await tester.enterText(
      find.widgetWithText(TextField, 'Search your library'),
      'pavilion',
    );
    await tester.ensureVisible(find.text('Favorites'));
    await tester.tap(find.text('Favorites'));
    await tester.pump();
    await tester.ensureVisible(find.text('Has GPS'));
    await tester.tap(find.text('Has GPS'));
    await tester.pump();
    await tester.tap(find.byTooltip('Run search'));
    await tester.pumpAndSettle();

    expect(find.byType(MediaTile), findsOneWidget);

    // Clear filters -> switches back to all items.
    await tester.ensureVisible(find.text('Clear'));
    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.byType(MediaTile), findsWidgets);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
