import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import '../../core/database/repositories/media_repository.dart';
import '../../core/database/repositories/tag_repository.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../../shared/widgets/media_tile.dart';
import '../dashboard/profile_button.dart';
import '../media_viewer/media_viewer_screen.dart';

class SearchScreen extends ConsumerStatefulWidget {
  const SearchScreen({super.key});

  @override
  ConsumerState<SearchScreen> createState() => _SearchScreenState();
}

class _SearchScreenState extends ConsumerState<SearchScreen> {
  final _queryController = TextEditingController();
  final _placeController = TextEditingController();

  String? _mediaType; // null, 'photo', 'video'
  bool? _favorite;
  bool? _hasLocation;
  String? _selectedCamera;
  String? _selectedTagId;
  DateTime? _dateFrom;
  DateTime? _dateTo;
  MediaSortOrder _sortOrder = MediaSortOrder.newest;

  List<MediaItem> _results = const [];
  List<CameraOptionSummary> _cameras = const [];
  List<TagSummary> _tags = const [];
  bool _loading = true;
  bool _filtersExpanded = false;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _initAndSearch());
  }

  @override
  void dispose() {
    _queryController.dispose();
    _placeController.dispose();
    super.dispose();
  }

  Future<void> _initAndSearch() async {
    final mediaRepo = await ref.read(mediaRepositoryProvider.future);
    final tagRepo = await ref.read(tagRepositoryProvider.future);
    final cameras = await mediaRepo.cameraOptions();
    final tags = await tagRepo.listTags();
    if (!mounted) return;
    setState(() {
      _cameras = cameras;
      _tags = tags;
    });
    await _runSearch();
  }

  Future<void> _runSearch() async {
    final request = ++_request;
    setState(() => _loading = true);
    final mediaRepo = await ref.read(mediaRepositoryProvider.future);
    final ocrService = await ref.read(ocrServiceProvider.future);
    if (!mounted || request != _request) return;
    final query = _queryController.text.trim();
    final page = await mediaRepo.listMediaPage(
      MediaFilter(
        search: query.isEmpty ? null : query,
        place: _placeController.text.trim().isEmpty
            ? null
            : _placeController.text.trim(),
        mediaType: _mediaType,
        favorite: _favorite,
        hasLocation: _hasLocation,
        camera: _selectedCamera,
        tagId: _selectedTagId,
        dateFrom: _dateFrom?.toUtc().toIso8601String(),
        dateTo: _dateTo != null
            ? DateFormat('yyyy-MM-dd').format(_dateTo!)
            : null,
        sort: _sortOrder,
      ),
      limit: 200,
    );
    final merged = [...page.items];
    if (query.isNotEmpty) {
      final ocrIds = await ocrService.searchMediaIds(query);
      final existingIds = merged.map((e) => e.id).toSet();
      for (final id in ocrIds) {
        if (existingIds.contains(id)) continue;
        final item = await mediaRepo.getMedia(id);
        if (item != null && item.trashedAt == null) {
          merged.add(item);
        }
      }
    }
    if (!mounted || request != _request) return;
    setState(() {
      _results = merged;
      _loading = false;
    });
  }

  void _clearFilters() {
    _queryController.clear();
    _placeController.clear();
    setState(() {
      _mediaType = null;
      _favorite = null;
      _hasLocation = null;
      _selectedCamera = null;
      _selectedTagId = null;
      _dateFrom = null;
      _dateTo = null;
      _sortOrder = MediaSortOrder.newest;
    });
    _runSearch();
  }

  Future<void> _pickDate({required bool isFrom}) async {
    final initial = (isFrom ? _dateFrom : _dateTo) ?? DateTime.now();
    final picked = await showDatePicker(
      context: context,
      initialDate: initial,
      firstDate: DateTime(1970),
      lastDate: DateTime(2100),
    );
    if (picked == null || !mounted) return;
    setState(() {
      if (isFrom) {
        _dateFrom = DateTime(picked.year, picked.month, picked.day);
      } else {
        _dateTo = DateTime(picked.year, picked.month, picked.day);
      }
    });
    _runSearch();
  }

  @override
  Widget build(BuildContext context) {
    final width = MediaQuery.sizeOf(context).width;
    final crossAxisCount = width >= 900 ? 6 : (width >= 600 ? 4 : 3);

    final locked = ref.watch(lockedMediaIdsProvider).value;
    final results = locked == null
        ? const <MediaItem>[]
        : _results.where((item) => !locked.contains(item.id)).toList();
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 76,
        titleSpacing: 12,
        title: TextField(
          controller: _queryController,
          style: theme.textTheme.bodyLarge,
          decoration: InputDecoration(
            filled: true,
            fillColor: theme.colorScheme.surfaceContainerHighest,
            hintText: 'Search your library',
            hintMaxLines: 1,
            prefixIcon: IconButton(
              tooltip: 'Run search',
              icon: const Icon(Icons.search),
              onPressed: _runSearch,
            ),
            suffixIcon: IconButton(
              tooltip: _filtersExpanded ? 'Hide filters' : 'Show filters',
              onPressed: () =>
                  setState(() => _filtersExpanded = !_filtersExpanded),
              icon: Icon(_filtersExpanded ? Icons.filter_list_off : Icons.tune),
            ),
            border: const OutlineInputBorder(
              borderRadius: BorderRadius.all(Radius.circular(32)),
              borderSide: BorderSide.none,
            ),
          ),
          textInputAction: TextInputAction.search,
          onSubmitted: (_) => _runSearch(),
        ),
        actions: const [ProfileButton(), SizedBox(width: 6)],
      ),
      body: Column(
        children: [
          if (_filtersExpanded)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * 0.27,
              ),
              child: SingleChildScrollView(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 4, 16, 8),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            ChoiceChip(
                              label: const Text('All types'),
                              selected: _mediaType == null,
                              onSelected: (_) {
                                setState(() => _mediaType = null);
                                _runSearch();
                              },
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              label: const Text('Photos'),
                              selected: _mediaType == 'photo',
                              onSelected: (_) {
                                setState(() => _mediaType = 'photo');
                                _runSearch();
                              },
                            ),
                            const SizedBox(width: 6),
                            ChoiceChip(
                              label: const Text('Videos'),
                              selected: _mediaType == 'video',
                              onSelected: (_) {
                                setState(() => _mediaType = 'video');
                                _runSearch();
                              },
                            ),
                            const SizedBox(width: 6),
                            FilterChip(
                              label: const Text('Favorites'),
                              selected: _favorite == true,
                              onSelected: (val) {
                                setState(() => _favorite = val ? true : null);
                                _runSearch();
                              },
                            ),
                            const SizedBox(width: 6),
                            FilterChip(
                              label: const Text('Has GPS'),
                              selected: _hasLocation == true,
                              onSelected: (val) {
                                setState(
                                  () => _hasLocation = val ? true : null,
                                );
                                _runSearch();
                              },
                            ),
                            const SizedBox(width: 6),
                            ActionChip(
                              label: Text(
                                _sortOrder == MediaSortOrder.newest
                                    ? 'Newest'
                                    : 'Oldest',
                              ),
                              onPressed: () {
                                setState(() {
                                  _sortOrder =
                                      _sortOrder == MediaSortOrder.newest
                                      ? MediaSortOrder.oldest
                                      : MediaSortOrder.newest;
                                });
                                _runSearch();
                              },
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 8),
                      SingleChildScrollView(
                        scrollDirection: Axis.horizontal,
                        child: Row(
                          children: [
                            OutlinedButton.icon(
                              onPressed: () => _pickDate(isFrom: true),
                              icon: const Icon(Icons.date_range, size: 16),
                              label: Text(
                                _dateFrom == null
                                    ? 'From date'
                                    : DateFormat('MMM d, y').format(_dateFrom!),
                              ),
                            ),
                            const SizedBox(width: 8),
                            OutlinedButton.icon(
                              onPressed: () => _pickDate(isFrom: false),
                              icon: const Icon(Icons.date_range, size: 16),
                              label: Text(
                                _dateTo == null
                                    ? 'To date'
                                    : DateFormat('MMM d, y').format(_dateTo!),
                              ),
                            ),
                            if (_cameras.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              DropdownButton<String?>(
                                value: _selectedCamera,
                                hint: const Text('Camera'),
                                items: [
                                  const DropdownMenuItem(
                                    value: null,
                                    child: Text('Any camera'),
                                  ),
                                  for (final cam in _cameras)
                                    DropdownMenuItem(
                                      value: cam.label,
                                      child: Text(
                                        '${cam.label} (${cam.count})',
                                      ),
                                    ),
                                ],
                                onChanged: (val) {
                                  setState(() => _selectedCamera = val);
                                  _runSearch();
                                },
                              ),
                            ],
                            if (_tags.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              DropdownButton<String?>(
                                value: _selectedTagId,
                                hint: const Text('Tag'),
                                items: [
                                  const DropdownMenuItem(
                                    value: null,
                                    child: Text('Any tag'),
                                  ),
                                  for (final tag in _tags)
                                    DropdownMenuItem(
                                      value: tag.id,
                                      child: Text(
                                        '#${tag.name} (${tag.mediaCount})',
                                      ),
                                    ),
                                ],
                                onChanged: (val) {
                                  setState(() => _selectedTagId = val);
                                  _runSearch();
                                },
                              ),
                            ],
                            const SizedBox(width: 8),
                            TextButton(
                              onPressed: _clearFilters,
                              child: const Text('Clear'),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          Expanded(
            child: _loading || locked == null
                ? const Center(child: CircularProgressIndicator())
                : results.isEmpty
                ? const EmptyStateView(
                    icon: Icons.search_off_outlined,
                    title: 'No matching media',
                    subtitle:
                        'Try another search phrase or clear active filters.',
                  )
                : GridView.builder(
                    padding: const EdgeInsets.all(2),
                    gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: crossAxisCount,
                      mainAxisSpacing: 2,
                      crossAxisSpacing: 2,
                    ),
                    itemCount: results.length,
                    itemBuilder: (context, index) {
                      final item = results[index];
                      return MediaTile(
                        item: item,
                        onOpen: (preview) {
                          Navigator.of(context, rootNavigator: true).push(
                            MaterialPageRoute<void>(
                              builder: (_) => MediaViewerScreen(
                                initialPreview: preview,
                                initialItems: results,
                                initialIndex: index,
                              ),
                            ),
                          );
                        },
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }
}
