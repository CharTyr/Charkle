//! Typed Tauri v2 IPC commands for native GitHub Releases update checking,
//! streaming HTTPS download with SHA-256 + PE verification, and direct NSIS
//! passive upgrade + auto-relaunch (`/P /UPDATE /R /WAITPID=<pid>`).

use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use charkle_core::updater::{
    compute_file_sha256, now_epoch_ms, AppReleaseUpdate, AppUpdateCheckPolicy,
    GitHubReleaseUpdater, UpdateCheckOutcome, UpdatePreferences, UpdaterError,
    VerifiedUpdateInstaller, DEFAULT_GITHUB_OWNER, DEFAULT_GITHUB_REPO,
};
use charkle_platform_win::normalize_local_executable_path;
use serde::Serialize;
use tauri::{AppHandle, Emitter, State};

use super::{AppState, IpcError, IpcResult};

pub const CURRENT_APP_VERSION: &str = env!("CARGO_PKG_VERSION");

/// Session-scoped runtime state for the native updater stored in `AppState`.
pub struct UpdaterRuntimeState {
    pub preferences: Mutex<UpdatePreferences>,
    pub cancel_flag: Mutex<Option<Arc<AtomicBool>>>,
    /// Verified `(canonical_installer_path, expected_sha256_hex)` stored after download.
    pub staged_installer: Mutex<Option<(PathBuf, String)>>,
    /// Prevents concurrent duplicate installer launches during shutdown handoff.
    pub launch_in_progress: AtomicBool,
}

impl UpdaterRuntimeState {
    pub fn load(data_dir: &Path) -> Self {
        Self {
            preferences: Mutex::new(UpdatePreferences::load(data_dir)),
            cancel_flag: Mutex::new(None),
            staged_installer: Mutex::new(None),
            launch_in_progress: AtomicBool::new(false),
        }
    }

    fn snapshot_preferences(&self) -> UpdatePreferences {
        self.preferences
            .lock()
            .map(|g| g.clone())
            .unwrap_or_default()
    }

    fn update_preferences(
        &self,
        data_dir: &Path,
        mutate: impl FnOnce(&mut UpdatePreferences),
    ) -> IpcResult<UpdatePreferences> {
        let updated = {
            let mut guard = self.preferences.lock().map_err(|_| IpcError {
                code: "INTERNAL_ERROR",
                message: "更新配置状态锁定失败。".to_string(),
            })?;
            mutate(&mut guard);
            guard.clone()
        };
        updated.save(data_dir).map_err(map_updater_error)?;
        Ok(updated)
    }

    fn validate_staged_installer(&self, raw_path: &str) -> IpcResult<PathBuf> {
        let (staged, expected_sha256) = self
            .staged_installer
            .lock()
            .ok()
            .and_then(|g| g.clone())
            .ok_or_else(|| IpcError {
            code: "INVALID_OPERATION",
            message: "未找到已校验的更新安装包，请重新下载更新。".to_string(),
        })?;

        let requested = PathBuf::from(raw_path.trim());
        let canon_staged = std::fs::canonicalize(&staged).map_err(|_| IpcError {
            code: "NOT_FOUND",
            message: "已下载的更新安装包不存在或已被清理，请重新下载。".to_string(),
        })?;
        let canon_requested = std::fs::canonicalize(&requested).map_err(|_| IpcError {
            code: "NOT_FOUND",
            message: "指定的更新安装包不存在。".to_string(),
        })?;

        if canon_staged != canon_requested {
            return Err(IpcError {
                code: "INVALID_OPERATION",
                message: "已拒绝运行非当前会话校验通过的安装包路径。".to_string(),
            });
        }
        if !canon_staged
            .extension()
            .and_then(|e| e.to_str())
            .map(|ext| ext.eq_ignore_ascii_case("exe"))
            .unwrap_or(false)
        {
            return Err(IpcError {
                code: "INVALID_OPERATION",
                message: "仅允许启动 .exe 更新安装程序。".to_string(),
            });
        }

        // Re-verify SHA-256 right before launch to mitigate TOCTOU tampering in %TEMP%.
        let actual_sha256 = compute_file_sha256(&canon_staged).map_err(map_updater_error)?;
        if !actual_sha256.eq_ignore_ascii_case(&expected_sha256) {
            if let Ok(mut slot) = self.staged_installer.lock() {
                *slot = None;
            }
            return Err(IpcError {
                code: "CHECKSUM_MISMATCH",
                message: "更新安装包在启动前校验不一致，可能已被修改，请重新下载。".to_string(),
            });
        }

        // Strip Windows `\\?\` extended-length verbatim prefixes returned by `std::fs::canonicalize`
        // (and reject UNC shares) so Win32 process/shell launchers and NSIS `$EXEDIR` always receive
        // a clean standard drive path.
        normalize_local_executable_path(&canon_staged).map_err(|message| IpcError {
            code: "INVALID_OPERATION",
            message,
        })
    }
}

