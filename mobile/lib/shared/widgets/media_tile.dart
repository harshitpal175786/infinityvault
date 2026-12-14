import 'dart:async';
import 'dart:io';

import 'package:flutter/rendering.dart';
import 'package:path/path.dart' as p;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../app/theme/app_theme.dart';
import '../../core/database/app_database.dart';
import '../../core/storage/storage_paths.dart';

class MediaTile extends ConsumerStatefulWidget {
  const MediaTile({
    super.key,
    required this.item,
    this.onOpen,
    this.onLongPress,
    this.selected = false,
  });

  final MediaItem item;
  final ValueChanged<ImageProvider?>? onOpen;
  final VoidCallback? onLongPress;
  final bool selected;

  @override
  ConsumerState<MediaTile> createState() => _MediaTileState();
}

class _MediaTileState extends ConsumerState<MediaTile> {
  StoragePaths? _paths;
  VoidCallback? _unsubscribe;
  ScrollPosition? _scroll;
  File? _file;
  ImageProvider? _preview;
  int _generation = 0;
  bool _checkingVisibility = false;
  bool _retried = false;

  @override
  void initState() {
    super.initState();
    ref.listenManual(storagePathsProvider, (_, next) {
      if (mounted && next.value != _paths) _bind(next.value);
    }, fireImmediately: true);
  }

  @override
  void didUpdateWidget(covariant MediaTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    final before = oldWidget.item;
    final after = widget.item;
    if (before.id != after.id ||
        before.telegramMessageId != after.telegramMessageId ||
        before.localPath != after.localPath ||
        before.thumbState != after.thumbState) {
      _bind(_paths);
    }
  }

  @override
  void dispose() {
    _unsubscribe?.call();
    _stopWaiting();
    super.dispose();
  }

  void _bind(StoragePaths? paths) {
    _unsubscribe?.call();
    _paths = paths;
    _preview = null;
    _retried = false;
    _unsubscribe = paths?.thumbnailIndex.listen(widget.item.id, () {
      if (!mounted) return;
      _retried = false;
      _resolve();
    });
    _resolve();
  }

  void _resolve() {
    _stopWaiting();
    final generation = ++_generation;
    final paths = _paths;
    final item = widget.item;
    final known = paths?.thumbnailIndex.lookup(item.id);
    setState(() => _file = known);
    if (known == null && paths != null) {
      unawaited(_load(paths, item, generation));
    }
  }

  Future<void> _load(StoragePaths paths, MediaItem item, int generation) async {
    try {
      final thumb = await paths.thumbnailIndex.probe(
        item.id,
        paths.thumbnailFile(item.id),
      );
      if (!mounted || generation != _generation) return;
      if (thumb != null) {
        setState(() => _file = thumb);
        return;
      }
      final ext = p.extension(item.originalName).toLowerCase();
      for (final candidate in [
        if (item.telegramMessageId != null) paths.microThumbnailFile(item.id),
        if (item.mediaType == 'photo') ...[
          paths.resolveLocal(item.localPath),
          paths.telegramCacheFile(
            item.id,
            ext.length > 12 ? ext.substring(0, 12) : ext,
          ),
        ],
        if (item.telegramMessageId == null) paths.microThumbnailFile(item.id),
      ]) {
        final exists = await candidate.exists();
        if (!mounted || generation != _generation) return;
        if (exists) {
          setState(() => _file = candidate);
          break;
        }
      }
    } on FileSystemException {
      // A disconnected volume can still have a Telegram preview.
    }
    if (!mounted ||
        generation != _generation ||
        item.telegramMessageId == null) {
      return;
    }
    _scroll = Scrollable.maybeOf(context)?.position;
    _scroll?.addListener(_checkVisibility);
    _checkVisibility();
  }

  void _stopWaiting() {
    _scroll?.removeListener(_checkVisibility);
    _scroll = null;
  }

