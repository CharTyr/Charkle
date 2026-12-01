//! Pure-Rust video container metadata extractor (`MP4`/`MOV`/`M4V`, `WebM`/`MKV`, `AVI`)
//! with optional `ffprobe` enrichment for local files and zero-extra-download HTTP stream chunks.
//!
//! Safety & performance invariants:
//! - Zero `unsafe`, strict integer-overflow and slice-bounds guards against hostile/truncated media.
//! - File probing seeks directly over `mdat` payloads so multi-GB MP4s with trailing `moov`
//!   atoms parse in `< 1 ms` without reading video frames into RAM.
//! - Stream chunk probing parses directly from already-fetched HTTP byte-range windows.

use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::Path;
use std::process::Command;
use std::time::{Duration, Instant};

use serde_json::Value;

use crate::models::core::VideoTechnicalMetadata;
use crate::video_tools::find_ffprobe_binary;

const MAX_MOOV_BYTES: usize = 16 * 1024 * 1024;
const MAX_EBML_HEADER_SCAN_BYTES: usize = 512 * 1024;
const MAX_AVI_HEADER_SCAN_BYTES: usize = 256 * 1024;
const MAX_STTS_ENTRIES: usize = 500_000;
const MAX_STSZ_ENTRIES: usize = 2_000_000;
const MAX_TOP_LEVEL_BOXES: usize = 4_096;
const MAX_NESTED_DEPTH: usize = 12;

pub struct VideoMetadataExtractor;

impl VideoMetadataExtractor {
    /// Extracts technical video/audio specifications from a local video file on disk.
    ///
    /// Runs the zero-dependency native container parser first (`< 1 ms`), and when `ffprobe`
    /// is installed locally, optionally enriches any missing detailed stream metrics.
    pub fn extract_from_path(path: &Path) -> Option<VideoTechnicalMetadata> {
        let meta_fs = std::fs::metadata(path).ok()?;
        let file_size = meta_fs.len();
        if file_size == 0 {
            return None;
        }

        let ext = path
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .trim()
            .to_ascii_lowercase();

        let mut result = Self::extract_native_from_file(path, file_size, &ext).unwrap_or_default();
        if result.file_size_bytes.is_none() && file_size > 0 {
            result.file_size_bytes = Some(file_size);
        }
        if result.container_format.is_none() {
            result.container_format = container_label_from_ext(&ext);
        }
        if result.mime_type.is_none() {
            result.mime_type = mime_from_ext(&ext);
        }
        result.sanitize();

        let needs_ffprobe = !result.has_detailed_specs()
            || result.frame_rate.is_none()
            || (result.audio_codec.is_none() && !matches!(ext.as_str(), "gif"));
        if needs_ffprobe {
            if let Some(probed) = Self::probe_with_ffprobe(path) {
                // Prefer ffprobe's authoritative metrics where missing or merge cleanly.
                let mut merged = probed;
                merged.merge_missing(&result);
                result = merged;
            }
        }

        result.sanitize();
        if result.is_empty() {
            None
        } else {
            Some(result)
        }
    }

    /// Extracts video metadata from an already-fetched HTTP byte-range chunk (zero extra network I/O).
    pub fn extract_from_stream_bytes(
        bytes: &[u8],
        total_size_bytes: Option<u64>,
        content_type: Option<&str>,
        url_hint: Option<&str>,
    ) -> Option<VideoTechnicalMetadata> {
        let mut meta = Self::parse_from_slice(bytes).unwrap_or_default();
        if let Some(total) = total_size_bytes.filter(|&sz| sz > 0) {
            meta.file_size_bytes = Some(total);
        }
        if let Some(ct) = content_type
            .map(|s| s.split(';').next().unwrap_or(s).trim())
            .filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("application/octet-stream"))
        {
            if meta.mime_type.is_none() {
                meta.mime_type = Some(ct.to_ascii_lowercase());
            }
            if meta.container_format.is_none() {
                meta.container_format = container_label_from_mime(ct);
            }
        }
        if let Some(raw_url) = url_hint {
            let clean_path = raw_url.split('?').next().unwrap_or(raw_url);
            let ext = Path::new(clean_path)
                .extension()
                .and_then(|e| e.to_str())
                .unwrap_or("")
                .to_ascii_lowercase();
            if meta.container_format.is_none() {
                meta.container_format = container_label_from_ext(&ext);
            }
            if meta.mime_type.is_none() {
                meta.mime_type = mime_from_ext(&ext);
            }
        }
        meta.sanitize();
        if meta.is_empty() {
            None
        } else {
            Some(meta)
        }
    }

    /// Parses container metadata directly from an in-memory byte slice (`MP4`/`MOV`, `WebM`/`MKV`, `AVI`).
    pub fn parse_from_slice(data: &[u8]) -> Option<VideoTechnicalMetadata> {
        if data.len() < 12 {
            return None;
        }
        if data.starts_with(&[0x1A, 0x45, 0xDF, 0xA3]) {
            return parse_ebml_bytes(data);
        }
        if &data[0..4] == b"RIFF" && &data[8..12] == b"AVI " {
            return parse_avi_bytes(data);
        }
        parse_isobmff_slice(data)
    }

    fn extract_native_from_file(
        path: &Path,
        file_size: u64,
        _ext: &str,
    ) -> Option<VideoTechnicalMetadata> {
        let mut file = File::open(path).ok()?;
        let mut head = [0u8; 16];
        let n = file.read(&mut head).ok()?;
        if n < 12 {
            return None;
        }
        if head.starts_with(&[0x1A, 0x45, 0xDF, 0xA3]) {
            file.seek(SeekFrom::Start(0)).ok()?;
            let mut buf = Vec::new();
            let _ = (&mut file)
                .take(MAX_EBML_HEADER_SCAN_BYTES as u64)
                .read_to_end(&mut buf);
            return parse_ebml_bytes(&buf);
        }
        if &head[0..4] == b"RIFF" && &head[8..12] == b"AVI " {
            file.seek(SeekFrom::Start(0)).ok()?;
            let mut buf = Vec::new();
            let _ = (&mut file)
                .take(MAX_AVI_HEADER_SCAN_BYTES as u64)
                .read_to_end(&mut buf);
            return parse_avi_bytes(&buf);
        }
        file.seek(SeekFrom::Start(0)).ok()?;
        parse_isobmff_file(&mut file, file_size)
    }

    /// Runs local `ffprobe` (if installed) with `CREATE_NO_WINDOW` and a 4s timeout,
    /// returning parsed technical video metadata.
    fn probe_with_ffprobe(path: &Path) -> Option<VideoTechnicalMetadata> {
        let binary = find_ffprobe_binary()?;
        let mut cmd = Command::new(binary);
        cmd.args([
            "-v",
            "quiet",
            "-print_format",
            "json",
            "-show_format",
            "-show_streams",
            "--",
        ])
        .arg(path)
        .stdout(std::process::Stdio::piped())
        .stderr(std::process::Stdio::null());
        #[cfg(target_os = "windows")]
        {
            use std::os::windows::process::CommandExt;
            const CREATE_NO_WINDOW: u32 = 0x0800_0000;
            cmd.creation_flags(CREATE_NO_WINDOW);
        }

        let mut child = cmd.spawn().ok()?;
        let mut stdout_pipe = child.stdout.take()?;
        let reader_handle = std::thread::spawn(move || {
            const MAX_FFPROBE_STDOUT: usize = 512 * 1024;
            let mut buf = Vec::new();
            let mut chunk = [0u8; 4096];
            loop {
                match stdout_pipe.read(&mut chunk) {
                    Ok(0) | Err(_) => break,
                    Ok(n) => {
                        if buf.len() < MAX_FFPROBE_STDOUT {
                            let keep = (MAX_FFPROBE_STDOUT - buf.len()).min(n);
                            buf.extend_from_slice(&chunk[..keep]);
                        }
                    }
                }
            }
            buf
        });

        let deadline = Instant::now() + Duration::from_secs(4);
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
                    std::thread::sleep(Duration::from_millis(20));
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
        let root: Value = serde_json::from_slice(&stdout_bytes).ok()?;
        Self::parse_ffprobe_json(&root)
    }

    /// Parses `ffprobe -print_format json -show_format -show_streams` JSON into `VideoTechnicalMetadata`.
    pub fn parse_ffprobe_json(root: &Value) -> Option<VideoTechnicalMetadata> {
        let mut meta = VideoTechnicalMetadata::default();

        if let Some(fmt) = root.get("format").and_then(Value::as_object) {
            if let Some(name) = fmt.get("format_name").and_then(Value::as_str) {
                meta.container_format = normalize_ffprobe_container(name);
            }
            meta.duration_seconds = parse_json_f64(fmt.get("duration")).filter(|&d| d > 0.0);
            meta.file_size_bytes = parse_json_u64(fmt.get("size")).filter(|&s| s > 0);
            meta.overall_bitrate_bps = parse_json_u64(fmt.get("bit_rate")).filter(|&b| b > 0);
        }

        if let Some(streams) = root.get("streams").and_then(Value::as_array) {
            // Skip attached cover images (`disposition.attached_pic == 1`) when picking video track.
            let video_stream = streams.iter().find(|s| {
                s.get("codec_type").and_then(Value::as_str) == Some("video")
                    && s.get("disposition")
                        .and_then(|d| d.get("attached_pic"))
                        .and_then(Value::as_i64)
                        != Some(1)
            });
            if let Some(vs) = video_stream {
                let mut w = parse_json_u64(vs.get("width")).and_then(|v| u32::try_from(v).ok());
                let mut h = parse_json_u64(vs.get("height")).and_then(|v| u32::try_from(v).ok());
                if ffprobe_stream_is_rotated_90(vs) {
                    std::mem::swap(&mut w, &mut h);
                }
                meta.width = w;
                meta.height = h;
                if meta.duration_seconds.is_none() {
                    meta.duration_seconds = parse_json_f64(vs.get("duration")).filter(|&d| d > 0.0);
                }
                meta.video_codec = vs
                    .get("codec_name")
                    .and_then(Value::as_str)
                    .and_then(normalize_video_codec_name);
                let profile = vs
                    .get("profile")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty() && !s.eq_ignore_ascii_case("unknown"));
                let level = parse_json_i64(vs.get("level")).filter(|&l| l > 0);
                meta.video_profile =
                    format_ffprobe_profile(meta.video_codec.as_deref(), profile, level);
                meta.video_bitrate_bps = parse_json_u64(vs.get("bit_rate")).filter(|&b| b > 0);
                meta.frame_rate = vs
                    .get("avg_frame_rate")
                    .and_then(Value::as_str)
                    .and_then(parse_fraction_fps)
                    .or_else(|| {
                        vs.get("r_frame_rate")
                            .and_then(Value::as_str)
                            .and_then(parse_fraction_fps)
                    });
                meta.bit_depth = parse_json_u64(vs.get("bits_per_raw_sample"))
                    .and_then(|b| u8::try_from(b).ok())
                    .filter(|&b| b > 0)
                    .or_else(|| {
                        vs.get("pix_fmt")
                            .and_then(Value::as_str)
                            .and_then(infer_bit_depth_from_pix_fmt)
                    });
                meta.color_space = format_ffprobe_color_space(
                    vs.get("color_primaries").and_then(Value::as_str),
                    vs.get("color_transfer").and_then(Value::as_str),
                    vs.get("color_space").and_then(Value::as_str),
                );
            }

            let audio_stream = streams
                .iter()
                .find(|s| s.get("codec_type").and_then(Value::as_str) == Some("audio"));
            if let Some(as_) = audio_stream {
                meta.audio_codec = as_
                    .get("codec_name")
                    .and_then(Value::as_str)
                    .and_then(normalize_audio_codec_name);
                meta.audio_bitrate_bps = parse_json_u64(as_.get("bit_rate")).filter(|&b| b > 0);
                meta.audio_sample_rate =
                    parse_json_u64(as_.get("sample_rate")).and_then(|v| u32::try_from(v).ok());
                meta.audio_channels =
                    parse_json_u64(as_.get("channels")).and_then(|v| u8::try_from(v).ok());
            }
        }

        meta.sanitize();
        if meta.is_empty() {
            None
        } else {
            Some(meta)
        }
    }
}

