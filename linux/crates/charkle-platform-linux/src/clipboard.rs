//! Linux clipboard read/write (PNG, files, URL, color hex, text) and background change listener.

use std::borrow::Cow;
use std::collections::hash_map::DefaultHasher;
use std::hash::{Hash, Hasher};
use std::io::Cursor;
use std::path::{Path, PathBuf};
use std::process::{Command, Stdio};
use std::sync::atomic::{AtomicBool, AtomicU32, Ordering};
use std::sync::Arc;
use std::time::Duration;

use image::{GenericImageView, ImageFormat};
use serde::{Deserialize, Serialize};

use crate::{detect_display_server, DisplayServer};

static CLIPBOARD_SEQ: AtomicU32 = AtomicU32::new(1);

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", rename_all = "camelCase")]
pub enum ClipboardSnapshot {
    ImagePng {
        png_bytes: Vec<u8>,
        width: u32,
        height: u32,
    },
    FilePaths {
        paths: Vec<PathBuf>,
    },
    Url {
        url: String,
    },
    ColorHex {
        hex: String,
    },
    Text {
        text: String,
    },
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipboardPreview {
    pub kind: String,
    pub label: String,
    pub url: Option<String>,
    pub hex: Option<String>,
    pub file_count: usize,
    pub is_social_or_github_url: bool,
}

#[derive(Debug, Clone)]
pub struct SingleClipboardImage {
    pub dib_bytes: Vec<u8>,
    pub png_bytes: Option<Vec<u8>>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ClipboardWriteOutcome {
    Written { count: usize, sequence_number: u32 },
    SupersededByExternal,
}

pub struct ClipboardListenerHandle {
    stop: Arc<AtomicBool>,
    join: Option<std::thread::JoinHandle<()>>,
}

impl Drop for ClipboardListenerHandle {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(j) = self.join.take() {
            let _ = j.join();
        }
    }
}

pub fn clipboard_sequence_number() -> u32 {
    CLIPBOARD_SEQ.load(Ordering::SeqCst)
}

pub fn classify_clipboard_text(raw: &str) -> Option<ClipboardSnapshot> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    if (trimmed.starts_with("http://") || trimmed.starts_with("https://"))
        && !trimmed.contains(char::is_whitespace)
    {
        return Some(ClipboardSnapshot::Url {
            url: trimmed.to_string(),
        });
    }
    if trimmed.starts_with('#')
        && (trimmed.len() == 4 || trimmed.len() == 7 || trimmed.len() == 9)
        && trimmed[1..].chars().all(|c| c.is_ascii_hexdigit())
    {
        return Some(ClipboardSnapshot::ColorHex {
            hex: trimmed.to_ascii_uppercase(),
        });
    }
    Some(ClipboardSnapshot::Text {
        text: trimmed.to_string(),
    })
}

fn is_social_or_github(url_str: &str) -> bool {
    let lower = url_str.to_ascii_lowercase();
    [
        "github.com",
        "x.com",
        "twitter.com",
        "pixiv.net",
        "bsky.app",
        "threads.net",
        "instagram.com",
        "xiaohongshu.com",
        "douyin.com",
        "pinterest.com",
        "bilibili.com",
        "youtube.com",
        "youtu.be",
    ]
    .iter()
    .any(|domain| lower.contains(domain))
}

fn preview_from_snapshot(snap: &ClipboardSnapshot) -> ClipboardPreview {
    match snap {
        ClipboardSnapshot::ImagePng { width, height, .. } => ClipboardPreview {
            kind: "image".to_string(),
            label: format!("Image ({width}×{height})"),
            url: None,
            hex: None,
            file_count: 0,
            is_social_or_github_url: false,
        },
        ClipboardSnapshot::FilePaths { paths } => ClipboardPreview {
            kind: "files".to_string(),
            label: format!("{} file(s)", paths.len()),
            url: None,
            hex: None,
            file_count: paths.len(),
            is_social_or_github_url: false,
        },
        ClipboardSnapshot::Url { url } => ClipboardPreview {
            kind: "url".to_string(),
            label: url.clone(),
            url: Some(url.clone()),
            hex: None,
            file_count: 0,
            is_social_or_github_url: is_social_or_github(url),
        },
        ClipboardSnapshot::ColorHex { hex } => ClipboardPreview {
            kind: "color".to_string(),
            label: hex.clone(),
            url: None,
            hex: Some(hex.clone()),
            file_count: 0,
            is_social_or_github_url: false,
        },
        ClipboardSnapshot::Text { text } => {
            let short: String = text.chars().take(64).collect();
            ClipboardPreview {
                kind: "text".to_string(),
                label: short,
                url: None,
                hex: None,
                file_count: 0,
                is_social_or_github_url: false,
            }
        }
    }
}

