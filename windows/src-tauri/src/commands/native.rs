//! M3 native Windows desktop IPC commands:
//! Top-Edge Drop Shelf, OLE outbound drag (`DoDragDrop`), Multi-DPI Region Capture,
//! Clipboard Collector, Global Hotkeys, Autostart, and offline WinRT OCR.

use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::atomic::Ordering;
use std::sync::Arc;
use std::time::Duration;

use charkle_core::import::LocalImportTransfer;
use charkle_core::models::core::{AssetRecord, LocalImportMode, LocalImportMoveReport, MediaKind};
use charkle_core::models::media::{CaptureInput, ThumbnailTier};
use charkle_core::wire::swift_codec::format_swift_uuid;
use charkle_platform_win::capture::crop_captured_frame;
use charkle_platform_win::clipboard::{
    read_clipboard_file_paths as win_read_clipboard_file_paths, ClipboardPreview,
};
use charkle_platform_win::drag_out::{
    decode_drag_preview_thumbnail, run_outbound_composite_drag_on_ui_thread, DragOutOutcome,
    OutboundCloudResolver, OutboundDragItem,
};
use charkle_platform_win::ocr::{probe_ocr_diagnostics, OcrDiagnostics};
use charkle_platform_win::recycle::recycle_path_recoverable;
use charkle_platform_win::shelf_win::{
    apply_shelf_no_activate_style, default_compact_capsule_rect_for_edge,
    default_drop_only_capsule_rect_for_edge, reposition_shelf_to_cursor_monitor_for_edge,
    set_shelf_allow_activate_state_only, set_shelf_hit_rect as win_set_shelf_hit_rect,
    ShelfDockEdge, ShelfPresentationMode,
};
use charkle_platform_win::windowing::ClientRect;
use tauri::{AppHandle, Emitter, State};
use tauri_plugin_autostart::ManagerExt as AutostartManagerExt;

use crate::commands::{parse_optional_uuid, parse_uuid, AppState, IpcError, IpcResult};
use crate::desktop::{
    build_desktop_status, collect_clipboard_into_library, collect_clipboard_into_library_with_mode,
    destroy_capture_window, emit_shelf_state_all, hide_shelf_window, launch_region_capture_async,
    read_initial_clipboard_preview, register_configured_hotkeys, set_minimal_mode_state,
    show_or_focus_main_window, show_or_focus_main_window_with_action, show_shelf_window_async,
    toggle_shelf_window_async, CaptureSessionInfo, CollectClipboardResult,
    DesktopIntegrationStatus, HotkeyConfig, ShelfSettings,
};
use crate::original_downloads::{
    ClipboardCopyResult, OriginalDownloadBatchSnapshot, OriginalDownloadFile,
    OriginalDownloadSource, OutboundDragBridge,
};

fn native_err(message: impl Into<String>) -> IpcError {
    IpcError {
        code: "NATIVE_WIN_ERROR",
        message: message.into(),
    }
}

