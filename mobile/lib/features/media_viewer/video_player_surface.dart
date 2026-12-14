import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';

class VaultVideoState {
  const VaultVideoState({
    this.duration = Duration.zero,
    this.position = Duration.zero,
    this.isPlaying = false,
    this.volume = 1.0,
    this.aspectRatio = 16 / 9,
  });

  final Duration duration;
  final Duration position;
  final bool isPlaying;
  final double volume;
  final double aspectRatio;
}

abstract interface class VaultVideoController {
  ValueListenable<VaultVideoState> get stateListenable;
  Future<void> initialize();
  Future<void> play();
  Future<void> pause();
  Future<void> seekTo(Duration position);
  Future<void> setVolume(double volume);
  Future<void> dispose();
  Widget buildView();
}

class PluginVaultVideoController implements VaultVideoController {
  PluginVaultVideoController(File file)
    : _controller = VideoPlayerController.file(file),
      _state = ValueNotifier(const VaultVideoState()) {
    _controller.addListener(_sync);
  }

  final VideoPlayerController _controller;
  final ValueNotifier<VaultVideoState> _state;

  void _sync() {
    final v = _controller.value;
    _state.value = VaultVideoState(
      duration: v.duration,
      position: v.position,
      isPlaying: v.isPlaying,
      volume: v.volume,
      aspectRatio: v.aspectRatio > 0 ? v.aspectRatio : 16 / 9,
    );
  }

  @override
  ValueListenable<VaultVideoState> get stateListenable => _state;

  @override
  Future<void> initialize() async {
    await _controller.initialize();
    await _controller.setLooping(false);
    _sync();
  }

  @override
  Future<void> play() => _controller.play();

  @override
  Future<void> pause() => _controller.pause();

  @override
  Future<void> seekTo(Duration position) => _controller.seekTo(position);

  @override
  Future<void> setVolume(double volume) => _controller.setVolume(volume);

  @override
  Future<void> dispose() async {
    _controller.removeListener(_sync);
    _state.dispose();
    await _controller.dispose();
  }

  @override
  Widget buildView() => VideoPlayer(_controller);
}

typedef VaultVideoControllerFactory = VaultVideoController Function(File file);

final videoControllerFactoryProvider = Provider<VaultVideoControllerFactory>((
  ref,
) {
  return PluginVaultVideoController.new;
});

class VideoPlayerSurface extends ConsumerStatefulWidget {
  const VideoPlayerSurface({super.key, required this.item, this.onTapSurface});

  final MediaItem item;
  final VoidCallback? onTapSurface;

  @override
  ConsumerState<VideoPlayerSurface> createState() => _VideoPlayerSurfaceState();
}

class _VideoPlayerSurfaceState extends ConsumerState<VideoPlayerSurface> {
  VaultVideoController? _controller;
  bool _initializing = true;
  String? _error;
  bool _playingProxy = false;

  @override
  void initState() {
    super.initState();
    _initController();
  }

  @override
  void didUpdateWidget(covariant VideoPlayerSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id ||
        oldWidget.item.proxyState != widget.item.proxyState) {
      _disposeController();
      _initController();
    }
  }

  @override
  void dispose() {
    _disposeController();
    super.dispose();
  }

  void _disposeController() {
    final existing = _controller;
    _controller = null;
    existing?.dispose();
  }

  Future<void> _initController({bool forceOriginal = false}) async {
    setState(() {
      _initializing = true;
      _error = null;
    });

    final paths = await ref.read(storagePathsProvider.future);
    final proxyFile = paths.proxyFile(widget.item.id);
    final originalFile = paths.resolveLocal(widget.item.localPath);

    final useProxy =
        !forceOriginal &&
        widget.item.proxyState == 'ready' &&
        proxyFile.existsSync();
    var target = useProxy ? proxyFile : originalFile;

    if (!target.existsSync() && widget.item.telegramMessageId != null) {
      try {
        final cache = await ref.read(telegramMediaCacheProvider.future);
        target = await cache.ensureLocalOriginal(widget.item);
      } catch (_) {}
    }

    if (!target.existsSync()) {
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _error = 'Video file is missing from local storage.';
      });
      return;
    }

    final factory = ref.read(videoControllerFactoryProvider);
    final controller = factory(target);
    _controller = controller;
    _playingProxy = useProxy;

    try {
      await controller.initialize();
      if (!mounted) {
        await controller.dispose();
        return;
      }
      setState(() {
        _initializing = false;
      });
    } catch (error) {
      if (useProxy && originalFile.existsSync()) {
        await controller.dispose();
        _controller = null;
        await _initController(forceOriginal: true);
        return;
      }
      if (!mounted) return;
      setState(() {
        _initializing = false;
        _error = 'Could not play video: $error';
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_initializing) {
      return const Center(
        child: CircularProgressIndicator(color: Colors.white),
      );
    }

    if (_error != null || _controller == null) {
      return Center(
        child: Padding(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.videocam_off_outlined,
                size: 48,
                color: Colors.white70,
              ),
              const SizedBox(height: 12),
              Text(
                _error ?? 'Video unavailable',
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.white70),
              ),
            ],
          ),
        ),
      );
    }

    final controller = _controller!;
    return ValueListenableBuilder<VaultVideoState>(
      valueListenable: controller.stateListenable,
      builder: (context, value, _) {
        final durationMs = value.duration.inMilliseconds;
        final positionMs = value.position.inMilliseconds.clamp(
          0,
          durationMs > 0 ? durationMs : 0,
        );

        return GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: widget.onTapSurface,
          child: Stack(
            alignment: Alignment.center,
            children: [
              Center(
                child: AspectRatio(
                  aspectRatio: value.aspectRatio,
                  child: controller.buildView(),
                ),
              ),
              IconButton(
                iconSize: 60,
                color: Colors.white.withValues(alpha: 0.9),
                onPressed: () {
                  if (value.isPlaying) {
                    controller.pause();
                  } else {
                    controller.play();
                  }
                },
                icon: Icon(
                  value.isPlaying
                      ? Icons.pause_circle_filled
                      : Icons.play_circle_filled,
                ),
              ),
              Positioned(
                left: 16,
                right: 16,
                bottom: 84,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 12,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.65),
                    borderRadius: BorderRadius.circular(12),
                  ),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          Text(
                            _formatDuration(value.position),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                          ),
                          Expanded(
                            child: Slider(
                              value: durationMs > 0
                                  ? positionMs.toDouble()
                                  : 0.0,
                              max: durationMs > 0 ? durationMs.toDouble() : 1.0,
                              onChanged: durationMs > 0
                                  ? (ms) => controller.seekTo(
                                      Duration(milliseconds: ms.round()),
                                    )
                                  : null,
                            ),
                          ),
                          Text(
                            _formatDuration(value.duration),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                          ),
                          IconButton(
                            visualDensity: VisualDensity.compact,
                            iconSize: 20,
                            color: Colors.white,
                            onPressed: () {
                              controller.setVolume(value.volume > 0 ? 0 : 1);
                            },
                            icon: Icon(
                              value.volume > 0
                                  ? Icons.volume_up_outlined
                                  : Icons.volume_off_outlined,
                            ),
                          ),
                        ],
                      ),
                      if (_playingProxy)
                        const Align(
                          alignment: Alignment.centerLeft,
                          child: Text(
                            'Playing 720p preview',
                            style: TextStyle(
                              color: Colors.white70,
                              fontSize: 11,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  static String _formatDuration(Duration duration) {
    final total = duration.inSeconds;
    final mins = total ~/ 60;
    final secs = (total % 60).toString().padLeft(2, '0');
    return '$mins:$secs';
  }
}
