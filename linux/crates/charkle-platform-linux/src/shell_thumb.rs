use crate::shell_open::command_exists;
use crate::{PlatformError, PlatformResult};
use std::path::Path;
use std::process::Command;

/// Generates a PNG thumbnail for videos or PDFs using Linux system tools (`ffmpegthumbnailer` / `pdftoppm`).
pub fn generate_thumbnail(input: &Path, output_png: &Path, max_size: u32) -> PlatformResult<()> {
    let ext = input
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default()
        .to_lowercase();

    if ext == "pdf" && command_exists("pdftoppm") {
        let prefix = output_png.with_extension("");
        let status = Command::new("pdftoppm")
            .args(["-png", "-singlefile", "-scale-to", &max_size.to_string()])
            .arg(input)
            .arg(&prefix)
            .status()?;
        if status.success() {
            return Ok(());
        }
    }

    if command_exists("ffmpegthumbnailer") {
        let status = Command::new("ffmpegthumbnailer")
            .arg("-i")
            .arg(input)
            .arg("-o")
            .arg(output_png)
            .arg("-s")
            .arg(max_size.to_string())
            .status()?;
        if status.success() {
            return Ok(());
        }
    }

    Err(PlatformError::MissingTool(
        "Install ffmpegthumbnailer / poppler-utils for rich media thumbnails".into(),
    ))
}
