import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import '../../core/database/repositories/media_repository.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../../shared/widgets/media_tile.dart';
import '../gallery/paged_media_grid.dart';
import '../media_viewer/media_viewer_screen.dart';
import '../organization/library_groups.dart';

enum _Section {
  folders('Device folders', Icons.folder_outlined),
  videos('Videos', Icons.play_circle_outline, MediaFilter(mediaType: 'video')),
  screenshots(
    'Screenshots',
    Icons.screenshot_outlined,
    MediaFilter(collection: SmartCollection.screenshots),
  ),
  downloads(
    'Downloads',
    Icons.download_outlined,
    MediaFilter(collection: SmartCollection.downloads),
  ),
  memories('Memories', Icons.auto_awesome_outlined),
  recent(
    'Recently added',
    Icons.history,
    MediaFilter(collection: SmartCollection.recentlyAdded),
  ),
  tags('Tags', Icons.sell_outlined),
  duplicates('Duplicates', Icons.copy_all_outlined),
  places('Places', Icons.map_outlined),
  people('People', Icons.people_outline),
  trips('Trips', Icons.luggage_outlined),
  cameras('Cameras', Icons.camera_alt_outlined),
  large('Large files', Icons.storage_outlined);

  const _Section(this.title, this.icon, [this.filter]);
  final String title;
  final IconData icon;
  final MediaFilter? filter;
}

Future<void> _push(BuildContext context, Widget screen) => Navigator.of(
  context,
  rootNavigator: true,
).push<void>(MaterialPageRoute(builder: (_) => screen));

class DiscoveryLinks extends StatelessWidget {
  const DiscoveryLinks({super.key});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    void open(_Section section) {
      final route = switch (section) {
        _Section.places => '/places',
        _Section.people => '/people',
        _Section.trips => '/trips',
        _Section.cameras => '/cameras',
        _Section.large => '/large-files',
        _ => null,
      };
      if (route != null) {
        context.push(route);
        return;
      }
      final filter = section.filter;
      _push(
        context,
        filter == null
            ? _BrowseScreen(section)
            : _Results(section.title, filter),
      );
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          padding: const EdgeInsets.fromLTRB(16, 10, 8, 0),
          child: Row(
            children: [
              for (final section in [
                _Section.folders,
                _Section.videos,
                _Section.screenshots,
                _Section.downloads,
                _Section.large,
              ])
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ActionChip(
                    avatar: Icon(section.icon, size: 18),
                    label: Text(section.title),
                    onPressed: () => open(section),
                  ),
                ),
            ],
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(20, 12, 16, 8),
          child: Text('Explore', style: theme.textTheme.titleLarge),
        ),
        LayoutBuilder(
          builder: (context, constraints) {
            final large = MediaQuery.textScalerOf(context).scale(12) > 17;
            final width =
                constraints.maxWidth /
                (large || constraints.maxWidth < 340 ? 2 : 4);
            return Wrap(
              runSpacing: 8,
              children: [
                for (final section in [
                  _Section.memories,
                  _Section.recent,
                  _Section.tags,
                  _Section.duplicates,
                  _Section.places,
                  _Section.people,
                  _Section.trips,
                  _Section.cameras,
                ])
                  SizedBox(
                    width: width,
                    child: InkWell(
                      onTap: () => open(section),
                      borderRadius: BorderRadius.circular(18),
                      child: Column(
                        children: [
                          CircleAvatar(
                            radius: 23,
                            backgroundColor:
                                theme.colorScheme.secondaryContainer,
                            child: Icon(
                              section.icon,
                              color: theme.colorScheme.onSecondaryContainer,
                            ),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            section.title,
                            textAlign: TextAlign.center,
                            style: theme.textTheme.labelMedium,
                          ),
                        ],
                      ),
                    ),
                  ),
              ],
            );
          },
        ),
      ],
    );
  }
}

class _Results extends StatelessWidget {
  const _Results(this.title, this.filter);
  final String title;
  final MediaFilter filter;

  @override
  Widget build(BuildContext context) => Scaffold(
    appBar: AppBar(title: Text(title)),
    body: PagedMediaGrid(
      filter: filter,
      empty: const EmptyStateView(
        icon: Icons.photo_library_outlined,
        title: 'No items yet',
        subtitle: 'Matching photos and videos in your vault will appear here.',
      ),
    ),
  );
}

