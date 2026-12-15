import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../../../shared/models/media_filter.dart';
import '../../errors/app_exception.dart';
import '../app_database.dart';

class DuplicateGroupSummary {
  const DuplicateGroupSummary({
    required this.checksum,
    required this.count,
    required this.totalBytes,
    required this.items,
  });

  final String checksum;
  final int count;
  final int totalBytes;
  final List<MediaItem> items;
}

class CameraOptionSummary {
  const CameraOptionSummary({required this.label, required this.count});

  final String label;
  final int count;
}

class TimelineDateBucket {
  const TimelineDateBucket({required this.yearMonth, required this.count});

  /// Format: `YYYY-MM`
  final String yearMonth;
  final int count;

  DateTime? get monthStart {
    final parts = yearMonth.split('-');
    if (parts.length != 2) return null;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (y == null || m == null || m < 1 || m > 12) return null;
    return DateTime.utc(y, m, 1);
  }
}

class LargeFilesSummary {
  const LargeFilesSummary({
    required this.totalBytes,
    required this.minBytes,
    required this.items,
  });

  final int totalBytes;
  final int minBytes;
  final List<MediaItem> items;
}

class LocationGapsSummary {
  const LocationGapsSummary({
    required this.totalPhotos,
    required this.withLocation,
    required this.withoutLocation,
  });

  final int totalPhotos;
  final int withLocation;
  final int withoutLocation;
}

class MediaRepository {
  MediaRepository(this._db);

  final AppDatabase _db;
  static const _uuid = Uuid();
  static const int defaultPageSize = 200;

  Future<MediaItem?> getMedia(String id) {
    return (_db.select(_db.mediaItems)..where(
          (t) => t.id.equals(id) & t.clientId.equals(AppDatabase.ownerClientId),
        ))
        .getSingleOrNull();
  }

  Future<bool> isVisible(String id) async {
    final row = await _db
        .customSelect(
          'SELECT 1 FROM media_items m WHERE m.id = ? AND ${AppDatabase.visible("m")}',
          variables: [Variable.withString(id)],
        )
        .getSingleOrNull();
    return row != null;
  }

  Future<MediaItem?> findByChecksum(String checksum) {
    return (_db.select(_db.mediaItems)
          ..where(
            (t) =>
                t.clientId.equals(AppDatabase.ownerClientId) &
                t.checksum.equals(checksum) &
                t.trashedAt.isNull(),
          )
          ..limit(1))
        .getSingleOrNull();
  }

  Future<void> setVideoProxyState(String id, String state) async {
    await (_db.update(_db.mediaItems)
          ..where((t) => t.id.equals(id) & t.mediaType.equals('video')))
        .write(MediaItemsCompanion(proxyState: Value(state)));
  }

  Future<MediaItem> createMedia({
    required String originalName,
    required String mediaType,
    required String mimeType,
    required int sizeBytes,
    required String captureTime,
    required String captureSource,
    required String localPath,
    String? checksum,
    int? width,
    int? height,
    double? duration,
    double? latitude,
    double? longitude,
    String? cameraMake,
    String? cameraModel,
    String? lensModel,
    String? folderPath,
    String description = '',
  }) async {
    if (mediaType != 'photo' && mediaType != 'video') {
      throw const MediaException('Only photos and videos can be added.');
    }
    if (DateTime.tryParse(captureTime) == null) {
      throw const MediaException('The capture time is not valid.');
    }

    final id = _uuid.v4();
    final now = DateTime.now().toUtc().toIso8601String();

    await _db.transaction(() async {
      await _db
          .into(_db.mediaItems)
          .insert(
            MediaItemsCompanion.insert(
              id: id,
              clientId: const Value(AppDatabase.ownerClientId),
              originalName: originalName,
              mediaType: mediaType,
              mimeType: mimeType,
              sizeBytes: sizeBytes,
              captureTime: captureTime,
              captureSource: captureSource,
              width: Value(width),
              height: Value(height),
              duration: Value(duration),
              localPath: localPath,
              checksum: Value(checksum),
              uploadStatus: 'queued',
              description: Value(description),
              folderPath: Value(folderPath),
              latitude: Value(latitude),
              longitude: Value(longitude),
              cameraMake: Value(cameraMake),
              cameraModel: Value(cameraModel),
              lensModel: Value(lensModel),
              fileState: const Value('present'),
              thumbState: const Value('pending'),
              proxyState: Value(mediaType == 'video' ? 'pending' : 'ready'),
              createdAt: now,
              updatedAt: now,
            ),
          );

      await _db
          .into(_db.uploadJobs)
          .insert(
            UploadJobsCompanion.insert(
              id: _uuid.v4(),
              mediaId: id,
              status: 'queued',
              createdAt: now,
              updatedAt: now,
            ),
          );

      await _db
          .into(_db.thumbnailJobs)
          .insert(
            ThumbnailJobsCompanion.insert(
              id: _uuid.v4(),
              mediaId: id,
              status: const Value('queued'),
              createdAt: now,
              updatedAt: now,
            ),
          );

      await _db.incrementBackupChangeCount();
    });

    final created = await getMedia(id);
    if (created == null) {
      throw const DatabaseException('Failed to read created media record.');
    }
    return created;
  }

