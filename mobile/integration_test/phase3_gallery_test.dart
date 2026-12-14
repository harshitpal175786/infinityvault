import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:image/image.dart' as img;
import 'package:infinityvault/app/app.dart';
import 'package:infinityvault/app/providers/app_providers.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/services/media_service/media_picker_service.dart';
import 'package:infinityvault/shared/widgets/media_tile.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

class _DeviceTestPickerGateway implements MediaPickerGateway {
  _DeviceTestPickerGateway(this.candidates);

  final List<PickedMediaCandidate> candidates;

  @override
  Future<MediaPermissionStatus> requestMediaPermission() async =>
      MediaPermissionStatus.granted;

  @override
  Future<List<PickedMediaCandidate>> pickFromPhotoPicker() async => candidates;

  @override
  Future<List<PickedMediaCandidate>> pickFromFilesSaf() async => candidates;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets(
    'Phase 3 on-device import, timeline grouping, and persistence across restart',
    (tester) async {
      final paths = await StoragePaths.initialize();
      final dbFile = File(p.join(paths.databaseDir.path, 'phase3_it.db'));
      if (dbFile.existsSync()) dbFile.deleteSync();

      final sampleImg = File(p.join(paths.temporaryDir.path, 'p3_photo.jpg'));
      final image = img.Image(width: 480, height: 320);
      img.fill(image, color: img.ColorRgb8(40, 140, 210));
      sampleImg.writeAsBytesSync(img.encodeJpg(image));

      final sampleVid = File(p.join(paths.temporaryDir.path, 'p3_video.mp4'));
      sampleVid.writeAsBytesSync(List<int>.filled(8192, 3));

      final db1 = AppDatabase.openAt(dbFile);
      await db1.setSetting(AppDatabase.onboardingCompletedKey, 'true');

      final fakePicker = _DeviceTestPickerGateway([
        PickedMediaCandidate(
          file: sampleImg,
          originalName: 'p3_photo.jpg',
          mediaType: 'photo',
          mimeType: 'image/jpeg',
        ),
        PickedMediaCandidate(
          file: sampleVid,
          originalName: 'p3_video.mp4',
          mediaType: 'video',
          mimeType: 'video/mp4',
        ),
      ]);

      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storagePathsProvider.overrideWith((ref) async => paths),
            appDatabaseProvider.overrideWith((ref) async => db1),
            mediaPickerGatewayProvider.overrideWithValue(fakePicker),
          ],
          child: const InfinityVaultApp(),
        ),
      );
      await tester.pumpAndSettle();

      await tester.tap(find.byTooltip('Import'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Photo & Video Picker'));
      // Android file IO may continue after the bottom sheet stops animating.
      final result = find.byType(SnackBar);
      final deadline = DateTime.now().add(const Duration(seconds: 20));
      while (result.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(find.textContaining('2 items added'), findsOneWidget);
      await tester.pumpAndSettle();

      expect(find.byType(MediaTile), findsNWidgets(2));
      expect(find.text('Today'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await db1.close();

      // Simulate app restart by opening a fresh DB connection and new ProviderScope.
      final db2 = AppDatabase.openAt(dbFile);
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storagePathsProvider.overrideWith((ref) async => paths),
            appDatabaseProvider.overrideWith((ref) async => db2),
            mediaPickerGatewayProvider.overrideWithValue(fakePicker),
          ],
          child: const InfinityVaultApp(),
        ),
      );
      await tester.pumpAndSettle();

      expect(find.byType(MediaTile), findsNWidgets(2));
      expect(find.text('Today'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      await db2.close();
      if (dbFile.existsSync()) dbFile.deleteSync();
      if (sampleImg.existsSync()) sampleImg.deleteSync();
      if (sampleVid.existsSync()) sampleVid.deleteSync();
    },
  );
}
