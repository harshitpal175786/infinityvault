import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/database/repositories/album_repository.dart';
import 'package:infinityvault/core/database/repositories/media_repository.dart';
import 'package:infinityvault/core/database/repositories/tag_repository.dart';
import 'package:infinityvault/core/database/repositories/upload_repository.dart';
import 'package:infinityvault/core/logging/app_logger.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/services/backup_service/integrity_and_backup_service.dart';
import 'package:infinityvault/services/telegram_service/telegram_gateway.dart';
import 'package:infinityvault/services/telegram_service/telegram_media_cache.dart';
import 'package:infinityvault/services/telegram_service/telegram_models.dart';
import 'package:infinityvault/services/telegram_service/telegram_upload_worker.dart';
import 'package:path/path.dart' as p;

class _FakeTelegramGateway implements TelegramGateway {
  TelegramAuthStage stage = TelegramAuthStage.unconfigured;
  TelegramUserProfile profile = const TelegramUserProfile(
    userId: 424242,
    displayName: 'Harshit Tester',
    username: 'harshit_test',
    phoneNumber: '+919876543210',
  );

  bool require2fa = false;
  String expectedCode = '12345';
  String expectedPassword = 'secret-2fa-password';
  String? nextUploadError;
  bool nextUploadAuthExpired = false;
  bool nextUploadNetworkError = false;

  int uploadCallCount = 0;
  int downloadCallCount = 0;
  int thumbDownloadCallCount = 0;
  int nextMessageId = 1000;
  final Map<int, ({TelegramSavedMessage meta, List<int> bytes})> savedMessages =
      {};
  final List<int> deletedMessageIds = [];

  @override
  Future<void> configureAndInitialize({
    required int apiId,
    required String apiHash,
    required String tdlibDirectory,
    required String databaseEncryptionKey,
  }) async {
    if (stage == TelegramAuthStage.unconfigured) {
      stage = TelegramAuthStage.waitPhoneNumber;
    }
  }

  @override
  Future<TelegramAuthStage> getCurrentStage() async => stage;

  @override
  Future<TelegramUserProfile?> getConnectedUser() async =>
      stage == TelegramAuthStage.ready ? profile : null;

  @override
  Future<TelegramAuthResult> requestCode(String phoneNumber) async {
    normalizeE164Phone(phoneNumber);
    stage = TelegramAuthStage.waitCode;
    return const TelegramAuthResult(stage: TelegramAuthStage.waitCode);
  }

  @override
  Future<TelegramAuthResult> verifyCode(String code) async {
    if (code.trim() != expectedCode) {
      throw const TelegramGatewayException(
        'The verification code is incorrect.',
        code: 400,
      );
    }
    if (require2fa) {
      stage = TelegramAuthStage.waitPassword;
      return const TelegramAuthResult(
        stage: TelegramAuthStage.waitPassword,
        passwordHint: 'pet name',
      );
    }
    stage = TelegramAuthStage.ready;
    return TelegramAuthResult(
      stage: TelegramAuthStage.ready,
      userProfile: profile,
    );
  }

  @override
  Future<TelegramAuthResult> verifyPassword(String password) async {
    if (password != expectedPassword) {
      throw const TelegramGatewayException(
        'The two-step verification password is incorrect.',
        code: 400,
      );
    }
    stage = TelegramAuthStage.ready;
    return TelegramAuthResult(
      stage: TelegramAuthStage.ready,
      userProfile: profile,
    );
  }

  @override
  Future<void> disconnect() async {
    stage = TelegramAuthStage.waitPhoneNumber;
  }

