import 'dart:io';

import 'package:flutter/foundation.dart' show ValueListenable;

enum TelegramAuthStage {
  unconfigured,
  waitPhoneNumber,
  waitCode,
  waitPassword,
  ready,
  loggingOut,
  error,
}

class TelegramUserProfile {
  const TelegramUserProfile({
    required this.userId,
    required this.displayName,
    this.username,
    this.phoneNumber,
  });

  final int userId;
  final String displayName;
  final String? username;
  final String? phoneNumber;
}

class TelegramAuthResult {
  const TelegramAuthResult({
    required this.stage,
    this.userProfile,
    this.passwordHint,
    this.errorMessage,
  });

  final TelegramAuthStage stage;
  final TelegramUserProfile? userProfile;
  final String? passwordHint;
  final String? errorMessage;
}

class TelegramUploadResult {
  const TelegramUploadResult({
    required this.messageId,
    required this.sizeBytes,
  });

  final int messageId;
  final int sizeBytes;
}

class TelegramThumbnailFetchResult {
  const TelegramThumbnailFetchResult({
    this.thumbFile,
    this.sourceOriginalFile,
    this.wroteMicro = false,
  });

  final File? thumbFile;
  final File? sourceOriginalFile;
  final bool wroteMicro;

  bool get hasAnyResult =>
      thumbFile != null || sourceOriginalFile != null || wroteMicro;
}

class TelegramSavedMessage {
  const TelegramSavedMessage({
    required this.messageId,
    required this.dateUtc,
    required this.mediaType,
    required this.fileId,
    required this.fileName,
    required this.mimeType,
    required this.sizeBytes,
    this.width,
    this.height,
    this.duration,
    required this.caption,
  });

  final int messageId;
  final DateTime dateUtc;

  /// 'photo' | 'video' | 'document'
  final String mediaType;
  final int fileId;
  final String fileName;
  final String mimeType;
  final int sizeBytes;
  final int? width;
  final int? height;
  final double? duration;
  final String caption;
}

/// Active photos can promote a speculative download without restarting it.
typedef TelegramDownloadPriority = ValueListenable<int>;

typedef TelegramProgressCallback = void Function(
  int processedBytes,
  int totalBytes,
);

class TelegramGatewayException implements Exception {
  const TelegramGatewayException(
    this.message, {
    this.code = 0,
    this.isAuthExpired = false,
    this.isNetworkError = false,
    this.cause,
  });

  final String message;
  final int code;
  final bool isAuthExpired;
  final bool isNetworkError;
  final Object? cause;

  @override
  String toString() => 'TelegramGatewayException($code): $message';
}

final RegExp _e164Regex = RegExp(r'^\+[1-9]\d{6,14}$');

/// Normalizes and validates an E.164 international phone number.
/// Matches backend validation rules (+[country][subscriber], 7-15 digits).
String normalizeE164Phone(String raw) {
  final stripped = raw.replaceAll(RegExp(r'[\s\-\(\)]+'), '').trim();
  if (stripped.isEmpty) {
    throw const TelegramGatewayException(
      'Enter your Telegram phone number in international format, e.g. +919876543210.',
      code: 400,
    );
  }
  final normalized = stripped.startsWith('+') ? stripped : '+$stripped';
  if (!_e164Regex.hasMatch(normalized)) {
    throw const TelegramGatewayException(
      'Phone number must be in E.164 international format, e.g. +919876543210.',
      code: 400,
    );
  }
  return normalized;
}
