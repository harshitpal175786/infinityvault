# InfinityVault — Flutter Android Implementation Roadmap

> See the [mobile UX roadmap](MOBILE_UX_ROADMAP.md) for the current implementation order and acceptance tests. The phase numbers below refer to the original migration.

> Sequential 10-phase execution plan aligned with Section 6 of the migration specification.
> Existing React (`frontend/`) and Python (`backend/`) stay completely untouched inside the repository.

---

## Environment Prerequisite Check (Observed in Phase 0)
During Phase 0 audit inside the workspace sandbox:
- **Found:** `adb` (`/opt/homebrew/bin/adb`), Java 17 (`/Library/Java/JavaVirtualMachines/temurin-17.jdk`).
- **Missing / Not accessible in sandbox:** `flutter`, `dart`, Android SDK `emulator` (note `/Users/harshit/development/flutter/bin` is present in `PATH`, so Flutter may be installed outside the sandbox or require installation/workspace access before Phase 1 CLI execution).

---

## Phase-by-Phase Roadmap

### Phase 0 — Repository Audit (CURRENT — COMPLETE)
- Audit Python backend, React frontend, SQLite schema, 57 endpoints, workers, security model.
- Produce `ANDROID_FLUTTER_ARCHITECTURE.md`, `FEATURE_MIGRATION_MAP.md`, `DATABASE_MIGRATION.md`, `IMPLEMENTATION_ROADMAP.md`, `TESTING_STRATEGY.md`, `PROJECT_STATUS.md`.

### Phase 1 — Flutter Foundation
- Run `flutter create` in `mobile/` (Android target `minSdk 26`, `compileSdk 35`, Kotlin).
- Configure Material 3 Light & Dark theme (porting `frontend/src/styles/tokens.css` palette & spacing).
- Set up `GoRouter` navigation shell (Photos, Albums, Explore, People, Settings + sub-routes for Utilities, Telegram, Trash, Archive, Favorites).
- Set up Riverpod (`flutter_riverpod`), `AppDatabase` (Drift initialization), `SecureVault` (`flutter_secure_storage`), `AppLogger`, and global `ErrorBoundary` / error handling.
- Implement Splash, Onboarding, Dashboard shell, Empty Gallery state, Settings skeleton.
- **Gate:** `dart format`, `flutter analyze`, widget/navigation/DB init tests, `flutter build apk --debug`.

### Phase 2 — Local Backend & Database
- Implement full 12-table Drift schema, indexes, DAOs, and migrations (`DATABASE_MIGRATION.md`).
- Implement `StoragePaths` (relative paths + `file_reconciler.dart`).
- Implement core Dart services: `MediaRepository`, `AlbumRepository`, `TagRepository`, `SettingsRepository`, `ExifService`, `HashUtils` (streaming SHA-256), `ThumbnailService` (serial Isolate queue).
- **Gate:** Drift CRUD, transaction, migration, duplicate SHA-256, and invalid-input unit tests.

### Phase 3 — Media Import & Gallery
- Integrate Android Photo Picker (`image_picker` / `file_picker` multi-select) and optional device media permissions (`READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`).
- Full import pipeline: EXIF capture time/GPS/camera extraction → SHA-256 dedup → relative file copy → thumbnail job enqueue → UI reactive stream update.
- Implement Timeline gallery grouped by capture date, sticky date headers, blur-up 32px → 400px WebP tiles, newest/oldest sort, infinite-scroll keyset cursor pagination.
- **Gate:** Single/multi photo, video, large file, invalid file, duplicate, permission denial, and persistence-across-restart tests.

### Phase 4 — Media Viewer & Organization Actions
- Fullscreen `MediaViewerScreen`: swipe navigation, pinch-to-zoom & pan (`InteractiveViewer` / custom controller), EXIF & file metadata bottom sheet, edit capture time/folder/description.
- Favourite, Archive, Trash (soft delete), Restore from Trash, Permanent Delete (local + Telegram).
- Multi-selection mode with bottom action bar (Batch Favourite, Archive, Trash, Add to Album, Add Tag).
- **Gate:** Viewer gestures, video playback, multi-select, trash/restore, and memory/large-image tests.

