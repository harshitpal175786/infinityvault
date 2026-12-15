import 'package:drift/drift.dart';

import '../../../shared/models/media_filter.dart';
import '../app_database.dart';
import 'album_repository.dart';

typedef PlaceGroup = ({
  PlaceCell cell,
  double latitude,
  double longitude,
  int count,
});
typedef MonthGroup = ({String month, int count});
typedef FileTotals = ({int count, int bytes});

class TripGroup {
  const TripGroup(this.first, this.last, this.count);
  // Civil days represented at UTC midnight to compare across DST boundaries.
  final DateTime first;
  final DateTime last;
  final int count;

  MediaFilter get filter => MediaFilter(
    dateFrom: DateTime(
      first.year,
      first.month,
      first.day,
    ).toUtc().toIso8601String(),
    before: DateTime(
      last.year,
      last.month,
      last.day + 1,
    ).toUtc().toIso8601String(),
  );
}

class OrganizationRepository {
  OrganizationRepository(this.db);
  final AppDatabase db;

  Future<List<PlaceGroup>> places(int columns) async {
    if (columns < 2 || columns > 16384 || columns.isOdd) {
      throw ArgumentError.value(columns, 'columns');
    }
    final rows = await db.customSelect('''
      SELECT ${PlaceCell.column(columns)} AS gx, ${PlaceCell.row(columns)} AS gy,
        avg(latitude) AS lat, avg(longitude) AS lon, count(*) AS n
      FROM media_items m
      WHERE ${AppDatabase.visible('m')} AND ${PlaceCell.valid}
      GROUP BY gx, gy ORDER BY n DESC, gx, gy
    ''').get();
    return [
      for (final r in rows)
        (
          cell: PlaceCell(columns, r.read<int>('gx'), r.read<int>('gy')),
          latitude: r.read<double>('lat'),
          longitude: r.read<double>('lon'),
          count: r.read<int>('n'),
        ),
    ];
  }

  Future<List<MonthGroup>> months() async {
    final rows = await db.customSelect('''
      SELECT strftime('%Y-%m', capture_time, 'localtime') AS ym, count(*) AS n
      FROM media_items m WHERE ${AppDatabase.visible('m')}
      GROUP BY ym HAVING ym IS NOT NULL ORDER BY ym DESC
    ''').get();
    return [
      for (final r in rows)
        (month: r.read<String>('ym'), count: r.read<int>('n')),
    ];
  }

  /// Consecutive local dates are a suggestion, not evidence of travel.
  Future<List<TripGroup>> trips() async {
    final rows = await db.customSelect('''
      SELECT date(capture_time, 'localtime') AS day, count(*) AS n
      FROM media_items m WHERE ${AppDatabase.visible('m')}
      GROUP BY day HAVING day IS NOT NULL ORDER BY day
    ''').get();
    final result = <TripGroup>[];
    DateTime? first;
    DateTime? last;
    var count = 0;
    void finish() {
      if (first != null && first != last) {
        result.add(TripGroup(first!, last!, count));
      }
    }

    for (final row in rows) {
      final day = DateTime.parse('${row.read<String>('day')}T00:00:00Z');
      if (last == null ||
          day.difference(last).inDays != 1 ||
          day.difference(first!).inDays >= 14) {
        finish();
        first = day;
        count = 0;
      }
      last = day;
      count += row.read<int>('n');
    }
    finish();
    return result.reversed.toList();
  }

  Future<Album> saveTrip(TripGroup trip, String name) =>
      db.transaction(() async {
        final filter = trip.filter;
        final album = await AlbumRepository(db).createAlbum(name);
        final inserted = await db.customUpdate(
          '''
      INSERT INTO album_media(album_id, media_id, added_at)
      SELECT ?, m.id, ? FROM media_items m WHERE ${AppDatabase.visible('m')}
      AND capture_time >= ? AND capture_time < ?
    ''',
          variables: [
            Variable.withString(album.id),
            Variable.withString(album.createdAt),
            Variable.withString(filter.dateFrom!),
            Variable.withString(filter.before!),
          ],
          updates: {db.albumMedia},
        );
        if (inserted == 0) throw StateError('No visible items remain');
        return album;
      });

  Future<FileTotals> fileTotals(int minimum) async {
    final row = await db
        .customSelect(
          '''
      SELECT count(*) AS n, coalesce(sum(size_bytes),0) AS bytes FROM media_items m
      WHERE ${AppDatabase.visible('m')} AND size_bytes >= ?
    ''',
          variables: [Variable.withInt(minimum)],
        )
        .getSingle();
    return (count: row.read<int>('n'), bytes: row.read<int>('bytes'));
  }

  /// One preferred item per day, with the library-wide visibility filter
  /// applied before ranking so a hidden favorite cannot hide the whole day.
  Future<List<MediaItem>> monthHighlights(String month) async {
    final rows = await db
        .customSelect(
          '''
      WITH ranked AS (
        SELECT m.id, row_number() OVER (
          PARTITION BY date(capture_time, 'localtime')
          ORDER BY is_favorite DESC, capture_time DESC, m.id DESC
        ) AS rn FROM media_items m WHERE ${AppDatabase.visible('m')}
          AND strftime('%Y-%m', capture_time, 'localtime') = ?
      )
      SELECT m.* FROM ranked JOIN media_items m ON m.id = ranked.id
      WHERE ranked.rn = 1 ORDER BY m.capture_time DESC, m.id DESC
    ''',
          variables: [Variable.withString(month)],
        )
        .get();
    return rows.map((r) => db.mediaItems.map(r.data)).toList();
  }
}
