import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../app_database.dart';

class AlbumSummary {
  const AlbumSummary({
    required this.id,
    required this.clientId,
    required this.name,
    required this.description,
    required this.mediaCount,
    required this.coverMediaId,
  });

  final String id;
  final String clientId;
  final String name;
  final String description;
  final int mediaCount;
  final String? coverMediaId;
}

class AlbumRepository {
  AlbumRepository(this._db);

  final AppDatabase _db;
  static const _uuid = Uuid();

  Future<List<AlbumSummary>> listAlbums() async {
    final rows = await _db
        .customSelect(
          '''
      SELECT a.id, a.client_id, a.name, a.description,
             COUNT(m.id) AS media_count,
             (
               SELECT m2.id
               FROM album_media am2
               JOIN media_items m2 ON m2.id = am2.media_id
               WHERE am2.album_id = a.id AND ${AppDatabase.visible('m2')}
               ORDER BY m2.capture_time DESC
               LIMIT 1
             ) AS cover_media_id
      FROM albums a
      LEFT JOIN album_media am ON am.album_id = a.id
      LEFT JOIN media_items m ON m.id = am.media_id AND ${AppDatabase.visible('m')}
      WHERE a.client_id = ?
      GROUP BY a.id
      ORDER BY a.updated_at DESC, a.name ASC
      ''',
          variables: [Variable.withString(AppDatabase.ownerClientId)],
          readsFrom: {_db.albums, _db.albumMedia, _db.mediaItems},
        )
        .get();

    return rows
        .map(
          (r) => AlbumSummary(
            id: r.read<String>('id'),
            clientId: r.read<String>('client_id'),
            name: r.read<String>('name'),
            description: r.read<String>('description'),
            mediaCount: r.read<int>('media_count'),
            coverMediaId: r.readNullable<String>('cover_media_id'),
          ),
        )
        .toList();
  }

  Stream<List<AlbumSummary>> watchAlbums() {
    return _db
        .customSelect(
          'SELECT 1',
          readsFrom: {
            _db.albums,
            _db.albumMedia,
            _db.mediaItems,
            _db.appSettings,
          },
        )
        .watch()
        .asyncMap((_) => listAlbums());
  }

  Future<Album> createAlbum(String name, {String description = ''}) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Album name is required.');
    }
    final id = _uuid.v4();
    final now = DateTime.now().toUtc().toIso8601String();

    await _db.transaction(() async {
      await _db
          .into(_db.albums)
          .insert(
            AlbumsCompanion.insert(
              id: id,
              clientId: const Value(AppDatabase.ownerClientId),
              name: trimmed,
              description: Value(description.trim()),
              createdAt: now,
              updatedAt: now,
            ),
          );
      await _db.incrementBackupChangeCount();
    });

    return (_db.select(_db.albums)..where((t) => t.id.equals(id))).getSingle();
  }

  Future<Album?> updateAlbum(
    String id, {
    String? name,
    String? description,
  }) async {
    final existing =
        await (_db.select(_db.albums)..where(
              (t) =>
                  t.id.equals(id) &
                  t.clientId.equals(AppDatabase.ownerClientId),
            ))
            .getSingleOrNull();
    if (existing == null) return null;

    if (name != null && name.trim().isEmpty) {
      throw ArgumentError('Album name cannot be blank.');
    }

    final now = DateTime.now().toUtc().toIso8601String();
    await _db.transaction(() async {
      await (_db.update(_db.albums)..where((t) => t.id.equals(id))).write(
        AlbumsCompanion(
          name: name != null ? Value(name.trim()) : const Value.absent(),
          description: description != null
              ? Value(description.trim())
              : const Value.absent(),
          updatedAt: Value(now),
        ),
      );
      await _db.incrementBackupChangeCount();
    });

    return (_db.select(_db.albums)..where((t) => t.id.equals(id))).getSingle();
  }

  Future<bool> deleteAlbum(String id) async {
    final deleted = await _db.transaction(() async {
      final count =
          await (_db.delete(_db.albums)..where(
                (t) =>
                    t.id.equals(id) &
                    t.clientId.equals(AppDatabase.ownerClientId),
              ))
              .go();
      if (count > 0) {
        await _db.incrementBackupChangeCount();
      }
      return count;
    });
    return deleted > 0;
  }

  Future<int> addMedia(String albumId, List<String> mediaIds) async {
    final album =
        await (_db.select(_db.albums)..where(
              (t) =>
                  t.id.equals(albumId) &
                  t.clientId.equals(AppDatabase.ownerClientId),
            ))
            .getSingleOrNull();
    if (album == null) return -1;

    final now = DateTime.now().toUtc().toIso8601String();
    var added = 0;
    await _db.transaction(() async {
      for (final mediaId in mediaIds.toSet()) {
        final result = await _db
            .into(_db.albumMedia)
            .insert(
              AlbumMediaCompanion.insert(
                albumId: albumId,
                mediaId: mediaId,
                addedAt: now,
              ),
              mode: InsertMode.insertOrIgnore,
            );
        if (result > 0) added++;
      }
      if (added > 0) {
        await (_db.update(_db.albums)..where((t) => t.id.equals(albumId)))
            .write(AlbumsCompanion(updatedAt: Value(now)));
        await _db.incrementBackupChangeCount(added);
      }
    });
    return added;
  }

  Future<int> removeMedia(String albumId, List<String> mediaIds) async {
    final album =
        await (_db.select(_db.albums)..where(
              (t) =>
                  t.id.equals(albumId) &
                  t.clientId.equals(AppDatabase.ownerClientId),
            ))
            .getSingleOrNull();
    if (album == null) return -1;

    final removed = await _db.transaction(() async {
      final count =
          await (_db.delete(_db.albumMedia)..where(
                (t) => t.albumId.equals(albumId) & t.mediaId.isIn(mediaIds),
              ))
              .go();
      if (count > 0) {
        await _db.incrementBackupChangeCount(count);
      }
      return count;
    });
    return removed;
  }
}
