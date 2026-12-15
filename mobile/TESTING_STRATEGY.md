# InfinityVault — Testing & Verification Strategy

> Enforces Section 7 ("Mandatory Testing Policy") across all 10 migration phases.

---

## 1. Per-Phase Verification Gate (Mandatory Before Advancing)

After implementing any feature or completing a phase:
1. `dart format --output=none --set-exit-if-changed lib test integration_test`
2. `flutter analyze --fatal-infos --fatal-warnings`
3. `flutter test` (unit + Drift DB + widget tests)
4. `flutter build apk --debug` (validates Android Gradle, Kotlin channels, NDK/ABI packaging, and ProGuard/manifest rules)
5. `python3 tool/android_qa.py --device <serial>` on an Android emulator or connected physical device via `adb` (when available; if unavailable in environment, explicitly record the gap in `PROJECT_STATUS.md`).

---

### Device QA isolation

Use a disposable emulator first. For physical devices, run the wrapper from `mobile/`. Direct Flutter integration commands can replace the normal installation or uninstall it during cleanup. A different application ID alone leaves the source namespace available for cleanup when there is no cached APK.

```sh
python3 tool/android_qa.py --check
python3 tool/android_qa.py --device <serial> phase3_gallery_test.dart
```

The wrapper prepares a fresh project, sets both Android identifiers to `dev.infinityvault.infinityvault.uxqa`, preserves the Kotlin entry point and passes `--no-uninstall`. Omit the filename to run all suites. The QA package remains installed. Keep personal accounts and real media out of it. Verify the regular package and its first-install timestamp before and after any test on hardware.

### Phase 8 profiling and release

See the [Phase 8 QA report](PHASE_8_QA.md) for the 10,000-item SQLite benchmark, device fixture and packaging steps. Run `python3 tool/android_qa.py --device SERIAL --photo-profile` after the integration suites. It installs the synthetic viewer fixture under the QA ID, opens 20 photos and checks original hashes and adjacent prefetch behavior. Use a full JDK 21 for release lint. The release task builds unsigned artifacts if the upload key is absent.

## 2. Test Layers & Tooling

### A. Database & Repository Tests (`test/database/`)
- **Tooling:** `drift` with `NativeDatabase.memory()` (fast, isolated SQLite in-memory per test).
- **Coverage:**
  - All 12 tables created cleanly on fresh install (`schemaVersion = 1`).
  - Migration tests (`onUpgrade`) using Drift schema verifier as versions evolve.
  - Foreign key cascades (`DELETE media_items` cascades `upload_jobs`, `thumbnail_jobs`, `face_jobs`, `faces`, `album_media`, `media_tags`; `DELETE people` sets `faces.person_id = NULL`).
  - Keyset cursor pagination under concurrent inserts, newest vs oldest sort, and all 13 filter predicates.
  - Transaction atomicity (e.g., `mergePeople` fails cleanly if source/target missing; `importMetadata` is idempotent on `telegram_message_id`).

### B. Service Unit Tests (`test/services/`)
- **Tooling:** `flutter_test` + `mocktail` + temporary directories (`Directory.systemTemp.createTemp`).
- **Coverage:**
  - **Import & Dedup:** Streaming SHA-256 matches known fixtures; duplicate file returns existing record without creating second upload job.
  - **EXIF Service:** Parses `DateTimeOriginal` + timezone offset, cleans NUL-padded camera strings, rejects `(0.0, 0.0)` Gulf-of-Guinea GPS coords, falls back to file mtime on missing EXIF.
  - **Thumbnail Service:** Generates 400px + 32px WebP files, applies EXIF orientation, skips oversized remote videos (>40 MB threshold parity), records errors without stalling queue.
  - **Telegram Service (Mocked & Live):** Phone E.164 normalization, OTP error handling, 2FA state transition, atomic `.part` cache download, integrity batching (`batch=100`), metadata JSON export/import round-trip, caption + unmarked media restore parser.
  - **Face Clustering:** Pure-Dart cosine similarity math on `Float32List` embeddings (`0.5` threshold), under-merge behavior, merge centroid recomputation.

### C. Widget & Navigation Tests (`test/features/`)
- **Tooling:** `flutter_test` + `ProviderScope` overrides.
- **Coverage:**
  - GoRouter navigation across all top-level tabs and deep routes (album detail, person detail, viewer, utilities, telegram wizard).
  - Theme switching (Light / Dark Material 3).
  - Timeline date grouping, multi-selection bar state transitions, search & filter chip updates, empty & error states.
  - Viewer zoom/pan widget smoke tests, metadata edit modal validation.

### D. Android Integration & Device Tests (`integration_test/`)
- **Tooling:** `integration_test` + `adb` / Android Emulator / physical Android device.
- **Coverage:**
  - App launch, onboarding, SQLite persistence across app kill/restart.
  - Real Android Photo Picker / file import → thumbnail visible → viewer open.
  - Video playback + 720p Media3 Transformer proxy generation & seek test.
  - Real Telegram Saved Messages auth → upload → delete local cache → stream back from Telegram → wipe DB → Restore round-trip.
  - Offline airplane-mode browsing of cached thumbnails & local files + upload queue auto-resume when network returns via `WorkManager`.
  - Memory & battery sanity check during 50+ photo import and video transcoding.