// ============================================================================
// 1. ISO BMFF (MP4 / MOV / M4V) Pure-Rust Parser
// ============================================================================

fn read_be_u16(data: &[u8], off: usize) -> Option<u16> {
    let slice = data.get(off..off.checked_add(2)?)?;
    Some(u16::from_be_bytes([slice[0], slice[1]]))
}

fn read_be_u32(data: &[u8], off: usize) -> Option<u32> {
    let slice = data.get(off..off.checked_add(4)?)?;
    Some(u32::from_be_bytes([slice[0], slice[1], slice[2], slice[3]]))
}

fn read_be_i32(data: &[u8], off: usize) -> Option<i32> {
    read_be_u32(data, off).map(|v| v as i32)
}

fn read_be_u64(data: &[u8], off: usize) -> Option<u64> {
    let slice = data.get(off..off.checked_add(8)?)?;
    Some(u64::from_be_bytes([
        slice[0], slice[1], slice[2], slice[3], slice[4], slice[5], slice[6], slice[7],
    ]))
}

fn parse_box_header(data: &[u8], offset: usize) -> Option<([u8; 4], usize, usize)> {
    let size32 = read_be_u32(data, offset)? as u64;
    let fourcc: [u8; 4] = data.get(offset + 4..offset + 8)?.try_into().ok()?;
    let (header_len, total_size) = if size32 == 1 {
        let size64 = read_be_u64(data, offset + 8)?;
        if size64 < 16 {
            return None;
        }
        (16usize, usize::try_from(size64).ok()?)
    } else if size32 == 0 {
        (8usize, data.len().saturating_sub(offset))
    } else {
        if size32 < 8 {
            return None;
        }
        (8usize, size32 as usize)
    };
    let end = offset.checked_add(total_size)?;
    if end > data.len() || offset + header_len > end {
        return None;
    }
    Some((fourcc, offset + header_len, end))
}

fn parse_isobmff_file(file: &mut File, file_size: u64) -> Option<VideoTechnicalMetadata> {
    let mut offset: u64 = 0;
    let mut ftyp_brand: Option<[u8; 4]> = None;
    let mut moov_bytes: Option<Vec<u8>> = None;

    for _ in 0..MAX_TOP_LEVEL_BOXES {
        if offset + 8 > file_size {
            break;
        }
        if file.seek(SeekFrom::Start(offset)).is_err() {
            break;
        }
        let mut hdr = [0u8; 8];
        if file.read_exact(&mut hdr).is_err() {
            break;
        }
        let size32 = u32::from_be_bytes([hdr[0], hdr[1], hdr[2], hdr[3]]) as u64;
        let fourcc = [hdr[4], hdr[5], hdr[6], hdr[7]];
        let (header_len, box_size) = if size32 == 1 {
            let mut ext = [0u8; 8];
            if file.read_exact(&mut ext).is_err() {
                break;
            }
            let size64 = u64::from_be_bytes(ext);
            if size64 < 16 {
                break;
            }
            (16u64, size64)
        } else if size32 == 0 {
            (8u64, file_size.saturating_sub(offset))
        } else if size32 >= 8 {
            (8u64, size32)
        } else {
            break;
        };

        let Some(box_end) = offset.checked_add(box_size) else {
            break;
        };
        if box_end > file_size {
            break;
        }
        let payload_len = box_size.saturating_sub(header_len);

        if &fourcc == b"ftyp" && payload_len >= 4 && ftyp_brand.is_none() {
            let mut brand = [0u8; 4];
            if file.read_exact(&mut brand).is_ok() {
                ftyp_brand = Some(brand);
            }
        } else if &fourcc == b"moov" && moov_bytes.is_none() && payload_len <= MAX_MOOV_BYTES as u64
        {
            let mut buf = vec![0u8; payload_len as usize];
            if file.read_exact(&mut buf).is_ok() {
                moov_bytes = Some(buf);
            }
        }

        if ftyp_brand.is_some() && moov_bytes.is_some() {
            break;
        }
        offset = box_end;
    }

    build_isobmff_metadata(ftyp_brand, moov_bytes.as_deref(), Some(file_size))
}

fn parse_isobmff_slice(data: &[u8]) -> Option<VideoTechnicalMetadata> {
    let mut offset = 0usize;
    let mut ftyp_brand: Option<[u8; 4]> = None;
    let mut moov_slice: Option<&[u8]> = None;
    let mut saw_valid_box = false;

    for _ in 0..MAX_TOP_LEVEL_BOXES {
        let Some((fourcc, payload_start, box_end)) = parse_box_header(data, offset) else {
            break;
        };
        if !fourcc.iter().all(|b| b.is_ascii_graphic() || *b == b' ') {
            break;
        }
        saw_valid_box = true;
        if &fourcc == b"ftyp" && box_end - payload_start >= 4 && ftyp_brand.is_none() {
            ftyp_brand = data[payload_start..payload_start + 4].try_into().ok();
        } else if &fourcc == b"moov" && moov_slice.is_none() {
            moov_slice = Some(&data[payload_start..box_end]);
        }
        if ftyp_brand.is_some() && moov_slice.is_some() {
            break;
        }
        offset = box_end;
    }

    // Also support non-zero tail range chunks (e.g. non-faststart MP4 where Chromium fetches `moov` at EOF).
    if moov_slice.is_none() && !saw_valid_box {
        if let Some(found) = find_embedded_moov_slice(data) {
            moov_slice = Some(found);
        }
    }

    build_isobmff_metadata(ftyp_brand, moov_slice, None)
}

fn find_embedded_moov_slice(data: &[u8]) -> Option<&[u8]> {
    if data.len() < 16 {
        return None;
    }
    let mut pos = 4usize;
    while pos + 4 <= data.len() {
        if &data[pos..pos + 4] == b"moov" {
            let start = pos - 4;
            if let Some((fourcc, payload_start, box_end)) = parse_box_header(data, start) {
                if &fourcc == b"moov" && box_end - payload_start >= 16 {
                    // Confirm a valid child box (`mvhd` or `trak`) exists inside.
                    if let Some((child_cc, _, _)) = parse_box_header(data, payload_start) {
                        if matches!(&child_cc, b"mvhd" | b"trak" | b"iods" | b"udta" | b"meta") {
                            return Some(&data[payload_start..box_end]);
                        }
                    }
                }
            }
        }
        pos += 1;
    }
    None
}

fn build_isobmff_metadata(
    ftyp_brand: Option<[u8; 4]>,
    moov_payload: Option<&[u8]>,
    file_size_bytes: Option<u64>,
) -> Option<VideoTechnicalMetadata> {
    if ftyp_brand.is_none() && moov_payload.is_none() {
        return None;
    }

    let mut meta = VideoTechnicalMetadata {
        file_size_bytes,
        ..VideoTechnicalMetadata::default()
    };

    if let Some(brand) = ftyp_brand {
        let (container, mime) = match &brand {
            b"qt  " => ("MOV", "video/quicktime"),
            b"M4V " | b"M4VH" | b"M4VP" => ("M4V", "video/mp4"),
            _ => ("MP4", "video/mp4"),
        };
        meta.container_format = Some(container.to_string());
        meta.mime_type = Some(mime.to_string());
    }

    if let Some(moov) = moov_payload {
        if meta.container_format.is_none() {
            meta.container_format = Some("MP4".to_string());
        }
        if meta.mime_type.is_none() {
            meta.mime_type = Some("video/mp4".to_string());
        }
        parse_moov_payload(moov, &mut meta);
    }

    meta.sanitize();
    if meta.is_empty() {
        None
    } else {
        Some(meta)
    }
}

fn parse_moov_payload(moov: &[u8], meta: &mut VideoTechnicalMetadata) {
    let mut offset = 0usize;
    let mut movie_duration: Option<f64> = None;

    while offset + 8 <= moov.len() {
        let Some((fourcc, payload_start, box_end)) = parse_box_header(moov, offset) else {
            break;
        };
        let payload = &moov[payload_start..box_end];
        match &fourcc {
            b"mvhd" => {
                if let Some(dur) = parse_mvhd_duration(payload) {
                    movie_duration = Some(dur);
                    meta.duration_seconds = Some(dur);
                }
            }
            b"trak" => {
                parse_trak_payload(payload, movie_duration, meta, 0);
            }
            _ => {}
        }
        offset = box_end;
    }
}

