enum MediaLibraryView { library, favorites, archive, trash, album }

enum SmartCollection { screenshots, downloads, recentlyAdded }

enum MediaSortOrder { newest, oldest }

class MediaFilter {
  const MediaFilter({
    this.view = MediaLibraryView.library,
    this.albumId,
    this.collection,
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
