//! Tauri v2 IPC commands for high-resolution video format probing, managed `yt-dlp` + `FFmpeg`
//! installation, and native WebView2 platform login sessions (`Bilibili`, `YouTube`, `Douyin`).

use charkle_core::media::{
    install_video_download_tools_windows, probe_video_download_toolchain, VideoAuthPlatform,
    VideoDownloadProbeResult, VideoDownloadToolchainStatus, VideoPlatformAccountStatus,
    VideoToolsInstallResult,
};
use tauri::{Emitter, State};

use super::{parse_uuid, AppState, IpcResult};

#[tauri::command]
pub async fn probe_video_download_options(
    state: State<'_, AppState>,
    asset_id: String,
    attachment_url: Option<String>,
) -> IpcResult<VideoDownloadProbeResult> {
    let uuid = parse_uuid(&asset_id)?;
    state
        .engine
        .probe_video_download_options(uuid, attachment_url.as_deref())
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub async fn get_video_download_toolchain_status() -> IpcResult<VideoDownloadToolchainStatus> {
    let status = tokio::task::spawn_blocking(probe_video_download_toolchain)
        .await
        .unwrap_or_default();
    Ok(status)
}

#[tauri::command]
pub async fn install_video_download_tools(
    app: tauri::AppHandle,
    state: State<'_, AppState>,
    force_reinstall: Option<bool>,
) -> IpcResult<VideoToolsInstallResult> {
    let _install_guard = state.video_tools_install_lock.lock().await;
    let app_for_progress = app.clone();
    install_video_download_tools_windows(None, force_reinstall.unwrap_or(false), move |progress| {
        let _ = app_for_progress.emit("video-tools:install-progress", &progress);
    })
    .await
    .map_err(Into::into)
}

#[tauri::command]
pub async fn video_auth_list_accounts(
    state: State<'_, AppState>,
) -> IpcResult<Vec<VideoPlatformAccountStatus>> {
    Ok(state.video_auth.list_accounts().await)
}

#[tauri::command]
pub async fn video_auth_open_login(
    state: State<'_, AppState>,
    platform: VideoAuthPlatform,
    clear_existing: Option<bool>,
) -> IpcResult<()> {
    state
        .video_auth
        .open_login_window(platform, clear_existing.unwrap_or(false))
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub async fn video_auth_close_login(state: State<'_, AppState>) -> IpcResult<()> {
    state.video_auth.close_login_window().await;
    Ok(())
}

#[tauri::command]
pub async fn video_auth_check_session(
    state: State<'_, AppState>,
    platform: VideoAuthPlatform,
) -> IpcResult<VideoPlatformAccountStatus> {
    state
        .video_auth
        .check_session(platform)
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub async fn video_auth_sign_out(
    state: State<'_, AppState>,
    platform: VideoAuthPlatform,
) -> IpcResult<VideoPlatformAccountStatus> {
    state
        .video_auth
        .sign_out(platform)
        .await
        .map_err(Into::into)
}
