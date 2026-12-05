//! On-demand local ONNX subject cutout engine for Linux (ARM64 / x86_64).
//!
//! Strictly adheres to Charkle's cross-platform subject cutout specification:
//! - Commercially permissible open model only: Apache-2.0 `isnet-general-use`
//!   (non-commercial RMBG-1.4/2.0 models are explicitly disallowed).
//! - Foreground ratio >= 0.1% and transparent background ratio >= 0.5%, otherwise `NoSubjectDetected`.
//! - Tight bounding box scans `alpha >= 3/255` with optical margin `clamp(round(max(w, h) * 0.02), 4, 48)` px.
//! - Outputs Straight Alpha PNG preserving full original resolution (up to 6144px max edge).

use std::io::Cursor;
use std::path::{Path, PathBuf};

use image::{DynamicImage, GenericImageView, ImageFormat, RgbaImage};
use serde::{Deserialize, Serialize};

pub const CUTOUT_MODEL_ID: &str = "isnet-general-use";
pub const CUTOUT_MODEL_LICENSE: &str = "Apache-2.0";
pub const CUTOUT_MODEL_FILENAME: &str = "isnet-general-use.onnx";
pub const CUTOUT_MODEL_URL: &str =
    "https://github.com/danielgatis/rembg/releases/download/v0.0.0/isnet-general-use.onnx";
pub const CUTOUT_MAX_EDGE_PX: u32 = 6144;
pub const MIN_FOREGROUND_RATIO: f64 = 0.001;
pub const MIN_BACKGROUND_RATIO: f64 = 0.005;
pub const ALPHA_BBOX_THRESHOLD: u8 = 3;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SubjectCutoutMode {
    StandaloneTrimmed,
    StandaloneFullCanvas,
    NewVersion,
    CopyToPasteboard,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CutoutModelStatus {
    pub model_id: String,
    pub license: String,
    pub installed: bool,
    pub model_path: String,
    pub file_size_bytes: u64,
    pub download_url: String,
}

#[derive(Debug, Clone)]
pub struct SubjectCutoutOutput {
    pub png_bytes: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub foreground_ratio: f64,
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum SubjectCutoutError {
    ModelNotInstalled(String),
    NoSubjectDetected,
    InvalidMaskDimensions,
    InferenceFailed(String),
    ImageDecodeFailed(String),
}

impl std::fmt::Display for SubjectCutoutError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::ModelNotInstalled(p) => {
                write!(f, "Subject cutout model ({CUTOUT_MODEL_ID}) is not installed at {p}")
            }
            Self::NoSubjectDetected => {
                write!(f, "No distinct foreground subject detected in image")
            }
            Self::InvalidMaskDimensions => write!(f, "Alpha mask dimensions do not match image"),
            Self::InferenceFailed(e) => write!(f, "ONNX cutout inference failed: {e}"),
            Self::ImageDecodeFailed(e) => write!(f, "Failed to decode source image: {e}"),
        }
    }
}

impl std::error::Error for SubjectCutoutError {}

pub fn default_cutout_model_path() -> PathBuf {
    dirs::data_local_dir()
        .unwrap_or_else(std::env::temp_dir)
        .join("charkle")
        .join("models")
        .join(CUTOUT_MODEL_FILENAME)
}

pub fn probe_cutout_model_status(custom_path: Option<&Path>) -> CutoutModelStatus {
    let path = custom_path
        .map(Path::to_path_buf)
        .unwrap_or_else(default_cutout_model_path);
    let meta = std::fs::metadata(&path).ok();
    let installed = meta.as_ref().map(|m| m.is_file() && m.len() > 1024 * 1024).unwrap_or(false);
    CutoutModelStatus {
        model_id: CUTOUT_MODEL_ID.to_string(),
        license: CUTOUT_MODEL_LICENSE.to_string(),
        installed,
        model_path: path.display().to_string(),
        file_size_bytes: meta.map(|m| m.len()).unwrap_or(0),
        download_url: CUTOUT_MODEL_URL.to_string(),
    }
}

/// Computes optical padding per cross-platform spec: `clamp(round(max(w, h) * 0.02), 4, 48)`.
pub fn compute_optical_padding(bbox_w: u32, bbox_h: u32) -> u32 {
    let max_dim = bbox_w.max(bbox_h) as f64;
    (max_dim * 0.02).round().clamp(4.0, 48.0) as u32
}

