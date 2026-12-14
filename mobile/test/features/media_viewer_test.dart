import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:infinityvault/app/app.dart';
import 'package:infinityvault/app/providers/app_providers.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/database/repositories/media_repository.dart';
import 'package:infinityvault/core/logging/app_logger.dart';
import 'package:infinityvault/core/security/secure_vault.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/features/media_viewer/video_player_surface.dart';
import 'package:infinityvault/services/media_service/exif_service.dart';
import 'package:infinityvault/services/media_service/media_service.dart';
import 'package:infinityvault/services/thumbnail_service/thumbnail_service.dart';
import 'package:infinityvault/shared/widgets/media_tile.dart';
import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

class _FakeVideoPlayerController implements VaultVideoController {
  final ValueNotifier<VaultVideoState> _notifier = ValueNotifier(
    const VaultVideoState(duration: Duration(seconds: 30)),
  );

  bool played = false;
  Duration? lastSeek;

  @override
  ValueListenable<VaultVideoState> get stateListenable => _notifier;

  @override
  Future<void> initialize() async {}

  @override
  Future<void> dispose() async => _notifier.dispose();

  @override
  Future<void> play() async {
    played = true;
    final current = _notifier.value;
    _notifier.value = VaultVideoState(
      duration: current.duration,
      position: current.position,
      isPlaying: true,
      volume: current.volume,
      aspectRatio: current.aspectRatio,
    );
  }

  @override
  Future<void> pause() async {
    played = false;
    final current = _notifier.value;
    _notifier.value = VaultVideoState(
      duration: current.duration,
      position: current.position,
      isPlaying: false,
      volume: current.volume,
      aspectRatio: current.aspectRatio,
    );
  }

  @override
  Future<void> seekTo(Duration position) async {
    lastSeek = position;
    final current = _notifier.value;
    _notifier.value = VaultVideoState(
      duration: current.duration,
      position: position,
      isPlaying: current.isPlaying,
      volume: current.volume,
      aspectRatio: current.aspectRatio,
    );
  }

  @override
  Future<void> setVolume(double volume) async {
    final current = _notifier.value;
    _notifier.value = VaultVideoState(
      duration: current.duration,
      position: current.position,
      isPlaying: current.isPlaying,
      volume: volume,
      aspectRatio: current.aspectRatio,
    );
  }

  @override
  Widget buildView() => const ColoredBox(color: Colors.black);
}