final _folders = FutureProvider.autoDispose((ref) async {
  ref.watch(lockedMediaIdsProvider);
  return (await ref.watch(mediaRepositoryProvider.future)).folders();
});
final _tags = FutureProvider.autoDispose((ref) async {
  ref.watch(lockedMediaIdsProvider);
  return (await ref.watch(tagRepositoryProvider.future)).listTags();
});
final _memories = FutureProvider.autoDispose((ref) async {
  ref.watch(lockedMediaIdsProvider);
  final repo = await ref.watch(mediaRepositoryProvider.future);
  final today = await repo.onThisDayMemories();
  final years = await repo.yearlyHighlights();
  return <String, List<MediaItem>>{
    if (today.isNotEmpty) 'On this day': today,
    for (final year in years.entries) '${year.key} highlights': year.value,
  };
});
final _duplicates = FutureProvider.autoDispose((ref) async {
  ref.watch(lockedMediaIdsProvider);
  final groups = await (await ref.watch(mediaRepositoryProvider.future))
      .duplicateGroups();
  // Never offer cleanup for placeholder checksums or conflicting file sizes.
  final digest = RegExp(r'^[a-fA-F0-9]{64}$');
  return groups
      .where(
        (g) =>
            digest.hasMatch(g.checksum) &&
            g.items.first.sizeBytes > 0 &&
            g.items.every((m) => m.sizeBytes == g.items.first.sizeBytes),
      )
      .toList();
});

class _BrowseScreen extends ConsumerWidget {
  const _BrowseScreen(this.section);
  final _Section section;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    void refresh() {
      switch (section) {
        case _Section.folders:
          ref.invalidate(_folders);
        case _Section.tags:
          ref.invalidate(_tags);
        case _Section.memories:
          ref.invalidate(_memories);
        case _Section.duplicates:
          ref.invalidate(_duplicates);
        default:
          break;
      }
    }

    Future<void> show(Widget screen) async {
      await _push(context, screen);
      if (context.mounted) refresh();
    }

    Widget load<T>(AsyncValue<T> value, Widget Function(T) data) => value.when(
      skipLoadingOnRefresh: false,
      loading: () => const Center(child: CircularProgressIndicator()),
      error: (_, _) => Center(
        child: TextButton(onPressed: refresh, child: const Text('Retry')),
      ),
      data: data,
    );
    Widget empty(String message) => EmptyStateView(
      icon: section.icon,
      title: 'No ${section.title.toLowerCase()} yet',
      subtitle: message,
    );

