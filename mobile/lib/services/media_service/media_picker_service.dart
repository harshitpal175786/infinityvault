import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:permission_handler/permission_handler.dart';

enum MediaPermissionStatus { granted, denied, permanentlyDenied }

class PickedMediaCandidate {
  const PickedMediaCandidate({
    required this.file,
    required this.originalName,
    required this.mediaType,
    required this.mimeType,
  });

  final File file;
  final String originalName;
  final String mediaType; // 'photo' | 'video'
  final String mimeType;
}

abstract interface class MediaPickerGateway {
  Future<MediaPermissionStatus> requestMediaPermission();
  Future<List<PickedMediaCandidate>> pickFromPhotoPicker();
  Future<List<PickedMediaCandidate>> pickFromFilesSaf();
}

class DeviceMediaPickerGateway implements MediaPickerGateway {
  DeviceMediaPickerGateway({ImagePicker? imagePicker})
    : _imagePicker = imagePicker ?? ImagePicker();

  final ImagePicker _imagePicker;

  static const Set<String> _videoExtensions = {
    '.mp4',
    '.mov',
    '.m4v',
    '.mkv',
    '.webm',
    '.avi',
    '.3gp',
  };

  static const Set<String> _photoExtensions = {
    '.jpg',
    '.jpeg',
    '.png',
    '.webp',
    '.gif',
    '.heic',
    '.heif',
    '.dng',
  };

  @override
  Future<MediaPermissionStatus> requestMediaPermission() async {
    if (!Platform.isAndroid) return MediaPermissionStatus.granted;

    final statuses = await [Permission.photos, Permission.videos].request();

    final photosStatus = statuses[Permission.photos] ?? PermissionStatus.denied;
    final videosStatus = statuses[Permission.videos] ?? PermissionStatus.denied;

    if (photosStatus.isGranted ||
        photosStatus.isLimited ||
        videosStatus.isGranted ||
        videosStatus.isLimited) {
      return MediaPermissionStatus.granted;
    }

    // Fallback for Android <= 12 (API <= 32).
    final legacy = await Permission.storage.request();
    if (legacy.isGranted) return MediaPermissionStatus.granted;

    if (photosStatus.isPermanentlyDenied ||
        videosStatus.isPermanentlyDenied ||
        legacy.isPermanentlyDenied) {
      return MediaPermissionStatus.permanentlyDenied;
    }
    return MediaPermissionStatus.denied;
  }

  @override
  Future<List<PickedMediaCandidate>> pickFromPhotoPicker() async {
    final picked = await _imagePicker.pickMultipleMedia();
    final results = <PickedMediaCandidate>[];
    for (final xfile in picked) {
      final candidate = _fromPath(
        xfile.path,
        name: xfile.name,
        explicitMime: xfile.mimeType,
      );
      if (candidate != null) results.add(candidate);
    }
    return results;
  }

  @override
  Future<List<PickedMediaCandidate>> pickFromFilesSaf() async {
    final files = await FilePicker.pickFiles(type: FileType.media);
    if (files.isEmpty) return const [];
    final candidates = <PickedMediaCandidate>[];
    for (final file in files) {
      final path = file.path;
      if (path == null) continue;
      final candidate = _fromPath(path, name: file.name);
      if (candidate != null) candidates.add(candidate);
    }
    return candidates;
  }

  static PickedMediaCandidate? _fromPath(
    String path, {
    String? name,
    String? explicitMime,
  }) {
    final fileName = (name != null && name.trim().isNotEmpty)
        ? name.trim()
        : p.basename(path);
    final ext = p.extension(fileName).toLowerCase();

    String? mediaType;
    String mime = explicitMime ?? '';

    if (mime.startsWith('image/') || _photoExtensions.contains(ext)) {
      mediaType = 'photo';
      if (mime.isEmpty) {
        mime = switch (ext) {
          '.png' => 'image/png',
          '.webp' => 'image/webp',
          '.gif' => 'image/gif',
          '.heic' || '.heif' => 'image/heic',
          _ => 'image/jpeg',
        };
      }
    } else if (mime.startsWith('video/') || _videoExtensions.contains(ext)) {
      mediaType = 'video';
      if (mime.isEmpty) {
        mime = switch (ext) {
          '.mov' => 'video/quicktime',
          '.mkv' => 'video/x-matroska',
          '.webm' => 'video/webm',
          '.3gp' => 'video/3gpp',
          _ => 'video/mp4',
        };
      }
    }

    if (mediaType == null) return null;
    return PickedMediaCandidate(
      file: File(path),
      originalName: fileName,
      mediaType: mediaType,
      mimeType: mime,
    );
  }
}
