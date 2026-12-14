import 'package:drift/drift.dart';

import '../app_database.dart';

class PeopleRepository {
  PeopleRepository(this._db);

  final AppDatabase _db;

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
