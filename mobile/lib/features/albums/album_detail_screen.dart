import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../gallery/paged_media_grid.dart';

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
  MediaFilter get _newFilter =>
      MediaFilter(view: MediaLibraryView.album, albumId: widget.albumId);
  late MediaFilter _filter = _newFilter;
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
    setState(() {
      _selectedIds.clear();
      _filter = _newFilter;
    });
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
    final selecting = _selectedIds.isNotEmpty;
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
      body: PagedMediaGrid(
        filter: _filter,
        selected: _selectedIds,
        onToggle: _toggleSelection,
        empty: const EmptyStateView(
          icon: Icons.collections_bookmark_outlined,
          title: 'Album is empty',
          subtitle: 'Long-press photos in the main timeline to add them to this album.',
        ),
      ),
    );
  }
}
