# Combined UX 3–8 Android verification

See the [Phase 8 QA report](PHASE_8_QA.md) for completed runs. Unchecked lines can contain several checks and stay open until all of them pass. Keep the real app installed. Use a separate QA application ID and namespace with synthetic media and isolated storage. See [device QA isolation](TESTING_STRATEGY.md). Never clear the regular app or run destructive recovery tests against a personal account.

## Run together on the Phase 8 checkout

- [ ] Record the commit, Android version, device, ABI and build type. Keep one isolated QA package for all five phases. Start with a pre-upgrade QA database containing both indexed and unindexed screenshots. Also cover a fresh install.
- [x] Format, strict analysis, unit and widget suite, ARM64 debug build and five isolated QA integration suites. See [results and scope](PHASE_8_QA.md).
- [ ] Open a photo and video from Collections and filtered Search, return to the previous grid position, switch tabs and repeat offline. Check startup after force-stop, during backup and after an interrupted download. Record profile measurements separately from debug checks.
- [ ] Keep the regular app update until after the QA checks below. Do not clear user storage. Use approved test media for live Telegram transfers.

## UX 8 · Packaging and release

- [x] Compile the debug APK, split ARM64 release APK and App Bundle. Verify debug signing and identify unsigned release artifacts.
- [ ] Verify 16 KiB ELF alignment for TDLib, then run the receiver, startup, upload and playback checks on a 16 KiB device.
- [ ] Confirm release signing identity and version codes. Exercise fresh install, in-place upgrade, first-tap cold launch and rollback with a release-signed QA package. Preserve the regular app and its data.
- [ ] Measure frame pacing, memory, battery and video latency under the [roadmap conditions](MOBILE_UX_ROADMAP.md). Complete the open device and live Telegram checks below.

## UX 3 · Photo viewer

