import 'dart:async';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import '../../core/storage/storage_paths.dart';
import '../../services/telegram_service/telegram_media_cache.dart';

/// Android checks the active network rather than just the presence of Wi-Fi.
/// Unknown, metered and unsupported networks permit explicit requests only.
final photoPrefetchAllowedProvider = Provider<Future<bool> Function()>((ref) {
  return () async {
    try {
      return await const MethodChannel('dev.infinityvault/media_tools')
              .invokeMethod<bool>('canPrefetchPhotos') ??
          false;
    } on Exception {
      return false;
    }
  };
});

ImageProvider screenPhoto(File file, Size size, double ratio) => ResizeImage(
  FileImage(file),
  width: (size.width * ratio).ceil().clamp(1, 4096),
  height: (size.height * ratio).ceil().clamp(1, 4096),
  policy: ResizeImagePolicy.fit,
);

/// Keyed by media ID. Neighbor pages can display a local preview as they enter
/// the viewport, but only the settled page initiates an original download.
class ViewerPhotoPage extends ConsumerStatefulWidget {
  const ViewerPhotoPage({
    super.key,
    required this.item,
    required this.active,
    required this.neighbors,
    required this.paths,
    required this.initialPreview,
    required this.onTap,
    required this.onZoomChanged,
  });

  final MediaItem item;
  final bool active;
  final List<MediaItem> neighbors;
  final StoragePaths? paths;
  final ImageProvider? initialPreview;
  final VoidCallback onTap;
  final ValueChanged<bool> onZoomChanged;

  @override
  ConsumerState<ViewerPhotoPage> createState() => _ViewerPhotoPageState();
}

class _ViewerPhotoPageState extends ConsumerState<ViewerPhotoPage> {
  final _transformController = TransformationController();
  TapDownDetails? _doubleTapDetails;
  bool _isZoomedLocal = false;
  ImageProvider? _preview;
  File? _original;
  TelegramMediaCache? _cache;
  VoidCallback? _release;
  VoidCallback? _unlisten;
  Timer? _prefetchTimer;
  int _generation = 0;
  bool _downloading = false;
  int? _percent;
  String? _failure;
  bool _frameReady = false;

  @override
  void initState() {
    super.initState();
    _bind();
  }