/// Builds NSIS passive in-place upgrade + auto-relaunch arguments:
/// - `/P`: passive progress UI (auto-closes on completion)
/// - `/UPDATE`: in-place update without uninstall prompt or WebView2 reinstall
/// - `/R`: relaunch `$INSTDIR\charkle-desktop.exe` on `.onInstSuccess`
/// - `/WAITPID=<pid>`: allows `NSIS_HOOK_PREINSTALL` to wait cleanly for this process to exit
#[cfg_attr(not(target_os = "windows"), allow(dead_code))]
pub(crate) fn build_nsis_passive_upgrade_args(wait_pid: u32) -> Vec<String> {
    let mut args = vec!["/P".to_string(), "/UPDATE".to_string(), "/R".to_string()];
    if wait_pid > 0 {
        args.push(format!("/WAITPID={wait_pid}"));
    }
    args
}

struct LaunchInProgressGuard<'a> {
    flag: &'a AtomicBool,
    committed: bool,
}

impl<'a> LaunchInProgressGuard<'a> {
    fn acquire(flag: &'a AtomicBool) -> Option<Self> {
        if flag.swap(true, Ordering::SeqCst) {
            None
        } else {
            Some(Self {
                flag,
                committed: false,
            })
        }
    }

    fn commit(&mut self) {
        self.committed = true;
    }
}

