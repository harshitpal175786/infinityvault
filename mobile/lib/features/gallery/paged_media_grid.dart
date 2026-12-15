import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../app/providers/app_providers.dart';
import '../../core/database/app_database.dart';
import '../../shared/models/media_filter.dart';
import '../../shared/widgets/media_tile.dart';
import '../media_viewer/media_viewer_screen.dart';

/// A new filter starts a new search. Keep the same instance during selection.
class PagedMediaGrid extends ConsumerStatefulWidget {
  const PagedMediaGrid({
    super.key,
    required this.filter,
    required this.empty,
    this.selected = const {},
    this.onToggle,
  });

  final MediaFilter filter;
  final Widget empty;
  final Set<String> selected;
  final ValueChanged<String>? onToggle;

  @override
  ConsumerState<PagedMediaGrid> createState() => _PagedMediaGridState();
}

class _PagedMediaGridState extends ConsumerState<PagedMediaGrid> {
  static const _pageSize = 90;
  final _scroll = ScrollController(keepScrollOffset: false);
  final _items = <MediaItem>[];
  final _ids = <String>{};
  String? _cursor;
  bool _loading = false;
  bool _failed = false;
  bool? _active;
  int _request = 0;

  @override
  void initState() {
    super.initState();
    _scroll.addListener(_nearEnd);
    unawaited(_load());
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final active = TickerMode.valuesOf(context).enabled;
    if (_active == false && active && !_loading) {
      unawaited(_load(refresh: true));
    }
    _active = active;
  }

  @override
  void didUpdateWidget(PagedMediaGrid oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.filter != widget.filter) {
      _items.clear();
      _ids.clear();
      _cursor = null;
      unawaited(_load(refresh: true));
    }
  }

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _nearEnd() {
    if (!_scroll.hasClients || _loading || _failed || _cursor == null) return;
    if (_scroll.position.extentAfter < 500) unawaited(_load());
  }

  Future<void> _load({bool refresh = false}) async {
    if (_loading && !refresh) return;
    final request = ++_request;
    final filter = widget.filter;
    final target = refresh ? _items.length : 0;
    var cursor = refresh ? null : _cursor;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final repo = await ref.read(mediaRepositoryProvider.future);
      final incoming = <MediaItem>[];
      do {
        if (!mounted || request != _request) return;
        final page = await repo.listMediaPage(
          filter,
          cursor: cursor,
          limit: _pageSize,
        );
        incoming.addAll(page.items);
        cursor = page.nextCursor;
      } while (cursor != null && incoming.length < target);
      if (!mounted || request != _request) return;
      setState(() {
        if (refresh) {
          _items.clear();
          _ids.clear();
        }
        _items.addAll(incoming.where((item) => _ids.add(item.id)));
        _cursor = cursor;
        _loading = false;
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _nearEnd();
      });
    } catch (_) {
      if (!mounted || request != _request) return;
      setState(() {
        _loading = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final locked = ref.watch(lockedMediaIdsProvider);
    ref.listen(lockedMediaIdsProvider, (previous, next) {
      if (previous?.hasValue == true && next.hasValue) {
        unawaited(_load(refresh: true));
      }
    });
    if (locked.hasError) {
      return const Center(child: Text('Library unavailable'));
    }
    if (!locked.hasValue || (_loading && _items.isEmpty)) {
      return const Center(child: CircularProgressIndicator());
    }
    final hidden = locked.requireValue;
    final items = hidden.isEmpty
        ? _items
        : _items.where((item) => !hidden.contains(item.id)).toList();
    if (items.isEmpty && !_failed) return widget.empty;
    final width = MediaQuery.sizeOf(context).width;
    return RefreshIndicator(
      onRefresh: () => _load(refresh: true),
      child: CustomScrollView(
        controller: _scroll,
        physics: const AlwaysScrollableScrollPhysics(),
        slivers: [
          SliverGrid.builder(
            gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
              crossAxisCount: width >= 900
                  ? 6
                  : width >= 600
                  ? 4
                  : 3,
              mainAxisSpacing: 2,
              crossAxisSpacing: 2,
            ),
            itemCount: items.length,
            itemBuilder: (context, index) {
              final item = items[index];
              final tile = MediaTile(
                key: ValueKey(item.id),
                item: item,
                selected: widget.selected.contains(item.id),
                onLongPress: widget.onToggle == null
                    ? null
                    : () => widget.onToggle!(item.id),
                onOpen: (preview) async {
                  if (widget.selected.isNotEmpty) {
                    widget.onToggle?.call(item.id);
                    return;
                  }
                  final snapshot = List<MediaItem>.of(items);
                  await Navigator.of(context, rootNavigator: true).push(
                    MaterialPageRoute<void>(
                      builder: (_) => MediaViewerScreen(
                        initialItems: snapshot,
                        initialIndex: index,
                        initialPreview: preview,
                      ),
                    ),
                  );
                  if (mounted && _active == true && !_loading) {
                    await _load(refresh: true);
                  }
                },
              );
              if (widget.filter.collection != SmartCollection.largest) {
                return tile;
              }
              final bytes = item.sizeBytes;
              final label = bytes < 1048576
                  ? '${(bytes / 1024).ceil()} KiB'
                  : '${(bytes / 1048576).toStringAsFixed(1)} MiB';
              return Stack(
                fit: StackFit.expand,
                children: [
                  tile,
                  Positioned(
                    left: 4,
                    bottom: 4,
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: Colors.black.withValues(alpha: .72),
                          borderRadius: BorderRadius.circular(6),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 5,
                            vertical: 2,
                          ),
                          child: Text(
                            label,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 11,
                            ),
                          ),
                        ),
                      ),
                    ),
                  ),
                ],
              );
            },
          ),
          if (_failed || _loading)
            SliverToBoxAdapter(
              child: Center(
                child: _failed
                    ? TextButton(
                        onPressed: () => _load(refresh: true),
                        child: const Text('Retry loading'),
                      )
                    : const LinearProgressIndicator(),
              ),
            ),
        ],
      ),
    );
  }
}
