//! Managed Windows video download toolchain (`yt-dlp` + `FFmpeg`) probing and verified
//! on-demand GitHub Releases installation into `%LOCALAPPDATA%\Charkle\bin`.
//!
//! Security & packaging invariants:
//! - Downloads only over HTTPS from official upstream GitHub Releases (`yt-dlp/yt-dlp` and
//!   `yt-dlp/FFmpeg-Builds`).
//! - Verifies SHA-256 against GitHub's native release asset digest or official checksum asset
//!   (`SHA2-256SUMS` / `checksums.sha256`), checks Windows PE `MZ` headers, protects zip
//!   extraction against Zip-Slip traversal, and swaps executables atomically.

use std::fs::{self, File};
use std::io::{Read, Write};
use std::path::{Path, PathBuf};
use std::process::Command;
use std::time::{Duration, Instant};

use reqwest::header::{ACCEPT, USER_AGENT};
use reqwest::StatusCode;
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use url::Url;
use uuid::Uuid;

use crate::error::{CoreError, CoreResult};
use crate::release_helpers::{
    default_charkle_bin_dir, extract_sha256_from_asset_digest, extract_sha256_from_sums_file,
    GitHubReleaseAssetDto, GitHubReleaseDto,
};

pub const YT_DLP_GITHUB_OWNER: &str = "yt-dlp";
pub const YT_DLP_GITHUB_REPO: &str = "yt-dlp";
pub const FFMPEG_GITHUB_OWNER: &str = "yt-dlp";
pub const FFMPEG_GITHUB_REPO: &str = "FFmpeg-Builds";

const MAX_YT_DLP_BINARY_BYTES: u64 = 96 * 1024 * 1024;
const MAX_FFMPEG_ARCHIVE_BYTES: u64 = 260 * 1024 * 1024;
const MAX_FFMPEG_SINGLE_BINARY_BYTES: u64 = 220 * 1024 * 1024;

#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoDownloadToolchainStatus {
    pub yt_dlp_installed: bool,
    pub yt_dlp_path: Option<String>,
    pub yt_dlp_version: Option<String>,
    pub ffmpeg_installed: bool,
    pub ffmpeg_path: Option<String>,
    pub ffmpeg_version: Option<String>,
    pub js_runtime: Option<String>,
    pub ready_for_high_res: bool,
    pub install_dir: String,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoToolInstallProgress {
    pub tool: String,
    pub phase: String,
    pub message: String,
    pub downloaded_bytes: u64,
    pub total_bytes: u64,
    pub fraction: f64,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoToolsInstallResult {
    pub toolchain: VideoDownloadToolchainStatus,
    pub yt_dlp_version: Option<String>,
    pub ffmpeg_version: Option<String>,
}

fn is_https_url(raw: &str) -> bool {
    Url::parse(raw.trim())
        .map(|u| u.scheme().eq_ignore_ascii_case("https"))
        .unwrap_or(false)
}

fn find_binary_in_dir_and_path(preferred_dir: Option<&Path>, names: &[&str]) -> Option<PathBuf> {
    let bin_dir = preferred_dir
        .map(Path::to_path_buf)
        .unwrap_or_else(default_charkle_bin_dir);
    for name in names {
        let cand = bin_dir.join(name);
        if cand.is_file() {
            return Some(cand);
        }
    }
    if let Some(path_var) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&path_var) {
            for name in names {
                let cand = dir.join(name);
                if cand.is_file() {
                    return Some(cand);
                }
            }
        }
    }
    None
}

/// Locates `yt-dlp` in `%LOCALAPPDATA%\Charkle\bin` first, falling back to `PATH`.
pub fn find_yt_dlp_binary() -> Option<PathBuf> {
    find_yt_dlp_binary_in(None)
}

fn find_yt_dlp_binary_in(preferred_dir: Option<&Path>) -> Option<PathBuf> {
    let names: &[&str] = if cfg!(target_os = "windows") {
        &["yt-dlp.exe", "yt-dlp"]
    } else {
        &["yt-dlp"]
    };
    find_binary_in_dir_and_path(preferred_dir, names)
}

/// Locates `ffmpeg` in `%LOCALAPPDATA%\Charkle\bin` first, falling back to `PATH`.
pub fn find_ffmpeg_binary() -> Option<PathBuf> {
    find_ffmpeg_binary_in(None)
}

fn find_ffmpeg_binary_in(preferred_dir: Option<&Path>) -> Option<PathBuf> {
    let names: &[&str] = if cfg!(target_os = "windows") {
        &["ffmpeg.exe", "ffmpeg"]
    } else {
        &["ffmpeg"]
    };
    find_binary_in_dir_and_path(preferred_dir, names)
}

