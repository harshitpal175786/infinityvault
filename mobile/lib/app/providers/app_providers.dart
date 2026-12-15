import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/database/app_database.dart';
import '../../core/database/repositories/album_repository.dart';
import '../../core/database/repositories/media_repository.dart';
import '../../core/database/repositories/people_repository.dart';
import '../../core/database/repositories/tag_repository.dart';
import '../../core/database/repositories/upload_repository.dart';
import '../../core/logging/app_logger.dart';
import '../../core/security/secure_vault.dart';
import '../../core/storage/file_reconciler.dart';
import '../../core/storage/storage_paths.dart';
import '../../services/backup_service/device_backup_service.dart';
import '../../services/backup_service/backup_notification_service.dart';
import '../../services/backup_service/integrity_and_backup_service.dart';
import '../../services/backup_service/workmanager_dispatcher.dart';
import '../../services/media_service/exif_service.dart';
import '../../services/media_service/media_import_coordinator.dart';
import '../../services/media_service/media_picker_service.dart';
import '../../services/media_service/media_service.dart';
import '../../services/media_service/ocr_service.dart';
import '../../services/security/locked_folder_service.dart';
import '../../services/telegram_service/tdlib_telegram_gateway.dart';
import '../../services/telegram_service/telegram_gateway.dart';
import '../../services/telegram_service/telegram_media_cache.dart';
import '../../services/telegram_service/telegram_models.dart';
import '../../services/telegram_service/telegram_upload_worker.dart';
import '../../services/thumbnail_service/thumbnail_service.dart';

final appLoggerProvider = Provider<AppLogger>((ref) {
  return AppLogger();
});

final secureKeyStoreProvider = Provider<SecureKeyStore>((ref) {
  return FlutterSecureKeyStore();
});

final secureVaultProvider = Provider<SecureVault>((ref) {
  return SecureVault(ref.watch(secureKeyStoreProvider));
});

/// Initialized during Splash or overridden in unit/widget tests.
final storagePathsProvider = FutureProvider<StoragePaths>((ref) async {
  return StoragePaths.initialize();
});

/// Database instance opened against [StoragePaths.databaseFile], reconciled on boot.
final appDatabaseProvider = FutureProvider<AppDatabase>((ref) async {
  final paths = await ref.watch(storagePathsProvider.future);
  final db = AppDatabase.openAt(paths.databaseFile);
  ref.onDispose(db.close);
  await FileReconciler(db, paths).reconcile();
  return db;
});

final mediaRepositoryProvider = FutureProvider<MediaRepository>((ref) async {
  final db = await ref.watch(appDatabaseProvider.future);
  return MediaRepository(db);
});

final albumRepositoryProvider = FutureProvider<AlbumRepository>((ref) async {
  final db = await ref.watch(appDatabaseProvider.future);
  return AlbumRepository(db);
});

final tagRepositoryProvider = FutureProvider<TagRepository>((ref) async {
  final db = await ref.watch(appDatabaseProvider.future);
  return TagRepository(db);
});

final peopleRepositoryProvider = FutureProvider<PeopleRepository>((ref) async {
  final db = await ref.watch(appDatabaseProvider.future);
  return PeopleRepository(db);
});

final uploadRepositoryProvider = FutureProvider<UploadRepository>((ref) async {
  final db = await ref.watch(appDatabaseProvider.future);
  return UploadRepository(db);
});

final telegramGatewayProvider = Provider<TelegramGateway>((ref) {
  return TdlibTelegramGateway(ref.watch(appLoggerProvider));
});

final telegramMediaCacheProvider = FutureProvider<TelegramMediaCache>((
  ref,
) async {
  final paths = await ref.watch(storagePathsProvider.future);
  final gateway = ref.watch(telegramGatewayProvider);
  final thumbs = await ref.watch(thumbnailServiceProvider.future);
  final cache = TelegramMediaCache(paths, gateway, thumbnailService: thumbs);
  ref.onDispose(() {
    unawaited(cache.dispose());
  });
  return cache;
});

final integrityAndBackupServiceProvider =
    FutureProvider<IntegrityAndBackupService>((ref) async {
      final db = await ref.watch(appDatabaseProvider.future);
      final uploadRepo = await ref.watch(uploadRepositoryProvider.future);
      final paths = await ref.watch(storagePathsProvider.future);
      final gateway = ref.watch(telegramGatewayProvider);
      final logger = ref.watch(appLoggerProvider);
      return IntegrityAndBackupService(db, uploadRepo, paths, gateway, logger);
    });

final telegramUploadWorkerProvider = FutureProvider<TelegramUploadWorker>((
  ref,
) async {
  final db = await ref.watch(appDatabaseProvider.future);
  final mediaRepo = await ref.watch(mediaRepositoryProvider.future);
  final uploadRepo = await ref.watch(uploadRepositoryProvider.future);
  final paths = await ref.watch(storagePathsProvider.future);
  final gateway = ref.watch(telegramGatewayProvider);
  final logger = ref.watch(appLoggerProvider);
  final backupService = await ref.watch(
    integrityAndBackupServiceProvider.future,
  );
  final worker = TelegramUploadWorker(
    db,
    mediaRepo,
    uploadRepo,
    paths,
    gateway,
    logger,
    canUpload: () async => await backupBlock(db) == null,
    onAutoBackupThresholdReached: () async {
      await backupService.backupMetadataToTelegram();
    },
  );
  ref.onDispose(() {
    unawaited(worker.dispose());
  });
  return worker;
});

