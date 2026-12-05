//! High-throughput on-demand local ONNX subject cutout engine for Linux (ARM64 / x86_64).
//!
//! Strictly adheres to Charkle's cross-platform subject cutout specification:
//! - Commercially permissible open model only: Apache-2.0 `isnet-general-use`
//!   (non-commercial RMBG-1.4/2.0 models are explicitly disallowed).
//! - Pure-Rust `tract-onnx` runtime (gated behind `cutout-onnx` feature so `charkle-cli` stays lean).
//! - Tight contiguous-slice pixel loops + fast Sub-filtered PNG encoding for multi-megapixel images.
//! - Foreground ratio >= 0.1% and transparent background ratio >= 0.5%, otherwise `NoSubjectDetected`.
//! - Tight bounding box scans `alpha >= 3/255` with optical margin `clamp(round(max(w, h) * 0.02), 4, 48)` px.

use std::path::{Path, PathBuf};

use image::codecs::png::{CompressionType, FilterType as PngFilterType, PngEncoder};
use image::{ColorType, DynamicImage, GenericImageView, ImageEncoder, RgbaImage};
use serde::{Deserialize, Serialize};

pub const CUTOUT_MODEL_ID: &str = "isnet-general-use";
pub const CUTOUT_MODEL_LICENSE: &str = "Apache-2.0";
pub const CUTOUT_MODEL_FILENAME: &str = "isnet-general-use.onnx";
pub const CUTOUT_MODEL_URL: &str =
    "https://github.com/danielgatis/rembg/releases/download/v0.0.0/isnet-general-use.onnx";
pub const CUTOUT_MODEL_MIN_BYTES: u64 = 50 * 1024 * 1024;
pub const CUTOUT_INPUT_SIDE: usize = 1024;
pub const CUTOUT_MAX_EDGE_PX: u32 = 6144;
pub const MIN_FOREGROUND_RATIO: f64 = 0.001;
pub const MIN_BACKGROUND_RATIO: f64 = 0.005;
pub const ALPHA_BBOX_THRESHOLD: u8 = 3;

#[cfg(feature = "cutout-onnx")]
type CachedPlan = tract_onnx::prelude::SimplePlan<
    tract_onnx::prelude::TypedFact,
    Box<dyn tract_onnx::prelude::TypedOp>,
    tract_onnx::prelude::Graph<
        tract_onnx::prelude::TypedFact,
        Box<dyn tract_onnx::prelude::TypedOp>,
    >,
>;

#[cfg(feature = "cutout-onnx")]
static MODEL_CACHE: std::sync::OnceLock<std::sync::Mutex<Option<(PathBuf, CachedPlan)>>> =
    std::sync::OnceLock::new();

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
    ModelDownloadFailed(String),
    NoSubjectDetected,
    InvalidMaskDimensions,
    InferenceFailed(String),
    ImageDecodeFailed(String),
}

impl std::fmt::Display for SubjectCutoutError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::ModelNotInstalled(p) => {
                write!(
                    f,
                    "Subject cutout model ({CUTOUT_MODEL_ID}) is not installed at {p}"
                )
            }
            Self::ModelDownloadFailed(e) => write!(f, "Failed to download cutout model: {e}"),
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
    let installed = meta
        .as_ref()
        .map(|m| m.is_file() && m.len() >= CUTOUT_MODEL_MIN_BYTES)
        .unwrap_or(false);
    CutoutModelStatus {
        model_id: CUTOUT_MODEL_ID.to_string(),
        license: CUTOUT_MODEL_LICENSE.to_string(),
        installed,
        model_path: path.display().to_string(),
        file_size_bytes: meta.map(|m| m.len()).unwrap_or(0),
        download_url: CUTOUT_MODEL_URL.to_string(),
    }
}

pub async fn download_cutout_model_async(
    custom_path: Option<&Path>,
) -> Result<CutoutModelStatus, SubjectCutoutError> {
    let target = custom_path
        .map(Path::to_path_buf)
        .unwrap_or_else(default_cutout_model_path);
    if let Some(parent) = target.parent() {
        tokio::fs::create_dir_all(parent)
            .await
            .map_err(|e| SubjectCutoutError::ModelDownloadFailed(e.to_string()))?;
    }

    let client = reqwest::Client::builder()
        .timeout(std::time::Duration::from_secs(600))
        .build()
        .map_err(|e| SubjectCutoutError::ModelDownloadFailed(e.to_string()))?;

    let resp = client
        .get(CUTOUT_MODEL_URL)
        .send()
        .await
        .map_err(|e| SubjectCutoutError::ModelDownloadFailed(e.to_string()))?;

    if !resp.status().is_success() {
        return Err(SubjectCutoutError::ModelDownloadFailed(format!(
            "HTTP {}",
            resp.status()
        )));
    }

    let bytes = resp
        .bytes()
        .await
        .map_err(|e| SubjectCutoutError::ModelDownloadFailed(e.to_string()))?;

    if (bytes.len() as u64) < CUTOUT_MODEL_MIN_BYTES {
        return Err(SubjectCutoutError::ModelDownloadFailed(format!(
            "Downloaded model too small ({} bytes)",
            bytes.len()
        )));
    }

    let tmp_path = target.with_extension("onnx.downloading");
    tokio::fs::write(&tmp_path, &bytes)
        .await
        .map_err(|e| SubjectCutoutError::ModelDownloadFailed(e.to_string()))?;
    tokio::fs::rename(&tmp_path, &target)
        .await
        .map_err(|e| SubjectCutoutError::ModelDownloadFailed(e.to_string()))?;

    Ok(probe_cutout_model_status(Some(&target)))
}

