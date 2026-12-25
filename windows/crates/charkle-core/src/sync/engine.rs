//! Bidirectional `/.charkle/` CRDT sync engine and lossless two-way `StorageMigration`.
//!
//! Mirrors `Sources/CharkleCore/Sync/DriveSyncEngine.swift` and
//! `LiveCharkleEngine.migrateLibraryStorage` with full macOS / Web wire compatibility.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::fs;
use std::future::Future;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::Arc;
use std::task::Poll;
use std::time::{Duration, Instant};

use chrono::{DateTime, Utc};
use image::codecs::jpeg::JpegEncoder;
use md5::{Digest, Md5};
use serde::{Deserialize, Serialize};
use tokio::sync::{watch, Mutex, RwLock};
use uuid::Uuid;

use crate::db::library_db::DeletedRemoteIdentity;
use crate::db::{stable_uuid, LibraryDatabase};
use crate::error::{CoreError, CoreResult};
use crate::media::pipeline::truncate_utf8_graphemes;
use crate::media::MediaPipeline;
use crate::models::core::{AssetRecord, FilterCriteria, FolderRecord, MediaKind};
use crate::models::media::ThumbnailTier;
use crate::models::sync::{
    AssetChanges, BoardChanges, DeletedAssetFingerprint, DeletedFolderFingerprint,
    DriveAccountInfo, DriveSyncConfig, DriveTransportMode, RemoteDriveFile, SecondaryAssetBinding,
    StorageMigrationReport, SyncBackendProfile, SyncBackendStatus, SyncContentConflict,
    SyncLogLine, SyncManifest, SyncOperation, SyncOperationChange, SyncPhase, SyncReport,
    SyncStamp, SyncStatus,
};
use crate::sync::icloud_drive::ICLOUD_PATH_ID_PREFIX;
use crate::sync::local_folder::MOUNTED_PATH_ID_PREFIX;
use crate::sync::transport::{
    sanitize_windows_filename, validate_drive_name, DriveTransport, RemoteDeletePrecondition,
    DRIVE_ROOT_ID,
};
use crate::wire::swift_codec::{
    canonical_json_bytes, decode_ops_jsonl, format_ops_shard_file_name, format_swift_uuid,
    parse_ops_shard_file_name,
};

const NON_EXPORTABLE_GOOGLE_MIMES: &[&str] = &[
    "application/vnd.google-apps.shortcut",
    "application/vnd.google-apps.form",
    "application/vnd.google-apps.site",
    "application/vnd.google-apps.map",
    "application/vnd.google-apps.script",
    "application/vnd.google-apps.jam",
    "application/vnd.google-apps.fusiontable",
    "application/vnd.google-apps.drive-sdk",
];

const IGNORED_JUNK_NAMES: &[&str] = &["thumbs.db", "desktop.ini", "icon\r"];
const IGNORED_TEMP_EXTENSIONS: &[&str] = &["crdownload", "part", "download", "tmp", "partial"];
const BINARY_MEDIA_EXTENSIONS: &[&str] = &[
    "png", "jpg", "jpeg", "webp", "gif", "heic", "heif", "avif", "tif", "tiff", "bmp", "mp4",
    "mov", "m4v", "webm", "mkv", "avi", "mp3", "m4a", "wav", "flac", "aac", "ogg", "pdf", "psd",
    "psb", "ai", "eps", "fig", "sketch", "xd", "blend", "zip",
];

#[derive(Debug, Clone)]
struct Layout {
    root: String,
    inbox: String,
    metadata: String,
    ops: String,
    boards: String,
    embeddings: String,
    thumbnails: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SavedInventory {
    files: BTreeMap<String, RemoteDriveFile>,
    start_page_token: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    deferred_file_ids: Option<Vec<String>>,
}

#[derive(Debug, Clone)]
struct Inventory {
    files: BTreeMap<String, RemoteDriveFile>,
    start_page_token: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
struct SupersededRemoteFile {
    file_id: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    precondition: Option<RemoteDeletePrecondition>,
    /// Minimum `sync_ops.seq` carrying the replacement's `driveFileID = id2` binding op.
    /// `file_id` (`id1`) is only trashed once `sync_ops` through `required_op_seq` have been
    /// published via `push_ops`.
    #[serde(default)]
    required_op_seq: i64,
}

#[derive(Default)]
struct UploadPhysicalOutcome {
    removed_files: HashSet<String>,
    removed_folders: HashSet<String>,
    renamed_prefixes: Vec<(String, String)>,
    moved_files: Vec<(String, RemoteDriveFile)>,
    unprojected_content_assets: HashSet<Uuid>,
    superseded_remote_files: Vec<SupersededRemoteFile>,
}

/// Immutable temp-file snapshot taken in one streaming pass before upload so an external save
/// between digest calculation and transport upload can never publish mismatched bytes/hashes.
struct UploadSnapshot {
    path: PathBuf,
    digests: crate::media::FileDigests,
}

impl Drop for UploadSnapshot {
    fn drop(&mut self) {
        let _ = fs::remove_file(&self.path);
    }
}

#[derive(Debug, Clone)]
struct InventoryUpdate {
    previous: BTreeMap<String, RemoteDriveFile>,
    previous_start_page_token: Option<String>,
    previous_deferred_file_ids: HashSet<String>,
    current: SavedInventory,
    ordered_folders: Vec<RemoteDriveFile>,
}

#[derive(Debug, Clone)]
struct CachedFastPathSession {
    account: DriveAccountInfo,
    layout: Layout,
    scope: String,
    verified_at: Instant,
}

const FAST_PATH_VERIFY_INTERVAL: Duration = Duration::from_secs(30 * 60);

struct ReconcileOutcome {
    discovered: usize,
    discovered_ids: Vec<Uuid>,
    renames: usize,
    deferred_file_ids: HashSet<String>,
    removed_file_ids: HashSet<String>,
    conflicts: Vec<SyncContentConflict>,
}

/// Progressive UI hydration notifications emitted during cloud sync so fresh installs
/// paint folders, metadata, and newest-first thumbnails within seconds.
#[derive(Debug, Clone)]
pub enum SyncProgressiveEvent {
    Metadata { has_boards: bool },
    Thumbnails { asset_ids: Vec<Uuid> },
}

/// Execution options for single- or multi-backend sync cycles.
#[derive(Debug, Clone)]
pub struct SyncExecutionOptions {
    pub backend_id: Option<Uuid>,
    pub is_primary_backend: bool,
    pub defer_op_pruning: bool,
    pub defer_projection_clearing: bool,
    pub progress_prefix: Option<String>,
    /// Suppresses intermediate scanning/merging UI broadcasts until actual file/op transfer starts.
    pub silent_until_activity: bool,
    /// Permits a single-request Google Drive `changes.list` no-op check when warm & clean.
    pub allow_fast_path_no_op: bool,
    /// When true, awaits an in-flight sync instead of failing immediately with a busy error.
    pub wait_for_active_sync: bool,
    /// When true (background auto-sync), transient failures reset phase to `Idle` without
    /// flashing `SyncPhase::Error` or overwriting `last_error`.
    pub quiet_errors: bool,
    /// Stops scheduled runs at boundaries where pending work can be retried.
    pub cancellation: Option<watch::Receiver<bool>>,
}

impl Default for SyncExecutionOptions {
    fn default() -> Self {
        Self {
            backend_id: None,
            is_primary_backend: true,
            defer_op_pruning: false,
            defer_projection_clearing: false,
            progress_prefix: None,
            silent_until_activity: false,
            allow_fast_path_no_op: false,
            wait_for_active_sync: false,
            quiet_errors: false,
            cancellation: None,
        }
    }
}

impl SyncExecutionOptions {
    pub(crate) fn check_cancellation(signal: Option<&watch::Receiver<bool>>) -> CoreResult<()> {
        if signal.is_some_and(|signal| *signal.borrow()) {
            return Err(
                std::io::Error::new(std::io::ErrorKind::Interrupted, "Sync stopped").into(),
            );
        }
        Ok(())
    }

    fn ensure_active(&self) -> CoreResult<()> {
        Self::check_cancellation(self.cancellation.as_ref())
    }
}

type StatusCallback = Arc<dyn Fn(SyncStatus) + Send + Sync>;
type ProgressiveCallback = Arc<dyn Fn(SyncProgressiveEvent) + Send + Sync>;

/// Safe sliding-window bounded concurrency executor over borrowed async futures (zero `unsafe`,
/// zero `'static` requirement, saturates HTTP/2 connection pools cleanly).
async fn run_bounded_stream<'a, I, T, F, Fut, C>(
    items: Vec<I>,
    max_concurrent: usize,
    mut make_fut: F,
    mut on_complete: C,
) where
    F: FnMut(I) -> Fut,
    Fut: Future<Output = T> + 'a,
    C: FnMut(T),
{
    let limit = max_concurrent.max(1);
    let mut iter = items.into_iter();
    let mut in_flight: Vec<Pin<Box<Fut>>> = Vec::with_capacity(limit);

    std::future::poll_fn(|cx| loop {
        while in_flight.len() < limit {
            if let Some(item) = iter.next() {
                in_flight.push(Box::pin(make_fut(item)));
            } else {
                break;
            }
        }

        if in_flight.is_empty() {
            return Poll::Ready(());
        }

        let mut made_progress = false;
        let mut idx = 0;
        while idx < in_flight.len() {
            match in_flight[idx].as_mut().poll(cx) {
                Poll::Ready(val) => {
                    in_flight.swap_remove(idx);
                    on_complete(val);
                    made_progress = true;
                }
                Poll::Pending => {
                    idx += 1;
                }
            }
        }

        if !made_progress {
            return Poll::Pending;
        }
    })
    .await;
}

async fn run_bounded<'a, I, T, F, Fut>(items: Vec<I>, max_concurrent: usize, make_fut: F) -> Vec<T>
where
    F: FnMut(I) -> Fut,
    Fut: Future<Output = T> + 'a,
{
    let mut out = Vec::with_capacity(items.len());
    run_bounded_stream(items, max_concurrent, make_fut, |val| out.push(val)).await;
    out
}

fn concurrency_limit(transport: &dyn DriveTransport, direct_default: usize) -> usize {
    transport.concurrency_limit(direct_default)
}

/// Validates raw image bytes returned by a server-side thumbnail endpoint (`thumbnailLink`)
/// and normalizes them into a compact `<= max_pixel` JPEG for `.grid520` caching.
fn normalized_thumbnail_jpeg(raw: &[u8], max_pixel: u32) -> Option<Vec<u8>> {
    if raw.is_empty() {
        return None;
    }
    let decoded = image::load_from_memory(raw).ok()?;
    let target = max_pixel.clamp(200, 1024);
    let resized = if decoded.width() > target || decoded.height() > target {
        decoded.thumbnail(target, target)
    } else {
        decoded
    };
    let rgb = resized.to_rgb8();
    let mut out = Vec::with_capacity(24 * 1024);
    let mut encoder = JpegEncoder::new_with_quality(&mut out, 84);
    encoder.encode_image(&rgb).ok()?;
    (!out.is_empty()).then_some(out)
}

/// Asynchronous bidirectional `/.charkle/` sync engine.
pub struct DriveSyncEngine {
    db: Arc<LibraryDatabase>,
    media: MediaPipeline,
    status: Arc<RwLock<SyncStatus>>,
    active_progress_prefix: Arc<RwLock<Option<String>>>,
    silent_mode: Arc<RwLock<bool>>,
    cached_fast_path_sessions: Arc<std::sync::RwLock<HashMap<String, CachedFastPathSession>>>,
    run_guard: Arc<Mutex<()>>,
    on_status: Option<StatusCallback>,
    on_progressive: Option<ProgressiveCallback>,
}

impl DriveSyncEngine {
    pub fn new(db: Arc<LibraryDatabase>, media: MediaPipeline) -> Self {
        Self {
            db,
            media,
            status: Arc::new(RwLock::new(SyncStatus::default())),
            active_progress_prefix: Arc::new(RwLock::new(None)),
            silent_mode: Arc::new(RwLock::new(false)),
            cached_fast_path_sessions: Arc::new(std::sync::RwLock::new(HashMap::new())),
            run_guard: Arc::new(Mutex::new(())),
            on_status: None,
            on_progressive: None,
        }
    }

    pub fn with_status_callback(
        db: Arc<LibraryDatabase>,
        media: MediaPipeline,
        on_status: StatusCallback,
    ) -> Self {
        Self {
            db,
            media,
            status: Arc::new(RwLock::new(SyncStatus::default())),
            active_progress_prefix: Arc::new(RwLock::new(None)),
            silent_mode: Arc::new(RwLock::new(false)),
            cached_fast_path_sessions: Arc::new(std::sync::RwLock::new(HashMap::new())),
            run_guard: Arc::new(Mutex::new(())),
            on_status: Some(on_status),
            on_progressive: None,
        }
    }

    pub fn with_callbacks(
        db: Arc<LibraryDatabase>,
        media: MediaPipeline,
        on_status: StatusCallback,
        on_progressive: ProgressiveCallback,
    ) -> Self {
        Self {
            db,
            media,
            status: Arc::new(RwLock::new(SyncStatus::default())),
            active_progress_prefix: Arc::new(RwLock::new(None)),
            silent_mode: Arc::new(RwLock::new(false)),
            cached_fast_path_sessions: Arc::new(std::sync::RwLock::new(HashMap::new())),
            run_guard: Arc::new(Mutex::new(())),
            on_status: Some(on_status),
            on_progressive: Some(on_progressive),
        }
    }

    /// Invalidates all cached zero-change fast-path sessions (e.g. after sign-out, account
    /// switch, or sync configuration change) so the next sync re-establishes account scope.
    pub fn clear_fast_path_sessions(&self) {
        self.cached_fast_path_sessions
            .write()
            .unwrap_or_else(|e| e.into_inner())
            .clear();
    }

    fn notify_progressive_metadata(&self, has_boards: bool) {
        if let Some(ref cb) = self.on_progressive {
            cb(SyncProgressiveEvent::Metadata { has_boards });
        }
    }

    fn notify_progressive_thumbnails(&self, asset_ids: Vec<Uuid>) {
        if asset_ids.is_empty() {
            return;
        }
        if let Some(ref cb) = self.on_progressive {
            cb(SyncProgressiveEvent::Thumbnails { asset_ids });
        }
    }

    pub async fn status(&self) -> SyncStatus {
        let mut s = self.status.read().await.clone();
        if let Ok(pending) = self.db.pending_op_count() {
            s.pending_op_count = pending;
        }
        s
    }

    pub async fn restore_status(&self, persisted: SyncStatus) {
        if self.run_guard.try_lock().is_ok() {
            let mut guard = self.status.write().await;
            *guard = persisted;
        }
    }

    /// Synchronously clears any in-memory `account` that does not belong to `active_mode`
    /// when switching storage modes (e.g. `LocalOnly` -> `DirectApiWithGDirect`).
    pub fn clear_mismatched_account_if_idle(&self, active_mode: DriveTransportMode) {
        self.clear_fast_path_sessions();
        if let Ok(mut guard) = self.status.try_write() {
            if matches!(guard.phase, SyncPhase::Idle | SyncPhase::Error(_)) {
                guard.active_mode = active_mode;
                if let Some(ref account) = guard.account {
                    if !account.matches_mode(active_mode) {
                        guard.account = None;
                    }
                }
            }
        }
    }

    /// Reconciles in-memory `SyncStatus` after sync configuration or backend list changes
    /// while idle/errored, pruning removed backend statuses and clearing stale error state.
    pub fn reconcile_after_config_change_if_idle(
        &self,
        active_mode: DriveTransportMode,
        backend_statuses: Vec<SyncBackendStatus>,
        clear_error: bool,
        clear_last_synced_at: bool,
    ) {
        self.clear_fast_path_sessions();
        let mut updated_snapshot = None;
        if let Ok(mut guard) = self.status.try_write() {
            if matches!(guard.phase, SyncPhase::Idle | SyncPhase::Error(_)) {
                guard.active_mode = active_mode;
                guard.backend_statuses = backend_statuses;
                if let Some(ref account) = guard.account {
                    if !account.matches_mode(active_mode) {
                        guard.account = None;
                    }
                }
                if clear_error {
                    guard.last_error = None;
                    guard.current_detail = None;
                    if matches!(guard.phase, SyncPhase::Error(_)) {
                        guard.phase = SyncPhase::Idle;
                    }
                }
                if clear_last_synced_at {
                    guard.last_synced_at = None;
                }
                updated_snapshot = Some(guard.clone());
            }
        }
        if let Some(snapshot) = updated_snapshot {
            self.broadcast(&snapshot);
        }
    }

