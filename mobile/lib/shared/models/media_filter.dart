enum MediaLibraryView { library, favorites, archive, trash, album }

enum SmartCollection { screenshots, downloads, recentlyAdded, largest }

enum MediaSortOrder { newest, oldest }

class MediaFilter {
  const MediaFilter({
    this.view = MediaLibraryView.library,
    this.albumId,
    this.collection,
    this.cell,
    this.manualPersonId,
    this.localMonth,
    this.minBytes,
    this.folder,
    this.before,
    this.unscannedOnly = false,
    this.search,
    this.dateFrom,
    this.dateTo,
    this.mediaType,
    this.hasFaces,
    this.hasLocation,
    this.camera,
    this.personId,
    this.tagId,
    this.place,
    this.favorite,
    this.sort = MediaSortOrder.newest,
  });

  final MediaLibraryView view;
  final String? albumId;
  final SmartCollection? collection;
  final PlaceCell? cell;
  final String? manualPersonId;
  final String? localMonth;
  final int? minBytes;
  final String? folder;
  final String? before;
  final bool unscannedOnly;
  final String? search;
  final String? dateFrom;
  final String? dateTo;
  final String? mediaType; // 'photo' | 'video'
  final bool? hasFaces;
  final bool? hasLocation;
  final String? camera;
  final String? personId;
  final String? tagId;
  final String? place;
  final bool? favorite;
  final MediaSortOrder sort;
}

class MediaPageResult<T> {
  const MediaPageResult({required this.items, required this.nextCursor});

  final List<T> items;
  final String? nextCursor;
}

/// The same grid definition is used for map counts and drill-down queries.
class PlaceCell {
  const PlaceCell(this.columns, this.x, this.y);
  final int columns;
  final int x;
  final int y;

  static const valid =
      'm.latitude BETWEEN -90 AND 90 AND m.longitude BETWEEN -180 AND 180 AND (m.latitude <> 0 OR m.longitude <> 0)';
  static String column(int n) =>
      'min(${n - 1}, CAST((m.longitude + 180.0) * $n / 360.0 AS INTEGER))';
  static String row(int n) =>
      'min(${n ~/ 2 - 1}, CAST((90.0 - m.latitude) * $n / 360.0 AS INTEGER))';
}
