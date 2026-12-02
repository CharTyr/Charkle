//! `charkle-media` routes with HTTP byte-range support
//! (`206 Partial Content`, `Accept-Ranges: bytes`, `Content-Range`, `ETag`, `Cache-Control`).
//!
//! Routes:
//! - `charkle-media://localhost/thumb/{id}/{tier}` (`grid520` | `preview1400`)
//! - `charkle-media://localhost/clip-thumb/{asset_id}/{clip_id}` (bounded video clip keyframe JPEG)
//! - `charkle-media://localhost/original/{id}` (supports `?cachedOnly=1` so hover previews
//!   strictly read local cache and never trigger cloud downloads)
//! - `charkle-media://localhost/capture-frame/{token}` (frozen 1:1 physical-pixel screenshot
//!   frame served directly from RAM without IPC base64 overhead)
//! - `charkle-media://localhost/proxy-xhs?url=<encoded>` (async Referer-injecting proxy with
//!   strict `https://` `*.xhscdn.com` / `*.xiaohongshu.com` allowlist & on-disk cache)
//! - `charkle-media://localhost/proxy-social?url=<encoded>` (async retry + size-fallback caching
//!   proxy with strict `https://` `*.twimg.com` / `*.bsky.app` / `*.cdninstagram.com` / `*.fbcdn.net` /
//!   `*.xhscdn.com` allowlist & on-disk cache)

use std::collections::HashMap;
use std::fs::File;
use std::io::{Read, Seek, SeekFrom};
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex, OnceLock};
use std::time::UNIX_EPOCH;

use charkle_core::engine::LiveCharkleEngine;
use charkle_core::media::resolvers::fetch_or_cache_social_media;
use charkle_core::media::video_platform::{fetch_video_stream_chunk, VideoStreamProxyError};
use charkle_core::media::xiaohongshu::{fetch_or_cache_xhs_media, XhsProxyError};
use charkle_core::media::{MediaPipeline, VideoMetadataExtractor};
use charkle_core::models::core::VideoTechnicalMetadata;
use charkle_core::models::media::ThumbnailTier;
use serde::Serialize;
use tauri::http::{header, Request, Response, StatusCode};
use tauri::Emitter;
use url::Url;
use uuid::Uuid;

use crate::desktop::CaptureFrameStore;

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoStreamMetadataEvent {
    pub stream_url: String,
    pub metadata: VideoTechnicalMetadata,
}

const STREAM_METADATA_CACHE_CAPACITY: usize = 64;

fn stream_metadata_cache() -> &'static Mutex<HashMap<String, VideoTechnicalMetadata>> {
    static CACHE: OnceLock<Mutex<HashMap<String, VideoTechnicalMetadata>>> = OnceLock::new();
    CACHE.get_or_init(|| Mutex::new(HashMap::new()))
}

/// Extracts total entity size in bytes from an HTTP `Content-Range` header (e.g. `bytes 0-524287/18432000`)
/// or falls back to `Content-Length` on `200 OK` responses.
pub fn parse_total_bytes_from_content_range(
    content_range: Option<&str>,
    content_length: Option<u64>,
    status: u16,
) -> Option<u64> {
    if let Some(cr) = content_range {
        if let Some((_, total_str)) = cr.trim().rsplit_once('/') {
            let trimmed = total_str.trim();
            if trimmed != "*" {
                if let Ok(total) = trimmed.parse::<u64>() {
                    if total > 0 {
                        return Some(total);
                    }
                }
            }
        }
    }
    if status == 200 {
        content_length.filter(|&len| len > 0)
    } else {
        None
    }
}

fn range_header_starts_at_zero(range: Option<&str>) -> bool {
    let Some(raw) = range.map(str::trim) else {
        return true;
    };
    let Some(spec) = raw
        .strip_prefix("bytes=")
        .or_else(|| raw.strip_prefix("BYTES="))
    else {
        return true;
    };
    let first = spec.split(',').next().unwrap_or("").trim();
    first.starts_with("0-")
}

fn sniff_and_emit_stream_metadata(
    app: &tauri::AppHandle,
    stream_url: &str,
    bytes: &[u8],
    total_size_bytes: Option<u64>,
    content_type: Option<&str>,
    range_starts_at_zero: bool,
) {
    if bytes.len() < 16 {
        return;
    }
    let has_header_signature = range_starts_at_zero
        || bytes.starts_with(&[0x1A, 0x45, 0xDF, 0xA3])
        || bytes.starts_with(b"RIFF")
        || bytes.windows(4).any(|w| w == b"moov");
    if !has_header_signature {
        return;
    }
    let Some(extracted) = VideoMetadataExtractor::extract_from_stream_bytes(
        bytes,
        total_size_bytes,
        content_type,
        Some(stream_url),
    ) else {
        return;
    };

    let merged_to_emit = {
        let mut cache = match stream_metadata_cache().lock() {
            Ok(guard) => guard,
            Err(poisoned) => poisoned.into_inner(),
        };
        if let Some(existing) = cache.get_mut(stream_url) {
            let mut next = extracted;
            next.merge_missing(existing);
            if *existing == next {
                None
            } else {
                *existing = next.clone();
                Some(next)
            }
        } else {
            if cache.len() >= STREAM_METADATA_CACHE_CAPACITY {
                cache.clear();
            }
            cache.insert(stream_url.to_string(), extracted.clone());
            Some(extracted)
        }
    };

    if let Some(metadata) = merged_to_emit {
        let _ = app.emit(
            "video:stream-metadata",
            VideoStreamMetadataEvent {
                stream_url: stream_url.to_string(),
                metadata,
            },
        );
    }
}

/// Maximum single Range response chunk size (4 MiB) so 4K video/GIF scrubbing never spikes RAM.
const MAX_RANGE_CHUNK_BYTES: u64 = 4 * 1024 * 1024;

const DEFAULT_TAURI_CORS_ORIGIN: &str = "http://tauri.localhost";
const ALLOWED_CORS_ORIGINS: &[&str] = &[
    "http://tauri.localhost",
    "https://tauri.localhost",
    "tauri://localhost",
    "http://localhost:1420",
    "http://127.0.0.1:1420",
];

#[cfg(target_os = "windows")]
pub(crate) fn is_trusted_media_view(source: &str) -> bool {
    Url::parse(source).is_ok_and(|url| {
        ALLOWED_CORS_ORIGINS.contains(&url.origin().ascii_serialization().as_str())
    })
}

/// Resolves an explicit allowlisted `Access-Control-Allow-Origin` for Tauri WebView requests.
/// Returns `Err(())` only when an explicit untrusted cross-origin `Origin` header is supplied.
fn resolve_cors_origin(request: &Request<Vec<u8>>) -> Result<&'static str, ()> {
    let Some(raw) = request
        .headers()
        .get(header::ORIGIN)
        .and_then(|v| v.to_str().ok())
    else {
        return Ok(DEFAULT_TAURI_CORS_ORIGIN);
    };
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return Ok(DEFAULT_TAURI_CORS_ORIGIN);
    }
    ALLOWED_CORS_ORIGINS
        .iter()
        .copied()
        .find(|allowed| allowed.eq_ignore_ascii_case(trimmed))
        .ok_or(())
}

fn cors_origin_or_default(request: &Request<Vec<u8>>) -> &'static str {
    resolve_cors_origin(request).unwrap_or(DEFAULT_TAURI_CORS_ORIGIN)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum ByteRangeResult {
    Full,
    Partial { start: u64, end: u64 },
    Unsatisfiable,
}

