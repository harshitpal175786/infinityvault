import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../app_database.dart';

typedef PersonLabel = ({String id, String name, int count});

class PeopleRepository {
  PeopleRepository(this._db);

  final AppDatabase _db;

  Future<List<PersonLabel>> manualLabels() async {
    final rows = await _db.customSelect('''
      SELECT p.id, p.name, count(*) AS n FROM people p
      JOIN media_people mp ON p.id = mp.person_id
      JOIN media_items m ON m.id = mp.media_id
      WHERE p.client_id = m.client_id AND p.is_hidden = 0 AND trim(p.name) <> ''
        AND ${AppDatabase.visible('m')}
      GROUP BY p.id ORDER BY n DESC, p.name COLLATE NOCASE, p.id
    ''').get();
    return [
      for (final r in rows)
        (
          id: r.read<String>('id'),
          name: r.read<String>('name'),
          count: r.read<int>('n'),
        ),
    ];
  }

  Future<int> tagItems(List<String> ids, {String? personId, String? name}) =>
      _db.transaction(() async {
        final trimmed = name?.trim() ?? '';
        if (ids.isEmpty || (personId == null && trimmed.isEmpty)) return 0;
        final id = personId ?? const Uuid().v4();
        if (personId == null) {
          final now = DateTime.now().toUtc().toIso8601String();
          await _db
              .into(_db.people)
              .insert(
                PeopleCompanion.insert(
                  id: id,
                  name: Value(trimmed),
                  createdAt: now,
                  updatedAt: now,
                ),
              );
        }
        final n = await _db.customUpdate(
          '''
      INSERT OR IGNORE INTO media_people(person_id,media_id)
      SELECT p.id, m.id FROM people p JOIN media_items m ON m.client_id = p.client_id
      WHERE p.id = ? AND p.is_hidden = 0 AND ${AppDatabase.visible('m')}
        AND m.id IN (SELECT value FROM json_each(?))
    ''',
          variables: [
            Variable.withString(id),
            Variable.withString(jsonEncode(ids)),
          ],
          updates: {_db.people},
        );
        if (n == 0 && personId == null) {
          throw StateError('No visible items selected');
        }
        if (n > 0) await _db.incrementBackupChangeCount(n);
        return n;
      });

  Future<int> untagItems(String id, Iterable<String> mediaIds) =>
      _db.transaction(() async {
        final n = await _db.customUpdate(
          '''
      DELETE FROM media_people WHERE person_id = ? AND media_id IN (
        SELECT m.id FROM media_items m WHERE ${AppDatabase.visible('m')}
          AND m.id IN (SELECT value FROM json_each(?))
      )
    ''',
          variables: [
            Variable.withString(id),
            Variable.withString(jsonEncode(mediaIds.toList())),
          ],
          updates: {_db.people},
        );
        if (n > 0) await _db.incrementBackupChangeCount(n);
        return n;
      });

  Future<List<PeopleData>> listPeople({bool includeHidden = true}) {
    final query = _db.select(_db.people)
      ..where((t) {
        final owner = t.clientId.equals(AppDatabase.ownerClientId);
        return includeHidden ? owner : (owner & t.isHidden.equals(false));
      })
      ..orderBy([(t) => OrderingTerm.desc(t.faceCount)]);
    return query.get();
  }

  Stream<List<PeopleData>> watchPeople({bool includeHidden = true}) {
    final query = _db.select(_db.people)
      ..where((t) {
        final owner = t.clientId.equals(AppDatabase.ownerClientId);
        return includeHidden ? owner : (owner & t.isHidden.equals(false));
      })
      ..orderBy([(t) => OrderingTerm.desc(t.faceCount)]);
    return query.watch();
  }

  Future<PeopleData?> updatePerson(
    String id, {
    String? name,
    bool? isHidden,
  }) async {
    final existing =
        await (_db.select(_db.people)..where(
              (t) =>
                  t.id.equals(id) &
                  t.clientId.equals(AppDatabase.ownerClientId),
            ))
            .getSingleOrNull();
    if (existing == null) return null;

    final now = DateTime.now().toUtc().toIso8601String();
    final trimmedName = name?.trim();
    await (_db.update(_db.people)..where((t) => t.id.equals(id))).write(
      PeopleCompanion(
        name: name != null
            ? Value(trimmedName!.isEmpty ? null : trimmedName)
            : const Value.absent(),
        isHidden: isHidden != null ? Value(isHidden) : const Value.absent(),
        updatedAt: Value(now),
      ),
    );
    await _db.incrementBackupChangeCount();
    return (_db.select(_db.people)..where((t) => t.id.equals(id))).getSingle();
  }

  Future<bool> deletePerson(String id) async {
    final deleted =
        await (_db.delete(_db.people)..where(
              (t) =>
                  t.id.equals(id) &
                  t.clientId.equals(AppDatabase.ownerClientId),
            ))
            .go();
    return deleted > 0;
  }

  Future<int> mergePeople(String sourceId, String targetId) async {
    if (sourceId == targetId) {
      throw ArgumentError('Choose two different people to merge.');
    }

    return _db.transaction(() async {
      final source =
          await (_db.select(_db.people)..where(
                (t) =>
                    t.id.equals(sourceId) &
                    t.clientId.equals(AppDatabase.ownerClientId),
              ))
              .getSingleOrNull();
      final target =
          await (_db.select(_db.people)..where(
                (t) =>
                    t.id.equals(targetId) &
                    t.clientId.equals(AppDatabase.ownerClientId),
              ))
              .getSingleOrNull();
      if (source == null || target == null) return 0;

      await _db.customStatement(
        '''
        INSERT OR IGNORE INTO media_people(person_id,media_id)
        SELECT ?, media_id FROM media_people WHERE person_id = ?
      ''',
        [targetId, sourceId],
      );
      final moved =
          await (_db.update(_db.faces)
                ..where((t) => t.personId.equals(sourceId)))
              .write(FacesCompanion(personId: Value(targetId)));

      final totalFaces = await (_db.select(
        _db.faces,
      )..where((t) => t.personId.equals(targetId))).get();

      final now = DateTime.now().toUtc().toIso8601String();
      await (_db.update(_db.people)..where((t) => t.id.equals(targetId))).write(
        PeopleCompanion(
          faceCount: Value(totalFaces.length),
          coverFaceId: Value(target.coverFaceId ?? source.coverFaceId),
          updatedAt: Value(now),
        ),
      );
      await (_db.delete(_db.people)..where((t) => t.id.equals(sourceId))).go();
      return moved;
    });
  }
}