    pub async fn update_signed_in_account(
        &self,
        account: Option<DriveAccountInfo>,
        active_mode: DriveTransportMode,
    ) {
        self.clear_fast_path_sessions();
        let snapshot = {
            let mut s = self.status.write().await;
            s.account = account.clone();
            s.active_mode = active_mode;
            if account.is_some() {
                s.last_error = None;
                if matches!(s.phase, SyncPhase::Error(_)) {
                    s.phase = SyncPhase::Idle;
                }
            } else {
                s.last_synced_at = None;
                s.phase = SyncPhase::Idle;
            }
            s.clone()
        };
        let _ = self.db.set_state("lastSyncStatus", Some(&snapshot));
        self.broadcast(&snapshot);
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn update_backend_statuses(
        &self,
        statuses: Vec<SyncBackendStatus>,
        active_mode: Option<DriveTransportMode>,
        phase: Option<SyncPhase>,
        detail: Option<Option<String>>,
        progress: Option<Option<f64>>,
        last_error: Option<Option<String>>,
        mark_synced_now: bool,
    ) {
        let pending = self.db.pending_op_count().unwrap_or(0);
        let snapshot = {
            let mut s = self.status.write().await;
            s.backend_statuses = statuses;
            if let Some(m) = active_mode {
                s.active_mode = m;
            }
            if let Some(p) = phase {
                s.phase = p;
            }
            if let Some(d) = detail {
                s.current_detail = d;
            }
            if let Some(pr) = progress {
                s.progress_fraction = pr.map(|v| v.clamp(0.0, 1.0));
            }
            if let Some(err) = last_error {
                s.last_error = err;
            }
            if mark_synced_now {
                s.last_synced_at = Some(Utc::now());
            }
            s.pending_op_count = pending;
            s.clone()
        };
        let _ = self.db.set_state("lastSyncStatus", Some(&snapshot));
        self.broadcast(&snapshot);
    }

    pub async fn restore_last_synced_at(&self, ts: Option<DateTime<Utc>>) {
        let mut s = self.status.write().await;
        s.last_synced_at = ts;
    }

    async fn reveal_progress_if_silent(&self) {
        let mut silent = self.silent_mode.write().await;
        *silent = false;
    }

    async fn update_progress(
        &self,
        phase: Option<SyncPhase>,
        detail: Option<String>,
        progress: Option<f64>,
    ) {
        if *self.silent_mode.read().await {
            return;
        }
        let prefix = self.active_progress_prefix.read().await.clone();
        let formatted_detail = match (prefix, detail) {
            (Some(pfx), Some(msg)) if !pfx.is_empty() && !msg.is_empty() => {
                Some(format!("{pfx} {msg}"))
            }
            (_, msg) => msg,
        };
        let snapshot = {
            let mut s = self.status.write().await;
            if let Some(p) = phase {
                s.phase = p;
            }
            s.current_detail = formatted_detail;
            s.progress_fraction = progress.map(|v| v.clamp(0.0, 1.0));
            s.clone()
        };
        self.broadcast(&snapshot);
    }

    fn broadcast(&self, status: &SyncStatus) {
        if let Some(ref cb) = self.on_status {
            cb(status.clone());
        }
    }

    /// Executes one complete bidirectional sync cycle against `transport`.
    pub async fn sync(
        &self,
        transport: &dyn DriveTransport,
        config: &DriveSyncConfig,
        allow_local_folder_sync: bool,
    ) -> CoreResult<SyncReport> {
        self.sync_with_options(
            transport,
            config,
            allow_local_folder_sync,
            SyncExecutionOptions::default(),
        )
        .await
    }

    /// Executes one bidirectional sync cycle with multi-backend execution options.
    pub async fn sync_with_options(
        &self,
        transport: &dyn DriveTransport,
        config: &DriveSyncConfig,
        allow_local_folder_sync: bool,
        options: SyncExecutionOptions,
    ) -> CoreResult<SyncReport> {
        if config.mode == DriveTransportMode::LocalOnly && !allow_local_folder_sync {
            return Ok(SyncReport::default());
        }

        let _lock = if let Some(mut cancellation) = options.cancellation.clone() {
            options.ensure_active()?;
            tokio::select! {
                biased;
                _ = cancellation.wait_for(|cancelled| *cancelled) =>
                    return Err(std::io::Error::new(std::io::ErrorKind::Interrupted, "Sync stopped").into()),
                guard = self.run_guard.lock() => guard,
            }
        } else if options.wait_for_active_sync {
            self.run_guard.lock().await
        } else {
            self.run_guard.try_lock().map_err(|_| {
                CoreError::NotConfigured("当前已有同步任务正在运行，请稍候。".to_string())
            })?
        };

        *self.active_progress_prefix.write().await = options.progress_prefix.clone();
        *self.silent_mode.write().await = options.silent_until_activity;

        let result = if !options.is_primary_backend {
            self.sync_secondary_backend(transport, config, &options)
                .await
        } else {
            if !options.silent_until_activity {
                let mut s = self.status.write().await;
                s.active_mode = config.mode;
                s.last_error = None;
            }
            self.update_progress(
                Some(SyncPhase::Scanning),
                Some(format!("正在连接{}…", config.mode.localized_label())),
                Some(0.04),
            )
            .await;

            let start = Instant::now();
            match self
                .run_sync_inner(transport, config, &options, start)
                .await
            {
                Ok(mut report) => {
                    report.duration_seconds = start.elapsed().as_secs_f64();
                    let pending = self.db.pending_op_count().unwrap_or(0);
                    let final_status = {
                        let mut s = self.status.write().await;
                        s.active_mode = config.mode;
                        s.last_synced_at = Some(Utc::now());
                        s.last_error = None;
                        s.pending_op_count = pending;
                        s.phase = SyncPhase::Idle;
                        s.current_detail = None;
                        s.progress_fraction = None;
                        s.clone()
                    };
                    self.db
                        .set_state("lastSyncStatus", Some(&final_status))
                        .map(|()| {
                            self.broadcast(&final_status);
                            report
                        })
                }
                Err(err) => {
                    let msg = err.to_string();
                    if options.quiet_errors || options.ensure_active().is_err() {
                        let pending = self.db.pending_op_count().unwrap_or(0);
                        let idle_status = {
                            let mut s = self.status.write().await;
                            s.pending_op_count = pending;
                            s.phase = SyncPhase::Idle;
                            s.current_detail = None;
                            s.progress_fraction = None;
                            s.clone()
                        };
                        self.broadcast(&idle_status);
                    } else {
                        let err_status = {
                            let mut s = self.status.write().await;
                            s.phase = SyncPhase::Error(msg.clone());
                            s.last_error = Some(msg.clone());
                            s.current_detail = Some(msg);
                            s.progress_fraction = None;
                            s.clone()
                        };
                        self.broadcast(&err_status);
                    }
                    Err(err)
                }
            }
        };

        if options.ensure_active().is_err() {
            let idle_status = {
                let mut status = self.status.write().await;
                status.phase = SyncPhase::Idle;
                status.current_detail = None;
                status.progress_fraction = None;
                status.pending_op_count = self.db.pending_op_count().unwrap_or(0);
                status.clone()
            };
            self.broadcast(&idle_status);
        }
        *self.silent_mode.write().await = false;
        *self.active_progress_prefix.write().await = None;
        result
    }

    async fn run_sync_inner(
        &self,
        transport: &dyn DriveTransport,
        config: &DriveSyncConfig,
        options: &SyncExecutionOptions,
        start: Instant,
    ) -> CoreResult<SyncReport> {
        let shared_root_id = if config.mode == DriveTransportMode::DirectApiWithGDirect {
            config.resolved_shared_folder_id()
        } else {
            None
        };
        options.ensure_active()?;
        let root_path = Self::resolved_root_path(config, transport);
        let op_cursor_key = options
            .backend_id
            .map(|id| format!("backend.opCursor.{}", format_swift_uuid(&id)));
        let make_fast_path_key = || {
            format!(
                "{}:{}:{}:{}:{}",
                options
                    .backend_id
                    .map(|id| format_swift_uuid(&id))
                    .unwrap_or_else(|| "primary".to_string()),
                transport.display_name(),
                transport.fast_path_account_key().as_deref().unwrap_or(""),
                root_path,
                shared_root_id.as_deref().unwrap_or("")
            )
        };
        let fast_path_key = make_fast_path_key();
        let cached_session = self
            .cached_fast_path_sessions
            .read()
            .unwrap_or_else(|e| e.into_inner())
            .get(&fast_path_key)
            .cloned();
        let verify_inventory = cached_session
            .as_ref()
            .is_some_and(|s| s.verified_at.elapsed() >= FAST_PATH_VERIFY_INTERVAL);

        let linked_pre = if config.mode.is_cloud_backed() {
            self.unbound_cloud_linked_asset_ids(
                transport,
                cached_session.as_ref().map(|s| s.scope.as_str()),
                None,
            )?
        } else {
            Vec::new()
        };
        if linked_pre.is_empty()
            && options.allow_fast_path_no_op
            && shared_root_id.is_none()
            && transport.supports_global_change_feed_fast_path()
            && !verify_inventory
        {
            if let Some(ref cached) = cached_session {
                if let Some(no_op_report) = self
                    .try_fast_path_no_op(
                        cached,
                        &fast_path_key,
                        transport,
                        config,
                        options,
                        op_cursor_key.as_deref(),
                        start,
                    )
                    .await?
                {
                    return Ok(no_op_report);
                }
            }
        }

        self.update_progress(
            Some(SyncPhase::Scanning),
            Some(format!(
                "正在连接{}并检查目录…",
                config.mode.localized_label()
            )),
            Some(0.06),
        )
        .await;

        let (account, (layout, existing_manifest)) = tokio::try_join!(
            transport.account_info(),
            self.make_layout(transport, &root_path, shared_root_id.as_deref()),
        )?;
        options.ensure_active()?;
        {
            let mut s = self.status.write().await;
            s.account = Some(account.clone());
        }

        let scope_prefix = match options.backend_id {
            Some(bid) if bid != SyncBackendProfile::LEGACY_PRIMARY_ID => {
                format!("remote.backend.{}.", format_swift_uuid(&bid))
            }
            _ => "remote.".to_string(),
        };
        let scope = format!(
            "{scope_prefix}{}",
            format_swift_uuid(&stable_uuid(&format!(
                "{}:{}:{}",
                transport.display_name(),
                account.email,
                layout.root
            )))
        );

        let mut report = SyncReport::default();

        self.update_progress(
            Some(SyncPhase::Downloading {
                completed: 0,
                total: 0,
            }),
            Some("正在并行拉取元数据与目录结构…".to_string()),
            Some(0.12),
        )
        .await;

        // Run folder inventory crawl concurrently alongside Stage 1 (manifest + thumbnail list +
        // parallel ops pull) AND Stage 2 (newest-first 12-way thumbnail hydration) so a fresh
        // install surfaces folders, metadata, and crisp top-of-gallery thumbnails within seconds.
        let inventory_fut = self.fetch_inventory(
            &layout,
            transport,
            &scope,
            shared_root_id.is_some() || verify_inventory,
        );
        let stage12_fut = async {
            let (manifest_res, remote_thumbs_res, pulled_res) = tokio::join!(
                self.update_manifest(&layout, existing_manifest.as_ref(), &scope, transport),
                async {
                    if config.sync_thumbnails {
                        Ok(keyed_by_name(
                            &transport.list_files(&layout.thumbnails).await?,
                        ))
                    } else {
                        Ok::<HashMap<String, RemoteDriveFile>, CoreError>(HashMap::new())
                    }
                },
                self.pull_ops(&layout, transport, &scope, config.sync_embeddings, options),
            );
            manifest_res?;
            let remote_thumbnails = remote_thumbs_res?;
            let (pulled_count, changed_boards, pulled_content_assets) = pulled_res?;
            if pulled_count > 0 {
                // Immediately surface folders, tags, titles, dimensions, dominant colors, and
                // moodboards in the UI before waiting on inventory crawls or any original bytes.
                self.notify_progressive_metadata(!changed_boards.is_empty());
            }

            // Stage 2 (Thumbnail-First Fast Hydration): download missing remote thumbnails BEFORE
            // reconcile's heavy original downloads, uploads, or pinned-original fetches.
            let (prefetched_stamps, stage2_thumb_count) =
                if config.sync_thumbnails && !remote_thumbnails.is_empty() {
                    let (stamps, dl_count) = self
                        .download_missing_remote_thumbnails(
                            &remote_thumbnails,
                            None,
                            &scope,
                            transport,
                            0.22,
                            0.22,
                            None,
                            options,
                        )
                        .await?;
                    (Some(stamps), dl_count)
                } else {
                    (None, 0)
                };

            Ok::<_, CoreError>((
                remote_thumbnails,
                pulled_count,
                changed_boards,
                pulled_content_assets,
                prefetched_stamps,
                stage2_thumb_count,
            ))
        };

        let (inventory_res, stage12_res) = tokio::join!(inventory_fut, stage12_fut);
        options.ensure_active()?;
        let inventory = inventory_res?;
        let (
            remote_thumbnails,
            pulled_count,
            mut changed_boards,
            pulled_content_assets,
            prefetched_stamps,
            stage2_thumb_count,
        ) = stage12_res?;

        report.downloaded_ops += pulled_count;
        report.downloaded_thumbnails += stage2_thumb_count;

        let cursor_seq: i64 = if options.defer_op_pruning {
            op_cursor_key
                .as_deref()
                .and_then(|k| self.db.state::<i64>(k).ok().flatten())
                .unwrap_or(0)
        } else {
            0
        };
        let pending = if options.defer_op_pruning {
            self.db
                .pending_ops_after::<SyncOperation>(cursor_seq, 10_000)?
        } else {
            self.db.pending_ops::<SyncOperation>(10_000)?
        };
        {
            let mut s = self.status.write().await;
            s.pending_op_count = pending.len();
        }

        self.update_progress(
            Some(SyncPhase::Merging),
            Some("正在比对云端与本地目录…".to_string()),
            Some(0.46),
        )
        .await;

        let conflict_checkpoint_key = format!("{scope}.capturedConflicts");
        let captured_conflicts: BTreeMap<String, RemoteDriveFile> =
            self.db.state(&conflict_checkpoint_key)?.unwrap_or_default();

        let reconciled = self
            .reconcile(
                &inventory,
                &layout,
                transport,
                config,
                &scope,
                &pending,
                &pulled_content_assets,
                cursor_seq,
                &captured_conflicts,
                &conflict_checkpoint_key,
                &remote_thumbnails,
            )
            .await?;

        report.discovered_remote_assets = reconciled.discovered;
        report.discovered_asset_ids = reconciled.discovered_ids;
        report.reconciled_renames = reconciled.renames;
        report.content_conflicts = reconciled.conflicts;

        let mut saved_files = inventory.current.files.clone();
        for id in &reconciled.removed_file_ids {
            saved_files.remove(id);
        }
        let mut deferred_vec: Vec<String> = reconciled.deferred_file_ids.iter().cloned().collect();
        deferred_vec.sort();
        let inv_key = format!("{scope}.inventory");
        let mut saved_state = SavedInventory {
            files: saved_files.clone(),
            start_page_token: inventory.current.start_page_token.clone(),
            deferred_file_ids: Some(deferred_vec.clone()),
        };
        let inventory_unchanged = inventory.previous_start_page_token.as_deref()
            == Some(inventory.current.start_page_token.as_str())
            && saved_files == inventory.previous
            && reconciled.deferred_file_ids == inventory.previous_deferred_file_ids
            && inventory.current.deferred_file_ids.is_some();
        if !inventory_unchanged
            || !captured_conflicts.is_empty()
            || !report.content_conflicts.is_empty()
        {
            self.db.commit_inventory_and_clear_conflicts_tx(
                &inv_key,
                &saved_state,
                &conflict_checkpoint_key,
            )?;
        }

        // Re-evaluate readable linked assets against the active `(transport, scope, inventory)`
        // after reconcile so switching accounts or root folders on the same protocol uploads them.
        let linked = if config.mode.is_cloud_backed() {
            self.unbound_cloud_linked_asset_ids(transport, Some(&scope), Some(&saved_files))?
        } else {
            Vec::new()
        };

        options.ensure_active()?;
        let superseded_key = format!("{scope}.supersededRemotes");
        let mut unprojected_content_assets = HashSet::new();
        if !pending.is_empty() || !linked.is_empty() {
            self.reveal_progress_if_silent().await;
            self.update_progress(
                Some(SyncPhase::Uploading {
                    completed: 0,
                    total: pending.len(),
                }),
                Some("准备上传本地新增与变更…".to_string()),
                Some(0.68),
            )
            .await;

            let ops_only: Vec<SyncOperation> = pending.iter().map(|(_, op)| op.clone()).collect();
            let outcome = self
                .upload_physical(
                    &ops_only,
                    &layout,
                    transport,
                    &scope,
                    options,
                    config.mode.is_cloud_backed().then_some(linked),
                )
                .await?;
            unprojected_content_assets = outcome.unprojected_content_assets;
            if !outcome.superseded_remote_files.is_empty() {
                let mut existing_superseded: Vec<SupersededRemoteFile> =
                    self.db.state(&superseded_key)?.unwrap_or_default();
                let mut seen: HashSet<String> = existing_superseded
                    .iter()
                    .map(|s| s.file_id.clone())
                    .collect();
                for item in outcome.superseded_remote_files {
                    if seen.insert(item.file_id.clone()) {
                        existing_superseded.push(item);
                    }
                }
                self.db
                    .set_state(&superseded_key, Some(&existing_superseded))?;
            }
            if !outcome.removed_files.is_empty()
                || !outcome.removed_folders.is_empty()
                || !outcome.renamed_prefixes.is_empty()
                || !outcome.moved_files.is_empty()
            {
                for id in &outcome.removed_files {
                    saved_files.remove(id);
                }
                for id in &outcome.removed_folders {
                    saved_files.remove(id);
                }
                if !outcome.renamed_prefixes.is_empty() {
                    saved_files = apply_renamed_prefixes(&outcome.renamed_prefixes, saved_files);
                }
                for (old_id, file) in outcome.moved_files {
                    saved_files.remove(&old_id);
                    saved_files.insert(file.id.clone(), file);
                }
                saved_state = SavedInventory {
                    files: saved_files,
                    start_page_token: inventory.current.start_page_token.clone(),
                    deferred_file_ids: Some(deferred_vec),
                };
                self.db.set_state(&inv_key, Some(&saved_state))?;
            }
        }

        // `upload_physical` skips every `project_location == Some(false)` operation (such as
        // reconcile metadata/location updates, Drive identity bindings, and AI/OCR/EXIF
        // enrichment), and `Board` / `DeleteBoard` / `Vector` ops never require `upload_physical`
        // projection (`write_boards` runs after `push_ops` using `changed_boards`). Only
        // projecting `Asset` / `Folder` mutations (`project_location != Some(false)`) and
        // physical deletes (`DeleteAsset` / `DeleteFolder`) must stop past `cutoff` so their
        // files/folders are projected first on the follow-up sync pass before
        // `acknowledge_ops(end_seq)` prunes `sync_ops <= end_seq`.
        // Additionally, never publish or acknowledge any content op whose physical replacement
        // could not be projected (e.g. missing original or bytes drifted before upload).
        let ready = if options.defer_op_pruning {
            self.db
                .pending_ops_after::<SyncOperation>(cursor_seq, 10_000)?
        } else {
            self.db.pending_ops::<SyncOperation>(10_000)?
        };
        let ready_truncated = ready.len() >= 10_000;
        let cutoff = pending.last().map(|(seq, _)| *seq).unwrap_or(0);
        let blocked_content_seq: Option<i64> = if unprojected_content_assets.is_empty() {
            None
        } else {
            pending.iter().find_map(|(seq, op)| {
                if op.project_location != Some(false) {
                    if let SyncOperationChange::Asset(delta) = &op.change {
                        if (delta.touches_content() || delta.touches_location())
                            && unprojected_content_assets.contains(&delta.id)
                        {
                            return Some(*seq);
                        }
                    }
                }
                None
            })
        };
        let effective_cutoff = match blocked_content_seq {
            Some(seq) => seq.saturating_sub(1).min(cutoff),
            None => cutoff,
        };
        let mut publishable = Vec::new();
        for row in ready {
            if blocked_content_seq.is_some_and(|b| row.0 >= b) {
                break;
            }
            if row.0 > effective_cutoff {
                let is_safe_without_physical_projection = match &row.1.change {
                    SyncOperationChange::Asset(_) | SyncOperationChange::Folder(_) => {
                        row.1.project_location == Some(false)
                    }
                    SyncOperationChange::Board(_)
                    | SyncOperationChange::DeleteBoard(_)
                    | SyncOperationChange::Vector { .. } => true,
                    SyncOperationChange::DeleteAsset { .. }
                    | SyncOperationChange::DeleteFolder { .. } => false,
                };
                if !is_safe_without_physical_projection {
                    break;
                }
            }
            match &row.1.change {
                SyncOperationChange::Board(delta) => {
                    changed_boards.insert(delta.id);
                }
                SyncOperationChange::DeleteBoard(id) => {
                    changed_boards.insert(*id);
                }
                _ => {}
            }
            publishable.push(row);
        }

        options.ensure_active()?;
        let mut published_max_seq: Option<i64> = None;
        if !publishable.is_empty() {
            self.reveal_progress_if_silent().await;
            self.update_progress(
                Some(SyncPhase::Uploading {
                    completed: 0,
                    total: publishable.len(),
                }),
                Some("正在上传同步日志…".to_string()),
                Some(0.82),
            )
            .await;

            report.uploaded_ops = self
                .push_ops(
                    &publishable,
                    transport,
                    &layout,
                    config.sync_embeddings,
                    options,
                    op_cursor_key.as_deref(),
                )
                .await?;
            published_max_seq = publishable.last().map(|(seq, _)| *seq);

            let (pulled_after, boards_after, _) = self
                .pull_ops(&layout, transport, &scope, config.sync_embeddings, options)
                .await?;
            report.downloaded_ops += pulled_after;
            changed_boards.extend(boards_after);
        } else if options.defer_op_pruning && effective_cutoff > cursor_seq {
            if let Some(ref key) = op_cursor_key {
                // Only advance to `effective_cutoff` (the snapshot upper bound actually projected
                // this cycle), NEVER past unprojected content ops or concurrent local edits.
                let _ = self.db.set_state(key, Some(&effective_cutoff));
            }
        }

        // Only after the replacement's `driveFileID = id2` binding op (`required_op_seq`) has
        // actually been published via `push_ops` (and not truncated by a concurrent projecting op
        // or 10_000-op page boundary), clean up superseded old remote objects (`id1`).
        if let Some(superseded) = self
            .db
            .state::<Vec<SupersededRemoteFile>>(&superseded_key)?
        {
            if !superseded.is_empty() {
                let earliest_unacked_seq = if options.defer_op_pruning {
                    None
                } else {
                    self.db
                        .pending_ops::<SyncOperation>(1)?
                        .first()
                        .map(|(seq, _)| *seq)
                };
                let persisted_cursor_seq = if options.defer_op_pruning {
                    op_cursor_key
                        .as_deref()
                        .and_then(|k| self.db.state::<i64>(k).ok().flatten())
                        .unwrap_or(0)
                } else {
                    0
                };
                let binding_is_published = |required_seq: i64| -> bool {
                    if required_seq <= 0 {
                        return blocked_content_seq.is_none() && !ready_truncated;
                    }
                    if options.defer_op_pruning {
                        published_max_seq.unwrap_or(persisted_cursor_seq) >= required_seq
                    } else {
                        earliest_unacked_seq.is_none_or(|earliest| earliest > required_seq)
                            && (!ready_truncated
                                || published_max_seq.is_some_and(|max| max >= required_seq))
                    }
                };
                let mut remaining = Vec::new();
                for old in superseded {
                    if !transport.accepts_remote_id(&old.file_id) {
                        continue;
                    }
                    if !binding_is_published(old.required_op_seq) {
                        remaining.push(old);
                        continue;
                    }
                    // Never trash a remote object that is currently bound to any live local asset.
                    if self.db.asset_by_drive_id(&old.file_id)?.is_some() {
                        continue;
                    }
                    let cleaned = match old.precondition {
                        Some(ref pre) => transport
                            .trash_file_if_matches(&old.file_id, pre)
                            .await
                            .is_ok(),
                        None => Self::trash_if_present(&old.file_id, transport)
                            .await
                            .is_ok(),
                    };
                    if !cleaned {
                        remaining.push(old);
                    }
                }
                if remaining.is_empty() {
                    let _ = self
                        .db
                        .set_state::<Vec<SupersededRemoteFile>>(&superseded_key, None);
                } else {
                    let _ = self.db.set_state(&superseded_key, Some(&remaining));
                }
            }
        }

        options.ensure_active()?;
        self.update_progress(
            Some(SyncPhase::Merging),
            Some("正在同步情绪板与缩略图…".to_string()),
            Some(0.88),
        )
        .await;

        self.write_boards(&layout, transport, &scope, &changed_boards, options)
            .await?;

        if config.sync_thumbnails {
            self.upload_dirty_thumbnails(
                &layout,
                transport,
                Some(&remote_thumbnails),
                options,
                false,
            )
            .await?;
            let (_, straggler_count) = self
                .download_missing_remote_thumbnails(
                    &remote_thumbnails,
                    None,
                    &scope,
                    transport,
                    0.91,
                    0.03,
                    prefetched_stamps,
                    options,
                )
                .await?;
            report.downloaded_thumbnails += straggler_count;
        }

        if report.discovered_remote_assets > 0
            || report.reconciled_renames > 0
            || !changed_boards.is_empty()
        {
            self.notify_progressive_metadata(!changed_boards.is_empty());
        }

        // Cross-platform safety: vectors already propagate losslessly via `ops/*.jsonl`.
        // Do NOT overwrite macOS binary-plist `.charkle/embeddings/shard-*.bin` with JSON;
        // clear local Windows projection markers once ops have been published.
        if config.sync_embeddings && !options.defer_projection_clearing {
            let dirty_emb: BTreeMap<String, String> =
                self.db.state("projection.embeddings")?.unwrap_or_default();
            if !dirty_emb.is_empty() {
                let pairs: Vec<(String, String)> = dirty_emb.into_iter().collect();
                self.db.clear_projections("embeddings", &pairs)?;
            }
        }

        options.ensure_active()?;
        self.fetch_pinned_originals(transport, options).await?;

        self.media.cleanup_deleted_media(&self.db)?;

        if transport.supports_global_change_feed_fast_path() && shared_root_id.is_none() {
            let verified_at = if verify_inventory || cached_session.is_none() {
                Instant::now()
            } else {
                cached_session
                    .as_ref()
                    .map(|c| c.verified_at)
                    .unwrap_or_else(Instant::now)
            };
            let final_fast_path_key = make_fast_path_key();
            self.cached_fast_path_sessions
                .write()
                .unwrap_or_else(|e| e.into_inner())
                .insert(
                    final_fast_path_key,
                    CachedFastPathSession {
                        account,
                        layout,
                        scope,
                        verified_at,
                    },
                );
        }

        report.updated_boards = changed_boards.len();
        Ok(report)
    }

    pub fn active_scope_state_key(backend_id: Uuid) -> String {
        format!("backend.activeScope.{}", format_swift_uuid(&backend_id))
    }

    pub fn scoped_op_cursor_key(scope: &str) -> String {
        format!("backend.opCursor.{scope}")
    }

    pub fn scoped_remote_assets_key(scope: &str) -> String {
        format!("backend.remoteAssets.{scope}")
    }

    pub fn scoped_remote_folders_key(scope: &str) -> String {
        format!("backend.remoteFolders.{scope}")
    }

    pub fn scoped_initialized_key(scope: &str) -> String {
        format!("backend.initialized.{scope}")
    }

    /// Resolves the active `remoteAssets` state key for a secondary backend (preferring its
    /// scope-isolated map and falling back to the legacy unscoped key only before scope migration).
    pub fn active_secondary_remote_assets_key(db: &LibraryDatabase, backend_id: Uuid) -> String {
        if let Ok(Some(scope)) = db.state::<String>(&Self::active_scope_state_key(backend_id)) {
            if !scope.is_empty() {
                return Self::scoped_remote_assets_key(&scope);
            }
        }
        format!("backend.remoteAssets.{}", format_swift_uuid(&backend_id))
    }

    /// Resolves the active `opCursor` state key for a backend profile.
    pub fn active_backend_op_cursor_key(
        db: &LibraryDatabase,
        profile: &SyncBackendProfile,
    ) -> String {
        if !profile.is_primary {
            if let Ok(Some(scope)) = db.state::<String>(&Self::active_scope_state_key(profile.id)) {
                if !scope.is_empty() {
                    return Self::scoped_op_cursor_key(&scope);
                }
            }
        }
        format!("backend.opCursor.{}", format_swift_uuid(&profile.id))
    }

    fn is_remote_id_within_target_root(
        id: &str,
        layout_root: &str,
        transport: &dyn DriveTransport,
    ) -> bool {
        if !transport.accepts_remote_id(id) {
            return false;
        }
        if id.split('/').any(|seg| seg == "..") {
            return false;
        }
        if transport.is_path_based_transport() {
            if layout_root == ICLOUD_PATH_ID_PREFIX {
                return id.starts_with(ICLOUD_PATH_ID_PREFIX)
                    && id.len() > ICLOUD_PATH_ID_PREFIX.len();
            }
            if transport.uses_mounted_path_ids() {
                let norm_root = layout_root
                    .strip_prefix(MOUNTED_PATH_ID_PREFIX)
                    .unwrap_or(layout_root)
                    .trim_matches('/');
                let norm_id = id
                    .strip_prefix(MOUNTED_PATH_ID_PREFIX)
                    .unwrap_or(id)
                    .trim_matches('/');
                if norm_root.is_empty() || norm_root == crate::sync::DRIVE_ROOT_ID {
                    return !norm_id.is_empty();
                }
                return norm_id.starts_with(&format!("{norm_root}/"));
            }
            let trimmed_root = layout_root.trim_end_matches('/');
            if trimmed_root.is_empty() {
                return id.starts_with('/') && id.len() > 1;
            }
            return id.starts_with(&format!("{trimmed_root}/"));
        }
        true
    }

    /// Non-clobbering bidirectional mirror sync for simultaneously connected secondary backends
    /// (e.g. iCloud Drive or WebDAV running alongside primary Google Drive).
    /// Keeps its own scope-isolated remote folder/asset maps and op cursor so primary `driveFileID`
    /// bindings are never overwritten, retargeting A -> B never touches old root A, candidate claiming
    /// & deletion require verified content hashes, and fresh replicas bootstrap full metadata.
    async fn sync_secondary_backend(
        &self,
        transport: &dyn DriveTransport,
        config: &DriveSyncConfig,
        options: &SyncExecutionOptions,
    ) -> CoreResult<SyncReport> {
        let backend_id = options.backend_id.unwrap_or_else(Uuid::new_v4);
        let backend_id_str = format_swift_uuid(&backend_id);
        let start = Instant::now();
        let active_scope_key = Self::active_scope_state_key(backend_id);
        let legacy_op_cursor_key = format!("backend.opCursor.{backend_id_str}");
        let legacy_remote_assets_key = format!("backend.remoteAssets.{backend_id_str}");
        let legacy_remote_folders_key = format!("backend.remoteFolders.{backend_id_str}");

        self.update_progress(
            Some(SyncPhase::Scanning),
            Some(format!("正在连接{}…", config.mode.localized_label())),
            Some(0.08),
        )
        .await;

        let shared_root_id = if config.mode == DriveTransportMode::DirectApiWithGDirect {
            config.resolved_shared_folder_id()
        } else {
            None
        };
        options.ensure_active()?;
        let root_path = Self::resolved_root_path(config, transport);

        let (account, (layout, existing_manifest)) = tokio::try_join!(
            transport.account_info(),
            self.make_layout(transport, &root_path, shared_root_id.as_deref()),
        )?;
        options.ensure_active()?;
        let scope = format!(
            "remote.backend.{backend_id_str}.{}",
            format_swift_uuid(&stable_uuid(&format!(
                "{}:{}:{}",
                transport.display_name(),
                account.email,
                layout.root
            )))
        );
        let op_cursor_key = Self::scoped_op_cursor_key(&scope);
        let remote_assets_key = Self::scoped_remote_assets_key(&scope);
        let remote_folders_key = Self::scoped_remote_folders_key(&scope);
        let initialized_key = Self::scoped_initialized_key(&scope);
        let previous_active_scope: Option<String> = self.db.state(&active_scope_key)?;

        let mut report = SyncReport::default();
        self.update_manifest(&layout, existing_manifest.as_ref(), &scope, transport)
            .await?;

        // 1. Pull remote metadata ops & missing thumbnails from this secondary backend
        self.update_progress(
            Some(SyncPhase::Downloading {
                completed: 0,
                total: 0,
            }),
            Some("拉取增量元数据与缩略图…".to_string()),
            Some(0.20),
        )
        .await;
        let (pulled_count, mut changed_boards, _) = self
            .pull_ops(&layout, transport, &scope, config.sync_embeddings, options)
            .await?;
        report.downloaded_ops += pulled_count;
        if pulled_count > 0 {
            self.notify_progressive_metadata(!changed_boards.is_empty());
        }

        let remote_thumbnails: HashMap<String, RemoteDriveFile> = if config.sync_thumbnails {
            keyed_by_name(&transport.list_files(&layout.thumbnails).await?)
        } else {
            HashMap::new()
        };
        let prefetched_stamps = if config.sync_thumbnails && !remote_thumbnails.is_empty() {
            let (stamps, dl_count) = self
                .download_missing_remote_thumbnails(
                    &remote_thumbnails,
                    None,
                    &scope,
                    transport,
                    0.25,
                    0.15,
                    None,
                    options,
                )
                .await?;
            report.downloaded_thumbnails += dl_count;
            Some(stamps)
        } else {
            None
        };

        // 2. Load scope-isolated secondary remote folder & asset maps; absorb legacy unscoped maps
        // ONLY when upgrading the exact same target root (NEVER across a root switch A -> B).
        let mut remote_folders: HashMap<String, String> =
            self.db.state(&remote_folders_key)?.unwrap_or_default();
        let mut remote_assets: HashMap<String, SecondaryAssetBinding> =
            self.db.state(&remote_assets_key)?.unwrap_or_default();
        let same_or_first_scope = previous_active_scope.is_none()
            || previous_active_scope.as_deref() == Some(scope.as_str());
        let mut absorbed_legacy = false;
        if same_or_first_scope {
            if let Ok(Some(legacy_folders)) = self
                .db
                .state::<HashMap<String, String>>(&legacy_remote_folders_key)
            {
                for (folder_id_str, remote_folder_id) in legacy_folders {
                    if Self::is_remote_id_within_target_root(
                        &remote_folder_id,
                        &layout.root,
                        transport,
                    ) {
                        remote_folders.insert(folder_id_str, remote_folder_id);
                        absorbed_legacy = true;
                    }
                }
                let _ = self
                    .db
                    .set_state::<HashMap<String, String>>(&legacy_remote_folders_key, None);
            }
            if let Ok(Some(legacy_assets)) = self
                .db
                .state::<HashMap<String, SecondaryAssetBinding>>(&legacy_remote_assets_key)
            {
                for (asset_id_str, binding) in legacy_assets {
                    if Self::is_remote_id_within_target_root(&binding.id, &layout.root, transport) {
                        remote_assets.insert(asset_id_str, binding);
                        absorbed_legacy = true;
                    }
                }
                let _ = self.db.set_state::<HashMap<String, SecondaryAssetBinding>>(
                    &legacy_remote_assets_key,
                    None,
                );
            }
        }
        remote_folders
            .retain(|_, rid| Self::is_remote_id_within_target_root(rid, &layout.root, transport));
        remote_assets.retain(|_, binding| {
            Self::is_remote_id_within_target_root(&binding.id, &layout.root, transport)
        });
        self.db.set_state(&active_scope_key, Some(&scope))?;

        let all_folders = self.db.fetch_folders()?;
        let folders_by_id: HashMap<Uuid, FolderRecord> =
            all_folders.iter().cloned().map(|f| (f.id, f)).collect();
        let existing_asset_ids = self.db.existing_asset_ids()?;
        let mut cursor_seq: i64 = self.db.state(&op_cursor_key)?.unwrap_or(0);
        if cursor_seq == 0 && same_or_first_scope && absorbed_legacy {
            if let Ok(Some(legacy_cursor)) = self.db.state::<i64>(&legacy_op_cursor_key) {
                if legacy_cursor > 0 {
                    cursor_seq = legacy_cursor;
                    let _ = self.db.set_state(&op_cursor_key, Some(&cursor_seq));
                    let _ = self.db.set_state::<i64>(&legacy_op_cursor_key, None);
                }
            }
        }
        let is_scope_initialized: bool = self.db.state(&initialized_key)?.unwrap_or(false);
        let pending_after_cursor = self
            .db
            .pending_ops_after::<SyncOperation>(cursor_seq, 10_000)?;
        let mut changed_folders: HashSet<Uuid> = HashSet::new();
        let mut changed_content: HashSet<Uuid> = HashSet::new();
        for (_, op) in &pending_after_cursor {
            if op.project_location == Some(false) {
                continue;
            }
            match &op.change {
                SyncOperationChange::Folder(f) => {
                    changed_folders.insert(f.id);
                }
                SyncOperationChange::Asset(delta) if delta.touches_content() => {
                    changed_content.insert(delta.id);
                }
                _ => {}
            }
        }

        // 2a. Propagate permanent asset deletions to this secondary backend ONLY when:
        // (1) local asset has a permanent delete tombstone, (2) remote ID is within active target root,
        // and (3) remote file's current SHA-256 matches the verified content hash or deleted fingerprint.
        options.ensure_active()?;
        let mut stale_asset_keys: Vec<(String, SecondaryAssetBinding)> = Vec::new();
        for (asset_id_str, binding) in &remote_assets {
            let still_exists = Uuid::parse_str(asset_id_str)
                .ok()
                .is_some_and(|uid| existing_asset_ids.contains(&uid));
            if !still_exists {
                stale_asset_keys.push((asset_id_str.clone(), binding.clone()));
            }
        }
        if !stale_asset_keys.is_empty() {
            let fingerprints = self
                .db
                .states_with_prefix::<DeletedAssetFingerprint>("deleted.content.")
                .unwrap_or_default();
            let mut hashes_by_asset: HashMap<Uuid, DeletedAssetFingerprint> = HashMap::new();
            for (_, fp) in fingerprints {
                hashes_by_asset
                    .entry(fp.asset_id)
                    .and_modify(|existing| {
                        if fp.deleted_at > existing.deleted_at {
                            *existing = fp.clone();
                        }
                    })
                    .or_insert(fp);
            }
            for (key, binding) in &stale_asset_keys {
                options.ensure_active()?;
                if let Ok(uid) = Uuid::parse_str(key) {
                    let is_tombstoned = self.db.is_tombstoned("asset", uid)?;
                    let expected_hash = binding
                        .content_hash
                        .as_deref()
                        .or_else(|| hashes_by_asset.get(&uid).map(|fp| fp.sha256.as_str()));
                    if is_tombstoned
                        && Self::is_remote_id_within_target_root(
                            &binding.id,
                            &layout.root,
                            transport,
                        )
                    {
                        if let Some(expected_sha256) = expected_hash {
                            let pre_meta = transport
                                .fetch_file_metadata(&binding.id, None)
                                .await
                                .ok()
                                .flatten();
                            match self
                                .remote_file_matches_sha256(&binding.id, expected_sha256, transport)
                                .await
                            {
                                Ok(true) => {
                                    let precondition = RemoteDeletePrecondition {
                                        parent_id: pre_meta
                                            .as_ref()
                                            .and_then(|f| f.parents.first().cloned()),
                                        expected_sha256: Some(expected_sha256.to_string()),
                                        expected_md5: hashes_by_asset
                                            .get(&uid)
                                            .and_then(|fp| fp.md5.clone())
                                            .or_else(|| {
                                                pre_meta
                                                    .as_ref()
                                                    .and_then(|f| f.md5_checksum.clone())
                                            }),
                                        expected_size: pre_meta.as_ref().and_then(|f| f.size),
                                        expected_modified_time: pre_meta
                                            .as_ref()
                                            .and_then(|f| f.modified_time),
                                    };
                                    let _ = transport
                                        .trash_file_if_matches(&binding.id, &precondition)
                                        .await?;
                                }
                                Ok(false) => {
                                    // Content was replaced externally or legacy binding pointed to wrong file — preserve!
                                }
                                Err(CoreError::NotFound(_)) => {}
                                Err(CoreError::Http {
                                    status_code: 404, ..
                                }) => {}
                                Err(err) => return Err(err),
                            }
                        }
                    }
                }
                remote_assets.remove(key);
            }
        }

        // 2b. Propagate deleted folders to this secondary backend (deepest-first, strictly within active root & only when empty)
        let mut stale_folder_keys: Vec<(String, String)> = Vec::new();
        for (folder_id_str, remote_folder_id) in &remote_folders {
            let still_exists = Uuid::parse_str(folder_id_str)
                .ok()
                .is_some_and(|uid| folders_by_id.contains_key(&uid));
            if !still_exists {
                stale_folder_keys.push((folder_id_str.clone(), remote_folder_id.clone()));
            }
        }
        if !stale_folder_keys.is_empty() {
            let compatible_folder_ids: Vec<String> = stale_folder_keys
                .iter()
                .map(|(_, rid)| rid.clone())
                .filter(|rid| Self::is_remote_id_within_target_root(rid, &layout.root, transport))
                .collect();
            let empty_inv = BTreeMap::new();
            let _ = Self::trash_empty_folders_deepest_first(
                &compatible_folder_ids,
                &empty_inv,
                transport,
            )
            .await?;
            for (key, _) in stale_folder_keys {
                options.ensure_active()?;
                remote_folders.remove(&key);
            }
        }

        // 2c. Mirror active folder hierarchy & locally cached active assets onto this secondary
        // backend without clobbering primary `drive_file_id` (requiring verified content hash match
        // before claiming any pre-existing remote candidate).
        let mut bound_remote_ids: HashSet<String> =
            remote_assets.values().map(|b| b.id.clone()).collect();
        let mut unprojected_content_assets: HashSet<Uuid> = HashSet::new();
        let mut superseded_secondary_files: Vec<(String, RemoteDeletePrecondition)> = Vec::new();
        let mirror_result: CoreResult<()> = async {
            options.ensure_active()?;
            self.update_progress(
                Some(SyncPhase::Uploading {
                    completed: 0,
                    total: all_folders.len(),
                }),
                Some("同步目录结构…".to_string()),
                Some(0.45),
            )
            .await;
            for folder in &all_folders {
                options.ensure_active()?;
                let _ = self
                    .ensure_secondary_folder(
                        folder.id,
                        &folders_by_id,
                        &layout.root,
                        transport,
                        &mut remote_folders,
                        &mut remote_assets,
                        &mut changed_folders,
                        &mut HashSet::new(),
                    )
                    .await?;
            }

            // 3. Mirror locally cached active assets without clobbering primary `drive_file_id`
            let active_assets = self.db.fetch_assets(
                &FilterCriteria {
                    include_trashed: false,
                    ..FilterCriteria::default()
                },
                None,
            )?;
            let active_by_id: HashMap<Uuid, AssetRecord> =
                active_assets.iter().cloned().map(|a| (a.id, a)).collect();
            let mut parent_listing_cache: HashMap<String, Vec<RemoteDriveFile>> = HashMap::new();
            let mut unmapped_cached: Vec<AssetRecord> = Vec::new();
            for a in active_assets {
                let needs_mirror = remote_assets
                    .get(&format_swift_uuid(&a.id))
                    .and_then(|b| b.content_hash.as_ref())
                    .is_none()
                    || changed_content.contains(&a.id);
                let eligible = config.mode.is_cloud_backed()
                    || a.linked_original_path.is_none()
                    || self.media.stored_original(&a).is_some();
                if !needs_mirror || !eligible {
                    continue;
                }
                if self.media.cached_original(&a).is_some() {
                    unmapped_cached.push(a);
                } else if changed_content.contains(&a.id)
                    && remote_assets
                        .get(&format_swift_uuid(&a.id))
                        .and_then(|b| b.content_hash.as_deref())
                        != Some(a.content_hash.as_str())
                {
                    unprojected_content_assets.insert(a.id);
                }
            }
            if !unmapped_cached.is_empty() {
                self.reveal_progress_if_silent().await;
                let total = unmapped_cached.len();
                let mut uploads_since_checkpoint = 0usize;
                for (index, asset) in unmapped_cached.into_iter().enumerate() {
                    options.ensure_active()?;
                    let Some(local_path) = self.media.cached_original(&asset) else {
                        if changed_content.contains(&asset.id) {
                            unprojected_content_assets.insert(asset.id);
                        }
                        continue;
                    };
                    let target_parent_id = match asset.folder_id {
                        Some(fid) => {
                            self.ensure_secondary_folder(
                                fid,
                                &folders_by_id,
                                &layout.root,
                                transport,
                                &mut remote_folders,
                                &mut remote_assets,
                                &mut changed_folders,
                                &mut HashSet::new(),
                            )
                            .await?
                        }
                        None => layout.inbox.clone(),
                    };
                    let existing_files = match parent_listing_cache.get(&target_parent_id) {
                        Some(cached) => cached.clone(),
                        None => {
                            let listed = transport
                                .list_files(&target_parent_id)
                                .await
                                .unwrap_or_default();
                            parent_listing_cache.insert(target_parent_id.clone(), listed.clone());
                            listed
                        }
                    };

                    let safe_name = if transport.is_path_based_transport() {
                        sanitize_windows_filename(&asset.file_name)
                    } else {
                        asset.file_name.clone()
                    };
                    let asset_id_str = format_swift_uuid(&asset.id);
                    let short_id = asset_id_str[..8].to_lowercase();
                    let snapshot = self.snapshot_file_for_upload(&local_path)?;
                    let local_digests = &snapshot.digests;
                    // Never publish/acknowledge a queued content op whose local file already
                    // drifted before projection: hold the secondary op cursor until refreshed.
                    if changed_content.contains(&asset.id)
                        && local_digests.sha256 != asset.content_hash
                    {
                        unprojected_content_assets.insert(asset.id);
                        continue;
                    }

                    // If an existing binding exists (either a legacy hashless binding or a
                    // verified binding awaiting a content replacement), check its actual remote
                    // SHA-256 first before claiming or replacing via staged verification!
                    if let Some(existing_binding) = remote_assets.get(&asset_id_str).cloned() {
                        if existing_binding.content_hash.as_deref()
                            == Some(local_digests.sha256.as_str())
                        {
                            continue;
                        }
                        if let Some(remote_entry) =
                            existing_files.iter().find(|f| f.id == existing_binding.id)
                        {
                            match self
                                .remote_file_sha256(&existing_binding.id, transport)
                                .await
                            {
                                Ok(remote_sha256) if remote_sha256 == local_digests.sha256 => {
                                    remote_assets.insert(
                                        asset_id_str,
                                        SecondaryAssetBinding {
                                            id: existing_binding.id,
                                            content_hash: Some(local_digests.sha256.clone()),
                                        },
                                    );
                                    continue;
                                }
                                Ok(remote_sha256)
                                    if existing_binding.content_hash.as_deref()
                                        == Some(remote_sha256.as_str()) =>
                                {
                                    let (uploaded, superseded) = self
                                        .replace_original(
                                            &asset,
                                            &snapshot,
                                            remote_entry,
                                            &target_parent_id,
                                            transport,
                                        )
                                        .await?;
                                    bound_remote_ids.remove(&existing_binding.id);
                                    bound_remote_ids.insert(uploaded.id.clone());
                                    remote_assets.insert(
                                        asset_id_str,
                                        SecondaryAssetBinding {
                                            id: uploaded.id,
                                            content_hash: Some(local_digests.sha256.clone()),
                                        },
                                    );
                                    self.db
                                        .set_state(&remote_assets_key, Some(&remote_assets))?;
                                    if let Some(old) = superseded {
                                        if transport.accepts_remote_id(&old.id) {
                                            superseded_secondary_files.push((
                                                old.id,
                                                RemoteDeletePrecondition {
                                                    parent_id: old.parents.first().cloned(),
                                                    expected_sha256: Some(remote_sha256),
                                                    expected_md5: old.md5_checksum.clone(),
                                                    expected_size: old.size,
                                                    expected_modified_time: old.modified_time,
                                                },
                                            ));
                                        }
                                    }
                                    parent_listing_cache.remove(&target_parent_id);
                                    continue;
                                }
                                Ok(_)
                                | Err(CoreError::NotFound(_))
                                | Err(CoreError::Http {
                                    status_code: 404, ..
                                }) => {
                                    bound_remote_ids.remove(&existing_binding.id);
                                    remote_assets.remove(&asset_id_str);
                                }
                                Err(err) => return Err(err),
                            }
                        } else {
                            bound_remote_ids.remove(&existing_binding.id);
                            remote_assets.remove(&asset_id_str);
                        }
                    }

                    // Narrow candidate files by exact name or canonical short-ID suffixed name,
                    // then REQUIRE exact content digest verification (MD5 or SHA-256) before claiming!
                    let mut single_taken = HashSet::new();
                    single_taken.insert(safe_name.to_lowercase());
                    let alternative =
                        next_available_file_name(&safe_name, &short_id, &single_taken, 1);

                    let mut verified_match: Option<RemoteDriveFile> = None;
                    for candidate in &existing_files {
                        if candidate.is_folder() || bound_remote_ids.contains(&candidate.id) {
                            continue;
                        }
                        if !candidate.name.eq_ignore_ascii_case(&safe_name)
                            && !candidate.name.eq_ignore_ascii_case(&alternative)
                        {
                            continue;
                        }
                        if let Some(md5) = candidate.md5_checksum.as_deref() {
                            if !md5.eq_ignore_ascii_case(&local_digests.md5) {
                                continue;
                            }
                        } else {
                            if let Some(remote_size) = candidate.size {
                                if remote_size != local_digests.bytes {
                                    continue;
                                }
                            }
                            if !self
                                .remote_file_matches_sha256(
                                    &candidate.id,
                                    &local_digests.sha256,
                                    transport,
                                )
                                .await?
                            {
                                continue;
                            }
                        }
                        verified_match = Some(candidate.clone());
                        break;
                    }

                    if let Some(matched) = verified_match {
                        remote_assets.insert(
                            asset_id_str,
                            SecondaryAssetBinding {
                                id: matched.id.clone(),
                                content_hash: Some(local_digests.sha256.clone()),
                            },
                        );
                        bound_remote_ids.insert(matched.id);
                        uploads_since_checkpoint += 1;
                        if uploads_since_checkpoint >= 20 {
                            uploads_since_checkpoint = 0;
                            self.db
                                .set_state(&remote_folders_key, Some(&remote_folders))?;
                            self.db
                                .set_state(&remote_assets_key, Some(&remote_assets))?;
                        }
                        continue;
                    }

                    let taken_names: HashSet<String> = existing_files
                        .iter()
                        .map(|f| f.name.to_lowercase())
                        .collect();
                    let uploaded_name =
                        next_available_file_name(&safe_name, &short_id, &taken_names, 0);

                    let mime = if asset.mime_type.trim().is_empty() {
                        MediaPipeline::mime_type(&uploaded_name)
                    } else {
                        asset.mime_type.as_str()
                    };
                    let uploaded = transport
                        .upload_file(
                            &snapshot.path,
                            &uploaded_name,
                            mime,
                            &target_parent_id,
                            None,
                        )
                        .await?;
                    self.verify_uploaded_file(&uploaded, local_digests, transport, true)
                        .await?;
                    remote_assets.insert(
                        asset_id_str,
                        SecondaryAssetBinding {
                            id: uploaded.id.clone(),
                            content_hash: Some(local_digests.sha256.clone()),
                        },
                    );
                    bound_remote_ids.insert(uploaded.id.clone());
                    parent_listing_cache
                        .entry(target_parent_id)
                        .or_default()
                        .push(uploaded);
                    uploads_since_checkpoint += 1;
                    if uploads_since_checkpoint >= 20 {
                        uploads_since_checkpoint = 0;
                        self.db
                            .set_state(&remote_folders_key, Some(&remote_folders))?;
                        self.db
                            .set_state(&remote_assets_key, Some(&remote_assets))?;
                    }

                    let frac = 0.50 + 0.25 * ((index + 1) as f64 / total.max(1) as f64);
                    self.update_progress(
                        Some(SyncPhase::Uploading {
                            completed: index + 1,
                            total,
                        }),
                        Some(format!("镜像素材 ({}/{total})", index + 1)),
                        Some(frac),
                    )
                    .await;
                }
            }

            // Final invariant: any active content-changed asset expected to mirror on this backend
            // whose binding does not match its current `content_hash` blocks content-op publishing.
            for asset_id in &changed_content {
                if let Some(asset) = active_by_id.get(asset_id) {
                    let eligible = config.mode.is_cloud_backed()
                        || asset.linked_original_path.is_none()
                        || self.media.stored_original(asset).is_some();
                    if eligible
                        && remote_assets
                            .get(&format_swift_uuid(asset_id))
                            .and_then(|b| b.content_hash.as_deref())
                            != Some(asset.content_hash.as_str())
                    {
                        unprojected_content_assets.insert(*asset_id);
                    }
                }
            }
            Ok(())
        }
        .await;
        if mirror_result.is_err() {
            let _ = self
                .db
                .set_state(&remote_folders_key, Some(&remote_folders));
            let _ = self.db.set_state(&remote_assets_key, Some(&remote_assets));
        }
        mirror_result?;

        self.db
            .set_state(&remote_folders_key, Some(&remote_folders))?;
        self.db
            .set_state(&remote_assets_key, Some(&remote_assets))?;

        // 4. Bootstrap full metadata snapshot on initial setup of this target scope so an empty
        // library restoring from this replica recovers exact UUIDs, tags, notes, clips, and boards.
        options.ensure_active()?;
        if !is_scope_initialized {
            let bootstrap_count = self
                .publish_secondary_bootstrap_snapshot(transport, &layout, &scope, &all_folders)
                .await?;
            report.uploaded_ops += bootstrap_count;
        }

        // 4b. Push local metadata/board ops after this backend's cursor (excluding primary-only
        // driveFileID bindings and stopping strictly before any unprojected content op).
        let blocked_secondary_seq: Option<i64> = if unprojected_content_assets.is_empty() {
            None
        } else {
            pending_after_cursor.iter().find_map(|(seq, op)| {
                if op.project_location != Some(false) {
                    if let SyncOperationChange::Asset(delta) = &op.change {
                        if delta.touches_content() && unprojected_content_assets.contains(&delta.id)
                        {
                            return Some(*seq);
                        }
                    }
                }
                None
            })
        };
        let eligible_after_cursor: Vec<(i64, SyncOperation)> = pending_after_cursor
            .iter()
            .take_while(|(seq, _)| blocked_secondary_seq.is_none_or(|b| *seq < b))
            .cloned()
            .collect();
        let secondary_ops: Vec<(i64, SyncOperation)> = eligible_after_cursor
            .iter()
            .filter(|(_, op)| match &op.change {
                SyncOperationChange::Asset(delta) => {
                    let is_primary_binding_only = op.project_location == Some(false)
                        && delta.fields.contains_key("driveFileID")
                        && delta
                            .fields
                            .keys()
                            .all(|k| k == "driveFileID" || k == "fileName")
                        && delta.tags_added.is_empty()
                        && delta.tags_removed.is_empty()
                        && delta
                            .video_clip_annotations
                            .as_ref()
                            .is_none_or(|c| c.is_empty());
                    !is_primary_binding_only
                }
                SyncOperationChange::Folder(_) => op.project_location != Some(false),
                _ => true,
            })
            .cloned()
            .collect();

        if !secondary_ops.is_empty() {
            self.reveal_progress_if_silent().await;
            self.update_progress(
                Some(SyncPhase::Uploading {
                    completed: 0,
                    total: secondary_ops.len(),
                }),
                Some("上传同步日志…".to_string()),
                Some(0.78),
            )
            .await;
            report.uploaded_ops += self
                .push_ops(
                    &secondary_ops,
                    transport,
                    &layout,
                    config.sync_embeddings,
                    options,
                    Some(&op_cursor_key),
                )
                .await?;
            let (pulled_after, boards_after, _) = self
                .pull_ops(&layout, transport, &scope, config.sync_embeddings, options)
                .await?;
            report.downloaded_ops += pulled_after;
            changed_boards.extend(boards_after);
        }
        if let Some((last_seq, _)) = eligible_after_cursor.last() {
            if *last_seq > cursor_seq {
                self.db.set_state(&op_cursor_key, Some(last_seq))?;
            }
        }
        // Only after secondary remote state, bootstrap snapshot, and ops have been published
        // without hitting an unprojected content barrier, clean up superseded old objects (`id1`).
        if blocked_secondary_seq.is_none() {
            for (old_id, pre) in superseded_secondary_files {
                let _ = transport.trash_file_if_matches(&old_id, &pre).await;
            }
        }

        // 5. Mirror boards, thumbnails, and clear local embeddings projection markers
        options.ensure_active()?;
        self.update_progress(
            Some(SyncPhase::Merging),
            Some("同步情绪板与缩略图…".to_string()),
            Some(0.88),
        )
        .await;
        self.write_boards(&layout, transport, &scope, &changed_boards, options)
            .await?;
        if config.sync_thumbnails {
            self.upload_dirty_thumbnails(
                &layout,
                transport,
                Some(&remote_thumbnails),
                options,
                !is_scope_initialized,
            )
            .await?;
            let (_, straggler_count) = self
                .download_missing_remote_thumbnails(
                    &remote_thumbnails,
                    None,
                    &scope,
                    transport,
                    0.91,
                    0.03,
                    prefetched_stamps,
                    options,
                )
                .await?;
            report.downloaded_thumbnails += straggler_count;
        }
        if config.sync_embeddings && !options.defer_projection_clearing {
            let dirty_emb: BTreeMap<String, String> =
                self.db.state("projection.embeddings")?.unwrap_or_default();
            if !dirty_emb.is_empty() {
                let pairs: Vec<(String, String)> = dirty_emb.into_iter().collect();
                self.db.clear_projections("embeddings", &pairs)?;
            }
        }
        if !is_scope_initialized {
            self.db.set_state(&initialized_key, Some(&true))?;
        }

        report.updated_boards = changed_boards.len();
        report.duration_seconds = start.elapsed().as_secs_f64();
        Ok(report)
    }

    async fn publish_secondary_bootstrap_snapshot(
        &self,
        transport: &dyn DriveTransport,
        layout: &Layout,
        scope: &str,
        folders: &[FolderRecord],
    ) -> CoreResult<usize> {
        let local_device = self.db.device_id()?;
        let bootstrap_device =
            format_swift_uuid(&stable_uuid(&format!("bootstrap:{local_device}:{scope}")))
                .replace('-', "")
                .to_lowercase();

        let mut sorted_folders = folders.to_vec();
        sorted_folders.sort_by_key(|f| format_swift_uuid(&f.id));
        let mut all_assets = self.db.fetch_assets(
            &FilterCriteria {
                include_trashed: true,
                ..FilterCriteria::default()
            },
            None,
        )?;
        all_assets.sort_by_key(|a| format_swift_uuid(&a.id));
        let mut all_boards = self.db.fetch_boards()?;
        all_boards.sort_by_key(|b| format_swift_uuid(&b.id));

        let mut ops: Vec<SyncOperation> =
            Vec::with_capacity(sorted_folders.len() + all_assets.len() + all_boards.len());
        for folder in sorted_folders {
            let hlc = (folder.created_at.timestamp_millis().max(1) * 1_024).max(1);
            ops.push(SyncOperation {
                stamp: SyncStamp {
                    time: hlc,
                    device: bootstrap_device.clone(),
                },
                change: SyncOperationChange::Folder(folder),
                project_location: Some(false),
            });
        }
        for mut asset in all_assets {
            asset.drive_file_id = None;
            let delta = AssetChanges::diff(&asset, None)?;
            if delta.is_empty() {
                continue;
            }
            let fallback_hlc = (asset.updated_at.timestamp_millis().max(1) * 1_024).max(1);
            let hlc = if asset.updated_hlc > 0 {
                asset.updated_hlc
            } else {
                fallback_hlc
            };
            ops.push(SyncOperation {
                stamp: SyncStamp {
                    time: hlc,
                    device: bootstrap_device.clone(),
                },
                change: SyncOperationChange::Asset(delta),
                project_location: Some(false),
            });
        }
        for board in all_boards {
            let delta = BoardChanges::diff(&board, None)?;
            if delta.is_empty() {
                continue;
            }
            let hlc = (board.updated_at.timestamp_millis().max(1) * 1_024).max(1);
            ops.push(SyncOperation {
                stamp: SyncStamp {
                    time: hlc,
                    device: bootstrap_device.clone(),
                },
                change: SyncOperationChange::Board(delta),
                project_location: Some(false),
            });
        }
        if ops.is_empty() {
            return Ok(0);
        }

        let known = keyed_by_name(&transport.list_files(&layout.ops).await?);
        let existing_max: i64 = known
            .keys()
            .filter_map(|name| parse_ops_shard_file_name(name))
            .filter(|(dev, _)| dev == &bootstrap_device)
            .map(|(_, end)| end)
            .max()
            .unwrap_or(0);
        let mut next_seq = existing_max + 1;
        let mut uploaded = 0usize;
        for chunk in ops.chunks(200) {
            let mut bytes = Vec::new();
            let mut end_seq = next_seq - 1;
            for op in chunk {
                end_seq = next_seq;
                let line = SyncLogLine {
                    seq: next_seq,
                    operation: op.clone(),
                };
                bytes.extend_from_slice(&canonical_json_bytes(&line)?);
                bytes.push(b'\n');
                next_seq += 1;
            }
            if bytes.is_empty() {
                continue;
            }
            let shard_name = format_ops_shard_file_name(&bootstrap_device, end_seq);
            let existing_id = known.get(&shard_name).map(|f| f.id.as_str());
            transport
                .upload_data(
                    &bytes,
                    &shard_name,
                    "application/x-ndjson",
                    &layout.ops,
                    existing_id,
                )
                .await?;
            uploaded += chunk.len();
        }

        let cursor_state_key = format!("{scope}.deviceCursors");
        let mut cursors: HashMap<String, i64> =
            self.db.state(&cursor_state_key)?.unwrap_or_default();
        let entry = cursors.entry(bootstrap_device).or_insert(0);
        *entry = (*entry).max(next_seq - 1);
        self.db.set_state(&cursor_state_key, Some(&cursors))?;
        Ok(uploaded)
    }

    #[allow(clippy::too_many_arguments)]
    fn ensure_secondary_folder<'a>(
        &'a self,
        folder_id: Uuid,
        folders_by_id: &'a HashMap<Uuid, FolderRecord>,
        layout_root: &'a str,
        transport: &'a dyn DriveTransport,
        remote_folders: &'a mut HashMap<String, String>,
        remote_assets: &'a mut HashMap<String, SecondaryAssetBinding>,
        changed_folders: &'a mut HashSet<Uuid>,
        visited: &'a mut HashSet<Uuid>,
    ) -> std::pin::Pin<Box<dyn std::future::Future<Output = CoreResult<String>> + Send + 'a>> {
        Box::pin(async move {
            let key = format_swift_uuid(&folder_id);
            if let Some(cached) = remote_folders.get(&key) {
                if !changed_folders.contains(&folder_id) {
                    return Ok(cached.clone());
                }
            }
            if !visited.insert(folder_id) {
                return Ok(layout_root.to_string());
            }
            let Some(folder) = folders_by_id.get(&folder_id) else {
                visited.remove(&folder_id);
                return Ok(layout_root.to_string());
            };
            let parent_remote_id = match folder.parent_id {
                Some(pid) => {
                    self.ensure_secondary_folder(
                        pid,
                        folders_by_id,
                        layout_root,
                        transport,
                        remote_folders,
                        remote_assets,
                        changed_folders,
                        visited,
                    )
                    .await?
                }
                None => layout_root.to_string(),
            };
            visited.remove(&folder_id);
            let safe_name = sanitize_windows_filename(&folder.name);
            let known_existing = remote_folders.get(&key).cloned().filter(|known| {
                Self::is_remote_id_within_target_root(known, layout_root, transport)
            });
            let remote = if let Some(ref known) = known_existing {
                match transport
                    .move_file(known, None, &parent_remote_id, Some(&safe_name))
                    .await
                {
                    Ok(moved) => moved,
                    Err(CoreError::NotFound(_))
                    | Err(CoreError::Http {
                        status_code: 404, ..
                    }) => {
                        transport
                            .find_or_create_folder(&safe_name, &parent_remote_id)
                            .await?
                    }
                    Err(err) => return Err(err),
                }
            } else {
                transport
                    .find_or_create_folder(&safe_name, &parent_remote_id)
                    .await?
            };
            if let Some(known) = known_existing {
                if known != remote.id && transport.is_path_based_transport() {
                    for value in remote_folders.values_mut() {
                        *value = replace_path_prefix(value, &known, &remote.id);
                    }
                    for binding in remote_assets.values_mut() {
                        binding.id = replace_path_prefix(&binding.id, &known, &remote.id);
                    }
                }
            }
            remote_folders.insert(key, remote.id.clone());
            changed_folders.remove(&folder_id);
            Ok(remote.id)
        })
    }

