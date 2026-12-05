//! Linux legacy document text extraction (`pdftotext`, `antiword`, `catdoc`, `libreoffice`).

use std::path::Path;
use std::process::Command;

use async_trait::async_trait;
use charkle_types::traits::LegacyDocumentTextProvider;

pub fn read_legacy_document(path: &Path, limit: usize) -> Option<String> {
    let ext = path
        .extension()
        .and_then(|s| s.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();

    let raw = match ext.as_str() {
        "pdf" => run_text_cmd("pdftotext", &[path.to_string_lossy().as_ref(), "-"]),
        "doc" => run_text_cmd("antiword", &[path.to_string_lossy().as_ref()])
            .or_else(|| run_text_cmd("catdoc", &[path.to_string_lossy().as_ref()])),
        "ppt" | "xls" | "rtf" | "odt" | "ods" | "odp" => convert_via_libreoffice(path),
        _ => None,
    }?;

    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    if limit == 0 || trimmed.chars().count() <= limit {
        Some(trimmed.to_string())
    } else {
        Some(trimmed.chars().take(limit).collect())
    }
}

fn run_text_cmd(bin: &str, args: &[&str]) -> Option<String> {
    let out = Command::new(bin).args(args).output().ok()?;
    if !out.status.success() {
        return None;
    }
    Some(String::from_utf8_lossy(&out.stdout).into_owned())
}

fn convert_via_libreoffice(path: &Path) -> Option<String> {
    let tmp = tempfile::tempdir().ok()?;
    let status = Command::new("libreoffice")
        .args([
            "--headless",
            "--convert-to",
            "txt:Text",
            "--outdir",
            tmp.path().to_string_lossy().as_ref(),
            path.to_string_lossy().as_ref(),
        ])
        .status()
        .ok()?;
    if !status.success() {
        return None;
    }
    let stem = path.file_stem()?.to_string_lossy();
    let txt_path = tmp.path().join(format!("{stem}.txt"));
    std::fs::read_to_string(txt_path).ok()
}

#[derive(Debug, Default, Clone, Copy)]
pub struct LinuxDocumentTextProvider;

#[async_trait]
impl LegacyDocumentTextProvider for LinuxDocumentTextProvider {
    async fn extract_plain_text(&self, file_path: &Path) -> Result<Option<String>, String> {
        let p = file_path.to_path_buf();
        tokio::task::spawn_blocking(move || read_legacy_document(&p, 200_000))
            .await
            .map_err(|e| e.to_string())
    }
}

impl LinuxDocumentTextProvider {
    pub fn new() -> Self {
        Self
    }
}