#[tauri::command]
pub async fn start_outbound_drag(
    app: AppHandle,
    window: tauri::WebviewWindow,
    state: State<'_, AppState>,
    asset_ids: Vec<String>,
    exact_version: Option<bool>,
) -> IpcResult<DragOutOutcome> {
    let use_exact_version = exact_version.unwrap_or(false);
    let mut parsed_ids = Vec::with_capacity(asset_ids.len());
    for raw in asset_ids {
        parsed_ids.push(parse_uuid(&raw)?);
    }

    // Resolve Version Stack primaries (unless exact_version == true) and deduplicate in exact
    // selection order with ZERO item-count cap.
    let resolved_ids = state
        .engine
        .deduplicated_export_asset_ids(&parsed_ids, use_exact_version)?;
    if resolved_ids.is_empty() {
        return Err(native_err("没有可拖出的素材原文件"));
    }

    // Acquire memory cache lease BEFORE querying local cache paths so nothing in this drag
    // batch can be evicted while prefetching or while the target reads files after drop.
    // Zero SQLite writes happen during drag start.
    let drag_lease = state.engine.lease_originals(resolved_ids.iter().copied());

    let mut drag_items: Vec<OutboundDragItem> = Vec::with_capacity(resolved_ids.len());
    let mut cloud_files: Vec<OriginalDownloadFile> = Vec::new();
    let mut preview_path: Option<PathBuf> = None;

    for id in &resolved_ids {
        let Some(asset) = state.engine.fetch_asset(*id)? else {
            continue;
        };
        // Pure online web bookmarks without a bound video original are link-only items;
        // never fabricate or substitute preview thumbnails as originals.
        if asset.media_kind == MediaKind::WebBookmark && !asset.has_attached_video_file() {
            continue;
        }

        if preview_path.is_none() {
            preview_path = state
                .engine
                .cached_thumbnail_path(asset.id, ThumbnailTier::Grid520)
                .or_else(|| {
                    state
                        .engine
                        .cached_thumbnail_path(asset.id, ThumbnailTier::Preview1400)
                });
        }

        if let Some(local_path) = state.engine.cached_original_path(&asset) {
            let size = std::fs::metadata(&local_path)
                .map(|m| m.len())
                .unwrap_or(asset.file_size_bytes.max(0) as u64);
            drag_items.push(OutboundDragItem {
                asset_id: asset.id,
                file_name: asset.file_name.clone(),
                file_size_bytes: size,
                cached_path: Some(local_path),
            });
        } else if state.engine.has_remote_original_binding(&asset) {
            cloud_files.push(OriginalDownloadFile::from_asset(asset.id, Some(&asset)));
            drag_items.push(OutboundDragItem {
                asset_id: asset.id,
                file_name: asset.file_name.clone(),
                file_size_bytes: asset.file_size_bytes.max(0) as u64,
                cached_path: None,
            });
        }
    }

    if drag_items.is_empty() {
        return Err(native_err("所选素材没有可导出的本地或云端原文件"));
    }

    // Start background prefetch immediately for any cloud-only items BEFORE entering DoDragDrop.
    let drag_bridge: Option<Arc<OutboundDragBridge>> = if !cloud_files.is_empty() {
        let request =
            state
                .original_downloads
                .start(cloud_files, OriginalDownloadSource::Drag, true);
        let app_for_summary = app.clone();
        Some(OutboundDragBridge::new(
            request,
            Arc::new(move |summary| {
                let _ = app_for_summary.emit("original-download:summary", summary);
            }),
        ))
    } else {
        None
    };

    // Decode & resize the optional floating drag cursor preview bitmap OFF the Win32 UI thread.
    // Note: thumbnails are ONLY used for the translucent cursor ghost, NEVER as exported files.
    // Skip very large (>8 MiB) fallback originals so Alt+Tab handoff enters DoDragDrop in <5ms.
    let preview_source = preview_path.or_else(|| {
        drag_items.iter().find_map(|item| {
            item.cached_path.as_ref().and_then(|p| {
                std::fs::metadata(p)
                    .ok()
                    .filter(|m| m.len() <= 8 * 1024 * 1024)
                    .map(|_| p.clone())
            })
        })
    });
    let decoded_preview = tokio::task::spawn_blocking(move || {
        preview_source
            .as_deref()
            .and_then(decode_drag_preview_thumbnail)
    })
    .await
    .ok()
    .flatten();

    let is_shelf = window.label() == "shelf";
    let _busy_guard = if is_shelf {
        Some(crate::commands::ShelfBusyGuard::acquire(&state))
    } else {
        None
    };

    // Track active outbound drag state so drops back onto Charkle main window or shelf are
    // deduplicated cleanly without re-importing our own originals.
    struct OutboundStateGuard {
        active: Arc<std::sync::atomic::AtomicBool>,
        asset_ids: Arc<std::sync::Mutex<Vec<String>>>,
    }
    impl Drop for OutboundStateGuard {
        fn drop(&mut self) {
            self.active.store(false, Ordering::SeqCst);
            if let Ok(mut guard) = self.asset_ids.lock() {
                guard.clear();
            }
        }
    }
    state
        .outbound_drag_dropped_in_app
        .store(false, Ordering::SeqCst);
    if let Ok(mut guard) = state.outbound_drag_asset_ids.lock() {
        *guard = drag_items
            .iter()
            .map(|i| format_swift_uuid(&i.asset_id))
            .collect();
    }
    state.outbound_drag_active.store(true, Ordering::SeqCst);
    let _outbound_guard = OutboundStateGuard {
        active: Arc::clone(&state.outbound_drag_active),
        asset_ids: Arc::clone(&state.outbound_drag_asset_ids),
    };

    let shelf_hwnd_raw = state.shelf_hwnd.load(Ordering::SeqCst);
    let resolver_for_drag: Option<Arc<dyn OutboundCloudResolver>> = drag_bridge
        .as_ref()
        .map(|b| Arc::clone(b) as Arc<dyn OutboundCloudResolver>);

    let (tx, rx) = tokio::sync::oneshot::channel();
    let dispatch = app.run_on_main_thread(move || {
        #[cfg(target_os = "windows")]
        let source_hwnd = if is_shelf && shelf_hwnd_raw != 0 {
            shelf_hwnd_raw
        } else {
            window.hwnd().map(|h| h.0 as isize).unwrap_or(0)
        };
        #[cfg(not(target_os = "windows"))]
        let source_hwnd = 0isize;

        let res = run_outbound_composite_drag_on_ui_thread(
            drag_items,
            resolver_for_drag,
            decoded_preview.as_ref(),
            source_hwnd,
            is_shelf,
        );
        let _ = tx.send(res);
    });
    if let Err(e) = dispatch {
        return Err(native_err(format!("拖出文件启动失败：{e}")));
    }

    let outcome = rx
        .await
        .map_err(|_| native_err("拖出会话意外中断"))
        .and_then(|r| r.map_err(native_err))?;

    let dropped_in_app = state
        .outbound_drag_dropped_in_app
        .swap(false, Ordering::SeqCst);
    if let Some(ref bridge) = drag_bridge {
        bridge.drag_ended(dropped_in_app);
    }

    // Hold the cache lease for 60 seconds after DoDragDrop ends so Explorer / external apps
    // reading async virtual streams or copying dropped files never encounter LRU eviction.
    tauri::async_runtime::spawn(async move {
        tokio::time::sleep(Duration::from_secs(60)).await;
        drop(drag_lease);
    });

    Ok(outcome)
}

