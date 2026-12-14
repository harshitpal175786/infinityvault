# InfinityVault — Android Flutter Architecture

> **Phase 0 Deliverable** · Derived from direct inspection of `backend/app/*` and `frontend/src/*`.
> Target platform: **Native Android (Flutter + Dart)** with an **embedded local backend** (no React frontend, no external FastAPI server).

---

## 1. Existing Architecture Audit Summary

The current repository implements a split web application:
- **Frontend (`frontend/src/`):** React 18 + TypeScript + Vite SPA (~3,900 LOC across `App.tsx`, `api.ts`, `media.ts`, `components/`, `hooks/`). Relies on client-side EXIF (`exifr`), XHR upload progress, and 3-second polling (`usePolling.ts`) against FastAPI.
- **Backend (`backend/app/`):** FastAPI + raw `sqlite3` (~5,540 LOC across `main.py`, `db.py`, `telegram_service.py`, `thumbnail_service.py`, `proxy_service.py`, `face_service.py`, `auth.py`), exposing 57 HTTP routes (`/health` + 56 `/api/*` routes) and running 4 serial in-process `asyncio` workers.
- **Storage (`backend/data/`):**
  - `infinityvault.db` (SQLite, 12 tables)
  - `session.key` (Fernet key encrypting Telegram `StringSession`)
  - `uploads/` (retained local originals)
  - `telegram-cache/` (on-demand downloaded originals)
  - `thumbnails/` (`_thumb.webp` 400px + `_micro.webp` 32px blurred)
  - `video-proxies/` (720p H.264 `.mp4` faststart proxies)
- **Single-Owner Model (`main.py`, `auth.py`):** `resolve_client_id()` always resolves to `OWNER_CLIENT_ID = "owner"`, `adopt_orphan_rows()` collapses legacy IDs on startup, and `auth.py` uses one bearer token (`INFINITYVAULT_ACCESS_TOKEN`) for network access.

### What Changes in the Android Flutter Architecture
1. **No HTTP/CORS/Bearer-Token Loopback Layer:** UI talks directly to Dart repositories and services over typed interfaces and reactive Drift streams (eliminating polling and `?access_token=` URL leaks).
2. **Device-Local Security:** Instead of an HTTP bearer token in `.env`, the Android app protects `telegram_api_id`, `telegram_api_hash`, and the Telegram session with **Android Keystore–backed `flutter_secure_storage`**, plus optional biometric/device-PIN app lock (`local_auth`) in later hardening.
3. **Android-Native Media & Background Pipelines:**
   - Python `Pillow` → Android native image decoding/WebP encoding (`flutter_image_compress` / `image` in a Dart `Isolate`).
   - Python `subprocess ffmpeg` → Android `MediaMetadataRetriever` (thumbnails) + Android `Media3 Transformer` (`MediaCodec`/`MediaMuxer`, Apache 2.0, hardware H.264 720p faststart) via Kotlin platform channel (avoiding retired `ffmpeg-kit` and GPL `libx264` bundling issues).
   - Python `Telethon` → Evaluated in detail in Section 4 (TDLib via `dart:ffi`/JNI vs Dart MTProto).
   - Python `InsightFace` → Optional on-device ML (`google_mlkit_face_detection` + TFLite/ONNX MobileFaceNet embeddings + Dart Isolate cosine clustering).

---

## 2. Target Flutter Package & Layer Architecture

