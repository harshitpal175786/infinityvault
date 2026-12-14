import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:isolate';

import 'package:ffi/ffi.dart';

/// Exception raised when TDLib returns an `@type: 'error'` object.
class RawTdErrorException implements Exception {
  const RawTdErrorException(this.code, this.message);

  final int code;
  final String message;

  @override
  String toString() => 'RawTdErrorException($code: $message)';
}

/// Exception raised when TDLib fails to respond or the client is closed.
class RawTdClientException implements Exception {
  const RawTdClientException(this.message, {this.isTimeout = false});

  final String message;
  final bool isTimeout;

  @override
  String toString() => message;
}

typedef _TdCreateClientIdNative = Int32 Function();
typedef _TdCreateClientIdDart = int Function();
typedef _TdSendNative = Void Function(Int32 clientId, Pointer<Utf8> request);
typedef _TdSendDart = void Function(int clientId, Pointer<Utf8> request);
typedef _TdReceiveNative = Pointer<Utf8> Function(Double timeout);
typedef _TdReceiveDart = Pointer<Utf8> Function(double timeout);
typedef _TdExecuteNative = Pointer<Utf8> Function(Pointer<Utf8> request);
typedef _TdExecuteDart = Pointer<Utf8> Function(Pointer<Utf8> request);

class _TdJsonBindings {
  static bool _loaded = false;
  static late final _TdCreateClientIdDart createClientId;
  static late final _TdSendDart send;
  static late final _TdReceiveDart receive;
  static late final _TdExecuteDart execute;

  static void ensureLoaded([String? libraryPath]) {
    if (_loaded) return;
    final lib = libraryPath != null
        ? DynamicLibrary.open(libraryPath)
        : (Platform.isAndroid || Platform.isLinux)
        ? DynamicLibrary.open('libtdjson.so')
        : Platform.isWindows
        ? DynamicLibrary.open('tdjson.dll')
        : DynamicLibrary.process();

    createClientId = lib
        .lookupFunction<_TdCreateClientIdNative, _TdCreateClientIdDart>(
          'td_create_client_id',
          isLeaf: true,
        );
    send = lib.lookupFunction<_TdSendNative, _TdSendDart>(
      'td_send',
      isLeaf: true,
    );
    receive = lib.lookupFunction<_TdReceiveNative, _TdReceiveDart>(
      'td_receive',
    );
    execute = lib.lookupFunction<_TdExecuteNative, _TdExecuteDart>(
      'td_execute',
    );
    _loaded = true;
  }

  static void sendJson(int clientId, String jsonStr) {
    final ptr = jsonStr.toNativeUtf8();
    try {
      send(clientId, ptr);
    } finally {
      malloc.free(ptr);
    }
  }

  static String? executeJson(String jsonStr) {
    final ptr = jsonStr.toNativeUtf8();
    try {
      final res = execute(ptr);
      return res == nullptr ? null : res.toDartString();
    } finally {
      malloc.free(ptr);
    }
  }

  static String? receiveJson(double timeoutSeconds) {
    final res = receive(timeoutSeconds);
    return res == nullptr ? null : res.toDartString();
  }
}

class _WorkerStartConfig {
  const _WorkerStartConfig({required this.events, this.libraryPath});

  final SendPort events;
  final String? libraryPath;
}

const Set<String> _wantedUpdateTypes = {
  'updateAuthorizationState',
  'updateConnectionState',
  'updateFile',
  'updateMessageSendSucceeded',
  'updateMessageSendFailed',
};

void _tdReceiveWorkerMain(_WorkerStartConfig config) {
  _TdJsonBindings.ensureLoaded(config.libraryPath);

  final control = ReceivePort();
  var stopped = false;
  control.listen((msg) {
    if (msg == 'stop') {
      stopped = true;
    }
  });
  config.events.send(control.sendPort);

  final batch = <Map<String, dynamic>>[];
  while (!stopped) {
    try {
      final raw = _TdJsonBindings.receiveJson(1.0);
      if (raw == null) {
        if (batch.isNotEmpty) {
          config.events.send(List<Map<String, dynamic>>.from(batch));
          batch.clear();
        }
        continue;
      }
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) continue;

      final type = decoded['@type'] as String?;
      final hasExtra = decoded.containsKey('@extra');
      // Forward all direct RPC responses (`@extra`) and relevant updates,
      // skipping unrelated noisy updates (e.g. reactions/chat list) whose
      // fields differ across TDLib native versions.
      if (hasExtra || (type != null && _wantedUpdateTypes.contains(type))) {
        batch.add(decoded);
        if (batch.length >= 16) {
          config.events.send(List<Map<String, dynamic>>.from(batch));
          batch.clear();
        }
      }

      // Drain buffered events without blocking.
      while (!stopped && batch.length < 16) {
        final nextRaw = _TdJsonBindings.receiveJson(0.0);
        if (nextRaw == null) break;
        final nextDecoded = jsonDecode(nextRaw);
        if (nextDecoded is! Map<String, dynamic>) continue;
        final nextType = nextDecoded['@type'] as String?;
        final nextHasExtra = nextDecoded.containsKey('@extra');
        if (nextHasExtra ||
            (nextType != null && _wantedUpdateTypes.contains(nextType))) {
          batch.add(nextDecoded);
        }
      }

      if (batch.isNotEmpty) {
        config.events.send(List<Map<String, dynamic>>.from(batch));
        batch.clear();
      }
    } catch (error) {
      if (batch.isNotEmpty) {
        config.events.send(List<Map<String, dynamic>>.from(batch));
        batch.clear();
      }
      config.events.send(<String, dynamic>{
        '@type': '_tdReceiveFatal',
        'error': error.toString(),
      });
      break;
    }
  }
  control.close();
}

