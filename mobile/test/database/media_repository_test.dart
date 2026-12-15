import 'package:flutter_test/flutter_test.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/database/repositories/album_repository.dart';
import 'package:infinityvault/core/database/repositories/media_repository.dart';
import 'package:infinityvault/core/database/repositories/tag_repository.dart';
import 'package:infinityvault/core/database/repositories/people_repository.dart';
import 'package:infinityvault/core/database/repositories/organization_repository.dart';
import 'package:infinityvault/services/media_service/ocr_service.dart';
import 'package:infinityvault/core/errors/app_exception.dart';
import 'package:infinityvault/shared/models/media_filter.dart';

void main() {
  late AppDatabase db;
  late MediaRepository repo;

  setUp(() {
    db = AppDatabase.inMemory();
    repo = MediaRepository(db);
  });

  tearDown(() async {
    await db.close();
  });

  Future<MediaItem> insertSample(
    String name, {
    String captureTime = '2026-06-01T10:00:00Z',
    String mediaType = 'photo',
    String? checksum,
    double? lat,
    double? lon,
    String? cameraModel,
    String? folderPath,
    String description = '',
    int sizeBytes = 1024,
  }) {
    return repo.createMedia(
      originalName: name,
      mediaType: mediaType,
      mimeType: mediaType == 'photo' ? 'image/jpeg' : 'video/mp4',
      sizeBytes: sizeBytes,
      captureTime: captureTime,
      captureSource: 'Original capture time',
      localPath: 'uploads/$name',
      checksum: checksum,
      latitude: lat,
      longitude: lon,
      cameraModel: cameraModel,
      folderPath: folderPath,
      description: description,
    );
  }

  test(
    'place groups and manual people share visibility and drill-down rules',
    () async {
      final org = OrganizationRepository(db);
      final people = PeopleRepository(db);
      final a = await insertSample('a.jpg', lat: 28.62, lon: 77.23);
      final b = await insertSample('b.jpg', lat: 28.63, lon: 77.24);
      await insertSample('unknown.jpg', lat: 0, lon: 0);
      await insertSample('invalid.jpg', lat: 92, lon: -180);
      await insertSample('other.jpg', lat: -90, lon: 180);
      expect(await people.tagItems([a.id, b.id], name: 'Mina'), 2);
      final person = (await people.manualLabels()).single;
      expect(await people.tagItems([a.id], personId: person.id), 0);
      await db.setSetting(AppDatabase.lockedIdsKey, '["${b.id}"]');
      final groups = await org.places(96);
      expect(groups.length, 2);
      final nearby = groups.firstWhere((g) => g.latitude > 0);
      expect(nearby.count, 1);
      expect(
        (await repo.listMediaPage(MediaFilter(cell: nearby.cell)))
            .items
            .single
            .id,
        a.id,
      );
      expect(
        (await repo.listMediaPage(const MediaFilter(search: 'mina')))
            .items
            .single
            .id,
        a.id,
      );
      expect((await people.manualLabels()).single.count, 1);
      expect(await people.untagItems(person.id, [a.id, b.id]), 1);
      expect(await people.manualLabels(), isEmpty);
      expect(await db.select(db.faces).get(), isEmpty);
    },
  );

  test(
    'trip dates, monthly favorites, size cursor and camera grouping',
    () async {
      final org = OrganizationRepository(db);
      final day = DateTime(2025, 5, 15, 12);
      String local(int offset) =>
          day.add(Duration(days: offset)).toUtc().toIso8601String();
      final a = await insertSample(
        'a.jpg',
        captureTime: local(0),
        sizeBytes: 1024,
        cameraModel: 'Phone',
      );
      await insertSample(
        'b.jpg',
        captureTime: local(0),
        sizeBytes: 1024,
        cameraModel: 'Phone',
      );
      await insertSample('c.jpg', captureTime: local(1), sizeBytes: 100);
      await insertSample('d.jpg', captureTime: local(4), sizeBytes: 90);
      await repo.updateMedia(a.id, isFavorite: true);
      final trip = (await org.trips()).single;
      expect(trip.count, 3);
      expect(await AlbumRepository(db).listAlbums(), isEmpty);
      await org.saveTrip(trip, 'Trip diary');
      expect((await AlbumRepository(db).listAlbums()).single.mediaCount, 3);
      final highlights = await org.monthHighlights('2025-05');
      expect(highlights.length, 3);
      expect(highlights.last.id, a.id);
      expect((await repo.cameraOptions()).single.count, 2);
      const bySize = MediaFilter(
        collection: SmartCollection.largest,
        minBytes: 100,
      );
      final page = await repo.listMediaPage(bySize, limit: 1);
      final next = await repo.listMediaPage(bySize, cursor: page.nextCursor);
      expect(next.items.map((m) => m.sizeBytes), [1024, 100]);
      expect(next.items.first.id, isNot(page.items.first.id));
    },
  );

  test(
    'search pages include OCR and metadata once with identical filters',
    () async {
      final albums = AlbumRepository(db);
      final album = await albums.createAlbum('Travel');
      final tags = TagRepository(db);
      final tag = await tags.createOrGetTag('Receipt');
      final ocr = OcrService(db);
      final ids = <String>{};
      await db.transaction(() async {
        for (var i = 0; i < 205; i++) {
          final item = await insertSample('ticket_$i.jpg', lat: 1, lon: 2);
          ids.add(item.id);
        }
        final scan = await insertSample('scan.jpg', lat: 1, lon: 2);
        ids.add(scan.id);
        await ocr.saveText(scan.id, 'Ticket');
        await ocr.saveText(ids.first, 'Ticket');
        final noGps = await insertSample('missing.jpg');
        await ocr.saveText(noGps.id, 'Ticket');
        final members = [...ids, noGps.id];
        await albums.addMedia(album.id, members);
        await tags.addTagToMedia(tag.id, members);
        final unrelated = await insertSample('outside.jpg', lat: 1, lon: 2);
        await ocr.saveText(unrelated.id, 'Ticket');
      });
      final filter = MediaFilter(
        search: 'ticket',
        hasLocation: true,
        mediaType: 'photo',
        tagId: tag.id,
        albumId: album.id,
        before: '2026-06-02T00:00:00Z',
      );
      final first = await repo.listMediaPage(filter);
      expect(first.nextCursor, isNotNull);
      final second = await repo.listMediaPage(filter, cursor: first.nextCursor);
      expect(second.nextCursor, isNull);
      expect(
        [...first.items, ...second.items].map((m) => m.id),
        unorderedEquals(ids),
      );
    },
  );

  test(
    'private items stay out of discovery, covers, OCR and duplicate review',
    () async {
      final albums = AlbumRepository(db);
      final album = await albums.createAlbum('Shared dates');
      final ids = <String>[];
      for (var i = 0; i < 4; i++) {
        final item = await insertSample(
          'Screenshot_$i.jpg',
          checksum: 'samehash',
          folderPath: 'Pictures/Screenshots/',
        );
        ids.add(item.id);
      }
      await albums.addMedia(album.id, ids);
      await db.setSetting(AppDatabase.lockedIdsKey, '["${ids[1]}"]');
      await repo.updateMedia(ids[2], isArchived: true);
      await repo.updateMedia(ids[3], trashed: true);
      await OcrService(db).saveText(ids[1], 'private');
      final summary = (await albums.listAlbums()).single;
      expect(summary.mediaCount, 1);
      expect(summary.coverMediaId, ids.first);
      expect((await repo.folders()).single.count, 1);
      expect((await repo.timelineDateBuckets()).single.count, 1);
      expect(
        (await repo.yearlyHighlights()).values.single.single.id,
        ids.first,
      );
      expect(
        (await repo.listMediaPage(const MediaFilter(search: 'private'))).items,
        isEmpty,
      );
      expect(await repo.duplicateGroups(), isEmpty);
      expect(await repo.trashDuplicateExtras('samehash'), 0);
      const pending = MediaFilter(
        collection: SmartCollection.screenshots,
        unscannedOnly: true,
      );
      expect((await repo.listMediaPage(pending)).items.single.id, ids.first);
      await OcrService(db).saveText(ids.first, '');
      expect((await repo.listMediaPage(pending)).items, isEmpty);
    },
  );

  test(
    'duplicate cleanup refuses stale membership and honors the kept copy',
    () async {
      final a = await insertSample('a.jpg', checksum: 'match');
      final b = await insertSample('b.jpg', checksum: 'match');
      final c = await insertSample('c.jpg', checksum: 'match');
      expect(
        await repo.trashDuplicateExtras(
          'match',
          keepId: b.id,
          reviewedIds: {a.id, b.id},
        ),
        0,
      );
      expect(
        await repo.trashDuplicateExtras(
          'match',
          keepId: b.id,
          reviewedIds: {a.id, b.id, c.id},
        ),
        2,
      );
      expect((await repo.getMedia(b.id))!.trashedAt, isNull);
      await repo.updateMedia(c.id, trashed: false);
      expect((await repo.getMedia(c.id))!.trashedAt, isNull);
    },
  );

  test(
    'creates media with background jobs and increments backup counter',
    () async {
      final item = await insertSample('beach.jpg', checksum: 'abc123');
      expect(item.uploadStatus, 'queued');
      expect(item.thumbState, 'pending');
      expect(item.proxyState, 'ready');

      final video = await insertSample('clip.mp4', mediaType: 'video');
      expect(video.proxyState, 'pending');

      final uploadJobs = await db.select(db.uploadJobs).get();
      final thumbJobs = await db.select(db.thumbnailJobs).get();
      final faceJobs = await db.select(db.faceJobs).get();
      expect(uploadJobs, hasLength(2));
      expect(thumbJobs, hasLength(2));
      expect(faceJobs, isEmpty); // People labels are assigned by hand.

      expect(await db.getSetting(AppDatabase.changesSinceBackupKey), '2');
    },
  );

  test(
    'supports keyset cursor pagination newest and oldest without gaps',
    () async {
      for (var i = 1; i <= 5; i++) {
        await insertSample(
          'img_$i.jpg',
          captureTime: '2026-06-0${i}T12:00:00Z',
        );
      }

      final page1 = await repo.listMediaPage(const MediaFilter(), limit: 2);
      expect(page1.items.map((e) => e.originalName), [
        'img_5.jpg',
        'img_4.jpg',
      ]);
      expect(page1.nextCursor, isNotNull);

      final page2 = await repo.listMediaPage(
        const MediaFilter(),
        cursor: page1.nextCursor,
        limit: 2,
      );
      expect(page2.items.map((e) => e.originalName), [
        'img_3.jpg',
        'img_2.jpg',
      ]);

      final page3 = await repo.listMediaPage(
        const MediaFilter(),
        cursor: page2.nextCursor,
        limit: 2,
      );
      expect(page3.items.map((e) => e.originalName), ['img_1.jpg']);
      expect(page3.nextCursor, isNull);

      final oldest = await repo.listMediaPage(
        const MediaFilter(sort: MediaSortOrder.oldest),
        limit: 3,
      );
      expect(oldest.items.map((e) => e.originalName), [
        'img_1.jpg',
        'img_2.jpg',
        'img_3.jpg',
      ]);
    },
  );

  test('filters by state, search, type, GPS, camera, and place', () async {
    final p1 = await insertSample(
      'kyoto.jpg',
      captureTime: '2026-05-10T09:00:00Z',
      lat: 35.01,
      lon: 135.76,
      cameraModel: 'Pixel 9',
      folderPath: 'Trips/Japan',
      description: 'Temple gate',
    );
    await repo.updateMedia(p1.id, isFavorite: true);

    final p2 = await insertSample(
      'receipt.jpg',
      captureTime: '2026-06-15T09:00:00Z',
      cameraModel: 'Scanner',
    );
    await repo.updateMedia(p2.id, isArchived: true);

    final v1 = await insertSample(
      'surf.mp4',
      mediaType: 'video',
      captureTime: '2026-07-01T09:00:00Z',
    );
    await repo.updateMedia(v1.id, trashed: true);

    final favs = await repo.listMediaPage(
      const MediaFilter(view: MediaLibraryView.favorites),
    );
    expect(favs.items.map((e) => e.id), [p1.id]);

    final archived = await repo.listMediaPage(
      const MediaFilter(view: MediaLibraryView.archive),
    );
    expect(archived.items.map((e) => e.id), [p2.id]);

    final trashed = await repo.listMediaPage(
      const MediaFilter(view: MediaLibraryView.trash),
    );
    expect(trashed.items.map((e) => e.id), [v1.id]);

    final searchRes = await repo.listMediaPage(
      const MediaFilter(search: 'temple'),
    );
    expect(searchRes.items.map((e) => e.id), [p1.id]);

    final gpsRes = await repo.listMediaPage(
      const MediaFilter(hasLocation: true, camera: 'Pixel 9'),
    );
    expect(gpsRes.items.map((e) => e.id), [p1.id]);
  });

  test('trashes duplicate extras while keeping oldest copy', () async {
    final first = await insertSample('dup1.jpg', checksum: 'samehash');
    await Future<void>.delayed(const Duration(milliseconds: 5));
    final second = await insertSample('dup2.jpg', checksum: 'samehash');

    final groups = await repo.duplicateGroups();
    expect(groups, hasLength(1));
    expect(groups.first.count, 2);

    final trashed = await repo.trashDuplicateExtras('samehash');
    expect(trashed, 1);

    final kept = await repo.getMedia(first.id);
    final removed = await repo.getMedia(second.id);
    expect(kept!.trashedAt, isNull);
    expect(removed!.trashedAt, isNotNull);
  });

  test('rejects invalid media type, capture time, and cursor', () async {
    await expectLater(
      repo.createMedia(
        originalName: 'doc.pdf',
        mediaType: 'document',
        mimeType: 'application/pdf',
        sizeBytes: 100,
        captureTime: '2026-01-01T00:00:00Z',
        captureSource: 'File date fallback',
        localPath: 'uploads/doc.pdf',
      ),
      throwsA(isA<MediaException>()),
    );

    await expectLater(
      repo.createMedia(
        originalName: 'a.jpg',
        mediaType: 'photo',
        mimeType: 'image/jpeg',
        sizeBytes: 100,
        captureTime: 'not-a-date',
        captureSource: 'File date fallback',
        localPath: 'uploads/a.jpg',
      ),
      throwsA(isA<MediaException>()),
    );

    await expectLater(
      repo.listMediaPage(const MediaFilter(), cursor: 'bad-cursor'),
      throwsA(isA<MediaException>()),
    );
  });
}
