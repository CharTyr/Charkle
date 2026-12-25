//! Charkle Windows Tauri v2 desktop application shell.
//!
//! Wires `charkle-core` (`LiveCharkleEngine`) with concrete `charkle-platform-win`
//! Win32/WinRT providers (DPAPI/Credential Manager, WinRT OCR, STA Shell Thumbnails,
//! Volume Mount Inspector, Win11 Mica + Snap Layouts, Top-Edge Drop Shelf, OLE drag-out,
//! multi-DPI Region Capture, Clipboard Listener, Global Hotkeys, System Tray, Autostart,
//! Single-Instance, and `charkle://` deep links).

pub mod commands;
pub mod desktop;
pub mod events;
mod linked_originals;
pub mod original_downloads;
#[cfg(target_os = "windows")]
mod original_media_win;
pub mod pinterest_bridge;
pub mod protocol;
mod startup;
pub mod video_auth_bridge;
pub mod web_snapshot;

use std::backtrace::Backtrace;
use std::io::Write;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU64, AtomicU8, AtomicUsize};
use std::sync::{Arc, Mutex};

use charkle_core::bridge::LocalExtensionBridgeServer;
use charkle_core::db::LibraryDatabase;
use charkle_core::engine::LiveCharkleEngine;
use charkle_core::intelligence::CloudAIUsageStore;
use charkle_core::media::MediaPipeline;
use charkle_core::wire::swift_codec::format_swift_uuid;
use charkle_platform_win::clipboard::start_clipboard_listener_with_sequence;
use charkle_platform_win::originals_watcher::{
    start_originals_edit_watcher, DEFAULT_DEBOUNCE_WINDOW,
};
use charkle_platform_win::shelf_win::{
    start_top_edge_monitor_with_trigger, sync_shelf_drop_catcher, ShelfDockEdge, ShelfMonitorConfig,
};
use charkle_platform_win::wake::start_library_wake_listener;
use charkle_platform_win::{
    Win32IFilterDocumentProvider, WinCredentialVault, WinRtOcrProvider, WinShellThumbnailProvider,
    WinSiblingTrashProvider, WinVolumeMountInspector,
};
use tauri::{Emitter, Manager};
use tauri_plugin_autostart::MacosLauncher;
use tauri_plugin_deep_link::DeepLinkExt;

use crate::commands::updater::UpdaterRuntimeState;
use crate::commands::AppState;
use crate::desktop::{
    configure_main_window, ensure_shelf_window, handle_deep_link_url, hide_shelf_window,
    hide_shelf_window_immediate, read_initial_clipboard_preview, register_configured_hotkeys,
    setup_system_tray, show_or_focus_main_window, show_shelf_window_async_with_trigger,
    AppPreferences, CaptureFrameStore, HotkeyConfig, ShelfSettings,
};
use crate::web_snapshot::TauriWebViewSnapshotter;

fn resolve_data_dir(app: &tauri::AppHandle) -> Result<PathBuf, Box<startup::StartupFailure>> {
    let dir = app
        .path()
        .app_data_dir()
        .map_err(|err| startup::failure(Path::new(""), "dataDir", err))?;
    if dir.as_os_str().is_empty() {
        return Err(startup::failure(
            Path::new(""),
            "dataDir",
            "无法解析正式素材库数据目录",
        ));
    }
    Ok(dir)
}

fn crash_log_path() -> PathBuf {
    std::env::var_os("APPDATA")
        .or_else(|| std::env::var_os("LOCALAPPDATA"))
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir)
        .join("app.charkle.windows")
        .join("crash.log")
}

/// Installs a panic hook that safely appends timestamp, thread, location, message,
/// and backtrace to `%APPDATA%\app.charkle.windows\crash.log` without ever panicking.
fn install_crash_panic_hook() {
    let previous = std::panic::take_hook();
    std::panic::set_hook(Box::new(move |info| {
        let timestamp = chrono::Utc::now().to_rfc3339();
        let thread_name = std::thread::current()
            .name()
            .unwrap_or("<unnamed>")
            .to_string();
        let location = info
            .location()
            .map(|l| format!("{}:{}:{}", l.file(), l.line(), l.column()))
            .unwrap_or_else(|| "<unknown>".to_string());
        let message = if let Some(s) = info.payload().downcast_ref::<&str>() {
            (*s).to_string()
        } else if let Some(s) = info.payload().downcast_ref::<String>() {
            s.clone()
        } else {
            "<non-string panic payload>".to_string()
        };
        let backtrace = Backtrace::force_capture();

        let path = crash_log_path();
        if let Some(parent) = path.parent() {
            let _ = std::fs::create_dir_all(parent);
        }
        if let Ok(mut file) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(&path)
        {
            let _ = writeln!(
                file,
                "=== Charkle Panic [{timestamp}] ===\nThread: {thread_name}\nLocation: {location}\nMessage: {message}\nBacktrace:\n{backtrace}\n"
            );
            let _ = file.flush();
        }
        previous(info);
    }));
}

