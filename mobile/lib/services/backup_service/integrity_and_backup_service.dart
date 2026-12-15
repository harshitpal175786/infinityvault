import 'dart:convert';
import 'dart:io';

import 'package:drift/drift.dart';
import 'package:intl/intl.dart';
import 'package:path/path.dart' as p;
import 'package:uuid/uuid.dart';

import '../../core/database/app_database.dart';
import '../../core/database/repositories/upload_repository.dart';
import '../../core/logging/app_logger.dart';
import '../../core/storage/storage_paths.dart';
import '../telegram_service/telegram_gateway.dart';
import '../telegram_service/telegram_models.dart';

class IntegrityReport {
  const IntegrityReport({
    required this.checkedCount,
    required this.okCount,
    required this.missingCount,
    required this.missingMediaIds,
    required this.checkedAtUtc,
  });

  final int checkedCount;
  final int okCount;
  final int missingCount;
  final List<String> missingMediaIds;
  final DateTime checkedAtUtc;
}

class MetadataBackupResult {
  const MetadataBackupResult({
    required this.messageId,
    required this.mediaCount,
    required this.albumCount,
    required this.tagCount,
    required this.peopleCount,
    required this.exportedAt,
  });

  final int messageId;
  final int mediaCount;
  final int albumCount;
  final int tagCount;
  final int peopleCount;
  final String exportedAt;
}

class RestoreMediaCandidate {
  const RestoreMediaCandidate({
    required this.telegramMessageId,
    required this.originalName,
    required this.mediaType,
    required this.mimeType,
    required this.sizeBytes,
    required this.captureTime,
    required this.captureSource,
    this.width,
    this.height,
    this.duration,
    this.vaultId,
    required this.fromStructuredBackup,
  });

  final int telegramMessageId;
  final String originalName;
  final String mediaType;
  final String mimeType;
  final int sizeBytes;
  final String captureTime;
  final String captureSource;
  final int? width;
  final int? height;
  final double? duration;
  final String? vaultId;
  final bool fromStructuredBackup;
}

class RestoreScanResult {
  const RestoreScanResult({
    required this.scannedMessagesCount,
    required this.snapshotMessageId,
    required this.snapshot,
    required this.candidates,
    required this.alreadyPresentCount,
    this.newSnapshotMediaCount = 0,
    this.tdlibIdByServerId = const {},
  });

  final int scannedMessagesCount;
  final int? snapshotMessageId;
  final Map<String, dynamic>? snapshot;
  final List<RestoreMediaCandidate> candidates;
  final int alreadyPresentCount;
  final int newSnapshotMediaCount;
  final Map<int, int> tdlibIdByServerId;

  int get totalNewMediaCount => newSnapshotMediaCount + candidates.length;

  int get snapshotMediaCount =>
      snapshot?['media'] is List ? (snapshot!['media'] as List).length : 0;

  int get snapshotAlbumCount =>
      snapshot?['albums'] is List ? (snapshot!['albums'] as List).length : 0;

  int get snapshotTagCount =>
      snapshot?['tags'] is List ? (snapshot!['tags'] as List).length : 0;

  int get snapshotPeopleCount =>
      snapshot?['people'] is List ? (snapshot!['people'] as List).length : 0;
}

class RestoreApplyResult {
  const RestoreApplyResult({
    required this.restoredMediaCount,
    required this.skippedExistingCount,
    required this.restoredAlbumsCount,
    required this.restoredTagsCount,
    required this.restoredPeopleCount,
  });

  final int restoredMediaCount;
  final int skippedExistingCount;
  final int restoredAlbumsCount;
  final int restoredTagsCount;
  final int restoredPeopleCount;
}

/// Manages Telegram backup integrity checks, JSON metadata snapshots, and
/// full library restoration from Telegram Saved Messages.
class IntegrityAndBackupService {
  IntegrityAndBackupService(
    this._db,
    this._uploadRepo,
    this._paths,
    this._gateway,
    this._logger,
  );

  final AppDatabase _db;
  final UploadRepository _uploadRepo;
  final StoragePaths _paths;
  final TelegramGateway _gateway;
  final AppLogger _logger;

