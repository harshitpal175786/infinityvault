import 'dart:io';
import 'dart:typed_data';

import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/database/repositories/album_repository.dart';
import 'package:infinityvault/core/database/repositories/media_repository.dart';
import 'package:infinityvault/core/database/repositories/people_repository.dart';
import 'package:infinityvault/core/database/repositories/tag_repository.dart';
import 'package:infinityvault/shared/models/media_filter.dart';
import 'package:path/path.dart' as p;
import 'package:sqlite3/sqlite3.dart' as raw_sqlite;

void main() {
  test(
    'migrates v1 SQLite database to v2 and persists across reopen',
    () async {
      final tempDir = await Directory.systemTemp.createTemp('iv_db_mig_');
      addTearDown(() async {
        if (tempDir.existsSync()) await tempDir.delete(recursive: true);
      });
      final dbFile = File(p.join(tempDir.path, 'vault.db'));

      // Seed a real v1 database matching Phase 1 schema.
      final v1 = raw_sqlite.sqlite3.open(dbFile.path);
      v1.execute('''
      CREATE TABLE app_settings (
        client_id TEXT NOT NULL DEFAULT 'owner',
        key TEXT NOT NULL,
        value TEXT,
        updated_at TEXT NOT NULL,
        PRIMARY KEY (client_id, key)
      );
      CREATE TABLE telegram_connections (
        client_id TEXT NOT NULL DEFAULT 'owner' PRIMARY KEY,
        encrypted_session TEXT NOT NULL,
        telegram_user_id INTEGER NOT NULL,
        display_name TEXT NOT NULL,
        username TEXT,
        connected_at TEXT NOT NULL
      );
      INSERT INTO app_settings (client_id, key, value, updated_at)
        VALUES ('owner', 'theme_mode', 'dark', '2026-12-01T00:00:00Z');
      INSERT INTO telegram_connections (client_id, encrypted_session, telegram_user_id, display_name, username, connected_at)
        VALUES ('owner', 'enc', 42, 'Alice', 'alice', '2026-12-01T00:00:00Z');
      PRAGMA user_version = 1;
    ''');
      v1.close();

      // Open with Drift v2 and insert a media row + interrupted job.
      final db1 = AppDatabase.openAt(dbFile);
      expect(await db1.getSetting(AppDatabase.themeModeKey), 'dark');
      final conn = await db1.watchTelegramConnection().first;
      expect(conn?.displayName, 'Alice');

      final mediaRepo = MediaRepository(db1);
      final created = await mediaRepo.createMedia(
        originalName: 'persisted.jpg',
        mediaType: 'photo',
        mimeType: 'image/jpeg',
        sizeBytes: 500,
        captureTime: '2026-12-02T10:00:00Z',
        captureSource: 'Original capture time',
        localPath: 'uploads/persisted.jpg',
      );
      await (db1.update(db1.uploadJobs)
            ..where((t) => t.mediaId.equals(created.id)))
          .write(const UploadJobsCompanion(status: Value('uploading')));
      await db1.close();

      // Reopen database and confirm persistence + interrupted job reset.
      final db2 = AppDatabase.openAt(dbFile);
      final reloaded = await MediaRepository(db2).getMedia(created.id);
      expect(reloaded, isNotNull);
      expect(reloaded!.originalName, 'persisted.jpg');

      final job = await (db2.select(
        db2.uploadJobs,
      )..where((t) => t.mediaId.equals(created.id))).getSingle();
      expect(job.status, 'queued');
      await db2.close();
    },
  );

  group('Albums, Tags, and People repositories', () {
    late AppDatabase db;
    late MediaRepository mediaRepo;
    late AlbumRepository albumRepo;
    late TagRepository tagRepo;
    late PeopleRepository peopleRepo;

    setUp(() {
      db = AppDatabase.inMemory();
      mediaRepo = MediaRepository(db);
      albumRepo = AlbumRepository(db);
      tagRepo = TagRepository(db);
      peopleRepo = PeopleRepository(db);
    });

    tearDown(() async {
      await db.close();
    });

    test('manages albums and tags without deleting underlying media', () async {
      final m1 = await mediaRepo.createMedia(
        originalName: 'a.jpg',
        mediaType: 'photo',
        mimeType: 'image/jpeg',
        sizeBytes: 100,
        captureTime: '2026-01-01T00:00:00Z',
        captureSource: 'Original capture time',
        localPath: 'uploads/a.jpg',
      );
      final m2 = await mediaRepo.createMedia(
        originalName: 'b.jpg',
        mediaType: 'photo',
        mimeType: 'image/jpeg',
        sizeBytes: 100,
        captureTime: '2026-01-02T00:00:00Z',
        captureSource: 'Original capture time',
        localPath: 'uploads/b.jpg',
      );

      final album = await albumRepo.createAlbum('Trip', description: 'Alps');
      expect(await albumRepo.addMedia(album.id, [m1.id, m2.id]), 2);

      var albums = await albumRepo.listAlbums();
      expect(albums.single.mediaCount, 2);
      expect(albums.single.coverMediaId, m2.id); // Newest item is cover.

      final albumItems = await mediaRepo.listMediaPage(
        MediaFilter(view: MediaLibraryView.album, albumId: album.id),
      );
      expect(albumItems.items, hasLength(2));

      expect(await albumRepo.removeMedia(album.id, [m2.id]), 1);
      albums = await albumRepo.listAlbums();
      expect(albums.single.mediaCount, 1);
      expect(await albumRepo.deleteAlbum(album.id), isTrue);
      expect(await mediaRepo.getMedia(m1.id), isNotNull);

      final tag = await tagRepo.createOrGetTag('nature');
      expect(await tagRepo.addTagToMedia(tag.id, [m1.id, m2.id]), 2);
      final tagged = await mediaRepo.listMediaPage(MediaFilter(tagId: tag.id));
      expect(tagged.items, hasLength(2));
    });

    test(
      'merges and deletes people transactionally preserving faces',
      () async {
        final m1 = await mediaRepo.createMedia(
          originalName: 'face.jpg',
          mediaType: 'photo',
          mimeType: 'image/jpeg',
          sizeBytes: 100,
          captureTime: '2026-01-01T00:00:00Z',
          captureSource: 'Original capture time',
          localPath: 'uploads/face.jpg',
        );

        final now = DateTime.now().toUtc().toIso8601String();
        await db
            .into(db.people)
            .insert(
              PeopleCompanion.insert(
                id: 'p1',
                name: const Value('Alice'),
                coverFaceId: const Value('f1'),
                faceCount: const Value(1),
                createdAt: now,
                updatedAt: now,
              ),
            );
        await db
            .into(db.people)
            .insert(
              PeopleCompanion.insert(
                id: 'p2',
                coverFaceId: const Value('f2'),
                faceCount: const Value(1),
                createdAt: now,
                updatedAt: now,
              ),
            );
        final embedding = Uint8List.fromList(List.filled(16, 0));
        await db
            .into(db.faces)
            .insert(
              FacesCompanion.insert(
                id: 'f1',
                mediaId: m1.id,
                personId: const Value('p1'),
                bboxX: 10,
                bboxY: 10,
                bboxW: 40,
                bboxH: 40,
                detScore: 0.99,
                embedding: embedding,
                embeddingDim: 4,
                createdAt: now,
              ),
            );
        await db
            .into(db.faces)
            .insert(
              FacesCompanion.insert(
                id: 'f2',
                mediaId: m1.id,
                personId: const Value('p2'),
                bboxX: 60,
                bboxY: 10,
                bboxW: 40,
                bboxH: 40,
                detScore: 0.95,
                embedding: embedding,
                embeddingDim: 4,
                createdAt: now,
              ),
            );

        expect(await peopleRepo.mergePeople('p2', 'p1'), 1);
        final remaining = await peopleRepo.listPeople();
        expect(remaining.single.id, 'p1');
        expect(remaining.single.faceCount, 2);

        expect(await peopleRepo.deletePerson('p1'), isTrue);
        final faces = await db.select(db.faces).get();
        expect(faces, hasLength(2));
        expect(faces.every((f) => f.personId == null), isTrue);
      },
    );
  });
}
