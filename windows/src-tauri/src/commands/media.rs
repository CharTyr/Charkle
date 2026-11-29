use charkle_core::media::document::{DocumentTextFormat, DOCUMENT_PREVIEW_BYTES};
use charkle_core::models::media::{CacheStats, DownloadedVideoCacheItem, ReleaseLocalVideoReport};
use tauri::State;
use url::Url;

use super::{parse_uuid, AppState, IpcError, IpcResult};

#[tauri::command]
pub async fn cache_stats(state: State<'_, AppState>) -> IpcResult<CacheStats> {
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || engine.cache_stats())
        .await
        .map_err(|e| IpcError {
            code: "CACHE_STATS_FAILED",
            message: format!("读取缓存统计失败：{e}"),
        })?
        .map_err(Into::into)
}

#[tauri::command]
pub async fn set_cache_budget_bytes(state: State<'_, AppState>, bytes: i64) -> IpcResult<i64> {
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || engine.set_cache_budget_bytes(bytes))
        .await
        .map_err(|e| IpcError {
            code: "CACHE_BUDGET_FAILED",
            message: format!("更新缓存上限失败：{e}"),
        })?
        .map_err(Into::into)
}

#[tauri::command]
pub async fn evict_cache_now(state: State<'_, AppState>) -> IpcResult<CacheStats> {
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || engine.evict_cache_now())
        .await
        .map_err(|e| IpcError {
            code: "CACHE_EVICT_FAILED",
            message: format!("清理缓存失败：{e}"),
        })?
        .map_err(Into::into)
}

#[tauri::command]
pub async fn list_downloaded_video_cache(
    state: State<'_, AppState>,
) -> IpcResult<Vec<DownloadedVideoCacheItem>> {
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || engine.list_downloaded_video_cache())
        .await
        .map_err(|e| IpcError {
            code: "CACHE_LIST_FAILED",
            message: format!("读取已下载视频缓存失败：{e}"),
        })?
        .map_err(Into::into)
}

#[tauri::command]
pub async fn release_bookmark_local_videos(
    state: State<'_, AppState>,
    asset_ids: Vec<String>,
    allow_pinned: Option<bool>,
) -> IpcResult<ReleaseLocalVideoReport> {
    let mut uuids = Vec::with_capacity(asset_ids.len());
    for raw in asset_ids {
        uuids.push(parse_uuid(&raw)?);
    }
    let allow = allow_pinned.unwrap_or(true);
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || engine.release_bookmark_local_videos(&uuids, allow))
        .await
        .map_err(|e| IpcError {
            code: "VIDEO_RELEASE_FAILED",
            message: format!("释放本地视频空间失败：{e}"),
        })?
        .map_err(Into::into)
}

#[tauri::command]
pub async fn release_all_downloaded_video_cache(
    state: State<'_, AppState>,
    include_pinned: Option<bool>,
) -> IpcResult<ReleaseLocalVideoReport> {
    let include = include_pinned.unwrap_or(false);
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || engine.release_all_downloaded_video_cache(include))
        .await
        .map_err(|e| IpcError {
            code: "VIDEO_RELEASE_ALL_FAILED",
            message: format!("批量释放视频缓存失败：{e}"),
        })?
        .map_err(Into::into)
}

#[tauri::command]
pub async fn read_asset_text_content(
    state: State<'_, AppState>,
    id: String,
) -> IpcResult<Option<String>> {
    let uuid = parse_uuid(&id)?;
    let join_error = |error: tokio::task::JoinError| IpcError {
        code: "DOCUMENT_PREVIEW_FAILED",
        message: format!("读取文档预览失败：{error}"),
    };
    let engine = state.engine.clone();
    let Some(asset) = tokio::task::spawn_blocking(move || engine.fetch_asset(uuid))
        .await
        .map_err(join_error)??
    else {
        return Ok(None);
    };
    let Some(format) = DocumentTextFormat::for_asset(&asset) else {
        return Ok(None);
    };
    let path = state.engine.original_path_or_download(uuid).await?;
    tokio::task::spawn_blocking(move || {
        #[cfg(target_os = "windows")]
        if matches!(format, DocumentTextFormat::WindowsFilter) {
            let path = strip_windows_verbatim_prefix(&path);
            return charkle_platform_win::document_filter::read_legacy_document(
                &path,
                DOCUMENT_PREVIEW_BYTES,
            );
        }
        format.read(&path, DOCUMENT_PREVIEW_BYTES)
    })
    .await
    .map_err(join_error)
}

#[cfg(target_os = "windows")]
pub(crate) fn strip_windows_verbatim_prefix(path: &std::path::Path) -> std::path::PathBuf {
    let s = path.to_string_lossy();
    if let Some(unc) = s.strip_prefix(r"\\?\UNC\") {
        std::path::PathBuf::from(format!(r"\\{unc}"))
    } else if let Some(rest) = s.strip_prefix(r"\\?\") {
        std::path::PathBuf::from(rest)
    } else {
        path.to_path_buf()
    }
}

#[cfg(target_os = "windows")]
pub(crate) fn spawn_explorer_select(path: &std::path::Path) -> Result<(), std::io::Error> {
    use std::os::windows::process::CommandExt;
    let clean = strip_windows_verbatim_prefix(path);
    let clean_str = clean.to_string_lossy().replace('"', "");
    std::process::Command::new("explorer.exe")
        .raw_arg(format!("/select,\"{clean_str}\""))
        .spawn()
        .map(|_| ())
}