/// Locates `ffprobe` in `%LOCALAPPDATA%\Charkle\bin` first, falling back to `PATH`.
pub fn find_ffprobe_binary() -> Option<PathBuf> {
    find_ffprobe_binary_in(None)
}

fn find_ffprobe_binary_in(preferred_dir: Option<&Path>) -> Option<PathBuf> {
    let names: &[&str] = if cfg!(target_os = "windows") {
        &["ffprobe.exe", "ffprobe"]
    } else {
        &["ffprobe"]
    };
    find_binary_in_dir_and_path(preferred_dir, names)
}

/// Detects a supported JavaScript runtime (`deno` preferred, then `node`) for `yt-dlp`
/// YouTube challenge evaluation.
pub fn find_js_runtime() -> Option<(&'static str, PathBuf)> {
    find_js_runtime_in(None)
}

fn find_js_runtime_in(preferred_dir: Option<&Path>) -> Option<(&'static str, PathBuf)> {
    let deno_names: &[&str] = if cfg!(target_os = "windows") {
        &["deno.exe", "deno"]
    } else {
        &["deno"]
    };
    if let Some(p) = find_binary_in_dir_and_path(preferred_dir, deno_names) {
        return Some(("deno", p));
    }
    let node_names: &[&str] = if cfg!(target_os = "windows") {
        &["node.exe", "node"]
    } else {
        &["node"]
    };
    if let Some(p) = find_binary_in_dir_and_path(preferred_dir, node_names) {
        return Some(("node", p));
    }
    None
}

fn run_version_probe(binary: &Path, args: &[&str]) -> Option<String> {
    let mut cmd = Command::new(binary);
    cmd.args(args)
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null());
    #[cfg(target_os = "windows")]
    {
        use std::os::windows::process::CommandExt;
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    let mut child = cmd.spawn().ok()?;
    // Drain stdout concurrently on a helper thread so verbose outputs (`ffmpeg -version`)
    // can never fill the 4 KiB Windows pipe buffer and deadlock `try_wait()`.
    let mut stdout_pipe = child.stdout.take()?;
    let reader_handle = std::thread::spawn(move || {
        const MAX_VERSION_STDOUT_BYTES: usize = 64 * 1024;
        let mut buf = Vec::new();
        let mut chunk = [0u8; 4096];
        loop {
            match stdout_pipe.read(&mut chunk) {
                Ok(0) | Err(_) => break,
                Ok(n) => {
                    if buf.len() < MAX_VERSION_STDOUT_BYTES {
                        let keep = (MAX_VERSION_STDOUT_BYTES - buf.len()).min(n);
                        buf.extend_from_slice(&chunk[..keep]);
                    }
                }
            }
        }
        buf
    });

    let deadline = Instant::now() + Duration::from_secs(3);
    loop {
        match child.try_wait() {
            Ok(Some(status)) => {
                if !status.success() {
                    let _ = reader_handle.join();
                    return None;
                }
                break;
            }
            Ok(None) => {
                if Instant::now() >= deadline {
                    let _ = child.kill();
                    let _ = child.wait();
                    let _ = reader_handle.join();
                    return None;
                }
                std::thread::sleep(Duration::from_millis(25));
            }
            Err(_) => {
                let _ = child.kill();
                let _ = child.wait();
                let _ = reader_handle.join();
                return None;
            }
        }
    }

    let stdout_bytes = reader_handle.join().ok()?;
    let first_line = String::from_utf8_lossy(&stdout_bytes)
        .lines()
        .map(str::trim)
        .find(|l| !l.is_empty())?
        .to_string();
    Some(first_line)
}

fn parse_ffmpeg_version_line(line: &str) -> String {
    let trimmed = line.trim();
    if let Some(rest) = trimmed.strip_prefix("ffmpeg version ") {
        if let Some(token) = rest.split_whitespace().next() {
            return token.trim().to_string();
        }
    }
    trimmed.chars().take(40).collect()
}

/// Probes the local Windows environment for `yt-dlp`, `ffmpeg`, and JS runtimes without network calls.
pub fn probe_video_download_toolchain() -> VideoDownloadToolchainStatus {
    probe_video_download_toolchain_in(None)
}