  @override
  Future<TelegramUploadResult> uploadToSavedMessages({
    required File file,
    required String fileName,
    required String caption,
    TelegramProgressCallback? onProgress,
  }) async {
    uploadCallCount += 1;
    if (nextUploadError != null) {
      final msg = nextUploadError!;
      final expired = nextUploadAuthExpired;
      final network = nextUploadNetworkError;
      nextUploadError = null;
      nextUploadAuthExpired = false;
      nextUploadNetworkError = false;
      throw TelegramGatewayException(
        msg,
        code: expired ? 401 : (network ? 503 : 500),
        isAuthExpired: expired,
        isNetworkError: network,
      );
    }

    final bytes = await file.readAsBytes();
    onProgress?.call(bytes.length ~/ 2, bytes.length);
    onProgress?.call(bytes.length, bytes.length);

    final msgId = nextMessageId++;
    final mime = fileName.endsWith('.json')
        ? 'application/json'
        : (fileName.endsWith('.mp4') ? 'video/mp4' : 'image/jpeg');
    final mediaType = fileName.endsWith('.json')
        ? 'document'
        : (fileName.endsWith('.mp4') ? 'video' : 'photo');
    savedMessages[msgId] = (
      meta: TelegramSavedMessage(
        messageId: msgId,
        dateUtc: DateTime.now().toUtc(),
        mediaType: mediaType,
        fileId: msgId,
        fileName: fileName,
        mimeType: mime,
        sizeBytes: bytes.length,
        caption: caption,
      ),
      bytes: bytes,
    );
    return TelegramUploadResult(messageId: msgId, sizeBytes: bytes.length);
  }

  @override
  Future<File> downloadMediaFromSavedMessages({
    required int messageId,
    required File destinationFile,
    TelegramDownloadPriority? priority,
    TelegramProgressCallback? onProgress,
  }) async {
    downloadCallCount += 1;
    final entry = savedMessages[messageId];
    if (entry == null) {
      throw const TelegramGatewayException('Message not found', code: 404);
    }
    await destinationFile.parent.create(recursive: true);
    final part = File('${destinationFile.path}.part');
    await part.writeAsBytes(entry.bytes);
    onProgress?.call(entry.bytes.length, entry.bytes.length);
    return part.rename(destinationFile.path);
  }

  @override
  Future<TelegramThumbnailFetchResult> downloadThumbnailFromSavedMessages({
    required int messageId,
    required File destinationThumbFile,
    File? destinationMicroFile,
    File? fallbackOriginalFile,
    int maxFallbackDownloadBytes = 20 * 1024 * 1024,
  }) async {
    thumbDownloadCallCount += 1;
    final entry = savedMessages[messageId];
    if (entry == null) {
      return const TelegramThumbnailFetchResult();
    }
    if (destinationMicroFile != null) {
      await destinationMicroFile.parent.create(recursive: true);
      await destinationMicroFile.writeAsBytes([1, 2, 3]);
    }
    await destinationThumbFile.parent.create(recursive: true);
    await destinationThumbFile.writeAsBytes(entry.bytes);
    return TelegramThumbnailFetchResult(
      thumbFile: destinationThumbFile,
      wroteMicro: destinationMicroFile != null,
    );
  }

  @override
  Future<Map<int, bool>> checkMessagesExist(List<int> messageIds) async {
    return {for (final id in messageIds) id: savedMessages.containsKey(id)};
  }

  @override
  Future<void> deleteSavedMessages(List<int> messageIds) async {
    deletedMessageIds.addAll(messageIds);
    for (final id in messageIds) {
      savedMessages.remove(id);
    }
  }

  @override
  Future<List<TelegramSavedMessage>> iterSavedMessages({
    int limit = 200,
  }) async {
    final list = savedMessages.values.map((e) => e.meta).toList()
      ..sort((a, b) => b.messageId.compareTo(a.messageId));
    return list.take(limit).toList();
  }
}

