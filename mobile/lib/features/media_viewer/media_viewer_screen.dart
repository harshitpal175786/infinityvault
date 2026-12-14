import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import 'viewer_photo_page.dart';
import 'photo_editor_screen.dart';
import 'video_player_surface.dart';
import 'viewer_info_sheet.dart';

class MediaViewerScreen extends ConsumerStatefulWidget {
  const MediaViewerScreen({
    super.key,
    required this.initialItems,
    this.initialIndex = 0,
    this.initialPreview,
  });

  final List<MediaItem> initialItems;
  final int initialIndex;
  final ImageProvider? initialPreview;

  @override
  ConsumerState<MediaViewerScreen> createState() => _MediaViewerScreenState();
}

class _MediaViewerScreenState extends ConsumerState<MediaViewerScreen> {
  late final PageController _pageController;
  late List<MediaItem> _items;
  late int _currentIndex;
  bool _chromeVisible = true;
  bool _isZoomed = false;
  double _dragOffsetY = 0;
  late final String? _initialId;
  Timer? _settleTimer;
  bool _settled = true;
  bool _openingEditor = false;

  bool _onPageScroll(ScrollNotification event) {
    if (event.depth != 0 || event.metrics.axis != Axis.horizontal) return false;
    if (event is ScrollStartNotification) {
      _settleTimer?.cancel();
      if (_settled) setState(() => _settled = false);
    } else if (event is ScrollEndNotification) {
      _settleTimer?.cancel();
      _settleTimer = Timer(const Duration(milliseconds: 120), () {
        if (mounted) setState(() => _settled = true);
      });
    }
    return false;
  }

  void _handleVerticalDragUpdate(DragUpdateDetails details) {
    if (_isZoomed) return;
    setState(() {
      _dragOffsetY = (_dragOffsetY + details.delta.dy).clamp(-220.0, 260.0);
    });
  }

  void _handleVerticalDragEnd(DragEndDetails details, MediaItem item) {
    if (_isZoomed) return;
    final velocity = details.velocity.pixelsPerSecond.dy;
    final offset = _dragOffsetY;
    setState(() => _dragOffsetY = 0);

    if (offset > 110 || velocity > 700) {
      Navigator.of(context).pop();
      return;
    }
    if (offset < -70 || velocity < -700) {
      _openInfo(item);
    }
  }

  @override
  void initState() {
    super.initState();
    _items = List<MediaItem>.of(widget.initialItems);
    _currentIndex = widget.initialIndex.clamp(
      0,
      _items.isEmpty ? 0 : _items.length - 1,
    );
    _initialId = _currentItem?.id;
    _pageController = PageController(initialPage: _currentIndex);
  }

  @override
  void dispose() {
    _settleTimer?.cancel();
    _pageController.dispose();
    super.dispose();
  }

  MediaItem? get _currentItem =>
      _items.isEmpty ? null : _items[_currentIndex.clamp(0, _items.length - 1)];

  Future<void> _toggleFavorite(MediaItem item) async {
    final repo = await ref.read(mediaRepositoryProvider.future);
    final updated = await repo.updateMedia(
      item.id,
      isFavorite: !item.isFavorite,
    );
    if (updated == null || !mounted) return;
    setState(() => _items[_currentIndex] = updated);
  }

