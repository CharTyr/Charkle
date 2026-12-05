//! Linux multi-monitor enumeration, full-desktop screenshot capture (Wayland/X11), and cropping.

use std::io::Cursor;
use std::path::PathBuf;
use std::process::Command;

use image::{GenericImageView, ImageFormat};
use serde::{Deserialize, Serialize};

use crate::{detect_display_server, DisplayServer};

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MonitorCaptureInfo {
    pub index: usize,
    pub left: i32,
    pub top: i32,
    pub width: i32,
    pub height: i32,
    pub dpi_x: u32,
    pub dpi_y: u32,
    pub scale_factor: f64,
    pub is_primary: bool,
}

#[derive(Debug, Clone, Copy, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VirtualDesktopBounds {
    pub left: i32,
    pub top: i32,
    pub width: u32,
    pub height: u32,
}

#[derive(Debug, Clone)]
pub struct CapturedDesktopFrame {
    pub bounds: VirtualDesktopBounds,
    pub monitors: Vec<MonitorCaptureInfo>,
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
    pub png_bytes: Vec<u8>,
}

pub fn enumerate_monitors() -> Vec<MonitorCaptureInfo> {
    if let Some(parsed) = parse_xrandr_monitors() {
        if !parsed.is_empty() {
            return parsed;
        }
    }
    vec![MonitorCaptureInfo {
        index: 0,
        left: 0,
        top: 0,
        width: 1920,
        height: 1080,
        dpi_x: 96,
        dpi_y: 96,
        scale_factor: 1.0,
        is_primary: true,
    }]
}

fn parse_xrandr_monitors() -> Option<Vec<MonitorCaptureInfo>> {
    let output = Command::new("xrandr").arg("--query").output().ok()?;
    if !output.status.success() {
        return None;
    }
    let stdout = String::from_utf8_lossy(&output.stdout);
    let mut monitors = Vec::new();
    for line in stdout.lines() {
        if !line.contains(" connected") {
            continue;
        }
        let is_primary = line.contains(" primary ");
        // Match WxH+X+Y token
        for token in line.split_whitespace() {
            if let Some((wh, xy)) = token.split_once('+') {
                if let (Some((w_s, h_s)), Some((x_s, y_s))) =
                    (wh.split_once('x'), xy.split_once('+'))
                {
                    if let (Ok(width), Ok(height), Ok(left), Ok(top)) = (
                        w_s.parse::<i32>(),
                        h_s.parse::<i32>(),
                        x_s.parse::<i32>(),
                        y_s.parse::<i32>(),
                    ) {
                        monitors.push(MonitorCaptureInfo {
                            index: monitors.len(),
                            left,
                            top,
                            width,
                            height,
                            dpi_x: 96,
                            dpi_y: 96,
                            scale_factor: 1.0,
                            is_primary,
                        });
                        break;
                    }
                }
            }
        }
    }
    if monitors.is_empty() {
        None
    } else {
        if !monitors.iter().any(|m| m.is_primary) {
            monitors[0].is_primary = true;
        }
        Some(monitors)
    }
}

pub fn compute_virtual_bounds(monitors: &[MonitorCaptureInfo]) -> VirtualDesktopBounds {
    if monitors.is_empty() {
        return VirtualDesktopBounds {
            left: 0,
            top: 0,
            width: 1920,
            height: 1080,
        };
    }
    let min_x = monitors.iter().map(|m| m.left).min().unwrap_or(0);
    let min_y = monitors.iter().map(|m| m.top).min().unwrap_or(0);
    let max_x = monitors
        .iter()
        .map(|m| m.left.saturating_add(m.width))
        .max()
        .unwrap_or(1920);
    let max_y = monitors
        .iter()
        .map(|m| m.top.saturating_add(m.height))
        .max()
        .unwrap_or(1080);
    VirtualDesktopBounds {
        left: min_x,
        top: min_y,
        width: (max_x - min_x).max(1) as u32,
        height: (max_y - min_y).max(1) as u32,
    }
}