    /// Downloads the remote original for `asset_id` into the local LRU cache and updates DB state.
    pub async fn download_original(
        &self,
        asset_id: Uuid,
        transport: &dyn DriveTransport,
    ) -> CoreResult<PathBuf> {
        self.download_original_with_override(asset_id, transport, None)
            .await
    }

    /// Downloads the remote original for `asset_id`, optionally using a secondary backend's
    /// mapped remote file ID override (`backend.remoteAssets.<id>[assetID]`).
    pub async fn download_original_with_override(
        &self,
        asset_id: Uuid,
        transport: &dyn DriveTransport,
        remote_file_id_override: Option<&str>,
    ) -> CoreResult<PathBuf> {
        let asset = self
            .db
            .asset(asset_id)?
            .ok_or_else(|| CoreError::NotFound(format_swift_uuid(&asset_id)))?;
        let remote = remote_file_id_override
            .map(str::to_string)
            .or_else(|| asset.drive_file_id.clone())
            .filter(|id| transport.accepts_remote_id(id))
            .ok_or_else(|| CoreError::NotFound(format_swift_uuid(&asset_id)))?;

        let staged = self.media.staging.join(format!(
            "original-{}-{}",
            format_swift_uuid(&asset_id),
            Uuid::new_v4().simple()
        ));
        struct StagedFileGuard(PathBuf);
        impl Drop for StagedFileGuard {
            fn drop(&mut self) {
                let _ = fs::remove_file(&self.0);
            }
        }
        let _staged_guard = StagedFileGuard(staged.clone());

        transport.download_file(&remote, &staged).await?;

        let has_override = remote_file_id_override.is_some();
        let downloaded_hash = MediaPipeline::digests(&staged)?.sha256;

        self.db.install_downloaded_original_tx(
            asset_id,
            &remote,
            has_override,
            |current| self.media.cached_original(current),
            || Ok(downloaded_hash),
            |current| self.media.install_original(&staged, current, true),
        )
    }

