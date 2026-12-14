# InfinityVault — Database Migration Specification (SQLite → Drift)

> Exact schema audit of `backend/app/db.py` (lines 42–243) and its equivalent **Drift** schema, indexes, migrations, and portability rules.

---

## 1. Existing SQLite Schema (`backend/app/db.py`)

The existing database contains **12 tables** and **6 secondary indexes**:

1. `telegram_connections` — Encrypted Telethon session & Telegram user identity (`client_id` PK).
2. `media_items` — Primary asset table (30 columns after additive migrations: core metadata, EXIF GPS/camera/lens, `local_path`, `checksum`, `telegram_message_id`, state columns `upload_status`, `file_state`, `thumb_state`, `proxy_state`, `integrity_state`, flags `is_favorite`, `is_archived`, `trashed_at`, `description`, `folder_path`).
3. `upload_jobs` — Persistent upload queue (`media_id` UNIQUE FK → `media_items.id` CASCADE).
4. `albums` — Album metadata + `origin_group` for Telegram grouped media (`UNIQUE(client_id, name)`).
5. `album_media` — Many-to-many join (`PRIMARY KEY(album_id, media_id)`).
6. `tags` — Tag names (`UNIQUE(client_id, name)`).
7. `media_tags` — Many-to-many join (`PRIMARY KEY(media_id, tag_id)`).
8. `people` — Clustered identities (`name`, `cover_face_id`, `face_count`, `is_hidden`).
9. `faces` — Detected face bounding boxes + L2-normalized embedding BLOB (`embedding`, `embedding_dim`).
10. `face_jobs` — Persistent face-analysis queue (`media_id` UNIQUE FK → `media_items.id` CASCADE).
11. `app_settings` — Key/value store (`PRIMARY KEY(client_id, key)`), including backup timestamps & `changes_since_backup`.
12. `thumbnail_jobs` — Persistent thumbnail generation queue (`media_id` UNIQUE FK → `media_items.id` CASCADE).

---

## 2. Drift Schema Design (`schemaVersion = 1`)

### Key Improvements for Android / Drift
- **Foreign keys enabled on every open:** `PRAGMA foreign_keys = ON` + `PRAGMA journal_mode = WAL` (Write-Ahead Logging for concurrent UI reads while background workers write!).
- **Single-owner simplification:** Preserve `clientId` column with default `'owner'` so metadata backup JSON (`export_metadata` / `import_metadata`) remains **100% backward-compatible** with desktop InfinityVault backups!
- **Additional Indexes for Mobile Scale:**
  - Keep existing:
    - `media_items_client_time ON media_items(client_id, capture_time DESC)`
    - `media_items_client_state ON media_items(client_id, is_archived, trashed_at, is_favorite)`
    - `media_items_client_checksum ON media_items(client_id, checksum)`
    - `upload_jobs_status ON upload_jobs(status, updated_at)`
    - `thumbnail_jobs_status ON thumbnail_jobs(status, updated_at)`
    - `face_jobs_status ON face_jobs(status, updated_at)`
    - `faces_client_media ON faces(client_id, media_id)`
    - `faces_person ON faces(person_id)`
    - `people_client ON people(client_id, face_count DESC)`
  - Add for mobile performance:
    - `media_items_telegram_msg ON media_items(client_id, telegram_message_id)` (speeds up idempotent restore & integrity checks)
    - `media_items_created_at ON media_items(client_id, created_at DESC)` (speeds up Recently Added)
    - `media_items_gps ON media_items(client_id, latitude, longitude)` (speeds up Places / Geo Points)

---

## 3. Exact Column Mapping (Parity Check)

