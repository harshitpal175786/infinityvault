// Run as a profile entry point in the isolated Android QA package only.
// Uses a private temporary directory and synthetic images, no account or DB.
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:image/image.dart' as img;
import 'package:infinityvault/app/providers/app_providers.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:infinityvault/core/utilities/hash_utils.dart';
import 'package:infinityvault/features/media_viewer/media_viewer_screen.dart';
import 'package:infinityvault/features/media_viewer/viewer_photo_page.dart';
import 'package:infinityvault/services/backup_service/device_backup_service.dart';
import 'package:infinityvault/services/telegram_service/telegram_gateway.dart';
import 'package:infinityvault/services/telegram_service/telegram_media_cache.dart';
import 'package:infinityvault/services/telegram_service/telegram_models.dart';

class _Fixture implements TelegramGateway, NetworkConnectivityGateway {
  _Fixture(this.source);
  final File source;
  final requests = <int>[];
  @override
  Future<bool> hasNetworkConnection() async => true;
  @override
  Future<File> downloadMediaFromSavedMessages({
    required int messageId,
    required File destinationFile,
    TelegramDownloadPriority? priority,
    TelegramProgressCallback? onProgress,
  }) async {
    requests.add(messageId);
    await Future<void>.delayed(const Duration(milliseconds: 100));
    return source.copy(destinationFile.path);
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

MediaItem _photo(int index, int size) => MediaItem(
  id: 'p$index',
  clientId: 'qa',
  originalName: 'photo$index.JPG',
  mediaType: 'photo',
  mimeType: 'image/jpeg',
  sizeBytes: size,
  captureTime: '2025-01-10',
  captureSource: 'test',
  localPath: 'uploads/p$index.JPG',
  telegramMessageId: index,
  uploadStatus: 'backed_up',
  uploadAttempts: 1,
  isFavorite: false,
  isArchived: false,
  description: '',
  fileState: 'remote_only',
  thumbState: 'ready',
  proxyState: 'pending',
  createdAt: '',
  updatedAt: '',
);

int _renderedWidth(BuildContext context) {
  int width = 0;
  void visit(Element e) {
    if (e.widget is RawImage) {
      final image = (e.renderObject as RenderImage).image;
      if (image != null && image.width > width) width = image.width;
    }
    e.visitChildren(visit);
  }

  context.visitChildElements(visit);
  return width;
}

Future<void> main() async {
  final binding = WidgetsFlutterBinding.ensureInitialized();
  PaintingBinding.instance.imageCache
    ..maximumSizeBytes = 64 * 1024 * 1024
    ..maximumSize = 300;
  final root = await Directory.systemTemp.createTemp('iv_viewer_');
  final paths = StoragePaths(
    documentsDir: root,
    supportDir: root,
    temporaryDir: root,
  );
  await paths.ensureDirectories();
  final source = paths.resolveLocal('uploads/p0.JPG');
  final large = img.Image(width: 3000, height: 2000);
  img.fill(large, color: img.ColorRgb8(72, 114, 200));
  await source.writeAsBytes(img.encodeJpg(large, quality: 95));
  final size = await source.length();
  final hash = await HashUtils.sha256File(source);
  final preview = MemoryImage(img.encodeJpg(img.copyResize(large, width: 300)));
  final gateway = _Fixture(source);
  final cache = TelegramMediaCache(paths, gateway);
  var allow = false;
  final navigator = GlobalKey<NavigatorState>();
  runApp(
    ProviderScope(
      overrides: [
        storagePathsProvider.overrideWith((_) async => paths),
        telegramMediaCacheProvider.overrideWith((_) async => cache),
        networkConnectivityGatewayProvider.overrideWithValue(gateway),
        photoPrefetchAllowedProvider.overrideWithValue(() async => allow),
      ],
      child: MaterialApp(
        navigatorKey: navigator,
        home: const Scaffold(body: Center(child: Text('Photo viewer check'))),
      ),
    ),
  );
  await binding.endOfFrame;
  final nav = navigator.currentState!;
  if (!nav.mounted) return;
  await precacheImage(preview, nav.context);
  await source.copy(paths.telegramCacheFile('p1', '.jpg').path);
  try {
    for (var n = 0; n < 20; n++) {
      // Five pairs of local opens, three cached pairs and two simulated
      // downloads followed by reopening the exact cached original.
      final id = n < 10
          ? 0
          : n < 16
          ? 1
          : 2 + (n - 16) ~/ 2;
      final photo = _photo(id, size);
      if (n.isEven) {
        final local = cache.findCachedOriginal(photo);
        if (local != null && nav.mounted) {
          await screenPhoto(
            local,
            MediaQuery.sizeOf(nav.context),
            MediaQuery.devicePixelRatioOf(nav.context),
          ).evict();
        }
      }
      final key = GlobalKey();
      final timer = Stopwatch()..start();
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => MediaViewerScreen(
            key: key,
            initialItems: [photo],
            initialPreview: preview,
          ),
        ),
      );
      int? first;
      var width = 0;
      while (width <= 300 && timer.elapsedMilliseconds < 5000) {
        await binding.endOfFrame;
        final page = key.currentContext;
        if (page == null || !page.mounted) continue;
        width = _renderedWidth(page);
        if (width > 0) first ??= timer.elapsedMilliseconds;
      }
      if (width <= 300 || width >= 3000) {
        throw StateError('Unexpected screen width $width');
      }
      debugPrint(
        'IVPHOTO n=$n id=$id preview=$first sharp=${timer.elapsedMilliseconds} width=$width',
      );
      final file = cache.findCachedOriginal(photo)!;
      if (await HashUtils.sha256File(file) != hash) {
        throw StateError('Original changed');
      }
      await Future<void>.delayed(const Duration(milliseconds: 330));
      nav.pop();
      await Future<void>.delayed(const Duration(milliseconds: 380));
    }
    if (gateway.requests.join(',') != '2,3') {
      throw StateError('Unexpected original requests');
    }
    for (final enabled in [false, true]) {
      allow = enabled;
      nav.push(
        MaterialPageRoute<void>(
          builder: (_) => MediaViewerScreen(
            initialItems: [
              _photo(4, size),
              _photo(5, size),
              _photo(0, size),
              _photo(6, size),
              _photo(7, size),
            ],
            initialIndex: 2,
            initialPreview: preview,
          ),
        ),
      );
      await Future<void>.delayed(const Duration(milliseconds: 1400));
      final expected = enabled ? '2,3,6,5' : '2,3';
      if (gateway.requests.join(',') != expected) {
        throw StateError('Unexpected neighbor requests ${gateway.requests}');
      }
      nav.pop();
      await Future<void>.delayed(const Duration(milliseconds: 400));
    }
    debugPrint(
      'IVPHOTO PASS 20 opens, original hashes, restricted and allowed neighbors',
    );
  } catch (e, st) {
    debugPrint('IVPHOTO FAIL $e $st');
  } finally {
    await cache.dispose();
    await root.delete(recursive: true);
  }
}