/// Parses an RFC 7233 single-range `Range: bytes=...` header against `total_len`.
pub fn parse_byte_range(header_value: &str, total_len: u64) -> ByteRangeResult {
    if total_len == 0 {
        return ByteRangeResult::Unsatisfiable;
    }
    let trimmed = header_value.trim();
    let Some(spec) = trimmed
        .strip_prefix("bytes=")
        .or_else(|| trimmed.strip_prefix("BYTES="))
    else {
        return ByteRangeResult::Full;
    };
    // Take first range if multi-range requested
    let first = spec.split(',').next().unwrap_or("").trim();
    let Some((start_str, end_str)) = first.split_once('-') else {
        return ByteRangeResult::Unsatisfiable;
    };

    if start_str.is_empty() {
        // Suffix byte range: `bytes=-500`
        let Ok(suffix) = end_str.trim().parse::<u64>() else {
            return ByteRangeResult::Unsatisfiable;
        };
        if suffix == 0 {
            return ByteRangeResult::Unsatisfiable;
        }
        let start = total_len.saturating_sub(suffix);
        return ByteRangeResult::Partial {
            start,
            end: total_len - 1,
        };
    }

    let Ok(start) = start_str.trim().parse::<u64>() else {
        return ByteRangeResult::Unsatisfiable;
    };
    if start >= total_len {
        return ByteRangeResult::Unsatisfiable;
    }

    let end = if end_str.trim().is_empty() {
        // Open-ended range: cap single chunk to MAX_RANGE_CHUNK_BYTES for smooth scrubbing
        (start.saturating_add(MAX_RANGE_CHUNK_BYTES - 1)).min(total_len - 1)
    } else {
        let Ok(parsed_end) = end_str.trim().parse::<u64>() else {
            return ByteRangeResult::Unsatisfiable;
        };
        if parsed_end < start {
            return ByteRangeResult::Unsatisfiable;
        }
        parsed_end.min(total_len - 1)
    };

    ByteRangeResult::Partial { start, end }
}

/// Returns `true` when the incoming `charkle-media://` request targets the async `/proxy-xhs` route.
pub fn is_xhs_proxy_route(request: &Request<Vec<u8>>) -> bool {
    request.uri().path().trim_end_matches('/') == "/proxy-xhs"
}

/// Returns `true` when the incoming `charkle-media://` request targets the async `/proxy-social` route.
pub fn is_social_proxy_route(request: &Request<Vec<u8>>) -> bool {
    request.uri().path().trim_end_matches('/') == "/proxy-social"
}

/// Returns `true` when the incoming `charkle-media://` request targets the async
/// `/proxy-video-stream` zero-download HTTP byte-range streaming proxy route.
pub fn is_video_stream_proxy_route(request: &Request<Vec<u8>>) -> bool {
    request.uri().path().trim_end_matches('/') == "/proxy-video-stream"
}

/// Streams a single bounded HTTP Range chunk from a strict-validated public HTTPS video stream
/// with site-required `Referer` and `User-Agent` headers (zero local disk download, CORS-enabled
/// so HTML5 `<video>` + `<canvas>` frame-to-cover extraction works seamlessly).
pub async fn handle_video_stream_proxy_request(request: &Request<Vec<u8>>) -> Response<Vec<u8>> {
    handle_video_stream_proxy_request_with_app(request, None).await
}

/// Same as `handle_video_stream_proxy_request`, optionally emitting zero-download sniffed video
/// container/codec/bitrate/fps metadata to the frontend via `video:stream-metadata`.
pub async fn handle_video_stream_proxy_request_with_app(
    request: &Request<Vec<u8>>,
    app: Option<&tauri::AppHandle>,
) -> Response<Vec<u8>> {
    let cors_origin = match resolve_cors_origin(request) {
        Ok(origin) => origin,
        Err(()) => return error_response(StatusCode::FORBIDDEN, "Origin not allowed"),
    };
    if request.method() == "OPTIONS" {
        return Response::builder()
            .status(StatusCode::NO_CONTENT)
            .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, cors_origin)
            .header(header::VARY, "Origin")
            .header(header::ACCESS_CONTROL_ALLOW_METHODS, "GET, HEAD, OPTIONS")
            .header(header::ACCESS_CONTROL_ALLOW_HEADERS, "Range, If-None-Match")
            .header(header::ACCESS_CONTROL_MAX_AGE, "600")
            .header(
                header::ACCESS_CONTROL_EXPOSE_HEADERS,
                "Content-Range, Content-Length, Accept-Ranges, Content-Type",
            )
            .body(Vec::new())
            .unwrap_or_else(|_| Response::new(Vec::new()));
    }

    let query = request.uri().query().unwrap_or("");
    let parsed_query = Url::parse(&format!(
        "http://charkle-media.localhost/proxy-video-stream?{query}"
    ))
    .ok();

    let mut target_url: Option<String> = None;
    let mut referer: Option<String> = None;
    let mut ua_preset: Option<String> = None;
    let mut query_range: Option<String> = None;
    if let Some(u) = parsed_query {
        for (k, v) in u.query_pairs() {
            match k.as_ref() {
                "url" => target_url = Some(v.into_owned()),
                "referer" => referer = Some(v.into_owned()),
                "ua" => ua_preset = Some(v.into_owned()),
                "range" => query_range = Some(v.into_owned()),
                _ => {}
            }
        }
    }

    let Some(raw_target) = target_url.filter(|s| !s.trim().is_empty()) else {
        return error_response_with_cors(
            StatusCode::BAD_REQUEST,
            "Missing url parameter",
            cors_origin,
        );
    };

    let normalized_query_range = query_range.and_then(|raw| {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            return None;
        }
        if trimmed.starts_with("bytes=") || trimmed.starts_with("BYTES=") {
            Some(trimmed.to_string())
        } else {
            Some(format!("bytes={trimmed}"))
        }
    });
    let header_range = request
        .headers()
        .get(header::RANGE)
        .and_then(|v| v.to_str().ok());
    let client_range = header_range.or(normalized_query_range.as_deref());
    let is_head = request.method() == "HEAD";

    match fetch_video_stream_chunk(
        &raw_target,
        referer.as_deref(),
        ua_preset.as_deref(),
        client_range,
        is_head,
    )
    .await
    {
        Ok(res) => {
            if !is_head {
                if let Some(app_handle) = app {
                    let total_size = parse_total_bytes_from_content_range(
                        res.content_range.as_deref(),
                        res.content_length,
                        res.status,
                    );
                    let starts_at_zero = range_header_starts_at_zero(client_range);
                    sniff_and_emit_stream_metadata(
                        app_handle,
                        &raw_target,
                        &res.bytes,
                        total_size,
                        Some(&res.content_type),
                        starts_at_zero,
                    );
                }
            }
            let status = StatusCode::from_u16(res.status).unwrap_or(StatusCode::OK);
            let mut builder = Response::builder()
                .status(status)
                .header(header::CONTENT_TYPE, res.content_type)
                .header(header::CACHE_CONTROL, "no-store")
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, cors_origin)
                .header(header::VARY, "Origin")
                .header(
                    header::ACCESS_CONTROL_EXPOSE_HEADERS,
                    "Content-Range, Content-Length, Accept-Ranges, Content-Type",
                );
            if res.accept_ranges {
                builder = builder.header(header::ACCEPT_RANGES, "bytes");
            }
            if let Some(cr) = res.content_range {
                builder = builder.header(header::CONTENT_RANGE, cr);
            }
            if let Some(cl) = res.content_length {
                builder = builder.header(header::CONTENT_LENGTH, cl.to_string());
            } else if !is_head {
                builder = builder.header(header::CONTENT_LENGTH, res.bytes.len().to_string());
            }
            builder
                .body(res.bytes)
                .unwrap_or_else(|_| Response::new(Vec::new()))
        }
        Err(VideoStreamProxyError::BadRequest(msg)) => {
            error_response_with_cors(StatusCode::BAD_REQUEST, msg, cors_origin)
        }
        Err(VideoStreamProxyError::Forbidden(msg)) => {
            error_response_with_cors(StatusCode::FORBIDDEN, msg, cors_origin)
        }
        Err(VideoStreamProxyError::TooLarge) => error_response_with_cors(
            StatusCode::PAYLOAD_TOO_LARGE,
            "Video stream chunk exceeds streaming window limit",
            cors_origin,
        ),
        Err(VideoStreamProxyError::UpstreamStatus { status, message }) => {
            error_response_with_cors(map_upstream_proxy_status(status), &message, cors_origin)
        }
        Err(VideoStreamProxyError::Upstream(msg)) => {
            error_response_with_cors(StatusCode::BAD_GATEWAY, &msg, cors_origin)
        }
    }
}