fn parse_mvhd_duration(payload: &[u8]) -> Option<f64> {
    let version = *payload.first()?;
    let (timescale, duration) = if version == 1 {
        let ts = read_be_u32(payload, 20)? as f64;
        let dur = read_be_u64(payload, 24)? as f64;
        (ts, dur)
    } else {
        let ts = read_be_u32(payload, 12)? as f64;
        let dur = read_be_u32(payload, 16)? as f64;
        (ts, dur)
    };
    if timescale > 0.0 && duration > 0.0 {
        Some(duration / timescale)
    } else {
        None
    }
}

#[derive(Default)]
struct ParsedTkhd {
    display_width: Option<u32>,
    display_height: Option<u32>,
    rotated_90: bool,
}

fn parse_tkhd(payload: &[u8]) -> ParsedTkhd {
    let mut out = ParsedTkhd::default();
    let Some(&version) = payload.first() else {
        return out;
    };
    let (matrix_off, dims_off) = if version == 1 { (52, 88) } else { (40, 76) };
    if let (Some(a), Some(b), Some(c), Some(d)) = (
        read_be_i32(payload, matrix_off),
        read_be_i32(payload, matrix_off + 4),
        read_be_i32(payload, matrix_off + 12),
        read_be_i32(payload, matrix_off + 16),
    ) {
        if a == 0 && d == 0 && b != 0 && c != 0 {
            out.rotated_90 = true;
        }
    }
    if let (Some(w_fixed), Some(h_fixed)) = (
        read_be_u32(payload, dims_off),
        read_be_u32(payload, dims_off + 4),
    ) {
        let w = w_fixed >> 16;
        let h = h_fixed >> 16;
        if w > 0 && h > 0 {
            out.display_width = Some(w);
            out.display_height = Some(h);
        }
    }
    out
}

fn parse_mdhd(payload: &[u8]) -> (Option<u32>, Option<f64>) {
    let Some(&version) = payload.first() else {
        return (None, None);
    };
    let (ts, dur) = if version == 1 {
        (read_be_u32(payload, 20), read_be_u64(payload, 24))
    } else {
        (
            read_be_u32(payload, 12),
            read_be_u32(payload, 16).map(u64::from),
        )
    };
    match (ts, dur) {
        (Some(t), Some(d)) if t > 0 && d > 0 => (Some(t), Some(d as f64 / t as f64)),
        (Some(t), _) if t > 0 => (Some(t), None),
        _ => (None, None),
    }
}

#[derive(Default)]
struct ParsedTrackStbl {
    coded_width: Option<u32>,
    coded_height: Option<u32>,
    video_codec: Option<String>,
    video_profile: Option<String>,
    bit_depth: Option<u8>,
    color_space: Option<String>,
    btrt_avg_bitrate: Option<u64>,
    audio_codec: Option<String>,
    audio_sample_rate: Option<u32>,
    audio_channels: Option<u8>,
    esds_avg_bitrate: Option<u64>,
    stts_samples: u64,
    stts_delta: u64,
    stsz_total_bytes: u64,
}

fn parse_trak_payload(
    trak: &[u8],
    movie_duration: Option<f64>,
    meta: &mut VideoTechnicalMetadata,
    depth: usize,
) {
    if depth >= MAX_NESTED_DEPTH {
        return;
    }
    let mut tkhd = ParsedTkhd::default();
    let mut mdia_slice: Option<&[u8]> = None;

    let mut offset = 0usize;
    while offset + 8 <= trak.len() {
        let Some((fourcc, payload_start, box_end)) = parse_box_header(trak, offset) else {
            break;
        };
        let payload = &trak[payload_start..box_end];
        match &fourcc {
            b"tkhd" => tkhd = parse_tkhd(payload),
            b"mdia" => mdia_slice = Some(payload),
            _ => {}
        }
        offset = box_end;
    }

    let Some(mdia) = mdia_slice else {
        return;
    };

    let mut handler: Option<[u8; 4]> = None;
    let mut mdhd_timescale: Option<u32> = None;
    let mut track_duration: Option<f64> = None;
    let mut minf_slice: Option<&[u8]> = None;

    offset = 0;
    while offset + 8 <= mdia.len() {
        let Some((fourcc, payload_start, box_end)) = parse_box_header(mdia, offset) else {
            break;
        };
        let payload = &mdia[payload_start..box_end];
        match &fourcc {
            b"mdhd" => {
                let (ts, dur) = parse_mdhd(payload);
                mdhd_timescale = ts;
                track_duration = dur;
            }
            b"hdlr" => {
                if payload.len() >= 12 {
                    handler = payload[8..12].try_into().ok();
                }
            }
            b"minf" => minf_slice = Some(payload),
            _ => {}
        }
        offset = box_end;
    }

    let Some(handler_type) = handler else {
        return;
    };
    if &handler_type != b"vide" && &handler_type != b"soun" {
        return;
    }
    let Some(minf) = minf_slice else {
        return;
    };

    let mut stbl_slice: Option<&[u8]> = None;
    offset = 0;
    while offset + 8 <= minf.len() {
        let Some((fourcc, payload_start, box_end)) = parse_box_header(minf, offset) else {
            break;
        };
        if &fourcc == b"stbl" {
            stbl_slice = Some(&minf[payload_start..box_end]);
            break;
        }
        offset = box_end;
    }
    let Some(stbl) = stbl_slice else {
        return;
    };

    let is_video = &handler_type == b"vide";
    let parsed = parse_stbl_payload(stbl, is_video);
    let effective_dur = track_duration
        .filter(|&d| d > 0.0)
        .or_else(|| movie_duration.filter(|&d| d > 0.0));

    if meta.duration_seconds.is_none() {
        if let Some(d) = effective_dur {
            meta.duration_seconds = Some(d);
        }
    }

    if is_video {
        if meta.video_codec.is_none() {
            meta.video_codec = parsed.video_codec;
        }
        if meta.video_profile.is_none() {
            meta.video_profile = parsed.video_profile;
        }
        if meta.bit_depth.is_none() {
            meta.bit_depth = parsed.bit_depth;
        }
        if meta.color_space.is_none() {
            meta.color_space = parsed.color_space;
        }

        if meta.width.is_none() || meta.height.is_none() {
            let dims = match (parsed.coded_width, parsed.coded_height) {
                (Some(w), Some(h)) if w > 0 && h > 0 => Some((w, h)),
                _ => match (tkhd.display_width, tkhd.display_height) {
                    (Some(w), Some(h)) if w > 0 && h > 0 => Some((w, h)),
                    _ => None,
                },
            };
            if let Some((mut w, mut h)) = dims {
                if tkhd.rotated_90 {
                    std::mem::swap(&mut w, &mut h);
                }
                meta.width = Some(w);
                meta.height = Some(h);
            }
        }

        if meta.frame_rate.is_none() {
            if let Some(ts) = mdhd_timescale.filter(|&t| t > 0) {
                if parsed.stts_samples > 0 && parsed.stts_delta > 0 {
                    let fps =
                        (ts as f64) * (parsed.stts_samples as f64) / (parsed.stts_delta as f64);
                    if fps.is_finite() && fps > 0.5 && fps <= 1000.0 {
                        meta.frame_rate = Some((fps * 100.0).round() / 100.0);
                    }
                }
            }
        }

        if meta.video_bitrate_bps.is_none() {
            if parsed.stsz_total_bytes > 0 {
                if let Some(dur) = effective_dur.filter(|&d| d > 0.1) {
                    let bps = ((parsed.stsz_total_bytes as f64) * 8.0 / dur).round();
                    if bps.is_finite() && bps >= 1_000.0 {
                        meta.video_bitrate_bps = Some(bps as u64);
                    }
                }
            } else if let Some(avg) = parsed.btrt_avg_bitrate.filter(|&b| b >= 1_000) {
                meta.video_bitrate_bps = Some(avg);
            }
        }
    } else {
        if meta.audio_codec.is_none() {
            meta.audio_codec = parsed.audio_codec;
        }
        if meta.audio_sample_rate.is_none() {
            meta.audio_sample_rate = parsed.audio_sample_rate;
        }
        if meta.audio_channels.is_none() {
            meta.audio_channels = parsed.audio_channels;
        }
        if meta.audio_bitrate_bps.is_none() {
            if parsed.stsz_total_bytes > 0 {
                if let Some(dur) = effective_dur.filter(|&d| d > 0.1) {
                    let bps = ((parsed.stsz_total_bytes as f64) * 8.0 / dur).round();
                    if bps.is_finite() && bps >= 1_000.0 {
                        meta.audio_bitrate_bps = Some(bps as u64);
                    }
                }
            } else if let Some(avg) = parsed
                .esds_avg_bitrate
                .or(parsed.btrt_avg_bitrate)
                .filter(|&b| b >= 1_000)
            {
                meta.audio_bitrate_bps = Some(avg);
            }
        }
    }
}

fn parse_stbl_payload(stbl: &[u8], is_video: bool) -> ParsedTrackStbl {
    let mut out = ParsedTrackStbl::default();
    let mut offset = 0usize;
    while offset + 8 <= stbl.len() {
        let Some((fourcc, payload_start, box_end)) = parse_box_header(stbl, offset) else {
            break;
        };
        let payload = &stbl[payload_start..box_end];
        match &fourcc {
            b"stsd" => {
                parse_stsd(payload, is_video, &mut out);
            }
            b"stts" => {
                if let Some(entry_count) = read_be_u32(payload, 4) {
                    let count = (entry_count as usize).min(MAX_STTS_ENTRIES);
                    let mut cursor = 8usize;
                    for _ in 0..count {
                        let (Some(sc), Some(sd)) = (
                            read_be_u32(payload, cursor),
                            read_be_u32(payload, cursor + 4),
                        ) else {
                            break;
                        };
                        out.stts_samples = out.stts_samples.saturating_add(u64::from(sc));
                        out.stts_delta = out
                            .stts_delta
                            .saturating_add(u64::from(sc).saturating_mul(u64::from(sd)));
                        cursor += 8;
                    }
                }
            }
            b"stsz" => {
                if let (Some(sample_size), Some(sample_count)) =
                    (read_be_u32(payload, 4), read_be_u32(payload, 8))
                {
                    if sample_size > 0 {
                        out.stsz_total_bytes =
                            u64::from(sample_size).saturating_mul(u64::from(sample_count));
                    } else {
                        let count = (sample_count as usize).min(MAX_STSZ_ENTRIES);
                        let mut cursor = 12usize;
                        let mut sum = 0u64;
                        for _ in 0..count {
                            let Some(sz) = read_be_u32(payload, cursor) else {
                                break;
                            };
                            sum = sum.saturating_add(u64::from(sz));
                            cursor += 4;
                        }
                        out.stsz_total_bytes = sum;
                    }
                }
            }
            _ => {}
        }
        offset = box_end;
    }
    out
}

