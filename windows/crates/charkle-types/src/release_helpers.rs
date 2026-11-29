//! Shared GitHub Release DTOs, SHA-256 verification helpers, and managed CLI binary directory
//! resolution shared between `charkle-media` (`video_tools`) and `charkle-core` (`updater`, `gdirect`).

use std::path::PathBuf;

use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GitHubReleaseAssetDto {
    pub name: String,
    pub browser_download_url: String,
    pub size: u64,
    #[serde(default)]
    pub content_type: Option<String>,
    #[serde(default)]
    pub digest: Option<String>,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
pub struct GitHubReleaseDto {
    pub tag_name: String,
    #[serde(default)]
    pub name: Option<String>,
    #[serde(default)]
    pub body: Option<String>,
    pub html_url: String,
    #[serde(default)]
    pub draft: bool,
    #[serde(default)]
    pub prerelease: bool,
    #[serde(default)]
    pub published_at: Option<String>,
    #[serde(default)]
    pub assets: Vec<GitHubReleaseAssetDto>,
}

/// Returns Charkle's managed per-user binary directory (`%LOCALAPPDATA%\Charkle\bin`).
pub fn default_charkle_bin_dir() -> PathBuf {
    std::env::var_os("LOCALAPPDATA")
        .map(PathBuf::from)
        .unwrap_or_else(std::env::temp_dir)
        .join("Charkle")
        .join("bin")
}

/// Extracts a 64-char lowercase SHA-256 hex digest matching `asset_name` from a `SHA256SUMS` file.
pub fn extract_sha256_from_sums_file(sums_text: &str, asset_name: &str) -> Option<String> {
    let target = asset_name.trim().to_ascii_lowercase();
    if target.is_empty() {
        return None;
    }
    for line in sums_text.lines() {
        let mut parts = line.split_whitespace();
        let Some(hash) = parts.next() else {
            continue;
        };
        let Some(raw_name) = parts.next() else {
            continue;
        };
        let cleaned_name = raw_name.trim_start_matches('*').to_ascii_lowercase();
        if (cleaned_name == target || cleaned_name.ends_with(&format!("/{target}")))
            && hash.len() == 64
            && hash.bytes().all(|b| b.is_ascii_hexdigit())
        {
            return Some(hash.to_ascii_lowercase());
        }
    }
    None
}

/// Extracts a 64-char lowercase SHA-256 hex digest from GitHub Releases' `digest` field
/// (`"sha256:<hex>"` or raw `<hex>`).
pub fn extract_sha256_from_asset_digest(digest: Option<&str>) -> Option<String> {
    let raw = digest?.trim();
    let candidate = raw
        .strip_prefix("sha256:")
        .or_else(|| raw.strip_prefix("SHA256:"))
        .unwrap_or(raw)
        .trim();
    if candidate.len() == 64 && candidate.bytes().all(|b| b.is_ascii_hexdigit()) {
        Some(candidate.to_ascii_lowercase())
    } else {
        None
    }
}
