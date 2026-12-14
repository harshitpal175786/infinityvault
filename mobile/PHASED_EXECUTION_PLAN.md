# InfinityVault Mobile — Phased Implementation & Parity Plan

> See the [mobile UX roadmap](MOBILE_UX_ROADMAP.md) for the current implementation order and acceptance tests. The phase numbers below refer to the original migration.

> Companion to `IMPLEMENTATION_ROADMAP.md` and `PROJECT_STATUS.md`.
> Covers fixing "backup previous files", adopting Immich & Google Photos open-source/clean-room patterns, integrating the official InfinityVault logo, and completing Phases 7–10 with Android device verification.

---

## Phase 6.1 — Fix Backup of Previously Imported / Failed / Restored Files
**Goal:** Ensure any un-backed-up media already in the vault database reliably uploads to Telegram Saved Messages and displays properly.

* **Tasks:**
  1. Add `UploadRepository.ensureUploadJobsForUnbackedUpMedia()` so any non-trashed `media_items` row missing `telegram_message_id` (including older `'queued'`, interrupted `'uploading'`, `'failed'`, or orphaned rows lacking an `upload_jobs` entry) gets a valid `'queued'` job.
  2. Fix `MediaService.retryProcessing()` to trigger `onMediaQueuedForUpload` so retried items actually wake `TelegramUploadWorker`.
  3. Update `TelegramUploadWorker.processPendingUploads()` to coalesce concurrent callers on a shared `_inFlight` future (preventing `"Sync Queue Now"` from returning `0` while background bootstrap is mid-run).
  4. Wire `ensureUploadJobsForUnbackedUpMedia()` into `TelegramConnectScreen._uploadQueuedNow()` and `telegramBootstrapProvider`, plus expose a clearer `"Back up X un-synced item(s)"` summary in the UI.
* **Verification Gate:** Unit tests covering orphaned un-backed-up `media_items` backfill, `retryProcessing` upload wakeup, and concurrent `processPendingUploads()` coalescing; `flutter analyze`; `flutter test`.

---

## Phase 6.2 — Immich-Style Device Folder Backup ("Backup Previous Phone Files")
**Goal:** Automatically discover and back up **previous and newly captured** photos/videos sitting on the Android phone (`DCIM/Camera`, `Pictures`, `WhatsApp`, etc.) without duplicating files inside app storage.

* **Tasks:**
  1. Add `photo_manager`, `workmanager`, and `connectivity_plus` to `pubspec.yaml` (using existing `READ_MEDIA_IMAGES` / `READ_MEDIA_VIDEO` permissions).
  2. Create `DeviceBackupRepository` / `DeviceMediaSyncService`:
     * Enumerate Android `AssetPathEntity` device albums with item counts and backup selection toggles stored in `app_settings`.
     * Scan selected albums newest-to-oldest (and cursor-based incremental delta for new captures), compute streaming SHA-256, deduplicate against `media_items`, and register external/source references or stage temporarily for Telegram upload without permanently bloating `uploads/`.
  3. Add foreground bulk sync progress bar + Android `WorkManager` periodic task respecting **Wi-Fi only** and **Charging only** toggles (Immich foreground/background split to handle Doze & OEM battery savers).
  4. Build **Device Auto-Backup** screen linked from `SettingsScreen` & `TelegramConnectScreen`.
* **Verification Gate:** Unit tests with mocked `MediaStore` catalog & SHA-256 dedup, widget tests for folder selection/toggles, and real Android device integration test backing up sample phone photos to Saved Messages.

---

## Phase 6.3 — InfinityVault Branding, App Icon & Splash Integration
**Goal:** Replace default Flutter launcher icons and placeholder splash/onboarding icons with the custom InfinityVault logo.

* **Tasks:**
  1. Store original logo in `mobile/assets/branding/infinityvault_logo.png` and generate a clean transparent Cloud+Infinity icon mark (`infinityvault_mark.png`).
  2. Generate crisp Android launcher icons across `mipmap-mdpi`, `hdpi`, `xhdpi`, `xxhdpi`, `xxxhdpi` (`ic_launcher.png`) plus Android 8+ adaptive icon XML (`mipmap-anydpi-v26/ic_launcher.xml` + clean background).
  3. Enable `assets/branding/` in `pubspec.yaml` and display the logo mark cleanly on `SplashScreen` and `OnboardingScreen`.
* **Verification Gate:** `flutter analyze`, `flutter test`, `flutter build apk --debug`, and launcher icon / splash check on Android device.

---

## Phase 6.4 — Immich & Google Photos Timeline & Viewer UX
**Goal:** Match the fluid gallery feel of Google Photos and Immich on top of `GalleryScreen` and `MediaViewerScreen`.

* **Tasks:**
  1. **Timeline Fast Scrubber:** Lightweight Drift `(year_month, count)` bucket summary + draggable right-edge thumb and floating Month/Year pill that jumps directly to historical dates.
  2. **Pinch-to-Zoom Grid Density:** Smooth switching between `3`, `4`, and `5` columns in `GalleryScreen` persisted to `app_settings`.
  3. **Memories Header Strip:** Compact horizontal `"On this day"` preview card strip above the timeline when historical matches exist.
  4. **Viewer Gestures:** Vertical swipe-down-to-dismiss with backdrop fade, swipe-up to open `ViewerInfoSheet`, and focal-point double-tap zoom.
* **Verification Gate:** Widget tests for column toggle, scrubber math, and viewer swipe gestures + device scroll/gesture smoke test.

---

## Phase 7 — Video Processing & Streaming Thumbnails
* Kotlin `MethodChannel` (`MediaMetadataRetriever`) for 1-second video frame thumbnails (fixing current video thumbnail stub).
* Kotlin `MethodChannel`/`EventChannel` wrapping Android Jetpack **Media3 Transformer** for 720p H.264/AAC `.mp4` faststart proxies.
* `VideoPlayerSurface` Preview vs. Original toggle + automatic fallback.

---

## Phase 8 — Explore Hub & On-Device Face Recognition
* Implement `ExploreScreen` (Memories, Recently Added, Offline Equirectangular Clustered Map, Areas, Tags, Duplicates resolver with reversible Trash).
* Implement optional on-device Face Pipeline (`google_mlkit_face_detection` + TFLite MobileFaceNet embeddings + Dart Isolate cosine clustering + `PeopleScreen` / `PersonDetailScreen`).

---

## Phase 9 — Utilities, Capped LRU Cache & Recovery
* Implement `UtilitiesScreen` (replacing placeholder route `/utilities`): Integrity dashboard + re-upload broken items, Metadata backup/restore controls, Largest files report, Location coverage gaps, EXIF/Thumbnail/Proxy backfills.
* Implement capped **80 MB LRU eviction** for `telegram_cache/` and selective cache clearing.

---

## Phase 10 — Optimization, Hardening & Release APK/AAB
* Cold-start & RAM profiling (< 200 MB peak during scrolling/viewing), offline airplane-mode resilience, full regression + `adb` integration suite on connected Android phone, and signed release `.apk` / `.aab`.
