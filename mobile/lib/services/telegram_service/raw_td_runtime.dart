import 'dart:async';
import 'dart:convert';
import 'dart:ffi';
import 'dart:io' show Platform;
import 'dart:isolate';
import 'dart:ui' show IsolateNameServer;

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
  const _WorkerStartConfig({
    required this.events,
    required this.owner,
    required this.background,
    this.libraryPath,
  });

  final SendPort events;
  final Isolate owner;
  final bool background;
  final String? libraryPath;
}

// TDLib's td_receive is process-wide. Dart statics are local to an isolate,
// including when WorkManager creates a second Flutter engine.
const _receiverName = 'dev.infinityvault.tdlib.receiver';

const Set<String> _wantedUpdateTypes = {
  'updateAuthorizationState',
  'updateConnectionState',
  'updateFile',
  'updateMessageSendSucceeded',
  'updateMessageSendFailed',
};

Future<void> _tdReceiveWorkerMain(_WorkerStartConfig config) async {
  _TdJsonBindings.ensureLoaded(config.libraryPath);

  final control = ReceivePort();
  var stopped = false;
  var orphaned = false;
  final clients = <int>{};
  control.listen((msg) {
    if (msg == 'stop') {
      stopped = true;
    } else if (msg == 'ownerExited') {
      orphaned = stopped = true;
    } else if (msg == 'yield' && config.background) {
      config.events.send('yield');
    } else if (msg is int) {
      clients.add(msg);
    }
  });
  config.owner.addOnExitListener(control.sendPort, response: 'ownerExited');
  var acquired = false;
  try {
    final waiting = Stopwatch()..start();
    SendPort? notifiedOwner;
    while (!stopped) {
      acquired = IsolateNameServer.registerPortWithName(
        control.sendPort,
        _receiverName,
      );
      if (acquired) break;
      // Never steal a live registration, even if the engine stops responding.
      if (config.background || waiting.elapsed >= const Duration(minutes: 10)) {
        config.events.send('busy');
        return;
      }
      // Don't block the UI or interrupt an upload in progress.
      final owner = IsolateNameServer.lookupPortByName(_receiverName);
      if (owner != notifiedOwner) {
        owner?.send('yield');
        notifiedOwner = owner;
      }
      await Future<void>.delayed(const Duration(milliseconds: 250));
    }
    if (stopped) return;
    config.events.send(control.sendPort);

    final batch = <Map<String, dynamic>>[];
    while (!stopped) {
      for (var i = 0; i < 16; i++) {
        final raw = _TdJsonBindings.receiveJson(i == 0 ? 0.25 : 0);
        if (raw == null) break;
        final event = jsonDecode(raw);
        if (event is! Map<String, dynamic>) continue;
        if (event['@type'] == 'updateAuthorizationState' &&
            event['authorization_state']?['@type'] ==
                'authorizationStateClosed') {
          clients.remove(event['@client_id']);
        }
        if (event.containsKey('@extra') ||
            _wantedUpdateTypes.contains(event['@type'])) {
          batch.add(event);
        }
      }
      if (batch.isNotEmpty) {
        config.events.send(batch);
        batch.clear();
      }
      // A synchronous receive loop starves the control port, including stop.
      await Future<void>.delayed(Duration.zero);
    }
    if (orphaned) {
      // An Android engine can disappear without running Dart dispose hooks.
      for (final id in clients) {
        _TdJsonBindings.sendJson(id, '{"@type":"close"}');
      }
      final elapsed = Stopwatch()..start();
      while (clients.isNotEmpty &&
          elapsed.elapsed < const Duration(seconds: 15)) {
        final raw = _TdJsonBindings.receiveJson(0.25);
        if (raw == null) continue;
        final event = jsonDecode(raw);
        if (event['@type'] == 'updateAuthorizationState' &&
            event['authorization_state']?['@type'] ==
                'authorizationStateClosed') {
          clients.remove(event['@client_id']);
        }
      }
    }
  } catch (error) {
    config.events.send(<String, dynamic>{
      '@type': '_tdReceiveFatal',
      'error': error.toString(),
    });
  } finally {
    if (acquired) IsolateNameServer.removePortNameMapping(_receiverName);
    config.owner.removeOnExitListener(control.sendPort);
    control.close();
  }
}

/// Process-wide raw JSON TDLib runtime immune to TL schema drift between
/// `libtdjson.so` and generated Dart model wrappers.
class RawTdRuntime {
  RawTdRuntime._(this._libraryPath, this._onForegroundRequested);

  static RawTdRuntime? _instance;
  static Future<RawTdRuntime>? _starting;

  static RawTdRuntime? get instance => _instance;