  /// One transaction and one Drift invalidation for a whole grid selection.
  Future<int> updateSelection(
    Iterable<String> ids, {
    bool? favorite,
    bool? archived,
    bool? trashed,
  }) async {
    if (favorite == null && archived == null && trashed == null) return 0;
    final selected = ids.toSet().toList();
    final now = DateTime.now().toUtc().toIso8601String();
    final changes = MediaItemsCompanion(
      isFavorite: favorite == null ? const Value.absent() : Value(favorite),
      isArchived: archived == null ? const Value.absent() : Value(archived),
      trashedAt: trashed == null
          ? const Value.absent()
          : Value(trashed ? now : null),
      updatedAt: Value(now),
    );
    return _db.transaction(() async {
      var affected = 0;
      // Leave room for the update values on SQLite builds with 999 variables.
      for (var i = 0; i < selected.length; i += 500) {
        final chunk = selected.skip(i).take(500);
        affected +=
            await (_db.update(_db.mediaItems)..where(
                  (t) =>
                      t.clientId.equals(AppDatabase.ownerClientId) &
                      t.id.isIn(chunk),
                ))
                .write(changes);
      }
      if (affected > 0) await _db.incrementBackupChangeCount(affected);
      return affected;
    });
  }

  Future<MediaItem?> updateMedia(
    String id, {
    bool? isFavorite,
    bool? isArchived,
    bool? trashed,
    String? description,
    String? captureTime,
    String? folderPath,
  }) async {
    final existing = await getMedia(id);
    if (existing == null) return null;

    if (captureTime != null && DateTime.tryParse(captureTime) == null) {
      throw const MediaException('The capture time is not valid.');
    }

    final now = DateTime.now().toUtc().toIso8601String();
    await _db.transaction(() async {
      await (_db.update(_db.mediaItems)..where(
            (t) =>
                t.id.equals(id) & t.clientId.equals(AppDatabase.ownerClientId),
          ))
          .write(
            MediaItemsCompanion(
              isFavorite: isFavorite != null
                  ? Value(isFavorite)
                  : const Value.absent(),
              isArchived: isArchived != null
                  ? Value(isArchived)
                  : const Value.absent(),
              trashedAt: trashed == null
                  ? const Value.absent()
                  : Value(trashed ? now : null),
              description: description != null
                  ? Value(description)
                  : const Value.absent(),
              captureTime: captureTime != null
                  ? Value(captureTime)
                  : const Value.absent(),
              folderPath: folderPath != null
                  ? Value(folderPath)
                  : const Value.absent(),
              updatedAt: Value(now),
            ),
          );
      await _db.incrementBackupChangeCount();
    });

    return getMedia(id);
  }

  Future<String?> deleteMedia(String id) async {
    final existing = await getMedia(id);
    if (existing == null) return null;

    await _db.transaction(() async {
      await (_db.delete(_db.mediaItems)..where(
            (t) =>
                t.id.equals(id) & t.clientId.equals(AppDatabase.ownerClientId),
          ))
          .go();
      await _db.incrementBackupChangeCount();
    });

    return existing.localPath;
  }

