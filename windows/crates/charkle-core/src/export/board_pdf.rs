//! Pure-Rust vector & alpha-preserving single-page PDF 1.4 moodboard exporter.
//!
//! Mirrors macOS `MoodboardExporter.swift` PDF fidelity while supporting both opaque board
//! backgrounds (`#141518` dark / `#F5F5F6` light) and genuine transparent-background PDFs
//! (when `transparent_background == true`, no opaque page backdrop is emitted).
//!
//! - Opaque asset images are downscaled to max 1800px and embedded as compact `/DCTDecode` JPEGs.
//! - Asset images with any transparency (`alpha < 255`) preserve straight alpha losslessly via
//!   paired `/FlateDecode` RGB `/XObject` + 8-bit grayscale `/SMask` (never flattened to black).
//! - Vector primitives: rounded group frames with `/ExtGState` alpha, note cards, palette strips,
//!   cubic Bézier / elbow / straight connectors with dash patterns, arrowheads & pinpoint halos,
//!   and midpoint-smoothed ink strokes.
//! - CJK + Latin typography (header title/subtitle, group titles, note titles/bodies, palette
//!   hex labels, connector labels) is rendered crisply via `ArtworkGenerator::render_svg_with_fonts`
//!   into compact transparent `/SMask` overlays, with PDF Helvetica ASCII fallback when no system
//!   fonts are installed.

use std::collections::HashMap;
use std::fmt::Write as _;
use std::io::{Cursor, Write as _};

use flate2::write::ZlibEncoder;
use flate2::Compression;
use image::imageops::FilterType;
use image::{DynamicImage, RgbaImage};
use uuid::Uuid;

use crate::error::{CoreError, CoreResult};
use crate::export::board_image::{
    clamp_export_coord, connector_normal_offset, crop_to_aspect_fill, group_tint_hex, is_light_hex,
    load_asset_image, note_style_hex, parse_hex_rgb, prepare_asset_image,
    render_connector_labels_overlay_svg, render_header_text_overlay_svg,
    render_node_text_overlay_svg, resolve_anchor_point, BoardExportLayout, MoodboardExportOptions,
    MoodboardExportOutput,
};
use crate::media::MediaPipeline;
use crate::models::core::AssetRecord;
use crate::models::moodboard::{
    BoardConnector, BoardNodeKind, BoardRect, ConnectorStyle, MoodboardDocument,
};
use crate::wire::swift_codec::format_swift_uuid;

const PDF_IMAGE_MAX_PIXEL_SIDE: u32 = 1800;
const PDF_JPEG_QUALITY: u8 = 88;
const KAPPA: f64 = 0.552_284_749_8;

struct PdfObject {
    id: u32,
    body: Vec<u8>,
}

struct PdfBuilder {
    objects: Vec<PdfObject>,
    next_id: u32,
}

impl PdfBuilder {
    fn new() -> Self {
        Self {
            objects: Vec::new(),
            next_id: 1,
        }
    }

    fn alloc_id(&mut self) -> u32 {
        let id = self.next_id;
        self.next_id += 1;
        id
    }

    fn push_obj(&mut self, id: u32, body: Vec<u8>) {
        self.objects.push(PdfObject { id, body });
    }

    fn add_stream(&mut self, dict_inner: &str, stream_data: &[u8]) -> u32 {
        let id = self.alloc_id();
        let mut body = Vec::with_capacity(dict_inner.len() + stream_data.len() + 64);
        let header = format!("<< {dict_inner} /Length {} >>\nstream\n", stream_data.len());
        body.extend_from_slice(header.as_bytes());
        body.extend_from_slice(stream_data);
        body.extend_from_slice(b"\nendstream");
        self.push_obj(id, body);
        id
    }

    fn finish(mut self, root_id: u32, info_id: u32) -> Vec<u8> {
        self.objects.sort_by_key(|o| o.id);
        let mut out = Vec::with_capacity(32 * 1024);
        out.extend_from_slice(b"%PDF-1.4\n%\xE2\xE3\xCF\xD3\n");

        let max_id = self.next_id - 1;
        let mut offsets = vec![0usize; (max_id + 1) as usize];
        for obj in &self.objects {
            offsets[obj.id as usize] = out.len();
            let _ = writeln!(out, "{} 0 obj", obj.id);
            out.extend_from_slice(&obj.body);
            out.extend_from_slice(b"\nendobj\n");
        }

        let xref_offset = out.len();
        let _ = writeln!(out, "xref");
        let _ = writeln!(out, "0 {}", max_id + 1);
        let _ = writeln!(out, "0000000000 65535 f ");
        for off in offsets.iter().skip(1) {
            let _ = writeln!(out, "{off:010} 00000 n ");
        }
        let _ = writeln!(
            out,
            "trailer\n<< /Size {} /Root {} 0 R /Info {} 0 R >>\nstartxref\n{}\n%%EOF",
            max_id + 1,
            root_id,
            info_id,
            xref_offset
        );
        out
    }
}

