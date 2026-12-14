import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/repositories/media_repository.dart';
import '../../services/media_service/media_picker_service.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../../shared/widgets/media_tile.dart';
import '../albums/album_picker_sheet.dart';
import '../media_viewer/media_viewer_screen.dart';
import '../tags/tag_picker_sheet.dart';
import 'gallery_controller.dart';
import 'timeline_grouping.dart';

class GalleryScreen extends ConsumerStatefulWidget {
  const GalleryScreen({super.key});

  @override
  ConsumerState<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends ConsumerState<GalleryScreen> {
  final _scrollController = ScrollController();
  final Set<String> _selectedIds = {};
  final Map<int, Offset> _activePointers = {};
  int? _columnOverride;
  double? _pinchStartDistance;
  int _pinchStartColumns = 3;
  double _scrollFraction = 0;
  bool _isScrubbing = false;
  String? _scrubLabel;
  String? _scrubTargetYearMonth;
  static final DateFormat _bucketFormat = DateFormat('MMM yyyy');

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (position.pixels >= position.maxScrollExtent - 360) {
      ref.read(galleryControllerProvider.notifier).loadMore();
    }
    if (!_isScrubbing && position.maxScrollExtent > 0) {
      final fraction = (position.pixels / position.maxScrollExtent).clamp(
        0.0,
        1.0,
      );
      if ((fraction - _scrollFraction).abs() >= 0.02) {
        setState(() => _scrollFraction = fraction);
      }
    }
  }

  List<int> _columnChoicesForWidth(double width) {
    if (width >= 900) return const [4, 5, 6];
    if (width >= 600) return const [3, 4, 5];
    return const [3, 4, 5];
  }

  int _effectiveCrossAxisCount(double width) {
    final choices = _columnChoicesForWidth(width);
    final override = _columnOverride;
    if (override != null) {
      return override.clamp(choices.first, choices.last);
    }
    return width >= 900 ? 6 : (width >= 600 ? 4 : 3);
  }

  void _cycleGridDensity(double width) {
    final choices = _columnChoicesForWidth(width);
    final current = _effectiveCrossAxisCount(width);
    final idx = choices.indexOf(current);
    final next = choices[(idx + 1) % choices.length];
    setState(() => _columnOverride = next);
  }

  void _handlePointerDown(PointerDownEvent event, double width) {
    _activePointers[event.pointer] = event.position;
    if (_activePointers.length == 2) {
      final pts = _activePointers.values.toList(growable: false);
      _pinchStartDistance = (pts[0] - pts[1]).distance;
      _pinchStartColumns = _effectiveCrossAxisCount(width);
    }
  }

  void _handlePointerMove(PointerMoveEvent event, double width) {
    if (!_activePointers.containsKey(event.pointer)) return;
    _activePointers[event.pointer] = event.position;
    if (_activePointers.length != 2 ||
        _pinchStartDistance == null ||
        _pinchStartDistance! <= 10) {
      return;
    }
    final pts = _activePointers.values.toList(growable: false);
    final scale = (pts[0] - pts[1]).distance / _pinchStartDistance!;
    final choices = _columnChoicesForWidth(width);
    int target = _pinchStartColumns;
    if (scale >= 1.25) {
      target = _pinchStartColumns - 1;
    } else if (scale <= 0.78) {
      target = _pinchStartColumns + 1;
    }
    final clamped = target.clamp(choices.first, choices.last);
    if (clamped != _columnOverride) {
      setState(() => _columnOverride = clamped);
    }
  }

  void _handlePointerEnd(PointerEvent event) {
    _activePointers.remove(event.pointer);
    if (_activePointers.length < 2) {
      _pinchStartDistance = null;
    }
  }

  String _sectionLabelForFraction(
    List<TimelineSection> sections,
    double fraction,
  ) {
    if (sections.isEmpty) return '';
    final totalItems = sections.fold<int>(
      0,
      (sum, section) => sum + section.items.length,
    );
    if (totalItems <= 0) return sections.first.label;
    final targetItem = (fraction.clamp(0.0, 1.0) * (totalItems - 1)).round();
    var cursor = 0;
    for (final section in sections) {
      cursor += section.items.length;
      if (targetItem < cursor) {
        return section.label;
      }
    }
    return sections.last.label;
  }

