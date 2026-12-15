import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:infinityvault/app/providers/app_providers.dart';
import 'package:infinityvault/features/gallery/gallery_controller.dart';
import 'package:infinityvault/core/security/secure_vault.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/database/repositories/media_repository.dart';
import 'package:infinityvault/shared/models/media_filter.dart';

Future<void> seedLibrary(AppDatabase db) async {
  await db.customStatement("""
    WITH RECURSIVE series(i) AS (
      VALUES(1) UNION ALL SELECT i+1 FROM series WHERE i<10000
    )
    INSERT INTO media_items (id,original_name,media_type,mime_type,size_bytes,
      capture_time,capture_source,local_path,upload_status,created_at,updated_at)
    SELECT printf('%05d',i), i||'.jpg','photo','image/jpeg',i,
      strftime('%Y-%m-%dT12:00:00.000Z','2025-01-01','-'||(i/5)||' days'),
      'fixture','uploads/'||i,'queued','2025-01-01','2025-01-01'
    FROM series
  """);
  await db.setSetting(AppDatabase.lockedIdsKey, '["00001","09000"]');
}

void main() {
  test('refresh keeps more than 500 items and the latest scrub wins', () async {
    final db = AppDatabase.inMemory();
    addTearDown(db.close);
    await seedLibrary(db);
    final scope = ProviderContainer(
      overrides: [
        appDatabaseProvider.overrideWith((_) async => db),
        secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
      ],
    );
    addTearDown(scope.dispose);
    await scope.read(galleryControllerProvider.future);
    final gallery = scope.read(galleryControllerProvider.notifier);
    GalleryState current() =>
        scope.read(galleryControllerProvider).requireValue;
    for (var i = 0; i < 6; i++) {
      await gallery.loadMore();
    }
    final before = current();
    expect(before.items.length, greaterThan(500));
    final ids = before.items.map((item) => item.id).toList();
    final repo = MediaRepository(db);
    final count = await repo.updateSelection([
      ...ids,
      ids.first,
      'missing',
    ], favorite: true);
    expect(count, ids.length);
    expect(
      await db.getSetting(AppDatabase.changesSinceBackupKey),
      count.toString(),
    );
    await gallery.refresh();
    expect(current().items.map((e) => e.id), ids);
    expect(current().items.every((e) => e.isFavorite), isTrue);
    expect(current().nextCursor, before.nextCursor);
    final buckets = current().dateBuckets;
    await Future.wait([
      gallery.jumpToMonth('2023-05'),
      gallery.jumpToMonth('2021-08'),
    ]);
    expect(current().activeJumpYearMonth, '2021-08');
    expect(current().dateBuckets, same(buckets));
    expect(current().items.first.captureTime, startsWith('2021-08'));
  });

  test(
    '10k timeline preserves coverage across equal dates and hidden IDs',
    () async {
      final db = AppDatabase.inMemory();
      addTearDown(db.close);
      await seedLibrary(db);
      final repo = MediaRepository(db);
      const filter = MediaFilter();
      final ids = <String>{};
      String? cursor;
      String? deep;
      do {
        if (ids.length == 9000) deep = cursor;
        final page = await repo.listMediaPage(
          filter,
          cursor: cursor,
          limit: 500,
        );
        ids.addAll(page.items.map((e) => e.id));
        cursor = page.nextCursor;
      } while (cursor != null);
      expect(ids, hasLength(9998));
      expect(ids, isNot(contains('09000')));
      expect(ids, isNot(contains('00001')));
      expect(deep, isNotNull);
      final counts = await repo.timelineDateBuckets();
      expect(counts.fold<int>(0, (n, b) => n + b.count), 9998);
      if (const bool.fromEnvironment('IV_BENCH')) {
        Future<void> median(String name, Future<Object> Function() run) async {
          await run();
          final times = <int>[];
          for (var i = 0; i < 21; i++) {
            final sw = Stopwatch()..start();
            await run();
            times.add(sw.elapsedMicroseconds);
          }
          times.sort();
          debugPrint('IVBENCH $name median ${times[10]} us');
        }

        await median('first 90', () => repo.listMediaPage(filter, limit: 90));
        await median(
          'deep 90',
          () => repo.listMediaPage(filter, cursor: deep, limit: 90),
        );
        await median('buckets', () => repo.timelineDateBuckets());
        await median(
          'memories',
          () => repo.onThisDayMemories(referenceDate: DateTime(2026, 6, 15)),
        );
      }
    },
  );
}
