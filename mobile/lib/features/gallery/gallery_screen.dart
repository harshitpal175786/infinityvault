import 'package:flutter/scheduler.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';
import 'package:permission_handler/permission_handler.dart';

import '../../app/providers/app_providers.dart';
import '../../services/media_service/media_picker_service.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../../shared/widgets/media_tile.dart';
import '../albums/album_picker_sheet.dart';
import '../dashboard/profile_button.dart';
import '../media_viewer/media_viewer_screen.dart';
import '../tags/tag_picker_sheet.dart';
import '../organization/people_screen.dart';
import 'gallery_controller.dart';
import 'gallery_interaction.dart';
import 'timeline_grouping.dart';

class GalleryScreen extends ConsumerStatefulWidget {
  const GalleryScreen({super.key});

  @override
  ConsumerState<GalleryScreen> createState() => _GalleryScreenState();
}

class _GalleryScreenState extends ConsumerState<GalleryScreen>
    with SingleTickerProviderStateMixin {
  final _scrollController = ScrollController();
  final Set<String> _selectedIds = {};
  final Map<int, Offset> _activePointers = {};
  int? _columnOverride;
  double? _pinchStartDistance;
  int _pinchStartColumns = 3;
  final _scrubber = ValueNotifier<(double, String?)>((0, null));
  bool get _isScrubbing => _scrubber.value.$2 != null;
  int? _previewFrame;
  double _dragOrigin = 0;
  double _dragStartFraction = 0;
  double _windowStart = 0;
  double _windowEnd = 1;
  int _gestureId = 0;
  String? _anchorMonth;
  double _anchorFraction = 0;
  Object? _scaleSource;
  late TimelineScale _scale;
  final _monthLabels = <String, String>{};
  static final DateFormat _bucketFormat = DateFormat('MMM yyyy');

  @override
  void initState() {
    super.initState();
    _scrollController.addListener(_onScroll);
  }

  @override
  void dispose() {
    _edgeTicker.dispose();
    _cancelPreview();
    _scrubber.dispose();
    _scrollController
      ..removeListener(_onScroll)
      ..dispose();
    super.dispose();
  }

  void _onScroll() {
    if (!_scrollController.hasClients) return;
    final position = _scrollController.position;
    if (!_isScrubbing && position.pixels >= position.maxScrollExtent - 360) {
      ref.read(galleryControllerProvider.notifier).loadMore();
    }
    if (!_isScrubbing && position.maxScrollExtent > 0) {
      final local = (position.pixels / position.maxScrollExtent).clamp(
        0.0,
        1.0,
      );
      _scrubber.value = (
        _windowStart + local * (_windowEnd - _windowStart),
        null,
      );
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

  final _viewportKey = GlobalKey();
  Object? _timelineSource;
  List<TimelineSection> _sections = const [];
  Map<String, int> _itemIndex = const {};
  List<String> _ids = const [];
  GalleryRange? _range;
  Offset? _dragPoint;
  late final Ticker _edgeTicker = createTicker(_scrollEdge);
  Duration _lastTick = Duration.zero;
  double _edgeSpeed = 0;
  RenderBox? get _viewport =>
      _viewportKey.currentContext?.findRenderObject() as RenderBox?;

  void _beginRange(String id) {
    if (_activePointers.length == 1) _range = GalleryRange(id, _selectedIds);
    _toggleSelection(id);
  }

  void _endRange() {
    _edgeTicker.stop();
    _range = null;
    _dragPoint = null;
    _lastTick = Duration.zero;
  }

  void _extendRange(Offset global) {
    final box = _viewport;
    final range = _range;
    if (box == null ||
        range == null ||
        !box.hasSize ||
        box.size.width < 6 ||
        box.size.height < 2) {
      return;
    }
    _dragPoint = global;
    final point = box.globalToLocal(global);
    final height = box.size.height;
    final edge = (height / 5).clamp(1.0, 64.0);
    _edgeSpeed =
        ((point.dy - height + edge).clamp(0.0, edge) -
            (edge - point.dy).clamp(0.0, edge)) /
        edge *
        820;
    if (_edgeSpeed == 0) {
      _edgeTicker.stop();
      _lastTick = Duration.zero;
    } else if (!_edgeTicker.isActive) {
      _edgeTicker.start();
    }
    final id = GalleryCell.at(
      box,
      Offset(
        point.dx.clamp(3.0, box.size.width - 3),
        point.dy.clamp(1.0, height - 1),
      ),
    );
    if (id == null || id == range.end) return;
    final selected = range.extend(_ids, id);
    setState(
      () => _selectedIds
        ..clear()
        ..addAll(selected),
    );
  }

  void _scrollEdge(Duration elapsed) {
    final point = _dragPoint;
    if (!_scrollController.hasClients || point == null) {
      _endRange();
      return;
    }
    final seconds =
        (elapsed - _lastTick).inMicroseconds.clamp(0, 40000) / 1000000;
    _lastTick = elapsed;
    final position = _scrollController.position;
    final offset = (position.pixels + _edgeSpeed * seconds).clamp(
      0.0,
      position.maxScrollExtent,
    );
    if (offset != position.pixels) {
      _scrollController.jumpTo(offset);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _dragPoint == point) _extendRange(point);
      });
    }
  }

  void _changeDensity(int columns, int previous, {Offset? focus}) {
    if (columns == previous) return;
    final box = _viewport;
    double delta = 0;
    if (box != null && box.hasSize && _scrollController.hasClients) {
      // Ignore a sliver of the previous row when its center is offscreen.
      final point = focus == null
          ? Offset(8, (box.size.width - 2) / previous / 2)
          : box.globalToLocal(focus);
      String? id = GalleryCell.at(box, point);
      for (double y = 1; id == null && y < box.size.height; y += 12) {
        id = GalleryCell.at(box, Offset(8, y));
      }
      if (id != null) {
        delta = GalleryCell.densityDelta(
          _sections,
          id,
          box.size.width,
          previous,
          columns,
        );
      }
    }
    setState(() => _columnOverride = columns);
    if (delta == 0) return;
    final target = _scrollController.offset + delta;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          _scrollController.hasClients &&
          _columnOverride == columns) {
        _scrollController.jumpTo(
          target.clamp(0.0, _scrollController.position.maxScrollExtent),
        );
      }
    });
  }

  Future<void> _refresh() async {
    final cache = ref.read(telegramMediaCacheProvider).value;
    if (cache != null) {
      cache.clearFailedCache();
    } else {
      ref.read(storagePathsProvider).value?.thumbnailIndex.clear();
    }
    await ref.read(galleryControllerProvider.notifier).refresh();
  }

  void _cycleGridDensity(double width) {
    final choices = _columnChoicesForWidth(width);
    final current = _effectiveCrossAxisCount(width);
    final idx = choices.indexOf(current);
    final next = choices[(idx + 1) % choices.length];
    _changeDensity(next, current);
  }

  void _handlePointerDown(PointerDownEvent event, double width) {
    _activePointers[event.pointer] = event.position;
    if (_activePointers.length == 2) {
      _endRange();
      final pts = _activePointers.values.toList(growable: false);
      _pinchStartDistance = (pts[0] - pts[1]).distance;
      _pinchStartColumns = _effectiveCrossAxisCount(width);
    }
  }

  void _handlePointerMove(PointerMoveEvent event, double width) {
    if (!_activePointers.containsKey(event.pointer)) return;
    _activePointers[event.pointer] = event.position;
    if (_range != null) {
      _extendRange(event.position);
      return;
    }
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
    _changeDensity(
      clamped,
      _effectiveCrossAxisCount(width),
      focus: (pts[0] + pts[1]) / 2,
    );
  }

  void _handlePointerEnd(PointerEvent event) {
    _endRange();
    _activePointers.remove(event.pointer);
    if (_activePointers.length < 2) {
      _pinchStartDistance = null;
    }
  }

  void _updateScale(GalleryState gallery) {
    final months = gallery.dateBuckets;
    final source = months.isEmpty ? _sections : months;
    if (!identical(_scaleSource, source)) {
      _scaleSource = source;
      _scale = TimelineScale(
        months.isEmpty
            ? _sections.map((section) => section.items.length)
            : months.map((month) => month.count),
      );
    }

    // The visible page can be a small window into a much longer timeline.
    final month = gallery.activeJumpYearMonth;
    if (month == null) {
      _anchorMonth = null;
      _anchorFraction = 0;
    }
    _windowStart = month == _anchorMonth ? _anchorFraction : 0;
    _windowEnd = 1;
    if (months.length > 1 && gallery.nextCursor != null) {
      final index = month == null
          ? 0
          : months.indexWhere((m) => m.yearMonth == month);
      final loaded = _scale.loadedShare(index, gallery.items.length);
      _windowEnd = _windowStart + (1 - _windowStart) * loaded;
    }
  }

  String _formatYearMonth(String ym) {
    final parts = ym.split('-');
    if (parts.length != 2) return ym;
    final y = int.tryParse(parts[0]);
    final m = int.tryParse(parts[1]);
    if (y == null || m == null || m < 1 || m > 12) return ym;
    return _bucketFormat.format(DateTime(y, m, 1));
  }

  void _scrubToFraction(double fraction, GalleryState gallery) {
    if (!_isScrubbing) {
      _gestureId++;
      _dragStartFraction = _scrubber.value.$1;
      _dragOrigin = _scrollController.offset;
      // Cancel a fling once, even for dates outside the loaded window.
      if (_scrollController.position.isScrollingNotifier.value) {
        _scrollController.jumpTo(_dragOrigin);
      }
    }
    final index = _scale.indexAt(fraction);
    final months = gallery.dateBuckets;
    final label = months.isEmpty
        ? _sections[index].label
        : _monthLabels.putIfAbsent(
            months[index].yearMonth,
            () => _formatYearMonth(months[index].yearMonth),
          );
    _scrubber.value = (fraction, label);

    // Input events can outpace display refresh. Only lay out the latest
    // position each frame, never scroll through unrelated photos for a date
    // that has to be loaded from Drift.
    _previewFrame ??= SchedulerBinding.instance.scheduleFrameCallback((_) {
      _previewFrame = null;
      _previewLoaded(_scrubber.value.$1);
    });
  }

  void _previewLoaded(double fraction) {
    if (!_scrollController.hasClients ||
        _windowEnd <= _windowStart ||
        fraction < _windowStart ||
        fraction > _windowEnd) {
      return;
    }
    final local = (fraction - _windowStart) / (_windowEnd - _windowStart);
    final position = _scrollController.position;
    final target = local * position.maxScrollExtent;
    if (target != position.pixels) _scrollController.jumpTo(target);
  }

  void _cancelPreview() {
    final frame = _previewFrame;
    if (frame != null) {
      SchedulerBinding.instance.cancelFrameCallbackWithId(frame);
    }
    _previewFrame = null;
  }

  void _cancelScrub() {
    if (!_isScrubbing) return;
    _cancelPreview();
    if (_scrollController.hasClients) _scrollController.jumpTo(_dragOrigin);
    _scrubber.value = (_dragStartFraction, null);
  }

  Future<void> _finishScrub(GalleryState gallery) async {
    if (!_isScrubbing) return;
    _cancelPreview();
    final fraction = _scrubber.value.$1;
    if (gallery.dateBuckets.length <= 1) {
      _previewLoaded(fraction);
      _scrubber.value = (fraction, null);
      return;
    }

    final id = _gestureId;
    final month = gallery.dateBuckets[_scale.indexAt(fraction)].yearMonth;
    _scrubber.value = (fraction, null);
    final controller = ref.read(galleryControllerProvider.notifier);
    if (fraction == 0) {
      await controller.clearJumpToMonth();
    } else if (month != gallery.activeJumpYearMonth) {
      await controller.jumpToMonth(month);
    }
    if (!mounted || id != _gestureId) return;
    _anchorMonth = fraction == 0 ? null : month;
    _anchorFraction = fraction;
    _updateScale(ref.read(galleryControllerProvider).requireValue);
    _returnToTop(fraction);
  }

  void _returnToTop([double fraction = 0]) {
    if (!mounted) return;
    if (_scrollController.hasClients) _scrollController.jumpTo(0);
    _scrubber.value = (fraction, null);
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
    if (!identical(gallery.items, _timelineSource)) {
      _timelineSource = gallery.items;
      _sections = TimelineGrouping.groupByCaptureDate(gallery.items);
      _ids = [for (final item in gallery.items) item.id];
      _itemIndex = {for (var i = 0; i < _ids.length; i++) _ids[i]: i};
    }
    _updateScale(gallery);
    final sections = _sections;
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
                IconButton(
                  icon: const Icon(Icons.person_add_alt_outlined),
                  tooltip: 'Tag a person',
                  onPressed: () async {
                    final items = _selectedIds.toList();
                    await Navigator.of(context, rootNavigator: true).push<void>(
                      MaterialPageRoute(
                        builder: (_) => PeopleScreen(tagIds: items),
                      ),
                    );
                    if (mounted) setState(() => _selectedIds.clear());
                  },
                ),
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
              titleSpacing: 16,
              title: const FittedBox(
                fit: BoxFit.scaleDown,
                child: Text(
                  'InfinityVault',
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.6,
                  ),
                ),
              ),
              actions: [
                IconButton(
                  tooltip: 'Import',
                  onPressed: gallery.isImporting ? null : _showImportSheet,
                  icon: const Icon(Icons.add_rounded),
                ),
                IconButton(
                  tooltip: backupProgress?.isActive == true
                      ? 'Backup in progress'
                      : isConnected
                      ? 'Telegram connected'
                      : 'Connect Telegram',
                  onPressed: () => context.push(
                    backupProgress?.isActive == true
                        ? '/device-backup'
                        : '/telegram',
                  ),
                  icon: Icon(
                    backupProgress?.isActive == true
                        ? Icons.cloud_upload_outlined
                        : isConnected
                        ? Icons.cloud_outlined
                        : Icons.cloud_off_outlined,
                  ),
                ),
                PopupMenuButton<String>(
                  tooltip: 'View options',
                  icon: const Icon(Icons.tune_rounded),
                  onSelected: (option) {
                    final controller = ref.read(
                      galleryControllerProvider.notifier,
                    );
                    switch (option) {
                      case 'density':
                        _cycleGridDensity(width);
                      case 'sort':
                        controller.toggleSortOrder();
                      default:
                        controller.setQuickFilter(
                          GalleryQuickFilter.values.byName(option),
                        );
                    }
                  },
                  itemBuilder: (context) => [
                    for (final (filter, label) in [
                      (GalleryQuickFilter.all, 'All'),
                      (GalleryQuickFilter.photo, 'Photos'),
                      (GalleryQuickFilter.video, 'Videos'),
                    ])
                      CheckedPopupMenuItem(
                        value: filter.name,
                        checked: gallery.quickFilter == filter,
                        child: Text(label),
                      ),
                    const PopupMenuDivider(),
                    PopupMenuItem(
                      key: const Key('gallery_grid_density_button'),
                      value: 'density',
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: const Icon(Icons.grid_view_rounded),
                        title: Text('Grid · $crossAxisCount columns'),
                      ),
                    ),
                    PopupMenuItem(
                      value: 'sort',
                      child: ListTile(
                        contentPadding: EdgeInsets.zero,
                        leading: Icon(
                          gallery.sortOrder == MediaSortOrder.newest
                              ? Icons.arrow_downward_rounded
                              : Icons.arrow_upward_rounded,
                        ),
                        title: Text(
                          gallery.sortOrder == MediaSortOrder.newest
                              ? 'Show oldest first'
                              : 'Show newest first',
                        ),
                      ),
                    ),
                  ],
                ),
                const ProfileButton(),
                const SizedBox(width: 6),
              ],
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
          if (gallery.quickFilter != GalleryQuickFilter.all)
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: InputChip(
                  label: Text(
                    gallery.quickFilter == GalleryQuickFilter.photo
                        ? 'Photos only'
                        : 'Videos only',
                  ),
                  onDeleted: () => ref
                      .read(galleryControllerProvider.notifier)
                      .setQuickFilter(GalleryQuickFilter.all),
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
                    secondaryActionLabel: isConnected
                        ? 'Telegram backup'
                        : 'Connect Telegram',
                    onSecondaryAction: () => context.push('/telegram'),
                  );
                }

                final showScrubber =
                    gallery.dateBuckets.length > 1 ||
                    sections.length > 1 ||
                    gallery.items.length >= 12;
                return Stack(
                  children: [
                    Listener(
                      key: _viewportKey,
                      onPointerDown: (e) => _handlePointerDown(e, width),
                      onPointerMove: (e) => _handlePointerMove(e, width),
                      onPointerUp: _handlePointerEnd,
                      onPointerCancel: _handlePointerEnd,
                      child: RefreshIndicator(
                        onRefresh: _refresh,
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
                                      onPressed: () async {
                                        await ref
                                            .read(
                                              galleryControllerProvider
                                                  .notifier,
                                            )
                                            .clearJumpToMonth();
                                        _returnToTop();
                                      },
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
                                                      onOpen: (preview) {
                                                        Navigator.of(
                                                          context,
                                                          rootNavigator: true,
                                                        ).push(
                                                          MaterialPageRoute<
                                                            void
                                                          >(
                                                            builder: (_) =>
                                                                MediaViewerScreen(
                                                                  initialPreview:
                                                                      preview,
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
                                          _itemIndex[item.id] ?? 0;
                                      return RepaintBoundary(
                                        key: ValueKey(item.id),
                                        child: MetaData(
                                          metaData: GalleryCell(item.id),
                                          child: MediaTile(
                                            item: item,
                                            selected: _selectedIds.contains(
                                              item.id,
                                            ),
                                            onLongPress: () =>
                                                _beginRange(item.id),
                                            onOpen: (preview) {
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
                                                        initialPreview: preview,
                                                        initialItems:
                                                            gallery.items,
                                                        initialIndex: flatIndex,
                                                      ),
                                                ),
                                              );
                                            },
                                          ),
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
                          position: _scrubber,
                          onScrub: (f) => _scrubToFraction(f, gallery),
                          onScrubEnd: () => _finishScrub(gallery),
                          onScrubCancel: _cancelScrub,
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

class _TimelineScrubber extends StatefulWidget {
  const _TimelineScrubber({
    required this.position,
    required this.onScrub,
    required this.onScrubEnd,
    required this.onScrubCancel,
  });

  final ValueNotifier<(double, String?)> position;
  final ValueChanged<double> onScrub;
  final VoidCallback onScrubEnd;
  final VoidCallback onScrubCancel;

  @override
  State<_TimelineScrubber> createState() => _TimelineScrubberState();
}

class _TimelineScrubberState extends State<_TimelineScrubber> {
  static const _height = 36.0;
  double _grab = _height / 2;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;
    return LayoutBuilder(
      builder: (context, constraints) {
        final usable = (constraints.maxHeight - 32 - _height).clamp(
          1.0,
          double.infinity,
        );
        void move(double y) =>
            widget.onScrub(((y - _grab) / usable).clamp(0.0, 1.0));

        Widget handle(bool active) => RepaintBoundary(
          child: Container(
            key: const Key('timeline_scrubber_handle'),
            width: 28,
            height: _height,
            decoration: BoxDecoration(
              color: active
                  ? colors.primary
                  : colors.surfaceContainerHighest.withValues(alpha: 0.9),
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
              color: active ? colors.onPrimary : colors.onSurfaceVariant,
            ),
          ),
        );

        final idle = handle(false);
        final active = handle(true);
        return Stack(
          children: [
            Positioned(
              right: 2,
              top: 16,
              bottom: 16,
              width: 40,
              // Flutter can report an accepted drag as ended on cancellation.
              // Restore the original position before that end callback runs.
              child: Listener(
                onPointerCancel: (_) => widget.onScrubCancel(),
                child: GestureDetector(
                  key: const Key('timeline_scrubber_track'),
                  behavior: HitTestBehavior.translucent,
                  onVerticalDragDown: (details) {
                    final dy =
                        details.localPosition.dy -
                        widget.position.value.$1 * usable;
                    // Keep the point the user grabbed under their finger.
                    _grab = dy >= 0 && dy <= _height ? dy : _height / 2;
                  },
                  onVerticalDragStart: (details) =>
                      move(details.localPosition.dy),
                  onVerticalDragUpdate: (details) =>
                      move(details.localPosition.dy),
                  onVerticalDragEnd: (_) => widget.onScrubEnd(),
                  onVerticalDragCancel: widget.onScrubCancel,
                  child: Align(
                    alignment: Alignment.topRight,
                    child: ValueListenableBuilder<(double, String?)>(
                      valueListenable: widget.position,
                      builder: (_, value, _) => Transform.translate(
                        offset: Offset(-2, value.$1 * usable),
                        child: value.$2 == null ? idle : active,
                      ),
                    ),
                  ),
                ),
              ),
            ),
            Positioned(
              right: 52,
              top: 14,
              child: IgnorePointer(
                child: ValueListenableBuilder<(double, String?)>(
                  valueListenable: widget.position,
                  builder: (_, value, _) {
                    final label = value.$2;
                    if (label == null) return const SizedBox.shrink();
                    return Transform.translate(
                      offset: Offset(0, value.$1 * usable),
                      child: RepaintBoundary(
                        child: Material(
                          key: const Key('timeline_scrubber_pill'),
                          elevation: 4,
                          color: colors.inverseSurface,
                          borderRadius: BorderRadius.circular(20),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 8,
                            ),
                            child: Text(
                              label,
                              style: theme.textTheme.labelLarge?.copyWith(
                                color: colors.onInverseSurface,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                        ),
                      ),
                    );
                  },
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