  TimelineDateBucket? _bucketForFraction(
    List<TimelineDateBucket> buckets,
    double fraction,
  ) {
    if (buckets.isEmpty) return null;
    final total = buckets.fold<int>(0, (sum, b) => sum + b.count);
    if (total <= 0) return buckets.first;
    final target = (fraction.clamp(0.0, 1.0) * (total - 1)).round();
    var cursor = 0;
    for (final bucket in buckets) {
      cursor += bucket.count;
      if (target < cursor) return bucket;
    }
    return buckets.last;
  }

  String _formatYearMonth(String ym) {
    final parts = ym.split('-');
    if (parts.length != 2) return ym;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (y == null || m == null || m < 1 || m > 12) return ym;
    return _bucketFormat.format(DateTime(y, m, 1));
  }

  void _scrubToFraction(
    double fraction,
    List<TimelineSection> sections,
    List<TimelineDateBucket> buckets,
  ) {
    final clamped = fraction.clamp(0.0, 1.0);
    if (_scrollController.hasClients) {
      final maxExtent = _scrollController.position.maxScrollExtent;
      if (maxExtent > 0) {
        _scrollController.jumpTo(maxExtent * clamped);
      }
    }
    final bucket = _bucketForFraction(buckets, clamped);
    final label = bucket != null
        ? _formatYearMonth(bucket.yearMonth)
        : _sectionLabelForFraction(sections, clamped);
    setState(() {
      _isScrubbing = true;
      _scrollFraction = clamped;
      _scrubLabel = label;
      _scrubTargetYearMonth = bucket?.yearMonth;
    });
  }