/// Asynchronously fetches (or serves from on-disk cache under `data_dir/cache/social-proxy/`) a
/// strict-allowlisted social CDN media URL (X/Twitter `*.twimg.com`, Bluesky, Threads, Xiaohongshu)
/// with retry and Twitter size-variant fallback so WebView2 renders images reliably even after TLS
/// resets or while offline.
pub async fn handle_social_proxy_request(
    data_dir: &Path,
    request: &Request<Vec<u8>>,
) -> Response<Vec<u8>> {
    handle_social_proxy_request_with_app(data_dir, request, None).await
}

/// Same as `handle_social_proxy_request`, optionally emitting zero-download sniffed video metadata
/// when serving proxied social video attachments (e.g., X/Twitter, Threads, Xiaohongshu).
pub async fn handle_social_proxy_request_with_app(
    data_dir: &Path,
    request: &Request<Vec<u8>>,
    app: Option<&tauri::AppHandle>,
) -> Response<Vec<u8>> {
    let cors_origin = match resolve_cors_origin(request) {
        Ok(origin) => origin,
        Err(()) => return error_response(StatusCode::FORBIDDEN, "Origin not allowed"),
    };
    if request.method() == "OPTIONS" {
        return Response::builder()
            .status(StatusCode::NO_CONTENT)
            .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, cors_origin)
            .header(header::VARY, "Origin")
            .header(header::ACCESS_CONTROL_ALLOW_METHODS, "GET, HEAD, OPTIONS")
            .header(header::ACCESS_CONTROL_ALLOW_HEADERS, "Range, If-None-Match")
            .body(Vec::new())
            .unwrap_or_else(|_| Response::new(Vec::new()));
    }

    let query = request.uri().query().unwrap_or("");
    let target_url = Url::parse(&format!(
        "http://charkle-media.localhost/proxy-social?{query}"
    ))
    .ok()
    .and_then(|u| {
        u.query_pairs()
            .find(|(k, _)| k == "url")
            .map(|(_, v)| v.into_owned())
    });

    let Some(raw_target) = target_url.filter(|s| !s.trim().is_empty()) else {
        return error_response_with_cors(
            StatusCode::BAD_REQUEST,
            "Missing url parameter",
            cors_origin,
        );
    };

    let cache_dir = data_dir.join("cache").join("social-proxy");
    match fetch_or_cache_social_media(&raw_target, &cache_dir).await {
        Ok(res) => {
            let total_len = res.bytes.len();
            if request.method() != "HEAD"
                && res.content_type.to_ascii_lowercase().starts_with("video/")
            {
                if let Some(app_handle) = app {
                    sniff_and_emit_stream_metadata(
                        app_handle,
                        &raw_target,
                        &res.bytes,
                        u64::try_from(total_len).ok().filter(|&n| n > 0),
                        Some(&res.content_type),
                        true,
                    );
                }
            }
            let body = if request.method() == "HEAD" {
                Vec::new()
            } else {
                res.bytes
            };
            Response::builder()
                .status(StatusCode::OK)
                .header(header::CONTENT_TYPE, res.content_type)
                .header(header::CONTENT_LENGTH, total_len.to_string())
                .header(header::CACHE_CONTROL, "public, max-age=86400")
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, cors_origin)
                .header(header::VARY, "Origin")
                .body(body)
                .unwrap_or_else(|_| Response::new(Vec::new()))
        }
        Err(XhsProxyError::BadRequest(msg)) => error_response(StatusCode::BAD_REQUEST, msg),
        Err(XhsProxyError::Forbidden(msg)) => error_response(StatusCode::FORBIDDEN, msg),
        Err(XhsProxyError::TooLarge) => {
            error_response(StatusCode::PAYLOAD_TOO_LARGE, "Media exceeds 20 MiB limit")
        }
        Err(XhsProxyError::Upstream(msg)) => error_response(StatusCode::BAD_GATEWAY, &msg),
    }
}

/// Asynchronously fetches (or serves from on-disk cache under `data_dir/cache/xhs-proxy/`) a
/// strict-allowlisted Xiaohongshu CDN media URL with `Referer: https://www.xiaohongshu.com/`.
pub async fn handle_xhs_proxy_request(
    data_dir: &Path,
    request: &Request<Vec<u8>>,
) -> Response<Vec<u8>> {
    handle_xhs_proxy_request_with_app(data_dir, request, None).await
}

/// Same as `handle_xhs_proxy_request`, optionally emitting zero-download sniffed video metadata
/// when serving proxied Xiaohongshu video attachments.
pub async fn handle_xhs_proxy_request_with_app(
    data_dir: &Path,
    request: &Request<Vec<u8>>,
    app: Option<&tauri::AppHandle>,
) -> Response<Vec<u8>> {
    let cors_origin = match resolve_cors_origin(request) {
        Ok(origin) => origin,
        Err(()) => return error_response(StatusCode::FORBIDDEN, "Origin not allowed"),
    };
    if request.method() == "OPTIONS" {
        return Response::builder()
            .status(StatusCode::NO_CONTENT)
            .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, cors_origin)
            .header(header::VARY, "Origin")
            .header(header::ACCESS_CONTROL_ALLOW_METHODS, "GET, HEAD, OPTIONS")
            .header(header::ACCESS_CONTROL_ALLOW_HEADERS, "Range, If-None-Match")
            .body(Vec::new())
            .unwrap_or_else(|_| Response::new(Vec::new()));
    }

    let query = request.uri().query().unwrap_or("");
    let target_url = Url::parse(&format!("http://charkle-media.localhost/proxy-xhs?{query}"))
        .ok()
        .and_then(|u| {
            u.query_pairs()
                .find(|(k, _)| k == "url")
                .map(|(_, v)| v.into_owned())
        });

    let Some(raw_target) = target_url.filter(|s| !s.trim().is_empty()) else {
        return error_response_with_cors(
            StatusCode::BAD_REQUEST,
            "Missing url parameter",
            cors_origin,
        );
    };

    let cache_dir = data_dir.join("cache").join("xhs-proxy");
    match fetch_or_cache_xhs_media(&raw_target, &cache_dir).await {
        Ok(res) => {
            let total_len = res.bytes.len();
            if request.method() != "HEAD"
                && res.content_type.to_ascii_lowercase().starts_with("video/")
            {
                if let Some(app_handle) = app {
                    sniff_and_emit_stream_metadata(
                        app_handle,
                        &raw_target,
                        &res.bytes,
                        u64::try_from(total_len).ok().filter(|&n| n > 0),
                        Some(&res.content_type),
                        true,
                    );
                }
            }
            let body = if request.method() == "HEAD" {
                Vec::new()
            } else {
                res.bytes
            };
            Response::builder()
                .status(StatusCode::OK)
                .header(header::CONTENT_TYPE, res.content_type)
                .header(header::CONTENT_LENGTH, total_len.to_string())
                .header(header::CACHE_CONTROL, "public, max-age=86400")
                .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, cors_origin)
                .header(header::VARY, "Origin")
                .body(body)
                .unwrap_or_else(|_| Response::new(Vec::new()))
        }
        Err(XhsProxyError::BadRequest(msg)) => error_response(StatusCode::BAD_REQUEST, msg),
        Err(XhsProxyError::Forbidden(msg)) => error_response(StatusCode::FORBIDDEN, msg),
        Err(XhsProxyError::TooLarge) => {
            error_response(StatusCode::PAYLOAD_TOO_LARGE, "Media exceeds 20 MiB limit")
        }
        Err(XhsProxyError::Upstream(msg)) => error_response(StatusCode::BAD_GATEWAY, &msg),
    }
}