#[tauri::command]
pub fn set_shelf_hit_rect(state: State<'_, AppState>, rect: Option<ClientRect>) -> IpcResult<()> {
    // Never let a stale collapsed initial React render wipe the frame-0 pre-seeded hit rect
    // while the shelf is already marked expanded on the Rust side.
    if rect.is_none() && state.shelf_expanded.load(Ordering::SeqCst) {
        return Ok(());
    }
    let raw = state.shelf_hwnd.load(Ordering::SeqCst);
    if raw != 0 {
        win_set_shelf_hit_rect(raw, rect);
    }
    Ok(())
}

#[tauri::command]
pub async fn toggle_shelf(app: AppHandle) -> IpcResult<bool> {
    toggle_shelf_window_async(&app).await.map_err(native_err)
}

#[tauri::command]
pub async fn show_shelf(app: AppHandle, pinned: Option<bool>) -> IpcResult<()> {
    show_shelf_window_async(&app, pinned.unwrap_or(false))
        .await
        .map_err(native_err)
}

#[tauri::command]
pub async fn hide_shelf(app: AppHandle) -> IpcResult<()> {
    hide_shelf_window(&app);
    Ok(())
}

#[tauri::command]
pub fn set_shelf_pinned(state: State<'_, AppState>, pinned: bool) -> IpcResult<bool> {
    state.shelf_pinned.store(pinned, Ordering::SeqCst);
    Ok(pinned)
}