pub fn run() {
    install_crash_panic_hook();
    charkle_core::net_safety::register_system_proxy_hosts_provider(Arc::new(
        charkle_platform_win::read_windows_system_proxy_hosts,
    ));

    let _ = tracing_subscriber::fmt()
        .with_writer(std::io::stderr)
        .try_init();

    let built = tauri::Builder::default()
        // Single-instance MUST be registered first so secondary invocations forward args & exit
        .plugin(tauri_plugin_single_instance::init(|app, args, _cwd| {
            let Some(state) = app.try_state::<AppState>() else {
                show_or_focus_main_window(app);
                return;
            };
            let deep_links: Vec<&str> = args
                .iter()
                .skip(1)
                .filter(|arg| arg.starts_with("charkle://"))
                .map(String::as_str)
                .collect();
            if deep_links.is_empty() {
                let autostart_silent = state
                    .app_preferences
                    .lock()
                    .map(|prefs| prefs.autostart_silent)
                    .unwrap_or(true);
                if !desktop::should_suppress_secondary_instance_focus(&args, autostart_silent) {
                    show_or_focus_main_window(app);
                }
            } else {
                for link in deep_links {
                    handle_deep_link_url(app, link);
                }
            }
        }))
        .plugin(tauri_plugin_deep_link::init())
        .plugin(tauri_plugin_autostart::init(
            MacosLauncher::LaunchAgent,
            Some(vec!["--autostart"]),
        ))
        .plugin(tauri_plugin_global_shortcut::Builder::new().build())
        .plugin(tauri_plugin_dialog::init())
        .register_asynchronous_uri_scheme_protocol("charkle-media", |ctx, request, responder| {
            let app = ctx.app_handle().clone();
            let Some(state) = app.try_state::<AppState>() else {
                let mut response = tauri::http::Response::new(Vec::<u8>::new());
                *response.status_mut() = tauri::http::StatusCode::SERVICE_UNAVAILABLE;
                responder.respond(response);
                return;
            };
            if protocol::is_xhs_proxy_route(&request) {
                let data_dir = state.data_dir.clone();
                let app_for_emit = app.clone();
                tauri::async_runtime::spawn(async move {
                    let response = protocol::handle_xhs_proxy_request_with_app(
                        &data_dir,
                        &request,
                        Some(&app_for_emit),
                    )
                    .await;
                    responder.respond(response);
                });
            } else if protocol::is_social_proxy_route(&request) {
                let data_dir = state.data_dir.clone();
                let app_for_emit = app.clone();
                tauri::async_runtime::spawn(async move {
                    let response = protocol::handle_social_proxy_request_with_app(
                        &data_dir,
                        &request,
                        Some(&app_for_emit),
                    )
                    .await;
                    responder.respond(response);
                });
            } else if protocol::is_video_stream_proxy_route(&request) {
                let app_for_emit = app.clone();
                tauri::async_runtime::spawn(async move {
                    let response = protocol::handle_video_stream_proxy_request_with_app(
                        &request,
                        Some(&app_for_emit),
                    )
                    .await;
                    responder.respond(response);
                });
            } else if request.method() == "OPTIONS" {
                let response = protocol::handle_media_request(
                    &state.engine,
                    Some(&state.capture_frames),
                    &request,
                );
                responder.respond(response);
            } else if cfg!(target_os = "windows") && request.uri().path().starts_with("/original/")
            {
                #[cfg(target_os = "windows")]
                responder.respond(protocol::redirect_original_request(&request));
            } else {
                // Offload all disk I/O, range reads, and SQLite lookups off the Win32 WebView2 UI
                // thread so opening the Drop Shelf or fast-scrolling never stalls message pumping.
                let engine = Arc::clone(&state.engine);
                let capture_frames = Arc::clone(&state.capture_frames);
                tauri::async_runtime::spawn_blocking(move || {
                    let response =
                        protocol::handle_media_request(&engine, Some(&capture_frames), &request);
                    responder.respond(response);
                });
            }
        })
        .setup(|app| {
            let startup = startup::StartupState::new();
            let startup_mode = startup.open(app.handle());
            app.manage(startup);
            let launch_args: Vec<String> = std::env::args().collect();
            let startup_ready = matches!(startup_mode, startup::StartupMode::Ready);
            let autostart_silent = app
                .try_state::<AppState>()
                .and_then(|st| st.app_preferences.lock().ok().map(|p| p.autostart_silent))
                .unwrap_or(true);
            let tray_active = app.tray_by_id("charkle-tray").is_some();
            let start_silently = desktop::should_start_silently_from_launch_args(
                &launch_args,
                autostart_silent,
                startup_ready,
                tray_active,
            );
            if let Some(main_win) = app.get_webview_window("main") {
                configure_main_window(app.handle(), &main_win);
                commands::window::attach_surface_change_emitter(&main_win);
                if start_silently {
                    tracing::info!(
                        "Started silently in background; main window remains hidden in system tray"
                    );
                    if app
                        .try_state::<AppState>()
                        .and_then(|st| st.shelf_settings.lock().ok().map(|cfg| cfg.minimal_mode))
                        .unwrap_or(false)
                    {
                        desktop::enter_minimal_mode_session(app.handle());
                    }
                } else {
                    let _ = main_win.show();
                    let _ = main_win.set_focus();
                }
            }

            Ok(())
        })
        .invoke_handler(tauri::generate_handler![
            startup::get_startup_state,
            startup::retry_open_library,
            startup::open_library_location,
            startup::quit_from_recovery,
            desktop::set_moodboard_dirty,
            desktop::ack_leave_check,
            desktop::complete_guarded_exit,
            // Assets
            commands::assets::fetch_assets,
            commands::assets::fetch_asset,
            commands::assets::ingest_files,
            commands::assets::refresh_linked_originals,
            commands::assets::linked_original_available,
            commands::assets::ingest_url,
            commands::assets::ingest_text,
            commands::assets::ingest_swatch,
            commands::assets::ingest_image_base64,
            commands::assets::update_assets,
            commands::assets::permanently_delete_assets,
            commands::assets::mark_asset_opened,
            commands::assets::similar_assets,
            commands::assets::suggest_folder,
            commands::assets::hydrate_image_metadata,
            commands::assets::hydrate_video_metadata,
            commands::assets::refresh_rich_asset,
            commands::assets::import_material_packages,
            commands::assets::scan_duplicates,
            commands::assets::resolve_duplicate_groups,
            commands::assets::rename_original_file,
            commands::assets::open_assets_with_default_app,
            // Folders, Smart Folders & Tags
            commands::folders::fetch_folders,
            commands::folders::create_folder,
            commands::folders::rename_folder,
            commands::folders::move_folder,
            commands::folders::update_folder_appearance,
            commands::folders::delete_folder,
            commands::folders::fetch_smart_folders,
            commands::folders::save_smart_folder,
            commands::folders::delete_smart_folder,
            commands::folders::fetch_tag_counts,
            commands::folders::inbox_count,
            // Query & Boards
            commands::query::quick_jump,
            commands::query::fetch_boards,
            commands::query::fetch_board,
            commands::query::save_board,
            commands::query::delete_board,
            commands::query::set_board_pinned_offline,
            // Media Cache & Explorer
            commands::media::cache_stats,
            commands::media::set_cache_budget_bytes,
            commands::media::evict_cache_now,
            commands::media::list_downloaded_video_cache,
            commands::media::release_bookmark_local_videos,
            commands::media::release_all_downloaded_video_cache,
            commands::media::read_asset_text_content,
            commands::media::reveal_in_explorer,
            commands::media::open_directory_in_explorer,
            commands::media::open_external_url,
            // Sync
            commands::sync::sync_config,
            commands::sync::save_sync_config,
            commands::sync::sync_status,
            commands::sync::sync_now,
            commands::sync::sync_quietly_if_ready,
            commands::sync::get_sync_auth_state,
            commands::sync::save_google_oauth_client,
            commands::sync::import_google_oauth_secret_file,
            commands::sync::sign_in_google_drive,
            commands::sync::sign_out_google_drive,
            commands::sync::test_webdav_connection,
            commands::sync::probe_icloud_drive_availability,
            commands::sync::save_backend_webdav_password,
            commands::sync::has_backend_webdav_password,
            commands::sync::test_backend_connection,
            commands::sync::sync_backend,
            commands::sync::remove_sync_backend,
            // Window Chrome & Snap Layouts
            commands::window::set_window_theme,
            commands::window::set_window_fullscreen_chrome,
            commands::window::set_maximize_button_rect,
            commands::window::window_minimize,
            commands::window::window_toggle_maximize,
            commands::window::window_close,
            commands::window::window_is_maximized,
            commands::window::window_start_resize,
            // M3 Native Windows Shelf, OLE Drag-Out, Capture, Clipboard, Hotkeys, Autostart & OCR
            commands::native::start_outbound_drag,
            commands::native::set_shelf_hit_rect,
            commands::native::toggle_shelf,
            commands::native::show_shelf,
            commands::native::hide_shelf,
            commands::native::set_shelf_pinned,
            commands::native::start_region_capture,
            commands::native::get_capture_session,
            commands::native::commit_region_capture,
            commands::native::cancel_region_capture,
            commands::native::collect_clipboard_now,
            commands::native::get_clipboard_preview,
            commands::native::get_desktop_integration_status,
            commands::native::set_autostart_enabled,
            commands::native::update_hotkeys,
            commands::native::get_ocr_diagnostics,
            commands::native::run_asset_ocr,
            commands::native::focus_main_window,
            commands::native::open_main_window,
            commands::native::set_minimal_mode,
            commands::native::open_asset_in_main_window,
            commands::native::pending_main_actions,
            commands::native::copy_assets_to_clipboard,
            commands::native::get_original_download_batches,
            commands::native::cancel_original_download_batch,
            commands::native::retry_original_download_batch,
            commands::native::dismiss_original_download_batch,
            commands::native::take_self_outbound_drop,
            commands::native::get_shelf_settings,
            commands::native::save_shelf_settings,
            commands::native::set_shelf_allow_activate,
            commands::native::read_clipboard_file_paths,
            commands::native::take_main_drop_modifier_override,
            commands::native::inspect_local_import_sources,
            commands::native::trash_verified_import_sources,
            commands::native::collect_clipboard_with_mode,
            // M4 Moodboard Studio, Curator Harness & Exporters
            commands::moodboard::curate_moodboard,
            commands::moodboard::solve_editorial_layout,
            commands::moodboard::export_board_file,
            commands::moodboard::export_board_image_file,
            commands::moodboard::copy_board_image_to_clipboard,
            commands::moodboard::write_board_fragment_clipboard,
            commands::moodboard::read_board_fragment_clipboard,
            commands::moodboard::export_board_figma_bridge,
            commands::moodboard::export_moodboard_to_pureref,
            // v1.5.0 PureRef Bidirectional Scenes & Link Media / Video Extraction
            commands::assets::import_pureref_scenes,
            commands::assets::export_assets_to_pureref,
            commands::assets::extract_link_media_attachment,
            commands::assets::batch_extract_link_media,
            // v1.5.1 Zero-Download Video Streaming Playback & Frame-to-Cover Selection
            commands::assets::resolve_video_playback_plan,
            commands::assets::update_asset_cover_image,
            commands::assets::capture_webview_region_jpeg,
            commands::assets::upsert_video_clip_annotation,
            commands::assets::delete_video_clip_annotation,
            // Document Studio, Version Stack Management, Multi-Modal Diff & Scheme B 2-Way Merge
            commands::documents::detect_version_stack_candidate,
            commands::documents::manage_version_stack,
            commands::documents::read_structured_document,
            commands::documents::compare_document_versions,
            commands::documents::synthesize_document_version,
            // M5 Hybrid Cloud AI, TypeSafe Jev, External Agent, Migration & Diagnostics
            commands::settings::get_ai_provider_state,
            commands::settings::save_ai_provider_config,
            commands::settings::test_ai_provider_connection,
            commands::settings::reset_ai_usage,
            commands::settings::sign_in_with_chatgpt,
            commands::settings::disconnect_chatgpt_account,
            commands::settings::get_typesafe_state,
            commands::settings::save_typesafe_config,
            commands::settings::test_typesafe_connection,
            commands::settings::enrich_assets,
            commands::settings::run_inbox_smart_triage,
            commands::settings::get_external_agent_state,
            commands::settings::save_external_agent_config,
            commands::settings::mint_external_agent_token,
            commands::settings::toggle_external_agent_token,
            commands::settings::revoke_external_agent_token,
            commands::settings::run_external_agent_self_check,
            commands::settings::rebuild_local_visual_index,
            commands::settings::save_webdav_password,
            commands::settings::run_storage_migration,
            commands::settings::get_system_diagnostics,
            commands::settings::install_gdirect_cli,
            commands::settings::export_figma_plugin_bundle,
            commands::settings::get_extension_bridge_state,
            commands::settings::set_extension_bridge_enabled,
            commands::settings::set_extension_auto_pair,
            commands::settings::regenerate_extension_bridge_token,
            commands::settings::reveal_bundled_browser_extension,
            commands::settings::get_app_preferences,
            commands::settings::set_app_preferences,
            // Native GitHub Releases In-App Updater
            commands::updater::get_update_preferences,
            commands::updater::set_auto_check_updates,
            commands::updater::skip_update_version,
            commands::updater::clear_skipped_update_version,
            commands::updater::check_for_updates,
            commands::updater::download_and_verify_update,
            commands::updater::cancel_update_download,
            commands::updater::install_and_relaunch_update,
            commands::updater::open_update_installer,
            commands::updater::reveal_update_installer,
            // Pinterest Infinite Spatial Browser, Collection Tray & Board Batch Import
            commands::pinterest::pinterest_open_login_window,
            commands::pinterest::pinterest_close_login_window,
            commands::pinterest::pinterest_check_session,
            commands::pinterest::pinterest_sign_out,
            commands::pinterest::pinterest_fetch_feed,
            commands::pinterest::pinterest_fetch_boards,
            commands::pinterest::pinterest_fetch_pin_detail,
            commands::pinterest::pinterest_fetch_similar_pins,
            commands::pinterest::pinterest_existing_imported_pin_ids,
            commands::pinterest::pinterest_import_pins,
            commands::pinterest::pinterest_import_boards,
            commands::pinterest::pinterest_cancel_board_import,
            // High-Resolution Video Resolution Picker, Managed Toolchain & Platform Login
            commands::video::probe_video_download_options,
            commands::video::get_video_download_toolchain_status,
            commands::video::install_video_download_tools,
            commands::video::video_auth_list_accounts,
            commands::video::video_auth_open_login,
            commands::video::video_auth_close_login,
            commands::video::video_auth_check_session,
            commands::video::video_auth_sign_out,
        ])
        .build(tauri::generate_context!());
    let app = built.unwrap_or_else(|error| {
        if let Ok(mut log) = std::fs::OpenOptions::new()
            .create(true)
            .append(true)
            .open(crash_log_path())
        {
            let _ = writeln!(log, "Application startup failed: {error}");
        }
        #[cfg(target_os = "windows")]
        // SAFETY: both strings are static, terminated UTF-16, and no parent HWND is used.
        #[allow(unsafe_code)]
        unsafe {
            use windows::Win32::UI::WindowsAndMessaging::{MessageBoxW, MB_ICONERROR, MB_OK};
            let _ = MessageBoxW(
                None,
                windows_core::w!("无法启动 Charkle，请检查 WebView2 运行环境后重试。"),
                windows_core::w!("Charkle"),
                MB_ICONERROR | MB_OK,
            );
        }
        std::process::exit(1);
    });
    app.run(|app_handle, event| match event {
        tauri::RunEvent::ExitRequested { api, .. } => {
            if let Some(state) = app_handle.try_state::<AppState>() {
                if state
                    .shelf_minimal_mode
                    .load(std::sync::atomic::Ordering::SeqCst)
                    && !state
                        .explicit_quit
                        .load(std::sync::atomic::Ordering::SeqCst)
                {
                    api.prevent_exit();
                }
            }
        }
        tauri::RunEvent::Exit => {
            if let Some(state) = app_handle.try_state::<AppState>() {
                if let Ok(mut guard) = state.originals_watcher.lock() {
                    if let Some(mut handle) = guard.take() {
                        handle.stop();
                    }
                }
                state.engine.stop_auto_sync();
                state.pinterest.destroy_all_windows();
                state.video_auth.destroy_all_windows();
                let bridge = Arc::clone(&state.extension_bridge);
                tauri::async_runtime::block_on(async move {
                    let _ = bridge.stop().await;
                });
            }
        }
        _ => {}
    });
}

