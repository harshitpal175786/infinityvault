import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:video_player/video_player.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import '../../services/telegram_service/telegram_gateway.dart';
import '../../services/video_service/video_service.dart';

class VaultVideoState {
  const VaultVideoState({
    this.duration = Duration.zero,
    this.position = Duration.zero,
    this.isPlaying = false,
    this.volume = 1.0,
    this.aspectRatio = 16 / 9,
    this.buffering = false,
    this.failed = false,
  });

  final Duration duration;
  final Duration position;
  final bool isPlaying;
  final double volume;
  final double aspectRatio;
  final bool buffering;
  final bool failed;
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
    : this._(VideoPlayerController.file(file));
  PluginVaultVideoController.stream(Uri uri)
    : this._(VideoPlayerController.contentUri(uri));
  PluginVaultVideoController._(this._controller)
    : _state = ValueNotifier(const VaultVideoState()) {
    _controller.addListener(_sync);
  }

  final VideoPlayerController _controller;
  final ValueNotifier<VaultVideoState> _state;

  void _sync() {
    final v = _controller.value;
    _state.value = VaultVideoState(
      duration: v.duration,
      buffering: v.isBuffering,
      failed: v.hasError,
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
  bool _hasPreview = false;
  bool _creating = false;
  File? _original;
  VideoRangeSession? _session;
  VoidCallback? _release;
  int _generation = 0;
  double? _seekMs;
  double? _download;
  String _status = 'Opening video…';
  VaultVideoState _lastGood = const VaultVideoState();

  @override
  void initState() {
    super.initState();
    _open();
  }

  @override
  void didUpdateWidget(covariant VideoPlayerSurface oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.item.id != widget.item.id) {
      _creating = false;
      _hasPreview = false;
      _open();
    }
  }

  @override
  void dispose() {
    _generation++;
    _detach();
    super.dispose();
  }

  void _detach() {
    final controller = _controller;
    final session = _session;
    _controller = null;
    _session = null;
    controller?.stateListenable.removeListener(_onPlayerEvent);
    if (controller != null) unawaited(controller.dispose());
    if (session != null) unawaited(session.close());
    _release?.call();
    _release = null;
  }

  void _onPlayerEvent() {
    final state = _controller?.stateListenable.value;
    if (state == null) return;
    if (!state.failed) {
      _lastGood = state;
      return;
    }
    final generation = _generation;
    // Do not dispose a ChangeNotifier during its notification.
    scheduleMicrotask(() {
      if (!mounted || generation != _generation) return;
      if (_session != null || _playingProxy) {
        _open(originalOnly: true, restore: _lastGood);
      } else {
        _detach();
        setState(() => _error = 'Playback interrupted.');
      }
    });
  }

  Future<void> _open({
    bool originalOnly = false,
    VaultVideoState? restore,
  }) async {
    final generation = ++_generation;
    final item = widget.item;
    bool current() => mounted && generation == _generation;
    _detach();
    setState(() {
      _initializing = true;
      _status = 'Opening video…';
      _error = null;
      _download = null;
      _seekMs = null;
      _original = null;
    });
    VideoRangeSession? session;
    VaultVideoController? player;
    var preview = false;
    try {
      final paths = await ref.read(storagePathsProvider.future);
      if (!current()) return;
      final cache = await ref.read(telegramMediaCacheProvider.future);
      if (!current()) return;
      _release = cache.protectOriginal(item);
      _original = cache.findCachedOriginal(item);
      final proxy = paths.proxyFile(item.id);
      _hasPreview = proxy.existsSync() && proxy.lengthSync() > 0;
      preview = !originalOnly && _hasPreview;
      final gateway = ref.read(telegramGatewayProvider);
      if (!originalOnly &&
          !preview &&
          _original == null &&
          Platform.isAndroid &&
          item.telegramMessageId != null &&
          gateway is TelegramVideoGateway) {
        try {
          session = await VideoRangeSession.open(
            gateway as TelegramVideoGateway,
            item,
          );
          if (!current()) return;
          player = PluginVaultVideoController.stream(session.uri);
        } catch (_) {
          await session?.close();
          session = null;
        }
      }
      if (!current()) return;
      if (player == null) {
        if (!preview && _original == null && item.telegramMessageId != null) {
          setState(() => _status = 'Downloading original…');
          final file = await cache.ensureLocalOriginal(
            item,
            onProgress: (bytes, total) {
              if (current() && total > 0) {
                setState(() => _download = (bytes / total).clamp(0.0, 1.0));
              }
            },
          );
          if (!current()) return;
          _original = file;
        }
        final file = preview ? proxy : _original;
        if (file == null) throw const FileSystemException('Video unavailable');
        player = ref.read(videoControllerFactoryProvider)(file);
      }
      await player.initialize().timeout(const Duration(seconds: 22));
      if (!current()) return;
      if (restore != null) {
        final duration = player.stateListenable.value.duration;
        await player.setVolume(restore.volume);
        await player.seekTo(
          restore.position > duration ? duration : restore.position,
        );
        if (restore.isPlaying && current()) await player.play();
      }
      if (!current()) return;
      if (player.stateListenable.value.failed) {
        throw StateError('Player unavailable');
      }
      _lastGood = player.stateListenable.value;
      _controller = player;
      _session = session;
      player.stateListenable.addListener(_onPlayerEvent);
      player = null;
      session = null;
      setState(() {
        _playingProxy = preview;
        _initializing = false;
      });
    } catch (_) {
      if (!current()) return;
      if (preview || session != null) {
        await session?.close();
        session = null;
        await player?.dispose();
        player = null;
        if (current()) await _open(originalOnly: true, restore: restore);
        return;
      }
      _detach();
      setState(() {
        _initializing = false;
        _error =
            'Could not open this video. Check your connection or try again.';
      });
    } finally {
      await player?.dispose();
      await session?.close();
    }
  }

  Future<void> _createPreview() async {
    final source = _original;
    final item = widget.item;
    if (source == null || _creating) return;
    final portrait = _controller!.stateListenable.value.aspectRatio < 1;
    setState(() => _creating = true);
    try {
      await ref
          .read(videoPreviewProvider)
          .generate(item, source, portrait: portrait);
      if (!mounted || widget.item.id != item.id) return;
      setState(() => _hasPreview = true);
    } catch (_) {
      if (!mounted || widget.item.id != item.id) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Could not create the preview. The original is unchanged.',
          ),
        ),
      );
    } finally {
      if (mounted && widget.item.id == item.id) {
        setState(() => _creating = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_initializing) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            CircularProgressIndicator(color: Colors.white, value: _download),
            const SizedBox(height: 12),
            Text(
              _download == null
                  ? _status
                  : '$_status ${(_download! * 100).round()}%',
              style: const TextStyle(color: Colors.white70),
            ),
          ],
        ),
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
              TextButton(onPressed: () => _open(), child: const Text('Retry')),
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
              if (value.buffering)
                const SizedBox.square(
                  dimension: 78,
                  child: CircularProgressIndicator(strokeWidth: 2),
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
                            _formatDuration(
                              Duration(
                                milliseconds: _seekMs?.round() ?? positionMs,
                              ),
                            ),
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 12,
                            ),
                          ),
                          Expanded(
                            child: Slider(
                              value: (_seekMs ?? positionMs.toDouble()).clamp(
                                0.0,
                                durationMs.toDouble(),
                              ),
                              max: durationMs > 0 ? durationMs.toDouble() : 1.0,
                              onChanged: durationMs > 0
                                  ? (ms) => setState(() => _seekMs = ms)
                                  : null,
                              onChangeEnd: (ms) {
                                setState(() => _seekMs = null);
                                controller.seekTo(
                                  Duration(milliseconds: ms.round()),
                                );
                              },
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
                      if (_hasPreview)
                        TextButton.icon(
                          onPressed: () => _open(
                            originalOnly: _playingProxy,
                            restore: value,
                          ),
                          icon: const Icon(Icons.hd_outlined),
                          label: Text(
                            _playingProxy
                                ? '720p preview · Use original'
                                : 'Original · Use 720p preview',
                          ),
                        )
                      else if (Platform.isAndroid &&
                          widget.item.trashedAt == null)
                        TextButton(
                          onPressed: _creating
                              ? null
                              : _session != null
                              ? () => _open(originalOnly: true, restore: value)
                              : _createPreview,
                          child: Text(
                            _creating
                                ? 'Creating 720p preview…'
                                : _session != null
                                ? 'Download original for offline playback'
                                : 'Create 720p preview',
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
