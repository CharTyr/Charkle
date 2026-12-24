//! UniFFI bridge exposing the platform-agnostic `charkle-core` engine to Android (Kotlin / Compose).

mod document_tree;

use std::collections::{BTreeMap, HashMap, HashSet};
use std::path::{Component, Path, PathBuf};
use std::sync::{Arc, Mutex as SyncMutex, OnceLock};
use std::time::Duration;

use async_trait::async_trait;
use chrono::{Duration as ChronoDuration, Utc};
use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::{json, Map, Value};
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::{TcpListener, TcpStream};
use tokio::runtime::Runtime;
use tokio::sync::{oneshot, watch, Mutex as TokioMutex, Notify, Semaphore};
use url::Url;
use uuid::Uuid;

use charkle_core::db::LibraryDatabase;
use charkle_core::engine::{EngineEvent, LiveCharkleEngine};
use charkle_core::error::CoreError;
use charkle_core::export::MoodboardExportOptions;
use charkle_core::media::document::{DocumentTextFormat, DOCUMENT_PREVIEW_BYTES};
use charkle_core::media::{
    build_verified_account_status, MediaPipeline, StoredVideoPlatformSession, VideoAuthPlatform,
    VideoCookieEntry, VideoDownloadPreference, VideoPlatformResolver, VideoPlatformURLParser,
};
use charkle_core::models::core::{
    AssetBatchPatch, AssetRecord, FilterCriteria, MediaKind, SocialMediaAttachmentKind,
    VideoClipAnnotationInput,
};
use charkle_core::models::document::{DocumentMergeDecision, VersionStackMutation};
use charkle_core::models::media::{CaptureInput, ThumbnailTier};
use charkle_core::models::moodboard::MoodboardDocument;
use charkle_core::models::sync::{
    DriveAccountInfo, DriveSyncConfig, DriveTransportMode, SyncBackendProfile, SyncBackendStatus,
    SyncPhase,
};
use charkle_core::pinterest::{
    PinterestAccount, PinterestBoard, PinterestBoardImportDestination, PinterestFeedPage,
    PinterestFeedSource, PinterestImportService, PinterestJSONParser, PinterestPin,
    PinterestPinDetailResult, PinterestSpatialLayout,
};
use charkle_core::sync::{
    DirectAPITransport, DriveTransport, GoogleOAuthClient, GoogleOAuthClientConfig,
    GoogleOAuthToken,
};
use charkle_core::traits::{
    BasicVolumeMountInspector, NativeOcrProvider, NoopOcrProvider, NoopShellThumbnailProvider,
    SecretVault, ShellThumbnailProvider,
};
use charkle_core::wire::swift_codec::format_swift_uuid;
use document_tree::{AndroidDocumentTreeBridge, DocumentTreeTransportFactory};

const PINTEREST_BROWSER_UA: &str = "Mozilla/5.0 (Linux; Android 15; Pixel 9 Pro) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Mobile Safari/537.36";

uniffi::setup_scaffolding!();

#[derive(Debug, thiserror::Error, uniffi::Error)]
pub enum CharkleFfiError {
    #[error("{detail}")]
    Core { detail: String },
    #[error("Invalid argument: {detail}")]
    InvalidArgument { detail: String },
    #[error("Internal error: {detail}")]
    Internal { detail: String },
    #[error("Not found: {detail}")]
    NotFound { detail: String },
    #[error("{detail}")]
    Cancelled { detail: String },
}

impl From<CoreError> for CharkleFfiError {
    fn from(err: CoreError) -> Self {
        Self::Core {
            detail: err.to_string(),
        }
    }
}

impl From<serde_json::Error> for CharkleFfiError {
    fn from(err: serde_json::Error) -> Self {
        Self::InvalidArgument {
            detail: format!("JSON codec error: {err}"),
        }
    }
}

/// Kotlin-implemented Android Keystore / EncryptedPreferences secret storage.
#[uniffi::export(callback_interface)]
pub trait AndroidSecretVault: Send + Sync {
    fn get_secret(&self, key: String) -> Option<String>;
    fn set_secret(&self, key: String, value: String) -> Result<(), CharkleFfiError>;
    fn delete_secret(&self, key: String) -> Result<(), CharkleFfiError>;
}

/// Optional Kotlin-implemented offline OCR bridge (e.g. ML Kit Chinese + Latin text recognition).
#[uniffi::export(callback_interface)]
pub trait AndroidOcrBridge: Send + Sync {
    fn recognize_text(&self, image_bytes: Vec<u8>) -> Option<String>;
}

/// Optional Kotlin-implemented native thumbnail generator (PDF `PdfRenderer`, video frames via
/// `MediaMetadataRetriever`, and HEIC/HEIF/AVIF decoding via Android `ImageDecoder`).
#[uniffi::export(callback_interface)]
pub trait AndroidThumbnailBridge: Send + Sync {
    fn generate_thumbnail_png(&self, file_path: String, max_side: u32) -> Option<Vec<u8>>;
}

/// Live push listener receiving `EngineEvent` payloads encoded as camelCase JSON.
#[uniffi::export(callback_interface)]
pub trait AndroidEngineEventListener: Send + Sync {
    fn on_event(&self, event_json: String);
}

/// Strictly monotonic byte-level progress callback for on-demand original downloads.
#[uniffi::export(callback_interface)]
pub trait AndroidOriginalDownloadProgressListener: Send + Sync {
    fn on_progress(&self, asset_id: String, received_bytes: i64, expected_bytes: Option<i64>);
}

/// PKCE authorization session returned to Kotlin for launching Chrome Custom Tabs.
#[derive(Debug, Clone, uniffi::Record)]
pub struct GooglePkceStartDto {
    pub auth_url: String,
    pub code_verifier: String,
    pub state: String,
    pub redirect_uri: String,
}

/// Loopback PKCE authorization session bound on `http://127.0.0.1:<port>/oauth2callback`,
/// matching Windows / macOS Desktop OAuth credentials (`client_secret.json` or Client ID + Secret).
#[derive(Debug, Clone, uniffi::Record)]
pub struct GoogleLoopbackAuthStartDto {
    pub session_id: String,
    pub auth_url: String,
    pub redirect_uri: String,
}

/// Summary of the stored Google OAuth client configuration (without exposing the secret).
#[derive(Debug, Clone, uniffi::Record)]
pub struct GoogleOAuthClientSummaryDto {
    pub client_id: String,
    pub reversed_client_id_scheme: String,
    pub has_client_secret: bool,
}

struct VaultAdapter {
    inner: Arc<dyn AndroidSecretVault>,
}

#[async_trait]
impl SecretVault for VaultAdapter {
    async fn get_secret(&self, key: &str) -> Result<Option<String>, String> {
        let vault = Arc::clone(&self.inner);
        let key_owned = key.to_string();
        tokio::task::spawn_blocking(move || vault.get_secret(key_owned))
            .await
            .map_err(|e| format!("SecretVault join error: {e}"))
    }

    async fn set_secret(&self, key: &str, value: &str) -> Result<(), String> {
        let vault = Arc::clone(&self.inner);
        let key_owned = key.to_string();
        let value_owned = value.to_string();
        tokio::task::spawn_blocking(move || vault.set_secret(key_owned, value_owned))
            .await
            .map_err(|e| format!("SecretVault join error: {e}"))?
            .map_err(|e| e.to_string())
    }

    async fn delete_secret(&self, key: &str) -> Result<(), String> {
        let vault = Arc::clone(&self.inner);
        let key_owned = key.to_string();
        tokio::task::spawn_blocking(move || vault.delete_secret(key_owned))
            .await
            .map_err(|e| format!("SecretVault join error: {e}"))?
            .map_err(|e| e.to_string())
    }
}

struct OcrAdapter {
    inner: Arc<dyn AndroidOcrBridge>,
}

#[async_trait]
impl NativeOcrProvider for OcrAdapter {
    async fn recognize_text(&self, image_bytes: &[u8]) -> Result<Option<String>, String> {
        let bridge = Arc::clone(&self.inner);
        let bytes = image_bytes.to_vec();
        tokio::task::spawn_blocking(move || bridge.recognize_text(bytes))
            .await
            .map_err(|e| format!("OCR bridge join error: {e}"))
    }
}

struct ThumbnailBridgeAdapter {
    inner: Arc<dyn AndroidThumbnailBridge>,
}

#[async_trait]
impl ShellThumbnailProvider for ThumbnailBridgeAdapter {
    async fn generate_thumbnail_png(
        &self,
        file_path: &Path,
        max_side: u32,
    ) -> Result<Option<Vec<u8>>, String> {
        let bridge = Arc::clone(&self.inner);
        let path_str = file_path.to_string_lossy().into_owned();
        tokio::task::spawn_blocking(move || bridge.generate_thumbnail_png(path_str, max_side))
            .await
            .map_err(|e| format!("Thumbnail bridge join error: {e}"))
    }
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SemanticSearchHitDto {
    asset: AssetRecord,
    score: f64,
    reason: String,
    source_label: String,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct SemanticSearchReportDto {
    query: String,
    summary: String,
    hits: Vec<SemanticSearchHitDto>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
struct CachedMediaPathsDto {
    #[serde(skip_serializing_if = "Option::is_none")]
    grid_thumb_path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    preview_thumb_path: Option<String>,
    #[serde(skip_serializing_if = "Option::is_none")]
    original_path: Option<String>,
}

#[derive(Deserialize)]
struct OAuthTokenEndpointResponse {
    access_token: String,
    #[serde(default)]
    refresh_token: Option<String>,
    #[serde(default)]
    expires_in: Option<i64>,
}

fn parse_uuid(raw: &str) -> Result<Uuid, CharkleFfiError> {
    Uuid::parse_str(raw.trim()).map_err(|_| CharkleFfiError::InvalidArgument {
        detail: format!("Invalid UUID: {raw}"),
    })
}

fn parse_opt_uuid(raw: Option<String>) -> Result<Option<Uuid>, CharkleFfiError> {
    match raw {
        Some(s) if !s.trim().is_empty() => Ok(Some(parse_uuid(&s)?)),
        _ => Ok(None),
    }
}

fn validate_export_path_with_ext(
    raw: &str,
    data_dir: &Path,
    expected_ext: &str,
) -> Result<PathBuf, CharkleFfiError> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed.contains('\0') {
        return Err(CharkleFfiError::InvalidArgument {
            detail: "Export destination path must not be empty or contain NUL bytes".to_string(),
        });
    }
    let path = PathBuf::from(trimmed);
    if !path.is_absolute() {
        return Err(CharkleFfiError::InvalidArgument {
            detail: "Export destination path must be absolute".to_string(),
        });
    }
    if path.components().any(|c| matches!(c, Component::ParentDir)) {
        return Err(CharkleFfiError::InvalidArgument {
            detail: "Export destination path must not contain parent traversal ('..')".to_string(),
        });
    }
    let ext_ok = path
        .extension()
        .and_then(|e| e.to_str())
        .is_some_and(|e| e.eq_ignore_ascii_case(expected_ext));
    if !ext_ok
        || path
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or("")
            .is_empty()
    {
        return Err(CharkleFfiError::InvalidArgument {
            detail: format!("Export destination must end with a valid .{expected_ext} file name"),
        });
    }
    if path.is_dir() {
        return Err(CharkleFfiError::InvalidArgument {
            detail: "Export destination must be a file path, not a directory".to_string(),
        });
    }
    let canonical_root = data_dir
        .canonicalize()
        .unwrap_or_else(|_| data_dir.to_path_buf());
    let candidate_parent = path
        .parent()
        .and_then(|p| p.canonicalize().ok())
        .unwrap_or_else(|| path.parent().map(Path::to_path_buf).unwrap_or_default());
    if path.starts_with(data_dir)
        || path.starts_with(&canonical_root)
        || candidate_parent.starts_with(&canonical_root)
    {
        return Err(CharkleFfiError::InvalidArgument {
            detail: "Export destination must not write inside the internal library data directory"
                .to_string(),
        });
    }
    Ok(path)
}

fn validate_charkleboard_export_path(
    raw: &str,
    data_dir: &Path,
) -> Result<PathBuf, CharkleFfiError> {
    validate_export_path_with_ext(raw, data_dir, "charkleboard")
}

fn derive_reversed_client_scheme(client_id: &str) -> String {
    let trimmed = client_id.trim();
    if let Some(prefix) = trimmed.strip_suffix(".apps.googleusercontent.com") {
        format!("com.googleusercontent.apps.{prefix}")
    } else {
        trimmed.split('.').rev().collect::<Vec<_>>().join(".")
    }
}

fn shared_runtime() -> Result<&'static Runtime, CharkleFfiError> {
    static RUNTIME: OnceLock<Result<Runtime, String>> = OnceLock::new();
    match RUNTIME.get_or_init(|| {
        tokio::runtime::Builder::new_multi_thread()
            .worker_threads(2)
            .enable_all()
            .build()
            .map_err(|e| format!("Failed to create Tokio runtime: {e}"))
    }) {
        Ok(rt) => Ok(rt),
        Err(msg) => Err(CharkleFfiError::Internal {
            detail: msg.clone(),
        }),
    }
}

type LoopbackCallbackResult = Result<(String, Option<String>), CoreError>;
type SharedLoopbackCallbackTx = Arc<TokioMutex<Option<oneshot::Sender<LoopbackCallbackResult>>>>;

struct PendingLoopbackAuth {
    session_id: String,
    code_verifier: String,
    state: String,
    redirect_uri: String,
    config: GoogleOAuthClientConfig,
    callback_rx: oneshot::Receiver<LoopbackCallbackResult>,
    cancel_rx: watch::Receiver<bool>,
}

#[derive(Default)]
struct LoopbackSessionSlot {
    active_session_id: Option<String>,
    expected_state: Option<String>,
    callback_tx: Option<SharedLoopbackCallbackTx>,
    cancel_tx: Option<watch::Sender<bool>>,
    pending: Option<PendingLoopbackAuth>,
}

/// Long-lived engine handle owned by `CharkleApplication` on Android.
#[derive(uniffi::Object)]
pub struct AndroidEngineHandle {
    engine: Arc<LiveCharkleEngine>,
    data_dir: PathBuf,
    runtime: &'static Runtime,
    http: Client,
    loopback_auth: Arc<TokioMutex<LoopbackSessionSlot>>,
    sync_config_write: Arc<SyncMutex<()>>,
    original_download_consumers: Arc<SyncMutex<HashMap<String, watch::Sender<bool>>>>,
}

#[uniffi::export]
impl AndroidEngineHandle {
    /// Opens a persistent Charkle library inside `data_dir` (`Library.sqlite3`, `Originals/`, `Thumbnails/`).
    #[uniffi::constructor]
    pub fn open(
        data_dir: String,
        vault: Box<dyn AndroidSecretVault>,
        ocr: Option<Box<dyn AndroidOcrBridge>>,
    ) -> Result<Arc<Self>, CharkleFfiError> {
        Self::open_with_bridges(data_dir, vault, ocr, None)
    }

    /// Opens a persistent Charkle library with optional native OCR & thumbnail bridges (PDF, video, HEIC/AVIF).
    #[uniffi::constructor]
    pub fn open_with_bridges(
        data_dir: String,
        vault: Box<dyn AndroidSecretVault>,
        ocr: Option<Box<dyn AndroidOcrBridge>>,
        thumbnails: Option<Box<dyn AndroidThumbnailBridge>>,
    ) -> Result<Arc<Self>, CharkleFfiError> {
        Self::open_with_platform_bridges(data_dir, vault, ocr, thumbnails, None)
    }

    #[uniffi::constructor]
    pub fn open_with_platform_bridges(
        data_dir: String,
        vault: Box<dyn AndroidSecretVault>,
        ocr: Option<Box<dyn AndroidOcrBridge>>,
        thumbnails: Option<Box<dyn AndroidThumbnailBridge>>,
        document_tree: Option<Box<dyn AndroidDocumentTreeBridge>>,
    ) -> Result<Arc<Self>, CharkleFfiError> {
        let root = PathBuf::from(data_dir.trim());
        if root.as_os_str().is_empty() {
            return Err(CharkleFfiError::InvalidArgument {
                detail: "data_dir must not be empty".to_string(),
            });
        }
        std::fs::create_dir_all(&root).map_err(|e| CharkleFfiError::Internal {
            detail: format!("Failed to create library directory: {e}"),
        })?;

        let runtime = shared_runtime()?;

        let db = Arc::new(LibraryDatabase::open(&root.join("Library.sqlite3"))?);
        let thumb_arc: Arc<dyn ShellThumbnailProvider> = match thumbnails {
            Some(bridge) => Arc::new(ThumbnailBridgeAdapter {
                inner: Arc::from(bridge),
            }),
            None => Arc::new(NoopShellThumbnailProvider),
        };
        let media = MediaPipeline::with_shell_thumbnail_provider(&root, thumb_arc)?;
        let vault_arc: Arc<dyn SecretVault> = Arc::new(VaultAdapter {
            inner: Arc::from(vault),
        });
        let ocr_arc: Arc<dyn NativeOcrProvider> = match ocr {
            Some(bridge) => Arc::new(OcrAdapter {
                inner: Arc::from(bridge),
            }),
            None => Arc::new(NoopOcrProvider),
        };

        let engine = LiveCharkleEngine::new(
            db,
            media,
            vault_arc,
            ocr_arc,
            Arc::new(BasicVolumeMountInspector),
            None,
        );
        let engine = Arc::new(match document_tree {
            Some(bridge) => engine.with_local_folder_transport_factory(Arc::new(
                DocumentTreeTransportFactory(Arc::from(bridge)),
            )),
            None => engine,
        });

        let http = Client::builder()
            .connect_timeout(Duration::from_secs(12))
            .timeout(Duration::from_secs(30))
            .redirect(reqwest::redirect::Policy::limited(8))
            .build()
            .unwrap_or_else(|_| Client::new());

        Ok(Arc::new(Self {
            engine,
            data_dir: root,
            runtime,
            http,
            loopback_auth: Arc::new(TokioMutex::new(LoopbackSessionSlot::default())),
            sync_config_write: Arc::new(SyncMutex::new(())),
            original_download_consumers: Arc::new(SyncMutex::new(HashMap::new())),
        }))
    }

