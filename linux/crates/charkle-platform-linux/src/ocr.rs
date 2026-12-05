use crate::shell_open::command_exists;
use crate::{PlatformError, PlatformResult};
use std::path::Path;
use std::process::Command;

/// Local OCR adapter for Linux ARM64.
/// Uses `tesseract` (`chi_sim+eng`) as zero-config baseline; M3 will add ONNX RapidOCR support.
pub fn recognize_text(image_path: &Path, languages: &str) -> PlatformResult<String> {
    if !command_exists("tesseract") {
        return Err(PlatformError::MissingTool(
            "tesseract not found (install tesseract-ocr and tesseract-ocr-chi-sim)".into(),
        ));
    }

    let output = Command::new("tesseract")
        .arg(image_path)
        .arg("stdout")
        .arg("-l")
        .arg(languages)
        .output()?;

    if !output.status.success() {
        let stderr = String::from_utf8_lossy(&output.stderr);
        return Err(PlatformError::DesktopService(format!(
            "tesseract failed: {stderr}"
        )));
    }

    Ok(String::from_utf8_lossy(&output.stdout).trim().to_string())
}