    #[allow(clippy::too_many_arguments)]
    async fn try_fast_path_no_op(
        &self,
        cached: &CachedFastPathSession,
        fast_path_key: &str,
        transport: &dyn DriveTransport,
        config: &DriveSyncConfig,
        options: &SyncExecutionOptions,
        op_cursor_key: Option<&str>,
        start: Instant,
    ) -> CoreResult<Option<SyncReport>> {
        let inv_key = format!("{}.inventory", cached.scope);
        let Some(mut previous): Option<SavedInventory> = self.db.state(&inv_key)? else {
            return Ok(None);
        };
        if !previous
            .deferred_file_ids
            .as_ref()
            .is_some_and(Vec::is_empty)
        {
            return Ok(None);
        }
        let boards_synced: bool = self
            .db
            .state(&format!("{}.boardsSynced", cached.scope))?
            .unwrap_or(false);
        if !boards_synced {
            return Ok(None);
        }
        let cursor_seq: i64 = if options.defer_op_pruning {
            op_cursor_key
                .and_then(|k| self.db.state::<i64>(k).ok().flatten())
                .unwrap_or(0)
        } else {
            0
        };
        let pending = if options.defer_op_pruning {
            self.db.pending_ops_after::<SyncOperation>(cursor_seq, 1)?
        } else {
            self.db.pending_ops::<SyncOperation>(1)?
        };
        if !pending.is_empty() {
            return Ok(None);
        }

        let dirty_boards: BTreeMap<String, String> =
            self.db.state("projection.boards")?.unwrap_or_default();
        if !dirty_boards.is_empty() {
            return Ok(None);
        }
        if config.sync_thumbnails {
            let dirty_thumbs: BTreeMap<String, String> =
                self.db.state("projection.thumbnails")?.unwrap_or_default();
            if !dirty_thumbs.is_empty() {
                return Ok(None);
            }
        }
        if config.sync_embeddings {
            let dirty_emb: BTreeMap<String, String> =
                self.db.state("projection.embeddings")?.unwrap_or_default();
            if !dirty_emb.is_empty() {
                return Ok(None);
            }
        }
        if self.has_missing_pinned_originals()? {
            return Ok(None);
        }
        let pending_superseded: Vec<SupersededRemoteFile> = self
            .db
            .state(&format!("{}.supersededRemotes", cached.scope))?
            .unwrap_or_default();
        if !pending_superseded.is_empty() {
            return Ok(None);
        }

        let page = match transport.list_changes(&previous.start_page_token).await {
            Ok(p) => p,
            Err(CoreError::Http {
                status_code: 410, ..
            }) => {
                self.cached_fast_path_sessions
                    .write()
                    .unwrap_or_else(|e| e.into_inner())
                    .remove(fast_path_key);
                return Ok(None);
            }
            Err(err) => {
                self.cached_fast_path_sessions
                    .write()
                    .unwrap_or_else(|e| e.into_inner())
                    .remove(fast_path_key);
                return Err(err);
            }
        };

        let layout = &cached.layout;
        let directories: HashSet<&str> = [
            layout.root.as_str(),
            layout.inbox.as_str(),
            layout.metadata.as_str(),
            layout.ops.as_str(),
            layout.boards.as_str(),
            layout.thumbnails.as_str(),
            layout.embeddings.as_str(),
        ]
        .into_iter()
        .collect();

        let (None, Some(new_token)) = (&page.next_page_token, &page.new_start_page_token) else {
            return Ok(None);
        };
        let all_unrelated = page.changes.iter().all(|change| {
            let Some(file) = change.file.as_ref() else {
                return false;
            };
            if file.parents.is_empty()
                || directories.contains(change.file_id.as_str())
                || previous.files.contains_key(&change.file_id)
            {
                return false;
            }
            file.parents.iter().all(|p| {
                !directories.contains(p.as_str()) && !previous.files.contains_key(p.as_str())
            })
        });
        if !all_unrelated {
            return Ok(None);
        }

        if new_token != &previous.start_page_token {
            previous.start_page_token = new_token.clone();
            self.db.set_state(&inv_key, Some(&previous))?;
        }

        {
            let mut s = self.status.write().await;
            s.account = Some(cached.account.clone());
        }
        Ok(Some(SyncReport {
            duration_seconds: start.elapsed().as_secs_f64(),
            ..SyncReport::default()
        }))
    }

    fn has_missing_pinned_originals(&self) -> CoreResult<bool> {
        for id in self.db.protected_asset_ids()? {
            if let Some(asset) = self.db.asset(id)? {
                if asset.drive_file_id.is_some() && self.media.cached_original(&asset).is_none() {
                    return Ok(true);
                }
            }
        }
        Ok(false)
    }

    async fn fetch_pinned_originals(
        &self,
        transport: &dyn DriveTransport,
        options: &SyncExecutionOptions,
    ) -> CoreResult<()> {
        let protected = self.db.protected_asset_ids()?;
        let mut missing = Vec::new();
        for id in protected {
            if let Some(asset) = self.db.asset(id)? {
                if asset.drive_file_id.is_some() && self.media.cached_original(&asset).is_none() {
                    missing.push(id);
                }
            }
        }
        if missing.is_empty() {
            return Ok(());
        }
        self.reveal_progress_if_silent().await;
        let total = missing.len();
        for (idx, id) in missing.into_iter().enumerate() {
            options.ensure_active()?;
            self.update_progress(
                Some(SyncPhase::Downloading {
                    completed: idx,
                    total,
                }),
                Some(format!("下载常驻本地原图 ({idx}/{total})")),
                Some(0.96 + 0.03 * (idx as f64 / total.max(1) as f64)),
            )
            .await;
            let _ = self.download_original(id, transport).await?;
        }
        Ok(())
    }

    fn resolved_root_path(config: &DriveSyncConfig, transport: &dyn DriveTransport) -> String {
        match config.mode {
            DriveTransportMode::WebDav => config.webdav_remote_path.clone(),
            DriveTransportMode::ICloudDrive => {
                let custom = config.icloud_custom_folder_path.trim();
                if !custom.is_empty() {
                    return Path::new(custom)
                        .file_name()
                        .and_then(|n| n.to_str())
                        .filter(|s| !s.is_empty())
                        .unwrap_or("Charkle")
                        .to_string();
                }
                let cleaned = config.icloud_folder_name.trim();
                if cleaned.is_empty() {
                    "Charkle".to_string()
                } else {
                    cleaned.to_string()
                }
            }
            DriveTransportMode::LocalOnly => {
                if let Some(name) = transport.local_library_root_name() {
                    return name.to_string();
                }
                let p = Path::new(config.local_library_path.trim());
                p.file_name()
                    .and_then(|n| n.to_str())
                    .filter(|s| !s.is_empty())
                    .unwrap_or("Charkle")
                    .to_string()
            }
            DriveTransportMode::DirectApiWithGDirect | DriveTransportMode::GDirectMount => {
                config.root_folder_name.clone()
            }
        }
    }

    async fn make_layout(
        &self,
        transport: &dyn DriveTransport,
        root_path: &str,
        shared_root_id: Option<&str>,
    ) -> CoreResult<(Layout, Option<RemoteDriveFile>)> {
        let root = if let Some(sid) = shared_root_id.filter(|s| !s.is_empty()) {
            transport.resolve_folder(sid).await?
        } else {
            let segments: Vec<&str> = root_path
                .split('/')
                .map(str::trim)
                .filter(|s| !s.is_empty() && *s != "." && *s != "..")
                .collect();
            let final_segments = if segments.is_empty() {
                vec!["Charkle"]
            } else {
                segments
            };
            let mut parent_id = DRIVE_ROOT_ID.to_string();
            let mut last = None;
            for seg in final_segments {
                validate_drive_name(seg)?;
                let created = transport.find_or_create_folder(seg, &parent_id).await?;
                parent_id = created.id.clone();
                last = Some(created);
            }
            last.ok_or_else(|| {
                CoreError::NotConfigured("请指定有效的素材库保存路径。".to_string())
            })?
        };

        let root_children = transport.list_files(&root.id).await?;
        let inbox = match oldest_subfolder("Inbox", &root_children) {
            Some(f) => f,
            None => transport.find_or_create_folder("Inbox", &root.id).await?,
        };
        let metadata = match oldest_subfolder(".charkle", &root_children) {
            Some(f) => f,
            None => {
                transport
                    .find_or_create_folder(".charkle", &root.id)
                    .await?
            }
        };

        let meta_children = transport.list_files(&metadata.id).await?;
        let manifest_file = meta_children
            .iter()
            .find(|f| !f.is_folder() && f.name == "manifest.json")
            .cloned();

        let ops = match oldest_subfolder("ops", &meta_children) {
            Some(f) => f,
            None => transport.find_or_create_folder("ops", &metadata.id).await?,
        };
        let boards = match oldest_subfolder("boards", &meta_children) {
            Some(f) => f,
            None => {
                transport
                    .find_or_create_folder("boards", &metadata.id)
                    .await?
            }
        };
        let embeddings = match oldest_subfolder("embeddings", &meta_children) {
            Some(f) => f,
            None => {
                transport
                    .find_or_create_folder("embeddings", &metadata.id)
                    .await?
            }
        };
        let thumbnails = match oldest_subfolder("thumbnails", &meta_children) {
            Some(f) => f,
            None => {
                transport
                    .find_or_create_folder("thumbnails", &metadata.id)
                    .await?
            }
        };

        Ok((
            Layout {
                root: root.id,
                inbox: inbox.id,
                metadata: metadata.id,
                ops: ops.id,
                boards: boards.id,
                embeddings: embeddings.id,
                thumbnails: thumbnails.id,
            },
            manifest_file,
        ))
    }

    async fn update_manifest(
        &self,
        layout: &Layout,
        existing_manifest: Option<&RemoteDriveFile>,
        scope: &str,
        transport: &dyn DriveTransport,
    ) -> CoreResult<()> {
        let verified_key = format!("{scope}.manifestVerified");
        if let Some(known) = existing_manifest {
            let stamp = format!(
                "{}:{}",
                known.id,
                known.md5_checksum.clone().unwrap_or_else(|| {
                    known
                        .modified_time
                        .map(|t| t.timestamp().to_string())
                        .unwrap_or_else(|| "0".to_string())
                })
            );
            if self.db.state::<String>(&verified_key)?.as_deref() == Some(stamp.as_str()) {
                return Ok(());
            }
            let data = transport.download_data(&known.id).await?;
            let manifest: SyncManifest = serde_json::from_slice(&data)?;
            if manifest.version != 1 {
                return Err(CoreError::InvalidPayload(format!(
                    "Unsupported Charkle sync protocol {}.",
                    manifest.version
                )));
            }
            self.db.set_state(&verified_key, Some(&stamp))?;
            return Ok(());
        }

        let mounted = transport.uses_mounted_path_ids();
        let directories = if mounted {
            None
        } else {
            let mut map = BTreeMap::new();
            map.insert("Inbox".to_string(), layout.inbox.clone());
            map.insert("boards".to_string(), layout.boards.clone());
            map.insert("embeddings".to_string(), layout.embeddings.clone());
            map.insert("ops".to_string(), layout.ops.clone());
            map.insert("thumbnails".to_string(), layout.thumbnails.clone());
            Some(map)
        };
        let manifest = SyncManifest {
            version: 1,
            root_folder_id: (!mounted).then(|| layout.root.clone()),
            directories,
        };
        let data = canonical_json_bytes(&manifest)?;
        let uploaded = Self::write_blob(
            &data,
            "manifest.json",
            "application/json",
            &layout.metadata,
            None,
            transport,
            false,
        )
        .await?;
        let stamp = format!(
            "{}:{}",
            uploaded.id,
            uploaded.md5_checksum.clone().unwrap_or_else(|| {
                uploaded
                    .modified_time
                    .map(|t| t.timestamp().to_string())
                    .unwrap_or_else(|| "0".to_string())
            })
        );
        self.db.set_state(&verified_key, Some(&stamp))?;
        Ok(())
    }

    async fn pull_ops(
        &self,
        layout: &Layout,
        transport: &dyn DriveTransport,
        scope: &str,
        sync_embeddings: bool,
        options: &SyncExecutionOptions,
    ) -> CoreResult<(usize, HashSet<Uuid>, HashSet<Uuid>)> {
        options.ensure_active()?;
        let local_device = self.db.device_id()?;
        let raw_shards: Vec<(String, i64, RemoteDriveFile)> = transport
            .list_files(&layout.ops)
            .await?
            .into_iter()
            .filter(|f| !f.is_folder())
            .filter_map(|f| {
                let (dev, end_seq) = parse_ops_shard_file_name(&f.name)?;
                (dev != local_device).then_some((dev, end_seq, f))
            })
            .collect();

        let cursor_key = format!("{scope}.deviceCursors");
        let mut cursors: BTreeMap<String, i64> = self.db.state(&cursor_key)?.unwrap_or_default();

        // Keep each device's shards strictly ascending by `end_seq`, while interleaving across devices
        // in chronological `modified_time` order so multi-device create/delete logs replay causally.
        let mut grouped_by_device: BTreeMap<String, Vec<(String, i64, RemoteDriveFile)>> =
            BTreeMap::new();
        for entry in raw_shards {
            if entry.1 > cursors.get(&entry.0).copied().unwrap_or(0) {
                grouped_by_device
                    .entry(entry.0.clone())
                    .or_default()
                    .push(entry);
            }
        }
        let mut queues: Vec<Vec<(String, i64, RemoteDriveFile)>> =
            Vec::with_capacity(grouped_by_device.len());
        for (_, mut list) in grouped_by_device {
            list.sort_by(|a, b| a.1.cmp(&b.1).then_with(|| a.2.id.cmp(&b.2.id)));
            queues.push(list);
        }
        let mut queue_offsets = vec![0usize; queues.len()];
        let mut pending_entries: Vec<(String, i64, RemoteDriveFile)> = Vec::new();
        loop {
            let mut best_queue: Option<usize> = None;
            let mut best_key: Option<(DateTime<Utc>, &str, i64, &str)> = None;
            for (idx, q) in queues.iter().enumerate() {
                let offset = queue_offsets[idx];
                if offset >= q.len() {
                    continue;
                }
                let cand = &q[offset];
                let key = (
                    cand.2.modified_time.unwrap_or(DateTime::<Utc>::UNIX_EPOCH),
                    cand.0.as_str(),
                    cand.1,
                    cand.2.id.as_str(),
                );
                if best_key.is_none_or(|cur| key < cur) {
                    best_key = Some(key);
                    best_queue = Some(idx);
                }
            }
            let Some(chosen) = best_queue else {
                break;
            };
            pending_entries.push(queues[chosen][queue_offsets[chosen]].clone());
            queue_offsets[chosen] += 1;
        }

        let mut downloaded = 0usize;
        let mut changed_boards = HashSet::new();
        let mut changed_content_assets = HashSet::new();

        if !pending_entries.is_empty() {
            self.reveal_progress_if_silent().await;
            let concurrency = concurrency_limit(transport, 10);
            let total_shards = pending_entries.len();
            let mut completed_shards = 0usize;
            const CHUNK_SIZE: usize = 40;

            for (chunk_idx, chunk) in pending_entries.chunks(CHUNK_SIZE).enumerate() {
                options.ensure_active()?;
                let indexed: Vec<(usize, &(String, i64, RemoteDriveFile))> =
                    chunk.iter().enumerate().collect();

                let raw_results = run_bounded(indexed, concurrency, |(idx, entry)| async move {
                    options.ensure_active()?;
                    let (ref device, end_seq, ref file) = *entry;
                    let bytes = transport.download_data(&file.id).await?;
                    let text = String::from_utf8(bytes).map_err(|_| {
                        CoreError::InvalidPayload(format!(
                            "Malformed UTF-8 in sync shard {}",
                            file.name
                        ))
                    })?;
                    let lines = decode_ops_jsonl(&text)?;
                    let seq_monotonic = lines.windows(2).all(|w| w[0].seq < w[1].seq);
                    let all_same_device = lines.iter().all(|l| l.operation.stamp.device == *device);
                    let ends_right = lines.last().map(|l| l.seq) == Some(end_seq);
                    if lines.is_empty() || !ends_right || !all_same_device || !seq_monotonic {
                        return Err(CoreError::InvalidPayload(format!(
                            "Malformed sync operation shard {}.",
                            file.name
                        )));
                    }
                    Ok::<_, CoreError>((idx, device.clone(), end_seq, lines))
                })
                .await;

                let mut parsed_shards = Vec::with_capacity(raw_results.len());
                for res in raw_results {
                    parsed_shards.push(res?);
                }
                parsed_shards.sort_by_key(|(idx, _, _, _)| *idx);

                let mut pending_batch: Vec<(String, SyncLogLine)> = Vec::with_capacity(512);
                let mut chunk_boards = HashSet::new();

                for (_, device, end_seq, lines) in parsed_shards {
                    let previous = cursors.get(&device).copied().unwrap_or(0);
                    cursors.insert(device.clone(), previous.max(end_seq));
                    for line in lines.into_iter().filter(|l| l.seq > previous) {
                        downloaded += 1;
                        match &line.operation.change {
                            SyncOperationChange::Asset(delta) if delta.touches_content() => {
                                changed_content_assets.insert(delta.id);
                            }
                            SyncOperationChange::Board(delta) => {
                                changed_boards.insert(delta.id);
                                chunk_boards.insert(delta.id);
                            }
                            SyncOperationChange::DeleteBoard(id) => {
                                changed_boards.insert(*id);
                                chunk_boards.insert(*id);
                            }
                            _ => {}
                        }
                        pending_batch.push((device.clone(), line));
                    }
                    completed_shards += 1;
                }

                // Apply cross-device ops in global causal HLC order inside ONE atomic transaction
                // together with the chunk's updated cursors so a crash never skips unapplied ops.
                pending_batch.sort_by(|lhs, rhs| {
                    lhs.1
                        .operation
                        .stamp
                        .cmp(&rhs.1.operation.stamp)
                        .then_with(|| lhs.0.cmp(&rhs.0))
                        .then_with(|| lhs.1.seq.cmp(&rhs.1.seq))
                });

                let mut ops_batch: Vec<SyncOperation> = Vec::with_capacity(pending_batch.len());
                let mut disabled_batch: Vec<(String, SyncOperation)> = Vec::new();
                for (device, line) in pending_batch {
                    if matches!(line.operation.change, SyncOperationChange::Vector { .. })
                        && !sync_embeddings
                    {
                        disabled_batch.push((
                            format!("disabled.vector.{device}.{}", line.seq),
                            line.operation,
                        ));
                    } else {
                        ops_batch.push(line.operation);
                    }
                }

                if !ops_batch.is_empty() || !disabled_batch.is_empty() {
                    self.db
                        .apply_op_shard(&ops_batch, &disabled_batch, &cursor_key, &cursors)?;
                } else {
                    self.db.set_state(&cursor_key, Some(&cursors))?;
                }

                let ratio = 0.12 + 0.10 * (completed_shards as f64 / total_shards.max(1) as f64);
                self.update_progress(
                    Some(SyncPhase::Downloading {
                        completed: completed_shards,
                        total: total_shards,
                    }),
                    Some(format!(
                        "拉取素材元数据 ({completed_shards}/{total_shards})"
                    )),
                    Some(ratio),
                )
                .await;

                if total_shards > CHUNK_SIZE && (chunk_idx + 1) * CHUNK_SIZE < total_shards {
                    self.notify_progressive_metadata(!chunk_boards.is_empty());
                }
            }
        }

        if sync_embeddings {
            let _ = self.db.replay_disabled_vectors()?;
        }

        Ok((downloaded, changed_boards, changed_content_assets))
    }

    async fn push_ops(
        &self,
        operations: &[(i64, SyncOperation)],
        transport: &dyn DriveTransport,
        layout: &Layout,
        sync_embeddings: bool,
        options: &SyncExecutionOptions,
        cursor_key: Option<&str>,
    ) -> CoreResult<usize> {
        options.ensure_active()?;
        if operations.is_empty() {
            return Ok(0);
        }
        let device = self.db.device_id()?;
        let known = keyed_by_name(&transport.list_files(&layout.ops).await?);
        let mut uploaded = 0usize;

        for (chunk_idx, chunk) in operations.chunks(200).enumerate() {
            options.ensure_active()?;
            let Some(&(end_seq, _)) = chunk.last() else {
                continue;
            };
            let mut bytes = Vec::new();
            let mut last_included = None;
            let mut line_count = 0usize;

            for (seq, op) in chunk {
                if matches!(op.change, SyncOperationChange::Vector { .. }) && !sync_embeddings {
                    continue;
                }
                let log_line = SyncLogLine {
                    seq: *seq,
                    operation: op.clone(),
                };
                bytes.extend_from_slice(&canonical_json_bytes(&log_line)?);
                bytes.push(b'\n');
                last_included = Some(*seq);
                line_count += 1;
            }

            if let Some(last_seq) = last_included {
                let name = format_ops_shard_file_name(&device, last_seq);
                if let Some(existing) = known.get(&name) {
                    let remote = transport.download_data(&existing.id).await?;
                    if remote != bytes {
                        return Err(CoreError::InvalidPayload(format!(
                            "Conflicting operation shard {name}."
                        )));
                    }
                } else {
                    match transport
                        .upload_data(&bytes, &name, "application/x-ndjson", &layout.ops, None)
                        .await
                    {
                        Ok(_) => {}
                        Err(CoreError::AlreadyExists(_)) => {
                            let fresh = transport.list_files(&layout.ops).await?;
                            if let Some(existing) = fresh.into_iter().find(|f| f.name == name) {
                                let remote = transport.download_data(&existing.id).await?;
                                if remote != bytes {
                                    return Err(CoreError::InvalidPayload(format!(
                                        "Conflicting operation shard {name}."
                                    )));
                                }
                            } else {
                                return Err(CoreError::AlreadyExists(name));
                            }
                        }
                        Err(e) => return Err(e),
                    }
                }
                uploaded += line_count;
            }

            if options.defer_op_pruning || !options.is_primary_backend {
                if let Some(key) = cursor_key {
                    self.db.set_state(key, Some(&end_seq))?;
                }
            } else {
                self.db.acknowledge_ops(end_seq)?;
            }
            let done_ops = ((chunk_idx + 1) * 200).min(operations.len());
            self.update_progress(
                Some(SyncPhase::Uploading {
                    completed: done_ops,
                    total: operations.len(),
                }),
                Some(format!("同步变更日志 ({done_ops}/{})", operations.len())),
                Some(0.82 + 0.05 * (done_ops as f64 / operations.len().max(1) as f64)),
            )
            .await;
        }

        Ok(uploaded)
    }

    async fn fetch_inventory(
        &self,
        layout: &Layout,
        transport: &dyn DriveTransport,
        scope: &str,
        force_full_crawl: bool,
    ) -> CoreResult<InventoryUpdate> {
        let inv_key = format!("{scope}.inventory");
        let previous: Option<SavedInventory> = self.db.state(&inv_key)?;
        // Upgrade guard: legacy inventories without `deferred_file_ids` run a one-time full
        // crawl so any previously failed remote downloads removed from `saved_files` are recovered.
        let needs_legacy_upgrade_crawl = previous
            .as_ref()
            .is_some_and(|p| p.deferred_file_ids.is_none());
        let effective_full_crawl = force_full_crawl || needs_legacy_upgrade_crawl;

        let mut inventory = if effective_full_crawl {
            self.crawl(layout, transport).await?
        } else if let Some(ref prev) = previous {
            match self.read_changes(prev, transport).await {
                Ok(inv) => inv,
                Err(CoreError::Http {
                    status_code: 410, ..
                }) => self.crawl(layout, transport).await?,
                Err(e) => return Err(e),
            }
        } else {
            self.crawl(layout, transport).await?
        };

        let known = previous
            .as_ref()
            .map(|p| p.files.clone())
            .unwrap_or_default();
        let previous_start_page_token = previous.as_ref().map(|p| p.start_page_token.clone());
        let previous_deferred_vec = previous
            .as_ref()
            .and_then(|p| p.deferred_file_ids.clone())
            .unwrap_or_default();
        let previous_deferred_file_ids: HashSet<String> =
            previous_deferred_vec.iter().cloned().collect();
        let (mut visible_files, mut visible_folders) = self.reachable(&inventory.files, layout);

        if !effective_full_crawl && previous.is_some() {
            let new_folders: Vec<RemoteDriveFile> = visible_folders
                .iter()
                .filter(|f| !known.contains_key(&f.id) && f.id != layout.inbox)
                .cloned()
                .collect();
            for folder in new_folders {
                self.collect_children(&folder.id, &mut inventory.files, layout, transport)
                    .await?;
            }
            let recomputed = self.reachable(&inventory.files, layout);
            visible_files = recomputed.0;
            visible_folders = recomputed.1;
        }

        let carried_deferred: Vec<String> = previous_deferred_vec
            .into_iter()
            .filter(|id| visible_files.contains_key(id))
            .collect();

        Ok(InventoryUpdate {
            previous: known,
            previous_start_page_token,
            previous_deferred_file_ids,
            current: SavedInventory {
                files: visible_files,
                start_page_token: inventory.start_page_token,
                deferred_file_ids: previous
                    .as_ref()
                    .and_then(|p| p.deferred_file_ids.as_ref())
                    .map(|_| carried_deferred),
            },
            ordered_folders: visible_folders,
        })
    }

    async fn crawl(
        &self,
        layout: &Layout,
        transport: &dyn DriveTransport,
    ) -> CoreResult<Inventory> {
        let token = transport.fetch_start_page_token().await?;
        let mut files = BTreeMap::new();
        self.collect_children(&layout.root, &mut files, layout, transport)
            .await?;
        Ok(Inventory {
            files,
            start_page_token: token,
        })
    }

    async fn collect_children(
        &self,
        root: &str,
        files: &mut BTreeMap<String, RemoteDriveFile>,
        layout: &Layout,
        transport: &dyn DriveTransport,
    ) -> CoreResult<()> {
        let mut frontier = vec![root.to_string()];
        let mut seen = HashSet::new();
        while let Some(folder_id) = frontier.pop() {
            if !seen.insert(folder_id.clone()) {
                continue;
            }
            let batch = transport.list_files(&folder_id).await?;
            for file in batch {
                if !is_visible(&file, layout) {
                    continue;
                }
                let is_dir = file.is_folder();
                let id = file.id.clone();
                files.insert(id.clone(), file);
                if is_dir {
                    frontier.push(id);
                }
            }
        }
        Ok(())
    }

    async fn read_changes(
        &self,
        previous: &SavedInventory,
        transport: &dyn DriveTransport,
    ) -> CoreResult<Inventory> {
        let mut files = previous.files.clone();
        let mut token = previous.start_page_token.clone();
        let mut visited = HashSet::new();

        while visited.insert(token.clone()) {
            let page = transport.list_changes(&token).await?;
            for change in page.changes {
                if change.removed || change.file.as_ref().is_some_and(|f| f.trashed) {
                    files.remove(&change.file_id);
                } else if let Some(file) = change.file {
                    files.insert(file.id.clone(), file);
                }
            }
            if let Some(next) = page.next_page_token {
                token = next;
            } else if let Some(final_token) = page.new_start_page_token {
                return Ok(Inventory {
                    files,
                    start_page_token: final_token,
                });
            } else {
                break;
            }
        }

        Err(CoreError::InvalidPayload(
            "Incomplete Drive change cursor chain.".to_string(),
        ))
    }