    /// Registers a listener receiving live engine / sync events as camelCase JSON strings.
    pub fn subscribe_events(&self, listener: Box<dyn AndroidEngineEventListener>) {
        let mut rx = self.engine.subscribe_events();
        let mut conflict_rx = self.engine.subscribe_conflict_resolutions();
        let listener: Arc<dyn AndroidEngineEventListener> = Arc::from(listener);
        self.runtime.spawn(async move {
            let mut events_open = true;
            let mut conflicts_open = true;
            while events_open || conflicts_open {
                tokio::select! {
                    res = rx.recv(), if events_open => {
                        match res {
                            Ok(event) => {
                                if let Ok(json) = serde_json::to_string(&event) {
                                    let cb = Arc::clone(&listener);
                                    let _ = tokio::task::spawn_blocking(move || cb.on_event(json)).await;
                                }
                            }
                            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                                if let Ok(json) = serde_json::to_string(&EngineEvent::LibraryChanged) {
                                    let cb = Arc::clone(&listener);
                                    let _ = tokio::task::spawn_blocking(move || cb.on_event(json)).await;
                                }
                            }
                            Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                                events_open = false;
                            }
                        }
                    }
                    res = conflict_rx.recv(), if conflicts_open => {
                        match res {
                            Ok(count) if count > 0 => {
                                let json = serde_json::json!({
                                    "type": "syncConflictsResolved",
                                    "payload": { "count": count },
                                })
                                .to_string();
                                let cb = Arc::clone(&listener);
                                let _ = tokio::task::spawn_blocking(move || cb.on_event(json)).await;
                            }
                            Ok(_) => {}
                            Err(tokio::sync::broadcast::error::RecvError::Lagged(_)) => {
                                let json = serde_json::json!({
                                    "type": "syncConflictsResolved",
                                    "payload": { "count": 1 },
                                })
                                .to_string();
                                let cb = Arc::clone(&listener);
                                let _ = tokio::task::spawn_blocking(move || cb.on_event(json)).await;
                            }
                            Err(tokio::sync::broadcast::error::RecvError::Closed) => {
                                conflicts_open = false;
                            }
                        }
                    }
                }
            }
        });
    }

    pub fn engine_version(&self) -> String {
        env!("CARGO_PKG_VERSION").to_string()
    }

    // =========================================================================
    // Assets, Queries, Similarity & Quick Jump
    // =========================================================================

    pub fn fetch_assets_json(&self, criteria_json: String) -> Result<String, CharkleFfiError> {
        let criteria: FilterCriteria = if criteria_json.trim().is_empty() {
            FilterCriteria::default()
        } else {
            serde_json::from_str(&criteria_json)?
        };
        let assets = self.engine.fetch_assets(&criteria)?;
        Ok(serde_json::to_string(&assets)?)
    }

    pub fn fetch_asset_json(&self, asset_id: String) -> Result<Option<String>, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let maybe = self.engine.fetch_asset(id)?;
        Ok(match maybe {
            Some(asset) => Some(serde_json::to_string(&asset)?),
            None => None,
        })
    }

    pub fn library_asset_count(&self) -> Result<u64, CharkleFfiError> {
        Ok(self.engine.database().library_asset_count()? as u64)
    }

    pub fn fetch_stacked_assets_json(&self) -> Result<String, CharkleFfiError> {
        Ok(serde_json::to_string(
            &self.engine.database().fetch_stacked_assets()?,
        )?)
    }

    pub fn fetch_version_link_candidates_json(
        &self,
        anchor_id: String,
        query: String,
    ) -> Result<String, CharkleFfiError> {
        let Some(anchor) = self.engine.fetch_asset(parse_uuid(&anchor_id)?)? else {
            return Ok("[]".into());
        };
        let candidates = self
            .engine
            .database()
            .fetch_version_link_candidates(&anchor, &query, 60)?;
        Ok(serde_json::to_string(&candidates)?)
    }

    pub fn update_assets_json(&self, patch_json: String) -> Result<String, CharkleFfiError> {
        let patch: AssetBatchPatch = serde_json::from_str(&patch_json)?;
        let updated = self.engine.update_assets(&patch)?;
        Ok(serde_json::to_string(&updated)?)
    }

    pub fn permanently_delete_assets(
        &self,
        asset_ids: Vec<String>,
    ) -> Result<PermanentDeleteResultDto, CharkleFfiError> {
        let ids: Vec<Uuid> = asset_ids
            .iter()
            .map(|s| parse_uuid(s))
            .collect::<Result<_, _>>()?;
        let result = self.engine.permanently_delete_assets(&ids)?;
        Ok(PermanentDeleteResultDto {
            deleted_count: result.deleted_count as u32,
            skipped_non_trashed_count: result.skipped_non_trashed_count as u32,
            not_found_count: result.not_found_count as u32,
            skipped_count: (result.skipped_non_trashed_count + result.not_found_count) as u32,
        })
    }

    pub fn mark_asset_opened_json(
        &self,
        asset_id: String,
    ) -> Result<Option<String>, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let maybe = self.engine.mark_asset_opened(id)?;
        Ok(match maybe {
            Some(asset) => Some(serde_json::to_string(&asset)?),
            None => None,
        })
    }

    pub fn hydrate_image_metadata_json(
        &self,
        asset_id: String,
    ) -> Result<Option<String>, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let maybe = self.engine.hydrate_image_metadata(id)?;
        Ok(match maybe {
            Some(asset) => Some(serde_json::to_string(&asset)?),
            None => None,
        })
    }

    pub fn similar_assets_json(
        &self,
        asset_id: String,
        limit: u32,
    ) -> Result<String, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let items = self.engine.similar_assets(id, limit as usize)?;
        Ok(serde_json::to_string(&items)?)
    }

    pub fn suggest_folder_json(&self, asset_id: String) -> Result<Option<String>, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let suggestion = self.engine.suggest_folder(id)?;
        Ok(match suggestion {
            Some(s) => Some(serde_json::to_string(&s)?),
            None => None,
        })
    }

    pub fn quick_jump_json(&self, query: String, limit: u32) -> Result<String, CharkleFfiError> {
        let matches = self.engine.quick_jump(&query, limit as usize)?;
        Ok(serde_json::to_string(&matches)?)
    }

    pub fn semantic_search_local_json(
        &self,
        query: String,
        criteria_json: String,
        limit: u32,
    ) -> Result<String, CharkleFfiError> {
        let criteria: FilterCriteria = if criteria_json.trim().is_empty() {
            FilterCriteria::default()
        } else {
            serde_json::from_str(&criteria_json)?
        };
        let report =
            self.engine
                .semantic_search_local(&query, &criteria, limit as usize, &[], &[])?;
        let dto = SemanticSearchReportDto {
            query: report.query,
            summary: report.summary,
            hits: report
                .hits
                .into_iter()
                .map(|h| SemanticSearchHitDto {
                    asset: h.asset,
                    score: h.score,
                    reason: h.reason,
                    source_label: h.source_label.to_string(),
                })
                .collect(),
        };
        Ok(serde_json::to_string(&dto)?)
    }

    pub fn inbox_count(&self) -> Result<u64, CharkleFfiError> {
        Ok(self.engine.inbox_count()? as u64)
    }

    pub fn fetch_tag_counts_json(&self) -> Result<String, CharkleFfiError> {
        let counts = self.engine.fetch_tag_counts()?;
        Ok(serde_json::to_string(&counts)?)
    }

    // =========================================================================
    // Folders & Smart Folders
    // =========================================================================

    pub fn fetch_folders_json(&self) -> Result<String, CharkleFfiError> {
        Ok(serde_json::to_string(&self.engine.fetch_folders()?)?)
    }

    pub fn create_folder_json(
        &self,
        name: String,
        parent_id: Option<String>,
    ) -> Result<String, CharkleFfiError> {
        let folder = self
            .engine
            .create_folder(&name, parse_opt_uuid(parent_id)?)?;
        Ok(serde_json::to_string(&folder)?)
    }

    pub fn rename_folder_json(
        &self,
        folder_id: String,
        new_name: String,
    ) -> Result<String, CharkleFfiError> {
        let folder = self
            .engine
            .rename_folder(parse_uuid(&folder_id)?, &new_name)?;
        Ok(serde_json::to_string(&folder)?)
    }

    pub fn move_folder_json(
        &self,
        folder_id: String,
        new_parent_id: Option<String>,
        insert_at_index: Option<u32>,
    ) -> Result<String, CharkleFfiError> {
        let folders = self.engine.move_folder(
            parse_uuid(&folder_id)?,
            parse_opt_uuid(new_parent_id)?,
            insert_at_index.map(|i| i as usize),
        )?;
        Ok(serde_json::to_string(&folders)?)
    }

    pub fn update_folder_appearance_json(
        &self,
        folder_id: String,
        color_hex: Option<String>,
        custom_symbol: Option<String>,
    ) -> Result<String, CharkleFfiError> {
        let folder = self.engine.update_folder_appearance(
            parse_uuid(&folder_id)?,
            color_hex,
            custom_symbol,
        )?;
        Ok(serde_json::to_string(&folder)?)
    }

    pub fn delete_folder(
        &self,
        folder_id: String,
        trash_contents: bool,
    ) -> Result<(), CharkleFfiError> {
        self.engine
            .delete_folder(parse_uuid(&folder_id)?, trash_contents)?;
        Ok(())
    }

    pub fn fetch_smart_folders_json(&self) -> Result<String, CharkleFfiError> {
        Ok(serde_json::to_string(&self.engine.fetch_smart_folders()?)?)
    }

    /// Fetches non-trashed assets matching a Smart Folder's rule composed with optional user filters.
    pub fn fetch_smart_folder_assets_json(
        &self,
        smart_folder_id: String,
        criteria_json: String,
    ) -> Result<String, CharkleFfiError> {
        let target_id = parse_uuid(&smart_folder_id)?;
        let smart_folders = self.engine.fetch_smart_folders()?;
        let Some(smart_folder) = smart_folders.into_iter().find(|sf| sf.id == target_id) else {
            return Ok("[]".to_string());
        };
        let mut criteria: FilterCriteria = if criteria_json.trim().is_empty() {
            FilterCriteria::default()
        } else {
            serde_json::from_str(&criteria_json)?
        };
        criteria.folder_id = None;
        criteria.only_inbox = false;
        criteria.only_trashed = false;
        criteria.include_trashed = false;

        let candidates = self.engine.fetch_assets(&criteria)?;
        let matched: Vec<AssetRecord> = candidates
            .into_iter()
            .filter(|asset| smart_folder.rule.matches(asset))
            .collect();
        Ok(serde_json::to_string(&matched)?)
    }

    // =========================================================================
    // Moodboards
    // =========================================================================

    pub fn fetch_boards_json(&self) -> Result<String, CharkleFfiError> {
        Ok(serde_json::to_string(&self.engine.fetch_boards()?)?)
    }

    pub fn fetch_board_json(&self, board_id: String) -> Result<Option<String>, CharkleFfiError> {
        let maybe = self.engine.fetch_board(parse_uuid(&board_id)?)?;
        Ok(match maybe {
            Some(doc) => Some(serde_json::to_string(&doc)?),
            None => None,
        })
    }

    pub fn create_board_json(&self, title: String) -> Result<String, CharkleFfiError> {
        let clean = title.trim();
        let doc = MoodboardDocument::new(if clean.is_empty() {
            "未命名情绪板"
        } else {
            clean
        });
        let saved = self.engine.save_board(&doc)?;
        Ok(serde_json::to_string(&saved)?)
    }

    pub fn save_board_json(&self, document_json: String) -> Result<String, CharkleFfiError> {
        let doc: MoodboardDocument = serde_json::from_str(&document_json)?;
        let saved = self.engine.save_board(&doc)?;
        Ok(serde_json::to_string(&saved)?)
    }

    pub fn save_board_edit_json(
        &self,
        document_json: String,
        base_json: String,
    ) -> Result<String, CharkleFfiError> {
        let doc: MoodboardDocument = serde_json::from_str(&document_json)?;
        let base: MoodboardDocument = serde_json::from_str(&base_json)?;
        let saved = self.engine.save_board_edit(&doc, &base)?;
        Ok(serde_json::to_string(&saved)?)
    }

    pub fn solve_editorial_layout_json(
        &self,
        document_json: String,
        container_width: f64,
    ) -> Result<String, CharkleFfiError> {
        let doc: MoodboardDocument = serde_json::from_str(&document_json)?;
        let result = self.engine.solve_editorial_layout(&doc, container_width)?;
        Ok(serde_json::to_string(&result)?)
    }

    pub fn delete_board(&self, board_id: String) -> Result<(), CharkleFfiError> {
        self.engine.delete_board(parse_uuid(&board_id)?)?;
        Ok(())
    }

    pub fn set_board_pinned_offline_json(
        &self,
        board_id: String,
        pinned: bool,
    ) -> Result<String, CharkleFfiError> {
        let doc = self
            .engine
            .set_board_pinned_offline(parse_uuid(&board_id)?, pinned)?;
        Ok(serde_json::to_string(&doc)?)
    }

    pub fn export_board_image_bytes(
        &self,
        board_id: String,
        options_json: String,
    ) -> Result<Vec<u8>, CharkleFfiError> {
        let doc = self
            .engine
            .fetch_board(parse_uuid(&board_id)?)?
            .ok_or_else(|| CharkleFfiError::Core {
                detail: format!("Board not found: {board_id}"),
            })?;
        let options: MoodboardExportOptions = if options_json.trim().is_empty() {
            MoodboardExportOptions::default()
        } else {
            serde_json::from_str(&options_json)?
        };
        Ok(self.engine.export_board_image_bytes(&doc, &options)?)
    }

    pub fn export_board_figma_bridge_json(
        &self,
        board_id: String,
        options_json: String,
        destination_path: String,
    ) -> Result<String, CharkleFfiError> {
        let safe_dest = validate_charkleboard_export_path(&destination_path, &self.data_dir)?;
        let doc = self
            .engine
            .fetch_board(parse_uuid(&board_id)?)?
            .ok_or_else(|| CharkleFfiError::Core {
                detail: format!("Board not found: {board_id}"),
            })?;
        let options: MoodboardExportOptions = if options_json.trim().is_empty() {
            MoodboardExportOptions::default()
        } else {
            serde_json::from_str(&options_json)?
        };
        let report = self
            .engine
            .export_board_figma_bridge(&doc, &options, &safe_dest)?;
        Ok(serde_json::to_string(&report)?)
    }

    pub fn export_board_pureref_json(
        &self,
        board_id: String,
        destination_path: String,
    ) -> Result<String, CharkleFfiError> {
        let safe_dest = validate_export_path_with_ext(&destination_path, &self.data_dir, "pur")?;
        let doc = self
            .engine
            .fetch_board(parse_uuid(&board_id)?)?
            .ok_or_else(|| CharkleFfiError::Core {
                detail: format!("Board not found: {board_id}"),
            })?;
        let report = self.engine.export_moodboard_to_pure_ref(&doc, &safe_dest)?;
        Ok(serde_json::to_string(&report)?)
    }

    pub fn resolve_primary_stack_asset_json(
        &self,
        asset_id: String,
    ) -> Result<Option<String>, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let maybe = self.engine.resolve_primary_stack_asset(id)?;
        Ok(match maybe {
            Some(asset) => Some(serde_json::to_string(&asset)?),
            None => None,
        })
    }

    // =========================================================================
    // Pinterest Spatial Layout & Library Duplicate Index
    // =========================================================================

    pub fn pinterest_existing_imported_pin_ids(&self) -> Vec<String> {
        let mut ids: Vec<String> = PinterestImportService::existing_imported_pin_ids(&self.engine)
            .into_iter()
            .collect();
        ids.sort();
        ids
    }

    pub fn pinterest_compute_spatial_layout_json(
        &self,
        pins_json: String,
        card_width: f64,
        gap: f64,
    ) -> Result<String, CharkleFfiError> {
        let pins: Vec<PinterestPin> = serde_json::from_str(&pins_json)?;
        let mut layout = PinterestSpatialLayout::new(card_width, gap);
        layout.append(&pins);
        Ok(serde_json::to_string(layout.cards())?)
    }

    // =========================================================================
    // Media Paths & Cache Budget
    // =========================================================================

    /// Batch-resolves grid, preview, and original paths for the requested assets.
    pub fn resolve_media_paths_json(
        &self,
        asset_ids: Vec<String>,
    ) -> Result<String, CharkleFfiError> {
        if asset_ids.is_empty() {
            return Ok("{}".to_string());
        }
        let media = self.engine.media();
        let ids: HashSet<Uuid> = asset_ids
            .iter()
            .filter_map(|raw| Uuid::parse_str(raw.trim()).ok())
            .collect();
        let mut originals = HashMap::new();
        for asset in self
            .engine
            .database()
            .fetch_assets_by_ids(&ids.iter().copied().collect::<Vec<_>>())?
        {
            if let Some(path) = media.cached_original(&asset) {
                originals.insert(asset.id, path);
            }
        }
        let mut resolved: BTreeMap<String, CachedMediaPathsDto> = BTreeMap::new();
        for id in ids {
            let canonical_key = format_swift_uuid(&id);
            let grid = media
                .display_thumbnail_url(id, ThumbnailTier::Grid520)
                .map(|p| p.to_string_lossy().into_owned());
            let preview = media
                .display_thumbnail_url(id, ThumbnailTier::Preview1400)
                .map(|p| p.to_string_lossy().into_owned());
            let original = originals.get(&id).map(|p| p.to_string_lossy().into_owned());
            resolved.insert(
                canonical_key,
                CachedMediaPathsDto {
                    grid_thumb_path: grid,
                    preview_thumb_path: preview,
                    original_path: original,
                },
            );
        }
        Ok(serde_json::to_string(&resolved)?)
    }

    pub fn cached_thumbnail_path(
        &self,
        asset_id: String,
        preview_tier: bool,
    ) -> Result<Option<String>, CharkleFfiError> {
        let tier = if preview_tier {
            ThumbnailTier::Preview1400
        } else {
            ThumbnailTier::Grid520
        };
        let id = parse_uuid(&asset_id)?;
        Ok(self
            .engine
            .media()
            .display_thumbnail_url(id, tier)
            .or_else(|| self.engine.cached_thumbnail_path(id, tier))
            .map(|p| p.to_string_lossy().into_owned()))
    }

    pub fn cached_original_path(
        &self,
        asset_id: String,
    ) -> Result<Option<String>, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let Some(asset) = self.engine.fetch_asset(id)? else {
            return Ok(None);
        };
        Ok(self
            .engine
            .cached_original_path(&asset)
            .map(|p| p.to_string_lossy().into_owned()))
    }

    pub fn cache_stats_json(&self) -> Result<String, CharkleFfiError> {
        Ok(serde_json::to_string(&self.engine.cache_stats()?)?)
    }

    pub fn set_cache_budget_bytes(&self, bytes: i64) -> Result<i64, CharkleFfiError> {
        Ok(self.engine.set_cache_budget_bytes(bytes)?)
    }

    pub fn evict_cache_now_json(&self) -> Result<String, CharkleFfiError> {
        Ok(serde_json::to_string(&self.engine.evict_cache_now()?)?)
    }

    pub fn touch_active_original(&self, asset_id: String) -> Result<(), CharkleFfiError> {
        self.engine.touch_active_original(parse_uuid(&asset_id)?);
        Ok(())
    }

    /// Resolves and deduplicates selected asset IDs in selection order with no count cap.
    /// When `exact_version == false`, maps each asset to its Version Stack primary.
    pub fn deduplicate_export_asset_ids(
        &self,
        asset_ids: Vec<String>,
        exact_version: bool,
    ) -> Result<Vec<String>, CharkleFfiError> {
        if asset_ids.is_empty() {
            return Ok(Vec::new());
        }
        let parsed: Vec<Uuid> = asset_ids
            .iter()
            .map(|raw| parse_uuid(raw))
            .collect::<Result<_, _>>()?;
        let deduplicated = self
            .engine
            .deduplicated_export_asset_ids(&parsed, exact_version)?;
        Ok(deduplicated.iter().map(format_swift_uuid).collect())
    }

    /// Acquires a token-managed eviction-protection lease covering `asset_ids`.
    pub fn begin_original_cache_lease(
        &self,
        asset_ids: Vec<String>,
    ) -> Result<Option<String>, CharkleFfiError> {
        if asset_ids.is_empty() {
            return Ok(None);
        }
        let parsed: Vec<Uuid> = asset_ids
            .iter()
            .map(|raw| parse_uuid(raw))
            .collect::<Result<_, _>>()?;
        Ok(self
            .engine
            .begin_original_cache_lease(parsed)
            .map(|token| format_swift_uuid(&token)))
    }

    /// Releases a previously acquired eviction-protection lease token.
    pub fn end_original_cache_lease(&self, lease_token: String) -> Result<(), CharkleFfiError> {
        self.engine
            .end_original_cache_lease(parse_uuid(&lease_token)?);
        Ok(())
    }

    /// Updates `original_cache` access timestamps for all `asset_ids` in a single SQLite transaction.
    pub fn touch_cached_originals(&self, asset_ids: Vec<String>) -> Result<(), CharkleFfiError> {
        if asset_ids.is_empty() {
            return Ok(());
        }
        let parsed: Vec<Uuid> = asset_ids
            .iter()
            .map(|raw| parse_uuid(raw))
            .collect::<Result<_, _>>()?;
        self.engine.touch_cached_originals(&parsed)?;
        Ok(())
    }

    /// Batch-resolves ONLY verified cached original file paths (strictly never returns thumbnails).
    pub fn cached_original_paths_json(
        &self,
        asset_ids: Vec<String>,
    ) -> Result<String, CharkleFfiError> {
        if asset_ids.is_empty() {
            return Ok("{}".to_string());
        }
        let mut parsed = Vec::with_capacity(asset_ids.len());
        let mut seen = HashSet::with_capacity(asset_ids.len());
        for raw in &asset_ids {
            if let Ok(id) = Uuid::parse_str(raw.trim()) {
                if seen.insert(id) {
                    parsed.push(id);
                }
            }
        }
        let media = self.engine.media();
        let mut resolved: BTreeMap<String, String> = BTreeMap::new();
        for asset in self.engine.database().fetch_assets_by_ids(&parsed)? {
            if let Some(path) = media.cached_original(&asset) {
                resolved.insert(
                    format_swift_uuid(&asset.id),
                    path.to_string_lossy().into_owned(),
                );
            }
        }
        Ok(serde_json::to_string(&resolved)?)
    }

    // =========================================================================
    // Readable Originals Migration, Title-to-File Rename & Sync Conflicts
    // =========================================================================

    /// Migrates legacy flat cached originals to `Originals/<UUID>/<storageFileName>` if needed.
    pub async fn migrate_originals_to_readable_layout(&self) -> Result<u64, CharkleFfiError> {
        let engine = Arc::clone(&self.engine);
        let moved = self
            .runtime
            .spawn(async move {
                engine
                    .migrate_originals_to_readable_layout_if_needed()
                    .await
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Readable originals migration task failed: {e}"),
            })?;
        Ok(moved as u64)
    }

    /// Drains any pending sync content conflicts into version stacks and returns resolved items as JSON.
    pub async fn drain_pending_content_conflicts_json(&self) -> Result<String, CharkleFfiError> {
        let engine = Arc::clone(&self.engine);
        let resolved = self
            .runtime
            .spawn(async move { engine.resolve_pending_content_conflicts().await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Conflict resolution task failed: {e}"),
            })?;
        Ok(serde_json::to_string(&resolved)?)
    }

    /// Computes the sanitized target `fileName` for a manual title rename while preserving extension case.
    pub fn suggested_file_name_for_title(
        &self,
        current_file_name: String,
        to_title: String,
    ) -> String {
        LiveCharkleEngine::suggested_original_file_name(&current_file_name, &to_title)
    }

    /// Renames an asset's `fileName` and local cached original to match a manually edited title.
    pub fn rename_original_file_json(
        &self,
        asset_id: String,
        to_title: String,
    ) -> Result<String, CharkleFfiError> {
        let updated = self
            .engine
            .rename_original_file(parse_uuid(&asset_id)?, &to_title)?;
        Ok(serde_json::to_string(&updated)?)
    }

    // =========================================================================
    // Video Cover Frame, Clip Annotations & Local Video Cache Release
    // =========================================================================

    pub fn update_asset_cover_image_json(
        &self,
        asset_id: String,
        image_bytes: Vec<u8>,
    ) -> Result<String, CharkleFfiError> {
        let updated = self
            .engine
            .update_asset_cover_image(parse_uuid(&asset_id)?, &image_bytes)?;
        Ok(serde_json::to_string(&updated)?)
    }

    pub fn upsert_video_clip_annotation_json(
        &self,
        asset_id: String,
        input_json: String,
        thumbnail_bytes: Option<Vec<u8>>,
    ) -> Result<String, CharkleFfiError> {
        let input: VideoClipAnnotationInput = serde_json::from_str(&input_json)?;
        let updated = self.engine.upsert_video_clip_annotation(
            parse_uuid(&asset_id)?,
            input,
            thumbnail_bytes.as_deref(),
        )?;
        Ok(serde_json::to_string(&updated)?)
    }

    pub fn delete_video_clip_annotation_json(
        &self,
        asset_id: String,
        clip_id: String,
    ) -> Result<String, CharkleFfiError> {
        let updated = self
            .engine
            .delete_video_clip_annotation(parse_uuid(&asset_id)?, parse_uuid(&clip_id)?)?;
        Ok(serde_json::to_string(&updated)?)
    }

    pub fn cached_clip_thumbnail_path(
        &self,
        asset_id: String,
        clip_id: String,
    ) -> Result<Option<String>, CharkleFfiError> {
        Ok(self
            .engine
            .cached_clip_thumbnail_path(parse_uuid(&asset_id)?, parse_uuid(&clip_id)?)
            .map(|p| p.to_string_lossy().into_owned()))
    }

    pub fn release_bookmark_local_videos_json(
        &self,
        asset_ids: Vec<String>,
        allow_pinned: bool,
    ) -> Result<String, CharkleFfiError> {
        let ids: Vec<Uuid> = asset_ids
            .iter()
            .map(|s| parse_uuid(s))
            .collect::<Result<_, _>>()?;
        let report = self
            .engine
            .release_bookmark_local_videos(&ids, allow_pinned)?;
        Ok(serde_json::to_string(&report)?)
    }

    // =========================================================================
    // Sync Configuration (Sync-Free Read/Write)
    // =========================================================================

    pub fn sync_config_json(&self) -> Result<String, CharkleFfiError> {
        Ok(serde_json::to_string(&self.engine.read_sync_config()?)?)
    }

    pub fn save_sync_config_json(&self, config_json: String) -> Result<(), CharkleFfiError> {
        let config: DriveSyncConfig = serde_json::from_str(&config_json)?;
        let _guard = lock_sync_config(&self.sync_config_write)?;
        self.engine.save_sync_config(config)?;
        Ok(())
    }

    /// Returns the committed config, or None when another writer changed the snapshot.
    pub fn compare_and_save_sync_config_json(
        &self,
        expected_json: String,
        updated_json: String,
    ) -> Result<Option<String>, CharkleFfiError> {
        let expected: DriveSyncConfig = serde_json::from_str(&expected_json)?;
        let updated: DriveSyncConfig = serde_json::from_str(&updated_json)?;
        let _guard = lock_sync_config(&self.sync_config_write)?;
        if self.engine.read_sync_config()? != expected {
            return Ok(None);
        }
        self.engine.save_sync_config(updated)?;
        self.sync_config_json().map(Some)
    }
}

/// Async operations executed on Tokio so Kotlin calls them cleanly as `suspend fun`.
#[uniffi::export(async_runtime = "tokio")]
impl AndroidEngineHandle {
    pub async fn ingest_local_files_json(
        &self,
        paths: Vec<String>,
        target_folder_id: Option<String>,
        target_board_id: Option<String>,
    ) -> Result<String, CharkleFfiError> {
        let folder_id = parse_opt_uuid(target_folder_id)?;
        let board_id = parse_opt_uuid(target_board_id)?;
        let path_bufs: Vec<PathBuf> = paths
            .into_iter()
            .map(|p| p.trim().to_string())
            .filter(|p| !p.is_empty())
            .map(PathBuf::from)
            .collect();
        let engine = Arc::clone(&self.engine);
        let assets = self
            .runtime
            .spawn(async move {
                let report = engine
                    .ingest_local_paths(path_bufs, folder_id, board_id)
                    .await?;
                let mut hydrated = Vec::with_capacity(report.assets.len());
                for asset in report.assets {
                    if asset.media_kind == MediaKind::Document {
                        let _ = engine.read_structured_document(asset.id).await;
                        if let Ok(Some(fresh)) = engine.fetch_asset(asset.id) {
                            hydrated.push(fresh);
                            continue;
                        }
                    }
                    hydrated.push(asset);
                }
                Ok::<_, CoreError>(hydrated)
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Ingest task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&assets)?)
    }