    final locked = ref.watch(lockedMediaIdsProvider);
    return Scaffold(
      appBar: AppBar(
        title: Text(section.title),
        actions: [
          if (section == _Section.memories)
            TextButton.icon(
              onPressed: () => show(const LibraryGroups(LibraryGroup.months)),
              icon: const Icon(Icons.calendar_month_outlined),
              label: const Text('Monthly'),
            ),
          IconButton(
            onPressed: refresh,
            icon: const Icon(Icons.refresh),
            tooltip: 'Refresh',
          ),
        ],
      ),
      body: !locked.hasValue
          ? const Center(child: Text('Library unavailable'))
          : switch (section) {
              _Section.folders => load(
                ref.watch(_folders),
                (folders) => ListView.builder(
                  itemCount: folders.length + 1,
                  itemBuilder: (context, index) {
                    if (index == 0) {
                      return ListTile(
                        leading: const Icon(Icons.add_to_photos_outlined),
                        title: const Text('Choose folders to back up'),
                        subtitle: const Text(
                          'Only folders indexed in your vault appear here.',
                        ),
                        trailing: const Icon(Icons.chevron_right),
                        onTap: () async {
                          await context.push('/device-backup');
                          if (context.mounted) refresh();
                        },
                      );
                    }
                    final folder = folders[index - 1];
                    final name = folder.path.split('/').last;
                    return ListTile(
                      leading: const Icon(Icons.folder_outlined),
                      title: Text(name),
                      subtitle: Text(folder.path),
                      trailing: Text('${folder.count}'),
                      onTap: () => show(
                        _Results(name, MediaFilter(folder: folder.path)),
                      ),
                    );
                  },
                ),
              ),
              _Section.tags => load(ref.watch(_tags), (tags) {
                final used = tags.where((tag) => tag.mediaCount > 0).toList();
                if (used.isEmpty) {
                  return empty('Select photos in the gallery to add tags.');
                }
                return ListView.builder(
                  itemCount: used.length,
                  itemBuilder: (_, index) {
                    final tag = used[index];
                    return ListTile(
                      leading: const Icon(Icons.sell_outlined),
                      title: Text(tag.name),
                      trailing: Text('${tag.mediaCount}'),
                      onTap: () => show(
                        _Results('#${tag.name}', MediaFilter(tagId: tag.id)),
                      ),
                    );
                  },
                );
              }),
              _Section.memories => load(ref.watch(_memories), (groups) {
                if (groups.isEmpty) {
                  return empty(
                    'Add photos to start a collection of highlights.',
                  );
                }
                final entries = groups.entries.toList();
                return ListView.builder(
                  itemCount: entries.length,
                  itemBuilder: (_, index) {
                    final group = entries[index];
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        ListTile(
                          title: Text(group.key),
                          trailing: const Icon(Icons.play_circle_outline),
                          onTap: () => show(
                            MediaViewerScreen(initialItems: group.value),
                          ),
                        ),
                        SizedBox(
                          height: 184,
                          child: ListView.separated(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            itemCount: group.value.length,
                            separatorBuilder: (_, _) =>
                                const SizedBox(width: 8),
                            itemBuilder: (_, i) => SizedBox(
                              width: 144,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(20),
                                child: MediaTile(
                                  item: group.value[i],
                                  onOpen: (preview) => show(
                                    MediaViewerScreen(
                                      initialItems: group.value,
                                      initialIndex: i,
                                      initialPreview: preview,
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    );
                  },
                );
              }),
              _Section.duplicates => load(ref.watch(_duplicates), (groups) {
                if (groups.isEmpty) {
                  return empty(
                    'No visible items share a matching SHA-256 checksum and size.',
                  );
                }
                return ListView.builder(
                  itemCount: groups.length,
                  itemBuilder: (_, i) {
                    final group = groups[i];
                    return _ReviewCopies(
                      key: ValueKey(group.checksum),
                      group: group,
                      open: (index, preview) => show(
                        MediaViewerScreen(
                          initialItems: group.items,
                          initialIndex: index,
                          initialPreview: preview,
                        ),
                      ),
                      refresh: refresh,
                    );
                  },
                );
              }),
              _ => const SizedBox.shrink(),
            },
    );
  }
}

class _ReviewCopies extends ConsumerStatefulWidget {
  const _ReviewCopies({
    super.key,
    required this.group,
    required this.open,
    required this.refresh,
  });
  final DuplicateGroupSummary group;
  final void Function(int, ImageProvider?) open;
  final VoidCallback refresh;

  @override
  ConsumerState<_ReviewCopies> createState() => _ReviewCopiesState();
}

class _ReviewCopiesState extends ConsumerState<_ReviewCopies> {
  String? _keep;
  bool _busy = false;

  Future<void> _review() async {
    final group = widget.group;
    final keep = _keep;
    if (_busy || keep == null) return;
    final retained = group.items.firstWhere((item) => item.id == keep);
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Move other copies to Trash?'),
        content: Text(
          'Keep “${retained.originalName}” and move ${group.count - 1} to Trash. You can restore them later.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Move to Trash'),
          ),
        ],
      ),
    );
    if (!mounted || approved != true) return;
    setState(() => _busy = true);
    var message = 'Could not update the group. Try again.';
    try {
      final repo = await ref.read(mediaRepositoryProvider.future);
      final count = await repo.trashDuplicateExtras(
        group.checksum,
        keepId: keep,
        reviewedIds: group.items.map((m) => m.id).toSet(),
      );
      message = count == 0
          ? 'Copies changed. Review them again.'
          : 'Moved $count to Trash';
    } catch (_) {
      // A failed transaction leaves all originals in place.
    }
    if (!mounted) return;
    setState(() => _busy = false);
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(message)));
    widget.refresh();
  }

  @override
  Widget build(BuildContext context) {
    final items = widget.group.items;
    return Card(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 8),
      child: Column(
        children: [
          ListTile(
            title: Text('${items.length} matching copies'),
            subtitle: const Text('Choose one to keep'),
          ),
          for (final (i, item) in items.indexed)
            ListTile(
              leading: SizedBox.square(
                dimension: 52,
                child: MediaTile(
                  item: item,
                  onOpen: (preview) => widget.open(i, preview),
                ),
              ),
              title: Text(
                item.originalName,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
              subtitle: Text(
                [
                  if (item.isFavorite) 'Favorite',
                  if (item.folderPath != null) item.folderPath!,
                  item.fileState == 'remote_only'
                      ? 'Telegram only'
                      : 'Local copy',
                ].join(' · '),
              ),
              trailing: Icon(
                item.id == _keep
                    ? Icons.radio_button_checked
                    : Icons.radio_button_unchecked,
              ),
              selected: item.id == _keep,
              onTap: _busy ? null : () => setState(() => _keep = item.id),
            ),
          TextButton.icon(
            onPressed: _busy || !items.any((m) => m.id == _keep)
                ? null
                : _review,
            icon: const Icon(Icons.delete_outline),
            label: const Text('Trash other copies'),
          ),
        ],
      ),
    );
  }
}
