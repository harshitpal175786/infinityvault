import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/repositories/album_repository.dart';
import '../../core/storage/storage_paths.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../dashboard/profile_button.dart';
import 'discovery_screen.dart';

class AlbumsScreen extends ConsumerWidget {
  const AlbumsScreen({super.key});

  Future<void> _showCreateDialog(BuildContext context, WidgetRef ref) async {
    final result = await showDialog<_AlbumDraft>(
      context: context,
      builder: (_) =>
          const _AlbumEditorDialog(title: 'New album', confirmLabel: 'Create'),
    );
    if (result == null || result.name.isEmpty || !context.mounted) return;
    try {
      final repo = await ref.read(albumRepositoryProvider.future);
      await repo.createAlbum(result.name, description: result.description);
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not create album: $error')));
    }
  }

  Future<void> _showRenameDialog(
    BuildContext context,
    WidgetRef ref,
    AlbumSummary album,
  ) async {
    final result = await showDialog<_AlbumDraft>(
      context: context,
      builder: (_) => _AlbumEditorDialog(
        title: 'Edit album',
        confirmLabel: 'Save',
        initialName: album.name,
        initialDescription: album.description,
      ),
    );
    if (result == null || result.name.isEmpty || !context.mounted) return;
    try {
      final repo = await ref.read(albumRepositoryProvider.future);
      await repo.updateAlbum(
        album.id,
        name: result.name,
        description: result.description,
      );
    } catch (error) {
      if (!context.mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not update album: $error')));
    }
  }

  Future<void> _confirmDelete(
    BuildContext context,
    WidgetRef ref,
    AlbumSummary album,
  ) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete album?'),
        content: Text(
          'Deletes "${album.name}". All photos and videos stay in your library.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(context).pop(false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: Theme.of(context).colorScheme.error,
              foregroundColor: Theme.of(context).colorScheme.onError,
            ),
            onPressed: () => Navigator.of(context).pop(true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    final repo = await ref.read(albumRepositoryProvider.future);
    await repo.deleteAlbum(album.id);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final repoAsync = ref.watch(albumRepositoryProvider);
    final paths = ref.watch(storagePathsProvider).value;
    final locked = ref.watch(lockedMediaIdsProvider).value;
    final width = MediaQuery.sizeOf(context).width;
    final crossAxisCount = width >= 900 ? 4 : (width >= 600 ? 3 : 2);

    return Scaffold(
      appBar: AppBar(
        title: const Text('Collections'),
        actions: const [ProfileButton(), SizedBox(width: 6)],
      ),
      body: repoAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => EmptyStateView(
          icon: Icons.error_outline,
          title: 'Could not load albums',
          subtitle: err.toString(),
        ),
        data: (repo) => StreamBuilder<List<AlbumSummary>>(
          stream: repo.watchAlbums(),
          builder: (context, snapshot) {
            if (!snapshot.hasData) {
              return const Center(child: CircularProgressIndicator());
            }
            final albums = snapshot.data!;
            return CustomScrollView(
              slivers: [
                const SliverToBoxAdapter(child: _CollectionShortcuts()),
                const SliverToBoxAdapter(child: DiscoveryLinks()),
                SliverToBoxAdapter(
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(20, 16, 12, 4),
                    child: Row(
                      children: [
                        Expanded(
                          child: Text(
                            'Albums',
                            style: Theme.of(context).textTheme.titleLarge,
                          ),
                        ),
                        TextButton.icon(
                          onPressed: () => _showCreateDialog(context, ref),
                          icon: const Icon(Icons.add),
                          label: const Text('New album'),
                        ),
                      ],
                    ),
                  ),
                ),
                if (albums.isEmpty)
                  const SliverToBoxAdapter(
                    child: EmptyStateView(
                      icon: Icons.photo_album_outlined,
                      title: 'No albums yet',
                      subtitle: 'Create an album to group photos without making extra copies.',
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(12, 4, 12, 24),
                    sliver: SliverGrid.builder(
                      gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                        crossAxisCount: crossAxisCount,
                        mainAxisSpacing: 12,
                        crossAxisSpacing: 12,
                        childAspectRatio: 0.85,
                      ),
                      itemCount: albums.length,
                      itemBuilder: (context, index) {
                        final album = albums[index];
                        return _AlbumCard(
                          album: album,
                          paths:
                              locked == null ||
                                  locked.contains(album.coverMediaId)
                              ? null
                              : paths,
                          onTap: () => context.push(
                            '/albums/${album.id}',
                            extra: album.name,
                          ),
                          onEdit: () => _showRenameDialog(context, ref, album),
                          onDelete: () => _confirmDelete(context, ref, album),
                        );
                      },
                    ),
                  ),
              ],
            );
          },
        ),
      ),
    );
  }
}

