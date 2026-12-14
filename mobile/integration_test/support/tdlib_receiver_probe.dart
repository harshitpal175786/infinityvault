import 'dart:async';
import 'dart:isolate';

import 'package:infinityvault/services/telegram_service/raw_td_runtime.dart';

// Uses the bundled Android library. No credentials, files or login required.
Future<void> _checkVersion(RawTdRuntime runtime) async {
  final client = runtime.createClient();
  final response = await client.invoke({
    '@type': 'getOption',
    'name': 'version',
  }, timeout: const Duration(seconds: 5));
  if (response['@type'] != 'optionValueString') {
    throw StateError('TDLib version probe failed');
  }
}

Future<void> _backgroundOwner(SendPort ready) async {
  final yieldRequested = Completer<void>();
  final runtime = await RawTdRuntime.start(
    onForegroundRequested: () {
      if (!yieldRequested.isCompleted) yieldRequested.complete();
    },
  );
  try {
    await _checkVersion(runtime);
    ready.send(true);
    await yieldRequested.future.timeout(const Duration(seconds: 10));
  } finally {
    await runtime.close();
  }
}

Future<void> _backgroundContender() async {
  try {
    final runtime = await RawTdRuntime.start(onForegroundRequested: () {});
    await runtime.close();
    throw StateError('Two TDLib receivers started');
  } on RawTdClientException catch (error) {
    if (error.message != 'TDLib receiver already active') rethrow;
  }
}

Future<void> _abandonedOwner() async {
  await _checkVersion(await RawTdRuntime.start());
  // Model an engine exiting without disposing its Dart providers.
}

Future<void> probeReceiverHandoff() async {
  final ready = ReceivePort();
  final port = ready.sendPort;
  final background = Isolate.run(() => _backgroundOwner(port));
  try {
    await ready.first.timeout(const Duration(seconds: 10));
    final runtime = await RawTdRuntime.start().timeout(
      const Duration(seconds: 10),
    );
    await background;
    try {
      await Isolate.run(_backgroundContender);
      await _checkVersion(runtime);
    } finally {
      await runtime.close();
    }
  } finally {
    ready.close();
  }
  await Isolate.run(_abandonedOwner);
  final restarted = await RawTdRuntime.start().timeout(
    const Duration(seconds: 10),
  );
  try {
    await _checkVersion(restarted);
  } finally {
    await restarted.close();
  }
}
