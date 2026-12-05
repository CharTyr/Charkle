//! Linux platform integration layer for Charkle.
//!
//! Mirrors the module surface of `charkle-platform-win` so `src-tauri` can swap
//! platform backends cleanly via `#[cfg(target_os = "linux")]`.

pub mod capture;
pub mod clipboard;
pub mod document_filter;
pub mod drag_out;
pub mod mount;
pub mod ocr;
pub mod originals_watcher;
pub mod recycle;
pub mod shelf_linux;
pub mod shell_open;
pub mod shell_thumb;
pub mod vault;
pub mod wake;
pub mod windowing;

use serde::{Deserialize, Serialize};
use std::env;
use std::fs;
use thiserror::Error;

#[derive(Debug, Error)]
pub enum PlatformError {
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("Unsupported in current Linux session: {0}")]
    Unsupported(String),
    #[error("Desktop service error: {0}")]
    DesktopService(String),
    #[error("External tool unavailable: {0}")]
    MissingTool(String),
}

pub type PlatformResult<T> = Result<T, PlatformError>;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DisplayServer {
    Wayland,
    X11,
    Unknown,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct LinuxEnvironmentInfo {
    pub display_server: DisplayServer,
    pub desktop_env: String,
    pub distro_id: String,
    pub distro_pretty_name: String,
    pub is_kylin_or_xinchuang: bool,
    pub arch: String,
}

pub fn detect_display_server() -> DisplayServer {
    if let Ok(session_type) = env::var("XDG_SESSION_TYPE") {
        match session_type.to_lowercase().as_str() {
            "wayland" => return DisplayServer::Wayland,
            "x11" => return DisplayServer::X11,
            _ => {}
        }
    }
    if env::var_os("WAYLAND_DISPLAY").is_some() {
        DisplayServer::Wayland
    } else if env::var_os("DISPLAY").is_some() {
        DisplayServer::X11
    } else {
        DisplayServer::Unknown
    }
}

pub fn detect_environment() -> LinuxEnvironmentInfo {
    let display_server = detect_display_server();
    let desktop_env = env::var("XDG_CURRENT_DESKTOP")
        .or_else(|_| env::var("DESKTOP_SESSION"))
        .unwrap_or_else(|_| "unknown".to_string());

    let (distro_id, distro_pretty_name) = parse_os_release();
    let lowered_id = distro_id.to_lowercase();
    let lowered_de = desktop_env.to_lowercase();
    let is_kylin_or_xinchuang = lowered_id.contains("kylin")
        || lowered_id.contains("uos")
        || lowered_id.contains("deepin")
        || lowered_id.contains("openkylin")
        || lowered_de.contains("ukui")
        || lowered_de.contains("dde");

    LinuxEnvironmentInfo {
        display_server,
        desktop_env,
        distro_id,
        distro_pretty_name,
        is_kylin_or_xinchuang,
        arch: env::consts::ARCH.to_string(),
    }
}

fn parse_os_release() -> (String, String) {
    let content = fs::read_to_string("/etc/os-release").unwrap_or_default();
    let mut id = String::from("linux");
    let mut pretty = String::from("Linux");

    for line in content.lines() {
        if let Some(val) = line.strip_prefix("ID=") {
            id = val.trim_matches('"').to_string();
        } else if let Some(val) = line.strip_prefix("PRETTY_NAME=") {
            pretty = val.trim_matches('"').to_string();
        }
    }
    (id, pretty)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn environment_detection_returns_arch() {
        let info = detect_environment();
        assert!(!info.arch.is_empty());
    }
}