fn probe_video_download_toolchain_in(preferred_dir: Option<&Path>) -> VideoDownloadToolchainStatus {
    let install_dir = preferred_dir
        .map(Path::to_path_buf)
        .unwrap_or_else(default_charkle_bin_dir)
        .display()
        .to_string();
    let yt_dlp_bin = find_yt_dlp_binary_in(preferred_dir);
    let ffmpeg_bin = find_ffmpeg_binary_in(preferred_dir);
    let js_runtime = find_js_runtime_in(preferred_dir).map(|(kind, _)| kind.to_string());

    let yt_dlp_version = yt_dlp_bin
        .as_deref()
        .and_then(|p| run_version_probe(p, &["--version"]))
        .map(|v| v.chars().take(32).collect());
    let ffmpeg_version = ffmpeg_bin
        .as_deref()
        .and_then(|p| run_version_probe(p, &["-version"]))
        .map(|line| parse_ffmpeg_version_line(&line));

    let yt_dlp_installed = yt_dlp_bin.is_some();
    let ffmpeg_installed = ffmpeg_bin.is_some();

    VideoDownloadToolchainStatus {
        yt_dlp_installed,
        yt_dlp_path: yt_dlp_bin.map(|p| p.display().to_string()),
        yt_dlp_version,
        ffmpeg_installed,
        ffmpeg_path: ffmpeg_bin.map(|p| p.display().to_string()),
        ffmpeg_version,
        js_runtime,
        ready_for_high_res: yt_dlp_installed && ffmpeg_installed,
        install_dir,
    }
}

/// Selects the official Windows x64 standalone `yt-dlp.exe` release asset.
pub fn select_windows_yt_dlp_asset(
    assets: &[GitHubReleaseAssetDto],
) -> Option<&GitHubReleaseAssetDto> {
    assets.iter().find(|a| {
        a.name.eq_ignore_ascii_case("yt-dlp.exe") && is_https_url(&a.browser_download_url)
    })
}

/// Selects the official Windows x64 static FFmpeg zip from `yt-dlp/FFmpeg-Builds`
/// (preferring LGPL static build, falling back to GPL static build).
pub fn select_windows_ffmpeg_asset(
    assets: &[GitHubReleaseAssetDto],
) -> Option<&GitHubReleaseAssetDto> {
    let mut best: Option<(i32, &GitHubReleaseAssetDto)> = None;
    for asset in assets {
        let lower = asset.name.trim().to_ascii_lowercase();
        if !is_https_url(&asset.browser_download_url) || !lower.ends_with(".zip") {
            continue;
        }
        if !lower.contains("win64")
            || lower.contains("shared")
            || lower.contains("arm64")
            || lower.contains("linux")
            || lower.contains("macos")
        {
            continue;
        }
        let mut score = 10;
        if lower.contains("ffmpeg-master-latest-win64") {
            score += 40;
        }
        if lower.contains("-lgpl.zip") {
            score += 35;
        } else if lower.contains("-gpl.zip") {
            score += 25;
        }
        if best
            .map(|(best_score, _)| score > best_score)
            .unwrap_or(true)
        {
            best = Some((score, asset));
        }
    }
    best.map(|(_, a)| a)
}

fn verify_pe_header(path: &Path, label: &str) -> CoreResult<()> {
    let mut header = [0u8; 2];
    let mut f = File::open(path)?;
    f.read_exact(&mut header).map_err(|_| {
        CoreError::Media(format!(
            "下载的 {label} 文件体积异常或损坏，无法读取可执行文件头。"
        ))
    })?;
    if &header != b"MZ" {
        return Err(CoreError::Media(format!(
            "下载的 {label} 未通过 Windows 可执行文件头校验。"
        )));
    }
    Ok(())
}

fn atomic_install_file(src_tmp: &Path, final_path: &Path, label: &str) -> CoreResult<()> {
    if let Err(rename_err) = fs::rename(src_tmp, final_path) {
        let backup = final_path.with_file_name(format!(
            "{}.{}.bak",
            final_path
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or(label),
            Uuid::new_v4().simple()
        ));
        let moved_orig = fs::rename(final_path, &backup).is_ok();
        match fs::rename(src_tmp, final_path) {
            Ok(()) => {
                if moved_orig {
                    let _ = fs::remove_file(&backup);
                }
            }
            Err(retry_err) => {
                if moved_orig {
                    let _ = fs::rename(&backup, final_path);
                }
                let _ = fs::remove_file(src_tmp);
                return Err(CoreError::Media(format!(
                    "替换 {label} 失败（可能正被占用）：{rename_err}; {retry_err}"
                )));
            }
        }
    }
    Ok(())
}

