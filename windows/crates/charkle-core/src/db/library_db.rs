//! SQLite WAL + FTS5 + Chinese pinyin + CIELAB + vector + CRDT storage engine.
//!
//! Mirrors `Sources/CharkleCore/Database/LibraryDatabase.swift` and
//! `Sources/CharkleCore/Sync/SyncOperations.swift` 1:1 with schema `user_version = 2`.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::Mutex;

use chrono::{DateTime, TimeZone, Utc};
use rusqlite::types::Value as SqlValue;
use rusqlite::{params, Connection, OptionalExtension};
use serde::de::DeserializeOwned;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use uuid::Uuid;

use crate::models::core::PermanentDeleteResult;
#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum PermanentDeleteScope {
    TrashedOnly,
    Deduplication,
}
use crate::db::search_text;
use crate::error::{CoreError, CoreResult};
use crate::models::core::{
    AssetBatchPatch, AssetRecord, AssetRichMetadata, FilterCriteria, FolderAssignment,
    FolderRecord, LabColor, MediaKind, QuickJumpKind, QuickJumpMatch, SmartFolderRecord, SortOrder,
    TagCount,
};
use crate::models::document::StructuredDocumentPayload;
use crate::models::media::{cosine_similarity, AssetVector, EmbeddingPrecision};
use crate::models::moodboard::{BoardNodeKind, MoodboardDocument};
use crate::models::sync::{
    tag_map, AssetChanges, BoardChanges, DeletedAssetFingerprint, DeletedFolderFingerprint,
    DriveSyncConfig, DriveTransportMode, RemoteDriveFile, SyncClocks, SyncContentConflict,
    SyncOperation, SyncOperationChange, SyncStamp,
};
use crate::sync::MOUNTED_PATH_ID_PREFIX;
use crate::wire::swift_codec::{canonical_json_bytes, format_swift_uuid, SyncFields};

const SCHEMA_VERSION: i32 = 2;
const DOCUMENT_CACHE_SCHEMA_VERSION: i32 = 1;
const SMART_FOLDERS_STATE_KEY: &str = "smart_folders.v1";

const INITIAL_SCHEMA: &str = r#"
CREATE TABLE assets (
    id TEXT PRIMARY KEY,
    drive_id TEXT UNIQUE,
    content_hash TEXT NOT NULL,
    folder_id TEXT,
    kind TEXT NOT NULL,
    shape TEXT NOT NULL,
    title TEXT NOT NULL,
    rating INTEGER NOT NULL,
    size INTEGER NOT NULL,
    created REAL NOT NULL,
    pinned INTEGER NOT NULL,
    trashed INTEGER NOT NULL,
    payload BLOB NOT NULL
);
CREATE INDEX assets_folder ON assets(folder_id, trashed);
CREATE INDEX assets_recency ON assets(trashed, created DESC);
CREATE VIRTUAL TABLE assets_fts USING fts5(
    title, fileName, notes, tags, ocrText, aiDescription, sourceDomain, pinyin, initials,
    tokenize='unicode61 remove_diacritics 2', prefix='2 3 4'
);
CREATE TABLE asset_tags (
    asset_id TEXT REFERENCES assets(id) ON DELETE CASCADE,
    tag TEXT NOT NULL COLLATE NOCASE,
    PRIMARY KEY(asset_id, tag)
);
CREATE INDEX asset_tags_lookup ON asset_tags(tag, asset_id);
CREATE TABLE asset_colors (
    asset_id TEXT REFERENCES assets(id) ON DELETE CASCADE,
    l REAL NOT NULL,
    a REAL NOT NULL,
    b REAL NOT NULL
);
CREATE INDEX asset_colors_asset ON asset_colors(asset_id);
CREATE TABLE asset_vectors (
    asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
    feature_print BLOB,
    embedding BLOB,
    precision INTEGER,
    embedding_model TEXT
);
CREATE TABLE folders (
    id TEXT PRIMARY KEY,
    drive_id TEXT,
    payload BLOB NOT NULL
);
CREATE TABLE boards (
    id TEXT PRIMARY KEY,
    pinned INTEGER NOT NULL,
    payload BLOB NOT NULL
);
CREATE TABLE board_assets (
    board_id TEXT REFERENCES boards(id) ON DELETE CASCADE,
    asset_id TEXT NOT NULL,
    PRIMARY KEY(board_id, asset_id)
);
CREATE TABLE sync_ops (
    seq INTEGER PRIMARY KEY AUTOINCREMENT,
    payload BLOB NOT NULL
);
CREATE TABLE sync_state (
    key TEXT PRIMARY KEY,
    payload BLOB NOT NULL
);
CREATE TABLE original_cache (
    asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
    accessed_at REAL NOT NULL
);
PRAGMA user_version = 1;
"#;

/// Deterministic RFC-4122 v5-shaped UUID derived from SHA-256 of `key`, matching
/// `DriveFiles.stableUUID(_:)` in Swift byte-for-byte.
pub fn stable_uuid(key: &str) -> Uuid {
    let hash = Sha256::digest(key.as_bytes());
    let mut bytes = [0u8; 16];
    bytes.copy_from_slice(&hash[..16]);
    bytes[6] = (bytes[6] & 0x0F) | 0x50;
    bytes[8] = (bytes[8] & 0x3F) | 0x80;
    Uuid::from_bytes(bytes)
}

#[derive(Debug, Clone, Copy, Default, PartialEq, Eq)]
pub struct MigrationRequeueCounts {
    pub assets: usize,
    pub folders: usize,
    pub boards: usize,
}

/// Thread-safe SQLite-backed library index and CRDT sync journal.
#[derive(Debug, Clone)]
pub struct RemoteLocationUpdate {
    pub asset_id: Uuid,
    pub drive_id: String,
    pub new_filename: Option<String>,
    pub new_folder_id: Option<Uuid>,
    pub update_folder: bool,
    pub clear_hidden: bool,
}

/// Persisted content identity attached to a deleted remote ID / path tombstone so path-based
/// backends (e.g. `LocalFolderTransport`, `MountedVolumeTransport`, iCloud, WebDAV) and
/// concurrent same-ID deletes never erase newly written content at the same remote path or ID.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DeletedRemoteIdentity {
    pub remote_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sha256: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bytes: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub md5: Option<String>,
}

pub struct LibraryDatabase {
    conn: Mutex<Connection>,
}

impl LibraryDatabase {
    /// Opens or initializes a persistent SQLite database at `path`.
    pub fn open(path: &Path) -> CoreResult<Self> {
        if let Some(parent) = path.parent() {
            if !parent.as_os_str().is_empty() {
                std::fs::create_dir_all(parent)?;
            }
        }
        let conn = Connection::open(path)?;
        Self::init_connection(conn)
    }

    /// Opens an isolated in-memory SQLite database for tests.
    pub fn open_in_memory() -> CoreResult<Self> {
        let conn = Connection::open_in_memory()?;
        Self::init_connection(conn)
    }

    fn init_connection(conn: Connection) -> CoreResult<Self> {
        // Disable automatic passive checkpoint on close until the schema version is verified and
        // we commit opening this library — otherwise closing a rejected read-write connection to a
        // future-schema WAL database would checkpoint the newer `-wal` frames into the main file.
        conn.set_db_config(
            rusqlite::config::DbConfig::SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE,
            true,
        )?;
        // Apply only non-writing pragmas first so opening a newer-schema or corrupt database
        // never mutates on-disk header bytes (e.g. switching journal_mode to WAL) before rejection.
        conn.execute_batch("PRAGMA foreign_keys = ON; PRAGMA busy_timeout = 5000;")?;
        let precheck_version: i32 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
        if precheck_version > SCHEMA_VERSION {
            return Err(CoreError::Database(format!(
                "Library schema {precheck_version} requires a newer version of Charkle."
            )));
        }

        conn.execute_batch("PRAGMA journal_mode = WAL; PRAGMA synchronous = NORMAL;")?;
        conn.execute_batch("BEGIN IMMEDIATE")?;
        let res: CoreResult<()> = (|| {
            let version: i32 = conn.query_row("PRAGMA user_version", [], |row| row.get(0))?;
            if version > SCHEMA_VERSION {
                return Err(CoreError::Database(format!(
                    "Library schema {version} requires a newer version of Charkle."
                )));
            }
            if version == 0 {
                conn.execute_batch(INITIAL_SCHEMA)?;
            }
            if version < 2 {
                conn.execute_batch(
                    "CREATE INDEX IF NOT EXISTS assets_hash ON assets(content_hash) WHERE content_hash <> '';
                     PRAGMA user_version = 2;",
                )?;
            }
            // Strictly local visual descriptor cache (never synced into cross-platform asset_vectors.feature_print)
            // plus secondary lookup indexes for fast deletions and pinned-asset filtering.
            conn.execute_batch(
                "CREATE TABLE IF NOT EXISTS local_visual_descriptors (
                    asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
                    fingerprint TEXT NOT NULL,
                    descriptor BLOB NOT NULL
                );
                CREATE TABLE IF NOT EXISTS document_content_cache (
                    asset_id TEXT PRIMARY KEY REFERENCES assets(id) ON DELETE CASCADE,
                    content_hash TEXT NOT NULL,
                    schema_version INTEGER NOT NULL DEFAULT 1,
                    structured_json BLOB NOT NULL,
                    plain_text TEXT NOT NULL,
                    simhash64 INTEGER NOT NULL DEFAULT 0,
                    updated_at REAL NOT NULL
                );
                CREATE INDEX IF NOT EXISTS document_content_cache_hash ON document_content_cache(content_hash);
                CREATE INDEX IF NOT EXISTS board_assets_asset_id ON board_assets(asset_id);
                CREATE INDEX IF NOT EXISTS assets_pinned ON assets(pinned) WHERE pinned <> 0;",
            )?;
            Ok(())
        })();

