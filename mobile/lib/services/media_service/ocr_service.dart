import 'dart:io';
import 'dart:isolate';

import 'package:drift/drift.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';

import '../../core/database/app_database.dart';

/// Offline on-device OCR service backed by ML Kit Text Recognition. Stores
/// extracted text in a standalone `media_ocr_index` table created safely with
/// `CREATE TABLE IF NOT EXISTS` so existing Drift v2 databases remain intact.
class OcrService {
  OcrService(this._db);

  final AppDatabase _db;
  bool _tableReady = false;

  Future<void> _ensureTable() async {
    if (_tableReady) return;
    await _db.customStatement('''
      CREATE TABLE IF NOT EXISTS media_ocr_index (
        media_id TEXT PRIMARY KEY NOT NULL,
        ocr_text TEXT NOT NULL,
        updated_at TEXT NOT NULL
      )
    ''');
    _tableReady = true;
  }

  Future<void> saveText(String mediaId, String text) async {
    await _ensureTable();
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
    await _ensureTable();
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
    await _ensureTable();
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