### `media_items`
| SQLite Column | Drift Type | Default / Constraint | Notes |
|---|---|---|---|
| `id` | `TextColumn` | PK (UUID v4) | |
| `client_id` | `TextColumn` | default `'owner'` | Preserved for backup JSON parity |
| `original_name` | `TextColumn` | NOT NULL | |
| `media_type` | `TextColumn` | CHECK (`photo` / `video`) | |
| `mime_type` | `TextColumn` | NOT NULL | |
| `size_bytes` | `IntColumn` | NOT NULL | |
| `capture_time` | `TextColumn` | NOT NULL (ISO-8601 UTC) | Cursor pagination primary key |
| `capture_source` | `TextColumn` | NOT NULL | `'Original capture time'` / `'File date fallback'` / `'Telegram'` |
| `width` | `IntColumn` | nullable | |
| `height` | `IntColumn` | nullable | |
| `duration` | `RealColumn` | nullable | Seconds (videos) |
| `local_path` | `TextColumn` | NOT NULL | Relative path inside app storage, or `uploads/__missing__` |
| `checksum` | `TextColumn` | nullable | Lowercase hex SHA-256 |
| `telegram_message_id` | `IntColumn` | nullable | Saved Messages ID |
| `upload_status` | `TextColumn` | NOT NULL | `queued` / `waiting_for_telegram` / `uploading` / `backed_up` / `failed` |
| `upload_error` | `TextColumn` | nullable | |
| `upload_attempts` | `IntColumn` | default `0` | |
| `is_favorite` | `BoolColumn` / `IntColumn` | default `0` | |
| `is_archived` | `BoolColumn` / `IntColumn` | default `0` | |
| `trashed_at` | `TextColumn` | nullable | Soft-delete timestamp |
| `description` | `TextColumn` | default `''` | |
| `folder_path` | `TextColumn` | nullable | |
| `latitude` | `RealColumn` | nullable | |
| `longitude` | `RealColumn` | nullable | |
| `camera_make` | `TextColumn` | nullable | |
| `camera_model` | `TextColumn` | nullable | |
| `lens_model` | `TextColumn` | nullable | |
| `file_state` | `TextColumn` | default `'present'` | `present` / `missing` / `recovering` |
| `thumb_state` | `TextColumn` | default `'pending'` | `pending` / `running` / `ready` / `failed` / `skipped` |
| `proxy_state` | `TextColumn` | default `'pending'` | `pending` / `running` / `ready` / `failed` |
| `integrity_state` | `TextColumn` | nullable | `ok` / `missing` / null |
| `integrity_checked_at` | `TextColumn` | nullable | |
| `created_at` | `TextColumn` | NOT NULL | |
| `updated_at` | `TextColumn` | NOT NULL | |

### `faces` & `people`
- `faces.embedding`: `BlobColumn` (`Uint8List`) containing raw little-endian IEEE-754 `float32` bytes (`Float32List` view), identical to Python's `numpy.float32.tobytes()`.
- `faces.person_id`: nullable FK → `people.id` with `ON DELETE SET NULL`.
- `people.is_hidden`: `BoolColumn` default `false`.

---

## 4. Cursor Pagination Parity

Existing `db.list_media_page()` uses opaque base64 keyset cursors on `(capture_time, id)`:
- **Newest first (`sort == 'newest'`):** `WHERE (capture_time < :c_time) OR (capture_time = :c_time AND id < :c_id) ORDER BY capture_time DESC, id DESC LIMIT :limit + 1`
- **Oldest first (`sort == 'oldest'`):** `WHERE (capture_time > :c_time) OR (capture_time = :c_time AND id > :c_id) ORDER BY capture_time ASC, id ASC LIMIT :limit + 1`
- Fetch `limit + 1` rows; if `rows.length > limit`, emit `nextCursor` from item `limit - 1`. This avoids `OFFSET` drift when background imports or restores add rows mid-scroll.

---

## 5. Transaction & Concurrency Rules
1. Wrap multi-table mutations (`create_media` + job enqueue, `merge_people`, `replace_faces_for_media`, `import_metadata`, `delete_person`) in `db.transaction(() async { ... })`.
2. On app boot (`beforeOpen` / startup initializer), reset any jobs stuck in `'running'` or `'uploading'` back to `'queued'`/`'pending'` (mirroring `reset_interrupted_jobs()`, `reset_interrupted_thumbnail_jobs()`, `reset_interrupted_face_jobs()`).
3. **Metadata Backup JSON Compatibility:** Keep the exact JSON keys produced by `db.export_metadata()` (`exported_at`, `client_id`, `media`, `albums`, `album_media`, `tags`, `media_tags`, `people`) so a user migrating from the desktop Python app to the Android app can restore their Saved Messages metadata backup seamlessly!