/// Extracts `ffmpeg.exe` (and optional `ffprobe.exe`) from an official `yt-dlp/FFmpeg-Builds` zip
/// into `install_dir` with strict Zip-Slip protection, size bounds, PE `MZ` check, and atomic swap.
/// Extracts and verifies every target binary before committing any swap into `install_dir`.
pub fn extract_ffmpeg_zip_to_dir(zip_path: &Path, install_dir: &Path) -> CoreResult<PathBuf> {
    fs::create_dir_all(install_dir)?;
    let file = File::open(zip_path)?;
    let mut archive = zip::ZipArchive::new(file)
        .map_err(|e| CoreError::Media(format!("无法解压 FFmpeg 安装包：{e}")))?;

    let mut staged_targets: Vec<(&'static str, PathBuf, PathBuf)> = Vec::new();
    let cleanup_staged = |items: &[(&'static str, PathBuf, PathBuf)]| {
        for (_, tmp, _) in items {
            let _ = fs::remove_file(tmp);
        }
    };

    for idx in 0..archive.len() {
        let mut entry = archive
            .by_index(idx)
            .map_err(|e| CoreError::Media(format!("读取 FFmpeg 压缩包条目失败：{e}")))?;
        if entry.is_dir() {
            continue;
        }
        let Some(enclosed) = entry.enclosed_name() else {
            cleanup_staged(&staged_targets);
            return Err(CoreError::Media(
                "FFmpeg 压缩包包含不安全的路径穿越条目，已中止安装。".to_string(),
            ));
        };
        let Some(file_name) = enclosed.file_name().and_then(|n| n.to_str()) else {
            continue;
        };
        let lower = file_name.to_ascii_lowercase();
        let target_name: &'static str = if lower == "ffmpeg.exe" {
            "ffmpeg.exe"
        } else if lower == "ffprobe.exe" {
            "ffprobe.exe"
        } else {
            continue;
        };
        if staged_targets
            .iter()
            .any(|(name, _, _)| *name == target_name)
        {
            continue;
        }
        if entry.size() > MAX_FFMPEG_SINGLE_BINARY_BYTES {
            cleanup_staged(&staged_targets);
            return Err(CoreError::Media(format!(
                "{file_name} 超出安全体积上限，已中止安装。"
            )));
        }

        let final_path = install_dir.join(target_name);
        let temp_path = install_dir.join(format!("{target_name}.{}.tmp", Uuid::new_v4().simple()));

        let write_result = (|| -> CoreResult<()> {
            let mut out = File::create(&temp_path)?;
            let mut limited = (&mut entry).take(MAX_FFMPEG_SINGLE_BINARY_BYTES + 1);
            let copied = std::io::copy(&mut limited, &mut out)?;
            if copied == 0 || copied > MAX_FFMPEG_SINGLE_BINARY_BYTES {
                return Err(CoreError::Media(format!(
                    "解压 {target_name} 时体积超出安全上限。"
                )));
            }
            out.flush()?;
            Ok(())
        })();

        if let Err(err) = write_result {
            let _ = fs::remove_file(&temp_path);
            cleanup_staged(&staged_targets);
            return Err(err);
        }

        if let Err(err) = verify_pe_header(&temp_path, target_name) {
            let _ = fs::remove_file(&temp_path);
            cleanup_staged(&staged_targets);
            return Err(err);
        }

        staged_targets.push((target_name, temp_path, final_path));
    }

    if !staged_targets
        .iter()
        .any(|(name, _, _)| *name == "ffmpeg.exe")
    {
        cleanup_staged(&staged_targets);
        return Err(CoreError::Media(
            "FFmpeg 安装包中未找到 ffmpeg.exe 可执行文件。".to_string(),
        ));
    }

    let mut installed_ffmpeg: Option<PathBuf> = None;
    for (idx, (target_name, temp_path, final_path)) in staged_targets.iter().enumerate() {
        if let Err(err) = atomic_install_file(temp_path, final_path, target_name) {
            cleanup_staged(&staged_targets[idx + 1..]);
            return Err(err);
        }
        if *target_name == "ffmpeg.exe" {
            installed_ffmpeg = Some(final_path.clone());
        }
    }

    installed_ffmpeg.ok_or_else(|| {
        CoreError::Media("FFmpeg 安装包中未找到 ffmpeg.exe 可执行文件。".to_string())
    })
}

async fn resolve_expected_sha256(
    client: &reqwest::Client,
    release: &GitHubReleaseDto,
    asset: &GitHubReleaseAssetDto,
    sums_names: &[&str],
) -> Option<String> {
    if let Some(digest) = extract_sha256_from_asset_digest(asset.digest.as_deref()) {
        return Some(digest);
    }
    for sums_name in sums_names {
        let Some(sums_asset) = release.assets.iter().find(|a| {
            a.name.eq_ignore_ascii_case(sums_name) && is_https_url(&a.browser_download_url)
        }) else {
            continue;
        };
        let Ok(mut sums_resp) = client
            .get(&sums_asset.browser_download_url)
            .header(USER_AGENT, "Charkle-Windows/video-tools-installer")
            .timeout(Duration::from_secs(20))
            .send()
            .await
        else {
            continue;
        };
        if !sums_resp.url().scheme().eq_ignore_ascii_case("https")
            || !sums_resp.status().is_success()
        {
            continue;
        }
        if let Ok(text) = crate::net_safety::read_bounded_text(&mut sums_resp, 256 * 1024).await {
            if let Some(hash) = extract_sha256_from_sums_file(&text, &asset.name) {
                return Some(hash);
            }
        }
    }
    None
}

#[allow(clippy::too_many_arguments)]
async fn download_and_verify_release_asset<F>(
    client: &reqwest::Client,
    tool_id: &str,
    asset: &GitHubReleaseAssetDto,
    expected_sha256: &str,
    max_bytes: u64,
    dest_path: &Path,
    base_fraction: f64,
    span_fraction: f64,
    on_progress: &mut F,
) -> CoreResult<()>
where
    F: FnMut(VideoToolInstallProgress),
{
    on_progress(VideoToolInstallProgress {
        tool: tool_id.to_string(),
        phase: "downloading".to_string(),
        message: format!("正在下载 {}…", asset.name),
        downloaded_bytes: 0,
        total_bytes: asset.size,
        fraction: base_fraction,
    });

    let mut resp = client
        .get(&asset.browser_download_url)
        .header(USER_AGENT, "Charkle-Windows/video-tools-installer")
        .send()
        .await?;

    if !resp.url().scheme().eq_ignore_ascii_case("https") {
        return Err(CoreError::InvalidOperation(format!(
            "已拒绝非 HTTPS 的 {tool_id} 下载跳转地址。"
        )));
    }
    if !resp.status().is_success() {
        return Err(CoreError::Http {
            status_code: resp.status().as_u16(),
            message: format!("下载 {} 失败。", asset.name),
        });
    }

    let total_bytes = resp
        .content_length()
        .filter(|&len| len > 0)
        .unwrap_or(asset.size);
    if total_bytes > max_bytes {
        return Err(CoreError::Media(format!(
            "{} 超出安全下载体积上限。",
            asset.name
        )));
    }

    use tokio::io::AsyncWriteExt;

    let mut out_file = tokio::fs::File::create(dest_path).await?;
    let mut hasher = Sha256::new();
    let mut downloaded_bytes: u64 = 0;
    let mut last_emit: Option<Instant> = None;

    while let Some(chunk) = resp.chunk().await? {
        downloaded_bytes = downloaded_bytes.saturating_add(chunk.len() as u64);
        if downloaded_bytes > max_bytes {
            drop(out_file);
            let _ = tokio::fs::remove_file(dest_path).await;
            return Err(CoreError::Media(format!(
                "{} 超出安全下载体积上限。",
                asset.name
            )));
        }
        hasher.update(&chunk);
        out_file.write_all(&chunk).await?;

        let now = Instant::now();
        if last_emit
            .map(|prev| now.duration_since(prev) >= Duration::from_millis(90))
            .unwrap_or(true)
        {
            let effective_total = total_bytes.max(downloaded_bytes);
            let ratio = if effective_total > 0 {
                (downloaded_bytes as f64 / effective_total as f64).clamp(0.0, 1.0)
            } else {
                0.0
            };
            on_progress(VideoToolInstallProgress {
                tool: tool_id.to_string(),
                phase: "downloading".to_string(),
                message: format!("正在下载 {}…", asset.name),
                downloaded_bytes,
                total_bytes: effective_total,
                fraction: base_fraction + ratio * span_fraction * 0.85,
            });
            last_emit = Some(now);
        }
    }
    out_file.flush().await?;
    drop(out_file);

    on_progress(VideoToolInstallProgress {
        tool: tool_id.to_string(),
        phase: "verifying".to_string(),
        message: format!("正在校验 {} 完整性…", asset.name),
        downloaded_bytes,
        total_bytes: total_bytes.max(downloaded_bytes),
        fraction: base_fraction + span_fraction * 0.92,
    });

    let actual_sha256 = hex::encode(hasher.finalize());
    if !actual_sha256.eq_ignore_ascii_case(expected_sha256) {
        return Err(CoreError::Media(format!(
            "{} SHA-256 校验未通过，已拒绝安装。",
            asset.name
        )));
    }
    Ok(())
}

async fn fetch_github_release(
    client: &reqwest::Client,
    urls: &[String],
    label: &str,
) -> CoreResult<GitHubReleaseDto> {
    let mut last_err: Option<CoreError> = None;
    for url in urls {
        let resp = match client
            .get(url)
            .header(ACCEPT, "application/vnd.github+json")
            .header("X-GitHub-Api-Version", "2022-11-28")
            .header(USER_AGENT, "Charkle-Windows/video-tools-installer")
            .send()
            .await
        {
            Ok(r) => r,
            Err(e) => {
                last_err = Some(e.into());
                continue;
            }
        };
        if matches!(
            resp.status(),
            StatusCode::FORBIDDEN | StatusCode::TOO_MANY_REQUESTS
        ) {
            return Err(CoreError::Http {
                status_code: resp.status().as_u16(),
                message: "GitHub API 访问频率受限，请稍后再试。".to_string(),
            });
        }
        if !resp.status().is_success() {
            last_err = Some(CoreError::Http {
                status_code: resp.status().as_u16(),
                message: format!("查询 {label} 最新发布版本失败。"),
            });
            continue;
        }
        match resp.json::<GitHubReleaseDto>().await {
            Ok(dto) => return Ok(dto),
            Err(e) => {
                last_err = Some(CoreError::InvalidPayload(format!(
                    "解析 {label} 发布信息失败：{e}"
                )));
            }
        }
    }
    Err(last_err.unwrap_or_else(|| CoreError::Media(format!("无法获取 {label} 最新发布信息。"))))
}

/// Downloads, SHA-256 verifies, and installs `yt-dlp.exe` and `ffmpeg.exe` from official
/// GitHub Releases into `%LOCALAPPDATA%\Charkle\bin` (skipping tools already present unless
/// `force_reinstall` is true).
pub async fn install_video_download_tools_windows<F>(
    install_dir: Option<&Path>,
    force_reinstall: bool,
    mut on_progress: F,
) -> CoreResult<VideoToolsInstallResult>
where
    F: FnMut(VideoToolInstallProgress),
{
    let target_dir = install_dir
        .map(Path::to_path_buf)
        .unwrap_or_else(default_charkle_bin_dir);
    tokio::fs::create_dir_all(&target_dir).await?;

    let target_for_check = target_dir.clone();
    let (need_yt_dlp, need_ffmpeg) = tokio::task::spawn_blocking(move || {
        (
            force_reinstall || find_yt_dlp_binary_in(Some(&target_for_check)).is_none(),
            force_reinstall || find_ffmpeg_binary_in(Some(&target_for_check)).is_none(),
        )
    })
    .await
    .map_err(|e| CoreError::Media(format!("检测组件目录失败：{e}")))?;

    if !need_yt_dlp && !need_ffmpeg {
        let target_for_probe = target_dir.clone();
        let toolchain = tokio::task::spawn_blocking(move || {
            probe_video_download_toolchain_in(Some(&target_for_probe))
        })
        .await
        .unwrap_or_default();
        on_progress(VideoToolInstallProgress {
            tool: "all".to_string(),
            phase: "done".to_string(),
            message: "高清下载组件已就绪".to_string(),
            downloaded_bytes: 0,
            total_bytes: 0,
            fraction: 1.0,
        });
        return Ok(VideoToolsInstallResult {
            yt_dlp_version: toolchain.yt_dlp_version.clone(),
            ffmpeg_version: toolchain.ffmpeg_version.clone(),
            toolchain,
        });
    }

    let client = reqwest::Client::builder()
        .connect_timeout(Duration::from_secs(15))
        .timeout(Duration::from_secs(360))
        .dns_resolver(crate::net_safety::public_dns_resolver())
        .redirect(crate::net_safety::public_redirect_policy(8, true))
        .build()?;

    let staging_dir =
        std::env::temp_dir().join(format!("charkle-videotools-{}", Uuid::new_v4().simple()));
    tokio::fs::create_dir_all(&staging_dir).await?;

    let install_result = async {
        // Step 1: yt-dlp.exe (weight 0.0 -> 0.45 when both needed, or 0.0 -> 0.95 alone)
        if need_yt_dlp {
            let (base, span) = if need_ffmpeg {
                (0.02, 0.42)
            } else {
                (0.02, 0.92)
            };
            on_progress(VideoToolInstallProgress {
                tool: "yt-dlp".to_string(),
                phase: "checking".to_string(),
                message: "正在查询 yt-dlp 最新 Windows 版本…".to_string(),
                downloaded_bytes: 0,
                total_bytes: 0,
                fraction: base,
            });
            let release = fetch_github_release(
                &client,
                &[format!(
                    "https://api.github.com/repos/{YT_DLP_GITHUB_OWNER}/{YT_DLP_GITHUB_REPO}/releases/latest"
                )],
                "yt-dlp",
            )
            .await?;
            let asset = select_windows_yt_dlp_asset(&release.assets).ok_or_else(|| {
                CoreError::NotFound(format!(
                    "yt-dlp {} 中未找到 Windows yt-dlp.exe 安装包。",
                    release.tag_name
                ))
            })?;
            let expected_sha256 = resolve_expected_sha256(
                &client,
                &release,
                asset,
                &["SHA2-256SUMS", "SHA256SUMS"],
            )
            .await
            .ok_or_else(|| {
                CoreError::Media(
                    "未获取到 yt-dlp 官方 SHA-256 校验值，已拒绝安装未校验程序。".to_string(),
                )
            })?;

            let staged_exe = staging_dir.join("yt-dlp.exe");
            download_and_verify_release_asset(
                &client,
                "yt-dlp",
                asset,
                &expected_sha256,
                MAX_YT_DLP_BINARY_BYTES,
                &staged_exe,
                base + 0.03,
                span - 0.03,
                &mut on_progress,
            )
            .await?;
            let staged_for_install = staged_exe.clone();
            let target_for_yt = target_dir.clone();
            tokio::task::spawn_blocking(move || -> CoreResult<()> {
                verify_pe_header(&staged_for_install, "yt-dlp.exe")?;
                let dest_tmp =
                    target_for_yt.join(format!("yt-dlp.exe.{}.tmp", Uuid::new_v4().simple()));
                fs::copy(&staged_for_install, &dest_tmp)?;
                atomic_install_file(&dest_tmp, &target_for_yt.join("yt-dlp.exe"), "yt-dlp.exe")
            })
            .await
            .map_err(|e| CoreError::Media(format!("部署 yt-dlp 任务失败：{e}")))??;
        }

        // Step 2: FFmpeg Windows x64 static zip (weight 0.45 -> 0.96 when both needed, or 0.02 -> 0.96 alone)
        if need_ffmpeg {
            let (base, span) = if need_yt_dlp {
                (0.46, 0.50)
            } else {
                (0.02, 0.94)
            };
            on_progress(VideoToolInstallProgress {
                tool: "ffmpeg".to_string(),
                phase: "checking".to_string(),
                message: "正在查询 FFmpeg 最新 Windows 构建…".to_string(),
                downloaded_bytes: 0,
                total_bytes: 0,
                fraction: base,
            });
            let release = fetch_github_release(
                &client,
                &[
                    format!(
                        "https://api.github.com/repos/{FFMPEG_GITHUB_OWNER}/{FFMPEG_GITHUB_REPO}/releases/tags/latest"
                    ),
                    format!(
                        "https://api.github.com/repos/{FFMPEG_GITHUB_OWNER}/{FFMPEG_GITHUB_REPO}/releases/latest"
                    ),
                ],
                "FFmpeg",
            )
            .await?;
            let asset = select_windows_ffmpeg_asset(&release.assets).ok_or_else(|| {
                CoreError::NotFound("未在 FFmpeg 发布列表中找到适用的 Windows x64 构建包。".to_string())
            })?;
            let expected_sha256 = resolve_expected_sha256(
                &client,
                &release,
                asset,
                &["checksums.sha256", "SHA2-256SUMS", "SHA256SUMS"],
            )
            .await
            .ok_or_else(|| {
                CoreError::Media(
                    "未获取到 FFmpeg 官方 SHA-256 校验值，已拒绝安装未校验程序。".to_string(),
                )
            })?;

            let staged_zip = staging_dir.join("ffmpeg-win64.zip");
            download_and_verify_release_asset(
                &client,
                "ffmpeg",
                asset,
                &expected_sha256,
                MAX_FFMPEG_ARCHIVE_BYTES,
                &staged_zip,
                base + 0.03,
                span * 0.84,
                &mut on_progress,
            )
            .await?;

            on_progress(VideoToolInstallProgress {
                tool: "ffmpeg".to_string(),
                phase: "extracting".to_string(),
                message: "正在解压并部署 FFmpeg…".to_string(),
                downloaded_bytes: asset.size,
                total_bytes: asset.size,
                fraction: (base + span * 0.92).min(0.96),
            });

            let zip_for_extract = staged_zip.clone();
            let dir_for_extract = target_dir.clone();
            tokio::task::spawn_blocking(move || {
                extract_ffmpeg_zip_to_dir(&zip_for_extract, &dir_for_extract)
            })
            .await
            .map_err(|e| CoreError::Media(format!("解压 FFmpeg 任务失败：{e}")))??;
        }

        Ok::<(), CoreError>(())
    }
    .await;

    let _ = tokio::fs::remove_dir_all(&staging_dir).await;
    install_result?;

    let target_for_probe = target_dir.clone();
    let toolchain = tokio::task::spawn_blocking(move || {
        probe_video_download_toolchain_in(Some(&target_for_probe))
    })
    .await
    .unwrap_or_default();

    on_progress(VideoToolInstallProgress {
        tool: "all".to_string(),
        phase: "done".to_string(),
        message: "高清下载组件安装完成".to_string(),
        downloaded_bytes: 0,
        total_bytes: 0,
        fraction: 1.0,
    });

    Ok(VideoToolsInstallResult {
        yt_dlp_version: toolchain.yt_dlp_version.clone(),
        ffmpeg_version: toolchain.ffmpeg_version.clone(),
        toolchain,
    })
}

#[cfg(test)]
mod tests {
    use super::*;
    use zip::write::SimpleFileOptions;

    fn sample_asset(name: &str, url: &str) -> GitHubReleaseAssetDto {
        GitHubReleaseAssetDto {
            name: name.to_string(),
            browser_download_url: url.to_string(),
            size: 1024,
            content_type: Some("application/octet-stream".to_string()),
            digest: None,
        }
    }

    #[test]
    fn selects_official_windows_yt_dlp_and_prefers_lgpl_ffmpeg_static() {
        let yt_assets = vec![
            sample_asset(
                "yt-dlp_linux",
                "https://github.com/yt-dlp/yt-dlp/releases/download/2026.01.01/yt-dlp_linux",
            ),
            sample_asset(
                "yt-dlp.exe",
                "https://github.com/yt-dlp/yt-dlp/releases/download/2026.01.01/yt-dlp.exe",
            ),
        ];
        let picked_yt = select_windows_yt_dlp_asset(&yt_assets).expect("yt-dlp.exe");
        assert_eq!(picked_yt.name, "yt-dlp.exe");

        let ff_assets = vec![
            sample_asset(
                "ffmpeg-master-latest-win64-gpl-shared.zip",
                "https://github.com/yt-dlp/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-gpl-shared.zip",
            ),
            sample_asset(
                "ffmpeg-master-latest-win64-gpl.zip",
                "https://github.com/yt-dlp/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-gpl.zip",
            ),
            sample_asset(
                "ffmpeg-master-latest-win64-lgpl.zip",
                "https://github.com/yt-dlp/FFmpeg-Builds/releases/download/latest/ffmpeg-master-latest-win64-lgpl.zip",
            ),
        ];
        let picked_ff = select_windows_ffmpeg_asset(&ff_assets).expect("ffmpeg zip");
        assert_eq!(picked_ff.name, "ffmpeg-master-latest-win64-lgpl.zip");
    }

    #[test]
    fn extracts_ffmpeg_zip_safely_and_verifies_pe_header() {
        let tmp = tempfile::tempdir().expect("tempdir");
        let zip_path = tmp.path().join("ffmpeg.zip");
        {
            let file = File::create(&zip_path).expect("create zip");
            let mut writer = zip::ZipWriter::new(file);
            writer
                .start_file(
                    "ffmpeg-master-latest-win64-lgpl/bin/ffmpeg.exe",
                    SimpleFileOptions::default(),
                )
                .unwrap();
            writer.write_all(b"MZfake-ffmpeg-pe-binary").unwrap();
            writer
                .start_file(
                    "ffmpeg-master-latest-win64-lgpl/bin/ffprobe.exe",
                    SimpleFileOptions::default(),
                )
                .unwrap();
            writer.write_all(b"MZfake-ffprobe-pe-binary").unwrap();
            writer
                .start_file(
                    "ffmpeg-master-latest-win64-lgpl/LICENSE.txt",
                    SimpleFileOptions::default(),
                )
                .unwrap();
            writer.write_all(b"LGPL").unwrap();
            writer.finish().unwrap();
        }

        let install_dir = tmp.path().join("bin");
        let extracted = extract_ffmpeg_zip_to_dir(&zip_path, &install_dir).expect("extract");
        assert_eq!(extracted, install_dir.join("ffmpeg.exe"));
        assert!(install_dir.join("ffmpeg.exe").is_file());
        assert!(install_dir.join("ffprobe.exe").is_file());
        assert!(!install_dir.join("LICENSE.txt").exists());
    }

    #[test]
    fn rejects_non_pe_ffmpeg_binary() {
        let tmp = tempfile::tempdir().expect("tempdir");
        let zip_path = tmp.path().join("bad-ffmpeg.zip");
        {
            let file = File::create(&zip_path).expect("create zip");
            let mut writer = zip::ZipWriter::new(file);
            writer
                .start_file("ffmpeg/bin/ffmpeg.exe", SimpleFileOptions::default())
                .unwrap();
            writer.write_all(b"NOT_A_PE_FILE").unwrap();
            writer.finish().unwrap();
        }
        let err = extract_ffmpeg_zip_to_dir(&zip_path, &tmp.path().join("bin"))
            .expect_err("must reject non-PE");
        assert!(err.to_string().contains("可执行文件头"));
    }
}
