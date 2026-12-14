import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:infinityvault/core/storage/storage_paths.dart';
import 'package:path/path.dart' as p;

void main() {
  late Directory tempRoot;
  late StoragePaths paths;

  setUp(() async {
    tempRoot = await Directory.systemTemp.createTemp('iv_storage_test_');
    paths = StoragePaths(
      documentsDir: Directory(p.join(tempRoot.path, 'docs')),
      supportDir: Directory(p.join(tempRoot.path, 'support')),
      temporaryDir: Directory(p.join(tempRoot.path, 'temp')),
    );
    await paths.ensureDirectories();
  });

  tearDown(() async {
    if (tempRoot.existsSync()) {
      await tempRoot.delete(recursive: true);
    }
  });

  test('creates all expected vault directories', () {
    expect(paths.databaseDir.existsSync(), isTrue);
    expect(paths.uploadsDir.existsSync(), isTrue);
    expect(paths.thumbnailsDir.existsSync(), isTrue);
    expect(paths.videoProxiesDir.existsSync(), isTrue);
    expect(paths.tdlibDir.existsSync(), isTrue);
    expect(paths.telegramCacheDir.existsSync(), isTrue);
  });

  test('converts and resolves relative paths under documentsDir', () {
    final target = p.join(paths.uploadsDir.path, 'sample.jpg');
    final rel = paths.toRelative(target);
    expect(rel, p.join('uploads', 'sample.jpg'));
    expect(paths.resolveLocal(rel).path, target);
    expect(paths.resolveLocal('').path, endsWith('__missing__'));
  });
}