fn zlib_compress(data: &[u8]) -> CoreResult<Vec<u8>> {
    let mut enc = ZlibEncoder::new(Vec::new(), Compression::default());
    enc.write_all(data)
        .map_err(|e| CoreError::Media(format!("PDF flate compression failed: {e}")))?;
    enc.finish()
        .map_err(|e| CoreError::Media(format!("PDF flate finalize failed: {e}")))
}

fn pdf_utf16be_hex(text: &str) -> String {
    let mut out = String::with_capacity(text.len() * 4 + 8);
    out.push_str("<FEFF");
    for unit in text.encode_utf16() {
        let _ = write!(out, "{unit:04X}");
    }
    out.push('>');
    out
}

fn pdf_ascii_literal(text: &str) -> String {
    let mut out = String::with_capacity(text.len() + 2);
    out.push('(');
    for ch in text.chars() {
        if ch.is_ascii() && !ch.is_ascii_control() {
            match ch {
                '(' | ')' | '\\' => {
                    out.push('\\');
                    out.push(ch);
                }
                _ => out.push(ch),
            }
        }
    }
    out.push(')');
    out
}

fn rgb_norm(rgb: (u8, u8, u8)) -> (f64, f64, f64) {
    (
        (rgb.0 as f64) / 255.0,
        (rgb.1 as f64) / 255.0,
        (rgb.2 as f64) / 255.0,
    )
}

/// Maps top-left logical canvas coordinate `(x, y)` into PDF bottom-left `(x, page_h - y)`.
fn to_pdf_y(y: f64, page_h: f64) -> f64 {
    page_h - y
}

/// Appends a PDF rounded rectangle path for top-left rect `(x, y, w, h)` converted to PDF y-up.
fn append_rounded_rect_path(buf: &mut String, x: f64, y: f64, w: f64, h: f64, r: f64, page_h: f64) {
    let rr = r.clamp(0.0, (w.min(h) * 0.5).max(0.0));
    let x0 = x;
    let x1 = x + w;
    let y_top = to_pdf_y(y, page_h);
    let y_bot = to_pdf_y(y + h, page_h);
    if rr <= 0.05 {
        let _ = writeln!(buf, "{x0:.3} {y_bot:.3} {w:.3} {h:.3} re");
        return;
    }
    let k = rr * KAPPA;
    // Start bottom-left + radius, go counter-clockwise
    let _ = writeln!(buf, "{:.3} {:.3} m", x0 + rr, y_bot);
    let _ = writeln!(buf, "{:.3} {:.3} l", x1 - rr, y_bot);
    let _ = writeln!(
        buf,
        "{:.3} {:.3} {:.3} {:.3} {:.3} {:.3} c",
        x1 - rr + k,
        y_bot,
        x1,
        y_bot + rr - k,
        x1,
        y_bot + rr
    );
    let _ = writeln!(buf, "{:.3} {:.3} l", x1, y_top - rr);
    let _ = writeln!(
        buf,
        "{:.3} {:.3} {:.3} {:.3} {:.3} {:.3} c",
        x1,
        y_top - rr + k,
        x1 - rr + k,
        y_top,
        x1 - rr,
        y_top
    );
    let _ = writeln!(buf, "{:.3} {:.3} l", x0 + rr, y_top);
    let _ = writeln!(
        buf,
        "{:.3} {:.3} {:.3} {:.3} {:.3} {:.3} c",
        x0 + rr - k,
        y_top,
        x0,
        y_top - rr + k,
        x0,
        y_top - rr
    );
    let _ = writeln!(buf, "{:.3} {:.3} l", x0, y_bot + rr);
    let _ = writeln!(
        buf,
        "{:.3} {:.3} {:.3} {:.3} {:.3} {:.3} c h",
        x0,
        y_bot + rr - k,
        x0 + rr - k,
        y_bot,
        x0 + rr,
        y_bot
    );
}

