//! Linux shell thumbnail provider (FreeDesktop cache + `pdftoppm` / `ffmpegthumbnailer` / `ffmpeg`).

use std::path::Path;
use std::process::Command;

use async_trait::async_trait;
use charkle_types::traits::ShellThumbnailProvider;
use md5::{Digest, Md5};

#[derive(Debug, Default, Clone, Copy)]
pub struct LinuxShellThumbnailProvider;

fn read_freedesktop_cached_thumb(file_path: &Path) -> Option<Vec<u8>> {
    let canonical = file_path.canonicalize().ok()?;
    let uri = url::Url::from_file_path(&canonical).ok()?;
    let mut hasher = Md5::new();
    hasher.update(uri.as_str().as_bytes());
    let digest = format!("{:x}", hasher.finalize());

    let cache_dir = dirs::cache_dir()?;
    for size in ["xx-large", "x-large", "large", "normal"] {
        let candidate = cache_dir
            .join("thumbnails")
            .join(size)
            .join(format!("{digest}.png"));
        if candidate.is_file() {
            if let Ok(bytes) = std::fs::read(&candidate) {
                return Some(bytes);
            }
        }
    }
    None
}

fn generate_thumbnail_sync(file_path: &Path, max_side: u32) -> Option<Vec<u8>> {
    if let Some(cached) = read_freedesktop_cached_thumb(file_path) {
        return Some(cached);
    }

    let ext = file_path
        .extension()
        .and_then(|s| s.to_str())
        .map(|s| s.to_ascii_lowercase())
        .unwrap_or_default();

    let tmp = tempfile::tempdir().ok()?;
    let out_png = tmp.path().join("thumb.png");

    if ext == "pdf" {
        let prefix = tmp.path().join("page");
        let status = Command::new("pdftoppm")
            .args([
                "-png",
                "-singlefile",
                "-scale-to",
                &max_side.max(128).to_string(),
                file_path.to_string_lossy().as_ref(),
                prefix.to_string_lossy().as_ref(),
            ])
            .status()
            .ok()?;
        let produced = tmp.path().join("page.png");
        if status.success() && produced.is_file() {
            return std::fs::read(produced).ok();
        }
    }

    if matches!(
        ext.as_str(),
        "mp4" | "mov" | "mkv" | "webm" | "avi" | "m4v"
    ) {
        let status = Command::new("ffmpegthumbnailer")
            .args([
                "-i",
                file_path.to_string_lossy().as_ref(),
                "-o",
                out_png.to_string_lossy().as_ref(),
                "-s",
                &max_side.max(128).to_string(),
            ])
            .status();
        if let Ok(s) = status {
            if s.success() && out_png.is_file() {
                return std::fs::read(&out_png).ok();
            }
        }
    }

    None
}

#[async_trait]
impl ShellThumbnailProvider for LinuxShellThumbnailProvider {
    async fn generate_thumbnail_png(
        &self,
        file_path: &Path,
        max_side: u32,
    ) -> Result<Option<Vec<u8>>, String> {
        let path = file_path.to_path_buf();
        tokio::task::spawn_blocking(move || generate_thumbnail_sync(&path, max_side))
            .await
            .map_err(|e| e.to_string())
    }
}

impl LinuxShellThumbnailProvider {
    pub fn new() -> Self {
        Self
    }
}
