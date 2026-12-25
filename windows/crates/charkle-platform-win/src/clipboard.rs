//! Windows Clipboard collector & live `AddClipboardFormatListener` watcher (`clipboard.rs`).
//!
//! Detects images (`CF_DIB`), file drops (`CF_HDROP`), URLs (including X/Threads/Bluesky/GitHub),
//! `#RRGGBB` color hexes, and text snippets without polling.

#![allow(unsafe_code)]

use std::io::Cursor;
use std::path::{Path, PathBuf};
#[cfg(not(target_os = "windows"))]
use std::sync::atomic::AtomicU32;
use std::sync::atomic::{AtomicIsize, Ordering};
use std::sync::Arc;

use charkle_media::resolvers::{GitHubRepoURLParser, SocialPostURLParser, WebURLParser};
use image::{DynamicImage, ImageFormat, RgbaImage};
use serde::{Deserialize, Serialize};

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

/// Summary DTO safe to send over IPC to Shelf / Main UI without transferring large image bytes.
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

impl ClipboardSnapshot {
    pub fn to_preview(&self) -> ClipboardPreview {
        match self {
            ClipboardSnapshot::ImagePng { width, height, .. } => ClipboardPreview {
                kind: "image".to_string(),
                label: format!("剪贴板图片 ({width} × {height})"),
                url: None,
                hex: None,
                file_count: 0,
                is_social_or_github_url: false,
            },
            ClipboardSnapshot::FilePaths { paths } => ClipboardPreview {
                kind: "files".to_string(),
                label: if paths.len() == 1 {
                    paths[0]
                        .file_name()
                        .map(|n| n.to_string_lossy().into_owned())
                        .unwrap_or_else(|| "1 个文件".to_string())
                } else {
                    format!("{} 个剪贴板文件", paths.len())
                },
                url: None,
                hex: None,
                file_count: paths.len(),
                is_social_or_github_url: false,
            },
            ClipboardSnapshot::Url { url } => {
                let is_rich = is_directly_parsable_rich_url(url);
                ClipboardPreview {
                    kind: "url".to_string(),
                    label: url.clone(),
                    url: Some(url.clone()),
                    hex: None,
                    file_count: 0,
                    is_social_or_github_url: is_rich,
                }
            }
            ClipboardSnapshot::ColorHex { hex } => ClipboardPreview {
                kind: "color".to_string(),
                label: format!("色卡 {hex}"),
                url: None,
                hex: Some(hex.clone()),
                file_count: 0,
                is_social_or_github_url: false,
            },
            ClipboardSnapshot::Text { text } => {
                let single_line: String =
                    text.lines().next().unwrap_or("").chars().take(48).collect();
                ClipboardPreview {
                    kind: "text".to_string(),
                    label: if single_line.is_empty() {
                        "剪贴板文本".to_string()
                    } else {
                        single_line
                    },
                    url: None,
                    hex: None,
                    file_count: 0,
                    is_social_or_github_url: false,
                }
            }
        }
    }
}

fn is_directly_parsable_rich_url(candidate: &str) -> bool {
    SocialPostURLParser::extract_post_url(candidate).is_some()
        || GitHubRepoURLParser::extract_repo_url(candidate).is_some()
}

fn extract_embedded_rich_url(raw: &str) -> Option<String> {
    SocialPostURLParser::extract_post_url(raw)
        .or_else(|| GitHubRepoURLParser::extract_repo_url(raw))
        .map(|u| u.to_string())
}

/// Classifies plain clipboard text into a URL, `#RRGGBB` color swatch, or text snippet.
pub fn classify_clipboard_text(raw: &str) -> Option<ClipboardSnapshot> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }

    // Color hex (`#RRGGBB`)
    let hex_candidate = trimmed.strip_prefix('#').unwrap_or(trimmed);
    if trimmed.starts_with('#')
        && hex_candidate.len() == 6
        && hex_candidate.chars().all(|c| c.is_ascii_hexdigit())
    {
        return Some(ClipboardSnapshot::ColorHex {
            hex: format!("#{}", hex_candidate.to_ascii_uppercase()),
        });
    }

    // Single-line or short share-copy web URL parsed via canonical `WebURLParser`
    // (accepts case-insensitive http(s), standalone `www.`, balanced parens, and <= 320 chars / <= 5 lines
    // share text while rejecting long prose, bare filenames, and local `localhost` dev URLs).
    if let Some(url) = WebURLParser::extract_web_url(trimmed, true) {
        let raw_host = url.host_str().unwrap_or("");
        let host = raw_host.trim().trim_end_matches('.').to_ascii_lowercase();
        if host.contains('.')
            && !host.starts_with('.')
            && host != "localhost"
            && host != "metadata.google.internal"
            && !host.ends_with(".localhost")
            && !host.ends_with(".local")
            && !host.ends_with(".localdomain")
            && !host.ends_with(".internal")
            && !host.ends_with(".home.arpa")
        {
            return Some(ClipboardSnapshot::Url {
                url: url.to_string(),
            });
        }
    }

    // Embedded X/Threads/Bluesky/GitHub URL inside a share snippet (parity with macOS ClipboardCollector)
    if let Some(url) = extract_embedded_rich_url(trimmed) {
        return Some(ClipboardSnapshot::Url { url });
    }

    Some(ClipboardSnapshot::Text {
        text: trimmed.to_string(),
    })
}

/// Converts a Windows `CF_DIB` (`BITMAPINFOHEADER` + BGR/BGRA pixel payload) into PNG bytes.
pub fn dib_bytes_to_png(dib: &[u8]) -> Result<(Vec<u8>, u32, u32), String> {
    if dib.len() < 40 {
        return Err("CF_DIB buffer smaller than BITMAPINFOHEADER".to_string());
    }
    let header_size = u32::from_le_bytes([dib[0], dib[1], dib[2], dib[3]]) as usize;
    let width_i = i32::from_le_bytes([dib[4], dib[5], dib[6], dib[7]]);
    let height_i = i32::from_le_bytes([dib[8], dib[9], dib[10], dib[11]]);
    let bit_count = u16::from_le_bytes([dib[14], dib[15]]);
    let compression = u32::from_le_bytes([dib[16], dib[17], dib[18], dib[19]]);
    let clr_used = u32::from_le_bytes([dib[32], dib[33], dib[34], dib[35]]) as usize;

    if header_size < 40 || width_i <= 0 || height_i == 0 {
        return Err("Invalid DIB dimensions".to_string());
    }
    let width = width_i as u32;
    let height = height_i.unsigned_abs();
    if width > 16_384 || height > 16_384 {
        return Err("DIB dimensions exceed safe maximum".to_string());
    }
    let top_down = height_i < 0;

    // Only BI_RGB (0) and BI_BITFIELDS (3) uncompressed layouts are supported.
    if compression != 0 && compression != 3 {
        return Err(format!("Unsupported DIB compression: {compression}"));
    }
    let extra_masks = if compression == 3 && header_size == 40 {
        12usize
    } else {
        0usize
    };
    let palette_bytes = if bit_count <= 8 {
        let entries = if clr_used > 0 {
            clr_used
        } else {
            1usize.checked_shl(bit_count as u32).unwrap_or(0)
        };
        entries
            .checked_mul(4)
            .ok_or_else(|| "DIB palette overflow".to_string())?
    } else {
        clr_used
            .checked_mul(4)
            .ok_or_else(|| "DIB palette overflow".to_string())?
    };
    let pixel_offset = header_size
        .checked_add(extra_masks)
        .and_then(|v| v.checked_add(palette_bytes))
        .ok_or_else(|| "CF_DIB pixel offset overflow".to_string())?;
    if pixel_offset >= dib.len() {
        return Err("CF_DIB pixel offset out of range".to_string());
    }
    let pixels = &dib[pixel_offset..];

    let rgba_len = (width as usize)
        .checked_mul(height as usize)
        .and_then(|px| px.checked_mul(4))
        .ok_or_else(|| "DIB pixel buffer overflow".to_string())?;
    let mut rgba = vec![0u8; rgba_len];
    match bit_count {
        32 => {
            let row_stride = (width as usize) * 4;
            if pixels.len() < row_stride * (height as usize) {
                return Err("Truncated 32-bit DIB payload".to_string());
            }
            let mut any_alpha = false;
            for y in 0..(height as usize) {
                let src_y = if top_down {
                    y
                } else {
                    (height as usize) - 1 - y
                };
                let src_row = &pixels[src_y * row_stride..(src_y + 1) * row_stride];
                let dst_row = &mut rgba[y * row_stride..(y + 1) * row_stride];
                for (s, d) in src_row.chunks_exact(4).zip(dst_row.chunks_exact_mut(4)) {
                    d[0] = s[2];
                    d[1] = s[1];
                    d[2] = s[0];
                    d[3] = s[3];
                    if s[3] != 0 {
                        any_alpha = true;
                    }
                }
            }
            if !any_alpha {
                for px in rgba.chunks_exact_mut(4) {
                    px[3] = 255;
                }
            }
        }
        24 => {
            let row_stride = ((width as usize) * 3 + 3) & !3;
            if pixels.len() < row_stride * (height as usize) {
                return Err("Truncated 24-bit DIB payload".to_string());
            }
            for y in 0..(height as usize) {
                let src_y = if top_down {
                    y
                } else {
                    (height as usize) - 1 - y
                };
                let src_row =
                    &pixels[src_y * row_stride..src_y * row_stride + (width as usize) * 3];
                let dst_row = &mut rgba[y * (width as usize) * 4..(y + 1) * (width as usize) * 4];
                for (s, d) in src_row.chunks_exact(3).zip(dst_row.chunks_exact_mut(4)) {
                    d[0] = s[2];
                    d[1] = s[1];
                    d[2] = s[0];
                    d[3] = 255;
                }
            }
        }
        other => return Err(format!("Unsupported DIB bit depth: {other}")),
    }

    let img = RgbaImage::from_raw(width, height, rgba)
        .ok_or_else(|| "Failed to assemble RGBA image from DIB".to_string())?;
    let mut png = Vec::new();
    DynamicImage::ImageRgba8(img)
        .write_to(&mut Cursor::new(&mut png), ImageFormat::Png)
        .map_err(|e| format!("Failed to encode clipboard PNG: {e}"))?;
    Ok((png, width, height))
}