#[tauri::command]
pub async fn start_region_capture(
    app: AppHandle,
    target_folder_id: Option<String>,
    target_board_id: Option<String>,
) -> IpcResult<CaptureSessionInfo> {
    launch_region_capture_async(app, target_folder_id, target_board_id)
        .await
        .map_err(native_err)
}

#[tauri::command]
pub fn get_capture_session(
    state: State<'_, AppState>,
    token: String,
) -> IpcResult<Option<CaptureSessionInfo>> {
    Ok(state.capture_frames.get_info(&token))
}

#[allow(clippy::too_many_arguments)]
#[tauri::command]
pub async fn commit_region_capture(
    app: AppHandle,
    state: State<'_, AppState>,
    token: String,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
    target_folder_id: Option<String>,
    target_board_id: Option<String>,
) -> IpcResult<Vec<AssetRecord>> {
    let (frame, window_label) = state
        .capture_frames
        .remove_with_label(&token)
        .ok_or_else(|| native_err("Capture frame not found or already closed"))?;

    destroy_capture_window(&app, window_label.as_deref());

    let png_bytes =
        tokio::task::spawn_blocking(move || crop_captured_frame(&frame, x, y, width, height))
            .await
            .map_err(|e| native_err(format!("Crop worker failed: {e}")))?
            .map_err(native_err)?;

    let fid = parse_optional_uuid(target_folder_id)?;
    let bid = parse_optional_uuid(target_board_id)?;
    let input = CaptureInput::ImageData {
        data: png_bytes,
        suggested_name: format!(
            "screenshot-{}.png",
            chrono::Utc::now().format("%Y%m%d-%H%M%S")
        ),
        source_url: None,
    };

    let created = state.engine.ingest(vec![input], fid, bid).await?;
    Ok(created)
}

#[tauri::command]
pub fn cancel_region_capture(
    app: AppHandle,
    state: State<'_, AppState>,
    token: String,
) -> IpcResult<()> {
    let window_label = state
        .capture_frames
        .remove_with_label(&token)
        .and_then(|(_, label)| label);
    destroy_capture_window(&app, window_label.as_deref());
    Ok(())
}

#[tauri::command]
pub async fn collect_clipboard_now(
    app: AppHandle,
    target_folder_id: Option<String>,
    target_board_id: Option<String>,
) -> IpcResult<usize> {
    let fid = parse_optional_uuid(target_folder_id)?;
    let bid = parse_optional_uuid(target_board_id)?;
    collect_clipboard_into_library(&app, fid, bid)
        .await
        .map_err(native_err)
}

#[tauri::command]
pub async fn get_clipboard_preview(
    state: State<'_, AppState>,
) -> IpcResult<Option<ClipboardPreview>> {
    let fresh = tokio::task::spawn_blocking(read_initial_clipboard_preview)
        .await
        .ok()
        .flatten();
    if let Ok(mut guard) = state.latest_clipboard.lock() {
        *guard = fresh.clone();
    }
    Ok(fresh)
}

#[tauri::command]
pub fn get_desktop_integration_status(
    app: AppHandle,
    state: State<'_, AppState>,
) -> IpcResult<DesktopIntegrationStatus> {
    Ok(build_desktop_status(&app, &state))
}

#[tauri::command]
pub fn set_autostart_enabled(app: AppHandle, enabled: bool) -> IpcResult<bool> {
    let mgr = app.autolaunch();
    if enabled {
        mgr.enable().map_err(|e| native_err(e.to_string()))?;
    } else {
        mgr.disable().map_err(|e| native_err(e.to_string()))?;
    }
    Ok(mgr.is_enabled().unwrap_or(enabled))
}

