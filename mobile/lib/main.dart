import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'app/app.dart';
import 'core/logging/app_logger.dart';

void main() {
  final logger = AppLogger();

  ErrorWidget.builder = (FlutterErrorDetails details) {
    logger.error(
      'UI',
      'Widget build failure',
      details.exception,
      details.stack,
    );
    return Material(
      child: Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Text(
            'Something went wrong rendering this screen.\n${logger.sanitize(details.exceptionAsString())}',
            textAlign: TextAlign.center,
          ),
        ),
      ),
    );
  };

  FlutterError.onError = (FlutterErrorDetails details) {
    logger.error(
      'Flutter',
      details.exceptionAsString(),
      details.exception,
      details.stack,
    );
  };

  runZonedGuarded(
    () {
      WidgetsFlutterBinding.ensureInitialized();
      PaintingBinding.instance.imageCache
        ..maximumSizeBytes = 64 * 1024 * 1024
        ..maximumSize = 300;
      runApp(ProviderScope(child: const InfinityVaultApp()));
    },
    (error, stackTrace) {
      logger.error('Zone', 'Uncaught async error', error, stackTrace);
    },
  );
}
