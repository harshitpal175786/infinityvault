import 'dart:async';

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
    this.onTap,
    this.onLongPress,
    this.selected = false,
  });

  final MediaItem item;
  final VoidCallback? onTap;
  final VoidCallback? onLongPress;
  final bool selected;

  @override
  ConsumerState<MediaTile> createState() => _MediaTileState();
}

class _MediaTileState extends ConsumerState<MediaTile> {
  StreamSubscription<String>? _thumbSub;
  int _thumbVersion = 0;

  @override
  void initState() {
    super.initState();
    _scheduleRemoteThumbIfNeeded();
  }

  @override
  void didUpdateWidget(covariant MediaTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id ||
        oldWidget.item.thumbState != widget.item.thumbState) {
      _thumbSub?.cancel();
      _thumbSub = null;
      _scheduleRemoteThumbIfNeeded();
    }
  }

  @override
  void dispose() {
    _thumbSub?.cancel();
    super.dispose();
  }

  void _scheduleRemoteThumbIfNeeded() {
    final item = widget.item;
    if (item.telegramMessageId == null || item.thumbState == 'failed') return;

    final paths = ref.read(storagePathsProvider).value;
    if (paths != null && paths.thumbnailFile(item.id).existsSync()) {
      return;
    }

    unawaited(_attachAndRequestRemoteThumb(item));
  }

  Future<void> _attachAndRequestRemoteThumb(MediaItem item) async {
    try {
      final cache = await ref.read(telegramMediaCacheProvider.future);
      if (!mounted || widget.item.id != item.id) return;
      _thumbSub?.cancel();
      _thumbSub = cache.thumbnailReadyStream
          .where((id) => id == item.id)
          .listen((_) {
            if (mounted) {
              setState(() => _thumbVersion += 1);
            }
          });
      cache.requestThumbnail(item);
    } catch (_) {
      // Cache unavailable in isolated tests that do not stub Telegram cache.
    }
  }

  @override
  Widget build(BuildContext context) {
    final item = widget.item;
    final paths = ref.watch(storagePathsProvider).value;
    final colors = Theme.of(context).colorScheme;
    final vaultColors = Theme.of(context).extension<VaultColors>();

    return Material(
      color: colors.surfaceContainerHighest,
      clipBehavior: Clip.antiAlias,
      borderRadius: BorderRadius.circular(4),
      child: InkWell(
        onTap: widget.onTap,
        onLongPress: widget.onLongPress,
        child: Stack(
          fit: StackFit.expand,
          children: [
            _buildImageLayer(paths, colors),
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

  Widget _buildImageLayer(StoragePaths? paths, ColorScheme colors) {
    final item = widget.item;
    if (paths == null) {
      return const Center(child: Icon(Icons.image_outlined, size: 20));
    }

    final thumb = paths.thumbnailFile(item.id);
    if (thumb.existsSync()) {
      return Image.file(
        thumb,
        key: ValueKey('thumb_${item.id}_$_thumbVersion'),
        fit: BoxFit.cover,
        cacheWidth: 360,
        filterQuality: FilterQuality.low,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _fallbackTile(colors),
      );
    }

    final micro = paths.microThumbnailFile(item.id);
    if (micro.existsSync()) {
      return Image.file(
        micro,
        key: ValueKey('micro_${item.id}_$_thumbVersion'),
        fit: BoxFit.cover,
        filterQuality: FilterQuality.low,
        gaplessPlayback: true,
        errorBuilder: (_, _, _) => _fallbackTile(colors),
      );
    }

    if (item.mediaType == 'photo') {
      final original = paths.resolveLocal(item.localPath);
      if (original.existsSync()) {
        return Image.file(
          original,
          fit: BoxFit.cover,
          cacheWidth: 360,
          filterQuality: FilterQuality.low,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _fallbackTile(colors),
        );
      }
      final ext = item.originalName.contains('.')
          ? '.${item.originalName.split('.').last.toLowerCase()}'
          : '';
      final cached = paths.telegramCacheFile(item.id, ext);
      if (cached.existsSync()) {
        return Image.file(
          cached,
          fit: BoxFit.cover,
          cacheWidth: 400,
          gaplessPlayback: true,
          errorBuilder: (_, _, _) => _fallbackTile(colors),
        );
      }
    }

    return _fallbackTile(colors);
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
