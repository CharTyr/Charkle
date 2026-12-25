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

use image::imageops::FilterType;
use image::{DynamicImage, ImageFormat, Rgba, RgbaImage};
use serde::{Deserialize, Serialize};
use uuid::Uuid;

use crate::error::{CoreError, CoreResult};
use crate::layout::{BoardCommands, BoardGeometry, EditorialLayoutSolver};
use crate::media::MediaPipeline;
use crate::models::core::AssetRecord;
use crate::models::media::ThumbnailTier;
use crate::models::moodboard::{
    BoardConnector, BoardLayoutMode, BoardNodeKind, BoardPoint, BoardRect, ConnectorAnchor,
    ConnectorStyle, GroupTint, MoodboardDocument, NormalizedCropRect, NoteStyle,
};
use crate::wire::swift_codec::{format_swift_uuid, upper_uuid_vec};

const MAX_CANVAS_LOGICAL_SIDE: f64 = 4800.0;
const MAX_BITMAP_SIDE: f64 = 16_384.0;
const MAX_BITMAP_PIXELS: f64 = 36_000_000.0;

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
        let effective_doc = if options.export_selection_only
            && !options.selected_node_ids.is_empty()
        {
            let selected_set: HashSet<Uuid> = options.selected_node_ids.iter().copied().collect();
            BoardCommands::export_subset(document, &selected_set)
        } else {
            document.clone()
        };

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

