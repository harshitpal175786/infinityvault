import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../app_database.dart';

class TagSummary {
  const TagSummary({
    required this.id,
    required this.clientId,
    required this.name,
    required this.mediaCount,
  });

  final String id;
  final String clientId;
  final String name;
  final int mediaCount;
}

class TagRepository {
  TagRepository(this._db);

  final AppDatabase _db;
  static const _uuid = Uuid();

  Future<List<TagSummary>> listTags() async {
    final rows = await _db
        .customSelect(
          '''
      SELECT t.id, t.client_id, t.name, COUNT(m.id) AS media_count
      FROM tags t
      LEFT JOIN media_tags mt ON mt.tag_id = t.id
      LEFT JOIN media_items m ON m.id = mt.media_id AND ${AppDatabase.visible('m')}
      WHERE t.client_id = ?
      GROUP BY t.id
      ORDER BY t.name ASC
      ''',
          variables: [Variable.withString(AppDatabase.ownerClientId)],
          readsFrom: {_db.tags, _db.mediaTags, _db.mediaItems},
        )
        .get();

    return rows
        .map(
          (r) => TagSummary(
            id: r.read<String>('id'),
            clientId: r.read<String>('client_id'),
            name: r.read<String>('name'),
            mediaCount: r.read<int>('media_count'),
          ),
        )
        .toList();
  }

  Stream<List<TagSummary>> watchTags() {
    return _db
        .customSelect(
          'SELECT 1',
          readsFrom: {_db.tags, _db.mediaTags, _db.mediaItems, _db.appSettings},
        )
        .watch()
        .asyncMap((_) => listTags());
  }

  Future<Tag> createOrGetTag(String name) async {
    final trimmed = name.trim();
    if (trimmed.isEmpty) {
      throw ArgumentError('Tag name is required.');
    }
    final existing =
        await (_db.select(_db.tags)..where(
              (t) =>
                  t.clientId.equals(AppDatabase.ownerClientId) &
                  t.name.equals(trimmed),
            ))
            .getSingleOrNull();
    if (existing != null) return existing;

    final id = _uuid.v4();
    final now = DateTime.now().toUtc().toIso8601String();
    await _db
        .into(_db.tags)
        .insert(
          TagsCompanion.insert(
            id: id,
            clientId: const Value(AppDatabase.ownerClientId),
            name: trimmed,
            createdAt: now,
          ),
        );
    await _db.incrementBackupChangeCount();
    return (_db.select(_db.tags)..where((t) => t.id.equals(id))).getSingle();
  }

  Future<int> addTagToMedia(String tagId, List<String> mediaIds) async {
    final tag =
        await (_db.select(_db.tags)..where(
              (t) =>
                  t.id.equals(tagId) &
                  t.clientId.equals(AppDatabase.ownerClientId),
            ))
            .getSingleOrNull();
    if (tag == null) return -1;

    final now = DateTime.now().toUtc().toIso8601String();
    var added = 0;
    await _db.transaction(() async {
      for (final mediaId in mediaIds.toSet()) {
        final result = await _db
            .into(_db.mediaTags)
            .insert(
              MediaTagsCompanion.insert(
                mediaId: mediaId,
                tagId: tagId,
                addedAt: now,
              ),
              mode: InsertMode.insertOrIgnore,
            );
        if (result > 0) added++;
      }
      if (added > 0) {
        await _db.incrementBackupChangeCount(added);
      }
    });
    return added;
  }
}
