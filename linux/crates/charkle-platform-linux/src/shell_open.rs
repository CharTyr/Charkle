use crate::{PlatformError, PlatformResult};
use std::path::Path;
use std::process::Command;

/// Opens a file or URL with the system default handler (`xdg-open`).
pub fn open_with_default(target: &str) -> PlatformResult<()> {
    open::that_detached(target)
        .map_err(|e| PlatformError::DesktopService(format!("xdg-open failed: {e}")))
}

/// Reveals a file in the active file manager using FreeDesktop FileManager1 D-Bus API,
/// falling back to opening the parent directory via `xdg-open` (works on Nautilus, Dolphin,
/// Thunar, Peony/UKUI, and DDE File Manager).
pub async fn reveal_in_file_manager(path: &Path) -> PlatformResult<()> {
    let canonical = path.canonicalize().unwrap_or_else(|_| path.to_path_buf());
    let file_uri = format!("file://{}", canonical.to_string_lossy());

    #[cfg(target_os = "linux")]
    {
        if try_dbus_show_items(&file_uri).await.is_ok() {
            return Ok(());
        }
    }

    let parent = canonical.parent().unwrap_or(&canonical);
    open::that_detached(parent)
        .map_err(|e| PlatformError::DesktopService(format!("reveal parent failed: {e}")))
}

#[cfg(target_os = "linux")]
async fn try_dbus_show_items(file_uri: &str) -> Result<(), zbus::Error> {
    let connection = zbus::Connection::session().await?;
    let proxy = zbus::Proxy::new(
        &connection,
        "org.freedesktop.FileManager1",
        "/org/freedesktop/FileManager1",
        "org.freedesktop.FileManager1",
    )
    .await?;
    let uris: Vec<&str> = vec![file_uri];
    let _: () = proxy.call("ShowItems", &(uris, "")).await?;
    Ok(())
}

/// Checks whether a CLI utility is present in `PATH`.
pub fn command_exists(bin: &str) -> bool {
    Command::new("which")
        .arg(bin)
        .output()
        .map(|o| o.status.success())
        .unwrap_or(false)
}