fn capture_fullscreen_png_to_path(out_path: &PathBuf) -> Result<(), String> {
    let out_str = out_path.to_string_lossy().to_string();
    let display_server = detect_display_server();

    let candidates: Vec<(&str, Vec<String>)> = match display_server {
        DisplayServer::Wayland => vec![
            ("grim", vec![out_str.clone()]),
            (
                "gnome-screenshot",
                vec!["-f".to_string(), out_str.clone()],
            ),
            (
                "spectacle",
                vec![
                    "-b".to_string(),
                    "-n".to_string(),
                    "-f".to_string(),
                    "-o".to_string(),
                    out_str.clone(),
                ],
            ),
        ],
        _ => vec![
            ("scrot", vec![out_str.clone()]),
            ("maim", vec![out_str.clone()]),
            (
                "import",
                vec!["-window".to_string(), "root".to_string(), out_str.clone()],
            ),
            (
                "gnome-screenshot",
                vec!["-f".to_string(), out_str.clone()],
            ),
            (
                "spectacle",
                vec![
                    "-b".to_string(),
                    "-n".to_string(),
                    "-f".to_string(),
                    "-o".to_string(),
                    out_str.clone(),
                ],
            ),
        ],
    };

    for (bin, args) in candidates {
        if let Ok(status) = Command::new(bin).args(&args).status() {
            if status.success() && out_path.is_file() {
                return Ok(());
            }
        }
    }

    Err(
        "No Linux screenshot backend available (install grim on Wayland, or scrot/maim/gnome-screenshot/spectacle on X11)."
            .to_string(),
    )
}

pub fn capture_virtual_desktop() -> Result<CapturedDesktopFrame, String> {
    let temp = tempfile::Builder::new()
        .prefix("charkle-capture-")
        .suffix(".png")
        .tempfile()
        .map_err(|e| format!("Failed to create capture temp file: {e}"))?;
    let out_path = temp.path().to_path_buf();
    capture_fullscreen_png_to_path(&out_path)?;

    let png_bytes =
        std::fs::read(&out_path).map_err(|e| format!("Failed to read captured screenshot: {e}"))?;
    let img = image::load_from_memory(&png_bytes)
        .map_err(|e| format!("Failed to decode captured PNG: {e}"))?;
    let (width, height) = img.dimensions();
    let rgba = img.to_rgba8().into_raw();

    let mut monitors = enumerate_monitors();
    if monitors.len() == 1 {
        monitors[0].width = width as i32;
        monitors[0].height = height as i32;
    }
    let bounds = VirtualDesktopBounds {
        left: monitors.iter().map(|m| m.left).min().unwrap_or(0),
        top: monitors.iter().map(|m| m.top).min().unwrap_or(0),
        width,
        height,
    };

    Ok(CapturedDesktopFrame {
        bounds,
        monitors,
        width,
        height,
        rgba,
        png_bytes,
    })
}

pub fn configure_capture_window_physical(_hwnd_raw: isize, _bounds: VirtualDesktopBounds) {}

pub fn crop_captured_frame(
    frame: &CapturedDesktopFrame,
    x: u32,
    y: u32,
    width: u32,
    height: u32,
) -> Result<Vec<u8>, String> {
    if width == 0 || height == 0 {
        return Err("Capture crop dimensions must be greater than zero".to_string());
    }
    let img = image::RgbaImage::from_raw(frame.width, frame.height, frame.rgba.clone())
        .ok_or_else(|| "Invalid captured RGBA buffer dimensions".to_string())?;
    let rel_x = x.min(frame.width.saturating_sub(1));
    let rel_y = y.min(frame.height.saturating_sub(1));
    let crop_w = width.min(frame.width.saturating_sub(rel_x)).max(1);
    let crop_h = height.min(frame.height.saturating_sub(rel_y)).max(1);

    let sub = image::imageops::crop_imm(&img, rel_x, rel_y, crop_w, crop_h).to_image();
    let mut png_out = Cursor::new(Vec::new());
    image::DynamicImage::ImageRgba8(sub)
        .write_to(&mut png_out, ImageFormat::Png)
        .map_err(|e| format!("Failed to encode cropped PNG: {e}"))?;
    Ok(png_out.into_inner())
}
