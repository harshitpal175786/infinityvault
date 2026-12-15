import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infinityvault/app/app.dart';
import 'package:infinityvault/app/providers/app_providers.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/security/secure_vault.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempRoot;
  late StoragePaths storagePaths;
  late AppDatabase db;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('iv_widget_test_');
    storagePaths = StoragePaths(
      documentsDir: Directory(p.join(tempRoot.path, 'docs')),
      supportDir: Directory(p.join(tempRoot.path, 'support')),
      temporaryDir: Directory(p.join(tempRoot.path, 'temp')),
    );
    await storagePaths.ensureDirectories();
    db = AppDatabase.inMemory();
  });

  tearDown(() async {
    await db.close();
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  Widget buildTestApp() {
    return ProviderScope(
      overrides: [
        storagePathsProvider.overrideWith((ref) async => storagePaths),
        appDatabaseProvider.overrideWith((ref) async => db),
        secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
      ],
      child: const InfinityVaultApp(),
    );
  }

  testWidgets(
    'boots through splash -> onboarding -> empty gallery and navigates tabs',
    (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      await tester.pumpWidget(buildTestApp());
      await tester.pumpAndSettle();

      // First-run routes to Onboarding.
      expect(find.text('Private by design'), findsOneWidget);
      await tester.tap(find.text('Skip'));
      await tester.pumpAndSettle();

      // Lands on Empty Gallery inside Dashboard (phone NavigationBar).
      expect(find.text('Your vault is empty'), findsOneWidget);
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(find.text('Collections'), findsOneWidget);
      expect(find.text('Search'), findsOneWidget);

      // Navigate to Collections.
      await tester.tap(find.text('Collections'));
      await tester.pumpAndSettle();
      expect(find.text('No albums yet'), findsOneWidget);

      // Open Settings from the profile sheet and toggle Dark theme.
      await tester.tap(find.byTooltip('Profile and settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Dark'));
      await tester.pumpAndSettle();
      expect(await db.getSetting(AppDatabase.themeModeKey), 'dark');

      await tester.scrollUntilVisible(find.text('Local SQLite Database'), 200);
      expect(find.text('Local SQLite Database'), findsOneWidget);

      // Open Utilities route from Settings.
      await tester.scrollUntilVisible(
        find.text('Utilities & Diagnostics'),
        200,
      );
      await tester.tap(find.text('Utilities & Diagnostics'));
      // The cache manager reads real directories outside the fake clock.
      for (
        var i = 0;
        i < 50 && find.text('Downloaded originals').evaluate().isEmpty;
        i++
      ) {
        await tester.pump(const Duration(milliseconds: 100));
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 10)),
        );
      }
      expect(find.text('Downloaded originals'), findsOneWidget);
      await tester.pumpAndSettle();
      expect(find.text('Storage on this device'), findsOneWidget);

      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets('small screen with large text keeps primary actions reachable', (
    tester,
  ) async {
    tester.view.physicalSize = const Size(320, 568);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 1.5;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    await db.setSetting(AppDatabase.onboardingCompletedKey, 'true');
    await tester.pumpWidget(buildTestApp());
    await tester.pumpAndSettle();
    expect(find.byType(NavigationDestination), findsNWidgets(3));
    expect(find.byTooltip('Import'), findsOneWidget);
    await tester.tap(find.text('Collections'));
    await tester.pumpAndSettle();
    expect(find.text('Locked Folder'), findsOneWidget);
    await tester.tap(find.text('Search'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('Show filters'));
    await tester.pumpAndSettle();
    expect(find.text('All types'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });

  testWidgets('uses NavigationRail on tablet/wide layouts', (tester) async {
    tester.view.physicalSize = const Size(900, 700);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);
    await db.setSetting(AppDatabase.onboardingCompletedKey, 'true');

    await tester.pumpWidget(buildTestApp());
    await tester.pumpAndSettle();

    expect(find.byType(NavigationRail), findsOneWidget);
    expect(find.text('Your vault is empty'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
  });
}
