import 'dart:io';
import 'dart:isolate';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import 'viewer_photo_page.dart';

Future<String> _encodeEditedImage({
  required String srcPath,
  required String outPath,
  required int quarterTurns,
  required bool flipH,
  required double? cropRatio,
  required double brightness,
  required double contrast,
}) async {
  return Isolate.run<String>(() {
    final bytes = File(srcPath).readAsBytesSync();
    var decoded = img.decodeImage(bytes);
    if (decoded == null) {
      throw Exception('Could not decode image.');
    }
    decoded = img.bakeOrientation(decoded);
    if (quarterTurns != 0) {
      decoded = img.copyRotate(decoded, angle: quarterTurns * 90);
    }
    if (flipH) {
      decoded = img.flipHorizontal(decoded);
    }
    if (cropRatio != null) {
      final srcRatio = decoded.width / decoded.height;
      int cw = decoded.width;
      int ch = decoded.height;
      if (srcRatio > cropRatio) {
        cw = (decoded.height * cropRatio).round().clamp(1, decoded.width);
      } else {
        ch = (decoded.width / cropRatio).round().clamp(1, decoded.height);
      }
      final x = ((decoded.width - cw) / 2).round();
      final y = ((decoded.height - ch) / 2).round();
      decoded = img.copyCrop(decoded, x: x, y: y, width: cw, height: ch);
    }
    // Apply the same additive brightness and midpoint contrast as the preview.
    if (brightness != 0 || contrast != 1) {
      if (decoded.format != img.Format.uint8 || decoded.hasPalette) {
        decoded = decoded.convert(format: img.Format.uint8, numChannels: 3);
      }
      final table = List.generate(
        256,
        (v) => ((v - 128) * contrast + 128 + 255 * brightness).round().clamp(
          0,
          255,
        ),
      );
      for (final pixel in decoded) {
        pixel.setRgb(
          table[pixel.r.toInt()],
          table[pixel.g.toInt()],
          table[pixel.b.toInt()],
        );
      }
    }
    final outFile = File(outPath);
    outFile.writeAsBytesSync(img.encodeJpg(decoded, quality: 92));
    return outFile.path;
  });
}

enum _CropPreset { original, square, fourThree, sixteenNine }

class PhotoEditorScreen extends ConsumerStatefulWidget {
  const PhotoEditorScreen({
    super.key,
    required this.item,
    required this.sourceFile,
  });

  final MediaItem item;
  final File sourceFile;

  @override
  ConsumerState<PhotoEditorScreen> createState() => _PhotoEditorScreenState();
}

class _PhotoEditorScreenState extends ConsumerState<PhotoEditorScreen> {
  int _quarterTurns = 0;
  bool _flipHorizontal = false;
  _CropPreset _crop = _CropPreset.original;
  double _brightness = 0; // -0.5 to 0.5
  double _contrast = 1.0; // 0.5 to 1.8
  bool _saving = false;

  void _reset() {
    setState(() {
      _quarterTurns = 0;
      _flipHorizontal = false;
      _crop = _CropPreset.original;
      _brightness = 0;
      _contrast = 1.0;
    });
  }

  List<double> _colorMatrix() {
    final c = _contrast;
    final b = _brightness * 255.0;
    final t = 128.0 * (1.0 - c) + b;
    return [
      c, 0, 0, 0, t, //
      0, c, 0, 0, t, //
      0, 0, c, 0, t, //
      0, 0, 0, 1, 0, //
    ];
  }