#[cfg(target_os = "windows")]
pub(crate) const ORIGINAL_MEDIA_ORIGIN: &str = "https://charkle-media.localhost";

#[cfg(target_os = "windows")]
pub(crate) fn redirect_original_request(request: &Request<Vec<u8>>) -> Response<Vec<u8>> {
    let Ok(origin) = resolve_cors_origin(request) else {
        return error_response(StatusCode::FORBIDDEN, "Origin not allowed");
    };
    let path = request
        .uri()
        .path_and_query()
        .map_or("/", |value| value.as_str());
    Response::builder()
        .status(StatusCode::TEMPORARY_REDIRECT)
        .header(header::LOCATION, format!("{ORIGINAL_MEDIA_ORIGIN}{path}"))
        .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, origin)
        .header(header::VARY, "Origin")
        .header(header::CACHE_CONTROL, "no-store")
        .body(Vec::new())
        .unwrap()
}

/// Resolves a local or on-demand original before handing the opened file to the webview.
#[cfg(any(target_os = "windows", test))]
pub(crate) async fn handle_original_request(
    engine: &Arc<LiveCharkleEngine>,
    request: Request<Vec<u8>>,
) -> Response<MediaBody> {
    let Ok(cors_origin) = resolve_cors_origin(&request) else {
        return error_response(StatusCode::FORBIDDEN, "Origin not allowed").map(MediaBody::Bytes);
    };
    if request.method() == "OPTIONS" {
        return media_preflight(cors_origin).map(MediaBody::Bytes);
    }
    if !matches!(
        *request.method(),
        tauri::http::Method::GET | tauri::http::Method::HEAD
    ) {
        return error_response(StatusCode::METHOD_NOT_ALLOWED, "Unsupported media method")
            .map(MediaBody::Bytes);
    }
    let Some(asset_id) = request
        .uri()
        .path()
        .strip_prefix("/original/")
        .and_then(|id| Uuid::parse_str(id).ok())
    else {
        return error_response(StatusCode::BAD_REQUEST, "Invalid asset UUID").map(MediaBody::Bytes);
    };
    let cached_only = request
        .uri()
        .query()
        .unwrap_or("")
        .split('&')
        .any(|pair| pair == "cachedOnly=1");
    let engine_lookup = Arc::clone(engine);
    let lookup_res = tokio::task::spawn_blocking(move || {
        let asset = engine_lookup.fetch_asset(asset_id).ok().flatten()?;
        let mime = if !asset.mime_type.is_empty() && asset.mime_type != "application/octet-stream" {
            asset.mime_type.clone()
        } else {
            MediaPipeline::mime_type(&asset.file_name).to_string()
        };
        let cached = engine_lookup.cached_original_path(&asset);
        if cached.is_some() {
            engine_lookup.touch_active_original(asset_id);
        }
        let has_remote = !cached_only && engine_lookup.has_remote_original_binding(&asset);
        Some((mime, cached, has_remote))
    })
    .await
    .ok()
    .flatten();

    let Some((mime, cached, has_remote)) = lookup_res else {
        return error_response(StatusCode::NOT_FOUND, "Asset not found").map(MediaBody::Bytes);
    };
    let target_path = if let Some(cached_path) = cached {
        cached_path
    } else if has_remote {
        match engine.original_path_or_download(asset_id).await {
            Ok(path) => path,
            Err(charkle_core::error::CoreError::NotFound(_)) => {
                return error_response(StatusCode::NOT_FOUND, "Media file not cached locally")
                    .map(MediaBody::Bytes);
            }
            Err(err) => {
                tracing::warn!(%asset_id, %err, "On-demand cloud original download failed");
                return error_response(
                    StatusCode::BAD_GATEWAY,
                    "Failed to download cloud media original",
                )
                .map(MediaBody::Bytes);
            }
        }
    } else {
        return error_response(StatusCode::NOT_FOUND, "Media file not cached locally")
            .map(MediaBody::Bytes);
    };

    tokio::task::spawn_blocking(move || {
        file_response(&request, &target_path, &mime, "public, max-age=300")
    })
    .await
    .unwrap_or_else(|_| {
        error_response(StatusCode::INTERNAL_SERVER_ERROR, "Media read aborted")
            .map(MediaBody::Bytes)
    })
}

fn media_preflight(cors_origin: &str) -> Response<Vec<u8>> {
    Response::builder()
        .status(StatusCode::NO_CONTENT)
        .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, cors_origin)
        .header(header::VARY, "Origin")
        .header(header::ACCESS_CONTROL_ALLOW_METHODS, "GET, HEAD, OPTIONS")
        .header(header::ACCESS_CONTROL_ALLOW_HEADERS, "Range, If-None-Match")
        .body(Vec::new())
        .unwrap()
}

/// Handles a `charkle-media://` request synchronously from disk or ephemeral capture frame
/// store without copying whole large files when a `Range` header is supplied.
pub fn handle_media_request(
    engine: &Arc<LiveCharkleEngine>,
    capture_frames: Option<&Arc<CaptureFrameStore>>,
    request: &Request<Vec<u8>>,
) -> Response<Vec<u8>> {
    let cors_origin = match resolve_cors_origin(request) {
        Ok(origin) => origin,
        Err(()) => return error_response(StatusCode::FORBIDDEN, "Origin not allowed"),
    };
    if request.method() == "OPTIONS" {
        return media_preflight(cors_origin);
    }

    let path = request.uri().path();
    let segments: Vec<&str> = path.split('/').filter(|s| !s.is_empty()).collect();

    if let ["capture-frame", token] = segments.as_slice() {
        let Some(store) = capture_frames else {
            return error_response(StatusCode::NOT_FOUND, "Capture store unavailable");
        };
        let Some(frame) = store.get_frame(token) else {
            return error_response(StatusCode::NOT_FOUND, "Capture frame expired");
        };
        let body = if request.method() == "HEAD" {
            Vec::new()
        } else {
            frame.png_bytes.clone()
        };
        return Response::builder()
            .status(StatusCode::OK)
            .header(header::CONTENT_TYPE, "image/png")
            .header(header::CONTENT_LENGTH, frame.png_bytes.len().to_string())
            .header(header::CACHE_CONTROL, "no-store")
            .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, cors_origin)
            .header(header::VARY, "Origin")
            .body(body)
            .unwrap_or_else(|_| Response::new(Vec::new()));
    }

    let resolved: Option<(PathBuf, String, &'static str)> = match segments.as_slice() {
        ["thumb", id_str, tier_str] => {
            let Ok(id) = Uuid::parse_str(id_str) else {
                return error_response(StatusCode::BAD_REQUEST, "Invalid asset UUID");
            };
            let tier = match *tier_str {
                "preview1400" => ThumbnailTier::Preview1400,
                _ => ThumbnailTier::Grid520,
            };
            engine.cached_display_thumbnail_path(id, tier).map(|p| {
                let mime = if p
                    .extension()
                    .and_then(|e| e.to_str())
                    .is_some_and(|ext| ext.eq_ignore_ascii_case("png"))
                {
                    "image/png"
                } else {
                    "image/jpeg"
                };
                (p, mime.to_string(), "public, max-age=3600")
            })
        }
        ["clip-thumb", asset_id_str, clip_id_str] => {
            let Ok(asset_id) = Uuid::parse_str(asset_id_str) else {
                return error_response(StatusCode::BAD_REQUEST, "Invalid asset UUID");
            };
            let Ok(clip_id) = Uuid::parse_str(clip_id_str) else {
                return error_response(StatusCode::BAD_REQUEST, "Invalid clip UUID");
            };
            engine
                .cached_clip_thumbnail_path(asset_id, clip_id)
                .map(|p| (p, "image/jpeg".to_string(), "public, max-age=3600"))
        }
        ["original", id_str] => {
            let Ok(id) = Uuid::parse_str(id_str) else {
                return error_response(StatusCode::BAD_REQUEST, "Invalid asset UUID");
            };
            let Ok(Some(asset)) = engine.fetch_asset(id) else {
                return error_response(StatusCode::NOT_FOUND, "Asset not found");
            };
            engine.cached_original_path(&asset).map(|p| {
                engine.touch_active_original(id);
                let mime = if !asset.mime_type.is_empty()
                    && asset.mime_type != "application/octet-stream"
                {
                    asset.mime_type.clone()
                } else {
                    MediaPipeline::mime_type(&asset.file_name).to_string()
                };
                (p, mime, "public, max-age=300")
            })
        }
        _ => return error_response(StatusCode::NOT_FOUND, "Unknown media route"),
    };

    let Some((file_path, mime_type, cache_control)) = resolved else {
        return error_response(StatusCode::NOT_FOUND, "Media file not cached locally");
    };

    serve_file_with_range(request, &file_path, &mime_type, cache_control)
}

