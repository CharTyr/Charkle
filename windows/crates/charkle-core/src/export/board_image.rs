//! Unified pure-Rust Moodboard exporter (1x/2x/3x PNG incl. transparent, JPEG, and vector/alpha PDF).
//!
//! Mirrors macOS `MoodboardExporter.swift` layout bounds, header palette deduplication,
//! raster pixel budgets (`4800pt` logical clamp, `16384px` / `36M px` bitmap cap), honest
//! `effective_scale` / `was_downscaled` reporting, selection-only export subset, Porter-Duff
//! alpha compositing, CJK+Latin text overlays via `resvg`, and single-page vector PDF output
//! (including transparent-background PDF and `/SMask` alpha-preserving asset images).

use std::collections::{HashMap, HashSet};
use std::fmt::Write as _;
use std::io::Cursor;

use charkle_media::tiny_skia;
use image::imageops::FilterType;
use image::{DynamicImage, ImageFormat, RgbaImage};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::error::{CoreError, CoreResult};
use crate::layout::{BoardCommands, BoardGeometry, EditorialLayoutSolver};
use crate::media::MediaPipeline;
use crate::models::core::AssetRecord;
use crate::models::media::ThumbnailTier;
use crate::models::moodboard::{
    BoardConnector, BoardLayoutMode, BoardNode, BoardNodeKind, BoardPoint, BoardRect,
    ConnectorAnchor, ConnectorStyle, GroupTint, MoodboardDocument, NormalizedCropRect, NoteStyle,
};
use crate::wire::swift_codec::{format_swift_uuid, upper_uuid_vec};

