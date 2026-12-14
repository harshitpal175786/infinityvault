# InfinityVault — Feature & Endpoint Migration Map

> Maps every existing FastAPI route (57 total in `backend/app/main.py`) and React UI workflow (`frontend/src/*`) to the embedded Flutter Dart architecture.

---

## 1. HTTP Route → Embedded Dart Mapping (All 57 Endpoints)

### Health & Auth (3 routes)
| # | Existing Route | Existing Behavior | DB / State | Dart Service / Repository | UI Integration | Tests Required |
|---|---|---|---|---|---|---|
| 1 | `GET /health` | Liveness probe | None | **Removed** (in-process) — replaced by app startup health diagnostics | Splash / Settings diagnostics | Startup init test |
| 2 | `GET /api/health` | Same as above | None | **Removed** | Settings status card | Startup init test |
| 3 | `GET /api/auth/status` | Checks `INFINITYVAULT_ACCESS_TOKEN` | Env file | Replaced by `SecureVault.hasAppLock()` (optional local biometric/PIN lock) | Onboarding / Settings | SecureVault unit tests |

### Telegram Connection (4 routes)
| # | Existing Route | Existing Behavior | DB / State | Dart Service / Repository | UI Integration | Tests Required |
|---|---|---|---|---|---|---|
| 4 | `GET /api/telegram/status` | Returns `{configured, connected, display_name, username}` | `telegram_connections` | `TelegramRepository.watchStatus()` + `SecureVault.hasApiCredentials()` | Sidebar/Nav badge, Settings, Telegram Sheet | Repository stream + mock TDLib tests |
| 5 | `POST /api/telegram/auth/start` | Normalizes E.164 phone, calls `send_code_request` | `PendingLogin` in memory | `TelegramAuthService.requestCode(phone)` | Telegram Connect wizard (Step 1) | Phone validation + auth state transition tests |
| 6 | `POST /api/telegram/auth/verify` | Verifies OTP code & optional 2FA password, encrypts `StringSession`, re-queues pending uploads | `telegram_connections`, `upload_jobs` | `TelegramAuthService.verifyCode(code, password)` | Telegram Connect wizard (Step 2 & 2FA) | Invalid OTP, 2FA required, success + queue resume tests |
| 7 | `POST /api/telegram/disconnect` | Disconnects client & deletes connection row | `telegram_connections` | `TelegramAuthService.disconnect()` | Settings / Telegram modal | Disconnect clears session & stops uploads test |

### Media CRUD, Upload & Streaming (11 routes)
| # | Existing Route | Existing Behavior | DB / State | Dart Service / Repository | UI Integration | Tests Required |
|---|---|---|---|---|---|---|
| 8 | `GET /api/media` | Filterable list or cursor-paginated `{items, next_cursor}` across `library/favorites/archive/trash/album` with 13 filters + `newest/oldest` sort | `media_items`, `album_media`, `media_tags`, `faces` | `MediaRepository.watchMediaPage(...)` / `listMediaPage(...)` | Timeline Gallery, Favorites, Archive, Trash, Album detail, Search | Keyset cursor pagination, all filter combinations, sort tests |
| 9 | `POST /api/media` | Saves file to `uploads/`, computes SHA-256, checks duplicate, inserts `media_items`, queues thumbnail + upload + face(photo) / proxy(video) | `media_items`, `upload_jobs`, `thumbnail_jobs`, `face_jobs` | `MediaImportService.importFiles(files)` | Photo Picker / Share Intent / Import button | Duplicate dedup, EXIF extraction, job enqueue tests |
| 10 | `PATCH /api/media/{id}` | Updates `is_favorite`, `is_archived`, `trashed_at`, `description`, `capture_time`, `folder_path`; increments backup change counter | `media_items`, `app_settings` | `MediaRepository.updateMedia(id, patch)` | Viewer actions, Edit Metadata sheet, Multi-select bar | Update persistence + change-counter increment tests |
| 11 | `DELETE /api/media/{id}` | Permanently deletes Telegram Saved Message (if `telegram_message_id` set) + DB row + local `uploads/` & `telegram-cache/` files | `media_items` (cascade) | `MediaService.permanentlyDelete(ids)` | Trash view → Delete forever | Telegram delete failure blocks DB delete (409 parity) + file cleanup tests |
| 12 | `GET /api/media/{id}/thumbnail` | Serves 400px `_thumb.webp` or falls back to local original + queues thumbnail | `media_items`, `thumbnail_jobs` | `ThumbnailService.resolveThumbnailFile(id)` | `MediaTile` in grid | Fallback-to-original & auto-enqueue tests |
| 13 | `GET /api/media/{id}/micro-thumbnail` | Serves 32px blurred `_micro.webp` | Disk `thumbnails/` | `ThumbnailService.resolveMicroFile(id)` | `MediaTile` blur-up placeholder | Missing micro handling test |
| 14 | `GET /api/media/{id}/content` | Serves local original file | `media_items.local_path` | `StoragePaths.resolveLocal(media.localPath)` | Viewer image / local video playback | Missing local file fallback test |
| 15 | `GET /api/media/{id}/proxy` | Streams 720p H.264 MP4 proxy with range support; self-heals missing proxy file if `file_state == present` | `media_items.proxy_state` | `VideoProxyService.resolvePlayableProxy(id)` | Video player ("Playing preview") | Self-heal re-enqueue test |
| 16 | `GET /api/media/{id}/telegram-content` | Downloads original on-demand to `telegram-cache/` (with per-media lock & `.part` atomic rename) and serves it | `media_items`, `telegram-cache/` | `TelegramMediaCache.getOrDownload(id)` | Viewer "Playing original" / remote photo load | Atomic `.part` download + concurrent lock test |
| 17 | `GET /api/media/{id}/telegram-download` | Same download path with attachment disposition | `telegram-cache/` | `TelegramMediaCache.exportToDownloads(id)` | Viewer "Save to device" / Share | Android MediaStore / Share sheet export test |
| 18 | `POST /api/media/{id}/retry` | Resets failed upload/media status and re-enqueues upload, thumbnail, and face/proxy job | `media_items`, `upload_jobs` | `MediaService.retryProcessing(id)` | Failed tile retry button / Viewer status | Retry resets attempts & re-queues all jobs test |

