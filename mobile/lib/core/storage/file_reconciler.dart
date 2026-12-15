import 'dart:io';

import 'package:drift/drift.dart';
import 'package:path/path.dart' as p;

import '../../core/database/app_database.dart';
import '../../core/storage/storage_paths.dart';

class ReconciliationStats {
  const ReconciliationStats({
    required this.ok,
    required this.rebased,
    required this.restored,
    required this.missing,
  });

  final int ok;
  final int rebased;
  final int restored;
  final int missing;
}

/// Repairs stale/absolute paths on startup and checks whether local files exist.
/// Ports `db.reconcile_local_files()` from `backend/app/db.py`.
class FileReconciler {
  FileReconciler(this._db, this._paths);

  final AppDatabase _db;
  final StoragePaths _paths;

  Future<ReconciliationStats> reconcile() async {
    var ok = 0;
    var rebased = 0;
    var restored = 0;
    var missing = 0;
    var cursor = '';
    const pageSize = 256;

    // Startup and WorkManager share this path. Keep the resident set small
    // and never hold the writer lock while waiting on external storage.
    while (true) {
      final rows = await _db
          .customSelect(
            '''
        SELECT id, local_path, file_state, telegram_message_id, updated_at
        FROM media_items WHERE id > ? ORDER BY id LIMIT ?
      ''',
            variables: [
              Variable.withString(cursor),
              Variable.withInt(pageSize),
            ],
          )
          .get();
      if (rows.isEmpty) break;
      cursor = rows.last.read<String>('id');
      final changes = <({QueryRow row, String? path, String state})>[];
      for (var i = 0; i < rows.length; i += 16) {
        final chunk = rows.skip(i).take(16);
        final results = await Future.wait(chunk.map(_probe));
        for (final result in results) {
          if (result.path != null) {
            rebased++;
          } else if (result.state == 'missing') {
            missing++;
          } else if (result.state != result.row.read<String>('file_state')) {
            restored++;
          } else {
            ok++;
          }
          if (result.path != null ||
              result.state != result.row.read<String>('file_state')) {
            changes.add(result);
          }
        }
      }
      if (changes.isNotEmpty) {
        final now = DateTime.now().toUtc().toIso8601String();
        await _db.batch((batch) {
          for (final change in changes) {
            final row = change.row;
            // A foreground import or cleanup may have won the race.
            batch.update(
              _db.mediaItems,
              MediaItemsCompanion(
                fileState: Value(change.state),
                localPath: Value.absentIfNull(change.path),
                updatedAt: Value(now),
              ),
              where: (t) =>
                  t.id.equals(row.read<String>('id')) &
                  t.localPath.equals(row.read<String>('local_path')) &
                  t.fileState.equals(row.read<String>('file_state')) &
                  t.updatedAt.equals(row.read<String>('updated_at')),
            );
          }
        });
      }
      if (rows.length < pageSize) break;
    }
    return ReconciliationStats(
      ok: ok,
      rebased: rebased,
      restored: restored,
      missing: missing,
    );
  }

  Future<({QueryRow row, String? path, String state})> _probe(
    QueryRow row,
  ) async {
    final stored = row.read<String>('local_path');
    final remote =
        row.read<String>('file_state') == 'remote_only' &&
        row.readNullable<int>('telegram_message_id') != null;
    final name = p.basename(stored);
    // Restored cloud rows store an ID-based placeholder, never a document.
    // A downloaded cache hit must remain disposable.
    if (remote &&
        name == stored &&
        p.basenameWithoutExtension(name) == row.read<String>('id')) {
      return (row: row, path: null, state: 'remote_only');
    }

    final resolved = _paths.resolveLocal(stored);
    if (await resolved.exists()) {
      final rebase =
          p.isAbsolute(stored) &&
          p.isWithin(
            p.normalize(_paths.documentsDir.path),
            p.normalize(stored),
          );
      return (
        row: row,
        path: rebase ? _paths.toRelative(stored) : null,
        state: 'present',
      );
    }
    if (remote) return (row: row, path: null, state: 'remote_only');
    if (name.isNotEmpty) {
      final relocated = File(p.join(_paths.uploadsDir.path, name));
      if (resolved.path != relocated.path && await relocated.exists()) {
        return (
          row: row,
          path: _paths.toRelative(relocated.path),
          state: 'present',
        );
      }
      if (await File(p.join(_paths.telegramCacheDir.path, name)).exists()) {
        return (row: row, path: null, state: 'present');
      }
    }
    return (row: row, path: null, state: 'missing');
  }
}