  Future<void> _finishScrub(GalleryState gallery) async {
    final targetYm = _scrubTargetYearMonth;
    if (mounted) {
      setState(() => _isScrubbing = false);
    }
    if (targetYm == null || gallery.dateBuckets.length <= 1) return;
    final alreadyLoaded = gallery.items.any(
      (item) =>
          item.captureTime.length >= 7 &&
          item.captureTime.substring(0, 7) == targetYm,
    );
    if (!alreadyLoaded) {
      await ref.read(galleryControllerProvider.notifier).jumpToMonth(targetYm);
      if (_scrollController.hasClients) {
        _scrollController.jumpTo(0);
      }
    }
  }

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  Future<void> _batchUpdate({
    bool? favorite,
    bool? archived,
    bool? trashed,
    required String message,
  }) async {
    final repo = await ref.read(mediaRepositoryProvider.future);
    final ids = _selectedIds.toList();
    for (final id in ids) {
      await repo.updateMedia(
        id,
        isFavorite: favorite,
        isArchived: archived,
        trashed: trashed,
      );
    }
    if (!mounted) return;
    setState(() => _selectedIds.clear());
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text('$message (${ids.length})')));
  }

  Future<void> _showImportSheet() async {
    final source = await showModalBottomSheet<ImportSource>(
      context: context,
      builder: (context) => SafeArea(
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const ListTile(
                title: Text(
                  'Add to InfinityVault',
                  style: TextStyle(fontWeight: FontWeight.w600),
                ),
                subtitle: Text(
                  'Originals are copied locally and queued for Telegram',
                ),
              ),
              ListTile(
                leading: const Icon(Icons.photo_library_outlined),
                title: const Text('Photo & Video Picker'),
                subtitle: const Text('Select multiple photos and videos'),
                onTap: () =>
                    Navigator.of(context).pop(ImportSource.photoPicker),
              ),
              ListTile(
                leading: const Icon(Icons.folder_open_outlined),
                title: const Text('Browse Device Files'),
                subtitle: const Text('Pick media from Downloads or folders'),
                onTap: () => Navigator.of(context).pop(ImportSource.filesSaf),
              ),
              ListTile(
                leading: const Icon(Icons.backup_outlined),
                title: const Text('Device Folder Auto-Backup'),
                subtitle: const Text(
                  'Back up previous & new Camera, WhatsApp, and Screenshots folders',
                ),
                onTap: () {
                  Navigator.of(context).pop();
                  context.push('/device-backup');
                },
              ),
              const SizedBox(height: 8),
            ],
          ),
        ),
      ),
    );
    if (source == null || !mounted) return;
    await _runImport(source);
  }

  Future<void> _runImport(ImportSource source) async {
    try {
      final outcome = await ref
          .read(galleryControllerProvider.notifier)
          .pickAndImport(source);
      if (!mounted) return;

      if (outcome.permissionStatus == MediaPermissionStatus.denied) {
        ScaffoldMessenger.of(context)
          ..hideCurrentSnackBar()
          ..showSnackBar(
            const SnackBar(
              content: Text(
                'Media permission denied. Use Photo Picker or allow media access.',
              ),
            ),
          );
        return;
      }

      if (outcome.permissionStatus == MediaPermissionStatus.permanentlyDenied) {
        await showDialog<void>(
          context: context,
          builder: (context) => AlertDialog(
            title: const Text('Media access needed'),
            content: const Text(
              'Storage permission was permanently denied. Open Android Settings to allow access, or use the Android Photo Picker.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(context).pop(),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () {
                  Navigator.of(context).pop();
                  openAppSettings();
                },
                child: const Text('Open Settings'),
              ),
            ],
          ),
        );
        return;
      }

      final summary = outcome.summary;
      if (summary == null) return;

      final parts = <String>[];
      if (summary.imported > 0) {
        parts.add(
          '${summary.imported} ${summary.imported == 1 ? 'item' : 'items'} added',
        );
      }
      if (summary.duplicates > 0) {
        parts.add(
          '${summary.duplicates} duplicate${summary.duplicates == 1 ? '' : 's'} skipped',
        );
      }
      if (summary.failed > 0) {
        parts.add('${summary.failed} failed');
      }
      if (parts.isEmpty) return;

      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text(parts.join(' · '))));
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(content: Text('Import failed: $error')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final telegramAsync = ref.watch(telegramConnectionProvider);
    final isConnected = telegramAsync.value != null;
    final backupProgress = ref.watch(deviceBackupProgressProvider).value;
    final galleryAsync = ref.watch(galleryControllerProvider);
    final gallery = galleryAsync.value ?? const GalleryState();
    final sections = TimelineGrouping.groupByCaptureDate(gallery.items);
    final width = MediaQuery.sizeOf(context).width;
    final crossAxisCount = _effectiveCrossAxisCount(width);
    final selecting = _selectedIds.isNotEmpty;

    return Scaffold(
      appBar: selecting
          ? AppBar(
              leading: IconButton(
                tooltip: 'Clear selection',
                onPressed: () => setState(() => _selectedIds.clear()),
                icon: const Icon(Icons.close),
              ),
              title: Text('${_selectedIds.length} selected'),
              actions: [
                TextButton(
                  onPressed: () {
                    setState(() {
                      if (_selectedIds.length == gallery.items.length) {
                        _selectedIds.clear();
                      } else {
                        _selectedIds
                          ..clear()
                          ..addAll(gallery.items.map((e) => e.id));
                      }
                    });
                  },
                  child: Text(
                    _selectedIds.length == gallery.items.length
                        ? 'Clear'
                        : 'Select all',
                  ),
                ),
              ],
            )
          : AppBar(
              title: const Text('InfinityVault'),
              actions: [
                IconButton(
                  tooltip: 'Search & filters',
                  onPressed: () => context.push('/search'),
                  icon: const Icon(Icons.search),
                ),
                IconButton(
                  key: const Key('gallery_grid_density_button'),
                  tooltip: 'Grid density ($crossAxisCount columns)',
                  onPressed: () => _cycleGridDensity(width),
                  icon: const Icon(Icons.grid_view_rounded),
                ),
                IconButton(
                  tooltip: gallery.sortOrder == MediaSortOrder.newest
                      ? 'Newest first (tap for oldest)'
                      : 'Oldest first (tap for newest)',
                  onPressed: () => ref
                      .read(galleryControllerProvider.notifier)
                      .toggleSortOrder(),
                  icon: Icon(
                    gallery.sortOrder == MediaSortOrder.newest
                        ? Icons.arrow_downward_rounded
                        : Icons.arrow_upward_rounded,
                  ),
                ),
                IconButton(
                  tooltip: isConnected
                      ? 'Telegram connected'
                      : 'Connect Telegram',
                  onPressed: () => context.push('/telegram'),
                  icon: Icon(
                    isConnected
                        ? Icons.cloud_done_outlined
                        : Icons.cloud_off_outlined,
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'More views',
                  onSelected: (route) => context.push(route),
                  itemBuilder: (context) => const [
                    PopupMenuItem(
                      value: '/favorites',
                      child: ListTile(
                        leading: Icon(Icons.star_border_rounded),
                        title: Text('Favorites'),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                    PopupMenuItem(
                      value: '/archive',
                      child: ListTile(
                        leading: Icon(Icons.archive_outlined),
                        title: Text('Archive'),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                    PopupMenuItem(
                      value: '/trash',
                      child: ListTile(
                        leading: Icon(Icons.delete_outline),
                        title: Text('Trash'),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                    PopupMenuItem(
                      value: '/utilities',
                      child: ListTile(
                        leading: Icon(Icons.shield_outlined),
                        title: Text('Utilities'),
                        contentPadding: EdgeInsets.zero,
                      ),
                    ),
                  ],
                ),
              ],
            ),
      floatingActionButton: selecting
          ? null
          : FloatingActionButton.extended(
              heroTag: 'gallery_import_fab',
              onPressed: gallery.isImporting ? null : _showImportSheet,
              icon: const Icon(Icons.add_photo_alternate_outlined),
              label: const Text('Import'),
            ),
      bottomNavigationBar: selecting
          ? SafeArea(
              child: BottomAppBar(
                padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 4),
                child: Row(
                  children: [
                    _SelectionBarButton(
                      icon: Icons.collections_bookmark_outlined,
                      label: 'Album',
                      onTap: () async {
                        final ids = _selectedIds.toList();
                        await showAddToAlbumSheet(context, ref, ids);
                        if (mounted) setState(() => _selectedIds.clear());
                      },
                    ),
                    _SelectionBarButton(
                      icon: Icons.label_outline,
                      label: 'Tag',
                      onTap: () async {
                        final ids = _selectedIds.toList();
                        await showAddTagSheet(context, ref, ids);
                        if (mounted) setState(() => _selectedIds.clear());
                      },
                    ),
                    _SelectionBarButton(
                      icon: Icons.star_border_rounded,
                      label: 'Favorite',
                      onTap: () => _batchUpdate(
                        favorite: true,
                        message: 'Added to Favorites',
                      ),
                    ),
                    _SelectionBarButton(
                      icon: Icons.lock_outline_rounded,
                      label: 'Lock',
                      onTap: () async {
                        final ids = _selectedIds.toList();
                        final service = await ref.read(
                          lockedFolderServiceProvider.future,
                        );
                        await service.lockItems(ids);
                        await ref
                            .read(galleryControllerProvider.notifier)
                            .refresh();
                        if (!mounted) return;
                        setState(() => _selectedIds.clear());
                        ScaffoldMessenger.of(this.context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'Moved ${ids.length} item(s) to Locked Folder',
                            ),
                          ),
                        );
                      },
                    ),
                    _SelectionBarButton(
                      icon: Icons.archive_outlined,
                      label: 'Archive',
                      onTap: () => _batchUpdate(
                        archived: true,
                        message: 'Moved to Archive',
                      ),
                    ),
                    _SelectionBarButton(
                      icon: Icons.delete_outline,
                      label: 'Trash',
                      onTap: () => _batchUpdate(
                        trashed: true,
                        message: 'Moved to Trash',
                      ),
                    ),
                  ],
                ),
              ),
            )
          : null,
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  FilterChip(
                    label: const Text('All'),
                    selected: gallery.quickFilter == GalleryQuickFilter.all,
                    onSelected: (_) => ref
                        .read(galleryControllerProvider.notifier)
                        .setQuickFilter(GalleryQuickFilter.all),
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Photos'),
                    selected: gallery.quickFilter == GalleryQuickFilter.photo,
                    onSelected: (_) => ref
                        .read(galleryControllerProvider.notifier)
                        .setQuickFilter(GalleryQuickFilter.photo),
                  ),
                  const SizedBox(width: 8),
                  FilterChip(
                    label: const Text('Videos'),
                    selected: gallery.quickFilter == GalleryQuickFilter.video,
                    onSelected: (_) => ref
                        .read(galleryControllerProvider.notifier)
                        .setQuickFilter(GalleryQuickFilter.video),
                  ),
                ],
              ),
            ),
          ),
          if (backupProgress != null && backupProgress.isActive)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Container(
                padding: const EdgeInsets.symmetric(
                  horizontal: 12,
                  vertical: 8,
                ),
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.primaryContainer,
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Row(
                      children: [
                        Icon(
                          Icons.cloud_upload_outlined,
                          size: 16,
                          color: Theme.of(context)
                              .colorScheme
                              .onPrimaryContainer,
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(
                            backupProgress.message ??
                                'Synced ${backupProgress.importedCount} • Scanned ${backupProgress.scannedCount}',
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: Theme.of(context).textTheme.bodySmall,
                          ),
                        ),
                        TextButton(
                          onPressed: () => context.push('/device-backup'),
                          child: const Text('Details'),
                        ),
                      ],
                    ),
                    if (backupProgress.scannedCount > 0)
                      LinearProgressIndicator(
                        value:
                            ((backupProgress.importedCount +
                                        backupProgress.duplicateCount +
                                        backupProgress.failedCount) /
                                    backupProgress.scannedCount)
                                .clamp(0.0, 1.0),
                      ),
                  ],
                ),
              ),
            ),
          if (gallery.isImporting)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(
                    value: gallery.importTotal > 0
                        ? gallery.importCompleted / gallery.importTotal
                        : null,
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Importing ${gallery.importCompleted} of ${gallery.importTotal}…',
                    style: Theme.of(context).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
          Expanded(
            child: galleryAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (error, _) => EmptyStateView(
                icon: Icons.error_outline,
                title: 'Could not load library',
                subtitle: error.toString(),
                primaryActionLabel: 'Retry',
                onPrimaryAction: () =>
                    ref.read(galleryControllerProvider.notifier).refresh(),
              ),
              data: (_) {
                if (sections.isEmpty) {
                  return EmptyStateView(
                    icon: Icons.photo_library_outlined,
                    title: gallery.quickFilter == GalleryQuickFilter.all
                        ? 'Your vault is empty'
                        : 'No matching items',
                    subtitle: gallery.quickFilter == GalleryQuickFilter.all
                        ? 'Import photos and videos from your phone, or restore an existing library from Telegram Saved Messages.'
                        : 'Try switching back to All or importing new media.',
                    primaryActionLabel: 'Import media',
                    onPrimaryAction: _showImportSheet,
                    secondaryActionLabel: 'Connect Telegram',
                    onSecondaryAction: () => context.push('/telegram'),
                  );
                }

                final itemIndexById = <String, int>{
                  for (var i = 0; i < gallery.items.length; i++)
                    gallery.items[i].id: i,
                };
                final showScrubber =
                    gallery.dateBuckets.length > 1 ||
                    sections.length > 1 ||
                    gallery.items.length >= 12;
                return Stack(
                  children: [
                    Listener(
                      onPointerDown: (e) => _handlePointerDown(e, width),
                      onPointerMove: (e) => _handlePointerMove(e, width),
                      onPointerUp: _handlePointerEnd,
                      onPointerCancel: _handlePointerEnd,
                      child: RefreshIndicator(
                        onRefresh: () => ref
                            .read(galleryControllerProvider.notifier)
                            .refresh(),
                        child: CustomScrollView(
                          controller: _scrollController,
                          scrollCacheExtent: const ScrollCacheExtent.pixels(
                            600,
                          ),
                          physics: const AlwaysScrollableScrollPhysics(
                            parent: BouncingScrollPhysics(),
                          ),
                          slivers: [
                            if (gallery.activeJumpYearMonth != null)
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    8,
                                    16,
                                    4,
                                  ),
                                  child: Align(
                                    alignment: Alignment.centerLeft,
                                    child: InputChip(
                                      avatar: const Icon(
                                        Icons.history_rounded,
                                        size: 18,
                                      ),
                                      label: Text(
                                        'From ${_formatYearMonth(gallery.activeJumpYearMonth!)} · Back to latest',
                                      ),
                                      onPressed: () => ref
                                          .read(
                                            galleryControllerProvider.notifier,
                                          )
                                          .clearJumpToMonth(),
                                    ),
                                  ),
                                ),
                              ),
                            if (gallery.memories.isNotEmpty &&
                                gallery.activeJumpYearMonth == null)
                              SliverToBoxAdapter(
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding: const EdgeInsets.fromLTRB(
                                        16,
                                        12,
                                        16,
                                        8,
                                      ),
                                      child: Text(
                                        'On This Day',
                                        style: Theme.of(context)
                                            .textTheme
                                            .titleSmall
                                            ?.copyWith(
                                              fontWeight: FontWeight.w700,
                                            ),
                                      ),
                                    ),
                                    SizedBox(
                                      height: 118,
                                      child: ListView.separated(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 16,
                                        ),
                                        scrollDirection: Axis.horizontal,
                                        itemCount: gallery.memories.length,
                                        separatorBuilder: (_, _) =>
                                            const SizedBox(width: 8),
                                        itemBuilder: (context, index) {
                                          final memory =
                                              gallery.memories[index];
                                          final yr =
                                              memory.captureTime.length >= 4
                                              ? memory.captureTime.substring(
                                                  0,
                                                  4,
                                                )
                                              : '';
                                          return SizedBox(
                                            width: 100,
                                            child: GestureDetector(
                                              onTap: () {
                                                Navigator.of(
                                                  context,
                                                  rootNavigator: true,
                                                ).push(
                                                  MaterialPageRoute<void>(
                                                    builder: (_) =>
                                                        MediaViewerScreen(
                                                          initialItems:
                                                              gallery.memories,
                                                          initialIndex: index,
                                                        ),
                                                  ),
                                                );
                                              },
                                              child: ClipRRect(
                                                borderRadius:
                                                    BorderRadius.circular(14),
                                                child: Stack(
                                                  fit: StackFit.expand,
                                                  children: [
                                                    MediaTile(
                                                      item: memory,
                                                      selected: false,
                                                      onTap: () {
                                                        Navigator.of(
                                                          context,
                                                          rootNavigator: true,
                                                        ).push(
                                                          MaterialPageRoute<
                                                            void
                                                          >(
                                                            builder: (_) =>
                                                                MediaViewerScreen(
                                                                  initialItems:
                                                                      gallery
                                                                          .memories,
                                                                  initialIndex:
                                                                      index,
                                                                ),
                                                          ),
                                                        );
                                                      },
                                                      onLongPress: () {},
                                                    ),
                                                    if (yr.isNotEmpty)
                                                      Positioned(
                                                        left: 6,
                                                        bottom: 6,
                                                        child: Container(
                                                          padding:
                                                              const EdgeInsets.symmetric(
                                                                horizontal: 6,
                                                                vertical: 2,
                                                              ),
                                                          decoration: BoxDecoration(
                                                            color:
                                                                Colors.black54,
                                                            borderRadius:
                                                                BorderRadius.circular(
                                                                  8,
                                                                ),
                                                          ),
                                                          child: Text(
                                                            yr,
                                                            style:
                                                                const TextStyle(
                                                                  color: Colors
                                                                      .white,
                                                                  fontSize: 10,
                                                                  fontWeight:
                                                                      FontWeight
                                                                          .w600,
                                                                ),
                                                          ),
                                                        ),
                                                      ),
                                                  ],
                                                ),
                                              ),
                                            ),
                                          );
                                        },
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            for (final section in sections) ...[
                              SliverToBoxAdapter(
                                child: Padding(
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    16,
                                    16,
                                    8,
                                  ),
                                  child: Text(
                                    section.label,
                                    style: Theme.of(context)
                                        .textTheme
                                        .titleSmall
                                        ?.copyWith(fontWeight: FontWeight.w600),
                                  ),
                                ),
                              ),
                              SliverPadding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 2,
                                ),
                                sliver: SliverGrid(
                                  gridDelegate:
                                      SliverGridDelegateWithFixedCrossAxisCount(
                                        crossAxisCount: crossAxisCount,
                                        mainAxisSpacing: 2,
                                        crossAxisSpacing: 2,
                                      ),
                                  delegate: SliverChildBuilderDelegate(
                                    (context, index) {
                                      final item = section.items[index];
                                      final flatIndex =
                                          itemIndexById[item.id] ?? 0;
                                      return RepaintBoundary(
                                        child: MediaTile(
                                          item: item,
                                          selected: _selectedIds.contains(
                                            item.id,
                                          ),
                                          onLongPress: () =>
                                              _toggleSelection(item.id),
                                          onTap: () {
                                            if (selecting) {
                                              _toggleSelection(item.id);
                                              return;
                                            }
                                            Navigator.of(
                                              context,
                                              rootNavigator: true,
                                            ).push(
                                              MaterialPageRoute<void>(
                                                builder: (_) =>
                                                    MediaViewerScreen(
                                                      initialItems:
                                                          gallery.items,
                                                      initialIndex: flatIndex,
                                                    ),
                                              ),
                                            );
                                          },
                                        ),
                                      );
                                    },
                                    childCount: section.items.length,
                                    addAutomaticKeepAlives: false,
                                    addRepaintBoundaries: false,
                                  ),
                                ),
                              ),
                            ],
                            if (gallery.isLoadingMore)
                              const SliverToBoxAdapter(
                                child: Padding(
                                  padding: EdgeInsets.all(20),
                                  child: Center(
                                    child: CircularProgressIndicator(),
                                  ),
                                ),
                              ),
                            const SliverToBoxAdapter(
                              child: SizedBox(height: 88),
                            ),
                          ],
                        ),
                      ),
                    ),
                    if (showScrubber)
                      Positioned.fill(
                        child: _TimelineScrubber(
                          fraction: _scrollFraction,
                          isScrubbing: _isScrubbing,
                          activeLabel: _scrubLabel,
                          onScrub: (f) => _scrubToFraction(
                            f,
                            sections,
                            gallery.dateBuckets,
                          ),
                          onScrubEnd: () => _finishScrub(gallery),
                        ),
                      ),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}

