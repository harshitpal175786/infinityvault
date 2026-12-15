import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/repositories/organization_repository.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../media_viewer/media_viewer_screen.dart';
import 'organization_common.dart';

final _cameras = FutureProvider.autoDispose((ref) async {
  ref.watch(lockedMediaIdsProvider);
  return (await ref.watch(mediaRepositoryProvider.future)).cameraOptions();
});
final _trips = FutureProvider.autoDispose(
  (ref) async => (await ref.watch(organizationProvider.future)).trips(),
);
final _months = FutureProvider.autoDispose(
  (ref) async => (await ref.watch(organizationProvider.future)).months(),
);
final _totals = FutureProvider.autoDispose.family<FileTotals, int>(
  (ref, min) async =>
      (await ref.watch(organizationProvider.future)).fileTotals(min),
);

enum LibraryGroup { cameras, trips, months }

class LibraryGroups extends ConsumerWidget {
  const LibraryGroups(this.group, {super.key});
  final LibraryGroup group;

  Future<void> _save(
    BuildContext context,
    WidgetRef ref,
    TripGroup trip,
    String title,
  ) async {
    var name = 'Trip · $title';
    final confirmed = await showDialog<String>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: const Text('Save as album?'),
        content: TextFormField(
          initialValue: name,
          onChanged: (value) => name = value,
          decoration: const InputDecoration(labelText: 'Album name'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialog),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialog, name.trim()),
            child: const Text('Save'),
          ),
        ],
      ),
    );
    if (confirmed == null || confirmed.isEmpty || !context.mounted) return;
    try {
      final repo = await ref.read(organizationProvider.future);
      final album = await repo.saveTrip(trip, confirmed);
      if (context.mounted) {
        await context.push('/albums/${album.id}', extra: album.name);
      }
    } catch (_) {
      if (context.mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Could not save. Check the album name and dates.'),
          ),
        );
      }
    }
    if (context.mounted) ref.invalidate(_trips);
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    Widget empty(String subtitle) => EmptyStateView(
      icon: Icons.photo_library_outlined,
      title: 'No groups yet',
      subtitle: subtitle,
    );
    final title = switch (group) {
      LibraryGroup.cameras => 'Cameras & devices',
      LibraryGroup.months => 'Monthly highlights',
      LibraryGroup.trips => 'Trip suggestions',
    };
    return Scaffold(
      appBar: AppBar(title: Text(title)),
      body: switch (group) {
        LibraryGroup.cameras => showGroups(ref.watch(_cameras), (groups) {
          if (groups.isEmpty) {
            return empty(
              'Add photos with camera details in their EXIF metadata.',
            );
          }
          return ListView.builder(
            itemCount: groups.length,
            itemBuilder: (_, i) {
              final camera = groups[i];
              return ListTile(
                leading: const Icon(Icons.camera_alt_outlined),
                title: Text(camera.label),
                trailing: Text('${camera.count}'),
                onTap: () async {
                  await openGroup(
                    context,
                    camera.label,
                    MediaFilter(camera: camera.label),
                  );
                  if (context.mounted) ref.invalidate(_cameras);
                },
              );
            },
          );
        }, () => ref.invalidate(_cameras)),
        LibraryGroup.trips => showGroups(ref.watch(_trips), (trips) {
          if (trips.isEmpty) {
            return empty(
              'Add photos from two or more consecutive days to see suggestions.',
            );
          }
          return ListView.builder(
            itemCount: trips.length + 1,
            itemBuilder: (_, i) {
              if (i == 0) {
                return const Padding(
                  padding: EdgeInsets.all(16),
                  child: Text(
                    'Grouped by consecutive capture dates, up to 14 days. Tap to review or use the album button to save a group.',
                  ),
                );
              }
              final trip = trips[i - 1];
              final date = DateFormat.yMMMd();
              final title =
                  '${date.format(trip.first)} – ${date.format(trip.last)}';
              return ListTile(
                title: Text(title),
                subtitle: Text('${trip.count} items'),
                leading: const Icon(Icons.luggage_outlined),
                trailing: IconButton(
                  tooltip: 'Save as album',
                  icon: const Icon(Icons.create_new_folder_outlined),
                  onPressed: () => _save(context, ref, trip, title),
                ),
                onTap: () async {
                  await openGroup(context, title, trip.filter);
                  if (context.mounted) ref.invalidate(_trips);
                },
              );
            },
          );
        }, () => ref.invalidate(_trips)),
        LibraryGroup.months => showGroups(ref.watch(_months), (months) {
          if (months.isEmpty) {
            return empty('Your highlights will appear as you add media.');
          }
          return ListView.builder(
            itemCount: months.length,
            itemBuilder: (_, i) {
              final month = months[i];
              final title = DateFormat.yMMMM().format(
                DateTime.parse('${month.month}-01'),
              );
              return ListTile(
                leading: const Icon(Icons.calendar_month_outlined),
                title: Text(title),
                subtitle: Text('${month.count} items · One highlight per day'),
                onTap: () async {
                  final repo = await ref.read(organizationProvider.future);
                  final items = await repo.monthHighlights(month.month);
                  if (!context.mounted || items.isEmpty) return;
                  await Navigator.of(context).push<void>(
                    MaterialPageRoute(
                      builder: (_) => MediaViewerScreen(initialItems: items),
                    ),
                  );
                  if (context.mounted) ref.invalidate(_months);
                },
                trailing: TextButton(
                  onPressed: () async {
                    await openGroup(
                      context,
                      title,
                      MediaFilter(localMonth: month.month),
                    );
                    if (context.mounted) ref.invalidate(_months);
                  },
                  child: const Text('View all'),
                ),
              );
            },
          );
        }, () => ref.invalidate(_months)),
      },
    );
  }
}

class LargeFilesScreen extends ConsumerStatefulWidget {
  const LargeFilesScreen({super.key});
  @override
  ConsumerState<LargeFilesScreen> createState() => _LargeFilesScreenState();
}

class _LargeFilesScreenState extends ConsumerState<LargeFilesScreen> {
  bool _active = true;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    if (active && !_active) ref.invalidate(_totals(_filter.minBytes!));
    _active = active;
  }

  MediaFilter _filter = const MediaFilter(
    collection: SmartCollection.largest,
    minBytes: 0,
  );

  @override
  Widget build(BuildContext context) {
    final value = _filter.minBytes!;
    final totals = ref.watch(_totals(value)).value;
    return Scaffold(
      appBar: AppBar(title: const Text('Large files')),
      body: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Row(
              children: [
                for (final mb in [0, 10, 50, 100, 500])
                  Padding(
                    padding: const EdgeInsets.only(right: 8),
                    child: ChoiceChip(
                      label: Text(mb == 0 ? 'All sizes' : '$mb+ MiB'),
                      selected: mb * 1048576 == value,
                      onSelected: (_) => setState(
                        () => _filter = MediaFilter(
                          collection: SmartCollection.largest,
                          minBytes: mb * 1048576,
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(12),
            child: Text(
              totals == null
                  ? 'Calculating…'
                  : '${totals.count} items · ${(totals.bytes / 1048576).toStringAsFixed(1)} MiB including cloud copies',
            ),
          ),
          Expanded(child: groupGrid(_filter)),
        ],
      ),
    );
  }
}
