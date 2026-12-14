import '../../core/errors/app_exception.dart';
import '../../core/logging/app_logger.dart';
import 'media_picker_service.dart';
import 'media_service.dart';

class BatchImportSummary {
  const BatchImportSummary({
    required this.total,
    required this.imported,
    required this.duplicates,
    required this.failed,
    this.errors = const [],
  });

  final int total;
  final int imported;
  final int duplicates;
  final int failed;
  final List<String> errors;
}

class MediaImportCoordinator {
  MediaImportCoordinator(this._mediaService, this._logger);

  final MediaService _mediaService;
  final AppLogger _logger;

  Future<BatchImportSummary> importCandidates(
    List<PickedMediaCandidate> candidates, {
    void Function(int completed, int total)? onProgress,
  }) async {
    var imported = 0;
    var duplicates = 0;
    var failed = 0;
    final errors = <String>[];

    for (var i = 0; i < candidates.length; i++) {
      final candidate = candidates[i];
      try {
        final result = await _mediaService.importFile(
          candidate.file,
          mediaType: candidate.mediaType,
          mimeType: candidate.mimeType,
          originalName: candidate.originalName,
        );
        if (result.isDuplicate) {
          duplicates++;
        } else {
          imported++;
        }
      } on AppException catch (error) {
        failed++;
        errors.add('${candidate.originalName}: ${error.message}');
        _logger.warning('Import', 'Failed ${candidate.originalName}', error);
      } catch (error) {
        failed++;
        errors.add('${candidate.originalName}: $error');
        _logger.warning('Import', 'Unexpected import error', error);
      }
      onProgress?.call(i + 1, candidates.length);
    }

    return BatchImportSummary(
      total: candidates.length,
      imported: imported,
      duplicates: duplicates,
      failed: failed,
      errors: errors,
    );
  }
}
