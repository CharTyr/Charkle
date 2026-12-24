//! Recovery has no engine and runs no library services.
use serde::Serialize;
use std::{
    path::{Path, PathBuf},
    sync::Mutex,
};
use tauri::{AppHandle, Manager, State};

#[derive(Clone, Debug, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct StartupFailure {
    stage: &'static str,
    reason_code: &'static str,
    title: &'static str,
    summary: &'static str,
    technical_detail: String,
    library_dir: String,
    database_path: String,
}

pub fn failure(
    dir: &Path,
    stage: &'static str,
    err: impl std::fmt::Display,
) -> Box<StartupFailure> {
    // CoreError::Database preserves SQLite's text but discards its numeric code.
    let technical_detail = err.to_string();
    let message = technical_detail.to_lowercase();
    let contains = |keys: &[&str]| keys.iter().any(|key| message.contains(key));
    let (reason_code, summary) = if contains(&["requires a newer version", "schema too new"]) {
        (
            "schemaTooNew",
            "这个素材库由较新版本创建。请更新 Charkle 后重试。",
        )
    } else if contains(&["not a database", "malformed", "corrupt"]) {
        (
            "corrupted",
            "素材库文件可能已损坏。请先备份原文件，再检查可用的备份。",
        )
    } else if contains(&[
        "read-only",
        "readonly",
        "permission denied",
        "access is denied",
        "os error 5)",
    ]) {
        (
            "readOnly",
            "无法写入素材库。请检查文件夹和文件的读写权限后重试。",
        )
    } else if contains(&["locked", "busy", "os error 32)", "os error 33)"]) {
        ("locked", "素材库正被占用。请关闭正在使用它的程序后重试。")
    } else if contains(&["disk is full", "no space", "os error 112)"]) {
        ("diskFull", "磁盘空间不足。请腾出一些空间后重试。")
    } else if stage != "database" || contains(&["unable to open", "i/o", "os error"]) {
        (
            "ioError",
            "无法访问素材库目录或文件。请检查磁盘、文件夹和访问权限后重试。",
        )
    } else {
        ("unknown", "读取素材库时遇到问题。请检查素材库文件后重试。")
    };
    Box::new(StartupFailure {
        stage,
        reason_code,
        title: "无法打开素材库",
        summary,
        technical_detail,
        library_dir: dir.display().to_string(),
        database_path: dir.join("Library.sqlite3").display().to_string(),
    })
}
#[derive(Clone, Serialize)]
#[serde(tag = "mode", rename_all = "camelCase")]
pub enum StartupMode {
    Ready,
    Recovery { failure: Box<StartupFailure> },
}

pub struct StartupState {
    dir: PathBuf,
    mode: Mutex<Option<StartupMode>>,
    retry_lock: Mutex<()>,
}
impl StartupState {
    pub fn new(dir: PathBuf) -> Self {
        Self {
            dir,
            mode: Mutex::new(None),
            retry_lock: Mutex::default(),
        }
    }
    fn open_with(&self, start: impl FnOnce() -> Result<(), Box<StartupFailure>>) -> StartupMode {
        let _lock = self.retry_lock.lock().unwrap_or_else(|e| e.into_inner());
        if matches!(self.current(), Some(StartupMode::Ready)) {
            return StartupMode::Ready;
        }
        let mode = match start() {
            Ok(()) => StartupMode::Ready,
            Err(failure) => StartupMode::Recovery { failure },
        };
        *self.mode.lock().unwrap_or_else(|e| e.into_inner()) = Some(mode.clone());
        mode
    }
    fn current(&self) -> Option<StartupMode> {
        self.mode.lock().unwrap_or_else(|e| e.into_inner()).clone()
    }
    pub fn open(&self, app: &AppHandle) -> StartupMode {
        self.open_with(|| crate::bootstrap_app_runtime(app, self.dir.clone()))
    }
}
#[tauri::command]
pub fn get_startup_state(state: State<'_, StartupState>) -> Result<StartupMode, String> {
    state.current().ok_or_else(|| "正在打开素材库".to_owned())
}
#[tauri::command]
pub async fn retry_open_library(app: AppHandle) -> Result<StartupMode, String> {
    tauri::async_runtime::spawn_blocking(move || app.state::<StartupState>().open(&app))
        .await
        .map_err(|e| e.to_string())
}
#[tauri::command]
pub fn quit_from_recovery(app: AppHandle, state: State<'_, StartupState>) {
    if matches!(state.current(), Some(StartupMode::Recovery { .. }))
        && app.try_state::<crate::AppState>().is_none()
    {
        app.exit(0);
    }
}
#[tauri::command]
pub fn open_library_location(state: State<'_, StartupState>) -> Result<(), String> {
    #[cfg(target_os = "windows")]
    {
        use crate::commands::media::{spawn_explorer_select, strip_windows_verbatim_prefix};
        let db = state.dir.join("Library.sqlite3");
        if db.is_file() {
            return spawn_explorer_select(&db).map_err(|e| e.to_string());
        }
        let dir = state
            .dir
            .ancestors()
            .find(|dir| dir.is_dir())
            .ok_or("未找到可打开的文件夹")?;
        std::process::Command::new("explorer.exe")
            .arg(strip_windows_verbatim_prefix(dir))
            .spawn()
            .map(|_| ())
            .map_err(|e| e.to_string())
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = state;
        Err("此操作需要 Windows".into())
    }
}
#[cfg(test)]
mod tests {
    use super::*;
    #[test]
    fn failed_open_can_recover_without_starting_twice() {
        let temp = tempfile::tempdir().unwrap();
        let dir = temp.path().join("library");
        let state = StartupState::new(dir.clone());
        std::fs::write(&dir, "occupied").unwrap();
        let attempt = || std::fs::create_dir_all(&dir).map_err(|err| failure(&dir, "dataDir", err));
        assert!(matches!(
            state.open_with(attempt),
            StartupMode::Recovery { .. }
        ));
        std::fs::remove_file(&dir).unwrap();
        assert!(matches!(state.open_with(attempt), StartupMode::Ready));
        state.open_with(|| panic!("runtime already started"));
    }
    #[test]
    fn corrupt_library_is_reported_and_preserved() {
        let temp = tempfile::tempdir().unwrap();
        let db = temp.path().join("Library.sqlite3");
        let content = b"invalid sqlite data";
        std::fs::write(&db, content).unwrap();
        let error = charkle_core::db::LibraryDatabase::open(&db).err().unwrap();
        assert_eq!(
            failure(temp.path(), "database", error).reason_code,
            "corrupted"
        );
        assert_eq!(std::fs::read(db).unwrap(), content);
    }
}
