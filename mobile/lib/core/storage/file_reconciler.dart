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
    final rows = await _db.select(_db.mediaItems).get();
    var ok = 0;
    var rebased = 0;
    var restored = 0;
    var missing = 0;
    final now = DateTime.now().toUtc().toIso8601String();

    await _db.transaction(() async {
      for (final row in rows) {
        final stored = row.localPath;
        final resolved = _paths.resolveLocal(stored);

        if (resolved.existsSync()) {
          final isRelative = !p.isAbsolute(stored);
          if (isRelative) {
            if (row.fileState != 'present') {
              await (_db.update(
                _db.mediaItems,
              )..where((t) => t.id.equals(row.id))).write(
                MediaItemsCompanion(
                  fileState: const Value('present'),
                  updatedAt: Value(now),
                ),
              );
              restored++;
            } else {
              ok++;
            }
          } else {
            final normalizedDocs = p.normalize(_paths.documentsDir.path);
            final normalizedTarget = p.normalize(resolved.path);
            if (p.isWithin(normalizedDocs, normalizedTarget)) {
              final rel = _paths.toRelative(normalizedTarget);
              await (_db.update(
                _db.mediaItems,
              )..where((t) => t.id.equals(row.id))).write(
                MediaItemsCompanion(
                  localPath: Value(rel),
                  fileState: const Value('present'),
                  updatedAt: Value(now),
                ),
              );
              rebased++;
            } else {
              ok++;
            }
          }
          continue;
        }

        if (row.fileState == 'remote_only' && row.telegramMessageId != null) {
          ok++;
          continue;
        }

        final name = p.basename(stored);
        final relocated = File(p.join(_paths.uploadsDir.path, name));
        if (name.isNotEmpty && relocated.existsSync()) {
          final rel = _paths.toRelative(relocated.path);
          await (_db.update(
            _db.mediaItems,
          )..where((t) => t.id.equals(row.id))).write(
            MediaItemsCompanion(
              localPath: Value(rel),
              fileState: const Value('present'),
              updatedAt: Value(now),
            ),
          );
          rebased++;
          continue;
        }

        final cached = File(p.join(_paths.telegramCacheDir.path, name));
        if (name.isNotEmpty && cached.existsSync()) {
          if (row.fileState != 'present') {
            await (_db.update(
              _db.mediaItems,
            )..where((t) => t.id.equals(row.id))).write(
              MediaItemsCompanion(
                fileState: const Value('present'),
                updatedAt: Value(now),
              ),
            );
            restored++;
          } else {
            ok++;
          }
          continue;
        }

        if (row.fileState != 'missing') {
          await (_db.update(
            _db.mediaItems,
          )..where((t) => t.id.equals(row.id))).write(
            MediaItemsCompanion(
              fileState: const Value('missing'),
              updatedAt: Value(now),
            ),
          );
        }
        missing++;
      }
    });

    return ReconciliationStats(
      ok: ok,
      rebased: rebased,
      restored: restored,
      missing: missing,
    );
  }
}