  Future<bool> retryMedia(String id) async {
    final existing = await getMedia(id);
    if (existing == null) return false;

    final now = DateTime.now().toUtc().toIso8601String();
    await _db.transaction(() async {
      await (_db.update(_db.mediaItems)..where((t) => t.id.equals(id))).write(
        MediaItemsCompanion(
          uploadStatus: Value(
            existing.telegramMessageId == null ? 'queued' : 'backed_up',
          ),
          uploadError: const Value(null),
          thumbState: const Value('pending'),
          proxyState: Value(
            existing.mediaType == 'video' ? 'pending' : 'ready',
          ),
          updatedAt: Value(now),
        ),
      );

      await _db
          .into(_db.uploadJobs)
          .insertOnConflictUpdate(
            UploadJobsCompanion.insert(
              id: _uuid.v4(),
              mediaId: id,
              status: 'queued',
              attempts: const Value(0),
              lastError: const Value(null),
              createdAt: now,
              updatedAt: now,
            ),
          );

      await _db
          .into(_db.thumbnailJobs)
          .insertOnConflictUpdate(
            ThumbnailJobsCompanion.insert(
              id: _uuid.v4(),
              mediaId: id,
              status: const Value('queued'),
              attempts: const Value(0),
              lastError: const Value(null),
              createdAt: now,
              updatedAt: now,
            ),
          );
    });
    return true;
  }

  // MediaStore relative paths may end in a slash. Older external files
  // sometimes have only an absolute path and the original file name.
  static const _folder = '''
    trim(coalesce(nullif(trim(m.folder_path, '/'), ''),
      CASE WHEN m.local_path LIKE '/%' AND
        substr(m.local_path, -length(m.original_name)) = m.original_name
        THEN substr(m.local_path, 1, length(m.local_path) - length(m.original_name))
      END, ''), '/')
  ''';

  Future<List<({String path, int count})>> folders() async {
    final rows = await _db.customSelect('''
      SELECT $_folder AS path, count(*) AS n FROM media_items m
      WHERE ${AppDatabase.visible('m')}
      GROUP BY path HAVING path <> '' ORDER BY path COLLATE NOCASE
    ''').get();
    return [
      for (final row in rows)
        (path: row.read<String>('path'), count: row.read<int>('n')),
    ];
  }

  /// One favorite (otherwise the newest item) per local calendar month.
  Future<Map<String, List<MediaItem>>> yearlyHighlights() async {
    final rows = await _db.customSelect('''
      WITH ranked AS (
        SELECT m.id, strftime('%Y-%m', capture_time, 'localtime') AS month,
          row_number() OVER (
            PARTITION BY strftime('%Y-%m', capture_time, 'localtime')
            ORDER BY is_favorite DESC, capture_time DESC, m.id DESC
          ) AS rn
        FROM media_items m WHERE ${AppDatabase.visible('m')}
      )
      SELECT m.*, ranked.month FROM ranked JOIN media_items m ON m.id = ranked.id
      WHERE rn = 1 AND month IS NOT NULL ORDER BY month DESC
    ''').get();
    final years = <String, List<MediaItem>>{};
    for (final row in rows) {
      final year = row.read<String>('month').substring(0, 4);
      (years[year] ??= []).add(_mapRowToMediaItem(row));
    }
    return years;
  }