#[cfg(target_os = "windows")]
unsafe fn open_clipboard_with_retry() -> Result<(), String> {
    use windows::Win32::System::DataExchange::OpenClipboard;

    let mut last_err = String::new();
    for attempt in 0..5 {
        match OpenClipboard(None) {
            Ok(()) => return Ok(()),
            Err(err) => {
                last_err = format!("OpenClipboard failed: {err}");
                if attempt < 4 {
                    std::thread::sleep(std::time::Duration::from_millis(10));
                }
            }
        }
    }
    Err(last_err)
}

/// Reads the current Windows clipboard snapshot (`CF_HDROP` -> `"PNG"` -> `CF_DIB` -> `CF_UNICODETEXT`).
#[cfg(target_os = "windows")]
pub fn read_current_clipboard() -> Result<Option<ClipboardSnapshot>, String> {
    use windows::core::w;
    use windows::Win32::Foundation::HGLOBAL;
    use windows::Win32::System::DataExchange::{
        CloseClipboard, GetClipboardData, IsClipboardFormatAvailable, RegisterClipboardFormatW,
    };
    use windows::Win32::System::Memory::{GlobalLock, GlobalSize, GlobalUnlock};
    use windows::Win32::System::Ole::{CF_DIB, CF_HDROP, CF_UNICODETEXT};
    use windows::Win32::UI::Shell::{DragQueryFileW, HDROP};

    struct ClipboardGuard;
    impl Drop for ClipboardGuard {
        fn drop(&mut self) {
            unsafe {
                let _ = CloseClipboard();
            }
        }
    }

    struct GlobalLockGuard(HGLOBAL);
    impl Drop for GlobalLockGuard {
        fn drop(&mut self) {
            unsafe {
                let _ = GlobalUnlock(self.0);
            }
        }
    }

    // SAFETY: Standard Win32 clipboard lock guarded by RAII `ClipboardGuard`.
    unsafe {
        if open_clipboard_with_retry().is_err() {
            return Ok(None);
        }
        let _clip_guard = ClipboardGuard;

        // 1. File drop list (CF_HDROP)
        if IsClipboardFormatAvailable(CF_HDROP.0 as u32).is_ok() {
            if let Ok(handle) = GetClipboardData(CF_HDROP.0 as u32) {
                let hdrop = HDROP(handle.0);
                let count = DragQueryFileW(hdrop, 0xFFFF_FFFF, None);
                let mut paths = Vec::with_capacity(count as usize);
                for idx in 0..count {
                    let needed = DragQueryFileW(hdrop, idx, None);
                    if needed > 0 {
                        let mut buf = vec![0u16; (needed as usize) + 1];
                        let written = DragQueryFileW(hdrop, idx, Some(&mut buf));
                        if written > 0 {
                            paths.push(PathBuf::from(String::from_utf16_lossy(
                                &buf[..written as usize],
                            )));
                        }
                    }
                }
                if !paths.is_empty() {
                    return Ok(Some(ClipboardSnapshot::FilePaths { paths }));
                }
            }
        }

        // 2. Registered "PNG" clipboard format (preserves transparency from Figma / Chrome / Electron)
        let png_fmt = RegisterClipboardFormatW(w!("PNG"));
        if png_fmt != 0 && IsClipboardFormatAvailable(png_fmt).is_ok() {
            if let Ok(handle) = GetClipboardData(png_fmt) {
                let hglobal = HGLOBAL(handle.0);
                let size = GlobalSize(hglobal);
                if (24..=64 * 1024 * 1024).contains(&size) {
                    let ptr = GlobalLock(hglobal);
                    if !ptr.is_null() {
                        let _lock = GlobalLockGuard(hglobal);
                        let slice = std::slice::from_raw_parts(ptr as *const u8, size);
                        if slice.starts_with(b"\x89PNG\r\n\x1a\n") {
                            if let Ok(reader) =
                                image::ImageReader::new(Cursor::new(slice)).with_guessed_format()
                            {
                                if let Ok((width, height)) = reader.into_dimensions() {
                                    if width > 0
                                        && height > 0
                                        && width <= 16_384
                                        && height <= 16_384
                                    {
                                        return Ok(Some(ClipboardSnapshot::ImagePng {
                                            png_bytes: slice.to_vec(),
                                            width,
                                            height,
                                        }));
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }

        // 3. Bitmap image (CF_DIB)
        if IsClipboardFormatAvailable(CF_DIB.0 as u32).is_ok() {
            if let Ok(handle) = GetClipboardData(CF_DIB.0 as u32) {
                let hglobal = HGLOBAL(handle.0);
                let size = GlobalSize(hglobal);
                if (40..=128 * 1024 * 1024).contains(&size) {
                    let ptr = GlobalLock(hglobal);
                    if !ptr.is_null() {
                        let _lock = GlobalLockGuard(hglobal);
                        let slice = std::slice::from_raw_parts(ptr as *const u8, size);
                        if let Ok((png_bytes, width, height)) = dib_bytes_to_png(slice) {
                            return Ok(Some(ClipboardSnapshot::ImagePng {
                                png_bytes,
                                width,
                                height,
                            }));
                        }
                    }
                }
            }
        }

        // 4. Unicode text / URL / Hex color (CF_UNICODETEXT)
        const MAX_CLIPBOARD_UTF16_BYTES: usize = 4 * 1024 * 1024;
        if IsClipboardFormatAvailable(CF_UNICODETEXT.0 as u32).is_ok() {
            if let Ok(handle) = GetClipboardData(CF_UNICODETEXT.0 as u32) {
                let hglobal = HGLOBAL(handle.0);
                let size = GlobalSize(hglobal);
                if size >= 2 {
                    let bounded_bytes = size.min(MAX_CLIPBOARD_UTF16_BYTES);
                    let ptr = GlobalLock(hglobal);
                    if !ptr.is_null() {
                        let _lock = GlobalLockGuard(hglobal);
                        let units =
                            std::slice::from_raw_parts(ptr as *const u16, bounded_bytes / 2);
                        let len = units.iter().position(|&c| c == 0).unwrap_or(units.len());
                        let text = String::from_utf16_lossy(&units[..len]);
                        return Ok(classify_clipboard_text(&text));
                    }
                }
            }
        }

        Ok(None)
    }
}

#[cfg(not(target_os = "windows"))]
pub fn read_current_clipboard() -> Result<Option<ClipboardSnapshot>, String> {
    Ok(None)
}

/// Parses `(width, height)` directly from a `CF_DIB` `BITMAPINFOHEADER` (40 bytes) without
/// copying pixel buffers or running PNG compression.
pub fn parse_dib_dimensions(dib: &[u8]) -> Option<(u32, u32)> {
    if dib.len() < 40 {
        return None;
    }
    let header_size = u32::from_le_bytes([dib[0], dib[1], dib[2], dib[3]]) as usize;
    let width_i = i32::from_le_bytes([dib[4], dib[5], dib[6], dib[7]]);
    let height_i = i32::from_le_bytes([dib[8], dib[9], dib[10], dib[11]]);
    if header_size < 40 || width_i <= 0 || height_i == 0 {
        return None;
    }
    let width = width_i as u32;
    let height = height_i.unsigned_abs();
    if width > 16_384 || height > 16_384 {
        return None;
    }
    Some((width, height))
}

/// Parses `(width, height)` directly from a 24-byte PNG signature + IHDR chunk without copying pixels.
pub fn parse_png_dimensions(png: &[u8]) -> Option<(u32, u32)> {
    if png.len() < 24 || &png[0..8] != b"\x89PNG\r\n\x1a\n" || &png[12..16] != b"IHDR" {
        return None;
    }
    let width = u32::from_be_bytes([png[16], png[17], png[18], png[19]]);
    let height = u32::from_be_bytes([png[20], png[21], png[22], png[23]]);
    if width == 0 || height == 0 || width > 16_384 || height > 16_384 {
        return None;
    }
    Some((width, height))
}

/// Fast zero-encode preview probe of the Windows clipboard (`CF_HDROP` -> `"PNG"` header ->
/// `CF_DIB` header -> `CF_UNICODETEXT`). Avoids allocating/compressing multi-megabyte screenshots
/// whenever the Top Drop Shelf opens or `WM_CLIPBOARDUPDATE` fires.
#[cfg(target_os = "windows")]
pub fn read_current_clipboard_preview() -> Result<Option<ClipboardPreview>, String> {
    use windows::core::w;
    use windows::Win32::Foundation::HGLOBAL;
    use windows::Win32::System::DataExchange::{
        CloseClipboard, GetClipboardData, IsClipboardFormatAvailable, RegisterClipboardFormatW,
    };
    use windows::Win32::System::Memory::{GlobalLock, GlobalSize, GlobalUnlock};
    use windows::Win32::System::Ole::{CF_DIB, CF_HDROP, CF_UNICODETEXT};
    use windows::Win32::UI::Shell::{DragQueryFileW, HDROP};

    struct ClipboardGuard;
    impl Drop for ClipboardGuard {
        fn drop(&mut self) {
            unsafe {
                let _ = CloseClipboard();
            }
        }
    }

    struct GlobalLockGuard(HGLOBAL);
    impl Drop for GlobalLockGuard {
        fn drop(&mut self) {
            unsafe {
                let _ = GlobalUnlock(self.0);
            }
        }
    }

    // SAFETY: Standard Win32 clipboard lock guarded by RAII `ClipboardGuard`.
    unsafe {
        if open_clipboard_with_retry().is_err() {
            return Ok(None);
        }
        let _clip_guard = ClipboardGuard;

        // 1. File drop list (CF_HDROP) — only query count + first filename
        if IsClipboardFormatAvailable(CF_HDROP.0 as u32).is_ok() {
            if let Ok(handle) = GetClipboardData(CF_HDROP.0 as u32) {
                let hdrop = HDROP(handle.0);
                let count = DragQueryFileW(hdrop, 0xFFFF_FFFF, None) as usize;
                if count > 0 {
                    let label = if count == 1 {
                        let needed = DragQueryFileW(hdrop, 0, None) as usize;
                        if needed > 0 {
                            let mut buf = vec![0u16; needed + 1];
                            let written = DragQueryFileW(hdrop, 0, Some(&mut buf)) as usize;
                            PathBuf::from(String::from_utf16_lossy(&buf[..written]))
                                .file_name()
                                .map(|n| n.to_string_lossy().into_owned())
                                .unwrap_or_else(|| "1 个文件".to_string())
                        } else {
                            "1 个文件".to_string()
                        }
                    } else {
                        format!("{count} 个剪贴板文件")
                    };
                    return Ok(Some(ClipboardPreview {
                        kind: "files".to_string(),
                        label,
                        url: None,
                        hex: None,
                        file_count: count,
                        is_social_or_github_url: false,
                    }));
                }
            }
        }

        // 2. Registered "PNG" header only (24 bytes, zero allocation / zero copy)
        let png_fmt = RegisterClipboardFormatW(w!("PNG"));
        if png_fmt != 0 && IsClipboardFormatAvailable(png_fmt).is_ok() {
            if let Ok(handle) = GetClipboardData(png_fmt) {
                let hglobal = HGLOBAL(handle.0);
                let size = GlobalSize(hglobal);
                if size >= 24 {
                    let ptr = GlobalLock(hglobal);
                    if !ptr.is_null() {
                        let _lock = GlobalLockGuard(hglobal);
                        let header = std::slice::from_raw_parts(ptr as *const u8, size.min(32));
                        if let Some((width, height)) = parse_png_dimensions(header) {
                            return Ok(Some(ClipboardPreview {
                                kind: "image".to_string(),
                                label: format!("剪贴板图片 ({width} × {height})"),
                                url: None,
                                hex: None,
                                file_count: 0,
                                is_social_or_github_url: false,
                            }));
                        }
                    }
                }
            }
        }

        // 3. Bitmap header only (40 bytes BITMAPINFOHEADER, zero pixel decode / zero PNG encode)
        if IsClipboardFormatAvailable(CF_DIB.0 as u32).is_ok() {
            if let Ok(handle) = GetClipboardData(CF_DIB.0 as u32) {
                let hglobal = HGLOBAL(handle.0);
                let size = GlobalSize(hglobal);
                if size >= 40 {
                    let ptr = GlobalLock(hglobal);
                    if !ptr.is_null() {
                        let _lock = GlobalLockGuard(hglobal);
                        let header = std::slice::from_raw_parts(ptr as *const u8, size.min(48));
                        if let Some((width, height)) = parse_dib_dimensions(header) {
                            return Ok(Some(ClipboardPreview {
                                kind: "image".to_string(),
                                label: format!("剪贴板图片 ({width} × {height})"),
                                url: None,
                                hex: None,
                                file_count: 0,
                                is_social_or_github_url: false,
                            }));
                        }
                    }
                }
            }
        }

        // 4. Unicode text / URL / Hex color (bounded to 16 KiB for preview classification)
        const MAX_PREVIEW_UTF16_BYTES: usize = 16 * 1024;
        if IsClipboardFormatAvailable(CF_UNICODETEXT.0 as u32).is_ok() {
            if let Ok(handle) = GetClipboardData(CF_UNICODETEXT.0 as u32) {
                let hglobal = HGLOBAL(handle.0);
                let size = GlobalSize(hglobal);
                if size >= 2 {
                    let bounded_bytes = size.min(MAX_PREVIEW_UTF16_BYTES);
                    let ptr = GlobalLock(hglobal);
                    if !ptr.is_null() {
                        let _lock = GlobalLockGuard(hglobal);
                        let units =
                            std::slice::from_raw_parts(ptr as *const u16, bounded_bytes / 2);
                        let len = units.iter().position(|&c| c == 0).unwrap_or(units.len());
                        let text = String::from_utf16_lossy(&units[..len]);
                        return Ok(classify_clipboard_text(&text).map(|s| s.to_preview()));
                    }
                }
            }
        }

        Ok(None)
    }
}

#[cfg(not(target_os = "windows"))]
pub fn read_current_clipboard_preview() -> Result<Option<ClipboardPreview>, String> {
    Ok(None)
}

/// Converts PNG bytes into a Windows `CF_DIB` buffer (40-byte `BITMAPINFOHEADER` + bottom-up 32-bit BGRA).
pub fn png_bytes_to_dib(png_bytes: &[u8]) -> Result<Vec<u8>, String> {
    let rgba = image::load_from_memory(png_bytes)
        .map_err(|e| format!("Failed to decode PNG for clipboard: {e}"))?
        .to_rgba8();
    let w = rgba.width();
    let h = rgba.height();
    if w == 0 || h == 0 || w > 16_384 || h > 16_384 {
        return Err("PNG dimensions exceed safe clipboard DIB limits".to_string());
    }
    let pixel_bytes = (w as usize)
        .checked_mul(h as usize)
        .and_then(|px| px.checked_mul(4))
        .ok_or_else(|| "PNG DIB byte length overflow".to_string())?;
    let image_size_u32 =
        u32::try_from(pixel_bytes).map_err(|_| "PNG DIB size exceeds u32 limit".to_string())?;
    let mut dib = Vec::with_capacity(40usize.saturating_add(pixel_bytes));
    dib.extend_from_slice(&40u32.to_le_bytes()); // biSize
    dib.extend_from_slice(&(w as i32).to_le_bytes()); // biWidth
    dib.extend_from_slice(&(h as i32).to_le_bytes()); // biHeight (positive = bottom-up for max compatibility)
    dib.extend_from_slice(&1u16.to_le_bytes()); // biPlanes
    dib.extend_from_slice(&32u16.to_le_bytes()); // biBitCount
    dib.extend_from_slice(&0u32.to_le_bytes()); // BI_RGB
    dib.extend_from_slice(&image_size_u32.to_le_bytes()); // biSizeImage
    dib.extend_from_slice(&0i32.to_le_bytes()); // biXPelsPerMeter
    dib.extend_from_slice(&0i32.to_le_bytes()); // biYPelsPerMeter
    dib.extend_from_slice(&0u32.to_le_bytes()); // biClrUsed
    dib.extend_from_slice(&0u32.to_le_bytes()); // biClrImportant

    let raw = rgba.as_raw();
    let row_stride = (w as usize) * 4;
    for y in (0..(h as usize)).rev() {
        let row = &raw[y * row_stride..(y + 1) * row_stride];
        for px in row.chunks_exact(4) {
            dib.push(px[2]); // B
            dib.push(px[1]); // G
            dib.push(px[0]); // R
            dib.push(px[3]); // A
        }
    }
    Ok(dib)
}

/// Copies PNG bytes onto the Windows system clipboard as both `CF_DIB` and raw `"PNG"`
/// within a single `OpenClipboard..CloseClipboard` transaction so Figma, Chrome, PowerPoint,
/// and Photoshop preserve straight alpha transparency while legacy apps still read `CF_DIB`.
#[cfg(target_os = "windows")]
pub fn write_png_to_clipboard(png_bytes: &[u8]) -> Result<(), String> {
    use windows::core::w;
    use windows::Win32::Foundation::{GlobalFree, HANDLE, HGLOBAL};
    use windows::Win32::System::DataExchange::{
        CloseClipboard, EmptyClipboard, RegisterClipboardFormatW, SetClipboardData,
    };
    use windows::Win32::System::Memory::{GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE};
    use windows::Win32::System::Ole::CF_DIB;

    let dib = png_bytes_to_dib(png_bytes)?;

    struct ClipboardGuard;
    impl Drop for ClipboardGuard {
        fn drop(&mut self) {
            unsafe {
                let _ = CloseClipboard();
            }
        }
    }

    struct GlobalLockGuard(HGLOBAL);
    impl Drop for GlobalLockGuard {
        fn drop(&mut self) {
            unsafe {
                let _ = GlobalUnlock(self.0);
            }
        }
    }

    unsafe fn set_clipboard_bytes(format: u32, bytes: &[u8]) -> Result<(), String> {
        let hmem = GlobalAlloc(GMEM_MOVEABLE, bytes.len())
            .map_err(|e| format!("GlobalAlloc failed: {e}"))?;
        let ptr = GlobalLock(hmem);
        if ptr.is_null() {
            let _ = GlobalFree(Some(hmem));
            return Err("GlobalLock failed".to_string());
        }
        {
            let _lock = GlobalLockGuard(hmem);
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr.cast::<u8>(), bytes.len());
        }
        if let Err(err) = SetClipboardData(format, Some(HANDLE(hmem.0))) {
            let _ = GlobalFree(Some(hmem));
            return Err(format!("SetClipboardData({format}) failed: {err}"));
        }
        Ok(())
    }

    // SAFETY: Standard Win32 clipboard write sequence transferring owned HGLOBALs to OS on success.
    unsafe {
        open_clipboard_with_retry()?;
        let _guard = ClipboardGuard;
        EmptyClipboard().map_err(|e| format!("EmptyClipboard failed: {e}"))?;

        set_clipboard_bytes(CF_DIB.0 as u32, &dib)?;
        let png_fmt = RegisterClipboardFormatW(w!("PNG"));
        if png_fmt != 0 {
            set_clipboard_bytes(png_fmt, png_bytes)?;
        }
        Ok(())
    }
}

#[cfg(not(target_os = "windows"))]
pub fn write_png_to_clipboard(_png_bytes: &[u8]) -> Result<(), String> {
    Ok(())
}

#[cfg(target_os = "windows")]
const CLIPBOARD_LISTENER_CLOSED: isize = -1;

/// Handle stopping the background `AddClipboardFormatListener` message window on drop.
pub struct ClipboardListenerHandle {
    #[cfg_attr(not(target_os = "windows"), allow(dead_code))]
    hwnd_raw: Arc<AtomicIsize>,
}

impl Drop for ClipboardListenerHandle {
    fn drop(&mut self) {
        #[cfg(target_os = "windows")]
        {
            let raw = self
                .hwnd_raw
                .swap(CLIPBOARD_LISTENER_CLOSED, Ordering::SeqCst);
            if raw != 0 && raw != CLIPBOARD_LISTENER_CLOSED {
                use windows::Win32::Foundation::{HWND, LPARAM, WPARAM};
                use windows::Win32::UI::WindowsAndMessaging::{PostMessageW, WM_CLOSE};
                // SAFETY: `raw` is our owned message-only HWND registered by `start_clipboard_listener`.
                unsafe {
                    let _ = PostMessageW(Some(HWND(raw as *mut _)), WM_CLOSE, WPARAM(0), LPARAM(0));
                }
            }
        }
    }
}

/// Starts a dedicated hidden `HWND_MESSAGE` Win32 message loop registered with
/// `AddClipboardFormatListener`, invoking `on_update` on every `WM_CLIPBOARDUPDATE`.
pub fn start_clipboard_listener<F>(on_update: F) -> ClipboardListenerHandle
where
    F: Fn(ClipboardPreview) + Send + Sync + 'static,
{
    start_clipboard_listener_with_sequence(on_update, |_| {})
}

/// Starts a dedicated hidden `HWND_MESSAGE` Win32 message loop registered with
/// `AddClipboardFormatListener`, invoking `on_sequence_changed(seq)` unconditionally on every
/// `WM_CLIPBOARDUPDATE` (for cache-lease invalidation) and `on_update(preview)` when a preview
/// is available.
pub fn start_clipboard_listener_with_sequence<F, S>(
    on_update: F,
    on_sequence_changed: S,
) -> ClipboardListenerHandle
where
    F: Fn(ClipboardPreview) + Send + Sync + 'static,
    S: Fn(u32) + Send + Sync + 'static,
{
    let hwnd_raw = Arc::new(AtomicIsize::new(0));
    let hwnd_slot = Arc::clone(&hwnd_raw);

    #[cfg(target_os = "windows")]
    let _ = std::thread::Builder::new()
        .name("charkle-clipboard-listener".to_string())
        .spawn(move || {
            use windows::core::PCWSTR;
            use windows::Win32::Foundation::{HWND, LPARAM, LRESULT, WPARAM};
            use windows::Win32::System::DataExchange::{
                AddClipboardFormatListener, GetClipboardSequenceNumber,
                RemoveClipboardFormatListener,
            };
            use windows::Win32::System::LibraryLoader::GetModuleHandleW;
            use windows::Win32::UI::WindowsAndMessaging::{
                CreateWindowExW, DefWindowProcW, DestroyWindow, DispatchMessageW, GetMessageW,
                GetWindowLongPtrW, PostQuitMessage, RegisterClassW, SetWindowLongPtrW,
                GWLP_USERDATA, HWND_MESSAGE, MSG, WINDOW_EX_STYLE, WINDOW_STYLE,
                WM_CLIPBOARDUPDATE, WM_CLOSE, WM_DESTROY, WNDCLASSW,
            };

            struct ListenerCallbacks {
                on_update: Box<dyn Fn(ClipboardPreview) + Send + Sync>,
                on_sequence_changed: Box<dyn Fn(u32) + Send + Sync>,
            }

            unsafe extern "system" fn wnd_proc(
                hwnd: HWND,
                msg: u32,
                wparam: WPARAM,
                lparam: LPARAM,
            ) -> LRESULT {
                let handled = std::panic::catch_unwind(std::panic::AssertUnwindSafe(
                    || -> Option<LRESULT> {
                        match msg {
                            WM_CLIPBOARDUPDATE => {
                                let ptr = unsafe { GetWindowLongPtrW(hwnd, GWLP_USERDATA) }
                                    as *const ListenerCallbacks;
                                if !ptr.is_null() {
                                    let cbs = unsafe { &*ptr };
                                    let seq = unsafe { GetClipboardSequenceNumber() };
                                    (cbs.on_sequence_changed)(seq);
                                    if let Ok(Some(preview)) = read_current_clipboard_preview() {
                                        (cbs.on_update)(preview);
                                    }
                                }
                                return Some(LRESULT(0));
                            }
                            WM_CLOSE => {
                                let _ = unsafe { DestroyWindow(hwnd) };
                                return Some(LRESULT(0));
                            }
                            WM_DESTROY => {
                                let _ = unsafe { RemoveClipboardFormatListener(hwnd) };
                                let ptr = unsafe { SetWindowLongPtrW(hwnd, GWLP_USERDATA, 0) }
                                    as *mut ListenerCallbacks;
                                if !ptr.is_null() {
                                    let _ = unsafe { Box::from_raw(ptr) };
                                }
                                unsafe { PostQuitMessage(0) };
                                return Some(LRESULT(0));
                            }
                            _ => {}
                        }
                        None
                    },
                ));
                if let Ok(Some(res)) = handled {
                    return res;
                }
                unsafe { DefWindowProcW(hwnd, msg, wparam, lparam) }
            }

            let class_name: Vec<u16> = format!("CharkleClipboardListener_{}\0", std::process::id())
                .encode_utf16()
                .collect();
            unsafe {
                let hinst = GetModuleHandleW(None).unwrap_or_default();
                let wc = WNDCLASSW {
                    lpfnWndProc: Some(wnd_proc),
                    hInstance: hinst.into(),
                    lpszClassName: PCWSTR(class_name.as_ptr()),
                    ..Default::default()
                };
                let _ = RegisterClassW(&wc);

                let Ok(hwnd) = CreateWindowExW(
                    WINDOW_EX_STYLE(0),
                    PCWSTR(class_name.as_ptr()),
                    PCWSTR::null(),
                    WINDOW_STYLE(0),
                    0,
                    0,
                    0,
                    0,
                    Some(HWND_MESSAGE),
                    None,
                    Some(hinst.into()),
                    None,
                ) else {
                    return;
                };

                let boxed = Box::new(ListenerCallbacks {
                    on_update: Box::new(on_update),
                    on_sequence_changed: Box::new(on_sequence_changed),
                });
                let raw_cb = Box::into_raw(boxed) as isize;
                let _ = SetWindowLongPtrW(hwnd, GWLP_USERDATA, raw_cb);
                let _ = AddClipboardFormatListener(hwnd);
                if hwnd_slot
                    .compare_exchange(0, hwnd.0 as isize, Ordering::SeqCst, Ordering::SeqCst)
                    .is_err()
                {
                    // Handle was dropped before initialization finished; destroy HWND synchronously
                    // so `WM_DESTROY` removes the listener and frees `raw_cb`.
                    let _ = DestroyWindow(hwnd);
                    return;
                }

                let mut msg = MSG::default();
                while GetMessageW(&mut msg, None, 0, 0).as_bool() {
                    let _ = DispatchMessageW(&msg);
                }
            }
        });

    #[cfg(not(target_os = "windows"))]
    let _ = (on_update, on_sequence_changed, hwnd_slot);

    ClipboardListenerHandle { hwnd_raw }
}

#[cfg(not(target_os = "windows"))]
static MOCK_CLIPBOARD_SEQUENCE: AtomicU32 = AtomicU32::new(1);

/// Returns the current system clipboard sequence number (`GetClipboardSequenceNumber()` on Windows).
pub fn clipboard_sequence_number() -> u32 {
    #[cfg(target_os = "windows")]
    {
        use windows::Win32::System::DataExchange::GetClipboardSequenceNumber;
        // SAFETY: Stateless Win32 query.
        unsafe { GetClipboardSequenceNumber() }
    }
    #[cfg(not(target_os = "windows"))]
    {
        MOCK_CLIPBOARD_SEQUENCE.load(Ordering::SeqCst)
    }
}

/// Advances the non-Windows mock clipboard sequence counter (used by cross-platform unit tests).
#[cfg(not(target_os = "windows"))]
pub fn bump_mock_clipboard_sequence() -> u32 {
    MOCK_CLIPBOARD_SEQUENCE
        .fetch_add(1, Ordering::SeqCst)
        .wrapping_add(1)
}

/// Pre-encoded single-image payload (`CF_DIB` + optional `"PNG"` bytes) attached alongside `CF_HDROP`
/// when copying a single static image so chat/design apps paste pixels while Explorer pastes files.
#[derive(Debug, Clone)]
pub struct SingleClipboardImage {
    pub dib_bytes: Vec<u8>,
    pub png_bytes: Option<Vec<u8>>,
}

/// Decodes a single static raster image file off the UI thread into `CF_DIB` (+ optional PNG)
/// clipboard payloads. Returns `None` for non-image files, animated GIFs, or oversized (`> 32 MiB`) files.
pub fn prepare_single_clipboard_image(path: &Path) -> Option<SingleClipboardImage> {
    const MAX_CLIPBOARD_IMAGE_BYTES: u64 = 32 * 1024 * 1024;
    let ext = path
        .extension()
        .and_then(|e| e.to_str())
        .map(|s| s.to_ascii_lowercase())?;
    if !matches!(
        ext.as_str(),
        "png" | "jpg" | "jpeg" | "webp" | "bmp" | "tif" | "tiff" | "ico"
    ) {
        return None;
    }
    let meta = std::fs::metadata(path).ok()?;
    if !meta.is_file() || meta.len() == 0 || meta.len() > MAX_CLIPBOARD_IMAGE_BYTES {
        return None;
    }
    let raw = std::fs::read(path).ok()?;
    let png_bytes = if ext == "png" && raw.starts_with(b"\x89PNG\r\n\x1a\n") {
        Some(raw.clone())
    } else {
        let img = image::load_from_memory(&raw).ok()?;
        let mut encoded = Vec::new();
        img.write_to(&mut Cursor::new(&mut encoded), ImageFormat::Png)
            .ok()?;
        Some(encoded)
    };
    let dib_bytes = png_bytes_to_dib(png_bytes.as_deref()?).ok()?;
    Some(SingleClipboardImage {
        dib_bytes,
        png_bytes,
    })
}

/// Outcome of a sequence-checked clipboard write.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ClipboardWriteOutcome {
    Written { count: usize, sequence_number: u32 },
    SupersededByExternal,
}

/// Atomically verifies `expected_sequence` (when provided) after locking the Windows clipboard,
/// then writes `CF_HDROP` (plus `CF_DIB` and `"PNG"` when copying a single image).
/// If another application modified the clipboard while downloads were running, closes the
/// clipboard without modifying it and returns `ClipboardWriteOutcome::SupersededByExternal`.
pub fn copy_files_to_clipboard_checked(
    paths: &[PathBuf],
    expected_sequence: Option<u32>,
    single_image: Option<&SingleClipboardImage>,
) -> Result<ClipboardWriteOutcome, String> {
    let existing: Vec<PathBuf> = paths.iter().filter(|p| p.is_file()).cloned().collect();
    if existing.is_empty() {
        return Err("No cached local files available to copy".to_string());
    }

    #[cfg(target_os = "windows")]
    {
        use crate::drag_out::build_hdrop_bytes;
        use windows::core::w;
        use windows::Win32::Foundation::{GlobalFree, HANDLE};
        use windows::Win32::System::DataExchange::{
            CloseClipboard, EmptyClipboard, GetClipboardSequenceNumber, RegisterClipboardFormatW,
            SetClipboardData,
        };
        use windows::Win32::System::Memory::{
            GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE,
        };
        use windows::Win32::System::Ole::{CF_DIB, CF_HDROP};

        let normalized: Vec<PathBuf> = existing
            .iter()
            .map(|p| {
                let abs = std::fs::canonicalize(p).unwrap_or_else(|_| p.clone());
                let s = abs.to_string_lossy();
                if let Some(stripped) = s.strip_prefix(r"\\?\UNC\") {
                    PathBuf::from(format!(r"\\{stripped}"))
                } else if let Some(stripped) = s.strip_prefix(r"\\?\") {
                    PathBuf::from(stripped)
                } else {
                    abs
                }
            })
            .collect();
        let hdrop_bytes = build_hdrop_bytes(&normalized);

        unsafe fn set_global_bytes(format: u32, bytes: &[u8]) -> Result<(), String> {
            let hmem = GlobalAlloc(GMEM_MOVEABLE, bytes.len())
                .map_err(|e| format!("GlobalAlloc failed: {e}"))?;
            let ptr = GlobalLock(hmem);
            if ptr.is_null() {
                let _ = GlobalFree(Some(hmem));
                return Err("GlobalLock failed".to_string());
            }
            std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr.cast::<u8>(), bytes.len());
            let _ = GlobalUnlock(hmem);
            if let Err(err) = SetClipboardData(format, Some(HANDLE(hmem.0))) {
                let _ = GlobalFree(Some(hmem));
                return Err(format!("SetClipboardData({format}) failed: {err}"));
            }
            Ok(())
        }

        // SAFETY: Standard Win32 clipboard ownership transfer guarded by explicit CloseClipboard.
        unsafe {
            open_clipboard_with_retry()?;
            let result = (|| -> Result<ClipboardWriteOutcome, String> {
                if let Some(expected) = expected_sequence {
                    if GetClipboardSequenceNumber() != expected {
                        return Ok(ClipboardWriteOutcome::SupersededByExternal);
                    }
                }
                EmptyClipboard().map_err(|e| format!("EmptyClipboard failed: {e}"))?;
                set_global_bytes(CF_HDROP.0 as u32, &hdrop_bytes)?;
                if normalized.len() == 1 {
                    if let Some(img) = single_image {
                        let _ = set_global_bytes(CF_DIB.0 as u32, &img.dib_bytes);
                        if let Some(ref png) = img.png_bytes {
                            let png_fmt = RegisterClipboardFormatW(w!("PNG"));
                            if png_fmt != 0 {
                                let _ = set_global_bytes(png_fmt, png);
                            }
                        }
                    }
                }
                let seq = GetClipboardSequenceNumber();
                Ok(ClipboardWriteOutcome::Written {
                    count: normalized.len(),
                    sequence_number: seq,
                })
            })();
            let _ = CloseClipboard();
            result
        }
    }

    #[cfg(not(target_os = "windows"))]
    {
        let _ = single_image;
        if let Some(expected) = expected_sequence {
            if clipboard_sequence_number() != expected {
                return Ok(ClipboardWriteOutcome::SupersededByExternal);
            }
        }
        let seq = bump_mock_clipboard_sequence();
        Ok(ClipboardWriteOutcome::Written {
            count: existing.len(),
            sequence_number: seq,
        })
    }
}

/// Writes one or more existing local file paths to the Windows system clipboard as `CF_HDROP`
/// so users can press `Ctrl+V` directly in Windows Explorer, Figma, Photoshop, or PowerPoint.
pub fn copy_files_to_clipboard(paths: &[PathBuf]) -> Result<usize, String> {
    match copy_files_to_clipboard_checked(paths, None, None)? {
        ClipboardWriteOutcome::Written { count, .. } => Ok(count),
        ClipboardWriteOutcome::SupersededByExternal => Ok(0),
    }
}

/// Reads native `CF_HDROP` file paths directly from the OS clipboard (if present), allowing
/// main-window paste (`Ctrl+V` / `Ctrl+Alt+V`) to prioritize real local file paths over generic
/// HTML5 image/text paste branches.
pub fn read_clipboard_file_paths() -> Vec<PathBuf> {
    match read_current_clipboard() {
        Ok(Some(ClipboardSnapshot::FilePaths { paths })) => paths,
        _ => Vec::new(),
    }
}

#[cfg(not(target_os = "windows"))]
static MOCK_BOARD_FRAGMENT_JSON: std::sync::Mutex<Option<String>> = std::sync::Mutex::new(None);

/// Atomically writes a Moodboard v2 `"com.charkle.board-fragment"` UTF-8 JSON payload onto the
/// Windows system clipboard — optionally paired with `CF_HDROP` (+ single-image `CF_DIB` & `"PNG"`)
/// in a single `OpenClipboard..CloseClipboard` transaction so external apps paste exact file counts
/// while Charkle Moodboard restores full node fidelity (notes, groups, palettes, connectors, transforms).
pub fn write_board_fragment_to_clipboard(
    fragment_json: &str,
    paths: &[PathBuf],
    single_image: Option<&SingleClipboardImage>,
) -> Result<usize, String> {
    if fragment_json.is_empty() || fragment_json.len() > 16 * 1024 * 1024 {
        return Err("Invalid board fragment clipboard payload size".to_string());
    }
    let existing: Vec<PathBuf> = paths.iter().filter(|p| p.is_file()).cloned().collect();

    #[cfg(target_os = "windows")]
    {
        use crate::drag_out::build_hdrop_bytes;
        use windows::core::w;
        use windows::Win32::Foundation::{GlobalFree, HANDLE, HGLOBAL};
        use windows::Win32::System::DataExchange::{
            CloseClipboard, EmptyClipboard, RegisterClipboardFormatW, SetClipboardData,
        };
        use windows::Win32::System::Memory::{
            GlobalAlloc, GlobalLock, GlobalUnlock, GMEM_MOVEABLE, GMEM_ZEROINIT,
        };
        use windows::Win32::System::Ole::{CF_DIB, CF_HDROP};

        struct GlobalLockGuard(HGLOBAL);
        impl Drop for GlobalLockGuard {
            fn drop(&mut self) {
                unsafe {
                    let _ = GlobalUnlock(self.0);
                }
            }
        }

        unsafe fn set_global_bytes(
            format: u32,
            bytes: &[u8],
            nul_terminate: bool,
        ) -> Result<(), String> {
            let alloc_len = if nul_terminate {
                bytes.len().saturating_add(1)
            } else {
                bytes.len()
            };
            let flags = if nul_terminate {
                GMEM_MOVEABLE | GMEM_ZEROINIT
            } else {
                GMEM_MOVEABLE
            };
            let hmem =
                GlobalAlloc(flags, alloc_len).map_err(|e| format!("GlobalAlloc failed: {e}"))?;
            let ptr = GlobalLock(hmem);
            if ptr.is_null() {
                let _ = GlobalFree(Some(hmem));
                return Err("GlobalLock failed".to_string());
            }
            {
                let _lock = GlobalLockGuard(hmem);
                let dst = ptr.cast::<u8>();
                std::ptr::copy_nonoverlapping(bytes.as_ptr(), dst, bytes.len());
                if nul_terminate {
                    *dst.add(bytes.len()) = 0u8;
                }
            }
            if let Err(err) = SetClipboardData(format, Some(HANDLE(hmem.0))) {
                let _ = GlobalFree(Some(hmem));
                return Err(format!("SetClipboardData({format}) failed: {err}"));
            }
            Ok(())
        }

        let normalized: Vec<PathBuf> = existing
            .iter()
            .map(|p| {
                let abs = std::fs::canonicalize(p).unwrap_or_else(|_| p.clone());
                let s = abs.to_string_lossy();
                if let Some(stripped) = s.strip_prefix(r"\\?\UNC\") {
                    PathBuf::from(format!(r"\\{stripped}"))
                } else if let Some(stripped) = s.strip_prefix(r"\\?\") {
                    PathBuf::from(stripped)
                } else {
                    abs
                }
            })
            .collect();
        let hdrop_bytes = (!normalized.is_empty()).then(|| build_hdrop_bytes(&normalized));

        // SAFETY: Standard Win32 atomic clipboard write transaction guarded by CloseClipboard.
        unsafe {
            open_clipboard_with_retry()?;
            let result = (|| -> Result<usize, String> {
                EmptyClipboard().map_err(|e| format!("EmptyClipboard failed: {e}"))?;
                let frag_fmt = RegisterClipboardFormatW(w!("com.charkle.board-fragment"));
                if frag_fmt == 0 {
                    return Err(
                        "RegisterClipboardFormatW(com.charkle.board-fragment) failed".to_string(),
                    );
                }
                set_global_bytes(frag_fmt, fragment_json.as_bytes(), true)?;
                if let Some(ref hdrop) = hdrop_bytes {
                    set_global_bytes(CF_HDROP.0 as u32, hdrop, false)?;
                    if normalized.len() == 1 {
                        if let Some(img) = single_image {
                            let _ = set_global_bytes(CF_DIB.0 as u32, &img.dib_bytes, false);
                            if let Some(ref png) = img.png_bytes {
                                let png_fmt = RegisterClipboardFormatW(w!("PNG"));
                                if png_fmt != 0 {
                                    let _ = set_global_bytes(png_fmt, png, false);
                                }
                            }
                        }
                    }
                }
                Ok(normalized.len())
            })();
            let _ = CloseClipboard();
            result
        }
    }

    #[cfg(not(target_os = "windows"))]
    {
        let _ = single_image;
        if let Ok(mut slot) = MOCK_BOARD_FRAGMENT_JSON.lock() {
            *slot = Some(fragment_json.to_string());
        }
        let _ = bump_mock_clipboard_sequence();
        Ok(existing.len())
    }
}

/// Reads the Moodboard v2 `"com.charkle.board-fragment"` UTF-8 JSON payload from the OS clipboard
/// if present.
pub fn read_board_fragment_from_clipboard() -> Option<String> {
    #[cfg(target_os = "windows")]
    {
        use windows::core::w;
        use windows::Win32::Foundation::HGLOBAL;
        use windows::Win32::System::DataExchange::{
            CloseClipboard, GetClipboardData, IsClipboardFormatAvailable, RegisterClipboardFormatW,
        };
        use windows::Win32::System::Memory::{GlobalLock, GlobalSize, GlobalUnlock};

        struct GlobalLockGuard(HGLOBAL);
        impl Drop for GlobalLockGuard {
            fn drop(&mut self) {
                unsafe {
                    let _ = GlobalUnlock(self.0);
                }
            }
        }

        // SAFETY: Standard Win32 clipboard read with RAII GlobalLockGuard + CloseClipboard.
        unsafe {
            let frag_fmt = RegisterClipboardFormatW(w!("com.charkle.board-fragment"));
            if frag_fmt == 0 || IsClipboardFormatAvailable(frag_fmt).is_err() {
                return None;
            }
            if open_clipboard_with_retry().is_err() {
                return None;
            }
            let out = (|| -> Option<String> {
                let handle = GetClipboardData(frag_fmt).ok()?;
                let hglobal = HGLOBAL(handle.0);
                let size = GlobalSize(hglobal);
                if size == 0 || size > 16 * 1024 * 1024 {
                    return None;
                }
                let ptr = GlobalLock(hglobal);
                if ptr.is_null() {
                    return None;
                }
                let _lock_guard = GlobalLockGuard(hglobal);
                let bytes = std::slice::from_raw_parts(ptr as *const u8, size);
                let trimmed = match bytes.iter().position(|&b| b == 0) {
                    Some(nul) => &bytes[..nul],
                    None => bytes,
                };
                Some(std::str::from_utf8(trimmed).ok()?.to_string())
            })();
            let _ = CloseClipboard();
            out
        }
    }

    #[cfg(not(target_os = "windows"))]
    {
        MOCK_BOARD_FRAGMENT_JSON
            .lock()
            .ok()
            .and_then(|slot| slot.clone())
    }
}

/// Samples Windows `Ctrl` / `Shift` async key state at external file drop time
/// (`ORIGINALS_AND_IMPORT_SYNC_SPEC.md` §6.1):
/// - `Ctrl` only -> `Some(LocalImportMode::Copy)`
/// - `Shift` only -> `Some(LocalImportMode::Move)`
/// - `Ctrl+Shift` -> Link; neither -> `None` (follow preference; `Alt` is ignored).
pub fn sample_async_drop_modifier_override() -> Option<charkle_types::models::core::LocalImportMode>
{
    #[cfg(target_os = "windows")]
    #[allow(unsafe_code)]
    {
        use windows::Win32::UI::Input::KeyboardAndMouse::{GetAsyncKeyState, VK_CONTROL, VK_SHIFT};
        // SAFETY: `GetAsyncKeyState` takes standard Win32 virtual-key constants.
        let ctrl = unsafe { (GetAsyncKeyState(VK_CONTROL.0 as i32) as u16 & 0x8000) != 0 };
        let shift = unsafe { (GetAsyncKeyState(VK_SHIFT.0 as i32) as u16 & 0x8000) != 0 };
        map_windows_drop_modifiers(ctrl, shift)
    }
    #[cfg(not(target_os = "windows"))]
    {
        None
    }
}

/// Pure Windows drop-modifier mapping helper (`Ctrl` -> Copy, `Shift` -> Move, both -> Link, neither -> None).
pub const fn map_windows_drop_modifiers(
    ctrl: bool,
    shift: bool,
) -> Option<charkle_types::models::core::LocalImportMode> {
    use charkle_types::models::core::LocalImportMode;
    match (ctrl, shift) {
        (true, false) => Some(LocalImportMode::Copy),
        (false, true) => Some(LocalImportMode::Move),
        (true, true) => Some(LocalImportMode::Link),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn classifies_urls_hex_colors_and_text_accurately() {
        assert_eq!(
            classify_clipboard_text("https://x.com/user/status/123"),
            Some(ClipboardSnapshot::Url {
                url: "https://x.com/user/status/123".to_string()
            })
        );
        assert_eq!(
            classify_clipboard_text("#2a60e0"),
            Some(ClipboardSnapshot::ColorHex {
                hex: "#2A60E0".to_string()
            })
        );
        assert_eq!(
            classify_clipboard_text("design system notes"),
            Some(ClipboardSnapshot::Text {
                text: "design system notes".to_string()
            })
        );
        assert_eq!(
            classify_clipboard_text("Check this post: https://x.com/user/status/987654321!"),
            Some(ClipboardSnapshot::Url {
                url: "https://x.com/user/status/987654321".to_string()
            })
        );
        assert_eq!(classify_clipboard_text("   "), None);
    }

    #[test]
    fn filters_clipboard_preview_banner_flags_strictly() {
        // Plain English prompt text MUST stay kind == "text" and never trigger URL banner flags
        let prompt = classify_clipboard_text("Give the cards and panels in my product a liquid")
            .expect("plain text classifies");
        let prompt_preview = prompt.to_preview();
        assert_eq!(prompt_preview.kind, "text");
        assert!(prompt_preview.url.is_none());
        assert!(!prompt_preview.is_social_or_github_url);

        // Non-dotted bare URL MUST stay plain text (not a valid web bookmark link)
        let bare = classify_clipboard_text("http://localhost:3000/test").expect("bare text");
        assert_eq!(bare.to_preview().kind, "text");

        // Generic website URL classifies as "url" (eligible for universal web link banner)
        let web = classify_clipboard_text("https://tauri.app").expect("generic website");
        let web_preview = web.to_preview();
        assert_eq!(web_preview.kind, "url");
        assert_eq!(web_preview.url.as_deref(), Some("https://tauri.app/"));
        assert!(!web_preview.is_social_or_github_url);

        // Non-repo GitHub settings URL classifies as generic "url", NOT a GitHub repo card
        let gh_settings =
            classify_clipboard_text("https://github.com/settings/profile").expect("gh settings");
        let gh_settings_preview = gh_settings.to_preview();
        assert_eq!(gh_settings_preview.kind, "url");
        assert!(!gh_settings_preview.is_social_or_github_url);

        // Canonical GitHub repository URL sets is_social_or_github_url = true
        let gh_repo =
            classify_clipboard_text("https://github.com/tauri-apps/tauri").expect("gh repo");
        let gh_repo_preview = gh_repo.to_preview();
        assert_eq!(gh_repo_preview.kind, "url");
        assert!(gh_repo_preview.is_social_or_github_url);

        // Canonical X post URL sets is_social_or_github_url = true
        let x_post = classify_clipboard_text("https://x.com/charkle_design/status/1900000001")
            .expect("x post");
        let x_preview = x_post.to_preview();
        assert_eq!(x_preview.kind, "url");
        assert!(x_preview.is_social_or_github_url);

        // Xiaohongshu share copy (short link & canonical note URL) classifies as rich social URL
        let xhs_share = classify_clipboard_text(
            "67 设计师发布了一篇小红书笔记，快来看吧！😆 http://xhslink.com/a/K9xYzAbC12 复制本条信息，打开【小红书】App查看精彩内容！",
        )
        .expect("xhs share copy");
        let xhs_preview = xhs_share.to_preview();
        assert_eq!(xhs_preview.kind, "url");
        assert_eq!(
            xhs_preview.url.as_deref(),
            Some("http://xhslink.com/a/K9xYzAbC12")
        );
        assert!(xhs_preview.is_social_or_github_url);

        let xhs_note = classify_clipboard_text(
            "https://www.xiaohongshu.com/explore/67a1b2c3d4e5f60718293a4b?xsec_token=ABC123",
        )
        .expect("xhs note");
        assert!(xhs_note.to_preview().is_social_or_github_url);
    }

    #[test]
    fn converts_32bit_dib_to_valid_png() {
        let mut dib = vec![0u8; 40 + 2 * 2 * 4];
        dib[0..4].copy_from_slice(&40u32.to_le_bytes()); // biSize
        dib[4..8].copy_from_slice(&2i32.to_le_bytes()); // width = 2
        dib[8..12].copy_from_slice(&(-2i32).to_le_bytes()); // top-down height = 2
        dib[12..14].copy_from_slice(&1u16.to_le_bytes()); // planes = 1
        dib[14..16].copy_from_slice(&32u16.to_le_bytes()); // 32-bit BGRA
                                                           // First pixel: B=224, G=96, R=42, A=255 -> RGBA (42, 96, 224, 255)
        dib[40..44].copy_from_slice(&[224, 96, 42, 255]);

        let (png, w, h) = dib_bytes_to_png(&dib).expect("dib to png");
        assert_eq!((w, h), (2, 2));
        assert!(png.starts_with(b"\x89PNG"));
        let img = image::load_from_memory(&png).expect("decode").to_rgba8();
        assert_eq!(img.get_pixel(0, 0).0, [42, 96, 224, 255]);
    }

    #[test]
    fn roundtrips_png_bytes_to_cf_dib_and_back() {
        let mut src = RgbaImage::new(4, 3);
        src.put_pixel(0, 0, image::Rgba([210, 88, 64, 255]));
        src.put_pixel(3, 2, image::Rgba([42, 96, 224, 255]));
        let mut png_bytes = Vec::new();
        DynamicImage::ImageRgba8(src)
            .write_to(&mut Cursor::new(&mut png_bytes), ImageFormat::Png)
            .expect("encode png");

        let dib = png_bytes_to_dib(&png_bytes).expect("png to dib");
        assert_eq!(dib.len(), 40 + 4 * 3 * 4);
        let (decoded_png, w, h) = dib_bytes_to_png(&dib).expect("dib back to png");
        assert_eq!((w, h), (4, 3));
        let roundtripped = image::load_from_memory(&decoded_png)
            .expect("decode roundtrip")
            .to_rgba8();
        assert_eq!(roundtripped.get_pixel(0, 0).0, [210, 88, 64, 255]);
        assert_eq!(roundtripped.get_pixel(3, 2).0, [42, 96, 224, 255]);
        assert_eq!(parse_png_dimensions(&png_bytes), Some((4, 3)));
        assert_eq!(parse_dib_dimensions(&dib), Some((4, 3)));
        assert_eq!(parse_png_dimensions(&png_bytes[..10]), None);
        assert_eq!(parse_dib_dimensions(&dib[..20]), None);
    }

    #[test]
    fn maps_windows_drop_modifiers_for_local_import_override() {
        use charkle_types::models::core::LocalImportMode;
        assert_eq!(map_windows_drop_modifiers(false, false), None);
        assert_eq!(
            map_windows_drop_modifiers(true, false),
            Some(LocalImportMode::Copy)
        );
        assert_eq!(
            map_windows_drop_modifiers(false, true),
            Some(LocalImportMode::Move)
        );
        assert_eq!(
            map_windows_drop_modifiers(true, true),
            Some(LocalImportMode::Link)
        );
    }

    #[test]
    fn prepares_single_clipboard_image_for_images_and_skips_non_images() {
        let dir = tempfile::tempdir().unwrap();
        let img_path = dir.path().join("swatch.png");
        let mut src = RgbaImage::new(3, 2);
        src.put_pixel(0, 0, image::Rgba([25, 130, 240, 255]));
        DynamicImage::ImageRgba8(src).save(&img_path).unwrap();

        let prepared = prepare_single_clipboard_image(&img_path).expect("prepared png/dib");
        let png = prepared.png_bytes.as_deref().expect("prepared png bytes");
        assert!(png.starts_with(b"\x89PNG"));
        assert_eq!(parse_png_dimensions(png), Some((3, 2)));
        assert_eq!(parse_dib_dimensions(&prepared.dib_bytes), Some((3, 2)));

        let txt_path = dir.path().join("notes.txt");
        std::fs::write(&txt_path, b"hello").unwrap();
        assert!(prepare_single_clipboard_image(&txt_path).is_none());
    }

    #[cfg(not(target_os = "windows"))]
    #[test]
    fn copy_files_to_clipboard_checked_enforces_sequence_guard() {
        let dir = tempfile::tempdir().unwrap();
        let f1 = dir.path().join("a.png");
        std::fs::write(&f1, b"png").unwrap();

        let seq_before = clipboard_sequence_number();
        let outcome =
            copy_files_to_clipboard_checked(std::slice::from_ref(&f1), Some(seq_before), None)
                .unwrap();
        match outcome {
            ClipboardWriteOutcome::Written {
                count,
                sequence_number,
            } => {
                assert_eq!(count, 1);
                assert_ne!(sequence_number, seq_before);
            }
            ClipboardWriteOutcome::SupersededByExternal => {
                panic!("matching sequence number should write cleanly");
            }
        }

        let stale_seq = clipboard_sequence_number();
        let _external = bump_mock_clipboard_sequence();
        let superseded = copy_files_to_clipboard_checked(&[f1], Some(stale_seq), None).unwrap();
        assert_eq!(superseded, ClipboardWriteOutcome::SupersededByExternal);
    }
}
