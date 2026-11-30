//! Windows `LegacyDocumentTextProvider` implementation combining Win32 STA COM `IFilter`
//! with an offline OLE Compound File UTF-16LE fallback for clean machines without Office packs.

use std::path::{Path, PathBuf};

use async_trait::async_trait;
use charkle_media::extract_ole_utf16_fallback;
use charkle_types::traits::LegacyDocumentTextProvider;

#[cfg(target_os = "windows")]
use charkle_media::document::DOCUMENT_PREVIEW_BYTES;

#[cfg(target_os = "windows")]
fn strip_windows_verbatim_prefix(path: &Path) -> PathBuf {
    let s = path.to_string_lossy();
    if let Some(unc) = s.strip_prefix(r"\\?\UNC\") {
        PathBuf::from(format!(r"\\{unc}"))
    } else if let Some(rest) = s.strip_prefix(r"\\?\") {
        PathBuf::from(rest)
    } else {
        path.to_path_buf()
    }
}

/// Concrete Windows legacy document text extractor (`LoadIFilter` + OLE UTF-16LE fallback).
#[derive(Debug, Default, Clone, Copy)]
pub struct Win32IFilterDocumentProvider;

impl Win32IFilterDocumentProvider {
    pub fn new() -> Self {
        Self
    }
}

#[async_trait]
impl LegacyDocumentTextProvider for Win32IFilterDocumentProvider {
    async fn extract_plain_text(&self, file_path: &Path) -> Result<Option<String>, String> {
        let owned_path: PathBuf = file_path.to_path_buf();
        tokio::task::spawn_blocking(move || {
            let result = std::panic::catch_unwind(move || {
                #[cfg(target_os = "windows")]
                {
                    let clean = strip_windows_verbatim_prefix(&owned_path);
                    if let Some(text) =
                        crate::document_filter::read_legacy_document(&clean, DOCUMENT_PREVIEW_BYTES)
                    {
                        if !text.trim().is_empty() {
                            return Some(text);
                        }
                    }
                    extract_ole_utf16_fallback(&clean, 128_000)
                }
                #[cfg(not(target_os = "windows"))]
                {
                    extract_ole_utf16_fallback(&owned_path, 128_000)
                }
            });
            match result {
                Ok(text) => Ok(text),
                Err(_) => Err("IFilter 文档提取发生内部异常".to_string()),
            }
        })
        .await
        .map_err(|e| format!("IFilter 后台任务失败：{e}"))?
    }
}