fn parse_stsd(payload: &[u8], is_video: bool, out: &mut ParsedTrackStbl) {
    let Some(entry_count) = read_be_u32(payload, 4) else {
        return;
    };
    if entry_count == 0 || payload.len() < 16 {
        return;
    }
    let Some((fourcc, entry_payload_start, entry_end)) = parse_box_header(payload, 8) else {
        return;
    };
    let entry = &payload[8..entry_end];
    let _ = entry_payload_start;

    if is_video {
        out.video_codec = mp4_video_fourcc_label(&fourcc);
        if let (Some(w), Some(h)) = (read_be_u16(entry, 32), read_be_u16(entry, 34)) {
            if w > 0 && h > 0 {
                out.coded_width = Some(u32::from(w));
                out.coded_height = Some(u32::from(h));
            }
        }
        if entry.len() > 86 {
            parse_visual_sample_children(&entry[86..], out);
        }
    } else {
        out.audio_codec = mp4_audio_fourcc_label(&fourcc);
        let version = read_be_u16(entry, 16).unwrap_or(0);
        if version == 2 && entry.len() >= 72 {
            if let Some(sr_bits) = read_be_u64(entry, 40) {
                let sr = f64::from_bits(sr_bits);
                if sr.is_finite() && sr > 1000.0 && sr < 1_000_000.0 {
                    out.audio_sample_rate = Some(sr.round() as u32);
                }
            }
            if let Some(ch) = read_be_u32(entry, 48).and_then(|c| u8::try_from(c).ok()) {
                if ch > 0 {
                    out.audio_channels = Some(ch);
                }
            }
            parse_audio_sample_children(&entry[72..], out);
        } else {
            if let Some(ch) = read_be_u16(entry, 24).and_then(|c| u8::try_from(c).ok()) {
                if ch > 0 {
                    out.audio_channels = Some(ch);
                }
            }
            if let Some(sr_fixed) = read_be_u32(entry, 32) {
                let sr = sr_fixed >> 16;
                if sr >= 8_000 {
                    out.audio_sample_rate = Some(sr);
                }
            }
            let child_off = if version == 1 { 52 } else { 36 };
            if entry.len() > child_off {
                parse_audio_sample_children(&entry[child_off..], out);
            }
        }
    }
}

fn parse_visual_sample_children(children: &[u8], out: &mut ParsedTrackStbl) {
    let mut offset = 0usize;
    while offset + 8 <= children.len() {
        let Some((fourcc, payload_start, box_end)) = parse_box_header(children, offset) else {
            break;
        };
        let payload = &children[payload_start..box_end];
        match &fourcc {
            b"avcC" => {
                if payload.len() >= 4 {
                    let profile_idc = payload[1];
                    let level_idc = payload[3];
                    let profile_name = match profile_idc {
                        66 => "Baseline",
                        77 => "Main",
                        88 => "Extended",
                        100 => "High",
                        110 => "High 10",
                        122 => "High 4:2:2",
                        244 => "High 4:4:4",
                        _ => "",
                    };
                    if !profile_name.is_empty() && level_idc > 0 {
                        out.video_profile = Some(format!(
                            "{profile_name}@L{}.{}",
                            level_idc / 10,
                            level_idc % 10
                        ));
                    } else if !profile_name.is_empty() {
                        out.video_profile = Some(profile_name.to_string());
                    }
                    out.bit_depth = Some(if profile_idc == 110 { 10 } else { 8 });
                }
            }
            b"hvcC" => {
                if payload.len() >= 18 {
                    let profile_idc = payload[1] & 0x1F;
                    let level_idc = payload[12];
                    let bit_depth = 8u8.saturating_add(payload[17] & 0x07);
                    let profile_name = match profile_idc {
                        1 => "Main",
                        2 => "Main 10",
                        3 => "Main Still",
                        4 => "Range Extensions",
                        _ => "",
                    };
                    if !profile_name.is_empty() && level_idc > 0 {
                        let major = level_idc / 30;
                        let minor = (level_idc % 30) / 3;
                        out.video_profile = Some(format!("{profile_name}@L{major}.{minor}"));
                    } else if !profile_name.is_empty() {
                        out.video_profile = Some(profile_name.to_string());
                    }
                    if matches!(bit_depth, 8 | 10 | 12) {
                        out.bit_depth = Some(bit_depth);
                    }
                }
            }
            b"av1C" => {
                if payload.len() >= 3 {
                    let seq_profile = (payload[1] >> 5) & 0x07;
                    let high_bd = (payload[2] & 0x40) != 0;
                    let twelve_bit = (payload[2] & 0x20) != 0;
                    let bd = if high_bd && twelve_bit {
                        12
                    } else if high_bd {
                        10
                    } else {
                        8
                    };
                    out.bit_depth = Some(bd);
                    out.video_profile = Some(match seq_profile {
                        0 => "Main".to_string(),
                        1 => "High".to_string(),
                        2 => "Professional".to_string(),
                        _ => format!("Profile {seq_profile}"),
                    });
                }
            }
            b"vpcC" => {
                if payload.len() >= 7 {
                    let bd = payload[6] >> 4;
                    if matches!(bd, 8 | 10 | 12) {
                        out.bit_depth = Some(bd);
                    }
                }
            }
            b"btrt" => {
                if let Some(avg) = read_be_u32(payload, 8).filter(|&b| b > 0) {
                    out.btrt_avg_bitrate = Some(u64::from(avg));
                }
            }
            b"colr"
                if payload.len() >= 10
                    && (&payload[0..4] == b"nclx" || &payload[0..4] == b"nclc") =>
            {
                let primaries = read_be_u16(payload, 4).unwrap_or(0);
                let transfer = read_be_u16(payload, 6).unwrap_or(0);
                out.color_space = format_nclx_color_space(primaries, transfer);
            }
            _ => {}
        }
        offset = box_end;
    }
}

fn parse_audio_sample_children(children: &[u8], out: &mut ParsedTrackStbl) {
    let mut offset = 0usize;
    while offset + 8 <= children.len() {
        let Some((fourcc, payload_start, box_end)) = parse_box_header(children, offset) else {
            break;
        };
        let payload = &children[payload_start..box_end];
        match &fourcc {
            b"esds" => {
                parse_esds(payload, out);
            }
            b"btrt" => {
                if let Some(avg) = read_be_u32(payload, 8).filter(|&b| b > 0) {
                    out.btrt_avg_bitrate = Some(u64::from(avg));
                }
            }
            b"dOps" if payload.len() >= 8 => {
                let ch = payload[1];
                if ch > 0 {
                    out.audio_channels = Some(ch);
                }
                let sr = read_be_u32(payload, 4).unwrap_or(48_000);
                out.audio_sample_rate = Some(if sr >= 8_000 { sr } else { 48_000 });
            }
            _ => {}
        }
        offset = box_end;
    }
}

fn read_mp4_descr_len(data: &[u8], pos: &mut usize) -> Option<usize> {
    let mut len = 0usize;
    for _ in 0..4 {
        let byte = *data.get(*pos)?;
        *pos += 1;
        len = (len << 7) | usize::from(byte & 0x7F);
        if (byte & 0x80) == 0 {
            return Some(len);
        }
    }
    Some(len)
}

fn parse_esds(payload: &[u8], out: &mut ParsedTrackStbl) {
    if payload.len() < 8 {
        return;
    }
    let mut pos = 4usize; // skip FullBox version/flags
    while pos < payload.len() {
        let tag = payload[pos];
        pos += 1;
        let Some(len) = read_mp4_descr_len(payload, &mut pos) else {
            break;
        };
        let end = pos.saturating_add(len).min(payload.len());
        match tag {
            0x03 => {
                // ES_Descriptor: 2-byte ES_ID + 1-byte flags
                if pos + 3 > end {
                    break;
                }
                let flags = payload[pos + 2];
                pos += 3;
                if (flags & 0x80) != 0 {
                    pos = pos.saturating_add(2);
                }
                if (flags & 0x40) != 0 {
                    if let Some(&url_len) = payload.get(pos) {
                        pos = pos.saturating_add(1 + usize::from(url_len));
                    }
                }
                if (flags & 0x20) != 0 {
                    pos = pos.saturating_add(2);
                }
                // Continue descending into child descriptors inside ES_Descriptor
                continue;
            }
            0x04 => {
                // DecoderConfigDescriptor: 13 fixed bytes before optional DecoderSpecificInfo (0x05)
                if pos + 13 <= end {
                    let obj_type = payload[pos];
                    if let Some(codec) = match obj_type {
                        0x40 | 0x66 | 0x67 | 0x68 => Some("AAC"),
                        0x69 | 0x6B => Some("MP3"),
                        0xA5 => Some("AC-3"),
                        0xA6 => Some("E-AC-3"),
                        0xAD => Some("Opus"),
                        0xDD => Some("Vorbis"),
                        _ => None,
                    } {
                        out.audio_codec = Some(codec.to_string());
                    }
                    if let Some(avg_bps) = read_be_u32(payload, pos + 9).filter(|&b| b > 0) {
                        out.esds_avg_bitrate = Some(u64::from(avg_bps));
                    }
                    pos += 13;
                    continue;
                }
            }
            0x05 => {
                // AAC AudioSpecificConfig (2 bytes): 5 bits objectType, 4 bits freqIndex, 4 bits channels
                if pos + 2 <= end && out.audio_codec.as_deref() == Some("AAC") {
                    let b0 = payload[pos];
                    let b1 = payload[pos + 1];
                    let freq_idx = ((b0 & 0x07) << 1) | ((b1 & 0x80) >> 7);
                    let ch_cfg = (b1 >> 3) & 0x0F;
                    const AAC_RATES: [u32; 13] = [
                        96_000, 88_200, 64_000, 48_000, 44_100, 32_000, 24_000, 22_050, 16_000,
                        12_000, 11_025, 8_000, 7_350,
                    ];
                    if let Some(&rate) = AAC_RATES.get(usize::from(freq_idx)) {
                        out.audio_sample_rate = Some(rate);
                    }
                    let channels = match ch_cfg {
                        1..=6 => ch_cfg,
                        7 => 8,
                        _ => 0,
                    };
                    if channels > 0 {
                        out.audio_channels = Some(channels);
                    }
                }
            }
            _ => {}
        }
        pos = end;
    }
}