class _CollectionShortcuts extends StatelessWidget {
  const _CollectionShortcuts();

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final largeText = MediaQuery.textScalerOf(context).scale(14) > 18;
          final columns = constraints.maxWidth >= 720 && !largeText
              ? 4
              : constraints.maxWidth < 310 || largeText
              ? 1
              : 2;
          final width = (constraints.maxWidth - 10 * (columns - 1)) / columns;
          return Wrap(
            spacing: 10,
            runSpacing: 10,
            children: [
              for (final (label, icon, route) in [
                ('Favorites', Icons.star_rounded, '/favorites'),
                ('Archive', Icons.archive_outlined, '/archive'),
                ('Trash', Icons.delete_outline_rounded, '/trash'),
                ('Locked Folder', Icons.lock_outline_rounded, '/locked'),
              ])
                SizedBox(
                  width: width,
                  child: Material(
                    color: theme.colorScheme.primaryContainer,
                    borderRadius: BorderRadius.circular(20),
                    clipBehavior: Clip.antiAlias,
                    child: InkWell(
                      onTap: () => context.push(route),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 13,
                        ),
                        child: Row(
                          children: [
                            Icon(
                              icon,
                              color: theme.colorScheme.primary,
                              size: 22,
                            ),
                            const SizedBox(width: 8),
                            Expanded(
                              child: Text(
                                label,
                                style: theme.textTheme.labelLarge?.copyWith(
                                  color: theme.colorScheme.onPrimaryContainer,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}

class _AlbumDraft {
  const _AlbumDraft({required this.name, required this.description});

  final String name;
  final String description;
}

class _AlbumEditorDialog extends StatefulWidget {
  const _AlbumEditorDialog({
    required this.title,
    required this.confirmLabel,
    this.initialName = '',
    this.initialDescription = '',
  });

  final String title;
  final String confirmLabel;
  final String initialName;
  final String initialDescription;

  @override
  State<_AlbumEditorDialog> createState() => _AlbumEditorDialogState();
}

class _AlbumEditorDialogState extends State<_AlbumEditorDialog> {
  late final TextEditingController _nameController;
  late final TextEditingController _descController;

  @override
  void initState() {
    super.initState();
    _nameController = TextEditingController(text: widget.initialName);
    _descController = TextEditingController(text: widget.initialDescription);
  }

  @override
  void dispose() {
    _nameController.dispose();
    _descController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: Text(widget.title),
      content: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: _nameController,
              autofocus: true,
              decoration: const InputDecoration(
                labelText: 'Album name',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _descController,
              decoration: const InputDecoration(
                labelText: 'Description',
                border: OutlineInputBorder(),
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
          onPressed: () => Navigator.of(context).pop(
            _AlbumDraft(
              name: _nameController.text.trim(),
              description: _descController.text.trim(),
            ),
          ),
          child: Text(widget.confirmLabel),
        ),
      ],
    );
  }
}

class _AlbumCard extends StatelessWidget {
  const _AlbumCard({
    required this.album,
    required this.paths,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
  });

  final AlbumSummary album;
  final StoragePaths? paths;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  @override
  Widget build(BuildContext context) {
    final colors = Theme.of(context).colorScheme;
    final coverId = album.coverMediaId;
    final placeholder = Icon(
      Icons.photo_album_outlined,
      size: 36,
      color: colors.onSurfaceVariant,
    );

    return Card(
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Expanded(
              child: Container(
                color: colors.surfaceContainerHighest,
                child: paths == null || coverId == null
                    ? placeholder
                    : FutureBuilder<File?>(
                        key: ValueKey(coverId),
                        initialData: paths!.thumbnailIndex.lookup(coverId),
                        future: paths!.thumbnailIndex.probe(
                          coverId,
                          paths!.thumbnailFile(coverId),
                        ),
                        builder: (_, snapshot) => snapshot.data == null
                            ? placeholder
                            : Image.file(
                                snapshot.data!,
                                fit: BoxFit.cover,
                                cacheWidth: 400,
                                errorBuilder: (_, _, _) => placeholder,
                              ),
                      ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          album.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                        Text(
                          '${album.mediaCount} item${album.mediaCount == 1 ? '' : 's'}',
                          style: Theme.of(context).textTheme.bodySmall
                              ?.copyWith(color: colors.onSurfaceVariant),
                        ),
                      ],
                    ),
                  ),
                  PopupMenuButton<String>(
                    iconSize: 20,
                    onSelected: (action) {
                      if (action == 'edit') onEdit();
                      if (action == 'delete') onDelete();
                    },
                    itemBuilder: (_) => const [
                      PopupMenuItem(value: 'edit', child: Text('Rename')),
                      PopupMenuItem(value: 'delete', child: Text('Delete')),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
