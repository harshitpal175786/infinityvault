import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:infinityvault/core/database/app_database.dart';

void main() {
  late AppDatabase db;

  setUp(() {
    db = AppDatabase.inMemory();
  });

  tearDown(() async {
    await db.close();
  });

  test('initializes schema version 2 and reads/writes settings', () async {
    expect(db.schemaVersion, 2);
    expect(await db.getSetting(AppDatabase.themeModeKey), isNull);

    await db.setSetting(AppDatabase.themeModeKey, 'dark');
    expect(await db.getSetting(AppDatabase.themeModeKey), 'dark');

    await db.setSetting(AppDatabase.themeModeKey, 'light');
    expect(await db.getSetting(AppDatabase.themeModeKey), 'light');
  });

  test('watches telegram connection updates', () async {
    final stream = db.watchTelegramConnection();
    expect(await stream.first, isNull);

    await db
        .into(db.telegramConnections)
        .insert(
          TelegramConnectionsCompanion.insert(
            clientId: const Value(AppDatabase.ownerClientId),
            encryptedSession: 'encrypted-session-blob',
            telegramUserId: 123456789,
            displayName: 'Harshit',
            username: const Value('harshit'),
            connectedAt: '2026-12-05T18:00:00Z',
          ),
        );

    final updated = await stream.first;
    expect(updated, isNotNull);
    expect(updated!.displayName, 'Harshit');
    expect(updated.telegramUserId, 123456789);
  });
}
