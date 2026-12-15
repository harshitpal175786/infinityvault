import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:intl/intl.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/repositories/album_repository.dart';
import '../../core/database/repositories/media_repository.dart';
import '../../core/database/repositories/tag_repository.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/empty_state_view.dart';
import '../dashboard/profile_button.dart';
import '../gallery/paged_media_grid.dart';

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

  MediaFilter _filter = const MediaFilter();
  String? _selectedAlbum;
  List<AlbumSummary> _albums = const [];
  List<CameraOptionSummary> _cameras = const [];
  List<TagSummary> _tags = const [];
  bool _scanning = false;
  bool _cancelled = false;
  String? _scanMessage;
  bool? _active;
  bool _filtersExpanded = false;
  int _request = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    if (active && _active != true) _loadOptions();
    _active = active;
  }

  @override
  void dispose() {
    _queryController.dispose();
    _placeController.dispose();
    super.dispose();
  }

  Future<void> _loadOptions() async {
    final request = ++_request;
    final media = ref.read(mediaRepositoryProvider.future);
    final tags = ref.read(tagRepositoryProvider.future);
    final albums = ref.read(albumRepositoryProvider.future);
    try {
      final cameras = await (await media).cameraOptions();
      final tagOptions = await (await tags).listTags();
      final albumOptions = await (await albums).listAlbums();
      if (!mounted || request != _request) return;
      setState(() {
        _cameras = cameras;
        _tags = tagOptions;
        _albums = albumOptions;
        if (!cameras.any((e) => e.label == _selectedCamera)) {
          _selectedCamera = null;
        }
        if (!_tags.any((e) => e.id == _selectedTagId)) _selectedTagId = null;
        if (!_albums.any((e) => e.id == _selectedAlbum)) _selectedAlbum = null;
      });
      if (_filter.albumId != _selectedAlbum ||
          _filter.camera != _selectedCamera ||
          _filter.tagId != _selectedTagId) {
        _runSearch();
      }
    } catch (_) {
      if (mounted && request == _request) {
        setState(() {
          _cameras = [];
          _albums = [];
          _tags = [];
        });
      }
    }
  }

  void _runSearch() {
    final end = _dateTo;
    setState(() {
      _filter = MediaFilter(
        search: _queryController.text.trim(),
        place: _placeController.text.trim(),
        mediaType: _mediaType,
        favorite: _favorite,
        hasLocation: _hasLocation,
        camera: _selectedCamera,
        albumId: _selectedAlbum,
        tagId: _selectedTagId,
        dateFrom: _dateFrom?.toUtc().toIso8601String(),
        before: end == null
            ? null
            : DateTime(
                end.year,
                end.month,
                end.day + 1,
              ).toUtc().toIso8601String(),
        sort: _sortOrder,
      );
    });
  }

  Future<void> _scan() async {
    if (_scanning) return;
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      _scanning = true;
      _cancelled = false;
      _scanMessage = 'Finding local screenshots…';
    });
    var indexed = 0;
    var skipped = 0;
    try {
      final service = await ref.read(ocrServiceProvider.future);
      if (!mounted) return;
      final paths = await ref.read(storagePathsProvider.future);
      if (!mounted) return;
      await service.scanScreenshots(
        paths: paths,
        cancelled: () => !mounted || _cancelled,
        locked: (id) =>
            !mounted ||
            (ref.read(lockedMediaIdsProvider).value?.contains(id) ?? true),
        progress: (done, missed) {
          indexed = done;
          skipped = missed;
          setState(() => _scanMessage = '$done scanned · $missed skipped');
        },
      );
      if (!mounted) return;
      _scanMessage =
          '${_cancelled ? "Paused" : "Done"} · $indexed scanned · $skipped skipped';
      _runSearch();
    } catch (_) {
      if (mounted) _scanMessage = 'Scan interrupted. Tap to retry.';
    } finally {
      if (mounted) setState(() => _scanning = false);
    }
  }

  Widget _scanBar() => ListTile(
    dense: true,
    leading: const Icon(Icons.document_scanner_outlined),
    title: Text(_scanMessage ?? 'Search text in screenshots'),
    subtitle: _scanning
        ? const LinearProgressIndicator()
        : const Text('On this device only'),
    onTap: _scanning ? null : _scan,
    trailing: _scanning
        ? TextButton(
            onPressed: _cancelled
                ? null
                : () => setState(() => _cancelled = true),
            child: const Text('Cancel'),
          )
        : TextButton(
            onPressed: _scan,
            child: Text(_cancelled ? 'Resume' : 'Scan'),
          ),
  );

  void _clearFilters() {
    _queryController.clear();
    _placeController.clear();
    setState(() {
      _mediaType = null;
      _favorite = null;
      _hasLocation = null;
      _selectedCamera = null;
      _selectedTagId = null;
      _selectedAlbum = null;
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
    ref.listen(lockedMediaIdsProvider, (previous, next) {
      if (previous?.hasValue == true && next.hasValue) {
        setState(() {
          _cameras = [];
          _tags = [];
          _albums = [];
        });
        _loadOptions();
      }
    });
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
          if (_filtersExpanded && !_scanning)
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
                            if (_albums.isNotEmpty) ...[
                              const SizedBox(width: 8),
                              DropdownButton<String?>(
                                value: _selectedAlbum,
                                hint: const Text('Album'),
                                items: [
                                  const DropdownMenuItem(
                                    value: null,
                                    child: Text('Any album'),
                                  ),
                                  for (final album in _albums)
                                    DropdownMenuItem(
                                      value: album.id,
                                      child: Text(album.name),
                                    ),
                                ],
                                onChanged: (val) {
                                  _selectedAlbum = val;
                                  _runSearch();
                                },
                              ),
                            ],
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
                      TextField(
                        controller: _placeController,
                        textInputAction: TextInputAction.search,
                        decoration: InputDecoration(
                          labelText: 'Place in folder or description',
                          prefixIcon: const Icon(Icons.place_outlined),
                          suffixIcon: IconButton(
                            tooltip: 'Apply place',
                            icon: const Icon(Icons.arrow_forward),
                            onPressed: _runSearch,
                          ),
                        ),
                        onSubmitted: (_) => _runSearch(),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          if (MediaQuery.viewInsetsOf(context).bottom == 0 &&
              (_scanning || !_filtersExpanded))
            _scanBar(),
          Expanded(
            child: PagedMediaGrid(
              filter: _filter,
              empty: const EmptyStateView(
                icon: Icons.search_off_outlined,
                title: 'No matching media',
                subtitle: 'Try another search phrase or clear active filters.',
              ),
            ),
          ),
        ],
      ),
    );
  }
}