final uploadProgressProvider = StreamProvider<UploadWorkerProgress?>((
  ref,
) async* {
  final worker = await ref.watch(telegramUploadWorkerProvider.future);
  yield null;
  yield* worker.progressStream;
});

/// Automatically initializes TDLib on launch if the user has already saved
/// Telegram API credentials and resumes queued uploads in the background.
final telegramBootstrapProvider = FutureProvider<void>((ref) async {
  final vault = ref.watch(secureVaultProvider);
  final creds = await vault.getTelegramApiCredentials();
  if (creds == null) return;

  final gateway = ref.watch(telegramGatewayProvider);
  final paths = await ref.watch(storagePathsProvider.future);
  final dbKey = await vault.getOrCreateTdlibEncryptionKey();
  final logger = ref.watch(appLoggerProvider);

  try {
    await gateway.configureAndInitialize(
      apiId: creds.apiId,
      apiHash: creds.apiHash,
      tdlibDirectory: paths.tdlibDir.path,
      databaseEncryptionKey: dbKey,
    );
    final stage = await gateway.getCurrentStage();
    if (stage == TelegramAuthStage.ready) {
      final profile = await gateway.getConnectedUser();
      final uploadRepo = await ref.watch(uploadRepositoryProvider.future);
      if (profile != null) {
        await uploadRepo.saveConnection(
          telegramUserId: profile.userId,
          displayName: profile.displayName,
          username: profile.username,
        );
      }
      final worker = await ref.watch(telegramUploadWorkerProvider.future);
      unawaited(worker.processPendingUploads());

      await DeviceBackupScheduler.ensureInitialized();
      final deviceBackup = await ref.watch(deviceBackupServiceProvider.future);
      final backupSettings = await deviceBackup.loadSettings();
      if (backupSettings.enabled &&
          backupSettings.selectedAlbumIds.isNotEmpty) {
        await DeviceBackupScheduler.syncSchedule(backupSettings);
        final db = await ref.watch(appDatabaseProvider.future);
        if (await backupBlock(db, scan: true) == null) {
          unawaited(deviceBackup.syncSelectedFolders());
        }
      }
    }
  } catch (err) {
    logger.warning('Telegram', 'Telegram startup bootstrap skipped', err);
  }
});

final exifServiceProvider = Provider<ExifService>((ref) {
  return ExifService();
});

final thumbnailServiceProvider = FutureProvider<ThumbnailService>((ref) async {
  final db = await ref.watch(appDatabaseProvider.future);
  final paths = await ref.watch(storagePathsProvider.future);
  final logger = ref.watch(appLoggerProvider);
  return ThumbnailService(db, paths, logger);
});

final mediaServiceProvider = FutureProvider<MediaService>((ref) async {
  final mediaRepo = await ref.watch(mediaRepositoryProvider.future);
  final paths = await ref.watch(storagePathsProvider.future);
  final exif = ref.watch(exifServiceProvider);
  final thumbs = await ref.watch(thumbnailServiceProvider.future);
  final gateway = ref.watch(telegramGatewayProvider);
  final logger = ref.watch(appLoggerProvider);
  final worker = await ref.watch(telegramUploadWorkerProvider.future);
  final uploads = await ref.watch(uploadRepositoryProvider.future);
  final cache = await ref.watch(telegramMediaCacheProvider.future);
  final network = ref.watch(networkConnectivityGatewayProvider);
  return MediaService(
    mediaRepo,
    paths,
    exif,
    thumbs,
    inUse: (item) => cache.isBusy(item.id) || thumbs.isProcessing,
    verifyOriginal: (item) async {
      final owner = (await uploads.getConnection())?.telegramUserId;
      if (owner == null ||
          gateway is! TelegramOriginalVerifier ||
          !await network.hasNetworkConnection() ||
          await gateway.getCurrentStage() != TelegramAuthStage.ready) {
        return false;
      }
      final verified = await (gateway as TelegramOriginalVerifier)
          .verifyOriginal(
            accountId: owner,
            messageId: item.telegramMessageId!,
            vaultId: item.id,
            checksum: item.checksum!,
            size: item.sizeBytes,
          );
      return verified &&
          await network.hasNetworkConnection() &&
          (await uploads.getConnection())?.telegramUserId == owner &&
          (await gateway.getConnectedUser())?.userId == owner;
    },
    deleteRemoteMessage: (msgId) async {
      final stage = await gateway.getCurrentStage();
      if (stage == TelegramAuthStage.ready) {
        try {
          await gateway.deleteSavedMessages([msgId]);
        } catch (err) {
          logger.warning(
            'MediaService',
            'Unable to delete remote Telegram message $msgId',
            err,
          );
        }
      }
    },
    onMediaQueuedForUpload: () {
      unawaited(worker.processPendingUploads());
    },
  );
});

