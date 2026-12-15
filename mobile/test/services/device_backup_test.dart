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
import 'package:infinityvault/features/backup/device_backup_screen.dart';
import 'package:infinityvault/features/media_viewer/media_viewer_screen.dart';
import 'package:infinityvault/features/media_viewer/viewer_info_sheet.dart';
import 'package:infinityvault/services/backup_service/device_backup_service.dart';
import 'package:infinityvault/services/media_service/exif_service.dart';
import 'package:infinityvault/services/media_service/media_service.dart';
import 'package:infinityvault/services/thumbnail_service/thumbnail_service.dart';
import 'package:infinityvault/shared/models/media_filter.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

class _FakeDeviceGalleryGateway implements DeviceGalleryGateway {
  _FakeDeviceGalleryGateway(this.albums, this.assetsByAlbum);

  bool permissionGranted = true;
  final List<DeviceAlbumSummary> albums;
  final Map<String, List<DeviceMediaCandidate>> assetsByAlbum;

  @override
  Future<bool> requestPermission() async => permissionGranted;

  @override
  Future<List<DeviceAlbumSummary>> listAlbums() async => albums;

  @override
  Future<List<DeviceMediaCandidate>> listAlbumAssetsPaged(
    String albumId, {
    required int page,
    required int pageSize,
  }) async {
    final all = assetsByAlbum[albumId] ?? const [];
    final start = page * pageSize;
    if (start >= all.length) return const [];
    final end = (start + pageSize).clamp(0, all.length);
    return all.sublist(start, end);
  }
}

class _FakeNetworkGateway implements NetworkConnectivityGateway {
  bool wifi = true;
  bool connected = true;

  @override
  Future<bool> isOnUnmeteredWifi() async => wifi;

  @override
  Future<bool> hasNetworkConnection() async => connected;
}

File _writeSampleJpg(Directory dir, String name, {int r = 90, int g = 140}) {
  final image = img.Image(width: 120, height: 120);
  img.fill(image, color: img.ColorRgb8(r, g, 200));
  final file = File(p.join(dir.path, name));
  file.writeAsBytesSync(img.encodeJpg(image, quality: 85));
  return file;
}

