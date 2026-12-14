import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/database/app_database.dart';

class ViewerInfoSheet extends StatelessWidget {
  const ViewerInfoSheet({super.key, required this.item, required this.onEdit});

  final MediaItem item;
  final VoidCallback onEdit;

  @override
  Widget build(BuildContext context) {
    final parsed = DateTime.tryParse(item.captureTime)?.toLocal();
    final formattedDate = parsed != null
        ? DateFormat('EEE, MMM d, y · h:mm a').format(parsed)
        : item.captureTime;

    final camera = [
      item.cameraMake,
      item.cameraModel,
    ].whereType<String>().where((s) => s.trim().isNotEmpty).join(' ');

    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Text(
                      'Details',
                      style: Theme.of(context).textTheme.titleLarge
                          ?.copyWith(fontWeight: FontWeight.w600),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: () {
                      Navigator.of(context).pop();
                      onEdit();
                    },
                    icon: const Icon(Icons.edit_outlined, size: 18),
                    label: const Text('Edit'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              _InfoRow(
                icon: Icons.calendar_today_outlined,
                title: formattedDate,
                subtitle: item.captureSource,
              ),
              _InfoRow(
                icon: Icons.insert_drive_file_outlined,
                title: item.originalName,
                subtitle: [
                  if (item.width != null && item.height != null)
                    '${item.width} × ${item.height}',
                  _formatBytes(item.sizeBytes),
                  item.mimeType,
                ].join(' · '),
              ),
              if (camera.isNotEmpty || item.lensModel != null)
                _InfoRow(
                  icon: Icons.camera_alt_outlined,
                  title: camera.isNotEmpty ? camera : 'Camera',
                  subtitle: item.lensModel ?? 'EXIF camera metadata',
                ),
              if (item.latitude != null && item.longitude != null)
                _InfoRow(
                  icon: Icons.location_on_outlined,
                  title:
                      '${item.latitude!.toStringAsFixed(5)}, ${item.longitude!.toStringAsFixed(5)}',
                  subtitle: 'Embedded GPS coordinates',
                ),
              if (item.folderPath != null && item.folderPath!.trim().isNotEmpty)
                _InfoRow(
                  icon: Icons.folder_outlined,
                  title: item.folderPath!,
                  subtitle: 'Folder / place label',
                ),
              if (item.description.trim().isNotEmpty)
                _InfoRow(
                  icon: Icons.notes_outlined,
                  title: item.description,
                  subtitle: 'Description',
                ),
              _InfoRow(
                icon: Icons.cloud_outlined,
                title: 'Telegram status: ${item.uploadStatus}',
                subtitle: item.telegramMessageId != null
                    ? 'Message #${item.telegramMessageId}'
                    : (item.uploadError ?? 'Waiting for Telegram connection'),
              ),
              if (item.checksum != null)
                _InfoRow(
                  icon: Icons.fingerprint,
                  title: '${item.checksum!.substring(0, 16)}…',
                  subtitle: 'SHA-256 fingerprint',
                ),
            ],
          ),
        ),
      ),
    );
  }

  static String _formatBytes(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).round()} KB';
    if (bytes < 1024 * 1024 * 1024) {
      return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
    }
    return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
  }
}

class _InfoRow extends StatelessWidget {
  const _InfoRow({
    required this.icon,
    required this.title,
    required this.subtitle,
  });

  final IconData icon;
  final String title;
  final String subtitle;

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(
            icon,
            size: 20,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
          const SizedBox(width: 14),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(title, style: Theme.of(context).textTheme.bodyMedium),
                const SizedBox(height: 2),
                Text(
                  subtitle,
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class EditMetadataResult {
  const EditMetadataResult({
    required this.description,
    required this.folderPath,
    required this.captureTime,
  });

  final String description;
  final String folderPath;
  final String captureTime;
}

class EditMetadataDialog extends StatefulWidget {
  const EditMetadataDialog({super.key, required this.item});

  final MediaItem item;

  @override
  State<EditMetadataDialog> createState() => _EditMetadataDialogState();
}

class _EditMetadataDialogState extends State<EditMetadataDialog> {
  late final TextEditingController _descController;
  late final TextEditingController _folderController;
  late DateTime _captureDate;

  @override
  void initState() {
    super.initState();
    _descController = TextEditingController(text: widget.item.description);
    _folderController = TextEditingController(
      text: widget.item.folderPath ?? '',
    );
    _captureDate =
        DateTime.tryParse(widget.item.captureTime)?.toLocal() ?? DateTime.now();
  }

  @override
  void dispose() {
    _descController.dispose();
    _folderController.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final picked = await showDatePicker(
      context: context,
      initialDate: _captureDate,
      firstDate: DateTime(1970),
      lastDate: DateTime(2100),
    );
    if (picked == null || !mounted) return;
    setState(() {
      _captureDate = DateTime(
        picked.year,
        picked.month,
        picked.day,
        _captureDate.hour,
        _captureDate.minute,
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit details'),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            TextField(
              controller: _descController,
              maxLines: 3,
              decoration: const InputDecoration(
                labelText: 'Description',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _folderController,
              decoration: const InputDecoration(
                labelText: 'Folder / Place label',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            OutlinedButton.icon(
              onPressed: _pickDate,
              icon: const Icon(Icons.calendar_today_outlined, size: 16),
              label: Text(
                'Capture date: ${DateFormat('MMM d, y').format(_captureDate)}',
              ),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: () {
            Navigator.of(context).pop(
              EditMetadataResult(
                description: _descController.text.trim(),
                folderPath: _folderController.text.trim(),
                captureTime: _captureDate.toUtc().toIso8601String(),
              ),
            );
          },
          child: const Text('Save'),
        ),
      ],
    );
  }
}