  Future<MediaPageResult<MediaItem>> listMediaPage(
    MediaFilter filter, {
    String? cursor,
    int limit = defaultPageSize,
  }) async {
    final clampedLimit = limit.clamp(1, 500);
    final clauses = <String>[];
    final vars = <Variable<Object>>[];
    if (filter.view == MediaLibraryView.archive ||
        filter.view == MediaLibraryView.trash) {
      clauses.add('m.client_id = ?');
      vars.add(Variable.withString(AppDatabase.ownerClientId));
    }

    switch (filter.view) {
      case MediaLibraryView.trash:
        clauses.add(
          'm.trashed_at IS NOT NULL AND ${AppDatabase.unlocked("m")}',
        );
      case MediaLibraryView.archive:
        clauses.add(
          'm.trashed_at IS NULL AND m.is_archived = 1 AND ${AppDatabase.unlocked("m")}',
        );
      default:
        clauses.add(AppDatabase.visible('m'));
        if (filter.view == MediaLibraryView.favorites) {
          clauses.add('m.is_favorite = 1');
        }
    }
    final cell = filter.cell;
    if (cell != null) {
      clauses.add(PlaceCell.valid);
      clauses.add(
        '${PlaceCell.column(cell.columns)} = ? AND ${PlaceCell.row(cell.columns)} = ?',
      );
      vars.addAll([Variable.withInt(cell.x), Variable.withInt(cell.y)]);
    }
    if (filter.localMonth != null) {
      clauses.add("strftime('%Y-%m', m.capture_time, 'localtime') = ?");
      vars.add(Variable.withString(filter.localMonth!));
    }
    if (filter.minBytes != null) {
      clauses.add('m.size_bytes >= ?');
      vars.add(Variable.withInt(filter.minBytes!));
    }
    if (filter.manualPersonId != null) {
      clauses.add(
        '''EXISTS (SELECT 1 FROM media_people mp JOIN people p ON p.id = mp.person_id
        WHERE mp.media_id = m.id AND p.client_id = m.client_id AND p.is_hidden = 0 AND mp.person_id = ?)''',
      );
      vars.add(Variable.withString(filter.manualPersonId!));
    }
    if (filter.albumId != null) {
      clauses.add(
        'EXISTS (SELECT 1 FROM album_media am WHERE am.media_id = m.id AND am.album_id = ?)',
      );
      vars.add(Variable.withString(filter.albumId!));
    }
    if (filter.folder != null) {
      clauses.add('$_folder = ?');
      vars.add(Variable.withString(filter.folder!));
    }
    if (filter.collection == SmartCollection.screenshots) {
      clauses.add('''m.media_type = 'photo' AND
        (lower(m.original_name) LIKE 'screenshot%' OR
         lower(m.original_name) LIKE 'screen shot%' OR
         lower('/' || $_folder || '/') LIKE '%/screenshots/%')''');
    } else if (filter.collection == SmartCollection.downloads) {
      clauses.add('''(lower('/' || $_folder || '/') LIKE '%/download/%'
         OR lower('/' || $_folder || '/') LIKE '%/downloads/%')''');
    }
    if (filter.unscannedOnly) {
      clauses.add(
        'NOT EXISTS (SELECT 1 FROM media_ocr_index o WHERE o.media_id = m.id)',
      );
    }
    if (filter.search != null && filter.search!.trim().isNotEmpty) {
      final term = filter.search!.trim().toLowerCase();
      clauses.add(
        '''(instr(lower(m.original_name), ?) > 0
        OR instr(lower(m.description), ?) > 0
        OR instr(lower(m.folder_path), ?) > 0
        OR EXISTS (SELECT 1 FROM media_people mp JOIN people p ON p.id = mp.person_id
                   WHERE mp.media_id = m.id AND p.client_id = m.client_id AND p.is_hidden = 0
                     AND instr(lower(p.name), ?) > 0)
        OR EXISTS (SELECT 1 FROM media_ocr_index o
                   WHERE o.media_id = m.id AND instr(lower(o.ocr_text), ?) > 0))''',
      );
      vars.addAll(List.generate(5, (_) => Variable.withString(term)));
    }
    if (filter.before != null) {
      clauses.add('m.capture_time < ?');
      vars.add(Variable.withString(filter.before!));
    }

    if (filter.dateFrom != null && filter.dateFrom!.isNotEmpty) {
      clauses.add('m.capture_time >= ?');
      vars.add(Variable.withString(filter.dateFrom!));
    }
    if (filter.dateTo != null && filter.dateTo!.isNotEmpty) {
      final to = filter.dateTo!.length == 10
          ? '${filter.dateTo!}T23:59:59.999Z'
          : filter.dateTo!;
      clauses.add('m.capture_time <= ?');
      vars.add(Variable.withString(to));
    }
    if (filter.mediaType != null && filter.mediaType!.isNotEmpty) {
      clauses.add('m.media_type = ?');
      vars.add(Variable.withString(filter.mediaType!));
    }
    if (filter.hasFaces != null) {
      clauses.add(
        filter.hasFaces!
            ? 'EXISTS (SELECT 1 FROM faces f WHERE f.media_id = m.id)'
            : 'NOT EXISTS (SELECT 1 FROM faces f WHERE f.media_id = m.id)',
      );
    }
    if (filter.personId != null && filter.personId!.isNotEmpty) {
      clauses.add(
        'EXISTS (SELECT 1 FROM faces f WHERE f.media_id = m.id AND f.person_id = ?)',
      );
      vars.add(Variable.withString(filter.personId!));
    }
    if (filter.tagId != null && filter.tagId!.isNotEmpty) {
      clauses.add(
        'EXISTS (SELECT 1 FROM media_tags mt WHERE mt.media_id = m.id AND mt.tag_id = ?)',
      );
      vars.add(Variable.withString(filter.tagId!));
    }
    if (filter.place != null && filter.place!.trim().isNotEmpty) {
      final placeTerm = '%${filter.place!.trim().toLowerCase()}%';
      clauses.add(
        "(LOWER(COALESCE(m.folder_path, '')) LIKE ? OR LOWER(m.description) LIKE ?)",
      );
      vars.addAll([
        Variable.withString(placeTerm),
        Variable.withString(placeTerm),
      ]);
    }
    if (filter.favorite != null) {
      clauses.add(filter.favorite! ? 'm.is_favorite = 1' : 'm.is_favorite = 0');
    }
    if (filter.hasLocation != null) {
      clauses.add(
        filter.hasLocation!
            ? PlaceCell.valid
            : 'NOT coalesce((${PlaceCell.valid}), 0)',
      );
    }
    if (filter.camera != null && filter.camera!.trim().isNotEmpty) {
      clauses.add("$_camera = ?");
      vars.add(Variable.withString(filter.camera!.trim()));
    }

    final recent = filter.collection == SmartCollection.recentlyAdded;
    final largest = filter.collection == SmartCollection.largest;
    final timeColumn = largest
        ? 'm.size_bytes'
        : recent
        ? 'm.created_at'
        : 'm.capture_time';
    final ascending = filter.sort == MediaSortOrder.oldest;
    if (cursor != null && cursor.isNotEmpty) {
      final decoded = _decodeCursor(cursor);
      final op = ascending ? '>' : '<';
      // Seek directly to the tuple instead of filtering every preceding row.
      clauses.add('($timeColumn, m.id) $op (?, ?)');
      vars.addAll([
        if (largest)
          Variable.withInt(int.parse(decoded.$1))
        else
          Variable.withString(decoded.$1),
        Variable.withString(decoded.$2),
      ]);
    }

    final order = ascending ? 'ASC' : 'DESC';
    final sql =
        '''
      SELECT m.* FROM media_items m
      WHERE ${clauses.join(' AND ')}
      ORDER BY $timeColumn $order, m.id $order
      LIMIT ?
    ''';
    vars.add(Variable.withInt(clampedLimit + 1));

    final rows = await _db
        .customSelect(
          sql,
          variables: vars,
          readsFrom: {_db.mediaItems, _db.albumMedia, _db.mediaTags, _db.faces},
        )
        .get();

    final items = rows.map(_mapRowToMediaItem).toList();
    String? nextCursor;
    if (items.length > clampedLimit) {
      items.removeRange(clampedLimit, items.length);
      final last = items.last;
      nextCursor = _encodeCursor(
        largest
            ? last.sizeBytes.toString()
            : recent
            ? last.createdAt
            : last.captureTime,
        last.id,
      );
    }

    return MediaPageResult(items: items, nextCursor: nextCursor);
  }

