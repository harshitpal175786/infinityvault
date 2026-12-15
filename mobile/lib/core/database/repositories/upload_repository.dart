import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

import '../app_database.dart';

class UploadQueueSnapshot {
  const UploadQueueSnapshot({
    required this.queued,
    required this.uploading,
    required this.failed,
    required this.backedUp,
  });

  final int queued;
  final int uploading;
  final int failed;
  final int backedUp;
}

class UploadRepository {
  UploadRepository(this._db);

  final AppDatabase _db;
  static const _uuid = Uuid();

  Future<TelegramConnection?> getConnection() {
    return (_db.select(_db.telegramConnections)
          ..where((t) => t.clientId.equals(AppDatabase.ownerClientId)))
        .getSingleOrNull();
  }

  Future<void> saveConnection({
    required int telegramUserId,
    required String displayName,
    String? username,
    String sessionMarker = 'tdlib_local_session',
  }) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await _db
        .into(_db.telegramConnections)
        .insertOnConflictUpdate(
          TelegramConnectionsCompanion.insert(
            clientId: const Value(AppDatabase.ownerClientId),
            encryptedSession: sessionMarker,
            telegramUserId: telegramUserId,
            displayName: displayName,
            username: Value(username),
            connectedAt: now,
          ),
        );
  }

  Future<void> clearConnection() async {
    await (_db.delete(
      _db.telegramConnections,
    )..where((t) => t.clientId.equals(AppDatabase.ownerClientId))).go();
  }

  Future<List<UploadJob>> listPendingJobs({int limit = 250}) {
    return (_db.select(_db.uploadJobs)
          ..where((t) => t.status.equals('queued'))
          ..orderBy([(t) => OrderingTerm.asc(t.createdAt)])
          ..limit(limit))
        .get();
  }

  Future<void> markUploadStarted(String mediaId) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await _db.transaction(() async {
      final job = await (_db.select(
        _db.uploadJobs,
      )..where((t) => t.mediaId.equals(mediaId))).getSingleOrNull();
      final nextAttempts = (job?.attempts ?? 0) + 1;
      await (_db.update(
        _db.uploadJobs,
      )..where((t) => t.mediaId.equals(mediaId))).write(
        UploadJobsCompanion(
          status: const Value('uploading'),
          attempts: Value(nextAttempts),
          lastError: const Value(null),
          updatedAt: Value(now),
        ),
      );
      await (_db.update(
        _db.mediaItems,
      )..where((t) => t.id.equals(mediaId))).write(
        MediaItemsCompanion(
          uploadStatus: const Value('uploading'),
          uploadError: const Value(null),
          uploadAttempts: Value(nextAttempts),
          updatedAt: Value(now),
        ),
      );
    });
  }

  Future<void> markUploadSucceeded(
    String mediaId, {
    required int telegramMessageId,
  }) async {
    final now = DateTime.now().toUtc().toIso8601String();
    await _db.transaction(() async {
      await (_db.update(
        _db.mediaItems,
      )..where((t) => t.id.equals(mediaId))).write(
        MediaItemsCompanion(
          telegramMessageId: Value(telegramMessageId),
          uploadStatus: const Value('backed_up'),
          uploadError: const Value(null),
          integrityState: const Value('ok'),
          integrityCheckedAt: Value(now),
          updatedAt: Value(now),
        ),
      );
      await (_db.delete(
        _db.uploadJobs,
      )..where((t) => t.mediaId.equals(mediaId))).go();
      await _db.incrementBackupChangeCount();
    });
  }

  Future<void> markUploadFailed(String mediaId, String error) async {
    final now = DateTime.now().toUtc().toIso8601String();
    final safeMessage = error.length > 500 ? error.substring(0, 500) : error;
    await _db.transaction(() async {
      await (_db.update(
        _db.uploadJobs,
      )..where((t) => t.mediaId.equals(mediaId))).write(
        UploadJobsCompanion(
          status: const Value('failed'),
          lastError: Value(safeMessage),
          updatedAt: Value(now),
        ),
      );
      await (_db.update(
        _db.mediaItems,
      )..where((t) => t.id.equals(mediaId))).write(
        MediaItemsCompanion(
          uploadStatus: const Value('failed'),
          uploadError: Value(safeMessage),
          updatedAt: Value(now),
        ),
      );
    });
  }

  Future<int> requeueFailedUploads() {
    return ensureUploadJobsForUnbackedUpMedia(includeFailed: true);
  }

  /// Ensures every non-trashed media item without a [telegramMessageId] has an
  /// active `'queued'` job in `upload_jobs`. When [includeFailed] is true,
  /// previously failed items are also moved back to `'queued'`.
  Future<int> ensureUploadJobsForUnbackedUpMedia({
    bool includeFailed = false,
  }) async {
    final now = DateTime.now().toUtc().toIso8601String();
    return _db.transaction(() async {
      final unbacked =
          await (_db.select(_db.mediaItems)..where(
                (t) =>
                    t.clientId.equals(AppDatabase.ownerClientId) &
                    t.telegramMessageId.isNull() &
                    t.trashedAt.isNull(),
              ))
              .get();

      if (unbacked.isEmpty) return 0;

      final existingJobs = await _db.select(_db.uploadJobs).get();
      final jobByMediaId = <String, UploadJob>{
        for (final job in existingJobs) job.mediaId: job,
      };

      var ensuredCount = 0;
      for (final item in unbacked) {
        final existingJob = jobByMediaId[item.id];
        final isFailed =
            item.uploadStatus == 'failed' || existingJob?.status == 'failed';
        if (isFailed && !includeFailed) {
          continue;
        }

        final needsMediaUpdate = item.uploadStatus != 'queued';
        final needsJobUpsert =
            existingJob == null || existingJob.status != 'queued';
        if (!needsMediaUpdate && !needsJobUpsert) {
          continue;
        }

        if (needsMediaUpdate) {
          await (_db.update(
            _db.mediaItems,
          )..where((t) => t.id.equals(item.id))).write(
            MediaItemsCompanion(
              uploadStatus: const Value('queued'),
              uploadError: const Value(null),
              updatedAt: Value(now),
            ),
          );
        }

        if (needsJobUpsert) {
          final companion = UploadJobsCompanion.insert(
            id: _uuid.v4(),
            mediaId: item.id,
            status: 'queued',
            attempts: Value(item.uploadAttempts),
            lastError: const Value(null),
            createdAt: now,
            updatedAt: now,
          );
          await _db
              .into(_db.uploadJobs)
              .insert(
                companion,
                onConflict: DoUpdate(
                  (_) => UploadJobsCompanion(
                    status: const Value('queued'),
                    attempts: Value(item.uploadAttempts),
                    lastError: const Value(null),
                    updatedAt: Value(now),
                  ),
                  target: [_db.uploadJobs.mediaId],
                ),
              );
        }
        ensuredCount += 1;
      }
      return ensuredCount;
    });
  }

  Future<UploadQueueSnapshot> getQueueSnapshot() async {
    final rows = await _db
        .customSelect(
          '''
      SELECT CASE
        WHEN m.telegram_message_id IS NOT NULL THEN 'backed_up'
        WHEN j.status = 'uploading' THEN 'uploading'
        WHEN j.status = 'failed' OR m.upload_status = 'failed' THEN 'failed'
        ELSE 'queued' END AS state, count(*) AS n
      FROM media_items m LEFT JOIN upload_jobs j ON j.media_id = m.id
      WHERE m.client_id = ? AND m.trashed_at IS NULL GROUP BY state
    ''',
          variables: [Variable.withString(AppDatabase.ownerClientId)],
        )
        .get();
    var queued = 0;
    var uploading = 0;
    var failed = 0;
    var backedUp = 0;
    for (final row in rows) {
      final status = row.read<String>('state');
      final count = row.read<int>('n');
      switch (status) {
        case 'queued':
          queued += count;
        case 'uploading':
          uploading += count;
        case 'failed':
          failed += count;
        case 'backed_up':
          backedUp += count;
      }
    }
    return UploadQueueSnapshot(
      queued: queued,
      uploading: uploading,
      failed: failed,
      backedUp: backedUp,
    );
  }

  Future<List<MediaItem>> listBackedUpMedia() {
    return (_db.select(_db.mediaItems)..where(
          (t) =>
              t.clientId.equals(AppDatabase.ownerClientId) &
              t.telegramMessageId.isNotNull() &
              t.trashedAt.isNull(),
        ))
        .get();
  }

  Future<void> updateIntegrityStates(
    Map<String, String> statesByMediaId,
  ) async {
    if (statesByMediaId.isEmpty) return;
    final now = DateTime.now().toUtc().toIso8601String();
    await _db.transaction(() async {
      for (final entry in statesByMediaId.entries) {
        await (_db.update(
          _db.mediaItems,
        )..where((t) => t.id.equals(entry.key))).write(
          MediaItemsCompanion(
            integrityState: Value(entry.value),
            integrityCheckedAt: Value(now),
            updatedAt: Value(now),
          ),
        );
      }
    });
  }
}
