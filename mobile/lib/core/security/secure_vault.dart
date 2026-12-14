import 'dart:convert';
import 'dart:math';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../errors/app_exception.dart';

/// Abstraction over encrypted key-value storage so tests can run without
/// Android platform channels.
abstract interface class SecureKeyStore {
  Future<String?> read(String key);
  Future<void> write(String key, String value);
  Future<void> delete(String key);
  Future<void> deleteAll();
}

class FlutterSecureKeyStore implements SecureKeyStore {
  FlutterSecureKeyStore({FlutterSecureStorage? storage})
    : _storage = storage ?? const FlutterSecureStorage();

  final FlutterSecureStorage _storage;

  @override
  Future<String?> read(String key) => _storage.read(key: key);

  @override
  Future<void> write(String key, String value) =>
      _storage.write(key: key, value: value);

  @override
  Future<void> delete(String key) => _storage.delete(key: key);

  @override
  Future<void> deleteAll() => _storage.deleteAll();
}

/// In-memory key store for unit and widget tests.
class InMemorySecureKeyStore implements SecureKeyStore {
  final Map<String, String> _values = {};

  @override
  Future<String?> read(String key) async => _values[key];

  @override
  Future<void> write(String key, String value) async {
    _values[key] = value;
  }

  @override
  Future<void> delete(String key) async {
    _values.remove(key);
  }

  @override
  Future<void> deleteAll() async {
    _values.clear();
  }
}

/// Manages Telegram API credentials and sensitive session secrets using
/// Android Keystore-backed secure storage.
class SecureVault {
  SecureVault(this._store);

  final SecureKeyStore _store;

  static const String _apiIdKey = 'telegram_api_id';
  static const String _apiHashKey = 'telegram_api_hash';
  static const String _sessionKey = 'telegram_session_secret';
  static const String _tdlibKeyName = 'tdlib_db_encryption_key';

  Future<({int apiId, String apiHash})?> getTelegramApiCredentials() async {
    try {
      final rawId = await _store.read(_apiIdKey);
      final rawHash = await _store.read(_apiHashKey);
      if (rawId == null || rawHash == null) return null;
      final parsedId = int.tryParse(rawId.trim());
      if (parsedId == null || rawHash.trim().isEmpty) return null;
      return (apiId: parsedId, apiHash: rawHash.trim());
    } catch (error) {
      throw SecurityException(
        'Unable to read Telegram credentials.',
        cause: error,
      );
    }
  }

  Future<void> saveTelegramApiCredentials({
    required int apiId,
    required String apiHash,
  }) async {
    final trimmedHash = apiHash.trim();
    if (apiId <= 0 || trimmedHash.length < 16) {
      throw const SecurityException('Invalid Telegram API ID or API hash.');
    }
    try {
      await _store.write(_apiIdKey, apiId.toString());
      await _store.write(_apiHashKey, trimmedHash);
    } catch (error) {
      throw SecurityException(
        'Unable to store Telegram credentials.',
        cause: error,
      );
    }
  }

  Future<void> clearTelegramApiCredentials() async {
    await _store.delete(_apiIdKey);
    await _store.delete(_apiHashKey);
  }

  Future<String?> getTelegramSessionSecret() => _store.read(_sessionKey);

  Future<void> saveTelegramSessionSecret(String session) =>
      _store.write(_sessionKey, session);

  Future<void> clearTelegramSessionSecret() => _store.delete(_sessionKey);

  Future<bool> hasTelegramApiCredentials() async =>
      (await getTelegramApiCredentials()) != null;

  /// Returns a persistent Keystore-backed 32-byte key (base64) used to encrypt
  /// TDLib's local database directory on disk.
  Future<String> getOrCreateTdlibEncryptionKey() async {
    final existing = await _store.read(_tdlibKeyName);
    if (existing != null && existing.isNotEmpty) {
      return existing;
    }
    final rng = Random.secure();
    final bytes = List<int>.generate(32, (_) => rng.nextInt(256));
    final encoded = base64.encode(bytes);
    await _store.write(_tdlibKeyName, encoded);
    return encoded;
  }

  Future<void> clearTdlibEncryptionKey() => _store.delete(_tdlibKeyName);
}