fn serve_file_with_range(
    request: &Request<Vec<u8>>,
    file_path: &Path,
    mime_type: &str,
    cache_control: &str,
) -> Response<Vec<u8>> {
    let response = file_response(request, file_path, mime_type, cache_control);
    let (parts, body) = response.into_parts();
    let bytes = match body {
        MediaBody::Bytes(bytes) => bytes,
        MediaBody::File(slice) => {
            const MAX_BUFFERED_MEDIA_BYTES: u64 = 32 * 1024 * 1024;
            if slice.len() > MAX_BUFFERED_MEDIA_BYTES {
                return error_response(StatusCode::PAYLOAD_TOO_LARGE, "Media requires a stream");
            }
            let mut slice = slice;
            let mut bytes = Vec::with_capacity(slice.len() as usize);
            if slice.read_to_end(&mut bytes).is_err() {
                return error_response(
                    StatusCode::INTERNAL_SERVER_ERROR,
                    "Failed to read media file",
                );
            }
            bytes
        }
    };
    Response::from_parts(parts, bytes)
}

const EXPOSED_MEDIA_HEADERS: &str =
    "Content-Range, Content-Length, Accept-Ranges, Content-Type, ETag";

fn is_transient_file_lock_error(err: &std::io::Error) -> bool {
    err.kind() == std::io::ErrorKind::PermissionDenied
        || matches!(err.raw_os_error(), Some(5 | 32 | 33))
}

fn retry_transient_io<T, F>(mut op: F) -> std::io::Result<T>
where
    F: FnMut() -> std::io::Result<T>,
{
    let mut last_err = None;
    for attempt in 0..4usize {
        match op() {
            Ok(val) => return Ok(val),
            Err(err) if is_transient_file_lock_error(&err) && attempt + 1 < 4 => {
                last_err = Some(err);
                std::thread::sleep(std::time::Duration::from_millis(30 * (attempt as u64 + 1)));
            }
            Err(err) => return Err(err),
        }
    }
    Err(last_err.unwrap_or_else(|| std::io::Error::other("Transient file lock retry exhausted")))
}

pub(crate) enum MediaBody {
    Bytes(Vec<u8>),
    File(FileSlice),
}

/// A seekable view of a single HTTP response body backed by an open file handle.
pub(crate) struct FileSlice {
    file: File,
    start: u64,
    length: u64,
    position: u64,
}

impl FileSlice {
    pub(crate) fn len(&self) -> u64 {
        self.length
    }
}

impl Read for FileSlice {
    fn read(&mut self, buf: &mut [u8]) -> std::io::Result<usize> {
        let remaining = self.length.saturating_sub(self.position);
        let count = remaining.min(buf.len() as u64) as usize;
        if count == 0 {
            return Ok(0);
        }
        let read = self.file.read(&mut buf[..count])?;
        if read == 0 {
            return Err(std::io::ErrorKind::UnexpectedEof.into());
        }
        self.position += read as u64;
        Ok(read)
    }
}

impl Seek for FileSlice {
    fn seek(&mut self, from: SeekFrom) -> std::io::Result<u64> {
        let next = match from {
            SeekFrom::Start(position) => Some(position),
            SeekFrom::Current(offset) => self.position.checked_add_signed(offset),
            SeekFrom::End(offset) => self.length.checked_add_signed(offset),
        };
        let Some((position, absolute)) =
            next.and_then(|pos| self.start.checked_add(pos).map(|abs| (pos, abs)))
        else {
            return Err(std::io::ErrorKind::InvalidInput.into());
        };
        self.file.seek(SeekFrom::Start(absolute))?;
        self.position = position;
        Ok(position)
    }
}

fn file_response(
    request: &Request<Vec<u8>>,
    file_path: &Path,
    mime_type: &str,
    cache_control: &str,
) -> Response<MediaBody> {
    let error = |status, message| error_response(status, message).map(MediaBody::Bytes);
    let Ok(mut file) = retry_transient_io(|| File::open(file_path)) else {
        return error(StatusCode::NOT_FOUND, "File missing on disk");
    };
    let Ok(meta) = file.metadata() else {
        return error(StatusCode::NOT_FOUND, "File missing on disk");
    };
    let total_len = meta.len();
    let mtime_secs = meta
        .modified()
        .ok()
        .and_then(|t| t.duration_since(UNIX_EPOCH).ok())
        .map_or(0, |d| d.as_secs());
    let etag = format!("\"{total_len:x}-{mtime_secs:x}\"");
    let range_header = request
        .headers()
        .get(header::RANGE)
        .and_then(|value| value.to_str().ok());
    let cors_origin = cors_origin_or_default(request);
    let response = Response::builder()
        .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, cors_origin)
        .header(header::ACCESS_CONTROL_EXPOSE_HEADERS, EXPOSED_MEDIA_HEADERS)
        .header(header::VARY, "Origin");
    let empty = || MediaBody::Bytes(Vec::new());

    if range_header.is_none()
        && request
            .headers()
            .get(header::IF_NONE_MATCH)
            .and_then(|value| value.to_str().ok())
            .is_some_and(|value| value.trim() == etag)
    {
        return response
            .status(StatusCode::NOT_MODIFIED)
            .header(header::ETAG, &etag)
            .header(header::CACHE_CONTROL, cache_control)
            .body(empty())
            .unwrap();
    }
    let (response, start, length) =
        match range_header.map_or(ByteRangeResult::Full, |h| parse_byte_range(h, total_len)) {
            ByteRangeResult::Unsatisfiable => {
                return response
                    .status(StatusCode::RANGE_NOT_SATISFIABLE)
                    .header(header::CONTENT_RANGE, format!("bytes */{total_len}"))
                    .header(header::ACCEPT_RANGES, "bytes")
                    .header(header::CACHE_CONTROL, "no-store")
                    .body(empty())
                    .unwrap()
            }
            ByteRangeResult::Partial { start, end } => (
                response.status(StatusCode::PARTIAL_CONTENT).header(
                    header::CONTENT_RANGE,
                    format!("bytes {start}-{end}/{total_len}"),
                ),
                start,
                end - start + 1,
            ),
            ByteRangeResult::Full => (response.status(StatusCode::OK), 0, total_len),
        };
    let body = if request.method() == "HEAD" || length == 0 {
        empty()
    } else {
        if start != 0 && file.seek(SeekFrom::Start(start)).is_err() {
            return error(
                StatusCode::INTERNAL_SERVER_ERROR,
                "Failed to seek media file",
            );
        }
        MediaBody::File(FileSlice {
            file,
            start,
            length,
            position: 0,
        })
    };
    response
        .header(header::CONTENT_TYPE, mime_type)
        .header(header::CONTENT_LENGTH, length.to_string())
        .header(header::ACCEPT_RANGES, "bytes")
        .header(header::ETAG, etag)
        .header(header::CACHE_CONTROL, cache_control)
        .body(body)
        .unwrap_or_else(|_| error(StatusCode::INTERNAL_SERVER_ERROR, "Invalid media headers"))
}

