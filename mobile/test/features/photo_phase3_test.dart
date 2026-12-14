import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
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
import 'package:material_ui/material_ui.dart';

class _Network implements NetworkConnectivityGateway {
  bool online = true;
  @override
  Future<bool> hasNetworkConnection() async => online;
  @override
  Future<bool> isOnUnmeteredWifi() async => false;
}

class _Gateway extends Fake implements TelegramGateway {
  final calls = <int>[];
  final priorities = <int>[];
  final bytes = img.encodeJpg(img.Image(width: 96, height: 64));
  Completer<void>? block;
  bool fail = false;

  @override
  Future<File> downloadMediaFromSavedMessages({
    required int messageId,
    required File destinationFile,
    TelegramDownloadPriority? priority,
    TelegramProgressCallback? onProgress,
  }) async {
    calls.add(messageId);
    priorities.add(priority!.value);
    priority.addListener(() => priorities.add(priority.value));
    if (block != null) await block!.future;
    if (fail) throw const TelegramGatewayException('test failure');
    onProgress?.call(bytes.length, bytes.length);
    return destinationFile..writeAsBytesSync(bytes);
  }
}

MediaItem _photo(int n) => MediaItem(
  id: 'p$n',
  clientId: 'test',
  originalName: 'photo$n.JPG',
  mediaType: 'photo',
  mimeType: 'image/jpeg',
  sizeBytes: 800,
  captureTime: '2025-01-10',
  captureSource: 'test',
  localPath: 'uploads/p$n.JPG',
  telegramMessageId: n,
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

void main() {
  late StoragePaths paths;
  late _Gateway gateway;
  late _Network network;
  late TelegramMediaCache cache;
  late Directory root;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('iv_photo');
    paths = StoragePaths(
      documentsDir: root,
      supportDir: root,
      temporaryDir: root,
    );
    await paths.ensureDirectories();
    gateway = _Gateway();
    network = _Network();
    // Widget tests use a fake clock. Exercise asynchronous directory scans
    // separately in the real-I/O eviction test below.
    cache = TelegramMediaCache(paths, gateway, maxCacheBytes: 0);
  });

  tearDown(() async {
    await cache.dispose();
    await root.delete(recursive: true);
  });

  test('tapping a prefetch promotes the transfer, reports progress and preserves original bytes', () async {
    await cache.dispose();
    cache = TelegramMediaCache(paths, gateway);
    gateway.block = Completer<void>();
    final item = _photo(1);
    final warm = cache.prefetchPhoto(item);
    await cache.prefetchPhoto(_photo(2));
    var received = 0;
    final tapped = cache.ensureLocalOriginal(
      item,
      onProgress: (n, _) => received = n,
    );
    expect(gateway.calls, [1]);
    expect(gateway.priorities, [1, 32]);
    gateway.block!.complete();
    await warm;
    final file = await tapped;
    expect(received, gateway.bytes.length);
    expect(file.path, endsWith('p1.jpg'));
    expect(
      await HashUtils.sha256File(file),
      HashUtils.sha256Bytes(gateway.bytes),
    );
    expect(cache.findCachedOriginal(item)?.path, file.path);
    final local = paths.resolveLocal(item.localPath)..writeAsBytesSync([11]);
    expect((await cache.ensureLocalOriginal(item)).path, local.path);
  });

  test('LRU protects overlapping viewer and editor references', () async {
    final limited = TelegramMediaCache(paths, gateway, maxCacheBytes: 10);
    final photo = _photo(5);
    final file = paths.telegramCacheFile(photo.id, '.jpg')
      ..writeAsBytesSync(List.filled(8, 1));
    final other = paths.telegramCacheFile('other', '.jpg')
      ..writeAsBytesSync(List.filled(7, 2));
    final releaseViewer = limited.protectOriginal(photo);
    final releaseEditor = limited.protectOriginal(photo);
    releaseViewer();
    expect(await limited.evictLeastRecentlyUsed(), 7);
    expect(file.existsSync(), isTrue);
    expect(other.existsSync(), isFalse);
    releaseEditor();
    await limited.dispose();
  });

  Future<void> open(WidgetTester tester, {int count = 1, int index = 0}) async {
    final preview = MemoryImage(gateway.bytes);
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          storagePathsProvider.overrideWith((_) async => paths),
          telegramMediaCacheProvider.overrideWith((_) async => cache),
          networkConnectivityGatewayProvider.overrideWithValue(network),
          photoPrefetchAllowedProvider.overrideWithValue(() async => false),
        ],
        child: MaterialApp(
          home: MediaViewerScreen(
            initialItems: List.generate(count, _photo),
            initialIndex: index,
            initialPreview: preview,
          ),
        ),
      ),
    );
    await tester.pump();
    await tester.pump();
  }

  testWidgets(
    'offline preview survives failure and retry resolves to the original',
    (tester) async {
      network.online = false;
      await open(tester);
      expect(find.byKey(const Key('viewer_preview')), findsOneWidget);
      expect(find.textContaining('Offline'), findsOneWidget);
      expect(gateway.calls, isEmpty);
      network.online = true;
      gateway.fail = true;
      await tester.tap(find.textContaining('Retry'));
      await tester.pumpAndSettle();
      expect(find.textContaining('Could not load'), findsOneWidget);
      gateway.fail = false;
      await tester.tap(find.textContaining('Retry'));
      await tester.pumpAndSettle();
      expect(gateway.calls, [0, 0]);
      final photo = find.byKey(const Key('viewer_original'));
      expect(tester.widget<Image>(photo).image, isA<ResizeImage>());
      await tester.tap(find.byType(InteractiveViewer));
      await tester.pump(const Duration(milliseconds: 40));
      await tester.tap(find.byType(InteractiveViewer));
      await tester.pump(const Duration(milliseconds: 50));
      expect(tester.widget<Image>(photo).image, isA<FileImage>());
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  testWidgets(
    'rapid paging skips intermediate downloads and ignores old completions',
    (tester) async {
      gateway.block = Completer<void>();
      await open(tester, count: 4);
      final pager = tester.widget<PageView>(find.byType(PageView)).controller!;
      expect(gateway.calls, [0]);
      pager.jumpToPage(1);
      await tester.pump(const Duration(milliseconds: 32));
      pager.jumpToPage(2);
      await tester.pump(const Duration(milliseconds: 32));
      expect(gateway.calls, [0]);
      await tester.pump(const Duration(milliseconds: 150));
      await tester.pump();
      expect(gateway.calls, [0, 2]);
      gateway.block!.complete();
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      final current = tester.widget<Image>(
        find.byKey(const Key('viewer_original')),
      );
      final image = (current.image as ResizeImage).imageProvider as FileImage;
      expect(image.file.path, endsWith('p2.jpg'));
      expect(gateway.calls, [0, 2]);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );
}