/// Process-wide raw JSON TDLib runtime immune to TL schema drift between
/// `libtdjson.so` and generated Dart model wrappers.
class RawTdRuntime {
  RawTdRuntime._(this._libraryPath);

  static RawTdRuntime? _instance;
  static Future<RawTdRuntime>? _starting;

  static RawTdRuntime? get instance => _instance;

  final String? _libraryPath;
  final Map<int, RawTdClient> _clients = {};
  final Map<int, _PendingRequest> _pending = {};
  int _nextExtra = 1;

  ReceivePort? _events;
  SendPort? _control;
  Isolate? _worker;
  bool _receiving = false;
  bool _closed = false;
  int _generation = 0;

  final StreamController<Object> _errors = StreamController.broadcast();
  Stream<Object> get errors => _errors.stream;

  Iterable<RawTdClient> get clients => _clients.values;

  static Future<RawTdRuntime> start({
    String? libraryPath,
    int logVerbosityLevel = 1,
  }) {
    final running = _instance;
    if (running != null && !running._closed) {
      return Future.value(running);
    }
    return _starting ??= _startInternal(
      libraryPath: libraryPath,
      logVerbosityLevel: logVerbosityLevel,
    ).whenComplete(() => _starting = null);
  }

  static Future<RawTdRuntime> _startInternal({
    String? libraryPath,
    required int logVerbosityLevel,
  }) async {
    _TdJsonBindings.ensureLoaded(libraryPath);
    _TdJsonBindings.executeJson(
      jsonEncode({
        '@type': 'setLogVerbosityLevel',
        'new_verbosity_level': logVerbosityLevel,
      }),
    );
    final runtime = RawTdRuntime._(libraryPath);
    await runtime._spawnWorker();
    _instance = runtime;
    return runtime;
  }

  Future<void> _spawnWorker() async {
    final gen = ++_generation;
    final events = ReceivePort('RawTDLibEvents');
    final exits = ReceivePort('RawTDLibExits');
    final controlCompleter = Completer<SendPort>();

    _events?.close();
    _events = events;

    exits.listen((_) {
      exits.close();
      if (gen == _generation && _receiving) {
        _receiving = false;
        const err = RawTdClientException('TDLib receive isolate stopped');
        _failAllPending(err);
        if (!_errors.isClosed) _errors.add(err);
      }
    });

    events.listen((msg) {
      if (gen != _generation) return;
      if (msg is SendPort) {
        if (!controlCompleter.isCompleted) controlCompleter.complete(msg);
      } else if (msg is List) {
        for (final item in msg) {
          if (item is Map<String, dynamic>) _routeEvent(item);
        }
      } else if (msg is Map<String, dynamic>) {
        _routeEvent(msg);
      }
    });

    _worker = await Isolate.spawn(
      _tdReceiveWorkerMain,
      _WorkerStartConfig(events: events.sendPort, libraryPath: _libraryPath),
      debugName: 'RawTDLibReceive',
      errorsAreFatal: true,
      onExit: exits.sendPort,
    );

    _control = await controlCompleter.future;
    _receiving = true;
  }

  Future<void> ensureReceiving() async {
    if (_closed || _receiving) return;
    await _spawnWorker();
  }

  RawTdClient createClient() {
    if (_closed) {
      throw const RawTdClientException('RawTdRuntime is closed');
    }
    final clientId = _TdJsonBindings.createClientId();
    final client = RawTdClient._(this, clientId);
    _clients[clientId] = client;
    // Trigger initial authorizationState update.
    client.invoke({'@type': 'getOption', 'name': 'version'}).ignore();
    return client;
  }

  void _routeEvent(Map<String, dynamic> event) {
    final type = event['@type'] as String?;
    if (type == '_tdReceiveFatal') {
      _receiving = false;
      _generation++;
      final err = RawTdClientException(
        event['error']?.toString() ?? 'TDLib receive failure',
      );
      _failAllPending(err);
      if (!_errors.isClosed) _errors.add(err);
      return;
    }

    final extra = event['@extra'];
    if (extra is int) {
      final pending = _pending.remove(extra);
      if (pending != null) {
        pending.timer?.cancel();
        if (type == 'error') {
          final code = (event['code'] as num?)?.toInt() ?? 500;
          final msg = event['message']?.toString() ?? 'Unknown TDLib error';
          if (!pending.completer.isCompleted) {
            pending.completer.completeError(RawTdErrorException(code, msg));
          }
        } else if (!pending.completer.isCompleted) {
          pending.completer.complete(event);
        }
        return;
      }
    }

    final clientId = (event['@client_id'] as num?)?.toInt();
    if (clientId != null) {
      _clients[clientId]?._handleUpdate(event);
    }
  }