  Future<void> _toggleArchive(MediaItem item) async {
    final repo = await ref.read(mediaRepositoryProvider.future);
    final updated = await repo.updateMedia(
      item.id,
      isArchived: !item.isArchived,
    );
    if (updated == null || !mounted) return;
    setState(() => _items[_currentIndex] = updated);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          updated.isArchived ? 'Moved to Archive' : 'Restored from Archive',
        ),
      ),
    );
  }

  Future<void> _moveToTrash(MediaItem item) async {
    final repo = await ref.read(mediaRepositoryProvider.future);
    await repo.updateMedia(item.id, trashed: true);
    if (!mounted) return;
    _removeCurrentFromPager('Moved to Trash');
  }

  Future<void> _restoreFromTrash(MediaItem item) async {
    final repo = await ref.read(mediaRepositoryProvider.future);
    await repo.updateMedia(item.id, trashed: false);
    if (!mounted) return;
    _removeCurrentFromPager('Restored to library');
  }

  Future<void> _permanentlyDelete(MediaItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete forever?'),
        content: Text(
          'This removes "${item.originalName}" permanently from your local vault.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete forever'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final mediaService = await ref.read(mediaServiceProvider.future);
    await mediaService.permanentlyDelete(item.id);
    if (!mounted) return;
    _removeCurrentFromPager('Deleted permanently');
  }

  void _removeCurrentFromPager(String notice) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(notice)));

    if (_items.length <= 1) {
      Navigator.of(context).pop();
      return;
    }
    setState(() {
      _items.removeAt(_currentIndex);
      if (_currentIndex >= _items.length) {
        _currentIndex = _items.length - 1;
      }
    });
  }

  Future<void> _openInfo(MediaItem item) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (_) =>
          ViewerInfoSheet(item: item, onEdit: () => _openEdit(item)),
    );
  }

  Future<void> _openPhotoEditor(MediaItem item) async {
    if (_openingEditor) return;
    setState(() => _openingEditor = true);
    VoidCallback? release;
    bool current() => mounted && _currentItem?.id == item.id;
    try {
      final cache = await ref.read(telegramMediaCacheProvider.future);
      if (!mounted || !current()) return;
      release = cache.protectOriginal(item);
      var source = cache.findCachedOriginal(item);
      if (source == null && item.telegramMessageId != null) {
        final fetch = await showDialog<bool>(
          context: context,
          builder: (dialog) => AlertDialog(
            title: const Text('Download original to edit?'),
            content: const Text(
              'Edits use the full photo and save a separate copy.',
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialog, false),
                child: const Text('Cancel'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialog, true),
                child: const Text('Download'),
              ),
            ],
          ),
        );
        if (fetch != true || !current()) return;
        source = await cache.ensureLocalOriginal(item);
      }
      if (!mounted || !current()) return;
      if (source == null) throw const FileSystemException('Missing original');
      final file = source;
      final saved = await Navigator.of(context).push<MediaItem>(
        MaterialPageRoute<MediaItem>(
          builder: (_) => PhotoEditorScreen(item: item, sourceFile: file),
        ),
      );
      if (!mounted || saved == null || !current()) return;
      setState(() {
        _items.insert(_currentIndex + 1, saved);
        _currentIndex += 1;
        _isZoomed = false;
      });
      _pageController.jumpToPage(_currentIndex);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Saved edited copy: ${saved.originalName}')),
      );
    } on Exception catch (_) {
      if (mounted && current()) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Could not download the original. Check your connection and retry.',
            ),
          ),
        );
      }
    } finally {
      release?.call();
      if (mounted) setState(() => _openingEditor = false);
    }
  }

  Future<void> _runOcrScan(MediaItem item) async {
    final paths = await ref.read(storagePathsProvider.future);
    File? source;
    final original = paths.resolveLocal(item.localPath);
    if (original.existsSync()) {
      source = original;
    } else if (item.telegramMessageId != null) {
      final cache = await ref.read(telegramMediaCacheProvider.future);
      source = cache.findCachedOriginal(item);
    }
    if (source == null || !mounted) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Original photo unavailable locally for OCR scan.'),
          ),
        );
      }
      return;
    }
    final ocr = await ref.read(ocrServiceProvider.future);
    final text = await ocr.scanAndIndexFile(
      mediaId: item.id,
      imageFile: source,
    );
    if (!mounted) return;
    if (text.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No readable text detected.')),
      );
      return;
    }
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Text Detected (Indexed for Search)'),
        content: SingleChildScrollView(child: SelectableText(text)),
        actions: [
          FilledButton(
            onPressed: () => Navigator.of(dialogContext).pop(),
            child: const Text('Done'),
          ),
        ],
      ),
    );
  }

  Future<void> _openEdit(MediaItem item) async {
    final result = await showDialog<EditMetadataResult>(
      context: context,
      builder: (_) => EditMetadataDialog(item: item),
    );
    if (result == null) return;
    final repo = await ref.read(mediaRepositoryProvider.future);
    final updated = await repo.updateMedia(
      item.id,
      description: result.description,
      folderPath: result.folderPath,
      captureTime: result.captureTime,
    );
    if (updated == null || !mounted) return;
    setState(() => _items[_currentIndex] = updated);
  }

  @override
  Widget build(BuildContext context) {
    final item = _currentItem;
    if (item == null) {
      return const Scaffold(
        backgroundColor: Colors.black,
        body: Center(
          child: Text('No media', style: TextStyle(color: Colors.white)),
        ),
      );
    }

    final paths = ref.watch(storagePathsProvider).value;
    final isTrashed = item.trashedAt != null;

    final dragDismissRatio = _dragOffsetY > 0
        ? (_dragOffsetY / 260.0).clamp(0.0, 0.7)
        : 0.0;
    final backdropAlpha = (1.0 - dragDismissRatio).clamp(0.3, 1.0);
    final dragScale = (1.0 - dragDismissRatio * 0.2).clamp(0.85, 1.0);

    return Scaffold(
      backgroundColor: Colors.black.withValues(alpha: backdropAlpha),
      body: Stack(
        children: [
          GestureDetector(
            key: const Key('viewer_vertical_gesture_surface'),
            behavior: HitTestBehavior.translucent,
            onVerticalDragUpdate: _handleVerticalDragUpdate,
            onVerticalDragEnd: (details) =>
                _handleVerticalDragEnd(details, item),
            onVerticalDragCancel: () => setState(() => _dragOffsetY = 0),
            child: Transform.translate(
              offset: Offset(0, _dragOffsetY),
              child: Transform.scale(
                scale: dragScale,
                child: NotificationListener<ScrollNotification>(
                  onNotification: _onPageScroll,
                  child: PageView.builder(
                    controller: _pageController,
                    physics: _isZoomed
                        ? const NeverScrollableScrollPhysics()
                        : const PageScrollPhysics(),
                    itemCount: _items.length,
                    onPageChanged: (index) {
                      setState(() {
                        _currentIndex = index;
                        _isZoomed = false;
                        _dragOffsetY = 0;
                      });
                    },
                    itemBuilder: (context, index) {
                      final pageItem = _items[index];
                      if (pageItem.mediaType == 'video') {
                        if (index != _currentIndex || !_settled) {
                          return const SizedBox.expand();
                        }
                        return VideoPlayerSurface(
                          item: pageItem,
                          onTapSurface: () =>
                              setState(() => _chromeVisible = !_chromeVisible),
                        );
                      }
                      return ViewerPhotoPage(
                        key: ValueKey(pageItem.id),
                        item: pageItem,
                        active: _settled && index == _currentIndex,
                        neighbors: [
                          if (index + 1 < _items.length) _items[index + 1],
                          if (index > 0) _items[index - 1],
                        ],
                        initialPreview: pageItem.id == _initialId
                            ? widget.initialPreview
                            : null,
                        paths: paths,
                        onTap: () =>
                            setState(() => _chromeVisible = !_chromeVisible),
                        onZoomChanged: (zoomed) {
                          if (index == _currentIndex && zoomed != _isZoomed) {
                            setState(() => _isZoomed = zoomed);
                          }
                        },
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
          if (_chromeVisible)
            Positioned(
              top: 0,
              left: 0,
              right: 0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.7),
                      Colors.transparent,
                    ],
                  ),
                ),
                child: SafeArea(
                  bottom: false,
                  child: Row(
                    children: [
                      IconButton(
                        color: Colors.white,
                        onPressed: () => Navigator.of(context).pop(),
                        icon: const Icon(Icons.arrow_back),
                      ),
                      Expanded(
                        child: Text(
                          item.originalName,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                      if (item.mediaType == 'photo') ...[
                        IconButton(
                          tooltip: 'Edit photo',
                          color: Colors.white,
                          onPressed: _openingEditor
                              ? null
                              : () => _openPhotoEditor(item),
                          icon: const Icon(Icons.tune_rounded),
                        ),
                        IconButton(
                          tooltip: 'Scan text (OCR)',
                          color: Colors.white,
                          onPressed: () => _runOcrScan(item),
                          icon: const Icon(Icons.document_scanner_outlined),
                        ),
                      ],
                      IconButton(
                        tooltip: 'Edit details',
                        color: Colors.white,
                        onPressed: () => _openEdit(item),
                        icon: const Icon(Icons.edit_outlined),
                      ),
                      IconButton(
                        tooltip: 'Info',
                        color: Colors.white,
                        onPressed: () => _openInfo(item),
                        icon: const Icon(Icons.info_outline),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (_chromeVisible)
            Positioned(
              bottom: 0,
              left: 0,
              right: 0,
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.bottomCenter,
                    end: Alignment.topCenter,
                    colors: [
                      Colors.black.withValues(alpha: 0.75),
                      Colors.transparent,
                    ],
                  ),
                ),
                child: SafeArea(
                  top: false,
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 8),
                    child: isTrashed
                        ? Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: [
                              _ViewerAction(
                                icon: Icons.restore_from_trash,
                                label: 'Restore',
                                onTap: () => _restoreFromTrash(item),
                              ),
                              _ViewerAction(
                                icon: Icons.delete_forever,
                                label: 'Delete forever',
                                onTap: () => _permanentlyDelete(item),
                              ),
                            ],
                          )
                        : Row(
                            mainAxisAlignment: MainAxisAlignment.spaceEvenly,
                            children: [
                              _ViewerAction(
                                icon: item.isFavorite
                                    ? Icons.star_rounded
                                    : Icons.star_border_rounded,
                                label: item.isFavorite
                                    ? 'Favorited'
                                    : 'Favorite',
                                onTap: () => _toggleFavorite(item),
                              ),
                              _ViewerAction(
                                icon: item.isArchived
                                    ? Icons.unarchive_outlined
                                    : Icons.archive_outlined,
                                label: item.isArchived
                                    ? 'Unarchive'
                                    : 'Archive',
                                onTap: () => _toggleArchive(item),
                              ),
                              _ViewerAction(
                                icon: Icons.delete_outline,
                                label: 'Trash',
                                onTap: () => _moveToTrash(item),
                              ),
                            ],
                          ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}

class _ViewerAction extends StatelessWidget {
  const _ViewerAction({
    required this.icon,
    required this.label,
    required this.onTap,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return InkWell(
      borderRadius: BorderRadius.circular(12),
      onTap: onTap,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, color: Colors.white),
            const SizedBox(height: 4),
            Text(
              label,
              style: const TextStyle(color: Colors.white, fontSize: 12),
            ),
          ],
        ),
      ),
    );
  }
}
