/// Base exception type for embedded InfinityVault domain errors.
sealed class AppException implements Exception {
  const AppException(this.message, {this.cause});

  final String message;
  final Object? cause;

  @override
  String toString() => message;
}

final class DatabaseException extends AppException {
  const DatabaseException(super.message, {super.cause});
}

final class StorageException extends AppException {
  const StorageException(super.message, {super.cause});
}

final class SecurityException extends AppException {
  const SecurityException(super.message, {super.cause});
}

final class MediaException extends AppException {
  const MediaException(super.message, {super.cause});
}

final class TelegramException extends AppException {
  const TelegramException(super.message, {super.cause});
}
