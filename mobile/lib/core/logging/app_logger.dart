import 'dart:developer' as developer;

import 'package:flutter/foundation.dart';

enum LogLevel { debug, info, warning, error }

/// Structured application logger that redacts secret values automatically.
class AppLogger {
  AppLogger({this.minimumLevel = LogLevel.info});

  final LogLevel minimumLevel;

  static final List<RegExp> _secretPatterns = [
    RegExp(
      r'(api_hash|session|access_token|password|code)\s*[:=]\s*\S+',
      caseSensitive: false,
    ),
    RegExp(r'Bearer\s+[A-Za-z0-9\-._~+/]+=*', caseSensitive: false),
  ];

  void debug(String tag, String message) => _log(LogLevel.debug, tag, message);

  void info(String tag, String message) => _log(LogLevel.info, tag, message);

  void warning(String tag, String message, [Object? error]) =>
      _log(LogLevel.warning, tag, message, error);

  void error(
    String tag,
    String message, [
    Object? error,
    StackTrace? stackTrace,
  ]) => _log(LogLevel.error, tag, message, error, stackTrace);

  String sanitize(String input) {
    var output = input;
    for (final pattern in _secretPatterns) {
      output = output.replaceAllMapped(pattern, (match) {
        final group1 = match.groupCount >= 1 ? match.group(1) : null;
        return group1 != null ? '$group1=[REDACTED]' : '[REDACTED]';
      });
    }
    return output;
  }

  void _log(
    LogLevel level,
    String tag,
    String message, [
    Object? error,
    StackTrace? stackTrace,
  ]) {
    if (level.index < minimumLevel.index) return;
    final cleanMessage = sanitize(message);
    final cleanError = error != null ? sanitize(error.toString()) : null;
    final body = cleanError == null
        ? cleanMessage
        : '$cleanMessage | error=$cleanError';
    if (kDebugMode) {
      debugPrint('[InfinityVault.$tag] $body');
    }
    developer.log(
      body,
      name: 'InfinityVault.$tag',
      level: switch (level) {
        LogLevel.debug => 500,
        LogLevel.info => 800,
        LogLevel.warning => 900,
        LogLevel.error => 1000,
      },
      stackTrace: stackTrace,
    );
  }
}
