enum MediaLibraryView { library, favorites, archive, trash, album }

enum MediaSortOrder { newest, oldest }

class MediaFilter {
  const MediaFilter({
    this.view = MediaLibraryView.library,
    this.albumId,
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
