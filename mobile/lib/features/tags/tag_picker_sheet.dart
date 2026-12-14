import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/repositories/tag_repository.dart';

Future<void> showAddTagSheet(
  BuildContext context,
  WidgetRef ref,
  List<String> mediaIds,
) async {
  if (mediaIds.isEmpty) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _TagPickerSheet(mediaIds: mediaIds),
  );
}

class _TagPickerSheet extends ConsumerStatefulWidget {
  const _TagPickerSheet({required this.mediaIds});

  final List<String> mediaIds;

  @override
  ConsumerState<_TagPickerSheet> createState() => _TagPickerSheetState();
}

class _TagPickerSheetState extends ConsumerState<_TagPickerSheet> {
  final _tagController = TextEditingController();
  bool _saving = false;

  @override
  void dispose() {
    _tagController.dispose();
    super.dispose();
  }

  Future<void> _applyNewTag() async {
    final name = _tagController.text.trim();
    if (name.isEmpty) return;
    setState(() => _saving = true);
    try {
      final repo = await ref.read(tagRepositoryProvider.future);
      final tag = await repo.createOrGetTag(name);
      final added = await repo.addTagToMedia(tag.id, widget.mediaIds);
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(
            content: Text(
              'Tagged $added item${added == 1 ? '' : 's'} with #${tag.name}',
            ),
          ),
        );
    } finally {
      if (mounted) setState(() => _saving = false);
    }
  }

  Future<void> _applyExisting(TagSummary tag) async {
    final repo = await ref.read(tagRepositoryProvider.future);
    final added = await repo.addTagToMedia(tag.id, widget.mediaIds);
    if (!mounted) return;
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            'Tagged $added item${added == 1 ? '' : 's'} with #${tag.name}',
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final repoAsync = ref.watch(tagRepositoryProvider);

    return SafeArea(
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          16,
          16,
          16,
          16 + MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Tag ${widget.mediaIds.length} item${widget.mediaIds.length == 1 ? '' : 's'}',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _tagController,
                    decoration: const InputDecoration(
                      labelText: 'Tag name',
                      prefixText: '#',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _applyNewTag(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _saving ? null : _applyNewTag,
                  child: const Text('Apply'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            repoAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => Text('Error: $err'),
              data: (repo) => StreamBuilder<List<TagSummary>>(
                stream: repo.watchTags(),
                builder: (context, snapshot) {
                  final tags = snapshot.data ?? const [];
                  if (tags.isEmpty) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 8),
                      child: Text('No tags yet.'),
                    );
                  }
                  return Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      for (final tag in tags)
                        ActionChip(
                          label: Text('#${tag.name} (${tag.mediaCount})'),
                          onPressed: () => _applyExisting(tag),
                        ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }
}