fn mp4_video_fourcc_label(fourcc: &[u8; 4]) -> Option<String> {
    let label = match fourcc {
        b"avc1" | b"avc2" | b"avc3" | b"avc4" => "H.264",
        b"hvc1" | b"hev1" => "HEVC",
        b"dvh1" | b"dvhe" => "Dolby Vision (HEVC)",
        b"av01" => "AV1",
        b"vp09" => "VP9",
        b"vp08" => "VP8",
        b"mp4v" => "MPEG-4",
        b"apch" | b"apcn" | b"apcs" | b"apco" | b"ap4h" | b"ap4x" => "Apple ProRes",
        b"mjpa" | b"mjpb" | b"jpeg" => "Motion JPEG",
        _ => return None,
    };
    Some(label.to_string())
}

fn mp4_audio_fourcc_label(fourcc: &[u8; 4]) -> Option<String> {
    let label = match fourcc {
        b"mp4a" => "AAC",
        b"Opus" => "Opus",
        b"fLaC" => "FLAC",
        b"ac-3" => "AC-3",
        b"ec-3" => "E-AC-3",
        b"alac" => "ALAC",
        b".mp3" => "MP3",
        b"lpcm" | b"sowt" | b"twos" | b"in24" | b"in32" | b"fl32" | b"fl64" => "PCM",
        _ => return None,
    };
    Some(label.to_string())
}

fn format_nclx_color_space(primaries: u16, transfer: u16) -> Option<String> {
    if transfer == 16 {
        return Some("HDR10 (BT.2020)".to_string());
    }
    if transfer == 18 {
        return Some("HLG (BT.2020)".to_string());
    }
    match primaries {
        9 => Some("BT.2020".to_string()),
        12 | 11 => Some("Display P3".to_string()),
        1 => Some("BT.709".to_string()),
        5 | 6 => Some("BT.601".to_string()),
        _ => None,
    }
}

// ============================================================================
// 2. EBML (WebM / MKV) Pure-Rust Header Parser
// ============================================================================

fn read_ebml_id(data: &[u8], pos: &mut usize) -> Option<u32> {
    let first = *data.get(*pos)?;
    if first == 0 {
        return None;
    }
    let width = first.leading_zeros() as usize + 1;
    if width > 4 || *pos + width > data.len() {
        return None;
    }
    let mut id = 0u32;
    for i in 0..width {
        id = (id << 8) | u32::from(data[*pos + i]);
    }
    *pos += width;
    Some(id)
}

fn read_ebml_size(data: &[u8], pos: &mut usize) -> Option<(u64, bool)> {
    let first = *data.get(*pos)?;
    if first == 0 {
        return None;
    }
    let width = first.leading_zeros() as usize + 1;
    if width > 8 || *pos + width > data.len() {
        return None;
    }
    let mask = 0xFFu8 >> width;
    let mut val = u64::from(first & mask);
    let mut all_ones = (first & mask) == mask;
    for i in 1..width {
        let b = data[*pos + i];
        val = (val << 8) | u64::from(b);
        if b != 0xFF {
            all_ones = false;
        }
    }
    *pos += width;
    Some((val, all_ones))
}

fn read_ebml_uint(slice: &[u8]) -> Option<u64> {
    if slice.is_empty() || slice.len() > 8 {
        return None;
    }
    let mut val = 0u64;
    for &b in slice {
        val = (val << 8) | u64::from(b);
    }
    Some(val)
}

fn read_ebml_float(slice: &[u8]) -> Option<f64> {
    match slice.len() {
        4 => Some(f64::from(f32::from_be_bytes(slice.try_into().ok()?))),
        8 => Some(f64::from_be_bytes(slice.try_into().ok()?)),
        _ => None,
    }
}

fn parse_ebml_bytes(data: &[u8]) -> Option<VideoTechnicalMetadata> {
    let mut meta = VideoTechnicalMetadata::default();
    let mut pos = 0usize;
    let mut timestamp_scale: u64 = 1_000_000;
    let mut raw_duration: Option<f64> = None;

    for _ in 0..64 {
        if pos >= data.len() {
            break;
        }
        let Some(id) = read_ebml_id(data, &mut pos) else {
            break;
        };
        let Some((size, is_unknown)) = read_ebml_size(data, &mut pos) else {
            break;
        };
        let end = if is_unknown {
            data.len()
        } else {
            pos.saturating_add(usize::try_from(size).unwrap_or(data.len()))
                .min(data.len())
        };
        let payload = &data[pos..end];
        match id {
            0x1A45_DFA3 => {
                // EBML Header -> DocType (0x4282)
                let mut p = 0usize;
                while p < payload.len() {
                    let Some(cid) = read_ebml_id(payload, &mut p) else {
                        break;
                    };
                    let Some((csz, _)) = read_ebml_size(payload, &mut p) else {
                        break;
                    };
                    let cend = p
                        .saturating_add(usize::try_from(csz).unwrap_or(payload.len()))
                        .min(payload.len());
                    if cid == 0x4282 {
                        let doctype = String::from_utf8_lossy(&payload[p..cend])
                            .trim_matches('\0')
                            .trim()
                            .to_ascii_lowercase();
                        if doctype == "webm" {
                            meta.container_format = Some("WebM".to_string());
                            meta.mime_type = Some("video/webm".to_string());
                        } else if doctype.contains("matroska") {
                            meta.container_format = Some("MKV".to_string());
                            meta.mime_type = Some("video/x-matroska".to_string());
                        }
                    }
                    p = cend;
                }
            }
            0x1853_8067 => {
                // Segment: scan Info (0x1549A966) and Tracks (0x1654AE6B); stop at Cluster (0x1F43B675)
                let mut sp = 0usize;
                for _ in 0..128 {
                    if sp >= payload.len() {
                        break;
                    }
                    let Some(sid) = read_ebml_id(payload, &mut sp) else {
                        break;
                    };
                    let Some((ssz, s_unk)) = read_ebml_size(payload, &mut sp) else {
                        break;
                    };
                    if sid == 0x1F43_B675 {
                        break;
                    }
                    let send = if s_unk {
                        payload.len()
                    } else {
                        sp.saturating_add(usize::try_from(ssz).unwrap_or(payload.len()))
                            .min(payload.len())
                    };
                    let child = &payload[sp..send];
                    if sid == 0x1549_A966 {
                        parse_ebml_info(child, &mut timestamp_scale, &mut raw_duration);
                    } else if sid == 0x1654_AE6B {
                        parse_ebml_tracks(child, &mut meta);
                    }
                    sp = send;
                }
            }
            _ => {}
        }
        pos = end;
    }

    if let Some(d) = raw_duration {
        let secs = d * (timestamp_scale as f64) / 1_000_000_000.0;
        if secs.is_finite() && secs > 0.0 {
            meta.duration_seconds = Some(secs);
        }
    }
    meta.sanitize();
    if meta.is_empty() {
        None
    } else {
        Some(meta)
    }
}

fn parse_ebml_info(info: &[u8], timestamp_scale: &mut u64, raw_duration: &mut Option<f64>) {
    let mut p = 0usize;
    while p < info.len() {
        let Some(id) = read_ebml_id(info, &mut p) else {
            break;
        };
        let Some((sz, _)) = read_ebml_size(info, &mut p) else {
            break;
        };
        let end = p
            .saturating_add(usize::try_from(sz).unwrap_or(info.len()))
            .min(info.len());
        let val = &info[p..end];
        if id == 0x002A_D7B1 {
            if let Some(ts) = read_ebml_uint(val).filter(|&v| v > 0) {
                *timestamp_scale = ts;
            }
        } else if id == 0x4489 {
            *raw_duration = read_ebml_float(val).filter(|&d| d.is_finite() && d > 0.0);
        }
        p = end;
    }
}

fn parse_ebml_tracks(tracks: &[u8], meta: &mut VideoTechnicalMetadata) {
    let mut p = 0usize;
    while p < tracks.len() {
        let Some(id) = read_ebml_id(tracks, &mut p) else {
            break;
        };
        let Some((sz, _)) = read_ebml_size(tracks, &mut p) else {
            break;
        };
        let end = p
            .saturating_add(usize::try_from(sz).unwrap_or(tracks.len()))
            .min(tracks.len());
        if id == 0xAE {
            parse_ebml_track_entry(&tracks[p..end], meta);
        }
        p = end;
    }
}

