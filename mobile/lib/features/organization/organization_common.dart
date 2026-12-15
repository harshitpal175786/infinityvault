import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/repositories/organization_repository.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../gallery/paged_media_grid.dart';

final organizationProvider = FutureProvider.autoDispose((ref) async {
  ref.watch(lockedMediaIdsProvider);
  return OrganizationRepository(await ref.watch(appDatabaseProvider.future));
});

Widget showGroups<T>(
  AsyncValue<T> value,
  Widget Function(T) builder,
  VoidCallback retry,
) => value.when(
  skipLoadingOnRefresh: false,
  data: builder,
  loading: () => const Center(child: CircularProgressIndicator()),
  error: (_, _) => Center(
    child: TextButton(onPressed: retry, child: const Text('Retry loading')),
  ),
);

Widget groupGrid(MediaFilter filter) => PagedMediaGrid(
  filter: filter,
  empty: const EmptyStateView(
    icon: Icons.photo_library_outlined,
    title: 'No items here',
    subtitle: 'No visible items match this group.',
  ),
);

Future<void> openGroup(BuildContext context, String name, MediaFilter filter) =>
    Navigator.of(context).push<void>(
      MaterialPageRoute(
        builder: (_) => Scaffold(
          appBar: AppBar(title: Text(name)),
          body: groupGrid(filter),
        ),
      ),
    );