#[tauri::command]
pub fn update_hotkeys(
    app: AppHandle,
    state: State<'_, AppState>,
    config: HotkeyConfig,
) -> IpcResult<HotkeyConfig> {
    let previous = state.hotkeys.lock().ok().map(|g| g.clone());
    if let Err(err) = register_configured_hotkeys(&app, &config) {
        if let Some(prev) = previous {
            let _ = register_configured_hotkeys(&app, &prev);
        }
        return Err(native_err(err));
    }
    config.save(&state.data_dir);
    if let Ok(mut guard) = state.hotkeys.lock() {
        *guard = config.clone();
    }
    Ok(config)
}

#[tauri::command]
pub fn get_ocr_diagnostics() -> IpcResult<OcrDiagnostics> {
    Ok(probe_ocr_diagnostics())
}

#[tauri::command]
pub async fn run_asset_ocr(
    state: State<'_, AppState>,
    id: String,
) -> IpcResult<Option<AssetRecord>> {
    let uuid = parse_uuid(&id)?;
    Ok(state.engine.run_ocr_for_asset(uuid).await?)
}

#[tauri::command]
pub async fn focus_main_window(app: AppHandle) -> IpcResult<()> {
    show_or_focus_main_window(&app);
    Ok(())
}

#[tauri::command]
pub async fn open_main_window(app: AppHandle) -> IpcResult<()> {
    show_or_focus_main_window(&app);
    Ok(())
}

#[tauri::command]
pub async fn set_minimal_mode(app: AppHandle, enabled: bool) -> IpcResult<ShelfSettings> {
    set_minimal_mode_state(&app, enabled).map_err(native_err)
}

#[tauri::command]
pub async fn open_asset_in_main_window(
    app: AppHandle,
    state: State<'_, AppState>,
    asset_id: String,
    open_quick_look: Option<bool>,
) -> IpcResult<()> {
    if state.shelf_expanded.load(Ordering::SeqCst) {
        hide_shelf_window(&app);
    }
    show_or_focus_main_window_with_action(
        &app,
        Some(crate::desktop::MainWindowAction::OpenAsset {
            asset_id,
            open_quick_look: open_quick_look.unwrap_or(true),
        }),
    );
    Ok(())
}

#[tauri::command]
pub fn pending_main_actions(
    window: tauri::WebviewWindow,
    state: State<'_, AppState>,
    acknowledged_id: Option<u64>,
) -> IpcResult<Option<crate::desktop::PendingMainAction>> {
    if window.label() != "main" {
        return Err(native_err(
            "Only the main window can receive navigation actions",
        ));
    }
    let mut actions = state
        .main_window_actions
        .lock()
        .unwrap_or_else(|err| err.into_inner());
    if let Some(id) = acknowledged_id {
        actions.acknowledge(id);
    }
    Ok(actions.next())
}

#[tauri::command]
pub async fn copy_assets_to_clipboard(
    state: State<'_, AppState>,
    asset_ids: Vec<String>,
    exact_version: Option<bool>,
    source: Option<String>,
) -> IpcResult<ClipboardCopyResult> {
    let mut parsed_ids = Vec::with_capacity(asset_ids.len());
    for raw in asset_ids {
        parsed_ids.push(parse_uuid(&raw)?);
    }
    let use_exact_version = exact_version.unwrap_or(false);
    let download_source = OriginalDownloadSource::from_optional_str(source.as_deref());
    state
        .clipboard_coordinator
        .copy_assets(
            &state.engine,
            &state.original_downloads,
            parsed_ids,
            use_exact_version,
            download_source,
        )
        .await
        .map_err(native_err)
}

#[tauri::command]
pub fn get_original_download_batches(
    state: State<'_, AppState>,
) -> IpcResult<Vec<OriginalDownloadBatchSnapshot>> {
    Ok(state.original_downloads.batches_snapshot())
}