Local verification at [a235189](https://github.com/harshitpal175786/infinityvault/commit/a235189) passed strict analysis and 64 tests. The ARM64 debug APK built. A profile APK installed under the QA package, but the connection dropped before usable measurements came back. The regular app has not received this update. Run the isolated profile with `python3 tool/android_qa.py --device SERIAL --photo-profile`.

- [x] Run `tool/photo_profile.dart` in the QA profile build. Capture all 20 IVPHOTO opens and the final result. Separate first renders from screen-sized renders, cold from warm, and local files from cached and simulated downloads. Check hashes and both prefetch policies. The fixture uses a synthetic 100 ms delay.
- [ ] Exercise real gallery taps, fast swipes, reverse direction, pinch, double-tap, swipe down and the details sheet. Verify no stale image or blank transition. Check large portrait, landscape and rotated originals, uppercase extensions, unavailable files, low storage and offline retry.
- [ ] Measure peak and post-close memory and verify active viewer and editor files survive cache pressure. Verify editing a remote image fetches the original, saves a separate full-size copy, and cancellation leaves the original checksum unchanged.
- [ ] With an approved Telegram fixture, confirm prioritization and deduplication, downloaded SHA-256, retry after network loss and no speculative transfers on mobile data or metered Wi-Fi. Verify Android network detection on real networks. The simulated check does not cover these.
- [ ] Install the intended regular APK with `adb install -r` after confirming package identity and recording the first-install timestamp. Verify the timestamp is unchanged, cold start succeeds on the first tap and Telegram reconnects. Repeat opening during a scheduled backup.

## UX 4 · Video

- [ ] Run formatting checks, strict analysis, Flutter tests and the ARM64 build. Verify the Media3 dependencies, Android provider and the Dart channel compile together.
- [ ] Measure first frame and seek time for large remote MP4s with metadata at both ends, MOV and MKV. Record bytes transferred before playback. Seek beyond the current buffer and reverse rapidly. Measure whether in-flight reads finish after a seek or close. Verify stale results are ignored, missing byte ranges never render, and unsupported sources use complete-file fallback.
- [ ] Check network loss, timeouts, corrupt files, retry, app backgrounding, switching pages and closing during reads. Verify no lingering players or file descriptors.
- [ ] Generate landscape and portrait previews on hardware. Check MP4 metadata placement for fast start, H.264/AAC output, dimensions, audio sync, low storage, interrupted export and recovery. Compare original hashes before and after. Verify switching between preview and original keeps position, play state and mute.
- [ ] Record device, build, results and remaining issues in [project status](PROJECT_STATUS.md) before marking UX 4 passed.

## UX 5 · Collections, memories and search

- [ ] Run the new cases in `test/database/media_repository_test.dart` for 206 mixed OCR and metadata matches, privacy and duplicate review. Confirm existing album, tag, gallery and search widget coverage still passes. Check SQLite JSON and window functions, the OCR table upgrade and removal of OCR rows on permanent deletion of synthetic data.
- [ ] Browse folders, Downloads, Screenshots, Videos and Recently added. Include duplicate last folder names, paths with trailing slashes, missing paths and imports with old capture dates. Test denied, limited and full Android media access. Opening Collections must never enable backup or request broader permissions by itself.
- [ ] Create and rename an album, remove media, filter by tag and album together and open items past 200 in albums, favorites and search. Try equal timestamps, both sort directions, a rapid query change, first and last pages, retry and pull to refresh. Check phone and tablet layouts, large text, keyboard and dark mode.
- [ ] Swipe through On this day and yearly highlights at local midnight and around New Year. Confirm one representative per month with favorites preferred. Archive, trash and lock fixtures while tabs are retained. Verify counts, covers, folder lists, camera options, memories, duplicate groups, OCR matches and thumbnails hide private items. Verify unlock is required and restoring a fixture makes it visible again.
- [ ] Test local screenshot OCR in airplane mode. Include empty images, unavailable originals, unsupported files and remote-only rows. Cancel during a scan, resume after restart and confirm completed rows are skipped. Confirm no original downloads and no duplicate results. Test literal percent and underscore, date boundaries, place text, GPS, favorite, type, camera, album and tag filters together.
- [ ] Use synthetic exact duplicates and same-name files with different hashes. Cancel review, change group membership during review, keep a non-oldest copy and restore from Trash. Confirm no source or Telegram deletions. Check conflicting sizes, missing hashes and private duplicates.
- [ ] Record the combined results and unverified cases in [project status](PROJECT_STATUS.md) before sign-off.

## UX 6 · Backup, storage and recovery

Use only disposable QA originals with known hashes on an isolated test account for removal and recovery. Keep personal data out of cleanup testing.

- [ ] Run the updated Utilities widget and cleanup regression cases. Compile the Android service, check manifest registration and test Android 8, 13 and 15 or newer. Check notification permission granted and denied, screen-off transfers, foreground start failure, system timeout, task removal and relaunch. Confirm no ongoing notification after completion or failure.
- [ ] Compare dashboard and notification counts to Drift during import, retries, disconnect, reconnect and failed transfers. Pause and resume from both surfaces. Verify an active file can finish, the next waits, and pause survives restart. Check Wi-Fi, metered networks, charging and connectivity changes mid-batch.
- [ ] Overlap WorkManager with a manual batch and cold launch. Confirm one TDLib receiver and one upload per item. Interrupt an upload, restart and check recovery of missing jobs, thumbnails and duplicate references.
- [ ] Fill the original download cache past 500 MiB. Verify least-recently-used order, deferred eviction and protection of active downloads, viewer, editor, export and temporary files. Compare category previews and refreshed totals with actual files. Keep camera originals and TDLib storage intact. Check cancellation, symlinks, concurrent writes, already-removed files, offline browsing and thumbnail regeneration. Benchmark JPEG against WebP before changing formats.
- [ ] On test fixtures only, verify refusal for a missing, stale, cached, partially downloaded or replaced Telegram file, wrong account, mismatched hash, edited caption, timeout, disconnection, low storage, changed local file, active viewer, locked record, external path, symlink and cancellation. Check itemized results and remaining disk usage including TDLib. Verify a successful removal keeps both thumbnails and the remote message, survives restart as remote-only, and redownloads byte-for-byte. Confirm removing one duplicate never deletes a shared remote original.
- [ ] Check integrity, export metadata, restore twice into an isolated database and compare media hashes, album and tag memberships, totals and visibility. Record device, build, logs, measurements and unresolved issues before marking UX 6 passed.

## UX 7 · Offline Places and manual organization

- [ ] Run the new database cases in test/database/media_repository_test.dart. Check new installs and upgrades from UX 6. Verify startup, the manual link table, the size index and opening existing libraries. Verify new imports and retries create no face jobs and existing OCR still works.
- [ ] With networking disabled, open Places, pinch, pan, zoom, reset, center a group and compare each marker count with its paginated results. Include close and distant points, poles, longitude boundaries, invalid coordinates, zero pairs, missing EXIF and locations without nearby city names. Confirm no map requests or location permission prompts. Measure pan frame times with 10,000 geotagged items.
- [ ] Select multiple photos and videos, tag a person, repeat, rename, search, remove some tags and reopen. Verify no faces or embeddings are created. Check old snapshots, new metadata backup and repeated isolated restore. Verify linked names and visible counts across lock, archive, trash, permanent deletion and restoration.
- [ ] Test consecutive local days across time zones, month and year boundaries, daylight saving, single days, gaps and runs longer than 14 days. Confirm suggestions do not create albums until saved. Check duplicate names, rollback and no duplicate original files.
- [ ] Check monthly and yearly favorites, full-month navigation, camera model and manufacturer fallback, Screenshots and Downloads, size filters and equal-size pagination. Compare totals including remote items. Check retained tabs, small screens, large text, both themes and invalidation after changing visibility.