void main() {
  late Directory tempRoot;
  late StoragePaths paths;
  late AppDatabase db;
  late MediaRepository mediaRepo;
  late UploadRepository uploadRepo;
  late AlbumRepository albumRepo;
  late TagRepository tagRepo;
  late _FakeTelegramGateway gateway;
  late TelegramUploadWorker uploadWorker;
  late TelegramMediaCache mediaCache;
  late IntegrityAndBackupService backupService;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('iv_tg_test_');
    paths = StoragePaths(
      documentsDir: Directory(p.join(tempRoot.path, 'docs')),
      supportDir: Directory(p.join(tempRoot.path, 'support')),
      temporaryDir: Directory(p.join(tempRoot.path, 'temp')),
    );
    await paths.ensureDirectories();
    db = AppDatabase.inMemory();
    mediaRepo = MediaRepository(db);
    uploadRepo = UploadRepository(db);
    albumRepo = AlbumRepository(db);
    tagRepo = TagRepository(db);
    gateway = _FakeTelegramGateway();
    final logger = AppLogger();
    mediaCache = TelegramMediaCache(paths, gateway);
    backupService = IntegrityAndBackupService(
      db,
      uploadRepo,
      paths,
      gateway,
      logger,
    );
    uploadWorker = TelegramUploadWorker(
      db,
      mediaRepo,
      uploadRepo,
      paths,
      gateway,
      logger,
      onAutoBackupThresholdReached: () async {
        await backupService.backupMetadataToTelegram();
      },
    );
  });

  tearDown(() async {
    await uploadWorker.dispose();
    await db.close();
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test('normalizeE164Phone accepts valid international numbers and rejects invalid ones', () {
    expect(normalizeE164Phone(' +91 98765-43210 '), '+919876543210');
    expect(normalizeE164Phone('14155552671'), '+14155552671');
    expect(
      () => normalizeE164Phone('012345'),
      throwsA(isA<TelegramGatewayException>()),
    );
    expect(
      () => normalizeE164Phone('abc'),
      throwsA(isA<TelegramGatewayException>()),
    );
  });

  test('upload worker uploads queued media, retries failures, handles auth expiry, and prevents duplicate uploads', () async {
    await gateway.configureAndInitialize(
      apiId: 12345,
      apiHash: '0123456789abcdef0123456789abcdef',
      tdlibDirectory: paths.tdlibDir.path,
      databaseEncryptionKey: '',
    );
    await gateway.requestCode('+919876543210');
    await gateway.verifyCode('12345');

    final f1 = File(p.join(paths.uploadsDir.path, 'photo_one.jpg'));
    await f1.writeAsBytes(List<int>.generate(256, (i) => i % 251));

    final m1 = await mediaRepo.createMedia(
      originalName: 'photo_one.jpg',
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      sizeBytes: 256,
      captureTime: '2026-01-10T10:00:00Z',
      captureSource: 'EXIF',
      localPath: paths.toRelative(f1.path),
      checksum: 'hash_one',
    );

    // Simulate transient failure, then retry.
    gateway.nextUploadError = 'Temporary Telegram error';
    final failedRun = await uploadWorker.processPendingUploads();
    expect(failedRun, 0);
    expect((await mediaRepo.getMedia(m1.id))?.uploadStatus, 'failed');

    await uploadRepo.requeueFailedUploads();
    final progressEvents = <UploadWorkerProgress?>[];
    final sub = uploadWorker.progressStream.listen(progressEvents.add);
    final uploadedCount = await uploadWorker.processPendingUploads();
    await sub.cancel();

    expect(uploadedCount, 1);
    final updated = await mediaRepo.getMedia(m1.id);
    expect(updated?.uploadStatus, 'backed_up');
    expect(updated?.telegramMessageId, isNotNull);
    expect(progressEvents.whereType<UploadWorkerProgress>(), isNotEmpty);
    expect(gateway.uploadCallCount, 2);

    // Duplicate upload protection for same checksum when another active row exists.
    final m2 = await mediaRepo.createMedia(
      originalName: 'photo_one_copy.jpg',
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      sizeBytes: 256,
      captureTime: '2026-01-11T10:00:00Z',
      captureSource: 'EXIF',
      localPath: paths.toRelative(f1.path),
      checksum: 'hash_one',
    );
    await uploadWorker.processPendingUploads();
    final m2Updated = await mediaRepo.getMedia(m2.id);
    expect(m2Updated?.uploadStatus, 'backed_up');
    expect(m2Updated?.telegramMessageId, updated!.telegramMessageId);
    expect(gateway.uploadCallCount, 2); // No redundant upload call!

    // Authentication expiration halts upload cleanly.
    final f3 = File(p.join(paths.uploadsDir.path, 'photo_three.jpg'));
    await f3.writeAsBytes([1, 2, 3, 4]);
    final m3 = await mediaRepo.createMedia(
      originalName: 'photo_three.jpg',
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      sizeBytes: 4,
      captureTime: '2026-01-12T10:00:00Z',
      captureSource: 'EXIF',
      localPath: paths.toRelative(f3.path),
      checksum: 'hash_three',
    );
    gateway.nextUploadError = 'SESSION_REVOKED';
    gateway.nextUploadAuthExpired = true;
    await uploadWorker.processPendingUploads();
    final m3After = await mediaRepo.getMedia(m3.id);
    expect(m3After?.uploadStatus, 'failed');
    expect(m3After?.uploadError, contains('SESSION_REVOKED'));
  });

  test('integrity check detects deleted remote message and backup/restore recovers library losslessly', () async {
    await gateway.configureAndInitialize(
      apiId: 12345,
      apiHash: '0123456789abcdef0123456789abcdef',
      tdlibDirectory: paths.tdlibDir.path,
      databaseEncryptionKey: '',
    );
    await gateway.requestCode('+919876543210');
    await gateway.verifyCode('12345');

    final f1 = File(p.join(paths.uploadsDir.path, 'vacation.jpg'));
    await f1.writeAsBytes([10, 20, 30, 40, 50]);
    final m1 = await mediaRepo.createMedia(
      originalName: 'vacation.jpg',
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      sizeBytes: 5,
      captureTime: '2026-02-01T12:00:00Z',
      captureSource: 'Original capture time',
      localPath: paths.toRelative(f1.path),
      checksum: 'chk_vac_1',
    );
    final f2 = File(p.join(paths.uploadsDir.path, 'deleted_remote.jpg'));
    await f2.writeAsBytes([1, 3, 5, 7]);
    final m2 = await mediaRepo.createMedia(
      originalName: 'deleted_remote.jpg',
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      sizeBytes: 4,
      captureTime: '2026-02-02T12:00:00Z',
      captureSource: 'Original capture time',
      localPath: paths.toRelative(f2.path),
      checksum: 'chk_del_2',
    );

    final album = await albumRepo.createAlbum('Goa Trip');
    await albumRepo.addMedia(album.id, [m1.id]);
    final tag = await tagRepo.createOrGetTag('beach');
    await tagRepo.addTagToMedia(tag.id, [m1.id]);

    expect(await uploadWorker.processPendingUploads(), 2);

    // Check integrity before deletion -> 2 OK.
    final okReport = await backupService.checkIntegrity();
    expect(okReport.checkedCount, 2);
    expect(okReport.okCount, 2);
    expect(okReport.missingCount, 0);

    // Simulate remote deletion of m2 in Telegram Saved Messages.
    final m2Row = await mediaRepo.getMedia(m2.id);
    gateway.savedMessages.remove(m2Row!.telegramMessageId);
    final missingReport = await backupService.checkIntegrity();
    expect(missingReport.okCount, 1);
    expect(missingReport.missingCount, 1);
    expect(missingReport.missingMediaIds, [m2.id]);
    expect((await mediaRepo.getMedia(m2.id))?.integrityState, 'missing');

    // Also place an unmarked photo in Saved Messages before backup/restore.
    gateway.savedMessages[9999] = (
      meta: TelegramSavedMessage(
        messageId: 9999,
        dateUtc: DateTime.utc(2026, 3, 1, 9, 0),
        mediaType: 'photo',
        fileId: 9999,
        fileName: 'unmarked_selfie.jpg',
        mimeType: 'image/jpeg',
        sizeBytes: 3,
        caption: '',
      ),
      bytes: [9, 8, 7],
    );

    // Back up metadata snapshot JSON to Saved Messages.
    final backupRes = await backupService.backupMetadataToTelegram();
    expect(backupRes.mediaCount, 2);
    expect(backupRes.albumCount, 1);
    expect(backupRes.tagCount, 1);

    // Simulate total device wipe / new empty database + wiped local uploads.
    await uploadWorker.dispose();
    await db.close();
    if (f1.existsSync()) await f1.delete();
    if (f2.existsSync()) await f2.delete();

    db = AppDatabase.inMemory();
    mediaRepo = MediaRepository(db);
    uploadRepo = UploadRepository(db);
    albumRepo = AlbumRepository(db);
    tagRepo = TagRepository(db);
    backupService = IntegrityAndBackupService(
      db,
      uploadRepo,
      paths,
      gateway,
      AppLogger(),
    );

    final scan = await backupService.scanSavedMessagesForRestore();
    expect(scan.snapshotMessageId, isNotNull);
    expect(scan.snapshotMediaCount, 2);
    expect(scan.candidates.length, 1); // unmarked_selfie.jpg

    final apply = await backupService.applyRestore(scan);
    expect(apply.restoredMediaCount, 3);
    expect(apply.restoredAlbumsCount, 1);
    expect(apply.restoredTagsCount, 1);

    // Verify metadata and cache fetch work after restore.
    final restoredM1 = await mediaRepo.getMedia(m1.id);
    expect(restoredM1?.fileState, 'remote_only');
    expect(restoredM1?.uploadStatus, 'backed_up');
    final albums = await albumRepo.listAlbums();
    expect(albums.map((a) => a.name), ['Goa Trip']);
    final tags = await tagRepo.listTags();
    expect(tags.map((t) => t.name), ['beach']);

    final fetchedOriginal = await mediaCache.ensureLocalOriginal(restoredM1!);
    expect(fetchedOriginal.existsSync(), isTrue);
    expect(await fetchedOriginal.readAsBytes(), [10, 20, 30, 40, 50]);

    // Running restore again is idempotent (0 new inserts).
    final secondScan = await backupService.scanSavedMessagesForRestore();
    final secondApply = await backupService.applyRestore(secondScan);
    expect(secondApply.restoredMediaCount, 0);
  });

  test('restores Python v1 metadata snapshot and maps Telethon server message IDs to TDLib IDs while ignoring non-media', () async {
    const serverMsgId = 55;
    final tdlibMsgId = serverMsgId << 20;

    // Seed TDLib message in Saved Messages plus a non-media PDF/document.
    gateway.savedMessages[tdlibMsgId] = (
      meta: TelegramSavedMessage(
        messageId: tdlibMsgId,
        dateUtc: DateTime.utc(2026, 1, 5, 10, 0),
        mediaType: 'photo',
        fileId: 1,
        fileName: 'legacy.jpg',
        mimeType: 'image/jpeg',
        sizeBytes: 4,
        caption: 'InfinityVault backup',
      ),
      bytes: [1, 2, 3, 4],
    );
    gateway.savedMessages[88 << 20] = (
      meta: TelegramSavedMessage(
        messageId: 88 << 20,
        dateUtc: DateTime.utc(2026, 1, 6, 10, 0),
        mediaType: 'document',
        fileId: 2,
        fileName: 'notes.pdf',
        mimeType: 'application/pdf',
        sizeBytes: 10,
        caption: 'https://example.com link note',
      ),
      bytes: List<int>.filled(10, 65),
    );

    // Seed Python format v1 metadata snapshot with integer booleans and raw serverMsgId.
    final pythonPayload = {
      'format': 'infinityvault-metadata',
      'version': 1,
      'exported_at': '2026-01-05T11:00:00Z',
      'media': [
        {
          'id': 'py-media-1',
          'original_name': 'legacy.jpg',
          'media_type': 'photo',
          'mime_type': 'image/jpeg',
          'size_bytes': 4,
          'capture_time': '2026-01-05T10:00:00Z',
          'capture_source': 'EXIF',
          'is_favorite': 1,
          'is_archived': 0,
          'telegram_message_id': serverMsgId,
          'upload_status': 'backed_up',
        },
      ],
      'albums': [
        {'id': 'py-alb-1', 'name': 'Legacy Web Album', 'description': ''},
      ],
      'album_media': [
        {'album_id': 'py-alb-1', 'media_id': 'py-media-1'},
      ],
      'tags': [
        {'id': 'py-tag-1', 'name': 'imported'},
      ],
      'media_tags': [
        {'tag_id': 'py-tag-1', 'media_id': 'py-media-1'},
      ],
      'people': [],
    };
    const metaMsgId = 99 << 20;
    gateway.savedMessages[metaMsgId] = (
      meta: TelegramSavedMessage(
        messageId: metaMsgId,
        dateUtc: DateTime.utc(2026, 1, 6, 12, 0),
        mediaType: 'document',
        fileId: 3,
        fileName: 'infinityvault-metadata-2026-01-06.json',
        mimeType: 'application/json',
        sizeBytes: 120,
        caption: 'InfinityVault metadata backup',
      ),
      bytes: utf8.encode(jsonEncode(pythonPayload)),
    );

    final scan = await backupService.scanSavedMessagesForRestore();
    expect(scan.snapshotMessageId, metaMsgId);
    expect(scan.snapshotMediaCount, 1);
    expect(
      scan.candidates,
      isEmpty,
    ); // notes.pdf ignored & legacy.jpg matched snapshot!

    final applied = await backupService.applyRestore(scan);
    expect(applied.restoredMediaCount, 1);
    expect(applied.restoredAlbumsCount, 1);
    expect(applied.restoredTagsCount, 1);

    final restored = await mediaRepo.getMedia('py-media-1');
    expect(restored?.isFavorite, isTrue);
    expect(restored?.isArchived, isFalse);
    expect(restored?.telegramMessageId, tdlibMsgId);

    final cached = await mediaCache.ensureLocalOriginal(restored!);
    expect(await cached.readAsBytes(), [1, 2, 3, 4]);
  });

  test(
    'a background handoff leaves remaining uploads queued for the app',
    () async {
      gateway.stage = TelegramAuthStage.ready;
      for (var i = 0; i < 2; i++) {
        final file = File(p.join(paths.uploadsDir.path, 'photo$i.jpg'));
        await file.writeAsBytes([i]);
        await mediaRepo.createMedia(
          originalName: p.basename(file.path),
          mediaType: 'photo',
          mimeType: 'image/jpeg',
          sizeBytes: 1,
          captureTime: '2026-01-10T10:00:00Z',
          captureSource: 'EXIF',
          localPath: paths.toRelative(file.path),
          checksum: 'photo$i',
        );
      }
      final background = TelegramUploadWorker(
        db,
        mediaRepo,
        uploadRepo,
        paths,
        gateway,
        AppLogger(),
        shouldYield: () => gateway.uploadCallCount > 0,
      );
      addTearDown(background.dispose);
      expect(await background.processPendingUploads(), 1);
      expect(await uploadRepo.listPendingJobs(), hasLength(1));
      expect(await uploadWorker.processPendingUploads(), 1);
      expect(gateway.uploadCallCount, 2);
      expect(await uploadRepo.listPendingJobs(), isEmpty);
    },
  );

  test('backfills orphaned un-backed-up previous media and coalesces concurrent upload runs', () async {
    await gateway.configureAndInitialize(
      apiId: 12345,
      apiHash: '0123456789abcdef0123456789abcdef',
      tdlibDirectory: paths.tdlibDir.path,
      databaseEncryptionKey: '',
    );
    await gateway.requestCode('+919876543210');
    await gateway.verifyCode('12345');

    final fPrev = File(p.join(paths.uploadsDir.path, 'previous_orphan.jpg'));
    await fPrev.writeAsBytes([10, 20, 30, 40, 50]);

    final prevItem = await mediaRepo.createMedia(
      originalName: 'previous_orphan.jpg',
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      sizeBytes: 5,
      captureTime: '2025-12-01T10:00:00Z',
      captureSource: 'EXIF',
      localPath: paths.toRelative(fPrev.path),
      checksum: 'orphan_hash_1',
    );

    // Simulate an orphaned earlier row whose upload_jobs record was lost.
    await (db.delete(
      db.uploadJobs,
    )..where((t) => t.mediaId.equals(prevItem.id))).go();

    // Concurrent calls should share the same drain future and upload cleanly once.
    final results = await Future.wait([
      uploadWorker.processPendingUploads(),
      uploadWorker.processPendingUploads(),
    ]);

    expect(results, [1, 1]);
    final updated = await mediaRepo.getMedia(prevItem.id);
    expect(updated?.uploadStatus, 'backed_up');
    expect(updated?.telegramMessageId, isNotNull);
    expect(gateway.uploadCallCount, 1);
  });

  test('TelegramMediaCache fetches remote thumbnails concurrently and notifies listeners once', () async {
    await gateway.configureAndInitialize(
      apiId: 12345,
      apiHash: '0123456789abcdef0123456789abcdef',
      tdlibDirectory: paths.tdlibDir.path,
      databaseEncryptionKey: '',
    );
    await gateway.requestCode('+919876543210');
    await gateway.verifyCode('12345');

    const msgId = 77 << 20;
    gateway.savedMessages[msgId] = (
      meta: TelegramSavedMessage(
        messageId: msgId,
        dateUtc: DateTime.utc(2026, 2, 1),
        mediaType: 'photo',
        fileId: 9,
        fileName: 'remote_photo.jpg',
        mimeType: 'image/jpeg',
        sizeBytes: 4,
        caption: '',
      ),
      bytes: [10, 20, 30, 40],
    );

    final fRemote = File(p.join(paths.telegramCacheDir.path, 'remote.jpg'));
    final remoteItem = await mediaRepo.createMedia(
      originalName: 'remote_photo.jpg',
      mediaType: 'photo',
      mimeType: 'image/jpeg',
      sizeBytes: 4,
      captureTime: '2026-02-01T10:00:00Z',
      captureSource: 'Telegram',
      localPath: paths.toRelative(fRemote.path),
    );
    await uploadRepo.markUploadSucceeded(
      remoteItem.id,
      telegramMessageId: msgId,
    );
    final updatedItem = (await mediaRepo.getMedia(remoteItem.id))!;

    // A queued tile left the viewport and its listener was disposed.
    final stale = updatedItem.copyWith(id: 'offscreen');
    mediaCache.requestThumbnail(stale, visibleOnly: true);
    final readyIds = <String>[];
    final sub = mediaCache.thumbnailReadyStream.listen(readyIds.add);
    final doneFuture = mediaCache.thumbnailReadyStream.firstWhere(
      (id) => id == updatedItem.id && paths.thumbnailFile(id).existsSync(),
    );
    mediaCache.requestThumbnail(updatedItem);
    mediaCache.requestThumbnail(updatedItem); // Duplicate request ignored.

    await doneFuture;
    await sub.cancel();

    expect(gateway.thumbDownloadCallCount, 1);
    expect(paths.thumbnailFile(updatedItem.id).existsSync(), isTrue);
    expect(paths.microThumbnailFile(updatedItem.id).existsSync(), isTrue);
    expect(readyIds, [updatedItem.id]);
    expect(await paths.thumbnailFile(stale.id).exists(), isFalse);
    // A cold in-memory index must find an offline disk hit without an RPC.
    mediaCache.clearFailedCache();
    gateway.stage = TelegramAuthStage.unconfigured;
    final offline = mediaCache.thumbnailReadyStream.first;
    mediaCache.requestThumbnail(updatedItem);
    expect(await offline.timeout(const Duration(seconds: 3)), updatedItem.id);
    expect(gateway.thumbDownloadCallCount, 1);
    gateway.stage = TelegramAuthStage.ready;
    expect(paths.thumbnailIndex.lookup(updatedItem.id), isNotNull);
    await paths.thumbnailFile(updatedItem.id).delete();
    mediaCache.clearFailedCache();
    final original = gateway.savedMessages.remove(msgId)!;
    mediaCache.requestThumbnail(updatedItem);
    for (
      var i = 0;
      i < 100 && !mediaCache.hasFailedThumbnail(updatedItem.id);
      i++
    ) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(mediaCache.hasFailedThumbnail(updatedItem.id), isTrue);
    gateway.savedMessages[msgId] = original;
    mediaCache.clearFailedCache();
    expect(await paths.microThumbnailFile(updatedItem.id).exists(), isTrue);
    final recovered = mediaCache.thumbnailReadyStream.first;
    mediaCache.requestThumbnail(updatedItem);
    expect(await recovered.timeout(const Duration(seconds: 3)), updatedItem.id);
    expect(gateway.thumbDownloadCallCount, 3);
    expect(await paths.thumbnailFile(updatedItem.id).exists(), isTrue);
  });
}