  void _failAllPending(Object error) {
    final list = _pending.values.toList();
    _pending.clear();
    for (final p in list) {
      p.timer?.cancel();
      if (!p.completer.isCompleted) {
        p.completer.completeError(error);
      }
    }
  }

  Future<void> close() async {
    if (_closed) return;
    await Future.wait([for (final c in _clients.values.toList()) c.close()]);
    _closed = true;
    _failAllPending(const RawTdClientException('TDLib runtime closed'));
    final worker = _worker;
    _worker = null;
    _receiving = false;
    _generation++;
    if (worker != null) {
      final exited = ReceivePort();
      worker.addOnExitListener(exited.sendPort);
      _control?.send('stop');
      await exited.first.timeout(
        const Duration(seconds: 3),
        onTimeout: () => worker.kill(priority: Isolate.immediate),
      );
      exited.close();
    }
    _events?.close();
    _events = null;
    _control = null;
    await _errors.close();
    if (identical(_instance, this)) _instance = null;
  }
}

class _PendingRequest {
  _PendingRequest(this.clientId);

  final int clientId;
  final Completer<Map<String, dynamic>> completer =
      Completer<Map<String, dynamic>>();
  Timer? timer;
}

class RawTdClient {
  RawTdClient._(this.runtime, this.id);

  final RawTdRuntime runtime;
  final int id;

  final StreamController<Map<String, dynamic>> _updates =
      StreamController.broadcast(sync: true);
  final Completer<void> _closed = Completer<void>();
  Map<String, dynamic>? _authorizationState;

  Stream<Map<String, dynamic>> get updates => _updates.stream;

  Map<String, dynamic>? get authorizationState => _authorizationState;

  String? get authorizationType => _authorizationState?['@type'] as String?;

  bool get isClosed => _closed.isCompleted;

  Stream<Map<String, dynamic>> get authorizationStates {
    StreamSubscription<Map<String, dynamic>>? sub;
    late final StreamController<Map<String, dynamic>> controller;
    controller = StreamController<Map<String, dynamic>>(
      onListen: () {
        final current = _authorizationState;
        if (current != null) controller.add(current);
        sub = _updates.stream
            .where((u) => u['@type'] == 'updateAuthorizationState')
            .listen(
              (u) {
                final auth = u['authorization_state'];
                if (auth is Map<String, dynamic>) controller.add(auth);
              },
              onError: controller.addError,
              onDone: controller.close,
            );
      },
      onCancel: () => sub?.cancel(),
    );
    return controller.stream;
  }

  Future<Map<String, dynamic>> invoke(
    Map<String, dynamic> request, {
    Duration timeout = const Duration(seconds: 30),
  }) {
    if (isClosed) {
      return Future.error(const RawTdClientException('TDLib client is closed'));
    }
    if (!runtime._receiving) {
      return Future.error(
        const RawTdClientException('TDLib receive isolate is not running'),
      );
    }

    final extra = runtime._nextExtra++;
    final pending = _PendingRequest(id);
    runtime._pending[extra] = pending;
    final opName = request['@type']?.toString() ?? 'request';

    pending.timer = Timer(timeout, () {
      if (runtime._pending.remove(extra) != null &&
          !pending.completer.isCompleted) {
        pending.completer.completeError(
          RawTdClientException('TDLib $opName timed out', isTimeout: true),
        );
      }
    });

    try {
      final payload = <String, dynamic>{...request, '@extra': extra};
      _TdJsonBindings.sendJson(id, jsonEncode(payload));
    } catch (error) {
      runtime._pending.remove(extra);
      pending.timer?.cancel();
      return Future.error(error);
    }

    return pending.completer.future;
  }

  void send(Map<String, dynamic> request) {
    if (isClosed) return;
    invoke(request).ignore();
  }

  Future<void> close({Duration timeout = const Duration(seconds: 15)}) async {
    if (isClosed) return;
    try {
      send({'@type': 'close'});
      await _closed.future.timeout(timeout);
    } catch (_) {
      if (!_closed.isCompleted) _closed.complete();
      runtime._clients.remove(id);
    }
  }

  void _handleUpdate(Map<String, dynamic> event) {
    final type = event['@type'] as String?;
    if (type == 'updateAuthorizationState') {
      final auth = event['authorization_state'];
      if (auth is Map<String, dynamic>) {
        _authorizationState = auth;
        if (auth['@type'] == 'authorizationStateClosed') {
          runtime._clients.remove(id);
          if (!_closed.isCompleted) _closed.complete();
          if (!_updates.isClosed) _updates.close();
          return;
        }
      }
    }
    if (!_updates.isClosed) {
      _updates.add(event);
    }
  }
}