fn parse_ebml_track_entry(entry: &[u8], meta: &mut VideoTechnicalMetadata) {
    let mut track_type: u64 = 0;
    let mut codec_id: Option<String> = None;
    let mut default_duration_ns: Option<u64> = None;
    let mut width: Option<u32> = None;
    let mut height: Option<u32> = None;
    let mut bit_depth: Option<u8> = None;
    let mut color_space: Option<String> = None;
    let mut sample_rate: Option<u32> = None;
    let mut channels: Option<u8> = None;

    let mut p = 0usize;
    while p < entry.len() {
        let Some(id) = read_ebml_id(entry, &mut p) else {
            break;
        };
        let Some((sz, _)) = read_ebml_size(entry, &mut p) else {
            break;
        };
        let end = p
            .saturating_add(usize::try_from(sz).unwrap_or(entry.len()))
            .min(entry.len());
        let val = &entry[p..end];
        match id {
            0x83 => track_type = read_ebml_uint(val).unwrap_or(0),
            0x86 => {
                codec_id = Some(
                    String::from_utf8_lossy(val)
                        .trim_matches('\0')
                        .trim()
                        .to_string(),
                );
            }
            0x0023_E383 => default_duration_ns = read_ebml_uint(val).filter(|&v| v > 0),
            0xE0 => {
                // Video sub-elements
                let mut vp = 0usize;
                while vp < val.len() {
                    let Some(vid) = read_ebml_id(val, &mut vp) else {
                        break;
                    };
                    let Some((vsz, _)) = read_ebml_size(val, &mut vp) else {
                        break;
                    };
                    let vend = vp
                        .saturating_add(usize::try_from(vsz).unwrap_or(val.len()))
                        .min(val.len());
                    let vdata = &val[vp..vend];
                    match vid {
                        0xB0 => {
                            width = read_ebml_uint(vdata).and_then(|v| u32::try_from(v).ok());
                        }
                        0xBA => {
                            height = read_ebml_uint(vdata).and_then(|v| u32::try_from(v).ok());
                        }
                        0x55B0 => {
                            let mut cp = 0usize;
                            let mut primaries = 0u16;
                            let mut transfer = 0u16;
                            while cp < vdata.len() {
                                let Some(cid) = read_ebml_id(vdata, &mut cp) else {
                                    break;
                                };
                                let Some((csz, _)) = read_ebml_size(vdata, &mut cp) else {
                                    break;
                                };
                                let cend = cp
                                    .saturating_add(usize::try_from(csz).unwrap_or(vdata.len()))
                                    .min(vdata.len());
                                let cval = &vdata[cp..cend];
                                match cid {
                                    0x55B2 => {
                                        bit_depth =
                                            read_ebml_uint(cval).and_then(|b| u8::try_from(b).ok());
                                    }
                                    0x55BB => {
                                        primaries = read_ebml_uint(cval).unwrap_or(0) as u16;
                                    }
                                    0x55BA => {
                                        transfer = read_ebml_uint(cval).unwrap_or(0) as u16;
                                    }
                                    _ => {}
                                }
                                cp = cend;
                            }
                            color_space = format_nclx_color_space(primaries, transfer);
                        }
                        _ => {}
                    }
                    vp = vend;
                }
            }
            0xE1 => {
                // Audio sub-elements
                let mut ap = 0usize;
                while ap < val.len() {
                    let Some(aid) = read_ebml_id(val, &mut ap) else {
                        break;
                    };
                    let Some((asz, _)) = read_ebml_size(val, &mut ap) else {
                        break;
                    };
                    let aend = ap
                        .saturating_add(usize::try_from(asz).unwrap_or(val.len()))
                        .min(val.len());
                    let adata = &val[ap..aend];
                    match aid {
                        0xB5 => {
                            if let Some(sr) = read_ebml_float(adata) {
                                if sr.is_finite() && sr >= 8_000.0 {
                                    sample_rate = Some(sr.round() as u32);
                                }
                            }
                        }
                        0x9F => {
                            channels = read_ebml_uint(adata).and_then(|v| u8::try_from(v).ok());
                        }
                        _ => {}
                    }
                    ap = aend;
                }
            }
            _ => {}
        }
        p = end;
    }

    if track_type == 1 {
        if meta.width.is_none() || meta.height.is_none() {
            if let (Some(w), Some(h)) = (width, height) {
                if w > 0 && h > 0 {
                    meta.width = Some(w);
                    meta.height = Some(h);
                }
            }
        }
        if meta.video_codec.is_none() {
            meta.video_codec = codec_id.as_deref().and_then(ebml_video_codec_label);
        }
        if meta.frame_rate.is_none() {
            if let Some(ns) = default_duration_ns {
                let fps = 1_000_000_000.0 / (ns as f64);
                if fps.is_finite() && fps > 0.5 && fps <= 1000.0 {
                    meta.frame_rate = Some((fps * 100.0).round() / 100.0);
                }
            }
        }
        if meta.bit_depth.is_none() {
            meta.bit_depth = bit_depth;
        }
        if meta.color_space.is_none() {
            meta.color_space = color_space;
        }
    } else if track_type == 2 {
        if meta.audio_codec.is_none() {
            meta.audio_codec = codec_id.as_deref().and_then(ebml_audio_codec_label);
        }
        if meta.audio_sample_rate.is_none() {
            meta.audio_sample_rate = sample_rate;
        }
        if meta.audio_channels.is_none() {
            meta.audio_channels = channels;
        }
    }
}

fn ebml_video_codec_label(raw: &str) -> Option<String> {
    let upper = raw.trim().to_ascii_uppercase();
    let label = if upper.contains("VP9") {
        "VP9"
    } else if upper.contains("VP8") {
        "VP8"
    } else if upper.contains("AV1") {
        "AV1"
    } else if upper.contains("ISO/AVC") || upper.contains("H264") {
        "H.264"
    } else if upper.contains("ISO/HEVC") || upper.contains("H265") {
        "HEVC"
    } else if upper.contains("PRORES") {
        "Apple ProRes"
    } else if upper.contains("MPEG4") {
        "MPEG-4"
    } else {
        return None;
    };
    Some(label.to_string())
}

fn ebml_audio_codec_label(raw: &str) -> Option<String> {
    let upper = raw.trim().to_ascii_uppercase();
    let label = if upper.contains("OPUS") {
        "Opus"
    } else if upper.contains("VORBIS") {
        "Vorbis"
    } else if upper.contains("AAC") {
        "AAC"
    } else if upper.contains("FLAC") {
        "FLAC"
    } else if upper.contains("MPEG/L3") {
        "MP3"
    } else if upper.contains("EAC3") {
        "E-AC-3"
    } else if upper.contains("AC3") {
        "AC-3"
    } else if upper.contains("PCM") {
        "PCM"
    } else {
        return None;
    };
    Some(label.to_string())
}

// ============================================================================
// 3. RIFF (AVI) Pure-Rust Header Parser
// ============================================================================

fn read_le_u16(data: &[u8], off: usize) -> Option<u16> {
    let slice = data.get(off..off.checked_add(2)?)?;
    Some(u16::from_le_bytes([slice[0], slice[1]]))
}

fn read_le_u32(data: &[u8], off: usize) -> Option<u32> {
    let slice = data.get(off..off.checked_add(4)?)?;
    Some(u32::from_le_bytes([slice[0], slice[1], slice[2], slice[3]]))
}

fn parse_avi_bytes(data: &[u8]) -> Option<VideoTechnicalMetadata> {
    if data.len() < 12 || &data[0..4] != b"RIFF" || &data[8..12] != b"AVI " {
        return None;
    }
    let mut meta = VideoTechnicalMetadata {
        container_format: Some("AVI".to_string()),
        mime_type: Some("video/x-msvideo".to_string()),
        ..VideoTechnicalMetadata::default()
    };
    parse_avi_chunks(&data[12..], &mut meta, 0);
    meta.sanitize();
    if meta.is_empty() {
        None
    } else {
        Some(meta)
    }
}

fn parse_avi_chunks(slice: &[u8], meta: &mut VideoTechnicalMetadata, depth: usize) {
    if depth >= MAX_NESTED_DEPTH {
        return;
    }
    let mut pos = 0usize;
    let mut last_stream_type: Option<[u8; 4]> = None;

    while pos + 8 <= slice.len() {
        let fourcc = &slice[pos..pos + 4];
        let Some(size) = read_le_u32(slice, pos + 4) else {
            break;
        };
        let payload_start = pos + 8;
        let payload_end = payload_start.saturating_add(size as usize).min(slice.len());
        let payload = &slice[payload_start..payload_end];

        if fourcc == b"LIST" && payload.len() >= 4 {
            let list_type = &payload[0..4];
            if list_type == b"hdrl" || list_type == b"strl" {
                parse_avi_chunks(&payload[4..], meta, depth + 1);
            }
        } else if fourcc == b"avih" && payload.len() >= 40 {
            let us_per_frame = read_le_u32(payload, 0).unwrap_or(0);
            let total_frames = read_le_u32(payload, 16).unwrap_or(0);
            let width = read_le_u32(payload, 32).unwrap_or(0);
            let height = read_le_u32(payload, 36).unwrap_or(0);
            if width > 0 && height > 0 {
                meta.width = Some(width);
                meta.height = Some(height);
            }
            if us_per_frame > 0 {
                let fps = 1_000_000.0 / (us_per_frame as f64);
                if fps.is_finite() && fps > 0.5 && fps <= 1000.0 {
                    meta.frame_rate = Some((fps * 100.0).round() / 100.0);
                }
                if total_frames > 0 {
                    meta.duration_seconds =
                        Some((total_frames as f64) * (us_per_frame as f64) / 1_000_000.0);
                }
            }
        } else if fourcc == b"strh" && payload.len() >= 36 {
            let fcc_type: [u8; 4] = payload[0..4].try_into().unwrap_or([0; 4]);
            let fcc_handler: [u8; 4] = payload[4..8].try_into().unwrap_or([0; 4]);
            last_stream_type = Some(fcc_type);
            if &fcc_type == b"vids" {
                if meta.video_codec.is_none() {
                    let h_str = String::from_utf8_lossy(&fcc_handler).to_ascii_uppercase();
                    meta.video_codec = normalize_video_codec_name(&h_str);
                }
                let scale = read_le_u32(payload, 20).unwrap_or(0);
                let rate = read_le_u32(payload, 24).unwrap_or(0);
                if scale > 0 && rate > 0 {
                    let fps = (rate as f64) / (scale as f64);
                    if fps.is_finite() && fps > 0.5 && fps <= 1000.0 {
                        meta.frame_rate = Some((fps * 100.0).round() / 100.0);
                    }
                }
            }
        } else if fourcc == b"strf" && last_stream_type == Some(*b"auds") && payload.len() >= 16 {
            let tag = read_le_u16(payload, 0).unwrap_or(0);
            let ch = read_le_u16(payload, 2).unwrap_or(0);
            let sr = read_le_u32(payload, 4).unwrap_or(0);
            let avg_bytes_per_sec = read_le_u32(payload, 8).unwrap_or(0);
            if meta.audio_codec.is_none() {
                meta.audio_codec = match tag {
                    0x0001 | 0x0003 => Some("PCM".to_string()),
                    0x0055 => Some("MP3".to_string()),
                    0x00FF | 0x1600 | 0x706D => Some("AAC".to_string()),
                    0x2000 => Some("AC-3".to_string()),
                    _ => None,
                };
            }
            if meta.audio_channels.is_none() && ch > 0 && ch <= 16 {
                meta.audio_channels = Some(ch as u8);
            }
            if meta.audio_sample_rate.is_none() && sr >= 8_000 {
                meta.audio_sample_rate = Some(sr);
            }
            if meta.audio_bitrate_bps.is_none() && avg_bytes_per_sec > 0 {
                meta.audio_bitrate_bps = Some(u64::from(avg_bytes_per_sec) * 8);
            }
        }

        // RIFF chunks are 2-byte aligned
        let padded = payload_end.saturating_add(size as usize & 1);
        if padded <= pos {
            break;
        }
        pos = padded;
    }
}

