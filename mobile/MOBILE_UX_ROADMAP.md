# InfinityVault Android · Google Photos experience roadmap

**Status** — UX 1 and UX 2 checks passed. UX 3 is implemented with device verification pending. UX 8 verification is in progress. See the [Phase 8 QA report](PHASE_8_QA.md) for the tested scope and release limitations. See the [combined UX 3–7 checklist](ANDROID_TEST_BACKLOG.md). The [UX 2 checkpoint](https://github.com/harshitpal175786/infinityvault/commit/f70bd1a) includes the startup and scrubber fixes.

This is the execution order for upcoming mobile work. UX numbers are separate from the original migration phases. Video work moves to UX 4, discovery to UX 5 and 7, utilities to UX 6, and release to UX 8. Keep InfinityVault branding, Flutter, Drift, Riverpod and Telegram Saved Messages. Leave the web and Python projects unchanged.

| Phase | What the user should notice | Status |
|---|---|---|
| UX 1 | Photos, Collections and Search are one tap away | Passed |
| UX 2 | Fast scrolling and reliable multi-select | Passed |
| UX 3 | Immediate photo preview with full detail on zoom | Local checks passed, Android verification pending |
| UX 4 | Earlier video playback and responsive seeking | Compiled, device playback pending |
| UX 5 | Easier discovery across albums, dates, folders and text | Local checks passed, device verification pending |
| UX 6 | Clear backup status, safe cleanup and recovery | Local checks passed, device verification pending |
| UX 7 | Offline Places, manual People and smart organization | Local checks passed, device verification pending |
| UX 8 | Verified Android release | In progress |

## Feature coverage

The current state describes the starting code. Each phase includes verification of existing behavior alongside new work.

| Feature | Current state | Phase and deliverable |
|---|---|---|
| Photo editor and OCR | Basic | UX 3 verifies full-quality editing and saving a copy. UX 5 adds batch screenshot OCR and filtered search. |
| 500 MB original download cache | Implemented | UX 6 verifies the 500 MiB eviction target and protects active files. |
| Upload progress notifications | Implemented | UX 6 connects progress and actions to the live upload queue. |
| Foreground backup service | Incomplete | UX 6 adds Android foreground execution for long backups. |
| Progressive video playback | Pending | UX 4 tests partial downloads and seeking before the full file arrives. |
| Video proxy generation | Pending | UX 4 generates 720p previews and supports switching to the original. |
| Advanced memory optimization | Pending | UX 2 tunes grid decoding and cache limits. UX 3 releases unused viewer images. |
| Manual People tags | Local checks passed, device verification pending | UX 7 links names to items manually. Face recognition is deferred. |
| Explore and offline map | Local checks passed, device verification pending | UX 5 adds Explore inside Collections. UX 7 adds an offline Places map. |
| Advanced cache manager | Pending | UX 6 adds live storage totals and selective cleanup in Utilities. |

## UX 1 · Navigation and visual foundation

1. Capture the current gallery, viewer and navigation on a phone. Record a profile baseline using the procedure below before changing the UI.
2. Reconfigure the existing indexed router and dashboard for **Photos · Collections · Search**. Keep the tablet navigation rail. Retain the existing gallery, albums and search paths. Move Settings and Telegram controls into a profile sheet with a branded fallback avatar. Remove unfinished Explore and People destinations from primary navigation.
3. Simplify Photos to a compact header, import action, backup status and profile. Put sort and grid controls in view options. Preserve memories, date groups, pinch, scrubber and multi-select. Keep images edge-to-edge with narrow gaps.
4. Extend the albums screen with Favorites, Archive, Trash and Locked Folder shortcuts. Make Search a persistent tab with a prominent search field and expandable filters. Keep album detail, import, edit and backup flows reachable.
5. Use shared Material 3 colors, type, spacing and touch targets across light and dark themes. Preserve the InfinityVault mark.

**Pass when** switching tabs preserves the visible photo, search query and collection position. Back returns from details to the correct tab. Test small phones, wide layouts, large text, both themes and empty libraries. Update navigation-dependent widget and Android tests, including the existing albums, search and Telegram flows. Check that returning to a retained tab after locking an item cannot expose its thumbnail.

## UX 2 · Gallery, selection and memory

- Replace tile-build filesystem checks with asynchronously populated thumbnail availability, updated on generation, download, deletion and cache clearing. Retry failed previews on refresh. Keep offline thumbnails available.
- Prioritize visible cells, avoid rebuilding the grid for individual downloads and limit decoding to tile dimensions. Trial a 64 MiB / 300-entry Flutter image cache and release unused viewer images. Measure before adopting the limits.
- Add long-press and drag selection with edge scrolling. Preserve the visible anchor through density changes, date jumps and return from the viewer.

**Pass when** rapid flings and reverse scrolling show the correct tiles, selection spans date boundaries, missing files recover and cached previews work offline. Compare missed frames and memory against the same baseline. Require an improvement in missed frames or sustained memory without regression in the other metric.

## UX 3 · Photo opening, full-resolution viewing and editing

- Reuse the tapped thumbnail until the next image frame is ready. Prefer the local original, then cached original, then Telegram. Show a screen-sized decode first and use original detail for zoom. Editing and export always use the original.
- Give the active photo download priority. After paging settles, prefetch at most one neighboring photo in each direction on unmetered connections. Deduplicate requests, discard stale results and protect active files from eviction.
- Keep progress, retry, focal zoom, swipe-up details and swipe-down dismissal. When offline, show the available preview and explain when the original is unavailable.

- Release unused full-resolution decodes when leaving the viewer. Keep the editor on the original file. If only a thumbnail is available, offer to fetch the original before editing.

**Pass when** local, cached and remote opens display the correct image without blank transitions. Test rapid swiping, uppercase extensions, failed downloads and large photos. Measure tap-to-preview and tap-to-sharp separately. Compare the downloaded original against a known fixture checksum. Test crop, rotate, flip, brightness and contrast. Saving must create a separate copy, canceling must create none, and both paths must preserve the original checksum.

## UX 4 · Video startup and seeking

- First test TDLib offset and length requests with a seekable Android player source. Measure first frame and seek latency on a large remote video, including MP4 files with metadata near the end. Retain complete-file playback as a fallback.
- If the range test succeeds, integrate buffered playback, seek cancellation and retry. Otherwise record the limitation and ship local preview support separately. A locally generated preview alone cannot accelerate the first uncached remote open.
- Generate disposable 720p H.264/AAC MP4 previews from available originals using a serial Media3 worker. Reuse the existing proxy state and player. Switch Preview / Original at the same timestamp and preserve the original bytes.

**Pass when** supported remote fixtures play before the complete file arrives and seek outside the current buffer. Test local playback, interrupted transfers, corrupted files, unsupported formats, playback after restart and fallback. Report progressive playback as pending if only the fallback passes.

## UX 5 · Collections, memories and search

**Implementation pending verification.** Collections uses indexed folder paths. Choose folders to back up opens Android backup settings. Yearly highlights select one visible item per local month and favor starred media. Search uses 90-item pages. Place text matches folders and descriptions. GPS presence is a separate filter. Offline map search remains in UX 7.

- Add device folders, videos and screenshots to Collections. Add an Explore section there for recently added items, tags, memories and duplicates. Open a memory as a swipeable group. Keep album creation and editing available. Route duplicate cleanup through reversible Trash.
- Paginate search and apply the same date, type, tag, location and visibility filters to metadata and OCR matches. Offer a one-tap local screenshot text scan with progress and cancellation.
- Centralize locked, archived and trashed visibility rules across results, counts, covers and memories. Require unlock before displaying private content.

**Pass when** a match beyond the first 200 items is reachable, combined filters work for OCR and metadata, canceled scans resume without duplicate entries and hidden items stay out of public surfaces. Test offline and with limited media permission.

## UX 6 · Backup, device space and recovery

**Implementation pending verification.** Open Profile → Backup status and Settings → Utilities & Diagnostics. Test Free Up Device Space against disposable fixtures before using it with personal data. A check of message availability alone cannot authorize removing an original.

- Show pending, uploading, paused, failed, disconnected and complete states from the actual queue. Open details from the profile sheet.
- Implement an Android foreground backup service for long user-started batches. Keep scheduled discovery in WorkManager. Use one upload queue across both paths, respect network and charging preferences, and connect the existing progress notification to queue counts, pause and resume.
- Before deleting an app-owned upload, check that the remote original can be retrieved and matches the local checksum. Recheck the file before removal. Skip on missing proof, account mismatch, timeout or offline state. Keep external camera-roll originals and offline thumbnails. Show a confirmation and itemized outcome. Until verified, exclude cleanup from live-data testing.
- Replace the Utilities placeholder with a cache manager, integrity checks and metadata recovery. Show live totals for downloaded originals, thumbnails and video proxies. Report TDLib storage separately. Preview reclaimable space per category, warn before removing offline previews and refresh totals after cleanup. Benchmark WebP against JPEG before changing thumbnail formats.

**Pass when** a screen-off backup reports accurate progress, notification controls match the app, and interrupted backup resumes without duplicates. Test denied notification permission and network changes. Verify an inaccessible or mismatched remote file prevents deletion and repeated restore into an isolated database preserves fixture metadata. Fill the original cache past 500 MiB and verify least-recently-used eviction, accurate totals and protection of active files and source originals.

## UX 7 · Offline Places and manual organization

- Collections → Explore includes Places, People, Trips and Cameras. The offline world overview uses [Natural Earth data](assets/map/README.md) and GPS coordinates already indexed in Drift. The map groups items into smaller cells on zoom. A nearby city label is approximate.
- Select media in Photos and tap the person icon to add a name. Search includes manual names. People supports renaming and removing tags. Manual links use a separate table and are included in new Telegram metadata snapshots. New items and retries no longer schedule face jobs. Face recognition, object labeling and AI search are deferred. Existing OCR remains available.
- Trips suggests groups of 2–14 consecutive local capture dates. Saving an album requires confirmation. Memories → Monthly shows one highlight per active day, preferring favorites, and opens the full month on request. The yearly highlights, Screenshots and Downloads views from UX 5 remain available.
- Cameras groups by model with manufacturer fallback. Large files lists visible media by original size and includes remote originals. Local reclaimable space remains in Utilities.

**Pass when** the [UX 7 checks](ANDROID_TEST_BACKLOG.md) succeed offline, with protected fixtures, across restore and with a large library.

## UX 8 · Android release verification

- Run database upgrade, recovery, permission, offline, process restart and low-storage tests. Exercise a fresh install and an upgrade from the checkpoint using isolated test data.
- Repeat performance measurements, verify accessibility and inspect battery use during backup. Test the full flow from import through backup, restore and playback.
- Produce the release APK and AAB with configured signing, plus a QA report listing supported formats, known limitations and rollback steps. Keep signing material outside Git.

**Pass when** all mandatory tests pass, the release build installs and launches, and outstanding device or Telegram limitations are explicitly recorded. Do not claim untested flows as verified.

## Verification at every phase

- Work from the checkpoint on a development branch. Run targeted tests after each change, then run the following from `mobile/`.

```sh
dart format --output=none --set-exit-if-changed lib test integration_test
flutter analyze --fatal-infos --fatal-warnings
flutter test --no-pub -j 2
```

- Run affected Android suites with `python3 tool/android_qa.py --device <device-id> <suite>_test.dart` and all suites before release. Use isolated credentials, storage and synthetic media. Record live Telegram checks separately from mocked tests. Never wipe the user's library.
- For performance comparisons use `flutter run --profile -d <device-id>` on the same phone, refresh rate and network. Use a repeatable 10,000-item timeline with local, cached and remote fixtures. Run three passes of scrolling, 20 photo opens and five video starts. Separate cold and warm caches. Record missed-frame percentage, peak and post-close PSS, preview and sharp-image times, first video frame and seek latency. Keep debug measurements separate.
- Record results, device/build, skipped checks and outstanding issues in [PROJECT_STATUS.md](PROJECT_STATUS.md). Mark a phase passed only after its acceptance checks succeed. Create a checkpoint before beginning the next phase.
