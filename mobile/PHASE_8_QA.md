# UX 8 · Android verification

Tested [Phase 8 code](https://github.com/harshitpal175786/infinityvault/commit/1af3263) on 2026-12-15. This pass starts from [UX 7](https://github.com/harshitpal175786/infinityvault/commit/6f55af2). The mobile project uses Flutter 3.50.0 and Dart 3.14.0. The [remaining Android checks](ANDROID_TEST_BACKLOG.md) are separate from host tests.

## Local results

Strict analysis passed. All 76 Flutter unit and widget tests passed in a single run. The suite includes a database migration, large-library pagination, visibility, original cleanup with a fake verifier, upload recovery, offline map zoom, cache cleanup under file changes and simulated video reads. The Android QA preparation check also passed.

The 10,000-row test uses in-memory SQLite with five records per timestamp and two hidden IDs. The median query for 90 items after 9,000 visible results fell from 2,449 µs to 631 µs in two local runs of 21 warm samples each. First-page times varied from 652 to 1,194 µs. These figures measure host queries only. The scrubber now reuses month counts and memories during jumps. A refresh retains all loaded pages beyond the 500-row SQL cap. Selection edits share one transaction.

Startup and WorkManager read five fields in batches of 256. File checks run asynchronously in groups of up to 16 outside the write transaction. Restored cloud placeholders skip file probes. A 513-row regression covers a returning external file and a disposable cache hit.

## Connected Android checks

The A015 running Android 16 on arm64-v8a passed six integration tests across five suites in one debug run under `dev.infinityvault.infinityvault.uxqa`. Tests used synthetic data. The regular package was excluded.

| Suite | What the test established |
|---|---|
| Foundation | Android storage, Keystore round trip, Drift, JPEG thumbnail and root widget |
| Gallery | Import, timeline grouping and persistence |
| Viewer | Open a JPEG, favorite, move to trash and remove the fixture |
| Albums and search | Album, tag, text search, empty favorites and retained query |
| Telegram | Native receiver handoff and restart, TDLib initialization and invalid API input handling |

The viewer suite name mentions additional actions. Its device assertions do not establish video playback, archive or multi-select behavior. The Telegram suite did not log in to a real account.

### Viewer profile

The first run paused behind the Android lock screen. After the device was unlocked, a cold restart of the isolated profile package completed all 20 opens. Android reported 2,180 ms to launch the profile fixture. This includes setup for synthetic images and is separate from the viewer timings. The regular package retained its installation and update timestamps of 2026-12-12 22:57:23.

The fixture uses a 3000 × 2000 solid-color JPEG, a preloaded 300 px preview and a 1080 px screen decode. The first image means the first rendered image observed by the fixture. The screen image uses a bounded decode. Original SHA-256 checks passed for every open. Both restricted and allowed neighbor prefetch checks passed.

| Source | Opens | Median first image | Median screen image |
|---|---:|---:|---:|
| Local, cold decode | 5 | 19 ms | 62 ms |
| Local, warm decode | 5 | 22 ms | 36 ms |
| Cached file, cold decode | 3 | 19 ms | 62 ms |
| Cached file, warm decode | 3 | 23 ms | 35 ms |
| Simulated download with 100 ms delay | 2 | 19 ms | 163 ms |
| Reopen after simulated download | 2 | 13.5 ms | 26 ms |
| Combined | 20 | 19 ms | 44 ms |

The first local open took 181 ms and 279 ms respectively. Subsequent first images took 7–24 ms. Real camera images, video and Telegram transfers need separate measurements. Keep the device unlocked during profiling.

## How to reproduce

Run from the mobile directory. The QA helper creates a temporary project, changes both Android identifiers, excludes release keys and uses synthetic fixtures. The photo profile requires an ARM64 device. It replaces only the QA package.

```sh
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze --no-pub --fatal-infos --fatal-warnings
flutter test --no-pub -j 2 -r expanded
flutter test --no-pub --dart-define=IV_BENCH=true -r expanded test/database/library_scale_test.dart
python3 tool/android_qa.py --check
python3 tool/android_qa.py --device SERIAL
python3 tool/android_qa.py --device SERIAL --photo-profile
```

## Release packaging

Use a full JDK 21 for Gradle. Run builds sequentially on an 8 GiB Mac. Gradle now limits the heap to 3 GiB and uses two workers by default. On this host Android lint crashed under JDK 17 when parsing a dependency. Keep Flutter's plugin regeneration enabled when switching between debug and release. A stale debug registrant referenced the integration test plugin in the first release attempt. OCR uses the bundled Latin recognizer. The shrinker rules cover only optional script-specific classes referenced by the Flutter plugin. Remove the corresponding rules when bundling another recognizer.

```sh
export GRADLE_OPTS="-Dorg.gradle.java.home=$JAVA_HOME"
flutter build apk --debug --target-platform android-arm64
flutter build apk --release --split-per-abi --target-platform android-arm64
flutter build appbundle --release
```

All three commands succeeded. The debug APK passed signature verification. The unsigned App Bundle measured 108.5 MB. The ARM64-only release APK measured 58.5 MB versus 112.2 MB without the split flag. The latter included unrelated native libraries. Prefer the split command for an ARM64 test package. The split APK has version code 2001 and the unsplit build has version code 1. Plan version codes before switching delivery formats.

The ARM64 APK passed ZIP alignment. The bundled ARM64 libtdjson.so has 4 KiB ELF load segment alignment. Verify a 16 KiB-compatible TDLib build and test it on a 16 KiB device before claiming support. The existing native receiver tests only establish operation on the A015.

| Unsigned local artifact | SHA-256 |
|---|---|
| app-arm64-v8a-release.apk | `09ce3168dc5c6bb4cce682f39283e037922dec40fef2d31b80f63ebc0f09a12e` |
| app-release.aab | `753135ccbc426c04230cf6326a1908afea68f18713389b43e80b9b2d94d3227d` |

Release signing reads the ignored android/key.properties file with storeFile, storePassword, keyAlias and keyPassword. Use an existing authorized key outside the repository. Relative paths resolve from android/. Without this file, release artifacts are unsigned. Never distribute verification artifacts. Confirm the production application ID, signing certificate and incremented version code before release. An installation signed with a debug key cannot be upgraded in place with a different production certificate. Preserve its data.

## Device coverage and rollback

JPEG and simulated video byte ranges are covered locally. Actual MP4, MOV, MKV and preview export compatibility depends on Android decoders and must be exercised on devices. A simulated transfer excludes Telegram network and server latency. Live upload, destructive cleanup and restore require disposable media on an isolated account. The photo_manager and workmanager_android plugins still emit a Kotlin Gradle compatibility warning.

If a regression appears, stop rollout and reproduce under the QA ID. Rebuild the last verified source with its matching signing identity and a higher version code for any corrective update. Preserve the database and originals. UX 8 adds an index without changing the database version. The UX 7 checkpoint is a source reference with known compilation issues and should not be shipped as a rollback.