#[cfg(feature = "cutout-onnx")]
fn load_or_get_model(
    model_path: &Path,
) -> Result<std::sync::MutexGuard<'static, Option<(PathBuf, CachedPlan)>>, SubjectCutoutError> {
    use tract_onnx::prelude::*;
    let cache = MODEL_CACHE.get_or_init(|| std::sync::Mutex::new(None));
    let mut guard = cache
        .lock()
        .map_err(|_| SubjectCutoutError::InferenceFailed("Model cache lock poisoned".to_string()))?;
    let needs_load = match guard.as_ref() {
        Some((cached_path, _)) => cached_path != model_path,
        None => true,
    };
    if needs_load {
        let model = tract_onnx::onnx()
            .model_for_path(model_path)
            .map_err(|e| SubjectCutoutError::InferenceFailed(format!("Load ONNX failed: {e}")))?
            .with_input_fact(
                0,
                InferenceFact::dt_shape(
                    f32::datum_type(),
                    tvec!(1, 3, CUTOUT_INPUT_SIDE, CUTOUT_INPUT_SIDE),
                ),
            )
            .map_err(|e| SubjectCutoutError::InferenceFailed(format!("Input shape failed: {e}")))?
            .into_optimized()
            .map_err(|e| SubjectCutoutError::InferenceFailed(format!("Optimize failed: {e}")))?
            .into_runnable()
            .map_err(|e| SubjectCutoutError::InferenceFailed(format!("Runnable failed: {e}")))?;
        *guard = Some((model_path.to_path_buf(), model));
    }
    Ok(guard)
}

#[cfg(feature = "cutout-onnx")]
pub fn run_subject_cutout_from_path(
    source_path: &Path,
    mode: SubjectCutoutMode,
    custom_model_path: Option<&Path>,
) -> Result<SubjectCutoutOutput, SubjectCutoutError> {
    use image::imageops::FilterType;
    use image::{GrayImage, Luma};
    use tract_onnx::prelude::*;

    let model_path = custom_model_path
        .map(Path::to_path_buf)
        .unwrap_or_else(default_cutout_model_path);
    if !model_path.is_file() {
        return Err(SubjectCutoutError::ModelNotInstalled(
            model_path.display().to_string(),
        ));
    }

    let mut source = image::open(source_path)
        .map_err(|e| SubjectCutoutError::ImageDecodeFailed(e.to_string()))?;
    let (orig_w, orig_h) = source.dimensions();
    if orig_w > CUTOUT_MAX_EDGE_PX || orig_h > CUTOUT_MAX_EDGE_PX {
        source = source.resize(CUTOUT_MAX_EDGE_PX, CUTOUT_MAX_EDGE_PX, FilterType::Triangle);
    }
    let (w, h) = source.dimensions();

    // Contiguous-slice RGB -> NCHW f32 normalization (avoids 1M bounds-checked get_pixel calls)
    let resized = source
        .resize_exact(
            CUTOUT_INPUT_SIDE as u32,
            CUTOUT_INPUT_SIDE as u32,
            FilterType::Triangle,
        )
        .to_rgb8();
    let plane = CUTOUT_INPUT_SIDE * CUTOUT_INPUT_SIDE;
    let mut input_data = vec![0f32; 3 * plane];
    let (r_plane, gb_plane) = input_data.split_at_mut(plane);
    let (g_plane, b_plane) = gb_plane.split_at_mut(plane);
    const INV_255: f32 = 1.0 / 255.0;
    for (idx, rgb) in resized.as_raw().chunks_exact(3).enumerate() {
        r_plane[idx] = (rgb[0] as f32) * INV_255 - 0.5;
        g_plane[idx] = (rgb[1] as f32) * INV_255 - 0.5;
        b_plane[idx] = (rgb[2] as f32) * INV_255 - 0.5;
    }

    let input_tensor: Tensor = tract_onnx::prelude::tract_ndarray::Array4::from_shape_vec(
        (1, 3, CUTOUT_INPUT_SIDE, CUTOUT_INPUT_SIDE),
        input_data,
    )
    .map_err(|e| SubjectCutoutError::InferenceFailed(e.to_string()))?
    .into();

    let guard = load_or_get_model(&model_path)?;
    let (_, runnable) = guard
        .as_ref()
        .ok_or_else(|| SubjectCutoutError::InferenceFailed("Model missing in cache".to_string()))?;

    let outputs = runnable
        .run(tvec!(input_tensor.into()))
        .map_err(|e| SubjectCutoutError::InferenceFailed(e.to_string()))?;
    let first = outputs
        .first()
        .ok_or_else(|| SubjectCutoutError::InferenceFailed("Empty ONNX output".to_string()))?;
    let logits = first
        .to_array_view::<f32>()
        .map_err(|e| SubjectCutoutError::InferenceFailed(e.to_string()))?;

    let mut min_v = f32::INFINITY;
    let mut max_v = f32::NEG_INFINITY;
    for &v in logits.iter() {
        if v < min_v {
            min_v = v;
        }
        if v > max_v {
            max_v = v;
        }
    }
    let inv_span = 255.0 / (max_v - min_v).max(1e-6);

    let mut small_raw = vec![0u8; plane];
    for (dst, &v) in small_raw.iter_mut().zip(logits.iter()) {
        *dst = ((v - min_v) * inv_span).clamp(0.0, 255.0).round() as u8;
    }
    let small_mask = GrayImage::from_raw(CUTOUT_INPUT_SIDE as u32, CUTOUT_INPUT_SIDE as u32, small_raw)
        .unwrap_or_else(|| GrayImage::from_pixel(1, 1, Luma([0])));

    let upsampled = image::imageops::resize(&small_mask, w, h, FilterType::Triangle);
    let alpha_mask = upsampled.into_raw();

    compose_cutout_png(&source, &alpha_mask, mode)
}

