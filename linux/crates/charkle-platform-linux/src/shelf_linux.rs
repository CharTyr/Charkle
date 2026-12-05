use crate::{detect_display_server, DisplayServer};
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ShelfTriggerMode {
    /// X11 supports top-edge cursor hover detection similar to macOS Notch.
    TopEdgeHover,
    /// Wayland blocks global pointer polling; trigger via global shortcut or system tray.
    ShortcutAndTray,
}

pub fn recommended_shelf_mode() -> ShelfTriggerMode {
    match detect_display_server() {
        DisplayServer::X11 => ShelfTriggerMode::TopEdgeHover,
        DisplayServer::Wayland | DisplayServer::Unknown => ShelfTriggerMode::ShortcutAndTray,
    }
}
