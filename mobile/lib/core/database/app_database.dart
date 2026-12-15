import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';

import 'tables.dart';

part 'app_database.g.dart';

@DriftDatabase(
  tables: [
    AppSettings,
    TelegramConnections,
    MediaItems,
    UploadJobs,
    ThumbnailJobs,
    Albums,
    AlbumMedia,
    Tags,
    MediaTags,
    People,
    Faces,
    FaceJobs,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.e, {this.recoverJobs = true});
  final bool recoverJobs;

  factory AppDatabase.openAt(File file, {bool recoverJobs = true}) {
    return AppDatabase(
      NativeDatabase.createInBackground(
        file,
        setup: (db) {
          db.execute('PRAGMA foreign_keys = ON;');
          db.execute('PRAGMA journal_mode = WAL;');
        },
      ),
      recoverJobs: recoverJobs,
    );
  }

  factory AppDatabase.inMemory() {
    return AppDatabase(
      NativeDatabase.memory(
        setup: (db) {
          db.execute('PRAGMA foreign_keys = ON;');
        },
      ),
    );
  }

  static const lockedIdsKey = 'locked_folder_media_ids';

  // Only pass fixed SQL aliases here. Exclude locked IDs before LIMIT, counts
  // and cover selection. SQLite materializes this uncorrelated list once.
  static String unlocked(String alias) =>
      '''
    $alias.id NOT IN (
      SELECT value FROM json_each((
        SELECT nullif(s.value, '') FROM app_settings s
        WHERE s.client_id = '$ownerClientId' AND s.key = '$lockedIdsKey'
      ))
    )
  ''';

  static String visible(String alias) =>
      '''
    $alias.client_id = '$ownerClientId' AND $alias.trashed_at IS NULL
    AND $alias.is_archived = 0 AND ${unlocked(alias)}
  ''';

  @override
  int get schemaVersion => 2;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) async {
      await m.createAll();
      await _createIndexes();
    },
    onUpgrade: (m, from, to) async {
      if (from < 2) {
        await m.createTable(mediaItems);
        await m.createTable(uploadJobs);
        await m.createTable(thumbnailJobs);
        await m.createTable(albums);
        await m.createTable(albumMedia);
        await m.createTable(tags);
        await m.createTable(mediaTags);
        await m.createTable(people);
        await m.createTable(faces);
        await m.createTable(faceJobs);
        await _createIndexes();
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON;');
      await customStatement(
        'CREATE INDEX IF NOT EXISTS media_items_size_order ON media_items(client_id, size_bytes DESC, id DESC)',
      );
      // Match both parts of the gallery cursor, including equal timestamps.
      await customStatement('''
        CREATE INDEX IF NOT EXISTS media_items_visible_timeline
        ON media_items(client_id, capture_time DESC, id DESC)
        WHERE is_archived = 0 AND trashed_at IS NULL
      ''');
      // Manual labels belong to whole media items and require no face records.
      await customStatement('''
        CREATE TABLE IF NOT EXISTS media_people (
          person_id TEXT NOT NULL REFERENCES people(id) ON DELETE CASCADE,
          media_id TEXT NOT NULL REFERENCES media_items(id) ON DELETE CASCADE,
          PRIMARY KEY(person_id, media_id)
        )
      ''');
      await customStatement(
        'CREATE INDEX IF NOT EXISTS media_people_media ON media_people(media_id)',
      );
      // Also open the existing standalone index on pre-UX 5 installations.
      await customStatement('''
        CREATE TABLE IF NOT EXISTS media_ocr_index (
          media_id TEXT PRIMARY KEY NOT NULL,
          ocr_text TEXT NOT NULL,
          updated_at TEXT NOT NULL
        )
      ''');
      await customStatement('''
        CREATE TRIGGER IF NOT EXISTS remove_media_ocr AFTER DELETE ON media_items
        BEGIN DELETE FROM media_ocr_index WHERE media_id = OLD.id; END
      ''');
      if (!details.wasCreated && recoverJobs) {
        await resetInterruptedJobs();
      }
    },
  );

  Future<void> _createIndexes() async {
    const statements = [
      'CREATE INDEX IF NOT EXISTS media_items_client_time ON media_items(client_id, capture_time DESC)',
      'CREATE INDEX IF NOT EXISTS media_items_client_state ON media_items(client_id, is_archived, trashed_at, is_favorite)',
      'CREATE INDEX IF NOT EXISTS media_items_client_checksum ON media_items(client_id, checksum)',
      'CREATE INDEX IF NOT EXISTS media_items_telegram_msg ON media_items(client_id, telegram_message_id)',
      'CREATE INDEX IF NOT EXISTS media_items_created_at ON media_items(client_id, created_at DESC)',
      'CREATE INDEX IF NOT EXISTS media_items_gps ON media_items(client_id, latitude, longitude)',
      'CREATE INDEX IF NOT EXISTS upload_jobs_status ON upload_jobs(status, updated_at)',
      'CREATE INDEX IF NOT EXISTS thumbnail_jobs_status ON thumbnail_jobs(status, updated_at)',
      'CREATE INDEX IF NOT EXISTS face_jobs_status ON face_jobs(status, updated_at)',
      'CREATE INDEX IF NOT EXISTS faces_client_media ON faces(client_id, media_id)',
      'CREATE INDEX IF NOT EXISTS faces_person ON faces(person_id)',
      'CREATE INDEX IF NOT EXISTS people_client ON people(client_id, face_count DESC)',
    ];
    for (final sql in statements) {
      await customStatement(sql);
    }
  }

  static const String ownerClientId = 'owner';
  static const String themeModeKey = 'theme_mode';
  static const String onboardingCompletedKey = 'onboarding_completed';
  static const String changesSinceBackupKey = 'changes_since_backup';
  static const String lastBackupAtKey = 'last_backup_at';
  static const int autoBackupThreshold = 25;

  Future<String?> getSetting(String key) async {
    final row =
        await (select(appSettings)..where(
              (t) => t.clientId.equals(ownerClientId) & t.key.equals(key),
            ))
            .getSingleOrNull();
    return row?.value;
  }

  Future<void> setSetting(String key, String? value) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await into(appSettings).insertOnConflictUpdate(
      AppSettingsCompanion.insert(
        clientId: const Value(ownerClientId),
        key: key,
        value: Value(value),
        updatedAt: now,
      ),
    );
  }

  Future<void> incrementBackupChangeCount([int delta = 1]) async {
    final current =
        int.tryParse(await getSetting(changesSinceBackupKey) ?? '0') ?? 0;
    await setSetting(changesSinceBackupKey, (current + delta).toString());
  }

  Stream<TelegramConnection?> watchTelegramConnection() {
    return (select(
      telegramConnections,
    )..where((t) => t.clientId.equals(ownerClientId))).watchSingleOrNull();
  }

  /// Resets background jobs that were mid-flight when the OS killed the app.
  Future<void> resetInterruptedJobs() async {
    final now = DateTime.now().toUtc().toIso8601String();
    await transaction(() async {
      await (update(
        uploadJobs,
      )..where((t) => t.status.equals('uploading'))).write(
        UploadJobsCompanion(
          status: const Value('queued'),
          updatedAt: Value(now),
        ),
      );
      await (update(
        mediaItems,
      )..where((t) => t.uploadStatus.equals('uploading'))).write(
        MediaItemsCompanion(
          uploadStatus: const Value('queued'),
          updatedAt: Value(now),
        ),
      );
      await (update(
        thumbnailJobs,
      )..where((t) => t.status.equals('running'))).write(
        ThumbnailJobsCompanion(
          status: const Value('queued'),
          updatedAt: Value(now),
        ),
      );
      await (update(
        mediaItems,
      )..where((t) => t.thumbState.equals('running'))).write(
        MediaItemsCompanion(
          thumbState: const Value('pending'),
          updatedAt: Value(now),
        ),
      );
      await (update(faceJobs)..where((t) => t.status.equals('running'))).write(
        FaceJobsCompanion(status: const Value('queued'), updatedAt: Value(now)),
      );
      await (update(
        mediaItems,
      )..where((t) => t.proxyState.equals('running'))).write(
        MediaItemsCompanion(
          proxyState: const Value('pending'),
          updatedAt: Value(now),
        ),
      );
    });
  }
}