        match res {
            Ok(()) => {
                conn.execute_batch("COMMIT")?;
                conn.set_db_config(
                    rusqlite::config::DbConfig::SQLITE_DBCONFIG_NO_CKPT_ON_CLOSE,
                    false,
                )?;
                Ok(Self {
                    conn: Mutex::new(conn),
                })
            }
            Err(err) => {
                let _ = conn.execute_batch("ROLLBACK");
                Err(err)
            }
        }
    }

    fn lock_conn(&self) -> CoreResult<std::sync::MutexGuard<'_, Connection>> {
        self.conn
            .lock()
            .map_err(|_| CoreError::Database("SQLite connection mutex poisoned".to_string()))
    }

    /// Executes `work` atomically inside a `BEGIN IMMEDIATE` SQLite transaction.
    pub fn with_transaction<T, F>(&self, work: F) -> CoreResult<T>
    where
        F: FnOnce(&Connection) -> CoreResult<T>,
    {
        let conn = self.lock_conn()?;
        conn.execute_batch("BEGIN IMMEDIATE")?;
        match work(&conn) {
            Ok(value) => {
                conn.execute_batch("COMMIT")?;
                Ok(value)
            }
            Err(err) => {
                let _ = conn.execute_batch("ROLLBACK");
                Err(err)
            }
        }
    }

    pub fn schema_version(&self) -> CoreResult<i32> {
        let conn = self.lock_conn()?;
        Ok(conn.query_row("PRAGMA user_version", [], |row| row.get(0))?)
    }

    // =========================================================================
    // Assets CRUD & FTS5 / CIELAB / Recursive Folder Queries
    // =========================================================================

    pub fn upsert_assets(&self, assets: &[AssetRecord]) -> CoreResult<()> {
        self.with_transaction(|conn| {
            for asset in assets {
                Self::put_asset_conn(conn, asset)?;
            }
            Ok(())
        })
    }

    pub fn put_asset(&self, asset: &AssetRecord) -> CoreResult<()> {
        self.with_transaction(|conn| Self::put_asset_conn(conn, asset))
    }

    pub(crate) fn put_asset_conn(conn: &Connection, asset: &AssetRecord) -> CoreResult<()> {
        let id = format_swift_uuid(&asset.id);
        let old = Self::asset_by_id_conn(conn, asset.id)?;
        let payload = canonical_json_bytes(asset)?;
        let created_unix = asset.created_at.timestamp_millis() as f64 / 1000.0;
        let folder_id_str = asset.folder_id.map(|u| format_swift_uuid(&u));

        conn.execute(
            "INSERT INTO assets VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8, ?9, ?10, ?11, ?12, ?13)
             ON CONFLICT(id) DO UPDATE SET
                drive_id=excluded.drive_id,
                content_hash=excluded.content_hash,
                folder_id=excluded.folder_id,
                kind=excluded.kind,
                shape=excluded.shape,
                title=excluded.title,
                rating=excluded.rating,
                size=excluded.size,
                created=excluded.created,
                pinned=excluded.pinned,
                trashed=excluded.trashed,
                payload=excluded.payload",
            params![
                id,
                asset.drive_file_id,
                asset.content_hash,
                folder_id_str,
                asset.media_kind.raw_value(),
                asset.aspect_shape().raw_value(),
                asset.title,
                asset.rating,
                asset.file_size_bytes,
                created_unix,
                i32::from(asset.pinned_offline),
                i32::from(asset.is_trashed),
                payload,
            ],
        )?;

        if old.as_ref().map(|a| &a.tags) != Some(&asset.tags) {
            conn.execute("DELETE FROM asset_tags WHERE asset_id=?1", params![id])?;
            let mut stmt =
                conn.prepare_cached("INSERT OR IGNORE INTO asset_tags VALUES (?1, ?2)")?;
            for tag in &asset.tags {
                if !tag.is_empty() {
                    stmt.execute(params![id, tag])?;
                }
            }
        }

        if old.as_ref().map(|a| &a.dominant_colors) != Some(&asset.dominant_colors) {
            conn.execute("DELETE FROM asset_colors WHERE asset_id=?1", params![id])?;
            let mut stmt =
                conn.prepare_cached("INSERT INTO asset_colors VALUES (?1, ?2, ?3, ?4)")?;
            for color in &asset.dominant_colors {
                if color.l.is_finite() && color.a.is_finite() && color.b.is_finite() {
                    stmt.execute(params![id, color.l, color.a, color.b])?;
                }
            }
        }

        let cached_doc_text = Self::cached_plain_text_conn(conn, &id, &asset.content_hash)?;
        let fields = Self::search_fields(asset, cached_doc_text.as_deref());
        let old_fields = old
            .as_ref()
            .map(|o| Self::search_fields(o, cached_doc_text.as_deref()));
        if old_fields.as_ref() != Some(&fields) {
            Self::rebuild_fts_row_conn(conn, &id, &fields, old.is_some())?;
        }

        Ok(())
    }

    fn cached_plain_text_conn(
        conn: &Connection,
        asset_id_str: &str,
        expected_content_hash: &str,
    ) -> CoreResult<Option<String>> {
        let row: Option<(String, i32, String)> = conn
            .query_row(
                "SELECT content_hash, schema_version, plain_text FROM document_content_cache WHERE asset_id=?1",
                params![asset_id_str],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?)),
            )
            .optional()?;
        Ok(row.and_then(|(hash, schema_ver, text)| {
            if schema_ver == DOCUMENT_CACHE_SCHEMA_VERSION
                && (expected_content_hash.is_empty() || hash == expected_content_hash)
            {
                Some(text)
            } else {
                None
            }
        }))
    }

    fn rebuild_fts_row_conn(
        conn: &Connection,
        asset_id_str: &str,
        fields: &[String; 7],
        delete_existing: bool,
    ) -> CoreResult<()> {
        let row_id: i64 = conn.query_row(
            "SELECT rowid FROM assets WHERE id=?1",
            params![asset_id_str],
            |r| r.get(0),
        )?;
        if delete_existing {
            conn.execute("DELETE FROM assets_fts WHERE rowid=?1", params![row_id])?;
        }
        let pinyins: Vec<(String, String)> = fields
            .iter()
            .map(|f| {
                let bounded: String = f.chars().take(16_000).collect();
                search_text::pinyin(&bounded)
            })
            .collect();
        let indexed: Vec<String> = fields
            .iter()
            .map(|f| {
                let bounded: String = f.chars().take(200_000).collect();
                search_text::index(&bounded)
            })
            .collect();
        let full_py = pinyins
            .iter()
            .map(|(f, _)| f.as_str())
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>()
            .join(" ");
        let init_py = pinyins
            .iter()
            .map(|(_, i)| i.as_str())
            .filter(|s| !s.is_empty())
            .collect::<Vec<_>>()
            .join(" ");

        conn.execute(
            "INSERT INTO assets_fts(rowid,title,fileName,notes,tags,ocrText,aiDescription,sourceDomain,pinyin,initials)
             VALUES (?1,?2,?3,?4,?5,?6,?7,?8,?9,?10)",
            params![
                row_id,
                indexed[0],
                indexed[1],
                indexed[2],
                indexed[3],
                indexed[4],
                indexed[5],
                indexed[6],
                full_py,
                init_py,
            ],
        )?;
        Ok(())
    }

    fn search_fields(asset: &AssetRecord, cached_document_text: Option<&str>) -> [String; 7] {
        // The content-hash-scoped document cache supersedes excerpts from earlier file versions.
        let mut extra_ocr = match cached_document_text {
            Some(doc_text) => doc_text.trim().chars().take(64_000).collect(),
            None => asset.ocr_text.clone().unwrap_or_default(),
        };
        let append_block = |target: &mut String, block: String| {
            if !block.is_empty() {
                if !target.is_empty() {
                    target.push('\n');
                }
                target.push_str(&block);
            }
        };

        if let Some(ref rich) = asset.rich_metadata {
            if let Some(ref repo) = rich.github_repo {
                let readme_prefix: String = repo
                    .readme_markdown
                    .as_deref()
                    .unwrap_or("")
                    .chars()
                    .take(4000)
                    .collect();
                let parts: Vec<&str> = [
                    repo.full_name.as_str(),
                    repo.description.as_deref().unwrap_or(""),
                    repo.language.as_deref().unwrap_or(""),
                ]
                .into_iter()
                .filter(|s| !s.is_empty())
                .collect();
                let mut lines: Vec<String> = parts.into_iter().map(String::from).collect();
                if !repo.topics.is_empty() {
                    lines.push(repo.topics.join(" "));
                }
                if !readme_prefix.is_empty() {
                    lines.push(readme_prefix);
                }
                append_block(&mut extra_ocr, lines.join("\n"));
            }

            if let Some(ref post) = rich.social_post {
                let handle = format!("@{}", post.author_handle);
                let outline_joined = post.video_outline.join("\n");
                let lines: Vec<&str> = [
                    post.platform.display_name(),
                    post.author_name.as_str(),
                    handle.as_str(),
                    post.article_title.as_deref().unwrap_or(""),
                    post.video_summary.as_deref().unwrap_or(""),
                    outline_joined.as_str(),
                    post.body_text.as_str(),
                    post.quoted_text.as_deref().unwrap_or(""),
                ]
                .into_iter()
                .filter(|s| !s.is_empty())
                .collect();
                append_block(&mut extra_ocr, lines.join("\n"));
            }

            if let Some(ref web) = rich.web_page {
                let lines: Vec<&str> = [
                    web.site_name.as_deref().unwrap_or(""),
                    web.author_name.as_deref().unwrap_or(""),
                    web.summary.as_deref().unwrap_or(""),
                ]
                .into_iter()
                .filter(|s| !s.is_empty())
                .collect();
                if !lines.is_empty() {
                    append_block(&mut extra_ocr, lines.join("\n"));
                }
            }

            if !rich.video_clip_annotations.is_empty() {
                let mut clip_lines = Vec::new();
                for clip in &rich.video_clip_annotations {
                    if let Some(ref t) = clip.title {
                        let clean = t.trim();
                        if !clean.is_empty() {
                            clip_lines.push(clean);
                        }
                    }
                    let clean_note = clip.note.trim();
                    if !clean_note.is_empty() {
                        clip_lines.push(clean_note);
                    }
                }
                if !clip_lines.is_empty() {
                    append_block(&mut extra_ocr, clip_lines.join("\n"));
                }
            }

            if let Some(ref exif) = rich.photo_exif {
                let cam = exif.camera_display_name().unwrap_or_default();
                let exp = exif.exposure_summary().unwrap_or_default();
                let parts: Vec<&str> = [
                    cam.as_str(),
                    exif.lens_model.as_deref().unwrap_or(""),
                    exp.as_str(),
                    exif.software.as_deref().unwrap_or(""),
                    exif.artist.as_deref().unwrap_or(""),
                ]
                .into_iter()
                .filter(|s| !s.is_empty())
                .collect();
                append_block(&mut extra_ocr, parts.join(" "));
            }

            if let Some(ref ai) = rich.ai_generation {
                let prompt_prefix: String = ai
                    .prompt
                    .as_deref()
                    .unwrap_or("")
                    .chars()
                    .take(2000)
                    .collect();
                let neg_prefix: String = ai
                    .negative_prompt
                    .as_deref()
                    .unwrap_or("")
                    .chars()
                    .take(600)
                    .collect();
                let loras_str = ai.loras.join(" ");
                let lines: Vec<&str> = [
                    ai.generator.as_deref().unwrap_or(""),
                    ai.model_name.as_deref().unwrap_or(""),
                    ai.sampler.as_deref().unwrap_or(""),
                    loras_str.as_str(),
                    prompt_prefix.as_str(),
                    neg_prefix.as_str(),
                ]
                .into_iter()
                .filter(|s| !s.is_empty())
                .collect();
                append_block(&mut extra_ocr, lines.join("\n"));
            }

            if let Some(ref stack) = rich.version_stack {
                let stack_parts: Vec<&str> = [
                    stack.version_label.as_deref().unwrap_or(""),
                    stack.editor_name.as_deref().unwrap_or(""),
                    stack.change_note.as_deref().unwrap_or(""),
                ]
                .into_iter()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .collect();
                if !stack_parts.is_empty() {
                    append_block(&mut extra_ocr, stack_parts.join(" "));
                }
            }

            if let Some(ref doc) = rich.document {
                if !doc.sheet_names.is_empty() {
                    append_block(&mut extra_ocr, doc.sheet_names.join(" "));
                }
            }
        }

        [
            asset.title.clone(),
            asset.file_name.clone(),
            asset.notes.clone(),
            asset.tags.join(" "),
            extra_ocr,
            asset.ai_description.clone().unwrap_or_default(),
            asset.source_domain.clone().unwrap_or_default(),
        ]
    }

    pub(crate) fn linked_active_assets(&self) -> CoreResult<Vec<AssetRecord>> {
        let conn = self.lock_conn()?;
        let mut query = conn.prepare(
            "SELECT payload FROM assets WHERE trashed = 0 AND json_extract(CAST(payload AS TEXT), '$.linkedOriginalPath') IS NOT NULL",
        )?;
        let rows = query.query_map([], |r| r.get::<_, Vec<u8>>(0))?;
        let mut out = Vec::new();
        for row in rows {
            let bytes = row?;
            let asset: AssetRecord = serde_json::from_slice(&bytes)?;
            if !asset.is_trashed && asset.linked_original_path.is_some() {
                out.push(asset);
            }
        }
        Ok(out)
    }

    /// Silently writes back a healed same-volume linked original path to SQLite without
    /// emitting a cloud sync operation or bumping `updated_at`.
    pub fn set_linked_original_path_locally(&self, id: Uuid, new_path: &str) -> CoreResult<bool> {
        self.with_transaction(|conn| {
            let Some(mut asset) = Self::asset_by_id_conn(conn, id)? else {
                return Ok(false);
            };
            if asset.linked_original_path.as_deref() == Some(new_path) {
                return Ok(false);
            }
            asset.linked_original_path = Some(new_path.to_string());
            Self::put_asset_conn(conn, &asset)?;
            Ok(true)
        })
    }

    pub fn library_asset_count(&self) -> CoreResult<usize> {
        Ok(self
            .lock_conn()?
            .query_row("SELECT COUNT(*) FROM assets", [], |row| row.get(0))?)
    }

    pub fn asset(&self, id: Uuid) -> CoreResult<Option<AssetRecord>> {
        let conn = self.lock_conn()?;
        Self::asset_by_id_conn(&conn, id)
    }

    fn asset_by_id_conn(conn: &Connection, id: Uuid) -> CoreResult<Option<AssetRecord>> {
        let blob: Option<Vec<u8>> = conn
            .query_row(
                "SELECT payload FROM assets WHERE id=?1",
                params![format_swift_uuid(&id)],
                |r| r.get(0),
            )
            .optional()?;
        match blob {
            Some(bytes) => Ok(Some(serde_json::from_slice(&bytes)?)),
            None => Ok(None),
        }
    }

    pub fn asset_by_drive_id(&self, drive_id: &str) -> CoreResult<Option<AssetRecord>> {
        let conn = self.lock_conn()?;
        Self::asset_by_drive_id_conn(&conn, drive_id)
    }

    fn asset_by_drive_id_conn(
        conn: &Connection,
        drive_id: &str,
    ) -> CoreResult<Option<AssetRecord>> {
        let blob: Option<Vec<u8>> = conn
            .query_row(
                "SELECT payload FROM assets WHERE drive_id=?1",
                params![drive_id],
                |r| r.get(0),
            )
            .optional()?;
        match blob {
            Some(bytes) => Ok(Some(serde_json::from_slice(&bytes)?)),
            None => Ok(None),
        }
    }

    pub fn asset_drive_bindings(&self) -> CoreResult<Vec<(String, Uuid)>> {
        let conn = self.lock_conn()?;
        Self::asset_drive_bindings_conn(&conn)
    }

    fn asset_drive_bindings_conn(conn: &Connection) -> CoreResult<Vec<(String, Uuid)>> {
        let mut stmt =
            conn.prepare("SELECT drive_id, id FROM assets WHERE drive_id IS NOT NULL")?;
        let rows = stmt.query_map([], |r| {
            let drive_id: String = r.get(0)?;
            let id_str: String = r.get(1)?;
            Ok((drive_id, id_str))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (drive_id, id_str) = row?;
            if let Ok(uuid) = Uuid::parse_str(&id_str) {
                out.push((drive_id, uuid));
            }
        }
        Ok(out)
    }

    pub fn fetch_asset_file_names_by_ids(&self, ids: &[Uuid]) -> CoreResult<HashMap<Uuid, String>> {
        if ids.is_empty() {
            return Ok(HashMap::new());
        }
        let assets = self.fetch_assets_by_ids(ids)?;
        Ok(assets.into_iter().map(|a| (a.id, a.file_name)).collect())
    }

    /// Lightweight single-query map of `asset_id -> created_at` (Cocoa seconds) so initial
    /// thumbnail sync prioritizes newest / top-of-gallery cards first.
    pub fn asset_created_at_by_id(&self) -> CoreResult<HashMap<Uuid, f64>> {
        let conn = self.lock_conn()?;
        let mut stmt = conn.prepare("SELECT id, created FROM assets")?;
        let rows = stmt.query_map([], |r| {
            let id_str: String = r.get(0)?;
            let created_at: f64 = r.get(1)?;
            Ok((id_str, created_at))
        })?;
        let mut out = HashMap::new();
        for row in rows {
            let (id_str, created_at) = row?;
            if let Ok(uuid) = Uuid::parse_str(&id_str) {
                out.insert(uuid, created_at);
            }
        }
        Ok(out)
    }

    /// Result of reconciling remote folders in a single SQLite transaction.
    #[allow(clippy::too_many_arguments)]
    pub fn reconcile_remote_folders_batch<F>(
        &self,
        ordered_folders: &[crate::models::sync::RemoteDriveFile],
        previous: &BTreeMap<String, crate::models::sync::RemoteDriveFile>,
        inbox_id: &str,
        pending_folders: &HashSet<Uuid>,
        pending_deleted_folder_drive_ids: &HashSet<String>,
        deleted_folder_drive_ids: &HashSet<String>,
        deleted_folder_paths: &HashMap<String, DeletedFolderFingerprint>,
        stable_folder_uuid: F,
    ) -> CoreResult<FolderReconcileBatchResult>
    where
        F: Fn(&str) -> Uuid,
    {
        self.with_transaction(|conn| {
            let mut map: HashMap<String, Uuid> = HashMap::with_capacity(ordered_folders.len());
            let mut remote_path_by_id: HashMap<String, String> =
                HashMap::with_capacity(ordered_folders.len());
            let mut skipped_pending: Vec<String> = Vec::new();
            let mut skipped_deleted: Vec<(String, bool)> = Vec::new();
            let mut folders = Self::fetch_folders_conn(conn)?;
            for file in ordered_folders {
                if file.id == inbox_id {
                    continue;
                }
                let parent_remote_id = file.parents.first();
                let normalized_name = file.name.trim().to_lowercase();
                let remote_norm_path = match parent_remote_id
                    .and_then(|pid| remote_path_by_id.get(pid))
                    .filter(|p| !p.is_empty())
                {
                    Some(parent_path) => format!("{parent_path}/{normalized_name}"),
                    None => normalized_name,
                };
                remote_path_by_id.insert(file.id.clone(), remote_norm_path.clone());

                if pending_deleted_folder_drive_ids.contains(&file.id) {
                    skipped_pending.push(file.id.clone());
                    continue;
                }
                if deleted_folder_drive_ids.contains(&file.id) {
                    skipped_deleted.push((file.id.clone(), false));
                    continue;
                }

                let parent = parent_remote_id.and_then(|pid| map.get(pid).copied());
                let found_idx = folders
                    .iter()
                    .position(|f| f.drive_folder_id.as_deref() == Some(file.id.as_str()))
                    .or_else(|| {
                        folders
                            .iter()
                            .position(|f| f.parent_id == parent && f.name == file.name)
                    });
                if found_idx.is_none() {
                    if let Some(deleted_path_fp) = deleted_folder_paths.get(&remote_norm_path) {
                        let remote_mod = file.modified_time.unwrap_or(DateTime::<Utc>::UNIX_EPOCH);
                        if deleted_path_fp.deleted_at >= remote_mod - chrono::Duration::seconds(5) {
                            skipped_deleted.push((file.id.clone(), true));
                            continue;
                        }
                    }
                }

                let id = found_idx
                    .map(|i| folders[i].id)
                    .unwrap_or_else(|| stable_folder_uuid(&file.id));

                if Self::is_tombstoned_conn(conn, "folder", id)? {
                    skipped_deleted.push((file.id.clone(), true));
                    continue;
                }
                let mut folder = Self::folder_by_id_conn(conn, id)?.unwrap_or_else(|| {
                    let mut f = FolderRecord::new(&file.name, parent);
                    f.id = id;
                    f.sort_order = folders.len() as i32;
                    f
                });
                let before = folder.clone();
                let prev_remote = previous.get(&file.id);
                if !pending_folders.contains(&id)
                    && (prev_remote.map(|p| p.name.as_str()) != Some(file.name.as_str())
                        || prev_remote.map(|p| &p.parents) != Some(&file.parents))
                {
                    folder.name = file.name.clone();
                    folder.parent_id = parent;
                }
                let drive_binding_changed =
                    folder.drive_folder_id.as_deref() != Some(file.id.as_str());
                folder.drive_folder_id = Some(file.id.clone());
                let needs_record = before.name != folder.name
                    || before.parent_id != folder.parent_id
                    || found_idx.is_none();
                if needs_record {
                    folder.updated_at = file.modified_time.unwrap_or_else(Utc::now);
                    Self::record_conn(conn, SyncOperationChange::Folder(folder.clone()), false)?;
                    if let Some(mut stored) = Self::folder_by_id_conn(conn, id)? {
                        stored.drive_folder_id = Some(file.id.clone());
                        Self::put_folder_conn(conn, &stored)?;
                        folder = stored;
                    } else {
                        Self::put_folder_conn(conn, &folder)?;
                    }
                } else if drive_binding_changed {
                    Self::put_folder_conn(conn, &folder)?;
                }

                map.insert(file.id.clone(), folder.id);
                if let Some(i) = found_idx {
                    folders[i] = folder;
                } else {
                    folders.push(folder);
                }
            }
            Ok(FolderReconcileBatchResult {
                map,
                skipped_pending,
                skipped_deleted,
            })
        })
    }

    /// Applies genuine remote rename / folder-move / unhide updates in a single SQLite transaction.
    pub fn apply_remote_location_updates_batch(
        &self,
        updates: &[RemoteLocationUpdate],
    ) -> CoreResult<usize> {
        if updates.is_empty() {
            return Ok(0);
        }
        self.with_transaction(|conn| {
            let mut applied = 0usize;
            for item in updates {
                let Some(mut current) = Self::asset_by_id_conn(conn, item.asset_id)? else {
                    continue;
                };
                if current.drive_file_id.as_deref() != Some(item.drive_id.as_str()) {
                    continue;
                }
                let before = current.clone();
                if let Some(ref filename) = item.new_filename {
                    if current.file_name != *filename {
                        let old_stem = Path::new(&current.file_name)
                            .file_stem()
                            .and_then(|s| s.to_str())
                            .unwrap_or(&current.file_name);
                        if current.title == old_stem {
                            current.title = Path::new(filename)
                                .file_stem()
                                .and_then(|s| s.to_str())
                                .unwrap_or(filename)
                                .to_string();
                        }
                        current.file_name = filename.clone();
                    }
                }
                if item.update_folder {
                    current.folder_id = item.new_folder_id;
                }
                if item.clear_hidden {
                    let hidden_key = format!("remote.hidden.{}", item.drive_id);
                    if Self::state_conn::<bool>(conn, &hidden_key)? == Some(true) {
                        current.is_trashed = false;
                        Self::set_state_conn::<bool>(conn, &hidden_key, None)?;
                    }
                }
                if current != before {
                    let delta = AssetChanges::diff(&current, Some(&before))?;
                    if !delta.is_empty() {
                        Self::record_conn(conn, SyncOperationChange::Asset(delta), false)?;
                    } else {
                        Self::put_asset_conn(conn, &current)?;
                    }
                    applied += 1;
                }
            }
            Ok(applied)
        })
    }

    /// Persists multiple `deleted.drive.<id> = true` markers in a single SQLite transaction.
    pub fn mark_deleted_drive_markers_batch(&self, file_ids: &[String]) -> CoreResult<()> {
        if file_ids.is_empty() {
            return Ok(());
        }
        self.with_transaction(|conn| {
            for fid in file_ids {
                Self::set_state_conn(conn, &format!("deleted.drive.{fid}"), Some(&true))?;
            }
            Ok(())
        })
    }

    /// Persists multiple `deleted.folder.drive.<id> = true` markers in a single SQLite transaction.
    pub fn mark_deleted_folder_drive_markers_batch(&self, folder_ids: &[String]) -> CoreResult<()> {
        if folder_ids.is_empty() {
            return Ok(());
        }
        self.with_transaction(|conn| {
            for fid in folder_ids {
                Self::set_state_conn(conn, &format!("deleted.folder.drive.{fid}"), Some(&true))?;
            }
            Ok(())
        })
    }

    /// Deletes a batch of `sync_state` keys atomically in one transaction.
    pub fn clear_state_keys_batch(&self, keys: &[String]) -> CoreResult<()> {
        if keys.is_empty() {
            return Ok(());
        }
        self.with_transaction(|conn| {
            for key in keys {
                Self::set_state_conn::<bool>(conn, key, None)?;
            }
            Ok(())
        })
    }

    /// Returns all currently existing asset UUIDs (both active and trashed).
    pub fn existing_asset_ids(&self) -> CoreResult<HashSet<Uuid>> {
        let conn = self.lock_conn()?;
        let mut stmt = conn.prepare("SELECT id FROM assets")?;
        let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
        let mut out = HashSet::new();
        for row in rows {
            if let Ok(uuid) = Uuid::parse_str(&row?) {
                out.insert(uuid);
            }
        }
        Ok(out)
    }

    pub fn assets_by_content_hash(&self, content_hash: &str) -> CoreResult<Vec<AssetRecord>> {
        let conn = self.lock_conn()?;
        let mut stmt = conn.prepare("SELECT payload FROM assets WHERE content_hash=?1")?;
        let rows = stmt.query_map(params![content_hash], |r| r.get::<_, Vec<u8>>(0))?;
        let mut out = Vec::new();
        for row in rows {
            let bytes = row?;
            out.push(serde_json::from_slice(&bytes)?);
        }
        Ok(out)
    }

    /// Sub-millisecond primary-key B-tree range scan resolving an uppercase UUID prefix
    /// (`>= 8` hex/hyphen characters) to matching asset UUIDs.
    pub fn asset_ids_matching_prefix(&self, prefix: &str, limit: usize) -> CoreResult<Vec<Uuid>> {
        self.ids_matching_prefix_in_table("assets", prefix, limit)
    }

    /// Primary-key B-tree range scan resolving an 8+ char UUID prefix to matching folder UUIDs.
    pub fn folder_ids_matching_prefix(&self, prefix: &str, limit: usize) -> CoreResult<Vec<Uuid>> {
        self.ids_matching_prefix_in_table("folders", prefix, limit)
    }

    /// Primary-key B-tree range scan resolving an 8+ char UUID prefix to matching board UUIDs.
    pub fn board_ids_matching_prefix(&self, prefix: &str, limit: usize) -> CoreResult<Vec<Uuid>> {
        self.ids_matching_prefix_in_table("boards", prefix, limit)
    }

    fn ids_matching_prefix_in_table(
        &self,
        table: &str,
        prefix: &str,
        limit: usize,
    ) -> CoreResult<Vec<Uuid>> {
        let upper = prefix.trim().to_ascii_uppercase();
        if upper.len() < 8 || !upper.bytes().all(|b| b.is_ascii_hexdigit() || b == b'-') {
            return Ok(Vec::new());
        }
        let upper_bound = format!("{upper}\u{FFFF}");
        let sql = format!("SELECT id FROM {table} WHERE id >= ?1 AND id < ?2 LIMIT ?3");
        let conn = self.lock_conn()?;
        let mut stmt = conn.prepare(&sql)?;
        let rows = stmt.query_map(params![upper, upper_bound, limit.max(1) as i64], |r| {
            r.get::<_, String>(0)
        })?;
        let mut out = Vec::new();
        for row in rows {
            if let Ok(uuid) = Uuid::parse_str(&row?) {
                out.push(uuid);
            }
        }
        Ok(out)
    }

    pub fn remove_asset(&self, id: Uuid) -> CoreResult<()> {
        self.with_transaction(|conn| Self::remove_asset_conn(conn, id))
    }

    fn remove_asset_conn(conn: &Connection, id: Uuid) -> CoreResult<()> {
        let id_str = format_swift_uuid(&id);
        conn.execute(
            "DELETE FROM assets_fts WHERE rowid IN (SELECT rowid FROM assets WHERE id=?1)",
            params![id_str],
        )?;
        conn.execute(
            "DELETE FROM board_assets WHERE asset_id=?1",
            params![id_str],
        )?;
        conn.execute("DELETE FROM assets WHERE id=?1", params![id_str])?;
        Ok(())
    }

    /// Updates `last_opened_at` locally without enqueuing a cloud sync op.
    pub fn mark_asset_opened(&self, id: Uuid) -> CoreResult<Option<AssetRecord>> {
        self.with_transaction(|conn| {
            let Some(mut asset) = Self::asset_by_id_conn(conn, id)? else {
                return Ok(None);
            };
            asset.last_opened_at = Some(Utc::now());
            Self::put_asset_conn(conn, &asset)?;
            Ok(Some(asset))
        })
    }

    pub fn fetch_assets(
        &self,
        criteria: &FilterCriteria,
        limit: Option<usize>,
    ) -> CoreResult<Vec<AssetRecord>> {
        let conn = self.lock_conn()?;
        Self::fetch_assets_conn(&conn, criteria, limit)
    }

    pub(crate) fn visit_assets(
        &self,
        criteria: &FilterCriteria,
        mut visit: impl FnMut(AssetRecord) -> CoreResult<()>,
    ) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        Self::visit_asset_rows(&conn, criteria, None, "a.payload", |row| {
            let bytes: Vec<u8> = row.get(0)?;
            visit(serde_json::from_slice(&bytes)?)
        })
    }

    fn fetch_assets_conn(
        conn: &Connection,
        criteria: &FilterCriteria,
        limit: Option<usize>,
    ) -> CoreResult<Vec<AssetRecord>> {
        let rows = Self::query_assets_conn(conn, criteria, limit, "a.payload", |row| {
            let bytes: Vec<u8> = row.get(0)?;
            Ok(bytes)
        })?;
        let mut out = Vec::with_capacity(rows.len());
        for bytes in rows {
            out.push(serde_json::from_slice(&bytes)?);
        }
        Ok(out)
    }

    pub fn search_ranks(&self, query: &str) -> CoreResult<HashMap<Uuid, f64>> {
        if search_text::fts_query(query).is_empty() {
            return Ok(HashMap::new());
        }
        let conn = self.lock_conn()?;
        let criteria = FilterCriteria {
            search_query: query.to_string(),
            sort_by: SortOrder::Relevance,
            ..FilterCriteria::default()
        };
        let ids = Self::query_assets_conn(&conn, &criteria, None, "a.id", |row| {
            row.get::<_, String>(0)
        })?;
        let parsed: Vec<Uuid> = ids
            .into_iter()
            .filter_map(|s| Uuid::parse_str(&s).ok())
            .collect();
        let denom = (parsed.len() / 4).max(8) as f64;
        Ok(parsed
            .into_iter()
            .enumerate()
            .map(|(idx, id)| (id, 1.0 / (1.0 + (idx as f64) / denom)))
            .collect())
    }

    fn folder_subtree_ids_conn(conn: &Connection, root_id: Uuid) -> CoreResult<Vec<Uuid>> {
        let all = Self::fetch_folders_raw_conn(conn)?;
        let mut children_by_parent: HashMap<Uuid, Vec<Uuid>> = HashMap::new();
        for f in &all {
            if let Some(pid) = f.parent_id {
                children_by_parent.entry(pid).or_default().push(f.id);
            }
        }
        let mut result = vec![root_id];
        let mut seen: HashSet<Uuid> = [root_id].into_iter().collect();
        let mut queue = vec![root_id];
        while let Some(curr) = queue.pop() {
            if let Some(kids) = children_by_parent.get(&curr) {
                for &child_id in kids {
                    if seen.insert(child_id) {
                        result.push(child_id);
                        queue.push(child_id);
                    }
                }
            }
        }
        Ok(result)
    }

    fn query_assets_conn<T, F>(
        conn: &Connection,
        filters: &FilterCriteria,
        limit: Option<usize>,
        projection: &str,
        mut read: F,
    ) -> CoreResult<Vec<T>>
    where
        F: FnMut(&rusqlite::Row<'_>) -> rusqlite::Result<T>,
    {
        let mut out = Vec::new();
        Self::visit_asset_rows(conn, filters, limit, projection, |row| {
            out.push(read(row)?);
            Ok(())
        })?;
        Ok(out)
    }

    fn visit_asset_rows(
        conn: &Connection,
        filters: &FilterCriteria,
        limit: Option<usize>,
        projection: &str,
        mut visit: impl FnMut(&rusqlite::Row<'_>) -> CoreResult<()>,
    ) -> CoreResult<()> {
        let mut clauses: Vec<String> = Vec::new();
        let mut args: Vec<SqlValue> = Vec::new();

        // Color filter uses numbered params ?1..=?4 first, so build it first if active.
        if let Some(ref hex) = filters.selected_color_hex {
            let color = LabColor::from_hex(hex, 1.0);
            let tolerance = filters.color_tolerance.max(0.0);
            clauses.push(
                "EXISTS (SELECT 1 FROM asset_colors c WHERE c.asset_id=a.id \
                 AND (c.l-?1)*(c.l-?1)+(c.a-?2)*(c.a-?2)+(c.b-?3)*(c.b-?3)<=?4)"
                    .to_string(),
            );
            args.push(SqlValue::Real(color.l));
            args.push(SqlValue::Real(color.a));
            args.push(SqlValue::Real(color.b));
            args.push(SqlValue::Real(tolerance * tolerance));
        }

        if filters.only_trashed {
            clauses.push("a.trashed=1".to_string());
        } else if !filters.include_trashed {
            clauses.push("a.trashed=0".to_string());
        }

        if filters.only_inbox {
            clauses.push("a.folder_id IS NULL AND a.trashed=0".to_string());
        }

        if let Some(folder_id) = filters.folder_id {
            if filters.include_subfolders {
                let subtree = Self::folder_subtree_ids_conn(conn, folder_id)?;
                let placeholders = vec!["?"; subtree.len()].join(",");
                clauses.push(format!("a.folder_id IN ({placeholders})"));
                for id in subtree {
                    args.push(SqlValue::Text(format_swift_uuid(&id)));
                }
            } else {
                clauses.push("a.folder_id=?".to_string());
                args.push(SqlValue::Text(format_swift_uuid(&folder_id)));
            }
        }

        if let Some(shape) = filters.shape {
            clauses.push("a.shape=?".to_string());
            args.push(SqlValue::Text(shape.raw_value().to_string()));
        }

        if filters.min_rating > 0 {
            clauses.push("a.rating>=?".to_string());
            args.push(SqlValue::Integer(i64::from(filters.min_rating)));
        }

        if filters.only_pinned_offline {
            clauses.push("a.pinned=1".to_string());
        }

        if let Some(days) = filters.only_recent_days {
            let cutoff =
                (Utc::now().timestamp_millis() as f64 / 1000.0) - (days.max(0) as f64) * 86_400.0;
            clauses.push("a.created>=?".to_string());
            args.push(SqlValue::Real(cutoff));
        }

        if !filters.kinds.is_empty() {
            let includes_video = filters.kinds.contains(&MediaKind::Video);
            let mut kinds: Vec<&str> = filters.kinds.iter().map(|k| k.raw_value()).collect();
            kinds.sort_unstable();
            let placeholders = vec!["?"; kinds.len()].join(",");
            if includes_video {
                clauses.push(format!(
                    "(a.kind IN ({placeholders}) OR (a.kind='webBookmark' AND (\
                     json_extract(CAST(a.payload AS TEXT), '$.richMetadata.socialPost.hasVideo') = 1 \
                     OR lower(coalesce(json_extract(CAST(a.payload AS TEXT), '$.richMetadata.socialPost.platform'), '')) IN ('youtube', 'bilibili') \
                     OR json_extract(CAST(a.payload AS TEXT), '$.richMetadata.webPage.hasVideo') = 1)))"
                ));
            } else {
                clauses.push(format!("a.kind IN ({placeholders})"));
            }
            for k in kinds {
                args.push(SqlValue::Text(k.to_string()));
            }
        }

        if filters.only_untagged {
            clauses.push("NOT EXISTS (SELECT 1 FROM asset_tags WHERE asset_id=a.id)".to_string());
        }

        for tag in &filters.tags {
            clauses.push(
                "EXISTS (SELECT 1 FROM asset_tags WHERE asset_id=a.id AND tag=?)".to_string(),
            );
            args.push(SqlValue::Text(tag.clone()));
        }

        let trimmed_query = filters.search_query.trim();
        let fts_q = search_text::fts_query(trimmed_query);
        if !fts_q.is_empty() {
            clauses.push("assets_fts MATCH ?".to_string());
            args.push(SqlValue::Text(fts_q.clone()));
        } else if !trimmed_query.is_empty() {
            let escaped = trimmed_query
                .replace('\\', "\\\\")
                .replace('%', "\\%")
                .replace('_', "\\_");
            let pattern = format!("%{escaped}%");
            clauses.push(
                "(a.title LIKE ? ESCAPE '\\' \
                 OR COALESCE(json_extract(CAST(a.payload AS TEXT), '$.notes'), '') LIKE ? ESCAPE '\\' \
                 OR COALESCE(json_extract(CAST(a.payload AS TEXT), '$.fileName'), '') LIKE ? ESCAPE '\\' \
                 OR COALESCE(\
                     (SELECT dc.plain_text FROM document_content_cache dc \
                      WHERE dc.asset_id=a.id AND dc.content_hash=json_extract(CAST(a.payload AS TEXT), '$.contentHash')), \
                     json_extract(CAST(a.payload AS TEXT), '$.ocrText'), '') LIKE ? ESCAPE '\\' \
                 OR COALESCE(json_extract(CAST(a.payload AS TEXT), '$.aiDescription'), '') LIKE ? ESCAPE '\\' \
                 OR EXISTS (SELECT 1 FROM asset_tags t WHERE t.asset_id=a.id AND t.tag LIKE ? ESCAPE '\\'))"
                    .to_string(),
            );
            for _ in 0..6 {
                args.push(SqlValue::Text(pattern.clone()));
            }
        }

        let source = if fts_q.is_empty() {
            "assets a"
        } else {
            "assets_fts JOIN assets a ON a.rowid=assets_fts.rowid"
        };

        let order = match filters.sort_by {
            SortOrder::Newest => "a.created DESC",
            SortOrder::Oldest => "a.created",
            SortOrder::NameAsc => "a.title COLLATE NOCASE",
            SortOrder::RatingDesc => "a.rating DESC, a.created DESC",
            SortOrder::FileSizeDesc => "a.size DESC, a.created DESC",
            SortOrder::Relevance => {
                if fts_q.is_empty() {
                    "a.created DESC"
                } else {
                    "bm25(assets_fts, 8, 3, 1, 5, 2, 2, 1, 3, 2), a.created DESC"
                }
            }
        };

        let filter_sql = if clauses.is_empty() {
            String::new()
        } else {
            format!(" WHERE {}", clauses.join(" AND "))
        };
        let limit_sql = limit.map(|n| format!(" LIMIT {n}")).unwrap_or_default();

        let sql = format!(
            "SELECT {projection} FROM {source}{filter_sql} ORDER BY {order}, a.id{limit_sql}"
        );
        let mut stmt = conn.prepare(&sql)?;
        let mut rows = stmt.query(rusqlite::params_from_iter(args.iter()))?;
        while let Some(row) = rows.next()? {
            visit(row)?;
        }
        Ok(())
    }

    // =========================================================================
    // Folders & Smart Folders
    // =========================================================================

    fn fetch_folders_raw_conn(conn: &Connection) -> CoreResult<Vec<FolderRecord>> {
        let mut stmt = conn.prepare("SELECT payload FROM folders")?;
        let rows = stmt.query_map([], |r| r.get::<_, Vec<u8>>(0))?;
        let mut out = Vec::new();
        for row in rows {
            let bytes = row?;
            out.push(serde_json::from_slice(&bytes)?);
        }
        Ok(out)
    }

    pub fn fetch_folders(&self) -> CoreResult<Vec<FolderRecord>> {
        let conn = self.lock_conn()?;
        Self::fetch_folders_conn(&conn)
    }

    fn fetch_folders_conn(conn: &Connection) -> CoreResult<Vec<FolderRecord>> {
        let mut stmt = conn.prepare(
            "SELECT payload, (SELECT COUNT(*) FROM assets WHERE folder_id=f.id AND trashed=0)
             FROM folders f",
        )?;
        let rows = stmt.query_map([], |r| {
            let bytes: Vec<u8> = r.get(0)?;
            let count: i32 = r.get(1)?;
            Ok((bytes, count))
        })?;
        let mut folders = Vec::new();
        for row in rows {
            let (bytes, count) = row?;
            let mut folder: FolderRecord = serde_json::from_slice(&bytes)?;
            folder.asset_count = count;
            folders.push(folder);
        }
        folders.sort_by(|a, b| {
            a.sort_order
                .cmp(&b.sort_order)
                .then_with(|| a.name.cmp(&b.name))
                .then_with(|| format_swift_uuid(&a.id).cmp(&format_swift_uuid(&b.id)))
        });
        Ok(folders)
    }

    pub fn folder(&self, id: Uuid) -> CoreResult<Option<FolderRecord>> {
        let conn = self.lock_conn()?;
        Self::folder_by_id_conn(&conn, id)
    }

    fn folder_by_id_conn(conn: &Connection, id: Uuid) -> CoreResult<Option<FolderRecord>> {
        let blob: Option<Vec<u8>> = conn
            .query_row(
                "SELECT payload FROM folders WHERE id=?1",
                params![format_swift_uuid(&id)],
                |r| r.get(0),
            )
            .optional()?;
        match blob {
            Some(bytes) => Ok(Some(serde_json::from_slice(&bytes)?)),
            None => Ok(None),
        }
    }

    pub fn upsert_folder(&self, folder: &FolderRecord) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        Self::put_folder_conn(&conn, folder)
    }

    pub(crate) fn put_folder_conn(conn: &Connection, folder: &FolderRecord) -> CoreResult<()> {
        let id = format_swift_uuid(&folder.id);
        let payload = canonical_json_bytes(folder)?;
        conn.execute(
            "INSERT INTO folders VALUES (?1, ?2, ?3)
             ON CONFLICT(id) DO UPDATE SET drive_id=excluded.drive_id, payload=excluded.payload",
            params![id, folder.drive_folder_id, payload],
        )?;
        Ok(())
    }

    pub fn remove_folder(&self, id: Uuid) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        Self::remove_folder_conn(&conn, id)
    }

    fn remove_folder_conn(conn: &Connection, id: Uuid) -> CoreResult<()> {
        conn.execute(
            "DELETE FROM folders WHERE id=?1",
            params![format_swift_uuid(&id)],
        )?;
        Ok(())
    }

    /// Moves `folder_id` under `new_parent_id` with cycle protection, sibling name deduplication,
    /// and deterministic `sort_order` reindexing.
    pub fn move_folder(
        &self,
        folder_id: Uuid,
        new_parent_id: Option<Uuid>,
        insert_at_index: Option<usize>,
    ) -> CoreResult<Vec<FolderRecord>> {
        self.with_transaction(|conn| {
            let Some(mut target) = Self::folder_by_id_conn(conn, folder_id)? else {
                return Err(CoreError::NotFound(format_swift_uuid(&folder_id)));
            };

            if let Some(pid) = new_parent_id {
                let subtree = Self::folder_subtree_ids_conn(conn, folder_id)?;
                if subtree.contains(&pid) {
                    return Err(CoreError::InvalidOperation(
                        "Cannot move a folder into itself or one of its descendants.".to_string(),
                    ));
                }
                if Self::folder_by_id_conn(conn, pid)?.is_none() {
                    return Err(CoreError::NotFound(format_swift_uuid(&pid)));
                }
            }

            let all = Self::fetch_folders_conn(conn)?;
            let mut siblings: Vec<FolderRecord> = all
                .into_iter()
                .filter(|f| f.parent_id == new_parent_id && f.id != folder_id)
                .collect();

            // Auto-deduplicate sibling name on collision
            let existing_names: HashSet<String> =
                siblings.iter().map(|f| f.name.to_lowercase()).collect();
            if existing_names.contains(&target.name.to_lowercase()) {
                let base = target.name.clone();
                let mut n = 2;
                loop {
                    let candidate = format!("{base} ({n})");
                    if !existing_names.contains(&candidate.to_lowercase()) {
                        target.name = candidate;
                        break;
                    }
                    n += 1;
                }
            }

            target.parent_id = new_parent_id;
            target.updated_at = Utc::now();

            let idx = insert_at_index
                .unwrap_or(siblings.len())
                .min(siblings.len());
            siblings.insert(idx, target);

            for (order, mut sib) in siblings.into_iter().enumerate() {
                sib.sort_order = order as i32;
                sib.updated_at = Utc::now();
                Self::record_conn(conn, SyncOperationChange::Folder(sib), true)?;
            }

            Self::fetch_folders_conn(conn)
        })
    }

    /// Deletes a folder atomically inside one SQLite transaction.
    /// - When `trash_contents == false`: reparents direct child folders to `root.parent_id` with
    ///   sibling deduplication, moves direct assets to Inbox, and deletes only `id`.
    /// - When `trash_contents == true`: trashes all assets in the subtree and deletes subtree post-order.
    pub fn delete_folder(&self, id: Uuid, trash_contents: bool) -> CoreResult<()> {
        self.delete_folder_with_root_prefix(id, trash_contents, "Charkle")
    }

    pub fn delete_folder_with_root_prefix(
        &self,
        id: Uuid,
        trash_contents: bool,
        root_prefix: &str,
    ) -> CoreResult<()> {
        self.with_transaction(|conn| {
            let Some(root) = Self::folder_by_id_conn(conn, id)? else {
                return Ok(());
            };
            let all_folders_snapshot = Self::fetch_folders_conn(conn)?;
            let folder_by_id: HashMap<Uuid, FolderRecord> = all_folders_snapshot
                .iter()
                .map(|f| (f.id, f.clone()))
                .collect();

            if !trash_contents {
                let mut siblings: Vec<FolderRecord> = all_folders_snapshot
                    .iter()
                    .filter(|f| f.parent_id == root.parent_id && f.id != id)
                    .cloned()
                    .collect();
                let children: Vec<FolderRecord> = all_folders_snapshot
                    .into_iter()
                    .filter(|f| f.parent_id == Some(id))
                    .collect();
                for mut child in children {
                    let base = child.name.clone();
                    let mut candidate = base.clone();
                    let mut suffix = 2;
                    while (root.parent_id.is_none() && candidate.eq_ignore_ascii_case("Inbox"))
                        || siblings
                            .iter()
                            .any(|s| s.name.eq_ignore_ascii_case(&candidate))
                    {
                        candidate = format!("{base} {suffix}");
                        suffix += 1;
                    }
                    child.name = candidate;
                    child.parent_id = root.parent_id;
                    child.updated_at = Utc::now();
                    Self::record_conn(conn, SyncOperationChange::Folder(child.clone()), true)?;
                    siblings.push(child);
                }

                let direct_assets = Self::fetch_assets_conn(
                    conn,
                    &FilterCriteria {
                        folder_id: Some(id),
                        include_trashed: true,
                        ..FilterCriteria::default()
                    },
                    None,
                )?;
                for mut asset in direct_assets {
                    asset.folder_id = None;
                    Self::save_asset_locally_conn(conn, &asset, true)?;
                }
                let op_drive_id = Self::record_deleted_folder_markers_conn(
                    conn,
                    &root,
                    &folder_by_id,
                    root_prefix,
                )?;
                Self::record_conn(
                    conn,
                    SyncOperationChange::DeleteFolder {
                        id,
                        drive_id: op_drive_id,
                    },
                    true,
                )?;
                return Ok(());
            }

            let subtree_ids = Self::folder_subtree_ids_conn(conn, id)?;
            let assets_in_subtree = Self::fetch_assets_conn(
                conn,
                &FilterCriteria {
                    folder_id: Some(id),
                    include_subfolders: true,
                    include_trashed: true,
                    ..FilterCriteria::default()
                },
                None,
            )?;
            for mut asset in assets_in_subtree {
                asset.folder_id = None;
                asset.is_trashed = true;
                Self::save_asset_locally_conn(conn, &asset, true)?;
            }
            // Delete children before parent (reverse BFS order is valid post-order)
            for fid in subtree_ids.into_iter().rev() {
                let op_drive_id = if let Some(folder) = Self::folder_by_id_conn(conn, fid)? {
                    Self::record_deleted_folder_markers_conn(
                        conn,
                        &folder,
                        &folder_by_id,
                        root_prefix,
                    )?
                } else {
                    None
                };
                Self::record_conn(
                    conn,
                    SyncOperationChange::DeleteFolder {
                        id: fid,
                        drive_id: op_drive_id,
                    },
                    true,
                )?;
            }
            Ok(())
        })
    }

    fn record_deleted_folder_markers_conn(
        conn: &Connection,
        folder: &FolderRecord,
        folder_by_id: &HashMap<Uuid, FolderRecord>,
        root_prefix: &str,
    ) -> CoreResult<Option<String>> {
        let mounted = folder
            .drive_folder_id
            .as_deref()
            .is_some_and(|s| s.starts_with("mounted-"));
        if mounted {
            if let Some(ref remote) = folder.drive_folder_id {
                let resolved_remote = if remote.starts_with(MOUNTED_PATH_ID_PREFIX) {
                    remote.clone()
                } else {
                    let rel_folder_path =
                        mounted_relative_folder_path(Some(folder.id), folder_by_id);
                    format!("{MOUNTED_PATH_ID_PREFIX}{root_prefix}/{rel_folder_path}")
                };
                Self::set_state_conn(
                    conn,
                    &format!("local.delete.folder.{}", format_swift_uuid(&folder.id)),
                    Some(&resolved_remote),
                )?;
                Self::set_state_conn(
                    conn,
                    &format!("deleted.folder.drive.{resolved_remote}"),
                    Some(&true),
                )?;
                if resolved_remote != *remote {
                    Self::set_state_conn(
                        conn,
                        &format!("deleted.folder.drive.{remote}"),
                        Some(&true),
                    )?;
                }
            }
            Ok(None)
        } else {
            if let Some(ref remote) = folder.drive_folder_id {
                if !remote.is_empty() {
                    Self::set_state_conn(
                        conn,
                        &format!("deleted.folder.drive.{remote}"),
                        Some(&true),
                    )?;
                }
            }
            Ok(folder.drive_folder_id.clone())
        }
    }

    pub fn fetch_smart_folders(&self) -> CoreResult<Vec<SmartFolderRecord>> {
        let mut folders: Vec<SmartFolderRecord> =
            self.state(SMART_FOLDERS_STATE_KEY)?.unwrap_or_default();
        folders.sort_by(|a, b| {
            a.sort_order
                .cmp(&b.sort_order)
                .then_with(|| a.name.cmp(&b.name))
        });
        Ok(folders)
    }

    pub fn save_smart_folder(
        &self,
        folder: SmartFolderRecord,
    ) -> CoreResult<Vec<SmartFolderRecord>> {
        let mut folders = self.fetch_smart_folders()?;
        if let Some(existing) = folders.iter_mut().find(|f| f.id == folder.id) {
            *existing = folder;
        } else {
            folders.push(folder);
        }
        folders.sort_by(|a, b| {
            a.sort_order
                .cmp(&b.sort_order)
                .then_with(|| a.name.cmp(&b.name))
        });
        self.set_state(SMART_FOLDERS_STATE_KEY, Some(&folders))?;
        Ok(folders)
    }

    pub fn delete_smart_folder(&self, id: Uuid) -> CoreResult<Vec<SmartFolderRecord>> {
        let mut folders = self.fetch_smart_folders()?;
        folders.retain(|f| f.id != id);
        self.set_state(SMART_FOLDERS_STATE_KEY, Some(&folders))?;
        Ok(folders)
    }

    // =========================================================================
    // Tags, Counts, Boards & Quick Jump
    // =========================================================================

    pub fn fetch_tag_counts(&self) -> CoreResult<Vec<TagCount>> {
        let conn = self.lock_conn()?;
        Self::fetch_tag_counts_conn(&conn)
    }

    fn fetch_tag_counts_conn(conn: &Connection) -> CoreResult<Vec<TagCount>> {
        let mut stmt = conn.prepare(
            "SELECT tag, COUNT(*) n FROM asset_tags t JOIN assets a ON t.asset_id=a.id
             WHERE a.trashed=0 GROUP BY tag ORDER BY n DESC, tag",
        )?;
        let rows = stmt.query_map([], |r| {
            Ok(TagCount {
                name: r.get(0)?,
                count: r.get(1)?,
            })
        })?;
        let mut out = Vec::new();
        for row in rows {
            out.push(row?);
        }
        Ok(out)
    }

    pub fn inbox_count(&self) -> CoreResult<usize> {
        let conn = self.lock_conn()?;
        let count: i64 = conn.query_row(
            "SELECT COUNT(DISTINCT COALESCE(json_extract(CAST(payload AS TEXT), '$.richMetadata.versionStack.groupID'), id))
             FROM assets
             WHERE folder_id IS NULL AND trashed=0",
            [],
            |r| r.get(0),
        )?;
        Ok(count.max(0) as usize)
    }

    // =========================================================================
    // Local Derived Document Content Cache & Version Stack Queries
    // =========================================================================

    pub fn cached_document_plain_text(
        &self,
        asset_id: Uuid,
        expected_content_hash: &str,
    ) -> CoreResult<Option<String>> {
        let conn = self.lock_conn()?;
        Self::cached_plain_text_conn(&conn, &format_swift_uuid(&asset_id), expected_content_hash)
    }

    pub fn cached_structured_document(
        &self,
        asset_id: Uuid,
        expected_content_hash: &str,
    ) -> CoreResult<Option<(StructuredDocumentPayload, i64)>> {
        let conn = self.lock_conn()?;
        let id_str = format_swift_uuid(&asset_id);
        let row: Option<(String, i32, Vec<u8>, i64)> = conn
            .query_row(
                "SELECT content_hash, schema_version, structured_json, simhash64
                 FROM document_content_cache
                 WHERE asset_id=?1",
                params![id_str],
                |r| Ok((r.get(0)?, r.get(1)?, r.get(2)?, r.get(3)?)),
            )
            .optional()?;
        let Some((hash, schema_ver, json_bytes, simhash64)) = row else {
            return Ok(None);
        };
        if schema_ver != DOCUMENT_CACHE_SCHEMA_VERSION
            || (!expected_content_hash.is_empty() && hash != expected_content_hash)
        {
            return Ok(None);
        }
        let payload: StructuredDocumentPayload = serde_json::from_slice(&json_bytes)?;
        Ok(Some((payload, simhash64)))
    }

    pub fn upsert_document_content_cache(
        &self,
        asset_id: Uuid,
        content_hash: &str,
        payload: &StructuredDocumentPayload,
        simhash64: i64,
    ) -> CoreResult<()> {
        self.with_transaction(|conn| {
            Self::upsert_document_content_cache_conn(
                conn,
                asset_id,
                content_hash,
                payload,
                simhash64,
            )
        })
    }

    pub(crate) fn upsert_document_content_cache_conn(
        conn: &Connection,
        asset_id: Uuid,
        content_hash: &str,
        payload: &StructuredDocumentPayload,
        simhash64: i64,
    ) -> CoreResult<()> {
        let json_bytes = serde_json::to_vec(payload)?;
        let updated_unix = Utc::now().timestamp_millis() as f64 / 1000.0;
        let id_str = format_swift_uuid(&asset_id);
        conn.execute(
            "INSERT INTO document_content_cache (asset_id, content_hash, schema_version, structured_json, plain_text, simhash64, updated_at)
             VALUES (?1, ?2, ?3, ?4, ?5, ?6, ?7)
             ON CONFLICT(asset_id) DO UPDATE SET
                content_hash=excluded.content_hash,
                schema_version=excluded.schema_version,
                structured_json=excluded.structured_json,
                plain_text=excluded.plain_text,
                simhash64=excluded.simhash64,
                updated_at=excluded.updated_at",
            params![
                id_str,
                content_hash,
                DOCUMENT_CACHE_SCHEMA_VERSION,
                json_bytes,
                payload.plain_text,
                simhash64,
                updated_unix,
            ],
        )?;
        if let Some(asset) = Self::asset_by_id_conn(conn, asset_id)? {
            let fields = Self::search_fields(&asset, Some(&payload.plain_text));
            Self::rebuild_fts_row_conn(conn, &id_str, &fields, true)?;
        }
        Ok(())
    }

    pub fn document_simhashes(
        &self,
        excluding_asset_id: Option<Uuid>,
    ) -> CoreResult<HashMap<Uuid, i64>> {
        let conn = self.lock_conn()?;
        let mut stmt = conn.prepare(
            "SELECT c.asset_id, c.simhash64
             FROM document_content_cache c
             JOIN assets a ON a.id = c.asset_id
             WHERE a.trashed = 0 AND c.simhash64 <> 0",
        )?;
        let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, i64>(1)?)))?;
        let mut out = HashMap::new();
        for row in rows {
            let (id_str, hash) = row?;
            if let Ok(uid) = Uuid::parse_str(&id_str) {
                if excluding_asset_id != Some(uid) {
                    out.insert(uid, hash);
                }
            }
        }
        Ok(out)
    }

    pub fn fetch_version_stack_siblings(&self, group_id: Uuid) -> CoreResult<Vec<AssetRecord>> {
        let conn = self.lock_conn()?;
        Self::fetch_version_stack_siblings_conn(&conn, group_id)
    }

    fn fetch_version_stack_siblings_conn(
        conn: &Connection,
        group_id: Uuid,
    ) -> CoreResult<Vec<AssetRecord>> {
        let gid_str = format_swift_uuid(&group_id);
        let mut stmt = conn.prepare(
            "SELECT payload FROM assets
             WHERE json_extract(CAST(payload AS TEXT), '$.richMetadata.versionStack.groupID') = ?1",
        )?;
        let rows = stmt.query_map(params![gid_str], |r| r.get::<_, Vec<u8>>(0))?;
        let mut out = Vec::new();
        for row in rows {
            let bytes = row?;
            out.push(serde_json::from_slice::<AssetRecord>(&bytes)?);
        }
        Ok(crate::models::core::AssetVersionStackMetadata::sorted_versions(&out))
    }

    pub fn fetch_stacked_assets(&self) -> CoreResult<Vec<AssetRecord>> {
        let conn = self.lock_conn()?;
        let mut stmt = conn.prepare(
            "SELECT payload FROM assets
             WHERE json_extract(CAST(payload AS TEXT), '$.richMetadata.versionStack.groupID') IS NOT NULL",
        )?;
        let rows = stmt.query_map([], |r| r.get::<_, Vec<u8>>(0))?;
        let mut out = Vec::new();
        for row in rows {
            let bytes = row?;
            out.push(serde_json::from_slice::<AssetRecord>(&bytes)?);
        }
        Ok(out)
    }

    pub fn fetch_version_link_candidates(
        &self,
        anchor: &AssetRecord,
        query: &str,
        limit: usize,
    ) -> CoreResult<Vec<AssetRecord>> {
        use crate::media::are_media_kinds_stack_compatible;

        let conn = self.lock_conn()?;
        let anchor_id = format_swift_uuid(&anchor.id);
        let group_id = anchor
            .version_stack()
            .map(|stack| format_swift_uuid(&stack.group_id));
        let query = query.trim().to_lowercase();
        let visual = [
            MediaKind::Image,
            MediaKind::AnimatedImage,
            MediaKind::DesignFile,
        ];
        let kinds = if are_media_kinds_stack_compatible(anchor.media_kind, MediaKind::Image) {
            visual.map(|kind| kind.raw_value())
        } else {
            [anchor.media_kind.raw_value(); 3]
        };
        let mut stmt = conn.prepare(
            "SELECT payload, title,
                    CASE WHEN ?6 THEN json_extract(CAST(payload AS TEXT), '$.fileName') END
             FROM assets
             WHERE trashed=0 AND id<>?1 AND kind IN (?2, ?3, ?4)
               AND (?5 IS NULL OR json_extract(CAST(payload AS TEXT),
                   '$.richMetadata.versionStack.groupID') IS NOT ?5)
             ORDER BY created DESC, id",
        )?;
        let mut rows = stmt.query(params![
            anchor_id,
            kinds[0],
            kinds[1],
            kinds[2],
            group_id,
            !query.is_empty()
        ])?;
        let mut candidates = Vec::new();
        while candidates.len() < limit {
            let Some(row) = rows.next()? else { break };
            if !query.is_empty() {
                let title: String = row.get(1)?;
                let file_name: Option<String> = row.get(2)?;
                if !title.to_lowercase().contains(&query)
                    && !file_name.is_some_and(|name| name.to_lowercase().contains(&query))
                {
                    continue;
                }
            }
            let payload: Vec<u8> = row.get(0)?;
            candidates.push(serde_json::from_slice(&payload)?);
        }
        Ok(candidates)
    }

    pub fn fetch_assets_by_ids(&self, ids: &[Uuid]) -> CoreResult<Vec<AssetRecord>> {
        let conn = self.lock_conn()?;
        let mut out = Vec::with_capacity(ids.len());
        for &id in ids {
            if let Some(asset) = Self::asset_by_id_conn(&conn, id)? {
                out.push(asset);
            }
        }
        Ok(out)
    }

    pub fn is_empty(&self) -> CoreResult<bool> {
        let conn = self.lock_conn()?;
        let exists: Option<i64> = conn
            .query_row(
                "SELECT 1 FROM assets UNION ALL SELECT 1 FROM boards UNION ALL SELECT 1 FROM folders LIMIT 1",
                [],
                |r| r.get(0),
            )
            .optional()?;
        Ok(exists.is_none())
    }

    pub fn fetch_boards(&self) -> CoreResult<Vec<MoodboardDocument>> {
        let conn = self.lock_conn()?;
        Self::fetch_boards_conn(&conn)
    }

    fn fetch_boards_conn(conn: &Connection) -> CoreResult<Vec<MoodboardDocument>> {
        let mut stmt = conn.prepare("SELECT payload FROM boards")?;
        let rows = stmt.query_map([], |r| r.get::<_, Vec<u8>>(0))?;
        let mut boards = Vec::new();
        for row in rows {
            let bytes = row?;
            boards.push(serde_json::from_slice::<MoodboardDocument>(&bytes)?);
        }
        boards.sort_by(|a, b| {
            b.updated_at
                .cmp(&a.updated_at)
                .then_with(|| format_swift_uuid(&b.id).cmp(&format_swift_uuid(&a.id)))
        });
        Ok(boards)
    }

    pub fn board(&self, id: Uuid) -> CoreResult<Option<MoodboardDocument>> {
        let conn = self.lock_conn()?;
        Self::board_by_id_conn(&conn, id)
    }

    fn board_by_id_conn(conn: &Connection, id: Uuid) -> CoreResult<Option<MoodboardDocument>> {
        let blob: Option<Vec<u8>> = conn
            .query_row(
                "SELECT payload FROM boards WHERE id=?1",
                params![format_swift_uuid(&id)],
                |r| r.get(0),
            )
            .optional()?;
        match blob {
            Some(bytes) => Ok(Some(serde_json::from_slice(&bytes)?)),
            None => Ok(None),
        }
    }

    pub fn upsert_board(&self, board: &MoodboardDocument) -> CoreResult<()> {
        self.with_transaction(|conn| Self::put_board_conn(conn, board))
    }

    pub(crate) fn put_board_conn(conn: &Connection, board: &MoodboardDocument) -> CoreResult<()> {
        let id = format_swift_uuid(&board.id);
        let payload = canonical_json_bytes(board)?;
        conn.execute(
            "INSERT INTO boards VALUES (?1, ?2, ?3)
             ON CONFLICT(id) DO UPDATE SET pinned=excluded.pinned, payload=excluded.payload",
            params![id, i32::from(board.pinned_offline), payload],
        )?;
        conn.execute("DELETE FROM board_assets WHERE board_id=?1", params![id])?;
        let unique_assets: HashSet<Uuid> = board.referenced_asset_ids().into_iter().collect();
        let mut stmt = conn.prepare_cached("INSERT INTO board_assets VALUES (?1, ?2)")?;
        for asset_id in unique_assets {
            stmt.execute(params![id, format_swift_uuid(&asset_id)])?;
        }
        Ok(())
    }

    pub fn remove_board(&self, id: Uuid) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        Self::remove_board_conn(&conn, id)
    }

    fn remove_board_conn(conn: &Connection, id: Uuid) -> CoreResult<()> {
        conn.execute(
            "DELETE FROM boards WHERE id=?1",
            params![format_swift_uuid(&id)],
        )?;
        Ok(())
    }

    pub fn protected_asset_ids(&self) -> CoreResult<HashSet<Uuid>> {
        let conn = self.lock_conn()?;
        Self::protected_asset_ids_conn(&conn)
    }

    fn protected_asset_ids_conn(conn: &Connection) -> CoreResult<HashSet<Uuid>> {
        let mut stmt = conn.prepare(
            "SELECT id FROM assets WHERE pinned=1
             UNION SELECT asset_id FROM board_assets a JOIN boards b ON a.board_id=b.id WHERE b.pinned=1",
        )?;
        let rows = stmt.query_map([], |r| r.get::<_, String>(0))?;
        let mut out = HashSet::new();
        for row in rows {
            let s = row?;
            if let Ok(uuid) = Uuid::parse_str(&s) {
                out.insert(uuid);
            }
        }
        Ok(out)
    }

    fn is_protected_asset_conn(conn: &Connection, id: Uuid) -> CoreResult<bool> {
        let key = format_swift_uuid(&id);
        let exists: Option<i64> = conn
            .query_row(
                "SELECT 1 FROM assets WHERE id=?1 AND pinned=1
                 UNION SELECT 1 FROM board_assets a JOIN boards b ON a.board_id=b.id WHERE a.asset_id=?1 AND b.pinned=1
                 LIMIT 1",
                params![key],
                |r| r.get(0),
            )
            .optional()?;
        Ok(exists.is_some())
    }

    /// Returns all non-trashed `WebBookmark` assets currently carrying an attached video file in
    /// one SQL query (eliminating N+1 lookups during cache statistics and eviction).
    pub fn active_video_bookmarks(&self) -> CoreResult<Vec<AssetRecord>> {
        let conn = self.lock_conn()?;
        let mut stmt =
            conn.prepare("SELECT payload FROM assets WHERE trashed=0 AND kind='webBookmark'")?;
        let rows = stmt.query_map([], |r| r.get::<_, Vec<u8>>(0))?;
        let mut out = Vec::new();
        for row in rows {
            let bytes = row?;
            if let Ok(asset) = serde_json::from_slice::<AssetRecord>(&bytes) {
                if asset.has_attached_video_file() {
                    out.push(asset);
                }
            }
        }
        Ok(out)
    }

    /// Returns IDs of all non-trashed `WebBookmark` assets currently carrying an attached video file.
    pub fn active_video_bookmark_ids(&self) -> CoreResult<HashSet<Uuid>> {
        Ok(self
            .active_video_bookmarks()?
            .into_iter()
            .map(|a| a.id)
            .collect())
    }

    /// Returns all asset IDs currently indexed in `board_assets` for `board_id`.
    pub fn board_asset_ids(&self, board_id: Uuid) -> CoreResult<HashSet<Uuid>> {
        let conn = self.lock_conn()?;
        let mut stmt = conn.prepare("SELECT asset_id FROM board_assets WHERE board_id=?1")?;
        let rows = stmt.query_map(params![format_swift_uuid(&board_id)], |r| {
            r.get::<_, String>(0)
        })?;
        let mut out = HashSet::new();
        for row in rows {
            let s = row?;
            if let Ok(uuid) = Uuid::parse_str(&s) {
                out.insert(uuid);
            }
        }
        Ok(out)
    }

    pub fn quick_jump(&self, query: &str, limit: usize) -> CoreResult<Vec<QuickJumpMatch>> {
        if limit == 0 {
            return Ok(Vec::new());
        }
        let conn = self.lock_conn()?;
        let mut matches = Vec::new();

        let add = |matches: &mut Vec<QuickJumpMatch>,
                   title: String,
                   kind: QuickJumpKind,
                   subtitle: String,
                   uuid: Option<Uuid>,
                   tag: Option<String>| {
            if let Some(score) = search_text::fuzzy_score(query, &title) {
                let suffix = uuid
                    .map(|u| format_swift_uuid(&u))
                    .unwrap_or_else(|| title.clone());
                matches.push(QuickJumpMatch {
                    id: format!("{}-{suffix}", kind.raw_value()),
                    kind,
                    title,
                    subtitle,
                    target_uuid: uuid,
                    tag_name: tag,
                    score,
                });
            }
        };

        for board in Self::fetch_boards_conn(&conn)? {
            add(
                &mut matches,
                board.title.clone(),
                QuickJumpKind::Moodboard,
                format!("情绪板 · {} 项", board.nodes.len()),
                Some(board.id),
                None,
            );
        }
        for folder in Self::fetch_folders_conn(&conn)? {
            add(
                &mut matches,
                folder.name.clone(),
                QuickJumpKind::Folder,
                "文件夹".to_string(),
                Some(folder.id),
                None,
            );
        }
        for tag in Self::fetch_tag_counts_conn(&conn)? {
            add(
                &mut matches,
                tag.name.clone(),
                QuickJumpKind::Tag,
                format!("标签 · {} 项", tag.count),
                None,
                Some(tag.name.clone()),
            );
        }

        let filters = FilterCriteria {
            search_query: query.to_string(),
            sort_by: SortOrder::Relevance,
            ..FilterCriteria::default()
        };
        for item in Self::fetch_assets_conn(&conn, &filters, Some(limit.max(60)))? {
            let score = search_text::fuzzy_score(query, &item.title).unwrap_or(0.55);
            let subtitle = item.display_type_label();
            matches.push(QuickJumpMatch {
                id: format!("asset-{}", format_swift_uuid(&item.id)),
                kind: QuickJumpKind::Asset,
                title: item.title,
                subtitle,
                target_uuid: Some(item.id),
                tag_name: None,
                score,
            });
        }

        matches.sort_by(|a, b| {
            b.score
                .partial_cmp(&a.score)
                .unwrap_or(std::cmp::Ordering::Equal)
                .then_with(|| a.title.cmp(&b.title))
                .then_with(|| a.id.cmp(&b.id))
        });
        matches.truncate(limit);
        Ok(matches)
    }

    // =========================================================================
    // Key-Value Sync State, Sync Ops Journal & Original Cache LRU Timestamps
    // =========================================================================

    pub fn state<T: DeserializeOwned>(&self, key: &str) -> CoreResult<Option<T>> {
        let conn = self.lock_conn()?;
        Self::state_conn(&conn, key)
    }

    fn state_conn<T: DeserializeOwned>(conn: &Connection, key: &str) -> CoreResult<Option<T>> {
        let blob: Option<Vec<u8>> = conn
            .query_row(
                "SELECT payload FROM sync_state WHERE key=?1",
                params![key],
                |r| r.get(0),
            )
            .optional()?;
        match blob {
            Some(bytes) => Ok(Some(serde_json::from_slice(&bytes)?)),
            None => Ok(None),
        }
    }

    pub fn states_with_prefix<T: DeserializeOwned>(
        &self,
        prefix: &str,
    ) -> CoreResult<Vec<(String, T)>> {
        let conn = self.lock_conn()?;
        Self::states_with_prefix_conn(&conn, prefix)
    }

    fn next_prefix_bound(prefix: &str) -> Option<String> {
        let mut chars: Vec<char> = prefix.chars().collect();
        while let Some(last) = chars.pop() {
            let mut next_code = (last as u32).saturating_add(1);
            if (0xD800..=0xDFFF).contains(&next_code) {
                next_code = 0xE000;
            }
            if let Some(next_ch) = char::from_u32(next_code) {
                chars.push(next_ch);
                return Some(chars.into_iter().collect());
            }
        }
        None
    }

    fn states_with_prefix_conn<T: DeserializeOwned>(
        conn: &Connection,
        prefix: &str,
    ) -> CoreResult<Vec<(String, T)>> {
        let mut out = Vec::new();
        if prefix.is_empty() {
            let mut stmt = conn.prepare("SELECT key, payload FROM sync_state")?;
            let rows = stmt.query_map([], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, Vec<u8>>(1)?))
            })?;
            for row in rows {
                let (k, bytes) = row?;
                out.push((k, serde_json::from_slice(&bytes)?));
            }
            return Ok(out);
        }
        if let Some(upper) = Self::next_prefix_bound(prefix) {
            let mut stmt =
                conn.prepare("SELECT key, payload FROM sync_state WHERE key >= ?1 AND key < ?2")?;
            let rows = stmt.query_map(params![prefix, upper], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, Vec<u8>>(1)?))
            })?;
            for row in rows {
                let (k, bytes) = row?;
                out.push((k, serde_json::from_slice(&bytes)?));
            }
        } else {
            let mut stmt = conn.prepare(
                "SELECT key, payload FROM sync_state WHERE substr(key, 1, length(?1)) = ?1",
            )?;
            let rows = stmt.query_map(params![prefix], |r| {
                Ok((r.get::<_, String>(0)?, r.get::<_, Vec<u8>>(1)?))
            })?;
            for row in rows {
                let (k, bytes) = row?;
                out.push((k, serde_json::from_slice(&bytes)?));
            }
        }
        Ok(out)
    }

    pub fn set_state<T: Serialize>(&self, key: &str, value: Option<&T>) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        Self::set_state_conn(&conn, key, value)
    }

    fn set_state_conn<T: Serialize>(
        conn: &Connection,
        key: &str,
        value: Option<&T>,
    ) -> CoreResult<()> {
        match value {
            Some(v) => {
                let bytes = canonical_json_bytes(v)?;
                conn.execute(
                    "INSERT OR REPLACE INTO sync_state VALUES (?1, ?2)",
                    params![key, bytes],
                )?;
            }
            None => {
                conn.execute("DELETE FROM sync_state WHERE key=?1", params![key])?;
            }
        }
        Ok(())
    }

    pub fn append_op<T: Serialize>(&self, op: &T) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        Self::append_op_conn(&conn, op)
    }

    fn append_op_conn<T: Serialize>(conn: &Connection, op: &T) -> CoreResult<()> {
        let bytes = canonical_json_bytes(op)?;
        conn.execute("INSERT INTO sync_ops(payload) VALUES (?1)", params![bytes])?;
        Ok(())
    }

    pub fn pending_ops<T: DeserializeOwned>(&self, limit: usize) -> CoreResult<Vec<(i64, T)>> {
        let conn = self.lock_conn()?;
        let mut stmt = conn.prepare("SELECT seq, payload FROM sync_ops ORDER BY seq LIMIT ?1")?;
        let rows = stmt.query_map(params![limit as i64], |r| {
            Ok((r.get::<_, i64>(0)?, r.get::<_, Vec<u8>>(1)?))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (seq, bytes) = row?;
            out.push((seq, serde_json::from_slice(&bytes)?));
        }
        Ok(out)
    }

    pub fn pending_ops_after<T: DeserializeOwned>(
        &self,
        after_seq: i64,
        limit: usize,
    ) -> CoreResult<Vec<(i64, T)>> {
        let conn = self.lock_conn()?;
        let mut stmt =
            conn.prepare("SELECT seq, payload FROM sync_ops WHERE seq>?1 ORDER BY seq LIMIT ?2")?;
        let rows = stmt.query_map(params![after_seq, limit as i64], |r| {
            Ok((r.get::<_, i64>(0)?, r.get::<_, Vec<u8>>(1)?))
        })?;
        let mut out = Vec::new();
        for row in rows {
            let (seq, bytes) = row?;
            out.push((seq, serde_json::from_slice(&bytes)?));
        }
        Ok(out)
    }

    pub fn acknowledge_ops(&self, through_seq: i64) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        conn.execute("DELETE FROM sync_ops WHERE seq<=?1", params![through_seq])?;
        Ok(())
    }

    pub fn pending_op_count(&self) -> CoreResult<usize> {
        let conn = self.lock_conn()?;
        let count: i64 = conn.query_row("SELECT COUNT(*) FROM sync_ops", [], |r| r.get(0))?;
        Ok(count.max(0) as usize)
    }

    pub fn pending_op_count_after(&self, after_seq: i64) -> CoreResult<usize> {
        let conn = self.lock_conn()?;
        let count: i64 = conn.query_row(
            "SELECT COUNT(*) FROM sync_ops WHERE seq>?1",
            params![after_seq],
            |r| r.get(0),
        )?;
        Ok(count.max(0) as usize)
    }

    pub fn max_pending_op_seq(&self) -> CoreResult<i64> {
        let conn = self.lock_conn()?;
        let max_seq: i64 =
            conn.query_row("SELECT COALESCE(MAX(seq), 0) FROM sync_ops", [], |r| {
                r.get(0)
            })?;
        Ok(max_seq)
    }

    pub fn clear_migration_sync_state(&self) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        Self::clear_migration_sync_state_conn(&conn)
    }

    fn clear_migration_sync_state_conn(conn: &Connection) -> CoreResult<()> {
        conn.execute("DELETE FROM sync_ops", [])?;
        conn.execute(
            "DELETE FROM sync_state
             WHERE key LIKE 'remote.%'
                OR key LIKE 'local.delete.%'
                OR key LIKE 'deleted.drive.%'
                OR key LIKE 'deleted.identity.%'
                OR key LIKE 'deleted.folder.%'
                OR key LIKE 'linked.scope.%'
                OR key LIKE 'clock.%'
                OR key LIKE 'projection.%'",
            [],
        )?;
        Ok(())
    }

    pub fn touch_original(&self, id: Uuid, now: DateTime<Utc>) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        Self::touch_original_conn(&conn, id, now)
    }

    /// Updates `original_cache` access timestamps for all `ids` inside a single SQLite transaction
    /// so batch clipboard copies and exports never pay per-asset transaction overhead.
    pub fn touch_originals_batch(&self, ids: &[Uuid], now: DateTime<Utc>) -> CoreResult<()> {
        if ids.is_empty() {
            return Ok(());
        }
        let ts = now.timestamp_millis() as f64 / 1000.0;
        let mut seen = HashSet::with_capacity(ids.len());
        self.with_transaction(|conn| {
            let mut stmt = conn.prepare("INSERT OR REPLACE INTO original_cache VALUES (?1, ?2)")?;
            for &id in ids {
                if seen.insert(id) {
                    stmt.execute(params![format_swift_uuid(&id), ts])?;
                }
            }
            Ok(())
        })
    }

    fn touch_original_conn(conn: &Connection, id: Uuid, now: DateTime<Utc>) -> CoreResult<()> {
        let ts = now.timestamp_millis() as f64 / 1000.0;
        conn.execute(
            "INSERT OR REPLACE INTO original_cache VALUES (?1, ?2)",
            params![format_swift_uuid(&id), ts],
        )?;
        Ok(())
    }

    pub fn pending_content_asset_ids(
        &self,
        after_seq: i64,
        matching: Option<Uuid>,
    ) -> CoreResult<HashSet<Uuid>> {
        let conn = self.lock_conn()?;
        Self::pending_content_asset_ids_conn(&conn, after_seq, matching)
    }

    fn pending_content_asset_ids_conn(
        conn: &Connection,
        after_seq: i64,
        matching: Option<Uuid>,
    ) -> CoreResult<HashSet<Uuid>> {
        let mut stmt = conn.prepare("SELECT payload FROM sync_ops WHERE seq>?1 ORDER BY seq")?;
        let rows = stmt.query_map(params![after_seq], |r| r.get::<_, Vec<u8>>(0))?;
        let mut out = HashSet::new();
        for row in rows {
            let bytes = row?;
            let Ok(op) = serde_json::from_slice::<SyncOperation>(&bytes) else {
                continue;
            };
            if op.project_location == Some(false) {
                continue;
            }
            if let SyncOperationChange::Asset(delta) = op.change {
                if delta.touches_content() && matching.is_none_or(|target| target == delta.id) {
                    out.insert(delta.id);
                }
            }
        }
        Ok(out)
    }

    pub fn original_access_times(&self) -> CoreResult<HashMap<Uuid, DateTime<Utc>>> {
        let conn = self.lock_conn()?;
        Self::original_access_times_conn(&conn)
    }

    fn original_access_times_conn(conn: &Connection) -> CoreResult<HashMap<Uuid, DateTime<Utc>>> {
        let mut stmt = conn.prepare("SELECT asset_id, accessed_at FROM original_cache")?;
        let rows = stmt.query_map([], |r| Ok((r.get::<_, String>(0)?, r.get::<_, f64>(1)?)))?;
        let mut out = HashMap::new();
        for row in rows {
            let (id_str, ts) = row?;
            if let Ok(uuid) = Uuid::parse_str(&id_str) {
                let ms = (ts * 1000.0).round() as i64;
                if let Some(dt) = Utc.timestamp_millis_opt(ms).single() {
                    out.insert(uuid, dt);
                }
            }
        }
        Ok(out)
    }

    pub fn remove_original_cache_entries(&self, ids: &[Uuid]) -> CoreResult<()> {
        if ids.is_empty() {
            return Ok(());
        }
        self.with_transaction(|conn| Self::remove_original_cache_entries_conn(conn, ids))
    }

    fn remove_original_cache_entries_conn(conn: &Connection, ids: &[Uuid]) -> CoreResult<()> {
        for id in ids {
            conn.execute(
                "DELETE FROM original_cache WHERE asset_id=?1",
                params![format_swift_uuid(id)],
            )?;
        }
        Ok(())
    }

    // =========================================================================
    // Asset Vectors (Feature Print + Float16/Float32 Cosine Search)
    // =========================================================================

    pub fn save_vector(&self, id: Uuid, vector: &AssetVector) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        Self::save_vector_conn(&conn, id, vector)
    }

    fn save_vector_conn(conn: &Connection, id: Uuid, vector: &AssetVector) -> CoreResult<()> {
        let current = Self::vector_conn(conn, id)?;
        let feature = vector
            .feature_print
            .clone()
            .or_else(|| current.as_ref().and_then(|c| c.feature_print.clone()));
        let embedding = vector
            .embedding
            .clone()
            .or_else(|| current.as_ref().and_then(|c| c.embedding.clone()));
        let model = if vector.embedding.is_none() {
            current.as_ref().and_then(|c| c.embedding_model.clone())
        } else {
            vector.embedding_model.clone()
        };
        let precision = if vector.embedding.is_none() {
            current
                .as_ref()
                .map(|c| c.precision)
                .unwrap_or(EmbeddingPrecision::Float16)
        } else {
            vector.precision
        };
        let emb_blob = embedding.as_deref().map(|e| precision.encode(e));

        conn.execute(
            "INSERT OR REPLACE INTO asset_vectors VALUES (?1, ?2, ?3, ?4, ?5)",
            params![
                format_swift_uuid(&id),
                feature,
                emb_blob,
                precision.raw_value(),
                model,
            ],
        )?;
        Ok(())
    }

    pub fn vector(&self, id: Uuid) -> CoreResult<Option<AssetVector>> {
        let conn = self.lock_conn()?;
        Self::vector_conn(&conn, id)
    }

    fn vector_conn(conn: &Connection, id: Uuid) -> CoreResult<Option<AssetVector>> {
        conn.query_row(
            "SELECT feature_print, embedding, precision, embedding_model FROM asset_vectors WHERE asset_id=?1",
            params![format_swift_uuid(&id)],
            Self::read_vector_row,
        )
        .optional()
        .map_err(Into::into)
    }

    pub fn vectors(&self) -> CoreResult<HashMap<Uuid, AssetVector>> {
        let conn = self.lock_conn()?;
        Self::vectors_conn(&conn)
    }

    fn vectors_conn(conn: &Connection) -> CoreResult<HashMap<Uuid, AssetVector>> {
        let mut stmt = conn.prepare(
            "SELECT feature_print, embedding, precision, embedding_model, asset_id FROM asset_vectors",
        )?;
        let rows = stmt.query_map([], |r| {
            let vec = Self::read_vector_row(r)?;
            let id_str: String = r.get(4)?;
            Ok((id_str, vec))
        })?;
        let mut out = HashMap::new();
        for row in rows {
            let (id_str, vec) = row?;
            if let Ok(uuid) = Uuid::parse_str(&id_str) {
                out.insert(uuid, vec);
            }
        }
        Ok(out)
    }

    fn read_vector_row(row: &rusqlite::Row<'_>) -> rusqlite::Result<AssetVector> {
        let feature_print: Option<Vec<u8>> = row.get(0)?;
        let emb_blob: Option<Vec<u8>> = row.get(1)?;
        let precision_raw: Option<i32> = row.get(2)?;
        let model: Option<String> = row.get(3)?;
        let precision = EmbeddingPrecision::from_raw(precision_raw.unwrap_or(16));
        let embedding = emb_blob.as_deref().map(|b| precision.decode(b));
        let embedding_model = model.filter(|s| !s.is_empty());
        Ok(AssetVector {
            feature_print,
            embedding,
            embedding_model,
            precision,
        })
    }

    /// Saves a strictly local perceptual visual descriptor blob keyed by `fingerprint`.
    /// Never emits a sync op or mutates `asset_vectors.feature_print`.
    pub fn save_local_visual_descriptor(
        &self,
        id: Uuid,
        fingerprint: &str,
        descriptor: &[u8],
    ) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        conn.execute(
            "INSERT OR REPLACE INTO local_visual_descriptors (asset_id, fingerprint, descriptor) VALUES (?1, ?2, ?3)",
            params![format_swift_uuid(&id), fingerprint, descriptor],
        )?;
        Ok(())
    }

    /// Loads all cached local perceptual visual descriptors as `asset_id -> (fingerprint, bytes)`.
    pub fn local_visual_descriptors(&self) -> CoreResult<HashMap<Uuid, (String, Vec<u8>)>> {
        let conn = self.lock_conn()?;
        let mut stmt =
            conn.prepare("SELECT asset_id, fingerprint, descriptor FROM local_visual_descriptors")?;
        let rows = stmt.query_map([], |r| {
            let id_str: String = r.get(0)?;
            let fingerprint: String = r.get(1)?;
            let bytes: Vec<u8> = r.get(2)?;
            Ok((id_str, fingerprint, bytes))
        })?;
        let mut out = HashMap::new();
        for row in rows {
            let (id_str, fingerprint, bytes) = row?;
            if let Ok(uuid) = Uuid::parse_str(&id_str) {
                out.insert(uuid, (fingerprint, bytes));
            }
        }
        Ok(out)
    }

    /// Returns top `limit` non-trashed assets ranked by embedding cosine similarity above `min_score`.
    pub fn search_by_embedding(
        &self,
        query_embedding: &[f32],
        limit: usize,
        min_score: f32,
    ) -> CoreResult<Vec<(Uuid, f32)>> {
        let active_vectors = {
            let conn = self.lock_conn()?;
            let mut stmt = conn.prepare(
                "SELECT v.feature_print, v.embedding, v.precision, v.embedding_model, v.asset_id \
                 FROM asset_vectors v \
                 JOIN assets a ON v.asset_id = a.id \
                 WHERE a.trashed = 0",
            )?;
            let rows = stmt.query_map([], |r| {
                let vec = Self::read_vector_row(r)?;
                let id_str: String = r.get(4)?;
                Ok((id_str, vec))
            })?;
            let mut out = HashMap::new();
            for row in rows {
                let (id_str, vec) = row?;
                if let Ok(uuid) = Uuid::parse_str(&id_str) {
                    out.insert(uuid, vec);
                }
            }
            out
        };
        let mut scored: Vec<(Uuid, f32)> = active_vectors
            .into_iter()
            .filter_map(|(id, vec)| {
                let emb = vec.embedding.as_deref()?;
                let sim = cosine_similarity(query_embedding, emb)?;
                if sim >= min_score {
                    Some((id, sim))
                } else {
                    None
                }
            })
            .collect();
        scored.sort_by(|a, b| {
            b.1.partial_cmp(&a.1)
                .unwrap_or(std::cmp::Ordering::Equal)
                .then_with(|| format_swift_uuid(&a.0).cmp(&format_swift_uuid(&b.0)))
        });
        scored.truncate(limit);
        Ok(scored)
    }

    // =========================================================================
    // CRDT Sync Operations Engine (1:1 with SyncOperations.swift)
    // =========================================================================

    pub fn device_id(&self) -> CoreResult<String> {
        self.with_transaction(Self::device_id_conn)
    }

    fn device_id_conn(conn: &Connection) -> CoreResult<String> {
        if let Some(id) = Self::state_conn::<String>(conn, "deviceID")? {
            return Ok(id);
        }
        let id = Uuid::new_v4().simple().to_string();
        Self::set_state_conn(conn, "deviceID", Some(&id))?;
        Ok(id)
    }

    pub fn record(&self, change: SyncOperationChange, project_location: bool) -> CoreResult<()> {
        self.with_transaction(|conn| Self::record_conn(conn, change, project_location))
    }

    fn record_conn(
        conn: &Connection,
        change: SyncOperationChange,
        project_location: bool,
    ) -> CoreResult<()> {
        let previous: i64 = Self::state_conn(conn, "hlc")?.unwrap_or(0);
        let now = Utc::now().timestamp_millis() * 1_024;
        let stamp = SyncStamp {
            time: now.max(previous + 1),
            device: Self::device_id_conn(conn)?,
        };
        let op = SyncOperation {
            stamp,
            change,
            project_location: if project_location { None } else { Some(false) },
        };
        Self::apply_op_conn(conn, &op)?;
        Self::append_op_conn(conn, &op)?;
        Ok(())
    }

    pub fn save_asset_locally(
        &self,
        value: &AssetRecord,
        project_location: bool,
    ) -> CoreResult<AssetRecord> {
        self.with_transaction(|conn| Self::save_asset_locally_conn(conn, value, project_location))
    }

    fn save_asset_locally_conn(
        conn: &Connection,
        value: &AssetRecord,
        project_location: bool,
    ) -> CoreResult<AssetRecord> {
        if Self::is_tombstoned_conn(conn, "asset", value.id)? {
            return Err(CoreError::NotFound(format_swift_uuid(&value.id)));
        }
        let existing = Self::asset_by_id_conn(conn, value.id)?;
        let mut asset = value.clone();
        let mut prior = existing;
        // Mounted filesystem IDs are local view identifiers and must not propagate remotely.
        if asset
            .drive_file_id
            .as_deref()
            .is_some_and(|s| s.starts_with("mounted-"))
        {
            asset.drive_file_id = prior.as_ref().and_then(|p| p.drive_file_id.clone());
        }
        if prior
            .as_ref()
            .and_then(|p| p.drive_file_id.as_deref())
            .is_some_and(|s| s.starts_with("mounted-"))
        {
            if let Some(ref mut p) = prior {
                p.drive_file_id = None;
            }
            if asset
                .drive_file_id
                .as_deref()
                .is_some_and(|s| s.starts_with("mounted-"))
            {
                asset.drive_file_id = None;
            }
        }

        let delta = AssetChanges::diff(&asset, prior.as_ref())?;
        if !delta.is_empty() {
            Self::record_conn(conn, SyncOperationChange::Asset(delta), project_location)?;
        }
        let saved = Self::asset_by_id_conn(conn, value.id)?.unwrap_or_else(|| value.clone());
        let mut saved = saved;
        saved.is_local_original_cached = value.is_local_original_cached;
        saved
            .linked_original_path
            .clone_from(&value.linked_original_path);
        saved.drive_file_id = value.drive_file_id.clone();
        Self::put_asset_conn(conn, &saved)?;
        Ok(saved)
    }

    /// Atomically persists a downloaded/refreshed remote original inside a single SQLite
    /// transaction. Re-reads the latest committed row after async I/O and overlays ONLY
    /// original-refresh-owned technical fields plus non-destructive `AssetRichMetadata::merge_refreshed`,
    /// preserving concurrent user edits (`notes`, `tags`, `rating`, `videoClipAnnotations`,
    /// `versionStack`, `document.diffSummary`, `extraFields`, `sourceURL`, `ocrText`, `pinnedOffline`,
    /// `isTrashed`) and never clobbering `MediaKind::WebBookmark` identity.
    pub fn persist_remote_media_tx<F>(
        &self,
        rendered: &AssetRecord,
        matching: Option<&AssetRecord>,
        sync_thumbnails: bool,
        install_original: F,
    ) -> CoreResult<Option<AssetRecord>>
    where
        F: FnOnce(&AssetRecord) -> CoreResult<bool>,
    {
        self.persist_remote_media_after_seq_tx(
            rendered,
            matching,
            sync_thumbnails,
            0,
            install_original,
        )
    }

    pub fn persist_remote_media_after_seq_tx<F>(
        &self,
        rendered: &AssetRecord,
        matching: Option<&AssetRecord>,
        sync_thumbnails: bool,
        after_content_seq: i64,
        install_original: F,
    ) -> CoreResult<Option<AssetRecord>>
    where
        F: FnOnce(&AssetRecord) -> CoreResult<bool>,
    {
        self.with_transaction(|conn| {
            if Self::is_tombstoned_conn(conn, "asset", rendered.id)? {
                return Ok(None);
            }
            let mut result = if let Some(current) = Self::asset_by_id_conn(conn, rendered.id)? {
                if let Some(matched) = matching {
                    if current.drive_file_id != matched.drive_file_id {
                        return Ok(None);
                    }
                }
                if matching.and_then(|m| m.drive_file_id.as_ref()).is_some()
                    && rendered.content_hash != current.content_hash
                    && Self::pending_content_asset_ids_conn(
                        conn,
                        after_content_seq,
                        Some(current.id),
                    )?
                    .contains(&current.id)
                {
                    return Err(CoreError::InvalidOperation(
                        "本机原文件在同步期间有新改动。请重试同步。".to_string(),
                    ));
                }
                let mut merged = current.clone();
                merged.drive_file_id = rendered.drive_file_id.clone();
                merged.content_hash = rendered.content_hash.clone();
                merged.file_size_bytes = rendered.file_size_bytes;
                merged.mime_type = rendered.mime_type.clone();
                if current.media_kind != MediaKind::WebBookmark
                    || matching.is_some_and(|m| {
                        current.pixel_width == m.pixel_width
                            && current.pixel_height == m.pixel_height
                    })
                {
                    merged.pixel_width = rendered.pixel_width;
                    merged.pixel_height = rendered.pixel_height;
                }
                if rendered.duration_seconds.is_some() {
                    merged.duration_seconds = rendered.duration_seconds;
                }
                if !rendered.waveform_peaks.is_empty() {
                    merged.waveform_peaks = rendered.waveform_peaks.clone();
                }
                if current.media_kind != MediaKind::WebBookmark {
                    merged.media_kind = rendered.media_kind;
                }
                if !rendered.dominant_colors.is_empty() {
                    merged.dominant_colors = rendered.dominant_colors.clone();
                }
                if matching.is_none_or(|m| current.title == m.title) {
                    merged.title = rendered.title.clone();
                }
                if matching.is_none_or(|m| current.file_name == m.file_name) {
                    merged.file_name = rendered.file_name.clone();
                }
                if !current.is_trashed && matching.is_none_or(|m| current.folder_id == m.folder_id)
                {
                    merged.folder_id = rendered.folder_id;
                }
                if let Some(ref incoming_meta) = rendered.rich_metadata {
                    merged.rich_metadata = Some(AssetRichMetadata::merge_refreshed(
                        current.rich_metadata.as_ref(),
                        incoming_meta,
                    ));
                }
                if merged.ocr_text.is_none() {
                    merged.ocr_text = rendered.ocr_text.clone();
                }
                merged
            } else {
                rendered.clone()
            };

            if install_original(&result)? {
                result.is_local_original_cached = true;
            }
            let saved = Self::save_asset_locally_conn(conn, &result, false)?;
            if saved.is_local_original_cached {
                Self::touch_original_conn(conn, saved.id, Utc::now())?;
            }
            if sync_thumbnails {
                Self::mark_projection_conn(conn, "thumbnails", saved.id)?;
            }
            Ok(Some(saved))
        })
    }

    /// Atomically persists a divergent remote version as a new independent asset, appends the
    /// pending conflict stack task (`sync.pendingConflictStacks`), and checkpoints the remote
    /// file snapshot (`<scope>.capturedConflicts`) so restarts never capture it twice.
    #[allow(clippy::too_many_arguments)]
    pub fn persist_conflict_tx<F, M>(
        &self,
        existing_id: Uuid,
        remote_file: &RemoteDriveFile,
        rendered_copy: &AssetRecord,
        sync_thumbnails: bool,
        checkpoint_key: &str,
        install_original: F,
        local_modified_at: M,
    ) -> CoreResult<Option<SyncContentConflict>>
    where
        F: FnOnce(&AssetRecord) -> CoreResult<()>,
        M: FnOnce(&AssetRecord) -> Option<DateTime<Utc>>,
    {
        self.with_transaction(|conn| {
            let Some(latest) = Self::asset_by_id_conn(conn, existing_id)? else {
                return Ok(None);
            };
            if latest.drive_file_id.as_deref() != Some(remote_file.id.as_str()) {
                return Ok(None);
            }
            let mut copy = rendered_copy.clone();
            copy.folder_id = latest.folder_id;
            copy.drive_file_id = None;
            install_original(&copy)?;
            copy.linked_original_path = None;
            copy.is_local_original_cached = true;
            let _ = Self::save_asset_locally_conn(conn, &copy, true)?;
            Self::touch_original_conn(conn, copy.id, Utc::now())?;
            if sync_thumbnails {
                Self::mark_projection_conn(conn, "thumbnails", copy.id)?;
            }

            let conflict = SyncContentConflict {
                existing_id: latest.id,
                conflict_id: copy.id,
                local_modified_at: local_modified_at(&latest).unwrap_or(latest.updated_at),
                remote_modified_at: remote_file.modified_time,
            };
            let mut pending: Vec<SyncContentConflict> =
                Self::state_conn(conn, SyncContentConflict::PENDING_STATE_KEY)?.unwrap_or_default();
            pending.push(conflict.clone());
            Self::set_state_conn(conn, SyncContentConflict::PENDING_STATE_KEY, Some(&pending))?;

            let mut captured: BTreeMap<String, RemoteDriveFile> =
                Self::state_conn(conn, checkpoint_key)?.unwrap_or_default();
            captured.insert(remote_file.id.clone(), remote_file.clone());
            Self::set_state_conn(conn, checkpoint_key, Some(&captured))?;

            Ok(Some(conflict))
        })
    }

    pub fn commit_inventory_and_clear_conflicts_tx<T: Serialize>(
        &self,
        inventory_key: &str,
        inventory: &T,
        conflict_checkpoint_key: &str,
    ) -> CoreResult<()> {
        self.with_transaction(|conn| {
            Self::set_state_conn(conn, inventory_key, Some(inventory))?;
            Self::set_state_conn::<BTreeMap<String, RemoteDriveFile>>(
                conn,
                conflict_checkpoint_key,
                None,
            )?;
            Ok(())
        })
    }

    pub fn remove_pending_content_conflict_tx(&self, conflict_id: Uuid) -> CoreResult<()> {
        self.with_transaction(|conn| {
            let remaining: Vec<SyncContentConflict> =
                Self::state_conn(conn, SyncContentConflict::PENDING_STATE_KEY)?.unwrap_or_default();
            let filtered: Vec<SyncContentConflict> = remaining
                .into_iter()
                .filter(|c| c.conflict_id != conflict_id)
                .collect();
            if filtered.is_empty() {
                Self::set_state_conn::<Vec<SyncContentConflict>>(
                    conn,
                    SyncContentConflict::PENDING_STATE_KEY,
                    None,
                )?;
            } else {
                Self::set_state_conn(
                    conn,
                    SyncContentConflict::PENDING_STATE_KEY,
                    Some(&filtered),
                )?;
            }
            Ok(())
        })
    }

    /// Atomically installs a downloaded remote original and marks `is_local_original_cached = true`
    /// on the latest committed `AssetRecord` inside a single SQLite transaction, protecting
    /// any pending local content bytes from being overwritten by stale remote data.
    pub fn install_downloaded_original_tx<C, H, F>(
        &self,
        asset_id: Uuid,
        remote_id: &str,
        has_override: bool,
        check_cached: C,
        staged_sha256: H,
        install_fn: F,
    ) -> CoreResult<PathBuf>
    where
        C: FnOnce(&AssetRecord) -> Option<PathBuf>,
        H: FnOnce() -> CoreResult<String>,
        F: FnOnce(&AssetRecord) -> CoreResult<PathBuf>,
    {
        self.with_transaction(|conn| {
            let mut current = Self::asset_by_id_conn(conn, asset_id)?
                .ok_or_else(|| CoreError::NotFound(format_swift_uuid(&asset_id)))?;
            if !has_override && current.drive_file_id.as_deref() != Some(remote_id) {
                return Err(CoreError::NotFound(format_swift_uuid(&asset_id)));
            }
            let pending =
                Self::pending_content_asset_ids_conn(conn, 0, Some(asset_id))?.contains(&asset_id);
            if pending {
                if let Some(cached) = check_cached(&current) {
                    return Ok(cached);
                }
            }
            if (pending || !current.content_hash.is_empty())
                && staged_sha256()? != current.content_hash
            {
                if has_override && !current.content_hash.is_empty() {
                    return Err(CoreError::InvalidPayload(
                        "副后端原件内容与素材记录不一致。".to_string(),
                    ));
                }
                let message = if pending {
                    "待同步的原文件不可用或内容已变化。恢复原文件后请重试同步。"
                } else {
                    "原文件内容与素材记录不一致，请同步素材库后重试。"
                };
                return Err(CoreError::InvalidOperation(message.to_string()));
            }
            let path = install_fn(&current)?;
            current.is_local_original_cached = true;
            Self::put_asset_conn(conn, &current)?;
            Self::touch_original_conn(conn, asset_id, Utc::now())?;
            Ok(path)
        })
    }

    /// Atomically binds an uploaded remote file to its local asset inside one SQLite transaction.
    /// If the asset was permanently deleted in-flight, records a remote deletion marker and
    /// `DeleteAsset` op and returns `true` so the caller trashes the uploaded remote file.
    pub fn bind_uploaded_asset_tx(
        &self,
        asset_id: Uuid,
        expected_file_name: &str,
        uploaded_id: &str,
        uploaded_name: &str,
    ) -> CoreResult<bool> {
        let (deleted, err) = self.bind_uploaded_asset_with_rename_tx(
            asset_id,
            expected_file_name,
            uploaded_id,
            uploaded_name,
            None,
            None::<fn(&AssetRecord, &AssetRecord) -> CoreResult<()>>,
        )?;
        if let Some(e) = err {
            return Err(e);
        }
        Ok(deleted)
    }

    /// Same as `bind_uploaded_asset_tx`, optionally renaming the local cached original when the
    /// remote rename/move produced an updated actual filename. If local cache rename fails,
    /// keeps the new remote identity and old local filename and returns the rename error.
    pub fn bind_uploaded_asset_with_rename_tx<F>(
        &self,
        asset_id: Uuid,
        expected_file_name: &str,
        uploaded_id: &str,
        uploaded_name: &str,
        linked_digest: Option<(&str, &str, i64)>,
        rename_cached_original: Option<F>,
    ) -> CoreResult<(bool, Option<CoreError>)>
    where
        F: FnOnce(&AssetRecord, &AssetRecord) -> CoreResult<()>,
    {
        self.with_transaction(|conn| {
            let Some(mut current) = Self::asset_by_id_conn(conn, asset_id)? else {
                Self::set_state_conn(conn, &format!("deleted.drive.{uploaded_id}"), Some(&true))?;
                if let Some((_, hash, bytes)) = linked_digest {
                    if !hash.is_empty() {
                        let identity = DeletedRemoteIdentity {
                            remote_id: uploaded_id.to_string(),
                            sha256: Some(hash.to_string()),
                            bytes: (bytes > 0).then_some(bytes),
                            md5: None,
                        };
                        Self::set_state_conn(
                            conn,
                            &format!("deleted.identity.{uploaded_id}"),
                            Some(&identity),
                        )?;
                    }
                }
                Self::record_conn(
                    conn,
                    SyncOperationChange::DeleteAsset {
                        id: asset_id,
                        drive_id: Some(uploaded_id.to_string()),
                    },
                    true,
                )?;
                return Ok((true, None));
            };
            let before = current.clone();
            if let Some((previous, hash, bytes)) = linked_digest {
                if current.linked_original_path.is_some() && current.content_hash == previous {
                    current.content_hash = hash.to_owned();
                    current.file_size_bytes = bytes;
                }
            }
            current.drive_file_id = Some(uploaded_id.to_string());
            if current.file_name == expected_file_name {
                current.file_name = uploaded_name.to_string();
            }
            if current == before {
                return Ok((false, None));
            }
            let mut cache_rename_err: Option<CoreError> = None;
            if let Some(rename_fn) = rename_cached_original {
                if current.file_name != before.file_name {
                    if let Err(err) = rename_fn(&before, &current) {
                        current.file_name = before.file_name;
                        cache_rename_err = Some(err);
                    }
                }
            }
            let _ = Self::save_asset_locally_conn(conn, &current, false)?;
            Ok((false, cache_rename_err))
        })
    }

    /// Transactionally commits an external-edit refresh after off-thread hashing and staging
    /// render: re-validates asset state, merges ONLY technical derived fields while preserving
    /// concurrent user edits and unknown metadata keys, records a projecting content op, updates
    /// `document_content_cache` + FTS5, touches `original_cache`, and publishes staged thumbnails.
    #[allow(clippy::too_many_arguments)]
    pub fn persist_external_original_refresh_tx<V, P>(
        &self,
        rendered: &AssetRecord,
        parsed_document: Option<&crate::media::document_parser::ParsedDocumentBundle>,
        previous_content_hash: &str,
        publishes_thumbnails: bool,
        sync_thumbnails: bool,
        revalidate: V,
        publish_thumbnails: P,
    ) -> CoreResult<Option<AssetRecord>>
    where
        V: FnOnce(&AssetRecord) -> CoreResult<bool>,
        P: FnOnce(Uuid) -> CoreResult<()>,
    {
        self.with_transaction(|conn| {
            let Some(mut current) = Self::asset_by_id_conn(conn, rendered.id)? else {
                return Ok(None);
            };
            if current.is_trashed
                || current.media_kind == MediaKind::WebBookmark
                || current.content_hash != previous_content_hash
            {
                return Ok(None);
            }
            if !revalidate(&current)? {
                return Ok(None);
            }

            current.content_hash = rendered.content_hash.clone();
            current.file_size_bytes = rendered.file_size_bytes;
            if publishes_thumbnails {
                current.mime_type = rendered.mime_type.clone();
                current.pixel_width = rendered.pixel_width;
                current.pixel_height = rendered.pixel_height;
                current.duration_seconds = rendered.duration_seconds;
                current.waveform_peaks = rendered.waveform_peaks.clone();
                current.dominant_colors = rendered.dominant_colors.clone();
                if let Some(ref incoming_meta) = rendered.rich_metadata {
                    current.rich_metadata = Some(AssetRichMetadata::merge_refreshed(
                        current.rich_metadata.as_ref(),
                        incoming_meta,
                    ));
                }
                if parsed_document.is_some() {
                    let excerpt = rendered
                        .rich_metadata
                        .as_ref()
                        .and_then(|m| m.text_excerpt.clone());
                    current
                        .rich_metadata
                        .get_or_insert_with(AssetRichMetadata::default)
                        .text_excerpt = excerpt;
                }
            }

            let saved = Self::save_asset_locally_conn(conn, &current, true)?;
            if let Some(parsed) = parsed_document {
                let mut payload = parsed.payload.clone();
                payload.asset_id = saved.id;
                payload.title = saved.title.clone();
                Self::upsert_document_content_cache_conn(
                    conn,
                    saved.id,
                    &saved.content_hash,
                    &payload,
                    parsed.simhash64,
                )?;
            }
            Self::touch_original_conn(conn, saved.id, Utc::now())?;
            if publishes_thumbnails {
                if sync_thumbnails {
                    Self::mark_projection_conn(conn, "thumbnails", saved.id)?;
                }
                publish_thumbnails(saved.id)?;
            }
            Ok(Some(saved))
        })
    }

    /// Transactionally renames an asset's `fileName` to match `to_title` and moves its locally
    /// cached original in lockstep, rolling back the metadata change if the filesystem rename fails.
    pub fn rename_original_file_tx<C, R>(
        &self,
        asset_id: Uuid,
        to_title: &str,
        compute_file_name: C,
        rename_cached: R,
    ) -> CoreResult<AssetRecord>
    where
        C: FnOnce(&str, &str) -> String,
        R: FnOnce(&AssetRecord, &AssetRecord) -> CoreResult<()>,
    {
        self.with_transaction(|conn| {
            let mut asset = Self::asset_by_id_conn(conn, asset_id)?
                .ok_or_else(|| CoreError::NotFound(format_swift_uuid(&asset_id)))?;
            if asset.media_kind == MediaKind::WebBookmark {
                return Ok(asset);
            }
            let new_file_name = compute_file_name(&asset.file_name, to_title);
            if new_file_name == asset.file_name {
                return Ok(asset);
            }
            let before = asset.clone();
            asset.file_name = new_file_name;
            let updated = Self::save_asset_locally_conn(conn, &asset, true)?;
            rename_cached(&before, &updated)?;
            Ok(updated)
        })
    }

    pub(crate) fn content_protected_from_eviction_conn(
        conn: &Connection,
        config: Option<&DriveSyncConfig>,
        bound: &HashSet<Uuid>,
    ) -> CoreResult<HashSet<Uuid>> {
        let pending = Self::pending_content_asset_ids_conn(conn, 0, None)?;
        let has_sync_destination = config.is_some_and(|cfg| {
            cfg.enabled_backends().iter().any(|b| {
                b.mode != DriveTransportMode::LocalOnly || !b.local_library_path.trim().is_empty()
            })
        });
        if has_sync_destination {
            Ok(pending)
        } else {
            Ok(pending.intersection(bound).copied().collect())
        }
    }

    /// Executes cache eviction candidate re-verification, filesystem removal, and DB writeback
    /// inside ONE SQLite transaction so concurrent edits or pins never race with eviction.
    #[allow(clippy::type_complexity)]
    pub fn evict_cache_candidates_tx<F>(
        &self,
        candidates: &[(Uuid, PathBuf, bool)],
        mut evict_one: F,
    ) -> CoreResult<(Vec<Uuid>, usize)>
    where
        F: FnMut(&mut AssetRecord, &Path, bool, Option<DateTime<Utc>>) -> CoreResult<Option<bool>>,
    {
        self.with_transaction(|conn| {
            let sync_cfg: Option<DriveSyncConfig> = Self::state_conn(conn, "driveConfig")?;
            let bound: HashSet<Uuid> = Self::asset_drive_bindings_conn(conn)?
                .into_iter()
                .map(|(_, id)| id)
                .collect();
            let pending_content =
                Self::content_protected_from_eviction_conn(conn, sync_cfg.as_ref(), &bound)?;
            let last_touched = Self::original_access_times_conn(conn)?;
            let mut reverted_bookmarks = Vec::new();
            let mut evicted_other = 0usize;
            let mut uncached_ids = Vec::new();

            for (asset_id, expected_path, is_bookmark_video) in candidates {
                if pending_content.contains(asset_id) {
                    continue;
                }
                let Some(mut asset) = Self::asset_by_id_conn(conn, *asset_id)? else {
                    continue;
                };
                if Self::is_protected_asset_conn(conn, *asset_id)? {
                    continue;
                }
                let touched = last_touched.get(asset_id).copied();
                match evict_one(&mut asset, expected_path, *is_bookmark_video, touched)? {
                    Some(true) => {
                        // Reverted bookmark video to online stub
                        let _ = Self::save_asset_locally_conn(conn, &asset, true)?;
                        reverted_bookmarks.push(*asset_id);
                    }
                    Some(false) => {
                        // Evicted cloud-backed original
                        asset.is_local_original_cached = false;
                        Self::put_asset_conn(conn, &asset)?;
                        uncached_ids.push(*asset_id);
                        evicted_other += 1;
                    }
                    None => {}
                }
            }
            Self::remove_original_cache_entries_conn(conn, &uncached_ids)?;
            Ok((reverted_bookmarks, evicted_other))
        })
    }

    /// Atomically persists a resolved remote folder ID and, when a path-based folder was renamed
    /// or moved, rewrites all descendant `folders.drive_folder_id` and `assets.drive_file_id`
    /// under `old_prefix/` to `new_prefix/`.
    pub fn update_resolved_folder_and_descendants_tx(
        &self,
        folder_id: Uuid,
        new_remote_id: &str,
        renamed_prefix: Option<(&str, &str)>,
    ) -> CoreResult<()> {
        self.with_transaction(|conn| {
            if let Some(mut current) = Self::folder_by_id_conn(conn, folder_id)? {
                if current.drive_folder_id.as_deref() != Some(new_remote_id) {
                    current.drive_folder_id = Some(new_remote_id.to_string());
                    if !new_remote_id.starts_with("mounted-") {
                        Self::record_conn(
                            conn,
                            SyncOperationChange::Folder(current.clone()),
                            false,
                        )?;
                    }
                    Self::put_folder_conn(conn, &current)?;
                }
            }
            if let Some((old_prefix, new_prefix)) = renamed_prefix {
                let old_slash = format!("{}/", old_prefix.trim_end_matches('/'));
                let new_slash = format!("{}/", new_prefix.trim_end_matches('/'));
                for mut descendant in Self::fetch_folders_conn(conn)? {
                    if descendant.id == folder_id {
                        continue;
                    }
                    let Some(existing_id) = descendant.drive_folder_id.as_deref() else {
                        continue;
                    };
                    let Some(rest) = existing_id.strip_prefix(&old_slash) else {
                        continue;
                    };
                    let rewritten = format!("{new_slash}{rest}");
                    descendant.drive_folder_id = Some(rewritten.clone());
                    if !rewritten.starts_with("mounted-") {
                        Self::record_conn(
                            conn,
                            SyncOperationChange::Folder(descendant.clone()),
                            false,
                        )?;
                    }
                    Self::put_folder_conn(conn, &descendant)?;
                }
                let all_assets = Self::fetch_assets_conn(
                    conn,
                    &FilterCriteria {
                        include_trashed: true,
                        ..FilterCriteria::default()
                    },
                    None,
                )?;
                for mut child in all_assets {
                    let Some(existing_id) = child.drive_file_id.as_deref() else {
                        continue;
                    };
                    let Some(rest) = existing_id.strip_prefix(&old_slash) else {
                        continue;
                    };
                    let rewritten = format!("{new_slash}{rest}");
                    child.drive_file_id = Some(rewritten.clone());
                    if rewritten.starts_with("mounted-") {
                        Self::put_asset_conn(conn, &child)?;
                    } else if !Self::is_tombstoned_conn(conn, "asset", child.id)? {
                        let _ = Self::save_asset_locally_conn(conn, &child, false)?;
                    }
                }
            }
            Ok(())
        })
    }

    /// Applies an `AssetBatchPatch` atomically across all deduplicated assets inside a single
    /// `BEGIN IMMEDIATE` SQLite transaction, guaranteeing all-or-nothing batch updates and
    /// strictly monotonic HLC stamps across every asset in the batch.
    pub fn update_assets_locally(&self, patch: &AssetBatchPatch) -> CoreResult<Vec<AssetRecord>> {
        self.with_transaction(|conn| {
            if let FolderAssignment::Folder(fid) = patch.folder_assignment {
                if Self::folder_by_id_conn(conn, fid)?.is_none() {
                    return Err(CoreError::NotFound(format_swift_uuid(&fid)));
                }
            }

            let mut seen = HashSet::with_capacity(patch.asset_ids.len());
            let mut changed = Vec::with_capacity(patch.asset_ids.len());
            let mut touched_group_ids: HashSet<Uuid> = HashSet::new();
            for &id in &patch.asset_ids {
                if !seen.insert(id) {
                    continue;
                }
                let Some(mut asset) = Self::asset_by_id_conn(conn, id)? else {
                    continue;
                };
                if let Some(gid) = asset.version_group_id() {
                    touched_group_ids.insert(gid);
                }
                if let Some(ref title) = patch.title {
                    let clean = title.trim();
                    if !clean.is_empty() {
                        asset.title = clean.to_string();
                    }
                }
                if let Some(ref notes) = patch.notes {
                    asset.notes = notes.clone();
                }
                if let Some(ref ai_desc) = patch.ai_description {
                    let clean = ai_desc.trim();
                    asset.ai_description = if clean.is_empty() {
                        None
                    } else {
                        Some(clean.to_string())
                    };
                }
                if let Some(ref raw_source_url) = patch.source_url {
                    let clean = raw_source_url.trim();
                    if clean.is_empty() {
                        asset.source_url = None;
                        asset.source_domain = None;
                    } else {
                        asset.source_url = Some(clean.to_string());
                        asset.source_domain = url::Url::parse(clean)
                            .ok()
                            .and_then(|u| u.host_str().map(str::to_ascii_lowercase))
                            .map(|h| h.strip_prefix("www.").unwrap_or(&h).to_string());
                    }
                }
                if let Some(rating) = patch.rating {
                    asset.rating = rating.clamp(0, 5);
                }

                let mut tags = tag_map(&asset.tags);
                if patch.accept_suggested_tags {
                    for sug in &asset.suggested_tags {
                        let clean = sug.trim();
                        let key = search_text::normalize(clean);
                        if !key.is_empty() {
                            tags.insert(key, clean.to_string());
                        }
                    }
                    asset.suggested_tags.clear();
                }
                if !patch.dismiss_suggested_tags.is_empty() {
                    let dismiss: HashSet<String> = patch
                        .dismiss_suggested_tags
                        .iter()
                        .map(|t| search_text::normalize(t))
                        .collect();
                    asset
                        .suggested_tags
                        .retain(|t| !dismiss.contains(&search_text::normalize(t)));
                }
                for tag in &patch.add_tags {
                    let clean = tag.trim();
                    let key = search_text::normalize(clean);
                    if !key.is_empty() {
                        tags.insert(key.clone(), clean.to_string());
                        asset
                            .suggested_tags
                            .retain(|s| search_text::normalize(s) != key);
                    }
                }
                for tag in &patch.remove_tags {
                    tags.remove(&search_text::normalize(tag));
                }
                let mut sorted_tags: Vec<String> = tags.into_values().collect();
                sorted_tags.sort();
                asset.tags = sorted_tags;

                match patch.folder_assignment {
                    FolderAssignment::Unchanged => {}
                    FolderAssignment::Inbox => asset.folder_id = None,
                    FolderAssignment::Folder(fid) => asset.folder_id = Some(fid),
                }
                if let Some(pinned) = patch.pinned_offline {
                    asset.pinned_offline = pinned;
                }
                if let Some(trashed) = patch.is_trashed {
                    asset.is_trashed = trashed;
                }

                changed.push(Self::save_asset_locally_conn(conn, &asset, true)?);
            }

            // Propagate folder assignment and trash state across remaining siblings sharing a version stack
            let propagates_location_or_trash = patch.propagate_to_version_stack
                && (patch.folder_assignment != FolderAssignment::Unchanged
                    || patch.is_trashed.is_some());
            if propagates_location_or_trash && !touched_group_ids.is_empty() {
                for gid in touched_group_ids {
                    let siblings = Self::fetch_version_stack_siblings_conn(conn, gid)?;
                    for mut sibling in siblings {
                        if seen.contains(&sibling.id) {
                            continue;
                        }
                        let mut mutated = false;
                        match patch.folder_assignment {
                            FolderAssignment::Unchanged => {}
                            FolderAssignment::Inbox => {
                                if sibling.folder_id.is_some() {
                                    sibling.folder_id = None;
                                    mutated = true;
                                }
                            }
                            FolderAssignment::Folder(fid) => {
                                if sibling.folder_id != Some(fid) {
                                    sibling.folder_id = Some(fid);
                                    mutated = true;
                                }
                            }
                        }
                        if let Some(trashed) = patch.is_trashed {
                            if sibling.is_trashed != trashed {
                                sibling.is_trashed = trashed;
                                mutated = true;
                            }
                        }
                        if mutated {
                            seen.insert(sibling.id);
                            changed.push(Self::save_asset_locally_conn(conn, &sibling, true)?);
                        }
                    }
                }
            }

            Ok(changed)
        })
    }

    /// Permanently deletes all deduplicated assets inside a single `BEGIN IMMEDIATE` transaction,
    /// recording tombstones, anti-respawn fingerprints, `board_assets` / `assets_fts` removals,
    /// and media cleanup markers atomically.
    pub(crate) fn permanently_delete_assets_locally(
        &self,
        ids: &[Uuid],
        root_prefix: &str,
        scope: PermanentDeleteScope,
        mut fingerprint: impl FnMut(&AssetRecord) -> Option<crate::media::FileDigests>,
    ) -> CoreResult<PermanentDeleteResult> {
        self.with_transaction(|conn| {
            let folders = Self::fetch_folders_conn(conn)?;
            let folder_by_id: HashMap<Uuid, FolderRecord> =
                folders.into_iter().map(|f| (f.id, f)).collect();

            let mut seen = HashSet::with_capacity(ids.len());
            let mut result = PermanentDeleteResult::default();
            for &id in ids {
                if !seen.insert(id) {
                    continue;
                }
                let Some(asset) = Self::asset_by_id_conn(conn, id)? else {
                    result.not_found_count += 1;
                    continue;
                };
                if scope == PermanentDeleteScope::TrashedOnly && !asset.is_trashed {
                    result.skipped_non_trashed_ids.push(id);
                    continue;
                }
                // Only record an MD5 anti-respawn tombstone when the same single-read digest
                // confirms the on-disk bytes still match `asset.content_hash` (preventing an
                // externally modified linked source from poisoning `deleted.md5.*`).
                let md5 = if !asset.content_hash.is_empty() {
                    fingerprint(&asset).and_then(|digests| {
                        (digests.sha256 == asset.content_hash && !digests.md5.is_empty())
                            .then_some(digests.md5)
                    })
                } else {
                    None
                };
                let make_remote_identity = |remote_id: &str| DeletedRemoteIdentity {
                    remote_id: remote_id.to_string(),
                    sha256: (!asset.content_hash.is_empty()).then(|| asset.content_hash.clone()),
                    bytes: (asset.file_size_bytes > 0).then_some(asset.file_size_bytes),
                    md5: md5.clone(),
                };
                let mounted = asset
                    .drive_file_id
                    .as_deref()
                    .is_some_and(|s| s.starts_with("mounted-"));
                if mounted {
                    if let Some(ref remote) = asset.drive_file_id {
                        let resolved_remote = if remote.starts_with(MOUNTED_PATH_ID_PREFIX) {
                            remote.clone()
                        } else {
                            let rel_dir =
                                mounted_relative_folder_path(asset.folder_id, &folder_by_id);
                            format!(
                                "{MOUNTED_PATH_ID_PREFIX}{root_prefix}/{rel_dir}/{}",
                                asset.file_name
                            )
                        };
                        Self::set_state_conn(
                            conn,
                            &format!("local.delete.asset.{}", format_swift_uuid(&id)),
                            Some(&resolved_remote),
                        )?;
                        Self::set_state_conn(
                            conn,
                            &format!("deleted.drive.{resolved_remote}"),
                            Some(&true),
                        )?;
                        let resolved_identity = make_remote_identity(&resolved_remote);
                        Self::set_state_conn(
                            conn,
                            &format!("deleted.identity.{resolved_remote}"),
                            Some(&resolved_identity),
                        )?;
                        if resolved_remote != *remote {
                            Self::set_state_conn(
                                conn,
                                &format!("deleted.drive.{remote}"),
                                Some(&true),
                            )?;
                            let raw_identity = make_remote_identity(remote);
                            Self::set_state_conn(
                                conn,
                                &format!("deleted.identity.{remote}"),
                                Some(&raw_identity),
                            )?;
                        }
                    }
                } else if let Some(ref remote) = asset.drive_file_id {
                    if !remote.is_empty() {
                        Self::set_state_conn(
                            conn,
                            &format!("deleted.drive.{remote}"),
                            Some(&true),
                        )?;
                        let remote_identity = make_remote_identity(remote);
                        Self::set_state_conn(
                            conn,
                            &format!("deleted.identity.{remote}"),
                            Some(&remote_identity),
                        )?;
                    }
                }

                if !asset.content_hash.is_empty() {
                    let fp = DeletedAssetFingerprint {
                        asset_id: id,
                        sha256: asset.content_hash.clone(),
                        md5: md5.clone(),
                        file_name: asset.file_name.clone(),
                        deleted_at: Utc::now(),
                    };
                    Self::set_state_conn(
                        conn,
                        &format!("deleted.content.{}", asset.content_hash),
                        Some(&fp),
                    )?;
                    if let Some(m) = md5.filter(|s| !s.is_empty()) {
                        Self::set_state_conn(conn, &format!("deleted.md5.{m}"), Some(&fp))?;
                    }
                }

                Self::record_conn(
                    conn,
                    SyncOperationChange::DeleteAsset {
                        id,
                        drive_id: if mounted {
                            None
                        } else {
                            asset.drive_file_id.clone()
                        },
                    },
                    true,
                )?;
                result.deleted_ids.push(id);
            }
            result.deleted_count = result.deleted_ids.len();
            result.skipped_non_trashed_count = result.skipped_non_trashed_ids.len();
            Ok(result)
        })
    }

    pub fn save_board_locally(&self, board: &MoodboardDocument) -> CoreResult<MoodboardDocument> {
        self.with_transaction(|conn| Self::save_board_locally_conn(conn, board))
    }

    pub fn save_board_edit_locally(
        &self,
        board: &MoodboardDocument,
        base: &MoodboardDocument,
    ) -> CoreResult<MoodboardDocument> {
        if base.id != board.id {
            return Err(CoreError::InvalidOperation(
                "Board edit baseline ID mismatch".into(),
            ));
        }
        let delta = BoardChanges::diff(board, Some(base))?;
        self.with_transaction(|conn| {
            let not_found = || CoreError::NotFound(format_swift_uuid(&board.id));
            let _ = Self::board_by_id_conn(conn, board.id)?.ok_or_else(not_found)?;
            if !delta.is_empty() {
                Self::record_conn(conn, SyncOperationChange::Board(delta), true)?;
            }
            let mut stored = Self::board_by_id_conn(conn, board.id)?.ok_or_else(not_found)?;
            Self::persist_local_board_viewport_conn(conn, &mut stored, board)?;
            Ok(stored)
        })
    }

    fn save_board_locally_conn(
        conn: &Connection,
        board: &MoodboardDocument,
    ) -> CoreResult<MoodboardDocument> {
        if Self::is_tombstoned_conn(conn, "board", board.id)? {
            return Err(CoreError::NotFound(format_swift_uuid(&board.id)));
        }
        let existing = Self::board_by_id_conn(conn, board.id)?;
        let delta = BoardChanges::diff(board, existing.as_ref())?;
        if !delta.is_empty() {
            Self::record_conn(conn, SyncOperationChange::Board(delta), true)?;
        }
        let mut stored = Self::board_by_id_conn(conn, board.id)?.unwrap_or_else(|| board.clone());
        Self::persist_local_board_viewport_conn(conn, &mut stored, board)?;
        Ok(stored)
    }

    fn persist_local_board_viewport_conn(
        conn: &Connection,
        stored: &mut MoodboardDocument,
        incoming: &MoodboardDocument,
    ) -> CoreResult<()> {
        let clamped_zoom = crate::models::moodboard::clamp_moodboard_zoom(incoming.viewport_zoom);
        let clamped_center = crate::models::moodboard::BoardPoint {
            x: if incoming.viewport_center.x.is_finite() {
                incoming.viewport_center.x.clamp(-1_000_000.0, 1_000_000.0)
            } else {
                stored.viewport_center.x
            },
            y: if incoming.viewport_center.y.is_finite() {
                incoming.viewport_center.y.clamp(-1_000_000.0, 1_000_000.0)
            } else {
                stored.viewport_center.y
            },
        };
        if (stored.viewport_center.x - clamped_center.x).abs() > 1e-6
            || (stored.viewport_center.y - clamped_center.y).abs() > 1e-6
            || (stored.viewport_zoom - clamped_zoom).abs() > 1e-6
        {
            stored.viewport_center = clamped_center;
            stored.viewport_zoom = clamped_zoom;
            Self::put_board_conn(conn, stored)?;
        }
        Ok(())
    }

    /// Atomically resolves duplicate groups inside a single `BEGIN IMMEDIATE` transaction:
    /// optionally merges lossless metadata onto each kept master asset, rebinds (and deduplicates)
    /// Moodboard `AssetRef` nodes pointing at removed duplicates, and soft-trashes removed items
    /// when `disposal == MoveToTrash` (or returns IDs for permanent deletion cleanup).
    pub fn resolve_duplicate_groups_tx(
        &self,
        plans: &[crate::media::DeduplicationResolutionPlan],
        disposal: crate::media::DuplicateDisposalMode,
        merge_metadata: bool,
    ) -> CoreResult<(
        crate::media::DeduplicationCleanupResult,
        Vec<Uuid>,
        Vec<Uuid>,
    )> {
        use crate::media::{DeduplicationCleanupResult, DuplicateDisposalMode};
        use crate::models::core::AssetRichMetadata;
        use crate::models::moodboard::BoardNodeKind;

        if plans.is_empty() {
            return Ok((
                DeduplicationCleanupResult::default(),
                Vec::new(),
                Vec::new(),
            ));
        }

        self.with_transaction(|conn| {
            let mut replacement_map: HashMap<Uuid, Uuid> = HashMap::new();
            let mut all_remove_ids: Vec<Uuid> = Vec::new();
            let mut seen_remove_ids: HashSet<Uuid> = HashSet::new();
            let mut resolved_group_count = 0usize;
            let mut reclaimed_bytes = 0i64;
            let mut merged_metadata_count = 0usize;

            for plan in plans {
                let Some(mut keeper) = Self::asset_by_id_conn(conn, plan.keep_asset_id)? else {
                    continue;
                };
                if keeper.is_trashed {
                    continue;
                }

                let mut group_removed_assets: Vec<AssetRecord> = Vec::new();
                for &rid in &plan.remove_asset_ids {
                    if rid == plan.keep_asset_id || !seen_remove_ids.insert(rid) {
                        continue;
                    }
                    if let Some(candidate) = Self::asset_by_id_conn(conn, rid)? {
                        if candidate.is_trashed {
                            continue;
                        }
                        reclaimed_bytes += candidate.file_size_bytes.max(0);
                        replacement_map.insert(rid, plan.keep_asset_id);
                        all_remove_ids.push(rid);
                        group_removed_assets.push(candidate);
                    }
                }
                if group_removed_assets.is_empty() {
                    continue;
                }
                resolved_group_count += 1;

                if merge_metadata {
                    let mut did_mutate_keeper = false;
                    let mut tag_lookup = tag_map(&keeper.tags);
                    let original_tag_count = tag_lookup.len();

                    for dup in &group_removed_assets {
                        for raw_tag in &dup.tags {
                            let clean = raw_tag.trim();
                            if clean.is_empty() {
                                continue;
                            }
                            let norm = search_text::normalize(clean);
                            if !norm.is_empty() {
                                tag_lookup.entry(norm).or_insert_with(|| clean.to_string());
                            }
                        }
                        if dup.rating > keeper.rating {
                            keeper.rating = dup.rating.clamp(0, 5);
                            did_mutate_keeper = true;
                        }
                        if keeper.folder_id.is_none() {
                            if let Some(dup_folder) = dup.folder_id {
                                if Self::folder_by_id_conn(conn, dup_folder)?.is_some() {
                                    keeper.folder_id = Some(dup_folder);
                                    did_mutate_keeper = true;
                                }
                            }
                        }
                        let keeper_has_source = keeper
                            .source_url
                            .as_deref()
                            .is_some_and(|s| !s.trim().is_empty());
                        if !keeper_has_source {
                            if let Some(dup_src) = dup
                                .source_url
                                .as_deref()
                                .map(str::trim)
                                .filter(|s| !s.is_empty())
                            {
                                keeper.source_url = Some(dup_src.to_string());
                                keeper.source_domain = dup.source_domain.clone().or_else(|| {
                                    url::Url::parse(dup_src)
                                        .ok()
                                        .and_then(|u| u.host_str().map(String::from))
                                });
                                did_mutate_keeper = true;
                            }
                        }
                        let dup_notes = dup.notes.trim();
                        let keeper_notes = keeper.notes.trim().to_string();
                        if !dup_notes.is_empty() {
                            if keeper_notes.is_empty() {
                                keeper.notes = dup_notes.to_string();
                                did_mutate_keeper = true;
                            } else if !keeper_notes
                                .to_lowercase()
                                .contains(&dup_notes.to_lowercase())
                            {
                                keeper.notes = format!("{keeper_notes}\n\n{dup_notes}");
                                did_mutate_keeper = true;
                            }
                        }
                        if dup.pinned_offline && !keeper.pinned_offline {
                            keeper.pinned_offline = true;
                            did_mutate_keeper = true;
                        }
                        if let Some(dup_exif) = dup
                            .rich_metadata
                            .as_ref()
                            .and_then(|r| r.photo_exif.as_ref())
                        {
                            let keeper_has_exif = keeper
                                .rich_metadata
                                .as_ref()
                                .and_then(|r| r.photo_exif.as_ref())
                                .is_some_and(|e| e.has_meaningful_camera_exif());
                            if dup_exif.has_meaningful_camera_exif() && !keeper_has_exif {
                                let mut rich = keeper
                                    .rich_metadata
                                    .clone()
                                    .unwrap_or_else(AssetRichMetadata::default);
                                rich.photo_exif = Some(dup_exif.clone());
                                keeper.rich_metadata = Some(rich);
                                did_mutate_keeper = true;
                            }
                        }
                        if let Some(dup_ai) = dup
                            .rich_metadata
                            .as_ref()
                            .and_then(|r| r.ai_generation.as_ref())
                        {
                            let keeper_has_ai = keeper
                                .rich_metadata
                                .as_ref()
                                .and_then(|r| r.ai_generation.as_ref())
                                .is_some_and(|ai| !ai.is_empty());
                            if !dup_ai.is_empty() && !keeper_has_ai {
                                let mut rich = keeper
                                    .rich_metadata
                                    .clone()
                                    .unwrap_or_else(AssetRichMetadata::default);
                                rich.ai_generation = Some(dup_ai.clone());
                                keeper.rich_metadata = Some(rich);
                                did_mutate_keeper = true;
                            }
                        }
                        if let Some(dup_clips) = dup
                            .rich_metadata
                            .as_ref()
                            .map(|r| &r.video_clip_annotations)
                            .filter(|clips| !clips.is_empty())
                        {
                            let mut rich = keeper
                                .rich_metadata
                                .clone()
                                .unwrap_or_else(AssetRichMetadata::default);
                            let mut merged_any = false;
                            for clip in dup_clips {
                                let clip_title = clip.title.as_deref().unwrap_or("").trim();
                                let already_exists = rich.video_clip_annotations.iter().any(|k| {
                                    let k_title = k.title.as_deref().unwrap_or("").trim();
                                    k.id.eq_ignore_ascii_case(&clip.id)
                                        || ((k.start_seconds - clip.start_seconds).abs() < 0.05
                                            && (k.end_seconds - clip.end_seconds).abs() < 0.05
                                            && k_title.eq_ignore_ascii_case(clip_title)
                                            && k.note.trim().eq_ignore_ascii_case(clip.note.trim()))
                                });
                                if !already_exists {
                                    let mut cloned = clip.clone();
                                    // Local clip thumbnails live under the source asset's folder, so
                                    // merged clips fall back cleanly without broken image requests.
                                    cloned.has_thumbnail = false;
                                    rich.video_clip_annotations.push(cloned);
                                    merged_any = true;
                                }
                            }
                            if merged_any {
                                rich.video_clip_annotations.sort_by(|a, b| {
                                    a.start_seconds
                                        .total_cmp(&b.start_seconds)
                                        .then_with(|| a.end_seconds.total_cmp(&b.end_seconds))
                                        .then_with(|| a.created_at.cmp(&b.created_at))
                                });
                                keeper.rich_metadata = Some(rich);
                                did_mutate_keeper = true;
                            }
                        }
                    }

                    if tag_lookup.len() != original_tag_count {
                        let mut sorted_tags: Vec<String> = tag_lookup.into_values().collect();
                        sorted_tags.sort();
                        keeper.tags = sorted_tags;
                        did_mutate_keeper = true;
                    }

                    if did_mutate_keeper {
                        Self::save_asset_locally_conn(conn, &keeper, true)?;
                        merged_metadata_count += 1;
                    }
                }
            }

            // Seamlessly re-point any Moodboard AssetRef nodes referencing removed duplicates onto
            // the kept master asset, deduplicating if that board already contains the kept asset.
            let mut updated_board_ids: Vec<Uuid> = Vec::new();
            if !replacement_map.is_empty() {
                let all_boards = Self::fetch_boards_conn(conn)?;
                let now = Utc::now();
                for mut board in all_boards {
                    let mut board_changed = false;
                    let mut existing_kept_targets: HashSet<Uuid> = board
                        .nodes
                        .iter()
                        .filter_map(|n| match n.kind {
                            BoardNodeKind::AssetRef { asset_id, .. }
                                if !replacement_map.contains_key(&asset_id) =>
                            {
                                Some(asset_id)
                            }
                            _ => None,
                        })
                        .collect();

                    let mut new_nodes = Vec::with_capacity(board.nodes.len());
                    for mut node in board.nodes {
                        if let BoardNodeKind::AssetRef { asset_id, .. } = &mut node.kind {
                            if let Some(&new_asset_id) = replacement_map.get(asset_id) {
                                if new_asset_id != *asset_id {
                                    board_changed = true;
                                    if existing_kept_targets.insert(new_asset_id) {
                                        *asset_id = new_asset_id;
                                        node.updated_at = now;
                                        new_nodes.push(node);
                                    }
                                    // Else: board already references `new_asset_id`, drop redundant duplicate node.
                                    continue;
                                }
                            }
                        }
                        new_nodes.push(node);
                    }
                    board.nodes = new_nodes;

                    if board_changed {
                        board.updated_at = now;
                        let _ = Self::save_board_locally_conn(conn, &board)?;
                        updated_board_ids.push(board.id);
                    }
                }
            }

            if disposal == DuplicateDisposalMode::MoveToTrash {
                for &rid in &all_remove_ids {
                    if let Some(mut dup) = Self::asset_by_id_conn(conn, rid)? {
                        if !dup.is_trashed {
                            dup.is_trashed = true;
                            Self::save_asset_locally_conn(conn, &dup, true)?;
                        }
                    }
                }
            }

            let permanent_delete_ids = if disposal == DuplicateDisposalMode::PermanentlyDelete {
                all_remove_ids.clone()
            } else {
                Vec::new()
            };

            let result = DeduplicationCleanupResult {
                resolved_group_count,
                removed_asset_count: all_remove_ids.len(),
                reclaimed_bytes,
                merged_metadata_count,
                updated_board_count: updated_board_ids.len(),
            };
            Ok((result, updated_board_ids, permanent_delete_ids))
        })
    }

    /// Rebuilds the sync operation queue cleanly from authoritative local library state when
    /// migrating between storage backends (Local Folder <-> Google Drive <-> WebDAV).
    pub fn requeue_library_for_backend_migration(
        &self,
        sync_thumbnails: bool,
        sync_embeddings: bool,
    ) -> CoreResult<MigrationRequeueCounts> {
        self.with_transaction(|conn| {
            Self::clear_migration_sync_state_conn(conn)?;

            // Topological parent-before-child folder order
            let existing_folders = Self::fetch_folders_conn(conn)?;
            let folder_by_id: HashMap<Uuid, FolderRecord> =
                existing_folders.iter().map(|f| (f.id, f.clone())).collect();
            let mut ordered_folders = Vec::new();
            let mut visited = HashSet::new();

            fn visit(
                f: &FolderRecord,
                by_id: &HashMap<Uuid, FolderRecord>,
                visited: &mut HashSet<Uuid>,
                out: &mut Vec<FolderRecord>,
            ) {
                if !visited.insert(f.id) {
                    return;
                }
                if let Some(pid) = f.parent_id {
                    if let Some(parent) = by_id.get(&pid) {
                        visit(parent, by_id, visited, out);
                    }
                }
                out.push(f.clone());
            }

            for f in &existing_folders {
                visit(f, &folder_by_id, &mut visited, &mut ordered_folders);
            }

            for mut folder in ordered_folders.clone() {
                folder.drive_folder_id = None;
                Self::put_folder_conn(conn, &folder)?;
                Self::record_conn(conn, SyncOperationChange::Folder(folder), true)?;
            }

            let all_assets = Self::fetch_assets_conn(
                conn,
                &FilterCriteria {
                    include_trashed: false,
                    ..FilterCriteria::default()
                },
                None,
            )?;
            let all_vectors = Self::vectors_conn(conn)?;

            for mut asset in all_assets.clone() {
                asset.drive_file_id = None;
                Self::put_asset_conn(conn, &asset)?;
                let delta = AssetChanges::diff(&asset, None)?;
                if !delta.is_empty() {
                    Self::record_conn(conn, SyncOperationChange::Asset(delta), true)?;
                }
                if sync_thumbnails {
                    Self::mark_projection_conn(conn, "thumbnails", asset.id)?;
                }
                if sync_embeddings {
                    if let Some(vector) = all_vectors.get(&asset.id) {
                        Self::record_conn(
                            conn,
                            SyncOperationChange::Vector {
                                id: asset.id,
                                vector: vector.clone(),
                            },
                            true,
                        )?;
                    }
                }
            }

            // Clear stale old-backend remote IDs on trashed assets too so restoring from Trash
            // after migration never attempts to fetch an ID belonging to the retired backend.
            let trashed_assets = Self::fetch_assets_conn(
                conn,
                &FilterCriteria {
                    only_trashed: true,
                    ..FilterCriteria::default()
                },
                None,
            )?;
            for mut trashed in trashed_assets {
                if trashed.drive_file_id.is_some() {
                    trashed.drive_file_id = None;
                    Self::put_asset_conn(conn, &trashed)?;
                }
            }

            let all_boards = Self::fetch_boards_conn(conn)?;
            for board in &all_boards {
                let delta = BoardChanges::diff(board, None)?;
                if !delta.is_empty() {
                    Self::record_conn(conn, SyncOperationChange::Board(delta), true)?;
                }
                Self::mark_projection_conn(conn, "boards", board.id)?;
            }

            Ok(MigrationRequeueCounts {
                assets: all_assets.len(),
                folders: ordered_folders.len(),
                boards: all_boards.len(),
            })
        })
    }

    pub fn apply_op(&self, op: &SyncOperation) -> CoreResult<()> {
        self.with_transaction(|conn| Self::apply_op_conn(conn, op))
    }

    /// Applies an entire pulled operation shard and persists updated device cursors atomically.
    /// Protects any asset with pending local content operations so a newer remote HLC cannot
    /// overwrite queued local technical metadata before its bytes are uploaded.
    pub fn apply_op_shard<T: Serialize>(
        &self,
        ops_to_apply: &[SyncOperation],
        deferred_disabled_vectors: &[(String, SyncOperation)],
        cursor_state_key: &str,
        cursors: &T,
    ) -> CoreResult<()> {
        let updated_content_ids: HashSet<Uuid> = ops_to_apply
            .iter()
            .filter_map(|op| match &op.change {
                SyncOperationChange::Asset(delta) if delta.touches_content() => Some(delta.id),
                _ => None,
            })
            .collect();
        self.with_transaction(|conn| {
            let local_content: Vec<AssetRecord> = if updated_content_ids.is_empty() {
                Vec::new()
            } else {
                let pending = Self::pending_content_asset_ids_conn(conn, 0, None)?;
                let mut snapshots = Vec::new();
                for id in pending.intersection(&updated_content_ids) {
                    if let Some(local) = Self::asset_by_id_conn(conn, *id)? {
                        snapshots.push(local);
                    }
                }
                snapshots
            };
            for op in ops_to_apply {
                Self::apply_op_conn(conn, op)?;
            }
            for (key, op) in deferred_disabled_vectors {
                Self::set_state_conn(conn, key, Some(op))?;
            }
            for local in local_content {
                let Some(mut current) = Self::asset_by_id_conn(conn, local.id)? else {
                    continue;
                };
                if current.content_hash == local.content_hash {
                    continue;
                }
                current.content_hash = local.content_hash;
                current.file_size_bytes = local.file_size_bytes;
                current.mime_type = local.mime_type;
                current.media_kind = local.media_kind;
                current.pixel_width = local.pixel_width;
                current.pixel_height = local.pixel_height;
                current.duration_seconds = local.duration_seconds;
                current.waveform_peaks = local.waveform_peaks;
                current.dominant_colors = local.dominant_colors;
                if let Some(ref technical) = local.rich_metadata {
                    current.rich_metadata = Some(AssetRichMetadata::merge_refreshed(
                        current.rich_metadata.as_ref(),
                        technical,
                    ));
                }
                let _ = Self::save_asset_locally_conn(conn, &current, true)?;
            }
            Self::set_state_conn(conn, cursor_state_key, Some(cursors))?;
            Ok(())
        })
    }

    /// Applies any previously deferred `disabled.vector.*` operations once `sync_embeddings` is enabled.
    pub fn replay_disabled_vectors(&self) -> CoreResult<usize> {
        self.with_transaction(|conn| {
            let items = Self::states_with_prefix_conn::<SyncOperation>(conn, "disabled.vector.")?;
            let count = items.len();
            for (key, op) in items {
                Self::apply_op_conn(conn, &op)?;
                Self::set_state_conn::<SyncOperation>(conn, &key, None)?;
            }
            Ok(count)
        })
    }

    /// Atomically clears multiple projection versions (boards / thumbnails / embeddings).
    pub fn clear_projections(&self, name: &str, pairs: &[(String, String)]) -> CoreResult<()> {
        if pairs.is_empty() {
            return Ok(());
        }
        self.with_transaction(|conn| {
            let key = format!("projection.{name}");
            let mut dirty: BTreeMap<String, String> =
                Self::state_conn(conn, &key)?.unwrap_or_default();
            for (id, version) in pairs {
                if dirty.get(id).map(String::as_str) == Some(version.as_str()) {
                    dirty.remove(id);
                }
            }
            Self::set_state_conn(conn, &key, Some(&dirty))
        })
    }

    fn apply_op_conn(conn: &Connection, op: &SyncOperation) -> CoreResult<()> {
        let stamp = &op.stamp;
        if stamp.time <= 0 || stamp.time >= i64::MAX - 1 {
            return Err(CoreError::InvalidPayload("Invalid sync clock.".to_string()));
        }
        let observed: i64 = Self::state_conn(conn, "hlc")?.unwrap_or(0);
        if observed < stamp.time {
            Self::set_state_conn(conn, "hlc", Some(&stamp.time))?;
        }
        let date = Utc
            .timestamp_millis_opt(stamp.time / 1_024)
            .single()
            .unwrap_or_else(Utc::now);

        match &op.change {
            SyncOperationChange::Asset(delta) => {
                let id_str = format_swift_uuid(&delta.id);
                let key = format!("clock.asset.{id_str}");
                let mut clocks: SyncClocks = Self::state_conn(conn, &key)?.unwrap_or_default();
                if clocks.deleted() {
                    // Even when a delete op arrived before an older create/bind op from another device,
                    // harvest its driveFileID, contentHash, and fileSizeBytes so reconciliation never
                    // resurrects a deleted file AND keeps content identity bound to the tombstone.
                    let deleted_hash =
                        Self::decode_non_empty_string_field(delta.fields.get("contentHash"));
                    let deleted_bytes = delta
                        .fields
                        .get("fileSizeBytes")
                        .and_then(|raw| serde_json::from_slice::<i64>(raw).ok())
                        .filter(|&b| b > 0);
                    if let Some(drive_id) =
                        Self::decode_non_empty_string_field(delta.fields.get("driveFileID"))
                    {
                        Self::set_state_conn(
                            conn,
                            &format!("deleted.drive.{drive_id}"),
                            Some(&true),
                        )?;
                        if deleted_hash.is_some() || deleted_bytes.is_some() {
                            let identity_key = format!("deleted.identity.{drive_id}");
                            let existing_ident =
                                Self::state_conn::<DeletedRemoteIdentity>(conn, &identity_key)?;
                            if existing_ident
                                .as_ref()
                                .and_then(|i| i.sha256.as_ref())
                                .is_none()
                            {
                                let ident = DeletedRemoteIdentity {
                                    remote_id: drive_id,
                                    sha256: deleted_hash.clone(),
                                    bytes: deleted_bytes,
                                    md5: existing_ident.and_then(|i| i.md5),
                                };
                                Self::set_state_conn(conn, &identity_key, Some(&ident))?;
                            }
                        }
                    }
                    if let Some(hash) = deleted_hash {
                        let content_key = format!("deleted.content.{hash}");
                        if Self::state_conn::<DeletedAssetFingerprint>(conn, &content_key)?
                            .is_none()
                        {
                            let deleted_name =
                                Self::decode_non_empty_string_field(delta.fields.get("fileName"))
                                    .unwrap_or_default();
                            let fp = DeletedAssetFingerprint {
                                asset_id: delta.id,
                                sha256: hash,
                                md5: None,
                                file_name: deleted_name,
                                deleted_at: date,
                            };
                            Self::set_state_conn(conn, &content_key, Some(&fp))?;
                        }
                    }
                    return Ok(());
                }
                let current = Self::asset_by_id_conn(conn, delta.id)?.unwrap_or_else(|| {
                    let mut blank = AssetRecord::new("", "");
                    blank.id = delta.id;
                    blank.is_local_original_cached = false;
                    blank.created_at = date;
                    blank.updated_at = date;
                    blank
                });
                let excluded: Vec<&str> = if current
                    .drive_file_id
                    .as_deref()
                    .is_some_and(|s| s.starts_with("mounted-"))
                {
                    let mut v = AssetChanges::EXCLUDED.to_vec();
                    v.push("driveFileID");
                    v
                } else {
                    AssetChanges::EXCLUDED.to_vec()
                };

                let mut merged =
                    SyncFields::merge(&delta.fields, &current, &excluded, stamp, &mut clocks)?;

                // Apply incremental HLC videoClipAnnotations delta (or safely merge legacy richMetadata snapshots)
                let clip_key = "videoClipAnnotations:";
                let legacy_clips = merged
                    .rich_metadata
                    .as_ref()
                    .map(|r| r.video_clip_annotations.clone())
                    .unwrap_or_default();
                let current_clips = current
                    .rich_metadata
                    .as_ref()
                    .map(|r| r.video_clip_annotations.as_slice())
                    .unwrap_or(&[]);
                if let Some(changes) = &delta.video_clip_annotations {
                    if !changes.is_empty() {
                        let _ = clocks.accept(stamp, clip_key);
                    }
                    let clips = changes.apply(current_clips, clip_key, stamp, &mut clocks);
                    if !clips.is_empty() || merged.rich_metadata.is_some() {
                        let rich = merged
                            .rich_metadata
                            .get_or_insert_with(crate::models::core::AssetRichMetadata::default);
                        rich.video_clip_annotations = clips;
                    }
                } else if delta.fields.contains_key("richMetadata") && clocks.contains(clip_key) {
                    // A legacy snapshot cannot distinguish a deleted clip from a concurrent addition it never saw.
                    let mut clips: HashMap<String, crate::models::core::VideoClipAnnotation> =
                        current_clips
                            .iter()
                            .map(|c| (c.id.to_ascii_uppercase(), c.clone()))
                            .collect();
                    for clip in legacy_clips {
                        let cid = clip.id.to_ascii_uppercase();
                        if let Some(existing) = clips.get(&cid) {
                            if clip.updated_at <= existing.updated_at {
                                continue;
                            }
                        } else if clocks.contains(&format!("{clip_key}{cid}")) {
                            continue;
                        }
                        if clocks.accept(stamp, &format!("{clip_key}{cid}")) {
                            let mut normalized = clip;
                            normalized.id = cid.clone();
                            clips.insert(cid, normalized);
                        }
                    }
                    let mut sorted: Vec<crate::models::core::VideoClipAnnotation> =
                        clips.into_values().collect();
                    crate::models::sync::VideoClipCollectionChanges::sort_canonical(&mut sorted);
                    if !sorted.is_empty() || merged.rich_metadata.is_some() {
                        let rich = merged
                            .rich_metadata
                            .get_or_insert_with(crate::models::core::AssetRichMetadata::default);
                        rich.video_clip_annotations = sorted;
                    }
                }

                let mut tags = tag_map(&current.tags);
                for tag in &delta.tags_removed {
                    let normalized = search_text::normalize(tag);
                    let clock_key = format!("tag:{normalized}");
                    if !normalized.is_empty() && clocks.accept(stamp, &clock_key) {
                        tags.remove(&normalized);
                    }
                }
                for tag in &delta.tags_added {
                    let normalized = search_text::normalize(tag);
                    let clock_key = format!("tag:{normalized}");
                    if !normalized.is_empty() && clocks.accept(stamp, &clock_key) {
                        tags.insert(normalized, tag.trim().to_string());
                    }
                }
                let mut tag_values: Vec<String> = tags.into_values().collect();
                tag_values.sort();
                merged.tags = tag_values;

                if current.updated_hlc <= stamp.time {
                    merged.updated_hlc = stamp.time;
                    merged.updated_at = date;
                }

                if let Some(ref drive_id) = merged.drive_file_id.clone() {
                    if let Some(duplicate) = Self::asset_by_drive_id_conn(conn, drive_id)? {
                        if duplicate.id != delta.id {
                            if duplicate.id == stable_uuid(&format!("asset:{drive_id}")) {
                                Self::remap_discovered_asset_conn(conn, &duplicate, delta.id)?;
                            } else {
                                merged.drive_file_id = current.drive_file_id.clone();
                            }
                        }
                    }
                }

                Self::put_asset_conn(conn, &merged)?;
                Self::set_state_conn(conn, &key, Some(&clocks))?;

                // Replay any deferred vectors that arrived before the asset record
                let deferred_key = format!("deferred.vector.{id_str}");
                if let Some(ops) = Self::state_conn::<Vec<SyncOperation>>(conn, &deferred_key)? {
                    for deferred in ops {
                        Self::apply_op_conn(conn, &deferred)?;
                    }
                    Self::set_state_conn::<Vec<SyncOperation>>(conn, &deferred_key, None)?;
                }
            }
            SyncOperationChange::Board(delta) => {
                let id_str = format_swift_uuid(&delta.id);
                let key = format!("clock.board.{id_str}");
                let mut clocks: SyncClocks = Self::state_conn(conn, &key)?.unwrap_or_default();
                if clocks.deleted() {
                    return Ok(());
                }
                let current = Self::board_by_id_conn(conn, delta.id)?.unwrap_or_else(|| {
                    let mut blank = MoodboardDocument::new("");
                    blank.id = delta.id;
                    blank.created_at = date;
                    blank.updated_at = date;
                    blank
                });

                let mut merged = SyncFields::merge(
                    &delta.fields,
                    &current,
                    BoardChanges::EXCLUDED,
                    stamp,
                    &mut clocks,
                )?;
                merged.nodes = delta
                    .nodes
                    .apply(&current.nodes, "node:", stamp, &mut clocks);
                merged.nodes.sort_by(|a, b| {
                    a.editorial_order
                        .cmp(&b.editorial_order)
                        .then_with(|| a.z_index.cmp(&b.z_index))
                        .then_with(|| format_swift_uuid(&a.id).cmp(&format_swift_uuid(&b.id)))
                });
                merged.connectors =
                    delta
                        .connectors
                        .apply(&current.connectors, "connector:", stamp, &mut clocks);
                merged.ink_strokes =
                    delta
                        .strokes
                        .apply(&current.ink_strokes, "stroke:", stamp, &mut clocks);
                merged.ink_strokes.sort_by(|a, b| {
                    a.z_index
                        .cmp(&b.z_index)
                        .then_with(|| a.created_at.cmp(&b.created_at))
                        .then_with(|| format_swift_uuid(&a.id).cmp(&format_swift_uuid(&b.id)))
                });

                if current.updated_hlc <= stamp.time {
                    merged.updated_hlc = stamp.time;
                    merged.updated_at = date;
                }
                merged = Self::resolving_asset_aliases_conn(conn, merged)?;
                Self::put_board_conn(conn, &merged)?;
                Self::set_state_conn(conn, &key, Some(&clocks))?;
                Self::mark_projection_conn(conn, "boards", delta.id)?;
            }
            SyncOperationChange::Folder(incoming) => {
                let mut folder = incoming.clone();
                let id_str = format_swift_uuid(&folder.id);
                let key = format!("clock.folder.{id_str}");
                let mut clocks: SyncClocks = Self::state_conn(conn, &key)?.unwrap_or_default();
                if clocks.deleted() {
                    // Harvest remote folder ID & normalized path even if `.deleteFolder` replayed before `.folder`.
                    if let Some(ref drive_id) = folder.drive_folder_id {
                        if !drive_id.is_empty() {
                            Self::set_state_conn(
                                conn,
                                &format!("deleted.folder.drive.{drive_id}"),
                                Some(&true),
                            )?;
                        }
                    }
                    if let Ok(norm_path) = Self::normalized_folder_path_conn(conn, &folder) {
                        if !norm_path.is_empty() {
                            let path_key = format!("deleted.folder.path.{norm_path}");
                            if Self::state_conn::<DeletedFolderFingerprint>(conn, &path_key)?
                                .is_none()
                            {
                                let fp = DeletedFolderFingerprint {
                                    folder_id: folder.id,
                                    normalized_path: norm_path,
                                    deleted_at: date,
                                };
                                Self::set_state_conn(conn, &path_key, Some(&fp))?;
                            }
                        }
                    }
                    return Ok(());
                }
                if !clocks.accept(stamp, "value") {
                    return Ok(());
                }
                let current = Self::folder_by_id_conn(conn, folder.id)?;
                if folder
                    .drive_folder_id
                    .as_deref()
                    .is_some_and(|s| s.starts_with("mounted-"))
                    || folder.drive_folder_id.is_none()
                {
                    folder.drive_folder_id = current.and_then(|c| c.drive_folder_id);
                }
                folder.asset_count = 0;
                Self::put_folder_conn(conn, &folder)?;
                Self::set_state_conn(conn, &key, Some(&clocks))?;
                if let Ok(norm_path) = Self::normalized_folder_path_conn(conn, &folder) {
                    if !norm_path.is_empty() {
                        let path_key = format!("deleted.folder.path.{norm_path}");
                        if let Some(prior_deleted) =
                            Self::state_conn::<DeletedFolderFingerprint>(conn, &path_key)?
                        {
                            if prior_deleted.deleted_at <= date {
                                Self::set_state_conn::<DeletedFolderFingerprint>(
                                    conn, &path_key, None,
                                )?;
                            }
                        }
                    }
                }
            }
            SyncOperationChange::DeleteAsset { id, drive_id } => {
                let existing = Self::asset_by_id_conn(conn, *id)?;
                let existing_sha = existing
                    .as_ref()
                    .map(|a| a.content_hash.as_str())
                    .filter(|s| !s.is_empty())
                    .map(str::to_string);
                let existing_bytes = existing
                    .as_ref()
                    .map(|a| a.file_size_bytes)
                    .filter(|&b| b > 0);
                let record_remote_tombstone = |remote_id: &str| -> CoreResult<()> {
                    if remote_id.is_empty() {
                        return Ok(());
                    }
                    Self::set_state_conn(conn, &format!("deleted.drive.{remote_id}"), Some(&true))?;
                    if existing_sha.is_some() || existing_bytes.is_some() {
                        let identity_key = format!("deleted.identity.{remote_id}");
                        let prior = Self::state_conn::<DeletedRemoteIdentity>(conn, &identity_key)?;
                        if prior.as_ref().and_then(|i| i.sha256.as_ref()).is_none() {
                            let ident = DeletedRemoteIdentity {
                                remote_id: remote_id.to_string(),
                                sha256: existing_sha.clone(),
                                bytes: existing_bytes,
                                md5: prior.and_then(|i| i.md5),
                            };
                            Self::set_state_conn(conn, &identity_key, Some(&ident))?;
                        }
                    }
                    Ok(())
                };
                if let Some(ref existing_remote) =
                    existing.as_ref().and_then(|a| a.drive_file_id.clone())
                {
                    record_remote_tombstone(existing_remote)?;
                }
                if let Some(ref op_drive_id) = drive_id {
                    record_remote_tombstone(op_drive_id)?;
                }
                if let Some(ref ex) = existing {
                    if !ex.content_hash.is_empty() {
                        let fp = DeletedAssetFingerprint {
                            asset_id: *id,
                            sha256: ex.content_hash.clone(),
                            md5: None,
                            file_name: ex.file_name.clone(),
                            deleted_at: date,
                        };
                        Self::set_state_conn(
                            conn,
                            &format!("deleted.content.{}", ex.content_hash),
                            Some(&fp),
                        )?;
                    }
                }
                Self::tombstone_conn(conn, "asset", *id, stamp)?;
                Self::remove_asset_conn(conn, *id)?;
                let id_str = format_swift_uuid(id);
                if let Some(ref ex) = existing {
                    Self::set_state_conn(
                        conn,
                        &format!("media.cleanup.{id_str}"),
                        Some(&ex.file_name),
                    )?;
                } else {
                    Self::set_state_conn(conn, &format!("media.cleanup.{id_str}"), Some(&true))?;
                }
                Self::set_state_conn::<Vec<SyncOperation>>(
                    conn,
                    &format!("deferred.vector.{id_str}"),
                    None,
                )?;
                Self::mark_projection_conn(conn, "thumbnails", *id)?;
                Self::mark_projection_conn(conn, "embeddings", *id)?;
            }
            SyncOperationChange::DeleteBoard(id) => {
                Self::tombstone_conn(conn, "board", *id, stamp)?;
                Self::remove_board_conn(conn, *id)?;
                Self::mark_projection_conn(conn, "boards", *id)?;
            }
            SyncOperationChange::DeleteFolder { id, drive_id } => {
                let existing_folder = Self::folder_by_id_conn(conn, *id)?;
                if let Some(ref existing_remote) = existing_folder
                    .as_ref()
                    .and_then(|f| f.drive_folder_id.clone())
                {
                    if !existing_remote.is_empty() {
                        Self::set_state_conn(
                            conn,
                            &format!("deleted.folder.drive.{existing_remote}"),
                            Some(&true),
                        )?;
                    }
                }
                if let Some(ref op_drive_id) = drive_id {
                    if !op_drive_id.is_empty() {
                        Self::set_state_conn(
                            conn,
                            &format!("deleted.folder.drive.{op_drive_id}"),
                            Some(&true),
                        )?;
                    }
                }
                if let Some(ref existing_folder) = existing_folder {
                    if let Ok(norm_path) = Self::normalized_folder_path_conn(conn, existing_folder)
                    {
                        if !norm_path.is_empty() {
                            let fp = DeletedFolderFingerprint {
                                folder_id: *id,
                                normalized_path: norm_path.clone(),
                                deleted_at: date,
                            };
                            Self::set_state_conn(
                                conn,
                                &format!("deleted.folder.path.{norm_path}"),
                                Some(&fp),
                            )?;
                        }
                    }
                }
                Self::tombstone_conn(conn, "folder", *id, stamp)?;
                Self::remove_folder_conn(conn, *id)?;
            }
            SyncOperationChange::Vector { id, vector } => {
                let id_str = format_swift_uuid(id);
                let key = format!("clock.vector.{id_str}");
                let mut clocks: SyncClocks = Self::state_conn(conn, &key)?.unwrap_or_default();
                if Self::asset_by_id_conn(conn, *id)?.is_none() {
                    if !Self::is_tombstoned_conn(conn, "asset", *id)? {
                        Self::store_deferred_vector_conn(conn, vector, *id, stamp)?;
                    }
                    return Ok(());
                }
                let feature = vector
                    .feature_print
                    .as_ref()
                    .and_then(|fp| clocks.accept(stamp, "feature").then(|| fp.clone()));
                let embedding = vector
                    .embedding
                    .as_ref()
                    .and_then(|emb| clocks.accept(stamp, "embedding").then(|| emb.clone()));
                if feature.is_some() || embedding.is_some() {
                    let merged_vec = AssetVector {
                        feature_print: feature,
                        embedding,
                        embedding_model: vector.embedding_model.clone(),
                        precision: vector.precision,
                    };
                    Self::save_vector_conn(conn, *id, &merged_vec)?;
                    Self::set_state_conn(conn, &key, Some(&clocks))?;
                    Self::mark_projection_conn(conn, "embeddings", *id)?;
                }
            }
        }

        Ok(())
    }

    fn decode_non_empty_string_field(data: Option<&Vec<u8>>) -> Option<String> {
        let bytes = data?;
        let val: serde_json::Value = serde_json::from_slice(bytes).ok()?;
        let text = val.as_str()?;
        (!text.is_empty()).then(|| text.to_string())
    }

    fn normalized_folder_path_conn(conn: &Connection, folder: &FolderRecord) -> CoreResult<String> {
        let mut parts = Vec::new();
        let mut cursor = Some(folder.clone());
        let mut visited = HashSet::new();
        while let Some(current) = cursor {
            if !visited.insert(current.id) {
                break;
            }
            let trimmed = current.name.trim().to_lowercase();
            if !trimmed.is_empty() {
                parts.push(trimmed);
            }
            cursor = match current.parent_id {
                Some(pid) => Self::folder_by_id_conn(conn, pid)?,
                None => None,
            };
        }
        parts.reverse();
        Ok(parts.join("/"))
    }

    fn store_deferred_vector_conn(
        conn: &Connection,
        vector: &AssetVector,
        id: Uuid,
        stamp: &SyncStamp,
    ) -> CoreResult<()> {
        let key = format!("deferred.vector.{}", format_swift_uuid(&id));
        let mut pending: Vec<SyncOperation> = Self::state_conn(conn, &key)?.unwrap_or_default();
        pending.retain(|op| {
            if &op.stamp > stamp {
                return true;
            }
            if let SyncOperationChange::Vector { vector: prior, .. } = &op.change {
                let emb_covered = prior.embedding.is_none() || vector.embedding.is_some();
                let fp_covered = prior.feature_print.is_none() || vector.feature_print.is_some();
                !(emb_covered && fp_covered)
            } else {
                true
            }
        });
        pending.push(SyncOperation {
            stamp: stamp.clone(),
            change: SyncOperationChange::Vector {
                id,
                vector: vector.clone(),
            },
            project_location: None,
        });
        Self::set_state_conn(conn, &key, Some(&pending))
    }

    pub fn mark_projection(&self, name: &str, id: Uuid) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        Self::mark_projection_conn(&conn, name, id)
    }

    fn mark_projection_conn(conn: &Connection, name: &str, id: Uuid) -> CoreResult<()> {
        let key = format!("projection.{name}");
        let mut dirty: BTreeMap<String, String> = Self::state_conn(conn, &key)?.unwrap_or_default();
        dirty.insert(format_swift_uuid(&id), format_swift_uuid(&Uuid::new_v4()));
        Self::set_state_conn(conn, &key, Some(&dirty))
    }

    pub fn clear_projection(&self, name: &str, id: &str, if_version: &str) -> CoreResult<()> {
        let conn = self.lock_conn()?;
        let key = format!("projection.{name}");
        let mut dirty: BTreeMap<String, String> =
            Self::state_conn(&conn, &key)?.unwrap_or_default();
        if dirty.get(id).map(String::as_str) == Some(if_version) {
            dirty.remove(id);
            Self::set_state_conn(&conn, &key, Some(&dirty))?;
        }
        Ok(())
    }

    pub fn is_tombstoned(&self, entity: &str, id: Uuid) -> CoreResult<bool> {
        let conn = self.lock_conn()?;
        Self::is_tombstoned_conn(&conn, entity, id)
    }

    fn is_tombstoned_conn(conn: &Connection, entity: &str, id: Uuid) -> CoreResult<bool> {
        let key = format!("clock.{entity}.{}", format_swift_uuid(&id));
        Ok(Self::state_conn::<SyncClocks>(conn, &key)?.is_some_and(|c| c.deleted()))
    }

    fn tombstone_conn(
        conn: &Connection,
        entity: &str,
        id: Uuid,
        stamp: &SyncStamp,
    ) -> CoreResult<()> {
        let key = format!("clock.{entity}.{}", format_swift_uuid(&id));
        let mut clocks: SyncClocks = Self::state_conn(conn, &key)?.unwrap_or_default();
        if clocks.accept(stamp, "deleted") {
            Self::set_state_conn(conn, &key, Some(&clocks))?;
        }
        Ok(())
    }

    fn remap_discovered_asset_conn(
        conn: &Connection,
        asset: &AssetRecord,
        canonical_id: Uuid,
    ) -> CoreResult<()> {
        let old_str = format_swift_uuid(&asset.id);
        let canonical_str = format_swift_uuid(&canonical_id);
        Self::set_state_conn(
            conn,
            &format!("alias.asset.{old_str}"),
            Some(&canonical_str),
        )?;

        for board in Self::fetch_boards_conn(conn)? {
            let refs = board.referenced_asset_ids();
            if refs.contains(&asset.id) || board.candidate_asset_ids.contains(&asset.id) {
                let updated = Self::resolving_asset_aliases_conn(conn, board)?;
                Self::put_board_conn(conn, &updated)?;
                Self::mark_projection_conn(conn, "boards", updated.id)?;
            }
        }
        Self::remove_asset_conn(conn, asset.id)?;
        Self::set_state_conn(
            conn,
            &format!("media.cleanup.{old_str}"),
            Some(&asset.file_name),
        )?;
        Ok(())
    }

    fn resolving_asset_aliases_conn(
        conn: &Connection,
        mut board: MoodboardDocument,
    ) -> CoreResult<MoodboardDocument> {
        for node in &mut board.nodes {
            if let BoardNodeKind::AssetRef { asset_id, .. } = &mut node.kind {
                let key = format!("alias.asset.{}", format_swift_uuid(asset_id));
                if let Some(canonical_str) = Self::state_conn::<String>(conn, &key)? {
                    if let Ok(canonical) = Uuid::parse_str(&canonical_str) {
                        *asset_id = canonical;
                    }
                }
            }
        }
        for cid in &mut board.candidate_asset_ids {
            let key = format!("alias.asset.{}", format_swift_uuid(cid));
            if let Some(canonical_str) = Self::state_conn::<String>(conn, &key)? {
                if let Ok(canonical) = Uuid::parse_str(&canonical_str) {
                    *cid = canonical;
                }
            }
        }
        Ok(board)
    }

    /// Returns all asset IDs queued for media cleanup along with optional last-known filenames
    /// (decoding both string `fileName` markers from Swift/modern Rust and legacy `bool(true)`
    /// markers) and clears their `media.cleanup.*` markers.
    pub fn drain_media_cleanup_entries(&self) -> CoreResult<HashMap<Uuid, Option<String>>> {
        self.with_transaction(|conn| {
            let entries =
                Self::states_with_prefix_conn::<serde_json::Value>(conn, "media.cleanup.")?;
            let mut out = HashMap::new();
            for (key, value) in entries {
                if let Some(suffix) = key.strip_prefix("media.cleanup.") {
                    if let Ok(uuid) = Uuid::parse_str(suffix) {
                        let file_name =
                            value.as_str().map(str::to_string).filter(|s| !s.is_empty());
                        out.insert(uuid, file_name);
                    }
                }
                Self::set_state_conn::<bool>(conn, &key, None)?;
            }
            Ok(out)
        })
    }

    /// Returns all asset IDs queued for media cleanup and clears their `media.cleanup.*` markers.
    pub fn drain_media_cleanup_ids(&self) -> CoreResult<HashSet<Uuid>> {
        Ok(self.drain_media_cleanup_entries()?.into_keys().collect())
    }

    /// Re-queues `media.cleanup.*` markers with optional filenames for assets whose on-disk files
    /// were transiently locked during Windows cleanup so a subsequent sweep finishes unlinking them.
    pub fn requeue_media_cleanup_entries(
        &self,
        entries: &HashMap<Uuid, Option<String>>,
    ) -> CoreResult<()> {
        if entries.is_empty() {
            return Ok(());
        }
        self.with_transaction(|conn| {
            for (id, file_name) in entries {
                let key = format!("media.cleanup.{}", format_swift_uuid(id));
                match file_name {
                    Some(name) if !name.is_empty() => Self::set_state_conn(conn, &key, Some(name))?,
                    _ => Self::set_state_conn(conn, &key, Some(&true))?,
                }
            }
            Ok(())
        })
    }

    /// Re-queues `media.cleanup.*` markers for assets whose on-disk files were transiently locked
    /// during Windows cleanup so a subsequent sweep finishes unlinking them.
    pub fn requeue_media_cleanup_ids(&self, ids: &HashSet<Uuid>) -> CoreResult<()> {
        let map = ids.iter().map(|&id| (id, None)).collect();
        self.requeue_media_cleanup_entries(&map)
    }
}

