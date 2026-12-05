//! Linux offline OCR via Tesseract (`tesseract-ocr`) with `OnceLock`-cached language probing.

use std::io::Write;
use std::process::{Command, Stdio};
use std::sync::OnceLock;

use async_trait::async_trait;
use charkle_types::traits::NativeOcrProvider;
use serde::{Deserialize, Serialize};

static OCR_DIAG_CACHE: OnceLock<OcrDiagnostics> = OnceLock::new();

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OcrDiagnostics {
    pub available_languages: Vec<String>,
    pub selected_language: Option<String>,
    pub has_chinese: bool,
    pub has_english: bool,
    pub diagnostic_message: Option<String>,
}

fn probe_ocr_diagnostics_uncached() -> OcrDiagnostics {
    let output = match Command::new("tesseract").arg("--list-langs").output() {
        Ok(out) if out.status.success() => out,
        _ => {
            return OcrDiagnostics {
                available_languages: Vec::new(),
                selected_language: None,
                has_chinese: false,
                has_english: false,
                diagnostic_message: Some(
                    "未检测到 tesseract-ocr，请运行 `sudo apt install tesseract-ocr tesseract-ocr-chi-sim` 启用离线文字识别。"
                        .to_string(),
                ),
            };
        }
    };

    let stdout = String::from_utf8_lossy(&output.stdout);
    let langs: Vec<String> = stdout
        .lines()
        .skip(1)
        .map(|s| s.trim().to_string())
        .filter(|s| !s.is_empty())
        .collect();

    let has_chi_sim = langs.iter().any(|l| l == "chi_sim");
    let has_chi_tra = langs.iter().any(|l| l == "chi_tra");
    let has_chinese = has_chi_sim || has_chi_tra;
    let has_english = langs.iter().any(|l| l == "eng");

    let selected_language = if has_chi_sim && has_english {
        Some("chi_sim+eng".to_string())
    } else if has_chi_sim {
        Some("chi_sim".to_string())
    } else if has_chi_tra && has_english {
        Some("chi_tra+eng".to_string())
    } else if has_english {
        Some("eng".to_string())
    } else {
        langs.first().cloned()
    };

    let diagnostic_message = if !has_chinese {
        Some(
            "Tesseract 已安装，但缺少中文语言包（建议安装 `tesseract-ocr-chi-sim`）。".to_string(),
        )
    } else {
        None
    };

    OcrDiagnostics {
        available_languages: langs,
        selected_language,
        has_chinese,
        has_english,
        diagnostic_message,
    }
}

/// Returns cached Tesseract OCR language diagnostics (avoids spawning `tesseract --list-langs`
/// repeatedly on every OCR call or Settings open).
pub fn probe_ocr_diagnostics() -> OcrDiagnostics {
    OCR_DIAG_CACHE
        .get_or_init(probe_ocr_diagnostics_uncached)
        .clone()
}

#[derive(Debug, Default, Clone, Copy)]
pub struct LinuxOcrProvider;

#[async_trait]
impl NativeOcrProvider for LinuxOcrProvider {
    async fn recognize_text(&self, image_bytes: &[u8]) -> Result<Option<String>, String> {
        let diag = probe_ocr_diagnostics();
        let Some(lang) = diag.selected_language else {
            return Ok(None);
        };
        let bytes = image_bytes.to_vec();
        tokio::task::spawn_blocking(move || {
            let mut child = Command::new("tesseract")
                .args(["stdin", "stdout", "-l", &lang, "--psm", "3"])
                .stdin(Stdio::piped())
                .stdout(Stdio::piped())
                .stderr(Stdio::null())
                .spawn()
                .map_err(|e| format!("Failed to spawn tesseract: {e}"))?;

            if let Some(mut stdin) = child.stdin.take() {
                let _ = stdin.write_all(&bytes);
            }
            let out = child
                .wait_with_output()
                .map_err(|e| format!("Failed waiting for tesseract: {e}"))?;
            if !out.status.success() {
                return Ok(None);
            }
            let text = String::from_utf8_lossy(&out.stdout).trim().to_string();
            if text.is_empty() {
                Ok(None)
            } else {
                Ok(Some(text))
            }
        })
        .await
        .map_err(|e| e.to_string())?
    }
}

impl LinuxOcrProvider {
    pub fn new() -> Self {
        Self
    }
}
