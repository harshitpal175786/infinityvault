import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../../shared/widgets/media_tile.dart';
import '../media_viewer/media_viewer_screen.dart';

class AlbumDetailScreen extends ConsumerStatefulWidget {
  const AlbumDetailScreen({
    super.key,
    required this.albumId,
    required this.albumName,
  });

  final String albumId;
  final String albumName;

  @override
  ConsumerState<AlbumDetailScreen> createState() => _AlbumDetailScreenState();
}

class _AlbumDetailScreenState extends ConsumerState<AlbumDetailScreen> {
  final Set<String> _selectedIds = {};

  void _toggleSelection(String id) {
    setState(() {
      if (_selectedIds.contains(id)) {
        _selectedIds.remove(id);
      } else {
        _selectedIds.add(id);
      }
    });
  }

  Future<void> _removeSelectedFromAlbum() async {
    final repo = await ref.read(albumRepositoryProvider.future);
    final removed = await repo.removeMedia(
      widget.albumId,
      _selectedIds.toList(),
    );
    if (!mounted) return;
    setState(() => _selectedIds.clear());
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          content: Text(
            'Removed $removed item${removed == 1 ? '' : 's'} from album',
          ),
        ),
      );
  }

  @override
  Widget build(BuildContext context) {
    final mediaRepoAsync = ref.watch(mediaRepositoryProvider);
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
          : AppBar(title: Text(widget.albumName)),
      bottomNavigationBar: selecting
          ? SafeArea(
              child: BottomAppBar(
                child: Center(
                  child: TextButton.icon(
                    onPressed: _removeSelectedFromAlbum,
                    icon: const Icon(Icons.playlist_remove_outlined),
                    label: const Text('Remove from album'),
                  ),
                ),
              ),
            )
          : null,
      body: mediaRepoAsync.when(
        loading: () => const Center(child: CircularProgressIndicator()),
        error: (err, _) => EmptyStateView(
          icon: Icons.error_outline,
          title: 'Could not load album',
          subtitle: err.toString(),
        ),
        data: (repo) => StreamBuilder<List<MediaItem>>(
          stream: repo.watchMedia(
            MediaFilter(view: MediaLibraryView.album, albumId: widget.albumId),
          ),
          builder: (context, snapshot) {
            if (!snapshot.hasData || locked == null) {
              return const Center(child: CircularProgressIndicator());
            }
            final items = snapshot.data!
                .where((item) => !locked.contains(item.id))
                .toList();
            if (items.isEmpty) {
              return const EmptyStateView(
                icon: Icons.collections_bookmark_outlined,
                title: 'Album is empty',
                subtitle: 'Long-press photos in the main timeline to add them to this album.',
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
                return MediaTile(
                  item: item,
                  selected: _selectedIds.contains(item.id),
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