fn compute_export_layout(
    document: &MoodboardDocument,
    assets_by_id: &HashMap<Uuid, AssetRecord>,
    options: &MoodboardExportOptions,
) -> CoreResult<BoardExportLayout> {
    let resolved_frames = resolve_frames(document, assets_by_id, options.container_width);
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
        if !BoardGeometry::is_finite_rect(rect) {
            continue;
        }
        let aabb = BoardGeometry::rotated_bounding_box(rect, node.rotation_degrees);
        min_x = min_x.min(aabb.min_x());
        min_y = min_y.min(aabb.min_y());
        max_x = max_x.max(aabb.max_x());
        max_y = max_y.max(aabb.max_y());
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
                min_x = min_x.min(pt.x - lw);
                min_y = min_y.min(pt.y - lw);
                max_x = max_x.max(pt.x + lw);
                max_y = max_y.max(pt.y + lw);
            }
        }
        for conn in &document.connectors {
            let (Some(&from_r), Some(&to_r)) = (
                resolved_frames.get(&conn.from_node_id),
                resolved_frames.get(&conn.to_node_id),
            ) else {
                continue;
            };
            if !BoardGeometry::is_finite_rect(from_r) || !BoardGeometry::is_finite_rect(to_r) {
                continue;
            }
            let p0 =
                resolve_anchor_point(from_r, conn.from_anchor, conn.from_normalized_point, to_r);
            let p1 = resolve_anchor_point(to_r, conn.to_anchor, conn.to_normalized_point, from_r);
            min_x = min_x.min(p0.x - 14.0).min(p1.x - 14.0);
            min_y = min_y.min(p0.y - 14.0).min(p1.y - 14.0);
            max_x = max_x.max(p0.x + 14.0).max(p1.x + 14.0);
            max_y = max_y.max(p0.y + 14.0).max(p1.y + 14.0);

            let mut mid_pt = BoardPoint::new((p0.x + p1.x) * 0.5, (p0.y + p1.y) * 0.5);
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
                    min_x = min_x.min(bx - 12.0);
                    min_y = min_y.min(by - 12.0);
                    max_x = max_x.max(bx + 12.0);
                    max_y = max_y.max(by + 12.0);
                    if (t - 0.5).abs() < 1e-6 {
                        mid_pt = BoardPoint::new(bx, by);
                    }
                }
            }
            if let Some(ref label) = conn.label {
                let trimmed = label.trim();
                if !trimmed.is_empty() {
                    let half_w = ((trimmed.chars().count() as f64) * 7.0 + 16.0).max(36.0);
                    min_x = min_x.min(mid_pt.x - half_w);
                    max_x = max_x.max(mid_pt.x + half_w);
                    min_y = min_y.min(mid_pt.y - 18.0);
                    max_y = max_y.max(mid_pt.y + 18.0);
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

    let raw_w = (max_x - min_x).max(1.0);
    let raw_h = (max_y - min_y).max(1.0);
    let avail_w = (MAX_CANVAS_LOGICAL_SIDE - padding * 2.0).max(200.0);
    let avail_h = (MAX_CANVAS_LOGICAL_SIDE - padding * 2.0 - header_height).max(200.0);
    let content_scale = (avail_w / raw_w).min(avail_h / raw_h).min(1.0);

    let canvas_w = (raw_w * content_scale + padding * 2.0)
        .ceil()
        .clamp(640.0, MAX_CANVAS_LOGICAL_SIDE);
    let canvas_h = (raw_h * content_scale + padding * 2.0 + header_height)
        .ceil()
        .clamp(420.0, MAX_CANVAS_LOGICAL_SIDE);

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

    let bg = if layout.transparent_background {
        Rgba([0, 0, 0, 0])
    } else if layout.effective_dark {
        Rgba([0x14, 0x15, 0x18, 255])
    } else {
        Rgba([0xF5, 0xF5, 0xF6, 255])
    };
    let mut canvas = RgbaImage::from_pixel(canvas_w, canvas_h, bg);

    let to_px = |x: f64, y: f64| -> (i32, i32) {
        let lx = layout.padding + (x - layout.content_min_x) * layout.content_scale;
        let ly = layout.padding
            + layout.header_height
            + (y - layout.content_min_y) * layout.content_scale;
        ((lx * rs).round() as i32, (ly * rs).round() as i32)
    };

    // Optional top header palette swatches (deduplicated)
    if layout.includes_header_palette {
        let swatches: Vec<&str> = document
            .extracted_palette
            .iter()
            .take(7)
            .map(|c| c.hex.as_str())
            .collect();
        let sw_w = (28.0 * rs).round().max(1.0) as i32;
        let sw_h = (20.0 * rs).round().max(1.0) as i32;
        let sw_gap = (6.0 * rs).round() as i32;
        let start_x = (layout.padding * rs).round() as i32;
        let start_y = ((layout.padding + 44.0) * rs).round() as i32;
        for (idx, hex) in swatches.iter().enumerate() {
            let sx = start_x + (idx as i32) * (sw_w + sw_gap);
            fill_rounded_rect_alpha(
                &mut canvas,
                sx,
                start_y,
                sw_w,
                sw_h,
                6.0 * rs,
                parse_hex_rgba(hex, 255),
            );
        }
    }

    // Order: GroupFrames first, then z_index ascending, then UUID ascending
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
        let (px, py) = to_px(rect.x, rect.y);
        let pw = (rect.width * total_scale)
            .round()
            .clamp(1.0, MAX_BITMAP_SIDE) as i32;
        let ph = (rect.height * total_scale)
            .round()
            .clamp(1.0, MAX_BITMAP_SIDE) as i32;
        let radius = (12.0 * total_scale).round();

        match &node.kind {
            BoardNodeKind::GroupFrame { tint, .. } => {
                let accent = parse_hex_rgba(group_tint_hex(*tint), 255);
                let fill_a = if layout.effective_dark { 21 } else { 12 };
                let fill = Rgba([accent[0], accent[1], accent[2], fill_a]);
                let border = Rgba([accent[0], accent[1], accent[2], 140]);
                fill_rounded_rect_alpha(&mut canvas, px, py, pw, ph, radius, fill);
                stroke_rect(
                    &mut canvas,
                    px,
                    py,
                    pw,
                    ph,
                    (1.25 * total_scale).round().clamp(1.0, 24.0) as i32,
                    border,
                );
            }
            BoardNodeKind::Note { style, .. } => {
                let (bg_hex, _fg_hex, border_hex) = note_style_hex(*style);
                let fill = parse_hex_rgba(bg_hex, 255);
                let border = parse_hex_rgba(border_hex, 255);
                fill_rounded_rect_alpha(&mut canvas, px, py, pw, ph, radius, fill);
                stroke_rect(
                    &mut canvas,
                    px,
                    py,
                    pw,
                    ph,
                    (1.2 * total_scale).round().clamp(1.0, 24.0) as i32,
                    border,
                );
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
                let hexes: Vec<&str> = active.iter().map(|c| c.hex.as_str()).collect();
                draw_palette_strip_px(&mut canvas, px, py, pw, ph, &hexes);
            }
            BoardNodeKind::AssetRef { asset_id, crop, .. } => {
                if let Some(raw_img) = load_asset_image(*asset_id, assets_by_id, media) {
                    let img = prepare_asset_image(
                        raw_img,
                        *crop,
                        node.flip_horizontal,
                        node.flip_vertical,
                        node.rotation_degrees,
                    );
                    if img.width() >= 1 && img.height() >= 1 {
                        let target_w = pw.max(1) as u32;
                        let target_h = ph.max(1) as u32;
                        let fitted = crop_to_aspect_fill(&img, target_w, target_h);
                        let resized = fitted
                            .resize_exact(target_w, target_h, FilterType::Lanczos3)
                            .to_rgba8();
                        let max_radius = (target_w.min(target_h) / 2) as f64;
                        let r = radius.clamp(0.0, max_radius);
                        blit_rgba_rounded(&mut canvas, &resized, px, py, r);
                    }
                } else {
                    let placeholder = if layout.effective_dark {
                        Rgba([38, 42, 48, 255])
                    } else {
                        Rgba([225, 224, 220, 255])
                    };
                    fill_rounded_rect_alpha(&mut canvas, px, py, pw, ph, radius, placeholder);
                }
            }
        }
    }

    // Annotations: Connectors + Ink Strokes
    if options.include_annotations {
        for conn in &document.connectors {
            if let (Some(&from_r), Some(&to_r)) = (
                layout.resolved_frames.get(&conn.from_node_id),
                layout.resolved_frames.get(&conn.to_node_id),
            ) {
                if BoardGeometry::is_finite_rect(from_r) && BoardGeometry::is_finite_rect(to_r) {
                    draw_connector_layout(&mut canvas, conn, from_r, to_r, layout);
                }
            }
        }
        for stroke in &document.ink_strokes {
            if stroke.points.len() < 2 {
                continue;
            }
            let safe_op = if stroke.opacity.is_finite() {
                stroke.opacity.clamp(0.05, 1.0)
            } else {
                0.92
            };
            let alpha = (safe_op * 255.0).round() as u8;
            let col = parse_hex_rgba(&stroke.color_hex, alpha);
            let safe_w = if stroke.line_width.is_finite() {
                stroke.line_width
            } else {
                3.0
            };
            let thickness = (safe_w * total_scale).clamp(1.0, 48.0);
            for pair in stroke.points.windows(2) {
                if !pair[0].x.is_finite()
                    || !pair[0].y.is_finite()
                    || !pair[1].x.is_finite()
                    || !pair[1].y.is_finite()
                {
                    continue;
                }
                let (x0, y0) = to_px(pair[0].x, pair[0].y);
                let (x1, y1) = to_px(pair[1].x, pair[1].y);
                draw_thick_line(
                    &mut canvas,
                    x0 as f64,
                    y0 as f64,
                    x1 as f64,
                    y1 as f64,
                    thickness,
                    col,
                    false,
                );
            }
        }
    }

    // Composite crisp CJK+Latin text overlay (board title, subtitle, note text, group titles, hexes)
    let text_svg = render_board_text_overlay_svg(document, options, layout);
    if let Some(DynamicImage::ImageRgba8(text_layer)) =
        charkle_media::artwork::MediaArtwork::render_svg_with_fonts(
            text_svg.as_bytes(),
            canvas_w.max(canvas_h),
        )
    {
        let aligned = if text_layer.width() == canvas_w && text_layer.height() == canvas_h {
            text_layer
        } else {
            DynamicImage::ImageRgba8(text_layer)
                .resize_exact(canvas_w, canvas_h, FilterType::Triangle)
                .to_rgba8()
        };
        blit_rgba_rounded(&mut canvas, &aligned, 0, 0, 0.0);
    }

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

/// Builds a pure transparent SVG containing ONLY the board's crisp text elements (header title,
/// subtitle, group titles, note titles/body, palette hex labels, connector labels) sized to
/// `(layout.canvas_w, layout.canvas_h)` so both raster PNG/JPEG and vector PDF render identical CJK+Latin text.
pub(crate) fn render_board_text_overlay_svg(
    document: &MoodboardDocument,
    options: &MoodboardExportOptions,
    layout: &BoardExportLayout,
) -> String {
    let w = layout.canvas_w;
    let h = layout.canvas_h;
    let s = layout.content_scale;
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
    let font_family = "Microsoft YaHei, Segoe UI, PingFang SC, Noto Sans CJK SC, sans-serif";

    let mut svg = String::with_capacity(4096);
    let _ = writeln!(
        svg,
        r#"<svg xmlns="http://www.w3.org/2000/svg" width="{w:.1}" height="{h:.1}" viewBox="0 0 {w:.1} {h:.1}">"#
    );

    // Header title + subtitle
    let title = document.title.trim();
    if !title.is_empty() {
        let _ = writeln!(
            svg,
            r#"<text x="{:.1}" y="{:.1}" fill="{fg_primary}" font-family="{font_family}" font-size="20" font-weight="600">{}</text>"#,
            layout.padding,
            layout.padding + 20.0,
            escape_xml(title)
        );
    }
    let subtitle = document.subtitle.trim();
    if !subtitle.is_empty() {
        let _ = writeln!(
            svg,
            r#"<text x="{:.1}" y="{:.1}" fill="{fg_secondary}" font-family="{font_family}" font-size="12">{}</text>"#,
            layout.padding,
            layout.padding + 37.0,
            escape_xml(subtitle)
        );
    }

    let to_canvas = |x: f64, y: f64| -> (f64, f64) {
        (
            layout.padding + (x - layout.content_min_x) * s,
            layout.padding + layout.header_height + (y - layout.content_min_y) * s,
        )
    };

    for node in &document.nodes {
        let Some(&rect) = layout.resolved_frames.get(&node.id) else {
            continue;
        };
        if !BoardGeometry::is_finite_rect(rect) {
            continue;
        }
        let (cx, cy) = to_canvas(rect.x, rect.y);
        let cw = rect.width * s;
        let ch = rect.height * s;
        let rot = if node.rotation_degrees.is_finite() {
            node.rotation_degrees
        } else {
            0.0
        };
        let has_rot = rot.abs() > 0.05;
        if has_rot {
            let _ = writeln!(
                svg,
                r#"<g transform="rotate({rot:.3} {:.2} {:.2})">"#,
                cx + cw * 0.5,
                cy + ch * 0.5
            );
        }
        match &node.kind {
            BoardNodeKind::GroupFrame { title, tint } => {
                let t = title.trim();
                if !t.is_empty() {
                    let accent = group_tint_hex(*tint);
                    let _ = writeln!(
                        svg,
                        r#"<text x="{:.1}" y="{:.1}" fill="{accent}" font-family="{font_family}" font-size="{:.1}" font-weight="600">{}</text>"#,
                        cx + 14.0 * s,
                        cy + 23.0 * s,
                        (13.0 * s).clamp(10.0, 24.0),
                        escape_xml(t)
                    );
                }
            }
            BoardNodeKind::Note {
                title,
                text,
                style,
                font_size,
            } => {
                let (_bg, fg, _border) = note_style_hex(*style);
                let base_fs = if font_size.is_finite() {
                    (font_size.clamp(12.0, 48.0) * s).clamp(10.0, 44.0)
                } else {
                    14.0 * s
                };
                let pad_x = (14.0 * s).max(8.0);
                let mut cursor_y = cy + (14.0 * s).max(8.0);
                let avail_w = (cw - pad_x * 2.0).max(32.0);
                if let Some(t) = title.as_deref().map(str::trim).filter(|v| !v.is_empty()) {
                    let tfs = base_fs + 1.0;
                    cursor_y += tfs;
                    let _ = writeln!(
                        svg,
                        r#"<text x="{:.1}" y="{:.1}" fill="{fg}" font-family="{font_family}" font-size="{tfs:.1}" font-weight="600">{}</text>"#,
                        cx + pad_x,
                        cursor_y,
                        escape_xml(t)
                    );
                    cursor_y += 6.0 * s;
                }
                let line_h = base_fs * 1.42;
                let max_lines =
                    (((cy + ch - cursor_y - 8.0) / line_h).floor() as usize).clamp(1, 24);
                for line in wrap_text_lines(text, avail_w, base_fs, max_lines) {
                    cursor_y += line_h;
                    if cursor_y > cy + ch - 4.0 {
                        break;
                    }
                    if !line.is_empty() {
                        let _ = writeln!(
                            svg,
                            r#"<text x="{:.1}" y="{:.1}" fill="{fg}" font-family="{font_family}" font-size="{base_fs:.1}">{}</text>"#,
                            cx + pad_x,
                            cursor_y,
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
                let n = active.len().max(1);
                let seg_w = cw / (n as f64);
                if seg_w >= 66.0 {
                    for (idx, c) in active.iter().enumerate() {
                        let tx = cx + (idx as f64) * seg_w + seg_w * 0.5;
                        let ty = cy + ch * 0.5 + 4.0;
                        let text_col = if is_light_hex(&c.hex) {
                            "#1D1F23"
                        } else {
                            "#F5F5F6"
                        };
                        let _ = writeln!(
                            svg,
                            r#"<text x="{tx:.1}" y="{ty:.1}" text-anchor="middle" fill="{text_col}" font-family="Consolas, monospace" font-size="11" font-weight="600">{}</text>"#,
                            escape_xml(&c.hex.to_uppercase())
                        );
                    }
                }
            }
            BoardNodeKind::AssetRef { .. } => {}
        }
        if has_rot {
            let _ = writeln!(svg, "</g>");
        }
    }

    // Connector midpoint labels
    if options.include_annotations {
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
            let p0 =
                resolve_anchor_point(from_r, conn.from_anchor, conn.from_normalized_point, to_r);
            let p1 = resolve_anchor_point(to_r, conn.to_anchor, conn.to_normalized_point, from_r);
            let (mx, my) = to_canvas((p0.x + p1.x) * 0.5, (p0.y + p1.y) * 0.5);
            let pill_w = ((label.chars().count() as f64) * 8.5 + 18.0).max(40.0);
            let pill_h = 22.0;
            let pill_bg = if layout.effective_dark {
                "#23262C"
            } else {
                "#FFFFFF"
            };
            let _ = writeln!(
                svg,
                r#"<rect x="{:.1}" y="{:.1}" width="{pill_w:.1}" height="{pill_h:.1}" rx="11" fill="{pill_bg}" stroke="{}" stroke-width="1"/>"#,
                mx - pill_w * 0.5,
                my - pill_h * 0.5,
                escape_xml(&conn.color_hex)
            );
            let _ = writeln!(
                svg,
                r#"<text x="{mx:.1}" y="{:.1}" text-anchor="middle" fill="{fg_primary}" font-family="{font_family}" font-size="11">{}</text>"#,
                my + 4.0,
                escape_xml(label)
            );
        }
    }

    svg.push_str("</svg>");
    svg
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

fn parse_hex_rgba(hex: &str, alpha: u8) -> Rgba<u8> {
    let (r, g, b) = parse_hex_rgb(hex);
    Rgba([r, g, b, alpha])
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

fn draw_palette_strip_px(canvas: &mut RgbaImage, x: i32, y: i32, w: i32, h: i32, hexes: &[&str]) {
    let items: Vec<&str> = if hexes.is_empty() {
        vec!["#8B95A1"]
    } else {
        hexes.to_vec()
    };
    let n = items.len().max(1);
    let sw_w = (w as f64) / (n as f64);
    for (idx, hex) in items.iter().enumerate() {
        let sx = x + ((idx as f64) * sw_w).round() as i32;
        let sw = sw_w.ceil().max(1.0) as i32;
        fill_rect_alpha(canvas, sx, y, sw, h, parse_hex_rgba(hex, 255));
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

fn draw_connector_layout(
    canvas: &mut RgbaImage,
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
    let col = parse_hex_rgba(&conn.color_hex, 235);
    let width = (2.2 * total_scale).max(1.5);

    let tangent_src: (f64, f64) = match conn.style {
        ConnectorStyle::Straight => {
            draw_thick_line(canvas, x0, y0, x1, y1, width, col, conn.dashed);
            (x0, y0)
        }
        ConnectorStyle::Elbow => {
            let mid_x = (x0 + x1) * 0.5;
            draw_thick_line(canvas, x0, y0, mid_x, y0, width, col, conn.dashed);
            draw_thick_line(canvas, mid_x, y0, mid_x, y1, width, col, conn.dashed);
            draw_thick_line(canvas, mid_x, y1, x1, y1, width, col, conn.dashed);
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
            let steps = 28;
            let mut prev = (x0, y0);
            for s in 1..=steps {
                let t = (s as f64) / (steps as f64);
                let omt = 1.0 - t;
                let bx = omt.powi(3) * x0
                    + 3.0 * omt.powi(2) * t * c0x
                    + 3.0 * omt * t.powi(2) * c1x
                    + t.powi(3) * x1;
                let by = omt.powi(3) * y0
                    + 3.0 * omt.powi(2) * t * c0y
                    + 3.0 * omt * t.powi(2) * c1y
                    + t.powi(3) * y1;
                if !conn.dashed || s % 2 == 1 {
                    draw_thick_line(canvas, prev.0, prev.1, bx, by, width, col, false);
                }
                prev = (bx, by);
            }
            (c1x, c1y)
        }
    };

    let angle = (y1 - tangent_src.1).atan2(x1 - tangent_src.0);
    let arrow_len = (10.0 * total_scale).max(7.0);
    let spread = std::f64::consts::PI / 6.5;
    let a1x = x1 - arrow_len * (angle - spread).cos();
    let a1y = y1 - arrow_len * (angle - spread).sin();
    let a2x = x1 - arrow_len * (angle + spread).cos();
    let a2y = y1 - arrow_len * (angle + spread).sin();
    draw_thick_line(canvas, a1x, a1y, x1, y1, width, col, false);
    draw_thick_line(canvas, a2x, a2y, x1, y1, width, col, false);

    if conn.to_normalized_point.is_some() {
        let halo_col = Rgba([col[0], col[1], col[2], 56]);
        draw_filled_circle(canvas, x1, y1, (8.0 * total_scale).max(6.0), halo_col);
        draw_filled_circle(canvas, x1, y1, (3.5 * total_scale).max(2.5), col);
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

fn draw_filled_circle(canvas: &mut RgbaImage, cx: f64, cy: f64, radius: f64, color: Rgba<u8>) {
    if !cx.is_finite() || !cy.is_finite() || !radius.is_finite() || radius <= 0.0 {
        return;
    }
    let r = radius.ceil().clamp(1.0, 64.0) as i32;
    let cw = canvas.width() as i32;
    let ch = canvas.height() as i32;
    let icx = cx.round() as i32;
    let icy = cy.round() as i32;
    let r2 = radius * radius;
    for dy in -r..=r {
        let py = icy.saturating_add(dy);
        if py < 0 || py >= ch {
            continue;
        }
        for dx in -r..=r {
            let px = icx.saturating_add(dx);
            if px < 0 || px >= cw {
                continue;
            }
            if ((dx * dx + dy * dy) as f64) <= r2 {
                blend_pixel(canvas.get_pixel_mut(px as u32, py as u32), color);
            }
        }
    }
}

/// Proper straight-alpha Porter-Duff `source-over` compositing so transparent PNG backgrounds
/// preserve alpha cleanly without darkening halos or forcing `dst[3] = 255`.
fn blend_pixel(dst: &mut Rgba<u8>, src: Rgba<u8>) {
    let sa = src[3] as f32 / 255.0;
    if sa <= 0.0 {
        return;
    }
    if sa >= 0.999 {
        *dst = src;
        return;
    }
    let da = dst[3] as f32 / 255.0;
    let out_a = sa + da * (1.0 - sa);
    if out_a <= 0.0 {
        *dst = Rgba([0, 0, 0, 0]);
        return;
    }
    let inv = 1.0 - sa;
    dst[0] = ((src[0] as f32 * sa + dst[0] as f32 * da * inv) / out_a)
        .round()
        .clamp(0.0, 255.0) as u8;
    dst[1] = ((src[1] as f32 * sa + dst[1] as f32 * da * inv) / out_a)
        .round()
        .clamp(0.0, 255.0) as u8;
    dst[2] = ((src[2] as f32 * sa + dst[2] as f32 * da * inv) / out_a)
        .round()
        .clamp(0.0, 255.0) as u8;
    dst[3] = (out_a * 255.0).round().clamp(0.0, 255.0) as u8;
}

fn fill_rect_alpha(canvas: &mut RgbaImage, x: i32, y: i32, w: i32, h: i32, color: Rgba<u8>) {
    if w <= 0 || h <= 0 {
        return;
    }
    let cw = canvas.width() as i32;
    let ch = canvas.height() as i32;
    let x0 = x.max(0);
    let y0 = y.max(0);
    let x1 = x.saturating_add(w).min(cw);
    let y1 = y.saturating_add(h).min(ch);
    for py in y0..y1 {
        for px in x0..x1 {
            blend_pixel(canvas.get_pixel_mut(px as u32, py as u32), color);
        }
    }
}

fn fill_rounded_rect_alpha(
    canvas: &mut RgbaImage,
    x: i32,
    y: i32,
    w: i32,
    h: i32,
    radius: f64,
    color: Rgba<u8>,
) {
    if w <= 0 || h <= 0 {
        return;
    }
    let r = radius.clamp(0.0, ((w.min(h) as f64) * 0.5).max(0.0));
    if r <= 0.5 {
        fill_rect_alpha(canvas, x, y, w, h, color);
        return;
    }
    let cw = canvas.width() as i32;
    let ch = canvas.height() as i32;
    let x0 = x.max(0);
    let y0 = y.max(0);
    let x1 = x.saturating_add(w).min(cw);
    let y1 = y.saturating_add(h).min(ch);
    let wf = w as f64;
    let hf = h as f64;
    let r2 = r * r;
    for py in y0..y1 {
        let fy = (py - y) as f64 + 0.5;
        let corner_dy = if fy < r {
            r - fy
        } else if fy > hf - r {
            fy - (hf - r)
        } else {
            0.0
        };
        for px in x0..x1 {
            let fx = (px - x) as f64 + 0.5;
            let corner_dx = if fx < r {
                r - fx
            } else if fx > wf - r {
                fx - (wf - r)
            } else {
                0.0
            };
            if corner_dx > 0.0
                && corner_dy > 0.0
                && (corner_dx * corner_dx + corner_dy * corner_dy) > r2
            {
                continue;
            }
            blend_pixel(canvas.get_pixel_mut(px as u32, py as u32), color);
        }
    }
}

fn stroke_rect(canvas: &mut RgbaImage, x: i32, y: i32, w: i32, h: i32, t: i32, color: Rgba<u8>) {
    if w <= 0 || h <= 0 || t <= 0 {
        return;
    }
    fill_rect_alpha(canvas, x, y, w, t, color);
    fill_rect_alpha(
        canvas,
        x,
        y.saturating_add(h).saturating_sub(t),
        w,
        t,
        color,
    );
    fill_rect_alpha(canvas, x, y, t, h, color);
    fill_rect_alpha(
        canvas,
        x.saturating_add(w).saturating_sub(t),
        y,
        t,
        h,
        color,
    );
}

fn blit_rgba_rounded(canvas: &mut RgbaImage, src: &RgbaImage, dst_x: i32, dst_y: i32, radius: f64) {
    let cw = canvas.width() as i32;
    let ch = canvas.height() as i32;
    let sw = src.width() as f64;
    let sh = src.height() as f64;
    let r = radius.clamp(0.0, (sw.min(sh) * 0.5).max(0.0));
    let r2 = r * r;

    for sy in 0..src.height() {
        let dy = dst_y.saturating_add(sy as i32);
        if dy < 0 || dy >= ch {
            continue;
        }
        let fy = sy as f64 + 0.5;
        for sx in 0..src.width() {
            let dx = dst_x.saturating_add(sx as i32);
            if dx < 0 || dx >= cw {
                continue;
            }
            if r > 0.5 {
                let fx = sx as f64 + 0.5;
                let corner_dx = if fx < r {
                    r - fx
                } else if fx > sw - r {
                    fx - (sw - r)
                } else {
                    0.0
                };
                let corner_dy = if fy < r {
                    r - fy
                } else if fy > sh - r {
                    fy - (sh - r)
                } else {
                    0.0
                };
                if corner_dx > 0.0
                    && corner_dy > 0.0
                    && (corner_dx * corner_dx + corner_dy * corner_dy) > r2
                {
                    continue;
                }
            }
            blend_pixel(
                canvas.get_pixel_mut(dx as u32, dy as u32),
                *src.get_pixel(sx, sy),
            );
        }
    }
}

#[allow(clippy::too_many_arguments)]
fn draw_thick_line(
    canvas: &mut RgbaImage,
    x0: f64,
    y0: f64,
    x1: f64,
    y1: f64,
    width: f64,
    color: Rgba<u8>,
    dashed: bool,
) {
    if !x0.is_finite()
        || !y0.is_finite()
        || !x1.is_finite()
        || !y1.is_finite()
        || !width.is_finite()
    {
        return;
    }
    let cw = canvas.width() as i32;
    let ch = canvas.height() as i32;
    let dist = (x1 - x0).hypot(y1 - y0);
    let max_steps = (cw.max(ch).max(1) * 4).min(32_000);
    let steps = (dist * 1.5).ceil().clamp(1.0, max_steps as f64) as i32;
    let r = (width * 0.5).ceil().clamp(1.0, 32.0) as i32;

    for s in 0..=steps {
        if dashed && ((s / 8) % 2 == 1) {
            continue;
        }
        let t = (s as f64) / (steps as f64);
        let cx = (x0 + (x1 - x0) * t).round() as i32;
        let cy = (y0 + (y1 - y0) * t).round() as i32;
        if cx < -r || cx >= cw.saturating_add(r) || cy < -r || cy >= ch.saturating_add(r) {
            continue;
        }
        for dy in -r..=r {
            for dx in -r..=r {
                if (dx * dx + dy * dy) as f64 <= (width * 0.5 + 0.35).powi(2) {
                    let px = cx.saturating_add(dx);
                    let py = cy.saturating_add(dy);
                    if px >= 0 && px < cw && py >= 0 && py < ch {
                        blend_pixel(canvas.get_pixel_mut(px as u32, py as u32), color);
                    }
                }
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use crate::models::core::MediaKind;
    use crate::models::moodboard::{BoardNode, InkStroke, InkStrokePoint};
    use chrono::Utc;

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
}