/// Maps upstream CDN HTTP error statuses to safe client-visible statuses so Shaka/MSE can
/// distinguish expired signed URLs (`403`/`410`) or range mismatches (`416`) from transient `502`
/// transport failures.
pub fn map_upstream_proxy_status(status: u16) -> StatusCode {
    match status {
        403 => StatusCode::FORBIDDEN,
        404 => StatusCode::NOT_FOUND,
        410 => StatusCode::GONE,
        416 => StatusCode::RANGE_NOT_SATISFIABLE,
        429 => StatusCode::TOO_MANY_REQUESTS,
        503 => StatusCode::SERVICE_UNAVAILABLE,
        _ => StatusCode::BAD_GATEWAY,
    }
}

fn error_response_with_cors(
    status: StatusCode,
    msg: &str,
    cors_origin: &'static str,
) -> Response<Vec<u8>> {
    Response::builder()
        .status(status)
        .header(header::CONTENT_TYPE, "text/plain; charset=utf-8")
        .header(header::CACHE_CONTROL, "no-store")
        .header(header::ACCESS_CONTROL_ALLOW_ORIGIN, cors_origin)
        .header(header::VARY, "Origin")
        .body(msg.as_bytes().to_vec())
        .unwrap_or_else(|_| Response::new(Vec::new()))
}

fn error_response(status: StatusCode, msg: &str) -> Response<Vec<u8>> {
    error_response_with_cors(status, msg, DEFAULT_TAURI_CORS_ORIGIN)
}

#[cfg(test)]
mod tests {
    use super::*;
    use charkle_core::models::media::CaptureInput;
    use tempfile::tempdir;

    #[test]
    fn large_full_and_suffix_responses_keep_an_open_file_instead_of_a_buffer() {
        let file = tempfile::NamedTempFile::new().unwrap();
        let size = 40 * 1024 * 1024;
        let suffix = 35 * 1024 * 1024;
        file.as_file().set_len(size).unwrap();
        for (range, expected_status, expected_size) in [
            (None, StatusCode::OK, size),
            (
                Some(format!("bytes=-{suffix}")),
                StatusCode::PARTIAL_CONTENT,
                suffix,
            ),
        ] {
            let mut request = Request::builder();
            if let Some(range) = range {
                request = request.header(header::RANGE, range);
            }
            let response = file_response(
                &request.body(Vec::new()).unwrap(),
                file.path(),
                "application/octet-stream",
                "no-store",
            );
            assert_eq!(response.status(), expected_status);
            assert_eq!(
                response.headers()[header::CONTENT_LENGTH],
                expected_size.to_string()
            );
            assert!(
                matches!(response.body(), MediaBody::File(slice) if slice.len() == expected_size)
            );
        }
    }

    #[test]
    fn byte_range_parser_handles_partial_open_suffix_and_invalid() {
        assert_eq!(
            parse_byte_range("bytes=0-99", 1000),
            ByteRangeResult::Partial { start: 0, end: 99 }
        );
        assert_eq!(
            parse_byte_range("bytes=500-", 1000),
            ByteRangeResult::Partial {
                start: 500,
                end: 999
            }
        );
        assert_eq!(
            parse_byte_range("bytes=-100", 1000),
            ByteRangeResult::Partial {
                start: 900,
                end: 999
            }
        );
        assert_eq!(
            parse_byte_range("bytes=1000-1200", 1000),
            ByteRangeResult::Unsatisfiable
        );
        assert_eq!(
            parse_byte_range("bytes=500-200", 1000),
            ByteRangeResult::Unsatisfiable
        );
    }

    #[tokio::test]
    async fn media_protocol_serves_thumbnails_and_206_range_originals() {
        let tmp = tempdir().unwrap();
        let engine = Arc::new(LiveCharkleEngine::open(tmp.path()).unwrap());
        let assets = engine
            .ingest(
                vec![CaptureInput::TextSnippet {
                    title: "RangeTest".to_string(),
                    text: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".to_string(),
                    source_url: None,
                }],
                None,
                None,
            )
            .await
            .unwrap();
        let id = assets[0].id;

        // 1. Thumbnail request
        let thumb_req = Request::builder()
            .uri(format!("http://charkle-media.localhost/thumb/{id}/grid520"))
            .body(Vec::new())
            .unwrap();
        let thumb_res = handle_media_request(&engine, None, &thumb_req);
        assert_eq!(thumb_res.status(), StatusCode::OK);
        assert_eq!(
            thumb_res.headers().get(header::CONTENT_TYPE).unwrap(),
            "image/jpeg"
        );
        assert!(!thumb_res.body().is_empty());

        // 2. Partial Content Range request on original
        let range_req = Request::builder()
            .uri(format!(
                "https://charkle-media.localhost/original/{id}?cachedOnly=1"
            ))
            .header(header::RANGE, "bytes=10-19")
            .body(Vec::new())
            .unwrap();
        let range_res = handle_original_request(&engine, range_req).await;
        assert_eq!(range_res.status(), StatusCode::PARTIAL_CONTENT);
        assert_eq!(
            range_res.headers().get(header::CONTENT_RANGE).unwrap(),
            "bytes 10-19/36"
        );
        assert_eq!(
            range_res.headers().get(header::ACCEPT_RANGES).unwrap(),
            "bytes"
        );
        let MediaBody::File(mut stream) = range_res.into_body() else {
            panic!("Original must be streamed");
        };
        assert_eq!(stream.seek(SeekFrom::End(-3)).unwrap(), 7);
        let mut tail = Vec::new();
        stream.read_to_end(&mut tail).unwrap();
        assert_eq!(tail, b"HIJ");
        stream.seek(SeekFrom::Start(0)).unwrap();
        let mut body = Vec::new();
        stream.read_to_end(&mut body).unwrap();
        assert_eq!(body, b"ABCDEFGHIJ");

        // 3. Frozen capture-frame zero-copy serving
        let store = Arc::new(CaptureFrameStore::default());
        let info = store.insert(
            charkle_platform_win::capture::CapturedDesktopFrame {
                bounds: charkle_platform_win::capture::VirtualDesktopBounds {
                    left: 0,
                    top: 0,
                    width: 2,
                    height: 2,
                },
                monitors: Vec::new(),
                width: 2,
                height: 2,
                rgba: vec![255u8; 16],
                png_bytes: b"\x89PNG\r\n\x1a\nMOCK".to_vec(),
            },
            None,
            None,
        );
        let cap_req = Request::builder()
            .uri(format!(
                "http://charkle-media.localhost/capture-frame/{}",
                info.token
            ))
            .body(Vec::new())
            .unwrap();
        let cap_res = handle_media_request(&engine, Some(&store), &cap_req);
        assert_eq!(cap_res.status(), StatusCode::OK);
        assert_eq!(
            cap_res.headers().get(header::CONTENT_TYPE).unwrap(),
            "image/png"
        );
        assert!(cap_res.body().starts_with(b"\x89PNG"));

        // 4. Transparent PNG thumbnail serves alpha-preserving image/png (no baked white margins)
        let alpha_png_bytes = charkle_core::media::MediaArtwork::encode_png(
            &charkle_core::media::MediaArtwork::render_svg(
                br##"<svg xmlns="http://www.w3.org/2000/svg" width="120" height="120"><circle cx="60" cy="60" r="36" fill="#2A60E0"/></svg>"##,
                120,
            )
            .expect("render transparent svg"),
        )
        .expect("encode transparent png");
        let alpha_assets = engine
            .ingest(
                vec![CaptureInput::ImageData {
                    data: alpha_png_bytes,
                    suggested_name: "alpha-badge.png".to_string(),
                    source_url: None,
                }],
                None,
                None,
            )
            .await
            .unwrap();
        let alpha_id = alpha_assets[0].id;
        let alpha_req = Request::builder()
            .uri(format!(
                "http://charkle-media.localhost/thumb/{alpha_id}/grid520"
            ))
            .body(Vec::new())
            .unwrap();
        let alpha_res = handle_media_request(&engine, None, &alpha_req);
        assert_eq!(alpha_res.status(), StatusCode::OK);
        assert_eq!(
            alpha_res.headers().get(header::CONTENT_TYPE).unwrap(),
            "image/png"
        );
        assert!(alpha_res.body().starts_with(b"\x89PNG"));
    }

