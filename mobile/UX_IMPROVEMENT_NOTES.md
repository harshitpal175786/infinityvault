# InfinityVault Mobile — Live Telegram Device Check & UX Improvement Notes

> **Device inspected:** `001186478009300` (`Nothing CMF Phone 1` / `A015`, `arm64-v8a`, PID `17876`)
> **Build tested:** Debug ARM64 APK (`app-debug.apk`) with live Telegram account connected.

---

## 1. Live Device Health & Storage Snapshot

| Area | Measured Size / State | Assessment |
|---|---|---|
| SQLite DB (`app_flutter/db/`) | `712 KB` | Healthy, compact |
| Vault Uploads (`app_flutter/uploads/`) | `4 KB` (empty) | Zero duplicated camera-roll bloat |
| Local Thumbnails (`files/thumbnails/`) | `8.6 MB` | Very healthy (micro + 400px JPEGs) |
| Remote Original Cache (`cache/telegram_cache/`) | `584 KB` | Well below `500 MB` LRU cap |
| TDLib Engine Data (`files/tdlib/`) | `16.3 MB` (`12.8 MB` DB + `3.5 MB` files) | Normal for connected session |
| Crashes / Fatal Logs (`AndroidRuntime:E`, `flutter:E`) | **0 errors** | Stable |
| GPU Memory (`GL mtrack` via `dumpsys meminfo`) | **`252.7 MB`** | **Needs tuning** (see P0 below) |
| Total Process PSS | **`690 MB`** (debug build) | **Needs tuning** (see P0 below) |
| Frame Pacing (`logcat`) | Repeated `BLASTBufferQueue: max frames 7` during fast flings | **Needs tuning** (see P0 below) |

---

## 2. Feature Check Summary (Post-Telegram Connection)

### Working & Verified on Real Hardware
- **TDLib Session & Connection:** Live session initialized (`files/tdlib` active), zero `AndroidRuntime:E` / `flutter:E` crashes, all 5/5 real-device integration suites passed (`foundation_and_db_test`, `phase3_gallery_test`, `phase4_viewer_test`, `phase5_albums_search_test`, `phase6_telegram_test`).
- **Thumbnails & Grid:** Thumbnails stored cleanly on disk (`8.6 MB` total) with instant blur-up micro thumbnails and 4-worker LIFO remote fetching.
- **No Storage Duplication:** `app_flutter/uploads/` is `4 KB`, confirming device-folder indexing references camera-roll paths directly instead of copying gigabytes.
- **Organization & Recovery:** Albums, Tags, Search (+ OCR index table), Favorites, Archive, Trash, Locked Folder (`local_auth` + PIN), Free Up Device Space, and non-destructive Photo Editor all pass automated unit/widget/integration checks (`47/47` unit + `5/5` device tests).

### Ready for Manual Live-Account Spot Check
- Tapping **Restore from Telegram** / **Sync Queue Now** on `/telegram` to verify live message count & progress feedback.
- Opening a **cloud-only photo** (`remote_only`) to watch the `Loading full-res… XX%` indicator and verify exact sharpness after download.
- Opening **Settings → Device Folder Auto-Backup** and **Settings → Locked Folder** (biometrics/PIN).
- Testing **Edit photo** (`tune` icon) and **Scan text (OCR)** on a real receipt/screenshot inside `MediaViewerScreen`.

---

## 3. Prioritized UX & Performance Notes

### P0 — Memory & Scroll Smoothness (High Impact, Observed Live)
1. **Evict Full-Res Textures After Closing `MediaViewerScreen` & Cap `imageCache`:**
   - Opening several 12–50 MP full-resolution originals keeps huge uncompressed RGBA textures in GPU memory (`GL mtrack` hit **252.7 MB**).
   - **Fix:** Set `PaintingBinding.instance.imageCache.maximumSizeBytes = 64 * 1024 * 1024` (64 MB) and `maximumSize = 300` on startup, and evict full-res viewer `FileImage` entries when leaving `MediaViewerScreen`.
2. **Eliminate Per-Build `existsSync()` Calls in `MediaTile`:**
   - `MediaTile` calls synchronous filesystem `stat()` on the UI thread during scroll flings, contributing to `BLASTBufferQueue` frame drops on 120 Hz screens.
   - **Fix:** Maintain a small in-memory `Set<String>` of known-existing thumbnail IDs (populated asynchronously / on `thumbnailReadyStream`).
3. **Test Smoothness in `--profile` / `--release` Build:**
   - `app-debug.apk` uses Dart JIT + extra assertions (`143 MB` `flutter_assets`). Profiling in `--profile` mode will immediately show real 60–120 fps scroll pacing.

### P1 — Telegram Sync & Thumbnail UX
4. **Show Clear Sync Summary Pill on Gallery Home:**
   - Right now, users tap into Settings/Telegram to see how many items are still queued vs backed up. A subtle header status chip (`"All backed up"` / `"12 uploading…"`) boosts trust immediately (matching Immich & Google Photos).
5. **Pre-fetch Adjacent Viewer Photos:**
   - When opening photo `N` in `MediaViewerScreen`, silently start downloading photo `N-1` and `N+1` into `telegram_cache/` so swiping left/right feels instantaneous.
6. **Auto-Retry Failed Remote Thumbnails on Pull-to-Refresh:**
   - Currently `_failedThumbIds` in `TelegramMediaCache` blacklists failed IDs for the session until cleared. Automatically calling `cache.clearFailedCache()` on pull-to-refresh recovers transient cellular drops seamlessly.
7. **Switch Thumbnails from JPEG → WebP (`quality 75`) & `RGB_565`:**
   - Cuts `files/thumbnails/` disk size by ~25–35% and halves temporary native decode RAM in `MainActivity.kt`.

### P2 — Everyday UX Polish
8. **Empty/First-Time OCR & Backup Prompts:**
   - Add a one-tap `"Scan recent screenshots for text"` button inside `SearchScreen` so users discover OCR search without opening each image manually.
9. **Add a Real Cache Manager in `/utilities` (Phase 9):**
   - Display exact sizes for `thumbnails/` (`8.6 MB`), `telegram_cache/` (`584 KB`), and `tdlib/` (`16.3 MB`) with safe one-tap Clear buttons for disposable caches only.
10. **Keep TDLib & Plugin Upgrades Tracked:**
    - Gradle warns that `photo_manager` and `workmanager_android` still apply the legacy Kotlin Gradle Plugin (KGP). Upgrade them once versions with Built-in Kotlin support ship.