#[tauri::command]
pub fn cancel_original_download_batch(
    state: State<'_, AppState>,
    batch_id: String,
) -> IpcResult<()> {
    let id = parse_uuid(&batch_id)?;
    state.original_downloads.cancel_batch(id);
    Ok(())
}

#[tauri::command]
pub fn retry_original_download_batch(
    state: State<'_, AppState>,
    batch_id: String,
) -> IpcResult<()> {
    let id = parse_uuid(&batch_id)?;
    let _ = state.original_downloads.retry_batch(id);
    Ok(())
}

#[tauri::command]
pub fn dismiss_original_download_batch(
    state: State<'_, AppState>,
    batch_id: String,
) -> IpcResult<()> {
    let id = parse_uuid(&batch_id)?;
    state.original_downloads.dismiss_batch(id);
    Ok(())
}

/// Consumes any self-originated outbound drag dropped back onto Charkle's main window
/// within the last 2.5s so the UI routes it internally without re-importing duplicate files.
#[tauri::command]
pub fn take_self_outbound_drop(state: State<'_, AppState>) -> IpcResult<Option<Vec<String>>> {
    let captured = state
        .last_self_outbound_drop
        .lock()
        .ok()
        .and_then(|mut guard| guard.take());
    Ok(captured.and_then(|(ids, at)| {
        if at.elapsed() <= Duration::from_millis(2500) {
            Some(ids)
        } else {
            None
        }
    }))
}

#[tauri::command]
pub fn get_shelf_settings(state: State<'_, AppState>) -> IpcResult<ShelfSettings> {
    Ok(state
        .shelf_settings
        .lock()
        .map(|g| g.clone())
        .unwrap_or_default())
}

#[tauri::command]
pub async fn save_shelf_settings(
    app: AppHandle,
    state: State<'_, AppState>,
    mut settings: ShelfSettings,
) -> IpcResult<ShelfSettings> {
    let edge = ShelfDockEdge::from_str_lossy(&settings.dock_edge);
    settings.dock_edge = edge.as_str().to_string();
    let presentation_mode = ShelfPresentationMode::from_str_lossy(&settings.presentation_mode);
    settings.presentation_mode = presentation_mode.as_str().to_string();

    state
        .shelf_enabled
        .store(settings.enabled, Ordering::SeqCst);
    state
        .shelf_hover_trigger
        .store(settings.hover_trigger_enabled, Ordering::SeqCst);
    let prev_edge_u8 = state.shelf_dock_edge.swap(edge.to_u8(), Ordering::SeqCst);
    let edge_changed = prev_edge_u8 != edge.to_u8();

    settings.save(&state.data_dir);
    if let Ok(mut guard) = state.shelf_settings.lock() {
        *guard = settings.clone();
    }
    let _ = app.emit("shelf:settings", &settings);

    if !settings.enabled {
        hide_shelf_window(&app);
    } else if edge_changed {
        let raw = state.shelf_hwnd.load(Ordering::SeqCst);
        let is_expanded = state.shelf_expanded.load(Ordering::SeqCst);
        let prefer_slim = presentation_mode == ShelfPresentationMode::AlwaysDropOnlyUntilExpanded;
        if raw != 0 {
            let (tx, rx) = tokio::sync::oneshot::channel::<()>();
            let _ = app.run_on_main_thread(move || {
                if let Ok(placement) = reposition_shelf_to_cursor_monitor_for_edge(raw, edge) {
                    if is_expanded {
                        let initial_rect = if prefer_slim {
                            default_drop_only_capsule_rect_for_edge(placement, edge)
                        } else {
                            default_compact_capsule_rect_for_edge(placement, edge)
                        };
                        win_set_shelf_hit_rect(raw, Some(initial_rect));
                    }
                }
                let _ = tx.send(());
            });
            let _ = rx.await;
        }
        if is_expanded {
            emit_shelf_state_all(&app, true);
        }
    }

    Ok(settings)
}