    #[tokio::test]
    async fn proxy_xhs_enforces_https_host_allowlist_and_serves_disk_cache() {
        let tmp = tempdir().unwrap();

        // Missing url parameter -> 400
        let missing_req = Request::builder()
            .uri("http://charkle-media.localhost/proxy-xhs")
            .body(Vec::new())
            .unwrap();
        assert!(is_xhs_proxy_route(&missing_req));
        let missing_res = handle_xhs_proxy_request(tmp.path(), &missing_req).await;
        assert_eq!(missing_res.status(), StatusCode::BAD_REQUEST);

        // Non-HTTPS and non-allowlisted hosts -> 403 Forbidden (SSRF protection)
        for bad_url in [
            "http://sns-webpic-qc.xhscdn.com/photo.webp",
            "https://evil.com/photo.png",
            "https://xhscdn.com.evil.com/photo.png",
            "https://127.0.0.1:41937/api/v1/health",
        ] {
            let encoded =
                url::form_urlencoded::byte_serialize(bad_url.as_bytes()).collect::<String>();
            let req = Request::builder()
                .uri(format!(
                    "http://charkle-media.localhost/proxy-xhs?url={encoded}"
                ))
                .body(Vec::new())
                .unwrap();
            let res = handle_xhs_proxy_request(tmp.path(), &req).await;
            assert_eq!(
                res.status(),
                StatusCode::FORBIDDEN,
                "expected 403 for {bad_url}"
            );
        }

        // Valid allowlisted URL hit in disk cache under data_dir/cache/xhs-proxy/<sha256>.bin -> 200
        let target = "https://sns-webpic-qc.xhscdn.com/cached.png";
        let key = charkle_core::media::xiaohongshu::xhs_proxy_cache_key(target);
        let cache_dir = tmp.path().join("cache").join("xhs-proxy");
        std::fs::create_dir_all(&cache_dir).unwrap();
        let png_payload = b"\x89PNG\r\n\x1a\nXHS_CACHED_BYTES";
        std::fs::write(cache_dir.join(format!("{key}.bin")), png_payload).unwrap();

        let encoded = url::form_urlencoded::byte_serialize(target.as_bytes()).collect::<String>();
        let ok_req = Request::builder()
            .uri(format!(
                "http://charkle-media.localhost/proxy-xhs?url={encoded}"
            ))
            .body(Vec::new())
            .unwrap();
        let ok_res = handle_xhs_proxy_request(tmp.path(), &ok_req).await;
        assert_eq!(ok_res.status(), StatusCode::OK);
        assert_eq!(
            ok_res.headers().get(header::CONTENT_TYPE).unwrap(),
            "image/png"
        );
        assert_eq!(
            ok_res
                .headers()
                .get(header::ACCESS_CONTROL_ALLOW_ORIGIN)
                .unwrap(),
            "http://tauri.localhost"
        );
        // Untrusted cross-origin requests are rejected
        let evil_req = Request::builder()
            .uri(format!(
                "http://charkle-media.localhost/proxy-xhs?url={encoded}"
            ))
            .header(header::ORIGIN, "https://evil.example")
            .body(Vec::new())
            .unwrap();
        let evil_res = handle_xhs_proxy_request(tmp.path(), &evil_req).await;
        assert_eq!(evil_res.status(), StatusCode::FORBIDDEN);
        assert_eq!(
            ok_res.headers().get(header::CACHE_CONTROL).unwrap(),
            "public, max-age=86400"
        );
        assert_eq!(ok_res.body(), png_payload);

        // Complex query parameters (`&`, `=`, `%2B` -> `+`) round-trip through query_pairs cleanly
        let complex_target =
            "https://sns-webpic-qc.xhscdn.com/photo.webp?x=1&sig=abc+def==&fmt=webp";
        let complex_key = charkle_core::media::xiaohongshu::xhs_proxy_cache_key(complex_target);
        let webp_payload = b"RIFF\x10\x00\x00\x00WEBPVP8X_SAMPLE";
        std::fs::write(cache_dir.join(format!("{complex_key}.bin")), webp_payload).unwrap();
        let complex_encoded =
            url::form_urlencoded::byte_serialize(complex_target.as_bytes()).collect::<String>();
        let complex_req = Request::builder()
            .uri(format!(
                "http://charkle-media.localhost/proxy-xhs?url={complex_encoded}"
            ))
            .body(Vec::new())
            .unwrap();
        let complex_res = handle_xhs_proxy_request(tmp.path(), &complex_req).await;
        assert_eq!(complex_res.status(), StatusCode::OK);
        assert_eq!(
            complex_res.headers().get(header::CONTENT_TYPE).unwrap(),
            "image/webp"
        );
        assert_eq!(complex_res.body(), webp_payload);
    }

    #[tokio::test]
    async fn proxy_social_enforces_twimg_allowlist_and_serves_disk_cache() {
        let tmp = tempdir().unwrap();

        let missing_req = Request::builder()
            .uri("http://charkle-media.localhost/proxy-social")
            .body(Vec::new())
            .unwrap();
        assert!(is_social_proxy_route(&missing_req));
        let missing_res = handle_social_proxy_request(tmp.path(), &missing_req).await;
        assert_eq!(missing_res.status(), StatusCode::BAD_REQUEST);

        // Non-HTTPS or non-allowlisted hosts -> 403 Forbidden
        for bad_url in [
            "http://pbs.twimg.com/media/sample.jpg",
            "https://evil.example.com/media/sample.jpg",
            "https://twimg.com.evil.com/media/sample.jpg",
            "https://127.0.0.1:41937/api/v1/health",
        ] {
            let encoded =
                url::form_urlencoded::byte_serialize(bad_url.as_bytes()).collect::<String>();
            let req = Request::builder()
                .uri(format!(
                    "http://charkle-media.localhost/proxy-social?url={encoded}"
                ))
                .body(Vec::new())
                .unwrap();
            let res = handle_social_proxy_request(tmp.path(), &req).await;
            assert_eq!(
                res.status(),
                StatusCode::FORBIDDEN,
                "expected 403 for {bad_url}"
            );
        }

        // Valid pbs.twimg.com URL served from cache under data_dir/cache/social-proxy/
        let target = "https://pbs.twimg.com/media/HDaC5PMa8AAO?format=jpg&name=orig";
        let key = charkle_core::media::resolvers::social_proxy_cache_key(target);
        let cache_dir = tmp.path().join("cache").join("social-proxy");
        std::fs::create_dir_all(&cache_dir).unwrap();
        let jpg_payload = b"\xFF\xD8\xFF\xE0TWITTER_CACHED_BYTES";
        std::fs::write(cache_dir.join(format!("{key}.bin")), jpg_payload).unwrap();

        let encoded = url::form_urlencoded::byte_serialize(target.as_bytes()).collect::<String>();
        let ok_req = Request::builder()
            .uri(format!(
                "http://charkle-media.localhost/proxy-social?url={encoded}"
            ))
            .body(Vec::new())
            .unwrap();
        let ok_res = handle_social_proxy_request(tmp.path(), &ok_req).await;
        assert_eq!(ok_res.status(), StatusCode::OK);
        assert_eq!(
            ok_res.headers().get(header::CONTENT_TYPE).unwrap(),
            "image/jpeg"
        );
        assert_eq!(ok_res.body(), jpg_payload);

        // Valid Douyin image CDN URL served from cache; spoofed Douyin host rejected with 403
        let dy_bad = "https://douyinpic.com.evil.com/img/cover.jpeg";
        let dy_bad_enc =
            url::form_urlencoded::byte_serialize(dy_bad.as_bytes()).collect::<String>();
        let dy_bad_req = Request::builder()
            .uri(format!(
                "http://charkle-media.localhost/proxy-social?url={dy_bad_enc}"
            ))
            .body(Vec::new())
            .unwrap();
        assert_eq!(
            handle_social_proxy_request(tmp.path(), &dy_bad_req)
                .await
                .status(),
            StatusCode::FORBIDDEN
        );

        let dy_target = "https://p3-pc.douyinpic.com/img/sample-cover.webp";
        let dy_key = charkle_core::media::resolvers::social_proxy_cache_key(dy_target);
        let webp_payload = b"RIFF\x24\x00\x00\x00WEBPVP8 DOUYIN_COVER";
        std::fs::write(cache_dir.join(format!("{dy_key}.bin")), webp_payload).unwrap();
        let dy_enc = url::form_urlencoded::byte_serialize(dy_target.as_bytes()).collect::<String>();
        let dy_req = Request::builder()
            .uri(format!(
                "http://charkle-media.localhost/proxy-social?url={dy_enc}"
            ))
            .body(Vec::new())
            .unwrap();
        let dy_res = handle_social_proxy_request(tmp.path(), &dy_req).await;
        assert_eq!(dy_res.status(), StatusCode::OK);
        assert_eq!(
            dy_res.headers().get(header::CONTENT_TYPE).unwrap(),
            "image/webp"
        );
        assert_eq!(dy_res.body(), webp_payload);
    }