    fn reachable(
        &self,
        files: &BTreeMap<String, RemoteDriveFile>,
        layout: &Layout,
    ) -> (BTreeMap<String, RemoteDriveFile>, Vec<RemoteDriveFile>) {
        let mut by_parent: HashMap<&str, Vec<&RemoteDriveFile>> = HashMap::new();
        for f in files.values().filter(|f| is_visible(f, layout)) {
            let parent = f.parents.first().map(String::as_str).unwrap_or("");
            by_parent.entry(parent).or_default().push(f);
        }

        let mut reachable_map = BTreeMap::new();
        let mut folders = Vec::new();
        let mut queue = vec![layout.root.as_str()];
        let mut idx = 0;

        while idx < queue.len() {
            let parent = queue[idx];
            idx += 1;
            let Some(entries) = by_parent.get(parent) else {
                continue;
            };
            let mut sorted: Vec<&RemoteDriveFile> = entries.clone();
            sorted.sort_by(|a, b| a.name.cmp(&b.name).then_with(|| a.id.cmp(&b.id)));
            for file in sorted {
                if file.id == layout.root || reachable_map.contains_key(&file.id) {
                    continue;
                }
                reachable_map.insert(file.id.clone(), file.clone());
                if file.is_folder() {
                    queue.push(file.id.as_str());
                    folders.push(file.clone());
                }
            }
        }

        (reachable_map, folders)
    }

    #[allow(clippy::too_many_arguments)]
    async fn reconcile(
        &self,
        update: &InventoryUpdate,
        layout: &Layout,
        transport: &dyn DriveTransport,
        config: &DriveSyncConfig,
        scope: &str,
        pending: &[(i64, SyncOperation)],
        pulled_content_assets: &HashSet<Uuid>,
        after_content_seq: i64,
        captured_conflicts: &BTreeMap<String, RemoteDriveFile>,
        conflict_checkpoint_key: &str,
        remote_thumbnails: &HashMap<String, RemoteDriveFile>,
    ) -> CoreResult<ReconcileOutcome> {
        let is_mounted = transport.uses_mounted_path_ids();
        let mut pending_moves = HashSet::new();
        let mut pending_content = HashSet::new();
        let mut pending_folders = HashSet::new();
        let mut pending_deleted_drive_ids: HashMap<String, (Option<Uuid>, Option<String>)> =
            HashMap::new();
        let mut pending_deleted_folder_drive_ids = HashSet::new();

        for (_, op) in pending {
            match &op.change {
                SyncOperationChange::Asset(delta) if op.project_location != Some(false) => {
                    if delta.touches_location() {
                        pending_moves.insert(delta.id);
                    }
                    if delta.touches_content() {
                        pending_content.insert(delta.id);
                    }
                }
                SyncOperationChange::Folder(folder) if op.project_location != Some(false) => {
                    pending_folders.insert(folder.id);
                }
                SyncOperationChange::DeleteAsset { id, drive_id } => {
                    if let Some(did) = drive_id.as_deref().filter(|s| !s.is_empty()) {
                        pending_deleted_drive_ids
                            .entry(did.to_string())
                            .or_insert((Some(*id), None));
                    }
                    if is_mounted {
                        let key = format!("local.delete.asset.{}", format_swift_uuid(id));
                        if let Some(local) = self.db.state::<String>(&key)? {
                            pending_deleted_drive_ids.insert(local, (Some(*id), Some(key)));
                        }
                    }
                }
                SyncOperationChange::DeleteFolder { id, drive_id } => {
                    if let Some(did) = drive_id.as_deref().filter(|s| !s.is_empty()) {
                        pending_deleted_folder_drive_ids.insert(did.to_string());
                    }
                    if is_mounted {
                        let key = format!("local.delete.folder.{}", format_swift_uuid(id));
                        if let Some(local) = self.db.state::<String>(&key)? {
                            pending_deleted_folder_drive_ids.insert(local);
                        }
                    }
                }
                _ => {}
            }
        }

        // Clear stale path-based deletion markers once absent on the active remote root
        // (covers MountedVolume, iCloud Drive, WebDAV, and LocalFolder path-addressed backends).
        if transport.is_path_based_transport() {
            let (prefix, folder_prefix) = if is_mounted {
                (
                    format!("deleted.drive.{MOUNTED_PATH_ID_PREFIX}"),
                    format!("deleted.folder.drive.{MOUNTED_PATH_ID_PREFIX}"),
                )
            } else if transport.is_icloud_drive() {
                (
                    format!("deleted.drive.{ICLOUD_PATH_ID_PREFIX}"),
                    format!("deleted.folder.drive.{ICLOUD_PATH_ID_PREFIX}"),
                )
            } else {
                (
                    "deleted.drive.".to_string(),
                    "deleted.folder.drive.".to_string(),
                )
            };
            let belongs_to_current_path_root = |remote_id: &str| -> bool {
                if is_mounted {
                    return remote_id.starts_with(MOUNTED_PATH_ID_PREFIX);
                }
                if transport.is_icloud_drive() {
                    return remote_id.starts_with(ICLOUD_PATH_ID_PREFIX);
                }
                if !transport.accepts_remote_id(remote_id) {
                    return false;
                }
                if !layout.root.is_empty() && layout.root != crate::sync::DRIVE_ROOT_ID {
                    remote_id == layout.root || remote_id.starts_with(&format!("{}/", layout.root))
                } else {
                    remote_id.contains('/')
                }
            };
            let mut markers_to_clear: Vec<String> = Vec::new();
            for (key, _) in self.db.states_with_prefix::<bool>(&prefix)? {
                if let Some(remote_id) = key.strip_prefix("deleted.drive.") {
                    if belongs_to_current_path_root(remote_id)
                        && !update.current.files.contains_key(remote_id)
                        && !pending_deleted_drive_ids.contains_key(remote_id)
                    {
                        markers_to_clear.push(format!("deleted.identity.{remote_id}"));
                        markers_to_clear.push(key);
                    }
                }
            }
            for (key, _) in self.db.states_with_prefix::<bool>(&folder_prefix)? {
                if let Some(remote_id) = key.strip_prefix("deleted.folder.drive.") {
                    if belongs_to_current_path_root(remote_id)
                        && !update.current.files.contains_key(remote_id)
                        && !pending_deleted_folder_drive_ids.contains(remote_id)
                    {
                        markers_to_clear.push(key);
                    }
                }
            }
            let _ = self.db.clear_state_keys_batch(&markers_to_clear);
        }

        let deleted_folder_drive_ids: HashSet<String> = self
            .db
            .states_with_prefix::<bool>("deleted.folder.drive.")
            .unwrap_or_default()
            .into_iter()
            .filter_map(|(k, v)| {
                v.then(|| k.strip_prefix("deleted.folder.drive.").map(str::to_string))
                    .flatten()
            })
            .collect();
        let deleted_folder_paths: HashMap<String, DeletedFolderFingerprint> = self
            .db
            .states_with_prefix::<DeletedFolderFingerprint>("deleted.folder.path.")
            .unwrap_or_default()
            .into_iter()
            .filter_map(|(k, fp)| {
                k.strip_prefix("deleted.folder.path.")
                    .map(|p| (p.to_string(), fp))
            })
            .collect();

        let mut removed_file_ids = HashSet::new();
        let mut deleted_remote_folders_to_clean: Vec<(String, bool)> = Vec::new();

        // 1. Reconcile all remote folders in ONE batched SQLite transaction, skipping
        //    any folder previously deleted in Charkle so a fresh install never resurrects it.
        let folder_reconcile = self.db.reconcile_remote_folders_batch(
            &update.ordered_folders,
            &update.previous,
            &layout.inbox,
            &pending_folders,
            &pending_deleted_folder_drive_ids,
            &deleted_folder_drive_ids,
            &deleted_folder_paths,
            |fid| stable_uuid(&format!("folder:{fid}")),
        )?;
        let folder_ids = folder_reconcile.map;
        for id in folder_reconcile.skipped_pending {
            removed_file_ids.insert(id);
        }
        for (id, persist_marker) in folder_reconcile.skipped_deleted {
            removed_file_ids.insert(id.clone());
            if transport.accepts_remote_id(&id) {
                deleted_remote_folders_to_clean.push((id, persist_marker));
            }
        }

        // 2. Reconcile visible files using 4 bulk preloads instead of O(N) per-file SQLite queries.
        let mut discovered = 0usize;
        let mut discovered_ids = Vec::new();
        let mut renames = 0usize;
        let mut deferred_file_ids = HashSet::new();
        let linked_scopes: HashMap<String, String> = self
            .db
            .states_with_prefix::<String>("linked.scope.")
            .unwrap_or_default()
            .into_iter()
            .filter_map(|(k, v)| {
                k.strip_prefix("linked.scope.")
                    .map(|id| (id.to_string(), v))
            })
            .collect();
        let mut linked: HashMap<String, Uuid> = self
            .db
            .asset_drive_bindings()?
            .into_iter()
            .filter(|(_, aid)| {
                linked_scopes
                    .get(&format_swift_uuid(aid))
                    .is_none_or(|saved| saved == scope)
            })
            .collect();

        let pending_superseded_ids: HashSet<String> = self
            .db
            .state::<Vec<SupersededRemoteFile>>(&format!("{scope}.supersededRemotes"))
            .unwrap_or_default()
            .unwrap_or_default()
            .into_iter()
            .map(|s| s.file_id)
            .collect();

        let mut visible: Vec<&RemoteDriveFile> = update
            .current
            .files
            .values()
            .filter(|file| {
                if file.is_folder() {
                    return false;
                }
                if update.previous_deferred_file_ids.contains(&file.id) {
                    return true;
                }
                if update.previous.get(&file.id) != Some(*file) {
                    return true;
                }
                match linked.get(&file.id) {
                    Some(&id) => {
                        pulled_content_assets.contains(&id)
                            || self
                                .media
                                .thumbnail_url(id, ThumbnailTier::Grid520)
                                .is_none()
                    }
                    None => true,
                }
            })
            .collect();
        visible.sort_by(|a, b| a.id.cmp(&b.id));

        let all_local_assets = self.db.fetch_assets(
            &FilterCriteria {
                include_trashed: true,
                ..FilterCriteria::default()
            },
            None,
        )?;
        let assets_by_id: HashMap<Uuid, AssetRecord> =
            all_local_assets.into_iter().map(|a| (a.id, a)).collect();

        // Backfill `linked.scope.<uuid>` for legacy linked assets already confirmed present in
        // this scope's live inventory so subsequent zero-change fast-path checks stay warm.
        for (remote_id, &aid) in &linked {
            if update.current.files.contains_key(remote_id) {
                if let Some(asset) = assets_by_id.get(&aid) {
                    if asset.linked_original_path.is_some()
                        && !linked_scopes.contains_key(&format_swift_uuid(&aid))
                    {
                        self.record_linked_asset_scope(aid, scope);
                    }
                }
            }
        }

        let deleted_drive_ids: HashSet<String> = self
            .db
            .states_with_prefix::<bool>("deleted.drive.")
            .unwrap_or_default()
            .into_iter()
            .filter_map(|(k, v)| {
                v.then(|| k.strip_prefix("deleted.drive.").map(str::to_string))
                    .flatten()
            })
            .collect();
        let deleted_identities: HashMap<String, DeletedRemoteIdentity> = self
            .db
            .states_with_prefix::<DeletedRemoteIdentity>("deleted.identity.")
            .unwrap_or_default()
            .into_iter()
            .filter_map(|(k, ident)| {
                k.strip_prefix("deleted.identity.")
                    .map(|rid| (rid.to_string(), ident))
            })
            .collect();
        let deleted_content_by_asset: HashMap<Uuid, DeletedAssetFingerprint> = {
            let mut map: HashMap<Uuid, DeletedAssetFingerprint> = HashMap::new();
            for (_, fp) in self
                .db
                .states_with_prefix::<DeletedAssetFingerprint>("deleted.content.")
                .unwrap_or_default()
            {
                map.entry(fp.asset_id)
                    .and_modify(|existing| {
                        if fp.deleted_at > existing.deleted_at {
                            *existing = fp.clone();
                        }
                    })
                    .or_insert(fp);
            }
            map
        };
        let deleted_md5s: HashMap<String, DeletedAssetFingerprint> = self
            .db
            .states_with_prefix::<DeletedAssetFingerprint>("deleted.md5.")
            .unwrap_or_default()
            .into_iter()
            .filter_map(|(k, fp)| k.strip_prefix("deleted.md5.").map(|m| (m.to_string(), fp)))
            .collect();
        let remote_hidden_ids: HashSet<String> = self
            .db
            .states_with_prefix::<bool>("remote.hidden.")
            .unwrap_or_default()
            .into_iter()
            .filter_map(|(k, v)| {
                v.then(|| k.strip_prefix("remote.hidden.").map(str::to_string))
                    .flatten()
            })
            .collect();

        struct ConditionalTrashJob {
            file_id: String,
            precondition: RemoteDeletePrecondition,
            clear_path_markers: bool,
        }

        let mut download_jobs: Vec<(&RemoteDriveFile, Option<Uuid>, Option<AssetRecord>, bool)> =
            Vec::new();
        let mut conflict_download_ids: HashSet<String> = HashSet::new();
        let mut conflicts: Vec<SyncContentConflict> = Vec::new();
        let mut thumbnail_link_jobs: Vec<(&RemoteDriveFile, Option<Uuid>, AssetRecord)> =
            Vec::new();
        let mut location_updates: Vec<crate::db::library_db::RemoteLocationUpdate> = Vec::new();
        let mut remote_trash_from_deleted: Vec<ConditionalTrashJob> = Vec::new();
        let mut stale_markers_to_clear: Vec<String> = Vec::new();

        for file in visible {
            if pending_superseded_ids.contains(&file.id) {
                removed_file_ids.insert(file.id.clone());
                continue;
            }
            if let Some((pending_asset_id, local_delete_key)) =
                pending_deleted_drive_ids.get(&file.id)
            {
                if transport.is_path_based_transport() {
                    let expected_sha = deleted_identities
                        .get(&file.id)
                        .and_then(|ident| ident.sha256.as_deref())
                        .or_else(|| {
                            pending_asset_id.and_then(|aid| {
                                deleted_content_by_asset
                                    .get(&aid)
                                    .map(|fp| fp.sha256.as_str())
                            })
                        });
                    let matches_deleted = match expected_sha {
                        Some(sha) => match self
                            .remote_file_matches_sha256(&file.id, sha, transport)
                            .await
                        {
                            Ok(m) => m,
                            Err(CoreError::NotFound(_))
                            | Err(CoreError::Http {
                                status_code: 404, ..
                            }) => {
                                removed_file_ids.insert(file.id.clone());
                                continue;
                            }
                            Err(err) => return Err(err),
                        },
                        None => false,
                    };
                    if matches_deleted {
                        removed_file_ids.insert(file.id.clone());
                        continue;
                    }
                    // A different file now occupies this path: retire the stale path tombstone
                    // and preserve/reconcile the new content.
                    stale_markers_to_clear.push(format!("deleted.drive.{}", file.id));
                    stale_markers_to_clear.push(format!("deleted.identity.{}", file.id));
                    if let Some(local_key) = local_delete_key {
                        stale_markers_to_clear.push(local_key.clone());
                    }
                } else {
                    removed_file_ids.insert(file.id.clone());
                    continue;
                }
            }
            if deleted_drive_ids.contains(&file.id) {
                let ident = deleted_identities.get(&file.id);
                if transport.is_path_based_transport() {
                    let expected_sha = ident.and_then(|i| i.sha256.as_deref());
                    let matches_deleted = match expected_sha {
                        Some(sha) => match self
                            .remote_file_matches_sha256(&file.id, sha, transport)
                            .await
                        {
                            Ok(m) => m,
                            Err(CoreError::NotFound(_))
                            | Err(CoreError::Http {
                                status_code: 404, ..
                            }) => {
                                stale_markers_to_clear.push(format!("deleted.drive.{}", file.id));
                                stale_markers_to_clear
                                    .push(format!("deleted.identity.{}", file.id));
                                removed_file_ids.insert(file.id.clone());
                                continue;
                            }
                            Err(err) => return Err(err),
                        },
                        None => false,
                    };
                    if matches_deleted {
                        if transport.accepts_remote_id(&file.id) {
                            remote_trash_from_deleted.push(ConditionalTrashJob {
                                file_id: file.id.clone(),
                                precondition: RemoteDeletePrecondition {
                                    parent_id: file.parents.first().cloned(),
                                    expected_sha256: expected_sha.map(str::to_string),
                                    expected_md5: ident
                                        .and_then(|i| i.md5.clone())
                                        .or_else(|| file.md5_checksum.clone()),
                                    expected_size: file.size,
                                    expected_modified_time: file.modified_time,
                                },
                                clear_path_markers: true,
                            });
                        } else {
                            removed_file_ids.insert(file.id.clone());
                        }
                        continue;
                    }
                    // Different content occupies the deleted path (e.g. new owner C): drop the
                    // stale path tombstone immediately and preserve the new file.
                    stale_markers_to_clear.push(format!("deleted.drive.{}", file.id));
                    stale_markers_to_clear.push(format!("deleted.identity.{}", file.id));
                } else {
                    if transport.accepts_remote_id(&file.id) {
                        let expected_sha = ident.and_then(|i| i.sha256.clone());
                        let expected_md5 = ident.and_then(|i| i.md5.clone());
                        if expected_sha.is_some() || expected_md5.is_some() {
                            remote_trash_from_deleted.push(ConditionalTrashJob {
                                file_id: file.id.clone(),
                                precondition: RemoteDeletePrecondition {
                                    parent_id: file.parents.first().cloned(),
                                    expected_sha256: expected_sha,
                                    expected_md5,
                                    expected_size: ident.and_then(|i| i.bytes),
                                    expected_modified_time: None,
                                },
                                clear_path_markers: false,
                            });
                        } else if let Some(ref md5) = file.md5_checksum {
                            if let Some(deleted) = deleted_md5s.get(md5).filter(|d| {
                                !d.sha256.is_empty()
                                    && d.md5
                                        .as_deref()
                                        .is_some_and(|m| m.eq_ignore_ascii_case(md5))
                            }) {
                                match self
                                    .remote_file_matches_sha256(
                                        &file.id,
                                        &deleted.sha256,
                                        transport,
                                    )
                                    .await
                                {
                                    Ok(true) => {
                                        remote_trash_from_deleted.push(ConditionalTrashJob {
                                            file_id: file.id.clone(),
                                            precondition: RemoteDeletePrecondition {
                                                parent_id: file.parents.first().cloned(),
                                                expected_sha256: Some(deleted.sha256.clone()),
                                                expected_md5: deleted.md5.clone(),
                                                expected_size: file.size,
                                                expected_modified_time: file.modified_time,
                                            },
                                            clear_path_markers: false,
                                        });
                                    }
                                    Ok(false) => {
                                        removed_file_ids.insert(file.id.clone());
                                    }
                                    Err(CoreError::NotFound(_))
                                    | Err(CoreError::Http {
                                        status_code: 404, ..
                                    }) => {
                                        removed_file_ids.insert(file.id.clone());
                                    }
                                    Err(err) => return Err(err),
                                }
                            } else {
                                // Legacy identity-less tombstone: never self-certify remote deletion
                                // using the current remote file's own metadata.
                                removed_file_ids.insert(file.id.clone());
                            }
                        } else {
                            removed_file_ids.insert(file.id.clone());
                        }
                    } else {
                        removed_file_ids.insert(file.id.clone());
                    }
                    continue;
                }
            }
            if is_likely_incomplete_zero_byte_media(file) {
                deferred_file_ids.insert(file.id.clone());
                continue;
            }

            let previous = update.previous.get(&file.id);
            let folder_id = file
                .parents
                .first()
                .and_then(|pid| folder_ids.get(pid).copied());
            let existing = linked
                .get(&file.id)
                .and_then(|aid| assets_by_id.get(aid))
                .cloned();

            // Keep queued local content. A divergent remote save of a bound non-bookmark becomes
            // a separate conflict asset so neither device's bytes are lost before replacement.
            if let Some(ref existing_asset) = existing {
                if pending_content.contains(&existing_asset.id) {
                    let remote_differs = content_changed(previous, file, Some(existing_asset))
                        || (previous.is_none()
                            && !existing_asset.content_hash.is_empty()
                            && match self
                                .remote_file_matches_sha256(
                                    &file.id,
                                    &existing_asset.content_hash,
                                    transport,
                                )
                                .await
                            {
                                Ok(same) => !same,
                                Err(_) => true,
                            });
                    if existing_asset.media_kind != MediaKind::WebBookmark
                        && remote_differs
                        && captured_conflicts
                            .get(&file.id)
                            .is_none_or(|cap| content_changed(Some(cap), file, None))
                    {
                        conflict_download_ids.insert(file.id.clone());
                        download_jobs.push((
                            file,
                            existing_asset.folder_id,
                            Some(existing_asset.clone()),
                            true,
                        ));
                    }
                    continue;
                }
            }

            if existing.is_none()
                && !linked.contains_key(&file.id)
                && !assets_by_id
                    .values()
                    .any(|a| a.drive_file_id.as_deref() == Some(file.id.as_str()))
                && self.db.asset_by_drive_id(&file.id)?.is_none()
            {
                if let Some(ref md5) = file.md5_checksum {
                    if !md5.is_empty() {
                        if let Some(deleted) = deleted_md5s.get(md5) {
                            if !deleted.sha256.is_empty()
                                && deleted
                                    .md5
                                    .as_deref()
                                    .is_some_and(|m| m.eq_ignore_ascii_case(md5))
                                && self.db.assets_by_content_hash(&deleted.sha256)?.is_empty()
                            {
                                let sha_matches = match self
                                    .remote_file_matches_sha256(
                                        &file.id,
                                        &deleted.sha256,
                                        transport,
                                    )
                                    .await
                                {
                                    Ok(matched) => matched,
                                    Err(CoreError::NotFound(_))
                                    | Err(CoreError::Http {
                                        status_code: 404, ..
                                    }) => {
                                        removed_file_ids.insert(file.id.clone());
                                        continue;
                                    }
                                    Err(err) => return Err(err),
                                };
                                if sha_matches {
                                    if transport.accepts_remote_id(&file.id) {
                                        remote_trash_from_deleted.push(ConditionalTrashJob {
                                            file_id: file.id.clone(),
                                            precondition: RemoteDeletePrecondition {
                                                parent_id: file.parents.first().cloned(),
                                                expected_sha256: Some(deleted.sha256.clone()),
                                                expected_md5: deleted
                                                    .md5
                                                    .clone()
                                                    .or_else(|| file.md5_checksum.clone()),
                                                expected_size: file.size,
                                                expected_modified_time: file.modified_time,
                                            },
                                            clear_path_markers: transport.is_path_based_transport(),
                                        });
                                    } else {
                                        removed_file_ids.insert(file.id.clone());
                                    }
                                    continue;
                                }
                            }
                        }
                    }
                }
            }

            let is_retry = update.previous_deferred_file_ids.contains(&file.id);
            let local_cache_stale = existing.as_ref().is_some_and(|ex| {
                self.media
                    .stored_original(ex)
                    .and_then(|path| MediaPipeline::digests(&path).ok())
                    .is_some_and(|digests| {
                        (!ex.content_hash.is_empty() && digests.sha256 != ex.content_hash)
                            || file
                                .md5_checksum
                                .as_deref()
                                .filter(|m| !m.is_empty())
                                .is_some_and(|remote_md5| {
                                    !remote_md5.eq_ignore_ascii_case(&digests.md5)
                                })
                    })
            });
            let rotated_remote_needs_refresh = !transport.is_path_based_transport()
                && previous.is_none()
                && !update.previous.is_empty()
                && existing.as_ref().is_some_and(|ex| {
                    let thumb_key = format!("{}.jpg", ex.id.hyphenated());
                    !config.sync_thumbnails || !remote_thumbnails.contains_key(&thumb_key)
                });
            let changed_content = is_retry
                || local_cache_stale
                || rotated_remote_needs_refresh
                || content_changed(previous, file, existing.as_ref());
            if let Some(ref existing_asset) = existing {
                if !changed_content {
                    // Only enqueue a SQLite location update if a genuinely newer Drive-side rename/move
                    // or hidden-trash restoration occurred. On a fresh install (`previous.is_none()`),
                    // trust authoritative `.charkle/ops/` metadata instead of reverting trashed/moved items.
                    if !pending_moves.contains(&existing_asset.id) {
                        let remote_name = original_name(file);
                        let unhide_needs_update = remote_hidden_ids.contains(&file.id);
                        let (name_needs_update, folder_needs_update) = if let Some(prev) = previous
                        {
                            (
                                prev.name.as_str() != file.name.as_str()
                                    && existing_asset.file_name != remote_name,
                                prev.parents != file.parents
                                    && existing_asset.folder_id != folder_id,
                            )
                        } else if !existing_asset.is_trashed
                            && file.modified_time.is_some_and(|remote_mod| {
                                remote_mod
                                    > existing_asset.updated_at + chrono::Duration::seconds(2)
                            })
                        {
                            (
                                existing_asset.file_name != remote_name,
                                existing_asset.folder_id != folder_id
                                    && (folder_id.is_some() || existing_asset.folder_id.is_none()),
                            )
                        } else {
                            (false, false)
                        };
                        if name_needs_update || folder_needs_update || unhide_needs_update {
                            location_updates.push(crate::db::library_db::RemoteLocationUpdate {
                                asset_id: existing_asset.id,
                                drive_id: file.id.clone(),
                                new_filename: name_needs_update.then_some(remote_name),
                                new_folder_id: folder_id,
                                update_folder: folder_needs_update,
                                clear_hidden: unhide_needs_update,
                            });
                        }
                    }
                    let thumb_key = format!("{}.jpg", existing_asset.id.hyphenated());
                    if existing_asset.is_trashed
                        || self
                            .media
                            .thumbnail_url(existing_asset.id, ThumbnailTier::Grid520)
                            .is_some()
                        || remote_thumbnails.contains_key(&thumb_key)
                    {
                        continue;
                    }
                    if let Some(cached) = self.media.cached_original(existing_asset) {
                        let rendered = self
                            .media
                            .refresh_from_file(existing_asset.clone(), &cached)
                            .await?;
                        let _ = self.persist_remote_media(
                            rendered,
                            Some(existing_asset),
                            None,
                            config,
                            after_content_seq,
                            false,
                        )?;
                        continue;
                    }
                    // Fast-path for already-synced assets missing `.charkle/thumbnails/<uuid>.jpg`:
                    // fetch Google Drive's server-generated thumbnail (~40ms) instead of multi-MB original.
                    if file.thumbnail_link.is_some() {
                        thumbnail_link_jobs.push((file, folder_id, existing_asset.clone()));
                        continue;
                    }
                }
            }
            download_jobs.push((file, folder_id, existing, false));
        }

        if !remote_trash_from_deleted.is_empty() {
            let trash_concurrency = concurrency_limit(transport, 6);
            let trash_results = run_bounded(
                remote_trash_from_deleted,
                trash_concurrency,
                |job| async move {
                    let trashed = transport
                        .trash_file_if_matches(&job.file_id, &job.precondition)
                        .await?;
                    Ok::<_, CoreError>((job.file_id, trashed, job.clear_path_markers))
                },
            )
            .await;
            for res in trash_results {
                let (fid, trashed, clear_path_markers) = res?;
                if trashed {
                    removed_file_ids.insert(fid.clone());
                    if clear_path_markers {
                        stale_markers_to_clear.push(format!("deleted.drive.{fid}"));
                        stale_markers_to_clear.push(format!("deleted.identity.{fid}"));
                    }
                } else {
                    // Remote object no longer matches the deleted tombstone: retire stale
                    // `deleted.drive.*` markers on ALL transports so the newer remote version
                    // reconciles cleanly on the next pass instead of looping in `deferred_file_ids`.
                    deferred_file_ids.insert(fid.clone());
                    stale_markers_to_clear.push(format!("deleted.drive.{fid}"));
                    stale_markers_to_clear.push(format!("deleted.identity.{fid}"));
                }
            }
        }
        if !stale_markers_to_clear.is_empty() {
            let _ = self.db.clear_state_keys_batch(&stale_markers_to_clear);
        }

        if !location_updates.is_empty() {
            renames += self
                .db
                .apply_remote_location_updates_batch(&location_updates)?;
        }

        // Phase 1.5: fast 12-way parallel Google Drive `thumbnailLink` hydration for already-synced
        // assets lacking `.charkle/thumbnails/<uuid>.jpg`.
        if !thumbnail_link_jobs.is_empty() {
            let thumb_concurrency = concurrency_limit(transport, 12);
            let fallback_results = run_bounded(
                thumbnail_link_jobs,
                thumb_concurrency,
                |(file, folder_id, existing_asset)| async move {
                    let ok = match transport.download_thumbnail_data(file, 640).await {
                        Ok(Some(raw_bytes)) => {
                            if let Some(jpeg) = normalized_thumbnail_jpeg(&raw_bytes, 520) {
                                self.media
                                    .write_thumbnail_bytes(
                                        existing_asset.id,
                                        ThumbnailTier::Grid520,
                                        &jpeg,
                                    )
                                    .is_ok()
                            } else {
                                false
                            }
                        }
                        _ => false,
                    };
                    (file, folder_id, existing_asset, ok)
                },
            )
            .await;

            let mut hydrated_ids = Vec::new();
            for (file, folder_id, existing_asset, ok) in fallback_results {
                if ok {
                    hydrated_ids.push(existing_asset.id);
                } else {
                    download_jobs.push((file, folder_id, Some(existing_asset), false));
                }
            }
            if !hydrated_ids.is_empty() {
                self.notify_progressive_thumbnails(hydrated_ids);
            }
        }

        // Phase 2: bounded parallel remote download + thumbnail rendering (up to 6 concurrent)
        if !download_jobs.is_empty() {
            self.reveal_progress_if_silent().await;
            let dl_concurrency = concurrency_limit(transport, 6);
            let total_downloads = download_jobs.len();
            self.update_progress(
                Some(SyncPhase::Downloading {
                    completed: 0,
                    total: total_downloads,
                }),
                Some(format!("并行拉取 {total_downloads} 项素材…")),
                Some(0.48),
            )
            .await;

            let mut completed_downloads = 0usize;
            let mut since_last_progressive = 0usize;
            let mut last_progressive_at = Instant::now();
            let mut fatal_error: Option<CoreError> = None;
            let mut unpreserved_conflict_name: Option<String> = None;
            let mut pending_deleted_locally: Vec<(String, RemoteDeletePrecondition)> = Vec::new();
            let current_inv = &update.current;

            run_bounded_stream(
                download_jobs,
                dl_concurrency,
                |(file, folder_id, existing, is_conflict)| async move {
                    let stage_dir = self.media.staging.join(format!(
                        "remote-{}-{}",
                        format_swift_uuid(&stable_uuid(&file.id)),
                        &Uuid::new_v4().simple().to_string()[..8]
                    ));
                    let res = self
                        .download_and_ingest_remote(
                            file,
                            folder_id,
                            existing.as_ref(),
                            current_inv,
                            transport,
                            config,
                            &stage_dir,
                            is_conflict,
                            after_content_seq,
                            conflict_checkpoint_key,
                        )
                        .await;
                    let _ = fs::remove_dir_all(&stage_dir);
                    (file, res)
                },
                |(file, res)| {
                    if fatal_error.is_some() {
                        return;
                    }
                    completed_downloads += 1;
                    match res {
                        Ok(RemoteIngestOutcome::Conflict(conflict)) => {
                            conflicts.push(conflict);
                        }
                        Ok(RemoteIngestOutcome::Saved {
                            saved,
                            had_existing,
                            previous_file_name,
                            previous_folder_id,
                        }) => {
                            linked.insert(file.id.clone(), saved.id);
                            if !had_existing
                                && (saved.id == stable_uuid(&format!("asset:{}", file.id))
                                    || transport.is_path_based_transport())
                            {
                                discovered += 1;
                                discovered_ids.push(saved.id);
                            }
                            if had_existing
                                && (previous_file_name.as_deref() != Some(saved.file_name.as_str())
                                    || previous_folder_id != saved.folder_id)
                            {
                                renames += 1;
                            }
                            since_last_progressive += 1;
                            let now = Instant::now();
                            if since_last_progressive >= 12
                                || now.duration_since(last_progressive_at)
                                    >= Duration::from_millis(800)
                            {
                                since_last_progressive = 0;
                                last_progressive_at = now;
                                self.notify_progressive_metadata(false);
                            }
                        }
                        Ok(RemoteIngestOutcome::Skipped) => {}
                        Ok(RemoteIngestOutcome::DeletedLocally(precondition)) => {
                            pending_deleted_locally.push((file.id.clone(), precondition));
                        }
                        Err(err) => {
                            if conflict_download_ids.contains(&file.id) {
                                unpreserved_conflict_name.get_or_insert_with(|| file.name.clone());
                                deferred_file_ids.insert(file.id.clone());
                            } else if is_fatal_sync_error(&err) {
                                fatal_error = Some(err);
                            } else {
                                deferred_file_ids.insert(file.id.clone());
                            }
                        }
                    }
                },
            )
            .await;

            if let Some(err) = fatal_error {
                return Err(err);
            }
            if let Some(name) = unpreserved_conflict_name {
                return Err(CoreError::InvalidOperation(format!(
                    "无法保留「{name}」的云端冲突版本。请重试同步。"
                )));
            }
            if !pending_deleted_locally.is_empty() {
                for (fid, pre) in pending_deleted_locally {
                    if transport.accepts_remote_id(&fid) {
                        if transport.trash_file_if_matches(&fid, &pre).await? {
                            removed_file_ids.insert(fid);
                        } else {
                            deferred_file_ids.insert(fid);
                        }
                    } else {
                        removed_file_ids.insert(fid);
                    }
                }
            }
            if since_last_progressive > 0 {
                self.notify_progressive_metadata(false);
            }
            self.update_progress(
                Some(SyncPhase::Downloading {
                    completed: completed_downloads,
                    total: total_downloads,
                }),
                Some(format!(
                    "已完成素材拉取 ({completed_downloads}/{total_downloads})"
                )),
                Some(0.66),
            )
            .await;
        }

        // Phase 2.5: After both Phase 1 and Phase 2 have trashed any deleted remote files, safely
        // clean up leftover deleted remote folders (deepest-first, strictly only when empty).
        if !deleted_remote_folders_to_clean.is_empty() {
            let folder_ids_to_clean: Vec<String> = deleted_remote_folders_to_clean
                .iter()
                .map(|(id, _)| id.clone())
                .collect();
            let trashed_folder_ids = Self::trash_empty_folders_deepest_first(
                &folder_ids_to_clean,
                &update.current.files,
                transport,
            )
            .await?;
            let persist_ids: Vec<String> = deleted_remote_folders_to_clean
                .iter()
                .filter(|(id, persist)| *persist && trashed_folder_ids.contains(id))
                .map(|(id, _)| id.clone())
                .collect();
            let _ = self
                .db
                .mark_deleted_folder_drive_markers_batch(&persist_ids);
            for fid in trashed_folder_ids {
                removed_file_ids.insert(fid);
            }
        }

        // Phase 3: soft-trash assets whose remote files disappeared
        for (id, gone) in &update.previous {
            if gone.is_folder() || update.current.files.contains_key(id) {
                continue;
            }
            let Some(&asset_id) = linked.get(id) else {
                continue;
            };
            if pending_moves.contains(&asset_id) {
                continue;
            }
            if let Some(mut asset) = self.db.asset(asset_id)? {
                if asset.drive_file_id.as_deref() == Some(id.as_str()) && !asset.is_trashed {
                    asset.is_trashed = true;
                    self.db
                        .set_state(&format!("remote.hidden.{id}"), Some(&true))?;
                    let _ = self.db.save_asset_locally(&asset, false)?;
                }
            }
        }

        Ok(ReconcileOutcome {
            discovered,
            discovered_ids,
            renames,
            deferred_file_ids,
            removed_file_ids,
            conflicts,
        })
    }