    pub async fn ingest_text_note_json(
        &self,
        text: String,
        title: Option<String>,
        target_folder_id: Option<String>,
    ) -> Result<String, CharkleFfiError> {
        let trimmed = text.trim();
        if trimmed.is_empty() {
            return Err(CharkleFfiError::InvalidArgument {
                detail: "文本笔记内容不能为空".to_string(),
            });
        }
        let folder_id = parse_opt_uuid(target_folder_id)?;
        let derived_title = title
            .map(|t| t.trim().to_string())
            .filter(|t| !t.is_empty())
            .unwrap_or_else(|| {
                trimmed
                    .lines()
                    .map(str::trim)
                    .find(|l| !l.is_empty())
                    .map(|l| l.trim_start_matches('#').trim().chars().take(40).collect())
                    .filter(|s: &String| !s.is_empty())
                    .unwrap_or_else(|| "文本笔记".to_string())
            });
        let engine = Arc::clone(&self.engine);
        let input = CaptureInput::TextSnippet {
            title: derived_title,
            text,
            source_url: None,
        };
        let assets = self
            .runtime
            .spawn(async move {
                let imported = engine.ingest(vec![input], folder_id, None).await?;
                let mut hydrated = Vec::with_capacity(imported.len());
                for asset in imported {
                    if asset.media_kind == MediaKind::Document {
                        let _ = engine.read_structured_document(asset.id).await;
                        if let Ok(Some(fresh)) = engine.fetch_asset(asset.id) {
                            hydrated.push(fresh);
                            continue;
                        }
                    }
                    hydrated.push(asset);
                }
                Ok::<_, CoreError>(hydrated)
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Text note ingest failed: {e}"),
            })??;
        Ok(serde_json::to_string(&assets)?)
    }

    pub async fn ingest_web_url_json(
        &self,
        url: String,
        title: Option<String>,
        notes: Option<String>,
        target_folder_id: Option<String>,
    ) -> Result<String, CharkleFfiError> {
        let folder_id = parse_opt_uuid(target_folder_id)?;
        let engine = Arc::clone(&self.engine);
        let input = CaptureInput::WebUrl { url, title, notes };
        let assets = self
            .runtime
            .spawn(async move { engine.ingest(vec![input], folder_id, None).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Web ingest task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&assets)?)
    }

    pub async fn ingest_image_bytes_json(
        &self,
        data: Vec<u8>,
        suggested_name: String,
        source_url: Option<String>,
        target_folder_id: Option<String>,
    ) -> Result<String, CharkleFfiError> {
        let folder_id = parse_opt_uuid(target_folder_id)?;
        let engine = Arc::clone(&self.engine);
        let input = CaptureInput::ImageData {
            data,
            suggested_name,
            source_url,
        };
        let assets = self
            .runtime
            .spawn(async move { engine.ingest(vec![input], folder_id, None).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Image ingest task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&assets)?)
    }