  Stream<List<MediaItem>> watchMedia(MediaFilter filter, {int limit = 200}) {
    // Watch underlying media tables and re-run filtered query on changes.
    return (_db.select(_db.mediaItems)..limit(1)).watch().asyncMap((_) async {
      final page = await listMediaPage(filter, limit: limit);
      return page.items;
    });
  }

  Future<List<DuplicateGroupSummary>> duplicateGroups() async {
    final rows = (await _db.customSelect('''
      WITH repeated AS (
        SELECT checksum FROM media_items m
        WHERE ${AppDatabase.visible('m')} AND checksum IS NOT NULL AND checksum <> ''
        GROUP BY checksum HAVING count(*) > 1
      )
      SELECT m.* FROM repeated r JOIN media_items m ON m.checksum = r.checksum
      WHERE ${AppDatabase.visible('m')} ORDER BY m.created_at, m.id
    ''').get()).map(_mapRowToMediaItem);

    final grouped = <String, List<MediaItem>>{};
    for (final item in rows) {
      final key = item.checksum;
      if (key == null || key.isEmpty) continue;
      grouped.putIfAbsent(key, () => []).add(item);
    }

    return grouped.entries
        .where((e) => e.value.length > 1)
        .map(
          (e) => DuplicateGroupSummary(
            checksum: e.key,
            count: e.value.length,
            totalBytes: e.value.fold<int>(0, (sum, i) => sum + i.sizeBytes),
            items: e.value,
          ),
        )
        .toList();
  }