    #[allow(clippy::too_many_arguments)]
    async fn download_and_ingest_remote(
        &self,
        file: &RemoteDriveFile,
        folder_id: Option<Uuid>,
        existing: Option<&AssetRecord>,
        current: &SavedInventory,
        transport: &dyn DriveTransport,
        config: &DriveSyncConfig,
        stage_dir: &Path,
        is_conflict: bool,
        after_content_seq: i64,
        conflict_checkpoint_key: &str,
    ) -> CoreResult<RemoteIngestOutcome> {
        fs::create_dir_all(stage_dir)?;
        let is_google_doc = file.mime_type.starts_with("application/vnd.google-apps.");
        let filename = original_name(file);
        let ext: String = Path::new(&filename)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .chars()
            .filter(|c| c.is_ascii_alphanumeric())
            .collect();
        let temp_path = stage_dir.join(if ext.is_empty() {
            "content".to_string()
        } else {
            format!("content.{ext}")
        });

        transport.download_remote_file(file, &temp_path).await?;
        let digests = MediaPipeline::digests(&temp_path)?;

        if is_conflict {
            let Some(existing_asset) = existing else {
                return Ok(RemoteIngestOutcome::Skipped);
            };
            if digests.sha256 == existing_asset.content_hash {
                return Ok(RemoteIngestOutcome::Skipped);
            }
            let mime = if is_google_doc {
                "application/pdf".to_string()
            } else {
                file.mime_type.clone()
            };
            let natural_title = file_stem_or_full(&filename);
            let mut copy = AssetRecord::new(&natural_title, &filename);
            copy.id = Uuid::new_v4();
            copy.created_at = file.modified_time.unwrap_or_else(Utc::now);
            copy.drive_file_id = None;
            copy.folder_id = existing_asset.folder_id;
            copy.media_kind = MediaKind::detect(&ext, Some(&mime));
            copy.mime_type = mime;
            copy.content_hash = digests.sha256;
            copy.file_size_bytes = digests.bytes;

            let rendered = self.media.refresh_from_file(copy, &temp_path).await?;
            let persisted = self.db.persist_conflict_tx(
                existing_asset.id,
                file,
                &rendered,
                config.sync_thumbnails,
                conflict_checkpoint_key,
                |target| {
                    let _ = self.media.install_original(&temp_path, target, true)?;
                    Ok(())
                },
                |latest| {
                    self.media
                        .cached_original(latest)
                        .and_then(|p| fs::metadata(p).ok())
                        .and_then(|m| m.modified().ok())
                        .map(DateTime::<Utc>::from)
                },
            );
            return match persisted {
                Ok(Some(conflict)) => Ok(RemoteIngestOutcome::Conflict(conflict)),
                Ok(None) => {
                    self.media.remove_files_for_asset(&rendered);
                    Ok(RemoteIngestOutcome::Skipped)
                }
                Err(err) => {
                    self.media.remove_files_for_asset(&rendered);
                    Err(err)
                }
            };
        }

        let matching: Option<AssetRecord> = if let Some(ex) = existing {
            Some(ex.clone())
        } else {
            let same_hash = self.db.assets_by_content_hash(&digests.sha256)?;
            let primary_matches: Vec<AssetRecord> = same_hash
                .iter()
                .filter(|a| {
                    (a.drive_file_id.is_none()
                        && a.file_name == filename
                        && a.folder_id == folder_id)
                        || a.drive_file_id
                            .as_ref()
                            .is_some_and(|did| !current.files.contains_key(did))
                })
                .cloned()
                .collect();
            if primary_matches.len() == 1 {
                primary_matches.into_iter().next()
            } else {
                let exact: Vec<AssetRecord> = primary_matches
                    .into_iter()
                    .filter(|a| a.file_name == filename && a.folder_id == folder_id)
                    .collect();
                if exact.len() == 1 {
                    exact.into_iter().next()
                } else {
                    // Also bind unbound local records (e.g. synced via mounted drive or soft-trashed
                    // when a folder was deleted) whose fileName or conflict-suffixed name matches,
                    // so a fresh install never resurrects a soft-trashed asset as a brand-new live copy.
                    let unbound: Vec<AssetRecord> = same_hash
                        .into_iter()
                        .filter(|a| a.drive_file_id.is_none())
                        .collect();
                    let by_name_or_conflict: Vec<AssetRecord> = unbound
                        .iter()
                        .filter(|cand| {
                            if cand.file_name.eq_ignore_ascii_case(&filename) {
                                return true;
                            }
                            let short = format_swift_uuid(&cand.id)[..8].to_lowercase();
                            let alt = conflict_file_name(&cand.file_name, &short, 1);
                            alt.eq_ignore_ascii_case(&filename)
                        })
                        .cloned()
                        .collect();
                    if by_name_or_conflict.len() == 1 {
                        by_name_or_conflict.into_iter().next()
                    } else {
                        let unbound_trashed: Vec<AssetRecord> =
                            unbound.into_iter().filter(|a| a.is_trashed).collect();
                        if unbound_trashed.len() == 1 {
                            unbound_trashed.into_iter().next()
                        } else {
                            None
                        }
                    }
                }
            }
        };

        if matching.is_none()
            && self
                .db
                .state::<DeletedAssetFingerprint>(&format!("deleted.content.{}", digests.sha256))?
                .is_some()
            && self.db.assets_by_content_hash(&digests.sha256)?.is_empty()
        {
            return Ok(RemoteIngestOutcome::DeletedLocally(
                RemoteDeletePrecondition {
                    parent_id: file.parents.first().cloned(),
                    expected_sha256: Some(digests.sha256),
                    expected_md5: (!digests.md5.is_empty())
                        .then_some(digests.md5)
                        .or_else(|| file.md5_checksum.clone()),
                    expected_size: file.size,
                    expected_modified_time: file.modified_time,
                },
            ));
        }

        let mut id = matching
            .as_ref()
            .map(|m| m.id)
            .unwrap_or_else(|| stable_uuid(&format!("asset:{}", file.id)));
        if self.db.is_tombstoned("asset", id)? {
            if matching.is_none() && transport.is_path_based_transport() {
                id = Uuid::new_v4();
            } else {
                return Ok(RemoteIngestOutcome::Skipped);
            }
        }

        let mime = if is_google_doc {
            "application/pdf".to_string()
        } else {
            file.mime_type.clone()
        };
        let natural_title = file_stem_or_full(&filename);
        let mut asset = matching.clone().unwrap_or_else(|| {
            let mut created = AssetRecord::new(&natural_title, &filename);
            created.id = id;
            created.created_at = file.modified_time.unwrap_or_else(Utc::now);
            created
        });
        if asset.title == file_stem_or_full(&asset.file_name) {
            asset.title = natural_title;
        }
        asset.file_name = filename;
        asset.drive_file_id = Some(file.id.clone());
        asset.folder_id = folder_id;
        if asset.media_kind != MediaKind::WebBookmark {
            asset.media_kind = MediaKind::detect(&ext, Some(&mime));
        }
        asset.mime_type = mime;
        asset.content_hash = digests.sha256;
        asset.file_size_bytes = digests.bytes;

        let rendered = self.media.refresh_from_file(asset, &temp_path).await?;
        let saved = self.persist_remote_media(
            rendered,
            matching.as_ref(),
            Some(&temp_path),
            config,
            after_content_seq,
            true,
        )?;

        match saved {
            Some(saved_asset) => Ok(RemoteIngestOutcome::Saved {
                saved: Box::new(saved_asset),
                had_existing: existing.is_some(),
                previous_file_name: existing.map(|e| e.file_name.clone()),
                previous_folder_id: existing.and_then(|e| e.folder_id),
            }),
            None => Ok(RemoteIngestOutcome::Skipped),
        }
    }

    fn persist_remote_media(
        &self,
        result: AssetRecord,
        matching: Option<&AssetRecord>,
        temporary: Option<&Path>,
        config: &DriveSyncConfig,
        after_content_seq: i64,
        move_temp: bool,
    ) -> CoreResult<Option<AssetRecord>> {
        self.db.persist_remote_media_after_seq_tx(
            &result,
            matching,
            config.sync_thumbnails,
            after_content_seq,
            |merged| {
                if let Some(temp_path) = temporary {
                    let _ = self.media.install_original(temp_path, merged, move_temp)?;
                    Ok(true)
                } else {
                    Ok(false)
                }
            },
        )
    }

    fn is_asset_remote_id_compatible(id: &str, transport: &dyn DriveTransport) -> bool {
        if id.is_empty() || !transport.accepts_remote_id(id) {
            return false;
        }
        // WebDAV asset remote IDs are always `<root>/.../<filename>`, whereas opaque cloud IDs
        // (e.g. Google Drive) contain no path separator.
        if transport.is_path_based_transport()
            && !transport.is_mounted_volume()
            && !transport.is_icloud_drive()
            && !id.contains('/')
        {
            return false;
        }
        true
    }

    fn record_linked_asset_scope(&self, asset_id: Uuid, scope: &str) {
        let key = format!("linked.scope.{}", format_swift_uuid(&asset_id));
        let _ = self.db.set_state(&key, Some(&scope.to_string()));
    }

    fn linked_asset_bound_in_scope(
        &self,
        asset: &AssetRecord,
        transport: &dyn DriveTransport,
        expected_scope: Option<&str>,
        inventory_files: Option<&BTreeMap<String, RemoteDriveFile>>,
    ) -> bool {
        let Some(did) = asset.drive_file_id.as_deref() else {
            return false;
        };
        if !Self::is_asset_remote_id_compatible(did, transport) {
            return false;
        }
        if let Some(scope) = expected_scope {
            let key = format!("linked.scope.{}", format_swift_uuid(&asset.id));
            let saved_scope: Option<String> = self.db.state(&key).ok().flatten();
            return match saved_scope.as_deref() {
                Some(saved) if saved != scope => false,
                Some(_) => inventory_files.is_none_or(|files| files.contains_key(did)),
                None => inventory_files.is_some_and(|files| files.contains_key(did)),
            };
        }
        true
    }

    fn unbound_cloud_linked_asset_ids(
        &self,
        transport: &dyn DriveTransport,
        expected_scope: Option<&str>,
        inventory_files: Option<&BTreeMap<String, RemoteDriveFile>>,
    ) -> CoreResult<Vec<Uuid>> {
        let linked_active = self.db.linked_active_assets()?;
        let mut result = Vec::new();
        for asset in linked_active {
            if asset.linked_original_path.is_none() || asset.is_trashed {
                continue;
            }
            if self.linked_asset_bound_in_scope(&asset, transport, expected_scope, inventory_files)
            {
                continue;
            }
            if let Some(path) = self.media.cached_original(&asset) {
                if fs::File::open(&path).is_ok() {
                    if self.media.stored_original(&asset).is_none() {
                        let clean = MediaPipeline::strip_windows_verbatim_prefix(&path);
                        let clean_str = clean.to_string_lossy();
                        if asset.linked_original_path.as_deref() != Some(clean_str.as_ref()) {
                            let _ = self
                                .db
                                .set_linked_original_path_locally(asset.id, clean_str.as_ref());
                        }
                    }
                    result.push(asset.id);
                }
            }
        }
        Ok(result)
    }

    fn snapshot_file_for_upload(&self, source: &Path) -> CoreResult<UploadSnapshot> {
        let staged = self
            .media
            .staging
            .join(format!("upload-snapshot-{}.tmp", Uuid::new_v4().simple()));
        match MediaPipeline::snapshot_file_with_digests(source, &staged) {
            Ok(digests) => Ok(UploadSnapshot {
                path: staged,
                digests,
            }),
            Err(err) => {
                let _ = fs::remove_file(&staged);
                Err(err)
            }
        }
    }

    async fn verify_uploaded_file(
        &self,
        uploaded: &RemoteDriveFile,
        expected: &crate::media::FileDigests,
        transport: &dyn DriveTransport,
        trash_on_mismatch: bool,
    ) -> CoreResult<()> {
        if let Some(remote_md5) = uploaded.md5_checksum.as_deref().filter(|m| !m.is_empty()) {
            if !remote_md5.eq_ignore_ascii_case(&expected.md5) {
                if trash_on_mismatch && transport.accepts_remote_id(&uploaded.id) {
                    let _ = Self::trash_if_present(&uploaded.id, transport).await;
                }
                return Err(CoreError::InvalidPayload(format!(
                    "上传的原文件摘要校验不一致：本地 MD5={}，远端 MD5={remote_md5}",
                    expected.md5
                )));
            }
            return Ok(());
        }
        let matched = self
            .remote_file_matches_sha256(&uploaded.id, &expected.sha256, transport)
            .await;
        match matched {
            Ok(true) => Ok(()),
            Ok(false) => {
                if trash_on_mismatch && transport.accepts_remote_id(&uploaded.id) {
                    let _ = Self::trash_if_present(&uploaded.id, transport).await;
                }
                Err(CoreError::InvalidPayload(format!(
                    "上传的原文件摘要校验不一致：本地 SHA-256={} 与远端字节不符",
                    expected.sha256
                )))
            }
            Err(err) => {
                if trash_on_mismatch && transport.accepts_remote_id(&uploaded.id) {
                    let _ = Self::trash_if_present(&uploaded.id, transport).await;
                }
                Err(err)
            }
        }
    }

