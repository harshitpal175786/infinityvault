import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infinityvault/app/app.dart';
import 'package:infinityvault/app/providers/app_providers.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/security/secure_vault.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/services/telegram_service/telegram_gateway.dart';
import 'package:infinityvault/services/telegram_service/telegram_models.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

class _FakeWidgetTelegramGateway implements TelegramGateway {
  TelegramAuthStage stage = TelegramAuthStage.unconfigured;
  bool require2fa = true;

  @override
  Future<void> configureAndInitialize({
    required int apiId,
    required String apiHash,
    required String tdlibDirectory,
    required String databaseEncryptionKey,
  }) async {
    if (stage == TelegramAuthStage.unconfigured) {
      stage = TelegramAuthStage.waitPhoneNumber;
    }
  }

  @override
  Future<TelegramAuthStage> getCurrentStage() async => stage;

  @override
  Future<TelegramUserProfile?> getConnectedUser() async =>
      stage == TelegramAuthStage.ready
      ? const TelegramUserProfile(
          userId: 777,
          displayName: 'Test Owner',
          username: 'test_owner',
          phoneNumber: '+919876543210',
        )
      : null;

  @override
  Future<TelegramAuthResult> requestCode(String phoneNumber) async {
    normalizeE164Phone(phoneNumber);
    stage = TelegramAuthStage.waitCode;
    return const TelegramAuthResult(stage: TelegramAuthStage.waitCode);
  }

  @override
  Future<TelegramAuthResult> verifyCode(String code) async {
    if (code.trim() != '54321') {
      throw const TelegramGatewayException(
        'The verification code is incorrect.',
        code: 400,
      );
    }
    if (require2fa) {
      stage = TelegramAuthStage.waitPassword;
      return const TelegramAuthResult(
        stage: TelegramAuthStage.waitPassword,
        passwordHint: 'favorite color',
      );
    }
    stage = TelegramAuthStage.ready;
    return TelegramAuthResult(
      stage: TelegramAuthStage.ready,
      userProfile: await getConnectedUser(),
    );
  }

  @override
  Future<TelegramAuthResult> verifyPassword(String password) async {
    if (password != 'hunter2') {
      throw const TelegramGatewayException(
        'The two-step verification password is incorrect.',
        code: 400,
      );
    }
    stage = TelegramAuthStage.ready;
    return TelegramAuthResult(
      stage: TelegramAuthStage.ready,
      userProfile: await getConnectedUser(),
    );
  }

  @override
  Future<void> disconnect() async {
    stage = TelegramAuthStage.waitPhoneNumber;
  }

  @override
  Future<Map<int, bool>> checkMessagesExist(List<int> messageIds) async => {
    for (final id in messageIds) id: true,
  };

  @override
  Future<void> deleteSavedMessages(List<int> messageIds) async {}

  @override
  Future<File> downloadMediaFromSavedMessages({
    required int messageId,
    required File destinationFile,
    TelegramDownloadPriority? priority,
    TelegramProgressCallback? onProgress,
  }) => throw UnimplementedError();

  @override
  Future<TelegramThumbnailFetchResult> downloadThumbnailFromSavedMessages({
    required int messageId,
    required File destinationThumbFile,
    File? destinationMicroFile,
    File? fallbackOriginalFile,
    int maxFallbackDownloadBytes = 20 * 1024 * 1024,
  }) async => const TelegramThumbnailFetchResult();

  @override
  Future<List<TelegramSavedMessage>> iterSavedMessages({
    int limit = 200,
  }) async => const [];

  @override
  Future<TelegramUploadResult> uploadToSavedMessages({
    required File file,
    required String fileName,
    required String caption,
    TelegramProgressCallback? onProgress,
  }) async =>
      TelegramUploadResult(messageId: 901, sizeBytes: await file.length());
}

