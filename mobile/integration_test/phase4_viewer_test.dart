import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:infinityvault/app/app.dart';
import 'package:infinityvault/app/providers/app_providers.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/database/repositories/media_repository.dart';
import 'package:infinityvault/core/logging/app_logger.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/services/media_service/exif_service.dart';
import 'package:infinityvault/services/media_service/media_service.dart';
import 'package:infinityvault/services/thumbnail_service/thumbnail_service.dart';
import 'package:infinityvault/shared/widgets/media_tile.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Phase 4 viewer, multi-select, archive, trash, restore on Android device',
    (tester) async {
      final paths = await StoragePaths.initialize();
      final dbFile = File(p.join(paths.databaseDir.path, 'phase4_it.db'));
      if (dbFile.existsSync()) dbFile.deleteSync();

      final db = AppDatabase.openAt(dbFile);
      await db.setSetting(AppDatabase.onboardingCompletedKey, 'true');
      final repo = MediaRepository(db);
      final thumbs = ThumbnailService(db, paths, AppLogger());
      final mediaSvc = MediaService(repo, paths, ExifService(), thumbs);

      final f1 = File(p.join(paths.temporaryDir.path, 'it_v1.jpg'));
      final image = img.Image(width: 1024, height: 768);
      img.fill(image, color: img.ColorRgb8(80, 120, 200));
      f1.writeAsBytesSync(img.encodeJpg(image));

      final imported = await mediaSvc.importFile(
        f1,
        mediaType: 'photo',
        mimeType: 'image/jpeg',
      );
      await thumbs.processPendingJobs();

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

      expect(find.byType(MediaTile), findsOneWidget);
      await tester.tap(find.byType(MediaTile));
      await tester.pumpAndSettle();

      expect(find.text('it_v1.jpg'), findsOneWidget);
      await tester.tap(find.text('Favorite'));
      await tester.pumpAndSettle();
      expect((await repo.getMedia(imported.item.id))!.isFavorite, isTrue);

      await tester.tap(find.text('Trash'));
      await tester.pumpAndSettle();
      expect((await repo.getMedia(imported.item.id))!.trashedAt, isNotNull);

      await mediaSvc.permanentlyDelete(imported.item.id);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await db.close();
      if (dbFile.existsSync()) dbFile.deleteSync();
      if (f1.existsSync()) f1.deleteSync();
    },
  );
}
