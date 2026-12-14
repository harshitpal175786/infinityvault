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
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/services/thumbnail_service/thumbnail_service.dart';
import 'package:infinityvault/shared/widgets/media_tile.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('Phase 5 albums, tags, and search on real Android device', (
    tester,
  ) async {
    final paths = await StoragePaths.initialize();
    final dbFile = File(p.join(paths.databaseDir.path, 'phase5_it.db'));
    if (dbFile.existsSync()) dbFile.deleteSync();

    final db = AppDatabase.openAt(dbFile);
    await db.setSetting(AppDatabase.onboardingCompletedKey, 'true');
    final mediaRepo = MediaRepository(db);
    final albumRepo = AlbumRepository(db);
    final tagRepo = TagRepository(db);
    final thumbs = ThumbnailService(db, paths, AppLogger());

    final f = File(p.join(paths.uploadsDir.path, 'it_kyoto.jpg'));
    final image = img.Image(width: 240, height: 180);
    img.fill(image, color: img.ColorRgb8(66, 80, 175));
    f.writeAsBytesSync(img.encodeJpg(image));

    final item = await mediaRepo.createMedia(
      originalName: 'it_kyoto.jpg',
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      sizeBytes: f.lengthSync(),
      captureTime: '2026-09-01T12:00:00Z',
      captureSource: 'Original capture time',
      localPath: paths.toRelative(f.path),
      description: 'Kyoto temple',
      cameraModel: 'A015',
    );
    final album = await albumRepo.createAlbum('Japan');
    await albumRepo.addMedia(album.id, [item.id]);
    final tag = await tagRepo.createOrGetTag('trip');
    await tagRepo.addTagToMedia(tag.id, [item.id]);

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storagePathsProvider.overrideWith((ref) async => paths),
          appDatabaseProvider.overrideWith((ref) async => db),
          thumbnailServiceProvider.overrideWith((ref) async => thumbs),
        ],
        child: const InfinityVaultApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.text('Collections'));
    await tester.pumpAndSettle();
    expect(find.text('Japan'), findsOneWidget);

    await tester.tap(find.text('Photos'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'temple');
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    expect(find.byType(MediaTile), findsOneWidget);

    await tester.tap(find.text('Collections'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Favorites'));
    await tester.pumpAndSettle();
    expect(find.text('No Favorites'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('Japan'), findsOneWidget);
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<TextField>(find.byType(TextField)).controller!.text,
      'temple',
    );
    expect(find.byType(MediaTile), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await db.close();
    if (dbFile.existsSync()) dbFile.deleteSync();
    if (f.existsSync()) f.deleteSync();
  });
}
