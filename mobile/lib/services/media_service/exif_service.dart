import 'dart:io';
import 'dart:typed_data';

import 'package:exif/exif.dart';
import 'package:image/image.dart' as img;

class ExtractedPhotoMetadata {
  const ExtractedPhotoMetadata({
    this.capturedAt,
    this.width,
    this.height,
    this.latitude,
    this.longitude,
    this.cameraMake,
    this.cameraModel,
    this.lensModel,
  });

  final DateTime? capturedAt;
  final int? width;
  final int? height;
  final double? latitude;
  final double? longitude;
  final String? cameraMake;
  final String? cameraModel;
  final String? lensModel;
}

class ExifService {
  static const int _maxHeaderReadBytes = 512 * 1024;

  /// Extracts EXIF capture timestamp, GPS coordinates (filtering 0,0),
  /// camera metadata, and dimensions without crashing on malformed files.
  Future<ExtractedPhotoMetadata> extractFromPhoto(File file) async {
    if (!file.existsSync()) {
      return const ExtractedPhotoMetadata();
    }

    final bytes = await file.readAsBytes();
    return extractFromBytes(bytes, filename: file.path);
  }

  Future<ExtractedPhotoMetadata> extractFromBytes(
    Uint8List bytes, {
    String filename = 'photo.jpg',
  }) async {
    Map<String, IfdTag> tags = const {};
    try {
      // EXIF headers sit in the first few hundred KB; reading from bytes works
      // for both JPEG and HEIC/PNG when supported.
      final slice = bytes.length > _maxHeaderReadBytes
          ? Uint8List.sublistView(bytes, 0, _maxHeaderReadBytes)
          : bytes;
      tags = await readExifFromBytes(slice);
    } catch (_) {
      tags = const {};
    }

    final offset =
        _cleanTag(tags['EXIF OffsetTimeOriginal']?.printable) ??
        _cleanTag(tags['EXIF OffsetTime']?.printable);

    final capturedAt =
        _parseExifDate(tags['EXIF DateTimeOriginal']?.printable, offset) ??
        _parseExifDate(tags['EXIF DateTimeDigitized']?.printable, offset) ??
        _parseExifDate(tags['Image DateTime']?.printable, offset);

    final coords = _parseGps(tags);
    final make = _cleanTag(tags['Image Make']?.printable);
    final model = _cleanTag(tags['Image Model']?.printable);
    final lens = _cleanTag(tags['EXIF LensModel']?.printable);

    int? width;
    int? height;
    try {
      final decoder =
          img.findDecoderForNamedImage(filename) ?? img.JpegDecoder();
      final info = decoder.startDecode(bytes);
      if (info != null && info.width > 0 && info.height > 0) {
        width = info.width;
        height = info.height;
      }
    } catch (_) {
      // Dimensions remain nullable for unsupported formats.
    }

    return ExtractedPhotoMetadata(
      capturedAt: capturedAt,
      width: width,
      height: height,
      latitude: coords.$1,
      longitude: coords.$2,
      cameraMake: make,
      cameraModel: model,
      lensModel: lens,
    );
  }

  static String? _cleanTag(String? raw) {
    if (raw == null) return null;
    final cleaned = raw.replaceAll('\u0000', ' ').trim();
    return cleaned.isEmpty ? null : cleaned;
  }

  static DateTime? _parseExifDate(String? raw, String? offset) {
    final value = _cleanTag(raw);
    if (value == null) return null;
    final normalized = value
        .replaceFirstMapped(
          RegExp(r'^(\d{4}):(\d{2}):(\d{2})'),
          (m) => '${m[1]}-${m[2]}-${m[3]}',
        )
        .replaceFirst(' ', 'T');

    final hasTimezone = RegExp(
      r'(?:Z|[+-]\d{2}:?\d{2})$',
      caseSensitive: false,
    ).hasMatch(normalized);
    final candidate = (offset != null && !hasTimezone)
        ? '$normalized$offset'
        : normalized;
    return DateTime.tryParse(candidate)?.toUtc();
  }

  static (double?, double?) _parseGps(Map<String, IfdTag> tags) {
    final latTag = tags['GPS GPSLatitude'];
    final lonTag = tags['GPS GPSLongitude'];
    if (latTag == null || lonTag == null) return (null, null);

    final lat = _ratiosToDegrees(
      latTag.values.toList(),
      _cleanTag(tags['GPS GPSLatitudeRef']?.printable),
    );
    final lon = _ratiosToDegrees(
      lonTag.values.toList(),
      _cleanTag(tags['GPS GPSLongitudeRef']?.printable),
    );

    if (lat == null || lon == null) return (null, null);
    if (!lat.isFinite || !lon.isFinite) return (null, null);
    if (lat.abs() > 90 || lon.abs() > 180) return (null, null);
    if (lat == 0.0 && lon == 0.0) return (null, null);
    return (lat, lon);
  }

  static double? _ratiosToDegrees(List<dynamic> values, String? ref) {
    if (values.length < 3) return null;
    double? toNum(dynamic v) {
      if (v is Ratio) {
        if (v.denominator == 0) return null;
        return v.numerator / v.denominator;
      }
      if (v is num) return v.toDouble();
      return null;
    }

    final d = toNum(values[0]);
    final m = toNum(values[1]);
    final s = toNum(values[2]);
    if (d == null || m == null || s == null) return null;

    var deg = d + (m / 60.0) + (s / 3600.0);
    if (ref == 'S' || ref == 'W') deg = -deg;
    return deg;
  }
}
