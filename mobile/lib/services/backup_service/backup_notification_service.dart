import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../core/database/app_database.dart';
import '../../core/database/repositories/upload_repository.dart';
import '../telegram_service/telegram_upload_worker.dart';
import 'device_backup_service.dart';

const _channel = MethodChannel('dev.infinityvault/backup');
const pauseKey = 'backup_paused';

/// The Android activity supplies live constraints for the foreground queue.
/// WorkManager enforces its own network and charging constraints in its isolate.
Future<String?> backupBlock(AppDatabase db, {bool scan = false}) async {
  if (await db.getSetting(pauseKey) == 'true') return 'Paused';
  if (!Platform.isAndroid) return null;
  final wifi = await db.getSetting(DeviceBackupService.wifiOnlyKey);
  final charging = await db.getSetting(DeviceBackupService.chargingOnlyKey);
  try {
    final reason = await _channel.invokeMethod<String>('conditions', {
      'wifi': wifi == 'true' || (wifi == null && scan),
      'charging': charging == 'true',
    });
    return reason == '' ? null : reason ?? 'Checking connection';
  } on Exception {
    return 'Waiting for Android connection status';
  }
}

class BackupSession {
  BackupSession(this.db, this.repo, this.folders, this.worker) {
    if (Platform.isAndroid) {
      _channel.setMethodCallHandler((call) async {
        switch (call.method) {
          case 'pause':
            await pause();
          case 'resume':
            await run(scan: _lastScan, fromNotification: true);
          default:
            throw MissingPluginException();
        }
      });
    }
  }

  final AppDatabase db;
  final UploadRepository repo;
  final DeviceBackupService folders;
  final TelegramUploadWorker worker;
  bool _lastScan = false;
  Future<DeviceBackupSummary>? _active;
  bool get active => _active != null;

  Future<bool> resumeScan() async =>
      await db.getSetting('backup_resume_scan') == 'true';
  Future<void> pause() async {
    _lastScan = folders.isSyncing || (active && _lastScan);
    folders.cancelSync();
    await db.transaction(() async {
      await db.setSetting(pauseKey, 'true');
      await db.setSetting('backup_resume_scan', _lastScan.toString());
    });
  }

  Future<DeviceBackupSummary> run({
    required bool scan,
    bool retry = false,
    bool fromNotification = false,
  }) {
    if (_active != null) return _active!;
    _lastScan = scan;
    return _active = _run(
      scan,
      retry,
      fromNotification,
    ).whenComplete(() => _active = null);
  }

  Future<DeviceBackupSummary> _run(
    bool scan,
    bool retry,
    bool fromNotification,
  ) async {
    Timer? timer;
    var updating = false;
    var started = fromNotification;
    var done = false;
    var paused = false;
    var initial = -1;
    Future<void> publish() async {
      if (updating || done) return;
      updating = true;
      try {
        final q = await repo.getQueueSnapshot();
        if (done) return;
        if (initial < 0) initial = q.backedUp;
        final completed = (q.backedUp - initial).clamp(0, q.backedUp);
        final left = q.queued + q.uploading;
        final status = q.uploading > 0
            ? 'Uploading'
            : folders.isSyncing
            ? 'Scanning'
            : 'Backup';
        await _channel.invokeMethod<void>('update', {
          'text': '$status · $left remaining · ${q.failed} failed',
          'done': completed,
          'total': completed + left,
        });
      } on Exception {
        // A notification update must never restart an in-flight upload.
      } finally {
        updating = false;
      }
    }

    try {
      if (Platform.isAndroid && !fromNotification) {
        if (await Permission.notification.isDenied) {
          await Permission.notification.request();
        }
        started = await _channel.invokeMethod<bool>('start') == true;
        if (!started) throw StateError('Could not start foreground backup.');
      }
      await db.setSetting(pauseKey, 'false');
      final reason = await backupBlock(db, scan: scan);
      if (reason != null) throw StateError(reason);
      if (retry && !worker.isProcessing) {
        await repo.ensureUploadJobsForUnbackedUpMedia(includeFailed: true);
      }
      if (started) {
        await publish();
        timer = Timer.periodic(
          const Duration(seconds: 2),
          (_) => unawaited(publish()),
        );
      }
      if (scan) {
        if (await db.getSetting(pauseKey) == 'true') throw StateError('Paused');
        return await folders.syncSelectedFolders();
      }
      final count = await worker.processPendingUploads();
      return DeviceBackupSummary(
        scannedCount: 0,
        importedCount: 0,
        duplicateCount: 0,
        failedCount: (await repo.getQueueSnapshot()).failed,
        uploadedCount: count,
      );
    } finally {
      done = true;
      timer?.cancel();
      if (started) {
        try {
          paused = await db.getSetting(pauseKey) == 'true';
        } finally {
          await _channel.invokeMethod<void>('finish', {'paused': paused});
        }
      }
    }
  }

  void dispose() {
    if (Platform.isAndroid) _channel.setMethodCallHandler(null);
  }
}
