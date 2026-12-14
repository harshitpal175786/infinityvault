import 'dart:io';

import 'package:crypto/crypto.dart';

/// Streaming SHA-256 checksum utilities for duplicate detection.
class HashUtils {
  static Future<String> sha256File(File file) async {
    final digest = await sha256.bind(file.openRead()).first;
    return digest.toString();
  }

  static String sha256Bytes(List<int> bytes) {
    return sha256.convert(bytes).toString();
  }
}
