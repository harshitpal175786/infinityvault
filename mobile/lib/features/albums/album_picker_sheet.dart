import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/repositories/album_repository.dart';

Future<void> showAddToAlbumSheet(
  BuildContext context,
  WidgetRef ref,
  List<String> mediaIds,
) async {
  if (mediaIds.isEmpty) return;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    builder: (_) => _AlbumPickerSheet(mediaIds: mediaIds),
  );
}

class _AlbumPickerSheet extends ConsumerStatefulWidget {
  const _AlbumPickerSheet({required this.mediaIds});

  final List<String> mediaIds;

  @override
  ConsumerState<_AlbumPickerSheet> createState() => _AlbumPickerSheetState();
}

class _AlbumPickerSheetState extends ConsumerState<_AlbumPickerSheet> {
  final _nameController = TextEditingController();
  bool _creating = false;

  @override
  void dispose() {
    _nameController.dispose();
    super.dispose();
  }

  Future<void> _createAndAdd() async {
    final name = _nameController.text.trim();
    if (name.isEmpty) return;
    setState(() => _creating = true);
    try {
      final repo = await ref.read(albumRepositoryProvider.future);
      final album = await repo.createAlbum(name);
      final added = await repo.addMedia(album.id, widget.mediaIds);
      if (!mounted) return;
      Navigator.of(context).pop();
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Added $added to "${album.name}"')),
        );
    } catch (error) {
      if (!mounted) return;
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(
          SnackBar(content: Text('Could not add to album: $error')),
        );
    } finally {
      if (mounted) setState(() => _creating = false);
    }
  }

  Future<void> _addToExisting(AlbumSummary album) async {
    final repo = await ref.read(albumRepositoryProvider.future);
    final added = await repo.addMedia(album.id, widget.mediaIds);
    if (!mounted) return;
    Navigator.of(context).pop();
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(content: Text('Added $added to "${album.name}"')),
      );
  }

  @override
  Widget build(BuildContext context) {
    final repoAsync = ref.watch(albumRepositoryProvider);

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
              'Add ${widget.mediaIds.length} item${widget.mediaIds.length == 1 ? '' : 's'} to album',
              style: Theme.of(context).textTheme.titleMedium
                  ?.copyWith(fontWeight: FontWeight.w600),
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: TextField(
                    controller: _nameController,
                    decoration: const InputDecoration(
                      labelText: 'New album name',
                      border: OutlineInputBorder(),
                      isDense: true,
                    ),
                    onSubmitted: (_) => _createAndAdd(),
                  ),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: _creating ? null : _createAndAdd,
                  child: const Text('Create'),
                ),
              ],
            ),
            const SizedBox(height: 12),
            repoAsync.when(
              loading: () => const Center(child: CircularProgressIndicator()),
              error: (err, _) => Text('Error: $err'),
              data: (repo) => StreamBuilder<List<AlbumSummary>>(
                stream: repo.watchAlbums(),
                builder: (context, snapshot) {
                  final albums = snapshot.data ?? const [];
                  if (albums.isEmpty) {
                    return const Padding(
                      padding: EdgeInsets.symmetric(vertical: 12),
                      child: Text('No existing albums yet.'),
                    );
                  }
                  return ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 260),
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: albums.length,
                      itemBuilder: (context, index) {
                        final album = albums[index];
                        return ListTile(
                          leading: const Icon(
                            Icons.collections_bookmark_outlined,
                          ),
                          title: Text(album.name),
                          subtitle: Text('${album.mediaCount} items'),
                          onTap: () => _addToExisting(album),
                        );
                      },
                    ),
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
