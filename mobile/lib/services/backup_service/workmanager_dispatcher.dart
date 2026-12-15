import 'dart:io';

import 'package:workmanager/workmanager.dart';

import '../../core/database/app_database.dart';
import '../../core/database/repositories/media_repository.dart';
import '../../core/database/repositories/upload_repository.dart';
import '../../core/logging/app_logger.dart';
import '../../core/security/secure_vault.dart';
import '../../core/storage/file_reconciler.dart';
import '../../core/storage/storage_paths.dart';
import '../media_service/exif_service.dart';
import '../media_service/media_service.dart';
import '../telegram_service/tdlib_telegram_gateway.dart';
import '../telegram_service/telegram_models.dart';
import '../telegram_service/telegram_upload_worker.dart';
import '../thumbnail_service/thumbnail_service.dart';
import 'device_backup_service.dart';
import 'backup_notification_service.dart';
import 'integrity_and_backup_service.dart';

const String kDeviceBackupPeriodicTaskName = 'infinityvault.device_backup';
const String kDeviceBackupUniqueTaskId = 'infinityvault.device_backup.periodic';

@pragma('vm:entry-point')
void infinityVaultWorkmanagerDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    if (task != kDeviceBackupPeriodicTaskName) {
      return true;
    }

    final logger = AppLogger();
    AppDatabase? db;
    TelegramUploadWorker? worker;
    DeviceBackupService? deviceBackup;
    var yieldToApp = false;
    final gateway = TdlibTelegramGateway(
      logger,
      onForegroundRequested: () {
        yieldToApp = true;
        deviceBackup?.cancelSync();
      },
    );
    try {
      final paths = await StoragePaths.initialize();
      db = AppDatabase.openAt(paths.databaseFile, recoverJobs: false);
      final database = db;
      final network = ConnectivityPlusGateway();
      Future<bool> allowed() async {
        if (yieldToApp ||
            await database.getSetting(pauseKey) == 'true' ||
            await database.getSetting(DeviceBackupService.enabledKey) !=
                'true') {
          return false;
        }
        final wifiOnly =
            await database.getSetting(DeviceBackupService.wifiOnlyKey) !=
            'false';
        return wifiOnly
            ? network.isOnUnmeteredWifi()
            : network.hasNetworkConnection();
      }

      if (!await allowed()) return true;
      await FileReconciler(db, paths).reconcile();

      final mediaRepo = MediaRepository(db);
      final uploadRepo = UploadRepository(db);
      final thumbs = ThumbnailService(db, paths, logger);
      final vault = SecureVault(FlutterSecureKeyStore());

      final creds = await vault.getTelegramApiCredentials();
      if (creds != null) {
        final dbKey = await vault.getOrCreateTdlibEncryptionKey();
        await gateway.configureAndInitialize(
          apiId: creds.apiId,
          apiHash: creds.apiHash,
          tdlibDirectory: paths.tdlibDir.path,
          databaseEncryptionKey: dbKey,
        );
      }

      if (yieldToApp) return true;
      final backupService = IntegrityAndBackupService(
        db,
        uploadRepo,
        paths,
        gateway,
        logger,
      );
      worker = TelegramUploadWorker(
        db,
        mediaRepo,
        uploadRepo,
        paths,
        gateway,
        logger,
        shouldYield: () => yieldToApp,
        canUpload: allowed,
        onAutoBackupThresholdReached: () async {
          await backupService.backupMetadataToTelegram();
        },
      );

      final mediaService = MediaService(
        mediaRepo,
        paths,
        ExifService(),
        thumbs,
      );

      deviceBackup = DeviceBackupService(
        db,
        mediaService,
        thumbs,
        PhotoManagerDeviceGalleryGateway(),
        network,
        logger,
        canContinue: allowed,
        onProcessUploads: () async {
          final stage = await gateway.getCurrentStage();
          if (stage != TelegramAuthStage.ready) return 0;
          return worker!.processPendingUploads();
        },
      );

      final settings = await deviceBackup.loadSettings();
      if (yieldToApp) return true;
      if (settings.enabled && settings.selectedAlbumIds.isNotEmpty) {
        await deviceBackup.syncSelectedFolders(maxNewItemsPerRun: 50);
      }
      return true;
    } catch (err, st) {
      logger.error('WorkManager', 'Background device backup failed', err, st);
      return false;
    } finally {
      try {
        await deviceBackup?.dispose();
        await worker?.dispose();
      } finally {
        try {
          await gateway.close();
        } finally {
          await db?.close();
        }
      }
    }
  });
}

class DeviceBackupScheduler {
  static bool _initialized = false;

  static Future<void> ensureInitialized() async {
    if (_initialized || !Platform.isAndroid) return;
    try {
      await Workmanager().initialize(infinityVaultWorkmanagerDispatcher);
      _initialized = true;
    } catch (_) {
      // Safe no-op in tests or unsupported environments.
    }
  }

  static Future<void> syncSchedule(DeviceBackupSettings settings) async {
    if (!Platform.isAndroid) return;
    await ensureInitialized();
    if (!_initialized) return;

    try {
      if (!settings.enabled || settings.selectedAlbumIds.isEmpty) {
        await Workmanager().cancelByUniqueName(kDeviceBackupUniqueTaskId);
        return;
      }

      await Workmanager().registerPeriodicTask(
        kDeviceBackupUniqueTaskId,
        kDeviceBackupPeriodicTaskName,
        frequency: const Duration(minutes: 15),
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
        constraints: Constraints(
          networkType: settings.wifiOnly
              ? NetworkType.unmetered
              : NetworkType.connected,
          requiresCharging: settings.chargingOnly,
          requiresBatteryNotLow: true,
        ),
      );
    } catch (_) {
      // Ignore plugin errors in tests/headless environments.
    }
  }
}
