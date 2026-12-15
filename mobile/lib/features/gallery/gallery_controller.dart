import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import '../../core/database/repositories/media_repository.dart';
import '../../services/media_service/media_import_coordinator.dart';
import '../../services/media_service/media_picker_service.dart';
import '../../shared/models/media_filter.dart';

enum GalleryQuickFilter { all, photo, video }

enum ImportSource { photoPicker, filesSaf }

class GalleryState {
  const GalleryState({
    this.items = const [],
    this.dateBuckets = const [],
    this.memories = const [],
    this.activeJumpYearMonth,
    this.nextCursor,
    this.isLoadingMore = false,
    this.quickFilter = GalleryQuickFilter.all,
    this.sortOrder = MediaSortOrder.newest,
    this.isImporting = false,
    this.importCompleted = 0,
    this.importTotal = 0,
  });

  final List<MediaItem> items;
  final List<TimelineDateBucket> dateBuckets;
  final List<MediaItem> memories;
  final String? activeJumpYearMonth;
  final String? nextCursor;
  final bool isLoadingMore;
  final GalleryQuickFilter quickFilter;
  final MediaSortOrder sortOrder;
  final bool isImporting;
  final int importCompleted;
  final int importTotal;

  GalleryState copyWith({
    List<MediaItem>? items,
    List<TimelineDateBucket>? dateBuckets,
    List<MediaItem>? memories,
    String? Function()? activeJumpYearMonth,
    String? Function()? nextCursor,
    bool? isLoadingMore,
    GalleryQuickFilter? quickFilter,
    MediaSortOrder? sortOrder,
    bool? isImporting,
    int? importCompleted,
    int? importTotal,
  }) {
    return GalleryState(
      items: items ?? this.items,
      dateBuckets: dateBuckets ?? this.dateBuckets,
      memories: memories ?? this.memories,
      activeJumpYearMonth: activeJumpYearMonth != null
          ? activeJumpYearMonth()
          : this.activeJumpYearMonth,
      nextCursor: nextCursor != null ? nextCursor() : this.nextCursor,
      isLoadingMore: isLoadingMore ?? this.isLoadingMore,
      quickFilter: quickFilter ?? this.quickFilter,
      sortOrder: sortOrder ?? this.sortOrder,
      isImporting: isImporting ?? this.isImporting,
      importCompleted: importCompleted ?? this.importCompleted,
      importTotal: importTotal ?? this.importTotal,
    );
  }
}

class GalleryImportOutcome {
  const GalleryImportOutcome({required this.permissionStatus, this.summary});

  final MediaPermissionStatus permissionStatus;
  final BatchImportSummary? summary;
}

class GalleryController extends AsyncNotifier<GalleryState> {
  static int pageSize = 90;
  StreamSubscription<List<MediaItem>>? _dbWatchSub;
  int _navigation = 0;
  Future<void>? _refreshing;
  bool _refreshRequested = false;

  @override
  Future<GalleryState> build() async {
    final db = await ref.watch(appDatabaseProvider.future);
    ref.listen(lockedMediaIdsProvider, (previous, next) {
      if (previous?.hasValue == true && next.hasValue) unawaited(refresh());
    });
    _dbWatchSub?.cancel();
    // Drift invalidates on table writes. Only read one row for the signal.
    _dbWatchSub = (db.select(
      db.mediaItems,
    )..limit(1)).watch().skip(1).listen((_) => unawaited(refresh()));
    ref.onDispose(() {
      _dbWatchSub?.cancel();
      _dbWatchSub = null;
    });

    return _fetchFirstPage(
      quickFilter: GalleryQuickFilter.all,
      sortOrder: MediaSortOrder.newest,
    );
  }

  MediaFilter _buildFilter(
    GalleryQuickFilter quickFilter,
    MediaSortOrder sortOrder, {
    String? jumpYearMonth,
  }) {
    String? dateFrom;
    String? dateTo;
    if (jumpYearMonth != null && jumpYearMonth.length == 7) {
      final parts = jumpYearMonth.split('-');
      final y = int.tryParse(parts[0]);
      final m = int.tryParse(parts[1]);
      if (y != null && m != null && m >= 1 && m <= 12) {
        final lastDay = DateTime.utc(y, m + 1, 0).day;
        if (sortOrder == MediaSortOrder.newest) {
          dateTo =
              '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}-${lastDay.toString().padLeft(2, '0')}T23:59:59.999Z';
        } else {
          dateFrom =
              '${y.toString().padLeft(4, '0')}-${m.toString().padLeft(2, '0')}-01T00:00:00.000Z';
        }
      }
    }
    return MediaFilter(
      view: MediaLibraryView.library,
      mediaType: switch (quickFilter) {
        GalleryQuickFilter.all => null,
        GalleryQuickFilter.photo => 'photo',
        GalleryQuickFilter.video => 'video',
      },
      dateFrom: dateFrom,
      dateTo: dateTo,
      sort: sortOrder,
    );
  }