### Thumbnails & Video Proxies (4 routes)
| # | Existing Route | Existing Behavior | DB / State | Dart Service / Repository | UI Integration | Tests Required |
|---|---|---|---|---|---|---|
| 19 | `POST /api/thumbnails/backfill` | Queues all media missing thumbnails | `thumbnail_jobs` | `ThumbnailRepository.enqueueAllMissing()` | Utilities → Thumbnails | Backfill count test |
| 20 | `GET /api/thumbnails/status` | Returns capability + queued/running/ready/failed counts | `thumbnail_jobs`, `media_items` | `ThumbnailRepository.watchStats()` | Utilities / Settings | Status stream test |
| 21 | `POST /api/videos/proxies` | Queues 720p proxy for all videos lacking one | `media_items.proxy_state` | `VideoProxyService.enqueueAllMissing()` | Utilities → Video previews | Enqueue filter test |
| 22 | `GET /api/videos/status` | Returns encoder availability + proxy counts | `media_items` | `VideoProxyService.watchStatus()` | Utilities → Video previews | Status summary test |

### Albums & Tags (9 routes)
| # | Existing Route | Existing Behavior | DB / State | Dart Service / Repository | UI Integration | Tests Required |
|---|---|---|---|---|---|---|
| 23 | `GET /api/albums` | Lists albums with `media_count` and newest `cover_media_id` | `albums`, `album_media` | `AlbumRepository.watchAlbums()` | Albums tab | Cover selection & count query tests |
| 24 | `POST /api/albums` | Creates album (case/name unique check) | `albums` | `AlbumRepository.createAlbum(name, desc)` | Albums tab / Add-to-album modal | Duplicate album name error test |
| 25 | `PATCH /api/albums/{id}` | Renames or edits album description | `albums` | `AlbumRepository.updateAlbum(id, name, desc)` | Albums tab menu | Unique rename conflict test |
| 26 | `DELETE /api/albums/{id}` | Deletes album (keeps media items) | `albums`, `album_media` | `AlbumRepository.deleteAlbum(id)` | Albums tab menu | Media preserved after album delete test |
| 27 | `POST /api/albums/{id}/media` | Batch-adds media IDs to album | `album_media` | `AlbumRepository.addMedia(albumId, mediaIds)` | Multi-select → Add to album | Idempotent batch insert test |
| 28 | `DELETE /api/albums/{id}/media` | Batch-removes media IDs from album | `album_media` | `AlbumRepository.removeMedia(albumId, mediaIds)` | Album view → Remove from album | Removal preserves media row test |
| 29 | `GET /api/tags` | Lists tags with usage counts | `tags`, `media_tags` | `TagRepository.watchTags()` | Filter sheet, Tag modal | Count accuracy test |
| 30 | `POST /api/tags` | Creates tag (or returns existing) | `tags` | `TagRepository.createOrGetTag(name)` | Tag modal | Normalization & uniqueness test |
| 31 | `POST /api/tags/{id}/media` | Batch-applies tag to media | `media_tags` | `TagRepository.addTagToMedia(tagId, mediaIds)` | Multi-select → Add tag | Batch insert + backup change count test |