    pub async fn original_path_or_download(
        &self,
        asset_id: String,
    ) -> Result<String, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let engine = Arc::clone(&self.engine);
        let path = self
            .runtime
            .spawn(async move { engine.original_path_or_download(id).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Download task failed: {e}"),
            })??;
        Ok(path.to_string_lossy().into_owned())
    }

    /// Downloads (or returns cached) original for `asset_id` with strictly ordered monotonic byte
    /// progress callbacks and per-consumer cancellation isolated from other active consumers.
    pub async fn download_original_with_progress(
        &self,
        asset_id: String,
        consumer_id: String,
        listener: Option<Box<dyn AndroidOriginalDownloadProgressListener>>,
    ) -> Result<String, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let asset_id_upper = format_swift_uuid(&id);
        let consumer_key = if consumer_id.trim().is_empty() {
            format_swift_uuid(&Uuid::new_v4())
        } else {
            consumer_id.trim().to_string()
        };

        struct ConsumerCancellationGuard {
            consumers: Arc<SyncMutex<HashMap<String, watch::Sender<bool>>>>,
            key: String,
            tx: watch::Sender<bool>,
        }
        impl Drop for ConsumerCancellationGuard {
            fn drop(&mut self) {
                self.tx.send_replace(true);
                let mut guard = self.consumers.lock().unwrap_or_else(|e| e.into_inner());
                guard.remove(&self.key);
            }
        }

        let (cancel_tx, mut cancel_rx) = watch::channel(false);
        {
            let mut guard = self
                .original_download_consumers
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            if let Some(prev) = guard.insert(consumer_key.clone(), cancel_tx.clone()) {
                prev.send_replace(true);
            }
        }
        let _cancel_guard = ConsumerCancellationGuard {
            consumers: Arc::clone(&self.original_download_consumers),
            key: consumer_key,
            tx: cancel_tx,
        };

        let progress_reporter: Option<charkle_core::sync::OriginalProgressReporter> =
            listener.map(|cb| {
                let cb: Arc<dyn AndroidOriginalDownloadProgressListener> = Arc::from(cb);
                let (ptx, mut prx) = tokio::sync::mpsc::unbounded_channel::<(i64, Option<i64>)>();
                let aid = asset_id_upper.clone();
                self.runtime.spawn(async move {
                    while let Some((received, expected)) = prx.recv().await {
                        let cb_clone = Arc::clone(&cb);
                        let aid_clone = aid.clone();
                        let _ = tokio::task::spawn_blocking(move || {
                            cb_clone.on_progress(aid_clone, received, expected);
                        })
                        .await;
                    }
                });
                Arc::new(move |received: i64, expected: Option<i64>| {
                    let _ = ptx.send((received, expected));
                }) as charkle_core::sync::OriginalProgressReporter
            });

        let engine = Arc::clone(&self.engine);
        let path = self
            .runtime
            .spawn(async move {
                let wait_cancelled = async {
                    if *cancel_rx.borrow() {
                        return;
                    }
                    loop {
                        if cancel_rx.changed().await.is_err() || *cancel_rx.borrow() {
                            return;
                        }
                    }
                };
                tokio::select! {
                    biased;
                    _ = wait_cancelled => Err(CharkleFfiError::Cancelled {
                        detail: "已取消原文件下载".to_string(),
                    }),
                    res = engine.original_path_or_download_with_progress(id, progress_reporter) => {
                        res.map_err(CharkleFfiError::from)
                    }
                }
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Download task failed: {e}"),
            })??;
        Ok(path.to_string_lossy().into_owned())
    }

    /// Cancels an active per-consumer original download started via `download_original_with_progress`.
    pub fn cancel_original_download_consumer(&self, consumer_id: String) {
        let key = consumer_id.trim();
        if key.is_empty() {
            return;
        }
        let guard = self
            .original_download_consumers
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if let Some(tx) = guard.get(key) {
            tx.send_replace(true);
        }
    }

    pub async fn sync_status_json(&self) -> Result<String, CharkleFfiError> {
        let engine = Arc::clone(&self.engine);
        let status = self
            .runtime
            .spawn(async move {
                let mut status = engine.sync_status().await;
                hydrate_persisted_google_account(&engine, &mut status).await;
                status
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Sync status task failed: {e}"),
            })?;
        Ok(serde_json::to_string(&status)?)
    }

    pub async fn sync_now_json(&self) -> Result<String, CharkleFfiError> {
        let engine = Arc::clone(&self.engine);
        let report = self
            .runtime
            .spawn(async move { engine.sync_now().await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Sync task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&report)?)
    }

    pub async fn sync_scheduled_json(&self) -> Result<String, CharkleFfiError> {
        // Keep the signal in the UniFFI future so Kotlin cancellation reaches the
        // Rust task, which finishes any current transfer before it releases the lock.
        struct CancelOnDrop(watch::Sender<bool>);
        impl Drop for CancelOnDrop {
            fn drop(&mut self) {
                self.0.send_replace(true);
            }
        }
        let (signal, cancellation) = watch::channel(false);
        let _cancel = CancelOnDrop(signal);
        let engine = Arc::clone(&self.engine);
        let report = self
            .runtime
            .spawn(async move { engine.sync_scheduled(cancellation).await })
            .await
            .map_err(|error| CharkleFfiError::Internal {
                detail: format!("Scheduled sync task failed: {error}"),
            })??;
        Ok(serde_json::to_string(&report)?)
    }

    pub async fn sync_quietly_if_ready_json(
        &self,
        respect_auto_sync_enabled: bool,
    ) -> Result<Option<String>, CharkleFfiError> {
        let engine = Arc::clone(&self.engine);
        let maybe_report = self
            .runtime
            .spawn(async move {
                engine
                    .sync_quietly_if_ready(respect_auto_sync_enabled)
                    .await
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Quiet sync task failed: {e}"),
            })??;
        Ok(match maybe_report {
            Some(report) => Some(serde_json::to_string(&report)?),
            None => None,
        })
    }

    pub async fn sync_backend_json(&self, backend_id: String) -> Result<String, CharkleFfiError> {
        let id = parse_uuid(&backend_id)?;
        let engine = Arc::clone(&self.engine);
        let report = self
            .runtime
            .spawn(async move { engine.sync_backend(id).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Backend sync task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&report)?)
    }

    pub async fn test_backend_connection_json(
        &self,
        profile_json: String,
        webdav_password: Option<String>,
    ) -> Result<String, CharkleFfiError> {
        let profile: SyncBackendProfile = serde_json::from_str(&profile_json)?;
        let engine = Arc::clone(&self.engine);
        let info = self
            .runtime
            .spawn(async move {
                engine
                    .test_backend_connection(&profile, webdav_password.as_deref())
                    .await
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Connection test failed: {e}"),
            })??;
        Ok(serde_json::to_string(&info)?)
    }

    pub async fn save_backend_webdav_password(
        &self,
        backend_id: String,
        password: String,
    ) -> Result<(), CharkleFfiError> {
        let id = parse_uuid(&backend_id)?;
        let engine = Arc::clone(&self.engine);
        self.runtime
            .spawn(async move { engine.save_backend_webdav_password(id, &password).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Save password failed: {e}"),
            })??;
        Ok(())
    }

    pub async fn has_backend_webdav_password(
        &self,
        backend_id: String,
    ) -> Result<bool, CharkleFfiError> {
        let id = parse_uuid(&backend_id)?;
        let engine = Arc::clone(&self.engine);
        self.runtime
            .spawn(async move { engine.has_backend_webdav_password(id).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Password check failed: {e}"),
            })
    }

    pub async fn save_google_oauth_client_id(
        &self,
        client_id: String,
        client_secret: Option<String>,
    ) -> Result<GoogleOAuthClientSummaryDto, CharkleFfiError> {
        let trimmed_id = client_id.trim();
        if trimmed_id.is_empty() {
            return Err(CharkleFfiError::InvalidArgument {
                detail: "Google OAuth Client ID 不能为空".to_string(),
            });
        }
        let cfg =
            GoogleOAuthClientConfig::new(trimmed_id, client_secret.unwrap_or_default().trim());
        let summary = summary_from_oauth_config(&cfg);
        let engine = Arc::clone(&self.engine);
        self.runtime
            .spawn(async move { engine.oauth().save_client_config(&cfg).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("OAuth save failed: {e}"),
            })??;
        Ok(summary)
    }

    pub async fn import_google_oauth_client_json(
        &self,
        raw_json: Vec<u8>,
    ) -> Result<GoogleOAuthClientSummaryDto, CharkleFfiError> {
        let cfg = GoogleOAuthClientConfig::parse_client_secret_json(&raw_json)?;
        let summary = summary_from_oauth_config(&cfg);
        let engine = Arc::clone(&self.engine);
        self.runtime
            .spawn(async move { engine.oauth().save_client_config(&cfg).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("OAuth import failed: {e}"),
            })??;
        Ok(summary)
    }

    pub async fn has_google_oauth_client(&self) -> Result<bool, CharkleFfiError> {
        let engine = Arc::clone(&self.engine);
        let cfg = self
            .runtime
            .spawn(async move { engine.oauth().stored_config().await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("OAuth config lookup failed: {e}"),
            })??;
        Ok(cfg.is_some())
    }

    pub async fn google_oauth_client_summary(
        &self,
    ) -> Result<Option<GoogleOAuthClientSummaryDto>, CharkleFfiError> {
        let engine = Arc::clone(&self.engine);
        let cfg = self
            .runtime
            .spawn(async move { engine.oauth().stored_config().await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("OAuth config lookup failed: {e}"),
            })??;
        Ok(cfg.as_ref().map(summary_from_oauth_config))
    }

    pub async fn google_oauth_sign_out(&self) -> Result<(), CharkleFfiError> {
        let _ = self.cancel_google_loopback_auth(None).await;
        let engine = Arc::clone(&self.engine);
        self.runtime
            .spawn(async move {
                engine.oauth().sign_out().await?;
                clear_signed_in_google_account(&engine).await;
                Ok::<(), CoreError>(())
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("OAuth sign out failed: {e}"),
            })??;
        Ok(())
    }

    /// Starts an RFC 8252 loopback OAuth 2.0 PKCE (`S256`) session on `http://127.0.0.1:<port>/oauth2callback`.
    /// This mirrors Windows/macOS Desktop OAuth so users can reuse the exact same Google Cloud Desktop
    /// credentials (`client_secret.json` or Client ID + Client Secret) directly on Android.
    pub async fn start_google_loopback_auth(
        &self,
        full_drive_scope: bool,
        force_account_picker: bool,
    ) -> Result<GoogleLoopbackAuthStartDto, CharkleFfiError> {
        let engine = Arc::clone(&self.engine);
        let slot = Arc::clone(&self.loopback_auth);
        self.runtime
            .spawn(async move {
                let cfg = engine
                    .oauth()
                    .stored_config()
                    .await?
                    .ok_or_else(|| {
                        CoreError::NotConfigured(
                            "请先配置 Google 桌面端登录凭据（导入 client_secret.json 或填写 Client ID 与 Client Secret）。"
                                .to_string(),
                        )
                    })?;

                let mut auth_url = Url::parse(&cfg.auth_uri).map_err(|_| {
                    CoreError::InvalidPayload("Invalid Google OAuth auth URI".to_string())
                })?;
                if auth_url.scheme() != "https"
                    || auth_url.host_str() != Some("accounts.google.com")
                {
                    return Err(CoreError::InvalidPayload(
                        "Invalid Google authorization endpoint.".to_string(),
                    ));
                }

                let listener = TcpListener::bind("127.0.0.1:0").await?;
                let port = listener.local_addr()?.port();
                let redirect_uri = format!("http://127.0.0.1:{port}/oauth2callback");

                let code_verifier = GoogleOAuthClient::generate_code_verifier();
                let code_challenge = GoogleOAuthClient::code_challenge_s256(&code_verifier);
                let state = Uuid::new_v4().simple().to_string();
                let session_id = Uuid::new_v4().simple().to_string();
                let scope = if full_drive_scope {
                    "https://www.googleapis.com/auth/drive"
                } else {
                    "https://www.googleapis.com/auth/drive.file"
                };
                let prompt = if force_account_picker {
                    "select_account consent"
                } else {
                    "consent"
                };

                auth_url
                    .query_pairs_mut()
                    .append_pair("client_id", &cfg.client_id)
                    .append_pair("redirect_uri", &redirect_uri)
                    .append_pair("response_type", "code")
                    .append_pair("scope", scope)
                    .append_pair("code_challenge", &code_challenge)
                    .append_pair("code_challenge_method", "S256")
                    .append_pair("access_type", "offline")
                    .append_pair("prompt", prompt)
                    .append_pair("state", &state);

                let (cancel_tx, cancel_rx) = watch::channel(false);
                let (cb_tx, cb_rx) = oneshot::channel::<LoopbackCallbackResult>();
                let shared_cb_tx: SharedLoopbackCallbackTx = Arc::new(TokioMutex::new(Some(cb_tx)));

                // Start accepting connections immediately on the Tokio runtime before launching the browser,
                // eliminating any race window and handling browser preconnects concurrently.
                tokio::spawn(run_android_loopback_server(
                    listener,
                    state.clone(),
                    Arc::clone(&shared_cb_tx),
                    cancel_rx.clone(),
                ));

                {
                    let mut guard = slot.lock().await;
                    if let Some(prev_tx) = guard.cancel_tx.take() {
                        let _ = prev_tx.send(true);
                    }
                    guard.pending = Some(PendingLoopbackAuth {
                        session_id: session_id.clone(),
                        code_verifier,
                        state: state.clone(),
                        redirect_uri: redirect_uri.clone(),
                        config: cfg,
                        callback_rx: cb_rx,
                        cancel_rx,
                    });
                    guard.active_session_id = Some(session_id.clone());
                    guard.expected_state = Some(state);
                    guard.callback_tx = Some(shared_cb_tx);
                    guard.cancel_tx = Some(cancel_tx);
                }

                Ok::<GoogleLoopbackAuthStartDto, CoreError>(GoogleLoopbackAuthStartDto {
                    session_id,
                    auth_url: auth_url.to_string(),
                    redirect_uri,
                })
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Loopback OAuth start join error: {e}"),
            })?
            .map_err(Into::into)
    }

    /// Waits for Google's redirect to the ephemeral `127.0.0.1` loopback server started by
    /// `start_google_loopback_auth` (or manual callback submission via `submit_google_loopback_callback`),
    /// exchanges the authorization code for tokens, refreshes `DriveAccountInfo`, and returns
    /// the updated `SyncStatus` JSON.
    pub async fn await_google_loopback_auth(
        &self,
        session_id: String,
    ) -> Result<String, CharkleFfiError> {
        let clean_id = session_id.trim().to_string();
        if clean_id.is_empty() {
            return Err(CharkleFfiError::InvalidArgument {
                detail: "OAuth session_id must not be empty".to_string(),
            });
        }
        let engine = Arc::clone(&self.engine);
        let sync_config_write = Arc::clone(&self.sync_config_write);
        let http = self.http.clone();
        let slot = Arc::clone(&self.loopback_auth);
        let status_json = self
            .runtime
            .spawn(async move {
                let mut session = {
                    let mut guard = slot.lock().await;
                    let matches = guard
                        .pending
                        .as_ref()
                        .is_some_and(|p| p.session_id == clean_id);
                    if !matches {
                        return Err(CoreError::AuthenticationRequired(
                            "Google 登录会话已取消或已过期，请重新点击登录。".to_string(),
                        ));
                    }
                    guard.pending.take().unwrap()
                };

                let callback_result: LoopbackCallbackResult = tokio::select! {
                    biased;
                    cb = &mut session.callback_rx => {
                        match cb {
                            Ok(inner) => inner,
                            Err(_) => Err(CoreError::AuthenticationRequired(
                                "Google 登录已取消".to_string(),
                            )),
                        }
                    }
                    _ = wait_for_cancel_signal(&mut session.cancel_rx) => {
                        Err(CoreError::AuthenticationRequired("Google 登录已取消".to_string()))
                    }
                    _ = tokio::time::sleep(Duration::from_secs(300)) => {
                        Err(CoreError::AuthenticationRequired(
                            "Google 登录超时，请重试。".to_string(),
                        ))
                    }
                };

                {
                    let mut guard = slot.lock().await;
                    if guard.active_session_id.as_deref() == Some(clean_id.as_str()) {
                        if let Some(tx) = guard.cancel_tx.take() {
                            let _ = tx.send(true);
                        }
                        guard.active_session_id = None;
                        guard.expected_state = None;
                        guard.callback_tx = None;
                    }
                }

                let (code, returned_state) = callback_result?;
                if returned_state.as_deref() != Some(session.state.as_str()) {
                    return Err(CoreError::AuthenticationRequired(
                        "OAuth State 校验不匹配，请重试。".to_string(),
                    ));
                }

                let token = exchange_google_oauth_code(
                    &http,
                    &session.config,
                    &code,
                    &session.code_verifier,
                    &session.redirect_uri,
                )
                .await?;
                engine.oauth().save_token(&token).await?;
                {
                    let _guard = lock_sync_config(&sync_config_write)?;
                    ensure_google_drive_backend_enabled(&engine)?;
                }
                sync_signed_in_google_account(&engine).await;
                let mut status = engine.sync_status().await;
                hydrate_persisted_google_account(&engine, &mut status).await;
                serde_json::to_string(&status).map_err(CoreError::from)
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Loopback OAuth await join error: {e}"),
            })??;
        Ok(status_json)
    }

    /// Manually completes an active loopback OAuth session using a pasted browser callback URL
    /// (`http://127.0.0.1:<port>/oauth2callback?code=...&state=...`) or raw authorization code,
    /// providing a clean recovery path when VPN/proxy rules intercept local loopback callbacks.
    pub async fn submit_google_loopback_callback(
        &self,
        session_id: String,
        callback_input: String,
    ) -> Result<(), CharkleFfiError> {
        let clean_id = session_id.trim().to_string();
        if clean_id.is_empty() {
            return Err(CharkleFfiError::InvalidArgument {
                detail: "OAuth session_id must not be empty".to_string(),
            });
        }
        let slot = Arc::clone(&self.loopback_auth);
        self.runtime
            .spawn(async move {
                let (expected_state, shared_cb_tx, cancel_tx) = {
                    let guard = slot.lock().await;
                    if guard.active_session_id.as_deref() != Some(clean_id.as_str()) {
                        return Err(CoreError::AuthenticationRequired(
                            "Google 登录会话已失效，请重新点击登录。".to_string(),
                        ));
                    }
                    let expected = guard.expected_state.clone().ok_or_else(|| {
                        CoreError::AuthenticationRequired(
                            "Google 登录会话已失效，请重新点击登录。".to_string(),
                        )
                    })?;
                    let cb_tx = guard.callback_tx.clone().ok_or_else(|| {
                        CoreError::AuthenticationRequired(
                            "Google 登录会话已完成或已取消。".to_string(),
                        )
                    })?;
                    (expected, cb_tx, guard.cancel_tx.clone())
                };

                let code = parse_manual_loopback_callback(&callback_input, &expected_state)?;

                let sender = {
                    let mut tx_guard = shared_cb_tx.lock().await;
                    tx_guard.take()
                };
                let Some(tx) = sender else {
                    return Err(CoreError::AuthenticationRequired(
                        "本次登录回调已收到，正在换取令牌，请稍候。".to_string(),
                    ));
                };
                if let Some(cancel) = cancel_tx {
                    let _ = cancel.send(true);
                }
                let _ = tx.send(Ok((code, Some(expected_state))));
                Ok::<(), CoreError>(())
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Loopback OAuth manual submit join error: {e}"),
            })??;
        Ok(())
    }

    /// Cancels an active or pending loopback OAuth listener (releasing its `127.0.0.1` port immediately).
    pub async fn cancel_google_loopback_auth(
        &self,
        session_id: Option<String>,
    ) -> Result<(), CharkleFfiError> {
        let slot = Arc::clone(&self.loopback_auth);
        self.runtime
            .spawn(async move {
                let mut guard = slot.lock().await;
                let should_cancel = match session_id.as_deref().map(str::trim) {
                    Some(target) if !target.is_empty() => {
                        guard.active_session_id.as_deref() == Some(target)
                    }
                    _ => true,
                };
                if should_cancel {
                    if let Some(tx) = guard.cancel_tx.take() {
                        let _ = tx.send(true);
                    }
                    guard.pending = None;
                    guard.active_session_id = None;
                    guard.expected_state = None;
                    guard.callback_tx = None;
                }
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Loopback OAuth cancel join error: {e}"),
            })?;
        Ok(())
    }

    /// Generates an RFC 8252 PKCE (`S256`) Google OAuth authorization URL for Chrome Custom Tabs.
    pub async fn prepare_google_pkce_auth(
        &self,
        redirect_uri: String,
        full_drive_scope: bool,
    ) -> Result<GooglePkceStartDto, CharkleFfiError> {
        let clean_redirect = redirect_uri.trim();
        if clean_redirect.is_empty() || Url::parse(clean_redirect).is_err() {
            return Err(CharkleFfiError::InvalidArgument {
                detail: "Invalid OAuth redirect URI".to_string(),
            });
        }
        let engine = Arc::clone(&self.engine);
        let cfg = self
            .runtime
            .spawn(async move { engine.oauth().stored_config().await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("OAuth config lookup failed: {e}"),
            })??
            .ok_or_else(|| CharkleFfiError::Core {
                detail: "请先填写 Google OAuth Client ID 或导入凭据文件。".to_string(),
            })?;

        let code_verifier = GoogleOAuthClient::generate_code_verifier();
        let code_challenge = GoogleOAuthClient::code_challenge_s256(&code_verifier);
        let state = Uuid::new_v4().simple().to_string();
        let scope = if full_drive_scope {
            "https://www.googleapis.com/auth/drive"
        } else {
            "https://www.googleapis.com/auth/drive.file"
        };

        let mut auth_url =
            Url::parse(&cfg.auth_uri).map_err(|_| CharkleFfiError::InvalidArgument {
                detail: "Invalid OAuth auth URI".to_string(),
            })?;
        auth_url
            .query_pairs_mut()
            .append_pair("client_id", &cfg.client_id)
            .append_pair("redirect_uri", clean_redirect)
            .append_pair("response_type", "code")
            .append_pair("scope", scope)
            .append_pair("code_challenge", &code_challenge)
            .append_pair("code_challenge_method", "S256")
            .append_pair("access_type", "offline")
            .append_pair("prompt", "consent")
            .append_pair("state", &state);

        Ok(GooglePkceStartDto {
            auth_url: auth_url.to_string(),
            code_verifier,
            state,
            redirect_uri: clean_redirect.to_string(),
        })
    }

    /// Exchanges an authorization code returned to Android's Custom Tabs redirect URI for a token
    /// and stores it inside the Android Keystore-backed `SecretVault`.
    pub async fn complete_google_pkce_auth(
        &self,
        code: String,
        code_verifier: String,
        redirect_uri: String,
    ) -> Result<(), CharkleFfiError> {
        if code.trim().is_empty()
            || code_verifier.trim().is_empty()
            || redirect_uri.trim().is_empty()
        {
            return Err(CharkleFfiError::InvalidArgument {
                detail: "OAuth code, verifier, and redirect URI must not be empty".to_string(),
            });
        }
        let engine = Arc::clone(&self.engine);
        let sync_config_write = Arc::clone(&self.sync_config_write);
        let http = self.http.clone();
        self.runtime
            .spawn(async move {
                let cfg = engine.oauth().stored_config().await?.ok_or_else(|| {
                    CoreError::NotConfigured("缺少 Google OAuth 配置".to_string())
                })?;

                let token = exchange_google_oauth_code(
                    &http,
                    &cfg,
                    code.trim(),
                    code_verifier.trim(),
                    redirect_uri.trim(),
                )
                .await?;
                engine.oauth().save_token(&token).await?;
                {
                    let _guard = lock_sync_config(&sync_config_write)?;
                    ensure_google_drive_backend_enabled(&engine)?;
                }
                sync_signed_in_google_account(&engine).await;
                Ok::<(), CoreError>(())
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("OAuth token exchange join error: {e}"),
            })??;
        Ok(())
    }

    // =========================================================================
    // Pinterest Authenticated Web Resource API & Batch Import
    // =========================================================================

    pub async fn pinterest_check_session_json(
        &self,
        cookie_header: String,
    ) -> Result<Option<String>, CharkleFfiError> {
        let http = self.http.clone();
        let maybe_account = self
            .runtime
            .spawn(async move { pinterest_check_session_inner(&http, &cookie_header).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Pinterest session check failed: {e}"),
            })??;
        Ok(match maybe_account {
            Some(acc) => Some(serde_json::to_string(&acc)?),
            None => None,
        })
    }

    pub async fn pinterest_fetch_feed_json(
        &self,
        cookie_header: String,
        source_json: String,
        bookmark: Option<String>,
        page_size: u32,
    ) -> Result<String, CharkleFfiError> {
        let source: PinterestFeedSource = serde_json::from_str(&source_json)?;
        let http = self.http.clone();
        let page = self
            .runtime
            .spawn(async move {
                pinterest_fetch_feed_inner(
                    &http,
                    &cookie_header,
                    &source,
                    bookmark.as_deref(),
                    (page_size as usize).clamp(6, 50),
                )
                .await
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Pinterest feed task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&page)?)
    }

    pub async fn pinterest_fetch_user_boards_json(
        &self,
        cookie_header: String,
        username: String,
    ) -> Result<String, CharkleFfiError> {
        let http = self.http.clone();
        let boards = self
            .runtime
            .spawn(async move {
                pinterest_fetch_user_boards_inner(&http, &cookie_header, &username).await
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Pinterest boards task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&boards)?)
    }

    pub async fn pinterest_fetch_pin_detail_json(
        &self,
        cookie_header: String,
        pin_json: String,
    ) -> Result<String, CharkleFfiError> {
        let pin: PinterestPin = serde_json::from_str(&pin_json)?;
        let http = self.http.clone();
        let detail = self
            .runtime
            .spawn(
                async move { pinterest_fetch_pin_detail_inner(&http, &cookie_header, &pin).await },
            )
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Pinterest pin detail task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&detail)?)
    }

    pub async fn pinterest_import_pins_json(
        &self,
        pins_json: String,
        target_folder_id: Option<String>,
        extra_tags: Vec<String>,
        skip_duplicates: bool,
    ) -> Result<String, CharkleFfiError> {
        let pins: Vec<PinterestPin> = serde_json::from_str(&pins_json)?;
        let folder_id = parse_opt_uuid(target_folder_id)?;
        let engine = Arc::clone(&self.engine);
        let report = self
            .runtime
            .spawn(async move {
                PinterestImportService::import_pins(
                    &pins,
                    &engine,
                    folder_id,
                    &extra_tags,
                    skip_duplicates,
                    |_, _, _| {},
                )
                .await
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Pinterest pin import failed: {e}"),
            })?;
        Ok(serde_json::to_string(&report)?)
    }

    pub async fn pinterest_import_boards_json(
        &self,
        cookie_header: String,
        boards_json: String,
        destination_json: String,
        extra_tags: Vec<String>,
        skip_duplicates: bool,
    ) -> Result<String, CharkleFfiError> {
        let boards: Vec<PinterestBoard> = serde_json::from_str(&boards_json)?;
        let destination: PinterestBoardImportDestination = serde_json::from_str(&destination_json)?;
        let engine = Arc::clone(&self.engine);
        let http = self.http.clone();
        let report = self
            .runtime
            .spawn(async move {
                PinterestImportService::import_boards(
                    &boards,
                    &engine,
                    destination,
                    &extra_tags,
                    skip_duplicates,
                    None,
                    |board| {
                        let http_cloned = http.clone();
                        let cookie_cloned = cookie_header.clone();
                        async move {
                            pinterest_fetch_all_board_pins_inner(
                                &http_cloned,
                                &cookie_cloned,
                                &board,
                                400,
                            )
                            .await
                        }
                    },
                    |url| async move { PinterestImportService::fetch_media_bytes(&url).await },
                    |_| {},
                )
                .await
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Pinterest board import failed: {e}"),
            })?;
        Ok(serde_json::to_string(&report)?)
    }

    // =========================================================================
    // Video Streaming Playback, Download, Rich Metadata Refresh & Platform Auth
    // =========================================================================

    pub async fn refresh_rich_asset_json(
        &self,
        asset_id: String,
    ) -> Result<String, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let engine = Arc::clone(&self.engine);
        let refreshed = self
            .runtime
            .spawn(async move { engine.refresh_rich_asset(id).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Rich asset refresh task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&refreshed)?)
    }

    pub async fn resolve_video_playback_plan_json(
        &self,
        asset_id: String,
    ) -> Result<String, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let engine = Arc::clone(&self.engine);
        let plan = self
            .runtime
            .spawn(async move { engine.resolve_video_playback_plan(id).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Video playback plan task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&plan)?)
    }

    pub async fn probe_video_download_options_json(
        &self,
        asset_id: String,
        attachment_url: Option<String>,
    ) -> Result<String, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let engine = Arc::clone(&self.engine);
        let result = self
            .runtime
            .spawn(async move {
                engine
                    .probe_video_download_options(id, attachment_url.as_deref())
                    .await
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Video download probe task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&result)?)
    }

    pub async fn extract_link_media_attachment_json(
        &self,
        asset_id: String,
        attachment_url: String,
        attachment_kind: String,
        attachment_index: Option<u32>,
        preference_json: Option<String>,
    ) -> Result<String, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let kind = parse_attachment_kind(&attachment_kind)?;
        let preference: Option<VideoDownloadPreference> = match preference_json {
            Some(ref raw) if !raw.trim().is_empty() => Some(serde_json::from_str(raw)?),
            _ => None,
        };
        let engine = Arc::clone(&self.engine);
        let updated = self
            .runtime
            .spawn(async move {
                engine
                    .extract_link_media_attachment_with_options(
                        id,
                        attachment_url,
                        kind,
                        attachment_index.map(|idx| idx as usize),
                        preference,
                    )
                    .await
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Link media download task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&updated)?)
    }

    /// Downloads separate DASH video and audio tracks into staging so Android's built-in
    /// `MediaExtractor` + `MediaMuxer` can losslessly remux them into a local `.mp4`.
    pub async fn download_dash_tracks_for_mux_json(
        &self,
        asset_id: String,
        preference_json: Option<String>,
    ) -> Result<String, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let preference: Option<VideoDownloadPreference> = match preference_json {
            Some(ref raw) if !raw.trim().is_empty() => Some(serde_json::from_str(raw)?),
            _ => None,
        };
        let engine = Arc::clone(&self.engine);
        let payload = self
            .runtime
            .spawn(async move {
                let Some(asset) = engine.fetch_asset(id)? else {
                    return Err(CoreError::NotFound(format_swift_uuid(&id)));
                };
                let post = asset
                    .rich_metadata
                    .as_ref()
                    .and_then(|r| r.social_post.clone())
                    .or_else(|| {
                        let raw_url = asset.source_url.as_deref()?;
                        let parsed = Url::parse(raw_url.trim()).ok()?;
                        let vref = VideoPlatformURLParser::parse(&parsed)?;
                        Some(
                            VideoPlatformResolver::build_fallback_post(&vref, Some(&asset.title))
                                .metadata,
                        )
                    })
                    .ok_or_else(|| {
                        CoreError::InvalidOperation(
                            "当前素材不支持原生 DASH 高清下载。".to_string(),
                        )
                    })?;

                let auth_platform = VideoAuthPlatform::from_social_platform(&post.platform);
                let cookies = if let Some(plat) = auth_platform {
                    engine
                        .video_auth_store()
                        .load_session(plat)
                        .await
                        .ok()
                        .flatten()
                        .map(|s| s.cookies)
                        .unwrap_or_default()
                } else {
                    Vec::new()
                };

                let staging_dir = engine.media().staging.clone();
                let (video_path, audio_path) =
                    VideoPlatformResolver::download_dash_tracks_for_external_mux(
                        &post,
                        &staging_dir,
                        preference.as_ref(),
                        &cookies,
                    )
                    .await?;
                Ok::<Value, CoreError>(json!({
                    "videoPath": video_path.to_string_lossy(),
                    "audioPath": audio_path.map(|p| p.to_string_lossy().into_owned()),
                    "stagingDir": staging_dir.to_string_lossy(),
                }))
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("DASH track download task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&payload)?)
    }

    pub async fn attach_local_video_to_bookmark_json(
        &self,
        asset_id: String,
        video_path: String,
        fallback_source_url: Option<String>,
        pin_offline: Option<bool>,
    ) -> Result<String, CharkleFfiError> {
        let id = parse_uuid(&asset_id)?;
        let path_trimmed = video_path.trim().to_string();
        if path_trimmed.is_empty() {
            return Err(CharkleFfiError::InvalidArgument {
                detail: "video_path must not be empty".to_string(),
            });
        }
        let engine = Arc::clone(&self.engine);
        let updated = self
            .runtime
            .spawn(async move {
                let path = PathBuf::from(&path_trimmed);
                let res = engine
                    .attach_video_file_to_bookmark_with_options(
                        id,
                        &path,
                        fallback_source_url.as_deref(),
                        pin_offline,
                    )
                    .await;
                if path.starts_with(&engine.media().staging) {
                    let _ = std::fs::remove_file(&path);
                }
                res
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Attach local video task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&updated)?)
    }

    pub async fn video_auth_list_statuses_json(&self) -> Result<String, CharkleFfiError> {
        let engine = Arc::clone(&self.engine);
        let statuses = self
            .runtime
            .spawn(async move { engine.video_auth_store().list_statuses().await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Video auth list failed: {e}"),
            })?;
        Ok(serde_json::to_string(&statuses)?)
    }

    pub async fn video_auth_save_cookies_json(
        &self,
        platform: String,
        cookie_header: String,
    ) -> Result<String, CharkleFfiError> {
        let plat = parse_video_auth_platform_android(&platform, true)?;
        let entries = parse_android_cookie_header_entries(plat, &cookie_header);
        let engine = Arc::clone(&self.engine);
        let status = self
            .runtime
            .spawn(async move {
                let status = build_verified_account_status(plat, &entries, None).await;
                if status.signed_in {
                    let session = StoredVideoPlatformSession {
                        status: status.clone(),
                        cookies: entries,
                    };
                    engine.video_auth_store().save_session(&session).await?;
                }
                Ok::<_, CoreError>(status)
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Video auth save failed: {e}"),
            })??;
        Ok(serde_json::to_string(&status)?)
    }

    pub async fn video_auth_sign_out(&self, platform: String) -> Result<(), CharkleFfiError> {
        let plat = parse_video_auth_platform_android(&platform, false)?;
        let engine = Arc::clone(&self.engine);
        self.runtime
            .spawn(async move { engine.video_auth_store().clear_session(plat).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Video auth sign out failed: {e}"),
            })??;
        Ok(())
    }

    // =========================================================================
    // Document Studio, Version History, Diff, Scheme B 2-Way Merge & Packages
    // =========================================================================

    pub async fn read_structured_document_json(
        &self,
        asset_id: String,
    ) -> Result<String, CharkleFfiError> {
        let uuid = parse_uuid(&asset_id)?;
        let engine = Arc::clone(&self.engine);
        let payload = self
            .runtime
            .spawn(async move { engine.read_structured_document(uuid).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Read structured document task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&payload)?)
    }

    pub async fn read_asset_text_content(
        &self,
        asset_id: String,
    ) -> Result<Option<String>, CharkleFfiError> {
        let uuid = parse_uuid(&asset_id)?;
        let engine = Arc::clone(&self.engine);
        let text = self
            .runtime
            .spawn(async move {
                let Some(asset) = engine.fetch_asset(uuid)? else {
                    return Ok::<_, CoreError>(None);
                };
                if let Some(format) = DocumentTextFormat::for_asset(&asset) {
                    if format.is_embedded_text_format() {
                        let path = engine.original_path_or_download(uuid).await?;
                        let direct = tokio::task::spawn_blocking(move || {
                            format.read(&path, DOCUMENT_PREVIEW_BYTES)
                        })
                        .await
                        .ok()
                        .flatten();
                        if direct.as_deref().is_some_and(|s| !s.trim().is_empty()) {
                            return Ok(direct);
                        }
                    }
                }
                if asset.media_kind == MediaKind::Document {
                    if let Ok(payload) = engine.read_structured_document(uuid).await {
                        if !payload.plain_text.trim().is_empty() {
                            return Ok(Some(payload.plain_text));
                        }
                    }
                }
                Ok(None)
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Read asset text content task failed: {e}"),
            })??;
        Ok(text)
    }

    pub async fn detect_version_stack_candidate_json(
        &self,
        file_path: Option<String>,
        file_name: Option<String>,
        target_folder_id: Option<String>,
        asset_id: Option<String>,
    ) -> Result<Option<String>, CharkleFfiError> {
        let parsed_asset = parse_opt_uuid(asset_id)?;
        let parsed_folder = parse_opt_uuid(target_folder_id)?;
        let engine = Arc::clone(&self.engine);
        let candidate = self
            .runtime
            .spawn(async move {
                if let Some(uuid) = parsed_asset {
                    return engine.detect_version_stack_candidate_for_asset(uuid).await;
                }
                if let Some(raw_path) = file_path.filter(|s| !s.trim().is_empty()) {
                    return engine
                        .detect_version_stack_candidate_for_path(
                            &PathBuf::from(raw_path),
                            parsed_folder,
                        )
                        .await;
                }
                if let Some(raw_name) = file_name.filter(|s| !s.trim().is_empty()) {
                    return engine
                        .detect_version_stack_candidate_for_path(
                            &PathBuf::from(raw_name),
                            parsed_folder,
                        )
                        .await;
                }
                Ok(None)
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Detect version candidate task failed: {e}"),
            })??;
        Ok(match candidate {
            Some(c) => Some(serde_json::to_string(&c)?),
            None => None,
        })
    }

    pub async fn manage_version_stack_json(
        &self,
        mutation_json: String,
    ) -> Result<String, CharkleFfiError> {
        let mutation: VersionStackMutation = serde_json::from_str(&mutation_json)?;
        let engine = Arc::clone(&self.engine);
        let updated = self
            .runtime
            .spawn(async move { engine.manage_version_stack(mutation).await })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Manage version stack task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&updated)?)
    }

    pub async fn compare_document_versions_json(
        &self,
        base_asset_id: String,
        target_asset_id: String,
        sheet_name: Option<String>,
        primary_key_col: Option<u32>,
        use_ocr_if_scanned: bool,
    ) -> Result<String, CharkleFfiError> {
        let base_uuid = parse_uuid(&base_asset_id)?;
        let target_uuid = parse_uuid(&target_asset_id)?;
        let pk_col = primary_key_col.map(|v| v as usize);
        let engine = Arc::clone(&self.engine);
        let report = self
            .runtime
            .spawn(async move {
                engine
                    .compare_document_versions(
                        base_uuid,
                        target_uuid,
                        sheet_name.as_deref(),
                        pk_col,
                        use_ocr_if_scanned,
                    )
                    .await
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Compare document versions task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&report)?)
    }

    pub async fn synthesize_document_version_json(
        &self,
        base_asset_id: String,
        target_asset_id: String,
        prefer_target_as_template: bool,
        decisions_json: String,
        editor_name: Option<String>,
        change_note: Option<String>,
    ) -> Result<String, CharkleFfiError> {
        let base_uuid = parse_uuid(&base_asset_id)?;
        let target_uuid = parse_uuid(&target_asset_id)?;
        let decisions: Vec<DocumentMergeDecision> = if decisions_json.trim().is_empty() {
            Vec::new()
        } else {
            serde_json::from_str(&decisions_json)?
        };
        let engine = Arc::clone(&self.engine);
        let result = self
            .runtime
            .spawn(async move {
                engine
                    .synthesize_document_version(
                        base_uuid,
                        target_uuid,
                        prefer_target_as_template,
                        &decisions,
                        editor_name.as_deref(),
                        change_note.as_deref(),
                    )
                    .await
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Synthesize document version task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&result)?)
    }

    pub async fn import_material_packages_json(
        &self,
        paths: Vec<String>,
        target_folder_id: Option<String>,
        target_board_id: Option<String>,
    ) -> Result<String, CharkleFfiError> {
        let folder = parse_opt_uuid(target_folder_id)?;
        let board = parse_opt_uuid(target_board_id)?;
        let engine = Arc::clone(&self.engine);
        let results = self
            .runtime
            .spawn(async move {
                let mut out = Vec::with_capacity(paths.len());
                for raw in paths {
                    let trimmed = raw.trim();
                    if trimmed.is_empty() {
                        continue;
                    }
                    let res = engine
                        .import_material_package(&PathBuf::from(trimmed), folder, board)
                        .await?;
                    out.push(res);
                }
                Ok::<_, CoreError>(out)
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Import material packages task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&results)?)
    }

    pub async fn import_pureref_scenes_json(
        &self,
        paths: Vec<String>,
        target_folder_id: Option<String>,
        create_moodboard: bool,
    ) -> Result<String, CharkleFfiError> {
        let folder = parse_opt_uuid(target_folder_id)?;
        let engine = Arc::clone(&self.engine);
        let results = self
            .runtime
            .spawn(async move {
                let mut out = Vec::with_capacity(paths.len());
                for raw in paths {
                    let trimmed = raw.trim();
                    if trimmed.is_empty() {
                        continue;
                    }
                    let res = engine
                        .import_pure_ref_scene(&PathBuf::from(trimmed), folder, create_moodboard)
                        .await?;
                    out.push(res);
                }
                Ok::<_, CoreError>(out)
            })
            .await
            .map_err(|e| CharkleFfiError::Internal {
                detail: format!("Import PureRef scenes task failed: {e}"),
            })??;
        Ok(serde_json::to_string(&results)?)
    }
}

fn parse_attachment_kind(raw: &str) -> Result<SocialMediaAttachmentKind, CharkleFfiError> {
    match raw.trim().to_ascii_lowercase().as_str() {
        "photo" | "image" => Ok(SocialMediaAttachmentKind::Photo),
        "video" => Ok(SocialMediaAttachmentKind::Video),
        "gif" => Ok(SocialMediaAttachmentKind::Gif),
        other => Err(CharkleFfiError::InvalidArgument {
            detail: format!("Unsupported attachment kind: {other}"),
        }),
    }
}

fn parse_video_auth_platform_android(
    raw: &str,
    forbid_google_webview: bool,
) -> Result<VideoAuthPlatform, CharkleFfiError> {
    match raw.trim().to_ascii_lowercase().as_str() {
        "bilibili" => Ok(VideoAuthPlatform::Bilibili),
        "douyin" => Ok(VideoAuthPlatform::Douyin),
        "youtube" => {
            if forbid_google_webview {
                Err(CharkleFfiError::InvalidArgument {
                    detail: "Android 端不允许通过嵌入式 WebView 登录 Google / YouTube 账号。"
                        .to_string(),
                })
            } else {
                Ok(VideoAuthPlatform::Youtube)
            }
        }
        other => Err(CharkleFfiError::InvalidArgument {
            detail: format!("Unsupported video auth platform: {other}"),
        }),
    }
}

fn parse_android_cookie_header_entries(
    platform: VideoAuthPlatform,
    cookie_header: &str,
) -> Vec<VideoCookieEntry> {
    let default_domain = match platform {
        VideoAuthPlatform::Bilibili => ".bilibili.com",
        VideoAuthPlatform::Douyin => ".douyin.com",
        VideoAuthPlatform::Youtube => ".youtube.com",
    };
    let mut entries = Vec::new();
    let mut seen = HashSet::new();
    for pair in cookie_header.split(';') {
        let trimmed = pair.trim();
        let Some((raw_name, raw_val)) = trimmed.split_once('=') else {
            continue;
        };
        let name = raw_name.trim();
        let value = raw_val.trim();
        if name.is_empty() || value.is_empty() {
            continue;
        }
        if seen.insert(name.to_string()) {
            entries.push(VideoCookieEntry {
                domain: default_domain.to_string(),
                include_subdomains: true,
                path: "/".to_string(),
                secure: true,
                expires: 0,
                name: name.to_string(),
                value: value.to_string(),
            });
        }
    }
    entries
}