// ============================================================================
// 4. Shared Normalization & FFprobe Helpers
// ============================================================================

fn container_label_from_ext(ext: &str) -> Option<String> {
    let label = match ext {
        "mp4" => "MP4",
        "m4v" => "M4V",
        "mov" => "MOV",
        "webm" => "WebM",
        "mkv" => "MKV",
        "avi" => "AVI",
        "flv" => "FLV",
        "m3u8" => "HLS",
        "ts" | "m2ts" => "MPEG-TS",
        _ => return None,
    };
    Some(label.to_string())
}

fn container_label_from_mime(mime: &str) -> Option<String> {
    let lower = mime.trim().to_ascii_lowercase();
    let label = if lower.contains("mp4") {
        "MP4"
    } else if lower.contains("quicktime") {
        "MOV"
    } else if lower.contains("webm") {
        "WebM"
    } else if lower.contains("matroska") {
        "MKV"
    } else if lower.contains("msvideo") {
        "AVI"
    } else if lower.contains("mpegurl") {
        "HLS"
    } else if lower.contains("x-flv") {
        "FLV"
    } else {
        return None;
    };
    Some(label.to_string())
}

fn mime_from_ext(ext: &str) -> Option<String> {
    let m = match ext {
        "mp4" | "m4v" => "video/mp4",
        "mov" => "video/quicktime",
        "webm" => "video/webm",
        "mkv" => "video/x-matroska",
        "avi" => "video/x-msvideo",
        "m3u8" => "application/vnd.apple.mpegurl",
        _ => return None,
    };
    Some(m.to_string())
}

fn normalize_ffprobe_container(raw: &str) -> Option<String> {
    let lower = raw.trim().to_ascii_lowercase();
    if lower.is_empty() {
        return None;
    }
    let label = if lower.contains("matroska") && lower.contains("webm") {
        // Let file extension disambiguate MKV vs WebM if already known, else Matroska/WebM.
        return None;
    } else if lower.contains("webm") {
        "WebM"
    } else if lower.contains("matroska") {
        "MKV"
    } else if lower.contains("mov") && lower.contains("mp4") {
        // `mov,mp4,m4a,3gp,3g2,mj2`: let ftyp/ext distinguish MOV vs MP4.
        return None;
    } else if lower.contains("mp4") {
        "MP4"
    } else if lower.contains("mov") {
        "MOV"
    } else if lower.contains("avi") {
        "AVI"
    } else if lower.contains("flv") {
        "FLV"
    } else if lower.contains("hls") || lower.contains("applehttp") {
        "HLS"
    } else if lower.contains("mpegts") {
        "MPEG-TS"
    } else {
        return Some(raw.split(',').next().unwrap_or(raw).to_ascii_uppercase());
    };
    Some(label.to_string())
}

pub(crate) fn normalize_video_codec_name(raw: &str) -> Option<String> {
    let lower = raw.trim().to_ascii_lowercase();
    if lower.is_empty() || lower == "none" || lower == "unknown" {
        return None;
    }
    let label =
        if lower.starts_with("avc") || lower == "h264" || lower == "x264" || lower == "h.264" {
            "H.264"
        } else if lower.starts_with("hev")
            || lower.starts_with("hvc")
            || lower == "hevc"
            || lower == "h265"
            || lower == "x265"
            || lower == "h.265"
        {
            "HEVC"
        } else if lower.starts_with("av01") || lower == "av1" {
            "AV1"
        } else if lower.starts_with("vp09") || lower == "vp9" {
            "VP9"
        } else if lower.starts_with("vp08") || lower == "vp8" {
            "VP8"
        } else if lower == "prores" {
            "Apple ProRes"
        } else if lower == "mpeg4" || lower == "xvid" || lower == "divx" {
            "MPEG-4"
        } else if lower == "mjpeg" || lower == "mjpg" {
            "Motion JPEG"
        } else {
            return Some(raw.split('.').next().unwrap_or(raw).to_ascii_uppercase());
        };
    Some(label.to_string())
}

pub(crate) fn normalize_audio_codec_name(raw: &str) -> Option<String> {
    let lower = raw.trim().to_ascii_lowercase();
    if lower.is_empty() || lower == "none" || lower == "unknown" {
        return None;
    }
    let label = if lower.starts_with("mp4a") || lower == "aac" {
        "AAC"
    } else if lower.starts_with("opus") {
        "Opus"
    } else if lower == "mp3" || lower == "mpeg3" {
        "MP3"
    } else if lower == "flac" {
        "FLAC"
    } else if lower == "vorbis" {
        "Vorbis"
    } else if lower == "alac" {
        "ALAC"
    } else if lower == "ac3" || lower == "ac-3" {
        "AC-3"
    } else if lower == "eac3" || lower == "ec-3" {
        "E-AC-3"
    } else if lower.starts_with("pcm_") || lower == "pcm" {
        "PCM"
    } else {
        return Some(raw.split('.').next().unwrap_or(raw).to_ascii_uppercase());
    };
    Some(label.to_string())
}

fn format_ffprobe_profile(
    codec: Option<&str>,
    profile: Option<&str>,
    level: Option<i64>,
) -> Option<String> {
    let p = profile?;
    if let Some(lvl) = level {
        if codec == Some("H.264") && (10..=62).contains(&lvl) {
            return Some(format!("{p}@L{}.{}", lvl / 10, lvl % 10));
        }
        if codec == Some("HEVC") && (30..=186).contains(&lvl) {
            return Some(format!("{p}@L{}.{}", lvl / 30, (lvl % 30) / 3));
        }
    }
    Some(p.to_string())
}

fn parse_fraction_fps(raw: &str) -> Option<f64> {
    let trimmed = raw.trim();
    if trimmed.is_empty() || trimmed == "0/0" {
        return None;
    }
    let fps = if let Some((num_s, den_s)) = trimmed.split_once('/') {
        let num = num_s.trim().parse::<f64>().ok()?;
        let den = den_s.trim().parse::<f64>().ok()?;
        if den <= 0.0 {
            return None;
        }
        num / den
    } else {
        trimmed.parse::<f64>().ok()?
    };
    if fps.is_finite() && fps > 0.5 && fps <= 1000.0 {
        Some((fps * 100.0).round() / 100.0)
    } else {
        None
    }
}

fn infer_bit_depth_from_pix_fmt(pix_fmt: &str) -> Option<u8> {
    let lower = pix_fmt.to_ascii_lowercase();
    if lower.contains("12le") || lower.contains("12be") || lower.contains("p012") {
        Some(12)
    } else if lower.contains("10le") || lower.contains("10be") || lower.contains("p010") {
        Some(10)
    } else if lower.starts_with("yuv") || lower.starts_with("nv12") || lower.starts_with("rgb") {
        Some(8)
    } else {
        None
    }
}

fn format_ffprobe_color_space(
    primaries: Option<&str>,
    transfer: Option<&str>,
    space: Option<&str>,
) -> Option<String> {
    let t = transfer.unwrap_or("").to_ascii_lowercase();
    let p = primaries.unwrap_or("").to_ascii_lowercase();
    let s = space.unwrap_or("").to_ascii_lowercase();
    if t.contains("smpte2084") {
        return Some("HDR10 (BT.2020)".to_string());
    }
    if t.contains("arib-std-b67") {
        return Some("HLG (BT.2020)".to_string());
    }
    if p.contains("bt2020") || s.contains("bt2020") {
        return Some("BT.2020".to_string());
    }
    if p.contains("smpte432") {
        return Some("Display P3".to_string());
    }
    if p.contains("bt709") || s.contains("bt709") {
        return Some("BT.709".to_string());
    }
    if p.contains("smpte170m") || p.contains("bt470") || s.contains("smpte170m") {
        return Some("BT.601".to_string());
    }
    None
}

fn ffprobe_stream_is_rotated_90(vs: &Value) -> bool {
    if let Some(side_data) = vs.get("side_data_list").and_then(Value::as_array) {
        for item in side_data {
            if let Some(rot) = parse_json_i64(item.get("rotation")) {
                let norm = rot.rem_euclid(360);
                if norm == 90 || norm == 270 {
                    return true;
                }
            }
        }
    }
    if let Some(rot) = vs.get("tags").and_then(|t| parse_json_i64(t.get("rotate"))) {
        let norm = rot.rem_euclid(360);
        if norm == 90 || norm == 270 {
            return true;
        }
    }
    false
}

fn parse_json_u64(v: Option<&Value>) -> Option<u64> {
    match v? {
        Value::Number(n) => n
            .as_u64()
            .or_else(|| n.as_i64().and_then(|i| u64::try_from(i).ok())),
        Value::String(s) => s.trim().parse::<u64>().ok(),
        _ => None,
    }
}

fn parse_json_i64(v: Option<&Value>) -> Option<i64> {
    match v? {
        Value::Number(n) => n.as_i64(),
        Value::String(s) => s.trim().parse::<i64>().ok(),
        _ => None,
    }
}