  Future<GalleryState> _fetchFirstPage({
    required GalleryQuickFilter quickFilter,
    required MediaSortOrder sortOrder,
    String? jumpYearMonth,
    GalleryState? base,
  }) async {
    final repo = await ref.read(mediaRepositoryProvider.future);
    final filter = _buildFilter(
      quickFilter,
      sortOrder,
      jumpYearMonth: jumpYearMonth,
    );
    final page = await repo.listMediaPage(filter, limit: pageSize);
    final lockedService = await ref.read(lockedFolderServiceProvider.future);
    final lockedIds = await lockedService.loadLockedIds();
    // A scrub changes the cursor, not the library. Reuse the same date
    // counts and memories until the filter changes or Drift signals a write.
    final reuse =
        base != null &&
        base.quickFilter == quickFilter &&
        base.sortOrder == sortOrder;
    final buckets = reuse
        ? base.dateBuckets
        : await repo.timelineDateBuckets(
            filter: _buildFilter(quickFilter, sortOrder),
          );
    final memories = reuse ? base.memories : await repo.onThisDayMemories();
    return (base ?? const GalleryState()).copyWith(
      items: lockedIds.isEmpty
          ? page.items
          : page.items.where((e) => !lockedIds.contains(e.id)).toList(),
      dateBuckets: buckets,
      memories: lockedIds.isEmpty
          ? memories
          : memories.where((e) => !lockedIds.contains(e.id)).toList(),
      activeJumpYearMonth: () => jumpYearMonth,
      nextCursor: () => page.nextCursor,
      isLoadingMore: false,
      quickFilter: quickFilter,
      sortOrder: sortOrder,
    );
  }

  Future<void> refresh() {
    _refreshRequested = true;
    return _refreshing ??= _drainRefreshes().whenComplete(
      () => _refreshing = null,
    );
  }

  Future<void> _drainRefreshes() async {
    while (ref.mounted && _refreshRequested) {
      _refreshRequested = false;
      await _refreshWindow();
    }
  }

  Future<void> _refreshWindow() async {
    final revision = _navigation;
    final current = state.value ?? const GalleryState();
    final repo = await ref.read(mediaRepositoryProvider.future);
    final loadedCount = current.items.length > pageSize
        ? current.items.length
        : pageSize;
    final filter = _buildFilter(
      current.quickFilter,
      current.sortOrder,
      jumpYearMonth: current.activeJumpYearMonth,
    );
    // The repository caps a page at 500. Preserve the user's full scroll
    // window after a thumbnail or upload changes farther down the timeline.
    final items = <MediaItem>[];
    String? cursor;
    do {
      final page = await repo.listMediaPage(
        filter,
        cursor: cursor,
        limit: loadedCount - items.length,
      );
      if (!ref.mounted || revision != _navigation) return;
      items.addAll(page.items);
      cursor = page.nextCursor;
    } while (cursor != null && items.length < loadedCount);
    final lockedService = await ref.read(lockedFolderServiceProvider.future);
    final lockedIds = await lockedService.loadLockedIds();
    final buckets = await repo.timelineDateBuckets(
      filter: _buildFilter(current.quickFilter, current.sortOrder),
    );
    final memories = await repo.onThisDayMemories();
    if (!ref.mounted || revision != _navigation) return;
    final latest = state.value ?? current;
    if (latest.items.length > loadedCount) {
      _refreshRequested = true;
      return;
    }
    state = AsyncData(
      latest.copyWith(
        items: lockedIds.isEmpty
            ? items
            : items.where((e) => !lockedIds.contains(e.id)).toList(),
        dateBuckets: buckets,
        memories: lockedIds.isEmpty
            ? memories
            : memories.where((e) => !lockedIds.contains(e.id)).toList(),
        nextCursor: () => cursor,
        isLoadingMore: false,
      ),
    );
  }

  Future<void> jumpToMonth(String yearMonth) async {
    final current = state.value ?? const GalleryState();
    final revision = ++_navigation;
    final next = await _fetchFirstPage(
      quickFilter: current.quickFilter,
      sortOrder: current.sortOrder,
      jumpYearMonth: yearMonth,
      base: current,
    );
    if (!ref.mounted || revision != _navigation) return;
    _navigation++;
    state = AsyncData(next);
  }

