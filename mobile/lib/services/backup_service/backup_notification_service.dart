import 'dart:io';

import 'package:flutter/services.dart';

/// Shows lightweight native Android progress notifications while large device
/// folder backup batches run in the foreground or during WorkManager sync.
class BackupNotificationService {
  static const MethodChannel _channel = MethodChannel(
    'dev.infinityvault/media_tools',
  );

  static Future<void> showProgress({
    required String title,
    required String body,
    int progress = 0,
    int max = 0,
    bool ongoing = true,
  }) async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('showBackupNotification', {
        'title': title,
        'body': body,
        'progress': progress,
        'max': max,
        'ongoing': ongoing,
      });
    } catch (_) {
      // Safe no-op in headless/test contexts.
    }
  }

  static Future<void> dismiss() async {
    if (!Platform.isAndroid) return;
    try {
      await _channel.invokeMethod<bool>('dismissBackupNotification');
    } catch (_) {
      // Safe no-op in headless/test contexts.
    }
  }
}