    #[tokio::test]
    async fn proxy_video_stream_enforces_https_ssrf_guard_and_range_bounds() {
        let missing_req = Request::builder()
            .uri("http://charkle-media.localhost/proxy-video-stream")
            .body(Vec::new())
            .unwrap();
        assert!(is_video_stream_proxy_route(&missing_req));
        let missing_res = handle_video_stream_proxy_request(&missing_req).await;
        assert_eq!(missing_res.status(), StatusCode::BAD_REQUEST);

        for bad_url in [
            "http://upos-sz-mirrorcos.bilivideo.com/demo.mp4",
            "https://127.0.0.1:41937/api/v1/health",
            "https://localhost/internal.mp4",
            "file:///C:/Windows/win.ini",
        ] {
            let encoded =
                url::form_urlencoded::byte_serialize(bad_url.as_bytes()).collect::<String>();
            let req = Request::builder()
                .uri(format!(
                    "http://charkle-media.localhost/proxy-video-stream?url={encoded}"
                ))
                .body(Vec::new())
                .unwrap();
            let res = handle_video_stream_proxy_request(&req).await;
            assert_eq!(
                res.status(),
                StatusCode::FORBIDDEN,
                "expected 403 for {bad_url}"
            );
        }

        // Open-ended Chromium `<video>` Range requests are bounded to a 2 MiB window;
        // explicit closed DASH segment ranges scale up to 16 MiB so 4K60 segments never truncate.
        assert_eq!(
            charkle_core::media::compute_bounded_upstream_range(Some("bytes=0-")).as_deref(),
            Some("bytes=0-2097151")
        );
        assert_eq!(
            charkle_core::media::compute_bounded_upstream_range(Some("bytes=100-999999999"))
                .as_deref(),
            Some("bytes=100-16777315")
        );

        // Upstream CDN status codes (403/410 expired signed URLs, 416 range, etc.) are preserved
        // rather than collapsed into 502 so Shaka can refresh expired Bilibili URLs cleanly.
        assert_eq!(map_upstream_proxy_status(403), StatusCode::FORBIDDEN);
        assert_eq!(map_upstream_proxy_status(404), StatusCode::NOT_FOUND);
        assert_eq!(map_upstream_proxy_status(410), StatusCode::GONE);
        assert_eq!(
            map_upstream_proxy_status(416),
            StatusCode::RANGE_NOT_SATISFIABLE
        );
        assert_eq!(
            map_upstream_proxy_status(429),
            StatusCode::TOO_MANY_REQUESTS
        );
        assert_eq!(
            map_upstream_proxy_status(503),
            StatusCode::SERVICE_UNAVAILABLE
        );
        assert_eq!(map_upstream_proxy_status(500), StatusCode::BAD_GATEWAY);

        // Proxy error responses echo the validated allowlisted dev origin in ACAO.
        let dev_missing_req = Request::builder()
            .uri("http://charkle-media.localhost/proxy-video-stream")
            .header(header::ORIGIN, "http://localhost:1420")
            .body(Vec::new())
            .unwrap();
        let dev_missing_res = handle_video_stream_proxy_request(&dev_missing_req).await;
        assert_eq!(dev_missing_res.status(), StatusCode::BAD_REQUEST);
        assert_eq!(
            dev_missing_res
                .headers()
                .get(header::ACCESS_CONTROL_ALLOW_ORIGIN)
                .unwrap(),
            "http://localhost:1420"
        );
    }

    #[tokio::test]
    async fn range_requests_never_return_304_expose_headers_and_mark_errors_no_store() {
        let tmp = tempdir().unwrap();
        let engine = Arc::new(LiveCharkleEngine::open(tmp.path()).unwrap());
        let assets = engine
            .ingest(
                vec![CaptureInput::TextSnippet {
                    title: "VideoRangeGuard".to_string(),
                    text: "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ".to_string(),
                    source_url: None,
                }],
                None,
                None,
            )
            .await
            .unwrap();
        let id = assets[0].id;

        // First full request obtains the exact ETag
        let full_req = Request::builder()
            .uri(format!(
                "http://charkle-media.localhost/original/{id}?cachedOnly=1"
            ))
            .body(Vec::new())
            .unwrap();
        let full_res = handle_media_request(&engine, None, &full_req);
        assert_eq!(full_res.status(), StatusCode::OK);
        let etag = full_res
            .headers()
            .get(header::ETAG)
            .unwrap()
            .to_str()
            .unwrap()
            .to_string();
        assert!(full_res
            .headers()
            .get(header::ACCESS_CONTROL_EXPOSE_HEADERS)
            .unwrap()
            .to_str()
            .unwrap()
            .contains("Content-Range"));

        // Non-range conditional request with matching ETag still returns 304
        let cond_req = Request::builder()
            .uri(format!(
                "http://charkle-media.localhost/original/{id}?cachedOnly=1"
            ))
            .header(header::IF_NONE_MATCH, &etag)
            .body(Vec::new())
            .unwrap();
        assert_eq!(
            handle_media_request(&engine, None, &cond_req).status(),
            StatusCode::NOT_MODIFIED
        );

        // Range request with matching ETag MUST return 206 Partial Content (never 304)
        let range_cond_req = Request::builder()
            .uri(format!(
                "http://charkle-media.localhost/original/{id}?cachedOnly=1"
            ))
            .header(header::IF_NONE_MATCH, &etag)
            .header(header::RANGE, "bytes=0-9")
            .body(Vec::new())
            .unwrap();
        let range_res = handle_media_request(&engine, None, &range_cond_req);
        assert_eq!(range_res.status(), StatusCode::PARTIAL_CONTENT);
        assert_eq!(range_res.body(), b"0123456789");
        assert!(range_res
            .headers()
            .get(header::ACCESS_CONTROL_EXPOSE_HEADERS)
            .unwrap()
            .to_str()
            .unwrap()
            .contains("Content-Range"));
        // Serving an original refreshes its active playback lease in LiveCharkleEngine
        assert!(engine.recently_active_original_ids().contains(&id));

        // Error responses MUST send Cache-Control: no-store so WebView2 never caches transient errors
        let err_res = error_response(StatusCode::BAD_GATEWAY, "temporary");
        assert_eq!(
            err_res.headers().get(header::CACHE_CONTROL).unwrap(),
            "no-store"
        );
    }
}