  Future<void> clearJumpToMonth() async {
    final current = state.value ?? const GalleryState();
    if (current.activeJumpYearMonth == null) return;
    final revision = ++_navigation;
    final next = await _fetchFirstPage(
      quickFilter: current.quickFilter,
      sortOrder: current.sortOrder,
      base: current,
    );
    if (!ref.mounted || revision != _navigation) return;
    _navigation++;
    state = AsyncData(next);
  }

  Future<void> loadMore() async {
    final current = state.value;
    if (current == null ||
        current.isLoadingMore ||
        current.nextCursor == null) {
      return;
    }

    state = AsyncData(current.copyWith(isLoadingMore: true));
    try {
      final repo = await ref.read(mediaRepositoryProvider.future);
      final page = await repo.listMediaPage(
        _buildFilter(
          current.quickFilter,
          current.sortOrder,
          jumpYearMonth: current.activeJumpYearMonth,
        ),
        cursor: current.nextCursor,
        limit: pageSize,
      );
      final service = await ref.read(lockedFolderServiceProvider.future);
      final locked = await service.loadLockedIds();
      final latest = state.value ?? current;
      if (latest.activeJumpYearMonth != current.activeJumpYearMonth ||
          latest.quickFilter != current.quickFilter ||
          latest.sortOrder != current.sortOrder ||
          latest.nextCursor != current.nextCursor) {
        return;
      }
      final existingIds = latest.items.map((e) => e.id).toSet();
      final appended = [
        ...latest.items,
        ...page.items.where(
          (e) => !existingIds.contains(e.id) && !locked.contains(e.id),
        ),
      ];
      state = AsyncData(
        latest.copyWith(
          items: appended,
          nextCursor: () => page.nextCursor,
          isLoadingMore: false,
        ),
      );
    } catch (_) {
      final latest = state.value ?? current;
      state = AsyncData(latest.copyWith(isLoadingMore: false));
    }
  }

  Future<void> setQuickFilter(GalleryQuickFilter filter) async {
    final current = state.value ?? const GalleryState();
    if (current.quickFilter == filter) return;
    final revision = ++_navigation;
    final next = await _fetchFirstPage(
      quickFilter: filter,
      sortOrder: current.sortOrder,
      base: current,
    );
    if (!ref.mounted || revision != _navigation) return;
    _navigation++;
    state = AsyncData(next);
  }

  Future<void> toggleSortOrder() async {
    final current = state.value ?? const GalleryState();
    final nextSort = current.sortOrder == MediaSortOrder.newest
        ? MediaSortOrder.oldest
        : MediaSortOrder.newest;
    final revision = ++_navigation;
    final next = await _fetchFirstPage(
      quickFilter: current.quickFilter,
      sortOrder: nextSort,
      base: current,
    );
    if (!ref.mounted || revision != _navigation) return;
    _navigation++;
    state = AsyncData(next);
  }

  Future<GalleryImportOutcome> pickAndImport(ImportSource source) async {
    final picker = ref.read(mediaPickerGatewayProvider);

    if (source == ImportSource.filesSaf) {
      final perm = await picker.requestMediaPermission();
      if (perm != MediaPermissionStatus.granted) {
        return GalleryImportOutcome(permissionStatus: perm);
      }
    }

    final candidates = source == ImportSource.photoPicker
        ? await picker.pickFromPhotoPicker()
        : await picker.pickFromFilesSaf();

    if (candidates.isEmpty) {
      return const GalleryImportOutcome(
        permissionStatus: MediaPermissionStatus.granted,
      );
    }

    final current = state.value ?? const GalleryState();
    state = AsyncData(
      current.copyWith(
        isImporting: true,
        importCompleted: 0,
        importTotal: candidates.length,
      ),
    );

    try {
      final coordinator = await ref.read(mediaImportCoordinatorProvider.future);
      final summary = await coordinator.importCandidates(
        candidates,
        onProgress: (completed, total) {
          final latest = state.value;
          if (latest == null) return;
          state = AsyncData(
            latest.copyWith(
              isImporting: true,
              importCompleted: completed,
              importTotal: total,
            ),
          );
        },
      );
      await refresh();
      final after = state.value ?? current;
      state = AsyncData(after.copyWith(isImporting: false));
      return GalleryImportOutcome(
        permissionStatus: MediaPermissionStatus.granted,
        summary: summary,
      );
    } catch (_) {
      final after = state.value ?? current;
      state = AsyncData(after.copyWith(isImporting: false));
      rethrow;
    }
  }
}

final galleryControllerProvider =
    AsyncNotifierProvider<GalleryController, GalleryState>(
      GalleryController.new,
    );
