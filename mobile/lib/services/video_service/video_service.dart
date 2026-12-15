import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:uuid/uuid.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import '../telegram_service/telegram_gateway.dart';

const _channel = MethodChannel('dev.infinityvault/video');

/// One channel per engine. Its IDs are ephemeral and do not identify chats.
class VideoRangeSession {
  VideoRangeSession._(this.id, this._source);
  static final _active = <String, VideoRangeSession>{};
  final String id;
  final TelegramVideoSource _source;
  late final Uri uri;
  int _generation = 0;

  static Future<VideoRangeSession> open(
    TelegramVideoGateway gateway,
    MediaItem item,
  ) async {
    final source = await gateway.openVideo(item.telegramMessageId!);
    final session = VideoRangeSession._(const Uuid().v4(), source);
    if (_active.isEmpty) _channel.setMethodCallHandler(_read);
    _active[session.id] = session;
    try {
      final value = await _channel.invokeMethod<String>('open', {
        'id': session.id,
        'size': source.length,
        'mime': item.mimeType,
      });
      if (value == null) throw const FormatException('Missing video URI');
      session.uri = Uri.parse(value);
      return session;
    } catch (_) {
      await session.close();
      rethrow;
    }
  }

  static Future<Uint8List?> _read(MethodCall call) async {
    if (call.method != 'read') throw MissingPluginException();
    final args = call.arguments;
    if (args is! Map) return null;
    final session = _active[args['id']];
    final offset = args['offset'];
    if (session == null ||
        offset is! int ||
        offset < 0 ||
        offset >= session._source.length) {
      return null;
    }
    final generation = ++session._generation;
    final count = min(1024 * 1024, session._source.length - offset);
    final bytes = await session._source.read(offset, count);
    if (generation != session._generation || bytes.length != count) return null;
    return bytes;
  }

  Future<void> close() async {
    if (_active.remove(id) == null) return;
    _generation++;
    if (_active.isEmpty) _channel.setMethodCallHandler(null);
    try {
      await _channel.invokeMethod<void>('close', {'id': id});
    } on Exception {
      // Engine teardown also releases all descriptors.
    }
  }
}

final videoPreviewProvider = Provider((ref) => VideoPreviewQueue(ref));

/// Serialize transcodes and publish a completed file only after Media3 exits.
class VideoPreviewQueue {
  VideoPreviewQueue(this.ref);
  final Ref ref;
  final _jobs = <String, Future<File>>{};
  Future<void> _tail = Future.value();

  Future<File> generate(
    MediaItem item,
    File original, {
    required bool portrait,
  }) {
    return _jobs.putIfAbsent(item.id, () {
      final job = _tail
          .then((_) => _export(item, original, portrait))
          .whenComplete(() {
            _jobs.remove(item.id);
          });
      _tail = job.then<void>((_) {}, onError: (Object _) {});
      return job;
    });
  }

  Future<File> _export(MediaItem item, File original, bool portrait) async {
    final paths = await ref.read(storagePathsProvider.future);
    final repo = await ref.read(mediaRepositoryProvider.future);
    final cache = await ref.read(telegramMediaCacheProvider.future);
    final release = cache.protectOriginal(item);
    final output = paths.proxyFile(item.id);
    final temp = File('${output.path}.part.mp4');
    try {
      if (!await original.exists()) {
        throw const FileSystemException('Missing original');
      }
      if (await temp.exists()) await temp.delete();
      await repo.setVideoProxyState(item.id, 'running');
      final ok = await _channel.invokeMethod<bool>('preview', {
        'source': original.path,
        'output': temp.path,
        'portrait': portrait,
      });
      if (ok != true || await temp.length() == 0) {
        throw const FileSystemException('Preview export failed');
      }
      final latest = await repo.getMedia(item.id);
      if (latest == null ||
          latest.trashedAt != null ||
          latest.checksum != item.checksum) {
        throw const FileSystemException('Original changed');
      }
      await temp.rename(output.path);
      await repo.setVideoProxyState(item.id, 'ready');
      return output;
    } catch (_) {
      await repo.setVideoProxyState(item.id, 'failed');
      rethrow;
    } finally {
      release();
      if (await temp.exists()) await temp.delete();
    }
  }
}