const ANDROID_LOOPBACK_RETURN_URI: &str = "charkle-android://oauth/loopback-complete";

fn summary_from_oauth_config(cfg: &GoogleOAuthClientConfig) -> GoogleOAuthClientSummaryDto {
    GoogleOAuthClientSummaryDto {
        client_id: cfg.client_id.clone(),
        reversed_client_id_scheme: derive_reversed_client_scheme(&cfg.client_id),
        has_client_secret: !cfg.client_secret.trim().is_empty(),
    }
}

async fn exchange_google_oauth_code(
    http: &Client,
    cfg: &GoogleOAuthClientConfig,
    code: &str,
    code_verifier: &str,
    redirect_uri: &str,
) -> Result<GoogleOAuthToken, CoreError> {
    let parsed_token_uri = Url::parse(&cfg.token_uri)
        .map_err(|_| CoreError::InvalidPayload(format!("无效的 Token URL: {}", cfg.token_uri)))?;
    if parsed_token_uri.scheme() != "https"
        || parsed_token_uri.host_str() != Some("oauth2.googleapis.com")
    {
        return Err(CoreError::InvalidPayload(format!(
            "无效的 Token URL: {}",
            cfg.token_uri
        )));
    }

    let mut form: Vec<(&str, &str)> = vec![
        ("client_id", cfg.client_id.as_str()),
        ("code", code.trim()),
        ("code_verifier", code_verifier.trim()),
        ("grant_type", "authorization_code"),
        ("redirect_uri", redirect_uri.trim()),
    ];
    if !cfg.client_secret.trim().is_empty() {
        form.push(("client_secret", cfg.client_secret.trim()));
    }

    let response = http.post(parsed_token_uri).form(&form).send().await?;
    let status = response.status();
    let body = response.text().await?;

    if !status.is_success() {
        let snippet: String = body.chars().take(240).collect();
        return Err(CoreError::AuthenticationRequired(format!(
            "Google 授权失败（HTTP {}）：{}",
            status.as_u16(),
            snippet
        )));
    }

    let parsed: OAuthTokenEndpointResponse = serde_json::from_str(&body)?;
    if parsed.access_token.trim().is_empty() {
        return Err(CoreError::AuthenticationRequired(
            "Google 未返回有效访问令牌".to_string(),
        ));
    }
    let expires_in = parsed.expires_in.unwrap_or(3600).max(60);
    Ok(GoogleOAuthToken {
        access_token: parsed.access_token,
        refresh_token: parsed.refresh_token,
        expires_at: Utc::now() + ChronoDuration::seconds(expires_in),
    })
}

async fn wait_for_cancel_signal(cancel_rx: &mut watch::Receiver<bool>) {
    if *cancel_rx.borrow() {
        return;
    }
    while cancel_rx.changed().await.is_ok() {
        if *cancel_rx.borrow() {
            return;
        }
    }
}

fn parse_manual_loopback_callback(
    raw_input: &str,
    expected_state: &str,
) -> Result<String, CoreError> {
    let trimmed = raw_input.trim();
    if trimmed.is_empty() {
        return Err(CoreError::InvalidPayload(
            "请粘贴浏览器地址栏的回调链接或授权码。".to_string(),
        ));
    }

    let parsed_url = if trimmed.starts_with("http://")
        || trimmed.starts_with("https://")
        || trimmed.starts_with("charkle-android://")
    {
        Some(Url::parse(trimmed).map_err(|_| {
            CoreError::InvalidPayload("回调链接格式无效，请完整复制浏览器地址栏链接。".to_string())
        })?)
    } else if trimmed.starts_with("/oauth2callback?") || trimmed.starts_with("oauth2callback?") {
        let normalized = trimmed.trim_start_matches('/');
        Some(
            Url::parse(&format!("http://127.0.0.1/{normalized}")).map_err(|_| {
                CoreError::InvalidPayload(
                    "回调链接格式无效，请完整复制浏览器地址栏链接。".to_string(),
                )
            })?,
        )
    } else if trimmed.contains("code=") || trimmed.contains("error=") {
        let query = trimmed.trim_start_matches('?');
        Some(
            Url::parse(&format!("http://127.0.0.1/oauth2callback?{query}")).map_err(|_| {
                CoreError::InvalidPayload(
                    "回调参数格式无效，请完整复制浏览器地址栏链接。".to_string(),
                )
            })?,
        )
    } else {
        None
    };

    if let Some(url) = parsed_url {
        let mut code: Option<String> = None;
        let mut state: Option<String> = None;
        let mut error: Option<String> = None;
        for (k, v) in url.query_pairs() {
            match k.as_ref() {
                "code" if !v.trim().is_empty() => code = Some(v.trim().to_string()),
                "state" if !v.trim().is_empty() => state = Some(v.trim().to_string()),
                "error" if !v.trim().is_empty() => error = Some(v.trim().to_string()),
                _ => {}
            }
        }
        if let Some(err) = error {
            let msg = if err.eq_ignore_ascii_case("access_denied") {
                "Google 授权已取消".to_string()
            } else {
                format!("Google OAuth 授权被拒绝：{err}")
            };
            return Err(CoreError::AuthenticationRequired(msg));
        }
        if let Some(returned_state) = state.as_deref() {
            if returned_state != expected_state {
                return Err(CoreError::AuthenticationRequired(
                    "回调链接中的 OAuth State 与本次登录会话不匹配，请确认复制的是最新一次跳转链接。"
                        .to_string(),
                ));
            }
        }
        return code.ok_or_else(|| {
            CoreError::InvalidPayload(
                "未在粘贴的链接中找到 code 参数，请确认已完成 Google 同意页并复制跳转后的地址。"
                    .to_string(),
            )
        });
    }

    if trimmed.chars().any(|c| c.is_whitespace() || c.is_control()) || trimmed.len() < 8 {
        return Err(CoreError::InvalidPayload(
            "请输入有效的 Google 回调链接（含 code= 参数）或授权码。".to_string(),
        ));
    }
    Ok(trimmed.to_string())
}

async fn read_http_request_head(stream: &mut TcpStream) -> Option<String> {
    const MAX_HEADER_BYTES: usize = 16 * 1024;
    let mut buf = Vec::with_capacity(2048);
    let mut chunk = [0u8; 2048];
    let deadline = tokio::time::Instant::now() + Duration::from_secs(8);

    loop {
        let remaining = deadline.saturating_duration_since(tokio::time::Instant::now());
        if remaining.is_zero() {
            break;
        }
        match tokio::time::timeout(remaining, stream.read(&mut chunk)).await {
            Ok(Ok(0)) => break,
            Ok(Ok(n)) => {
                let to_copy = n.min(MAX_HEADER_BYTES.saturating_sub(buf.len()));
                buf.extend_from_slice(&chunk[..to_copy]);
                if buf.windows(4).any(|w| w == b"\r\n\r\n")
                    || buf.windows(2).any(|w| w == b"\n\n")
                    || buf.len() >= MAX_HEADER_BYTES
                {
                    break;
                }
            }
            _ => break,
        }
    }

    if buf.is_empty() {
        None
    } else {
        Some(String::from_utf8_lossy(&buf).into_owned())
    }
}

async fn run_android_loopback_server(
    listener: TcpListener,
    expected_state: String,
    shared_cb_tx: SharedLoopbackCallbackTx,
    mut cancel_rx: watch::Receiver<bool>,
) {
    let permits = Arc::new(Semaphore::new(32));
    let done_notify = Arc::new(Notify::new());

    loop {
        tokio::select! {
            biased;
            _ = wait_for_cancel_signal(&mut cancel_rx) => break,
            _ = done_notify.notified() => break,
            accepted = listener.accept() => {
                let Ok((stream, _)) = accepted else {
                    break;
                };
                let Ok(permit) = Arc::clone(&permits).try_acquire_owned() else {
                    drop(stream);
                    continue;
                };
                let expected = expected_state.clone();
                let cb_tx = Arc::clone(&shared_cb_tx);
                let done = Arc::clone(&done_notify);
                tokio::spawn(async move {
                    let _permit = permit;
                    handle_android_loopback_connection(stream, &expected, &cb_tx, &done).await;
                });
            }
        }
    }
}

