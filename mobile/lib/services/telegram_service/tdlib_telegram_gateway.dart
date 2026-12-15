import 'dart:async';
import 'dart:convert';
import 'dart:io' as io;

import 'package:path/path.dart' as p;

import '../../core/logging/app_logger.dart';
import '../../core/utilities/hash_utils.dart';
import 'raw_td_runtime.dart';
import 'telegram_gateway.dart';
import 'telegram_models.dart';

/// TDLib-backed [TelegramGateway] running over Android `libtdjson.so` via FFI,
/// using raw JSON maps via [RawTdRuntime] so TDLib schema drift between
/// `libtdjson.so` and Dart TL wrappers can never drop or time out responses.
class TdlibTelegramGateway
    implements TelegramGateway, TelegramVideoGateway, TelegramOriginalVerifier {
  TdlibTelegramGateway(this._logger, {this.onForegroundRequested});

  final AppLogger _logger;
  final void Function()? onForegroundRequested;

  RawTdRuntime? _runtime;
  StreamSubscription<Object>? _runtimeErrorSub;
  RawTdClient? _client;
  StreamSubscription<Map<String, dynamic>>? _authSub;
  StreamSubscription<Map<String, dynamic>>? _connSub;
  int? _savedMessagesChatId;
  int? _apiId;
  String? _apiHash;
  String? _tdlibDirectory;
  String? _dbEncryptionKey;
  Completer<void>? _authSettlementCompleter;
  bool _sendingTdlibParameters = false;

  @override
  Future<void> configureAndInitialize({
    required int apiId,
    required String apiHash,
    required String tdlibDirectory,
    required String databaseEncryptionKey,
  }) async {
    final trimmedHash = apiHash.trim();
    if (apiId <= 0 || trimmedHash.length < 16) {
      throw const TelegramGatewayException(
        'Invalid Telegram API ID or API hash.',
        code: 400,
      );
    }

    final sameConfig =
        _client != null &&
        !_client!.isClosed &&
        _apiId == apiId &&
        _apiHash == trimmedHash &&
        _tdlibDirectory == tdlibDirectory;
    if (sameConfig) {
      await _waitForAuthSettled();
      return;
    }

    await _tearDownClientOnly();

    _apiId = apiId;
    _apiHash = trimmedHash;
    _tdlibDirectory = tdlibDirectory;
    _dbEncryptionKey = databaseEncryptionKey;

    await io.Directory(p.join(tdlibDirectory, 'db')).create(recursive: true);
    await io.Directory(p.join(tdlibDirectory, 'files')).create(recursive: true);

    try {
      final runtime = await RawTdRuntime.start(
        onForegroundRequested: onForegroundRequested,
      );
      _runtime = runtime;
      _runtimeErrorSub ??= runtime.errors.listen((err) {
        _logger.warning('TDLib', 'TDLib runtime error', err);
      });
      await runtime.ensureReceiving();

      for (final leftover in runtime.clients.toList()) {
        if (!leftover.isClosed) {
          await leftover.close();
        }
      }

      final client = runtime.createClient();
      _client = client;
      _authSettlementCompleter = Completer<void>();

      _connSub = client.updates
          .where((u) => u['@type'] == 'updateConnectionState')
          .listen((u) {
            final state = _asMap(u['state']);
            _logger.info(
              'TDLib',
              'Connection state: ${state?['@type'] ?? 'unknown'}',
            );
          });

      _authSub = client.authorizationStates.listen(
        (state) => unawaited(_handleAuthState(state)),
        onError: (Object error, StackTrace stack) {
          _logger.error('TDLib', 'TDLib auth stream error', error, stack);
          _completeSettlementWithError(error);
        },
      );

      await _waitForAuthSettled();
    } catch (error) {
      throw _mapError(error);
    }
  }

  Future<void> _handleAuthState(Map<String, dynamic> state) async {
    final client = _client;
    if (client == null || client.isClosed) return;
    final authType = state['@type'] as String?;

    if (authType == 'authorizationStateWaitTdlibParameters') {
      if (_sendingTdlibParameters) return;
      _sendingTdlibParameters = true;
      try {
        await client.invoke({
          '@type': 'setTdlibParameters',
          'use_test_dc': false,
          'database_directory': p.join(_tdlibDirectory!, 'db'),
          'files_directory': p.join(_tdlibDirectory!, 'files'),
          'database_encryption_key': _dbEncryptionKey ?? '',
          'use_file_database': true,
          'use_chat_info_database': true,
          'use_message_database': true,
          'use_secret_chats': false,
          'api_id': _apiId!,
          'api_hash': _apiHash!,
          'system_language_code': 'en',
          'device_model': 'InfinityVault Android',
          'system_version': '',
          'application_version': '1.0.0',
        });
      } catch (error) {
        _completeSettlementWithError(_mapError(error));
      } finally {
        _sendingTdlibParameters = false;
      }
      return;
    }

    if (authType == 'authorizationStateWaitPhoneNumber' ||
        authType == 'authorizationStateWaitCode' ||
        authType == 'authorizationStateWaitPassword' ||
        authType == 'authorizationStateReady' ||
        authType == 'authorizationStateClosed') {
      final completer = _authSettlementCompleter;
      if (completer != null && !completer.isCompleted) {
        completer.complete();
      }
    }
  }

  void _completeSettlementWithError(Object error) {
    final completer = _authSettlementCompleter;
    if (completer != null && !completer.isCompleted) {
      completer.completeError(error);
    }
  }

  Future<void> _waitForAuthSettled() async {
    final client = _client;
    if (client == null) {
      throw const TelegramGatewayException(
        'Telegram client is not initialized.',
        code: 400,
      );
    }
    final authType = client.authorizationType;
    if (authType == 'authorizationStateWaitPhoneNumber' ||
        authType == 'authorizationStateWaitCode' ||
        authType == 'authorizationStateWaitPassword' ||
        authType == 'authorizationStateReady') {
      return;
    }
    final completer = _authSettlementCompleter;
    if (completer != null && !completer.isCompleted) {
      await completer.future.timeout(
        const Duration(seconds: 25),
        onTimeout: () => throw const TelegramGatewayException(
          'Timed out waiting for Telegram client initialization.',
          code: 408,
          isNetworkError: true,
        ),
      );
    }
  }

  @override
  Future<TelegramAuthStage> getCurrentStage() async {
    final client = _client;
    if (client == null || client.isClosed) {
      return TelegramAuthStage.unconfigured;
    }
    return _mapStage(client.authorizationType);
  }

  TelegramAuthStage _mapStage(String? authType) {
    return switch (authType) {
      'authorizationStateWaitPhoneNumber' => TelegramAuthStage.waitPhoneNumber,
      'authorizationStateWaitCode' => TelegramAuthStage.waitCode,
      'authorizationStateWaitPassword' => TelegramAuthStage.waitPassword,
      'authorizationStateReady' => TelegramAuthStage.ready,
      'authorizationStateLoggingOut' ||
      'authorizationStateClosing' => TelegramAuthStage.loggingOut,
      _ => TelegramAuthStage.unconfigured,
    };
  }

  @override
  Future<TelegramUserProfile?> getConnectedUser() async {
    final client = _requireReadyClient();
    if (client == null) return null;
    try {
      final me = await client.invoke({'@type': 'getMe'});
      return _mapUser(me);
    } catch (error) {
      throw _mapError(error);
    }
  }

  TelegramUserProfile _mapUser(Map<String, dynamic> user) {
    final firstName = _asString(user['first_name']);
    final lastName = _asString(user['last_name']);
    final fullName = '$firstName $lastName'.trim();

    String? normalizedUsername;
    final usernames = _asMap(user['usernames']);
    if (usernames != null) {
      final active = usernames['active_usernames'];
      if (active is List && active.isNotEmpty) {
        final candidate = active.first?.toString().trim() ?? '';
        if (candidate.isNotEmpty) normalizedUsername = candidate;
      }
      normalizedUsername ??= _nonEmptyOrNull(
        _asString(usernames['editable_username']),
      );
    }
    normalizedUsername ??= _nonEmptyOrNull(_asString(user['username']));

    final phone = _asString(user['phone_number']);
    return TelegramUserProfile(
      userId: _asInt(user['id']),
      displayName: fullName.isNotEmpty
          ? fullName
          : (normalizedUsername ?? 'Telegram User'),
      username: normalizedUsername,
      phoneNumber: phone.isNotEmpty ? phone : null,
    );
  }

  @override
  Future<TelegramAuthResult> requestCode(String phoneNumber) async {
    final normalized = normalizeE164Phone(phoneNumber);
    final client = _requireInitializedClient();
    await _waitForAuthSettled();

    if (client.authorizationType == 'authorizationStateReady') {
      final user = await getConnectedUser();
      return TelegramAuthResult(
        stage: TelegramAuthStage.ready,
        userProfile: user,
      );
    }

    try {
      await _awaitAuthTransition(
        action: () => client.invoke({
          '@type': 'setAuthenticationPhoneNumber',
          'phone_number': normalized,
        }),
        predicate: (t) =>
            t == 'authorizationStateWaitCode' ||
            t == 'authorizationStateWaitPassword' ||
            t == 'authorizationStateReady',
      );
      return await _buildCurrentAuthResult();
    } catch (error) {
      throw _mapError(error);
    }
  }

  @override
  Future<TelegramAuthResult> verifyCode(String code) async {
    final cleaned = code.trim();
    if (cleaned.isEmpty) {
      throw const TelegramGatewayException(
        'Enter the Telegram verification code.',
        code: 400,
      );
    }
    final client = _requireInitializedClient();
    try {
      await _awaitAuthTransition(
        action: () => client.invoke({
          '@type': 'checkAuthenticationCode',
          'code': cleaned,
        }),
        predicate: (t) =>
            t == 'authorizationStateReady' ||
            t == 'authorizationStateWaitPassword',
      );
      return await _buildCurrentAuthResult();
    } catch (error) {
      throw _mapError(error);
    }
  }

  @override
  Future<TelegramAuthResult> verifyPassword(String password) async {
    if (password.isEmpty) {
      throw const TelegramGatewayException(
        'Enter your Telegram two-step verification password.',
        code: 400,
      );
    }
    final client = _requireInitializedClient();
    try {
      await _awaitAuthTransition(
        action: () => client.invoke({
          '@type': 'checkAuthenticationPassword',
          'password': password,
        }),
        predicate: (t) => t == 'authorizationStateReady',
      );
      return await _buildCurrentAuthResult();
    } catch (error) {
      throw _mapError(error);
    }
  }

  Future<void> _awaitAuthTransition({
    required Future<Map<String, dynamic>> Function() action,
    required bool Function(String?) predicate,
  }) async {
    final client = _requireInitializedClient();
    final completer = Completer<void>();
    late final StreamSubscription<Map<String, dynamic>> sub;
    sub = client.authorizationStates.listen((state) {
      if (predicate(state['@type'] as String?) && !completer.isCompleted) {
        completer.complete();
      }
    });
    try {
      await action();
      if (predicate(client.authorizationType)) {
        return;
      }
      await completer.future.timeout(
        const Duration(seconds: 30),
        onTimeout: () => throw const TelegramGatewayException(
          'Timed out waiting for Telegram authentication state change.',
          code: 408,
          isNetworkError: true,
        ),
      );
    } finally {
      await sub.cancel();
    }
  }

  Future<TelegramAuthResult> _buildCurrentAuthResult() async {
    final state = _client?.authorizationState;
    final type = state?['@type'] as String?;
    if (type == 'authorizationStateReady') {
      final profile = await getConnectedUser();
      return TelegramAuthResult(
        stage: TelegramAuthStage.ready,
        userProfile: profile,
      );
    }
    if (type == 'authorizationStateWaitPassword') {
      final hint = _asString(state?['password_hint']);
      return TelegramAuthResult(
        stage: TelegramAuthStage.waitPassword,
        passwordHint: hint.isNotEmpty ? hint : null,
      );
    }
    if (type == 'authorizationStateWaitCode') {
      return const TelegramAuthResult(stage: TelegramAuthStage.waitCode);
    }
    return TelegramAuthResult(stage: _mapStage(type));
  }

  @override
  Future<void> disconnect() async {
    final client = _client;
    if (client != null && !client.isClosed) {
      try {
        await client
            .invoke({'@type': 'logOut'})
            .timeout(const Duration(seconds: 15));
      } catch (error) {
        _logger.warning('TDLib', 'TDLib LogOut completed with warning', error);
      }
    }
    await _tearDownClientOnly();
    final dir = _tdlibDirectory;
    if (dir != null) {
      for (final sub in ['db', 'files']) {
        final target = io.Directory(p.join(dir, sub));
        if (target.existsSync()) {
          await target.delete(recursive: true);
        }
      }
    }
  }

  Future<void> _tearDownClientOnly() async {
    _savedMessagesChatId = null;
    await _authSub?.cancel();
    _authSub = null;
    await _connSub?.cancel();
    _connSub = null;
    final client = _client;
    _client = null;
    if (client != null && !client.isClosed) {
      await client.close();
    }
  }

  /// Finish a headless task without logging out or deleting the session.
  Future<void> close() async {
    await _tearDownClientOnly();
    await _runtimeErrorSub?.cancel();
    _runtimeErrorSub = null;
    await _runtime?.close();
    _runtime = null;
  }

  RawTdClient _requireInitializedClient() {
    final client = _client;
    if (client == null || client.isClosed) {
      throw const TelegramGatewayException(
        'Telegram is not initialized. Save API credentials first.',
        code: 401,
        isAuthExpired: true,
      );
    }
    return client;
  }

  RawTdClient? _requireReadyClient() {
    final client = _client;
    if (client == null || client.isClosed) return null;
    if (client.authorizationType == 'authorizationStateReady') {
      return client;
    }
    return null;
  }

  Future<int> _ensureSavedMessagesChatId() async {
    await _runtime?.ensureReceiving();
    final cached = _savedMessagesChatId;
    if (cached != null) return cached;
    final client = _requireReadyClient();
    if (client == null) {
      throw const TelegramGatewayException(
        'Connect Telegram in Settings before syncing Saved Messages.',
        code: 401,
        isAuthExpired: true,
      );
    }
    try {
      final me = await client.invoke({'@type': 'getMe'});
      final userId = _asInt(me['id']);
      final chat = await client.invoke({
        '@type': 'createPrivateChat',
        'user_id': userId,
        'force': false,
      });
      final chatId = _asInt(chat['id']);
      _savedMessagesChatId = chatId;
      return chatId;
    } catch (error) {
      throw _mapError(error);
    }
  }

  @override
  Future<TelegramUploadResult> uploadToSavedMessages({
    required io.File file,
    required String fileName,
    required String caption,
    TelegramProgressCallback? onProgress,
  }) async {
    if (!file.existsSync()) {
      throw TelegramGatewayException(
        'Source file missing for upload: ${file.path}',
        code: 404,
      );
    }
    final chatId = await _ensureSavedMessagesChatId();
    final client = _requireInitializedClient();
    final sizeBytes = await file.length();

    io.File uploadSource = file;
    io.Directory? tempDir;
    if (p.basename(file.path) != fileName) {
      tempDir = await io.Directory.systemTemp.createTemp('iv_tg_up_');
      final safeName = p.basename(fileName);
      final stagedPath = p.join(tempDir.path, safeName);
      try {
        await io.Link(stagedPath).create(file.path);
        uploadSource = io.File(stagedPath);
      } catch (_) {
        uploadSource = await file.copy(stagedPath);
      }
    }

    int? trackedFileId;
    int? pendingTempMsgId;
    final ackCompleter = Completer<int>();
    late final StreamSubscription<Map<String, dynamic>> sub;

    sub = client.updates.listen((update) {
      final type = update['@type'] as String?;
      if (type == 'updateFile' && trackedFileId != null) {
        final fileMap = _asMap(update['file']);
        if (fileMap != null && _asInt(fileMap['id']) == trackedFileId) {
          final expected = _asInt(fileMap['expected_size']);
          final total = expected > 0 ? expected : sizeBytes;
          final remote = _asMap(fileMap['remote']);
          final uploaded = _asInt(remote?['uploaded_size']);
          onProgress?.call(uploaded, total);
        }
      } else if (type == 'updateMessageSendSucceeded' &&
          pendingTempMsgId != null &&
          _asInt(update['old_message_id']) == pendingTempMsgId) {
        final msg = _asMap(update['message']);
        if (!ackCompleter.isCompleted) {
          ackCompleter.complete(_asInt(msg?['id']));
        }
      } else if (type == 'updateMessageSendFailed' &&
          pendingTempMsgId != null &&
          _asInt(update['old_message_id']) == pendingTempMsgId) {
        if (!ackCompleter.isCompleted) {
          final err = _asMap(update['error']);
          ackCompleter.completeError(
            _mapTdError(
              _asInt(err?['code'], fallback: 500),
              _asString(err?['message'], fallback: 'Message send failed'),
            ),
          );
        }
      }
    });

    try {
      final sent = await client.invoke({
        '@type': 'sendMessage',
        'chat_id': chatId,
        'input_message_content': {
          '@type': 'inputMessageDocument',
          'document': {'@type': 'inputFileLocal', 'path': uploadSource.path},
          'disable_content_type_detection': true,
          'caption': {
            '@type': 'formattedText',
            'text': caption,
            'entities': const [],
          },
        },
      });
      pendingTempMsgId = _asInt(sent['id']);
      final content = _asMap(sent['content']);
      if (content?['@type'] == 'messageDocument') {
        final doc = _asMap(content?['document']);
        final docFile = _asMap(doc?['document']);
        if (docFile != null) {
          trackedFileId = _asInt(docFile['id']);
        }
      }

      if (sent['sending_state'] == null) {
        onProgress?.call(sizeBytes, sizeBytes);
        return TelegramUploadResult(
          messageId: pendingTempMsgId,
          sizeBytes: sizeBytes,
        );
      }

      final confirmedId = await ackCompleter.future.timeout(
        const Duration(minutes: 30),
        onTimeout: () => throw const TelegramGatewayException(
          'Timed out uploading media to Telegram Saved Messages.',
          code: 408,
          isNetworkError: true,
        ),
      );
      onProgress?.call(sizeBytes, sizeBytes);
      return TelegramUploadResult(messageId: confirmedId, sizeBytes: sizeBytes);
    } catch (error) {
      throw _mapError(error);
    } finally {
      await sub.cancel();
      if (tempDir != null && tempDir.existsSync()) {
        await tempDir.delete(recursive: true);
      }
    }
  }

  @override
  Future<TelegramVideoSource> openVideo(int messageId) async {
    final chatId = await _ensureSavedMessagesChatId();
    final client = _requireInitializedClient();
    const timeout = Duration(seconds: 10);
    final message = await client.invoke({
      '@type': 'getMessage',
      'chat_id': chatId,
      'message_id': messageId,
    }, timeout: timeout);
    final file = _extractFileFromMessageMap(message);
    final id = _asInt(file?['id']);
    final size = _asInt(file?['size']);
    if (id <= 0 || size <= 0) {
      throw const TelegramGatewayException('Video size unavailable');
    }
    return TelegramVideoSource(size, (offset, count) async {
      if (offset < 0 || count <= 0 || offset + count > size) {
        throw const TelegramGatewayException('Invalid video range');
      }
      final result = await client.invoke({
        '@type': 'downloadFile',
        'file_id': id,
        'priority': 32,
        'offset': offset,
        'limit': count,
        'synchronous': true,
      }, timeout: timeout);
      final local = _asMap(result['local']);
      final path = _asString(local?['path']);
      if (path.isEmpty || _asInt(result['id']) != id) {
        throw const TelegramGatewayException('No local video range');
      }
      // Sparse TDLib files can contain holes. File length alone is not proof
      // that a requested range has been downloaded.
      if (local?['is_downloading_completed'] != true) {
        final prefix = await client.invoke({
          '@type': 'getFileDownloadedPrefixSize',
          'file_id': id,
          'offset': offset,
        }, timeout: const Duration(seconds: 2));
        if (_asInt(prefix['size']) < count) {
          throw const TelegramGatewayException('Video range incomplete');
        }
      }
      final input = await io.File(path).open();
      try {
        await input.setPosition(offset);
        final bytes = await input.read(count);
        if (bytes.length != count) {
          throw const TelegramGatewayException('Video range truncated');
        }
        return bytes;
      } finally {
        await input.close();
      }
    });
  }

  @override
  Future<bool> verifyOriginal({
    required int accountId,
    required int messageId,
    required String vaultId,
    required String checksum,
    required int size,
  }) async {
    final chat = await _ensureSavedMessagesChatId();
    final client = _requireInitializedClient();
    final root = _tdlibDirectory;
    if (root == null || chat != accountId || accountId <= 0 || messageId <= 0) {
      return false;
    }

    // A plain getMessage can succeed from the local database. Require an
    // explicit Saved Messages search for the caption on each side of the read.
    Future<Map<String, dynamic>?> find() async {
      if (_client != client ||
          (await getConnectedUser())?.userId != accountId) {
        return null;
      }
      final result = await client.invoke({
        '@type': 'searchChatMessages',
        'chat_id': chat,
        'query': vaultId,
        'from_message_id': 0,
        'offset': 0,
        'limit': 20,
        'filter': {'@type': 'searchMessagesFilterDocument'},
      }, timeout: const Duration(seconds: 15));
      final messages = result['messages'];
      if (messages is! List) return null;
      for (final raw in messages) {
        final message = _asMap(raw);
        if (message == null ||
            _asInt(message['chat_id']) != chat ||
            _asInt(message['id']) != messageId ||
            message['sending_state'] != null) {
          continue;
        }
        final saved = _mapSavedMessageMap(message);
        if (saved == null ||
            !saved.caption.split('\n').contains('Vault ID: $vaultId')) {
          continue;
        }
        final file = _extractFileFromMessageMap(message);
        if (file == null || _asInt(file['size']) != size) continue;
        final remote = _asMap(file['remote']);
        if (remote?['is_uploading_completed'] == true &&
            _asString(remote?['unique_id']).isNotEmpty) {
          return file;
        }
      }
      return null;
    }

    final file = await find();
    if (file == null) return false;
    final local = _asMap(file['local']);
    // TDLib can return the upload source or a previous download without
    // contacting Telegram. Neither is sufficient evidence for deletion.
    if (local == null ||
        local['can_be_downloaded'] != true ||
        local['is_downloading_completed'] != false ||
        local['is_downloading_active'] != false ||
        local['downloaded_size'] != 0) {
      return false;
    }
    final downloaded = await client.invoke({
      '@type': 'downloadFile',
      'file_id': _asInt(file['id']),
      'priority': 16,
      'offset': 0,
      'limit': 0,
      'synchronous': true,
    }, timeout: const Duration(minutes: 5));
    final result = _asMap(downloaded['local']);
    if (result?['is_downloading_completed'] != true) return false;
    final copy = io.File(_asString(result?['path']));
    if (!p.isWithin(
          await io.Directory(root).resolveSymbolicLinks(),
          await copy.resolveSymbolicLinks(),
        ) ||
        await copy.length() != size ||
        await HashUtils.sha256File(copy) != checksum) {
      return false;
    }
    final identity = _asMap(file['remote'])?['unique_id'];
    if (_client != client ||
        result?['can_be_deleted'] != true ||
        _asMap(downloaded['remote'])?['unique_id'] != identity) {
      return false;
    }
    // Release only the new verification download through TDLib's local
    // cache API. No Saved Messages deletion is involved in this flow.
    await client.invoke({
      '@type': 'deleteFile',
      'file_id': _asInt(downloaded['id']),
    });
    if (await copy.exists()) return false;
    final again = await find();
    return _client == client &&
        again != null &&
        _asMap(again['remote'])?['unique_id'] == identity;
  }

  @override
  Future<io.File> downloadMediaFromSavedMessages({
    required int messageId,
    required io.File destinationFile,
    TelegramDownloadPriority? priority,
    TelegramProgressCallback? onProgress,
  }) async {
    final chatId = await _ensureSavedMessagesChatId();
    final client = _requireInitializedClient();

    try {
      final message = await client.invoke({
        '@type': 'getMessage',
        'chat_id': chatId,
        'message_id': messageId,
      });
      final tdFile = _extractFileFromMessageMap(message);
      if (tdFile == null) {
        throw const TelegramGatewayException(
          'Telegram message contains no downloadable media.',
          code: 404,
        );
      }

      return await _downloadTdFile(
        client: client,
        tdFile: tdFile,
        destinationFile: destinationFile,
        livePriority: priority,
        onProgress: onProgress,
        timeout: const Duration(minutes: 15),
      );
    } catch (error) {
      throw _mapError(error);
    }
  }

  @override
  Future<TelegramThumbnailFetchResult> downloadThumbnailFromSavedMessages({
    required int messageId,
    required io.File destinationThumbFile,
    io.File? destinationMicroFile,
    io.File? fallbackOriginalFile,
    int maxFallbackDownloadBytes = 20 * 1024 * 1024,
  }) async {
    final chatId = await _ensureSavedMessagesChatId();
    final client = _requireInitializedClient();

    try {
      final message = await client.invoke({
        '@type': 'getMessage',
        'chat_id': chatId,
        'message_id': messageId,
      });
      final content = _asMap(message['content']);
      if (content == null) {
        return const TelegramThumbnailFetchResult();
      }

      var wroteMicro = false;
      if (destinationMicroFile != null && !destinationMicroFile.existsSync()) {
        final miniBytes = _extractMiniThumbnailBytes(content);
        if (miniBytes != null && miniBytes.isNotEmpty) {
          await _atomicWriteBytes(miniBytes, destinationMicroFile);
          wroteMicro = true;
        }
      }

      final previewTdFile = _extractPreviewThumbFileFromContent(content);
      if (previewTdFile != null) {
        final downloadedThumb = await _downloadTdFile(
          client: client,
          tdFile: previewTdFile,
          destinationFile: destinationThumbFile,
          priority: 20,
          timeout: const Duration(seconds: 30),
        );
        return TelegramThumbnailFetchResult(
          thumbFile: downloadedThumb,
          wroteMicro: wroteMicro,
        );
      }

      // Uncompressed image document without server-side thumbnail: pull once
      // only if within size budget so local native thumbnailer can scale it.
      if (fallbackOriginalFile != null &&
          content['@type'] == 'messageDocument') {
        final doc = _asMap(content['document']);
        final mime = _asString(doc?['mime_type']).toLowerCase();
        final docFile = _asMap(doc?['document']);
        if (mime.startsWith('image/') && docFile != null) {
          final size = _asInt(docFile['size']);
          final total = size > 0 ? size : _asInt(docFile['expected_size']);
          if (total <= 0 || total <= maxFallbackDownloadBytes) {
            final downloaded = await _downloadTdFile(
              client: client,
              tdFile: docFile,
              destinationFile: fallbackOriginalFile,
              priority: 16,
              timeout: const Duration(minutes: 2),
            );
            return TelegramThumbnailFetchResult(
              sourceOriginalFile: downloaded,
              wroteMicro: wroteMicro,
            );
          }
        }
      }

      return TelegramThumbnailFetchResult(wroteMicro: wroteMicro);
    } catch (error) {
      throw _mapError(error);
    }
  }

  Future<io.File> _downloadTdFile({
    required RawTdClient client,
    required Map<String, dynamic> tdFile,
    required io.File destinationFile,
    TelegramProgressCallback? onProgress,
    int priority = 32,
    TelegramDownloadPriority? livePriority,
    Duration timeout = const Duration(minutes: 15),
  }) async {
    final tdFileId = _asInt(tdFile['id']);
    final local = _asMap(tdFile['local']);
    final localCompleted = local?['is_downloading_completed'] == true;
    final localPath = _asString(local?['path']);
    if (localCompleted &&
        localPath.isNotEmpty &&
        io.File(localPath).existsSync()) {
      final size = _asInt(tdFile['size']);
      final total = size > 0 ? size : _asInt(tdFile['expected_size']);
      onProgress?.call(total, total);
      return await _atomicCopyFile(io.File(localPath), destinationFile);
    }

    final doneCompleter = Completer<String>();
    late final StreamSubscription<Map<String, dynamic>> sub;
    sub = client.updates.where((u) => u['@type'] == 'updateFile').listen((
      update,
    ) {
      final updated = _asMap(update['file']);
      if (updated == null || _asInt(updated['id']) != tdFileId) return;
      final expected = _asInt(updated['expected_size']);
      final size = _asInt(updated['size']);
      final total = expected > 0 ? expected : size;
      final loc = _asMap(updated['local']);
      final downloaded = _asInt(loc?['downloaded_size']);
      onProgress?.call(downloaded, total);
      final completed = loc?['is_downloading_completed'] == true;
      final path = _asString(loc?['path']);
      if (completed && path.isNotEmpty && !doneCompleter.isCompleted) {
        doneCompleter.complete(path);
      }
    });

    Map<String, dynamic> request() => {
      '@type': 'downloadFile',
      'file_id': tdFileId,
      'priority': livePriority?.value ?? priority,
      'offset': 0,
      'limit': 0,
      'synchronous': false,
    };
    void promote() => client.send(request());
    livePriority?.addListener(promote);
    try {
      final initial = await client.invoke(request());
      final initLocal = _asMap(initial['local']);
      final initDone = initLocal?['is_downloading_completed'] == true;
      final initPath = _asString(initLocal?['path']);
      if (initDone && initPath.isNotEmpty && io.File(initPath).existsSync()) {
        return await _atomicCopyFile(io.File(initPath), destinationFile);
      }

      final sourcePath = await doneCompleter.future.timeout(
        timeout,
        onTimeout: () => throw const TelegramGatewayException(
          'Timed out downloading media from Telegram Saved Messages.',
          code: 408,
          isNetworkError: true,
        ),
      );
      return await _atomicCopyFile(io.File(sourcePath), destinationFile);
    } finally {
      livePriority?.removeListener(promote);
      await sub.cancel();
    }
  }

  Future<io.File> _atomicWriteBytes(
    List<int> bytes,
    io.File destinationFile,
  ) async {
    await destinationFile.parent.create(recursive: true);
    final partFile = io.File('${destinationFile.path}.part');
    if (partFile.existsSync()) {
      await partFile.delete();
    }
    await partFile.writeAsBytes(bytes, flush: true);
    return partFile.rename(destinationFile.path);
  }

  List<int>? _extractMiniThumbnailBytes(Map<String, dynamic> content) {
    Map<String, dynamic>? holder;
    switch (content['@type']) {
      case 'messagePhoto':
        holder = _asMap(content['photo']);
      case 'messageVideo':
        holder = _asMap(content['video']);
      case 'messageDocument':
        holder = _asMap(content['document']);
    }
    final mini = _asMap(holder?['minithumbnail']);
    final data = _asString(mini?['data']);
    if (data.isEmpty) return null;
    try {
      return base64.decode(data);
    } catch (_) {
      return null;
    }
  }

  Map<String, dynamic>? _extractPreviewThumbFileFromContent(
    Map<String, dynamic> content,
  ) {
    switch (content['@type']) {
      case 'messagePhoto':
        final sizes = _asMap(content['photo'])?['sizes'];
        if (sizes is! List || sizes.isEmpty) return null;
        // Prefer medium ~320px ('m') or smallest size >= 200px so grid loads
        // in tens of milliseconds instead of pulling full-res photos.
        Map<String, dynamic>? best;
        for (final entry in sizes) {
          final sizeMap = _asMap(entry);
          if (sizeMap == null) continue;
          final type = _asString(sizeMap['type']);
          final w = _asInt(sizeMap['width']);
          final h = _asInt(sizeMap['height']);
          if (type == 'm') {
            best = sizeMap;
            break;
          }
          if (best == null && (w >= 200 || h >= 200)) {
            best = sizeMap;
          }
        }
        best ??= _asMap(sizes.first);
        return _asMap(best?['photo']);

      case 'messageVideo':
        return _asMap(_asMap(_asMap(content['video'])?['thumbnail'])?['file']);

      case 'messageDocument':
        return _asMap(
          _asMap(_asMap(content['document'])?['thumbnail'])?['file'],
        );

      default:
        return null;
    }
  }

  static int _copyId = 0;

  Future<io.File> _atomicCopyFile(
    io.File source,
    io.File destinationFile,
  ) async {
    await destinationFile.parent.create(recursive: true);
    final partFile = io.File('${destinationFile.path}.${_copyId++}.part');
    try {
      await source.copy(partFile.path);
      return await partFile.rename(destinationFile.path);
    } on io.FileSystemException {
      if (await partFile.exists()) await partFile.delete();
      rethrow;
    }
  }

  Map<String, dynamic>? _extractFileFromMessageMap(
    Map<String, dynamic> message,
  ) {
    final content = _asMap(message['content']);
    if (content == null) return null;
    switch (content['@type']) {
      case 'messageDocument':
        return _asMap(_asMap(content['document'])?['document']);
      case 'messageVideo':
        return _asMap(_asMap(content['video'])?['video']);
      case 'messagePhoto':
        final photo = _asMap(content['photo']);
        final sizes = photo?['sizes'];
        if (sizes is List && sizes.isNotEmpty) {
          final last = _asMap(sizes.last);
          return _asMap(last?['photo']);
        }
        return null;
      default:
        return null;
    }
  }

  @override
  Future<Map<int, bool>> checkMessagesExist(List<int> messageIds) async {
    if (messageIds.isEmpty) return const {};
    final chatId = await _ensureSavedMessagesChatId();
    final client = _requireInitializedClient();
    final result = <int, bool>{};

    const concurrency = 10;
    for (var i = 0; i < messageIds.length; i += concurrency) {
      final slice = messageIds.sublist(
        i,
        (i + concurrency).clamp(0, messageIds.length),
      );
      await Future.wait(
        slice.map((msgId) async {
          try {
            await client.invoke({
              '@type': 'getMessage',
              'chat_id': chatId,
              'message_id': msgId,
            });
            result[msgId] = true;
          } on RawTdErrorException catch (err) {
            if (err.code == 404) {
              result[msgId] = false;
            } else {
              throw _mapTdError(err.code, err.message);
            }
          }
        }),
      );
    }
    return result;
  }

  @override
  Future<void> deleteSavedMessages(List<int> messageIds) async {
    if (messageIds.isEmpty) return;
    final chatId = await _ensureSavedMessagesChatId();
    final client = _requireInitializedClient();

    const chunkSize = 100;
    for (var i = 0; i < messageIds.length; i += chunkSize) {
      final chunk = messageIds.sublist(
        i,
        (i + chunkSize).clamp(0, messageIds.length),
      );
      try {
        await client.invoke({
          '@type': 'deleteMessages',
          'chat_id': chatId,
          'message_ids': chunk,
          'revoke': true,
        });
      } catch (error) {
        throw _mapError(error);
      }
    }
  }

  @override
  Future<List<TelegramSavedMessage>> iterSavedMessages({
    int limit = 200,
  }) async {
    final chatId = await _ensureSavedMessagesChatId();
    final client = _requireInitializedClient();
    await _runtime?.ensureReceiving();
    client.send({
      '@type': 'setOption',
      'name': 'online',
      'value': {'@type': 'optionValueBoolean', 'value': true},
    });

    try {
      await client.invoke({'@type': 'openChat', 'chat_id': chatId});
    } catch (_) {}

    final byMessageId = <int, TelegramSavedMessage>{};
    try {
      await _collectFilteredHistory(
        client: client,
        chatId: chatId,
        filterType: 'searchMessagesFilterDocument',
        limit: limit,
        into: byMessageId,
      );
      await _collectFilteredHistory(
        client: client,
        chatId: chatId,
        filterType: 'searchMessagesFilterPhotoAndVideo',
        limit: limit,
        into: byMessageId,
      );
      if (byMessageId.isEmpty) {
        await _collectChatHistoryFallback(
          client: client,
          chatId: chatId,
          limit: limit,
          into: byMessageId,
        );
      }
    } catch (error) {
      _logger.warning(
        'TDLib',
        'Filtered search failed, trying getChatHistory fallback',
        error,
      );
      try {
        await _collectChatHistoryFallback(
          client: client,
          chatId: chatId,
          limit: limit,
          into: byMessageId,
        );
      } catch (_) {
        throw _mapError(error);
      }
    } finally {
      client.send({'@type': 'closeChat', 'chat_id': chatId});
    }

    final sorted = byMessageId.values.toList()
      ..sort((a, b) => b.messageId.compareTo(a.messageId));
    return sorted.take(limit).toList();
  }

  Future<void> _collectFilteredHistory({
    required RawTdClient client,
    required int chatId,
    required String filterType,
    required int limit,
    required Map<int, TelegramSavedMessage> into,
  }) async {
    var fromMessageId = 0;
    var scanned = 0;
    var pages = 0;

    while (scanned < limit && pages < 50) {
      pages += 1;
      final batchLimit = (limit - scanned).clamp(1, 50);
      _logger.info(
        'TDLib',
        'SearchChatMessages $filterType from=$fromMessageId limit=$batchLimit',
      );
      final found = await client.invoke({
        '@type': 'searchChatMessages',
        'chat_id': chatId,
        'query': '',
        'from_message_id': fromMessageId,
        'offset': 0,
        'limit': batchLimit,
        'filter': {'@type': filterType},
      }, timeout: const Duration(seconds: 60));

      final messages = found['messages'];
      if (messages is List) {
        for (final rawMsg in messages) {
          scanned += 1;
          final msgMap = _asMap(rawMsg);
          if (msgMap == null) continue;
          final mapped = _mapSavedMessageMap(msgMap);
          if (mapped != null) {
            into[mapped.messageId] = mapped;
          }
        }
      }

      final nextFromId = _asInt(found['next_from_message_id']);
      if (nextFromId == 0 || nextFromId == fromMessageId) {
        break;
      }
      fromMessageId = nextFromId;
    }
  }

  Future<void> _collectChatHistoryFallback({
    required RawTdClient client,
    required int chatId,
    required int limit,
    required Map<int, TelegramSavedMessage> into,
  }) async {
    var fromMessageId = 0;
    var scanned = 0;
    var pages = 0;

    while (scanned < limit && pages < 50) {
      pages += 1;
      final batchLimit = (limit - scanned).clamp(1, 100);
      final res = await client.invoke({
        '@type': 'getChatHistory',
        'chat_id': chatId,
        'from_message_id': fromMessageId,
        'offset': 0,
        'limit': batchLimit,
        'only_local': false,
      }, timeout: const Duration(seconds: 45));

      final messages = res['messages'];
      if (messages is! List || messages.isEmpty) break;

      var oldestId = 0;
      for (final rawMsg in messages) {
        scanned += 1;
        final msgMap = _asMap(rawMsg);
        if (msgMap == null) continue;
        final id = _asInt(msgMap['id']);
        if (id > 0 && (oldestId == 0 || id < oldestId)) {
          oldestId = id;
        }
        final mapped = _mapSavedMessageMap(msgMap);
        if (mapped != null) {
          into[mapped.messageId] = mapped;
        }
      }

      if (oldestId == 0 || oldestId == fromMessageId) break;
      fromMessageId = oldestId;
    }
  }

  TelegramSavedMessage? _mapSavedMessageMap(Map<String, dynamic> message) {
    final msgId = _asInt(message['id']);
    if (msgId == 0) return null;
    final dateSec = _asInt(message['date']);
    final dateUtc = DateTime.fromMillisecondsSinceEpoch(
      dateSec * 1000,
      isUtc: true,
    );
    final content = _asMap(message['content']);
    if (content == null) return null;

    final captionText = _asString(_asMap(content['caption'])?['text']);

    switch (content['@type']) {
      case 'messageDocument':
        final doc = _asMap(content['document']);
        final docFile = _asMap(doc?['document']);
        if (doc == null || docFile == null) return null;
        final rawMime = _asString(doc['mime_type']);
        final mime = rawMime.isNotEmpty ? rawMime : 'application/octet-stream';
        final mediaType = mime.startsWith('video/')
            ? 'video'
            : (mime.startsWith('image/') ? 'photo' : 'document');
        final rawName = _asString(doc['file_name']);
        final size = _asInt(docFile['size']);
        final expectedSize = _asInt(docFile['expected_size']);
        return TelegramSavedMessage(
          messageId: msgId,
          dateUtc: dateUtc,
          mediaType: mediaType,
          fileId: _asInt(docFile['id']),
          fileName: rawName.isNotEmpty ? rawName : 'telegram_$msgId',
          mimeType: mime,
          sizeBytes: size > 0 ? size : expectedSize,
          caption: captionText,
        );

      case 'messageVideo':
        final video = _asMap(content['video']);
        final vidFile = _asMap(video?['video']);
        if (video == null || vidFile == null) return null;
        final rawName = _asString(video['file_name']);
        final rawMime = _asString(video['mime_type']);
        final size = _asInt(vidFile['size']);
        final expectedSize = _asInt(vidFile['expected_size']);
        final w = _asInt(video['width']);
        final h = _asInt(video['height']);
        final dur = _asDouble(video['duration']);
        return TelegramSavedMessage(
          messageId: msgId,
          dateUtc: dateUtc,
          mediaType: 'video',
          fileId: _asInt(vidFile['id']),
          fileName: rawName.isNotEmpty ? rawName : 'video_$msgId.mp4',
          mimeType: rawMime.isNotEmpty ? rawMime : 'video/mp4',
          sizeBytes: size > 0 ? size : expectedSize,
          width: w > 0 ? w : null,
          height: h > 0 ? h : null,
          duration: dur > 0 ? dur : null,
          caption: captionText,
        );

      case 'messagePhoto':
        final photo = _asMap(content['photo']);
        final sizes = photo?['sizes'];
        if (sizes is! List || sizes.isEmpty) return null;
        final largest = _asMap(sizes.last);
        final photoFile = _asMap(largest?['photo']);
        if (largest == null || photoFile == null) return null;
        final size = _asInt(photoFile['size']);
        final expectedSize = _asInt(photoFile['expected_size']);
        final w = _asInt(largest['width']);
        final h = _asInt(largest['height']);
        return TelegramSavedMessage(
          messageId: msgId,
          dateUtc: dateUtc,
          mediaType: 'photo',
          fileId: _asInt(photoFile['id']),
          fileName: 'photo_$msgId.jpg',
          mimeType: 'image/jpeg',
          sizeBytes: size > 0 ? size : expectedSize,
          width: w > 0 ? w : null,
          height: h > 0 ? h : null,
          caption: captionText,
        );

      default:
        return null;
    }
  }

  static Map<String, dynamic>? _asMap(Object? value) {
    if (value is Map<String, dynamic>) return value;
    if (value is Map) return value.cast<String, dynamic>();
    return null;
  }

  static int _asInt(Object? value, {int fallback = 0}) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value) ?? fallback;
    return fallback;
  }

  static double _asDouble(Object? value, {double fallback = 0.0}) {
    if (value is double) return value;
    if (value is num) return value.toDouble();
    if (value is String) return double.tryParse(value) ?? fallback;
    return fallback;
  }

  static String _asString(Object? value, {String fallback = ''}) {
    if (value is String) return value;
    return fallback;
  }

  static String? _nonEmptyOrNull(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  TelegramGatewayException _mapError(Object error) {
    if (error is TelegramGatewayException) return error;
    if (error is RawTdErrorException) {
      return _mapTdError(error.code, error.message);
    }
    if (error is RawTdClientException) {
      return TelegramGatewayException(
        error.message,
        code: error.isTimeout ? 408 : 500,
        isNetworkError: error.isTimeout,
        cause: error,
      );
    }
    if (error is TimeoutException) {
      return TelegramGatewayException(
        error.message ?? 'Telegram request timed out.',
        code: 408,
        isNetworkError: true,
        cause: error,
      );
    }
    return TelegramGatewayException(error.toString(), cause: error);
  }

  TelegramGatewayException _mapTdError(int code, String msg) {
    final upper = msg.toUpperCase();
    if (code == 401 ||
        upper.contains('AUTH_KEY') ||
        upper.contains('SESSION_REVOKED') ||
        upper.contains('USER_DEACTIVATED')) {
      return TelegramGatewayException(
        'Telegram authorization expired. Reconnect your account.',
        code: code,
        isAuthExpired: true,
      );
    }
    if (upper.contains('PHONE_CODE_INVALID')) {
      return TelegramGatewayException(
        'The verification code is incorrect.',
        code: code,
      );
    }
    if (upper.contains('PHONE_CODE_EXPIRED')) {
      return TelegramGatewayException(
        'The verification code has expired. Request a new code.',
        code: code,
      );
    }
    if (upper.contains('PASSWORD_HASH_INVALID')) {
      return TelegramGatewayException(
        'The two-step verification password is incorrect.',
        code: code,
      );
    }
    if (upper.contains('NETWORK') ||
        upper.contains('TIMEOUT') ||
        upper.contains('CONNECTION')) {
      return TelegramGatewayException(msg, code: code, isNetworkError: true);
    }
    return TelegramGatewayException(msg, code: code);
  }
}