pub fn read_clipboard_file_paths() -> Vec<PathBuf> {
    let raw = match detect_display_server() {
        DisplayServer::Wayland => Command::new("wl-paste")
            .args(["--no-newline", "--type", "text/uri-list"])
            .output()
            .ok()
            .filter(|o| o.status.success())
            .map(|o| String::from_utf8_lossy(&o.stdout).to_string()),
        _ => Command::new("xclip")
            .args(["-o", "-selection", "clipboard", "-t", "text/uri-list"])
            .output()
            .ok()
            .filter(|o| o.status.success())
            .map(|o| String::from_utf8_lossy(&o.stdout).to_string()),
    };

    let Some(list) = raw else {
        return Vec::new();
    };
    list.lines()
        .filter_map(|line| {
            let trimmed = line.trim();
            if trimmed.is_empty() || trimmed.starts_with('#') {
                return None;
            }
            url::Url::parse(trimmed)
                .ok()
                .and_then(|u| u.to_file_path().ok())
                .filter(|p| p.exists())
        })
        .collect()
}

pub fn read_current_clipboard() -> Result<Option<ClipboardSnapshot>, String> {
    let files = read_clipboard_file_paths();
    if !files.is_empty() {
        return Ok(Some(ClipboardSnapshot::FilePaths { paths: files }));
    }

    let mut cb = match arboard::Clipboard::new() {
        Ok(cb) => cb,
        Err(_) => return Ok(None),
    };

    if let Ok(img) = cb.get_image() {
        let width = img.width as u32;
        let height = img.height as u32;
        if let Some(rgba) = image::RgbaImage::from_raw(width, height, img.bytes.into_owned()) {
            let mut png = Cursor::new(Vec::new());
            if image::DynamicImage::ImageRgba8(rgba)
                .write_to(&mut png, ImageFormat::Png)
                .is_ok()
            {
                return Ok(Some(ClipboardSnapshot::ImagePng {
                    png_bytes: png.into_inner(),
                    width,
                    height,
                }));
            }
        }
    }

    if let Ok(text) = cb.get_text() {
        return Ok(classify_clipboard_text(&text));
    }

    Ok(None)
}

pub fn read_current_clipboard_preview() -> Result<Option<ClipboardPreview>, String> {
    Ok(read_current_clipboard()?.map(|s| preview_from_snapshot(&s)))
}

pub fn write_png_to_clipboard(png_bytes: &[u8]) -> Result<(), String> {
    let img =
        image::load_from_memory(png_bytes).map_err(|e| format!("Invalid PNG bytes: {e}"))?;
    let (w, h) = img.dimensions();
    let rgba = img.to_rgba8().into_raw();
    let mut cb = arboard::Clipboard::new().map_err(|e| format!("Clipboard unavailable: {e}"))?;
    cb.set_image(arboard::ImageData {
        width: w as usize,
        height: h as usize,
        bytes: Cow::Owned(rgba),
    })
    .map_err(|e| format!("Failed to write PNG to clipboard: {e}"))?;
    CLIPBOARD_SEQ.fetch_add(1, Ordering::SeqCst);
    Ok(())
}

pub fn prepare_single_clipboard_image(path: &Path) -> Option<SingleClipboardImage> {
    let bytes = std::fs::read(path).ok()?;
    let img = image::load_from_memory(&bytes).ok()?;
    let mut png = Cursor::new(Vec::new());
    img.write_to(&mut png, ImageFormat::Png).ok()?;
    Some(SingleClipboardImage {
        dib_bytes: Vec::new(),
        png_bytes: Some(png.into_inner()),
    })
}