class _TimelineScrubber extends StatelessWidget {
  const _TimelineScrubber({
    required this.fraction,
    required this.isScrubbing,
    required this.activeLabel,
    required this.onScrub,
    required this.onScrubEnd,
  });

  final double fraction;
  final bool isScrubbing;
  final String? activeLabel;
  final ValueChanged<double> onScrub;
  final VoidCallback onScrubEnd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        const handleSize = 36.0;
        final trackHeight = (constraints.maxHeight - 32).clamp(
          handleSize,
          double.infinity,
        );
        final usable = (trackHeight - handleSize).clamp(1.0, double.infinity);
        final top = 16 + fraction.clamp(0.0, 1.0) * usable;

        return Stack(
          children: [
            if (isScrubbing && activeLabel != null && activeLabel!.isNotEmpty)
              Positioned(
                right: 52,
                top: (top - 2).clamp(8.0, constraints.maxHeight - 44),
                child: Material(
                  key: const Key('timeline_scrubber_pill'),
                  elevation: 4,
                  color: theme.colorScheme.inverseSurface,
                  borderRadius: BorderRadius.circular(20),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    child: Text(
                      activeLabel!,
                      style: theme.textTheme.labelLarge?.copyWith(
                        color: theme.colorScheme.onInverseSurface,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ),
              ),
            Positioned(
              right: 2,
              top: 16,
              bottom: 16,
              width: 34,
              child: GestureDetector(
                key: const Key('timeline_scrubber_track'),
                behavior: HitTestBehavior.translucent,
                onVerticalDragStart: (details) => onScrub(
                  ((details.localPosition.dy - handleSize / 2) / usable).clamp(
                    0.0,
                    1.0,
                  ),
                ),
                onVerticalDragUpdate: (details) => onScrub(
                  ((details.localPosition.dy - handleSize / 2) / usable).clamp(
                    0.0,
                    1.0,
                  ),
                ),
                onVerticalDragEnd: (_) => onScrubEnd(),
                onVerticalDragCancel: onScrubEnd,
                child: Stack(
                  children: [
                    Positioned(
                      right: 2,
                      top: (top - 16).clamp(0.0, usable),
                      child: Container(
                        width: 28,
                        height: handleSize,
                        decoration: BoxDecoration(
                          color: isScrubbing
                              ? theme.colorScheme.primary
                              : theme.colorScheme.surfaceContainerHighest
                                    .withValues(alpha: 0.9),
                          borderRadius: BorderRadius.circular(14),
                          boxShadow: const [
                            BoxShadow(
                              blurRadius: 4,
                              color: Colors.black26,
                              offset: Offset(0, 1),
                            ),
                          ],
                        ),
                        child: Icon(
                          Icons.unfold_more_rounded,
                          size: 16,
                          color: isScrubbing
                              ? theme.colorScheme.onPrimary
                              : theme.colorScheme.onSurfaceVariant,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}

class _SelectionBarButton extends StatelessWidget {
  const _SelectionBarButton({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(8),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 4),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, size: 20),
              const SizedBox(height: 2),
              Text(
                label,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 11),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