  Future<int> trashDuplicateExtras(
    String checksum, {
    String? keepId,
    Set<String>? reviewedIds,
  }) => _db.transaction(() async {
    if (checksum.isEmpty) return 0;
    final rows = await _db
        .customSelect(
          '''
      SELECT m.id, m.size_bytes FROM media_items m
      WHERE ${AppDatabase.visible('m')} AND m.checksum = ?
      ORDER BY m.created_at, m.id
    ''',
          variables: [Variable.withString(checksum)],
        )
        .get();
    if (rows.length < 2) return 0;
    final ids = rows.map((r) => r.read<String>('id')).toSet();
    if (reviewedIds != null &&
        (reviewedIds.length != ids.length ||
            !ids.containsAll(reviewedIds) ||
            rows.any(
              (r) =>
                  r.read<int>('size_bytes') !=
                  rows.first.read<int>('size_bytes'),
            ))) {
      return 0;
    }
    if (!ids.remove(keepId ?? ids.first)) return 0;
    final now = DateTime.now().toUtc().toIso8601String();
    final changes =
        await (_db.update(_db.mediaItems)..where((t) => t.id.isIn(ids))).write(
          MediaItemsCompanion(trashedAt: Value(now), updatedAt: Value(now)),
        );
    await _db.incrementBackupChangeCount(changes);
    return changes;
  });

  Future<LargeFilesSummary> largestMedia({int limit = 20}) async {
    final rows = await _db
        .customSelect(
          '''
      SELECT m.*, sum(m.size_bytes) OVER () AS total_size FROM media_items m
      WHERE ${AppDatabase.visible('m')} ORDER BY m.size_bytes DESC, m.id DESC LIMIT ?
    ''',
          variables: [Variable.withInt(limit)],
        )
        .get();
    final items = rows.map(_mapRowToMediaItem).toList();
    return LargeFilesSummary(
      totalBytes: rows.isEmpty ? 0 : rows.first.read<int>('total_size'),
      minBytes: items.isEmpty ? 0 : items.last.sizeBytes,
      items: items,
    );
  }

  Future<LocationGapsSummary> locationGaps() async {
    final row = await _db.customSelect('''
      SELECT count(*) AS n, count(CASE WHEN ${PlaceCell.valid} THEN 1 END) AS located
      FROM media_items m WHERE ${AppDatabase.visible('m')} AND m.media_type = 'photo'
    ''').getSingle();
    final total = row.read<int>('n');
    final located = row.read<int>('located');
    return LocationGapsSummary(
      totalPhotos: total,
      withLocation: located,
      withoutLocation: total - located,
    );
  }

  /// Queries lightweight `(year_month, count)` date buckets from SQLite for
  /// instant timeline scrubber navigation across thousands of items.
  Future<List<TimelineDateBucket>> timelineDateBuckets({
    MediaFilter filter = const MediaFilter(),
  }) async {
    final clauses = <String>[AppDatabase.visible('m')];
    final vars = <Variable<Object>>[];

    if (filter.mediaType != null && filter.mediaType!.isNotEmpty) {
      clauses.add('media_type = ?');
      vars.add(Variable.withString(filter.mediaType!));
    }

    final dir = filter.sort == MediaSortOrder.oldest ? 'ASC' : 'DESC';
    final rows = await _db
        .customSelect(
          '''
      SELECT substr(capture_time, 1, 7) AS ym, COUNT(*) AS cnt
      FROM media_items m
      WHERE ${clauses.join(' AND ')}
        AND length(capture_time) >= 7
      GROUP BY ym
      ORDER BY ym $dir
      ''',
          variables: vars,
          readsFrom: {_db.mediaItems},
        )
        .get();

    return rows
        .map(
          (r) => TimelineDateBucket(
            yearMonth: r.read<String>('ym'),
            count: r.read<int>('cnt'),
          ),
        )
        .toList();
  }