#[cfg(not(feature = "cutout-onnx"))]
pub fn run_subject_cutout_from_path(
    _source_path: &Path,
    _mode: SubjectCutoutMode,
    _custom_model_path: Option<&Path>,
) -> Result<SubjectCutoutOutput, SubjectCutoutError> {
    Err(SubjectCutoutError::InferenceFailed(
        "Built without cutout-onnx feature".to_string(),
    ))
}

/// Computes optical padding per cross-platform spec: `clamp(round(max(w, h) * 0.02), 4, 48)`.
pub fn compute_optical_padding(bbox_w: u32, bbox_h: u32) -> u32 {
    let max_dim = bbox_w.max(bbox_h) as f64;
    (max_dim * 0.02).round().clamp(4.0, 48.0) as u32
}

/// Contiguous-slice alpha compositing + tight bounding-box scan + fast Straight Alpha PNG encoding.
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

    let w_usize = w as usize;
    let raw_mut = rgba.as_mut();
    for (idx, (px, &a)) in raw_mut.chunks_exact_mut(4).zip(alpha_mask.iter()).enumerate() {
        px[3] = a;
        if a >= ALPHA_BBOX_THRESHOLD {
            fg_count += 1;
            let x = (idx % w_usize) as u32;
            let y = (idx / w_usize) as u32;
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

    let total = expected as f64;
    let fg_ratio = (fg_count as f64) / total;
    let bg_ratio = (bg_count as f64) / total;
    if fg_ratio < MIN_FOREGROUND_RATIO
        || bg_ratio < MIN_BACKGROUND_RATIO
        || min_x > max_x
        || min_y > max_y
    {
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
    let mut out = Vec::with_capacity(((out_w as usize) * (out_h as usize)).min(8 * 1024 * 1024));
    let encoder = PngEncoder::new_with_quality(
        &mut out,
        CompressionType::Fast,
        PngFilterType::Sub,
    );
    encoder
        .write_image(final_img.as_raw(), out_w, out_h, ColorType::Rgba8.into())
        .map_err(|e| SubjectCutoutError::InferenceFailed(format!("PNG encode error: {e}")))?;

    Ok(SubjectCutoutOutput {
        png_bytes: out,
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
        let img = DynamicImage::ImageRgba8(RgbaImage::from_pixel(
            100,
            100,
            image::Rgba([200, 100, 50, 255]),
        ));

        let empty = vec![0u8; 100 * 100];
        assert_eq!(
            compose_cutout_png(&img, &empty, SubjectCutoutMode::StandaloneTrimmed).unwrap_err(),
            SubjectCutoutError::NoSubjectDetected
        );

        let full = vec![255u8; 100 * 100];
        assert_eq!(
            compose_cutout_png(&img, &full, SubjectCutoutMode::StandaloneTrimmed).unwrap_err(),
            SubjectCutoutError::NoSubjectDetected
        );

        let mut mask = vec![0u8; 100 * 100];
        for y in 40..60 {
            for x in 40..60 {
                mask[y * 100 + x] = 255;
            }
        }
        let trimmed =
            compose_cutout_png(&img, &mask, SubjectCutoutMode::StandaloneTrimmed).unwrap();
        assert_eq!(trimmed.width, 28);
        assert_eq!(trimmed.height, 28);

        let full_canvas = compose_cutout_png(&img, &mask, SubjectCutoutMode::NewVersion).unwrap();
        assert_eq!(full_canvas.width, 100);
        assert_eq!(full_canvas.height, 100);
    }
}
