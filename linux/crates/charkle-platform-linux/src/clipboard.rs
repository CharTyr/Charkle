use crate::{PlatformError, PlatformResult};
use arboard::{Clipboard, ImageData};
use std::borrow::Cow;
use std::path::PathBuf;

#[derive(Debug, Clone)]
pub enum ClipboardPayload {
    Text(String),
    ImageRgba {
        width: usize,
        height: usize,
        bytes: Vec<u8>,
    },
    FilePaths(Vec<PathBuf>),
    Empty,
}

pub fn read_clipboard() -> PlatformResult<ClipboardPayload> {
    let mut cb = Clipboard::new()
        .map_err(|e| PlatformError::DesktopService(format!("clipboard init failed: {e}")))?;

    if let Ok(img) = cb.get_image() {
        return Ok(ClipboardPayload::ImageRgba {
            width: img.width,
            height: img.height,
            bytes: img.bytes.into_owned(),
        });
    }

    if let Ok(text) = cb.get_text() {
        let trimmed = text.trim();
        if trimmed.starts_with("file://") {
            let paths = parse_uri_list(trimmed);
            if !paths.is_empty() {
                return Ok(ClipboardPayload::FilePaths(paths));
            }
        }
        if !text.is_empty() {
            return Ok(ClipboardPayload::Text(text));
        }
    }

    Ok(ClipboardPayload::Empty)
}

pub fn write_text(text: &str) -> PlatformResult<()> {
    let mut cb = Clipboard::new()
        .map_err(|e| PlatformError::DesktopService(format!("clipboard init failed: {e}")))?;
    cb.set_text(text.to_string())
        .map_err(|e| PlatformError::DesktopService(format!("clipboard set_text failed: {e}")))
}

pub fn write_rgba_image(width: usize, height: usize, bytes: &[u8]) -> PlatformResult<()> {
    let mut cb = Clipboard::new()
        .map_err(|e| PlatformError::DesktopService(format!("clipboard init failed: {e}")))?;
    let data = ImageData {
        width,
        height,
        bytes: Cow::Borrowed(bytes),
    };
    cb.set_image(data)
        .map_err(|e| PlatformError::DesktopService(format!("clipboard set_image failed: {e}")))
}

pub fn parse_uri_list(raw: &str) -> Vec<PathBuf> {
    raw.lines()
        .filter_map(|line| {
            let line = line.trim();
            if line.is_empty() || line.starts_with('#') {
                return None;
            }
            line.strip_prefix("file://").map(PathBuf::from)
        })
        .collect()
}