final mediaPickerGatewayProvider = Provider<MediaPickerGateway>((ref) {
  return DeviceMediaPickerGateway();
});

final mediaImportCoordinatorProvider = FutureProvider<MediaImportCoordinator>((
  ref,
) async {
  final mediaService = await ref.watch(mediaServiceProvider.future);
  final logger = ref.watch(appLoggerProvider);
  return MediaImportCoordinator(mediaService, logger);
});

final deviceGalleryGatewayProvider = Provider<DeviceGalleryGateway>((ref) {
  return PhotoManagerDeviceGalleryGateway();
});

final networkConnectivityGatewayProvider = Provider<NetworkConnectivityGateway>(
  (ref) {
    return ConnectivityPlusGateway();
  },
);

final deviceBackupServiceProvider = FutureProvider<DeviceBackupService>((
  ref,
) async {
  final db = await ref.watch(appDatabaseProvider.future);
  final mediaService = await ref.watch(mediaServiceProvider.future);
  final thumbs = await ref.watch(thumbnailServiceProvider.future);
  final gallery = ref.watch(deviceGalleryGatewayProvider);
  final network = ref.watch(networkConnectivityGatewayProvider);
  final logger = ref.watch(appLoggerProvider);
  final worker = await ref.watch(telegramUploadWorkerProvider.future);
  final gateway = ref.watch(telegramGatewayProvider);

  final service = DeviceBackupService(
    db,
    mediaService,
    thumbs,
    gallery,
    network,
    logger,
    canContinue: () async => await backupBlock(db, scan: true) == null,
    onProcessUploads: () async {
      final stage = await gateway.getCurrentStage();
      if (stage != TelegramAuthStage.ready) return 0;
      return worker.processPendingUploads();
    },
  );
  ref.onDispose(() {
    unawaited(service.dispose());
  });
  return service;
});

final backupSessionProvider = FutureProvider<BackupSession>((ref) async {
  final session = BackupSession(
    await ref.watch(appDatabaseProvider.future),
    await ref.watch(uploadRepositoryProvider.future),
    await ref.watch(deviceBackupServiceProvider.future),
    await ref.watch(telegramUploadWorkerProvider.future),
  );
  ref.onDispose(session.dispose);
  return session;
});

final deviceBackupProgressProvider = StreamProvider<DeviceBackupProgress>((
  ref,
) async* {
  final service = await ref.watch(deviceBackupServiceProvider.future);
  yield const DeviceBackupProgress();
  yield* service.progressStream;
});

final lockedFolderServiceProvider = FutureProvider<LockedFolderService>((
  ref,
) async {
  final db = await ref.watch(appDatabaseProvider.future);
  final keyStore = ref.watch(secureKeyStoreProvider);
  final service = LockedFolderService(db, keyStore);
  ref.onDispose(() {
    unawaited(service.dispose());
  });
  return service;
});

final lockedMediaIdsProvider = StreamProvider<Set<String>>((ref) async* {
  final service = await ref.watch(lockedFolderServiceProvider.future);
  yield await service.loadLockedIds();
  yield* service.lockedIdsStream;
});

final ocrServiceProvider = FutureProvider<OcrService>((ref) async {
  final db = await ref.watch(appDatabaseProvider.future);
  return OcrService(db);
});

/// Reactive Telegram connection status stream from SQLite.
final telegramConnectionProvider = StreamProvider<TelegramConnection?>((
  ref,
) async* {
  final db = await ref.watch(appDatabaseProvider.future);
  yield* db.watchTelegramConnection();
});

class ThemeModeNotifier extends AsyncNotifier<ThemeMode> {
  @override
  Future<ThemeMode> build() async {
    final db = await ref.watch(appDatabaseProvider.future);
    final raw = await db.getSetting(AppDatabase.themeModeKey);
    return switch (raw) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    state = AsyncData(mode);
    final db = await ref.read(appDatabaseProvider.future);
    await db.setSetting(AppDatabase.themeModeKey, switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    });
  }
}

final themeModeProvider = AsyncNotifierProvider<ThemeModeNotifier, ThemeMode>(
  ThemeModeNotifier.new,
);

class OnboardingNotifier extends AsyncNotifier<bool> {
  @override
  Future<bool> build() async {
    final db = await ref.watch(appDatabaseProvider.future);
    final raw = await db.getSetting(AppDatabase.onboardingCompletedKey);
    return raw == 'true';
  }

  Future<void> complete() async {
    final db = await ref.read(appDatabaseProvider.future);
    await db.setSetting(AppDatabase.onboardingCompletedKey, 'true');
    state = const AsyncData(true);
  }

  Future<void> reset() async {
    final db = await ref.read(appDatabaseProvider.future);
    await db.setSetting(AppDatabase.onboardingCompletedKey, 'false');
    state = const AsyncData(false);
  }
}

final onboardingCompletedProvider =
    AsyncNotifierProvider<OnboardingNotifier, bool>(OnboardingNotifier.new);