const MAX_CANVAS_LOGICAL_SIDE: f64 = 4800.0;
const MAX_BITMAP_SIDE: f64 = 16_384.0;
const MAX_BITMAP_PIXELS: f64 = 36_000_000.0;
const MAX_SAFE_EXPORT_COORD: f64 = 1_000_000.0;
const KAPPA_F32: f32 = 0.552_284_8;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BoardImageFormat {
    #[default]
    Png,
    Jpeg,
    Pdf,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BoardExportBackground {
    #[default]
    MatchAppearance,
    Light,
    Dark,
    Transparent,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MoodboardExportOptions {
    #[serde(default = "default_scale")]
    pub scale: f64,
    #[serde(default)]
    pub format: BoardImageFormat,
    #[serde(default = "default_true")]
    pub include_annotations: bool,
    #[serde(default = "default_true")]
    pub include_palette_strip: bool,
    #[serde(default)]
    pub dark_appearance: bool,
    #[serde(default)]
    pub background: BoardExportBackground,
    #[serde(default = "default_padding")]
    pub padding: f64,
    #[serde(default = "default_container_width")]
    pub container_width: f64,
    #[serde(default)]
    pub export_selection_only: bool,
    #[serde(default, with = "upper_uuid_vec")]
    pub selected_node_ids: Vec<Uuid>,
}

fn default_scale() -> f64 {
    2.0
}
fn default_true() -> bool {
    true
}
fn default_padding() -> f64 {
    40.0
}
fn default_container_width() -> f64 {
    1120.0
}

impl Default for MoodboardExportOptions {
    fn default() -> Self {
        Self {
            scale: 2.0,
            format: BoardImageFormat::Png,
            include_annotations: true,
            include_palette_strip: true,
            dark_appearance: false,
            background: BoardExportBackground::MatchAppearance,
            padding: 40.0,
            container_width: 1120.0,
            export_selection_only: false,
            selected_node_ids: Vec::new(),
        }
    }
}

impl MoodboardExportOptions {
    pub fn uses_transparent_background(&self) -> bool {
        self.background == BoardExportBackground::Transparent
            && matches!(self.format, BoardImageFormat::Png | BoardImageFormat::Pdf)
    }

    pub fn effective_dark_appearance(&self) -> bool {
        match self.background {
            BoardExportBackground::Dark => true,
            BoardExportBackground::Light => false,
            BoardExportBackground::MatchAppearance | BoardExportBackground::Transparent => {
                self.dark_appearance
            }
        }
    }
}

#[derive(Debug, Clone)]
pub struct MoodboardExportOutput {
    pub bytes: Vec<u8>,
    pub width: u32,
    pub height: u32,
    pub requested_scale: f64,
    pub effective_scale: f64,
    pub was_downscaled: bool,
    pub format: BoardImageFormat,
    pub transparent_background: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MoodboardExportReport {
    pub byte_length: usize,
    pub width: u32,
    pub height: u32,
    pub requested_scale: f64,
    pub effective_scale: f64,
    pub was_downscaled: bool,
    pub format: BoardImageFormat,
    pub transparent_background: bool,
}

impl From<&MoodboardExportOutput> for MoodboardExportReport {
    fn from(out: &MoodboardExportOutput) -> Self {
        Self {
            byte_length: out.bytes.len(),
            width: out.width,
            height: out.height,
            requested_scale: out.requested_scale,
            effective_scale: out.effective_scale,
            was_downscaled: out.was_downscaled,
            format: out.format,
            transparent_background: out.transparent_background,
        }
    }
}

pub(crate) struct BoardExportLayout {
    pub resolved_frames: HashMap<Uuid, BoardRect>,
    pub content_min_x: f64,
    pub content_min_y: f64,
    pub padding: f64,
    pub header_height: f64,
    pub includes_header_palette: bool,
    pub content_scale: f64,
    pub canvas_w: f64,
    pub canvas_h: f64,
    pub requested_scale: f64,
    pub raster_scale: f64,
    pub effective_scale: f64,
    pub was_downscaled: bool,
    pub effective_dark: bool,
    pub transparent_background: bool,
}

pub struct BoardImageExporter;

impl BoardImageExporter {
    /// Renders a moodboard document into PNG, JPEG, or PDF bytes.
    pub fn render_bytes(
        document: &MoodboardDocument,
        assets_by_id: &HashMap<Uuid, AssetRecord>,
        media: &MediaPipeline,
        options: &MoodboardExportOptions,
    ) -> CoreResult<Vec<u8>> {
        Ok(Self::render_with_result(document, assets_by_id, media, options)?.bytes)
    }

    /// Renders a moodboard document into PNG, JPEG, or PDF alongside honest scale/dimension metadata.
    pub fn render_with_result(
        document: &MoodboardDocument,
        assets_by_id: &HashMap<Uuid, AssetRecord>,
        media: &MediaPipeline,
        options: &MoodboardExportOptions,
    ) -> CoreResult<MoodboardExportOutput> {
        let effective_doc = select_export_document(document, options)?;

        let layout = compute_export_layout(&effective_doc, assets_by_id, options)?;
        if options.format == BoardImageFormat::Pdf {
            return crate::export::board_pdf::render_pdf(
                &effective_doc,
                assets_by_id,
                media,
                options,
                &layout,
            );
        }

        render_raster(&effective_doc, assets_by_id, media, options, &layout)
    }
}

pub(crate) fn select_export_document(
    document: &MoodboardDocument,
    options: &MoodboardExportOptions,
) -> CoreResult<MoodboardDocument> {
    if !options.export_selection_only {
        return Ok(document.clone());
    }
    if options.selected_node_ids.is_empty() {
        return Err(CoreError::InvalidOperation(
            "当前选区为空，没有可导出的画布元素".to_string(),
        ));
    }
    let selected_set: HashSet<Uuid> = options.selected_node_ids.iter().copied().collect();
    let matched_any = document.nodes.iter().any(|n| selected_set.contains(&n.id));
    if !matched_any {
        return Err(CoreError::InvalidOperation(
            "当前选区未匹配到任何可导出的画布元素".to_string(),
        ));
    }
    Ok(BoardCommands::export_subset(document, &selected_set))
}

pub(crate) fn clamp_export_coord(v: f64) -> f64 {
    v.clamp(-MAX_SAFE_EXPORT_COORD, MAX_SAFE_EXPORT_COORD)
}

fn sanitize_export_rect(rect: BoardRect) -> Option<BoardRect> {
    if !BoardGeometry::is_finite_rect(rect) {
        return None;
    }
    Some(BoardRect::new(
        clamp_export_coord(rect.x),
        clamp_export_coord(rect.y),
        rect.width.clamp(1.0, MAX_SAFE_EXPORT_COORD),
        rect.height.clamp(1.0, MAX_SAFE_EXPORT_COORD),
    ))
}

pub(crate) fn connector_label_midpoint(
    conn: &BoardConnector,
    from_r: BoardRect,
    to_r: BoardRect,
) -> BoardPoint {
    let p0 = resolve_anchor_point(from_r, conn.from_anchor, conn.from_normalized_point, to_r);
    let p1 = resolve_anchor_point(to_r, conn.to_anchor, conn.to_normalized_point, from_r);
    if conn.style == ConnectorStyle::Curved {
        let dist = ((p1.x - p0.x).hypot(p1.y - p0.y) * 0.36).max(48.0);
        let (n1x, n1y) =
            connector_normal_offset(from_r, p0, conn.from_normalized_point.is_some(), p1, dist);
        let (n2x, n2y) =
            connector_normal_offset(to_r, p1, conn.to_normalized_point.is_some(), p0, dist);
        let c0 = BoardPoint::new(p0.x + n1x, p0.y + n1y);
        let c1 = BoardPoint::new(p1.x + n2x, p1.y + n2y);
        BoardPoint::new(
            0.125 * p0.x + 0.375 * c0.x + 0.375 * c1.x + 0.125 * p1.x,
            0.125 * p0.y + 0.375 * c0.y + 0.375 * c1.y + 0.125 * p1.y,
        )
    } else {
        BoardPoint::new((p0.x + p1.x) * 0.5, (p0.y + p1.y) * 0.5)
    }
}

fn compute_export_layout(
    document: &MoodboardDocument,
    assets_by_id: &HashMap<Uuid, AssetRecord>,
    options: &MoodboardExportOptions,
) -> CoreResult<BoardExportLayout> {
    let resolved_frames: HashMap<Uuid, BoardRect> =
        resolve_frames(document, assets_by_id, options.container_width)
            .into_iter()
            .filter_map(|(id, rect)| sanitize_export_rect(rect).map(|safe| (id, safe)))
            .collect();
    if resolved_frames.is_empty() && document.ink_strokes.is_empty() {
        return Err(CoreError::InvalidOperation(
            "当前情绪板里没有可导出的画布内容".to_string(),
        ));
    }

    let mut min_x = f64::INFINITY;
    let mut min_y = f64::INFINITY;
    let mut max_x = f64::NEG_INFINITY;
    let mut max_y = f64::NEG_INFINITY;

    for node in &document.nodes {
        let Some(&rect) = resolved_frames.get(&node.id) else {
            continue;
        };
        let aabb = BoardGeometry::rotated_bounding_box(rect, node.rotation_degrees);
        if !BoardGeometry::is_finite_rect(aabb) {
            continue;
        }
        min_x = min_x.min(clamp_export_coord(aabb.min_x()));
        min_y = min_y.min(clamp_export_coord(aabb.min_y()));
        max_x = max_x.max(clamp_export_coord(aabb.max_x()));
        max_y = max_y.max(clamp_export_coord(aabb.max_y()));
    }

    if options.include_annotations {
        for stroke in &document.ink_strokes {
            let lw = if stroke.line_width.is_finite() {
                stroke.line_width.clamp(1.0, 64.0)
            } else {
                3.0
            };
            for pt in &stroke.points {
                if !pt.x.is_finite() || !pt.y.is_finite() {
                    continue;
                }
                let px = clamp_export_coord(pt.x);
                let py = clamp_export_coord(pt.y);
                min_x = min_x.min(px - lw);
                min_y = min_y.min(py - lw);
                max_x = max_x.max(px + lw);
                max_y = max_y.max(py + lw);
            }
        }
        for conn in &document.connectors {
            let (Some(&from_r), Some(&to_r)) = (
                resolved_frames.get(&conn.from_node_id),
                resolved_frames.get(&conn.to_node_id),
            ) else {
                continue;
            };
            let p0 =
                resolve_anchor_point(from_r, conn.from_anchor, conn.from_normalized_point, to_r);
            let p1 = resolve_anchor_point(to_r, conn.to_anchor, conn.to_normalized_point, from_r);
            min_x = min_x.min(p0.x - 14.0).min(p1.x - 14.0);
            min_y = min_y.min(p0.y - 14.0).min(p1.y - 14.0);
            max_x = max_x.max(p0.x + 14.0).max(p1.x + 14.0);
            max_y = max_y.max(p0.y + 14.0).max(p1.y + 14.0);

            if conn.style == ConnectorStyle::Curved {
                let dist = ((p1.x - p0.x).hypot(p1.y - p0.y) * 0.36).max(48.0);
                let (n1x, n1y) = connector_normal_offset(
                    from_r,
                    p0,
                    conn.from_normalized_point.is_some(),
                    p1,
                    dist,
                );
                let (n2x, n2y) =
                    connector_normal_offset(to_r, p1, conn.to_normalized_point.is_some(), p0, dist);
                let c0 = BoardPoint::new(p0.x + n1x, p0.y + n1y);
                let c1 = BoardPoint::new(p1.x + n2x, p1.y + n2y);
                for t in [0.25_f64, 0.5, 0.75] {
                    let omt = 1.0 - t;
                    let bx = omt.powi(3) * p0.x
                        + 3.0 * omt.powi(2) * t * c0.x
                        + 3.0 * omt * t.powi(2) * c1.x
                        + t.powi(3) * p1.x;
                    let by = omt.powi(3) * p0.y
                        + 3.0 * omt.powi(2) * t * c0.y
                        + 3.0 * omt * t.powi(2) * c1.y
                        + t.powi(3) * p1.y;
                    if bx.is_finite() && by.is_finite() {
                        min_x = min_x.min(bx - 12.0);
                        min_y = min_y.min(by - 12.0);
                        max_x = max_x.max(bx + 12.0);
                        max_y = max_y.max(by + 12.0);
                    }
                }
            }
            if let Some(ref label) = conn.label {
                let trimmed = label.trim();
                if !trimmed.is_empty() {
                    let mid_pt = connector_label_midpoint(conn, from_r, to_r);
                    if mid_pt.x.is_finite() && mid_pt.y.is_finite() {
                        let half_w = ((trimmed.chars().count() as f64) * 7.0 + 16.0).max(36.0);
                        min_x = min_x.min(mid_pt.x - half_w);
                        max_x = max_x.max(mid_pt.x + half_w);
                        min_y = min_y.min(mid_pt.y - 18.0);
                        max_y = max_y.max(mid_pt.y + 18.0);
                    }
                }
            }
        }
    }

    if !min_x.is_finite()
        || !min_y.is_finite()
        || !max_x.is_finite()
        || !max_y.is_finite()
        || max_x <= min_x
        || max_y <= min_y
        || !(max_x - min_x).is_finite()
        || !(max_y - min_y).is_finite()
    {
        min_x = 0.0;
        min_y = 0.0;
        max_x = 960.0;
        max_y = 640.0;
    }

    let padding = if options.padding.is_finite() {
        options.padding.clamp(16.0, 160.0)
    } else {
        40.0
    };

    let has_canvas_palette_strip = document
        .nodes
        .iter()
        .any(|n| matches!(n.kind, BoardNodeKind::PaletteStrip { .. }));
    let includes_header_palette = options.include_palette_strip
        && !document.extracted_palette.is_empty()
        && !has_canvas_palette_strip;
    let header_height = if includes_header_palette { 72.0 } else { 44.0 };

    let raw_w = {
        let span = max_x - min_x;
        if span.is_finite() && span > 0.0 {
            span.max(1.0)
        } else {
            960.0
        }
    };
    let raw_h = {
        let span = max_y - min_y;
        if span.is_finite() && span > 0.0 {
            span.max(1.0)
        } else {
            640.0
        }
    };
    let avail_w = (MAX_CANVAS_LOGICAL_SIDE - padding * 2.0).max(200.0);
    let avail_h = (MAX_CANVAS_LOGICAL_SIDE - padding * 2.0 - header_height).max(200.0);
    let content_scale = {
        let candidate = (avail_w / raw_w).min(avail_h / raw_h).min(1.0);
        if candidate.is_finite() && candidate > 0.0 {
            candidate
        } else {
            1.0
        }
    };

    let raw_canvas_w = raw_w * content_scale + padding * 2.0;
    let raw_canvas_h = raw_h * content_scale + padding * 2.0 + header_height;
    let canvas_w = if raw_canvas_w.is_finite() {
        raw_canvas_w.ceil().clamp(640.0, MAX_CANVAS_LOGICAL_SIDE)
    } else {
        960.0
    };
    let canvas_h = if raw_canvas_h.is_finite() {
        raw_canvas_h.ceil().clamp(420.0, MAX_CANVAS_LOGICAL_SIDE)
    } else {
        640.0
    };

    let requested_scale = if options.format == BoardImageFormat::Pdf {
        1.0
    } else if options.scale.is_finite() {
        options.scale.clamp(1.0, 3.0)
    } else {
        2.0
    };

    let max_scale_by_side = (MAX_BITMAP_SIDE / canvas_w).min(MAX_BITMAP_SIDE / canvas_h);
    let max_scale_by_budget = (MAX_BITMAP_PIXELS / (canvas_w * canvas_h).max(1.0)).sqrt();
    let raster_scale = if options.format == BoardImageFormat::Pdf {
        1.0
    } else {
        requested_scale
            .min(max_scale_by_side)
            .min(max_scale_by_budget)
            .max(0.25)
    };
    let effective_scale = if options.format == BoardImageFormat::Pdf {
        1.0
    } else {
        raster_scale * content_scale
    };
    let was_downscaled =
        options.format != BoardImageFormat::Pdf && effective_scale < requested_scale - 0.05;

    Ok(BoardExportLayout {
        resolved_frames,
        content_min_x: min_x,
        content_min_y: min_y,
        padding,
        header_height,
        includes_header_palette,
        content_scale,
        canvas_w,
        canvas_h,
        requested_scale,
        raster_scale,
        effective_scale,
        was_downscaled,
        effective_dark: options.effective_dark_appearance(),
        transparent_background: options.uses_transparent_background(),
    })
}

fn skia_paint_rgba(r: u8, g: u8, b: u8, a: u8) -> tiny_skia::Paint<'static> {
    let mut paint = tiny_skia::Paint::default();
    paint.set_color_rgba8(r, g, b, a);
    paint.anti_alias = true;
    paint
}

fn build_rounded_rect_path(x: f32, y: f32, w: f32, h: f32, r: f32) -> Option<tiny_skia::Path> {
    if !x.is_finite() || !y.is_finite() || !w.is_finite() || !h.is_finite() || w <= 0.0 || h <= 0.0
    {
        return None;
    }
    let rr = r.clamp(0.0, (w.min(h) * 0.5).max(0.0));
    let mut pb = tiny_skia::PathBuilder::new();
    if rr <= 0.05 {
        pb.move_to(x, y);
        pb.line_to(x + w, y);
        pb.line_to(x + w, y + h);
        pb.line_to(x, y + h);
        pb.close();
        return pb.finish();
    }
    let k = rr * KAPPA_F32;
    let x0 = x;
    let y0 = y;
    let x1 = x + w;
    let y1 = y + h;
    pb.move_to(x0 + rr, y0);
    pb.line_to(x1 - rr, y0);
    pb.cubic_to(x1 - rr + k, y0, x1, y0 + rr - k, x1, y0 + rr);
    pb.line_to(x1, y1 - rr);
    pb.cubic_to(x1, y1 - rr + k, x1 - rr + k, y1, x1 - rr, y1);
    pb.line_to(x0 + rr, y1);
    pb.cubic_to(x0 + rr - k, y1, x0, y1 - rr + k, x0, y1 - rr);
    pb.line_to(x0, y0 + rr);
    pb.cubic_to(x0, y0 + rr - k, x0 + rr - k, y0, x0 + rr, y0);
    pb.close();
    pb.finish()
}

fn build_rounded_rect_mask(w: u32, h: u32, radius: f32) -> Option<tiny_skia::Mask> {
    let mut mask = tiny_skia::Mask::new(w, h)?;
    let path = build_rounded_rect_path(0.0, 0.0, w as f32, h as f32, radius)?;
    mask.fill_path(
        &path,
        tiny_skia::FillRule::Winding,
        true,
        tiny_skia::Transform::identity(),
    );
    Some(mask)
}

fn rgba_image_to_pixmap(img: &RgbaImage) -> Option<tiny_skia::Pixmap> {
    let mut pixmap = tiny_skia::Pixmap::new(img.width(), img.height())?;
    let dst = pixmap.data_mut();
    for (d, s) in dst.chunks_exact_mut(4).zip(img.as_raw().chunks_exact(4)) {
        let premul = tiny_skia::ColorU8::from_rgba(s[0], s[1], s[2], s[3]).premultiply();
        d[0] = premul.red();
        d[1] = premul.green();
        d[2] = premul.blue();
        d[3] = premul.alpha();
    }
    Some(pixmap)
}

fn pixmap_to_rgba_image(pixmap: &tiny_skia::Pixmap) -> RgbaImage {
    let w = pixmap.width();
    let h = pixmap.height();
    let mut out = RgbaImage::new(w, h);
    for (dst, src) in out
        .as_flat_samples_mut()
        .samples
        .chunks_exact_mut(4)
        .zip(pixmap.data().chunks_exact(4))
    {
        let a = src[3];
        if a == 0 {
            dst.copy_from_slice(&[0, 0, 0, 0]);
        } else if a == 255 {
            dst.copy_from_slice(src);
        } else {
            let af = (a as f32) / 255.0;
            dst[0] = ((src[0] as f32) / af).round().clamp(0.0, 255.0) as u8;
            dst[1] = ((src[1] as f32) / af).round().clamp(0.0, 255.0) as u8;
            dst[2] = ((src[2] as f32) / af).round().clamp(0.0, 255.0) as u8;
            dst[3] = a;
        }
    }
    out
}

fn render_raster(
    document: &MoodboardDocument,
    assets_by_id: &HashMap<Uuid, AssetRecord>,
    media: &MediaPipeline,
    options: &MoodboardExportOptions,
    layout: &BoardExportLayout,
) -> CoreResult<MoodboardExportOutput> {
    let rs = layout.raster_scale;
    let total_scale = layout.content_scale * rs;
    let canvas_w = (layout.canvas_w * rs).round().clamp(1.0, MAX_BITMAP_SIDE) as u32;
    let canvas_h = (layout.canvas_h * rs).round().clamp(1.0, MAX_BITMAP_SIDE) as u32;

    let mut pixmap = tiny_skia::Pixmap::new(canvas_w, canvas_h)
        .ok_or_else(|| CoreError::Media("Failed to allocate raster export pixmap".to_string()))?;
    if !layout.transparent_background {
        let bg = if layout.effective_dark {
            tiny_skia::Color::from_rgba8(0x14, 0x15, 0x18, 255)
        } else {
            tiny_skia::Color::from_rgba8(0xF5, 0xF5, 0xF6, 255)
        };
        pixmap.fill(bg);
    }

    let to_px_f64 = |x: f64, y: f64| -> (f64, f64) {
        let lx = layout.padding + (x - layout.content_min_x) * layout.content_scale;
        let ly = layout.padding
            + layout.header_height
            + (y - layout.content_min_y) * layout.content_scale;
        (lx * rs, ly * rs)
    };

    let bilinear_paint = tiny_skia::PixmapPaint {
        opacity: 1.0,
        blend_mode: tiny_skia::BlendMode::SourceOver,
        quality: tiny_skia::FilterQuality::Bilinear,
    };

    // 1. Optional top header palette swatches (deduplicated) + crisp header title/subtitle
    if layout.includes_header_palette {
        let swatches: Vec<&str> = document
            .extracted_palette
            .iter()
            .take(7)
            .map(|c| c.hex.as_str())
            .collect();
        let sw_w = (28.0 * rs) as f32;
        let sw_h = (20.0 * rs) as f32;
        let sw_gap = (6.0 * rs) as f32;
        let start_x = (layout.padding * rs) as f32;
        let start_y = ((layout.padding + 44.0) * rs) as f32;
        for (idx, hex) in swatches.iter().enumerate() {
            let sx = start_x + (idx as f32) * (sw_w + sw_gap);
            let (r, g, b) = parse_hex_rgb(hex);
            if let Some(path) = build_rounded_rect_path(sx, start_y, sw_w, sw_h, (6.0 * rs) as f32)
            {
                let paint = skia_paint_rgba(r, g, b, 255);
                pixmap.fill_path(
                    &path,
                    &paint,
                    tiny_skia::FillRule::Winding,
                    tiny_skia::Transform::identity(),
                    None,
                );
            }
        }
    }

    if let Some((header_svg, header_w, header_h)) = render_header_text_overlay_svg(document, layout)
    {
        let max_side =
            ((header_w.max(header_h) * rs).round() as u32).clamp(32, canvas_w.max(canvas_h));
        if let Some(DynamicImage::ImageRgba8(header_rgba)) =
            charkle_media::artwork::MediaArtwork::render_svg_with_fonts(
                header_svg.as_bytes(),
                max_side,
            )
        {
            if let Some(header_pm) = rgba_image_to_pixmap(&header_rgba) {
                let dst_w = (header_w * rs) as f32;
                let dst_h = (header_h * rs) as f32;
                let sx = dst_w / (header_pm.width().max(1) as f32);
                let sy = dst_h / (header_pm.height().max(1) as f32);
                pixmap.draw_pixmap(
                    0,
                    0,
                    header_pm.as_ref(),
                    &bilinear_paint,
                    tiny_skia::Transform::from_scale(sx, sy),
                    None,
                );
            }
        }
    }

    // 2. Order: GroupFrames first, then z_index ascending, then UUID ascending.
    // Each node's own text is composited immediately at that node's z-layer so higher-z nodes
    // cleanly occlude lower-z notes/groups and rotated frames stay perfectly aligned with text.
    let mut ordered_nodes = document.nodes.clone();
    ordered_nodes.sort_by(|lhs, rhs| {
        let l_grp = matches!(lhs.kind, BoardNodeKind::GroupFrame { .. });
        let r_grp = matches!(rhs.kind, BoardNodeKind::GroupFrame { .. });
        r_grp
            .cmp(&l_grp)
            .then_with(|| lhs.z_index.cmp(&rhs.z_index))
            .then_with(|| format_swift_uuid(&lhs.id).cmp(&format_swift_uuid(&rhs.id)))
    });

    for node in &ordered_nodes {
        let Some(&rect) = layout.resolved_frames.get(&node.id) else {
            continue;
        };
        if !BoardGeometry::is_finite_rect(rect) {
            continue;
        }
        let (cx, cy) = to_px_f64(rect.x, rect.y);
        let cw = (rect.width * total_scale).clamp(1.0, MAX_BITMAP_SIDE);
        let ch = (rect.height * total_scale).clamp(1.0, MAX_BITMAP_SIDE);
        let rot = if node.rotation_degrees.is_finite() {
            node.rotation_degrees
        } else {
            0.0
        };
        let mid_x = (cx + cw * 0.5) as f32;
        let mid_y = (cy + ch * 0.5) as f32;
        let node_xform = if rot.abs() > 0.05 {
            tiny_skia::Transform::from_rotate_at(rot as f32, mid_x, mid_y)
        } else {
            tiny_skia::Transform::identity()
        };
        let radius = (12.0 * total_scale).clamp(0.0, (cw.min(ch) * 0.5).max(0.0)) as f32;

        match &node.kind {
            BoardNodeKind::GroupFrame { tint, .. } => {
                let (r, g, b) = parse_hex_rgb(group_tint_hex(*tint));
                let fill_a = if layout.effective_dark { 21 } else { 12 };
                if let Some(path) =
                    build_rounded_rect_path(cx as f32, cy as f32, cw as f32, ch as f32, radius)
                {
                    let fill_paint = skia_paint_rgba(r, g, b, fill_a);
                    pixmap.fill_path(
                        &path,
                        &fill_paint,
                        tiny_skia::FillRule::Winding,
                        node_xform,
                        None,
                    );
                    let stroke_paint = skia_paint_rgba(r, g, b, 140);
                    let stroke = tiny_skia::Stroke {
                        width: (1.25 * total_scale).clamp(1.0, 24.0) as f32,
                        line_join: tiny_skia::LineJoin::Round,
                        line_cap: tiny_skia::LineCap::Round,
                        ..Default::default()
                    };
                    pixmap.stroke_path(&path, &stroke_paint, &stroke, node_xform, None);
                }
            }
            BoardNodeKind::Note { style, .. } => {
                let (bg_hex, _fg_hex, border_hex) = note_style_hex(*style);
                let (fr, fg, fb) = parse_hex_rgb(bg_hex);
                let (br, bg_c, bb) = parse_hex_rgb(border_hex);
                if let Some(path) =
                    build_rounded_rect_path(cx as f32, cy as f32, cw as f32, ch as f32, radius)
                {
                    let fill_paint = skia_paint_rgba(fr, fg, fb, 255);
                    pixmap.fill_path(
                        &path,
                        &fill_paint,
                        tiny_skia::FillRule::Winding,
                        node_xform,
                        None,
                    );
                    let stroke_paint = skia_paint_rgba(br, bg_c, bb, 255);
                    let stroke = tiny_skia::Stroke {
                        width: (1.2 * total_scale).clamp(1.0, 24.0) as f32,
                        line_join: tiny_skia::LineJoin::Round,
                        line_cap: tiny_skia::LineCap::Round,
                        ..Default::default()
                    };
                    pixmap.stroke_path(&path, &stroke_paint, &stroke, node_xform, None);
                }
            }
            BoardNodeKind::PaletteStrip {
                colors,
                auto_sync_with_board,
            } => {
                let active = if *auto_sync_with_board && !document.extracted_palette.is_empty() {
                    &document.extracted_palette
                } else {
                    colors
                };
                let hexes: Vec<&str> = if active.is_empty() {
                    vec!["#8B95A1"]
                } else {
                    active.iter().map(|c| c.hex.as_str()).collect()
                };
                let pw = cw.round().clamp(1.0, MAX_BITMAP_SIDE) as u32;
                let ph = ch.round().clamp(1.0, MAX_BITMAP_SIDE) as u32;
                if let Some(mut strip_pm) = tiny_skia::Pixmap::new(pw, ph) {
                    let mask = build_rounded_rect_mask(pw, ph, radius);
                    let n = hexes.len().max(1);
                    let seg_w = (pw as f32) / (n as f32);
                    for (idx, hex) in hexes.iter().enumerate() {
                        let sx = (idx as f32) * seg_w;
                        let sw = if idx + 1 == n {
                            (pw as f32 - sx).max(1.0)
                        } else {
                            seg_w + 0.5
                        };
                        if let Some(rect_path) =
                            build_rounded_rect_path(sx, 0.0, sw, ph as f32, 0.0)
                        {
                            let (r, g, b) = parse_hex_rgb(hex);
                            let paint = skia_paint_rgba(r, g, b, 255);
                            strip_pm.fill_path(
                                &rect_path,
                                &paint,
                                tiny_skia::FillRule::Winding,
                                tiny_skia::Transform::identity(),
                                mask.as_ref(),
                            );
                        }
                    }
                    let local_xform = node_xform
                        .pre_translate(cx as f32, cy as f32)
                        .pre_scale((cw as f32) / (pw as f32), (ch as f32) / (ph as f32));
                    pixmap.draw_pixmap(0, 0, strip_pm.as_ref(), &bilinear_paint, local_xform, None);
                }
            }
            BoardNodeKind::AssetRef { asset_id, crop, .. } => {
                if let Some(raw_img) = load_asset_image(*asset_id, assets_by_id, media) {
                    // Arbitrary-angle card rotation is applied via `node_xform` (matching UI & PDF).
                    let img = prepare_asset_image(
                        raw_img,
                        *crop,
                        node.flip_horizontal,
                        node.flip_vertical,
                        0.0,
                    );
                    if img.width() >= 1 && img.height() >= 1 {
                        let target_w = cw.round().clamp(1.0, MAX_BITMAP_SIDE) as u32;
                        let target_h = ch.round().clamp(1.0, MAX_BITMAP_SIDE) as u32;
                        let fitted = crop_to_aspect_fill(&img, target_w, target_h);
                        let resized = fitted
                            .resize_exact(target_w, target_h, FilterType::Lanczos3)
                            .to_rgba8();
                        if let Some(src_pm) = rgba_image_to_pixmap(&resized) {
                            let local_xform =
                                node_xform.pre_translate(cx as f32, cy as f32).pre_scale(
                                    (cw as f32) / (target_w as f32),
                                    (ch as f32) / (target_h as f32),
                                );
                            if radius > 0.5 {
                                if let (Some(mut clipped), Some(mask)) = (
                                    tiny_skia::Pixmap::new(target_w, target_h),
                                    build_rounded_rect_mask(target_w, target_h, radius),
                                ) {
                                    clipped.draw_pixmap(
                                        0,
                                        0,
                                        src_pm.as_ref(),
                                        &tiny_skia::PixmapPaint::default(),
                                        tiny_skia::Transform::identity(),
                                        Some(&mask),
                                    );
                                    pixmap.draw_pixmap(
                                        0,
                                        0,
                                        clipped.as_ref(),
                                        &bilinear_paint,
                                        local_xform,
                                        None,
                                    );
                                }
                            } else {
                                pixmap.draw_pixmap(
                                    0,
                                    0,
                                    src_pm.as_ref(),
                                    &bilinear_paint,
                                    local_xform,
                                    None,
                                );
                            }
                        }
                    }
                } else {
                    let (pr, pg, pb) = if layout.effective_dark {
                        (38u8, 42u8, 48u8)
                    } else {
                        (225u8, 224u8, 220u8)
                    };
                    if let Some(path) =
                        build_rounded_rect_path(cx as f32, cy as f32, cw as f32, ch as f32, radius)
                    {
                        let paint = skia_paint_rgba(pr, pg, pb, 255);
                        pixmap.fill_path(
                            &path,
                            &paint,
                            tiny_skia::FillRule::Winding,
                            node_xform,
                            None,
                        );
                    }
                }
            }
        }

        // Composite this node's own text right on top of the node in its exact z-order layer
        if let Some((node_svg, logical_w, logical_h)) =
            render_node_text_overlay_svg(node, document, layout)
        {
            let max_side =
                ((logical_w.max(logical_h) * rs).round() as u32).clamp(16, canvas_w.max(canvas_h));
            if let Some(DynamicImage::ImageRgba8(text_rgba)) =
                charkle_media::artwork::MediaArtwork::render_svg_with_fonts(
                    node_svg.as_bytes(),
                    max_side,
                )
            {
                if let Some(text_pm) = rgba_image_to_pixmap(&text_rgba) {
                    let dst_w = (logical_w * rs).clamp(1.0, cw) as f32;
                    let dst_h = (logical_h * rs).clamp(1.0, ch) as f32;
                    let local_xform = node_xform.pre_translate(cx as f32, cy as f32).pre_scale(
                        dst_w / (text_pm.width().max(1) as f32),
                        dst_h / (text_pm.height().max(1) as f32),
                    );
                    pixmap.draw_pixmap(0, 0, text_pm.as_ref(), &bilinear_paint, local_xform, None);
                }
            }
        }
    }

    // 3. Annotations: Connectors + Ink Strokes + Connector Midpoint Labels
    if options.include_annotations {
        for conn in &document.connectors {
            if let (Some(&from_r), Some(&to_r)) = (
                layout.resolved_frames.get(&conn.from_node_id),
                layout.resolved_frames.get(&conn.to_node_id),
            ) {
                if BoardGeometry::is_finite_rect(from_r) && BoardGeometry::is_finite_rect(to_r) {
                    draw_connector_pixmap(&mut pixmap, conn, from_r, to_r, layout);
                }
            }
        }
        for stroke in &document.ink_strokes {
            let pts: Vec<(f32, f32)> = stroke
                .points
                .iter()
                .filter(|p| p.x.is_finite() && p.y.is_finite())
                .map(|p| {
                    let (x, y) = to_px_f64(clamp_export_coord(p.x), clamp_export_coord(p.y));
                    (x as f32, y as f32)
                })
                .collect();
            if pts.len() < 2 {
                continue;
            }
            let safe_op = if stroke.opacity.is_finite() {
                stroke.opacity.clamp(0.05, 1.0)
            } else {
                0.92
            };
            let alpha = (safe_op * 255.0).round() as u8;
            let (r, g, b) = parse_hex_rgb(&stroke.color_hex);
            let safe_w = if stroke.line_width.is_finite() {
                stroke.line_width
            } else {
                3.0
            };
            let thickness = (safe_w * total_scale).clamp(1.0, 48.0) as f32;
            let mut pb = tiny_skia::PathBuilder::new();
            pb.move_to(pts[0].0, pts[0].1);
            if pts.len() == 2 {
                pb.line_to(pts[1].0, pts[1].1);
            } else {
                for i in 1..(pts.len() - 1) {
                    let ctrl = pts[i];
                    let mid = ((ctrl.0 + pts[i + 1].0) * 0.5, (ctrl.1 + pts[i + 1].1) * 0.5);
                    pb.quad_to(ctrl.0, ctrl.1, mid.0, mid.1);
                }
                let last = pts[pts.len() - 1];
                pb.line_to(last.0, last.1);
            }
            if let Some(path) = pb.finish() {
                let paint = skia_paint_rgba(r, g, b, alpha);
                let sk_stroke = tiny_skia::Stroke {
                    width: thickness,
                    line_cap: tiny_skia::LineCap::Round,
                    line_join: tiny_skia::LineJoin::Round,
                    ..Default::default()
                };
                pixmap.stroke_path(
                    &path,
                    &paint,
                    &sk_stroke,
                    tiny_skia::Transform::identity(),
                    None,
                );
            }
        }

        if let Some(conn_svg) = render_connector_labels_overlay_svg(document, layout) {
            if let Some(DynamicImage::ImageRgba8(conn_rgba)) =
                charkle_media::artwork::MediaArtwork::render_svg_with_fonts(
                    conn_svg.as_bytes(),
                    canvas_w.max(canvas_h),
                )
            {
                if let Some(conn_pm) = rgba_image_to_pixmap(&conn_rgba) {
                    let sx = (canvas_w as f32) / (conn_pm.width().max(1) as f32);
                    let sy = (canvas_h as f32) / (conn_pm.height().max(1) as f32);
                    pixmap.draw_pixmap(
                        0,
                        0,
                        conn_pm.as_ref(),
                        &bilinear_paint,
                        tiny_skia::Transform::from_scale(sx, sy),
                        None,
                    );
                }
            }
        }
    }

    let canvas = pixmap_to_rgba_image(&pixmap);
    let mut out = Vec::new();
    let dyn_img = DynamicImage::ImageRgba8(canvas);
    match options.format {
        BoardImageFormat::Png => {
            dyn_img
                .write_to(&mut Cursor::new(&mut out), ImageFormat::Png)
                .map_err(|e| CoreError::Media(format!("PNG encode failed: {e}")))?;
        }
        BoardImageFormat::Jpeg => {
            let rgb = dyn_img.to_rgb8();
            let mut enc = image::codecs::jpeg::JpegEncoder::new_with_quality(&mut out, 92);
            enc.encode_image(&rgb)
                .map_err(|e| CoreError::Media(format!("JPEG encode failed: {e}")))?;
        }
        BoardImageFormat::Pdf => unreachable!("PDF handled by board_pdf::render_pdf"),
    }

    Ok(MoodboardExportOutput {
        bytes: out,
        width: canvas_w,
        height: canvas_h,
        requested_scale: layout.requested_scale,
        effective_scale: layout.effective_scale,
        was_downscaled: layout.was_downscaled,
        format: options.format,
        transparent_background: layout.transparent_background,
    })
}

fn escape_xml(raw: &str) -> String {
    let mut out = String::with_capacity(raw.len());
    for ch in raw.chars() {
        match ch {
            '&' => out.push_str("&amp;"),
            '<' => out.push_str("&lt;"),
            '>' => out.push_str("&gt;"),
            '"' => out.push_str("&quot;"),
            '\'' => out.push_str("&#39;"),
            c if c.is_control() && c != '\n' && c != '\t' => {}
            c => out.push(c),
        }
    }
    out
}

fn wrap_text_lines(text: &str, max_width_px: f64, font_size: f64, max_lines: usize) -> Vec<String> {
    let mut lines: Vec<String> = Vec::new();
    let approx_char_w = (font_size * 0.62).max(5.0);
    let max_units = (max_width_px / approx_char_w).floor().max(4.0);
    for para in text.lines() {
        if lines.len() >= max_lines {
            break;
        }
        if para.trim().is_empty() {
            lines.push(String::new());
            continue;
        }
        let mut current = String::new();
        let mut units = 0.0_f64;
        for ch in para.chars() {
            let w = if ch.is_ascii() { 0.85 } else { 1.65 };
            if !current.is_empty() && units + w > max_units {
                lines.push(current);
                if lines.len() >= max_lines {
                    return lines;
                }
                current = String::new();
                units = 0.0;
            }
            current.push(ch);
            units += w;
        }
        if !current.is_empty() {
            lines.push(current);
        }
    }
    lines
}

const BOARD_TEXT_FONT_FAMILY: &str =
    "Microsoft YaHei, Segoe UI, PingFang SC, Noto Sans CJK SC, sans-serif";

/// Builds a compact transparent SVG containing only the board header title & subtitle.
pub(crate) fn render_header_text_overlay_svg(
    document: &MoodboardDocument,
    layout: &BoardExportLayout,
) -> Option<(String, f64, f64)> {
    let title = document.title.trim();
    let subtitle = document.subtitle.trim();
    if title.is_empty() && subtitle.is_empty() {
        return None;
    }
    let w = layout.canvas_w;
    let h = (layout.padding + layout.header_height)
        .min(layout.canvas_h)
        .max(64.0);
    let fg_primary = if layout.effective_dark {
        "#F1F2F4"
    } else {
        "#1D1F23"
    };
    let fg_secondary = if layout.effective_dark {
        "#9BA3AE"
    } else {
        "#5E646E"
    };

    let mut svg = String::with_capacity(512);
    let _ = writeln!(
        svg,
        r#"<svg xmlns="http://www.w3.org/2000/svg" width="{w:.1}" height="{h:.1}" viewBox="0 0 {w:.1} {h:.1}">"#
    );
    if !title.is_empty() {
        let _ = writeln!(
            svg,
            r#"<text x="{:.1}" y="{:.1}" fill="{fg_primary}" font-family="{BOARD_TEXT_FONT_FAMILY}" font-size="20" font-weight="600">{}</text>"#,
            layout.padding,
            layout.padding + 20.0,
            escape_xml(title)
        );
    }
    if !subtitle.is_empty() {
        let _ = writeln!(
            svg,
            r#"<text x="{:.1}" y="{:.1}" fill="{fg_secondary}" font-family="{BOARD_TEXT_FONT_FAMILY}" font-size="12">{}</text>"#,
            layout.padding,
            layout.padding + 37.0,
            escape_xml(subtitle)
        );
    }
    svg.push_str("</svg>");
    Some((svg, w, h))
}

/// Builds a tight, node-local unrotated transparent SVG for a single node's typography so both
/// raster PNG/JPEG and vector PDF composite each node's text at its exact z-order & rotation.
pub(crate) fn render_node_text_overlay_svg(
    node: &BoardNode,
    document: &MoodboardDocument,
    layout: &BoardExportLayout,
) -> Option<(String, f64, f64)> {
    let &rect = layout.resolved_frames.get(&node.id)?;
    if !BoardGeometry::is_finite_rect(rect) {
        return None;
    }
    let s = layout.content_scale;
    let cw = (rect.width * s).max(1.0);
    let ch = (rect.height * s).max(1.0);
    let mut svg_h = ch;

    let mut body = String::new();
    match &node.kind {
        BoardNodeKind::GroupFrame { title, tint } => {
            let t = title.trim();
            if t.is_empty() {
                return None;
            }
            svg_h = (44.0 * s).ceil().max(1.0).min(ch);
            let accent = group_tint_hex(*tint);
            let _ = writeln!(
                body,
                r#"<text x="{:.1}" y="{:.1}" fill="{accent}" font-family="{BOARD_TEXT_FONT_FAMILY}" font-size="{:.1}" font-weight="600">{}</text>"#,
                14.0 * s,
                23.0 * s,
                (13.0 * s).clamp(10.0, 24.0),
                escape_xml(t)
            );
        }
        BoardNodeKind::Note {
            title,
            text,
            style,
            font_size,
        } => {
            let clean_title = title.as_deref().map(str::trim).filter(|v| !v.is_empty());
            if clean_title.is_none() && text.trim().is_empty() {
                return None;
            }
            let (_bg, fg, _border) = note_style_hex(*style);
            let base_fs = if font_size.is_finite() {
                (font_size.clamp(12.0, 96.0) * s).clamp(10.0, 96.0)
            } else {
                14.0 * s
            };
            let pad_x = (14.0 * s).max(8.0);
            let mut cursor_y = (14.0 * s).max(8.0);
            let avail_w = (cw - pad_x * 2.0).max(32.0);
            if let Some(t) = clean_title {
                let tfs = (base_fs + 1.0).min(96.0);
                cursor_y += tfs;
                let _ = writeln!(
                    body,
                    r#"<text x="{pad_x:.1}" y="{cursor_y:.1}" fill="{fg}" font-family="{BOARD_TEXT_FONT_FAMILY}" font-size="{tfs:.1}" font-weight="600">{}</text>"#,
                    escape_xml(t)
                );
                cursor_y += 6.0 * s;
            }
            let line_h = base_fs * 1.42;
            let max_lines = (((ch - cursor_y - 8.0) / line_h).floor() as usize).clamp(1, 24);
            for line in wrap_text_lines(text, avail_w, base_fs, max_lines) {
                cursor_y += line_h;
                if cursor_y > ch - 4.0 {
                    break;
                }
                if !line.is_empty() {
                    let _ = writeln!(
                        body,
                        r#"<text x="{pad_x:.1}" y="{cursor_y:.1}" fill="{fg}" font-family="{BOARD_TEXT_FONT_FAMILY}" font-size="{base_fs:.1}">{}</text>"#,
                        escape_xml(&line)
                    );
                }
            }
        }
        BoardNodeKind::PaletteStrip {
            colors,
            auto_sync_with_board,
        } => {
            let active = if *auto_sync_with_board && !document.extracted_palette.is_empty() {
                &document.extracted_palette
            } else {
                colors
            };
            if active.is_empty() {
                return None;
            }
            let n = active.len().max(1);
            let seg_w = cw / (n as f64);
            if seg_w < 66.0 {
                return None;
            }
            for (idx, c) in active.iter().enumerate() {
                let tx = (idx as f64) * seg_w + seg_w * 0.5;
                let ty = ch * 0.5 + 4.0;
                let text_col = if is_light_hex(&c.hex) {
                    "#1D1F23"
                } else {
                    "#F5F5F6"
                };
                let _ = writeln!(
                    body,
                    r#"<text x="{tx:.1}" y="{ty:.1}" text-anchor="middle" fill="{text_col}" font-family="Consolas, monospace, {BOARD_TEXT_FONT_FAMILY}" font-size="11" font-weight="600">{}</text>"#,
                    escape_xml(&c.hex.to_uppercase())
                );
            }
        }
        BoardNodeKind::AssetRef { .. } => return None,
    }

    if body.is_empty() {
        return None;
    }
    let mut svg = String::with_capacity(body.len() + 128);
    let _ = writeln!(
        svg,
        r#"<svg xmlns="http://www.w3.org/2000/svg" width="{cw:.1}" height="{svg_h:.1}" viewBox="0 0 {cw:.1} {svg_h:.1}">"#
    );
    svg.push_str(&body);
    svg.push_str("</svg>");
    Some((svg, cw, svg_h))
}

/// Builds a pure transparent SVG containing connector midpoint label pills placed along exact
/// straight/elbow/cubic-Bézier (`t = 0.5`) midpoints.
pub(crate) fn render_connector_labels_overlay_svg(
    document: &MoodboardDocument,
    layout: &BoardExportLayout,
) -> Option<String> {
    let w = layout.canvas_w;
    let h = layout.canvas_h;
    let s = layout.content_scale;
    let fg_primary = if layout.effective_dark {
        "#F1F2F4"
    } else {
        "#1D1F23"
    };
    let pill_bg = if layout.effective_dark {
        "#23262C"
    } else {
        "#FFFFFF"
    };
    let to_canvas = |x: f64, y: f64| -> (f64, f64) {
        (
            layout.padding + (x - layout.content_min_x) * s,
            layout.padding + layout.header_height + (y - layout.content_min_y) * s,
        )
    };

    let mut body = String::new();
    for conn in &document.connectors {
        let Some(label) = conn
            .label
            .as_deref()
            .map(str::trim)
            .filter(|v| !v.is_empty())
        else {
            continue;
        };
        let (Some(&from_r), Some(&to_r)) = (
            layout.resolved_frames.get(&conn.from_node_id),
            layout.resolved_frames.get(&conn.to_node_id),
        ) else {
            continue;
        };
        let mid_world = connector_label_midpoint(conn, from_r, to_r);
        let (mx, my) = to_canvas(mid_world.x, mid_world.y);
        let pill_w = ((label.chars().count() as f64) * 8.5 + 18.0).max(40.0);
        let pill_h = 22.0;
        let _ = writeln!(
            body,
            r#"<rect x="{:.1}" y="{:.1}" width="{pill_w:.1}" height="{pill_h:.1}" rx="11" fill="{pill_bg}" stroke="{}" stroke-width="1"/>"#,
            mx - pill_w * 0.5,
            my - pill_h * 0.5,
            escape_xml(&conn.color_hex)
        );
        let _ = writeln!(
            body,
            r#"<text x="{mx:.1}" y="{:.1}" text-anchor="middle" fill="{fg_primary}" font-family="{BOARD_TEXT_FONT_FAMILY}" font-size="11">{}</text>"#,
            my + 4.0,
            escape_xml(label)
        );
    }

    if body.is_empty() {
        return None;
    }
    let mut svg = String::with_capacity(body.len() + 128);
    let _ = writeln!(
        svg,
        r#"<svg xmlns="http://www.w3.org/2000/svg" width="{w:.1}" height="{h:.1}" viewBox="0 0 {w:.1} {h:.1}">"#
    );
    svg.push_str(&body);
    svg.push_str("</svg>");
    Some(svg)
}

pub(crate) fn prepare_asset_image(
    mut img: DynamicImage,
    crop: Option<NormalizedCropRect>,
    flip_horizontal: bool,
    flip_vertical: bool,
    rotation_degrees: f64,
) -> DynamicImage {
    if let Some(c) = crop {
        let iw = img.width() as f64;
        let ih = img.height() as f64;
        if iw >= 4.0
            && ih >= 4.0
            && c.x.is_finite()
            && c.y.is_finite()
            && c.width.is_finite()
            && c.height.is_finite()
            && c.width > 0.04
            && c.height > 0.04
            && c.area() < 0.99
        {
            let clamped = c.clamped();
            let max_cx = (iw - 1.0).max(0.0);
            let max_cy = (ih - 1.0).max(0.0);
            let cx = (clamped.x * iw).floor().clamp(0.0, max_cx) as u32;
            let cy = (clamped.y * ih).floor().clamp(0.0, max_cy) as u32;
            let avail_w = (iw - cx as f64).max(1.0);
            let avail_h = (ih - cy as f64).max(1.0);
            let cw = (clamped.width * iw).round().clamp(4.0, avail_w) as u32;
            let ch = (clamped.height * ih).round().clamp(4.0, avail_h) as u32;
            if cw >= 1
                && ch >= 1
                && cx.saturating_add(cw) <= img.width()
                && cy.saturating_add(ch) <= img.height()
            {
                img = img.crop_imm(cx, cy, cw, ch);
            }
        }
    }
    if flip_horizontal {
        img = img.fliph();
    }
    if flip_vertical {
        img = img.flipv();
    }
    let norm_rot = if rotation_degrees.is_finite() {
        (rotation_degrees.round() as i32).rem_euclid(360)
    } else {
        0
    };
    if norm_rot == 90 {
        img = img.rotate90();
    } else if norm_rot == 180 {
        img = img.rotate180();
    } else if norm_rot == 270 {
        img = img.rotate270();
    }
    img
}

pub(crate) fn resolve_frames(
    document: &MoodboardDocument,
    assets_by_id: &HashMap<Uuid, AssetRecord>,
    container_width: f64,
) -> HashMap<Uuid, BoardRect> {
    match document.mode {
        BoardLayoutMode::AutoEditorial(cfg) => {
            let solved = EditorialLayoutSolver::solve(
                &document.nodes,
                cfg,
                container_width,
                assets_by_id,
                28.0,
            );
            document
                .nodes
                .iter()
                .filter_map(|n| {
                    solved
                        .frames
                        .get(&format_swift_uuid(&n.id))
                        .map(|&r| (n.id, r))
                })
                .collect()
        }
        BoardLayoutMode::Freeform => document.nodes.iter().map(|n| (n.id, n.frame)).collect(),
    }
}

pub(crate) fn load_asset_image(
    asset_id: Uuid,
    assets_by_id: &HashMap<Uuid, AssetRecord>,
    media: &MediaPipeline,
) -> Option<DynamicImage> {
    if let Some(asset) = assets_by_id.get(&asset_id) {
        if let Some(orig) = media.cached_original(asset) {
            if let Ok(img) = image::open(&orig) {
                return Some(img);
            }
        }
    }
    for tier in [ThumbnailTier::Preview1400, ThumbnailTier::Grid520] {
        if let Some(thumb) = media.thumbnail_url(asset_id, tier) {
            if let Ok(img) = image::open(&thumb) {
                return Some(img);
            }
        }
    }
    None
}

pub(crate) fn note_style_hex(style: NoteStyle) -> (&'static str, &'static str, &'static str) {
    match style {
        NoteStyle::Paper => ("#FFFFFF", "#1D1F23", "#D9DBDE"),
        NoteStyle::Ink => ("#1D1F24", "#F1F2F4", "#3A3D45"),
        NoteStyle::Warm => ("#F7F0E4", "#392F22", "#C9B79C"),
        NoteStyle::Sage => ("#E8F0EA", "#203227", "#9AB5A3"),
        NoteStyle::Slate => ("#E9EEF3", "#1F2B36", "#9EB0C2"),
    }
}

pub(crate) fn group_tint_hex(tint: GroupTint) -> &'static str {
    match tint {
        GroupTint::Neutral => "#7D838B",
        GroupTint::Sand => "#B5956B",
        GroupTint::Sage => "#6B8E76",
        GroupTint::Slate => "#627A94",
        GroupTint::Terracotta => "#BA6B55",
        GroupTint::Ocean => "#4D7E97",
    }
}

pub(crate) fn is_light_hex(hex: &str) -> bool {
    let (r, g, b) = parse_hex_rgb(hex);
    let lum = 0.299 * (r as f64) + 0.587 * (g as f64) + 0.114 * (b as f64);
    lum >= 168.0
}

pub(crate) fn parse_hex_rgb(hex: &str) -> (u8, u8, u8) {
    let clean = hex.trim().trim_start_matches('#');
    if clean.is_ascii() && clean.len() == 6 {
        if let (Ok(r), Ok(g), Ok(b)) = (
            u8::from_str_radix(&clean[0..2], 16),
            u8::from_str_radix(&clean[2..4], 16),
            u8::from_str_radix(&clean[4..6], 16),
        ) {
            return (r, g, b);
        }
    }
    (92, 102, 114)
}

pub(crate) fn crop_to_aspect_fill(
    img: &DynamicImage,
    target_w: u32,
    target_h: u32,
) -> DynamicImage {
    let iw = img.width();
    let ih = img.height();
    if iw < 2 || ih < 2 || target_w == 0 || target_h == 0 {
        return img.clone();
    }
    let img_aspect = (iw as f64) / (ih as f64);
    let box_aspect = (target_w as f64) / (target_h as f64);
    if (img_aspect - box_aspect).abs() < 0.01 {
        return img.clone();
    }
    if img_aspect > box_aspect {
        let crop_w = ((ih as f64) * box_aspect).round().clamp(1.0, iw as f64) as u32;
        let offset_x = (iw.saturating_sub(crop_w)) / 2;
        img.crop_imm(offset_x, 0, crop_w, ih)
    } else {
        let crop_h = ((iw as f64) / box_aspect).round().clamp(1.0, ih as f64) as u32;
        let offset_y = (ih.saturating_sub(crop_h)) / 2;
        img.crop_imm(0, offset_y, iw, crop_h)
    }
}

pub(crate) fn resolve_anchor_point(
    rect: BoardRect,
    anchor: ConnectorAnchor,
    normalized: Option<BoardPoint>,
    other: BoardRect,
) -> BoardPoint {
    if let Some(norm) = normalized {
        let nx = if norm.x.is_finite() {
            norm.x.clamp(0.0, 1.0)
        } else {
            0.5
        };
        let ny = if norm.y.is_finite() {
            norm.y.clamp(0.0, 1.0)
        } else {
            0.5
        };
        return BoardPoint::new(rect.x + nx * rect.width, rect.y + ny * rect.height);
    }
    let resolved = if anchor == ConnectorAnchor::Auto {
        let dx = other.mid_x() - rect.mid_x();
        let dy = other.mid_y() - rect.mid_y();
        if dx.abs() >= dy.abs() {
            if dx >= 0.0 {
                ConnectorAnchor::Trailing
            } else {
                ConnectorAnchor::Leading
            }
        } else if dy >= 0.0 {
            ConnectorAnchor::Bottom
        } else {
            ConnectorAnchor::Top
        }
    } else {
        anchor
    };
    match resolved {
        ConnectorAnchor::Top => BoardPoint::new(rect.mid_x(), rect.min_y()),
        ConnectorAnchor::Bottom => BoardPoint::new(rect.mid_x(), rect.max_y()),
        ConnectorAnchor::Leading => BoardPoint::new(rect.min_x(), rect.mid_y()),
        ConnectorAnchor::Trailing => BoardPoint::new(rect.max_x(), rect.mid_y()),
        ConnectorAnchor::Auto => BoardPoint::new(rect.mid_x(), rect.mid_y()),
    }
}

fn draw_connector_pixmap(
    pixmap: &mut tiny_skia::Pixmap,
    conn: &BoardConnector,
    from_r: BoardRect,
    to_r: BoardRect,
    layout: &BoardExportLayout,
) {
    let rs = layout.raster_scale;
    let total_scale = layout.content_scale * rs;
    let map_pt = |p: BoardPoint| -> (f64, f64) {
        (
            (layout.padding + (p.x - layout.content_min_x) * layout.content_scale) * rs,
            (layout.padding
                + layout.header_height
                + (p.y - layout.content_min_y) * layout.content_scale)
                * rs,
        )
    };

    let p0 = resolve_anchor_point(from_r, conn.from_anchor, conn.from_normalized_point, to_r);
    let p1 = resolve_anchor_point(to_r, conn.to_anchor, conn.to_normalized_point, from_r);
    let (x0, y0) = map_pt(p0);
    let (x1, y1) = map_pt(p1);
    let (r, g, b) = parse_hex_rgb(&conn.color_hex);
    let width = (2.2 * total_scale).max(1.5) as f32;

    let mut pb = tiny_skia::PathBuilder::new();
    pb.move_to(x0 as f32, y0 as f32);
    let tangent_src: (f64, f64) = match conn.style {
        ConnectorStyle::Straight => {
            pb.line_to(x1 as f32, y1 as f32);
            (x0, y0)
        }
        ConnectorStyle::Elbow => {
            let mid_x = (x0 + x1) * 0.5;
            pb.line_to(mid_x as f32, y0 as f32);
            pb.line_to(mid_x as f32, y1 as f32);
            pb.line_to(x1 as f32, y1 as f32);
            if (x1 - mid_x).abs() >= 0.5 {
                (mid_x, y1)
            } else {
                (mid_x, y0)
            }
        }
        ConnectorStyle::Curved => {
            let dist = ((p1.x - p0.x).hypot(p1.y - p0.y) * 0.36).max(48.0);
            let (n1x, n1y) =
                connector_normal_offset(from_r, p0, conn.from_normalized_point.is_some(), p1, dist);
            let (n2x, n2y) =
                connector_normal_offset(to_r, p1, conn.to_normalized_point.is_some(), p0, dist);
            let c0x = x0 + n1x * total_scale;
            let c0y = y0 + n1y * total_scale;
            let c1x = x1 + n2x * total_scale;
            let c1y = y1 + n2y * total_scale;
            pb.cubic_to(
                c0x as f32, c0y as f32, c1x as f32, c1y as f32, x1 as f32, y1 as f32,
            );
            if (x1 - c1x).hypot(y1 - c1y) >= 0.5 {
                (c1x, c1y)
            } else if (x1 - c0x).hypot(y1 - c0y) >= 0.5 {
                (c0x, c0y)
            } else {
                (x0, y0)
            }
        }
    };

    let line_paint = skia_paint_rgba(r, g, b, 235);
    if let Some(path) = pb.finish() {
        let dash = if conn.dashed {
            tiny_skia::StrokeDash::new(
                vec![
                    (6.0 * total_scale).max(3.0) as f32,
                    (5.0 * total_scale).max(2.5) as f32,
                ],
                0.0,
            )
        } else {
            None
        };
        let stroke = tiny_skia::Stroke {
            width,
            line_cap: tiny_skia::LineCap::Round,
            line_join: tiny_skia::LineJoin::Round,
            dash,
            ..Default::default()
        };
        pixmap.stroke_path(
            &path,
            &line_paint,
            &stroke,
            tiny_skia::Transform::identity(),
            None,
        );
    }

    let seg_len = (x1 - tangent_src.0).hypot(y1 - tangent_src.1);
    if seg_len >= 0.5 && seg_len.is_finite() {
        let angle = (y1 - tangent_src.1).atan2(x1 - tangent_src.0);
        let arrow_len = (10.0 * total_scale).max(7.0);
        let spread = std::f64::consts::PI / 6.5;
        let a1x = x1 - arrow_len * (angle - spread).cos();
        let a1y = y1 - arrow_len * (angle - spread).sin();
        let a2x = x1 - arrow_len * (angle + spread).cos();
        let a2y = y1 - arrow_len * (angle + spread).sin();
        let mut apb = tiny_skia::PathBuilder::new();
        apb.move_to(a1x as f32, a1y as f32);
        apb.line_to(x1 as f32, y1 as f32);
        apb.line_to(a2x as f32, a2y as f32);
        if let Some(arrow_path) = apb.finish() {
            let arrow_stroke = tiny_skia::Stroke {
                width,
                line_cap: tiny_skia::LineCap::Round,
                line_join: tiny_skia::LineJoin::Round,
                ..Default::default()
            };
            pixmap.stroke_path(
                &arrow_path,
                &line_paint,
                &arrow_stroke,
                tiny_skia::Transform::identity(),
                None,
            );
        }
    }

    if conn.to_normalized_point.is_some() {
        if let Some(halo) = tiny_skia::PathBuilder::from_circle(
            x1 as f32,
            y1 as f32,
            (8.0 * total_scale).max(6.0) as f32,
        ) {
            let halo_paint = skia_paint_rgba(r, g, b, 56);
            pixmap.fill_path(
                &halo,
                &halo_paint,
                tiny_skia::FillRule::Winding,
                tiny_skia::Transform::identity(),
                None,
            );
        }
        if let Some(dot) = tiny_skia::PathBuilder::from_circle(
            x1 as f32,
            y1 as f32,
            (3.5 * total_scale).max(2.5) as f32,
        ) {
            pixmap.fill_path(
                &dot,
                &line_paint,
                tiny_skia::FillRule::Winding,
                tiny_skia::Transform::identity(),
                None,
            );
        }
    }
}

pub(crate) fn connector_normal_offset(
    rect: BoardRect,
    pt: BoardPoint,
    is_pinpoint: bool,
    other: BoardPoint,
    dist: f64,
) -> (f64, f64) {
    if is_pinpoint {
        let dx = other.x - pt.x;
        let dy = other.y - pt.y;
        let len = dx.hypot(dy).max(1.0);
        let pull = (dist * 0.65).min(len * 0.35);
        return ((dx / len) * pull, (dy / len) * pull);
    }
    if (pt.y - rect.min_y()).abs() < 1.5 {
        return (0.0, -dist);
    }
    if (pt.y - rect.max_y()).abs() < 1.5 {
        return (0.0, dist);
    }
    if (pt.x - rect.min_x()).abs() < 1.5 {
        return (-dist, 0.0);
    }
    if (pt.x - rect.max_x()).abs() < 1.5 {
        return (dist, 0.0);
    }
    ((other.x - pt.x) * 0.25, 0.0)
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::core::MediaKind;
    use crate::models::moodboard::{BoardNode, InkStroke, InkStrokePoint};
    use chrono::Utc;
    use image::Rgba;

    #[test]
    fn exports_transparent_png_solid_pdf_and_transparent_pdf_with_alpha_smask() {
        let dir = tempfile::tempdir().unwrap();
        let media = MediaPipeline::new(dir.path()).unwrap();

        // Create a real transparent RGBA PNG asset (left half transparent, right half red)
        let mut rgba = RgbaImage::from_pixel(64, 64, Rgba([0, 0, 0, 0]));
        for y in 0..64 {
            for x in 32..64 {
                rgba.put_pixel(x, y, Rgba([220, 64, 52, 200]));
            }
        }
        let mut asset = AssetRecord::new("AlphaCutout", "cutout.png");
        asset.media_kind = MediaKind::Image;
        asset.mime_type = "image/png".to_string();
        asset.pixel_width = 64;
        asset.pixel_height = 64;
        let orig_path = media.original_path(&asset);
        if let Some(parent) = orig_path.parent() {
            std::fs::create_dir_all(parent).unwrap();
        }
        DynamicImage::ImageRgba8(rgba)
            .save_with_format(&orig_path, ImageFormat::Png)
            .unwrap();
        asset.is_local_original_cached = true;

        let mut assets = HashMap::new();
        assets.insert(asset.id, asset.clone());

        let now = Utc::now();
        let mut doc = MoodboardDocument::new("情绪板导出测试");
        doc.subtitle = "Transparent PDF & PNG".to_string();
        doc.nodes = vec![
            BoardNode {
                id: Uuid::new_v4(),
                kind: BoardNodeKind::AssetRef {
                    asset_id: asset.id,
                    crop: None,
                    weight: 1,
                    autoplay_loop: false,
                },
                frame: BoardRect::new(40.0, 40.0, 240.0, 240.0),
                z_index: 1,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 0,
                updated_at: now,
            },
            BoardNode {
                id: Uuid::new_v4(),
                kind: BoardNodeKind::Note {
                    title: Some("便签".into()),
                    text: "测试内容".into(),
                    style: NoteStyle::Warm,
                    font_size: 14.0,
                },
                frame: BoardRect::new(320.0, 40.0, 220.0, 160.0),
                z_index: 2,
                rotation_degrees: -3.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 1,
                updated_at: now,
            },
        ];
        doc.ink_strokes.push(InkStroke {
            id: Uuid::new_v4(),
            points: vec![
                InkStrokePoint {
                    x: 50.0,
                    y: 300.0,
                    pressure: 0.5,
                },
                InkStrokePoint {
                    x: 180.0,
                    y: 320.0,
                    pressure: 0.5,
                },
                InkStrokePoint {
                    x: 290.0,
                    y: 310.0,
                    pressure: 0.5,
                },
            ],
            color_hex: "#E05A47".to_string(),
            line_width: 3.0,
            opacity: 0.85,
            z_index: 1000,
            created_at: now,
        });

        // 1. Transparent PNG must have alpha == 0 in corner background
        let png_out = BoardImageExporter::render_with_result(
            &doc,
            &assets,
            &media,
            &MoodboardExportOptions {
                format: BoardImageFormat::Png,
                background: BoardExportBackground::Transparent,
                scale: 1.0,
                ..Default::default()
            },
        )
        .unwrap();
        assert!(png_out.transparent_background);
        let decoded_png = image::load_from_memory(&png_out.bytes).unwrap().to_rgba8();
        assert_eq!(
            decoded_png.get_pixel(0, 0)[3],
            0,
            "transparent PNG corner must have alpha 0"
        );

        // 2. Solid PDF must start with %PDF-1.4, end with %%EOF, and embed /SMask for alpha asset
        let solid_pdf = BoardImageExporter::render_with_result(
            &doc,
            &assets,
            &media,
            &MoodboardExportOptions {
                format: BoardImageFormat::Pdf,
                background: BoardExportBackground::Light,
                ..Default::default()
            },
        )
        .unwrap();
        assert!(!solid_pdf.transparent_background);
        assert!(solid_pdf.bytes.starts_with(b"%PDF-1.4\n"));
        assert!(solid_pdf.bytes.ends_with(b"%%EOF\n"));
        let solid_str = String::from_utf8_lossy(&solid_pdf.bytes);
        assert!(
            solid_str.contains("/SMask "),
            "alpha asset must be embedded with PDF /SMask"
        );

        // 3. Transparent PDF must set /Group /S /Transparency and preserve /SMask
        let trans_pdf = BoardImageExporter::render_with_result(
            &doc,
            &assets,
            &media,
            &MoodboardExportOptions {
                format: BoardImageFormat::Pdf,
                background: BoardExportBackground::Transparent,
                ..Default::default()
            },
        )
        .unwrap();
        assert!(trans_pdf.transparent_background);
        let trans_str = String::from_utf8_lossy(&trans_pdf.bytes);
        assert!(trans_str.contains("/S /Transparency"));
        assert!(trans_str.contains("/SMask "));
    }

    #[test]
    fn pdf_panorama_preserves_aspect_ratio_and_extreme_coords_never_emit_nan() {
        let dir = tempfile::tempdir().unwrap();
        let media = MediaPipeline::new(dir.path()).unwrap();

        // 5:1 wide panorama image (2000x400) placed in a 1500x300 box
        let pano = RgbaImage::from_pixel(2000, 400, Rgba([40, 120, 210, 255]));
        let mut asset = AssetRecord::new("Panorama", "pano.png");
        asset.media_kind = MediaKind::Image;
        asset.mime_type = "image/png".to_string();
        asset.pixel_width = 2000;
        asset.pixel_height = 400;
        let orig_path = media.original_path(&asset);
        if let Some(parent) = orig_path.parent() {
            std::fs::create_dir_all(parent).unwrap();
        }
        DynamicImage::ImageRgba8(pano)
            .save_with_format(&orig_path, ImageFormat::Png)
            .unwrap();
        asset.is_local_original_cached = true;
        let mut assets = HashMap::new();
        assets.insert(asset.id, asset.clone());

        let now = Utc::now();
        let mut doc = MoodboardDocument::new("Panorama");
        doc.nodes = vec![BoardNode {
            id: Uuid::new_v4(),
            kind: BoardNodeKind::AssetRef {
                asset_id: asset.id,
                crop: None,
                weight: 1,
                autoplay_loop: false,
            },
            frame: BoardRect::new(0.0, 0.0, 1500.0, 300.0),
            z_index: 1,
            rotation_degrees: 0.0,
            flip_horizontal: false,
            flip_vertical: false,
            is_locked: false,
            editorial_order: 0,
            updated_at: now,
        }];

        let pdf = BoardImageExporter::render_with_result(
            &doc,
            &assets,
            &media,
            &MoodboardExportOptions {
                format: BoardImageFormat::Pdf,
                background: BoardExportBackground::Light,
                ..Default::default()
            },
        )
        .unwrap();
        let pdf_str = String::from_utf8_lossy(&pdf.bytes);
        // Find the JPEG image XObject (/Filter /DCTDecode) and check its /Width & /Height ratio
        let dct_pos = pdf_str
            .find("/Filter /DCTDecode")
            .expect("embedded panorama JPEG");
        let header_slice = &pdf_str[dct_pos.saturating_sub(140)..dct_pos];
        let parse_num = |key: &str| -> u32 {
            let idx = header_slice.find(key).expect(key) + key.len();
            header_slice[idx..]
                .split_whitespace()
                .next()
                .unwrap()
                .parse::<u32>()
                .unwrap()
        };
        let ew = parse_num("/Width ");
        let eh = parse_num("/Height ");
        assert!(ew <= 1800 && eh <= 1800, "PDF image must obey 1800px cap");
        let aspect = (ew as f64) / (eh as f64);
        assert!(
            (aspect - 5.0).abs() < 0.1,
            "panorama aspect ratio must remain ~5:1, got {ew}x{eh} ({aspect:.2})"
        );

        // Extreme coordinates must never overflow into NaN /MediaBox
        let mut extreme_doc = MoodboardDocument::new("Extreme");
        extreme_doc.nodes = vec![
            BoardNode {
                id: Uuid::new_v4(),
                kind: BoardNodeKind::Note {
                    title: Some("Huge".into()),
                    text: "Bounds guard".into(),
                    style: NoteStyle::Paper,
                    font_size: 72.0,
                },
                frame: BoardRect::new(-1e308, 1e308, 1e308, 1e308),
                z_index: 1,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 0,
                updated_at: now,
            },
            BoardNode {
                id: Uuid::new_v4(),
                kind: BoardNodeKind::Note {
                    title: None,
                    text: "Normal".into(),
                    style: NoteStyle::Warm,
                    font_size: 14.0,
                },
                frame: BoardRect::new(20.0, 20.0, 200.0, 120.0),
                z_index: 2,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 1,
                updated_at: now,
            },
        ];
        extreme_doc
            .ink_strokes
            .push(crate::models::moodboard::InkStroke {
                id: Uuid::new_v4(),
                points: vec![
                    crate::models::moodboard::InkStrokePoint {
                        x: -1e308,
                        y: 1e308,
                        pressure: 0.5,
                    },
                    crate::models::moodboard::InkStrokePoint {
                        x: 1e308,
                        y: 1e308,
                        pressure: 0.5,
                    },
                    crate::models::moodboard::InkStrokePoint {
                        x: 1e308,
                        y: -1e308,
                        pressure: 0.5,
                    },
                    crate::models::moodboard::InkStrokePoint {
                        x: -1e308,
                        y: -1e308,
                        pressure: 0.5,
                    },
                ],
                color_hex: "#E11D48".into(),
                line_width: 4.0,
                opacity: 0.9,
                z_index: 10,
                created_at: now,
            });
        let extreme_pdf = BoardImageExporter::render_with_result(
            &extreme_doc,
            &HashMap::new(),
            &media,
            &MoodboardExportOptions {
                format: BoardImageFormat::Pdf,
                include_annotations: true,
                ..Default::default()
            },
        )
        .unwrap();
        let extreme_str = String::from_utf8_lossy(&extreme_pdf.bytes);
        assert!(
            !extreme_str.contains("NaN") && !extreme_str.contains("inf"),
            "PDF output must never contain NaN or inf"
        );
        // Also decompress every FlateDecode stream to verify ink Bezier coordinates contain no NaN/inf
        let mut cursor = 0usize;
        let mut decoded_streams = 0usize;
        let mut saw_ink_curve = false;
        let bytes = &extreme_pdf.bytes;
        while let Some(rel) = bytes[cursor..].windows(7).position(|w| w == b"stream\n") {
            let start = cursor + rel + 7;
            let Some(end_rel) = bytes[start..].windows(10).position(|w| w == b"\nendstream") else {
                break;
            };
            let stream_slice = &bytes[start..start + end_rel];
            cursor = start + end_rel + 10;
            let mut decoder = flate2::read::ZlibDecoder::new(stream_slice);
            let mut plain = Vec::new();
            if std::io::Read::read_to_end(&mut decoder, &mut plain).is_ok() {
                decoded_streams += 1;
                if let Ok(text) = std::str::from_utf8(&plain) {
                    assert!(
                        !text.contains("NaN") && !text.contains("inf") && !text.contains("Inf"),
                        "decompressed PDF content stream must never contain NaN or inf: {text}"
                    );
                    if text.contains(" c\n") && text.contains("\nS Q\n") {
                        saw_ink_curve = true;
                    }
                }
            }
        }
        assert!(decoded_streams > 0, "expected compressed PDF streams");
        assert!(
            saw_ink_curve,
            "expected clamped extreme ink stroke cubic Bezier curve in PDF content stream"
        );
        assert!(extreme_pdf.width >= 640 && extreme_pdf.height >= 420);

        // Verify GroupFrame header overlay height stays tight (<= 44*s) and PaletteStrip has UI font fallback
        let mut ui_doc = MoodboardDocument::new("Group & Palette Overlay");
        let grp_node = BoardNode {
            id: Uuid::new_v4(),
            kind: BoardNodeKind::GroupFrame {
                title: "Large Freeform Group".into(),
                tint: GroupTint::Ocean,
            },
            frame: BoardRect::new(0.0, 0.0, 800.0, 600.0),
            z_index: 0,
            rotation_degrees: 0.0,
            flip_horizontal: false,
            flip_vertical: false,
            is_locked: false,
            editorial_order: 0,
            updated_at: now,
        };
        let pal_node = BoardNode {
            id: Uuid::new_v4(),
            kind: BoardNodeKind::PaletteStrip {
                colors: vec![
                    crate::models::core::LabColor {
                        hex: "#1F2937".into(),
                        l: 18.0,
                        a: -2.0,
                        b: -10.0,
                        proportion: 0.5,
                    },
                    crate::models::core::LabColor {
                        hex: "#F59E0B".into(),
                        l: 72.0,
                        a: 20.0,
                        b: 65.0,
                        proportion: 0.5,
                    },
                ],
                auto_sync_with_board: false,
            },
            frame: BoardRect::new(0.0, 640.0, 480.0, 72.0),
            z_index: 1,
            rotation_degrees: 0.0,
            flip_horizontal: false,
            flip_vertical: false,
            is_locked: false,
            editorial_order: 1,
            updated_at: now,
        };
        ui_doc.nodes = vec![grp_node.clone(), pal_node.clone()];
        let ui_layout =
            compute_export_layout(&ui_doc, &HashMap::new(), &MoodboardExportOptions::default())
                .unwrap();
        let (_, _, grp_svg_h) =
            render_node_text_overlay_svg(&grp_node, &ui_doc, &ui_layout).expect("group overlay");
        assert!(
            grp_svg_h <= (44.0 * ui_layout.content_scale).ceil() + 0.1 && grp_svg_h < 100.0,
            "group overlay height should be cropped to tight header strip, got {grp_svg_h}"
        );
        let (pal_svg, _, _) =
            render_node_text_overlay_svg(&pal_node, &ui_doc, &ui_layout).expect("palette overlay");
        assert!(
            pal_svg.contains(BOARD_TEXT_FONT_FAMILY) && pal_svg.contains("Consolas, monospace,"),
            "palette text SVG must include sans-serif fallback after Consolas: {pal_svg}"
        );
    }

    #[test]
    fn raster_rotates_cards_occludes_lower_z_note_text_and_rejects_empty_selection_export() {
        let dir = tempfile::tempdir().unwrap();
        let media = MediaPipeline::new(dir.path()).unwrap();

        // Solid opaque green image
        let green = RgbaImage::from_pixel(128, 128, Rgba([20, 210, 60, 255]));
        let mut asset = AssetRecord::new("GreenCover", "green.png");
        asset.media_kind = MediaKind::Image;
        asset.mime_type = "image/png".to_string();
        asset.pixel_width = 128;
        asset.pixel_height = 128;
        let orig_path = media.original_path(&asset);
        if let Some(parent) = orig_path.parent() {
            std::fs::create_dir_all(parent).unwrap();
        }
        DynamicImage::ImageRgba8(green)
            .save_with_format(&orig_path, ImageFormat::Png)
            .unwrap();
        asset.is_local_original_cached = true;
        let mut assets = HashMap::new();
        assets.insert(asset.id, asset.clone());

        let now = Utc::now();
        let note_id = Uuid::new_v4();
        let img_id = Uuid::new_v4();
        let rot_note_id = Uuid::new_v4();

        let mut doc = MoodboardDocument::new("Z-Order & Rotation");
        doc.nodes = vec![
            BoardNode {
                id: note_id,
                kind: BoardNodeKind::Note {
                    title: Some("UNDERNEATH".into()),
                    text: "SHOULD BE OCCLUDED".into(),
                    style: NoteStyle::Paper,
                    font_size: 72.0,
                },
                frame: BoardRect::new(40.0, 40.0, 260.0, 180.0),
                z_index: 1,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 0,
                updated_at: now,
            },
            BoardNode {
                id: img_id,
                kind: BoardNodeKind::AssetRef {
                    asset_id: asset.id,
                    crop: None,
                    weight: 1,
                    autoplay_loop: false,
                },
                frame: BoardRect::new(40.0, 40.0, 260.0, 180.0),
                z_index: 5,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 1,
                updated_at: now,
            },
            BoardNode {
                id: rot_note_id,
                kind: BoardNodeKind::Note {
                    title: None,
                    text: String::new(),
                    style: NoteStyle::Ink,
                    font_size: 96.0,
                },
                frame: BoardRect::new(420.0, 80.0, 200.0, 80.0),
                z_index: 3,
                rotation_degrees: 90.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 2,
                updated_at: now,
            },
        ];

        let opts = MoodboardExportOptions {
            format: BoardImageFormat::Png,
            background: BoardExportBackground::Light,
            scale: 1.0,
            ..Default::default()
        };
        let layout = compute_export_layout(&doc, &assets, &opts).unwrap();
        let note_svg = render_node_text_overlay_svg(&doc.nodes[0], &doc, &layout)
            .expect("note svg")
            .0;
        assert!(
            note_svg.contains("font-size=\"73.0\""),
            "note title font size up to 96 must not be clamped to 44/48: {note_svg}"
        );
        let mut big_body_note = doc.nodes[0].clone();
        big_body_note.frame = BoardRect::new(40.0, 40.0, 400.0, 260.0);
        big_body_note.kind = BoardNodeKind::Note {
            title: None,
            text: "MAX96".into(),
            style: NoteStyle::Warm,
            font_size: 96.0,
        };
        let mut big_doc = doc.clone();
        big_doc.nodes = vec![big_body_note.clone()];
        let big_layout = compute_export_layout(&big_doc, &assets, &opts).unwrap();
        let big_note_svg = render_node_text_overlay_svg(&big_body_note, &big_doc, &big_layout)
            .expect("big note svg")
            .0;
        assert!(
            big_note_svg.contains("font-size=\"96.0\""),
            "note body font size 96 must be preserved without legacy 44/48 clamp: {big_note_svg}"
        );

        let png = BoardImageExporter::render_with_result(&doc, &assets, &media, &opts).unwrap();
        let decoded = image::load_from_memory(&png.bytes).unwrap().to_rgba8();

        // 1. Interior of overlapping z=5 green card must show pure green (z=1 note text occluded)
        let gx =
            (layout.padding + (170.0 - layout.content_min_x) * layout.content_scale).round() as u32;
        let gy = (layout.padding
            + layout.header_height
            + (130.0 - layout.content_min_y) * layout.content_scale)
            .round() as u32;
        for dy in -30i32..=30 {
            for dx in -60i32..=60 {
                let px = decoded.get_pixel((gx as i32 + dx) as u32, (gy as i32 + dy) as u32);
                assert!(
                    px[1] > 180 && px[0] < 60,
                    "lower-z note text leaked over higher-z image at ({dx},{dy}): {px:?}"
                );
            }
        }

        // 2. 90-degree rotated Ink note (200x80 -> vertical 80x200 around center (520,120))
        //    Point (520, 40) is inside rotated vertical card (dark), while (440, 120) is outside (light bg)
        let rx_in =
            (layout.padding + (520.0 - layout.content_min_x) * layout.content_scale).round() as u32;
        let ry_in = (layout.padding
            + layout.header_height
            + (40.0 - layout.content_min_y) * layout.content_scale)
            .round() as u32;
        let px_in = decoded.get_pixel(rx_in, ry_in);
        assert!(
            px_in[0] < 60 && px_in[1] < 60 && px_in[2] < 60,
            "90-deg rotated Ink note must fill vertical arm at ({rx_in},{ry_in}): {px_in:?}"
        );
        let rx_out =
            (layout.padding + (440.0 - layout.content_min_x) * layout.content_scale).round() as u32;
        let ry_out = (layout.padding
            + layout.header_height
            + (120.0 - layout.content_min_y) * layout.content_scale)
            .round() as u32;
        let px_out = decoded.get_pixel(rx_out, ry_out);
        assert!(
            px_out[0] > 220 && px_out[1] > 220 && px_out[2] > 220,
            "area outside 90-deg rotated note must remain light ground: {px_out:?}"
        );

        // 3. Curved connector midpoint uses cubic Bezier t=0.5 (not straight chord midpoint)
        let from_r = BoardRect::new(0.0, 0.0, 100.0, 100.0);
        let to_r = BoardRect::new(300.0, 0.0, 100.0, 100.0);
        let curved_conn = BoardConnector {
            id: Uuid::new_v4(),
            from_node_id: note_id,
            to_node_id: img_id,
            from_anchor: ConnectorAnchor::Top,
            to_anchor: ConnectorAnchor::Top,
            from_normalized_point: None,
            to_normalized_point: None,
            label: Some("Arc".into()),
            color_hex: "#3B82F6".into(),
            style: ConnectorStyle::Curved,
            dashed: false,
            updated_at: now,
        };
        let curved_mid = connector_label_midpoint(&curved_conn, from_r, to_r);
        // Both anchors are at y=0 with upward normals, so cubic Bezier midpoint must arch above y=0
        assert!(
            curved_mid.y < -30.0,
            "curved connector midpoint must lie on cubic Bezier arc, got y={}",
            curved_mid.y
        );

        // 4. Selection-only export with empty or unmatched selected_node_ids must return InvalidOperation
        let empty_sel_err = BoardImageExporter::render_with_result(
            &doc,
            &assets,
            &media,
            &MoodboardExportOptions {
                export_selection_only: true,
                selected_node_ids: Vec::new(),
                ..Default::default()
            },
        );
        assert!(matches!(empty_sel_err, Err(CoreError::InvalidOperation(_))));

        let unmatched_sel_err = BoardImageExporter::render_with_result(
            &doc,
            &assets,
            &media,
            &MoodboardExportOptions {
                export_selection_only: true,
                selected_node_ids: vec![Uuid::new_v4()],
                ..Default::default()
            },
        );
        assert!(matches!(
            unmatched_sel_err,
            Err(CoreError::InvalidOperation(_))
        ));

        let figma_empty_err = crate::export::FigmaBridgeExporter::export_bundle(
            &doc,
            &assets,
            &media,
            &MoodboardExportOptions {
                export_selection_only: true,
                selected_node_ids: Vec::new(),
                ..Default::default()
            },
            &dir.path().join("empty.charkleboard"),
        );
        assert!(matches!(
            figma_empty_err,
            Err(CoreError::InvalidOperation(_))
        ));
    }

    #[test]
    fn raster_default_2x_scale_places_palette_group_and_note_text_at_full_raster_dimensions() {
        let dir = tempfile::tempdir().unwrap();
        let media = MediaPipeline::new(dir.path()).unwrap();
        let now = Utc::now();

        let mut doc = MoodboardDocument::new("Scale 2x Node Text");
        doc.nodes = vec![
            BoardNode {
                id: Uuid::new_v4(),
                kind: BoardNodeKind::PaletteStrip {
                    colors: vec![
                        crate::models::core::LabColor {
                            hex: "#111827".into(),
                            l: 12.0,
                            a: 0.0,
                            b: -8.0,
                            proportion: 0.5,
                        },
                        crate::models::core::LabColor {
                            hex: "#1E293B".into(),
                            l: 18.0,
                            a: -1.0,
                            b: -10.0,
                            proportion: 0.5,
                        },
                    ],
                    auto_sync_with_board: false,
                },
                frame: BoardRect::new(40.0, 40.0, 480.0, 72.0),
                z_index: 1,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 0,
                updated_at: now,
            },
            BoardNode {
                id: Uuid::new_v4(),
                kind: BoardNodeKind::GroupFrame {
                    title: "HERO SECTION".into(),
                    tint: GroupTint::Ocean,
                },
                frame: BoardRect::new(40.0, 160.0, 800.0, 600.0),
                z_index: -1,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 1,
                updated_at: now,
            },
            BoardNode {
                id: Uuid::new_v4(),
                kind: BoardNodeKind::Note {
                    title: Some("NOTE TITLE".into()),
                    text: "Line 1\nLine 2\nLine 3\nLine 4".into(),
                    style: NoteStyle::Ink,
                    font_size: 28.0,
                },
                frame: BoardRect::new(560.0, 40.0, 280.0, 200.0),
                z_index: 2,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: 2,
                updated_at: now,
            },
        ];

        // Default options use scale = 2.0
        let opts = MoodboardExportOptions::default();
        assert!((opts.scale - 2.0).abs() < 1e-6);
        let layout = compute_export_layout(&doc, &HashMap::new(), &opts).unwrap();
        assert!((layout.raster_scale - 2.0).abs() < 1e-6);

        let png =
            BoardImageExporter::render_with_result(&doc, &HashMap::new(), &media, &opts).unwrap();
        let decoded = image::load_from_memory(&png.bytes).unwrap().to_rgba8();
        let rs = layout.raster_scale;
        let to_rx = |wx: f64| {
            ((layout.padding + (wx - layout.content_min_x) * layout.content_scale) * rs).round()
                as u32
        };
        let to_ry = |wy: f64| {
            ((layout.padding
                + layout.header_height
                + (wy - layout.content_min_y) * layout.content_scale)
                * rs)
                .round() as u32
        };

        // 1. PaletteStrip (480x72 logical -> 960x144 raster): second swatch hex label sits in
        //    right half + lower half of the strip (around logical x=260..420, y=42..64).
        let mut right_bottom_bright = 0usize;
        for y in to_ry(78.0)..to_ry(104.0) {
            for x in to_rx(292.0)..to_rx(460.0) {
                let px = decoded.get_pixel(x, y);
                if px[0] > 150 && px[1] > 150 && px[2] > 150 {
                    right_bottom_bright += 1;
                }
            }
        }
        assert!(
            right_bottom_bright > 40,
            "2x PaletteStrip second swatch label must render in right/bottom half (got {right_bottom_bright} bright px)"
        );

        // 2. GroupFrame (800x600 logical -> 1600x1200 raster, Ocean tint): header baseline is
        //    23pt (46px at 2x), so blue-tinted glyph pixels (red channel < 180 on light ground)
        //    must appear in 2x band dy = 26..56px below group top, NOT squashed into dy = 6..20px.
        let mut group_squashed_band = 0usize;
        let mut group_expected_band = 0usize;
        let gy_top = to_ry(160.0);
        for y in (gy_top + 6)..(gy_top + 20) {
            for x in to_rx(56.0)..to_rx(320.0) {
                let px = decoded.get_pixel(x, y);
                if px[0] < 180 && px[2] > px[0] + 25 {
                    group_squashed_band += 1;
                }
            }
        }
        for y in (gy_top + 26)..(gy_top + 56) {
            for x in to_rx(56.0)..to_rx(320.0) {
                let px = decoded.get_pixel(x, y);
                if px[0] < 180 && px[2] > px[0] + 25 {
                    group_expected_band += 1;
                }
            }
        }
        assert_eq!(
            group_squashed_band, 0,
            "2x GroupFrame header text must not be squashed into 1x band dy=6..20"
        );
        assert!(
            group_expected_band > 30,
            "2x GroupFrame header text must render in 2x baseline band dy=26..56 (got {group_expected_band} tinted px)"
        );

        // 3. Ink Note (280x200 logical -> 560x400 raster): multi-line light text must reach lower half (wy > 145).
        let mut note_lower_half_bright = 0usize;
        for y in to_ry(145.0)..to_ry(225.0) {
            for x in to_rx(575.0)..to_rx(820.0) {
                let px = decoded.get_pixel(x, y);
                if px[0] > 150 && px[1] > 150 && px[2] > 150 {
                    note_lower_half_bright += 1;
                }
            }
        }
        assert!(
            note_lower_half_bright > 40,
            "2x Ink Note body lines must extend into lower half of 2x card (got {note_lower_half_bright} bright px)"
        );
    }
}