fn parse_json_f64(v: Option<&Value>) -> Option<f64> {
    match v? {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => s.trim().parse::<f64>().ok(),
        _ => None,
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::json;

    fn make_box(fourcc: &[u8; 4], payload: &[u8]) -> Vec<u8> {
        let len = (8 + payload.len()) as u32;
        let mut out = Vec::with_capacity(len as usize);
        out.extend_from_slice(&len.to_be_bytes());
        out.extend_from_slice(fourcc);
        out.extend_from_slice(payload);
        out
    }

    fn build_synthetic_mp4(rotated_90: bool, trailing_moov: bool) -> Vec<u8> {
        let ftyp = make_box(b"ftyp", b"isom\x00\x00\x02\x00isomiso2avc1mp41");

        // mvhd v0: timescale=1000, duration=10000 (10.0s)
        let mut mvhd_payload = vec![0u8; 100];
        mvhd_payload[12..16].copy_from_slice(&1000u32.to_be_bytes());
        mvhd_payload[16..20].copy_from_slice(&10_000u32.to_be_bytes());
        let mvhd = make_box(b"mvhd", &mvhd_payload);

        // Video track: 1920x1080, 30 fps (300 frames @ timescale 30000, delta 1000), H.264 High@L4.0, BT.709
        let mut tkhd_v = vec![0u8; 84];
        if rotated_90 {
            // 90 deg rotation matrix: a=0, b=0x00010000, c=-0x00010000, d=0
            tkhd_v[44..48].copy_from_slice(&0x0001_0000i32.to_be_bytes());
            tkhd_v[52..56].copy_from_slice(&(-0x0001_0000i32).to_be_bytes());
        } else {
            tkhd_v[40..44].copy_from_slice(&0x0001_0000i32.to_be_bytes());
            tkhd_v[56..60].copy_from_slice(&0x0001_0000i32.to_be_bytes());
        }
        tkhd_v[76..80].copy_from_slice(&(1920u32 << 16).to_be_bytes());
        tkhd_v[80..84].copy_from_slice(&(1080u32 << 16).to_be_bytes());
        let tkhd_v_box = make_box(b"tkhd", &tkhd_v);

        let mut mdhd_v = vec![0u8; 24];
        mdhd_v[12..16].copy_from_slice(&30_000u32.to_be_bytes());
        mdhd_v[16..20].copy_from_slice(&300_000u32.to_be_bytes()); // 10.0s
        let mdhd_v_box = make_box(b"mdhd", &mdhd_v);

        let mut hdlr_v = vec![0u8; 25];
        hdlr_v[8..12].copy_from_slice(b"vide");
        let hdlr_v_box = make_box(b"hdlr", &hdlr_v);

        let avcc = make_box(b"avcC", &[1, 100, 0, 40, 0xFF, 0xE1]);
        let mut colr_p = Vec::new();
        colr_p.extend_from_slice(b"nclx");
        colr_p.extend_from_slice(&1u16.to_be_bytes()); // BT.709
        colr_p.extend_from_slice(&1u16.to_be_bytes());
        colr_p.extend_from_slice(&1u16.to_be_bytes());
        let colr = make_box(b"colr", &colr_p);

        let mut avc1_payload = vec![0u8; 78];
        avc1_payload[24..26].copy_from_slice(&1920u16.to_be_bytes());
        avc1_payload[26..28].copy_from_slice(&1080u16.to_be_bytes());
        avc1_payload.extend_from_slice(&avcc);
        avc1_payload.extend_from_slice(&colr);
        let avc1 = make_box(b"avc1", &avc1_payload);

        let mut stsd_v_p = vec![0u8; 8];
        stsd_v_p[4..8].copy_from_slice(&1u32.to_be_bytes());
        stsd_v_p.extend_from_slice(&avc1);
        let stsd_v = make_box(b"stsd", &stsd_v_p);

        let mut stts_v_p = vec![0u8; 16];
        stts_v_p[4..8].copy_from_slice(&1u32.to_be_bytes());
        stts_v_p[8..12].copy_from_slice(&300u32.to_be_bytes());
        stts_v_p[12..16].copy_from_slice(&1000u32.to_be_bytes());
        let stts_v = make_box(b"stts", &stts_v_p);

        // 300 frames * 12_500 bytes = 3_750_000 bytes over 10s = 3_000_000 bps (3.0 Mbps)
        let mut stsz_v_p = vec![0u8; 12];
        stsz_v_p[4..8].copy_from_slice(&12_500u32.to_be_bytes());
        stsz_v_p[8..12].copy_from_slice(&300u32.to_be_bytes());
        let stsz_v = make_box(b"stsz", &stsz_v_p);

        let stbl_v = make_box(b"stbl", &[stsd_v, stts_v, stsz_v].concat());
        let minf_v = make_box(b"minf", &stbl_v);
        let mdia_v = make_box(b"mdia", &[mdhd_v_box, hdlr_v_box, minf_v].concat());
        let trak_v = make_box(b"trak", &[tkhd_v_box, mdia_v].concat());

        // Audio track: AAC, 48000 Hz, 2 channels, 128 kbps (160_000 bytes over 10s)
        let mut mdhd_a = vec![0u8; 24];
        mdhd_a[12..16].copy_from_slice(&48_000u32.to_be_bytes());
        mdhd_a[16..20].copy_from_slice(&480_000u32.to_be_bytes());
        let mdhd_a_box = make_box(b"mdhd", &mdhd_a);

        let mut hdlr_a = vec![0u8; 25];
        hdlr_a[8..12].copy_from_slice(b"soun");
        let hdlr_a_box = make_box(b"hdlr", &hdlr_a);

        let mut mp4a_payload = vec![0u8; 28];
        mp4a_payload[16..18].copy_from_slice(&2u16.to_be_bytes());
        mp4a_payload[24..28].copy_from_slice(&(48_000u32 << 16).to_be_bytes());
        let mp4a = make_box(b"mp4a", &mp4a_payload);

        let mut stsd_a_p = vec![0u8; 8];
        stsd_a_p[4..8].copy_from_slice(&1u32.to_be_bytes());
        stsd_a_p.extend_from_slice(&mp4a);
        let stsd_a = make_box(b"stsd", &stsd_a_p);

        let mut stsz_a_p = vec![0u8; 12];
        stsz_a_p[4..8].copy_from_slice(&400u32.to_be_bytes());
        stsz_a_p[8..12].copy_from_slice(&400u32.to_be_bytes()); // 160_000 bytes -> 128_000 bps
        let stsz_a = make_box(b"stsz", &stsz_a_p);

        let stbl_a = make_box(b"stbl", &[stsd_a, stsz_a].concat());
        let minf_a = make_box(b"minf", &stbl_a);
        let mdia_a = make_box(b"mdia", &[mdhd_a_box, hdlr_a_box, minf_a].concat());
        let trak_a = make_box(b"trak", &mdia_a);

        let moov = make_box(b"moov", &[mvhd, trak_v, trak_a].concat());
        let mdat = make_box(b"mdat", &[0u8; 128]);

        if trailing_moov {
            [ftyp, mdat, moov].concat()
        } else {
            [ftyp, moov, mdat].concat()
        }
    }

    #[test]
    fn parses_mp4_headers_rotation_codecs_fps_and_track_bitrates() {
        let bytes = build_synthetic_mp4(false, false);
        let meta = VideoMetadataExtractor::extract_from_stream_bytes(
            &bytes,
            Some(3_950_000),
            Some("video/mp4"),
            Some("https://cdn.example.com/demo.mp4"),
        )
        .expect("should parse MP4 stream chunk");

        assert_eq!(meta.container_format.as_deref(), Some("MP4"));
        assert_eq!(meta.width, Some(1920));
        assert_eq!(meta.height, Some(1080));
        assert_eq!(meta.video_codec.as_deref(), Some("H.264"));
        assert_eq!(meta.video_profile.as_deref(), Some("High@L4.0"));
        assert_eq!(meta.bit_depth, Some(8));
        assert_eq!(meta.color_space.as_deref(), Some("BT.709"));
        assert_eq!(meta.frame_rate, Some(30.0));
        assert_eq!(meta.video_bitrate_bps, Some(3_000_000));
        assert_eq!(meta.audio_codec.as_deref(), Some("AAC"));
        assert_eq!(meta.audio_sample_rate, Some(48_000));
        assert_eq!(meta.audio_channels, Some(2));
        assert_eq!(meta.audio_bitrate_bps, Some(128_000));
        assert_eq!(meta.overall_bitrate_bps, Some(3_160_000));
        assert_eq!(meta.file_size_bytes, Some(3_950_000));

        // Vertical phone video with 90-degree rotation matrix swaps coded 1920x1080 -> 1080x1920
        let rotated_bytes = build_synthetic_mp4(true, true);
        let tmp = tempfile::tempdir().unwrap();
        let path = tmp.path().join("vertical-phone.mp4");
        std::fs::write(&path, &rotated_bytes).unwrap();
        let file_meta =
            VideoMetadataExtractor::extract_from_path(&path).expect("parse trailing moov");
        assert_eq!(file_meta.width, Some(1080));
        assert_eq!(file_meta.height, Some(1920));
        assert_eq!(file_meta.video_codec.as_deref(), Some("H.264"));
        assert_eq!(file_meta.frame_rate, Some(30.0));
    }

    #[test]
    fn parses_ffprobe_json_with_hdr_and_rotation() {
        let payload = json!({
            "format": {
                "format_name": "mov,mp4,m4a,3gp,3g2,mj2",
                "duration": "236.741",
                "size": "48520192",
                "bit_rate": "1639604"
            },
            "streams": [
                {
                    "codec_type": "video",
                    "codec_name": "hevc",
                    "profile": "Main 10",
                    "level": 150,
                    "width": 3840,
                    "height": 2160,
                    "avg_frame_rate": "60000/1001",
                    "bit_rate": "1500000",
                    "pix_fmt": "yuv420p10le",
                    "color_primaries": "bt2020",
                    "color_transfer": "smpte2084"
                },
                {
                    "codec_type": "audio",
                    "codec_name": "aac",
                    "bit_rate": "128000",
                    "sample_rate": "48000",
                    "channels": 2
                }
            ]
        });
        let meta = VideoMetadataExtractor::parse_ffprobe_json(&payload).expect("ffprobe parse");
        assert_eq!(meta.width, Some(3840));
        assert_eq!(meta.height, Some(2160));
        assert_eq!(meta.video_codec.as_deref(), Some("HEVC"));
        assert_eq!(meta.video_profile.as_deref(), Some("Main 10@L5.0"));
        assert_eq!(meta.bit_depth, Some(10));
        assert_eq!(meta.color_space.as_deref(), Some("HDR10 (BT.2020)"));
        assert_eq!(meta.frame_rate, Some(59.94));
        assert_eq!(meta.video_bitrate_bps, Some(1_500_000));
        assert_eq!(meta.overall_bitrate_bps, Some(1_639_604));
        assert_eq!(meta.audio_codec.as_deref(), Some("AAC"));
        assert_eq!(meta.audio_bitrate_bps, Some(128_000));
        assert_eq!(meta.audio_sample_rate, Some(48_000));
        assert_eq!(meta.audio_channels, Some(2));
    }
}