/// Result of batched remote folder reconciliation with anti-resurrection skipping.
#[derive(Debug, Clone, Default)]
pub struct FolderReconcileBatchResult {
    pub map: HashMap<String, Uuid>,
    pub skipped_pending: Vec<String>,
    pub skipped_deleted: Vec<(String, bool)>,
}

fn mounted_relative_folder_path(
    folder_id: Option<Uuid>,
    folder_by_id: &HashMap<Uuid, FolderRecord>,
) -> String {
    let Some(mut cursor) = folder_id else {
        return "Inbox".to_string();
    };
    let mut parts = Vec::new();
    let mut visited = HashSet::new();
    while visited.insert(cursor) {
        let Some(f) = folder_by_id.get(&cursor) else {
            break;
        };
        parts.push(f.name.clone());
        match f.parent_id {
            Some(pid) => cursor = pid,
            None => break,
        }
    }
    if parts.is_empty() {
        "Inbox".to_string()
    } else {
        parts.reverse();
        parts.join("/")
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn opening_newer_schema_rejects_without_mutating_journal_mode_or_bytes() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("future.sqlite3");

        {
            let raw = Connection::open(&path).unwrap();
            raw.execute_batch(
                "PRAGMA journal_mode = DELETE;
                 CREATE TABLE sentinel (id INTEGER PRIMARY KEY);
                 INSERT INTO sentinel VALUES (42);
                 PRAGMA user_version = 999;",
            )
            .unwrap();
            let mode: String = raw
                .query_row("PRAGMA journal_mode", [], |r| r.get(0))
                .unwrap();
            assert_eq!(mode.to_ascii_lowercase(), "delete");
        }

        let bytes_before = std::fs::read(&path).unwrap();
        let wal_path = dir.path().join("future.sqlite3-wal");
        let shm_path = dir.path().join("future.sqlite3-shm");
        assert!(!wal_path.exists());
        assert!(!shm_path.exists());

        let err = LibraryDatabase::open(&path)
            .err()
            .expect("must reject newer schema");
        assert!(
            err.to_string().contains("requires a newer version"),
            "unexpected error: {err}"
        );

        let bytes_after = std::fs::read(&path).unwrap();
        assert_eq!(
            bytes_before, bytes_after,
            "rejected future-schema DB bytes must remain untouched"
        );
        assert!(!wal_path.exists(), "must not create -wal sidecar");
        assert!(!shm_path.exists(), "must not create -shm sidecar");

        let raw = Connection::open(&path).unwrap();
        let mode_after: String = raw
            .query_row("PRAGMA journal_mode", [], |r| r.get(0))
            .unwrap();
        assert_eq!(mode_after.to_ascii_lowercase(), "delete");
    }

    #[test]
    fn standalone_wal_main_database_migrates_old_and_opens_current() {
        let dir = tempfile::tempdir().unwrap();
        for version in [1, 2] {
            let source = dir.path().join(format!("source-{version}.sqlite3"));
            let db = LibraryDatabase::open(&source).unwrap();
            drop(db);
            {
                let conn = Connection::open(&source).unwrap();
                conn.execute_batch(&format!(
                    "PRAGMA user_version = {version}; PRAGMA wal_checkpoint(TRUNCATE);"
                ))
                .unwrap();
                let mode: String = conn
                    .query_row("PRAGMA journal_mode", [], |r| r.get(0))
                    .unwrap();
                assert_eq!(mode.to_ascii_lowercase(), "wal");
            }
            let copy = dir.path().join(format!("copy-{version}.sqlite3"));
            std::fs::copy(&source, &copy).unwrap();
            assert_eq!(&std::fs::read(&copy).unwrap()[18..20], &[2, 2]);
            for suffix in ["-wal", "-shm"] {
                assert!(!copy
                    .with_file_name(format!("copy-{version}.sqlite3{suffix}"))
                    .exists());
            }
            drop(LibraryDatabase::open(&copy).unwrap());
            let opened = Connection::open(&copy).unwrap();
            let final_version: i32 = opened
                .query_row("PRAGMA user_version", [], |r| r.get(0))
                .unwrap();
            assert_eq!(final_version, SCHEMA_VERSION);
        }
    }

    #[test]
    fn rejected_future_schema_in_live_wal_preserves_main_and_wal_bytes() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("source.sqlite3");
        let conn = Connection::open(&source).unwrap();
        conn.execute_batch(
            "PRAGMA journal_mode = WAL;
             CREATE TABLE sentinel(id INTEGER);
             PRAGMA user_version = 2;
             PRAGMA wal_checkpoint(TRUNCATE);
             PRAGMA user_version = 999;
             INSERT INTO sentinel VALUES (7);",
        )
        .unwrap();

        let copy = dir.path().join("copy.sqlite3");
        std::fs::copy(&source, &copy).unwrap();
        let side = dir.path().join("copy.sqlite3-wal");
        std::fs::copy(dir.path().join("source.sqlite3-wal"), &side).unwrap();

        let main_before = std::fs::read(&copy).unwrap();
        let wal_before = std::fs::read(&side).unwrap();
        assert_eq!(
            u32::from_be_bytes(main_before[60..64].try_into().unwrap()),
            2
        );

        let err = LibraryDatabase::open(&copy)
            .err()
            .expect("must reject live WAL user_version=999")
            .to_string();
        assert!(err.contains("999"), "unexpected error: {err}");

        let main_after = std::fs::read(&copy).unwrap();
        assert_eq!(
            u32::from_be_bytes(main_after[60..64].try_into().unwrap()),
            2,
            "rejected open must not passively checkpoint future WAL into main file"
        );
        assert_eq!(
            main_before, main_after,
            "main DB file bytes must remain completely untouched"
        );
        assert!(
            side.exists(),
            "future -wal sidecar must remain intact on disk"
        );
        assert_eq!(
            wal_before,
            std::fs::read(&side).unwrap(),
            "future -wal sidecar bytes must remain untouched"
        );
    }
}
