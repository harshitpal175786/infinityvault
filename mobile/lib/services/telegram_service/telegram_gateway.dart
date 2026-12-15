import 'dart:io';
import 'dart:typed_data';

import 'telegram_models.dart';

/// Platform-agnostic contract for Telegram Saved Messages authentication,
/// uploads, downloads, integrity probing, and history scanning.
abstract interface class TelegramGateway {
  Future<TelegramAuthStage> getCurrentStage();

  Future<TelegramUserProfile?> getConnectedUser();

  Future<void> configureAndInitialize({
    required int apiId,
    required String apiHash,
    required String tdlibDirectory,
    required String databaseEncryptionKey,
  });

  Future<TelegramAuthResult> requestCode(String phoneNumber);

  Future<TelegramAuthResult> verifyCode(String code);

  Future<TelegramAuthResult> verifyPassword(String password);

  Future<void> disconnect();

  Future<TelegramUploadResult> uploadToSavedMessages({
    required File file,
    required String fileName,
    required String caption,
    TelegramProgressCallback? onProgress,
  });

  Future<File> downloadMediaFromSavedMessages({
    required int messageId,
    required File destinationFile,
    TelegramDownloadPriority? priority,
    TelegramProgressCallback? onProgress,
  });

  /// Downloads the smallest available Telegram thumbnail (or image fallback)
  /// for grid display without pulling multi-megabyte originals or videos.
  Future<TelegramThumbnailFetchResult> downloadThumbnailFromSavedMessages({
    required int messageId,
    required File destinationThumbFile,
    File? destinationMicroFile,
    File? fallbackOriginalFile,
    int maxFallbackDownloadBytes = 20 * 1024 * 1024,
  });

  Future<Map<int, bool>> checkMessagesExist(List<int> messageIds);

  Future<void> deleteSavedMessages(List<int> messageIds);

  Future<List<TelegramSavedMessage>> iterSavedMessages({int limit = 200});
}

/// Optional capability. Gateways without range support use the original file.
abstract interface class TelegramVideoGateway {
  Future<TelegramVideoSource> openVideo(int messageId);
}

class TelegramVideoSource {
  const TelegramVideoSource(this.length, this.read);
  final int length;
  final Future<Uint8List> Function(int offset, int count) read;
}

/// Only gateways able to prove a specific Saved Messages original can release space.
abstract interface class TelegramOriginalVerifier {
  Future<bool> verifyOriginal({
    required int accountId,
    required int messageId,
    required String vaultId,
    required String checksum,
    required int size,
  });
}
