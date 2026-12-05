use crate::shell_open::command_exists;
use crate::{PlatformError, PlatformResult};
use std::path::Path;
use std::process::Command;

/// Extracts plain text from PDF documents via `pdftotext` (poppler-utils) as the Linux
/// counterpart to Windows IFilter.
pub fn extract_document_text(path: &Path) -> PlatformResult<String> {
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or_default()
        .to_lowercase();

    if ext == "pdf" {
        if !command_exists("pdftotext") {
            return Err(PlatformError::MissingTool(
                "pdftotext not found (install poppler-utils)".into(),
            ));
        }
        let output = Command::new("pdftotext").arg(path).arg("-").output()?;
        if output.status.success() {
            return Ok(String::from_utf8_lossy(&output.stdout).to_string());
        }
    }

    Err(PlatformError::Unsupported(format!(
        "No Linux system text filter for .{ext}"
    )))
}
