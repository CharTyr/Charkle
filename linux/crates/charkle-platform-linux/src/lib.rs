//! Linux platform integration layer for Charkle Desktop (ARM64 / x86_64).
//!
//! Targets Ubuntu 22.04+/24.04+, Debian 12+, Arch Linux ARM, and Kylin V11+ (glibc >= 2.35,
//! WebKit2GTK 4.1). Mirrors the `charkle-platform-win` surface so `windows/src-tauri` and
//! `windows/crates/charkle-cli` compile cleanly on Linux with native FreeDesktop/GTK3/X11/Wayland
//! integrations.

pub mod capture;
pub mod clipboard;
pub mod cutout;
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

pub use shelf_linux as shelf_win;

pub use document_filter::LinuxDocumentTextProvider;
pub use mount::{detect_gdirect_binary, inspect_mount, LinuxVolumeMountInspector, MountInspection};
pub use ocr::{probe_ocr_diagnostics, LinuxOcrProvider, OcrDiagnostics};
pub use recycle::{recycle_path_recoverable, LinuxSiblingTrashProvider, RecycleError};
pub use shell_open::{
    launch_linux_executable, normalize_local_executable_path, open_file_with_default_app,
    reveal_in_file_manager,
};
pub use shell_thumb::LinuxShellThumbnailProvider;
pub use vault::LinuxSecretVault;

// Drop-in aliases for shared `windows/src-tauri` Cargo target rename wiring
pub use document_filter::LinuxDocumentTextProvider as Win32IFilterDocumentProvider;
pub use mount::LinuxVolumeMountInspector as WinVolumeMountInspector;
pub use ocr::LinuxOcrProvider as WinRtOcrProvider;
pub use recycle::LinuxSiblingTrashProvider as WinSiblingTrashProvider;
pub use shell_thumb::LinuxShellThumbnailProvider as WinShellThumbnailProvider;
pub use vault::LinuxSecretVault as WinCredentialVault;

use serde::{Deserialize, Serialize};
use thiserror::Error;

