# InfinityVault — Flutter Android Migration Status

> See the [mobile UX roadmap](MOBILE_UX_ROADMAP.md) for the current implementation order and acceptance tests. The phase numbers below refer to the original migration.

> Living tracker for all phases (Sections 6, 7, 8).
> Status values: `NOT STARTED` | `IN PROGRESS` | `IMPLEMENTED` | `TESTING` | `PASSED` | `BLOCKED`

---

## UX 8 · Android verification and optimization · 2026-12-15

**In progress.** Started from [the UX 7 checkpoint](https://github.com/harshitpal175786/infinityvault/commit/6f55af2). Strict analysis, 76 unit and widget tests and all six device tests across five suites passed on the A015 with Android 16. Device checks used the isolated QA package. A 20-open synthetic profile measured median times of 19 ms for the first image and 44 ms for the screen-sized image. The [QA report](PHASE_8_QA.md) records measurements, packaging and rollout limitations. The [Android backlog](ANDROID_TEST_BACKLOG.md) tracks checks beyond the automated suites.

The video range channel now validates native arguments. Gallery queries seek directly to a date and ID. Refreshes preserve deep scroll windows, month jumps reuse summaries, and selection changes share one transaction. Startup checks only the file fields in small pages. The debug APK, 58.5 MB ARM64 split APK and 108.5 MB App Bundle built. The release artifacts remain unsigned. The TDLib native library still needs 16 KiB device verification. Release signing uses an external configuration. Earlier phase entries describe their original checkpoints.

## UX 7 · Offline Places and manual organization · 2026-12-15

**Implemented, unverified.** Built on [the UX 6 checkpoint](https://github.com/harshitpal175786/infinityvault/commit/1c4c530). No new AI model, map service or location permission. The bundled [Natural Earth overview](assets/map/README.md) uses existing GPS metadata. It has approximate city labels and no street detail. Manual people links are included in Telegram metadata snapshots. Older snapshots have no manual links. Existing historical face records are preserved.

Collections adds Places, People, Cameras, date-based Trip suggestions and Large files. Monthly highlights extend Memories. Trip albums require a user save. See the [roadmap](MOBILE_UX_ROADMAP.md) for grouping rules. Added database regression cases. Only formatting was run. Analysis, builds, tests and installation remain deferred in the [combined Android backlog](ANDROID_TEST_BACKLOG.md).

## UX 6 · Backup and storage · 2026-12-15

**Implemented, unverified.** The [UX 5 checkpoint](https://github.com/harshitpal175786/infinityvault/commit/9062a9f) was confirmed on GitHub. Device folders in Collections show indexed media. The Explore hub, duplicate review, batch screenshot OCR and paginated search still need Android verification.

- Profile → Backup status shows the live queue, Telegram connection, folder settings and last completed scan. The Android data sync foreground service runs during user-started batches with the existing Dart upload worker. WorkManager continues scheduled discovery. Pause persists across sessions and stops further uploads at file boundaries. The service depends on the app engine and stops when the task is removed. Check interruption recovery separately.
- Utilities & Diagnostics reports cache sizes, offers category-specific clearing, and links to integrity checks, metadata backup and restore. TDLib storage is separate and read-only in this screen. The existing 500 MiB limit applies to downloaded originals only. Thumbnail format remains JPEG pending the WebP comparison.
- Free Up Device Space reviews up to 500 records per batch. Removal requires a matching Saved Messages document and vault caption, same connected account, fresh TDLib download, matching SHA-256 and size, and a final local file and database check. Only the new verification download is released through TDLib's cache API. Existing cached files, unavailable proofs and unmatched legacy captions can cause the operation to skip a copy. Large batches can use substantial bandwidth.
- Only Dart formatting was run. No static analysis, build, tests, live Telegram requests, real cleanup or installation were performed. See the [combined UX 3–6 backlog](ANDROID_TEST_BACKLOG.md). Keep cleanup off personal data until the isolated checks pass.

## UX 5 · Collections and search · 2026-12-15

**Implemented, unverified.** This follows the [UX 4 checkpoint](https://github.com/harshitpal175786/infinityvault/commit/46ca8f9). No analysis, builds, tests or device installation were run for UX 5. The [combined UX 3–5 backlog](ANDROID_TEST_BACKLOG.md) records the required checks.

- Collections links to indexed device folders, videos, screenshots and downloads. Explore includes recently added media ordered by import time, tags, swipeable memories and yearly highlights. The folder list only includes indexed media with a known path.
- Duplicate review uses stored SHA-256 metadata and file size. The user chooses the retained item. A transaction checks membership again before moving the other visible records to Trash. This action does not permanently remove files or reclaim storage.
- Search, albums and collections use cursor pagination. OCR and metadata matches share the same SQL predicates. The regular library excludes locked, archived and trashed items before pagination and aggregation.
- Search can scan local screenshot originals with the existing Latin text recognizer. Cancel stops after the active recognition call. Completed rows, including empty results, persist for resume. Missing or unreadable originals remain eligible on a later run.

## UX 4 · Video startup and seeking · 2026-12-15

**In progress, unverified.** Android can request ranges of up to 1 MiB through a private content provider backed by TDLib. The slider seeks on release. A range already requested may still finish. If the preview or progressive source fails, the player attempts the original, which can download the entire video over the current network.

Users can request a local 720p MP4 preview from an available original. The Media3 queue processes one export at a time. Quality changes attempt to retain the playback position, volume and play state. Preview generation is optional to limit storage use.

Analysis, builds, tests and installation for this change are deferred. See the [Android test backlog](ANDROID_TEST_BACKLOG.md) for the remaining UX 3 and UX 4 checks. Progressive startup, seek latency and preview compatibility remain unconfirmed.

## UX 3 · Photo opening and editing · 2026-12-15

The viewer reuses the tapped tile image, decodes the original to the display size and requests native resolution on zoom. The first selection starts immediately. Subsequent pages wait for scrolling to end and 120 ms of stability. Offline and failed downloads retain the preview and offer Retry.

After the first sharp frame and 450 ms of inactivity, Android may fetch one adjacent photo on each side, serially, on validated unmetered Wi-Fi or Ethernet. This warms the disk cache. Unknown sizes, photos over 32 MiB, videos and trashed items are skipped. Tapping a prefetch promotes the shared transfer. Already-started transfers can finish in the cache. Viewer and editor references protect files from eviction.

The editor requests the original when necessary, applies orientation and the preview color adjustment to the full image and imports a separate JPEG. The original remains untouched. Local testing covered original SHA-256 after cancellation and saving, crop dimensions, rotation, flipping, brightness, contrast, transfer priority, retry, upper-case extensions, paging, stale completions and cache protection.

**Local checks passed.** Formatting, strict analysis, all 64 unit and widget tests and the ARM64 debug build passed. The isolated QA APK installed on RMX1921. ADB disconnected before usable timing results came back. The regular app update, Android viewer checks and live Telegram verification remain pending.

For the profile run use `tool/photo_profile.dart` as the entry point in a separate Android QA package. The fixture uses a 3000 × 2000 JPEG, a prepared preview, 20 viewer opens and a simulated 100 ms transfer. The log records time from navigation to the first rendered image and screen-sized image, plus checksum and neighbor policy checks. These timings exclude physical touch latency and live Telegram traffic.

## UX 2 · Right-edge date scrubber · 2026-12-15

The handle now tracks small scrolls, retains the finger's grab point and stays at the chosen date after a jump. The handle and date label update independently of the gallery. Loaded grid previews move at most once per display frame. For dates outside the loaded page, the label previews the month and releasing loads that month. Cancellation restores the previous position.

Both profile samples on RMX1921 used four alternating full-track drags of 72 moves spaced 16 ms apart in the isolated 10,000-row gallery. The date pill appeared on all four drags in each run. These samples include settling after release and exclude startup.

| Scrubber | Build or raster over 16.67 ms | 95th percentile build time |
|---|---|---|
| Before | 149 / 293 (50.9%) | 28.95 ms |
| Updated | 9 / 296 (3.0%) | 6.24 ms |

Strict analysis and all 60 local tests passed. The updated tests check small movements, reversals, cancellation, release position and that dragging through unloaded dates leaves the grid unchanged until release. This scripted profile comparison measures a synthetic gallery. It does not measure Telegram network latency or predict every gesture on a personal library.

## UX 2 · Android startup recheck · 2026-12-15

The RMX1921 crash log showed TDLib aborting the process when two threads called `td_receive` concurrently. A Dart singleton only covered one isolate. The receiver now claims a shared registration before polling. WorkManager closes its client and receiver at task completion, yields between uploads when the app opens, and retries if the app already owns the receiver. The polling loop processes shutdown messages and watches for the owning isolate to exit.

The new native probe in `integration_test/support/tdlib_receiver_probe.dart` uses separate Dart isolates and the bundled library to exercise background-first startup, a competing background start and an owner exiting without cleanup. It uses a version query without logging in. The queue test verifies that a second worker can finish the remaining jobs without repeating the first upload. Live transfers and Android's periodic scheduling are separate checks.

Strict analysis and 57 local tests passed. The isolated RMX1921 app passed four cold launches and another after the final startup guard change. The final 10,000-row sample recorded 5 of 826 frames over 16.67 ms and 214.4 MiB PSS. This run also loaded TDLib, so the memory measurement includes the native probe.

The regular debug APK was updated in place with the original install timestamp intact. The launch command timed out while the notification shade had focus. The same process subsequently showed MainActivity in the foreground and TDLib reported `connectionStateReady` without a new crash or a second launch command. Android logged 90 skipped frames during startup. Startup latency needs separate profiling.

## UX 2 · Gallery, selection and memory · 2026-12-14

**Implemented and tested.** Gallery tiles use a 2,048-entry asynchronous thumbnail index with per-item notifications. Pull down to retry failed previews. Offline thumbnails stay on disk. Image decoding follows tile size, the decoded image cache is capped at 64 MiB and 300 entries, and unused originals are evicted when viewer pages close. Hold and drag to select or deselect a range, including across dates. Drag near an edge to scroll.

- Strict analysis and 56 local tests passed. Tests cover drag reversal, edge scrolling, date jumps and return, density anchoring, reverse flings, index invalidation, duplicate requests, offline disk hits, recovery after failed previews and thumbnail deletion.
- Android profile comparison used RMX1921 and a separate verified QA application ID. Each cold launch used the same 10,000-row in-memory fixture with 12 synthetic JPEGs and 300 thumbnails. Each sample includes startup and three pairs of opposing scrolls. The count marks frames with build or raster time above 16.67 ms. PSS was sampled after the scrolls.

| Profile sample | Frames over threshold | Process PSS |
|---|---|---|
| Before UX 2 | 19 / 848 (2.24%) | 245.4 MiB |
| Cache and gallery trial | 4 / 848 (0.47%) | 223.0 MiB |
| Tuned gallery | 3 / 862 (0.35%) | 206.6 MiB |

These single samples are directional. The tuned sample preceded the final scrubber gesture fix, which passed the widget suite. The regular installation timestamp stayed unchanged. No live Telegram transfers, regular-app installs or automatic integration-test cleanup ran during this phase. The synthetic QA app remains separate on the phone.

## UX 1 · Navigation and visual foundation · 2026-12-14

**Device incident.** The original app was present before QA and absent before the final APK install. Android recorded a fresh installation with empty media and session directories. The QA application ID differed but the namespace still identified the original app. Flutter can cache that namespace for cleanup before a first build and uninstalls by default. This is the likely cause. The previous private library and account state have not been recovered. No live Telegram restore was performed. See [device QA isolation](TESTING_STRATEGY.md) before running more tests.

**Phase 1 navigation checks passed on RMX1921.** The phone navigation bar and tablet rail now offer Photos, Collections and Search. Tap + to import, the cloud for Telegram, the sliders for gallery filters, sort and grid density, or the profile avatar for settings and folder backup. Collections includes Favorites, Archive, Trash, Locked Folder and albums. Existing Explore and People links open Collections.

- Local checks passed with strict analysis and 51 unit and widget tests. New coverage includes independent scroll positions, retained search text, newly locked photos, gallery pagination and a 320 × 568 display at 150% text size.
- Five Android suites passed using a separate QA package with synthetic data. Four passed in the first run (foundation, viewer, albums/search and Telegram). The import test checked for tiles before the import result appeared. The rerun passed after waiting for the two-item confirmation, then checking both tiles and persistence after a database reopen.
- Tests exercised native plugins and Telegram setup UI without signing into a live account. The import fixture uses a dummy MP4 that cannot generate a video thumbnail. Real video playback and end-to-end Telegram transfers remain separate checks.
- Inspected all three tabs in dark mode on the phone. The widget suite also covers switching themes, tablet navigation and a narrow phone layout.
- Scroll sample on RMX1921 in profile mode uses 10,000 synthetic local rows referencing 12 small JPEGs, with 300 prepared thumbnails. Launch the fixture and perform three up/down swipe pairs. Count frames where either build or raster time exceeds 16.67 ms, including startup. Sample process PSS after scrolling. Counts are diagnostic and include more than the flings alone.

| Profile build | Frames over threshold / observed | Post-scroll PSS |
|---|---|---|
| Before UX 1 | 106 / 777 (13.6%) | 254 MiB |
| After UX 1 | 14 / 597 (2.3%) | 248 MiB |

One run per build cannot establish a sustained improvement. This sample does not measure live Telegram latency, high-resolution decoding or video buffering. Those require the later viewer and playback checks.

## Original migration overview

| Phase | Name | Status | Notes |
|---|---|---|---|
| Phase 0 | Repository Audit | **PASSED** | Audit complete; 5 architecture & migration docs + tracker created in `mobile/`. |
| Phase 1 | Flutter Foundation | **PASSED** | Theme, GoRouter, Riverpod, Drift v1, SecureVault, Splash/Onboarding/Dashboard/Gallery/Settings, 9 tests + debug APK passed. |
| Phase 2 | Local Backend & Database | **PASSED** | Full 12-table Drift v2 schema, v1→v2 migration, repositories, EXIF, SHA-256 dedup, thumbnail worker, 20 unit/widget tests + real-device integration test on `001186478009300` passed. |
| Phase 3 | Media Import & Gallery | **PASSED** | Android Photo Picker + SAF, batch import with EXIF + SHA-256 dedup, date-grouped timeline, cursor pagination, sort, quick filters, permission denial handling; 24 unit/widget tests + real-device `phase3_gallery_test.dart` passed. |
| Phase 4 | Media Viewer | **PASSED** | Fullscreen viewer, double-tap/pinch zoom & pan, VideoPlayerSurface, info/edit sheet, fav/archive/trash/restore/delete, multi-select batch bar, Favorites/Archive/Trash screens; 27 unit/widget tests + real-device `phase4_viewer_test.dart` passed. |
| Phase 5 | Albums, Tags & Search | **PASSED** | Albums grid/detail, batch Album/Tag pickers, SearchScreen with full filter bar, `cameraOptions`; 29 unit/widget tests + real-device `phase5_albums_search_test.dart` passed. |
| Phase 6 | Telegram Integration | **TESTING** | TDLib `libtdjson.so` gateway, Keystore credentials/DB encryption, upload queue, cache, integrity, metadata backup/restore & UI complete. Phase 6.1 (queue backfill/retry) + Phase 6.3 (custom InfinityVault logo & adaptive launcher icon) implemented & verified on `d8f962c2` (`RMX1921`); Phase 6.2 (`photo_manager` device folder backup) & Phase 6.4 (UX) planned in `PHASED_EXECUTION_PLAN.md`. |
| Phase 7 | Video Processing | **NOT STARTED** | |
| Phase 8 | Explore & Face Recognition | **NOT STARTED** | |
| Phase 9 | Backup, Recovery & Utilities | **NOT STARTED** | |
| Phase 10 | Optimization & Release | **NOT STARTED** | |

---

## Phase 0 — Repository Audit

- **Status:** `PASSED`
- **Features / Scope Audited:** Python backend (`backend/app/*.py`, 57 routes, 12 SQLite tables), React frontend (`frontend/src/*`, 17 components, 6 hooks), launcher (`scripts/infinityvault.mjs`), and local Flutter/Android toolchain.
- **Files Created:** `mobile/ANDROID_FLUTTER_ARCHITECTURE.md`, `FEATURE_MIGRATION_MAP.md`, `DATABASE_MIGRATION.md`, `IMPLEMENTATION_ROADMAP.md`, `TESTING_STRATEGY.md`, `PROJECT_STATUS.md`.
- **Tests Passed / Failed:** N/A (audit only).
- **Build Status:** Initialized in Phase 1.

---

## Phase 1 — Flutter Foundation

- **Status:** `PASSED`
- **Features Implemented:** Android project (`dev.infinityvault.infinityvault`, `minSdk 26`), Light/Dark Material 3 theme, GoRouter navigation shell, Riverpod providers, Drift v1 DB, `StoragePaths`, `SecureVault`, `AppLogger`, Splash, Onboarding, Dashboard, Settings.
- **Commands Executed:** `flutter create`, `dart run build_runner build`, `dart format`, `flutter analyze`, `flutter test --no-pub` (9 passed), `flutter build apk --debug` (83.6s).
- **Build Status:** `build/app/outputs/flutter-apk/app-debug.apk` succeeded.

---

## Phase 2 — Local Backend and Database

- **Status:** `PASSED`
- **Features Implemented:** Full 12-table Drift v2 schema + indexes + `v1 -> v2` migration + `resetInterruptedJobs()`, `MediaRepository`, `AlbumRepository`, `TagRepository`, `PeopleRepository`, `FileReconciler`, `HashUtils`, `ExifService`, `ThumbnailService`, `MediaService`.
- **Commands Executed:** `dart run build_runner build`, `dart format`, `flutter analyze`, `flutter test --no-pub` (20 passed), `flutter build apk --debug` (17.9s), `flutter test integration_test/foundation_and_db_test.dart -d 001186478009300` (1 passed).
- **Build Status:** `build/app/outputs/flutter-apk/app-debug.apk` verified on `001186478009300`.

---

## Phase 3 — Media Import and Gallery

- **Status:** `PASSED`
- **Features Implemented:** Android Photo Picker (`image_picker`), SAF (`file_picker` v13), `permission_handler` denial/settings flow, `MediaImportCoordinator`, `GalleryController` + `GalleryScreen` date-grouped timeline, keyset cursor pagination, sort toggle, quick filters, `MediaTile`.
- **Commands Executed:** `dart format`, `flutter analyze`, `flutter test --no-pub` (24 passed), `flutter test integration_test/phase3_gallery_test.dart -d 001186478009300` (1 passed, `assembleDebug` 17.4s).
- **Build Status:** `build/app/outputs/flutter-apk/app-debug.apk` verified on `001186478009300`.

---

## Phase 4 — Media Viewer

- **Status:** `PASSED`
- **Features Implemented:** `MediaViewerScreen` (swipe `PageView`, pinch/double-tap zoom), `VideoPlayerSurface` (`VaultVideoController` + `video_player`), `ViewerInfoSheet` + `EditMetadataDialog`, multi-selection batch bar, `CollectionViewScreen` (`/favorites`, `/archive`, `/trash`).
- **Commands Executed:** `dart format`, `flutter analyze`, `flutter test --no-pub` (27 passed), `flutter test integration_test/phase4_viewer_test.dart -d 001186478009300` (1 passed, `assembleDebug` 64.1s).
- **Build Status:** `build/app/outputs/flutter-apk/app-debug.apk` verified on `001186478009300`.

---

## Phase 5 — Albums, Tags and Search

- **Status:** `PASSED`
- **Features Implemented:**
  - `AlbumsScreen` & `AlbumDetailScreen`: responsive cover grid, create/rename/delete dialogs (`_AlbumEditorDialog`), remove items without touching originals.
  - Batch `showAddToAlbumSheet` and `showAddTagSheet` pickers wired into `GalleryScreen`'s multi-selection `BottomAppBar` (alongside Favorite, Archive, Trash).
  - `SearchScreen` (`/search`): text search across filename/description/folder, media type chips, Favorites, Has GPS, date range pickers, dynamic Camera dropdown (`MediaRepository.cameraOptions()`), Tag dropdown, Newest/Oldest sort, Clear filters.
- **Files Created:**
  - `mobile/lib/features/albums/albums_screen.dart`, `album_detail_screen.dart`, `album_picker_sheet.dart`
  - `mobile/lib/features/tags/tag_picker_sheet.dart`
  - `mobile/lib/features/search/search_screen.dart`
  - `mobile/test/features/albums_tags_search_test.dart`, `mobile/integration_test/phase5_albums_search_test.dart`
- **Files Modified:**
  - `mobile/lib/core/database/repositories/media_repository.dart`, `mobile/lib/app/router/app_router.dart`, `mobile/lib/features/gallery/gallery_screen.dart`, `mobile/test/features/foundation_widget_test.dart`
- **Commands Executed:**
  - `dart format --output=none --set-exit-if-changed lib test integration_test`
  - `flutter analyze` → `No issues found!`
  - `flutter test --no-pub` → `00:12 +29: All tests passed!`
  - `flutter test integration_test/phase5_albums_search_test.dart -d 001186478009300` → `00:07 +1: All tests passed!` (`assembleDebug` 21.3s, installed & verified on `A015`)
- **Tests Passed / Failed:** 29 unit/DB/widget tests + 1 real-device Phase 5 integration test passed, 0 failed.
- **Bugs Fixed:**
  - Assigned distinct `heroTag`s to `GalleryScreen` and `AlbumsScreen` FABs to prevent `IndexedStack` duplicate Hero assertions.
  - Moved dialog `TextEditingController` ownership into `_AlbumEditorDialog` `State` so controllers dispose after close animations finish.
- **Remaining Limitations:**
  - `Explore` (Phase 8) and `People` (Phase 8) remain placeholders; host Mac disk has ~898 MB free (`df -h /`), so large NDK/TDLib downloads in Phase 6 will need attention to disk headroom.
- **Build Status:** `build/app/outputs/flutter-apk/app-debug.apk` built & installed on `001186478009300`.

---

## Phase 6 — Telegram Integration

- **Status:** `TESTING` (awaiting live Telegram auth & upload verification on device)
- **Features Implemented:**
  - `TelegramGateway` abstraction + `TdlibTelegramGateway` (`tdlib: ^1.8.56` native `libtdjson.so`, Keystore-backed `databaseEncryptionKey` via `SecureVault`, phone/OTP/2FA auth, E.164 normalization, `InputMessageDocument` uncompressed upload with byte progress, atomic `.part` download, batch `GetMessage` integrity probes, `DeleteMessages`, `GetChatHistory` pagination).
  - `UploadRepository`, `TelegramUploadWorker` (serial upload queue, SHA-256 duplicate upload prevention, auth expiry/network stop, auto metadata backup every 25 changes), `TelegramMediaCache` (on-demand remote Saved Messages cache wired into `_ZoomablePhotoPage` and `VideoPlayerSurface`).
  - `IntegrityAndBackupService` (batch integrity checking, full v2 + Python v1 JSON metadata snapshot backup/restore to Saved Messages, Telethon-to-TDLib message ID mapping, lossless Saved Messages scan + unmarked media detection + idempotent `applyRestore`).
  - `TelegramConnectScreen` (`/telegram` route with **Restore from Telegram** scan/confirm flow) + `MediaService` remote deletion & upload trigger + startup `telegramBootstrapProvider` + `MediaTile` remote-only badge/cache fallback.
- **Files Created:**
  - `mobile/lib/services/telegram_service/telegram_models.dart`, `telegram_gateway.dart`, `tdlib_telegram_gateway.dart`, `telegram_media_cache.dart`, `telegram_upload_worker.dart`
  - `mobile/lib/services/backup_service/integrity_and_backup_service.dart`
  - `mobile/lib/core/database/repositories/upload_repository.dart`
  - `mobile/lib/features/telegram/telegram_connect_screen.dart`
  - `mobile/test/services/telegram_and_backup_test.dart`, `mobile/test/features/telegram_connect_screen_test.dart`, `mobile/integration_test/phase6_telegram_test.dart`
- **Files Modified:**
  - `mobile/pubspec.yaml`, `mobile/android/build.gradle.kts`, `mobile/lib/core/security/secure_vault.dart`, `mobile/lib/app/providers/app_providers.dart`, `mobile/lib/app/app.dart`, `mobile/lib/app/router/app_router.dart`, `mobile/lib/services/media_service/media_service.dart`, `mobile/lib/features/media_viewer/media_viewer_screen.dart`, `mobile/lib/features/media_viewer/video_player_surface.dart`
- **Commands Verified:**
  - `dart format --output=none --set-exit-if-changed lib test integration_test` → 0 changes
  - `flutter analyze` → `No issues found!`
  - `flutter test --no-pub` → `00:19 +34: All tests passed!`
  - `flutter build apk --debug --target-platform android-arm64` → built `build/app/outputs/flutter-apk/app-debug.apk` (`26.6s`), installed & cold-launched (`Status: ok`) on `001186478009300`.
  - `flutter test --no-pub integration_test/phase6_telegram_test.dart -d 001186478009300` → `00:07 +1: All tests passed!` (native `libtdjson.so` initialization + `SetTdlibParameters` verified on `A015`)
- **Bugs Fixed:**
  - Configured `:tdlib` AGP namespace & `compileSdkVersion 37` in `mobile/android/build.gradle.kts`.
  - Fixed `UploadRepository.requeueFailedUploads` `DoUpdate(target: [mediaId])` to avoid unique index constraint error on `upload_jobs.media_id`.
  - Switched `TdRuntime.start` to `checkVersion: false` because `tdlib 1.8.56` ships TDLib `1.8.15` `libtdjson.so`, and used `GetMessage` instead of `GetMessages` to avoid nullable list element cast crashes on deleted messages.
- **Blocking Gate Before Marking Phase 6 `PASSED`:**
  - Live Telegram authentication (real `api_id`, `api_hash`, phone, OTP, optional 2FA) + real Saved Messages upload, integrity check, and metadata backup/restore verification.

---

## Phase 6.1 & 6.3 — Backup Queue Backfill + Custom Logo Branding (2026-12-12)

- **Status:** `PASSED` (verified on unit suite + real device `d8f962c2` / `RMX1921`)
- **Plan Document:** `mobile/PHASED_EXECUTION_PLAN.md` (covers Phases 6.1–6.4 and Phases 7–10)
- **Changes Implemented:**
  - **Phase 6.1 (Backup Previous Vault Files Fix):**
    - Added `UploadRepository.ensureUploadJobsForUnbackedUpMedia(includeFailed: ...)` so non-trashed `media_items` missing `telegram_message_id` (including orphaned or earlier `'queued'`/`'uploading'` rows) are automatically queued before processing.
    - Updated `TelegramUploadWorker.processPendingUploads()` to coalesce concurrent callers onto a shared `_inFlight` future and auto-backfill missing `upload_jobs`.
    - Fixed `MediaService.retryProcessing()` to trigger `onMediaQueuedForUpload` alongside thumbnail retries, and updated `TelegramConnectScreen._uploadQueuedNow()` to surface accurate queue/failure status.
  - **Phase 6.3 (Custom Logo & Adaptive App Icon):**
    - Extracted crisp transparent `infinityvault_mark.png` + stored original `infinityvault_logo.png` under `mobile/assets/branding/`.
    - Generated Android `mipmap-{mdpi,hdpi,xhdpi,xxhdpi,xxxhdpi}/ic_launcher.png`, `drawable/ic_launcher_foreground.png`, `values/colors.xml`, and `mipmap-anydpi-v26/ic_launcher.xml`.
    - Wired `infinityvault_mark.png` into `SplashScreen` and `OnboardingScreen`.
- **Commands Verified:**
  - `dart format lib test integration_test`
  - `flutter analyze --fatal-infos --fatal-warnings` → `No issues found!`
  - `flutter test --no-pub` → `35/35` unit & widget tests passed
  - `flutter test --no-pub integration_test/phase6_telegram_test.dart -d d8f962c2` → `All tests passed!` (native TDLib + UI verified on `RMX1921`)
  - `flutter test --no-pub integration_test/foundation_and_db_test.dart -d d8f962c2` → `All tests passed!`
  - `flutter build apk --debug --target-platform android-arm64` + `adb -s d8f962c2 install -r build/app/outputs/flutter-apk/app-debug.apk` → `Performing Streamed Install: Success`

---

## Phase 6.2 & 6.4 — Device Folder Auto-Backup + Timeline/Viewer Polish (2026-12-12)

- **Status:** `PASSED` (verified on 41 unit/widget tests + real device `001186478009300` / `A015`)
- **Changes Implemented:**
  - **Phase 6.2 (`photo_manager` Device Folder Auto-Backup & `WorkManager` Sync):**
    - Added `photo_manager: ^3.12.0`, `connectivity_plus: ^7.3.2`, and `workmanager: ^0.10.10` + Android permissions (`ACCESS_NETWORK_STATE`, `RECEIVE_BOOT_COMPLETED`, `WAKE_LOCK`).
    - Added `MediaService.registerDeviceFile()` to index external device files without duplicating them inside `uploads/`, and guarded `permanentlyDelete()` so external camera-roll files are never deleted from disk.
    - Implemented `DeviceBackupService` (Drift settings, folder checklist, seen-asset tracking, SHA-256 deduplication, Wi-Fi-only constraint check, chunked thumbnail/upload processing every 15 items, pause/cancel).
    - Implemented `DeviceBackupScheduler` + `infinityVaultWorkmanagerDispatcher` periodic 15-minute WorkManager background backup task, foreground auto-sync trigger on app launch, and `/device-backup` UI (`DeviceBackupScreen`) linked from Settings, Telegram Connect, and Gallery Import sheet.
  - **Phase 6.4 (Immich / Google Photos Timeline & Viewer UX):**
    - Added Gallery column density switcher + two-finger pinch column adjustment, active backup progress banner, and right-edge draggable `_TimelineScrubber` with floating date pill.
    - Added MediaViewer vertical swipe-up (`ViewerInfoSheet`) and swipe-down-to-dismiss with backdrop fade & scale (while disabling `InteractiveViewer` single-finger pan when unzoomed).
- **Commands Verified:**
  - `dart format lib test integration_test` → formatted 73 files cleanly
  - `flutter analyze --fatal-infos --fatal-warnings` → `No issues found!`
  - `flutter test --no-pub -j 2` → `41/41` unit & widget tests passed (including `test/services/device_backup_test.dart`)
  - `flutter test --no-pub integration_test/foundation_and_db_test.dart -d 001186478009300` → `All tests passed!`
  - `flutter test --no-pub integration_test/phase6_telegram_test.dart -d 001186478009300` → `All tests passed!`