  Future<void> _saveCopy() async {
    if (_saving) return;
    setState(() => _saving = true);
    File? temporary;
    try {
      final paths = await ref.read(storagePathsProvider.future);
      final mediaService = await ref.read(mediaServiceProvider.future);
      final srcPath = widget.sourceFile.path;
      final baseName = p.basenameWithoutExtension(widget.item.originalName);
      final outPath = p.join(
        paths.temporaryDir.path,
        '${baseName}_edited_${DateTime.now().millisecondsSinceEpoch}.jpg',
      );
      final quarterTurns = _quarterTurns % 4;
      final flipH = _flipHorizontal;
      final cropRatio = switch (_crop) {
        _CropPreset.original => null,
        _CropPreset.square => 1.0,
        _CropPreset.fourThree => 4.0 / 3.0,
        _CropPreset.sixteenNine => 16.0 / 9.0,
      };
      final brightness = _brightness;
      final contrast = _contrast;

      temporary = File(outPath);
      final savedPath = await _encodeEditedImage(
        srcPath: srcPath,
        outPath: outPath,
        quarterTurns: quarterTurns,
        flipH: flipH,
        cropRatio: cropRatio,
        brightness: brightness,
        contrast: contrast,
      );

      final tempFile = File(savedPath);
      final res = await mediaService.importFile(
        tempFile,
        mediaType: 'photo',
        mimeType: 'image/jpeg',
        originalName: '${baseName}_edited.jpg',
        fallbackTimestamp:
            DateTime.tryParse(widget.item.captureTime)?.toUtc() ??
            DateTime.now().toUtc(),
      );
      if (!mounted) return;
      Navigator.of(context).pop(res.item);
    } catch (err) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('Failed to save edit: $err')));
      setState(() => _saving = false);
    } finally {
      try {
        if (temporary != null && await temporary.exists()) {
          await temporary.delete();
        }
      } on FileSystemException {
        // The temporary directory can be reclaimed by Android.
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        title: const Text('Edit Photo'),
        actions: [
          TextButton(
            onPressed: _saving ? null : _reset,
            child: const Text('Reset'),
          ),
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: FilledButton(
              onPressed: _saving ? null : _saveCopy,
              child: _saving
                  ? const SizedBox(
                      width: 14,
                      height: 14,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Save copy'),
            ),
          ),
        ],
      ),
      body: Column(
        children: [
          Expanded(
            child: Center(
              child: AspectRatio(
                aspectRatio: switch (_crop) {
                  _CropPreset.original => 1.0,
                  _CropPreset.square => 1.0,
                  _CropPreset.fourThree => 4.0 / 3.0,
                  _CropPreset.sixteenNine => 16.0 / 9.0,
                },
                child: ColorFiltered(
                  colorFilter: ColorFilter.matrix(_colorMatrix()),
                  child: Transform.flip(
                    flipX: _flipHorizontal,
                    child: RotatedBox(
                      quarterTurns: _quarterTurns % 4,
                      child: Image(
                        image: screenPhoto(
                          widget.sourceFile,
                          MediaQuery.sizeOf(context),
                          MediaQuery.devicePixelRatioOf(context),
                        ),
                        fit: _crop == _CropPreset.original
                            ? BoxFit.contain
                            : BoxFit.cover,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
          Container(
            color: theme.colorScheme.surfaceContainerLowest,
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 20),
            child: SafeArea(
              top: false,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SingleChildScrollView(
                    scrollDirection: Axis.horizontal,
                    child: Row(
                      children: [
                        IconButton.outlined(
                          tooltip: 'Rotate left',
                          onPressed: () =>
                              setState(() => _quarterTurns = _quarterTurns + 3),
                          icon: const Icon(Icons.rotate_left_rounded),
                        ),
                        const SizedBox(width: 8),
                        IconButton.outlined(
                          tooltip: 'Rotate right',
                          onPressed: () =>
                              setState(() => _quarterTurns = _quarterTurns + 1),
                          icon: const Icon(Icons.rotate_right_rounded),
                        ),
                        const SizedBox(width: 8),
                        IconButton.outlined(
                          tooltip: 'Flip horizontal',
                          onPressed: () => setState(
                            () => _flipHorizontal = !_flipHorizontal,
                          ),
                          icon: const Icon(Icons.flip_rounded),
                        ),
                        const SizedBox(width: 12),
                        for (final entry in const [
                          (_CropPreset.original, 'Original'),
                          (_CropPreset.square, '1:1'),
                          (_CropPreset.fourThree, '4:3'),
                          (_CropPreset.sixteenNine, '16:9'),
                        ]) ...[
                          ChoiceChip(
                            label: Text(entry.$2),
                            selected: _crop == entry.$1,
                            onSelected: (_) => setState(() => _crop = entry.$1),
                          ),
                          const SizedBox(width: 6),
                        ],
                      ],
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const SizedBox(width: 78, child: Text('Brightness')),
                      Expanded(
                        child: Slider(
                          value: _brightness,
                          min: -0.5,
                          max: 0.5,
                          onChanged: (v) => setState(() => _brightness = v),
                        ),
                      ),
                    ],
                  ),
                  Row(
                    children: [
                      const SizedBox(width: 78, child: Text('Contrast')),
                      Expanded(
                        child: Slider(
                          value: _contrast,
                          min: 0.5,
                          max: 1.8,
                          onChanged: (v) => setState(() => _contrast = v),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}