void main() {
  late Directory tempRoot;
  late StoragePaths storagePaths;
  late AppDatabase db;
  late InMemorySecureKeyStore keyStore;
  late _FakeWidgetTelegramGateway fakeGateway;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('iv_tg_widget_');
    storagePaths = StoragePaths(
      documentsDir: Directory(p.join(tempRoot.path, 'docs')),
      supportDir: Directory(p.join(tempRoot.path, 'support')),
      temporaryDir: Directory(p.join(tempRoot.path, 'temp')),
    );
    await storagePaths.ensureDirectories();
    db = AppDatabase.inMemory();
    await db.setSetting(AppDatabase.onboardingCompletedKey, 'true');
    keyStore = InMemorySecureKeyStore();
    fakeGateway = _FakeWidgetTelegramGateway();
  });

  tearDown(() async {
    await db.close();
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  testWidgets(
    'Telegram connect screen walks through API credentials, wrong OTP error, 2FA password, and connected state',
    (tester) async {
      await tester.pumpWidget(
        ProviderScope(
          overrides: [
            storagePathsProvider.overrideWith((ref) async => storagePaths),
            appDatabaseProvider.overrideWith((ref) async => db),
            secureKeyStoreProvider.overrideWithValue(keyStore),
            telegramGatewayProvider.overrideWithValue(fakeGateway),
          ],
          child: const InfinityVaultApp(),
        ),
      );
      await tester.pumpAndSettle();

      // Open profile and Settings then Telegram Saved Messages.
      await tester.tap(find.byTooltip('Profile and settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Settings'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Telegram Saved Messages'));
      await tester.pumpAndSettle();

      expect(find.text('1. Telegram API Credentials'), findsOneWidget);

      await tester.enterText(
        find.byKey(const ValueKey('telegram_api_id_field')),
        '123456',
      );
      await tester.enterText(
        find.byKey(const ValueKey('telegram_api_hash_field')),
        'abcdef0123456789abcdef0123456789',
      );
      await tester.tap(find.text('Save API Credentials'));
      await tester.pumpAndSettle();

      // Send phone code.
      await tester.enterText(
        find.byKey(const ValueKey('telegram_phone_field')),
        '+919876543210',
      );
      await tester.ensureVisible(find.text('Send Verification Code'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send Verification Code'));
      await tester.pumpAndSettle();

      // Enter invalid OTP -> shows error banner.
      await tester.enterText(
        find.byKey(const ValueKey('telegram_code_field')),
        '00000',
      );
      await tester.ensureVisible(find.text('Verify Code'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Verify Code'));
      await tester.pumpAndSettle();
      expect(find.text('The verification code is incorrect.'), findsOneWidget);

      // Enter valid OTP -> transitions to 2FA password hint step.
      await tester.enterText(
        find.byKey(const ValueKey('telegram_code_field')),
        '54321',
      );
      await tester.ensureVisible(find.text('Verify Code'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Verify Code'));
      await tester.pumpAndSettle();
      expect(find.text('3. Two-Step Verification'), findsOneWidget);
      expect(find.text('Hint: favorite color'), findsOneWidget);

      // Enter 2FA password -> connected state.
      await tester.enterText(
        find.byKey(const ValueKey('telegram_password_field')),
        'hunter2',
      );
      await tester.ensureVisible(find.text('Verify Password'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Verify Password'));
      await tester.pumpAndSettle();

      expect(find.text('Test Owner'), findsOneWidget);
      expect(find.text('@test_owner'), findsOneWidget);
      expect(find.text('Sync Queue Now'), findsOneWidget);
      expect(find.text('Backup Metadata'), findsOneWidget);
      expect(find.text('Check Integrity'), findsOneWidget);
      expect(find.text('Restore from Telegram'), findsOneWidget);

      await tester.ensureVisible(find.text('Restore from Telegram'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Restore from Telegram'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'Scanned 0 message(s) in Saved Messages: no new photos or videos to restore. (Plain text and links are ignored.)',
        ),
        findsOneWidget,
      );

      // Clean widget unmount before DB teardown.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