  static const _uuid = Uuid();
  static const int integrityBatchSize = 100;

  Future<IntegrityReport> checkIntegrity() async {
    final backedUp = await _uploadRepo.listBackedUpMedia();
    final now = DateTime.now().toUtc();
    if (backedUp.isEmpty) {
      return IntegrityReport(
        checkedCount: 0,
        okCount: 0,
        missingCount: 0,
        missingMediaIds: const [],
        checkedAtUtc: now,
      );
    }

    var okCount = 0;
    final missingIds = <String>[];

    for (var i = 0; i < backedUp.length; i += integrityBatchSize) {
      final slice = backedUp.sublist(
        i,
        (i + integrityBatchSize).clamp(0, backedUp.length),
      );
      final msgIds = slice.map((m) => m.telegramMessageId!).toList();
      final existence = await _gateway.checkMessagesExist(msgIds);
      final updates = <String, String>{};
      for (final item in slice) {
        final exists = existence[item.telegramMessageId!] ?? false;
        if (exists) {
          okCount += 1;
          updates[item.id] = 'ok';
        } else {
          missingIds.add(item.id);
          updates[item.id] = 'missing';
        }
      }
      await _uploadRepo.updateIntegrityStates(updates);
    }

    return IntegrityReport(
      checkedCount: backedUp.length,
      okCount: okCount,
      missingCount: missingIds.length,
      missingMediaIds: missingIds,
      checkedAtUtc: now,
    );
  }

  Future<Map<String, dynamic>> buildMetadataSnapshot() async {
    final now = DateTime.now().toUtc().toIso8601String();
    final mediaRows = await (_db.select(
      _db.mediaItems,
    )..where((t) => t.clientId.equals(AppDatabase.ownerClientId))).get();
    final albumRows = await (_db.select(
      _db.albums,
    )..where((t) => t.clientId.equals(AppDatabase.ownerClientId))).get();
    final albumMediaRows = await _db.select(_db.albumMedia).get();
    final tagRows = await (_db.select(
      _db.tags,
    )..where((t) => t.clientId.equals(AppDatabase.ownerClientId))).get();
    final mediaTagRows = await _db.select(_db.mediaTags).get();
    final peopleRows = await (_db.select(
      _db.people,
    )..where((t) => t.clientId.equals(AppDatabase.ownerClientId))).get();
    final manualPeople = await _db
        .customSelect(
          '''
      SELECT mp.person_id, mp.media_id FROM media_people mp
      JOIN people p ON p.id = mp.person_id JOIN media_items m ON m.id = mp.media_id
      WHERE m.client_id = ? AND p.client_id = m.client_id
    ''',
          variables: [Variable.withString(AppDatabase.ownerClientId)],
        )
        .get();
    final faceRows = await (_db.select(
      _db.faces,
    )..where((t) => t.clientId.equals(AppDatabase.ownerClientId))).get();
    final settingsRows = await (_db.select(
      _db.appSettings,
    )..where((t) => t.clientId.equals(AppDatabase.ownerClientId))).get();

    return {
      'app': 'InfinityVault',
      'format': 'infinityvault-metadata',
      'schema_version': 2,
      'exported_at': now,
      'media': [
        for (final m in mediaRows)
          {
            'id': m.id,
            'original_name': m.originalName,
            'media_type': m.mediaType,
            'mime_type': m.mimeType,
            'size_bytes': m.sizeBytes,
            'capture_time': m.captureTime,
            'capture_source': m.captureSource,
            'width': m.width,
            'height': m.height,
            'duration': m.duration,
            'local_path': m.localPath,
            'checksum': m.checksum,
            'telegram_message_id': m.telegramMessageId,
            'upload_status': m.uploadStatus,
            'is_favorite': m.isFavorite,
            'is_archived': m.isArchived,
            'trashed_at': m.trashedAt,
            'description': m.description,
            'folder_path': m.folderPath,
            'latitude': m.latitude,
            'longitude': m.longitude,
            'camera_make': m.cameraMake,
            'camera_model': m.cameraModel,
            'lens_model': m.lensModel,
            'file_state': m.fileState,
            'created_at': m.createdAt,
            'updated_at': m.updatedAt,
          },
      ],
      'albums': [
        for (final a in albumRows)
          {
            'id': a.id,
            'name': a.name,
            'description': a.description,
            'origin_group': a.originGroup,
            'created_at': a.createdAt,
            'updated_at': a.updatedAt,
          },
      ],
      'album_media': [
        for (final am in albumMediaRows)
          {
            'album_id': am.albumId,
            'media_id': am.mediaId,
            'added_at': am.addedAt,
          },
      ],
      'tags': [
        for (final t in tagRows)
          {'id': t.id, 'name': t.name, 'created_at': t.createdAt},
      ],
      'media_tags': [
        for (final mt in mediaTagRows)
          {'media_id': mt.mediaId, 'tag_id': mt.tagId, 'added_at': mt.addedAt},
      ],
      'people': [
        for (final pRow in peopleRows)
          {
            'id': pRow.id,
            'name': pRow.name,
            'cover_face_id': pRow.coverFaceId,
            'face_count': pRow.faceCount,
            'is_hidden': pRow.isHidden,
            'created_at': pRow.createdAt,
            'updated_at': pRow.updatedAt,
          },
      ],
      'media_people': [for (final link in manualPeople) link.data],
      'faces': [
        for (final f in faceRows)
          {
            'id': f.id,
            'media_id': f.mediaId,
            'person_id': f.personId,
            'bbox_x': f.bboxX,
            'bbox_y': f.bboxY,
            'bbox_w': f.bboxW,
            'bbox_h': f.bboxH,
            'det_score': f.detScore,
            'embedding_b64': base64.encode(f.embedding),
            'embedding_dim': f.embeddingDim,
            'created_at': f.createdAt,
          },
      ],
      'app_settings': [
        for (final s in settingsRows)
          {'key': s.key, 'value': s.value, 'updated_at': s.updatedAt},
      ],
    };
  }