### Faces & People (8 routes)
| # | Existing Route | Existing Behavior | DB / State | Dart Service / Repository | UI Integration | Tests Required |
|---|---|---|---|---|---|---|
| 32 | `GET /api/faces/status` | ML availability, model name, threshold, job counts | `face_jobs` | `FaceRepository.watchStatus()` | People page header | Status stream test |
| 33 | `POST /api/faces/scan` | Enqueues all unscanned photos | `face_jobs` | `FaceDetectionService.enqueueAllUnscanned()` | People → Scan library | Enqueue excludes videos & already-scanned test |
| 34 | `POST /api/faces/cluster` | Cosine clustering of unassigned faces into `people` | `faces`, `people` | `FaceClusteringService.clusterUnassigned()` | Auto after scan + manual button | Cosine threshold & centroid test |
| 35 | `GET /api/people` | Lists people ordered by `face_count DESC` | `people` | `PeopleRepository.watchPeople(includeHidden)` | People grid | Hidden filter & sort test |
| 36 | `GET /api/people/{id}/media` | Lists photos containing a person | `faces`, `media_items` | `PeopleRepository.watchPersonMedia(personId)` | Person detail gallery | Query join test |
| 37 | `PATCH /api/people/{id}` | Rename person and/or toggle `is_hidden` | `people` | `PeopleRepository.updatePerson(id, name, hidden)` | Person detail header | Rename & hide state tests |
| 38 | `DELETE /api/people/{id}` | Removes person cluster (`SET NULL` on `faces.person_id`; keeps photos) | `people`, `faces` | `PeopleRepository.deletePerson(id)` | Person detail → Remove | Photos & faces preserved test |
| 39 | `POST /api/people/merge` | Moves faces from `source_id` to `target_id` and updates `face_count` | `people`, `faces` | `PeopleRepository.mergePeople(sourceId, targetId)` | People → Merge flow | Face count recompute & self-merge guard test |
| 40 | `GET /api/faces/{id}/thumbnail` | Crops 160x160 padded (`0.28 * max(w,h)`) face square from original | `faces`, `media_items` | `FaceCropService.getOrBuildFaceCrop(faceId)` (cached on disk!) | People avatar circles | Crop bounds clamping & disk cache test |

### Explore, Geo, Cameras, Duplicates & Memories (10 routes)
| # | Existing Route | Existing Behavior | DB / State | Dart Service / Repository | UI Integration | Tests Required |
|---|---|---|---|---|---|---|
| 41 | `POST /api/geo/backfill` | Reads GPS from local originals missing lat/lon | `media_items` | `MetadataBackfillService.backfillGeo(limit)` | Explore → Find locations | Excludes `0,0` coordinates test |
| 42 | `GET /api/geo/points` | All geotagged photos (lat, lon, thumb flag) | `media_items` | `ExploreRepository.watchGeoPoints()` | Explore → Places map | Equirectangular clustering test |
| 43 | `POST /api/cameras/backfill` | Reads EXIF make/model/lens on local originals | `media_items` | `MetadataBackfillService.backfillCameras(limit)` | Explore → Find cameras | NUL/whitespace trim test |
| 44 | `GET /api/cameras` | Distinct cameras sorted by count | `media_items` | `ExploreRepository.watchCameras()` | Filter sheet Camera dropdown | Distinct aggregation test |
| 45 | `GET /api/explore/places` | Coordinate-bucketed photo areas | `media_items` | `ExploreRepository.watchPlaceGroups()` | Explore → Areas | Bucket rounding test |
| 46 | `GET /api/explore/tags` | Tag summary cards | `tags`, `media_tags` | `ExploreRepository.watchTagGroups()` | Explore → Tags | Aggregation test |
| 47 | `GET /api/explore/people` | People summary cards | `people` | `ExploreRepository.watchPersonGroups()` | Explore → People | Excludes hidden people test |
| 48 | `GET /api/duplicates` | Media sharing SHA-256 `checksum` | `media_items` | `ExploreRepository.watchDuplicateGroups()` | Explore → Duplicates | Grouping accuracy test |
| 49 | `POST /api/duplicates/resolve` | Trashes duplicates for checksum, keeping oldest | `media_items` | `MediaRepository.trashDuplicateExtras(checksum)` | Explore → Duplicates → Resolve | Oldest kept, extras trashed (reversible) test |
| 50 | `GET /api/memories` | Photos from same month/day in earlier years | `media_items` | `ExploreRepository.watchMemories(month, day)` | Explore → Memories | Year exclusion & leap-day edge test |
| 51 | `GET /api/recently-added` | Newest by `created_at` (not `capture_time`) | `media_items` | `ExploreRepository.watchRecentlyAdded(limit)` | Explore → Recently added | Ordering test |