    async fn upload_physical(
        &self,
        operations: &[SyncOperation],
        layout: &Layout,
        transport: &dyn DriveTransport,
        scope: &str,
        options: &SyncExecutionOptions,
        cloud_links: Option<Vec<Uuid>>,
    ) -> CoreResult<UploadPhysicalOutcome> {
        let is_mounted = transport.uses_mounted_path_ids();
        let mut changed_folders = HashSet::new();
        let mut moved_assets = HashSet::new();
        let mut changed_content = HashSet::new();
        let is_cloud = cloud_links.is_some();
        let cloud_link_ids: HashSet<Uuid> = cloud_links.unwrap_or_default().into_iter().collect();
        let mut visited_assets: HashSet<Uuid> = cloud_link_ids.clone();
        let mut removed_files: HashMap<String, (Option<Uuid>, Option<String>)> = HashMap::new();
        let mut removed_folders = HashSet::new();
        let mut renamed_prefixes: Vec<(String, String)> = Vec::new();
        let mut moved_files: Vec<(String, RemoteDriveFile)> = Vec::new();
        let mut unprojected_content_assets: HashSet<Uuid> = HashSet::new();
        let mut superseded_remote_files: Vec<SupersededRemoteFile> = Vec::new();

        for op in operations {
            if op.project_location == Some(false) {
                continue;
            }
            match &op.change {
                SyncOperationChange::Folder(f) => {
                    changed_folders.insert(f.id);
                }
                SyncOperationChange::Asset(delta) => {
                    visited_assets.insert(delta.id);
                    if delta.touches_location() {
                        moved_assets.insert(delta.id);
                    }
                    if delta.touches_content() {
                        changed_content.insert(delta.id);
                    }
                }
                SyncOperationChange::DeleteAsset { id, drive_id } => {
                    if let Some(did) = drive_id.as_deref().filter(|s| !s.is_empty()) {
                        removed_files
                            .entry(did.to_string())
                            .or_insert((Some(*id), None));
                    } else if is_mounted {
                        let key = format!("local.delete.asset.{}", format_swift_uuid(id));
                        if let Some(local) = self.db.state::<String>(&key)? {
                            removed_files.insert(local, (Some(*id), Some(key)));
                        }
                    }
                }
                SyncOperationChange::DeleteFolder { id, drive_id } => {
                    if let Some(did) = drive_id {
                        removed_folders.insert(did.clone());
                    } else if is_mounted {
                        let key = format!("local.delete.folder.{}", format_swift_uuid(id));
                        if let Some(local) = self.db.state::<String>(&key)? {
                            removed_folders.insert(local);
                        }
                    }
                }
                _ => {}
            }
        }

        let mut parents: HashMap<Uuid, String> = HashMap::new();
        let mut sorted_folders: Vec<Uuid> = changed_folders.into_iter().collect();
        sorted_folders.sort_by_key(format_swift_uuid);
        for id in sorted_folders {
            options.ensure_active()?;
            if self.db.folder(id)?.is_some() {
                let _ = self
                    .resolve_folder(
                        id,
                        layout,
                        transport,
                        &mut HashSet::new(),
                        &mut parents,
                        &mut renamed_prefixes,
                    )
                    .await?;
            }
        }

        let inventory: Option<SavedInventory> = self.db.state(&format!("{scope}.inventory"))?;
        let effective_inventory_files = apply_renamed_prefixes(
            &renamed_prefixes,
            inventory
                .as_ref()
                .map(|i| i.files.clone())
                .unwrap_or_default(),
        );
        let mut ordered_assets: Vec<Uuid> = visited_assets.into_iter().collect();
        ordered_assets.sort_by_key(format_swift_uuid);

        struct MoveJob {
            asset: AssetRecord,
            remote_id: String,
            old_parent: Option<String>,
            new_parent: String,
            preferred_name: String,
        }

        let mut move_jobs: Vec<MoveJob> = Vec::new();
        let mut pending_uploads: Vec<(AssetRecord, String, PathBuf)> = Vec::new();
        let mut uploaded_count = 0usize;

        for asset_id in ordered_assets {
            options.ensure_active()?;
            let Some(asset) = self.db.asset(asset_id)? else {
                continue;
            };
            if asset.linked_original_path.is_some()
                && (asset.is_trashed || (!is_cloud && self.media.stored_original(&asset).is_none()))
            {
                continue;
            }
            let force_rebind_upload = cloud_link_ids.contains(&asset_id);
            let remote = if force_rebind_upload {
                None
            } else {
                asset
                    .drive_file_id
                    .as_deref()
                    .and_then(|did| effective_inventory_files.get(did))
            };

            let mut replacement_snapshot: Option<UploadSnapshot> = None;
            if remote.is_some() && changed_content.contains(&asset_id) {
                // Upload only an immutable snapshot matching the queued content op. Staging/IO
                // failures must propagate so content ops are never acknowledged prematurely;
                // missing/drifted originals defer the content op without failing unrelated sync.
                if let Some(local_path) = self.media.cached_original(&asset) {
                    let snap = self.snapshot_file_for_upload(&local_path)?;
                    if snap.digests.sha256 == asset.content_hash {
                        replacement_snapshot = Some(snap);
                    } else {
                        unprojected_content_assets.insert(asset_id);
                    }
                } else {
                    unprojected_content_assets.insert(asset_id);
                }
            }
            let replaces_original = replacement_snapshot.is_some();
            if remote.is_some() && !moved_assets.contains(&asset_id) && !replaces_original {
                continue;
            }
            let parent = match asset.folder_id {
                Some(fid) => {
                    self.resolve_folder(
                        fid,
                        layout,
                        transport,
                        &mut HashSet::new(),
                        &mut parents,
                        &mut renamed_prefixes,
                    )
                    .await?
                }
                None => layout.inbox.clone(),
            };

            if let (Some(remote_file), Some(snapshot)) = (remote, replacement_snapshot) {
                let remote_already_matches = remote_file
                    .md5_checksum
                    .as_deref()
                    .filter(|m| !m.is_empty())
                    .is_some_and(|m| m.eq_ignore_ascii_case(&snapshot.digests.md5))
                    || (remote_file.md5_checksum.is_none()
                        && remote_file.size == Some(snapshot.digests.bytes)
                        && self
                            .remote_file_matches_sha256(
                                &remote_file.id,
                                &snapshot.digests.sha256,
                                transport,
                            )
                            .await
                            .unwrap_or(false));
                if remote_already_matches {
                    // A prior sync already projected this exact content onto `remote_file`
                    // (e.g. before a failed `push_ops`); reuse it directly instead of rotating IDs again.
                    let desired_name = if transport.is_path_based_transport() {
                        sanitize_windows_filename(&asset.file_name)
                    } else {
                        asset.file_name.clone()
                    };
                    if remote_file.parents.first().map(String::as_str) != Some(parent.as_str())
                        || remote_file.name != desired_name
                    {
                        let preferred_name = asset.file_name.clone();
                        move_jobs.push(MoveJob {
                            asset,
                            remote_id: remote_file.id.clone(),
                            old_parent: remote_file.parents.first().cloned(),
                            new_parent: parent,
                            preferred_name,
                        });
                    } else if asset.linked_original_path.is_some() {
                        self.record_linked_asset_scope(asset.id, scope);
                    }
                    uploaded_count += 1;
                    continue;
                }
                let (uploaded, superseded) = self
                    .replace_original(&asset, &snapshot, remote_file, &parent, transport)
                    .await?;
                let deleted = self
                    .bind_uploaded_asset_with_rename(&asset, &uploaded, transport, false, None)
                    .await?;
                if !deleted {
                    if asset.linked_original_path.is_some() {
                        self.record_linked_asset_scope(asset.id, scope);
                    }
                    moved_files.push((remote_file.id.clone(), uploaded.clone()));
                }
                if let Some(old) = superseded {
                    if transport.accepts_remote_id(&old.id) {
                        let required_op_seq = if deleted {
                            0
                        } else {
                            self.db.max_pending_op_seq().unwrap_or(0)
                        };
                        // Defer old `id1` cleanup until `push_ops` publishes `driveFileID = id2`.
                        superseded_remote_files.push(SupersededRemoteFile {
                            file_id: old.id,
                            precondition: Some(RemoteDeletePrecondition {
                                parent_id: old.parents.first().cloned(),
                                expected_sha256: None,
                                expected_md5: old.md5_checksum,
                                expected_size: old.size,
                                expected_modified_time: old.modified_time,
                            }),
                            required_op_seq,
                        });
                    }
                }
                if transport.is_path_based_transport() && remote_file.id != uploaded.id {
                    renamed_prefixes.push((remote_file.id.clone(), uploaded.id));
                }
                uploaded_count += 1;
                continue;
            }

            if let Some(remote_file) = remote {
                let rename = if original_name(remote_file) == asset.file_name {
                    None
                } else {
                    Some(asset.file_name.clone())
                };
                if remote_file.parents.first().map(String::as_str) != Some(parent.as_str())
                    || rename.is_some()
                {
                    move_jobs.push(MoveJob {
                        asset,
                        remote_id: remote_file.id.clone(),
                        old_parent: remote_file.parents.first().cloned(),
                        new_parent: parent,
                        preferred_name: rename.unwrap_or_else(|| remote_file.name.clone()),
                    });
                }
                continue;
            }

            // Handle staged bookmark replacement even when `inventory` does not yet hold `remote_id`.
            if !force_rebind_upload
                && asset.media_kind == MediaKind::WebBookmark
                && changed_content.contains(&asset_id)
            {
                let bookmark_snapshot = match self.media.cached_original(&asset) {
                    Some(p) => {
                        let snap = self.snapshot_file_for_upload(&p)?;
                        if snap.digests.sha256 == asset.content_hash {
                            Some(snap)
                        } else {
                            unprojected_content_assets.insert(asset_id);
                            None
                        }
                    }
                    None => {
                        unprojected_content_assets.insert(asset_id);
                        None
                    }
                };
                if let (Some(remote_id), Some(snapshot)) = (
                    asset
                        .drive_file_id
                        .as_deref()
                        .filter(|id| transport.accepts_remote_id(id)),
                    bookmark_snapshot,
                ) {
                    let target_name = if transport.is_path_based_transport() {
                        sanitize_windows_filename(&asset.file_name)
                    } else {
                        asset.file_name.clone()
                    };
                    let remote_name = remote_id
                        .rsplit('/')
                        .next()
                        .filter(|s| !s.is_empty())
                        .unwrap_or(&target_name);
                    let synthetic_remote = RemoteDriveFile {
                        id: remote_id.to_string(),
                        name: remote_name.to_string(),
                        mime_type: asset.mime_type.clone(),
                        size: None,
                        modified_time: None,
                        md5_checksum: None,
                        parents: vec![parent.clone()],
                        trashed: false,
                        web_view_link: None,
                        thumbnail_link: None,
                    };
                    match self
                        .replace_original(&asset, &snapshot, &synthetic_remote, &parent, transport)
                        .await
                    {
                        Ok((uploaded, superseded)) => {
                            let deleted = self
                                .bind_uploaded_asset_with_rename(
                                    &asset, &uploaded, transport, false, None,
                                )
                                .await?;
                            if !deleted {
                                moved_files.push((remote_id.to_string(), uploaded.clone()));
                            }
                            if let Some(old) = superseded {
                                if transport.accepts_remote_id(&old.id) {
                                    let required_op_seq = if deleted {
                                        0
                                    } else {
                                        self.db.max_pending_op_seq().unwrap_or(0)
                                    };
                                    superseded_remote_files.push(SupersededRemoteFile {
                                        file_id: old.id,
                                        precondition: None,
                                        required_op_seq,
                                    });
                                }
                            }
                            if transport.is_path_based_transport() && remote_id != uploaded.id {
                                renamed_prefixes.push((remote_id.to_string(), uploaded.id));
                            }
                            uploaded_count += 1;
                            continue;
                        }
                        Err(CoreError::NotFound(_))
                        | Err(CoreError::Http {
                            status_code: 404, ..
                        }) => {
                            // Fall through to fresh upload if remote stub was already removed.
                        }
                        Err(e) => return Err(e),
                    }
                } else if unprojected_content_assets.contains(&asset_id) {
                    continue;
                }
            }

            if !force_rebind_upload
                && moved_assets.contains(&asset_id)
                && !changed_content.contains(&asset_id)
            {
                if let Some(remote_id) = asset
                    .drive_file_id
                    .as_deref()
                    .filter(|id| transport.accepts_remote_id(id))
                    .map(str::to_string)
                {
                    let preferred_name = asset.file_name.clone();
                    move_jobs.push(MoveJob {
                        asset,
                        remote_id,
                        old_parent: None,
                        new_parent: parent,
                        preferred_name,
                    });
                    continue;
                }
            }

            let needs_upload = force_rebind_upload
                || changed_content.contains(&asset_id)
                || asset.drive_file_id.as_deref().is_none_or(|s| {
                    !Self::is_asset_remote_id_compatible(s, transport)
                        || s.starts_with("mounted-")
                        || s.starts_with(ICLOUD_PATH_ID_PREFIX)
                        || s.starts_with("icloud:")
                });
            if !needs_upload {
                continue;
            }
            let Some(local_path) = self.media.cached_original(&asset) else {
                if changed_content.contains(&asset_id) {
                    unprojected_content_assets.insert(asset_id);
                }
                continue;
            };
            pending_uploads.push((asset, parent, local_path));
        }

        // 1. Pre-reserve collision-safe names per target parent folder before running rename/move jobs.
        if !move_jobs.is_empty() {
            let api_concurrency = concurrency_limit(transport, 6);
            let target_parents: Vec<String> = move_jobs
                .iter()
                .map(|j| j.new_parent.clone())
                .collect::<HashSet<_>>()
                .into_iter()
                .collect();
            let listing_results =
                run_bounded(target_parents, api_concurrency, |parent_id| async move {
                    let files = transport.list_files(&parent_id).await?;
                    Ok::<_, CoreError>((parent_id, files))
                })
                .await;
            let mut move_listings: HashMap<String, Vec<RemoteDriveFile>> = HashMap::new();
            for res in listing_results {
                let (pid, files) = res?;
                move_listings.insert(pid, files);
            }
            let mut taken_by_parent: HashMap<String, HashSet<String>> = move_listings
                .iter()
                .map(|(pid, files)| {
                    (
                        pid.clone(),
                        files.iter().map(|f| f.name.to_lowercase()).collect(),
                    )
                })
                .collect();
            let unique_names_by_id: HashMap<String, HashMap<String, String>> = move_listings
                .iter()
                .map(|(pid, files)| {
                    let mut counts: HashMap<String, Vec<&RemoteDriveFile>> = HashMap::new();
                    for f in files {
                        counts.entry(f.name.to_lowercase()).or_default().push(f);
                    }
                    let unique = counts
                        .into_iter()
                        .filter_map(|(name, list)| {
                            (list.len() == 1).then(|| (list[0].id.clone(), name))
                        })
                        .collect();
                    (pid.clone(), unique)
                })
                .collect();

            let mut planned_moves: Vec<(MoveJob, String)> = Vec::with_capacity(move_jobs.len());
            for job in move_jobs {
                let own_name = unique_names_by_id
                    .get(&job.new_parent)
                    .and_then(|m| m.get(&job.remote_id))
                    .cloned();
                let taken = taken_by_parent.entry(job.new_parent.clone()).or_default();
                if let Some(ref own) = own_name {
                    taken.remove(own);
                }
                let mut effective_taken = taken.clone();
                effective_taken.extend(self.media.original_sibling_names(&job.asset));
                let preferred = if transport.is_path_based_transport() {
                    sanitize_windows_filename(&job.preferred_name)
                } else {
                    job.preferred_name.clone()
                };
                let short_id = format_swift_uuid(&job.asset.id)[..8].to_lowercase();
                let chosen = next_available_file_name(&preferred, &short_id, &effective_taken, 0);
                if let Some(own) = own_name {
                    taken.insert(own);
                }
                taken.insert(chosen.to_lowercase());
                planned_moves.push((job, chosen));
            }

            let move_outcomes =
                run_bounded(planned_moves, api_concurrency, |(job, name)| async move {
                    let res = match transport
                        .move_file(
                            &job.remote_id,
                            job.old_parent.as_deref(),
                            &job.new_parent,
                            Some(&name),
                        )
                        .await
                    {
                        Ok(moved) => Ok(Some(moved)),
                        Err(CoreError::NotFound(_))
                        | Err(CoreError::Http {
                            status_code: 404, ..
                        }) => Ok(None),
                        Err(err) => Err(err),
                    };
                    (job, res)
                })
                .await;

            let mut move_error: Option<CoreError> = None;
            for (job, res) in move_outcomes {
                match res {
                    Ok(Some(moved)) => {
                        match self
                            .bind_uploaded_asset_with_rename(
                                &job.asset, &moved, transport, true, None,
                            )
                            .await
                        {
                            Ok(deleted) => {
                                if !deleted {
                                    if job.asset.linked_original_path.is_some() {
                                        self.record_linked_asset_scope(job.asset.id, scope);
                                    }
                                    moved_files.push((job.remote_id.clone(), moved.clone()));
                                }
                                if transport.is_path_based_transport() && moved.id != job.remote_id
                                {
                                    renamed_prefixes.push((job.remote_id, moved.id));
                                }
                            }
                            Err(err) => {
                                if move_error.is_none() {
                                    move_error = Some(err);
                                }
                            }
                        }
                    }
                    Ok(None) => {}
                    Err(err) => {
                        if move_error.is_none() {
                            move_error = Some(err);
                        }
                    }
                }
            }
            if let Some(err) = move_error {
                return Err(err);
            }
        }

        // 2. Upload new/unbound originals with per-parent filename reservation.
        let pending_superseded_ids: HashSet<String> = self
            .db
            .state::<Vec<SupersededRemoteFile>>(&format!("{scope}.supersededRemotes"))
            .unwrap_or_default()
            .unwrap_or_default()
            .into_iter()
            .map(|s| s.file_id)
            .chain(superseded_remote_files.iter().map(|s| s.file_id.clone()))
            .collect();
        let mut listings: HashMap<String, Vec<RemoteDriveFile>> = HashMap::new();
        let mut taken_by_parent: HashMap<String, HashSet<String>> = HashMap::new();
        let total_assets = (uploaded_count + pending_uploads.len()).max(1);

        for (asset, parent, local_path) in pending_uploads {
            options.ensure_active()?;
            if !listings.contains_key(&parent) {
                let entries = transport.list_files(&parent).await?;
                let taken: HashSet<String> =
                    entries.iter().map(|e| e.name.to_lowercase()).collect();
                taken_by_parent.insert(parent.clone(), taken);
                listings.insert(parent.clone(), entries);
            }

            let snapshot = self.snapshot_file_for_upload(&local_path)?;
            if changed_content.contains(&asset.id)
                && asset.linked_original_path.is_none()
                && !asset.content_hash.is_empty()
                && snapshot.digests.sha256 != asset.content_hash
            {
                unprojected_content_assets.insert(asset.id);
                continue;
            }
            let hash = &snapshot.digests;
            let short_id = format_swift_uuid(&asset.id)[..8].to_lowercase();
            let preferred_owned = if transport.is_path_based_transport() {
                sanitize_windows_filename(&asset.file_name)
            } else {
                asset.file_name.clone()
            };
            let preferred = preferred_owned.as_str();
            let alt = conflict_file_name(preferred, &short_id, 1);

            let choices = listings.get(&parent).cloned().unwrap_or_default();
            let mut matched_remote = choices
                .iter()
                .find(|e| {
                    !e.is_folder()
                        && !pending_superseded_ids.contains(&e.id)
                        && (e.name.eq_ignore_ascii_case(preferred)
                            || e.name.eq_ignore_ascii_case(&alt))
                        && e.md5_checksum.as_deref() == Some(hash.md5.as_str())
                })
                .cloned();

            let mut unbound = match matched_remote {
                Some(ref cand) => self.db.asset_by_drive_id(&cand.id)?.is_none(),
                None => false,
            };

            if matched_remote.is_none() || !unbound {
                for entry in &choices {
                    if entry.is_folder()
                        || pending_superseded_ids.contains(&entry.id)
                        || entry.md5_checksum.is_some()
                        || entry.size != Some(hash.bytes)
                        || hash.bytes <= 0
                    {
                        continue;
                    }
                    if !(entry.name.eq_ignore_ascii_case(preferred)
                        || entry.name.eq_ignore_ascii_case(&alt))
                    {
                        continue;
                    }
                    if self.db.asset_by_drive_id(&entry.id)?.is_some() {
                        continue;
                    }
                    if self
                        .remote_file_matches_sha256(&entry.id, &hash.sha256, transport)
                        .await?
                    {
                        matched_remote = Some(entry.clone());
                        unbound = true;
                        break;
                    }
                }
            }

            if let Some(cand) = matched_remote.filter(|_| unbound) {
                let deleted = self
                    .bind_uploaded_asset_with_rename(&asset, &cand, transport, false, Some(hash))
                    .await?;
                if !deleted {
                    if asset.linked_original_path.is_some() {
                        self.record_linked_asset_scope(asset.id, scope);
                    }
                    moved_files.push((cand.id.clone(), cand));
                }
                uploaded_count += 1;
                continue;
            }

            let taken = taken_by_parent.entry(parent.clone()).or_default();
            let reserved = next_available_file_name(preferred, &short_id, taken, 0);
            taken.insert(reserved.to_lowercase());

            let uploaded = self
                .upload_with_conflict_retry(
                    &snapshot.path,
                    preferred,
                    &reserved,
                    &short_id,
                    &asset.mime_type,
                    &parent,
                    taken,
                    transport,
                )
                .await?;
            self.verify_uploaded_file(&uploaded, hash, transport, true)
                .await?;
            let deleted_in_flight = self
                .bind_uploaded_asset_with_rename(&asset, &uploaded, transport, false, Some(hash))
                .await?;
            if !deleted_in_flight {
                if asset.linked_original_path.is_some() {
                    self.record_linked_asset_scope(asset.id, scope);
                }
                listings
                    .entry(parent.clone())
                    .or_default()
                    .push(uploaded.clone());
                moved_files.push((uploaded.id.clone(), uploaded));
            }
            uploaded_count += 1;

            self.update_progress(
                Some(SyncPhase::Uploading {
                    completed: uploaded_count,
                    total: total_assets,
                }),
                Some(format!("上传：{}", asset.file_name)),
                Some(0.62 + 0.19 * (uploaded_count as f64 / total_assets as f64)),
            )
            .await;
        }

        let deleted_identities: HashMap<String, DeletedRemoteIdentity> = if removed_files.is_empty()
        {
            HashMap::new()
        } else {
            self.db
                .states_with_prefix::<DeletedRemoteIdentity>("deleted.identity.")
                .unwrap_or_default()
                .into_iter()
                .filter_map(|(k, ident)| {
                    k.strip_prefix("deleted.identity.")
                        .map(|rid| (rid.to_string(), ident))
                })
                .collect()
        };
        let deleted_content_by_asset: HashMap<Uuid, DeletedAssetFingerprint> =
            if removed_files.is_empty() {
                HashMap::new()
            } else {
                let mut map: HashMap<Uuid, DeletedAssetFingerprint> = HashMap::new();
                for (_, fp) in self
                    .db
                    .states_with_prefix::<DeletedAssetFingerprint>("deleted.content.")
                    .unwrap_or_default()
                {
                    map.entry(fp.asset_id)
                        .and_modify(|existing| {
                            if fp.deleted_at > existing.deleted_at {
                                *existing = fp.clone();
                            }
                        })
                        .or_insert(fp);
                }
                map
            };

        let mut actually_removed_files = HashSet::new();
        let mut path_markers_to_clear: Vec<String> = Vec::new();
        for (id, (asset_id, local_delete_key)) in removed_files {
            if !transport.accepts_remote_id(&id) {
                continue;
            }
            options.ensure_active()?;
            let ident = deleted_identities.get(&id);
            let fp = asset_id.and_then(|aid| deleted_content_by_asset.get(&aid));
            let expected_sha = ident
                .and_then(|i| i.sha256.clone())
                .or_else(|| fp.map(|f| f.sha256.clone()));
            let expected_md5 = ident
                .and_then(|i| i.md5.clone())
                .or_else(|| fp.and_then(|f| f.md5.clone()));
            let expected_bytes = ident.and_then(|i| i.bytes);
            let parent_id = effective_inventory_files
                .get(&id)
                .and_then(|f| f.parents.first().cloned());

            if transport.is_path_based_transport() {
                if let Some(sha) = expected_sha {
                    let pre = RemoteDeletePrecondition {
                        parent_id,
                        expected_sha256: Some(sha),
                        expected_md5,
                        expected_size: expected_bytes,
                        expected_modified_time: None,
                    };
                    if transport.trash_file_if_matches(&id, &pre).await? {
                        actually_removed_files.insert(id.clone());
                    }
                }
                // Always retire path-scoped deletion markers once evaluated so a new file placed
                // at the same path later is never destroyed by a lingering path tombstone.
                path_markers_to_clear.push(format!("deleted.drive.{id}"));
                path_markers_to_clear.push(format!("deleted.identity.{id}"));
                if let Some(local_key) = local_delete_key {
                    path_markers_to_clear.push(local_key);
                } else if let Some(aid) = asset_id {
                    path_markers_to_clear
                        .push(format!("local.delete.asset.{}", format_swift_uuid(&aid)));
                }
            } else if expected_sha.is_some() || expected_md5.is_some() {
                let pre = RemoteDeletePrecondition {
                    parent_id,
                    expected_sha256: expected_sha,
                    expected_md5,
                    expected_size: expected_bytes,
                    expected_modified_time: None,
                };
                if transport.trash_file_if_matches(&id, &pre).await? {
                    actually_removed_files.insert(id);
                }
            } else {
                Self::trash_if_present(&id, transport).await?;
                actually_removed_files.insert(id);
            }
        }
        if !path_markers_to_clear.is_empty() {
            let _ = self.db.clear_state_keys_batch(&path_markers_to_clear);
        }

        let removed_folders_vec: Vec<String> = removed_folders.into_iter().collect();
        let trashed_folders = Self::trash_empty_folders_deepest_first(
            &removed_folders_vec,
            &effective_inventory_files,
            transport,
        )
        .await?;

        Ok(UploadPhysicalOutcome {
            removed_files: actually_removed_files,
            removed_folders: trashed_folders,
            renamed_prefixes,
            moved_files,
            unprojected_content_assets,
            superseded_remote_files,
        })
    }

    /// Replaces an existing remote original safely without overwriting `remote.id` before the
    /// uploaded bytes pass digest verification:
    /// 1. Uploads a staged `.charkle-replace-<uuid>.tmp` object (`existing_file_id: None`).
    /// 2. Verifies MD5 (or reads back SHA-256 when MD5 is unavailable); on mismatch trashes ONLY
    ///    the bad staged object and leaves `remote.id` untouched.
    /// 3. Promotes the verified staged object to its collision-free final name via
    ///    `transport.commit_staged_replacement(...)`.
    /// 4. Returns `(committed_file, superseded_old_remote)` so callers bind `committed_file.id`
    ///    first and only then conditionally clean up `superseded_old_remote`.
    async fn replace_original(
        &self,
        asset: &AssetRecord,
        snapshot: &UploadSnapshot,
        remote: &RemoteDriveFile,
        parent: &str,
        transport: &dyn DriveTransport,
    ) -> CoreResult<(RemoteDriveFile, Option<RemoteDriveFile>)> {
        let staged_name = format!(".charkle-replace-{}.tmp", Uuid::new_v4().simple());
        let mime = if asset.mime_type.trim().is_empty() {
            MediaPipeline::mime_type(&asset.file_name)
        } else {
            asset.mime_type.as_str()
        };
        let staged = transport
            .upload_file(&snapshot.path, &staged_name, mime, parent, None)
            .await?;
        self.verify_uploaded_file(&staged, &snapshot.digests, transport, true)
            .await?;

        let desired_name = if transport.is_path_based_transport() {
            sanitize_windows_filename(&asset.file_name)
        } else {
            asset.file_name.clone()
        };
        let siblings = match transport.list_files(parent).await {
            Ok(s) => s,
            Err(err) => {
                if transport.accepts_remote_id(&staged.id) {
                    let _ = Self::trash_if_present(&staged.id, transport).await;
                }
                return Err(err);
            }
        };
        let taken: HashSet<String> = siblings
            .into_iter()
            .filter(|f| f.id != staged.id && f.id != remote.id)
            .map(|f| f.name.to_lowercase())
            .collect();
        let short_id = format_swift_uuid(&asset.id)[..8].to_lowercase();
        let final_name = next_available_file_name(&desired_name, &short_id, &taken, 0);

        let committed = match transport
            .commit_staged_replacement(&staged.id, parent, &final_name, Some(&remote.id))
            .await
        {
            Ok(file) => file,
            Err(err) => {
                if transport.accepts_remote_id(&staged.id) {
                    let _ = Self::trash_if_present(&staged.id, transport).await;
                }
                return Err(err);
            }
        };
        let superseded = (committed.id != remote.id).then(|| remote.clone());
        Ok((committed, superseded))
    }

    async fn bind_uploaded_asset_with_rename(
        &self,
        asset: &AssetRecord,
        uploaded: &RemoteDriveFile,
        transport: &dyn DriveTransport,
        rename_cached_original: bool,
        digest: Option<&crate::media::FileDigests>,
    ) -> CoreResult<bool> {
        let uploaded_name = if rename_cached_original {
            original_name(uploaded)
        } else {
            uploaded.name.clone()
        };
        let (deleted_in_flight, cache_rename_err) = if rename_cached_original {
            self.db.bind_uploaded_asset_with_rename_tx(
                asset.id,
                &asset.file_name,
                &uploaded.id,
                &uploaded_name,
                None,
                Some(|before: &AssetRecord, current: &AssetRecord| {
                    self.media.rename_cached_original(before, current)
                }),
            )?
        } else {
            self.db.bind_uploaded_asset_with_rename_tx(
                asset.id,
                &asset.file_name,
                &uploaded.id,
                &uploaded_name,
                digest.map(|d| (asset.content_hash.as_str(), d.sha256.as_str(), d.bytes)),
                None::<fn(&AssetRecord, &AssetRecord) -> CoreResult<()>>,
            )?
        };
        if deleted_in_flight && transport.accepts_remote_id(&uploaded.id) {
            let _ = Self::trash_if_present(&uploaded.id, transport).await;
        }
        if let Some(err) = cache_rename_err {
            return Err(err);
        }
        Ok(deleted_in_flight)
    }

    #[allow(clippy::too_many_arguments)]
    async fn upload_with_conflict_retry(
        &self,
        local_path: &Path,
        preferred_name: &str,
        reserved_name: &str,
        short_id: &str,
        mime_type: &str,
        parent_id: &str,
        taken_names: &mut HashSet<String>,
        transport: &dyn DriveTransport,
    ) -> CoreResult<RemoteDriveFile> {
        for attempt in 0..8 {
            let remote_name = if attempt == 0 {
                reserved_name.to_string()
            } else {
                next_available_file_name(preferred_name, short_id, taken_names, attempt)
            };
            match transport
                .upload_file(local_path, &remote_name, mime_type, parent_id, None)
                .await
            {
                Ok(uploaded) => return Ok(uploaded),
                Err(CoreError::AlreadyExists(_)) => {
                    taken_names.insert(remote_name.to_lowercase());
                    if let Ok(fresh) = transport.list_files(parent_id).await {
                        for item in fresh {
                            taken_names.insert(item.name.to_lowercase());
                        }
                    }
                }
                Err(e) => return Err(e),
            }
        }
        Err(CoreError::AlreadyExists(preferred_name.to_string()))
    }

