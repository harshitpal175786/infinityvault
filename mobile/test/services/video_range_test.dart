import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:infinityvault/core/database/app_database.dart';
import 'package:infinityvault/services/telegram_service/telegram_gateway.dart';
import 'package:infinityvault/services/video_service/video_service.dart';

class _Gateway implements TelegramVideoGateway {
  _Gateway(this.source);
  final TelegramVideoSource source;

  @override
  Future<TelegramVideoSource> openVideo(int messageId) async => source;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('dev.infinityvault/video');
  const item = MediaItem(
    id: 'test',
    clientId: 'owner',
    originalName: 'movie.mp4',
    mediaType: 'video',
    mimeType: 'video/mp4',
    sizeBytes: 1048580,
    captureTime: '2025-01-01',
    captureSource: 'test',
    localPath: '',
    telegramMessageId: 1,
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
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  setUp(() {
    messenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'open' ? 'content://fixture/movie' : null,
    );
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<Object?> read(Object? args) async {
    final bytes = await messenger.handlePlatformMessage(
      channel.name,
      channel.codec.encodeMethodCall(MethodCall('read', args)),
      null,
    );
    return bytes == null ? null : channel.codec.decodeEnvelope(bytes);
  }

  test(
    'native reads reject malformed requests and clamp the final range',
    () async {
      final requests = <(int, int)>[];
      final source = TelegramVideoSource(item.sizeBytes, (offset, count) async {
        requests.add((offset, count));
        return Uint8List(count);
      });
      final session = await VideoRangeSession.open(_Gateway(source), item);
      addTearDown(session.close);
      expect(await read('bad'), isNull);
      for (final offset in [-1, item.sizeBytes, 'invalid', null]) {
        expect(await read({'id': session.id, 'offset': offset}), isNull);
      }
      expect(await read({'id': 'absent', 'offset': 0}), isNull);
      expect(requests, isEmpty);
      expect(await read({'id': session.id, 'offset': 0}), hasLength(1048576));
      expect(await read({'id': session.id, 'offset': 1048576}), hasLength(4));
      expect(requests, [(0, 1048576), (1048576, 4)]);
    },
  );

  test('a seek or close drops outstanding reads and short ranges', () async {
    final blocked = <int, Completer<Uint8List>>{};
    final source = TelegramVideoSource(
      10,
      (offset, count) => (blocked[offset] = Completer<Uint8List>()).future,
    );
    final session = await VideoRangeSession.open(_Gateway(source), item);
    addTearDown(session.close);
    Future<Object?> at(int offset) =>
        read({'id': session.id, 'offset': offset});
    final old = at(0);
    final seek = at(5);
    blocked[0]!.complete(Uint8List(10));
    blocked[5]!.complete(Uint8List(4));
    expect(await old, isNull);
    expect(await seek, isNull);
    final closing = at(9);
    await session.close();
    blocked[9]!.complete(Uint8List(1));
    expect(await closing, isNull);
  });
}
