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
import 'package:infinityvault/features/gallery/gallery_controller.dart';
import 'package:infinityvault/features/gallery/timeline_grouping.dart';
import 'package:infinityvault/services/media_service/exif_service.dart';
import 'package:infinityvault/services/media_service/media_import_coordinator.dart';
import 'package:infinityvault/services/media_service/media_picker_service.dart';
import 'package:infinityvault/services/media_service/media_service.dart';
import 'package:infinityvault/services/thumbnail_service/thumbnail_service.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

class _FakeMediaPickerGateway implements MediaPickerGateway {
  MediaPermissionStatus permissionStatus = MediaPermissionStatus.granted;
  List<PickedMediaCandidate> photoPickerResults = const [];
  List<PickedMediaCandidate> safResults = const [];

  @override
  Future<MediaPermissionStatus> requestMediaPermission() async =>
      permissionStatus;

  @override
  Future<List<PickedMediaCandidate>> pickFromPhotoPicker() async =>
      photoPickerResults;

  @override
  Future<List<PickedMediaCandidate>> pickFromFilesSaf() async => safResults;
}

void main() {
  late Directory tempRoot;
  late StoragePaths storagePaths;
  late AppDatabase db;
  late _FakeMediaPickerGateway fakePicker;
  late ThumbnailService thumbnailService;

  setUp(() async {
    GalleryController.pageSize = 90;
    tempRoot = await Directory.systemTemp.createTemp('iv_phase3_test_');
    storagePaths = StoragePaths(
      documentsDir: Directory(p.join(tempRoot.path, 'docs')),
      supportDir: Directory(p.join(tempRoot.path, 'support')),
      temporaryDir: Directory(p.join(tempRoot.path, 'temp')),
    );
    await storagePaths.ensureDirectories();
    db = AppDatabase.inMemory();
    await db.setSetting(AppDatabase.onboardingCompletedKey, 'true');
    fakePicker = _FakeMediaPickerGateway();
    thumbnailService = ThumbnailService(db, storagePaths, AppLogger());
  });

  tearDown(() async {
    GalleryController.pageSize = 90;
    await db.close();
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  File createJpg(String name, {int seed = 1, DateTime? modified}) {
    final image = img.Image(width: 320, height: 240);
    img.fill(image, color: img.ColorRgb8((seed * 47) % 255, 110, 190));
    final file = File(p.join(tempRoot.path, name));
    file.writeAsBytesSync(img.encodeJpg(image));
    if (modified != null) {
      file.setLastModifiedSync(modified);
    }
    return file;
  }

  File createFakeVideo(
    String name, {
    int sizeBytes = 4096,
    DateTime? modified,
  }) {
    final file = File(p.join(tempRoot.path, name));
    file.writeAsBytesSync(List<int>.filled(sizeBytes, 7));
    if (modified != null) {
      file.setLastModifiedSync(modified);
    }
    return file;
  }

  Widget buildApp() {
    return ProviderScope(
      overrides: [
        storagePathsProvider.overrideWith((ref) async => storagePaths),
        appDatabaseProvider.overrideWith((ref) async => db),
        secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
        mediaPickerGatewayProvider.overrideWithValue(fakePicker),
        thumbnailServiceProvider.overrideWith((ref) async => thumbnailService),
      ],
      child: const InfinityVaultApp(),
    );
  }

  test(
    'groups media items by capture date into readable timeline sections',
    () {
      final now = DateTime(2026, 12, 6, 15, 0);
      MediaItem mk(String id, String iso) => MediaItem(
        id: id,
        clientId: 'owner',
        originalName: '$id.jpg',
        mediaType: 'photo',
        mimeType: 'image/jpeg',
        sizeBytes: 100,
        captureTime: iso,
        captureSource: 'Original capture time',
        localPath: 'uploads/$id.jpg',
        uploadStatus: 'queued',
        uploadAttempts: 0,
        isFavorite: false,
        isArchived: false,
        description: '',
        fileState: 'present',
        thumbState: 'ready',
        proxyState: 'ready',
        createdAt: iso,
        updatedAt: iso,
      );

      final sections = TimelineGrouping.groupByCaptureDate([
        mk('1', DateTime(2026, 12, 6, 12).toUtc().toIso8601String()),
        mk('2', DateTime(2026, 12, 5, 12).toUtc().toIso8601String()),
        mk('3', DateTime(2025, 8, 14, 12).toUtc().toIso8601String()),
      ], now: now);

      expect(sections.map((s) => s.label), [
        'Today',
        'Yesterday',
        'Aug 14, 2025',
      ]);
    },
  );

  test('batch coordinator handles single, multi, video, large, duplicate, and invalid files', () async {
    final repo = MediaRepository(db);
    final mediaSvc = MediaService(
      repo,
      storagePaths,
      ExifService(),
      thumbnailService,
    );
    final coord = MediaImportCoordinator(mediaSvc, AppLogger());

    final p1 = createJpg('one.jpg', seed: 1);
    final p2 = createJpg('two.jpg', seed: 2);
    final largeVideo = createFakeVideo('big.mp4', sizeBytes: 6 * 1024 * 1024);
    final emptyInvalid = File(p.join(tempRoot.path, 'bad.jpg'))
      ..writeAsBytesSync([]);

    final summary = await coord.importCandidates([
      PickedMediaCandidate(
        file: p1,
        originalName: 'one.jpg',
        mediaType: 'photo',
        mimeType: 'image/jpeg',
      ),
      PickedMediaCandidate(
        file: p1,
        originalName: 'one_dup.jpg',
        mediaType: 'photo',
        mimeType: 'image/jpeg',
      ),
      PickedMediaCandidate(
        file: p2,
        originalName: 'two.jpg',
        mediaType: 'photo',
        mimeType: 'image/jpeg',
      ),
      PickedMediaCandidate(
        file: largeVideo,
        originalName: 'big.mp4',
        mediaType: 'video',
        mimeType: 'video/mp4',
      ),
      PickedMediaCandidate(
        file: emptyInvalid,
        originalName: 'bad.jpg',
        mediaType: 'photo',
        mimeType: 'image/jpeg',
      ),
    ]);

    expect(summary.total, 5);
    expect(summary.imported, 3);
    expect(summary.duplicates, 1);
    expect(summary.failed, 1);
    await thumbnailService.processPendingJobs();
  });

  testWidgets(
    'imports via Photo Picker, filters Photos/Videos, sorts, and paginates',
    (tester) async {
      GalleryController.pageSize = 3;
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      final today = DateTime.now();
      final older = today.subtract(const Duration(days: 3));
      final f1 = createJpg('p1.jpg', seed: 1, modified: today);
      final f2 = createJpg(
        'p2.jpg',
        seed: 2,
        modified: today.subtract(const Duration(minutes: 1)),
      );
      final f3 = createJpg('p3.jpg', seed: 3, modified: older);
      final f4 = createFakeVideo(
        'v1.mp4',
        modified: older.subtract(const Duration(minutes: 2)),
      );

      fakePicker.photoPickerResults = [
        PickedMediaCandidate(
          file: f1,
          originalName: 'p1.jpg',
          mediaType: 'photo',
          mimeType: 'image/jpeg',
        ),
        PickedMediaCandidate(
          file: f1,
          originalName: 'p1_copy.jpg',
          mediaType: 'photo',
          mimeType: 'image/jpeg',
        ),
        PickedMediaCandidate(
          file: f2,
          originalName: 'p2.jpg',
          mediaType: 'photo',
          mimeType: 'image/jpeg',
        ),
        PickedMediaCandidate(
          file: f3,
          originalName: 'p3.jpg',
          mediaType: 'photo',
          mimeType: 'image/jpeg',
        ),
        PickedMediaCandidate(
          file: f4,
          originalName: 'v1.mp4',
          mediaType: 'video',
          mimeType: 'video/mp4',
        ),
      ];

      await tester.pumpWidget(buildApp());
      await tester.pumpAndSettle();

      expect(find.text('Your vault is empty'), findsOneWidget);

      await tester.tap(find.byTooltip('Import'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Photo & Video Picker'));
      await tester.pumpAndSettle();

      for (var i = 0; i < 100; i++) {
        if (find.byType(SnackBar).evaluate().isNotEmpty &&
            !thumbnailService.isProcessing) {
          break;
        }
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 50)),
        );
        await tester.pump();
      }
      await tester.runAsync(() => thumbnailService.processPendingJobs());
      await tester.pumpAndSettle();

      expect(
        find.textContaining('4 items added · 1 duplicate skipped'),
        findsOneWidget,
      );
      expect(find.text('Today'), findsOneWidget);

      // Filter to Videos only.
      await tester.tap(find.byTooltip('View options'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'Videos'),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

      // Back to All and toggle sort order to Oldest first.
      await tester.tap(find.byTooltip('View options'));
      await tester.pumpAndSettle();
      await tester.tap(
        find.widgetWithText(CheckedPopupMenuItem<String>, 'All'),
      );
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('View options'));
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.arrow_downward_rounded));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 100)),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byTooltip('View options'));
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.arrow_upward_rounded), findsOneWidget);
      await tester.tapAt(const Offset(5, 500));
      await tester.pumpAndSettle();

      // Scroll to trigger keyset cursor pagination (pageSize=3, total=4 items).
      await tester.drag(find.byType(CustomScrollView), const Offset(0, -600));
      await tester.pump();
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 150)),
      );
      await tester.pumpAndSettle();
      expect(find.byIcon(Icons.play_arrow_rounded), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('handles permission denial and permanent denial gracefully', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(buildApp());
    await tester.pumpAndSettle();

    fakePicker.permissionStatus = MediaPermissionStatus.denied;
    await tester.tap(find.byTooltip('Import'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Browse Device Files'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Media permission denied'), findsOneWidget);

    // Wait for SnackBar to dismiss before tapping the bottom-right FAB.
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    fakePicker.permissionStatus = MediaPermissionStatus.permanentlyDenied;
    await tester.tap(find.byTooltip('Import'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Browse Device Files'));
    await tester.pumpAndSettle();
    expect(find.text('Media access needed'), findsOneWidget);
    expect(find.text('Open Settings'), findsOneWidget);

    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