    fn resolve_folder<'a>(
        &'a self,
        id: Uuid,
        layout: &'a Layout,
        transport: &'a dyn DriveTransport,
        path: &'a mut HashSet<Uuid>,
        resolved: &'a mut HashMap<Uuid, String>,
        renamed_prefixes: &'a mut Vec<(String, String)>,
    ) -> std::pin::Pin<Box<dyn std::future::Future<Output = CoreResult<String>> + Send + 'a>> {
        Box::pin(async move {
            if let Some(existing) = resolved.get(&id) {
                return Ok(existing.clone());
            }
            if !path.insert(id) {
                return Err(CoreError::InvalidPayload(
                    "Folder hierarchy contains a cycle.".to_string(),
                ));
            }
            let Some(folder) = self.db.folder(id)? else {
                path.remove(&id);
                return Ok(layout.inbox.clone());
            };
            let parent_remote = match folder.parent_id {
                Some(pid) => {
                    self.resolve_folder(pid, layout, transport, path, resolved, renamed_prefixes)
                        .await?
                }
                None => layout.root.clone(),
            };
            path.remove(&id);

            let safe_folder_name = if transport.is_path_based_transport() {
                sanitize_windows_filename(&folder.name)
            } else {
                folder.name.clone()
            };
            let mut moved_from_known: Option<String> = None;
            let remote = if let Some(known) = folder
                .drive_folder_id
                .as_deref()
                .filter(|id| transport.accepts_remote_id(id))
            {
                match transport
                    .move_file(known, None, &parent_remote, Some(&safe_folder_name))
                    .await
                {
                    Ok(moved) => {
                        if moved.id != known {
                            moved_from_known = Some(known.to_string());
                        }
                        moved
                    }
                    Err(CoreError::NotFound(_))
                    | Err(CoreError::Http {
                        status_code: 404, ..
                    }) => {
                        transport
                            .find_or_create_folder(&safe_folder_name, &parent_remote)
                            .await?
                    }
                    Err(e) => return Err(e),
                }
            } else {
                transport
                    .find_or_create_folder(&safe_folder_name, &parent_remote)
                    .await?
            };

            let renamed_prefix = if transport.is_path_based_transport() {
                moved_from_known
                    .as_deref()
                    .map(|old| (old, remote.id.as_str()))
            } else {
                None
            };
            self.db
                .update_resolved_folder_and_descendants_tx(id, &remote.id, renamed_prefix)?;
            if let Some((old, new)) = renamed_prefix {
                renamed_prefixes.push((old.to_string(), new.to_string()));
            }
            resolved.insert(id, remote.id.clone());
            Ok(remote.id)
        })
    }

    async fn write_boards(
        &self,
        layout: &Layout,
        transport: &dyn DriveTransport,
        scope: &str,
        changed_boards: &HashSet<Uuid>,
        options: &SyncExecutionOptions,
    ) -> CoreResult<()> {
        options.ensure_active()?;
        let dirty: BTreeMap<String, String> =
            self.db.state("projection.boards")?.unwrap_or_default();
        let synced_key = format!("{scope}.boardsSynced");
        let initialized = self.db.state::<bool>(&synced_key)?.unwrap_or(false);
        if dirty.is_empty() && changed_boards.is_empty() && initialized {
            return Ok(());
        }

        let files = keyed_by_name(&transport.list_files(&layout.boards).await?);
        let documents = self.db.fetch_boards()?;
        let mut cleared = Vec::new();
        let mut active_ids = HashSet::new();

        for doc in &documents {
            options.ensure_active()?;
            let id_upper = format_swift_uuid(&doc.id);
            let name = format!("{}.json", id_upper.to_lowercase());
            let bytes = canonical_json_bytes(doc)?;
            let _ = Self::write_blob(
                &bytes,
                &name,
                "application/json",
                &layout.boards,
                files.get(&name),
                transport,
                true,
            )
            .await?;
            if let Some(ver) = dirty.get(&id_upper) {
                cleared.push((id_upper.clone(), ver.clone()));
            }
            active_ids.insert(id_upper);
        }

        for (id_upper, ver) in &dirty {
            options.ensure_active()?;
            if !active_ids.contains(id_upper) {
                let name = format!("{}.json", id_upper.to_lowercase());
                if let Some(remote) = files.get(&name) {
                    Self::trash_if_present(&remote.id, transport).await?;
                }
                cleared.push((id_upper.clone(), ver.clone()));
            }
        }

        if !options.defer_projection_clearing {
            self.db.clear_projections("boards", &cleared)?;
        }
        self.db.set_state(&synced_key, Some(&true))?;
        Ok(())
    }

    async fn upload_dirty_thumbnails(
        &self,
        layout: &Layout,
        transport: &dyn DriveTransport,
        prefetched: Option<&HashMap<String, RemoteDriveFile>>,
        options: &SyncExecutionOptions,
        upload_all_missing: bool,
    ) -> CoreResult<()> {
        options.ensure_active()?;
        let dirty: BTreeMap<String, String> =
            self.db.state("projection.thumbnails")?.unwrap_or_default();
        if dirty.is_empty() && !upload_all_missing {
            return Ok(());
        }

        let fetched_owned;
        let files = match prefetched {
            Some(map) => map,
            None => {
                fetched_owned = keyed_by_name(&transport.list_files(&layout.thumbnails).await?);
                &fetched_owned
            }
        };

        let mut uploaded_ids: HashSet<Uuid> = HashSet::new();
        let mut cleared = Vec::new();
        for (id_upper, ver) in &dirty {
            options.ensure_active()?;
            let Ok(uuid) = Uuid::parse_str(id_upper) else {
                continue;
            };
            let name = format!("{}.jpg", id_upper.to_lowercase());
            let asset_exists = self.db.asset(uuid)?.is_some();
            if asset_exists {
                if let Some(local_path) = self.media.thumbnail_url(uuid, ThumbnailTier::Grid520) {
                    let bytes = fs::read(local_path)?;
                    let _ = Self::write_blob(
                        &bytes,
                        &name,
                        "image/jpeg",
                        &layout.thumbnails,
                        files.get(&name),
                        transport,
                        true,
                    )
                    .await?;
                    uploaded_ids.insert(uuid);
                }
            } else if let Some(remote) = files.get(&name) {
                Self::trash_if_present(&remote.id, transport).await?;
            }
            cleared.push((id_upper.clone(), ver.clone()));
        }
        if upload_all_missing {
            let active_assets = self.db.fetch_assets(
                &FilterCriteria {
                    include_trashed: false,
                    ..FilterCriteria::default()
                },
                None,
            )?;
            for asset in active_assets {
                options.ensure_active()?;
                if uploaded_ids.contains(&asset.id) {
                    continue;
                }
                let name = format!("{}.jpg", format_swift_uuid(&asset.id).to_lowercase());
                if files.contains_key(&name) {
                    continue;
                }
                if let Some(local_path) = self.media.thumbnail_url(asset.id, ThumbnailTier::Grid520)
                {
                    let bytes = fs::read(local_path)?;
                    let _ = Self::write_blob(
                        &bytes,
                        &name,
                        "image/jpeg",
                        &layout.thumbnails,
                        None,
                        transport,
                        true,
                    )
                    .await?;
                }
            }
        }
        if !options.defer_projection_clearing && !cleared.is_empty() {
            self.db.clear_projections("thumbnails", &cleared)?;
        }
        Ok(())
    }

    /// Downloads missing or updated `.grid520` remote thumbnails in newest-first (`created_at DESC`)
    /// priority order with 12-way sliding-window HTTP/2 concurrency and progressive UI painting
    /// notifications (flushing first 12 immediately, then every 32 / 500ms).
    #[allow(clippy::too_many_arguments)]
    async fn download_missing_remote_thumbnails(
        &self,
        files: &HashMap<String, RemoteDriveFile>,
        dirty_override: Option<&BTreeMap<String, String>>,
        scope: &str,
        transport: &dyn DriveTransport,
        progress_start: f64,
        progress_span: f64,
        initial_stamps: Option<BTreeMap<String, String>>,
        options: &SyncExecutionOptions,
    ) -> CoreResult<(BTreeMap<String, String>, usize)> {
        options.ensure_active()?;
        let dirty_owned;
        let dirty = match dirty_override {
            Some(map) => map,
            None => {
                dirty_owned = self
                    .db
                    .state::<BTreeMap<String, String>>("projection.thumbnails")?
                    .unwrap_or_default();
                &dirty_owned
            }
        };

        let created_at_by_id = self.db.asset_created_at_by_id()?;
        let stamps_key = format!("{scope}.thumbnails");
        let mut stamps: BTreeMap<String, String> = match initial_stamps {
            Some(existing) => existing,
            None => self.db.state(&stamps_key)?.unwrap_or_default(),
        };
        let mut stamps_dirty = false;

        struct ThumbJob {
            uuid: Uuid,
            id_upper: String,
            file_id: String,
            stamp: String,
            created_at: f64,
        }

        let mut jobs: Vec<ThumbJob> = Vec::with_capacity(files.len().min(created_at_by_id.len()));
        for (name, file) in files {
            if file.is_folder() || !transport.accepts_remote_id(&file.id) {
                continue;
            }
            let lower_name = name.to_ascii_lowercase();
            let Some(stem) = lower_name.strip_suffix(".jpg") else {
                continue;
            };
            let Ok(uuid) = Uuid::parse_str(stem) else {
                continue;
            };
            let Some(&created_at) = created_at_by_id.get(&uuid) else {
                continue;
            };
            let id_upper = format_swift_uuid(&uuid);
            if dirty.contains_key(&id_upper) {
                continue;
            }
            let stamp = file.md5_checksum.clone().unwrap_or_else(|| {
                format!(
                    "{}{}",
                    file.id,
                    file.modified_time.map(|t| t.timestamp()).unwrap_or(0)
                )
            });

            if let Some(local_path) = self.media.thumbnail_url(uuid, ThumbnailTier::Grid520) {
                if stamps.get(&id_upper).map(String::as_str) == Some(stamp.as_str()) {
                    continue;
                }
                if let Some(ref remote_md5) = file.md5_checksum {
                    if let Ok(local_data) = fs::read(&local_path) {
                        if hex::encode(Md5::digest(&local_data)) == *remote_md5 {
                            stamps.insert(id_upper, stamp);
                            stamps_dirty = true;
                            continue;
                        }
                    }
                }
            }

            jobs.push(ThumbJob {
                uuid,
                id_upper,
                file_id: file.id.clone(),
                stamp,
                created_at,
            });
        }

        // Prioritize newest / top-of-gallery assets first so the visible viewport populates immediately.
        jobs.sort_by(|a, b| {
            b.created_at
                .total_cmp(&a.created_at)
                .then_with(|| a.id_upper.cmp(&b.id_upper))
        });

        let total = jobs.len();
        let mut downloaded_count = 0usize;

        if total > 0 {
            self.reveal_progress_if_silent().await;
            let concurrency = concurrency_limit(transport, 12);
            let mut completed = 0usize;
            let mut unsaved_count = 0usize;
            let mut pending_notify_ids: Vec<Uuid> = Vec::with_capacity(32);
            let mut did_initial_paint_flush = false;
            let mut last_notify_at = Instant::now();
            let mut last_progress_at = Instant::now();

            self.update_progress(
                Some(SyncPhase::Downloading {
                    completed: 0,
                    total,
                }),
                Some(format!("优先拉取缩略图 (0/{total})")),
                Some(progress_start),
            )
            .await;

            run_bounded_stream(
                jobs,
                concurrency,
                |job| async move {
                    if options.ensure_active().is_err() {
                        return None;
                    }
                    let dl = transport.download_data(&job.file_id).await;
                    Some((job, dl))
                },
                |result| {
                    let Some((job, dl)) = result else { return };
                    completed += 1;
                    match dl {
                        Ok(data) if !data.is_empty() => {
                            if self
                                .media
                                .write_thumbnail_bytes(job.uuid, ThumbnailTier::Grid520, &data)
                                .is_ok()
                            {
                                // Invalidate any stale higher-resolution preview so cover updates
                                // from another device show immediately in Quick Look.
                                let _ = fs::remove_file(
                                    self.media
                                        .thumbnail_path(job.uuid, ThumbnailTier::Preview1400),
                                );
                                stamps.insert(job.id_upper, job.stamp);
                                stamps_dirty = true;
                                downloaded_count += 1;
                                unsaved_count += 1;
                                pending_notify_ids.push(job.uuid);
                            }
                        }
                        Ok(_) => {
                            tracing::warn!(file_id = %job.file_id, "Skipping empty remote thumbnail payload");
                        }
                        Err(err) => {
                            tracing::warn!(file_id = %job.file_id, %err, "Failed to download remote thumbnail; continuing");
                        }
                    }

                    let now = Instant::now();
                    let flush_threshold = if did_initial_paint_flush { 32 } else { 12 };
                    if pending_notify_ids.len() >= flush_threshold
                        || (!pending_notify_ids.is_empty()
                            && now.duration_since(last_notify_at) >= Duration::from_millis(500))
                    {
                        let batch = std::mem::replace(&mut pending_notify_ids, Vec::with_capacity(32));
                        did_initial_paint_flush = true;
                        last_notify_at = now;
                        self.notify_progressive_thumbnails(batch);
                    }

                    if unsaved_count >= 100 {
                        unsaved_count = 0;
                        let _ = self.db.set_state(&stamps_key, Some(&stamps));
                        stamps_dirty = false;
                    }

                    if now.duration_since(last_progress_at) >= Duration::from_millis(250)
                        || completed == total
                    {
                        last_progress_at = now;
                        let ratio =
                            progress_start + progress_span * (completed as f64 / total.max(1) as f64);
                        if let Ok(mut s) = self.status.try_write() {
                            s.phase = SyncPhase::Downloading { completed, total };
                            s.current_detail = Some(format!("拉取缩略图 ({completed}/{total})"));
                            s.progress_fraction = Some(ratio.clamp(0.0, 1.0));
                            self.broadcast(&s);
                        }
                    }
                },
            )
            .await;

            if !pending_notify_ids.is_empty() {
                self.notify_progressive_thumbnails(pending_notify_ids);
            }
        }

        if stamps_dirty {
            self.db.set_state(&stamps_key, Some(&stamps))?;
        }
        options.ensure_active()?;
        Ok((stamps, downloaded_count))
    }

    async fn remote_file_sha256(
        &self,
        file_id: &str,
        transport: &dyn DriveTransport,
    ) -> CoreResult<String> {
        let probe = self
            .media
            .staging
            .join(format!("verify-{}", Uuid::new_v4().simple()));
        let res = async {
            transport.download_file(file_id, &probe).await?;
            Ok::<String, CoreError>(MediaPipeline::digests(&probe)?.sha256)
        }
        .await;
        let _ = fs::remove_file(&probe);
        res
    }

    async fn remote_file_matches_sha256(
        &self,
        file_id: &str,
        expected_sha256: &str,
        transport: &dyn DriveTransport,
    ) -> CoreResult<bool> {
        Ok(self.remote_file_sha256(file_id, transport).await? == expected_sha256)
    }

    async fn write_blob(
        data: &[u8],
        name: &str,
        mime: &str,
        parent: &str,
        existing: Option<&RemoteDriveFile>,
        transport: &dyn DriveTransport,
        allow_overwrite_existing: bool,
    ) -> CoreResult<RemoteDriveFile> {
        if let Some(ex) = existing {
            if let Some(ref checksum) = ex.md5_checksum {
                if hex::encode(Md5::digest(data)) == *checksum {
                    return Ok(ex.clone());
                }
            } else if transport.download_data(&ex.id).await.ok().as_deref() == Some(data) {
                return Ok(ex.clone());
            }
        }
        match transport
            .upload_data(data, name, mime, parent, existing.map(|e| e.id.as_str()))
            .await
        {
            Ok(uploaded) => Ok(uploaded),
            Err(err) => {
                if existing.is_none() {
                    if let Ok(entries) = transport.list_files(parent).await {
                        if let Some(concurrent) = entries
                            .into_iter()
                            .find(|f| f.name.eq_ignore_ascii_case(name))
                        {
                            if transport
                                .download_data(&concurrent.id)
                                .await
                                .ok()
                                .as_deref()
                                == Some(data)
                            {
                                return Ok(concurrent);
                            }
                            if allow_overwrite_existing {
                                return transport
                                    .upload_data(
                                        data,
                                        &concurrent.name,
                                        mime,
                                        parent,
                                        Some(&concurrent.id),
                                    )
                                    .await;
                            }
                        }
                    }
                }
                Err(err)
            }
        }
    }

    async fn trash_if_present(file_id: &str, transport: &dyn DriveTransport) -> CoreResult<()> {
        match transport.trash_file(file_id).await {
            Ok(()) => Ok(()),
            Err(CoreError::NotFound(_))
            | Err(CoreError::Http {
                status_code: 404 | 403,
                ..
            }) => Ok(()),
            Err(e) => Err(e),
        }
    }

    /// Trashes empty remote folders deepest-child-first across multiple passes so deleting nested
    /// folder trees cleanly removes children before their parents without ever deleting non-empty folders.
    async fn trash_empty_folders_deepest_first(
        folder_ids: &[String],
        inventory_files: &BTreeMap<String, RemoteDriveFile>,
        transport: &dyn DriveTransport,
    ) -> CoreResult<HashSet<String>> {
        let mut seen = HashSet::new();
        let mut unique: Vec<String> = Vec::new();
        for id in folder_ids {
            if transport.accepts_remote_id(id) && seen.insert(id.clone()) {
                unique.push(id.clone());
            }
        }
        if unique.is_empty() {
            return Ok(HashSet::new());
        }

        let depth_of = |id: &str| -> usize {
            let mut count = 0usize;
            let mut cursor = id;
            let mut visited = HashSet::new();
            while visited.insert(cursor) {
                let Some(parent) = inventory_files
                    .get(cursor)
                    .and_then(|f| f.parents.first())
                    .map(String::as_str)
                    .filter(|p| !p.is_empty())
                else {
                    break;
                };
                count += 1;
                cursor = parent;
            }
            if count == 0 {
                count = id.split('/').filter(|s| !s.is_empty()).count();
            }
            count
        };

        unique.sort_by(|lhs, rhs| depth_of(rhs).cmp(&depth_of(lhs)).then_with(|| rhs.cmp(lhs)));

        let mut remaining = unique;
        let mut trashed = HashSet::new();
        let max_passes = remaining.len().clamp(1, 12);
        for _ in 0..max_passes {
            if remaining.is_empty() {
                break;
            }
            let mut next_remaining = Vec::new();
            let mut progress = false;
            for id in remaining {
                match transport.list_files(&id).await {
                    Ok(children) if children.is_empty() => {
                        Self::trash_if_present(&id, transport).await?;
                        trashed.insert(id);
                        progress = true;
                    }
                    Ok(_) => {
                        next_remaining.push(id);
                    }
                    Err(CoreError::NotFound(_))
                    | Err(CoreError::Http {
                        status_code: 404, ..
                    }) => {
                        trashed.insert(id);
                        progress = true;
                    }
                    Err(CoreError::Http {
                        status_code: 403, ..
                    }) => {
                        // Shared folder without delete permission: skip cleanly without aborting sync.
                    }
                    Err(e) => return Err(e),
                }
            }
            remaining = next_remaining;
            if !progress {
                break;
            }
        }
        Ok(trashed)
    }
}

enum RemoteIngestOutcome {
    Saved {
        saved: Box<AssetRecord>,
        had_existing: bool,
        previous_file_name: Option<String>,
        previous_folder_id: Option<Uuid>,
    },
    Conflict(SyncContentConflict),
    Skipped,
    DeletedLocally(RemoteDeletePrecondition),
}

/// Lossless two-way storage backend migration (Pure Local Folder <-> iCloud Drive <-> Google Drive <-> WebDAV).
pub struct StorageMigration;

impl StorageMigration {
    /// Downloads any missing cached originals from `source_transport`, validates `target_transport`,
    /// re-queues the authoritative local library, switches `driveConfig`, and runs a full sync.
    pub async fn migrate_storage(
        db: &Arc<LibraryDatabase>,
        media: &MediaPipeline,
        sync_engine: &DriveSyncEngine,
        source_config: &DriveSyncConfig,
        source_transport: Option<&dyn DriveTransport>,
        target_config: &DriveSyncConfig,
        target_transport: &dyn DriveTransport,
    ) -> CoreResult<StorageMigrationReport> {
        let start = Instant::now();

        validate_path_segments(&target_config.root_folder_name)?;
        if !target_config.webdav_remote_path.trim().is_empty() {
            validate_path_segments(&target_config.webdav_remote_path)?;
        }
        if !target_config.icloud_folder_name.trim().is_empty() {
            validate_path_segments(&target_config.icloud_folder_name)?;
        }

        // 1. Validate target backend reachability FIRST before mutating local DB
        let _ = target_transport.account_info().await?;

        // 2. Ensure ALL non-trashed originals are locally downloaded before detaching from source
        let mut downloaded_originals = 0usize;
        if source_config.mode != DriveTransportMode::LocalOnly {
            let active_assets = db.fetch_assets(
                &FilterCriteria {
                    include_trashed: false,
                    ..FilterCriteria::default()
                },
                None,
            )?;
            let uncached: Vec<AssetRecord> = active_assets
                .into_iter()
                .filter(|a| a.drive_file_id.is_some() && media.cached_original(a).is_none())
                .collect();
            if !uncached.is_empty() {
                let src = source_transport.ok_or_else(|| {
                    CoreError::NotConfigured(
                        "迁移前需要连接旧云端存储以下载尚未缓存的原始文件。".to_string(),
                    )
                })?;
                for asset in uncached {
                    let _ = sync_engine.download_original(asset.id, src).await?;
                    downloaded_originals += 1;
                }
            }
        }

        // 3. Re-queue the entire authoritative local library cleanly for the new backend
        let counts = db.requeue_library_for_backend_migration(
            target_config.sync_thumbnails,
            target_config.sync_embeddings,
        )?;

        // 4. Persist target config and immediately sync all folders, originals, and boards
        db.set_state("driveConfig", Some(target_config))?;
        let _ = sync_engine
            .sync(target_transport, target_config, true)
            .await?;

        if target_config.mode != DriveTransportMode::LocalOnly {
            let _ = media.cache_stats_and_evict(db, true, &HashSet::new(), None)?;
        }

        Ok(StorageMigrationReport {
            source_mode: source_config.mode,
            target_mode: target_config.mode,
            target_location: target_config.active_storage_location_summary(),
            downloaded_originals,
            migrated_assets: counts.assets,
            migrated_folders: counts.folders,
            migrated_boards: counts.boards,
            duration_seconds: start.elapsed().as_secs_f64(),
        })
    }
}

pub fn validate_path_segments(raw: &str) -> CoreResult<()> {
    for seg in raw.split('/').map(str::trim).filter(|s| !s.is_empty()) {
        validate_drive_name(seg)?;
    }
    Ok(())
}

fn oldest_subfolder(name: &str, files: &[RemoteDriveFile]) -> Option<RemoteDriveFile> {
    files
        .iter()
        .filter(|f| f.is_folder() && f.name == name)
        .min_by(|a, b| {
            let ta: DateTime<Utc> = a.modified_time.unwrap_or(DateTime::<Utc>::UNIX_EPOCH);
            let tb: DateTime<Utc> = b.modified_time.unwrap_or(DateTime::<Utc>::UNIX_EPOCH);
            ta.cmp(&tb).then_with(|| a.id.cmp(&b.id))
        })
        .cloned()
}

fn keyed_by_name(files: &[RemoteDriveFile]) -> HashMap<String, RemoteDriveFile> {
    let mut non_folders: Vec<&RemoteDriveFile> = files.iter().filter(|f| !f.is_folder()).collect();
    non_folders.sort_by(|a, b| {
        let ta = a.modified_time.unwrap_or(DateTime::<Utc>::UNIX_EPOCH);
        let tb = b.modified_time.unwrap_or(DateTime::<Utc>::UNIX_EPOCH);
        tb.cmp(&ta).then_with(|| b.id.cmp(&a.id))
    });
    let mut map = HashMap::new();
    for f in non_folders {
        map.entry(f.name.clone()).or_insert_with(|| f.clone());
    }
    map
}

fn is_visible(file: &RemoteDriveFile, layout: &Layout) -> bool {
    if file.trashed || file.id == layout.metadata || file.name.starts_with('.') {
        return false;
    }
    if NON_EXPORTABLE_GOOGLE_MIMES.contains(&file.mime_type.as_str()) {
        return false;
    }
    let lower = file.name.to_lowercase();
    if IGNORED_JUNK_NAMES.contains(&lower.as_str()) {
        return false;
    }
    if !file.is_folder() {
        let ext = Path::new(&lower)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("");
        if IGNORED_TEMP_EXTENSIONS.contains(&ext) {
            return false;
        }
    }
    true
}

fn is_likely_incomplete_zero_byte_media(file: &RemoteDriveFile) -> bool {
    if file.is_folder() || file.size != Some(0) {
        return false;
    }
    let ext = Path::new(&file.name)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    BINARY_MEDIA_EXTENSIONS.contains(&ext.as_str())
}

fn is_fatal_sync_error(err: &CoreError) -> bool {
    matches!(
        err,
        CoreError::AuthenticationRequired(_)
            | CoreError::MountPathUnavailable(_)
            | CoreError::GDirectNotFound
            | CoreError::NotConfigured(_)
            | CoreError::Network(_)
    )
}

fn replace_path_prefix(id: &str, old_prefix: &str, new_prefix: &str) -> String {
    if id == old_prefix {
        return new_prefix.to_string();
    }
    let old_slash = format!("{}/", old_prefix.trim_end_matches('/'));
    let new_slash = format!("{}/", new_prefix.trim_end_matches('/'));
    if let Some(rest) = id.strip_prefix(&old_slash) {
        format!("{new_slash}{rest}")
    } else {
        id.to_string()
    }
}

fn apply_renamed_prefixes(
    prefixes: &[(String, String)],
    files: BTreeMap<String, RemoteDriveFile>,
) -> BTreeMap<String, RemoteDriveFile> {
    if prefixes.is_empty() {
        return files;
    }
    let mut out = BTreeMap::new();
    for (mut key, mut file) in files {
        for (old, new) in prefixes {
            key = replace_path_prefix(&key, old, new);
            file.id = replace_path_prefix(&file.id, old, new);
            for parent in &mut file.parents {
                *parent = replace_path_prefix(parent, old, new);
            }
        }
        out.insert(key, file);
    }
    out
}

fn modified_times_equal(a: Option<DateTime<Utc>>, b: Option<DateTime<Utc>>) -> bool {
    match (a, b) {
        (None, None) => true,
        (Some(x), Some(y)) => (x - y).num_milliseconds().abs() < 1,
        _ => false,
    }
}

fn content_changed(
    before: Option<&RemoteDriveFile>,
    after: &RemoteDriveFile,
    existing: Option<&AssetRecord>,
) -> bool {
    if let Some(prev) = before {
        if prev.id == after.id
            && prev.name == after.name
            && prev.mime_type == after.mime_type
            && prev.size == after.size
            && prev.md5_checksum == after.md5_checksum
            && prev.parents == after.parents
            && prev.trashed == after.trashed
            && modified_times_equal(prev.modified_time, after.modified_time)
        {
            return false;
        }
        if let (Some(a), Some(b)) = (&prev.md5_checksum, &after.md5_checksum) {
            return a != b;
        }
        if let (Some(a), Some(b)) = (prev.size, after.size) {
            if a != b {
                return true;
            }
        }
        return prev.name == after.name
            && prev.parents == after.parents
            && !modified_times_equal(prev.modified_time, after.modified_time);
    }
    if let Some(existing_asset) = existing {
        if !after.mime_type.starts_with("application/vnd.google-apps.") {
            if let Some(remote_size) = after.size {
                if remote_size > 0
                    && existing_asset.file_size_bytes > 0
                    && remote_size != existing_asset.file_size_bytes
                {
                    return true;
                }
            }
        }
    }
    false
}

fn original_name(file: &RemoteDriveFile) -> String {
    if file.mime_type.starts_with("application/vnd.google-apps.")
        && !file.name.to_ascii_lowercase().ends_with(".pdf")
    {
        format!("{}.pdf", file.name)
    } else {
        file.name.clone()
    }
}

fn file_stem_or_full(name: &str) -> String {
    Path::new(name)
        .file_stem()
        .and_then(|s| s.to_str())
        .filter(|s| !s.is_empty())
        .unwrap_or(name)
        .to_string()
}

fn conflict_file_name(preferred: &str, short_id: &str, index: usize) -> String {
    let stem = file_stem_or_full(preferred);
    let ext = Path::new(preferred)
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("");
    let suffix = if ext.is_empty() {
        String::new()
    } else {
        format!(".{ext}")
    };
    let collision_suffix = if index <= 1 {
        format!("-{short_id}")
    } else {
        format!("-{short_id}-{index}")
    };
    let remaining = 255usize.saturating_sub(collision_suffix.len() + suffix.len());
    let bounded_stem = truncate_utf8_graphemes(&stem, remaining);
    format!("{bounded_stem}{collision_suffix}{suffix}")
}

fn next_available_file_name(
    preferred: &str,
    short_id: &str,
    taken_lower: &HashSet<String>,
    start_index: usize,
) -> String {
    if start_index == 0 && !taken_lower.contains(&preferred.to_lowercase()) {
        return preferred.to_string();
    }
    let first_alt = conflict_file_name(preferred, short_id, 1);
    if start_index <= 1 && !taken_lower.contains(&first_alt.to_lowercase()) {
        return first_alt;
    }
    let mut counter = start_index.max(2);
    while counter < 10_000 {
        let candidate = conflict_file_name(preferred, short_id, counter);
        if !taken_lower.contains(&candidate.to_lowercase()) {
            return candidate;
        }
        counter += 1;
    }
    let random_short = &Uuid::new_v4().simple().to_string()[..8];
    conflict_file_name(preferred, random_short, 1)
}