  final String? _libraryPath;
  final void Function()? _onForegroundRequested;
  Future<void>? _spawning;
  Future<void>? _closing;
  Future<void>? _workerExited;
  final Map<int, RawTdClient> _clients = {};
  final Map<int, _PendingRequest> _pending = {};
  int _nextExtra = 1;

  ReceivePort? _events;
  SendPort? _control;
  bool _receiving = false;
  bool _closed = false;
  int _generation = 0;

  final StreamController<Object> _errors = StreamController.broadcast();
  Stream<Object> get errors => _errors.stream;

  Iterable<RawTdClient> get clients => _clients.values;

  static Future<RawTdRuntime> start({
    String? libraryPath,
    int logVerbosityLevel = 1,
    void Function()? onForegroundRequested,
  }) {
    final running = _instance;
    if (running?._closing case final closing?) {
      return closing.then(
        (_) => start(
          libraryPath: libraryPath,
          logVerbosityLevel: logVerbosityLevel,
          onForegroundRequested: onForegroundRequested,
        ),
      );
    }
    if (running != null && !running._closed) {
      return Future.value(running);
    }
    return _starting ??= _startInternal(
      libraryPath: libraryPath,
      logVerbosityLevel: logVerbosityLevel,
      onForegroundRequested: onForegroundRequested,
    ).whenComplete(() => _starting = null);
  }

  static Future<RawTdRuntime> _startInternal({
    String? libraryPath,
    required int logVerbosityLevel,
    void Function()? onForegroundRequested,
  }) async {
    _TdJsonBindings.ensureLoaded(libraryPath);
    _TdJsonBindings.executeJson(
      jsonEncode({
        '@type': 'setLogVerbosityLevel',
        'new_verbosity_level': logVerbosityLevel,
      }),
    );
    final runtime = RawTdRuntime._(libraryPath, onForegroundRequested);
    await runtime.ensureReceiving();
    _instance = runtime;
    return runtime;
  }

  Future<void> _spawnWorker() async {
    final gen = ++_generation;
    final events = ReceivePort('RawTDLibEvents');
    final exited = Completer<void>();
    _workerExited = exited.future;
    final controlCompleter = Completer<SendPort>();

    _events?.close();
    _events = events;

    events.listen((msg) {
      if (msg == null) {
        events.close();
        exited.complete();
        if (!controlCompleter.isCompleted) {
          controlCompleter.completeError(
            const RawTdClientException('TDLib receive isolate failed to start'),
          );
        }
        if (gen == _generation && _receiving) {
          _receiving = false;
          const err = RawTdClientException('TDLib receive isolate stopped');
          _failAllPending(err);
          if (!_errors.isClosed) _errors.add(err);
        }
        return;
      }
      if (gen != _generation) return;
      if (msg is SendPort) {
        _receiving = true;
        if (!controlCompleter.isCompleted) controlCompleter.complete(msg);
      } else if (msg == 'busy') {
        controlCompleter.completeError(
          const RawTdClientException('TDLib receiver already active'),
        );
      } else if (msg == 'yield') {
        _onForegroundRequested?.call();
      } else if (msg is List) {
        for (final item in msg) {
          if (item is Map<String, dynamic>) _routeEvent(item);
        }
      } else if (msg is Map<String, dynamic>) {
        _routeEvent(msg);
      }
    });

    final spawn = Isolate.spawn(
      _tdReceiveWorkerMain,
      _WorkerStartConfig(
        events: events.sendPort,
        libraryPath: _libraryPath,
        owner: Isolate.current,
        background: _onForegroundRequested != null,
      ),
      debugName: 'RawTDLibReceive',
      errorsAreFatal: true,
      onExit: events.sendPort,
    );

    try {
      // Listen to both immediately. A contender can be rejected before the
      // spawn future completes.
      await Future.wait<void>([
        spawn.then<void>((_) {}),
        controlCompleter.future.then<void>((port) => _control = port),
      ], eagerError: true);
    } catch (_) {
      events.close();
      rethrow;
    }
  }

  Future<void> ensureReceiving() {
    if (_closed || _receiving || _closing != null) return Future.value();
    return _spawning ??= _spawnWorker().whenComplete(() => _spawning = null);
  }

  RawTdClient createClient() {
    if (_closed || _closing != null || !_receiving) {
      throw const RawTdClientException('RawTdRuntime is closed');
    }
    final clientId = _TdJsonBindings.createClientId();
    _control!.send(clientId);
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
      final pending = _pending[extra];
      if (pending != null && event['@client_id'] == pending.clientId) {
        _pending.remove(extra);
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

  Future<void> close() => _closing ??= _close();

  Future<void> _close() async {
    await _spawning;
    await Future.wait([for (final c in _clients.values.toList()) c.close()]);
    _closed = true;
    _failAllPending(const RawTdClientException('TDLib runtime closed'));
    _receiving = false;
    _generation++;
    _control?.send('stop');
    await _workerExited;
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