```text
mobile/
  lib/
    main.dart                          # Minimal bootstrap: ErrorBoundary, logging, ProviderScope
    app/
      app.dart                         # MaterialApp.router, Material 3 theme, lifecycle hooks
      router/
        app_router.dart                # GoRouter routes + shell navigation
      theme/
        app_theme.dart                 # Light + Dark Material 3 ColorScheme & tokens
      providers/
        app_providers.dart             # Top-level Riverpod providers (DB, services, workers)

    core/
      database/
        app_database.dart              # Drift @DriftDatabase (12 tables + migrations)
        tables/                        # Modular Drift table definitions
        daos/                          # Typed DAOs (media, albums, tags, people, jobs, settings)
      storage/
        storage_paths.dart             # AppDocumentsDir (persistent) vs TemporaryDir (cache)
        file_reconciler.dart           # Startup relative-path & missing-file reconciliation
      security/
        secure_vault.dart              # flutter_secure_storage wrapper (API creds + session)
      errors/
        app_exception.dart             # Typed domain errors (Telegram, Media, Storage, ML)
      logging/
        app_logger.dart                # Structured logger with secret redaction
      utilities/
        date_utils.dart
        hash_utils.dart                # Streaming SHA-256 checksum
        geo_utils.dart                 # Equirectangular clustering & area bucketing

    services/
      media_service/
        media_import_service.dart      # Picker/SAF import, EXIF extraction, dedup, DB insert
        exif_service.dart              # EXIF capture time, GPS (filtering 0,0), camera/lens
      thumbnail_service/
        thumbnail_service.dart         # Serial Isolate queue: 400px + 32px WebP + video frame
      video_service/
        video_proxy_service.dart       # Serial queue calling Android Media3 Transformer (720p MP4)
      telegram_service/
        telegram_client.dart           # Abstract MTProto interface (auth, upload, download, iter)
        tdlib_telegram_client.dart     # TDLib FFI / Android native implementation
        telegram_upload_worker.dart    # Serial upload queue + retry + 25-change auto-backup
      face_service/
        face_detection_service.dart    # Optional on-device face detect + embed + cosine cluster
      backup_service/
        backup_restore_service.dart    # JSON metadata snapshot export/import + Saved Messages scan
        integrity_service.dart         # Batch check telegram_message_id presence in Saved Messages
      background/
        workmanager_dispatcher.dart    # Android Workmanager tasks (uploads, backup, maintenance)

    features/
      onboarding/                      # First-run welcome, permissions, optional Telegram API setup
      dashboard/                       # Navigation shell (NavigationBar / NavigationRail)
      gallery/                         # Timeline grouped by date, cursor/infinite scroll, filters
      media_viewer/                    # Fullscreen zoom/pan, video player (proxy/original), info sheet
      albums/                          # Album grid, create/rename/delete, cover, membership
      tags/                            # Tag management + batch apply
      search/                          # Full-text search + multi-faceted filter bottom sheet
      explore/                         # Memories, Recently Added, Clustered Map, Areas, Duplicates
      people/                          # People grid, rename, merge, hide/unhide, remove cluster
      telegram/                        # Connect Telegram wizard (API creds, phone, OTP, 2FA)
      backup/                          # Metadata backup, Saved Messages scan & lossless restore
      utilities/                       # Integrity check, broken items, large files, GPS gaps, caches
      settings/                        # Theme, Telegram status, backup status, cache/storage info

    shared/
      models/                          # Domain models & filter state
      widgets/                         # Reusable MediaTile, SelectionBar, EmptyState, ConfirmDialog

  android/                             # Kotlin platform channels (Media3 Transformer, Exif, TDLib)
  test/                                # Unit & widget tests (flutter_test, mocktail, drift in-memory)
  integration_test/                    # End-to-end Android instrumentation tests
```

---

## 3. Data Storage & Cache Layout on Android

Unlike the server app where `backend/data/` mixed permanent metadata and disposable cache under one folder, Android separates **persistent app data** (survives OS cache clearing) from **disposable cache** (OS can evict when low on space, and user can clear in Settings/Utilities):

| Data Category | Android Location | Equivalent in Existing App | Disposable? |
|---|---|---|---|
| **SQLite Database** | `getApplicationDocumentsDirectory()/db/infinityvault.db` | `backend/data/infinityvault.db` | **No** (rebuildable from Telegram backup) |
| **Telegram API Creds & Session** | `flutter_secure_storage` (Android Keystore AES-GCM) | `~/.config/infinityvault/.env` + `session.key` + `telegram_connections` | **No** |
| **Pending / Retained Uploads** | `getApplicationDocumentsDirectory()/uploads/<id><ext>` | `backend/data/uploads/` | Only **after** `upload_status == backed_up` & derived jobs finish (configurable retention) |
| **Thumbnails (400px & 32px)** | `getApplicationSupportDirectory()/thumbnails/` | `backend/data/thumbnails/` | Regenerable |
| **Video Proxies (720p MP4)** | `getApplicationSupportDirectory()/video_proxies/` | `backend/data/video-proxies/` | Regenerable |
| **Telegram Download Cache** | `getTemporaryDirectory()/telegram_cache/` | `backend/data/telegram-cache/` | **Yes** (LRU cap configurable, e.g. 500 MB–2 GB) |
| **TDLib Internal State** | `getApplicationSupportDirectory()/tdlib/` | Telethon `StringSession` in-memory | Session only (disable TDLib auto-file-cache) |

*Path portability rule preserved:* Store paths in SQLite **relative** to the root app directory (`uploads/<uuid>.jpg`), never raw `/data/user/0/...` absolute paths, mirroring `db.to_relative()` / `db.resolve_local_path()`.

---

## 4. Critical Dependency & Platform Evaluations

### A. Telegram MTProto (Replacing Telethon)
- **Why Telethon cannot be reused directly:** Telethon is pure Python (`asyncio`) with no embedded Python runtime in standard Flutter Android apps.
- **Options evaluated:**
  1. **Pure-Dart MTProto packages (`telegram`, `mtproto`, etc.):** Most pub.dev packages are outdated, lack complete 2FA SRP handling, chunked 2–4 GB upload resumption, DC migration, and album `grouped_id` handling. High risk of subtle protocol failures.
  2. **TDLib (Official Telegram Database Library C++ + `libtdjson.so`) via `dart:ffi` or Kotlin JNI:** Official, production-grade MTProto implementation used by Telegram clients. Supports phone/OTP/2FA auth, Saved Messages (`chat_id == me.id`), `uploadFile` with byte progress, `downloadFile`, `getChatHistory` (restore scan), `getMessages` (integrity check), and `deleteMessages`.
  - **Architecture Decision:** Define an abstract `TelegramClient` interface in `lib/services/telegram_service/` and target **TDLib (`libtdjson.so` via `dart:ffi` / Android NDK ABIs `arm64-v8a`, `armeabi-v7a`, `x86_64`)** for Phase 6. Keep TDLib's internal file cache disabled/bounded so InfinityVault controls `telegram_cache/` explicitly.