fn append_circle_path(buf: &mut String, cx: f64, cy_pdf: f64, r: f64) {
    let k = r * KAPPA;
    let _ = writeln!(buf, "{:.3} {:.3} m", cx + r, cy_pdf);
    let _ = writeln!(
        buf,
        "{:.3} {:.3} {:.3} {:.3} {:.3} {:.3} c",
        cx + r,
        cy_pdf + k,
        cx + k,
        cy_pdf + r,
        cx,
        cy_pdf + r
    );
    let _ = writeln!(
        buf,
        "{:.3} {:.3} {:.3} {:.3} {:.3} {:.3} c",
        cx - k,
        cy_pdf + r,
        cx - r,
        cy_pdf + k,
        cx - r,
        cy_pdf
    );
    let _ = writeln!(
        buf,
        "{:.3} {:.3} {:.3} {:.3} {:.3} {:.3} c",
        cx - r,
        cy_pdf - k,
        cx - k,
        cy_pdf - r,
        cx,
        cy_pdf - r
    );
    let _ = writeln!(
        buf,
        "{:.3} {:.3} {:.3} {:.3} {:.3} {:.3} c h",
        cx + k,
        cy_pdf - r,
        cx + r,
        cy_pdf - k,
        cx + r,
        cy_pdf
    );
}

fn embed_rgba_image_xobject(
    pdf: &mut PdfBuilder,
    rgba: &RgbaImage,
    preserve_alpha: bool,
    opaque_ground: (u8, u8, u8),
) -> CoreResult<u32> {
    let w = rgba.width();
    let h = rgba.height();
    let has_transparency = preserve_alpha && rgba.pixels().any(|p| p[3] < 255);

    if has_transparency {
        let mut rgb_raw = Vec::with_capacity((w * h * 3) as usize);
        let mut alpha_raw = Vec::with_capacity((w * h) as usize);
        for px in rgba.pixels() {
            rgb_raw.push(px[0]);
            rgb_raw.push(px[1]);
            rgb_raw.push(px[2]);
            alpha_raw.push(px[3]);
        }
        let rgb_compressed = zlib_compress(&rgb_raw)?;
        let alpha_compressed = zlib_compress(&alpha_raw)?;

        let smask_id = pdf.add_stream(
            &format!(
                "/Type /XObject /Subtype /Image /Width {w} /Height {h} /ColorSpace /DeviceGray /BitsPerComponent 8 /Filter /FlateDecode"
            ),
            &alpha_compressed,
        );
        let img_id = pdf.add_stream(
            &format!(
                "/Type /XObject /Subtype /Image /Width {w} /Height {h} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /FlateDecode /SMask {smask_id} 0 R"
            ),
            &rgb_compressed,
        );
        Ok(img_id)
    } else {
        let mut rgb_buf = Vec::with_capacity((w * h * 3) as usize);
        for px in rgba.pixels() {
            if px[3] == 255 {
                rgb_buf.push(px[0]);
                rgb_buf.push(px[1]);
                rgb_buf.push(px[2]);
            } else {
                let a = (px[3] as f32) / 255.0;
                let inv = 1.0 - a;
                rgb_buf.push((px[0] as f32 * a + opaque_ground.0 as f32 * inv).round() as u8);
                rgb_buf.push((px[1] as f32 * a + opaque_ground.1 as f32 * inv).round() as u8);
                rgb_buf.push((px[2] as f32 * a + opaque_ground.2 as f32 * inv).round() as u8);
            }
        }
        let rgb_img = image::RgbImage::from_raw(w, h, rgb_buf)
            .ok_or_else(|| CoreError::Media("PDF RGB assembly failed".to_string()))?;
        let mut jpeg_bytes = Vec::new();
        let mut enc = image::codecs::jpeg::JpegEncoder::new_with_quality(
            Cursor::new(&mut jpeg_bytes),
            PDF_JPEG_QUALITY,
        );
        enc.encode_image(&rgb_img)
            .map_err(|e| CoreError::Media(format!("PDF JPEG encode failed: {e}")))?;

        let img_id = pdf.add_stream(
            &format!(
                "/Type /XObject /Subtype /Image /Width {w} /Height {h} /ColorSpace /DeviceRGB /BitsPerComponent 8 /Filter /DCTDecode"
            ),
            &jpeg_bytes,
        );
        Ok(img_id)
    }
}

fn ensure_ext_gstate(gstates: &mut Vec<(String, f64)>, alpha: f64) -> String {
    let clamped = alpha.clamp(0.0, 1.0);
    let key = (clamped * 1000.0).round() as i32;
    for (name, existing) in gstates.iter() {
        if ((*existing * 1000.0).round() as i32) == key {
            return name.clone();
        }
    }
    let name = format!("GS{}", gstates.len() + 1);
    gstates.push((name.clone(), clamped));
    name
}

