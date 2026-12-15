# UX 8 · Android verification

This pass starts from [UX 7](https://github.com/harshitpal175786/infinityvault/commit/6f55af2). The mobile project uses Flutter 3.50.0 and Dart 3.14.0. The [remaining Android checks](ANDROID_TEST_BACKLOG.md) are separate from host tests.

## Local results

Strict analysis passed. All 76 Flutter unit and widget tests passed in a single run. The suite includes a database migration, large-library pagination, visibility, original cleanup with a fake verifier, upload recovery, offline map zoom, cache cleanup under file changes and simulated video reads. The Android QA preparation check also passed.

The 10,000-row test uses in-memory SQLite with five records per timestamp and two hidden IDs. The median query for 90 items after 9,000 visible results fell from 2,449 µs to 631 µs in two local runs of 21 warm samples each. First-page times varied from 652 to 1,194 µs. These figures measure host queries only. The scrubber now reuses month counts and memories during jumps. A refresh retains all loaded pages beyond the 500-row SQL cap. Selection edits share one transaction.

Startup and WorkManager read five fields in batches of 256. File checks run asynchronously in groups of up to 16 outside the write transaction. Restored cloud placeholders skip file probes. A 513-row regression covers a returning external file and a disposable cache hit.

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
flutter build apk --release --target-platform android-arm64
flutter build appbundle --release
```

Release signing reads the ignored android/key.properties file with storeFile, storePassword, keyAlias and keyPassword. Use an existing authorized key outside the repository. Relative paths resolve from android/. Without this file, release artifacts are unsigned. Never distribute verification artifacts. Confirm the production application ID, signing certificate and incremented version code before release. An installation signed with a debug key cannot be upgraded in place with a different production certificate. Preserve its data.

## Device coverage and rollback

JPEG and simulated video byte ranges are covered locally. Actual MP4, MOV, MKV and preview export compatibility depends on Android decoders and must be exercised on devices. A simulated transfer excludes Telegram network and server latency. Live upload, destructive cleanup and restore require disposable media on an isolated account. The photo_manager and workmanager_android plugins still emit a Kotlin Gradle compatibility warning.

If a regression appears, stop rollout and reproduce under the QA ID. Rebuild the last verified source with its matching signing identity and a higher version code for any corrective update. Preserve the database and originals. UX 8 adds an index without changing the database version. The UX 7 checkpoint is a source reference with known compilation issues and should not be shipped as a rollback.
