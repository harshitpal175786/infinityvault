import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:infinityvault/app/app.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/database/repositories/media_repository.dart';
import 'package:infinityvault/core/logging/app_logger.dart';
import 'package:infinityvault/core/security/secure_vault.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/services/media_service/exif_service.dart';
import 'package:infinityvault/services/media_service/media_service.dart';
import 'package:infinityvault/services/thumbnail_service/thumbnail_service.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'real Android storage, Keystore vault, Drift DB, and thumbnail pipeline',
    (tester) async {
      final paths = await StoragePaths.initialize();
      expect(paths.documentsDir.existsSync(), isTrue);
      expect(paths.uploadsDir.existsSync(), isTrue);

      final vault = SecureVault(FlutterSecureKeyStore());
      await vault.saveTelegramApiCredentials(
        apiId: 999999,
        apiHash: '0123456789abcdef0123456789abcdef',
      );
      final creds = await vault.getTelegramApiCredentials();
      expect(creds?.apiId, 999999);
      await vault.clearTelegramApiCredentials();

      final dbFile = File(p.join(paths.databaseDir.path, 'it_test.db'));
      if (dbFile.existsSync()) dbFile.deleteSync();
      final db = AppDatabase.openAt(dbFile);
      final mediaRepo = MediaRepository(db);
      final thumbs = ThumbnailService(db, paths, AppLogger());
      final mediaSvc = MediaService(mediaRepo, paths, ExifService(), thumbs);

      final sampleFile = File(p.join(paths.temporaryDir.path, 'it_sample.jpg'));
      final image = img.Image(width: 600, height: 400);
      img.fill(image, color: img.ColorRgb8(66, 80, 175));
      sampleFile.writeAsBytesSync(img.encodeJpg(image));

      final imported = await mediaSvc.importFile(
        sampleFile,
        mediaType: 'photo',
        mimeType: 'image/jpeg',
      );
      expect(imported.isDuplicate, isFalse);

      await thumbs.processPendingJobs();
      final loaded = await mediaRepo.getMedia(imported.item.id);
      expect(loaded?.thumbState, 'ready');
      expect(paths.thumbnailFile(imported.item.id).existsSync(), isTrue);

      await mediaSvc.permanentlyDelete(imported.item.id);
      await db.close();
      if (dbFile.existsSync()) dbFile.deleteSync();
      if (sampleFile.existsSync()) sampleFile.deleteSync();

      // Also pump the real UI app on device.
      await tester.pumpWidget(const ProviderScope(child: InfinityVaultApp()));
      await tester.pumpAndSettle();
      expect(find.byType(MaterialApp), findsOneWidget);
    },
  );
}
