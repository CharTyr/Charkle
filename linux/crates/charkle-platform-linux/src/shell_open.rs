//! Linux file opening (`xdg-open`), file manager reveal (`org.freedesktop.FileManager1`), and executable launch.

use std::path::{Path, PathBuf};
use std::process::Command;

pub fn open_file_with_default_app(path: &Path) -> Result<(), String> {
    open::that(path).map_err(|e| format!("Failed to open {}: {e}", path.display()))
}

pub fn reveal_in_file_manager(path: &Path) -> Result<(), String> {
    let abs = path.canonicalize().unwrap_or_else(|_| path.to_path_buf());
    if let Ok(uri) = url::Url::from_file_path(&abs) {
        let dbus_arg = format!("array:string:{}", uri);
        let status = Command::new("dbus-send")
            .args([
                "--session",
                "--dest=org.freedesktop.FileManager1",
                "--type=method_call",
                "/org/freedesktop/FileManager1",
                "org.freedesktop.FileManager1.ShowItems",
                &dbus_arg,
                "string:",
            ])
            .status();
        if let Ok(s) = status {
            if s.success() {
                return Ok(());
            }
        }
    }

    let parent = abs.parent().unwrap_or(Path::new("/"));
    open::that(parent).map_err(|e| format!("Failed to reveal {}: {e}", abs.display()))
}

pub fn normalize_local_executable_path(path: &Path) -> Result<PathBuf, String> {
    let canonical = path
        .canonicalize()
        .map_err(|e| format!("Invalid executable path {}: {e}", path.display()))?;
    if !canonical.is_file() {
        return Err(format!("Not a file: {}", canonical.display()));
    }
    Ok(canonical)
}

pub fn launch_linux_executable(exe_path: &Path, args: &[String]) -> Result<(), String> {
    let normalized = normalize_local_executable_path(exe_path)?;
    Command::new(&normalized)
        .args(args)
        .spawn()
        .map_err(|e| format!("Failed to launch {}: {e}", normalized.display()))?;
    Ok(())
}