  /// Returns photos/videos captured on the same month/day in previous years
  /// ("On This Day" Memories strip).
  Future<List<MediaItem>> onThisDayMemories({
    DateTime? referenceDate,
    int limit = 30,
  }) async {
    final now = (referenceDate ?? DateTime.now()).toLocal();
    final monthDay =
        '${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')}';
    final currentYear = now.year.toString().padLeft(4, '0');

    final rows = await _db
        .customSelect(
          '''
      SELECT *
      FROM media_items m
      WHERE client_id = ?
        AND ${AppDatabase.visible('m')}
        AND strftime('%m-%d', capture_time, 'localtime') = ?
        AND strftime('%Y', capture_time, 'localtime') < ?
      ORDER BY capture_time DESC
      LIMIT ?
      ''',
          variables: [
            Variable.withString(AppDatabase.ownerClientId),
            Variable.withString(monthDay),
            Variable.withString(currentYear),
            Variable.withInt(limit),
          ],
          readsFrom: {_db.mediaItems},
        )
        .get();

    return rows.map(_mapRowToMediaItem).toList();
  }

  /// Updates `file_state` (e.g. `'local'`, `'remote_only'`, `'missing'`).
  Future<void> setFileState(String id, String fileState) {
    final now = DateTime.now().toUtc().toIso8601String();
    return (_db.update(_db.mediaItems)..where(
          (t) => t.id.equals(id) & t.clientId.equals(AppDatabase.ownerClientId),
        ))
        .write(
          MediaItemsCompanion(
            fileState: Value(fileState),
            updatedAt: Value(now),
          ),
        );
  }

  Future<List<MediaItem>> listBackedUpWithLocalCopy({int limit = 500}) async {
    final rows = await _db
        .customSelect(
          '''
      SELECT m.* FROM media_items m WHERE ${AppDatabase.visible('m')}
        AND telegram_message_id IS NOT NULL AND upload_status = 'backed_up'
        AND file_state = 'present'
      ORDER BY (local_path LIKE 'uploads/%') DESC, created_at, id LIMIT ?
    ''',
          variables: [Variable.withInt(limit)],
        )
        .get();
    return rows.map(_mapRowToMediaItem).toList();
  }

  Future<bool> hasOtherReference(MediaItem item, {bool remote = false}) async {
    final column = remote ? 'telegram_message_id' : 'local_path';
    final result = await _db
        .customSelect(
          '''
      SELECT 1 FROM media_items WHERE id <> ? AND $column = ? LIMIT 1
    ''',
          variables: [
            Variable.withString(item.id),
            if (remote)
              Variable.withInt(item.telegramMessageId!)
            else
              Variable.withString(item.localPath),
          ],
        )
        .get();
    return result.isNotEmpty;
  }

  Future<bool> releaseVerifiedUpload(
    MediaItem expected,
    Future<bool> Function() remove,
  ) => _db.transaction(() async {
    final item = await getMedia(expected.id);
    if (item == null ||
        item.localPath != expected.localPath ||
        item.checksum != expected.checksum ||
        item.sizeBytes != expected.sizeBytes ||
        item.telegramMessageId != expected.telegramMessageId ||
        item.fileState != 'present' ||
        item.uploadStatus != 'backed_up' ||
        !await isVisible(item.id) ||
        await hasOtherReference(item)) {
      return false;
    }
    await setFileState(item.id, 'remote_only');
    if (!await remove()) {
      await setFileState(item.id, 'present');
      return false;
    }
    return true;
  });

  static const _camera =
      "coalesce(nullif(trim(m.camera_model), ''), nullif(trim(m.camera_make), ''), '')";

  Future<List<CameraOptionSummary>> cameraOptions() async {
    final rows = await _db
        .customSelect(
          '''
      SELECT $_camera AS label, COUNT(*) AS cnt
      FROM media_items m
      WHERE client_id = ?
        AND ${AppDatabase.visible('m')}
        AND $_camera != ''
      GROUP BY label
      ORDER BY cnt DESC, label ASC
      ''',
          variables: [Variable.withString(AppDatabase.ownerClientId)],
          readsFrom: {_db.mediaItems},
        )
        .get();

    return rows
        .map(
          (r) => CameraOptionSummary(
            label: r.read<String>('label'),
            count: r.read<int>('cnt'),
          ),
        )
        .toList();
  }

  static String _encodeCursor(String captureTime, String id) {
    return base64Url.encode(utf8.encode(jsonEncode([captureTime, id])));
  }

  static (String, String) _decodeCursor(String cursor) {
    try {
      final decoded = jsonDecode(utf8.decode(base64Url.decode(cursor)));
      if (decoded is List && decoded.length == 2) {
        return (decoded[0].toString(), decoded[1].toString());
      }
    } catch (_) {
      // Fall through to error.
    }
    throw const MediaException('Invalid pagination cursor.');
  }

  MediaItem _mapRowToMediaItem(QueryRow row) {
    return _db.mediaItems.map(row.data);
  }
}
