import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../../core/database/app_database.dart';
import '../../core/database/repositories/media_repository.dart';
import '../../core/storage/storage_paths.dart';
import '../../shared/models/media_filter.dart';

/// Offline on-device OCR service backed by ML Kit Text Recognition. Stores
/// extracted text in a standalone `media_ocr_index` table created safely with
/// `CREATE TABLE IF NOT EXISTS` so existing Drift v2 databases remain intact.
class OcrService {
  OcrService(this._db);

  final AppDatabase _db;

  Future<void> saveText(String mediaId, String text) async {
    final cleaned = text.trim();
    final now = DateTime.now().toUtc().toIso8601String();
    await _db.customStatement(
      '''
      INSERT INTO media_ocr_index (media_id, ocr_text, updated_at)
      VALUES (?, ?, ?)
      ON CONFLICT(media_id) DO UPDATE SET
        ocr_text = excluded.ocr_text,
        updated_at = excluded.updated_at
      ''',
      [mediaId, cleaned, now],
    );
  }

  Future<String?> getText(String mediaId) async {
    final rows = await _db
        .customSelect(
          'SELECT ocr_text FROM media_ocr_index WHERE media_id = ? LIMIT 1',
          variables: [Variable.withString(mediaId)],
        )
        .get();
    if (rows.isEmpty) return null;
    final val = rows.first.read<String>('ocr_text');
    return val.isEmpty ? null : val;
  }

  /// Searches indexed OCR text case-insensitively and returns matching media IDs.
  Future<Set<String>> searchMediaIds(String query) async {
    final trimmed = query.trim().toLowerCase();
    if (trimmed.isEmpty) return <String>{};
    final rows = await _db
        .customSelect(
          'SELECT media_id FROM media_ocr_index WHERE LOWER(ocr_text) LIKE ?',
          variables: [Variable.withString('%$trimmed%')],
        )
        .get();
    return rows.map((r) => r.read<String>('media_id')).toSet();
  }

  /// Runs ML Kit Text Recognition on [imageFile] on Android/iOS and indexes the
  /// extracted text under [mediaId]. Returns the extracted string (or empty on
  /// unsupported platforms).
  Future<String> scanAndIndexFile({
    required String mediaId,
    required File imageFile,
  }) async {
    if (!imageFile.existsSync()) return '';
    if (!Platform.isAndroid && !Platform.isIOS) return '';

    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    try {
      final inputImage = InputImage.fromFilePath(imageFile.path);
      final recognized = await recognizer.processImage(inputImage);
      final text = recognized.text.trim();
      await saveText(mediaId, text);
      return text;
    } finally {
      await recognizer.close();
    }
  }

  /// Resume by skipping all indexed rows, including screenshots with no text.
  /// Only the original at its local path may be read. Never fetch from Telegram.
  Future<void> scanScreenshots({
    required StoragePaths paths,
    required bool Function() cancelled,
    required bool Function(String) locked,
    required void Function(int scanned, int skipped) progress,
  }) async {
    if (!Platform.isAndroid && !Platform.isIOS) {
      throw UnsupportedError('Text recognition requires a mobile device.');
    }
    final repo = MediaRepository(_db);
    final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
    String? cursor;
    var scanned = 0;
    var skipped = 0;
    try {
      do {
        final page = await repo.listMediaPage(
          const MediaFilter(
            collection: SmartCollection.screenshots,
            unscannedOnly: true,
          ),
          cursor: cursor,
          limit: 32,
        );
        for (final item in page.items) {
          if (cancelled()) return;
          try {
            final file = paths.resolveLocal(item.localPath);
            if (!await file.exists() || locked(item.id)) {
              skipped++;
            } else {
              if (cancelled()) return;
              final result = await recognizer.processImage(
                InputImage.fromFilePath(file.path),
              );
              if (cancelled()) return;
              if (locked(item.id) || !await repo.isVisible(item.id)) {
                skipped++;
              } else {
                await saveText(item.id, result.text);
                scanned++;
              }
            }
          } on Exception {
            // Missing permissions, unsupported formats and temporary failures
            // leave the item eligible for the next run.
            skipped++;
          }
          if (cancelled()) return;
          progress(scanned, skipped);
          await Future<void>.delayed(Duration.zero);
        }
        cursor = page.nextCursor;
      } while (cursor != null && !cancelled());
    } finally {
      await recognizer.close();
    }
  }

  /// Utility to normalize raw OCR output off the UI thread if needed.
  static Future<String> normalizeWhitespace(String raw) {
    return Isolate.run(
      () => raw
          .split(RegExp(r'\s+'))
          .where((token) => token.isNotEmpty)
          .join(' '),
    );
  }
}
