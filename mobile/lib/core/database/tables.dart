import 'package:drift/drift.dart';

class AppSettings extends Table {
  TextColumn get clientId => text().withDefault(const Constant('owner'))();
  TextColumn get key => text()();
  TextColumn get value => text().nullable()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column<Object>> get primaryKey => {clientId, key};
}

class TelegramConnections extends Table {
  TextColumn get clientId => text().withDefault(const Constant('owner'))();
  TextColumn get encryptedSession => text()();
  IntColumn get telegramUserId => integer()();
  TextColumn get displayName => text()();
  TextColumn get username => text().nullable()();
  TextColumn get connectedAt => text()();

  @override
  Set<Column<Object>> get primaryKey => {clientId};
}

class MediaItems extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text().withDefault(const Constant('owner'))();
  TextColumn get originalName => text()();
  TextColumn get mediaType => text()(); // 'photo' | 'video'
  TextColumn get mimeType => text()();
  IntColumn get sizeBytes => integer()();
  TextColumn get captureTime => text()();
  TextColumn get captureSource => text()();
  IntColumn get width => integer().nullable()();
  IntColumn get height => integer().nullable()();
  RealColumn get duration => real().nullable()();
  TextColumn get localPath => text()();
  TextColumn get checksum => text().nullable()();
  IntColumn get telegramMessageId => integer().nullable()();
  TextColumn get uploadStatus => text()();
  TextColumn get uploadError => text().nullable()();
  IntColumn get uploadAttempts => integer().withDefault(const Constant(0))();
  BoolColumn get isFavorite => boolean().withDefault(const Constant(false))();
  BoolColumn get isArchived => boolean().withDefault(const Constant(false))();
  TextColumn get trashedAt => text().nullable()();
  TextColumn get description => text().withDefault(const Constant(''))();
  TextColumn get folderPath => text().nullable()();
  RealColumn get latitude => real().nullable()();
  RealColumn get longitude => real().nullable()();
  TextColumn get cameraMake => text().nullable()();
  TextColumn get cameraModel => text().nullable()();
  TextColumn get lensModel => text().nullable()();
  TextColumn get fileState => text().withDefault(const Constant('present'))();
  TextColumn get thumbState => text().withDefault(const Constant('pending'))();
  TextColumn get proxyState => text().withDefault(const Constant('pending'))();
  TextColumn get integrityState => text().nullable()();
  TextColumn get integrityCheckedAt => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

class UploadJobs extends Table {
  TextColumn get id => text()();
  TextColumn get mediaId => text().unique().references(
    MediaItems,
    #id,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get status => text()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

class ThumbnailJobs extends Table {
  TextColumn get id => text()();
  TextColumn get mediaId => text().unique().references(
    MediaItems,
    #id,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get status => text().withDefault(const Constant('queued'))();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

class Albums extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text().withDefault(const Constant('owner'))();
  TextColumn get name => text()();
  TextColumn get description => text().withDefault(const Constant(''))();
  TextColumn get originGroup => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {clientId, name},
  ];
}

class AlbumMedia extends Table {
  TextColumn get albumId =>
      text().references(Albums, #id, onDelete: KeyAction.cascade)();
  TextColumn get mediaId =>
      text().references(MediaItems, #id, onDelete: KeyAction.cascade)();
  TextColumn get addedAt => text()();

  @override
  Set<Column<Object>> get primaryKey => {albumId, mediaId};
}

class Tags extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text().withDefault(const Constant('owner'))();
  TextColumn get name => text()();
  TextColumn get createdAt => text()();

  @override
  Set<Column<Object>> get primaryKey => {id};

  @override
  List<Set<Column<Object>>> get uniqueKeys => [
    {clientId, name},
  ];
}

class MediaTags extends Table {
  TextColumn get mediaId =>
      text().references(MediaItems, #id, onDelete: KeyAction.cascade)();
  TextColumn get tagId =>
      text().references(Tags, #id, onDelete: KeyAction.cascade)();
  TextColumn get addedAt => text()();

  @override
  Set<Column<Object>> get primaryKey => {mediaId, tagId};
}

class People extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text().withDefault(const Constant('owner'))();
  TextColumn get name => text().nullable()();
  TextColumn get coverFaceId => text().nullable()();
  IntColumn get faceCount => integer().withDefault(const Constant(0))();
  BoolColumn get isHidden => boolean().withDefault(const Constant(false))();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

class Faces extends Table {
  TextColumn get id => text()();
  TextColumn get clientId => text().withDefault(const Constant('owner'))();
  TextColumn get mediaId =>
      text().references(MediaItems, #id, onDelete: KeyAction.cascade)();
  TextColumn get personId =>
      text().nullable().references(People, #id, onDelete: KeyAction.setNull)();
  RealColumn get bboxX => real()();
  RealColumn get bboxY => real()();
  RealColumn get bboxW => real()();
  RealColumn get bboxH => real()();
  RealColumn get detScore => real()();
  BlobColumn get embedding => blob()();
  IntColumn get embeddingDim => integer()();
  TextColumn get createdAt => text()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

class FaceJobs extends Table {
  TextColumn get id => text()();
  TextColumn get mediaId => text().unique().references(
    MediaItems,
    #id,
    onDelete: KeyAction.cascade,
  )();
  TextColumn get status => text()();
  IntColumn get attempts => integer().withDefault(const Constant(0))();
  TextColumn get lastError => text().nullable()();
  TextColumn get createdAt => text()();
  TextColumn get updatedAt => text()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}