  @override
  void didUpdateWidget(ViewerPhotoPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.paths != widget.paths) {
      _stop();
      _original = null;
      _frameReady = false;
      _bind();
    } else if (oldWidget.active != widget.active) {
      if (widget.active) {
        _load();
      } else {
        _stop();
      }
    }
  }

  void _bind() {
    _unlisten?.call();
    _preview = widget.initialPreview;
    final paths = widget.paths;
    if (paths == null) return;
    final id = widget.item.id;
    _unlisten = paths.thumbnailIndex.listen(id, () {
      final file = paths.thumbnailIndex.lookup(id);
      if (file != null && mounted && !_frameReady) {
        setState(() => _preview = FileImage(file));
      }
    });
    if (_preview == null) {
      final thumb = paths.thumbnailIndex.lookup(id);
      if (thumb != null) {
        _preview = FileImage(thumb);
      } else {
        unawaited(_readPreview(paths, id));
      }
    }
    if (widget.active) _load();
  }

  Future<void> _readPreview(StoragePaths paths, String id) async {
    try {
      final file =
          await paths.thumbnailIndex.probe(id, paths.thumbnailFile(id)) ??
          paths.microThumbnailFile(id);
      if (await file.exists() &&
          mounted &&
          paths == widget.paths &&
          !_frameReady &&
          _preview == null) {
        setState(() => _preview = FileImage(file));
      }
    } on FileSystemException {
      // An unavailable preview does not prevent loading the original.
    }
  }

  void _stop() {
    _generation++;
    _prefetchTimer?.cancel();
    _cache?.stopProgress(widget.item.id, _progress);
    _release?.call();
    _release = null;
    _downloading = false;
    _percent = null;
  }

  void _progress(int bytes, int total) {
    if (!mounted || !widget.active || total <= 0) return;
    final percent = (bytes * 100 / total).round().clamp(0, 100);
    if (percent != _percent) setState(() => _percent = percent);
  }

  bool _current(int generation) =>
      mounted && widget.active && _generation == generation;

  Future<void> _load() async {
    _stop();
    final generation = _generation;
    final item = widget.item;
    try {
      final cache = await ref.read(telegramMediaCacheProvider.future);
      if (!_current(generation)) return;
      _cache = cache;
      _release = cache.protectOriginal(item);
      final existing = cache.findCachedOriginal(item);
      if (existing != null) {
        setState(() {
          _original = existing;
          _failure = null;
        });
        if (_frameReady) _scheduleNeighbors();
        return;
      }
      if (item.telegramMessageId == null) {
        setState(() => _failure = 'Original unavailable on this device');
        return;
      }
      final online = await ref
          .read(networkConnectivityGatewayProvider)
          .hasNetworkConnection();
      if (!_current(generation)) return;
      if (!online) {
        setState(() => _failure = 'Offline · Connect to load the original');
        return;
      }
      setState(() {
        _failure = null;
        _downloading = true;
      });
      final file = await cache.ensureLocalOriginal(item, onProgress: _progress);
      if (!_current(generation)) return;
      setState(() {
        _original = file;
        _downloading = false;
      });
    } on Exception {
      if (!_current(generation)) return;
      setState(() {
        _downloading = false;
        _failure = 'Could not load original';
      });
    }
  }

  void _scheduleNeighbors() {
    _prefetchTimer?.cancel();
    if (!widget.active || widget.neighbors.isEmpty) return;
    final generation = _generation;
    _prefetchTimer = Timer(const Duration(milliseconds: 450), () async {
      if (!_current(generation)) return;
      final allowed = ref.read(photoPrefetchAllowedProvider);
      for (final neighbor in widget.neighbors) {
        if (!_current(generation)) return;
        if (neighbor.mediaType != 'photo' ||
            neighbor.telegramMessageId == null) {
          continue;
        }
        if (!await allowed() || !mounted || !_current(generation)) return;
        if (ModalRoute.of(context)?.isCurrent != true ||
            WidgetsBinding.instance.lifecycleState !=
                AppLifecycleState.resumed) {
          return;
        }
        await _cache!.prefetchPhoto(neighbor);
      }
    });
  }

  void _releaseFullDecode() {
    final file = _original;
    if (file == null) return;
    final key = FileImage(file);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final cache = PaintingBinding.instance.imageCache;
      if (!cache.statusForKey(key).live) cache.evict(key, includeLive: false);
    });
  }

  @override
  void dispose() {
    _unlisten?.call();
    _stop();
    _releaseFullDecode();
    _transformController.dispose();
    super.dispose();
  }

  void _setZoom(bool zoomed) {
    if (zoomed == _isZoomedLocal) return;
    setState(() => _isZoomedLocal = zoomed);
    if (!zoomed) _releaseFullDecode();
    widget.onZoomChanged(zoomed);
  }

  void _handleDoubleTap() {
    if (_isZoomedLocal) {
      _transformController.value = Matrix4.identity();
      _setZoom(false);
      return;
    }
    const scale = 2.5;
    final focal = _doubleTapDetails?.localPosition ?? Offset.zero;
    _transformController.value = Matrix4.identity()
      ..translateByDouble(
        -focal.dx * (scale - 1),
        -focal.dy * (scale - 1),
        0,
        1,
      )
      ..scaleByDouble(scale, scale, 1, 1);
    _setZoom(true);
  }

  Widget _placeholder() {
    const missing = Icon(Icons.image_outlined, size: 48, color: Colors.white38);
    final preview = _preview;
    if (preview == null) return missing;
    return Image(
      key: const Key('viewer_preview'),
      image: preview,
      fit: BoxFit.contain,
      gaplessPlayback: true,
      errorBuilder: (_, _, _) => missing,
    );
  }

  Widget _photo(BuildContext context) {
    final file = _original;
    if (file == null) return _placeholder();
    return Image(
      key: const Key('viewer_original'),
      image: _isZoomedLocal
          ? FileImage(file)
          : screenPhoto(
              file,
              MediaQuery.sizeOf(context),
              MediaQuery.devicePixelRatioOf(context),
            ),
      fit: BoxFit.contain,
      filterQuality: _isZoomedLocal ? FilterQuality.high : FilterQuality.medium,
      gaplessPlayback: true,
      frameBuilder: (_, child, frame, _) {
        if (!_frameReady && frame == null) return _placeholder();
        if (!_frameReady) {
          _frameReady = true;
          _scheduleNeighbors();
        }
        return child;
      },
      errorBuilder: (_, _, _) => Stack(
        fit: StackFit.expand,
        children: [_placeholder(), _retry('Cannot decode this photo')],
      ),
    );
  }

  Widget _retry(String message) => Positioned(
    bottom: 104,
    left: 12,
    right: 12,
    child: Center(
      child: ActionChip(
        avatar: const Icon(Icons.refresh),
        label: Text('$message · Retry', maxLines: 2),
        onPressed: () {
          if (!widget.active) return;
          setState(() {
            _failure = null;
            _frameReady = false;
            _original = null;
          });
          _load();
        },
      ),
    ),
  );

  @override
  Widget build(BuildContext context) {
    return Stack(
      fit: StackFit.expand,
      children: [
        GestureDetector(
          onTap: widget.onTap,
          onDoubleTapDown: (details) => _doubleTapDetails = details,
          onDoubleTap: _handleDoubleTap,
          child: InteractiveViewer(
            transformationController: _transformController,
            panEnabled: _isZoomedLocal,
            minScale: 1,
            maxScale: 5,
            onInteractionEnd: (_) =>
                _setZoom(_transformController.value.getMaxScaleOnAxis() > 1.05),
            child: _photo(context),
          ),
        ),
        if (_failure != null) _retry(_failure!),
        if (_downloading)
          Positioned(
            bottom: 104,
            left: 0,
            right: 0,
            child: Center(
              child: Chip(
                avatar: const Icon(Icons.cloud_download_outlined, size: 18),
                label: Text(
                  _percent == null
                      ? 'Loading original…'
                      : 'Loading original… $_percent%',
                ),
              ),
            ),
          ),
      ],
    );
  }
}
