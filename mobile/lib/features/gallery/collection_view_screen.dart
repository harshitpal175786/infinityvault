import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../../shared/widgets/media_tile.dart';
import '../media_viewer/media_viewer_screen.dart';

class CollectionViewScreen extends ConsumerStatefulWidget {
  const CollectionViewScreen({super.key, required this.view});

  final MediaLibraryView view;

  @override
  ConsumerState<CollectionViewScreen> createState() =>
      _CollectionViewScreenState();
}

class _CollectionViewScreenState extends ConsumerState<CollectionViewScreen> {
  final Set<String> _selectedIds = {};

  String get _title => switch (widget.view) {
    MediaLibraryView.favorites => 'Favorites',
    MediaLibraryView.archive => 'Archive',
    MediaLibraryView.trash => 'Trash',
    _ => 'Library',
  };

  IconData get _emptyIcon => switch (widget.view) {
    MediaLibraryView.favorites => Icons.star_border_rounded,
    MediaLibraryView.archive => Icons.archive_outlined,
    MediaLibraryView.trash => Icons.delete_outline,
    _ => Icons.photo_library_outlined,
  };

  String get _emptySubtitle => switch (widget.view) {
    MediaLibraryView.favorites => 'Starred photos and videos appear here.',
    MediaLibraryView.archive =>
      'Archived items stay out of your main timeline.',
    MediaLibraryView.trash =>
      'Deleted items stay here until you delete them forever.',
    _ => 'No items found.',
  };

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  Future<void> _batchRestore() async {
    final repo = await ref.read(mediaRepositoryProvider.future);
    final count = _selectedIds.length;
    for (final id in _selectedIds.toList()) {
      await repo.updateMedia(id, trashed: false);
    }
    if (!mounted) return;
    setState(() => _selectedIds.clear());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Restored $count item${count == 1 ? '' : 's'}')),
    );
  }

  Future<void> _batchDeleteForever() async {
    final count = _selectedIds.length;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Delete forever?'),
        content: Text(
          'Permanently remove $count selected item${count == 1 ? '' : 's'} from your local vault?',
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
            child: const Text('Delete forever'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;

    final mediaService = await ref.read(mediaServiceProvider.future);
    for (final id in _selectedIds.toList()) {
      await mediaService.permanentlyDelete(id);
    }
    if (!mounted) return;
    setState(() => _selectedIds.clear());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('Deleted $count item${count == 1 ? '' : 's'}')),
    );
  }

  Future<void> _batchMoveToTrash() async {
    final repo = await ref.read(mediaRepositoryProvider.future);
    final count = _selectedIds.length;
    for (final id in _selectedIds.toList()) {
      await repo.updateMedia(id, trashed: true);
    }
    if (!mounted) return;
    setState(() => _selectedIds.clear());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text('Moved $count item${count == 1 ? '' : 's'} to Trash'),
      ),
    );
  }

  Future<void> _batchToggleFavoriteOrArchive() async {
    final repo = await ref.read(mediaRepositoryProvider.future);
    final count = _selectedIds.length;
    for (final id in _selectedIds.toList()) {
      if (widget.view == MediaLibraryView.favorites) {
        await repo.updateMedia(id, isFavorite: false);
      } else if (widget.view == MediaLibraryView.archive) {
        await repo.updateMedia(id, isArchived: false);
      }
    }
    if (!mounted) return;
    setState(() => _selectedIds.clear());
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Text(
          widget.view == MediaLibraryView.favorites
              ? 'Removed $count from Favorites'
              : 'Unarchived $count item${count == 1 ? '' : 's'}',
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final repoAsync = ref.watch(mediaRepositoryProvider);
    final locked = ref.watch(lockedMediaIdsProvider).value;
    final selecting = _selectedIds.isNotEmpty;
    final width = MediaQuery.sizeOf(context).width;
    final crossAxisCount = width >= 900 ? 6 : (width >= 600 ? 4 : 3);

    return Scaffold(
      appBar: selecting
          ? AppBar(
              leading: IconButton(
                onPressed: () => setState(() => _selectedIds.clear()),
                icon: const Icon(Icons.close),
              ),
              title: Text('${_selectedIds.length} selected'),
            )
          : AppBar(title: Text(_title)),
      bottomNavigationBar: selecting
          ? SafeArea(
              child: BottomAppBar(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                child: widget.view == MediaLibraryView.trash
                    ? Row(
                        children: [
                          Expanded(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: TextButton.icon(
                                onPressed: _batchRestore,
                                icon: const Icon(Icons.restore_from_trash),
                                label: const Text('Restore'),
                              ),
                            ),
                          ),
                          Expanded(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: TextButton.icon(
                                onPressed: _batchDeleteForever,
                                icon: const Icon(Icons.delete_forever),
                                label: const Text('Delete forever'),
                              ),
                            ),
                          ),
                        ],
                      )
                    : Row(
                        children: [
                          Expanded(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: TextButton.icon(
                                onPressed: _batchToggleFavoriteOrArchive,
                                icon: Icon(
                                  widget.view == MediaLibraryView.favorites
                                      ? Icons.star_border
                                      : Icons.unarchive_outlined,
                                ),
                                label: Text(
                                  widget.view == MediaLibraryView.favorites
                                      ? 'Unfavorite'
                                      : 'Unarchive',
                                ),
                              ),
                            ),
                          ),
                          Expanded(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: TextButton.icon(
                                onPressed: _batchMoveToTrash,
                                icon: const Icon(Icons.delete_outline),
                                label: const Text('Trash'),
                              ),
                            ),
                          ),
                        ],
                      ),
              ),
            )
          : null,
      body: repoAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => EmptyStateView(
          icon: Icons.error_outline,
          title: 'Could not load $_title',
          subtitle: err.toString(),
        ),
        data: (repo) => StreamBuilder<List<MediaItem>>(
          stream: repo.watchMedia(MediaFilter(view: widget.view)),
          builder: (context, snapshot) {
            if (!snapshot.hasData || locked == null) {
              return const Center(child: CircularProgressIndicator());
            }
            final items = snapshot.data!
                .where((item) => !locked.contains(item.id))
                .toList();
            if (items.isEmpty) {
              return EmptyStateView(
                icon: _emptyIcon,
                title: 'No $_title',
                subtitle: _emptySubtitle,
              );
            }
            return GridView.builder(
              padding: const EdgeInsets.all(2),
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                mainAxisSpacing: 2,
                crossAxisSpacing: 2,
              ),
              itemCount: items.length,
              itemBuilder: (context, index) {
                final item = items[index];
                final isSelected = _selectedIds.contains(item.id);
                return MediaTile(
                  item: item,
                  selected: isSelected,
                  onLongPress: () => _toggleSelection(item.id),
                  onOpen: (preview) {
                    if (selecting) {
                      _toggleSelection(item.id);
                    } else {
                      Navigator.of(context, rootNavigator: true).push(
                        MaterialPageRoute<void>(
                          builder: (_) => MediaViewerScreen(
                            initialPreview: preview,
                            initialItems: items,
                            initialIndex: index,
                          ),
                        ),
                      );
                    }
                  },
                );
              },
            );
          },
        ),
      ),
    );
  }
}
