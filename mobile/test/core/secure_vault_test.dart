import 'package:flutter_test/flutter_test.dart';
import 'package:infinityvault/core/errors/app_exception.dart';
import 'package:infinityvault/core/logging/app_logger.dart';
import 'package:infinityvault/core/security/secure_vault.dart';

void main() {
  group('SecureVault', () {
    late InMemorySecureKeyStore store;
    late SecureVault vault;

    setUp(() {
      store = InMemorySecureKeyStore();
      vault = SecureVault(store);
    });

    test('saves, reads, and clears Telegram API credentials', () async {
      expect(await vault.hasTelegramApiCredentials(), isFalse);

      await vault.saveTelegramApiCredentials(
        apiId: 123456,
        apiHash: '0123456789abcdef0123456789abcdef',
      );

      expect(await vault.hasTelegramApiCredentials(), isTrue);
      final creds = await vault.getTelegramApiCredentials();
      expect(creds, isNotNull);
      expect(creds!.apiId, 123456);
      expect(creds.apiHash, '0123456789abcdef0123456789abcdef');

      await vault.clearTelegramApiCredentials();
      expect(await vault.hasTelegramApiCredentials(), isFalse);
    });

    test('rejects invalid Telegram API credentials', () async {
      await expectLater(
        vault.saveTelegramApiCredentials(apiId: 0, apiHash: 'short'),
        throwsA(isA<SecurityException>()),
      );
    });
  });

  group('AppLogger', () {
    test('redacts secret patterns', () {
      final logger = AppLogger();
      final sanitized = logger.sanitize(
        'auth failed api_hash=secretvalue123 Bearer abcdef.12345.xyz',
      );
      expect(sanitized, isNot(contains('secretvalue123')));
      expect(sanitized, isNot(contains('abcdef.12345.xyz')));
      expect(sanitized, contains('[REDACTED]'));
    });
  });
}