pub fn copy_files_to_clipboard_checked(
    paths: &[PathBuf],
    expected_sequence: Option<u32>,
    single_image: Option<&SingleClipboardImage>,
) -> Result<ClipboardWriteOutcome, String> {
    let existing: Vec<PathBuf> = paths.iter().filter(|p| p.is_file()).cloned().collect();
    if existing.is_empty() {
        return Err("No cached local files available to copy".to_string());
    }
    if let Some(expected) = expected_sequence {
        if clipboard_sequence_number() != expected {
            return Ok(ClipboardWriteOutcome::SupersededByExternal);
        }
    }

    let uri_list = crate::drag_out::encode_uri_list(&existing);
    let copied_via_cli = match detect_display_server() {
        DisplayServer::Wayland => pipe_to_cmd("wl-copy", &["--type", "text/uri-list"], &uri_list),
        _ => pipe_to_cmd(
            "xclip",
            &["-i", "-selection", "clipboard", "-t", "text/uri-list"],
            &uri_list,
        ),
    };

    if !copied_via_cli {
        if let Some(png) = single_image.and_then(|s| s.png_bytes.as_deref()) {
            write_png_to_clipboard(png)?;
        } else {
            let mut cb = arboard::Clipboard::new()
                .map_err(|e| format!("Clipboard unavailable: {e}"))?;
            cb.set_text(uri_list)
                .map_err(|e| format!("Failed to copy paths to clipboard: {e}"))?;
        }
    }

    let seq = CLIPBOARD_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
    Ok(ClipboardWriteOutcome::Written {
        count: existing.len(),
        sequence_number: seq,
    })
}

pub fn copy_files_to_clipboard(paths: &[PathBuf]) -> Result<usize, String> {
    match copy_files_to_clipboard_checked(paths, None, None)? {
        ClipboardWriteOutcome::Written { count, .. } => Ok(count),
        ClipboardWriteOutcome::SupersededByExternal => Ok(0),
    }
}

fn pipe_to_cmd(bin: &str, args: &[&str], input: &str) -> bool {
    use std::io::Write;
    let Ok(mut child) = Command::new(bin)
        .args(args)
        .stdin(Stdio::piped())
        .stdout(Stdio::null())
        .stderr(Stdio::null())
        .spawn()
    else {
        return false;
    };
    if let Some(mut stdin) = child.stdin.take() {
        let _ = stdin.write_all(input.as_bytes());
    }
    child.wait().map(|s| s.success()).unwrap_or(false)
}

pub fn sample_async_drop_modifier_override(
) -> Option<charkle_types::models::core::LocalImportMode> {
    None
}

fn hash_preview(preview: &ClipboardPreview) -> u64 {
    let mut h = DefaultHasher::new();
    preview.kind.hash(&mut h);
    preview.label.hash(&mut h);
    preview.file_count.hash(&mut h);
    h.finish()
}

pub fn start_clipboard_listener_with_sequence<F, S>(
    on_update: F,
    on_sequence_changed: S,
) -> ClipboardListenerHandle
where
    F: Fn(ClipboardPreview) + Send + Sync + 'static,
    S: Fn(u32) + Send + Sync + 'static,
{
    let stop = Arc::new(AtomicBool::new(false));
    let stop_bg = Arc::clone(&stop);

    let join = std::thread::Builder::new()
        .name("charkle-linux-clipboard".to_string())
        .spawn(move || {
            let mut last_hash: Option<u64> = None;
            while !stop_bg.load(Ordering::Relaxed) {
                if let Ok(Some(preview)) = read_current_clipboard_preview() {
                    let h = hash_preview(&preview);
                    if last_hash != Some(h) {
                        last_hash = Some(h);
                        let seq = CLIPBOARD_SEQ.fetch_add(1, Ordering::SeqCst) + 1;
                        on_sequence_changed(seq);
                        on_update(preview);
                    }
                }
                std::thread::sleep(Duration::from_millis(800));
            }
        })
        .ok();

    ClipboardListenerHandle { stop, join }
}