fn bootstrap_app_runtime(
    app: &tauri::AppHandle,
    data_dir: PathBuf,
) -> Result<(), Box<startup::StartupFailure>> {
    std::fs::create_dir_all(&data_dir).map_err(|e| startup::failure(&data_dir, "dataDir", e))?;
    tracing::info!("Opening Charkle library at {}", data_dir.display());

    let db = Arc::new(
        LibraryDatabase::open(&data_dir.join("Library.sqlite3"))
            .map_err(|e| startup::failure(&data_dir, "database", e))?,
    );
    let shell_thumbs = Arc::new(WinShellThumbnailProvider::new());
    let web_snapshotter = Arc::new(TauriWebViewSnapshotter::new(app.clone()));
    let media = MediaPipeline::with_shell_thumbnail_provider(&data_dir, shell_thumbs)
        .map_err(|e| startup::failure(&data_dir, "mediaPipeline", e))?
        .with_web_snapshotter(web_snapshotter)
        .with_linked_original_resolver(Arc::new(linked_originals::NativeResolver))
        .with_legacy_document_provider(Arc::new(Win32IFilterDocumentProvider::new()))
        .with_sibling_trash_provider(Arc::new(WinSiblingTrashProvider));
    let vault = Arc::new(WinCredentialVault::new());
    let ocr = Arc::new(WinRtOcrProvider::new());
    let mount_inspector = Arc::new(WinVolumeMountInspector::new());

    let engine = Arc::new(LiveCharkleEngine::new(
        db,
        media,
        vault,
        ocr,
        mount_inspector,
        None,
    ));

    let hotkey_cfg = HotkeyConfig::load(&data_dir);
    let shelf_cfg = ShelfSettings::load(&data_dir);
    let app_preferences = Arc::new(Mutex::new(AppPreferences::load(&data_dir)));
    let last_main_drop_modifiers = Arc::new(Mutex::new(None));
    let originals_watcher = Arc::new(Mutex::new(None));
    let shelf_enabled = Arc::new(AtomicBool::new(shelf_cfg.enabled));
    let shelf_hover_trigger = Arc::new(AtomicBool::new(shelf_cfg.hover_trigger_enabled));
    let shelf_dock_edge = Arc::new(AtomicU8::new(
        ShelfDockEdge::from_str_lossy(&shelf_cfg.dock_edge).to_u8(),
    ));
    let shelf_expanded = Arc::new(AtomicBool::new(false));
    let shelf_pinned = Arc::new(AtomicBool::new(false));
    let shelf_drag_hovering = Arc::new(AtomicBool::new(false));
    let shelf_busy = Arc::new(AtomicBool::new(false));
    let shelf_busy_count = Arc::new(AtomicUsize::new(0));
    let shelf_hold_until_ms = Arc::new(AtomicU64::new(0));
    let shelf_hwnd = Arc::new(AtomicIsize::new(0));
    let shelf_anim_gen = Arc::new(AtomicU64::new(0));
    let shelf_minimal_mode = Arc::new(AtomicBool::new(false));
    let explicit_quit = Arc::new(AtomicBool::new(false));
    let latest_clipboard = Arc::new(Mutex::new(read_initial_clipboard_preview()));
    let clipboard_coordinator = Arc::new(original_downloads::ClipboardCoordinator::new());
    let outbound_drag_active = Arc::new(AtomicBool::new(false));
    let outbound_drag_dropped_in_app = Arc::new(AtomicBool::new(false));
    let outbound_drag_asset_ids = Arc::new(Mutex::new(Vec::new()));
    let last_self_outbound_drop = Arc::new(Mutex::new(None));

    let app_for_dl_batches = app.clone();
    let app_for_dl_summary = app.clone();
    let app_for_dl_bg = app.clone();
    let app_for_dl_vis = app.clone();
    let original_downloads = original_downloads::OriginalDownloadCenter::new(
        Arc::clone(&engine),
        original_downloads::DownloadCenterCallbacks {
            on_batches: Arc::new(move |batches| {
                let _ = app_for_dl_batches.emit("original-download:state", batches);
            }),
            on_summary: Arc::new(move |summary| {
                let _ = app_for_dl_summary.emit("original-download:summary", summary);
            }),
            on_background_status: Arc::new(move |status| {
                let _ =
                    app_for_dl_bg.emit_to("shelf", "original-download:background-status", status);
            }),
            is_main_window_hidden: Arc::new(move || {
                app_for_dl_vis
                    .get_webview_window("main")
                    .map(|w| !w.is_visible().unwrap_or(false) || w.is_minimized().unwrap_or(false))
                    .unwrap_or(true)
            }),
        },
    );

    // Live Win32 clipboard format listener (`AddClipboardFormatListener`)
    let app_for_clip = app.clone();
    let clip_slot = Arc::clone(&latest_clipboard);
    let clip_coord_for_listener = Arc::clone(&clipboard_coordinator);
    let clipboard_listener = start_clipboard_listener_with_sequence(
        move |preview| {
            if let Ok(mut guard) = clip_slot.lock() {
                *guard = Some(preview.clone());
            }
            let _ = app_for_clip.emit("clipboard:changed", preview);
        },
        move |seq| {
            clip_coord_for_listener.on_clipboard_sequence_changed(seq);
        },
    );

    // Top-edge predictive drag & hover detector + auto-collapse + Task View/Fullscreen yield + Drop Catcher sync
    let app_for_edge_open = app.clone();
    let app_for_edge_close = app.clone();
    let app_for_edge_yield = app.clone();
    let app_for_catcher = app.clone();
    let shelf_hwnd_for_catcher = Arc::clone(&shelf_hwnd);
    let top_edge_monitor = start_top_edge_monitor_with_trigger(
        ShelfMonitorConfig {
            enabled: Arc::clone(&shelf_enabled),
            hover_trigger_enabled: Arc::clone(&shelf_hover_trigger),
            dock_edge: Arc::clone(&shelf_dock_edge),
            shelf_expanded: Arc::clone(&shelf_expanded),
            shelf_pinned: Arc::clone(&shelf_pinned),
            shelf_drag_hovering: Arc::clone(&shelf_drag_hovering),
            shelf_busy: Arc::clone(&shelf_busy),
            shelf_hold_until_ms: Arc::clone(&shelf_hold_until_ms),
            shelf_hwnd: Arc::clone(&shelf_hwnd),
        },
        move |trigger| {
            let handle = app_for_edge_open.clone();
            tauri::async_runtime::spawn(async move {
                if let Err(err) =
                    show_shelf_window_async_with_trigger(&handle, false, trigger).await
                {
                    tracing::warn!(%err, "Top-edge monitor failed to open Drop Shelf");
                }
            });
        },
        move || {
            let handle = app_for_edge_close.clone();
            let _ = app_for_edge_close.run_on_main_thread(move || {
                hide_shelf_window(&handle);
            });
        },
        move || {
            let handle = app_for_edge_yield.clone();
            let _ = app_for_edge_yield.run_on_main_thread(move || {
                hide_shelf_window_immediate(&handle);
            });
        },
        move |rect| {
            let raw = shelf_hwnd_for_catcher.load(std::sync::atomic::Ordering::SeqCst);
            if raw != 0 {
                let _ = app_for_catcher.run_on_main_thread(move || {
                    sync_shelf_drop_catcher(raw, rect);
                });
            }
        },
    );

    let usage_store = Arc::new(CloudAIUsageStore::open(&data_dir));
    let engine_for_wake = Arc::clone(&engine);
    let app_for_wake = app.clone();
    let wake_listener = start_library_wake_listener(data_dir.clone(), move || {
        engine_for_wake.notify_external_change();
        let _ = app_for_wake.emit("board:updated", "external-cli");
    });

    // Local Browser Extension Bridge (`127.0.0.1:41937..=41946`) with ~450ms debounced
    // live UI refresh (`extension:imported` + `library:changed`).
    #[derive(Clone, serde::Serialize)]
    #[serde(rename_all = "camelCase")]
    struct ExtensionImportedEvent {
        count: usize,
        target_folder_id: Option<String>,
        target_board_id: Option<String>,
    }
    let app_for_ext = app.clone();
    let extension_bridge = Arc::new(LocalExtensionBridgeServer::new(
        Arc::clone(&engine),
        data_dir.clone(),
        Some(Arc::new(move |mutation| {
            if mutation.imported_count > 0 {
                let _ = app_for_ext.emit(
                    "extension:imported",
                    ExtensionImportedEvent {
                        count: mutation.imported_count,
                        target_folder_id: mutation
                            .target_folder_id
                            .map(|id| format_swift_uuid(&id)),
                        target_board_id: mutation.target_board_id.map(|id| format_swift_uuid(&id)),
                    },
                );
            }
            let _ = app_for_ext.emit("library:changed", ());
        })),
    ));

    let bridge_for_boot = Arc::clone(&extension_bridge);
    tauri::async_runtime::spawn(async move {
        if let Err(err) = bridge_for_boot.sync_mcp_network_binding().await {
            tracing::warn!(%err, "Failed to start local extension / HTTP MCP bridge");
        }
    });

    // Idempotent startup background upgrade for legacy non-900x1440 Xiaohongshu covers.
    let engine_for_xhs = Arc::clone(&engine);
    tauri::async_runtime::spawn(async move {
        let upgraded = engine_for_xhs
            .upgrade_legacy_xiaohongshu_covers_if_needed()
            .await;
        if !upgraded.is_empty() {
            tracing::info!(
                count = upgraded.len(),
                "Upgraded legacy Xiaohongshu covers to native 900x1440 cards"
            );
        }
    });

    let updater = Arc::new(UpdaterRuntimeState::load(&data_dir));
    let pinterest = Arc::new(pinterest_bridge::PinterestSessionBridge::new(
        app.clone(),
        data_dir.clone(),
    ));
    let video_auth = Arc::new(video_auth_bridge::VideoPlatformAuthBridge::new(
        app.clone(),
        data_dir.clone(),
        engine.video_auth_store(),
    ));
    let pinterest_board_import_cancel = Arc::new(AtomicBool::new(false));

    let engine_for_auto_sync = Arc::clone(&engine);
    let minimal_mode_for_sync = Arc::clone(&shelf_minimal_mode);
    let engine_for_originals = Arc::clone(&engine);
    let data_dir_for_originals = data_dir.clone();
    let originals_watcher_slot = Arc::clone(&originals_watcher);

    app.manage(AppState {
        engine: Arc::clone(&engine),
        original_downloads,
        clipboard_coordinator,
        outbound_drag_active,
        outbound_drag_dropped_in_app,
        outbound_drag_asset_ids,
        last_self_outbound_drop,
        main_window_actions: Mutex::default(),
        extension_bridge,
        updater,
        pinterest,
        video_auth,
        video_tools_install_lock: Arc::new(tokio::sync::Mutex::new(())),
        pinterest_board_import_cancel,
        data_dir,
        usage_store,
        capture_frames: Arc::new(CaptureFrameStore::default()),
        hotkeys: Arc::new(Mutex::new(hotkey_cfg.clone())),
        shelf_settings: Arc::new(Mutex::new(shelf_cfg)),
        app_preferences,
        last_main_drop_modifiers,
        originals_watcher,
        opened_links: Mutex::default(),
        shelf_enabled,
        shelf_hover_trigger,
        shelf_dock_edge,
        shelf_expanded,
        shelf_pinned,
        shelf_drag_hovering,
        shelf_busy,
        shelf_busy_count,
        shelf_hold_until_ms,
        shelf_hwnd,
        shelf_anim_gen,
        shelf_minimal_mode,
        explicit_quit,
        moodboard_dirty: AtomicBool::new(false),
        leave_check: Mutex::default(),
        latest_clipboard,
        _clipboard_listener: Some(clipboard_listener),
        _top_edge_monitor: Some(top_edge_monitor),
        _wake_listener: Some(wake_listener),
    });

    #[cfg(target_os = "windows")]
    if let Some(win) = app.get_webview_window("main") {
        crate::original_media_win::install(&win);
    }
    events::spawn_event_bridge(app.clone(), Arc::clone(&engine));

    // Canonical startup sequence: heal split version stacks -> drain pending sync content
    // conflicts -> migrate legacy flat Originals -> start debounced external-edit watcher.
    tauri::async_runtime::spawn(async move {
        let (migrated, conflicts) = engine_for_originals
            .initialize_readable_originals_and_conflicts()
            .await;
        if migrated > 0 || !conflicts.is_empty() {
            tracing::info!(
                migrated,
                conflicts = conflicts.len(),
                "Initialized readable Originals layout and pending content conflicts"
            );
        }
        let originals_dir = engine_for_originals.media().originals.clone();
        let engine_for_refresh = Arc::clone(&engine_for_originals);
        let watcher_handle = start_originals_edit_watcher(
            data_dir_for_originals,
            originals_dir,
            DEFAULT_DEBOUNCE_WINDOW,
            Arc::new(move |asset_id| {
                let eng = Arc::clone(&engine_for_refresh);
                Box::pin(async move {
                    if let Err(err) = eng.refresh_original_after_external_edit(asset_id).await {
                        tracing::warn!(
                            %asset_id,
                            %err,
                            "External original edit refresh failed"
                        );
                    }
                })
            }),
        );
        if let Ok(mut guard) = originals_watcher_slot.lock() {
            *guard = Some(watcher_handle);
        }
    });

    // Start periodic background auto-sync loop (inside Tauri's Tokio runtime) and
    // run a non-intrusive 2.5s post-launch quiet sync matching macOS startup behavior.
    tauri::async_runtime::spawn(async move {
        engine_for_auto_sync.refresh_auto_sync();
        tokio::time::sleep(std::time::Duration::from_millis(2500)).await;
        if minimal_mode_for_sync.load(std::sync::atomic::Ordering::SeqCst) {
            return;
        }
        let _ = engine_for_auto_sync.sync_quietly_if_ready(true).await;
    });

    // Pre-warm hidden transparent Top-Edge Drop Shelf window
    if let Err(err) = ensure_shelf_window(app) {
        tracing::warn!(%err, "Failed to pre-warm Drop Shelf window");
    }

    // System Tray icon & quick menu
    if let Err(err) = setup_system_tray(app) {
        tracing::warn!(%err, "Failed to initialize system tray");
    }

    // Global shortcuts (Alt+Shift+A/S/V)
    if let Err(err) = register_configured_hotkeys(app, &hotkey_cfg) {
        tracing::warn!(%err, "Failed to register global hotkeys");
    }

    // Deep link runtime handler (`charkle://`)
    let app_for_link = app.clone();
    app.deep_link().on_open_url(move |event| {
        for url in event.urls() {
            handle_deep_link_url(&app_for_link, url.as_str());
        }
    });

    // Handle any `charkle://` URL passed at cold start
    for arg in std::env::args().skip(1) {
        if arg.starts_with("charkle://") {
            handle_deep_link_url(app, &arg);
        }
    }

    Ok(())
}