async fn handle_android_loopback_connection(
    mut stream: TcpStream,
    expected_state: &str,
    shared_cb_tx: &SharedLoopbackCallbackTx,
    done_notify: &Arc<Notify>,
) {
    let Some(req_text) = read_http_request_head(&mut stream).await else {
        let _ = stream.shutdown().await;
        return;
    };

    let first_line = req_text.lines().next().unwrap_or("");
    let mut parts = first_line.split_whitespace();
    let method = parts.next().unwrap_or("");
    let path_and_query = parts.next().unwrap_or("/");

    if method.eq_ignore_ascii_case("HEAD") || method.eq_ignore_ascii_case("OPTIONS") {
        let _ = stream
            .write_all(b"HTTP/1.1 200 OK\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            .await;
        let _ = stream.flush().await;
        let _ = stream.shutdown().await;
        return;
    }

    if !method.eq_ignore_ascii_case("GET") {
        let _ = stream
            .write_all(
                b"HTTP/1.1 405 Method Not Allowed\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            )
            .await;
        let _ = stream.flush().await;
        let _ = stream.shutdown().await;
        return;
    }

    let req_path = path_and_query.split('?').next().unwrap_or("");
    if req_path != "/oauth2callback" {
        let _ = stream
            .write_all(b"HTTP/1.1 404 Not Found\r\nContent-Length: 0\r\nConnection: close\r\n\r\n")
            .await;
        let _ = stream.flush().await;
        let _ = stream.shutdown().await;
        return;
    }

    let Ok(parsed) = Url::parse(&format!("http://127.0.0.1{path_and_query}")) else {
        let _ = stream
            .write_all(
                b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            )
            .await;
        let _ = stream.flush().await;
        let _ = stream.shutdown().await;
        return;
    };

    let mut code: Option<String> = None;
    let mut state: Option<String> = None;
    let mut error: Option<String> = None;
    for (k, v) in parsed.query_pairs() {
        match k.as_ref() {
            "code" if !v.is_empty() => code = Some(v.into_owned()),
            "state" => state = Some(v.into_owned()),
            "error" if !v.is_empty() => error = Some(v.into_owned()),
            _ => {}
        }
    }

    if state.as_deref() != Some(expected_state) {
        let _ = stream
            .write_all(
                b"HTTP/1.1 400 Bad Request\r\nContent-Length: 0\r\nConnection: close\r\n\r\n",
            )
            .await;
        let _ = stream.flush().await;
        let _ = stream.shutdown().await;
        return;
    }

    let is_success = error.is_none() && code.is_some();
    let return_uri = if is_success {
        format!("{ANDROID_LOOPBACK_RETURN_URI}?status=ok")
    } else {
        format!("{ANDROID_LOOPBACK_RETURN_URI}?status=error")
    };
    let html = build_android_loopback_html(is_success, &return_uri);
    // Use HTTP 302 Found so Chrome Custom Tabs preserves the user-gesture redirect chain from
    // tapping "Continue" on Google's consent screen and immediately hands off to OAuthRedirectActivity.
    // The HTML body provides a manual fallback button for browsers that decline 302 to custom schemes.
    let response = format!(
        "HTTP/1.1 302 Found\r\nLocation: {return_uri}\r\nContent-Type: text/html; charset=utf-8\r\nCache-Control: no-store\r\nContent-Length: {}\r\nConnection: close\r\n\r\n{}",
        html.len(),
        html
    );
    let _ = stream.write_all(response.as_bytes()).await;
    let _ = stream.flush().await;
    let _ = stream.shutdown().await;

    let sender = {
        let mut guard = shared_cb_tx.lock().await;
        guard.take()
    };
    if let Some(tx) = sender {
        let outcome = if let Some(err) = error {
            let msg = if err.eq_ignore_ascii_case("access_denied") {
                "Google 授权已取消".to_string()
            } else {
                format!("Google OAuth 授权被拒绝：{err}")
            };
            Err(CoreError::AuthenticationRequired(msg))
        } else if let Some(auth_code) = code {
            Ok((auth_code, state))
        } else {
            Err(CoreError::AuthenticationRequired(
                "OAuth 回调中缺少授权码。".to_string(),
            ))
        };
        let _ = tx.send(outcome);
        done_notify.notify_waiters();
    }
}

fn build_android_loopback_html(success: bool, return_uri: &str) -> String {
    let (title, body) = if success {
        (
            "已收到 Google 授权",
            "正在自动返回 Charkle 完成连接。如未自动跳转，请点击下方按钮。",
        )
    } else {
        ("Google Drive 登录未完成", "请返回 Charkle 检查凭据后重试。")
    };
    format!(
        "<!doctype html><html lang=\"zh-CN\"><head><meta charset=\"utf-8\"><meta name=\"viewport\" content=\"width=device-width,initial-scale=1\"><meta http-equiv=\"refresh\" content=\"0;url={return_uri}\"><title>{title} - Charkle</title><style>:root{{color-scheme:light dark}}body{{margin:0;font-family:system-ui,-apple-system,sans-serif;background:#f6f6f5;color:#1b1c20;display:flex;min-height:100vh;align-items:center;justify-content:center;padding:24px;box-sizing:border-box}}@media(prefers-color-scheme:dark){{body{{background:#141517;color:#f3f3f3}}.card{{background:#232428;border-color:rgba(255,255,255,.1)}}p{{color:#b4b8c2}}}}.card{{max-width:360px;width:100%;background:#fff;border:1px solid rgba(0,0,0,.08);border-radius:10px;padding:28px 24px;text-align:center;box-shadow:0 8px 28px rgba(0,0,0,.08)}}h2{{margin:0 0 10px;font-size:18px;font-weight:600}}p{{margin:0 0 20px;font-size:14px;line-height:1.5;color:#5a606c}}.btn{{display:inline-block;background:#2a60e0;color:#fff;text-decoration:none;font-size:14px;font-weight:600;padding:10px 22px;border-radius:6px}}</style></head><body><div class=\"card\"><h2>{title}</h2><p>{body}</p><a class=\"btn\" href=\"{return_uri}\">返回 Charkle</a></div></body></html>"
    )
}

fn is_google_drive_mode(mode: DriveTransportMode) -> bool {
    matches!(
        mode,
        DriveTransportMode::DirectApiWithGDirect | DriveTransportMode::GDirectMount
    )
}

fn is_placeholder_local_library_path(raw: &str) -> bool {
    let trimmed = raw.trim();
    trimmed.is_empty() || trimmed == "./Charkle"
}

fn lock_sync_config(lock: &SyncMutex<()>) -> Result<std::sync::MutexGuard<'_, ()>, CoreError> {
    lock.lock()
        .map_err(|_| CoreError::InvalidOperation("同步配置写入锁不可用".into()))
}

/// Enables Google Drive after sign-in, preserving existing backend IDs and sync cursors.
fn ensure_google_drive_backend_enabled(
    engine: &LiveCharkleEngine,
) -> Result<DriveSyncConfig, CoreError> {
    let mut cfg = engine.read_sync_config()?;
    let mut changed = false;

    if cfg.backends.is_empty() {
        if is_google_drive_mode(cfg.mode) {
            cfg.backends = vec![SyncBackendProfile::from_legacy_config(&cfg)];
            changed = true;
        } else if cfg.mode == DriveTransportMode::LocalOnly
            && is_placeholder_local_library_path(&cfg.local_library_path)
        {
            cfg.mode = DriveTransportMode::DirectApiWithGDirect;
            cfg.local_library_path.clear();
            cfg.backends = vec![SyncBackendProfile::from_legacy_config(&cfg)];
            changed = true;
        } else {
            let existing_legacy = SyncBackendProfile::from_legacy_config(&cfg);
            let mut google = SyncBackendProfile::new(DriveTransportMode::DirectApiWithGDirect);
            google.root_folder_name = if cfg.root_folder_name.trim().is_empty() {
                "Charkle".to_string()
            } else {
                cfg.root_folder_name.clone()
            };
            google.shared_folder_url_or_id = cfg.shared_folder_url_or_id.clone();
            google.is_enabled = true;
            google.is_primary = !existing_legacy.is_enabled;
            cfg.backends = vec![existing_legacy, google];
            changed = true;
        }
    } else {
        let has_enabled_google = cfg
            .backends
            .iter()
            .any(|b| is_google_drive_mode(b.mode) && b.is_enabled);
        if !has_enabled_google {
            if let Some(target_idx) = cfg
                .backends
                .iter()
                .position(|b| is_google_drive_mode(b.mode) && b.is_primary)
                .or_else(|| {
                    cfg.backends
                        .iter()
                        .position(|b| is_google_drive_mode(b.mode))
                })
            {
                cfg.backends[target_idx].is_enabled = true;
                changed = true;
            } else {
                let has_other_enabled = cfg.backends.iter().any(|b| b.is_enabled);
                let mut google = SyncBackendProfile::new(DriveTransportMode::DirectApiWithGDirect);
                google.root_folder_name = if cfg.root_folder_name.trim().is_empty() {
                    "Charkle".to_string()
                } else {
                    cfg.root_folder_name.clone()
                };
                google.shared_folder_url_or_id = cfg.shared_folder_url_or_id.clone();
                google.is_enabled = true;
                google.is_primary = !has_other_enabled;
                cfg.backends.push(google);
                changed = true;
            }
        }
    }

    if changed {
        engine.save_sync_config(cfg)?;
        engine.read_sync_config()
    } else {
        Ok(cfg)
    }
}

async fn hydrate_persisted_google_account(
    engine: &LiveCharkleEngine,
    status: &mut charkle_core::models::sync::SyncStatus,
) {
    let Ok(Some(saved_account)) = engine
        .database()
        .state::<DriveAccountInfo>("googleDirectAccount")
    else {
        return;
    };
    if engine.oauth().stored_token().await.ok().flatten().is_none() {
        return;
    }
    if is_google_drive_mode(status.active_mode) && status.account.is_none() {
        status.account = Some(saved_account.clone());
    }
    for st in &mut status.backend_statuses {
        if is_google_drive_mode(st.mode) && st.account.is_none() {
            st.account = Some(saved_account.clone());
        }
    }
}

async fn apply_google_account_to_backend_statuses(
    engine: &LiveCharkleEngine,
    config: &DriveSyncConfig,
    account: Option<DriveAccountInfo>,
) {
    let current = engine.sync_status().await;
    let mut statuses: Vec<SyncBackendStatus> = if current.backend_statuses.is_empty() {
        config
            .resolved_backends()
            .iter()
            .map(SyncBackendStatus::from_profile)
            .collect()
    } else {
        current.backend_statuses
    };
    for st in &mut statuses {
        if is_google_drive_mode(st.mode) {
            st.account = account.clone();
            if account.is_some() {
                st.last_error = None;
                if matches!(st.phase, SyncPhase::Error(_)) {
                    st.phase = SyncPhase::Idle;
                }
            } else {
                st.last_synced_at = None;
                st.last_error = None;
                st.phase = SyncPhase::Idle;
            }
        }
    }
    let clear_top_error = account.is_some() && !statuses.iter().any(|st| st.last_error.is_some());
    let _ = engine
        .database()
        .set_state("backendSyncStatuses", Some(&statuses));
    engine
        .sync_engine()
        .update_backend_statuses(
            statuses,
            Some(config.primary_backend().mode),
            if clear_top_error && matches!(current.phase, SyncPhase::Error(_)) {
                Some(SyncPhase::Idle)
            } else {
                None
            },
            if clear_top_error && current.last_error.is_some() {
                Some(None)
            } else {
                None
            },
            None,
            if clear_top_error { Some(None) } else { None },
            false,
        )
        .await;
}

async fn sync_signed_in_google_account(engine: &LiveCharkleEngine) {
    let transport = DirectAPITransport::new(Arc::clone(engine.oauth()), &[]);
    if let Ok(info) = transport.account_info().await {
        let _ = engine
            .database()
            .set_state("googleDirectAccount", Some(&info));
        let sync_cfg = engine.sync_config();
        if is_google_drive_mode(sync_cfg.mode) || sync_cfg.backends.is_empty() {
            engine
                .sync_engine()
                .update_signed_in_account(Some(info.clone()), sync_cfg.mode)
                .await;
        }
        apply_google_account_to_backend_statuses(engine, &sync_cfg, Some(info)).await;
    }
}

async fn clear_signed_in_google_account(engine: &LiveCharkleEngine) {
    let _ = engine
        .database()
        .set_state::<DriveAccountInfo>("googleDirectAccount", None);
    let sync_cfg = engine.sync_config();
    if is_google_drive_mode(sync_cfg.mode) {
        engine
            .sync_engine()
            .update_signed_in_account(None, sync_cfg.mode)
            .await;
    }
    apply_google_account_to_backend_statuses(engine, &sync_cfg, None).await;
}

fn sanitize_header_value(raw: &str) -> String {
    raw.chars()
        .filter(|&c| {
            c != '\r' && c != '\n' && c != '\0' && (c == ' ' || c == '\t' || (c as u32) >= 0x20)
        })
        .collect::<String>()
        .trim()
        .to_string()
}

fn is_valid_cookie_name(name: &str) -> bool {
    !name.is_empty()
        && name.bytes().all(|b| {
            b.is_ascii_alphanumeric()
                || matches!(
                    b,
                    b'!' | b'#'
                        | b'$'
                        | b'%'
                        | b'&'
                        | b'\''
                        | b'*'
                        | b'+'
                        | b'-'
                        | b'.'
                        | b'^'
                        | b'_'
                        | b'`'
                        | b'|'
                        | b'~'
                )
        })
}

fn sanitize_cookie_header(raw: &str) -> String {
    raw.split([';', '\r', '\n'])
        .filter_map(|segment| {
            let trimmed = segment.trim();
            let (k, v) = trimmed.split_once('=')?;
            let key = k.trim();
            let val = v.trim();
            if !is_valid_cookie_name(key)
                || val.is_empty()
                || !val.bytes().all(|b| (0x21..=0x7E).contains(&b) && b != b';')
            {
                return None;
            }
            Some(format!("{key}={val}"))
        })
        .collect::<Vec<_>>()
        .join("; ")
}

fn sanitize_pinterest_path_segment(raw: &str) -> Option<String> {
    let trimmed = raw.trim();
    if trimmed.is_empty()
        || trimmed.contains('/')
        || trimmed.contains('\\')
        || trimmed.contains("..")
        || trimmed.contains('?')
        || trimmed.contains('#')
        || trimmed.chars().any(char::is_whitespace)
    {
        return None;
    }
    Some(trimmed.to_string())
}

fn extract_cookie_value(cookie_header: &str, name: &str) -> Option<String> {
    cookie_header.split([';', '\r', '\n']).find_map(|pair| {
        let (k, v) = pair.trim().split_once('=')?;
        if k.trim().eq_ignore_ascii_case(name) {
            let trimmed = v.trim().trim_matches('"').trim();
            if !trimmed.is_empty()
                && trimmed
                    .bytes()
                    .all(|b| (0x21..=0x7E).contains(&b) && b != b';')
            {
                Some(trimmed.to_string())
            } else {
                None
            }
        } else {
            None
        }
    })
}

fn has_pinterest_session_cookies(cookie_header: &str) -> (bool, bool) {
    let has_sess = extract_cookie_value(cookie_header, "_pinterest_sess").is_some()
        || extract_cookie_value(cookie_header, "_auth").is_some();
    let has_auth_one = extract_cookie_value(cookie_header, "_auth")
        .map(|v| v == "1")
        .unwrap_or(false);
    (has_sess, has_auth_one)
}

async fn pinterest_fetch_resource_raw(
    http: &Client,
    cookie_header: &str,
    resource_path: &str,
    source_url: &str,
    options: Value,
) -> Result<(u16, Vec<u8>), CoreError> {
    let clean_source = sanitize_header_value(source_url);
    let normalized_source = if clean_source.starts_with('/') {
        clean_source
    } else {
        format!("/{clean_source}")
    };
    let clean_cookie = sanitize_cookie_header(cookie_header);

    let data_payload = json!({
        "options": options,
        "context": {}
    })
    .to_string();
    let ts = Utc::now().timestamp_millis().to_string();

    let mut url = Url::parse(&format!("https://www.pinterest.com{resource_path}"))
        .map_err(|e| CoreError::InvalidPayload(format!("Invalid Pinterest URL: {e}")))?;
    url.query_pairs_mut()
        .append_pair("source_url", &normalized_source)
        .append_pair("data", &data_payload)
        .append_pair("_", &ts);

    let mut req = http
        .get(url)
        .header("User-Agent", PINTEREST_BROWSER_UA)
        .header("Accept", "application/json, text/javascript, */*; q=0.01")
        .header("X-Requested-With", "XMLHttpRequest")
        .header("X-Pinterest-AppState", "active")
        .header("X-Pinterest-Source-Url", &normalized_source)
        .header(
            "Referer",
            format!("https://www.pinterest.com{normalized_source}"),
        );

    if !clean_cookie.is_empty() {
        req = req.header("Cookie", &clean_cookie);
    }
    if let Some(csrf) = extract_cookie_value(&clean_cookie, "csrftoken") {
        req = req.header("X-CSRFToken", csrf);
    }

    let resp = req.send().await?;
    let status = resp.status().as_u16();
    let bytes = resp.bytes().await?.to_vec();
    Ok((status, bytes))
}

fn validate_pinterest_status(status: u16) -> Result<(), CoreError> {
    if status == 401 || status == 403 {
        return Err(CoreError::AuthenticationRequired(
            "Pinterest 登录状态已失效，请重新登录。".to_string(),
        ));
    }
    if !(200..300).contains(&status) {
        return Err(CoreError::InvalidPayload(format!(
            "Pinterest 接口返回 HTTP {status}"
        )));
    }
    Ok(())
}

async fn pinterest_check_session_inner(
    http: &Client,
    cookie_header: &str,
) -> Result<Option<PinterestAccount>, CoreError> {
    let (has_sess, has_auth_one) = has_pinterest_session_cookies(cookie_header);
    if !has_sess {
        return Ok(None);
    }

    if let Ok((status, data)) = pinterest_fetch_resource_raw(
        http,
        cookie_header,
        "/resource/UserSettingsResource/get/",
        "/settings/",
        json!({}),
    )
    .await
    {
        if (200..300).contains(&status) {
            if let Some(acc) = PinterestJSONParser::parse_account(&data) {
                return Ok(Some(acc));
            }
        }
    }

    if let Ok((status, data)) = pinterest_fetch_resource_raw(
        http,
        cookie_header,
        "/resource/UserResource/get/",
        "/",
        json!({}),
    )
    .await
    {
        if (200..300).contains(&status) {
            if let Some(acc) = PinterestJSONParser::parse_account(&data) {
                return Ok(Some(acc));
            }
        }
    }

    if has_auth_one {
        if let Ok(probe) = pinterest_fetch_home_inner(http, cookie_header, None, 8).await {
            if !probe.pins.is_empty() {
                return Ok(Some(PinterestAccount {
                    id: "pinterest-active-session".to_string(),
                    username: String::new(),
                    full_name: "Pinterest 账号".to_string(),
                    avatar_url: None,
                    email: None,
                }));
            }
        }
    }

    Ok(None)
}

async fn pinterest_fetch_home_inner(
    http: &Client,
    cookie_header: &str,
    bookmark: Option<&str>,
    page_size: usize,
) -> Result<PinterestFeedPage, CoreError> {
    let mut options = Map::new();
    options.insert("isPrefetch".to_string(), json!(false));
    options.insert("field_set_key".to_string(), json!("hf_grid_partner"));
    options.insert("in_nux".to_string(), json!(false));
    options.insert("prependPartner".to_string(), json!(false));
    options.insert("prependUserNews".to_string(), json!(false));
    options.insert("static_feed".to_string(), json!(false));
    options.insert("page_size".to_string(), json!(page_size));
    if let Some(bm) = bookmark.filter(|s| !s.is_empty()) {
        options.insert("bookmarks".to_string(), json!([bm]));
    }

    let (status, data) = pinterest_fetch_resource_raw(
        http,
        cookie_header,
        "/resource/UserHomefeedResource/get/",
        "/",
        Value::Object(options),
    )
    .await?;
    validate_pinterest_status(status)?;

    let mut page = PinterestJSONParser::parse_feed_page(&data, "主页推荐");
    if page.pins.is_empty() && bookmark.is_none() {
        let mut retry_opts = Map::new();
        retry_opts.insert("page_size".to_string(), json!(page_size));
        if let Ok((retry_status, retry_data)) = pinterest_fetch_resource_raw(
            http,
            cookie_header,
            "/resource/UserHomefeedResource/get/",
            "/",
            Value::Object(retry_opts),
        )
        .await
        {
            if (200..300).contains(&retry_status) {
                let retry_page = PinterestJSONParser::parse_feed_page(&retry_data, "主页推荐");
                if !retry_page.pins.is_empty() {
                    page = retry_page;
                }
            }
        }
    }
    Ok(page)
}

async fn pinterest_fetch_search_inner(
    http: &Client,
    cookie_header: &str,
    query: &str,
    bookmark: Option<&str>,
    page_size: usize,
) -> Result<PinterestFeedPage, CoreError> {
    let trimmed = query.trim();
    if trimmed.is_empty() {
        return Ok(PinterestFeedPage {
            pins: Vec::new(),
            next_bookmark: None,
            has_more: false,
            source_description: "搜索".to_string(),
        });
    }
    let encoded: String = url::form_urlencoded::byte_serialize(trimmed.as_bytes()).collect();
    let source_url = format!("/search/pins/?q={encoded}");
    let mut options = Map::new();
    options.insert("query".to_string(), json!(trimmed));
    options.insert("scope".to_string(), json!("pins"));
    options.insert("rs".to_string(), json!("typed"));
    options.insert("auto_correction_disabled".to_string(), json!(false));
    options.insert("redux_normalize_feed".to_string(), json!(true));
    options.insert("page_size".to_string(), json!(page_size));
    if let Some(bm) = bookmark.filter(|s| !s.is_empty()) {
        options.insert("bookmarks".to_string(), json!([bm]));
    }

    let (status, data) = pinterest_fetch_resource_raw(
        http,
        cookie_header,
        "/resource/BaseSearchResource/get/",
        &source_url,
        Value::Object(options),
    )
    .await?;
    validate_pinterest_status(status)?;
    Ok(PinterestJSONParser::parse_feed_page(
        &data,
        &format!("搜索：{trimmed}"),
    ))
}

async fn pinterest_fetch_board_feed_inner(
    http: &Client,
    cookie_header: &str,
    board: &PinterestBoard,
    bookmark: Option<&str>,
    page_size: usize,
    filter_section_pins: bool,
) -> Result<PinterestFeedPage, CoreError> {
    let board_url = board.normalized_url_path();
    let mut options = Map::new();
    options.insert("board_id".to_string(), json!(board.id));
    options.insert("board_url".to_string(), json!(board_url));
    options.insert("currentFilter".to_string(), json!(-1));
    options.insert("field_set_key".to_string(), json!("react_grid_pin"));
    options.insert(
        "filter_section_pins".to_string(),
        json!(filter_section_pins),
    );
    options.insert("sort".to_string(), json!("default"));
    options.insert("layout".to_string(), json!("default"));
    options.insert("page_size".to_string(), json!(page_size));
    options.insert("redux_normalize_feed".to_string(), json!(true));
    if let Some(bm) = bookmark.filter(|s| !s.is_empty()) {
        options.insert("bookmarks".to_string(), json!([bm]));
    }

    let (status, data) = pinterest_fetch_resource_raw(
        http,
        cookie_header,
        "/resource/BoardFeedResource/get/",
        &board_url,
        Value::Object(options),
    )
    .await?;
    validate_pinterest_status(status)?;
    Ok(PinterestJSONParser::parse_feed_page(
        &data,
        &format!("画板：{}", board.name),
    ))
}

async fn pinterest_fetch_similar_inner(
    http: &Client,
    cookie_header: &str,
    pin: &PinterestPin,
    bookmark: Option<&str>,
    page_size: usize,
) -> Result<PinterestFeedPage, CoreError> {
    let safe_pin_id = sanitize_pinterest_path_segment(&pin.id).ok_or_else(|| {
        CoreError::InvalidPayload(format!("Invalid Pinterest pin ID: {}", pin.id))
    })?;
    let source_url = format!("/pin/{safe_pin_id}/");
    let mut primary_opts = Map::new();
    primary_opts.insert("pin_id".to_string(), json!(safe_pin_id));
    primary_opts.insert("context_pin_ids".to_string(), json!([]));
    primary_opts.insert("page_size".to_string(), json!(page_size));
    primary_opts.insert("search_query".to_string(), json!(""));
    primary_opts.insert("source".to_string(), json!("deep_link"));
    primary_opts.insert("top_level_source".to_string(), json!("deep_link"));
    primary_opts.insert("top_level_source_depth".to_string(), json!(1));
    primary_opts.insert("is_pdp".to_string(), json!(false));
    if let Some(bm) = bookmark.filter(|s| !s.is_empty()) {
        primary_opts.insert("bookmarks".to_string(), json!([bm]));
    }

    if let Ok((status, data)) = pinterest_fetch_resource_raw(
        http,
        cookie_header,
        "/resource/RelatedModulesResource/get/",
        &source_url,
        Value::Object(primary_opts),
    )
    .await
    {
        if status == 401 || status == 403 {
            validate_pinterest_status(status)?;
        }
        if (200..300).contains(&status) {
            let page = PinterestJSONParser::parse_feed_page(&data, "相似灵感");
            if !page.pins.is_empty() {
                return Ok(page);
            }
        }
    }

    let mut fallback_opts = Map::new();
    fallback_opts.insert("pin".to_string(), json!(pin.id));
    fallback_opts.insert("field_set_key".to_string(), json!("grid_item"));
    fallback_opts.insert("prepend".to_string(), json!(false));
    fallback_opts.insert("page_size".to_string(), json!(page_size));
    if let Some(bm) = bookmark.filter(|s| !s.is_empty()) {
        fallback_opts.insert("bookmarks".to_string(), json!([bm]));
    }

    if let Ok((status, data)) = pinterest_fetch_resource_raw(
        http,
        cookie_header,
        "/resource/RelatedPinFeedResource/get/",
        &source_url,
        Value::Object(fallback_opts),
    )
    .await
    {
        if status == 401 || status == 403 {
            validate_pinterest_status(status)?;
        }
        if (200..300).contains(&status) {
            let page = PinterestJSONParser::parse_feed_page(&data, "相似灵感");
            if !page.pins.is_empty() {
                return Ok(page);
            }
        }
    }

    if bookmark.is_none() {
        let seed_raw = if !pin.title.trim().is_empty() {
            pin.title.trim()
        } else {
            pin.board_name.as_deref().unwrap_or("").trim()
        };
        let seed: String = seed_raw.chars().take(48).collect();
        if !seed.is_empty() {
            if let Ok(search_page) =
                pinterest_fetch_search_inner(http, cookie_header, &seed, None, page_size).await
            {
                let filtered = search_page
                    .pins
                    .into_iter()
                    .filter(|p| p.id != pin.id)
                    .collect();
                return Ok(PinterestFeedPage {
                    pins: filtered,
                    next_bookmark: search_page.next_bookmark,
                    has_more: search_page.has_more,
                    source_description: "相似灵感".to_string(),
                });
            }
        }
    }

    Ok(PinterestFeedPage {
        pins: Vec::new(),
        next_bookmark: None,
        has_more: false,
        source_description: "相似灵感".to_string(),
    })
}

async fn pinterest_fetch_feed_inner(
    http: &Client,
    cookie_header: &str,
    source: &PinterestFeedSource,
    bookmark: Option<&str>,
    page_size: usize,
) -> Result<PinterestFeedPage, CoreError> {
    match source {
        PinterestFeedSource::Home => {
            pinterest_fetch_home_inner(http, cookie_header, bookmark, page_size).await
        }
        PinterestFeedSource::Search { query } => {
            pinterest_fetch_search_inner(http, cookie_header, query, bookmark, page_size).await
        }
        PinterestFeedSource::Board { board } => {
            pinterest_fetch_board_feed_inner(http, cookie_header, board, bookmark, page_size, true)
                .await
        }
        PinterestFeedSource::Similar { seed_pin } => {
            pinterest_fetch_similar_inner(http, cookie_header, seed_pin, bookmark, page_size).await
        }
    }
}

async fn pinterest_fetch_user_boards_inner(
    http: &Client,
    cookie_header: &str,
    username: &str,
) -> Result<Vec<PinterestBoard>, CoreError> {
    let Some(clean_user) = sanitize_pinterest_path_segment(username.trim().trim_start_matches('@'))
    else {
        return Ok(Vec::new());
    };
    let encoded_user: String =
        url::form_urlencoded::byte_serialize(clean_user.as_bytes()).collect();
    let mut all_boards: Vec<PinterestBoard> = Vec::new();
    let mut seen_ids: HashSet<String> = HashSet::new();
    let mut bookmark: Option<String> = None;

    for _ in 0..16 {
        let mut options = Map::new();
        options.insert("isPrefetch".to_string(), json!(false));
        options.insert("privacy_filter".to_string(), json!("all"));
        options.insert("sort".to_string(), json!("last_pinned_to"));
        options.insert("field_set_key".to_string(), json!("profile_grid_item"));
        options.insert("username".to_string(), json!(&clean_user));
        options.insert("page_size".to_string(), json!(50));
        options.insert("group_by".to_string(), json!("visibility"));
        options.insert("include_archived".to_string(), json!(false));
        options.insert("redux_normalize_feed".to_string(), json!(true));
        if let Some(ref bm) = bookmark {
            options.insert("bookmarks".to_string(), json!([bm]));
        }

        let (status, data) = pinterest_fetch_resource_raw(
            http,
            cookie_header,
            "/resource/BoardsResource/get/",
            &format!("/{encoded_user}/"),
            Value::Object(options),
        )
        .await?;
        validate_pinterest_status(status)?;

        let page = PinterestJSONParser::parse_boards_page(&data);
        for board in page.boards {
            if seen_ids.insert(board.id.clone()) {
                all_boards.push(board);
            }
        }
        match page.next_bookmark {
            Some(next) if page.has_more && Some(&next) != bookmark.as_ref() => {
                bookmark = Some(next);
            }
            _ => break,
        }
    }
    all_boards.sort_by_key(|b| std::cmp::Reverse(b.pin_count));
    Ok(all_boards)
}

async fn pinterest_fetch_all_board_pins_inner(
    http: &Client,
    cookie_header: &str,
    board: &PinterestBoard,
    max_pins: usize,
) -> Result<Vec<PinterestPin>, CoreError> {
    let mut collected = Vec::new();
    let mut seen_ids = HashSet::new();
    let mut bookmark: Option<String> = None;

    for _ in 0..24 {
        if collected.len() >= max_pins {
            break;
        }
        let page = pinterest_fetch_board_feed_inner(
            http,
            cookie_header,
            board,
            bookmark.as_deref(),
            50,
            false,
        )
        .await?;
        let mut added = 0usize;
        for mut pin in page.pins {
            if collected.len() >= max_pins {
                break;
            }
            if seen_ids.insert(pin.id.clone()) {
                if pin
                    .board_name
                    .as_deref()
                    .map(str::trim)
                    .unwrap_or("")
                    .is_empty()
                {
                    pin.board_name = Some(board.name.clone());
                }
                if pin.board_id.is_none() {
                    pin.board_id = Some(board.id.clone());
                }
                collected.push(pin);
                added += 1;
            }
        }
        if !page.has_more || added == 0 {
            break;
        }
        match page.next_bookmark {
            Some(next) if Some(&next) != bookmark.as_ref() => bookmark = Some(next),
            _ => break,
        }
    }
    Ok(collected)
}

async fn pinterest_fetch_pin_detail_inner(
    http: &Client,
    cookie_header: &str,
    pin: &PinterestPin,
) -> Result<PinterestPinDetailResult, CoreError> {
    let safe_pin_id = sanitize_pinterest_path_segment(&pin.id).ok_or_else(|| {
        CoreError::InvalidPayload(format!("Invalid Pinterest pin ID: {}", pin.id))
    })?;
    let mut detailed = pin.clone();
    if let Ok((status, data)) = pinterest_fetch_resource_raw(
        http,
        cookie_header,
        "/resource/PinResource/get/",
        &format!("/pin/{safe_pin_id}/"),
        json!({ "id": safe_pin_id, "field_set_key": "detailed" }),
    )
    .await
    {
        if (200..300).contains(&status) {
            if let Some(parsed) = PinterestJSONParser::parse_single_pin(&data) {
                detailed = parsed;
            }
        }
    }

    let similar_page =
        pinterest_fetch_similar_inner(http, cookie_header, &detailed, None, 28).await?;
    let filtered = similar_page
        .pins
        .into_iter()
        .filter(|p| p.id != detailed.id)
        .collect();
    Ok(PinterestPinDetailResult {
        pin: detailed,
        similar_pins: filtered,
        next_similar_bookmark: similar_page.next_bookmark,
        has_more_similar: similar_page.has_more,
    })
}

#[derive(Debug, Clone, uniffi::Record)]
pub struct PermanentDeleteResultDto {
    pub deleted_count: u32,
    pub skipped_non_trashed_count: u32,
    pub not_found_count: u32,
    pub skipped_count: u32,
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;
    use std::sync::Mutex;

    #[derive(Default)]
    pub(super) struct TestVault {
        map: Mutex<HashMap<String, String>>,
    }

    impl AndroidSecretVault for TestVault {
        fn get_secret(&self, key: String) -> Option<String> {
            self.map.lock().ok()?.get(&key).cloned()
        }

        fn set_secret(&self, key: String, value: String) -> Result<(), CharkleFfiError> {
            self.map
                .lock()
                .map_err(|_| CharkleFfiError::Internal {
                    detail: "lock poisoned".to_string(),
                })?
                .insert(key, value);
            Ok(())
        }

        fn delete_secret(&self, key: String) -> Result<(), CharkleFfiError> {
            self.map
                .lock()
                .map_err(|_| CharkleFfiError::Internal {
                    detail: "lock poisoned".to_string(),
                })?
                .remove(&key);
            Ok(())
        }
    }

    #[test]
    fn corrupt_database_blocks_open_until_repaired() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("Library.sqlite3");
        std::fs::write(&path, [0xab; 4096]).unwrap();
        let open = || {
            AndroidEngineHandle::open(
                dir.path().to_string_lossy().into_owned(),
                Box::new(TestVault::default()),
                None,
            )
        };
        assert!(open().is_err());
        assert_eq!(std::fs::read(&path).unwrap(), vec![0xab; 4096]);
        std::fs::remove_file(path).unwrap();
        assert_eq!(open().unwrap().library_asset_count().unwrap(), 0);
    }

    #[test]
    fn permanent_delete_checks_trash_and_counts_skipped_assets() {
        let dir = tempfile::tempdir().unwrap();
        let handle = AndroidEngineHandle::open(
            dir.path().to_string_lossy().into_owned(),
            Box::new(TestVault::default()),
            None,
        )
        .unwrap();
        let mut item = AssetRecord::new("Image", "image.png");
        handle.engine.database().put_asset(&item).unwrap();
        let id = item.id.to_string();
        let retained = handle.permanently_delete_assets(vec![id.clone()]).unwrap();
        assert_eq!(retained.deleted_count, 0);
        assert_eq!(retained.skipped_non_trashed_count, 1);
        assert_eq!(retained.skipped_count, 1);
        assert!(handle.engine.fetch_asset(item.id).unwrap().is_some());
        item.is_trashed = true;
        handle.engine.database().put_asset(&item).unwrap();
        assert_eq!(handle.library_asset_count().unwrap(), 1);
        let deleted = handle
            .permanently_delete_assets(vec![id, Uuid::new_v4().to_string()])
            .unwrap();
        assert_eq!(deleted.deleted_count, 1);
        assert_eq!(deleted.not_found_count, 1);
        assert_eq!(deleted.skipped_count, 1);
        assert_eq!(handle.library_asset_count().unwrap(), 0);
    }

    async fn import_fixture(handle: &AndroidEngineHandle, dir: &std::path::Path) {
        use base64::Engine as _;
        let file = dir.join("fixture.png");
        let image = base64::engine::general_purpose::STANDARD
            .decode("iVBORw0KGgoAAAANSUhEUgAAACAAAAAgCAIAAAD8GO2jAAAAK0lEQVR4nGOYsOoMTRHDqAWjFoxaMGrBqAWjFoxaMGrBqAWjFoxaMFQsAAB8PRh5iNdGdgAAAABJRU5ErkJggg==")
            .unwrap();
        std::fs::write(&file, image).unwrap();
        handle
            .ingest_local_files_json(vec![file.to_string_lossy().into_owned()], None, None)
            .await
            .unwrap();
    }

    #[tokio::test]
    async fn roundtrip_empty_library_and_folder_crud() {
        let dir = tempfile::tempdir().expect("tempdir");
        let handle = AndroidEngineHandle::open(
            dir.path().to_string_lossy().into_owned(),
            Box::new(TestVault::default()),
            None,
        )
        .expect("open handle");

        assert_eq!(handle.library_asset_count().unwrap(), 0);
        import_fixture(&handle, dir.path()).await;
        assert_eq!(handle.library_asset_count().unwrap(), 1);

        let assets_json = handle
            .fetch_assets_json("{}".to_string())
            .expect("fetch assets");
        let assets: Vec<AssetRecord> =
            serde_json::from_str(&assets_json).expect("decode assets JSON");
        assert!(!assets.is_empty(), "fixture must be imported");

        let first = &assets[0];
        let thumb = handle
            .cached_thumbnail_path(first.id.to_string(), false)
            .expect("thumbnail lookup");
        assert!(thumb.is_some(), "imported image must have cached thumbnail");

        let folder_json = handle
            .create_folder_json("色彩灵感".to_string(), None)
            .expect("create folder");
        assert!(folder_json.contains("色彩灵感"));

        let summary = handle
            .save_google_oauth_client_id(
                "123456789-abc.apps.googleusercontent.com".to_string(),
                None,
            )
            .await
            .expect("save oauth id");
        assert_eq!(
            summary.reversed_client_id_scheme,
            "com.googleusercontent.apps.123456789-abc"
        );

        // Moodboard creation + editorial solver + Figma bridge bundle export roundtrip
        let board_json = handle
            .create_board_json("建筑光影情绪板".to_string())
            .expect("create board");
        let mut board: MoodboardDocument = serde_json::from_str(&board_json).expect("decode board");
        board
            .nodes
            .push(charkle_core::models::moodboard::BoardNode {
                id: Uuid::new_v4(),
                kind: charkle_core::models::moodboard::BoardNodeKind::AssetRef {
                    asset_id: first.id,
                    crop: None,
                    weight: 2,
                    autoplay_loop: false,
                },
                frame: charkle_core::models::moodboard::BoardRect::new(40.0, 40.0, 260.0, 320.0),
                z_index: 1,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 0,
                updated_at: Utc::now(),
            });
        let saved_board_json = handle
            .save_board_json(serde_json::to_string(&board).expect("encode board"))
            .expect("save board");
        let editorial_json = handle
            .solve_editorial_layout_json(saved_board_json, 720.0)
            .expect("solve editorial layout");
        assert!(editorial_json.contains("orderedNodeIds"));

        let export_dir = tempfile::tempdir().expect("export tempdir");
        let bridge_path = export_dir.path().join("test.charkleboard");
        let bridge_report = handle
            .export_board_figma_bridge_json(
                board.id.to_string(),
                "{}".to_string(),
                bridge_path.to_string_lossy().into_owned(),
            )
            .expect("export figma bridge");
        assert!(bridge_report.contains("\"imageCount\":1"));
        assert!(bridge_path.exists());

        // Reject export path inside library data_dir
        let unsafe_inside = dir.path().join("escape.charkleboard");
        assert!(handle
            .export_board_figma_bridge_json(
                board.id.to_string(),
                "{}".to_string(),
                unsafe_inside.to_string_lossy().into_owned(),
            )
            .is_err());

        // Batch media path resolution accepts lowercase UUIDs and returns uppercase canonical keys
        let lower_id = first.id.to_string().to_lowercase();
        let batch_json = handle
            .resolve_media_paths_json(vec![lower_id, "not-a-uuid".to_string()])
            .expect("resolve media paths batch");
        let parsed_paths: HashMap<String, Value> =
            serde_json::from_str(&batch_json).expect("decode paths map");
        let upper_key = format_swift_uuid(&first.id);
        assert!(parsed_paths.contains_key(&upper_key));
        assert!(parsed_paths[&upper_key]["gridThumbPath"].as_str().is_some());

        // Pinterest spatial layout computation
        let sample_pin = PinterestPin {
            id: "123456789".to_string(),
            title: "Architectural Concrete".to_string(),
            description: String::new(),
            author_name: None,
            author_username: None,
            author_avatar_url: None,
            board_name: None,
            board_id: None,
            domain: None,
            link_url: None,
            pin_page_url: "https://www.pinterest.com/pin/123456789/".to_string(),
            original_url: Some("https://i.pinimg.com/originals/aa/bb/cc/test.jpg".to_string()),
            preview_url: None,
            thumbnail_url: None,
            video_url: None,
            pixel_width: 800,
            pixel_height: 1200,
            dominant_color_hex: Some("#D4A373".to_string()),
        };
        let spatial_json = handle
            .pinterest_compute_spatial_layout_json(
                serde_json::to_string(&vec![sample_pin]).expect("encode pins"),
                224.0,
                16.0,
            )
            .expect("compute spatial layout");
        assert!(spatial_json.contains("123456789"));
    }

    #[test]
    fn save_board_edit_json_three_way_merges_concurrent_remote_edits_on_retry() {
        let dir = tempfile::tempdir().expect("tempdir");
        let handle = AndroidEngineHandle::open(
            dir.path().to_string_lossy().into_owned(),
            Box::new(TestVault::default()),
            None,
        )
        .expect("open handle");

        let created_json = handle
            .create_board_json("初始标题".to_string())
            .expect("create board");
        let mut initial: MoodboardDocument =
            serde_json::from_str(&created_json).expect("decode initial");
        initial.subtitle = "初始副标题".to_string();
        let initial_node_id = Uuid::new_v4();
        initial
            .nodes
            .push(charkle_core::models::moodboard::BoardNode {
                id: initial_node_id,
                kind: charkle_core::models::moodboard::BoardNodeKind::Note {
                    title: Some("初始便签".to_string()),
                    text: "seed".to_string(),
                    style: charkle_core::models::moodboard::NoteStyle::Warm,
                    font_size: 14.0,
                },
                frame: charkle_core::models::moodboard::BoardRect::new(10.0, 10.0, 200.0, 120.0),
                z_index: 1,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 0,
                updated_at: Utc::now(),
            });
        let base_json = handle
            .save_board_json(serde_json::to_string(&initial).expect("encode initial"))
            .expect("save initial");
        let base: MoodboardDocument = serde_json::from_str(&base_json).expect("decode base");

        // Local Android draft modifies subtitle + adds a local node (leaves title unchanged),
        // simulating a failed initial write held for retry.
        let mut local_draft = base.clone();
        local_draft.subtitle = "本机重试副标题".to_string();
        let local_node_id = Uuid::new_v4();
        local_draft
            .nodes
            .push(charkle_core::models::moodboard::BoardNode {
                id: local_node_id,
                kind: charkle_core::models::moodboard::BoardNodeKind::Note {
                    title: Some("本机便签".to_string()),
                    text: "local".to_string(),
                    style: charkle_core::models::moodboard::NoteStyle::Sage,
                    font_size: 14.0,
                },
                frame: charkle_core::models::moodboard::BoardRect::new(260.0, 10.0, 200.0, 120.0),
                z_index: 2,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 1,
                updated_at: Utc::now(),
            });

        // Concurrent remote sync updates title + adds a remote node before Android retry fires.
        let mut remote_update = base.clone();
        remote_update.title = "另一端已同步标题".to_string();
        let remote_node_id = Uuid::new_v4();
        remote_update
            .nodes
            .push(charkle_core::models::moodboard::BoardNode {
                id: remote_node_id,
                kind: charkle_core::models::moodboard::BoardNodeKind::Note {
                    title: Some("远端便签".to_string()),
                    text: "remote".to_string(),
                    style: charkle_core::models::moodboard::NoteStyle::Slate,
                    font_size: 14.0,
                },
                frame: charkle_core::models::moodboard::BoardRect::new(520.0, 10.0, 200.0, 120.0),
                z_index: 3,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 2,
                updated_at: Utc::now(),
            });
        let _ = handle
            .save_board_edit_json(
                serde_json::to_string(&remote_update).expect("encode remote"),
                base_json.clone(),
            )
            .expect("apply remote concurrent edit");

        // Retry saving the local draft using its original baseline: must preserve remote title +
        // remote node while applying local subtitle + local node!
        let merged_json = handle
            .save_board_edit_json(
                serde_json::to_string(&local_draft).expect("encode local draft"),
                base_json,
            )
            .expect("retry save board edit");
        let merged: MoodboardDocument = serde_json::from_str(&merged_json).expect("decode merged");
        assert_eq!(merged.title, "另一端已同步标题");
        assert_eq!(merged.subtitle, "本机重试副标题");
        let merged_node_ids: HashSet<Uuid> = merged.nodes.iter().map(|n| n.id).collect();
        assert!(merged_node_ids.contains(&initial_node_id));
        assert!(merged_node_ids.contains(&remote_node_id));
        assert!(merged_node_ids.contains(&local_node_id));

        // Follow-up edit derived from `local_draft` (in-flight edit scenario) using `local_draft`
        // as baseline must NOT revert the remote title or delete the remote node.
        let mut follow_up = local_draft.clone();
        follow_up.subtitle = "第二轮本机副标题".to_string();
        let merged_second_json = handle
            .save_board_edit_json(
                serde_json::to_string(&follow_up).expect("encode follow_up"),
                serde_json::to_string(&local_draft).expect("encode local_draft base"),
            )
            .expect("follow-up baseline edit");
        let merged_second: MoodboardDocument =
            serde_json::from_str(&merged_second_json).expect("decode merged_second");
        assert_eq!(merged_second.title, "另一端已同步标题");
        assert_eq!(merged_second.subtitle, "第二轮本机副标题");
        assert_eq!(merged_second.nodes.len(), 3);

        // Baseline ID mismatch must be rejected cleanly.
        let mut wrong_base = base;
        wrong_base.id = Uuid::new_v4();
        assert!(handle
            .save_board_edit_json(
                serde_json::to_string(&follow_up).expect("encode follow_up"),
                serde_json::to_string(&wrong_base).expect("encode wrong_base"),
            )
            .is_err());

        // Persisted DB state matches merged_second.
        let reloaded: MoodboardDocument = serde_json::from_str(
            &handle
                .fetch_board_json(merged_second.id.to_string())
                .expect("fetch board")
                .expect("board exists"),
        )
        .expect("decode reloaded");
        assert_eq!(reloaded.title, "另一端已同步标题");
        assert_eq!(reloaded.subtitle, "第二轮本机副标题");
        assert_eq!(reloaded.nodes.len(), 3);
    }

    #[tokio::test]
    async fn smart_folder_assets_filtering_and_security_guards() {
        let dir = tempfile::tempdir().expect("tempdir");
        let handle = AndroidEngineHandle::open(
            dir.path().to_string_lossy().into_owned(),
            Box::new(TestVault::default()),
            None,
        )
        .expect("open handle");

        import_fixture(&handle, dir.path()).await;
        let all_assets: Vec<AssetRecord> =
            serde_json::from_str(&handle.fetch_assets_json("{}".to_string()).expect("assets"))
                .expect("decode assets");
        assert!(!all_assets.is_empty());

        // Tag first asset and create a matching smart folder
        let target_asset = &all_assets[0];
        let patch = json!({
            "assetIDs": [format_swift_uuid(&target_asset.id)],
            "addTags": ["smart-audit-tag"],
            "rating": 5
        });
        handle
            .update_assets_json(patch.to_string())
            .expect("tag asset");

        let sf = charkle_core::models::core::SmartFolderRecord::new(
            "五星精选",
            charkle_core::models::core::SmartFolderRule {
                tags: vec!["smart-audit-tag".to_string()],
                min_rating: 5,
                ..Default::default()
            },
        );
        let sf_id = sf.id;
        handle
            .engine
            .save_smart_folder(sf)
            .expect("save smart folder");

        let matched_json = handle
            .fetch_smart_folder_assets_json(sf_id.to_string().to_lowercase(), "{}".to_string())
            .expect("fetch smart folder assets");
        let matched: Vec<AssetRecord> =
            serde_json::from_str(&matched_json).expect("decode matched");
        assert_eq!(matched.len(), 1);
        assert_eq!(matched[0].id, target_asset.id);

        // Export path safety validation
        let ext_dir = tempfile::tempdir().expect("ext dir");
        assert!(validate_charkleboard_export_path("", dir.path()).is_err());
        assert!(validate_charkleboard_export_path("relative.charkleboard", dir.path()).is_err());
        assert!(validate_charkleboard_export_path(
            &format!("{}/../escape.charkleboard", ext_dir.path().display()),
            dir.path()
        )
        .is_err());
        assert!(validate_charkleboard_export_path(
            &ext_dir.path().join("bad.zip").to_string_lossy(),
            dir.path()
        )
        .is_err());
        assert!(validate_charkleboard_export_path(
            &ext_dir.path().join("ok.charkleboard").to_string_lossy(),
            dir.path()
        )
        .is_ok());

        // Pinterest cookie/CSRF extraction & header injection protection
        assert_eq!(
            extract_cookie_value(
                "_auth=1; CSRFTOKEN=\"abc_123\"\r\nX-Injected: bad; _pinterest_sess=xyz",
                "csrftoken"
            ),
            Some("abc_123".to_string())
        );
        assert_eq!(
            extract_cookie_value("csrftoken=bad value with spaces", "csrftoken"),
            None
        );
        assert!(sanitize_pinterest_path_segment("123456789").is_some());
        assert!(sanitize_pinterest_path_segment("../etc/passwd").is_none());
        assert!(sanitize_pinterest_path_segment("123?foo=bar").is_none());

        // OAuth input validation
        assert!(handle
            .save_google_oauth_client_id("   ".to_string(), None)
            .await
            .is_err());
        assert!(handle
            .prepare_google_pkce_auth("not a uri".to_string(), true)
            .await
            .is_err());
        assert!(handle
            .complete_google_pkce_auth(
                "".to_string(),
                "v".to_string(),
                "charkle-android://oauth/callback".to_string()
            )
            .await
            .is_err());
    }

    #[tokio::test]
    async fn desktop_credentials_and_loopback_oauth_session_lifecycle() {
        use tokio::net::TcpStream;

        let dir = tempfile::tempdir().expect("tempdir");
        let handle = AndroidEngineHandle::open(
            dir.path().to_string_lossy().into_owned(),
            Box::new(TestVault::default()),
            None,
        )
        .expect("open handle");

        // Starting loopback without credentials must fail with a clear configuration message
        assert!(handle
            .start_google_loopback_auth(true, false)
            .await
            .is_err());
        assert!(handle
            .google_oauth_client_summary()
            .await
            .expect("summary none")
            .is_none());

        // Import standard Google Cloud Desktop `client_secret.json` (identical to Windows)
        let desktop_json = serde_json::json!({
            "installed": {
                "client_id": "1234567890-desktop.apps.googleusercontent.com",
                "client_secret": "GOCSPX-test-secret-xyz",
                "auth_uri": "https://accounts.google.com/o/oauth2/auth",
                "token_uri": "https://oauth2.googleapis.com/token",
                "redirect_uris": ["http://localhost"]
            }
        })
        .to_string();
        let imported = handle
            .import_google_oauth_client_json(desktop_json.into_bytes())
            .await
            .expect("import desktop client_secret.json");
        assert_eq!(
            imported.client_id,
            "1234567890-desktop.apps.googleusercontent.com"
        );
        assert!(imported.has_client_secret);

        let stored_summary = handle
            .google_oauth_client_summary()
            .await
            .expect("summary lookup")
            .expect("summary present");
        assert!(stored_summary.has_client_secret);

        // Start loopback session -> binds ephemeral 127.0.0.1 port and includes S256 PKCE + select_account consent
        let started = handle
            .start_google_loopback_auth(true, true)
            .await
            .expect("start loopback auth");
        assert!(started.redirect_uri.starts_with("http://127.0.0.1:"));
        assert!(started.redirect_uri.ends_with("/oauth2callback"));
        let parsed = Url::parse(&started.auth_url).expect("parse auth_url");
        let params: HashMap<String, String> = parsed.query_pairs().into_owned().collect();
        assert_eq!(
            params.get("client_id").map(String::as_str),
            Some("1234567890-desktop.apps.googleusercontent.com")
        );
        assert_eq!(
            params.get("redirect_uri").map(String::as_str),
            Some(started.redirect_uri.as_str())
        );
        assert_eq!(
            params.get("code_challenge_method").map(String::as_str),
            Some("S256")
        );
        assert_eq!(
            params.get("prompt").map(String::as_str),
            Some("select_account consent")
        );
        assert_eq!(
            params.get("scope").map(String::as_str),
            Some("https://www.googleapis.com/auth/drive")
        );

        // Cancelling an active session terminates await cleanly
        let session_id = started.session_id.clone();
        let handle_for_await = Arc::clone(&handle);
        let await_task = tokio::spawn(async move {
            handle_for_await
                .await_google_loopback_auth(session_id)
                .await
        });
        tokio::time::sleep(Duration::from_millis(40)).await;
        handle
            .cancel_google_loopback_auth(Some(started.session_id.clone()))
            .await
            .expect("cancel loopback");
        let cancelled = await_task.await.expect("join await");
        assert!(cancelled.is_err());

        // Loopback callback server handles concurrent open preconnects, HEAD probes, split reads,
        // /favicon.ico, and wrong state without stalling the real /oauth2callback request.
        let listener = TcpListener::bind("127.0.0.1:0").await.expect("bind");
        let port = listener.local_addr().expect("addr").port();
        let (cb_tx, cb_rx) = oneshot::channel::<LoopbackCallbackResult>();
        let shared_cb_tx: SharedLoopbackCallbackTx = Arc::new(TokioMutex::new(Some(cb_tx)));
        let (cancel_tx, cancel_rx) = watch::channel(false);
        let server_task = tokio::spawn(run_android_loopback_server(
            listener,
            "expected-state-42".to_string(),
            shared_cb_tx,
            cancel_rx,
        ));

        // 1) Speculative preconnect kept OPEN (must NOT stall subsequent requests!)
        let _held_preconnect = TcpStream::connect(("127.0.0.1", port)).await.expect("pre");

        // 2) HEAD probe must return 200 without consuming the authorization code
        let mut head = TcpStream::connect(("127.0.0.1", port)).await.expect("head");
        head.write_all(
            b"HEAD /oauth2callback?code=probe&state=expected-state-42 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
        )
        .await
        .unwrap();
        let mut head_resp = Vec::new();
        head.read_to_end(&mut head_resp).await.unwrap();
        assert!(String::from_utf8_lossy(&head_resp).starts_with("HTTP/1.1 200"));

        // 3) Favicon request -> 404, keeps listening
        let mut fav = TcpStream::connect(("127.0.0.1", port)).await.expect("fav");
        fav.write_all(b"GET /favicon.ico HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            .await
            .unwrap();
        let mut fav_resp = Vec::new();
        fav.read_to_end(&mut fav_resp).await.unwrap();
        assert!(String::from_utf8_lossy(&fav_resp).starts_with("HTTP/1.1 404"));

        // 4) State mismatch -> 400, keeps listening
        let mut bad = TcpStream::connect(("127.0.0.1", port)).await.expect("bad");
        bad.write_all(
            b"GET /oauth2callback?code=fake&state=wrong HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n",
        )
        .await
        .unwrap();
        let mut bad_resp = Vec::new();
        bad.read_to_end(&mut bad_resp).await.unwrap();
        assert!(String::from_utf8_lossy(&bad_resp).starts_with("HTTP/1.1 400"));

        // 5) Valid callback split across multiple TCP writes -> 302 Found Location back to Charkle
        let start_ts = tokio::time::Instant::now();
        let mut ok = TcpStream::connect(("127.0.0.1", port)).await.expect("ok");
        ok.write_all(b"GET /oauth2callback?code=real-code-77")
            .await
            .unwrap();
        tokio::time::sleep(Duration::from_millis(15)).await;
        ok.write_all(b"&state=expected-state-42 HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n")
            .await
            .unwrap();
        let mut ok_resp = Vec::new();
        ok.read_to_end(&mut ok_resp).await.unwrap();
        let ok_text = String::from_utf8_lossy(&ok_resp);
        assert!(
            start_ts.elapsed() < Duration::from_secs(2),
            "held preconnect socket must not stall real OAuth callback"
        );
        assert!(ok_text.starts_with("HTTP/1.1 302 Found"));
        assert!(ok_text.contains(&format!(
            "Location: {ANDROID_LOOPBACK_RETURN_URI}?status=ok"
        )));
        assert!(ok_text.contains(ANDROID_LOOPBACK_RETURN_URI));

        let (code, state) = cb_rx.await.expect("recv callback").expect("callback ok");
        assert_eq!(code, "real-code-77");
        assert_eq!(state.as_deref(), Some("expected-state-42"));
        let _ = cancel_tx.send(true);
        let _ = server_task.await;
        drop(_held_preconnect);

        // Manual fallback parser handles full callback URLs, query fragments, raw codes, and state checks
        assert_eq!(
            parse_manual_loopback_callback(
                "http://127.0.0.1:45678/oauth2callback?state=st-9&code=4/0Axyz12345&scope=drive",
                "st-9"
            )
            .expect("full url"),
            "4/0Axyz12345"
        );
        assert_eq!(
            parse_manual_loopback_callback("?code=4/0Aquery999&state=st-9", "st-9")
                .expect("query only"),
            "4/0Aquery999"
        );
        assert_eq!(
            parse_manual_loopback_callback("4/0Arawcode987654", "st-9").expect("raw code"),
            "4/0Arawcode987654"
        );
        assert!(parse_manual_loopback_callback(
            "http://127.0.0.1:45678/oauth2callback?state=wrong&code=4/0Axyz12345",
            "st-9"
        )
        .is_err());
        assert!(parse_manual_loopback_callback(
            "http://127.0.0.1:45678/oauth2callback?error=access_denied&state=st-9",
            "st-9"
        )
        .is_err());

        // Listener accepts immediately after start_google_loopback_auth (before await_google_loopback_auth)
        let early = handle
            .start_google_loopback_auth(true, false)
            .await
            .expect("start early loopback");
        let early_url = Url::parse(&early.redirect_uri).expect("parse redirect_uri");
        let early_port = early_url.port().expect("port");
        let early_auth = Url::parse(&early.auth_url).expect("parse auth_url");
        let early_state = early_auth
            .query_pairs()
            .find(|(k, _)| k == "state")
            .map(|(_, v)| v.into_owned())
            .expect("state param");
        let mut early_conn = TcpStream::connect(("127.0.0.1", early_port))
            .await
            .expect("early connect");
        early_conn
            .write_all(
                format!(
                    "GET /oauth2callback?error=access_denied&state={early_state} HTTP/1.1\r\nHost: 127.0.0.1\r\n\r\n"
                )
                .as_bytes(),
            )
            .await
            .unwrap();
        let mut early_resp = Vec::new();
        early_conn.read_to_end(&mut early_resp).await.unwrap();
        assert!(String::from_utf8_lossy(&early_resp).starts_with("HTTP/1.1 302 Found"));
        let early_err = handle
            .await_google_loopback_auth(early.session_id)
            .await
            .expect_err("access_denied propagates");
        assert!(early_err.to_string().contains("取消"));

        // Sign out clears persisted Google account from both sync_status and backend_statuses
        let cfg = DriveSyncConfig {
            mode: DriveTransportMode::DirectApiWithGDirect,
            backends: vec![SyncBackendProfile {
                id: Uuid::new_v4(),
                name: "Google Drive".to_string(),
                mode: DriveTransportMode::DirectApiWithGDirect,
                is_enabled: true,
                is_primary: true,
                ..Default::default()
            }],
            ..Default::default()
        };
        handle
            .save_sync_config_json(serde_json::to_string(&cfg).unwrap())
            .expect("save google sync config");
        let fake_account = DriveAccountInfo {
            email: "designer@example.com".to_string(),
            display_name: Some("Designer".to_string()),
            storage_used_bytes: Some(7_000_000_000),
            storage_limit_bytes: Some(5_000_000_000_000),
            source: "Google Drive API v3".to_string(),
        };
        handle
            .engine
            .sync_engine()
            .update_signed_in_account(
                Some(fake_account.clone()),
                DriveTransportMode::DirectApiWithGDirect,
            )
            .await;
        apply_google_account_to_backend_statuses(&handle.engine, &cfg, Some(fake_account)).await;
        let before_out = handle.engine.sync_status().await;
        assert!(before_out.account.is_some());
        assert!(before_out.backend_statuses[0].account.is_some());

        handle.google_oauth_sign_out().await.expect("sign out");
        let after_out = handle.engine.sync_status().await;
        assert!(after_out.account.is_none());
        assert!(after_out.backend_statuses[0].account.is_none());
    }

    #[tokio::test]
    async fn google_sign_in_materializes_and_enables_backend_across_config_states() {
        let dir = tempfile::tempdir().expect("tempdir");
        let handle = AndroidEngineHandle::open(
            dir.path().to_string_lossy().into_owned(),
            Box::new(TestVault::default()),
            None,
        )
        .expect("open handle");

        // 1) Fresh default config (mode = DirectApiWithGDirect, backends = [])
        let default_cfg = handle.engine.sync_config();
        assert_eq!(default_cfg.mode, DriveTransportMode::DirectApiWithGDirect);
        assert!(default_cfg.backends.is_empty());

        // Quiet sync returns None cleanly when no OAuth token is saved
        assert!(handle
            .sync_quietly_if_ready_json(true)
            .await
            .expect("quiet sync without token")
            .is_none());

        let stale_snapshot = handle.sync_config_json().unwrap();
        let materialized = ensure_google_drive_backend_enabled(&handle.engine).unwrap();
        assert_eq!(materialized.backends.len(), 1);
        assert_eq!(
            materialized.backends[0].id,
            SyncBackendProfile::LEGACY_PRIMARY_ID
        );
        assert_eq!(
            materialized.backends[0].mode,
            DriveTransportMode::DirectApiWithGDirect
        );
        assert!(materialized.backends[0].is_enabled);
        assert!(materialized.backends[0].is_primary);

        let mut interval_change = default_cfg;
        interval_change.auto_sync_interval_seconds = 900;
        assert!(handle
            .compare_and_save_sync_config_json(
                stale_snapshot,
                serde_json::to_string(&interval_change).unwrap(),
            )
            .unwrap()
            .is_none());
        let current_snapshot = handle.sync_config_json().unwrap();
        interval_change.backends = materialized.backends;
        let committed = handle
            .compare_and_save_sync_config_json(
                current_snapshot,
                serde_json::to_string(&interval_change).unwrap(),
            )
            .unwrap()
            .unwrap();
        let committed: DriveSyncConfig = serde_json::from_str(&committed).unwrap();
        assert_eq!(committed.auto_sync_interval_seconds, 900);
        assert_eq!(committed.backends.len(), 1);

        // 2) Pure local-only config recovers cleanly to enabled Google Drive backend
        let local_only = DriveSyncConfig {
            mode: DriveTransportMode::LocalOnly,
            local_library_path: "./Charkle".to_string(),
            backends: Vec::new(),
            ..Default::default()
        };
        handle
            .save_sync_config_json(serde_json::to_string(&local_only).unwrap())
            .expect("save local only");
        let from_local = ensure_google_drive_backend_enabled(&handle.engine).unwrap();
        assert_eq!(from_local.mode, DriveTransportMode::DirectApiWithGDirect);
        assert_eq!(from_local.backends.len(), 1);
        assert_eq!(
            from_local.backends[0].id,
            SyncBackendProfile::LEGACY_PRIMARY_ID
        );
        assert!(from_local.backends[0].is_enabled);

        // 3) Disabled Google Drive backend is re-enabled upon sign-in
        let mut disabled_google = from_local.clone();
        disabled_google.backends[0].is_enabled = false;
        handle
            .save_sync_config_json(serde_json::to_string(&disabled_google).unwrap())
            .expect("save disabled google");
        let reenabled = ensure_google_drive_backend_enabled(&handle.engine).unwrap();
        assert_eq!(reenabled.backends.len(), 1);
        assert!(reenabled.backends[0].is_enabled);

        // 4) Existing WebDAV-only backend is preserved while adding enabled Google Drive
        let webdav_id = Uuid::new_v4();
        let webdav_only = DriveSyncConfig {
            mode: DriveTransportMode::WebDav,
            backends: vec![SyncBackendProfile {
                id: webdav_id,
                name: "Studio NAS".to_string(),
                mode: DriveTransportMode::WebDav,
                is_enabled: true,
                is_primary: true,
                webdav_server_url: "https://dav.example.com/charkle".to_string(),
                webdav_username: "studio".to_string(),
                webdav_remote_path: "/Charkle".to_string(),
                ..Default::default()
            }],
            ..Default::default()
        };
        handle
            .save_sync_config_json(serde_json::to_string(&webdav_only).unwrap())
            .expect("save webdav only");
        let dual = ensure_google_drive_backend_enabled(&handle.engine).unwrap();
        assert_eq!(dual.backends.len(), 2);
        assert!(dual
            .backends
            .iter()
            .any(|b| b.id == webdav_id && b.is_primary && b.is_enabled));
        assert!(dual.backends.iter().any(|b| {
            b.mode == DriveTransportMode::DirectApiWithGDirect && b.is_enabled && !b.is_primary
        }));

        // 5) Persisted googleDirectAccount hydrates into sync_status_json when token exists
        let token = GoogleOAuthToken {
            access_token: "ya29.test-token".to_string(),
            refresh_token: Some("1//test-refresh".to_string()),
            expires_at: Utc::now() + ChronoDuration::hours(1),
        };
        handle
            .engine
            .oauth()
            .save_token(&token)
            .await
            .expect("save token");
        let fake_acc = DriveAccountInfo {
            email: "sync-user@example.com".to_string(),
            display_name: Some("Sync User".to_string()),
            storage_used_bytes: Some(7_000_000_000),
            storage_limit_bytes: Some(5_000_000_000_000),
            source: "Google Drive API v3".to_string(),
        };
        handle
            .engine
            .database()
            .set_state("googleDirectAccount", Some(&fake_acc))
            .expect("save googleDirectAccount");

        let hydrated_raw = handle.sync_status_json().await.expect("sync status json");
        let hydrated: charkle_core::models::sync::SyncStatus =
            serde_json::from_str(&hydrated_raw).expect("decode hydrated status");
        let gdrive_status = hydrated
            .backend_statuses
            .iter()
            .find(|s| s.mode == DriveTransportMode::DirectApiWithGDirect)
            .expect("google backend status present");
        assert_eq!(
            gdrive_status.account.as_ref().map(|a| a.email.as_str()),
            Some("sync-user@example.com")
        );

        // 6) Manual-only auto_sync_interval_seconds == 0 skips quiet sync when respected
        let mut manual_cfg = dual.clone();
        manual_cfg.auto_sync_interval_seconds = 0;
        handle
            .save_sync_config_json(serde_json::to_string(&manual_cfg).unwrap())
            .expect("save manual cfg");
        assert!(handle
            .sync_quietly_if_ready_json(true)
            .await
            .expect("manual quiet sync")
            .is_none());
    }

    #[test]
    fn version_picker_queries_compatible_assets_by_filename_and_bounds_results() {
        let dir = tempfile::tempdir().unwrap();
        let handle = AndroidEngineHandle::open(
            dir.path().to_string_lossy().into_owned(),
            Box::new(TestVault::default()),
            None,
        )
        .unwrap();
        let db = handle.engine.database();
        let anchor = AssetRecord::new("Anchor", "cover.png");
        db.put_asset(&anchor).unwrap();
        let mut matching = AssetRecord::new("Untitled", "Sketch ÉTÉ.png");
        matching.media_kind = MediaKind::DesignFile;
        db.put_asset(&matching).unwrap();
        let mut incompatible = AssetRecord::new("Untitled", "Sketch ÉTÉ.pdf");
        incompatible.media_kind = MediaKind::Document;
        db.put_asset(&incompatible).unwrap();
        for i in 0..62 {
            db.put_asset(&AssetRecord::new(format!("File {i}"), "unused.png"))
                .unwrap();
        }
        let fetch = |query: &str| -> Vec<AssetRecord> {
            let json = handle
                .fetch_version_link_candidates_json(anchor.id.to_string(), query.into())
                .unwrap();
            serde_json::from_str(&json).unwrap()
        };
        assert_eq!(fetch("").len(), 60);
        let candidates = fetch("etch été");
        assert_eq!(candidates.len(), 1);
        assert_eq!(candidates[0].id, matching.id);
    }

    #[tokio::test]
    async fn video_bookmark_ffi_supports_clips_cover_attach_release_and_auth_guard() {
        let dir = tempfile::tempdir().expect("tempdir");
        let handle = AndroidEngineHandle::open(
            dir.path().to_string_lossy().into_owned(),
            Box::new(TestVault::default()),
            None,
        )
        .expect("open handle");

        // Create a realistic YouTube video bookmark directly in the engine DB
        let mut asset = AssetRecord::new("Sample Vocaloid MV", "Sample Vocaloid MV.md");
        asset.media_kind = charkle_core::models::core::MediaKind::WebBookmark;
        asset.mime_type = "text/markdown".to_string();
        asset.file_size_bytes = 128;
        asset.pixel_width = 1280;
        asset.pixel_height = 720;
        asset.content_hash = "hash-yt-bookmark".to_string();
        asset.source_url = Some("https://www.youtube.com/watch?v=dQw4w9WgXcQ".to_string());
        asset.source_domain = Some("youtube.com".to_string());
        asset.duration_seconds = Some(212.0);
        asset.rich_metadata = Some(charkle_core::models::core::AssetRichMetadata {
            social_post: Some(charkle_core::models::core::SocialPostMetadata {
                platform: charkle_core::models::core::SocialPlatform::Youtube,
                author_name: "Studio Artist".to_string(),
                author_handle: "UC0123456789012345678901".to_string(),
                author_avatar_url: None,
                published_at_text: Some("2026-10-01".to_string()),
                body_text: "Official music video description.\n00:00 Intro\n01:02 Chorus"
                    .to_string(),
                quoted_author: None,
                quoted_text: None,
                article_title: Some("Sample Vocaloid MV".to_string()),
                media_urls: vec![],
                media_thumbnail_urls: vec![],
                attachments: vec![],
                has_video: true,
                video_url: Some("https://www.youtube.com/watch?v=dQw4w9WgXcQ".to_string()),
                reply_count: None,
                repost_count: None,
                like_count: Some(42000),
                view_count: Some(980000),
                original_url: "https://www.youtube.com/watch?v=dQw4w9WgXcQ".to_string(),
                media_fetch_failed: false,
                video_duration_seconds: Some(212.0),
                video_summary: Some("A concise summary of the MV.".to_string()),
                video_outline: vec!["00:00 Intro".to_string(), "01:02 Chorus".to_string()],
                video_id: Some("dQw4w9WgXcQ".to_string()),
                video_cid: None,
            }),
            ..Default::default()
        });
        let saved = handle
            .engine
            .database()
            .save_asset_locally(&asset, true)
            .expect("seed yt bookmark");
        let id_str = format_swift_uuid(&saved.id);

        // 1) Update cover image with valid JPEG bytes rendered by MediaArtwork
        let img = charkle_core::media::MediaArtwork::card("CoverFrame", "VIDEO", "Test", &[]);
        let jpg_bytes =
            charkle_core::media::MediaArtwork::encode_jpeg(&img, 88).expect("encode cover jpeg");
        let cover_updated_json = handle
            .update_asset_cover_image_json(id_str.clone(), jpg_bytes.clone())
            .expect("update cover");
        let cover_updated: AssetRecord = serde_json::from_str(&cover_updated_json).unwrap();
        assert!(!cover_updated.dominant_colors.is_empty());

        // 2) Upsert and delete video clip annotation + verify local keyframe thumbnail
        let clip_input = json!({
            "startSeconds": 12.5,
            "endSeconds": 28.0,
            "title": "副歌切镜",
            "note": "色彩反差很强",
            "colorHex": "#2A60E0",
            "removeThumbnail": false
        });
        let with_clip_json = handle
            .upsert_video_clip_annotation_json(
                id_str.clone(),
                clip_input.to_string(),
                Some(jpg_bytes),
            )
            .expect("upsert clip");
        let with_clip: AssetRecord = serde_json::from_str(&with_clip_json).unwrap();
        let clips = &with_clip
            .rich_metadata
            .as_ref()
            .unwrap()
            .video_clip_annotations;
        assert_eq!(clips.len(), 1);
        assert!(clips[0].has_thumbnail);
        let clip_thumb = handle
            .cached_clip_thumbnail_path(id_str.clone(), clips[0].id.clone())
            .expect("clip thumb lookup");
        assert!(clip_thumb.is_some());

        let after_del_json = handle
            .delete_video_clip_annotation_json(id_str.clone(), clips[0].id.clone())
            .expect("delete clip");
        let after_del: AssetRecord = serde_json::from_str(&after_del_json).unwrap();
        assert!(after_del
            .rich_metadata
            .as_ref()
            .unwrap()
            .video_clip_annotations
            .is_empty());

        // 3) Attach local MP4 to bookmark and release local video cache cleanly
        let staged_mp4 = handle.engine.media().staging.join("sample_muxed.mp4");
        std::fs::write(&staged_mp4, vec![0u8; 8192]).expect("write mock mp4");
        let attached_json = handle
            .attach_local_video_to_bookmark_json(
                id_str.clone(),
                staged_mp4.to_string_lossy().into_owned(),
                None,
                Some(false),
            )
            .await
            .expect("attach local video");
        let attached: AssetRecord = serde_json::from_str(&attached_json).unwrap();
        assert!(attached.has_attached_video_file());
        assert!(attached.is_local_original_cached);
        assert!(!staged_mp4.exists(), "staged temp mp4 must be cleaned up");

        let release_json = handle
            .release_bookmark_local_videos_json(vec![id_str.clone()], true)
            .expect("release local video");
        let release_val: Value = serde_json::from_str(&release_json).unwrap();
        assert_eq!(release_val["releasedAssetIds"].as_array().unwrap().len(), 1);

        // 4) Android Google/YouTube embedded WebView cookie save must be rejected
        assert!(handle
            .video_auth_save_cookies_json("youtube".to_string(), "SID=abc".to_string())
            .await
            .is_err());

        // 5) Cookie header parsing handles semicolon-separated CookieManager pairs cleanly
        let parsed_cookies = parse_android_cookie_header_entries(
            VideoAuthPlatform::Bilibili,
            "SESSDATA=abc123; DedeUserID=9988; bili_jct=xyz",
        );
        assert_eq!(parsed_cookies.len(), 3);
        assert_eq!(parsed_cookies[0].domain, ".bilibili.com");
    }

    #[tokio::test]
    async fn document_studio_version_stack_diff_merge_and_text_note_ffi_roundtrip() {
        let dir = tempfile::tempdir().expect("tempdir");
        let vault: Box<dyn AndroidSecretVault> = Box::new(TestVault::default());
        let handle = AndroidEngineHandle::open_with_bridges(
            dir.path().to_string_lossy().into_owned(),
            vault,
            None,
            None,
        )
        .expect("open handle with bridges");

        // 1) Ingest v1 & v2 Markdown files with matching stem -> verify structured parse + candidate detection
        let doc_dir = dir.path().join("docs_src");
        std::fs::create_dir_all(&doc_dir).unwrap();
        let v1_path = doc_dir.join("产品方案_v1.md");
        let v2_path = doc_dir.join("产品方案_v2.md");
        std::fs::write(
            &v1_path,
            "# 产品方案\n\n项目预算为 10000 元，截止日期 2026-08-01。\n\n保留的共同段落。\n",
        )
        .unwrap();
        std::fs::write(
            &v2_path,
            "# 产品方案\n\n项目预算调整为 15000 元，截止日期 2026-09-15。\n\n保留的共同段落。\n\n新增上线验收标准。\n",
        )
        .unwrap();

        let v1_assets_json = handle
            .ingest_local_files_json(vec![v1_path.to_string_lossy().into_owned()], None, None)
            .await
            .expect("ingest v1");
        let v1_assets: Vec<AssetRecord> = serde_json::from_str(&v1_assets_json).unwrap();
        assert_eq!(v1_assets.len(), 1);
        let v1_id = charkle_core::wire::swift_codec::format_swift_uuid(&v1_assets[0].id);

        // Verify read_structured_document_json & read_asset_text_content
        let structured_json = handle
            .read_structured_document_json(v1_id.clone())
            .await
            .expect("read structured doc");
        let structured_val: Value = serde_json::from_str(&structured_json).unwrap();
        assert_eq!(structured_val["formatFamily"].as_str(), Some("markdown"));
        assert!(structured_val["wordCount"].as_i64().unwrap_or(0) > 0);
        let raw_text = handle
            .read_asset_text_content(v1_id.clone())
            .await
            .expect("read asset text");
        assert!(raw_text.as_deref().unwrap_or("").contains("10000"));

        // Ingest v2 and verify smart version candidate detection
        let v2_assets_json = handle
            .ingest_local_files_json(vec![v2_path.to_string_lossy().into_owned()], None, None)
            .await
            .expect("ingest v2");
        let v2_assets: Vec<AssetRecord> = serde_json::from_str(&v2_assets_json).unwrap();
        assert_eq!(v2_assets.len(), 1);
        let v2_id = charkle_core::wire::swift_codec::format_swift_uuid(&v2_assets[0].id);

        let cand_json = handle
            .detect_version_stack_candidate_json(None, None, None, Some(v2_id.clone()))
            .await
            .expect("detect version candidate");
        assert!(
            cand_json.is_some(),
            "matching v1/v2 stem should detect version stack candidate"
        );

        // 2) Join v2 into v1 stack, verify primary resolution & compare versions
        let join_mutation = json!({
            "action": "join",
            "assetIDs": [v2_id],
            "targetAssetOrGroupID": v1_id,
            "editorName": "林夏",
            "pinAsPrimary": true,
            "adoptTargetFolder": true
        });
        let stack_json = handle
            .manage_version_stack_json(join_mutation.to_string())
            .await
            .expect("join version stack");
        let stack_assets: Vec<AssetRecord> = serde_json::from_str(&stack_json).unwrap();
        assert_eq!(stack_assets.len(), 2);

        let primary_json = handle
            .resolve_primary_stack_asset_json(v1_id.clone())
            .expect("resolve primary")
            .expect("primary exists");
        let primary_asset: AssetRecord = serde_json::from_str(&primary_json).unwrap();
        assert_eq!(primary_asset.id, v2_assets[0].id);

        // 3) Compare v1 -> v2 and verify high-risk number/date detection + Scheme B 2-Way merge
        let diff_json = handle
            .compare_document_versions_json(v1_id.clone(), v2_id.clone(), None, None, false)
            .await
            .expect("compare versions");
        let diff_val: Value = serde_json::from_str(&diff_json).unwrap();
        assert_eq!(diff_val["canSynthesizeTwoWay"].as_bool(), Some(true));
        assert!(diff_val["summary"]["modifiedBlocks"].as_i64().unwrap_or(0) >= 1);

        let synth_json = handle
            .synthesize_document_version_json(
                v1_id.clone(),
                v2_id.clone(),
                true,
                "[]".to_string(),
                Some("林夏".to_string()),
                None,
            )
            .await
            .expect("synthesize v3");
        let synth_val: Value = serde_json::from_str(&synth_json).unwrap();
        let created_v3: AssetRecord =
            serde_json::from_value(synth_val["createdAsset"].clone()).unwrap();
        let v3_meta = created_v3
            .rich_metadata
            .as_ref()
            .and_then(|m| m.version_stack.as_ref())
            .expect("v3 version stack meta");
        assert_eq!(v3_meta.version_number, 3);
        assert!(v3_meta.is_pinned_primary);
        assert!(
            v3_meta
                .change_note
                .as_deref()
                .map(str::trim)
                .unwrap_or("")
                .is_empty(),
            "optional blank merge note must remain empty"
        );

        // 4) Ingest standalone Markdown text note
        let note_json = handle
            .ingest_text_note_json(
                "# 会议纪要\n\n对齐 Android 与 Windows 文档功能。".to_string(),
                Some("会议纪要".to_string()),
                None,
            )
            .await
            .expect("ingest text note");
        let note_assets: Vec<AssetRecord> = serde_json::from_str(&note_json).unwrap();
        assert_eq!(note_assets.len(), 1);
        assert_eq!(note_assets[0].media_kind.raw_value(), "document");
    }

    #[tokio::test]
    async fn batch_export_ffi_deduplicates_primaries_leases_cache_and_strictly_resolves_originals()
    {
        let tmp = tempfile::tempdir().expect("tempdir");
        let handle = AndroidEngineHandle::open(
            tmp.path().to_string_lossy().into_owned(),
            Box::new(TestVault::default()),
            None,
        )
        .expect("open handle");

        // Create 40+ local assets (> old 32-item cap) including a 2-version stack with pinned v1.
        let src_dir = tmp.path().join("src_batch");
        std::fs::create_dir_all(&src_dir).unwrap();
        let mut paths = Vec::new();
        for idx in 0..40 {
            let p = src_dir.join(format!("item_{idx:02}.txt"));
            std::fs::write(&p, format!("Unique original payload #{idx}")).unwrap();
            paths.push(p.to_string_lossy().into_owned());
        }
        let ingested_json = handle
            .ingest_local_files_json(paths, None, None)
            .await
            .expect("ingest 40 items");
        let ingested: Vec<AssetRecord> = serde_json::from_str(&ingested_json).unwrap();
        assert_eq!(ingested.len(), 40);

        let v1_id = charkle_core::wire::swift_codec::format_swift_uuid(&ingested[0].id);
        let v2_id = charkle_core::wire::swift_codec::format_swift_uuid(&ingested[1].id);
        let join_mutation = json!({
            "action": "join",
            "assetIDs": [v2_id],
            "targetAssetOrGroupID": v1_id,
            "pinAsPrimary": false,
            "adoptTargetFolder": true
        });
        let _ = handle
            .manage_version_stack_json(join_mutation.to_string())
            .await
            .expect("join stack");
        // Explicitly pin v1 as primary so v2 maps to v1 when exact_version == false.
        let pin_mutation = json!({
            "action": "setPrimary",
            "assetIDs": [v1_id],
            "primaryAssetID": v1_id
        });
        let _ = handle
            .manage_version_stack_json(pin_mutation.to_string())
            .await
            .expect("pin v1 primary");

        // Select v2 first, then items 2..40, plus duplicate v1 at the end (41 inputs -> 39 unique primaries, no 32 cap).
        let mut selection: Vec<String> = Vec::new();
        selection.push(v2_id.clone());
        for item in &ingested[2..] {
            selection.push(charkle_core::wire::swift_codec::format_swift_uuid(&item.id));
        }
        selection.push(v1_id.clone());

        let deduped = handle
            .deduplicate_export_asset_ids(selection.clone(), false)
            .expect("dedup primaries");
        assert_eq!(deduped.len(), 39);
        assert_eq!(
            deduped[0], v1_id,
            "v2 should map to pinned primary v1 in first-seen position"
        );

        let exact = handle
            .deduplicate_export_asset_ids(selection, true)
            .expect("dedup exact");
        assert_eq!(exact.len(), 40);
        assert_eq!(exact[0], v2_id);
        assert_eq!(exact[39], v1_id);

        // Lease, batch touch, and strict cached original lookup (never returns thumbnails).
        let lease_token = handle
            .begin_original_cache_lease(deduped.clone())
            .expect("begin lease")
            .expect("non-empty lease token");
        handle
            .touch_cached_originals(deduped.clone())
            .expect("batch touch");
        let cached_json = handle
            .cached_original_paths_json(deduped.clone())
            .expect("cached original paths");
        let cached_map: BTreeMap<String, String> = serde_json::from_str(&cached_json).unwrap();
        assert_eq!(cached_map.len(), 39);
        for path in cached_map.values() {
            assert!(
                !path.contains("/Thumbnails/") && !path.contains("/Previews/"),
                "strict cached original lookup must never return thumbnail path: {path}"
            );
            assert!(std::path::Path::new(path).is_file());
        }
        handle
            .end_original_cache_lease(lease_token)
            .expect("end lease");

        // Local cached hit via download_original_with_progress resolves cleanly.
        let resolved = handle
            .download_original_with_progress(v1_id.clone(), "consumer-1".to_string(), None)
            .await
            .expect("cached fast-path download");
        assert!(std::path::Path::new(&resolved).is_file());
    }
}