impl Drop for LaunchInProgressGuard<'_> {
    fn drop(&mut self) {
        if !self.committed {
            self.flag.store(false, Ordering::SeqCst);
        }
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdatePreferencesDto {
    pub current_version: String,
    pub auto_check_updates: bool,
    pub last_update_check_at_ms: Option<i64>,
    pub skipped_version: Option<String>,
    pub releases_page_url: String,
}

impl UpdatePreferencesDto {
    fn from_prefs(prefs: UpdatePreferences) -> Self {
        Self {
            current_version: CURRENT_APP_VERSION.to_string(),
            auto_check_updates: prefs.auto_check_updates,
            last_update_check_at_ms: prefs.last_update_check_at_ms,
            skipped_version: prefs.skipped_version,
            releases_page_url: format!(
                "https://github.com/{DEFAULT_GITHUB_OWNER}/{DEFAULT_GITHUB_REPO}/releases"
            ),
        }
    }
}

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct UpdateCheckResponseDto {
    pub current_version: String,
    pub outcome: UpdateCheckOutcome,
    pub checked_at_ms: i64,
    pub should_notify: bool,
    pub preferences: UpdatePreferencesDto,
}

fn map_updater_error(err: UpdaterError) -> IpcError {
    let code = match &err {
        UpdaterError::RateLimited => "RATE_LIMITED",
        UpdaterError::HttpStatus { .. } | UpdaterError::Network(_) => "NETWORK_ERROR",
        UpdaterError::ChecksumMismatch { .. } => "CHECKSUM_MISMATCH",
        UpdaterError::InsecureDownloadUrl(_) => "INSECURE_URL",
        UpdaterError::InvalidInstallerFile(_) | UpdaterError::InvalidResponse(_) => {
            "INVALID_PAYLOAD"
        }
        UpdaterError::Cancelled => "CANCELLED",
        UpdaterError::InvalidVersion(_) => "INVALID_VERSION",
        UpdaterError::Io(_) => "IO_ERROR",
    };
    IpcError {
        code,
        message: err.to_string(),
    }
}

#[tauri::command]
pub fn get_update_preferences(state: State<'_, AppState>) -> IpcResult<UpdatePreferencesDto> {
    Ok(UpdatePreferencesDto::from_prefs(
        state.updater.snapshot_preferences(),
    ))
}

#[tauri::command]
pub fn set_auto_check_updates(
    state: State<'_, AppState>,
    enabled: bool,
) -> IpcResult<UpdatePreferencesDto> {
    let updated = state.updater.update_preferences(&state.data_dir, |prefs| {
        prefs.auto_check_updates = enabled;
    })?;
    Ok(UpdatePreferencesDto::from_prefs(updated))
}

#[tauri::command]
pub fn skip_update_version(
    state: State<'_, AppState>,
    version: String,
) -> IpcResult<UpdatePreferencesDto> {
    let trimmed = version.trim().to_string();
    let updated = state.updater.update_preferences(&state.data_dir, |prefs| {
        prefs.skipped_version = if trimmed.is_empty() {
            None
        } else {
            Some(trimmed)
        };
    })?;
    Ok(UpdatePreferencesDto::from_prefs(updated))
}

#[tauri::command]
pub fn clear_skipped_update_version(state: State<'_, AppState>) -> IpcResult<UpdatePreferencesDto> {
    let updated = state.updater.update_preferences(&state.data_dir, |prefs| {
        prefs.skipped_version = None;
    })?;
    Ok(UpdatePreferencesDto::from_prefs(updated))
}

#[tauri::command]
pub async fn check_for_updates(
    state: State<'_, AppState>,
    manual: Option<bool>,
) -> IpcResult<UpdateCheckResponseDto> {
    let is_manual = manual.unwrap_or(true);
    let updater = GitHubReleaseUpdater::new().map_err(map_updater_error)?;
    let outcome = updater
        .check_for_latest_release(CURRENT_APP_VERSION)
        .await
        .map_err(map_updater_error)?;

    let checked_at_ms = now_epoch_ms();
    let updated_prefs = state.updater.update_preferences(&state.data_dir, |prefs| {
        prefs.last_update_check_at_ms = Some(checked_at_ms);
    })?;

    let policy = AppUpdateCheckPolicy::default();
    let should_notify = match &outcome {
        UpdateCheckOutcome::UpdateAvailable { update } => policy.should_notify_for_update(
            update,
            updated_prefs.skipped_version.as_deref(),
            is_manual,
        ),
        UpdateCheckOutcome::UpToDate { .. } => false,
    };

    Ok(UpdateCheckResponseDto {
        current_version: CURRENT_APP_VERSION.to_string(),
        outcome,
        checked_at_ms,
        should_notify,
        preferences: UpdatePreferencesDto::from_prefs(updated_prefs),
    })
}

#[tauri::command]
pub async fn download_and_verify_update(
    app: AppHandle,
    state: State<'_, AppState>,
    update: AppReleaseUpdate,
) -> IpcResult<VerifiedUpdateInstaller> {
    let cancel_flag = Arc::new(AtomicBool::new(false));
    if let Ok(mut guard) = state.updater.cancel_flag.lock() {
        if let Some(prev) = guard.replace(Arc::clone(&cancel_flag)) {
            prev.store(true, Ordering::SeqCst);
        }
    }

    let updater = GitHubReleaseUpdater::new().map_err(map_updater_error)?;
    let app_for_progress = app.clone();
    let result = updater
        .download_and_verify_installer(
            &update,
            CURRENT_APP_VERSION,
            None,
            &cancel_flag,
            move |progress| {
                let _ = app_for_progress.emit("updater:progress", &progress);
                if progress.fraction >= 1.0 {
                    let _ = app_for_progress.emit("updater:phase", "verifying");
                }
            },
        )
        .await;

    // Clear active cancel handle only if it still points to this download.
    if let Ok(mut guard) = state.updater.cancel_flag.lock() {
        if guard
            .as_ref()
            .map(|existing| Arc::ptr_eq(existing, &cancel_flag))
            .unwrap_or(false)
        {
            *guard = None;
        }
    }

    let verified = result.map_err(map_updater_error)?;
    if let Ok(mut staged) = state.updater.staged_installer.lock() {
        *staged = Some((
            PathBuf::from(&verified.installer_path),
            verified.verified_sha256.clone(),
        ));
    }

    Ok(verified)
}

#[tauri::command]
pub fn cancel_update_download(state: State<'_, AppState>) -> IpcResult<()> {
    if let Ok(guard) = state.updater.cancel_flag.lock() {
        if let Some(flag) = guard.as_ref() {
            flag.store(true, Ordering::SeqCst);
        }
    }
    Ok(())
}

/// Launches the verified NSIS installer directly in passive upgrade + auto-relaunch mode
/// (`/P /UPDATE /R /WAITPID=<pid>`) via native Win32 `CreateProcessW` (with STA `ShellExecuteExW`
/// elevation fallback), then releases locks and exits cleanly only after launch succeeds.
#[tauri::command]
pub async fn install_and_relaunch_update(
    app: AppHandle,
    state: State<'_, AppState>,
    installer_path: String,
) -> IpcResult<()> {
    let mut launch_guard = LaunchInProgressGuard::acquire(&state.updater.launch_in_progress)
        .ok_or_else(|| IpcError {
            code: "INVALID_OPERATION",
            message: "更新安装程序正在启动中，请稍候。".to_string(),
        })?;

    let verified_path = state.updater.validate_staged_installer(&installer_path)?;

    #[cfg(target_os = "windows")]
    {
        let args = build_nsis_passive_upgrade_args(std::process::id());
        tracing::info!(
            path = %verified_path.display(),
            args = ?args,
            "Launching verified Windows NSIS update installer"
        );
        charkle_platform_win::launch_windows_executable(&verified_path, &args).map_err(
            |message| IpcError {
                code: "INSTALL_LAUNCH_FAILED",
                message,
            },
        )?;
    }

    #[cfg(not(target_os = "windows"))]
    {
        let _ = verified_path;
    }

    // Commit guard and tear down live background services ONLY after the installer process has
    // actually started. If launch failed above, the app remains intact and transitions to the
    // `manualInstallRequired` fallback state with an actionable error message.
    launch_guard.commit();
    drop(launch_guard);
    state.explicit_quit.store(true, Ordering::SeqCst);
    if let Ok(mut guard) = state.originals_watcher.lock() {
        if let Some(mut handle) = guard.take() {
            handle.stop();
        }
    }
    state.engine.stop_auto_sync();
    state.pinterest.destroy_all_windows();
    state.video_auth.destroy_all_windows();
    let _ = state.extension_bridge.stop().await;

    let app_to_exit = app.clone();
    tauri::async_runtime::spawn(async move {
        tokio::time::sleep(Duration::from_millis(80)).await;
        app_to_exit.exit(0);
    });

    Ok(())
}

/// Opens the verified NSIS installer interactively without forcing app shutdown (fallback path).
#[tauri::command]
pub fn open_update_installer(state: State<'_, AppState>, installer_path: String) -> IpcResult<()> {
    let verified_path = state.updater.validate_staged_installer(&installer_path)?;

    #[cfg(target_os = "windows")]
    {
        charkle_platform_win::launch_windows_executable(&verified_path, &[]).map_err(
            |message| IpcError {
                code: "IO_ERROR",
                message,
            },
        )?;
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = verified_path;
    }

    Ok(())
}

/// Reveals the verified installer in Windows File Explorer (`explorer.exe /select,<path>`).
#[tauri::command]
pub fn reveal_update_installer(
    state: State<'_, AppState>,
    installer_path: String,
) -> IpcResult<()> {
    let verified_path = state.updater.validate_staged_installer(&installer_path)?;

    #[cfg(target_os = "windows")]
    {
        super::media::spawn_explorer_select(&verified_path).map_err(|e| IpcError {
            code: "IO_ERROR",
            message: format!("无法在资源管理器中显示安装包：{e}"),
        })?;
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = verified_path;
    }

    Ok(())
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn nsis_passive_upgrade_args_include_relaunch_and_wait_pid() {
        assert_eq!(
            build_nsis_passive_upgrade_args(9876),
            vec!["/P", "/UPDATE", "/R", "/WAITPID=9876"]
        );
        assert_eq!(
            build_nsis_passive_upgrade_args(0),
            vec!["/P", "/UPDATE", "/R"]
        );
    }

    #[test]
    fn validate_staged_installer_verifies_sha256_and_strips_verbatim_prefix() {
        let dir = tempfile::tempdir().unwrap();
        let installer = dir.path().join("Charkle_1.7.0_x64-setup.exe");
        std::fs::write(&installer, b"MZfake-nsis-payload").unwrap();
        let expected_sha = compute_file_sha256(&installer).unwrap();

        let runtime = UpdaterRuntimeState::load(dir.path());
        *runtime.staged_installer.lock().unwrap() = Some((installer.clone(), expected_sha));

        let validated = runtime
            .validate_staged_installer(&installer.to_string_lossy())
            .unwrap();
        assert!(
            !validated.to_string_lossy().starts_with(r"\\?\"),
            "validated path must not retain Windows verbatim prefix: {}",
            validated.display()
        );
        assert!(validated.is_file());

        // Reject unrelated file path even if it exists on disk.
        let other = dir.path().join("other.exe");
        std::fs::write(&other, b"MZother").unwrap();
        let err = runtime
            .validate_staged_installer(&other.to_string_lossy())
            .unwrap_err();
        assert_eq!(err.code, "INVALID_OPERATION");

        // Reject tampered installer bytes and clear staged slot.
        std::fs::write(&installer, b"MZtampered-nsis-payload").unwrap();
        let err = runtime
            .validate_staged_installer(&installer.to_string_lossy())
            .unwrap_err();
        assert_eq!(err.code, "CHECKSUM_MISMATCH");
        assert!(runtime.staged_installer.lock().unwrap().is_none());
    }

    #[test]
    fn launch_in_progress_guard_releases_on_error_and_sticks_on_commit() {
        let flag = AtomicBool::new(false);
        {
            let _guard = LaunchInProgressGuard::acquire(&flag).unwrap();
            assert!(LaunchInProgressGuard::acquire(&flag).is_none());
        }
        // Released after drop without commit (launch error path).
        assert!(!flag.load(Ordering::SeqCst));

        {
            let mut guard = LaunchInProgressGuard::acquire(&flag).unwrap();
            guard.commit();
        }
        // Remains locked after committed handoff to shutdown.
        assert!(flag.load(Ordering::SeqCst));
    }
}