### Integrity, Backup, Restore & Utilities (6 routes)
| # | Existing Route | Existing Behavior | DB / State | Dart Service / Repository | UI Integration | Tests Required |
|---|---|---|---|---|---|---|
| 52 | `POST /api/integrity/check` | Batch-verifies `telegram_message_id`s in Saved Messages (`batch=100`) | `media_items.integrity_state` | `IntegrityService.runCheck(limit)` | Utilities → Integrity | Missing message marks `missing` test |
| 53 | `GET /api/integrity/status` | Summary `{ok, missing, unchecked, total}` | `media_items` | `IntegrityService.watchSummary()` | Utilities & Settings | Count accuracy test |
| 54 | `GET /api/integrity/broken` | Lists items with `integrity_state == 'missing'` | `media_items` | `IntegrityService.watchBrokenMedia()` | Utilities → Broken items + re-upload | Re-upload recovery test |
| 55 | `GET /api/backup/status` | `changes_since_backup`, `last_backup_at`, `due` (>= 25) | `app_settings` | `BackupRestoreService.watchBackupState()` | Utilities & Settings | Change counter threshold (>= 25) test |
| 56 | `POST /api/backup/metadata` | Exports JSON snapshot & uploads to Saved Messages | `app_settings`, all index tables | `BackupRestoreService.backupMetadata()` | Utilities → Back up now | JSON schema parity + counter reset test |
| 57 | `GET /api/restore/scan` | Scans Saved Messages (`limit` msgs) for metadata JSON + InfinityVault captions + unmarked Telegram photos/videos | None (read-only) | `BackupRestoreService.scanSavedMessages(limit)` | Utilities → Restore scan | Caption parse + unmarked media + metadata JSON detection test |
| 58* | `POST /api/restore/apply` | Imports metadata JSON + idempotently inserts restored media (`telegram_message_id`) + queues thumbnails | `media_items`, `albums`, `tags`, `thumbnail_jobs` | `BackupRestoreService.applyRestore(limit)` | Utilities → Apply restore | Idempotent re-run & full DB-wipe recovery test |
| 59* | `GET /api/utilities/large-files` | Top N largest files + library `total_bytes` | `media_items` | `UtilitiesRepository.watchLargeFiles(limit)` | Utilities → Storage | Sum & limit test |
| 60* | `GET /api/utilities/location-gaps` | Counts of photos with vs without GPS | `media_items` | `UtilitiesRepository.watchLocationGaps()` | Utilities → Location gaps | Percentage & counts test |

*(Note: `backend/app/main.py` defines 57 `/api/*` + `/health` decorators, counting `/health` + `/api/health` as 1 logical health endpoint; all routes found in `main.py` are accounted for above.)*

---

## 2. React Frontend Components → Flutter Screen & Widget Map

| React Module | Flutter Equivalent | Key Behavior Preserved |
|---|---|---|
| `App.tsx` (1,210 lines) | `DashboardShell` + `GalleryScreen` + `SelectionController` | Timeline grouped by day, infinite scroll, selection mode, batch fav/archive/trash/album/tag, drag/import sheet |
| `Sidebar.tsx` | `NavigationBar` (phone) / `NavigationRail` (tablet) + Drawer | Views: Photos, Albums, Favorites, Archive, Trash, Explore, People, Utilities, Settings + Photos/Videos filter chips |
| `MediaViews.tsx` + `ViewerInfo.tsx` | `MediaGrid`, `MediaTile`, `MediaViewerScreen`, `ViewerInfoSheet`, `EditMetadataSheet` | 32px blur-up → 400px thumb, zoom/pan, video preview/original switch, EXIF/camera/GPS display, edit fields |
| `AlbumsPage.tsx` | `AlbumsScreen` + `AlbumDetailScreen` | Cover thumbnails, create/rename/delete, remove items without deleting media |
| `PeoplePage.tsx` | `PeopleScreen` + `PersonDetailScreen` | Face crop avatars, rename, merge picker, hide/unhide toggle, remove cluster with confirmation |
| `ExplorePage.tsx` | `ExploreScreen` + `PlacesMapView` + `DuplicatesScreen` | Memories, Recently Added, offline equirectangular clustered map, Areas, Tags, People, Duplicates resolver |
| `UtilitiesPage.tsx` | `UtilitiesScreen` | Integrity check, Metadata backup, Restore scan/apply, Video proxy status/build, Large files, Location gaps, Cache clear |
| `SettingsPage.tsx` | `SettingsScreen` | Theme mode (System/Light/Dark), Telegram connection status, Backup status, Integrity summary, Storage & Cache manager |
| `TokenGate.tsx` | **Removed** (local app; replaced by Onboarding + optional Biometric/PIN lock + Telegram Connect wizard) | No HTTP access token prompt needed |
| `usePolling.ts` | **Replaced by Drift reactive `Stream`s** | Zero polling timers; UI updates immediately when background workers commit to SQLite |