/// Reveals the cached original file in Windows File Explorer (`explorer.exe /select,"<path>"`).
#[tauri::command]
pub fn reveal_in_explorer(state: State<'_, AppState>, id: String) -> IpcResult<()> {
    let uuid = parse_uuid(&id)?;
    let asset = state.engine.fetch_asset(uuid)?.ok_or_else(|| IpcError {
        code: "NOT_FOUND",
        message: "Asset not found".to_string(),
    })?;
    let path = state
        .engine
        .cached_original_path(&asset)
        .ok_or_else(|| IpcError {
            code: "NOT_CACHED",
            message: "原文件尚未缓存在本地。".to_string(),
        })?;

    #[cfg(target_os = "windows")]
    {
        let canon = std::fs::canonicalize(&path).unwrap_or(path);
        spawn_explorer_select(&canon).map_err(|e| IpcError {
            code: "IO_ERROR",
            message: format!("无法打开文件资源管理器：{e}"),
        })?;
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = path;
    }
    Ok(())
}

/// Opens an existing local directory directly in Windows File Explorer.
/// Rejects UNC paths, flag-like arguments, control characters, and non-existent paths.
#[tauri::command]
pub fn open_directory_in_explorer(path: String) -> IpcResult<()> {
    let trimmed = path.trim();
    if trimmed.is_empty()
        || trimmed.chars().any(|c| c.is_control())
        || trimmed.starts_with('/')
        || trimmed.starts_with('-')
        || trimmed.starts_with(r"\\")
    {
        return Err(IpcError {
            code: "INVALID_PATH",
            message: "无效的本地目录路径。".to_string(),
        });
    }
    let dir = std::path::PathBuf::from(trimmed);
    let canon = std::fs::canonicalize(&dir).map_err(|_| IpcError {
        code: "NOT_FOUND",
        message: "目标目录不存在或无法访问。".to_string(),
    })?;
    if !canon.is_dir() {
        return Err(IpcError {
            code: "INVALID_PATH",
            message: "目标路径不是有效目录。".to_string(),
        });
    }
    let canon_lossy = canon.to_string_lossy();
    if canon_lossy.starts_with(r"\\?\UNC\")
        || canon_lossy.starts_with(r"\\") && !canon_lossy.starts_with(r"\\?\")
    {
        return Err(IpcError {
            code: "INVALID_PATH",
            message: "不支持直接打开远程网络共享路径。".to_string(),
        });
    }

    #[cfg(target_os = "windows")]
    {
        let clean = strip_windows_verbatim_prefix(&canon);
        std::process::Command::new("explorer.exe")
            .arg(&clean)
            .spawn()
            .map_err(|e| IpcError {
                code: "IO_ERROR",
                message: format!("无法打开文件资源管理器：{e}"),
            })?;
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = canon;
    }
    Ok(())
}

/// Validates and opens an HTTP/HTTPS URL in the system default browser without `cmd.exe`
/// metacharacter truncation (safe for OAuth URLs containing `&` query parameters).
pub(crate) fn open_validated_http_url(url: &str) -> IpcResult<()> {
    let parsed = Url::parse(url.trim()).map_err(|_| IpcError {
        code: "INVALID_URL",
        message: "无效的链接地址。".to_string(),
    })?;
    if !matches!(parsed.scheme(), "http" | "https") {
        return Err(IpcError {
            code: "INVALID_URL",
            message: "仅支持打开 http 或 https 链接。".to_string(),
        });
    }

    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        std::process::Command::new("rundll32.exe")
            .args(["url.dll,FileProtocolHandler", parsed.as_str()])
            .creation_flags(CREATE_NO_WINDOW)
            .spawn()
            .map_err(|e| IpcError {
                code: "IO_ERROR",
                message: format!("无法打开浏览器：{e}"),
            })?;
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = parsed;
    }
    Ok(())
}

const ALLOWED_MS_SETTINGS_URIS: &[&str] = &[
    "ms-settings:colors",
    "ms-settings:personalization-colors",
    "ms-settings:easeofaccess-visualeffects",
    "ms-settings:display",
];

fn match_allowed_ms_settings_uri(url: &str) -> Option<&'static str> {
    let trimmed = url.trim();
    ALLOWED_MS_SETTINGS_URIS
        .iter()
        .copied()
        .find(|candidate| candidate.eq_ignore_ascii_case(trimmed))
}

/// Opens a validated HTTP/HTTPS external URL in the user's default browser, or opens an
/// allowlisted Windows Settings URI (`ms-settings:colors`, etc.) via File Explorer shell launch.
#[tauri::command]
pub fn open_external_url(url: String) -> IpcResult<()> {
    let trimmed = url.trim();
    if let Some(allowed_uri) = match_allowed_ms_settings_uri(trimmed) {
        #[cfg(target_os = "windows")]
        {
            std::process::Command::new("explorer.exe")
                .arg(allowed_uri)
                .spawn()
                .map_err(|e| IpcError {
                    code: "IO_ERROR",
                    message: format!("无法打开系统设置：{e}"),
                })?;
        }
        #[cfg(not(target_os = "windows"))]
        {
            let _ = allowed_uri;
        }
        return Ok(());
    }
    open_validated_http_url(trimmed)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn ms_settings_allowlist_accepts_colors_and_rejects_arbitrary_uris() {
        assert_eq!(
            match_allowed_ms_settings_uri("ms-settings:colors"),
            Some("ms-settings:colors")
        );
        assert_eq!(
            match_allowed_ms_settings_uri("  MS-SETTINGS:COLORS "),
            Some("ms-settings:colors")
        );
        assert_eq!(
            match_allowed_ms_settings_uri("ms-settings:powersleep"),
            None
        );
        assert_eq!(
            match_allowed_ms_settings_uri("file:///C:/Windows/cmd.exe"),
            None
        );
    }
}