### Phase 5 — Albums, Tags & Search
- `AlbumsScreen` & `AlbumDetailScreen`: create, rename, delete, cover photo, add/remove media.
- `Tags` management + batch tagging.
- `SearchScreen` & Filter sheet: text search (name, description, folder) + date range, media type, has-faces, person, tag, place, favourites, has-location, camera, sort order.
- **Gate:** Combined filter queries, search accuracy, large-dataset pagination, and album/tag integrity tests.

### Phase 6 — Telegram Integration (High-Risk / Spike First)
- **Step 6.0 Technical Spike:** Validate TDLib (`libtdjson.so` FFI/JNI) build on Android ABIs (`arm64-v8a`, `x86_64`) and test real `my.telegram.org` `api_id`/`api_hash` login flow.
- Implement phone, OTP code, and 2FA password auth; store encrypted credentials/session securely; disconnect flow.
- Implement serial `TelegramUploadWorker` + Android `Workmanager` background upload/retry queue + `telegram-cache/` on-demand download + 25-change auto metadata backup.
- **Gate:** Real Telegram auth, invalid OTP, 2FA, upload progress, network interruption retry, duplicate prevention, integrity check, and metadata recovery verified against a real Telegram account.

### Phase 7 — Video Processing
- Kotlin `MethodChannel` for `MediaMetadataRetriever` video frame thumbnails (1s offset).
- Kotlin `MethodChannel`/`EventChannel` wrapping Jetpack **Media3 Transformer** (`720p` H.264/AAC MP4 faststart proxy) in serial worker.
- `video_player` integration with Preview / Original toggle, seek bar, and automatic fallback to original if proxy unavailable.
- **Gate:** MP4/MOV/MKV formats, large video, corrupted video error handling, interrupted job recovery, and seeking tests.

### Phase 8 — Explore & Optional Face Recognition
- Implement Explore hub: Memories ("On this day"), Recently Added, Offline Equirectangular Clustered Map (`CustomPainter`), Areas, Tags, People, Duplicates resolver (reversible trash extras).
- Implement optional local Face Service: `google_mlkit_face_detection` + TFLite MobileFaceNet embedding + Dart `Isolate` greedy cosine clustering (`0.5`) + cached 160x160 padded face crops.
- `PeopleScreen` & `PersonDetailScreen`: scan library, rename, merge, hide/unhide, delete cluster.
- **Gate:** Offline map clustering, memories/duplicates accuracy, face detect/cluster/merge/hide tests.

### Phase 9 — Backup, Recovery & Utilities
- `UtilitiesScreen`: Integrity check dashboard & broken media re-upload, Metadata backup trigger & status, Saved Messages scan (detects metadata JSON, InfinityVault captions, AND unmarked Saved Messages media) + idempotent Apply Restore.
- Largest files report, Location coverage gaps, EXIF Geo & Camera backfill, Thumbnail & Video proxy backfill, Cache viewer & selective cache clearing (`telegram-cache/`, `thumbnails/`, `video_proxies/`).
- **Gate:** End-to-end wipe-DB → Restore from Saved Messages verification test.

### Phase 10 — Optimization & Release
- Full regression suite, DB migration upgrade tests, offline & airplane-mode resilience, `WorkManager` background verification, security & secret-redaction audit, Android Profiler memory/battery check.
- Build debug APK, release APK, and Android App Bundle (`AAB`).
- Write final build/install docs & QA verification report.

---

## Planned Dependencies (To Be Version-Verified in Phase 1 `pubspec.yaml`)
- State & Routing: `flutter_riverpod`, `go_router`
- Database: `drift`, `sqlite3_flutter_libs`, `drift_dev`, `build_runner`
- Storage & Security: `path_provider`, `flutter_secure_storage`, `crypto` (SHA-256)
- Media & EXIF: `image_picker`, `file_picker`, `video_player`, `flutter_image_compress`, `image`, `exif`
- Background & Permissions: `workmanager`, `permission_handler`, `connectivity_plus`
- Telegram (Phase 6): TDLib FFI/JNI binding (verified in Phase 6.0 spike)
- Video Transcode (Phase 7): Android Jetpack `androidx.media3:media3-transformer` (native Gradle dep)
- Optional Faces (Phase 8): `google_mlkit_face_detection`, `tflite_flutter`
- Testing: `flutter_test`, `integration_test`, `mocktail`
