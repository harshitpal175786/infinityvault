import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import '../../core/storage/storage_paths.dart';
import 'photo_editor_screen.dart';
import 'video_player_surface.dart';
import 'viewer_info_sheet.dart';

class MediaViewerScreen extends ConsumerStatefulWidget {
  const MediaViewerScreen({
    super.key,
    required this.initialItems,
    this.initialIndex = 0,
  });

  final List<MediaItem> initialItems;
  final int initialIndex;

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
    _pageController = PageController(initialPage: _currentIndex);
  }

  @override
  void dispose() {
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
            content: Text('Download the original photo first to edit it.'),
          ),
        );
      }
      return;
    }
    final saved = await Navigator.of(context).push<MediaItem>(
      MaterialPageRoute<MediaItem>(
        builder: (_) => PhotoEditorScreen(item: item, sourceFile: source!),
      ),
    );
    if (saved == null || !mounted) return;
    setState(() {
      _items.insert(_currentIndex + 1, saved);
      _currentIndex += 1;
    });
    _pageController.jumpToPage(_currentIndex);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Saved edited copy: ${saved.originalName}')),
    );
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
                      return VideoPlayerSurface(
                        item: pageItem,
                        onTapSurface: () =>
                            setState(() => _chromeVisible = !_chromeVisible),
                      );
                    }
                    return _ZoomablePhotoPage(
                      item: pageItem,
                      paths: paths,
                      onTap: () =>
                          setState(() => _chromeVisible = !_chromeVisible),
                      onZoomChanged: (zoomed) {
                        if (zoomed != _isZoomed) {
                          setState(() => _isZoomed = zoomed);
                        }
                      },
                    );
                  },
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
                          onPressed: () => _openPhotoEditor(item),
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

class _ZoomablePhotoPage extends ConsumerStatefulWidget {
  const _ZoomablePhotoPage({
    required this.item,
    required this.paths,
    required this.onTap,
    required this.onZoomChanged,
  });

  final MediaItem item;
  final StoragePaths? paths;
  final VoidCallback onTap;
  final ValueChanged<bool> onZoomChanged;

  @override
  ConsumerState<_ZoomablePhotoPage> createState() => _ZoomablePhotoPageState();
}

class _ZoomablePhotoPageState extends ConsumerState<_ZoomablePhotoPage> {
  final _transformController = TransformationController();
  TapDownDetails? _doubleTapDetails;
  File? _displayedOriginal;

  void _releaseOriginal() {
    final original = _displayedOriginal;
    _displayedOriginal = null;
    if (original == null) return;
    final key = FileImage(original);
    final cache = PaintingBinding.instance.imageCache;
    if (!cache.statusForKey(key).live) cache.evict(key, includeLive: false);
  }

  File? _remoteCachedFile;
  bool _downloadingRemote = false;
  double? _downloadProgress;
  bool _isZoomedLocal = false;

  @override
  void initState() {
    super.initState();
    _maybeDownloadRemote();
  }