### B. Video Processing (Replacing Desktop FFmpeg)
- **Finding:** `arthenica/ffmpeg-kit` was retired/archived upstream and GPL `libx264` introduces strict copyleft distribution constraints on Play Store / APK distribution.
- **Architecture Decision:**
  - **Video Thumbnails:** Use Android native `MediaMetadataRetriever` (at `1000ms`, matching `VIDEO_SEEK_SECONDS = 1.0`) via lightweight Kotlin `MethodChannel` or `video_thumbnail` — zero external binary overhead.
  - **720p H.264 Proxies:** Use Android **Jetpack Media3 Transformer** (`androidx.media3:media3-transformer`, Apache 2.0) via Kotlin `MethodChannel`/`EventChannel` to transcode to 720p max-edge H.264/AAC MP4 with faststart-compatible muxing using hardware encoders (`MediaCodec`). Fallback: play original directly when unsupported.

### C. Face Recognition (Replacing InsightFace)
- **Finding:** InsightFace `buffalo_s` uses ONNX Runtime and carries a **non-commercial research license** on its weights.
- **Architecture Decision:** Keep face recognition **strictly optional** and modular behind `FaceDetectionService`:
  - **Detection:** `google_mlkit_face_detection` (on-device, returns bounding boxes & confidence; no images leave the phone).
  - **Embedding:** `tflite_flutter` running a permissively licensed MobileFaceNet/FaceNet `.tflite` model (Apache/MIT) to produce L2-normalized `Float32List` embeddings stored as `Uint8List` BLOBs in Drift.
  - **Clustering:** Port Python's greedy incremental cosine clustering (`SIMILARITY_THRESHOLD = 0.5`) directly to Dart inside a background `Isolate`.

### D. Background Workers (Replacing Python `asyncio` Tasks)
- **Foreground while app is open:** Serial Dart workers (using `Isolate.run` for CPU-bound EXIF/hash/thumbnail/clustering work) coordinated via Riverpod + Drift `Stream` updates.
- **Background when app is minimized/closed:** Android **`workmanager`** plugin with `Constraints(networkType: NetworkType.connected)` for retrying pending Telegram uploads and periodic metadata backups. Note Android Doze/OEM battery limits: long-running user-triggered tasks (bulk proxy build, bulk face scan) use foreground execution or `WorkManager` expedited/foreground work with persistent Android progress notifications.

---

## 5. Android Permissions & Compatibility Matrix

| Android Version | Storage / Media Access | Background & Notifications |
|---|---|---|
| **Android 14+ (API 34+)** | Android Photo Picker (no permission needed for manual picks) + `READ_MEDIA_IMAGES`, `READ_MEDIA_VIDEO`, `READ_MEDIA_VISUAL_USER_SELECTED` (optional folder/library sync) | `POST_NOTIFICATIONS` (optional upload/backup progress), `WorkManager` foreground service type `dataSync` if needed |
| **Android 13 (API 33)** | Android Photo Picker / `READ_MEDIA_IMAGES` + `READ_MEDIA_VIDEO` | `POST_NOTIFICATIONS` |
| **Android 10–12 (API 29–32)** | Scoped Storage + `READ_EXTERNAL_STORAGE` (only if scanning device gallery) | `WorkManager` (`JobScheduler`) |
| **Min SDK target** | **API 26 (Android 8.0)** recommended (supports Photo Picker compat via `androidx.activity`, Keystore AES-GCM, Media3 Transformer, ML Kit). | |

---

## 6. Security & Privacy Architecture

1. **Secrets at rest:** `TELEGRAM_API_ID`, `TELEGRAM_API_HASH`, and serialized session secrets stored in `flutter_secure_storage` (Android Keystore). Never logged, never stored in `SharedPreferences` or SQLite plaintext.
2. **Zero external telemetry/maps:** Preserve InfinityVault's core privacy rule — **no third-party map tile servers or reverse geocoding**. `Explore → Map` uses a custom Flutter `CustomPainter` / equirectangular layout with grid clustering matching `ExplorePage.tsx`.
3. **No cleartext HTTP:** Since there is no local HTTP server, there are no `?access_token=` query leaks or unencrypted LAN endpoints. All Telegram traffic uses MTProto encryption natively.
4. **Backup key handling:** If user enables Android Auto Backup (`android:allowBackup`), exclude `infinityvault.db` and encrypted prefs or configure `data_extraction_rules.xml` so Keystore-encrypted data isn't restored in an unreadable state on another device; rely on Telegram metadata backup instead.