  // Sliver cache children should not take download slots from visible tiles.
  void _checkVisibility() {
    if (_checkingVisibility) return;
    _checkingVisibility = true;
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      _checkingVisibility = false;
      if (!mounted) return;
      if (generation != _generation) {
        if (_scroll != null) _checkVisibility();
        return;
      }
      final box = context.findRenderObject() as RenderBox?;
      if (box == null || !box.attached || !box.hasSize) return;
      final viewport = RenderAbstractViewport.maybeOf(box);
      if (viewport != null) {
        final bounds = MatrixUtils.transformRect(
          box.getTransformTo(viewport),
          box.paintBounds,
        );
        if (!viewport.paintBounds.overlaps(bounds)) return;
      }
      _stopWaiting();
      try {
        final cache = await ref.read(telegramMediaCacheProvider.future);
        if (mounted && generation == _generation) {
          cache.requestThumbnail(widget.item, visibleOnly: true);
        }
      } catch (_) {
        // Keep the offline preview until the next refresh.
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  void _recoverMissing(File failed) {
    if (_retried || failed != _file) return;
    _retried = true;
    final generation = _generation;
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      if (!mounted || generation != _generation || await failed.exists()) {
        return;
      }
      if (mounted && generation == _generation) {
        _paths?.thumbnailIndex.invalidate(widget.item.id);
      }
    });
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final colors = Theme.of(context).colorScheme;
    final vaultColors = Theme.of(context).extension<VaultColors>();

    return Material(
      color: colors.surfaceContainerHighest,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(4),
      child: InkWell(
        onTap: widget.onOpen == null
            ? null
            : () => widget.onOpen!(_file == null ? null : _preview),
        onLongPress: widget.onLongPress,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _buildImageLayer(colors),
            if (item.mediaType == 'video')
              Positioned(
                right: 6,
                bottom: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.play_arrow_rounded,
                        size: 13,
                        color: Colors.white,
                      ),
                      if (item.duration != null) ...[
                        const SizedBox(width: 2),
                        Text(
                          _formatDuration(item.duration!),
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            if (item.isFavorite)
              const Positioned(
                left: 6,
                bottom: 6,
                child: Icon(Icons.star_rounded, size: 16, color: Colors.white),
              ),
            Positioned(
              top: 6,
              right: 6,
              child: _SyncStatusBadge(
                status: item.uploadStatus,
                fileState: item.fileState,
                hasRemoteBackup: item.telegramMessageId != null,
                vaultColors: vaultColors,
              ),
            ),
            if (widget.selected)
              Positioned.fill(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: colors.primary.withValues(alpha: 0.28),
                    border: Border.all(color: colors.primary, width: 2.5),
                  ),
                  child: Align(
                    alignment: Alignment.topLeft,
                    child: Padding(
                      padding: const EdgeInsets.all(6),
                      child: Icon(
                        Icons.check_circle,
                        size: 20,
                        color: colors.primary,
                      ),
                    ),
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _buildImageLayer(ColorScheme colors) {
    final file = _file;
    if (file == null) return _fallbackTile(colors);
    final ratio = MediaQuery.devicePixelRatioOf(context);
    return LayoutBuilder(
      builder: (context, constraints) {
        final edge = (constraints.biggest.longestSide * ratio).ceil().clamp(
          1,
          400,
        );
        _preview = ResizeImage(
          FileImage(file),
          width: edge,
          height: edge,
          policy: ResizeImagePolicy.fit,
        );
        return Image(
          key: ValueKey(widget.item.id),
          image: _preview!,
          fit: BoxFit.cover,
          filterQuality: FilterQuality.low,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) {
            _recoverMissing(file);
            return _fallbackTile(colors);
          },
        );
      },
    );
  }

  Widget _fallbackTile(ColorScheme colors) {
    final item = widget.item;
    final isRemote = item.fileState == 'remote_only';
    return Container(
      color: colors.surfaceContainerHighest,
      child: Center(
        child: Icon(
          isRemote
              ? Icons.cloud_download_outlined
              : (item.mediaType == 'video'
                    ? Icons.videocam_outlined
                    : Icons.image_outlined),
          color: colors.onSurfaceVariant,
        ),
      ),
    );
  }

  static String _formatDuration(double seconds) {
    final total = seconds.round().clamp(0, 86400);
    final m = total ~/ 60;
    final s = (total % 60).toString().padLeft(2, '0');
    return '$m:$s';
  }
}

class _SyncStatusBadge extends StatelessWidget {
  const _SyncStatusBadge({
    required this.status,
    required this.fileState,
    required this.hasRemoteBackup,
    required this.vaultColors,
  });

  final String status;
  final String fileState;
  final bool hasRemoteBackup;
  final VaultColors? vaultColors;

  @override
  Widget build(BuildContext context) {
    final (IconData? icon, Color? color) = switch ((
      fileState,
      status,
      hasRemoteBackup,
    )) {
      ('remote_only', _, true) => (Icons.cloud_outlined, Colors.white),
      (_, 'backed_up', true) => (
        Icons.cloud_done_rounded,
        vaultColors?.success ?? Colors.greenAccent,
      ),
      (_, 'uploading', _) => (
        Icons.cloud_upload_rounded,
        Theme.of(context).colorScheme.primaryContainer,
      ),
      (_, 'failed', _) => (
        Icons.cloud_off_rounded,
        vaultColors?.danger ?? Colors.redAccent,
      ),
      (_, 'queued', false) => (Icons.cloud_queue_rounded, Colors.white70),
      _ => (null, null),
    };
    if (icon == null || color == null) return const SizedBox.shrink();

    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.45),
        shape: BoxShape.circle,
      ),
      child: Icon(icon, size: 12, color: color),
    );
  }
}