pub(crate) fn render_pdf(
    document: &MoodboardDocument,
    assets_by_id: &HashMap<Uuid, AssetRecord>,
    media: &MediaPipeline,
    options: &MoodboardExportOptions,
    layout: &BoardExportLayout,
) -> CoreResult<MoodboardExportOutput> {
    let page_w = layout.canvas_w;
    let page_h = layout.canvas_h;
    let dark = layout.effective_dark;
    let transparent = layout.transparent_background;
    let ground_rgb = if dark {
        (0x14u8, 0x15u8, 0x18u8)
    } else {
        (0xF5u8, 0xF5u8, 0xF6u8)
    };

    let mut pdf = PdfBuilder::new();
    let mut content = String::with_capacity(16 * 1024);
    let mut xobjects: Vec<(String, u32)> = Vec::new();
    let mut gstates: Vec<(String, f64)> = Vec::new();

    // 1. Optional solid board ground (OMITTED for transparent PDF!)
    if !transparent {
        let (r, g, b) = rgb_norm(ground_rgb);
        let _ = writeln!(
            content,
            "q {r:.4} {g:.4} {b:.4} rg 0 0 {page_w:.3} {page_h:.3} re f Q"
        );
    }

    let to_canvas = |x: f64, y: f64| -> (f64, f64) {
        (
            layout.padding + (x - layout.content_min_x) * layout.content_scale,
            layout.padding
                + layout.header_height
                + (y - layout.content_min_y) * layout.content_scale,
        )
    };
    let s = layout.content_scale;

    // 2. Top header palette swatches (deduplicated) + crisp header title/subtitle
    if layout.includes_header_palette {
        let swatches: Vec<&str> = document
            .extracted_palette
            .iter()
            .take(7)
            .map(|c| c.hex.as_str())
            .collect();
        let sw_w = 28.0;
        let sw_h = 20.0;
        let sw_gap = 6.0;
        let start_y = layout.padding + 44.0;
        for (idx, hex) in swatches.iter().enumerate() {
            let sx = layout.padding + (idx as f64) * (sw_w + sw_gap);
            let (r, g, b) = rgb_norm(parse_hex_rgb(hex));
            let _ = writeln!(content, "q {r:.4} {g:.4} {b:.4} rg");
            append_rounded_rect_path(&mut content, sx, start_y, sw_w, sw_h, 6.0, page_h);
            let _ = writeln!(content, "f Q");
        }
    }

    let mut rendered_header_svg_text = false;
    if let Some((header_svg, header_w, header_h)) = render_header_text_overlay_svg(document, layout)
    {
        let max_hdr_px = ((header_w.max(header_h) * 2.0).round() as u32).clamp(64, 3200);
        if let Some(DynamicImage::ImageRgba8(header_rgba)) =
            charkle_media::artwork::MediaArtwork::render_svg_with_fonts(
                header_svg.as_bytes(),
                max_hdr_px,
            )
        {
            if header_rgba.pixels().any(|p| p[3] > 0) {
                let hdr_id = embed_rgba_image_xobject(&mut pdf, &header_rgba, true, ground_rgb)?;
                let xname = format!("Im{}", xobjects.len() + 1);
                xobjects.push((xname.clone(), hdr_id));
                let y_bot = to_pdf_y(header_h, page_h);
                let _ = writeln!(
                    content,
                    "q {header_w:.3} 0 0 {header_h:.3} 0 {y_bot:.3} cm /{xname} Do Q"
                );
                rendered_header_svg_text = true;
            }
        }
    }
    if !rendered_header_svg_text {
        let fg = if dark { (241, 242, 244) } else { (29, 31, 35) };
        let (r, g, b) = rgb_norm(fg);
        let title_ascii = pdf_ascii_literal(&document.title);
        if title_ascii.len() > 2 {
            let ty = to_pdf_y(layout.padding + 22.0, page_h);
            let _ = writeln!(
                content,
                "q {r:.4} {g:.4} {b:.4} rg BT /F1 20 Tf {:.3} {ty:.3} Td {title_ascii} Tj ET Q",
                layout.padding
            );
        }
    }

    // 3. Ordered nodes: GroupFrames first, then z_index asc, then UUID asc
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
        if !rect.x.is_finite()
            || !rect.y.is_finite()
            || !rect.width.is_finite()
            || !rect.height.is_finite()
            || rect.width <= 0.0
            || rect.height <= 0.0
        {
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

        let _ = writeln!(content, "q");
        if rot.abs() > 0.05 {
            // Clockwise in canvas y-down == clockwise (-rad) in PDF y-up
            let mid_x = cx + cw * 0.5;
            let mid_y_pdf = to_pdf_y(cy + ch * 0.5, page_h);
            let rad = (-rot).to_radians();
            let (sin_a, cos_a) = rad.sin_cos();
            let _ = writeln!(content, "1 0 0 1 {mid_x:.3} {mid_y_pdf:.3} cm");
            let _ = writeln!(
                content,
                "{cos_a:.6} {sin_a:.6} {:.6} {cos_a:.6} 0 0 cm",
                -sin_a
            );
            let _ = writeln!(content, "1 0 0 1 {:.3} {:.3} cm", -mid_x, -mid_y_pdf);
        }

        match &node.kind {
            BoardNodeKind::GroupFrame { tint, .. } => {
                let accent = parse_hex_rgb(group_tint_hex(*tint));
                let (r, g, b) = rgb_norm(accent);
                let fill_alpha = if dark { 0.08 } else { 0.045 };
                let gs_fill = ensure_ext_gstate(&mut gstates, fill_alpha);
                let gs_stroke = ensure_ext_gstate(&mut gstates, 0.55);
                let _ = writeln!(content, "q /{gs_fill} gs {r:.4} {g:.4} {b:.4} rg");
                append_rounded_rect_path(&mut content, cx, cy, cw, ch, 12.0 * s, page_h);
                let _ = writeln!(content, "f Q");
                let _ = writeln!(
                    content,
                    "q /{gs_stroke} gs {r:.4} {g:.4} {b:.4} RG {:.3} w",
                    (1.25 * s).max(0.75)
                );
                append_rounded_rect_path(&mut content, cx, cy, cw, ch, 12.0 * s, page_h);
                let _ = writeln!(content, "S Q");
            }
            BoardNodeKind::Note { style, .. } => {
                let (bg_hex, _fg_hex, border_hex) = note_style_hex(*style);
                let (fr, fg, fb) = rgb_norm(parse_hex_rgb(bg_hex));
                let (br, bg_c, bb) = rgb_norm(parse_hex_rgb(border_hex));
                let _ = writeln!(
                    content,
                    "{fr:.4} {fg:.4} {fb:.4} rg {br:.4} {bg_c:.4} {bb:.4} RG {:.3} w",
                    (1.1 * s).max(0.75)
                );
                append_rounded_rect_path(&mut content, cx, cy, cw, ch, 12.0 * s, page_h);
                let _ = writeln!(content, "B");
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
                let n = hexes.len().max(1);
                let seg_w = cw / (n as f64);
                let _ = writeln!(content, "q");
                append_rounded_rect_path(&mut content, cx, cy, cw, ch, 12.0 * s, page_h);
                let _ = writeln!(content, "W n");
                for (idx, hex) in hexes.iter().enumerate() {
                    let sx = cx + (idx as f64) * seg_w;
                    let (r, g, b) = rgb_norm(parse_hex_rgb(hex));
                    let y_bot = to_pdf_y(cy + ch, page_h);
                    let _ = writeln!(
                        content,
                        "{r:.4} {g:.4} {b:.4} rg {sx:.3} {y_bot:.3} {:.3} {ch:.3} re f",
                        seg_w + 0.5
                    );
                }
                let _ = writeln!(content, "Q");
            }
            BoardNodeKind::AssetRef { asset_id, crop, .. } => {
                if let Some(raw_img) = load_asset_image(*asset_id, assets_by_id, media) {
                    let prepped = prepare_asset_image(
                        raw_img,
                        *crop,
                        node.flip_horizontal,
                        node.flip_vertical,
                        0.0, // PDF handles rotation via `cm` transform cleanly!
                    );
                    let raw_w = (cw * 2.0).max(1.0);
                    let raw_h = (ch * 2.0).max(1.0);
                    let scale_down = (PDF_IMAGE_MAX_PIXEL_SIDE as f64 / raw_w.max(raw_h)).min(1.0);
                    let target_w = (raw_w * scale_down).round().max(1.0) as u32;
                    let target_h = (raw_h * scale_down).round().max(1.0) as u32;
                    let fitted = crop_to_aspect_fill(&prepped, target_w, target_h);
                    let final_img = if fitted.width() > target_w || fitted.height() > target_h {
                        fitted.resize_exact(target_w, target_h, FilterType::Lanczos3)
                    } else {
                        fitted
                    };
                    let rgba = final_img.to_rgba8();
                    let img_id = embed_rgba_image_xobject(&mut pdf, &rgba, true, ground_rgb)?;
                    let xname = format!("Im{}", xobjects.len() + 1);
                    xobjects.push((xname.clone(), img_id));

                    let y_bot = to_pdf_y(cy + ch, page_h);
                    let _ = writeln!(content, "q");
                    append_rounded_rect_path(&mut content, cx, cy, cw, ch, 12.0 * s, page_h);
                    let _ = writeln!(content, "W n");
                    let _ = writeln!(
                        content,
                        "{cw:.3} 0 0 {ch:.3} {cx:.3} {y_bot:.3} cm /{xname} Do"
                    );
                    let _ = writeln!(content, "Q");
                } else {
                    let ph_rgb = if dark { (38, 42, 48) } else { (225, 224, 220) };
                    let (r, g, b) = rgb_norm(ph_rgb);
                    let _ = writeln!(content, "{r:.4} {g:.4} {b:.4} rg");
                    append_rounded_rect_path(&mut content, cx, cy, cw, ch, 12.0 * s, page_h);
                    let _ = writeln!(content, "f");
                }
            }
        }

        // Interleave this node's text at its exact z-order & rotation transform so higher-z cards
        // properly occlude lower-z notes/groups instead of text bleeding through on top.
        if let Some((node_svg, logical_w, logical_h)) =
            render_node_text_overlay_svg(node, document, layout)
        {
            let max_node_px = ((logical_w.max(logical_h) * 2.0).round() as u32).clamp(32, 2400);
            if let Some(DynamicImage::ImageRgba8(text_rgba)) =
                charkle_media::artwork::MediaArtwork::render_svg_with_fonts(
                    node_svg.as_bytes(),
                    max_node_px,
                )
            {
                if text_rgba.pixels().any(|p| p[3] > 0) {
                    let text_id = embed_rgba_image_xobject(&mut pdf, &text_rgba, true, ground_rgb)?;
                    let xname = format!("Im{}", xobjects.len() + 1);
                    xobjects.push((xname.clone(), text_id));
                    let y_bot = to_pdf_y(cy + logical_h, page_h);
                    let _ = writeln!(
                        content,
                        "q {logical_w:.3} 0 0 {logical_h:.3} {cx:.3} {y_bot:.3} cm /{xname} Do Q"
                    );
                }
            }
        }
        let _ = writeln!(content, "Q");
    }

    // 4. Vector Connectors + Ink Strokes
    if options.include_annotations {
        for conn in &document.connectors {
            if let (Some(&from_r), Some(&to_r)) = (
                layout.resolved_frames.get(&conn.from_node_id),
                layout.resolved_frames.get(&conn.to_node_id),
            ) {
                draw_pdf_connector(
                    &mut content,
                    &mut gstates,
                    conn,
                    from_r,
                    to_r,
                    layout,
                    page_h,
                );
            }
        }

        for stroke in &document.ink_strokes {
            let pts: Vec<(f64, f64)> = stroke
                .points
                .iter()
                .filter(|p| p.x.is_finite() && p.y.is_finite())
                .map(|p| {
                    let (x, y) = to_canvas(clamp_export_coord(p.x), clamp_export_coord(p.y));
                    (x, to_pdf_y(y, page_h))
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
            let safe_w = if stroke.line_width.is_finite() {
                (stroke.line_width * s).clamp(0.5, 64.0)
            } else {
                3.0 * s
            };
            let (r, g, b) = rgb_norm(parse_hex_rgb(&stroke.color_hex));
            let gs = ensure_ext_gstate(&mut gstates, safe_op);
            let _ = writeln!(
                content,
                "q /{gs} gs {r:.4} {g:.4} {b:.4} RG {safe_w:.3} w 1 J 1 j"
            );
            let _ = writeln!(content, "{:.3} {:.3} m", pts[0].0, pts[0].1);
            if pts.len() == 2 {
                let _ = writeln!(content, "{:.3} {:.3} l", pts[1].0, pts[1].1);
            } else {
                // Midpoint-smoothed quadratic Bézier converted exactly to PDF cubic Bézier
                let mut prev = pts[0];
                for i in 1..(pts.len() - 1) {
                    let ctrl = pts[i];
                    let mid = ((ctrl.0 + pts[i + 1].0) * 0.5, (ctrl.1 + pts[i + 1].1) * 0.5);
                    let c1x = prev.0 + (2.0 / 3.0) * (ctrl.0 - prev.0);
                    let c1y = prev.1 + (2.0 / 3.0) * (ctrl.1 - prev.1);
                    let c2x = mid.0 + (2.0 / 3.0) * (ctrl.0 - mid.0);
                    let c2y = mid.1 + (2.0 / 3.0) * (ctrl.1 - mid.1);
                    let _ = writeln!(
                        content,
                        "{c1x:.3} {c1y:.3} {c2x:.3} {c2y:.3} {:.3} {:.3} c",
                        mid.0, mid.1
                    );
                    prev = mid;
                }
                let last = pts[pts.len() - 1];
                let _ = writeln!(content, "{:.3} {:.3} l", last.0, last.1);
            }
            let _ = writeln!(content, "S Q");
        }
    }

    // 5. Crisp CJK + Latin connector midpoint labels (above connectors & ink strokes)
    if options.include_annotations {
        if let Some(conn_svg) = render_connector_labels_overlay_svg(document, layout) {
            let max_text_px = ((page_w.max(page_h) * 2.0).round() as u32).clamp(640, 3200);
            if let Some(DynamicImage::ImageRgba8(text_rgba)) =
                charkle_media::artwork::MediaArtwork::render_svg_with_fonts(
                    conn_svg.as_bytes(),
                    max_text_px,
                )
            {
                if text_rgba.pixels().any(|p| p[3] > 0) {
                    let text_id = embed_rgba_image_xobject(&mut pdf, &text_rgba, true, ground_rgb)?;
                    let xname = format!("Im{}", xobjects.len() + 1);
                    xobjects.push((xname.clone(), text_id));
                    let _ = writeln!(
                        content,
                        "q {page_w:.3} 0 0 {page_h:.3} 0 0 cm /{xname} Do Q"
                    );
                }
            }
        }
    }

    // Assemble PDF objects
    let content_compressed = zlib_compress(content.as_bytes())?;
    let content_id = pdf.add_stream("/Filter /FlateDecode", &content_compressed);

    let font_id = pdf.alloc_id();
    pdf.push_obj(
        font_id,
        b"<< /Type /Font /Subtype /Type1 /BaseFont /Helvetica >>".to_vec(),
    );

    let mut gs_entries = String::new();
    for (name, alpha) in &gstates {
        let gs_id = pdf.alloc_id();
        pdf.push_obj(
            gs_id,
            format!("<< /Type /ExtGState /ca {alpha:.4} /CA {alpha:.4} >>").into_bytes(),
        );
        let _ = write!(gs_entries, " /{name} {gs_id} 0 R");
    }

    let mut xobj_entries = String::new();
    for (name, id) in &xobjects {
        let _ = write!(xobj_entries, " /{name} {id} 0 R");
    }

    let resources_dict = format!(
        "<< /Font << /F1 {font_id} 0 R >>{} {} >>",
        if xobj_entries.is_empty() {
            String::new()
        } else {
            format!(" /XObject <<{xobj_entries} >>")
        },
        if gs_entries.is_empty() {
            String::new()
        } else {
            format!(" /ExtGState <<{gs_entries} >>")
        }
    );

    let pages_id = pdf.alloc_id();
    let page_id = pdf.alloc_id();
    let catalog_id = pdf.alloc_id();
    let info_id = pdf.alloc_id();

    let transparency_group = if transparent {
        " /Group << /Type /Group /S /Transparency /CS /DeviceRGB >>"
    } else {
        ""
    };
    pdf.push_obj(
        page_id,
        format!(
            "<< /Type /Page /Parent {pages_id} 0 R /MediaBox [0 0 {page_w:.3} {page_h:.3}] /Resources {resources_dict} /Contents {content_id} 0 R{transparency_group} >>"
        )
        .into_bytes(),
    );
    pdf.push_obj(
        pages_id,
        format!("<< /Type /Pages /Kids [{page_id} 0 R] /Count 1 >>").into_bytes(),
    );
    pdf.push_obj(
        catalog_id,
        format!("<< /Type /Catalog /Pages {pages_id} 0 R >>").into_bytes(),
    );
    let title_hex = pdf_utf16be_hex(&document.title);
    pdf.push_obj(
        info_id,
        format!("<< /Title {title_hex} /Creator (Charkle) /Producer (Charkle Moodboard PDF) >>")
            .into_bytes(),
    );

    let bytes = pdf.finish(catalog_id, info_id);
    Ok(MoodboardExportOutput {
        bytes,
        width: page_w.round().max(1.0) as u32,
        height: page_h.round().max(1.0) as u32,
        requested_scale: 1.0,
        effective_scale: 1.0,
        was_downscaled: false,
        format: crate::export::board_image::BoardImageFormat::Pdf,
        transparent_background: transparent,
    })
}

fn draw_pdf_connector(
    content: &mut String,
    gstates: &mut Vec<(String, f64)>,
    conn: &BoardConnector,
    from_r: BoardRect,
    to_r: BoardRect,
    layout: &BoardExportLayout,
    page_h: f64,
) {
    let s = layout.content_scale;
    let p0 = resolve_anchor_point(from_r, conn.from_anchor, conn.from_normalized_point, to_r);
    let p1 = resolve_anchor_point(to_r, conn.to_anchor, conn.to_normalized_point, from_r);
    let x0 = layout.padding + (p0.x - layout.content_min_x) * s;
    let y0 = to_pdf_y(
        layout.padding + layout.header_height + (p0.y - layout.content_min_y) * s,
        page_h,
    );
    let x1 = layout.padding + (p1.x - layout.content_min_x) * s;
    let y1 = to_pdf_y(
        layout.padding + layout.header_height + (p1.y - layout.content_min_y) * s,
        page_h,
    );

    let rgb = parse_hex_rgb(&conn.color_hex);
    let (r, g, b) = rgb_norm(rgb);
    let gs = ensure_ext_gstate(gstates, 0.92);
    let lw = (2.0 * s).max(1.25);

    let _ = writeln!(
        content,
        "q /{gs} gs {r:.4} {g:.4} {b:.4} RG {lw:.3} w 1 J 1 j"
    );
    if conn.dashed {
        let _ = writeln!(content, "[{:.2} {:.2}] 0 d", 6.0 * s, 5.0 * s);
    }

    let tangent_src: (f64, f64) = match conn.style {
        ConnectorStyle::Straight => {
            let _ = writeln!(content, "{x0:.3} {y0:.3} m {x1:.3} {y1:.3} l S");
            (x0, y0)
        }
        ConnectorStyle::Elbow => {
            let mx = (x0 + x1) * 0.5;
            let _ = writeln!(
                content,
                "{x0:.3} {y0:.3} m {mx:.3} {y0:.3} l {mx:.3} {y1:.3} l {x1:.3} {y1:.3} l S"
            );
            if (x1 - mx).abs() >= 0.5 {
                (mx, y1)
            } else {
                (mx, y0)
            }
        }
        ConnectorStyle::Curved => {
            let dist = ((p1.x - p0.x).hypot(p1.y - p0.y) * 0.36).max(48.0);
            let (n1x, n1y) =
                connector_normal_offset(from_r, p0, conn.from_normalized_point.is_some(), p1, dist);
            let (n2x, n2y) =
                connector_normal_offset(to_r, p1, conn.to_normalized_point.is_some(), p0, dist);
            let c0x = x0 + n1x * s;
            let c0y = y0 - n1y * s; // invert dy for PDF y-up
            let c1x = x1 + n2x * s;
            let c1y = y1 - n2y * s;
            let _ = writeln!(
                content,
                "{x0:.3} {y0:.3} m {c0x:.3} {c0y:.3} {c1x:.3} {c1y:.3} {x1:.3} {y1:.3} c S"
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

    // Solid arrowhead
    let seg_len = (x1 - tangent_src.0).hypot(y1 - tangent_src.1);
    if seg_len >= 0.5 && seg_len.is_finite() {
        let angle = (y1 - tangent_src.1).atan2(x1 - tangent_src.0);
        let arrow_len = (10.0 * s).max(7.0);
        let spread = std::f64::consts::PI / 6.5;
        let a1x = x1 - arrow_len * (angle - spread).cos();
        let a1y = y1 - arrow_len * (angle - spread).sin();
        let a2x = x1 - arrow_len * (angle + spread).cos();
        let a2y = y1 - arrow_len * (angle + spread).sin();
        let _ = writeln!(
            content,
            "[] 0 d {a1x:.3} {a1y:.3} m {x1:.3} {y1:.3} l {a2x:.3} {a2y:.3} l S"
        );
    }

    // Pinpoint target halo & dot
    if conn.to_normalized_point.is_some() {
        let gs_halo = ensure_ext_gstate(gstates, 0.22);
        let _ = writeln!(content, "q /{gs_halo} gs {r:.4} {g:.4} {b:.4} rg");
        append_circle_path(content, x1, y1, (8.0 * s).max(5.5));
        let _ = writeln!(content, "f Q q {r:.4} {g:.4} {b:.4} rg");
        append_circle_path(content, x1, y1, (3.5 * s).max(2.5));
        let _ = writeln!(content, "f Q");
    }

    let _ = writeln!(content, "Q");
    let _ = is_light_hex;
}
