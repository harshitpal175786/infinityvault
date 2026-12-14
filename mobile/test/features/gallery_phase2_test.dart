import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infinityvault/app/app.dart';
import 'package:infinityvault/app/providers/app_providers.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/database/repositories/media_repository.dart';
import 'package:infinityvault/core/security/secure_vault.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/core/storage/thumbnail_index.dart';
import 'package:infinityvault/features/gallery/gallery_controller.dart';
import 'package:infinityvault/features/gallery/gallery_interaction.dart';
import 'package:infinityvault/shared/widgets/media_tile.dart';
import 'package:material_ui/material_ui.dart';

void main() {
  test(
    'index deduplicates probes, ignores stale reads and keeps recent hits',
    () async {
      final dir = await Directory.systemTemp.createTemp('thumb-index');
      addTearDown(() => dir.delete(recursive: true));
      final file = await File('${dir.path}/a').create();
      final index = ThumbnailIndex(capacity: 2);
      var changes = 0;
      final stop = index.listen('a', () => changes++);
      final pending = index.probe('a', file);
      expect(index.probe('a', file), same(pending));
      index.invalidate('a');
      expect(await pending, isNull);
      expect((await index.probe('a', file))?.path, file.path);
      index.publish('b', file);
      index.lookup('a');
      index.publish('c', file);
      expect(index.lookup('b'), isNull);
      expect(changes, 1);
      index.clear();
      expect(changes, 2);
      expect(index.lookup('a'), isNull);
      stop();
      index.publish('a', file);
      expect(changes, 2);
    },
  );

  test('the scrubber weights dates by item count across cursor pages', () {
    final scale = TimelineScale([10, 90, 1]);
    expect(scale.indexAt(0), 0);
    expect(scale.indexAt(.09), 0);
    expect(scale.indexAt(.10), 1);
    expect(scale.indexAt(.99), 1);
    expect(scale.indexAt(1), 2);
    expect(scale.loadedShare(0, 11), .1);
    expect(scale.loadedShare(1, 46), .5);
    expect(scale.loadedShare(2, 1), 1);
  });

  test('reversing a drag preserves the previous selection', () {
    const ids = ['a', 'b', 'c', 'd'];
    final add = GalleryRange('b', {'a'});
    expect(add.extend(ids, 'd'), {'a', 'b', 'c', 'd'});
    expect(add.extend(ids, 'c'), {'a', 'b', 'c'});
    final remove = GalleryRange('d', {'a', 'b', 'd'});
    expect(remove.extend(ids, 'b'), {'a'});
    expect(remove.extend(ids, 'd'), {'a', 'b'});
  });

  Future<void> gallery(WidgetTester tester) async {
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = (await tester.runAsync(() async {
      final db = AppDatabase.inMemory();
      await db.setSetting(AppDatabase.onboardingCompletedKey, 'true');
      final repo = MediaRepository(db);
      for (var i = 0; i < 60; i++) {
        await repo.createMedia(
          originalName: 'p$i.jpg',
          mediaType: 'photo',
          mimeType: 'image/jpeg',
          sizeBytes: 20,
          captureTime: DateTime.utc(
            2024,
            i < 6 ? 8 : 3,
            10,
            12,
            59 - i,
          ).toIso8601String(),
          captureSource: 'test',
          localPath: 'p$i.jpg',
        );
      }
      return db;
    }))!;
    addTearDown(db.close);
    final dir = Directory.systemTemp;
    final paths = StoragePaths(
      documentsDir: dir,
      supportDir: dir,
      temporaryDir: dir,
    );
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          appDatabaseProvider.overrideWith((_) async => db),
          storagePathsProvider.overrideWith((_) async => paths),
          secureKeyStoreProvider.overrideWithValue(InMemorySecureKeyStore()),
        ],
        child: const InfinityVaultApp(),
      ),
    );
    await tester.pumpAndSettle();
  }

  double offset(WidgetTester tester) => tester
      .state<ScrollableState>(
        find
            .descendant(
              of: find.byType(CustomScrollView),
              matching: find.byType(Scrollable),
            )
            .first,
      )
      .position
      .pixels;

  testWidgets(
    'long press selects across dates, reverses and auto-scrolls until release',
    (tester) async {
      await gallery(tester);
      final tiles = find.byType(MediaTile);
      final start = tester.getCenter(tiles.first);
      final gesture = await tester.startGesture(start);
      await tester.pump(const Duration(milliseconds: 600));
      await tester.pumpAndSettle();
      expect(find.text('1 selected'), findsOneWidget);
      await gesture.moveTo(tester.getCenter(tiles.at(7)));
      await tester.pump();
      expect(find.text('8 selected'), findsOneWidget);
      await gesture.moveTo(tester.getCenter(tiles.at(2)));
      await tester.pump();
      expect(find.text('3 selected'), findsOneWidget);
      final bottom = tester.getBottomLeft(find.byType(CustomScrollView));
      await gesture.moveTo(bottom + const Offset(62, -5));
      for (var i = 0; i < 40; i++) {
        await tester.pump(const Duration(milliseconds: 16));
      }
      expect(offset(tester), greaterThan(200));
      await gesture.up();
      final stopped = offset(tester);
      await tester.pumpAndSettle();
      expect(offset(tester), stopped);
      expect(
        tester
            .widgetList<MediaTile>(tiles)
            .where((tile) => tile.selected)
            .length,
        greaterThan(6),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'the handle follows small scrolls and retains the grab point on reversal',
    (tester) async {
      await gallery(tester);
      final handle = find.byKey(const Key('timeline_scrubber_handle'));
      final track = find.byKey(const Key('timeline_scrubber_track'));
      double y() => tester.getTopLeft(handle).dy;
      final initial = y();
      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView))
          .controller!;
      final travel =
          tester.getSize(track).height - tester.getSize(handle).height;
      scroll.jumpTo(scroll.position.maxScrollExtent * .005);
      await tester.pump();
      expect(y(), closeTo(initial + travel * .005, .1));
      final start = y();
      final original = offset(tester);
      final drag = await tester.startGesture(
        tester.getTopLeft(handle) + const Offset(10, 7),
      );
      await drag.moveBy(const Offset(0, 75));
      await tester.pump();
      expect(y(), closeTo(start + 75, .1));
      await drag.moveBy(const Offset(0, 2));
      await drag.moveBy(const Offset(0, -5));
      await tester.pump();
      expect(y(), closeTo(start + 72, .1));
      await drag.cancel();
      await tester.pumpAndSettle();
      expect(y(), closeTo(start, .1));
      expect(offset(tester), closeTo(original, .1));
      expect(find.byKey(const Key('timeline_scrubber_pill')), findsNothing);
      expect(find.textContaining('Back to latest'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'dragging outside the loaded page updates the date without rebuilding the grid',
    (tester) async {
      final size = GalleryController.pageSize;
      GalleryController.pageSize = 24;
      addTearDown(() => GalleryController.pageSize = size);
      await gallery(tester);
      final track = find.byKey(const Key('timeline_scrubber_track'));
      final grid = find.byType(CustomScrollView);
      final initialGrid = tester.widget<CustomScrollView>(grid);
      final handle = find.byKey(const Key('timeline_scrubber_handle'));
      final start = tester.getCenter(handle);
      final drag = await tester.startGesture(start);
      final travel =
          tester.getSize(track).height - tester.getSize(handle).height;
      for (final fraction in [.55, .75, .9, .65]) {
        await drag.moveTo(start + Offset(0, fraction * travel));
        await tester.pump(const Duration(milliseconds: 16));
        expect(tester.widget<CustomScrollView>(grid), same(initialGrid));
        expect(offset(tester), 0);
        expect(
          tester.getCenter(handle).dy,
          closeTo(start.dy + fraction * travel, .1),
        );
        expect(find.text('Mar 2024'), findsOneWidget);
      }
      await drag.up();
      await tester.pumpAndSettle();
      expect(find.textContaining('From Mar 2024'), findsOneWidget);
      expect(
        tester.widget<MediaTile>(find.byType(MediaTile).first).item.captureTime,
        startsWith('2024-03'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'month jump, viewer return, and back to latest retain the intended section',
    (tester) async {
      await gallery(tester);
      final track = find.byKey(const Key('timeline_scrubber_track'));
      final gesture = await tester.startGesture(
        tester.getTopLeft(track) + const Offset(12, 20),
      );
      await gesture.moveTo(tester.getBottomLeft(track) + const Offset(12, -15));
      await tester.pump();
      expect(find.text('Mar 2024'), findsOneWidget);
      final handle = find.byKey(const Key('timeline_scrubber_handle'));
      final released = tester.getCenter(handle).dy;
      await gesture.up();
      await tester.pumpAndSettle();
      expect(find.textContaining('From Mar 2024'), findsOneWidget);
      expect(tester.getCenter(handle).dy, closeTo(released, .1));
      expect(offset(tester), 0);
      final grid = find.byType(CustomScrollView);
      await tester.drag(grid, const Offset(0, -310));
      await tester.pumpAndSettle();
      final previous = offset(tester);
      await tester.tap(find.byType(MediaTile).hitTestable().first);
      await tester.pumpAndSettle();
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(offset(tester), previous);
      await tester.drag(grid, const Offset(0, 310));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('Back to latest'));
      await tester.pumpAndSettle();
      expect(find.textContaining('From Mar'), findsNothing);
      expect(tester.getTopLeft(handle).dy, tester.getTopLeft(track).dy);
      expect(offset(tester), 0);
      expect(
        tester.widget<MediaTile>(find.byType(MediaTile).first).item.captureTime,
        startsWith('2024-08'),
      );
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );

  testWidgets(
    'density keeps the same anchor and rapid reverse flings retain unique tiles',
    (tester) async {
      await gallery(tester);
      final grid = find.byType(CustomScrollView);
      await tester.drag(grid, const Offset(0, -690));
      await tester.pumpAndSettle();
      final first = find.byType(MediaTile).hitTestable().first;
      final anchor = tester.widget<MediaTile>(first).item.id;
      final dy = tester.getTopLeft(first).dy;
      await tester.tap(find.byTooltip('View options'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('gallery_grid_density_button')));
      await tester.pumpAndSettle();
      final cell = find.byWidgetPredicate(
        (w) => w is MediaTile && w.item.id == anchor,
      );
      expect(tester.getTopLeft(cell).dy, closeTo(dy, 2));
      await tester.fling(grid, const Offset(0, -450), 2400);
      await tester.pump(const Duration(milliseconds: 70));
      await tester.fling(grid, const Offset(0, 450), 2400);
      await tester.pumpAndSettle();
      final ids = tester
          .widgetList<MediaTile>(find.byType(MediaTile))
          .map((t) => t.item.id);
      expect(ids.toSet().length, ids.length);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
    },
  );
}
