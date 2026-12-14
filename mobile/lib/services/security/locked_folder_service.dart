import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:local_auth/local_auth.dart';

import '../../core/database/app_database.dart';
import '../../core/security/secure_vault.dart';

/// Google Photos–style Locked Folder service. Hides private media items from
/// the main timeline behind biometric authentication and/or a local PIN stored
/// as a SHA-256 hash inside [SecureKeyStore].
class LockedFolderService {
  LockedFolderService(
    this._db,
    this._keyStore, {
    LocalAuthentication? localAuth,
  }) : _localAuth = localAuth ?? LocalAuthentication();

  final AppDatabase _db;
  final SecureKeyStore _keyStore;
  final LocalAuthentication _localAuth;

  static const String lockedIdsKey = 'locked_folder_media_ids';
  static const String pinHashKey = 'locked_folder_pin_hash';

  final StreamController<Set<String>> _idsController =
      StreamController<Set<String>>.broadcast();

  Stream<Set<String>> get lockedIdsStream => _idsController.stream;

  Future<Set<String>> loadLockedIds() async {
    final raw = await _db.getSetting(lockedIdsKey);
    if (raw == null || raw.isEmpty) return <String>{};
    try {
      final decoded = jsonDecode(raw);
      if (decoded is List) {
        return decoded.whereType<String>().toSet();
      }
    } catch (_) {
      // Ignore malformed stored JSON.
    }
    return <String>{};
  }

  Future<void> _saveLockedIds(Set<String> ids) async {
    await _db.setSetting(lockedIdsKey, jsonEncode(ids.toList()));
    if (!_idsController.isClosed) {
      _idsController.add(Set<String>.unmodifiable(ids));
    }
  }

  Future<void> lockItems(Iterable<String> mediaIds) async {
    final current = await loadLockedIds();
    current.addAll(mediaIds);
    await _saveLockedIds(current);
  }

  Future<void> unlockItems(Iterable<String> mediaIds) async {
    final current = await loadLockedIds();
    current.removeAll(mediaIds);
    await _saveLockedIds(current);
  }

  Future<bool> hasPin() async {
    final hash = await _keyStore.read(pinHashKey);
    return hash != null && hash.isNotEmpty;
  }

  Future<void> setPin(String pin) async {
    final normalized = pin.trim();
    if (normalized.length < 4) {
      throw ArgumentError('PIN must be at least 4 digits.');
    }
    final digest = sha256
        .convert(utf8.encode('iv_lock:$normalized'))
        .toString();
    await _keyStore.write(pinHashKey, digest);
  }

  Future<bool> verifyPin(String pin) async {
    final stored = await _keyStore.read(pinHashKey);
    if (stored == null || stored.isEmpty) return false;
    final digest = sha256
        .convert(utf8.encode('iv_lock:${pin.trim()}'))
        .toString();
    return stored == digest;
  }

  Future<bool> canUseBiometrics() async {
    if (!Platform.isAndroid && !Platform.isIOS) return false;
    try {
      return await _localAuth.canCheckBiometrics ||
          await _localAuth.isDeviceSupported();
    } catch (_) {
      return false;
    }
  }

  Future<bool> authenticateWithBiometrics() async {
    if (!Platform.isAndroid && !Platform.isIOS) return false;
    try {
      return await _localAuth.authenticate(
        localizedReason: 'Unlock your InfinityVault Locked Folder',
        biometricOnly: false,
      );
    } catch (_) {
      return false;
    }
  }

  Future<void> dispose() async {
    await _idsController.close();
  }
}
