//! Typed Tauri v2 IPC command layer grouped by domain.

pub mod assets;
pub mod documents;
pub mod folders;
pub mod media;
pub mod moodboard;
pub mod native;
pub mod pinterest;
pub mod query;
pub mod settings;
pub mod sync;
pub mod updater;
pub mod video;
pub mod window;

use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU64, AtomicU8, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Instant;

use charkle_core::bridge::LocalExtensionBridgeServer;
use charkle_core::engine::LiveCharkleEngine;
use charkle_core::error::CoreError;
use charkle_core::intelligence::CloudAIUsageStore;
use charkle_core::models::core::LocalImportMode;
use charkle_platform_win::clipboard::{ClipboardListenerHandle, ClipboardPreview};
use charkle_platform_win::originals_watcher::OriginalsEditWatcherHandle;
use charkle_platform_win::shelf_win::TopEdgeDragMonitorHandle;
use charkle_platform_win::wake::LibraryWakeHandle;
use serde::Serialize;
use uuid::Uuid;

use crate::commands::updater::UpdaterRuntimeState;
use crate::desktop::{
    AppPreferences, CaptureFrameStore, HotkeyConfig, MainWindowActions, ShelfSettings,
};
use crate::original_downloads::{ClipboardCoordinator, OriginalDownloadCenter};
use crate::pinterest_bridge::PinterestSessionBridge;
use crate::video_auth_bridge::VideoPlatformAuthBridge;

pub type SelfOutboundDropState = Arc<Mutex<Option<(Vec<String>, Instant)>>>;
pub type MainDropModifierState = Arc<Mutex<Option<(Option<LocalImportMode>, Instant)>>>;

pub struct AppState {
    pub engine: Arc<LiveCharkleEngine>,
    pub original_downloads: Arc<OriginalDownloadCenter>,
    pub clipboard_coordinator: Arc<ClipboardCoordinator>,
    pub outbound_drag_active: Arc<AtomicBool>,
    pub outbound_drag_dropped_in_app: Arc<AtomicBool>,
    pub outbound_drag_asset_ids: Arc<Mutex<Vec<String>>>,
    pub last_self_outbound_drop: SelfOutboundDropState,
    pub main_window_actions: Mutex<MainWindowActions>,
    pub extension_bridge: Arc<LocalExtensionBridgeServer>,
    pub updater: Arc<UpdaterRuntimeState>,
    pub pinterest: Arc<PinterestSessionBridge>,
    pub video_auth: Arc<VideoPlatformAuthBridge>,
    pub video_tools_install_lock: Arc<tokio::sync::Mutex<()>>,
    pub pinterest_board_import_cancel: Arc<AtomicBool>,
    pub data_dir: PathBuf,
    pub usage_store: Arc<CloudAIUsageStore>,
    pub capture_frames: Arc<CaptureFrameStore>,
    pub hotkeys: Arc<Mutex<HotkeyConfig>>,
    pub shelf_settings: Arc<Mutex<ShelfSettings>>,
    pub app_preferences: Arc<Mutex<AppPreferences>>,
    pub last_main_drop_modifiers: MainDropModifierState,
    pub opened_links: Mutex<std::collections::HashSet<uuid::Uuid>>,
    pub originals_watcher: Arc<Mutex<Option<OriginalsEditWatcherHandle>>>,
    pub shelf_enabled: Arc<AtomicBool>,
    pub shelf_hover_trigger: Arc<AtomicBool>,
    pub shelf_dock_edge: Arc<AtomicU8>,
    pub shelf_expanded: Arc<AtomicBool>,
    pub shelf_pinned: Arc<AtomicBool>,
    pub shelf_drag_hovering: Arc<AtomicBool>,
    pub shelf_busy: Arc<AtomicBool>,
    pub shelf_busy_count: Arc<AtomicUsize>,
    pub shelf_hold_until_ms: Arc<AtomicU64>,
    pub shelf_hwnd: Arc<AtomicIsize>,
    pub shelf_anim_gen: Arc<AtomicU64>,
    pub shelf_minimal_mode: Arc<AtomicBool>,
    pub moodboard_dirty: AtomicBool,
    pub leave_check: Mutex<crate::desktop::LeaveCheck>,
    pub explicit_quit: Arc<AtomicBool>,
    pub latest_clipboard: Arc<Mutex<Option<ClipboardPreview>>>,
    pub _clipboard_listener: Option<ClipboardListenerHandle>,
    pub _top_edge_monitor: Option<TopEdgeDragMonitorHandle>,
    pub _wake_listener: Option<LibraryWakeHandle>,
}

/// Refcounted RAII guard for `AppState::shelf_busy` so concurrent shelf ingests/drags or
/// cancelled futures can neither prematurely clear busy state nor leave it stuck `true`.
pub struct ShelfBusyGuard {
    count: Arc<AtomicUsize>,
    flag: Arc<AtomicBool>,
}

impl ShelfBusyGuard {
    pub fn acquire(state: &AppState) -> Self {
        state.shelf_busy_count.fetch_add(1, Ordering::SeqCst);
        state.shelf_busy.store(true, Ordering::SeqCst);
        Self {
            count: Arc::clone(&state.shelf_busy_count),
            flag: Arc::clone(&state.shelf_busy),
        }
    }
}

impl Drop for ShelfBusyGuard {
    fn drop(&mut self) {
        if self.count.fetch_sub(1, Ordering::SeqCst) == 1 {
            self.flag.store(false, Ordering::SeqCst);
        }
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct IpcError {
    pub code: &'static str,
    pub message: String,
}

impl From<CoreError> for IpcError {
    fn from(err: CoreError) -> Self {
        let code = match &err {
            CoreError::NotFound(_) => "NOT_FOUND",
            CoreError::AlreadyExists(_) => "ALREADY_EXISTS",
            CoreError::AuthenticationRequired(_) => "AUTH_REQUIRED",
            CoreError::NotConfigured(_) => "NOT_CONFIGURED",
            CoreError::MountPathUnavailable(_) => "MOUNT_UNAVAILABLE",
            CoreError::InvalidOperation(_) => "INVALID_OPERATION",
            CoreError::InvalidPayload(_) => "INVALID_PAYLOAD",
            CoreError::Media(_) => "MEDIA_ERROR",
            CoreError::Database(_) | CoreError::Sqlite(_) => "DATABASE_ERROR",
            CoreError::Http { .. } | CoreError::Network(_) => "NETWORK_ERROR",
            CoreError::Io(_) => "IO_ERROR",
            _ => "INTERNAL_ERROR",
        };
        Self {
            code,
            message: err.to_string(),
        }
    }
}

pub type IpcResult<T> = Result<T, IpcError>;

pub fn parse_uuid(raw: &str) -> IpcResult<Uuid> {
    Uuid::parse_str(raw.trim()).map_err(|_| IpcError {
        code: "INVALID_UUID",
        message: format!("Invalid UUID: `{raw}`"),
    })
}

pub fn parse_optional_uuid(raw: Option<String>) -> IpcResult<Option<Uuid>> {
    match raw {
        None => Ok(None),
        Some(s) if s.trim().is_empty() => Ok(None),
        Some(s) => Ok(Some(parse_uuid(&s)?)),
    }
}