void main() {
  late Directory tempRoot;
  late Directory dcimDir;
  late StoragePaths storagePaths;
  late AppDatabase db;
  late MediaRepository mediaRepo;
  late ThumbnailService thumbnailService;
  late MediaService mediaService;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('iv_device_backup_test_');
    dcimDir = await Directory(p.join(tempRoot.path, 'DCIM')).create();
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
  });

  tearDown(() async {
    await db.close();
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  group('DeviceBackupService', () {
    test('scans previous device files without duplicating into uploads/ and deduplicates by SHA-256 and seen asset ID', () async {
      final photo1 = _writeSampleJpg(dcimDir, 'old_cam_1.jpg', r: 10);
      final photo2 = _writeSampleJpg(dcimDir, 'old_cam_2.jpg', r: 80);
      final dupPhoto = File(p.join(dcimDir.path, 'dup_in_screenshots.jpg'))
        ..writeAsBytesSync(photo1.readAsBytesSync());

      final gallery = _FakeDeviceGalleryGateway(
        const [
          DeviceAlbumSummary(id: 'cam', name: 'Camera', assetCount: 2),
          DeviceAlbumSummary(id: 'shots', name: 'Screenshots', assetCount: 1),
        ],
        {
          'cam': [
            DeviceMediaCandidate(
              assetId: 'asset-1',
              file: photo1,
              originalName: 'old_cam_1.jpg',
              mediaType: 'photo',
              mimeType: 'image/jpeg',
              capturedAtUtc: DateTime.utc(2025, 1, 15),
              relativeFolder: 'DCIM/Camera',
            ),
            DeviceMediaCandidate(
              assetId: 'asset-2',
              file: photo2,
              originalName: 'old_cam_2.jpg',
              mediaType: 'photo',
              mimeType: 'image/jpeg',
              capturedAtUtc: DateTime.utc(2025, 3, 2),
              relativeFolder: 'DCIM/Camera',
            ),
          ],
          'shots': [
            DeviceMediaCandidate(
              assetId: 'asset-3',
              file: dupPhoto,
              originalName: 'dup_in_screenshots.jpg',
              mediaType: 'photo',
              mimeType: 'image/jpeg',
              capturedAtUtc: DateTime.utc(2025, 3, 5),
              relativeFolder: 'Pictures/Screenshots',
            ),
          ],
        },
      );
      final net = _FakeNetworkGateway();
      var uploadCalls = 0;

      final service = DeviceBackupService(
        db,
        mediaService,
        thumbnailService,
        gallery,
        net,
        AppLogger(),
        onProcessUploads: () async {
          uploadCalls++;
          return 2;
        },
      );
      addTearDown(service.dispose);

      await service.saveSettings(
        const DeviceBackupSettings(
          enabled: true,
          selectedAlbumIds: ['cam', 'shots'],
          wifiOnly: true,
        ),
      );

      final firstRun = await service.syncSelectedFolders();
      expect(firstRun.scannedCount, 3);
      expect(firstRun.importedCount, 2);
      expect(firstRun.duplicateCount, 1);
      expect(firstRun.uploadedCount, 2);
      expect(uploadCalls, 1);

      // Verify original files were NOT copied into uploads/
      expect(storagePaths.uploadsDir.listSync(), isEmpty);
      final items = (await mediaRepo.listMediaPage(const MediaFilter())).items;
      expect(items, hasLength(2));
      expect(
        items.map((e) => e.localPath),
        containsAll([photo1.path, photo2.path]),
      );

      // Permanent delete of device-referenced item keeps external file intact
      final firstItem = items.firstWhere((e) => e.localPath == photo1.path);
      await mediaService.permanentlyDelete(firstItem.id);
      expect(photo1.existsSync(), isTrue);

      // Second sync skips previously seen asset IDs
      final secondRun = await service.syncSelectedFolders();
      expect(secondRun.scannedCount, 3);
      expect(secondRun.importedCount, 0);
      expect(secondRun.duplicateCount, 0);
    });

    test('enforces wifiOnly when on cellular network', () async {
      final photo = _writeSampleJpg(dcimDir, 'cell_test.jpg', r: 45);
      final gallery = _FakeDeviceGalleryGateway(
        const [DeviceAlbumSummary(id: 'cam', name: 'Camera', assetCount: 1)],
        {
          'cam': [
            DeviceMediaCandidate(
              assetId: 'asset-cell',
              file: photo,
              originalName: 'cell_test.jpg',
              mediaType: 'photo',
              mimeType: 'image/jpeg',
              capturedAtUtc: DateTime.utc(2025, 2, 1),
            ),
          ],
        },
      );
      final net = _FakeNetworkGateway()..wifi = false;

      final service = DeviceBackupService(
        db,
        mediaService,
        thumbnailService,
        gallery,
        net,
        AppLogger(),
      );
      addTearDown(service.dispose);

      await service.saveSettings(
        const DeviceBackupSettings(
          enabled: true,
          selectedAlbumIds: ['cam'],
          wifiOnly: true,
        ),
      );

      final blocked = await service.syncSelectedFolders();
      expect(blocked.waitingForWifi, isTrue);
      expect(blocked.importedCount, 0);

      final forced = await service.syncSelectedFolders(
        ignoreWifiConstraint: true,
      );
      expect(forced.waitingForWifi, isFalse);
      expect(forced.importedCount, 1);
    });
  });

  group('DeviceBackupScreen & Gallery/Viewer UI Polish', () {
    testWidgets(
      'DeviceBackupScreen toggles settings, selects folder, and backs up files',
      (tester) async {
        final photo = _writeSampleJpg(dcimDir, 'ui_cam.jpg', r: 160);
        final gallery = _FakeDeviceGalleryGateway(
          const [DeviceAlbumSummary(id: 'cam', name: 'Camera', assetCount: 1)],
          {
            'cam': [
              DeviceMediaCandidate(
                assetId: 'asset-ui',
                file: photo,
                originalName: 'ui_cam.jpg',
                mediaType: 'photo',
                mimeType: 'image/jpeg',
                capturedAtUtc: DateTime.utc(2025, 4, 1),
              ),
            ],
          },
        );
        final net = _FakeNetworkGateway();
        final backupService = DeviceBackupService(
          db,
          mediaService,
          thumbnailService,
          gallery,
          net,
          AppLogger(),
        );
        addTearDown(backupService.dispose);

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storagePathsProvider.overrideWith((ref) async => storagePaths),
              appDatabaseProvider.overrideWith((ref) async => db),
              secureKeyStoreProvider.overrideWithValue(
                InMemorySecureKeyStore(),
              ),
              thumbnailServiceProvider.overrideWith(
                (ref) async => thumbnailService,
              ),
              deviceGalleryGatewayProvider.overrideWithValue(gallery),
              networkConnectivityGatewayProvider.overrideWithValue(net),
              deviceBackupServiceProvider.overrideWith(
                (ref) async => backupService,
              ),
            ],
            child: const MaterialApp(home: DeviceBackupScreen()),
          ),
        );
        await tester.pumpAndSettle();

        expect(find.text('Camera'), findsOneWidget);
        expect(find.text('1 item(s)'), findsOneWidget);

        await tester.tap(find.text('Auto-backup device folders'));
        await tester.pumpAndSettle();

        await tester.tap(find.text('Camera'));
        await tester.pumpAndSettle();

        // Resolve Riverpod dependencies on the widget clock before real file I/O.
        final scope = ProviderScope.containerOf(
          tester.element(find.byType(DeviceBackupScreen)),
        );
        final session = scope.read(backupSessionProvider.future);
        await tester.pumpAndSettle();
        await session;
        final backupBtn = find.text('Back Up Previous & New Files Now');
        await tester.scrollUntilVisible(backupBtn, 200);
        await tester.runAsync(() async {
          await tester.tap(backupBtn);
          await tester.pump();
          for (var i = 0; i < 60; i++) {
            final res = await mediaRepo.listMediaPage(const MediaFilter());
            if (!backupService.isSyncing && res.items.isNotEmpty) break;
            await Future<void>.delayed(const Duration(milliseconds: 50));
          }
        });
        await tester.pump();
        await tester.pumpAndSettle();

        final items = (await mediaRepo.listMediaPage(const MediaFilter()))
            .items;
        expect(items, hasLength(1));
        expect(items.first.originalName, 'ui_cam.jpg');

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );

    testWidgets(
      'GalleryScreen toggles grid density and shows timeline scrubber pill on drag',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.runAsync(() async {
          // Seed 6 items across two distinct months so scrubber renders
          for (var i = 0; i < 6; i++) {
            final file = _writeSampleJpg(
              dcimDir,
              'grid_$i.jpg',
              r: 20 + i * 25,
            );
            await mediaService.registerDeviceFile(
              file,
              mediaType: 'photo',
              mimeType: 'image/jpeg',
              fallbackTimestamp: DateTime.utc(2025, i < 3 ? 6 : 1, 10 + i),
            );
          }
          await thumbnailService.processPendingJobs();
        });

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storagePathsProvider.overrideWith((ref) async => storagePaths),
              appDatabaseProvider.overrideWith((ref) async => db),
              secureKeyStoreProvider.overrideWithValue(
                InMemorySecureKeyStore(),
              ),
              thumbnailServiceProvider.overrideWith(
                (ref) async => thumbnailService,
              ),
            ],
            child: const InfinityVaultApp(),
          ),
        );
        await tester.pumpAndSettle();

        // Verify grid starts with 3 columns on phone width 390.
        SliverGrid currentGrid() =>
            tester.widget<SliverGrid>(find.byType(SliverGrid).first);
        final initialCount =
            (currentGrid().gridDelegate
                    as SliverGridDelegateWithFixedCrossAxisCount)
                .crossAxisCount;
        expect(initialCount, 3);

        await tester.tap(find.byTooltip('View options'));
        await tester.pumpAndSettle();
        await tester.tap(find.byKey(const Key('gallery_grid_density_button')));
        await tester.pumpAndSettle();
        final secondCount =
            (currentGrid().gridDelegate
                    as SliverGridDelegateWithFixedCrossAxisCount)
                .crossAxisCount;
        expect(secondCount, 4);

        // Drag timeline scrubber track to trigger floating date pill
        final scrubber = find.byKey(const Key('timeline_scrubber_track'));
        expect(scrubber, findsOneWidget);
        final gesture = await tester.startGesture(
          tester.getTopLeft(scrubber) + const Offset(16, 12),
        );
        await gesture.moveBy(const Offset(0, 420));
        await tester.pump();
        expect(find.byKey(const Key('timeline_scrubber_pill')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('timeline_scrubber_pill')),
            matching: find.textContaining('Jan'),
          ),
          findsOneWidget,
        );
        await gesture.up();
        await tester.pumpAndSettle();
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 50));
      },
    );

    testWidgets(
      'MediaViewerScreen swipe up opens info sheet and swipe down dismisses',
      (tester) async {
        tester.view.physicalSize = const Size(390, 844);
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final item = (await tester.runAsync(() async {
          final file = _writeSampleJpg(dcimDir, 'viewer_gesture.jpg', r: 210);
          final res = await mediaService.registerDeviceFile(
            file,
            mediaType: 'photo',
            mimeType: 'image/jpeg',
          );
          await thumbnailService.processPendingJobs();
          return (await mediaRepo.getMedia(res.item.id))!;
        }))!;

        await tester.pumpWidget(
          ProviderScope(
            overrides: [
              storagePathsProvider.overrideWith((ref) async => storagePaths),
              appDatabaseProvider.overrideWith((ref) async => db),
              secureKeyStoreProvider.overrideWithValue(
                InMemorySecureKeyStore(),
              ),
              thumbnailServiceProvider.overrideWith(
                (ref) async => thumbnailService,
              ),
            ],
            child: MaterialApp(
              home: Builder(
                builder: (context) => Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      onPressed: () {
                        Navigator.of(context).push(
                          MaterialPageRoute<void>(
                            builder: (_) =>
                                MediaViewerScreen(initialItems: [item]),
                          ),
                        );
                      },
                      child: const Text('Open Viewer'),
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
        await tester.pumpAndSettle();

        await tester.tap(find.text('Open Viewer'));
        await tester.pumpAndSettle();
        expect(find.byType(MediaViewerScreen), findsOneWidget);

        // Swipe up opens ViewerInfoSheet
        await tester.drag(
          find.byKey(const Key('viewer_vertical_gesture_surface')),
          const Offset(0, -140),
        );
        await tester.pumpAndSettle();
        expect(find.byType(ViewerInfoSheet), findsOneWidget);

        // Close sheet
        Navigator.of(tester.element(find.byType(ViewerInfoSheet))).pop();
        await tester.pumpAndSettle();

        // Swipe down dismisses viewer back to home button
        await tester.drag(
          find.byKey(const Key('viewer_vertical_gesture_surface')),
          const Offset(0, 180),
        );
        await tester.pumpAndSettle();
        expect(find.byType(MediaViewerScreen), findsNothing);
        expect(find.text('Open Viewer'), findsOneWidget);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pumpAndSettle();
      },
    );
  });
}