  Future<MetadataBackupResult> backupMetadataToTelegram() async {
    final snapshot = await buildMetadataSnapshot();
    final nowUtc = DateTime.now().toUtc();
    final stamp = DateFormat('yyyyMMdd-HHmmss').format(nowUtc);
    final fileName = 'infinityvault-metadata-$stamp.json';
    final tempDir = await Directory.systemTemp.createTemp('iv_meta_');
    final tempFile = File(p.join(tempDir.path, fileName));

    try {
      await tempFile.writeAsString(jsonEncode(snapshot));
      final upload = await _gateway.uploadToSavedMessages(
        file: tempFile,
        fileName: fileName,
        caption: 'InfinityVault metadata backup ($stamp)',
      );

      final exportedAt = snapshot['exported_at'] as String;
      await _db.setSetting(AppDatabase.changesSinceBackupKey, '0');
      await _db.setSetting(AppDatabase.lastBackupAtKey, exportedAt);

      return MetadataBackupResult(
        messageId: upload.messageId,
        mediaCount: (snapshot['media'] as List).length,
        albumCount: (snapshot['albums'] as List).length,
        tagCount: (snapshot['tags'] as List).length,
        peopleCount: (snapshot['people'] as List).length,
        exportedAt: exportedAt,
      );
    } finally {
      if (tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    }
  }

  Future<RestoreScanResult> scanSavedMessagesForRestore({
    int limit = 1000,
  }) async {
    final messages = await _gateway.iterSavedMessages(limit: limit);
    final existingMedia = await (_db.select(
      _db.mediaItems,
    )..where((t) => t.clientId.equals(AppDatabase.ownerClientId))).get();
    final knownMessageIds = <int>{
      for (final m in existingMedia)
        if (m.telegramMessageId != null) m.telegramMessageId!,
    };
    final knownMediaIds = <String>{for (final m in existingMedia) m.id};
    final knownChecksums = <String>{
      for (final m in existingMedia)
        if (m.checksum != null && m.checksum!.isNotEmpty) m.checksum!,
    };

    // Map TDLib message IDs (server_id << 20) from raw server IDs so Python
    // Telethon snapshots seamlessly match TDLib messages.
    final tdlibIdByServerId = <int, int>{
      for (final m in messages)
        if (m.messageId >= 1048576 && (m.messageId & 0xFFFFF) == 0)
          (m.messageId >> 20): m.messageId,
    };

    int? snapshotMsgId;
    Map<String, dynamic>? parsedSnapshot;

    // Saved Messages history comes newest-first; pick first valid metadata JSON.
    for (final msg in messages) {
      if (msg.mediaType == 'document' &&
          msg.fileName.startsWith('infinityvault-metadata-') &&
          msg.fileName.endsWith('.json')) {
        final tempDir = await Directory.systemTemp.createTemp('iv_meta_dl_');
        final dest = File(p.join(tempDir.path, msg.fileName));
        try {
          await _gateway.downloadMediaFromSavedMessages(
            messageId: msg.messageId,
            destinationFile: dest,
          );
          final decoded = jsonDecode(await dest.readAsString());
          if (decoded is Map<String, dynamic> &&
              (decoded['app'] == 'InfinityVault' ||
                  decoded['format'] == 'infinityvault-metadata') &&
              decoded['media'] is List) {
            snapshotMsgId = msg.messageId;
            parsedSnapshot = decoded;
            break;
          }
        } catch (err) {
          _logger.warning(
            'Restore',
            'Ignoring unreadable metadata snapshot ${msg.messageId}',
            err,
          );
        } finally {
          if (tempDir.existsSync()) {
            await tempDir.delete(recursive: true);
          }
        }
      }
    }

    final snapshotMsgIds = <int>{};
    var newSnapshotMediaCount = 0;
    final isPythonSnapshot =
        parsedSnapshot != null &&
        parsedSnapshot['format'] == 'infinityvault-metadata' &&
        parsedSnapshot['app'] != 'InfinityVault';
    if (parsedSnapshot != null && parsedSnapshot['media'] is List) {
      for (final entry in parsedSnapshot['media'] as List) {
        if (entry is! Map) continue;
        final resolvedMsgId = _resolveSnapshotMessageId(
          (entry['telegram_message_id'] as num?)?.toInt(),
          tdlibIdByServerId,
          isPythonSnapshot,
        );
        if (resolvedMsgId != null) {
          snapshotMsgIds.add(resolvedMsgId);
        }
        final entryId = entry['id'] as String?;
        final entryChecksum = entry['checksum'] as String?;
        final alreadyInDb =
            (entryId != null && knownMediaIds.contains(entryId)) ||
            (resolvedMsgId != null &&
                knownMessageIds.contains(resolvedMsgId)) ||
            (entryChecksum != null && knownChecksums.contains(entryChecksum));
        if (!alreadyInDb && entryId != null) {
          newSnapshotMediaCount += 1;
        }
      }
    }

    final candidates = <RestoreMediaCandidate>[];
    var alreadyPresent = 0;

    for (final msg in messages) {
      final isMetadataDoc =
          msg.mediaType == 'document' &&
          msg.fileName.startsWith('infinityvault-metadata-') &&
          msg.fileName.endsWith('.json');
      if (isMetadataDoc) continue;

      if (knownMessageIds.contains(msg.messageId)) {
        alreadyPresent += 1;
        continue;
      }

      if (snapshotMsgIds.contains(msg.messageId)) {
        // Handled cleanly via structured metadata snapshot.
        continue;
      }

      final parsed = _parseMessageToCandidate(msg);
      if (parsed == null) continue;
      if (parsed.vaultId != null && knownMediaIds.contains(parsed.vaultId)) {
        alreadyPresent += 1;
        continue;
      }
      candidates.add(parsed);
    }

    return RestoreScanResult(
      scannedMessagesCount: messages.length,
      snapshotMessageId: snapshotMsgId,
      snapshot: parsedSnapshot,
      candidates: candidates,
      alreadyPresentCount: alreadyPresent,
      newSnapshotMediaCount: newSnapshotMediaCount,
      tdlibIdByServerId: tdlibIdByServerId,
    );
  }

  static int? _resolveSnapshotMessageId(
    int? rawMsgId,
    Map<int, int> tdlibIdByServerId,
    bool isPythonSnapshot,
  ) {
    if (rawMsgId == null || rawMsgId <= 0) return null;
    if (tdlibIdByServerId.containsKey(rawMsgId)) {
      return tdlibIdByServerId[rawMsgId];
    }
    if (isPythonSnapshot && (rawMsgId & 0xFFFFF) != 0) {
      return rawMsgId << 20;
    }
    return rawMsgId;
  }

  static bool _readJsonBool(Object? value) {
    if (value is bool) return value;
    if (value is num) return value != 0;
    if (value is String) {
      final lower = value.trim().toLowerCase();
      return lower == 'true' || lower == '1';
    }
    return false;
  }

  RestoreMediaCandidate? _parseMessageToCandidate(TelegramSavedMessage msg) {
    final parsedCaption = _parseBackupCaption(msg.caption);
    if (parsedCaption != null) {
      final rawType = parsedCaption['type'];
      final mediaType = (rawType == 'video' || msg.mediaType == 'video')
          ? 'video'
          : 'photo';
      final mime = mediaType == 'video'
          ? (msg.mimeType.startsWith('video/') ? msg.mimeType : 'video/mp4')
          : (msg.mimeType.startsWith('image/') ? msg.mimeType : 'image/jpeg');
      return RestoreMediaCandidate(
        telegramMessageId: msg.messageId,
        originalName: parsedCaption['original'] ?? msg.fileName,
        mediaType: mediaType,
        mimeType: mime,
        sizeBytes: msg.sizeBytes,
        captureTime: parsedCaption['captured'] ?? msg.dateUtc.toIso8601String(),
        captureSource: 'Telegram backup metadata',
        width: msg.width,
        height: msg.height,
        duration: msg.duration,
        vaultId: parsedCaption['vault_id'],
        fromStructuredBackup: true,
      );
    }

    // Unmarked Saved Messages photo or video fallback.
    if (msg.mediaType == 'photo' || msg.mediaType == 'video') {
      return RestoreMediaCandidate(
        telegramMessageId: msg.messageId,
        originalName: msg.fileName,
        mediaType: msg.mediaType,
        mimeType: msg.mimeType,
        sizeBytes: msg.sizeBytes,
        captureTime: msg.dateUtc.toIso8601String(),
        captureSource: 'Telegram Saved Messages date',
        width: msg.width,
        height: msg.height,
        duration: msg.duration,
        fromStructuredBackup: false,
      );
    }
    return null;
  }

  Map<String, String>? _parseBackupCaption(String caption) {
    if (!caption.contains('InfinityVault backup')) return null;
    final parsed = <String, String>{};
    for (final line in caption.split('\n')) {
      final idx = line.indexOf(':');
      if (idx <= 0) continue;
      final key = line.substring(0, idx).trim().toLowerCase();
      final value = line.substring(idx + 1).trim();
      if (value.isEmpty) continue;
      if (key == 'original') parsed['original'] = value;
      if (key == 'type') parsed['type'] = value.toLowerCase();
      if (key == 'captured') parsed['captured'] = value;
      if (key == 'vault id') parsed['vault_id'] = value;
    }
    return parsed.isEmpty ? null : parsed;
  }

  Future<RestoreApplyResult> applyRestore(RestoreScanResult scan) async {
    var restoredMedia = 0;
    var skippedExisting = 0;
    var restoredAlbums = 0;
    var restoredTags = 0;
    var restoredPeople = 0;

    final now = DateTime.now().toUtc().toIso8601String();

    await _db.transaction(() async {
      final existingMedia = await (_db.select(
        _db.mediaItems,
      )..where((t) => t.clientId.equals(AppDatabase.ownerClientId))).get();
      final existingIds = <String>{for (final m in existingMedia) m.id};
      final existingMsgIds = <int>{
        for (final m in existingMedia)
          if (m.telegramMessageId != null) m.telegramMessageId!,
      };
      final existingChecksums = <String, String>{
        for (final m in existingMedia)
          if (m.checksum != null && m.checksum!.isNotEmpty) m.checksum!: m.id,
      };

      final snapshot = scan.snapshot;
      if (snapshot != null) {
        final albums = snapshot['albums'] as List? ?? const [];
        for (final raw in albums) {
          if (raw is! Map) continue;
          final id = raw['id'] as String?;
          final name = raw['name'] as String?;
          if (id == null || name == null) continue;
          final existsById = await (_db.select(
            _db.albums,
          )..where((t) => t.id.equals(id))).getSingleOrNull();
          final existsByName =
              await (_db.select(_db.albums)..where(
                    (t) =>
                        t.clientId.equals(AppDatabase.ownerClientId) &
                        t.name.equals(name),
                  ))
                  .getSingleOrNull();
          if (existsById == null && existsByName == null) {
            await _db
                .into(_db.albums)
                .insert(
                  AlbumsCompanion.insert(
                    id: id,
                    clientId: const Value(AppDatabase.ownerClientId),
                    name: name,
                    description: Value((raw['description'] as String?) ?? ''),
                    originGroup: Value(raw['origin_group'] as String?),
                    createdAt: (raw['created_at'] as String?) ?? now,
                    updatedAt: (raw['updated_at'] as String?) ?? now,
                  ),
                );
            restoredAlbums += 1;
          }
        }

        final tags = snapshot['tags'] as List? ?? const [];
        for (final raw in tags) {
          if (raw is! Map) continue;
          final id = raw['id'] as String?;
          final name = raw['name'] as String?;
          if (id == null || name == null) continue;
          final existsById = await (_db.select(
            _db.tags,
          )..where((t) => t.id.equals(id))).getSingleOrNull();
          final existsByName =
              await (_db.select(_db.tags)..where(
                    (t) =>
                        t.clientId.equals(AppDatabase.ownerClientId) &
                        t.name.equals(name),
                  ))
                  .getSingleOrNull();
          if (existsById == null && existsByName == null) {
            await _db
                .into(_db.tags)
                .insert(
                  TagsCompanion.insert(
                    id: id,
                    clientId: const Value(AppDatabase.ownerClientId),
                    name: name,
                    createdAt: (raw['created_at'] as String?) ?? now,
                  ),
                );
            restoredTags += 1;
          }
        }

        final people = snapshot['people'] as List? ?? const [];
        for (final raw in people) {
          if (raw is! Map) continue;
          final id = raw['id'] as String?;
          if (id == null) continue;
          final exists = await (_db.select(
            _db.people,
          )..where((t) => t.id.equals(id))).getSingleOrNull();
          if (exists == null) {
            await _db
                .into(_db.people)
                .insert(
                  PeopleCompanion.insert(
                    id: id,
                    clientId: const Value(AppDatabase.ownerClientId),
                    name: Value(raw['name'] as String?),
                    coverFaceId: Value(raw['cover_face_id'] as String?),
                    faceCount: Value((raw['face_count'] as num?)?.toInt() ?? 0),
                    isHidden: Value(_readJsonBool(raw['is_hidden'])),
                    createdAt: (raw['created_at'] as String?) ?? now,
                    updatedAt: (raw['updated_at'] as String?) ?? now,
                  ),
                );
            restoredPeople += 1;
          }
        }

        final isPythonSnapshot =
            snapshot['format'] == 'infinityvault-metadata' &&
            snapshot['app'] != 'InfinityVault';
        final media = snapshot['media'] as List? ?? const [];
        for (final raw in media) {
          if (raw is! Map) continue;
          final id = raw['id'] as String?;
          final msgId = _resolveSnapshotMessageId(
            (raw['telegram_message_id'] as num?)?.toInt(),
            scan.tdlibIdByServerId,
            isPythonSnapshot,
          );
          final checksum = raw['checksum'] as String?;
          if (id == null) continue;

          if (existingIds.contains(id) ||
              (msgId != null && existingMsgIds.contains(msgId)) ||
              (checksum != null && existingChecksums.containsKey(checksum))) {
            skippedExisting += 1;
            continue;
          }

          final rawLocalPath = (raw['local_path'] as String?) ?? '';
          final hasLocal =
              rawLocalPath.isNotEmpty &&
              _paths.resolveLocal(rawLocalPath).existsSync();
          final resolvedLocalPath = hasLocal
              ? rawLocalPath
              : _paths.toRelative(
                  _paths
                      .telegramCacheFile(
                        id,
                        p.extension((raw['original_name'] as String?) ?? ''),
                      )
                      .path,
                );
          final fileState = hasLocal ? 'present' : 'remote_only';
          final uploadStatus = msgId != null ? 'backed_up' : 'failed';

          await _db
              .into(_db.mediaItems)
              .insert(
                MediaItemsCompanion.insert(
                  id: id,
                  clientId: const Value(AppDatabase.ownerClientId),
                  originalName:
                      (raw['original_name'] as String?) ?? 'restored_$id',
                  mediaType: (raw['media_type'] as String?) ?? 'photo',
                  mimeType: (raw['mime_type'] as String?) ?? 'image/jpeg',
                  sizeBytes: (raw['size_bytes'] as num?)?.toInt() ?? 0,
                  captureTime: (raw['capture_time'] as String?) ?? now,
                  captureSource:
                      (raw['capture_source'] as String?) ??
                      'Restored from metadata backup',
                  width: Value((raw['width'] as num?)?.toInt()),
                  height: Value((raw['height'] as num?)?.toInt()),
                  duration: Value((raw['duration'] as num?)?.toDouble()),
                  localPath: resolvedLocalPath,
                  checksum: Value(checksum),
                  telegramMessageId: Value(msgId),
                  uploadStatus: uploadStatus,
                  isFavorite: Value(_readJsonBool(raw['is_favorite'])),
                  isArchived: Value(_readJsonBool(raw['is_archived'])),
                  trashedAt: Value(raw['trashed_at'] as String?),
                  description: Value((raw['description'] as String?) ?? ''),
                  folderPath: Value(raw['folder_path'] as String?),
                  latitude: Value((raw['latitude'] as num?)?.toDouble()),
                  longitude: Value((raw['longitude'] as num?)?.toDouble()),
                  cameraMake: Value(raw['camera_make'] as String?),
                  cameraModel: Value(raw['camera_model'] as String?),
                  lensModel: Value(raw['lens_model'] as String?),
                  fileState: Value(fileState),
                  thumbState: const Value('pending'),
                  proxyState: Value(
                    ((raw['media_type'] as String?) == 'video')
                        ? 'pending'
                        : 'ready',
                  ),
                  integrityState: Value(msgId != null ? 'ok' : null),
                  integrityCheckedAt: Value(msgId != null ? now : null),
                  createdAt: (raw['created_at'] as String?) ?? now,
                  updatedAt: (raw['updated_at'] as String?) ?? now,
                ),
              );

          existingIds.add(id);
          if (msgId != null) existingMsgIds.add(msgId);
          if (checksum != null && checksum.isNotEmpty) {
            existingChecksums[checksum] = id;
          }
          restoredMedia += 1;
        }

        final albumMedia = snapshot['album_media'] as List? ?? const [];
        for (final raw in albumMedia) {
          if (raw is! Map) continue;
          final albumId = raw['album_id'] as String?;
          final mediaId = raw['media_id'] as String?;
          if (albumId == null || mediaId == null) continue;
          if (!existingIds.contains(mediaId)) continue;
          final albumExists = await (_db.select(
            _db.albums,
          )..where((t) => t.id.equals(albumId))).getSingleOrNull();
          if (albumExists == null) continue;
          await _db
              .into(_db.albumMedia)
              .insert(
                AlbumMediaCompanion.insert(
                  albumId: albumId,
                  mediaId: mediaId,
                  addedAt: (raw['added_at'] as String?) ?? now,
                ),
                mode: InsertMode.insertOrIgnore,
              );
        }

        final mediaTags = snapshot['media_tags'] as List? ?? const [];
        for (final raw in mediaTags) {
          if (raw is! Map) continue;
          final mediaId = raw['media_id'] as String?;
          final tagId = raw['tag_id'] as String?;
          if (mediaId == null || tagId == null) continue;
          if (!existingIds.contains(mediaId)) continue;
          final tagExists = await (_db.select(
            _db.tags,
          )..where((t) => t.id.equals(tagId))).getSingleOrNull();
          if (tagExists == null) continue;
          await _db
              .into(_db.mediaTags)
              .insert(
                MediaTagsCompanion.insert(
                  mediaId: mediaId,
                  tagId: tagId,
                  addedAt: (raw['added_at'] as String?) ?? now,
                ),
                mode: InsertMode.insertOrIgnore,
              );
        }

        final links = snapshot['media_people'] as List? ?? const [];
        for (final link in links) {
          if (link is! Map) continue;
          final person = link['person_id'];
          final media = link['media_id'];
          if (person is! String ||
              media is! String ||
              !existingIds.contains(media)) {
            continue;
          }
          await _db.customStatement(
            '''
            INSERT OR IGNORE INTO media_people(person_id, media_id)
            SELECT id, ? FROM people WHERE id = ? AND client_id = ?
          ''',
            [media, person, AppDatabase.ownerClientId],
          );
        }

        final faces = snapshot['faces'] as List? ?? const [];
        for (final raw in faces) {
          if (raw is! Map) continue;
          final id = raw['id'] as String?;
          final mediaId = raw['media_id'] as String?;
          final b64 = raw['embedding_b64'] as String?;
          if (id == null || mediaId == null || b64 == null) continue;
          if (!existingIds.contains(mediaId)) continue;
          final exists = await (_db.select(
            _db.faces,
          )..where((t) => t.id.equals(id))).getSingleOrNull();
          if (exists != null) continue;
          await _db
              .into(_db.faces)
              .insert(
                FacesCompanion.insert(
                  id: id,
                  clientId: const Value(AppDatabase.ownerClientId),
                  mediaId: mediaId,
                  personId: Value(raw['person_id'] as String?),
                  bboxX: (raw['bbox_x'] as num?)?.toDouble() ?? 0.0,
                  bboxY: (raw['bbox_y'] as num?)?.toDouble() ?? 0.0,
                  bboxW: (raw['bbox_w'] as num?)?.toDouble() ?? 0.0,
                  bboxH: (raw['bbox_h'] as num?)?.toDouble() ?? 0.0,
                  detScore: (raw['det_score'] as num?)?.toDouble() ?? 0.0,
                  embedding: base64.decode(b64),
                  embeddingDim: (raw['embedding_dim'] as num?)?.toInt() ?? 512,
                  createdAt: (raw['created_at'] as String?) ?? now,
                ),
              );
        }
      }

      for (final candidate in scan.candidates) {
        if (existingMsgIds.contains(candidate.telegramMessageId)) {
          skippedExisting += 1;
          continue;
        }
        final id =
            (candidate.vaultId != null &&
                !existingIds.contains(candidate.vaultId))
            ? candidate.vaultId!
            : _uuid.v4();
        final cacheRel = _paths.toRelative(
          _paths
              .telegramCacheFile(id, p.extension(candidate.originalName))
              .path,
        );
        await _db
            .into(_db.mediaItems)
            .insert(
              MediaItemsCompanion.insert(
                id: id,
                clientId: const Value(AppDatabase.ownerClientId),
                originalName: candidate.originalName,
                mediaType: candidate.mediaType,
                mimeType: candidate.mimeType,
                sizeBytes: candidate.sizeBytes,
                captureTime: candidate.captureTime,
                captureSource: candidate.captureSource,
                width: Value(candidate.width),
                height: Value(candidate.height),
                duration: Value(candidate.duration),
                localPath: cacheRel,
                telegramMessageId: Value(candidate.telegramMessageId),
                uploadStatus: 'backed_up',
                fileState: const Value('remote_only'),
                thumbState: const Value('pending'),
                proxyState: Value(
                  candidate.mediaType == 'video' ? 'pending' : 'ready',
                ),
                integrityState: const Value('ok'),
                integrityCheckedAt: Value(now),
                createdAt: now,
                updatedAt: now,
              ),
            );
        existingIds.add(id);
        existingMsgIds.add(candidate.telegramMessageId);
        restoredMedia += 1;
      }
    });

    return RestoreApplyResult(
      restoredMediaCount: restoredMedia,
      skippedExistingCount: skippedExisting,
      restoredAlbumsCount: restoredAlbums,
      restoredTagsCount: restoredTags,
      restoredPeopleCount: restoredPeople,
    );
  }
}