#[tauri::command]
pub async fn set_shelf_allow_activate(
    app: AppHandle,
    state: State<'_, AppState>,
    allow: bool,
) -> IpcResult<()> {
    let raw = state.shelf_hwnd.load(Ordering::SeqCst);
    if raw != 0 {
        set_shelf_allow_activate_state_only(raw, allow);
        let _ = app.run_on_main_thread(move || {
            apply_shelf_no_activate_style(raw, allow);
        });
    }
    Ok(())
}

/// Reads local file paths currently stored on the Windows clipboard (`CF_HDROP`).
#[tauri::command]
pub async fn read_clipboard_file_paths() -> IpcResult<Vec<String>> {
    let paths = tokio::task::spawn_blocking(win_read_clipboard_file_paths)
        .await
        .map_err(|e| native_err(format!("读取剪贴板文件路径失败：{e}")))?;
    Ok(paths
        .into_iter()
        .map(|p| p.to_string_lossy().into_owned())
        .collect())
}

/// Consumes the `Ctrl` (copy) / `Shift` (move) modifier state captured synchronously by Rust
/// when the user released an external file drop onto the main window.
#[tauri::command]
pub fn take_main_drop_modifier_override(
    state: State<'_, AppState>,
) -> IpcResult<Option<LocalImportMode>> {
    let captured = state
        .last_main_drop_modifiers
        .lock()
        .ok()
        .and_then(|mut guard| guard.take());
    Ok(captured.and_then(|(mode, at)| {
        if at.elapsed() <= Duration::from_millis(2500) {
            mode
        } else {
            None
        }
    }))
}

/// Filters candidate local import paths to only regular files that reside outside Charkle's
/// protected roots (library data dir and active mounted sync directories).
#[tauri::command]
pub async fn filter_movable_import_sources(
    state: State<'_, AppState>,
    paths: Vec<String>,
) -> IpcResult<Vec<String>> {
    let protected = state.engine.local_import_protected_roots();
    let path_bufs: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
    let movable = tokio::task::spawn_blocking(move || {
        LocalImportTransfer::movable_sources(&path_bufs, &protected)
    })
    .await
    .map_err(|e| native_err(format!("检查可移动原文件失败：{e}")))?;
    Ok(movable
        .into_iter()
        .map(|p| p.to_string_lossy().into_owned())
        .collect())
}

/// Verifies each source file's SHA-256 against `imported_hashes` and moves only verified files
/// into the recoverable Windows Recycle Bin via `IFileOperation` (`FOFX_RECYCLEONDELETE`).
#[tauri::command]
pub async fn trash_verified_import_sources(
    sources: Vec<String>,
    imported_hashes: Vec<String>,
) -> IpcResult<LocalImportMoveReport> {
    let path_bufs: Vec<PathBuf> = sources.into_iter().map(PathBuf::from).collect();
    let hash_set: HashSet<String> = imported_hashes.into_iter().collect();
    tokio::task::spawn_blocking(move || {
        LocalImportTransfer::trash_verified_sources(&path_bufs, &hash_set, |path| {
            recycle_path_recoverable(path)
                .map_err(|e| charkle_core::error::CoreError::Io(std::io::Error::other(e)))
        })
    })
    .await
    .map_err(|e| native_err(format!("移动原文件到废纸篓失败：{e}")))
}

/// Collects the OS clipboard into the library using background local-import semantics with an
/// optional explicit override (`Copy` / `Move`), e.g. Shelf `Ctrl+Alt+V` paste-and-move.
#[tauri::command]
pub async fn collect_clipboard_with_mode(
    app: AppHandle,
    target_folder_id: Option<String>,
    target_board_id: Option<String>,
    override_mode: Option<LocalImportMode>,
) -> IpcResult<CollectClipboardResult> {
    let fid = parse_optional_uuid(target_folder_id)?;
    let bid = parse_optional_uuid(target_board_id)?;
    collect_clipboard_into_library_with_mode(&app, fid, bid, override_mode)
        .await
        .map_err(native_err)
}