#[derive(Debug, Error)]
pub enum PlatformError {
    #[error("I/O error: {0}")]
    Io(#[from] std::io::Error),
    #[error("Desktop service unavailable: {0}")]
    DesktopService(String),
    #[error("Missing external tool: {0}")]
    MissingTool(String),
    #[error("Unsupported on current display server: {0}")]
    Unsupported(String),
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "lowercase")]
pub enum DisplayServer {
    Wayland,
    X11,
    Unknown,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LinuxEnvironment {
    pub display_server: DisplayServer,
    pub desktop_env: String,
    pub arch: String,
    pub distro_id: String,
    pub distro_version: String,
    pub is_kylin_or_xinchuang: bool,
}

pub fn detect_display_server() -> DisplayServer {
    if let Ok(session_type) = std::env::var("XDG_SESSION_TYPE") {
        let lower = session_type.to_ascii_lowercase();
        if lower == "wayland" {
            return DisplayServer::Wayland;
        }
        if lower == "x11" {
            return DisplayServer::X11;
        }
    }
    if std::env::var_os("WAYLAND_DISPLAY").is_some() {
        DisplayServer::Wayland
    } else if std::env::var_os("DISPLAY").is_some() {
        DisplayServer::X11
    } else {
        DisplayServer::Unknown
    }
}

pub fn detect_environment() -> LinuxEnvironment {
    let display_server = detect_display_server();
    let desktop_env = std::env::var("XDG_CURRENT_DESKTOP")
        .or_else(|_| std::env::var("DESKTOP_SESSION"))
        .unwrap_or_else(|_| "unknown".to_string());
    let arch = std::env::consts::ARCH.to_string();

    let (distro_id, distro_version) = read_os_release();
    let combined = format!(
        "{} {}",
        distro_id.to_ascii_lowercase(),
        desktop_env.to_ascii_lowercase()
    );
    let is_kylin_or_xinchuang = combined.contains("kylin")
        || combined.contains("ukui")
        || combined.contains("uos")
        || combined.contains("deepin");

    LinuxEnvironment {
        display_server,
        desktop_env,
        arch,
        distro_id,
        distro_version,
        is_kylin_or_xinchuang,
    }
}

fn read_os_release() -> (String, String) {
    let content = std::fs::read_to_string("/etc/os-release").unwrap_or_default();
    let mut id = String::from("linux");
    let mut version = String::new();
    for line in content.lines() {
        if let Some(rest) = line.strip_prefix("ID=") {
            id = rest.trim_matches('"').to_string();
        } else if let Some(rest) = line.strip_prefix("VERSION_ID=") {
            version = rest.trim_matches('"').to_string();
        }
    }
    (id, version)
}

/// Reads configured HTTP/HTTPS/ALL proxy hosts from Linux environment variables
/// (`HTTP_PROXY`, `HTTPS_PROXY`, `ALL_PROXY`, lowercase variants) for `net_safety` SSRF allowlisting.
pub fn read_linux_system_proxy_hosts() -> Vec<String> {
    let mut hosts = Vec::new();
    for key in [
        "HTTP_PROXY",
        "http_proxy",
        "HTTPS_PROXY",
        "https_proxy",
        "ALL_PROXY",
        "all_proxy",
    ] {
        if let Ok(raw) = std::env::var(key) {
            let trimmed = raw.trim();
            if trimmed.is_empty() {
                continue;
            }
            let normalized = if trimmed.contains("://") {
                trimmed.to_string()
            } else {
                format!("http://{trimmed}")
            };
            if let Ok(parsed) = url::Url::parse(&normalized) {
                if let Some(host) = parsed.host_str() {
                    let h = host.to_ascii_lowercase();
                    if !hosts.contains(&h) {
                        hosts.push(h);
                    }
                }
            }
        }
    }
    hosts
}

/// Alias matching `charkle_platform_win::read_windows_system_proxy_hosts` for shared call sites.
pub fn read_windows_system_proxy_hosts() -> Vec<String> {
    read_linux_system_proxy_hosts()
}

/// Alias matching `charkle_platform_win::launch_windows_executable` for shared call sites.
pub fn launch_windows_executable(exe_path: &std::path::Path, args: &[String]) -> Result<(), String> {
    launch_linux_executable(exe_path, args)
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn environment_detection_populates_arch() {
        let env = detect_environment();
        assert!(!env.arch.is_empty());
        assert!(!env.distro_id.is_empty());
    }

    #[test]
    fn wake_socket_roundtrip_triggers_callback() {
        use std::sync::{
            atomic::{AtomicUsize, Ordering},
            Arc,
        };
        let dir = tempfile::tempdir().unwrap();
        let hits = Arc::new(AtomicUsize::new(0));
        let hits_bg = Arc::clone(&hits);
        let _handle = wake::start_library_wake_listener(dir.path().to_path_buf(), move || {
            hits_bg.fetch_add(1, Ordering::SeqCst);
        });
        std::thread::sleep(std::time::Duration::from_millis(120));
        wake::pulse_library_changed(Some(dir.path()));
        std::thread::sleep(std::time::Duration::from_millis(250));
        assert!(hits.load(Ordering::SeqCst) >= 1);
    }

    #[test]
    fn mount_inspect_root_is_available() {
        let info = mount::inspect_mount(std::path::Path::new("/"));
        assert!(info.available);
        assert!(info.file_system.is_some());
    }

    #[test]
    fn uri_list_encodes_absolute_paths() {
        let out = drag_out::encode_uri_list(&[std::path::PathBuf::from("/tmp/a b.png")]);
        assert_eq!(out, "file:///tmp/a%20b.png");
    }

    #[test]
    fn shelf_edge_placement_computes_valid_bounds() {
        let mon = shelf_linux::MonitorRect {
            left: 0,
            top: 0,
            right: 1920,
            bottom: 1080,
        };
        let top = shelf_linux::compute_shelf_window_rect_for_edge(
            mon,
            mon,
            1.0,
            shelf_linux::ShelfDockEdge::Top,
        );
        assert_eq!(top.y, 0);
        assert_eq!(top.width, shelf_linux::SHELF_LOGICAL_WIDTH);
        let compact = shelf_linux::default_compact_capsule_rect_for_edge(
            top,
            shelf_linux::ShelfDockEdge::Top,
        );
        assert!(compact.width > 0 && compact.height > 0);
    }
}