  @override
  void didUpdateWidget(covariant _ZoomablePhotoPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      _releaseOriginal();
      _remoteCachedFile = null;
      _downloadingRemote = false;
      _downloadProgress = null;
      _maybeDownloadRemote();
    }
  }

  File? _cachedOriginalFile(StoragePaths paths) {
    final ext = p.extension(widget.item.originalName).toLowerCase();
    final safeExt = ext.length > 12 ? ext.substring(0, 12) : ext;
    final cached = paths.telegramCacheFile(widget.item.id, safeExt);
    return cached.existsSync() ? cached : null;
  }

  Future<void> _maybeDownloadRemote() async {
    final paths = widget.paths;
    final requestedId = widget.item.id;
    if (paths == null || widget.item.telegramMessageId == null) return;
    final original = paths.resolveLocal(widget.item.localPath);
    if (original.existsSync()) return;
    final existingCache = _cachedOriginalFile(paths);
    if (existingCache != null) {
      if (mounted) setState(() => _remoteCachedFile = existingCache);
      return;
    }

    setState(() {
      _downloadingRemote = true;
      _downloadProgress = null;
    });
    try {
      final cache = await ref.read(telegramMediaCacheProvider.future);
      if (!mounted || requestedId != widget.item.id) return;
      final downloaded = await cache.ensureLocalOriginal(
        widget.item,
        onProgress: (sent, total) {
          if (!mounted || requestedId != widget.item.id || total <= 0) return;
          setState(() => _downloadProgress = (sent / total).clamp(0.0, 1.0));
        },
      );
      if (mounted && requestedId == widget.item.id) {
        setState(() {
          _remoteCachedFile = downloaded;
          _downloadingRemote = false;
          _downloadProgress = null;
        });
      }
    } catch (_) {
      if (mounted && requestedId == widget.item.id) {
        setState(() {
          _downloadingRemote = false;
          _downloadProgress = null;
        });
      }
    }
  }

  @override
  void dispose() {
    _releaseOriginal();
    _transformController.dispose();
    super.dispose();
  }

  void _handleDoubleTap() {
    final scale = _transformController.value.getMaxScaleOnAxis();
    if (scale > 1.05) {
      _transformController.value = Matrix4.identity();
      setState(() => _isZoomedLocal = false);
      widget.onZoomChanged(false);
    } else {
      const targetScale = 2.5;
      final focal = _doubleTapDetails?.localPosition;
      final Matrix4 matrix;
      if (focal != null) {
        final tx = -focal.dx * (targetScale - 1.0);
        final ty = -focal.dy * (targetScale - 1.0);
        matrix = Matrix4.identity()
          ..translateByDouble(tx, ty, 0, 1)
          ..scaleByDouble(targetScale, targetScale, 1, 1);
      } else {
        matrix = Matrix4.diagonal3Values(targetScale, targetScale, 1.0);
      }
      _transformController.value = matrix;
      setState(() => _isZoomedLocal = true);
      widget.onZoomChanged(true);
    }
  }

  @override
  Widget build(BuildContext context) {
    File? displayFile = _remoteCachedFile;
    var isFullRes = displayFile != null;
    if (displayFile == null && widget.paths != null) {
      final original = widget.paths!.resolveLocal(widget.item.localPath);
      if (original.existsSync()) {
        displayFile = original;
        isFullRes = true;
      } else {
        final cached = _cachedOriginalFile(widget.paths!);
        if (cached != null) {
          displayFile = cached;
          isFullRes = true;
        } else {
          final thumb = widget.paths!.thumbnailFile(widget.item.id);
          if (thumb.existsSync()) displayFile = thumb;
        }
      }
    }

    if (isFullRes) _displayedOriginal = displayFile;
    return GestureDetector(
      onTap: widget.onTap,
      onDoubleTapDown: (details) => _doubleTapDetails = details,
      onDoubleTap: _handleDoubleTap,
      child: Stack(
        fit: StackFit.expand,
        children: [
          InteractiveViewer(
            transformationController: _transformController,
            panEnabled: _isZoomedLocal,
            minScale: 1.0,
            maxScale: 5.0,
            onInteractionEnd: (_) {
              final scale = _transformController.value.getMaxScaleOnAxis();
              final zoomed = scale > 1.05;
              if (zoomed != _isZoomedLocal) {
                setState(() => _isZoomedLocal = zoomed);
              }
              widget.onZoomChanged(zoomed);
            },
            child: Center(
              child: displayFile != null
                  ? Image.file(
                      displayFile,
                      key: ValueKey(
                        '${widget.item.id}_${isFullRes ? 'hd' : 'thumb'}',
                      ),
                      fit: BoxFit.contain,
                      gaplessPlayback: true,
                      filterQuality: isFullRes
                          ? FilterQuality.high
                          : FilterQuality.low,
                      errorBuilder: (_, _, _) => const Icon(
                        Icons.broken_image_outlined,
                        size: 56,
                        color: Colors.white54,
                      ),
                    )
                  : const Icon(
                      Icons.image_not_supported_outlined,
                      size: 56,
                      color: Colors.white54,
                    ),
            ),
          ),
          if (_downloadingRemote)
            Positioned(
              bottom: 100,
              left: 0,
              right: 0,
              child: Center(
                child: Chip(
                  avatar: SizedBox(
                    width: 14,
                    height: 14,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      value: _downloadProgress,
                    ),
                  ),
                  label: Text(
                    _downloadProgress != null
                        ? 'Loading full-res… ${(_downloadProgress! * 100).round()}%'
                        : 'Loading full-res original…',
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }
}
