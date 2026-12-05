use crate::shell_open::command_exists;
use crate::{detect_display_server, DisplayServer, PlatformError, PlatformResult};
use std::path::PathBuf;
use std::process::Command;

/// Captures an interactive region screenshot and saves it to `output_path`.
///
/// Strategy across consumer Linux & Kylin/UOS desktops:
/// - Wayland: prefers `gnome-screenshot` (GNOME), `spectacle` (KDE),
///   `kylin-screenshot` (UKUI), or `flameshot`. Portal D-Bus integration will be wired in M2.
/// - X11: prefers `gnome-screenshot`, `spectacle`, `kylin-screenshot`, or `scrot`.
pub fn capture_region_to_file(output_path: &PathBuf) -> PlatformResult<()> {
    let out = output_path.to_string_lossy().to_string();
    let display = detect_display_server();

    let candidates: Vec<(&str, Vec<String>)> = match display {
        DisplayServer::Wayland => vec![
            ("gnome-screenshot", vec!["-a".into(), "-f".into(), out.clone()]),
            ("spectacle", vec!["-r".into(), "-b".into(), "-n".into(), "-o".into(), out.clone()]),
            ("kylin-screenshot", vec!["gui".into(), "-p".into(), out.clone()]),
            ("flameshot", vec!["gui".into(), "-r".into()]),
        ],
        DisplayServer::X11 | DisplayServer::Unknown => vec![
            ("gnome-screenshot", vec!["-a".into(), "-f".into(), out.clone()]),
            ("spectacle", vec!["-r".into(), "-b".into(), "-n".into(), "-o".into(), out.clone()]),
            ("kylin-screenshot", vec!["gui".into(), "-p".into(), out.clone()]),
            ("scrot", vec!["-s".into(), out.clone()]),
        ],
    };

    for (bin, args) in candidates {
        if command_exists(bin) {
            let status = Command::new(bin).args(&args).status()?;
            if status.success() {
                return Ok(());
            }
        }
    }

    Err(PlatformError::MissingTool(
        "No supported screenshot tool found (install gnome-screenshot, spectacle, kylin-screenshot, or scrot)".into(),
    ))
}
