import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infinityvault/app/app.dart';
import 'package:infinityvault/app/providers/app_providers.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/security/secure_vault.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/services/telegram_service/raw_td_runtime.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'support/tdlib_receiver_probe.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  test(
    'TDLib serializes foreground and background receivers and survives engine exit',
    probeReceiverHandoff,
  );

  testWidgets('Phase 6 native TDLib initialization and Telegram UI on device', (
    tester,
  ) async {
    final testRoot = await Directory.systemTemp.createTemp('iv_phase6_it_');
    final paths = StoragePaths(
      documentsDir: Directory(p.join(testRoot.path, 'docs')),
      supportDir: Directory(p.join(testRoot.path, 'support')),
      temporaryDir: Directory(p.join(testRoot.path, 'tmp')),
    );
    await paths.ensureDirectories();

    // Verify bundled native libtdjson.so initializes and creates a live client
    // via our schema-safe RawTdRuntime.
    final runtime = await RawTdRuntime.start(logVerbosityLevel: 1);
    await runtime.ensureReceiving();
    final probeClient = runtime.createClient();
    final probeDbDir = p.join(paths.tdlibDir.path, 'probe_db');
    await Directory(probeDbDir).create(recursive: true);
    await probeClient.authorizationStates.firstWhere(
      (s) => s['@type'] == 'authorizationStateWaitTdlibParameters',
    );
    await probeClient.invoke({
      '@type': 'setTdlibParameters',
      'use_test_dc': false,
      'database_directory': probeDbDir,
      'files_directory': probeDbDir,
      'database_encryption_key': '',
      'use_file_database': true,
      'use_chat_info_database': true,
      'use_message_database': true,
      'use_secret_chats': false,
      'api_id': 123456,
      'api_hash': '0123456789abcdef0123456789abcdef',
      'system_language_code': 'en',
      'device_model': 'Android Probe',
      'system_version': '',
      'application_version': '1.0.0',
    });
    await probeClient.authorizationStates.firstWhere(
      (s) => s['@type'] == 'authorizationStateWaitPhoneNumber',
    );
    await probeClient.close();
    await runtime.close();
    await Directory(probeDbDir).delete(recursive: true);

    final dbFile = File(p.join(paths.databaseDir.path, 'phase6_it.db'));
    final db = AppDatabase.openAt(dbFile);
    await db.setSetting(AppDatabase.onboardingCompletedKey, 'true');
    final isolatedVault = SecureVault(InMemorySecureKeyStore());

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storagePathsProvider.overrideWith((ref) async => paths),
          appDatabaseProvider.overrideWith((ref) async => db),
          secureVaultProvider.overrideWith((ref) => isolatedVault),
        ],
        child: const InfinityVaultApp(),
      ),
    );
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Profile and settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Settings'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Telegram Saved Messages'));
    await tester.pumpAndSettle();

    expect(find.text('1. Telegram API Credentials'), findsOneWidget);

    // Invalid API credentials surface validation banner without crashing.
    await tester.enterText(
      find.byKey(const ValueKey('telegram_api_id_field')),
      '0',
    );
    await tester.tap(find.text('Save API Credentials'));
    await tester.pumpAndSettle();
    expect(
      find.text(
        'Enter a valid numeric API ID and API hash from my.telegram.org.',
      ),
      findsOneWidget,
    );

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    await db.close();
    if (testRoot.existsSync()) {
      await testRoot.delete(recursive: true);
    }
  });
}