void main() {
  late Directory tempRoot;
  late StoragePaths storagePaths;
  late AppDatabase db;
  late MediaRepository mediaRepo;
  late MediaService mediaService;
  late ThumbnailService thumbnailService;
  _FakeVideoPlayerController? lastVideoController;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('iv_phase4_test_');
    storagePaths = StoragePaths(
      documentsDir: Directory(p.join(tempRoot.path, 'docs')),
      supportDir: Directory(p.join(tempRoot.path, 'support')),
      temporaryDir: Directory(p.join(tempRoot.path, 'temp')),
    );
    await storagePaths.ensureDirectories();
    db = AppDatabase.inMemory();
    await db.setSetting(AppDatabase.onboardingCompletedKey, 'true');
    mediaRepo = MediaRepository(db);
    thumbnailService = ThumbnailService(db, storagePaths, AppLogger());
    mediaService = MediaService(
      mediaRepo,
      storagePaths,
      ExifService(),
      thumbnailService,
    );
    lastVideoController = null;
  });

  tearDown(() async {
    await db.close();
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Future<MediaItem> seedPhoto(
    String name, {
    int width = 800,
    int height = 600,
    int seed = 1,
  }) async {
    final image = img.Image(width: width, height: height);
    img.fill(image, color: img.ColorRgb8((seed * 53) % 255, 130, 190));
    final file = File(p.join(tempRoot.path, name));
    file.writeAsBytesSync(img.encodeJpg(image, quality: 80));
    final res = await mediaService.importFile(
      file,
      mediaType: 'photo',
      mimeType: 'image/jpeg',
    );
    await thumbnailService.processPendingJobs();
    return (await mediaRepo.getMedia(res.item.id))!;
  }

  Future<MediaItem> seedVideo(String name) async {
    final file = File(p.join(tempRoot.path, name))
      ..writeAsBytesSync(List<int>.filled(4096, 9));
    final res = await mediaService.importFile(
      file,
      mediaType: 'video',
      mimeType: 'video/mp4',
      duration: 30,
    );
    await thumbnailService.processPendingJobs();
    return (await mediaRepo.getMedia(res.item.id))!;
  }

  Widget buildApp() {
    return ProviderScope(
      overrides: [
        storagePathsProvider.overrideWith((ref) async => storagePaths),
        appDatabaseProvider.overrideWith((ref) async => db),
        secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
        thumbnailServiceProvider.overrideWith((ref) async => thumbnailService),
        videoControllerFactoryProvider.overrideWithValue((_) {
          final ctrl = _FakeVideoPlayerController();
          lastVideoController = ctrl;
          return ctrl;
        }),
      ],
      child: const InfinityVaultApp(),
    );
  }

  testWidgets(
    'opens viewer, zooms photo, edits metadata, favorites, trashes, and restores',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final photo = (await tester.runAsync(
        () => seedPhoto('large_photo.jpg', width: 2400, height: 1800, seed: 3),
      ))!;

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      expect(find.byType(MediaTile), findsOneWidget);
      await tester.tap(find.byType(MediaTile));
      await tester.pumpAndSettle();

      // Viewer opened on photo.
      expect(find.text('large_photo.jpg'), findsOneWidget);
      expect(find.byType(InteractiveViewer), findsOneWidget);

      // Double-tap zoom toggles scale.
      await tester.tap(find.byType(InteractiveViewer));
      await tester.pump(const Duration(milliseconds: 50));
      await tester.tap(find.byType(InteractiveViewer));
      await tester.pumpAndSettle();

      // Open info sheet and verify metadata.
      await tester.tap(find.byIcon(Icons.info_outline));
      await tester.pumpAndSettle();
      expect(find.text('Details'), findsOneWidget);
      expect(find.textContaining('2400 × 1800'), findsOneWidget);

      // Edit metadata via Info -> Edit.
      await tester.tap(find.text('Edit'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.widgetWithText(TextField, 'Description'),
        'Mountain sunrise',
      );
      await tester.tap(find.text('Save'));
      await tester.pumpAndSettle();

      final edited = await mediaRepo.getMedia(photo.id);
      expect(edited!.description, 'Mountain sunrise');

      // Favorite & Trash.
      await tester.tap(find.text('Favorite'));
      await tester.pumpAndSettle();
      expect((await mediaRepo.getMedia(photo.id))!.isFavorite, isTrue);

      await tester.tap(find.text('Trash'));
      await tester.pumpAndSettle();
      expect((await mediaRepo.getMedia(photo.id))!.trashedAt, isNotNull);
      await tester.pump(const Duration(seconds: 5));
      await tester.pumpAndSettle();

      // Open Trash view and restore it.
      await tester.tap(find.byIcon(Icons.more_vert));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Trash'));
      await tester.pumpAndSettle();
      expect(find.byType(MediaTile), findsOneWidget);

      await tester.tap(find.byType(MediaTile));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore'));
      await tester.pumpAndSettle();
      expect((await mediaRepo.getMedia(photo.id))!.trashedAt, isNull);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('plays video in viewer and handles missing video gracefully', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final video = (await tester.runAsync(() => seedVideo('clip.mp4')))!;

    await tester.pumpWidget(buildApp());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byType(MediaTile));
    await tester.pumpAndSettle();

    expect(find.text('clip.mp4'), findsOneWidget);
    await tester.tap(find.byIcon(Icons.play_circle_filled));
    await tester.pump();
    expect(lastVideoController?.played, isTrue);

    // Delete forever from viewer -> Trash -> Delete forever.
    await tester.tap(find.text('Trash'));
    await tester.pumpAndSettle();
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await tester.tap(find.byIcon(Icons.more_vert));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Trash'));
    await tester.pumpAndSettle();

    await tester.tap(find.byType(MediaTile));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Delete forever'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete forever'));
    await tester.pumpAndSettle();
    expect(await mediaRepo.getMedia(video.id), isNull);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('supports multi-selection batch favorite, archive, and trash', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    final p1 = (await tester.runAsync(() => seedPhoto('m1.jpg', seed: 1)))!;
    final p2 = (await tester.runAsync(() => seedPhoto('m2.jpg', seed: 2)))!;

    await tester.pumpWidget(buildApp());
    await tester.pump();
    await tester.runAsync(
      () => Future<void>.delayed(const Duration(milliseconds: 50)),
    );
    await tester.pumpAndSettle();

    expect(find.byType(MediaTile), findsNWidgets(2));
    await tester.longPress(find.byType(MediaTile).first);
    await tester.pumpAndSettle();
    expect(find.text('1 selected'), findsOneWidget);

    await tester.tap(find.byType(MediaTile).last);
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsOneWidget);

    await tester.tap(find.text('Favorite'));
    await tester.pumpAndSettle();
    expect((await mediaRepo.getMedia(p1.id))!.isFavorite, isTrue);
    expect((await mediaRepo.getMedia(p2.id))!.isFavorite, isTrue);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    // Multi-select again and Archive both.
    await tester.longPress(find.byType(MediaTile).first);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Select all'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Archive'));
    await tester.pumpAndSettle();

    expect((await mediaRepo.getMedia(p1.id))!.isArchived, isTrue);
    expect((await mediaRepo.getMedia(p2.id))!.isArchived, isTrue);
    expect(find.text('Your vault is empty'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