/// Applies a single-channel 0..255 alpha mask to an RGBA image, validates foreground/background
/// ratios against the Charkle spec, optionally trims to tight bounding box + optical padding,
/// and encodes Straight Alpha PNG bytes.
pub fn compose_cutout_png(
    source: &DynamicImage,
    alpha_mask: &[u8],
    mode: SubjectCutoutMode,
) -> Result<SubjectCutoutOutput, SubjectCutoutError> {
    let (w, h) = source.dimensions();
    let expected = (w as usize).saturating_mul(h as usize);
    if alpha_mask.len() != expected || expected == 0 {
        return Err(SubjectCutoutError::InvalidMaskDimensions);
    }

    let mut rgba = source.to_rgba8();
    let mut fg_count: usize = 0;
    let mut bg_count: usize = 0;
    let mut min_x = w;
    let mut min_y = h;
    let mut max_x = 0u32;
    let mut max_y = 0u32;

    for y in 0..h {
        for x in 0..w {
            let idx = (y as usize) * (w as usize) + (x as usize);
            let a = alpha_mask[idx];
            let px = rgba.get_pixel_mut(x, y);
            px[3] = a;
            if a >= ALPHA_BBOX_THRESHOLD {
                fg_count += 1;
                if x < min_x {
                    min_x = x;
                }
                if y < min_y {
                    min_y = y;
                }
                if x > max_x {
                    max_x = x;
                }
                if y > max_y {
                    max_y = y;
                }
            } else {
                bg_count += 1;
            }
        }
    }

    let total = expected as f64;
    let fg_ratio = (fg_count as f64) / total;
    let bg_ratio = (bg_count as f64) / total;
    if fg_ratio < MIN_FOREGROUND_RATIO || bg_ratio < MIN_BACKGROUND_RATIO || min_x > max_x || min_y > max_y {
        return Err(SubjectCutoutError::NoSubjectDetected);
    }

    let final_img: RgbaImage = match mode {
        SubjectCutoutMode::StandaloneTrimmed | SubjectCutoutMode::CopyToPasteboard => {
            let bbox_w = max_x - min_x + 1;
            let bbox_h = max_y - min_y + 1;
            let pad = compute_optical_padding(bbox_w, bbox_h);
            let crop_x = min_x.saturating_sub(pad);
            let crop_y = min_y.saturating_sub(pad);
            let crop_right = (max_x + 1 + pad).min(w);
            let crop_bottom = (max_y + 1 + pad).min(h);
            image::imageops::crop_imm(
                &rgba,
                crop_x,
                crop_y,
                crop_right - crop_x,
                crop_bottom - crop_y,
            )
            .to_image()
        }
        SubjectCutoutMode::StandaloneFullCanvas | SubjectCutoutMode::NewVersion => rgba,
    };

    let (out_w, out_h) = final_img.dimensions();
    let mut out = Cursor::new(Vec::new());
    DynamicImage::ImageRgba8(final_img)
        .write_to(&mut out, ImageFormat::Png)
        .map_err(|e| SubjectCutoutError::InferenceFailed(format!("PNG encode error: {e}")))?;

    Ok(SubjectCutoutOutput {
        png_bytes: out.into_inner(),
        width: out_w,
        height: out_h,
        foreground_ratio: fg_ratio,
    })
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn cutout_spec_enforces_apache2_model_and_optical_padding() {
        assert_eq!(CUTOUT_MODEL_LICENSE, "Apache-2.0");
        assert!(!CUTOUT_MODEL_ID.to_ascii_lowercase().contains("rmbg"));
        assert_eq!(compute_optical_padding(100, 100), 4);
        assert_eq!(compute_optical_padding(1000, 500), 20);
        assert_eq!(compute_optical_padding(5000, 5000), 48);
    }

    #[test]
    fn compose_cutout_rejects_empty_and_full_masks_and_trims_subject() {
        let img = DynamicImage::ImageRgba8(RgbaImage::from_pixel(100, 100, image::Rgba([200, 100, 50, 255])));

        // Empty mask -> NoSubjectDetected
        let empty = vec![0u8; 100 * 100];
        assert_eq!(
            compose_cutout_png(&img, &empty, SubjectCutoutMode::StandaloneTrimmed).unwrap_err(),
            SubjectCutoutError::NoSubjectDetected
        );

        // Full opaque mask (0% background) -> NoSubjectDetected
        let full = vec![255u8; 100 * 100];
        assert_eq!(
            compose_cutout_png(&img, &full, SubjectCutoutMode::StandaloneTrimmed).unwrap_err(),
            SubjectCutoutError::NoSubjectDetected
        );

        // Centered 20x20 subject -> trimmed to (20 + 2*4) = 28x28
        let mut mask = vec![0u8; 100 * 100];
        for y in 40..60 {
            for x in 40..60 {
                mask[y * 100 + x] = 255;
            }
        }
        let trimmed = compose_cutout_png(&img, &mask, SubjectCutoutMode::StandaloneTrimmed).unwrap();
        assert_eq!(trimmed.width, 28);
        assert_eq!(trimmed.height, 28);

        let full_canvas = compose_cutout_png(&img, &mask, SubjectCutoutMode::NewVersion).unwrap();
        assert_eq!(full_canvas.width, 100);
        assert_eq!(full_canvas.height, 100);
    }
}
