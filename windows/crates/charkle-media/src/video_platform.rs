//! YouTube & Bilibili video bookmark resolver (zero-download default collection with cover,
//! duration, Bilibili WBI AI summary/outline, YouTube chapters/caption digest) and explicit
//! on-demand MP4 downloader (native progressive MP4 + optional Windows `yt-dlp` fallback).
//!
//! Mirrors `Sources/CharkleCore/Media/VideoPlatformResolver.swift`.

use std::collections::{BTreeMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::{Mutex, OnceLock};
use std::time::{Duration, Instant, SystemTime, UNIX_EPOCH};

use chrono::{DateTime, Utc};
use md5::{Digest as Md5Digest, Md5};
use reqwest::Client;
use serde::{Deserialize, Serialize};
use serde_json::{json, Value};
use url::Url;

use crate::douyin::{DouyinPostResolver, DouyinURLParser, DOUYIN_REFERER};
use crate::error::{CoreError, CoreResult};
use crate::models::core::{
    SocialMediaAttachment, SocialMediaAttachmentKind, SocialPlatform, SocialPostMetadata,
    VideoTechnicalMetadata, WebPageRichMetadata,
};
use crate::resolvers::{ResolvedSocialPost, SocialPostResolver};
use crate::video_auth::{
    build_http_cookie_header, EphemeralCookieFile, VideoAuthPlatform, VideoCookieEntry,
    VideoPlatformAccountStatus,
};
use crate::video_tools::{
    find_ffmpeg_binary, find_js_runtime, find_yt_dlp_binary, probe_video_download_toolchain,
    VideoDownloadToolchainStatus,
};

pub const STREAM_BROWSER_UA: &str = "Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/131.0.0.0 Safari/537.36";
pub const STREAM_IOS_YOUTUBE_UA: &str =
    "com.google.ios.youtube/19.29.1 (iPhone16,2; U; CPU iOS 17_5_1 like Mac OS X;)";
pub const STREAM_ANDROID_YOUTUBE_UA: &str =
    "com.google.android.youtube/19.29.37 (Linux; U; Android 14) gzip";

const BROWSER_UA: &str = STREAM_BROWSER_UA;
const IOS_YOUTUBE_UA: &str = STREAM_IOS_YOUTUBE_UA;
const ANDROID_YOUTUBE_UA: &str = STREAM_ANDROID_YOUTUBE_UA;

/// Direct streaming media candidate (progressive HTTP Range MP4 or adaptive HLS `.m3u8`).
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoDirectStream {
    pub url: String,
    #[serde(default)]
    pub http_headers: BTreeMap<String, String>,
    #[serde(default)]
    pub is_hls: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub height: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub width: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fps: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub codec: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bitrate: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub badge: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub stream_info: Option<VideoTechnicalMetadata>,
}

impl VideoDirectStream {
    pub fn simple(url: String, http_headers: BTreeMap<String, String>, is_hls: bool) -> Self {
        Self {
            url,
            http_headers,
            is_hls,
            id: None,
            label: None,
            height: None,
            width: None,
            fps: None,
            codec: None,
            bitrate: None,
            badge: None,
            stream_info: None,
        }
    }
}

/// Single MPEG-DASH video representation (`SegmentBase` fMP4/WebM) for zero-download MSE playback.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoDashVideoTrack {
    pub id: String,
    pub label: String,
    pub height: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub width: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fps: Option<u32>,
    pub bandwidth: u64,
    pub mime_type: String,
    pub codecs: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub codec_label: Option<String>,
    pub base_url: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub backup_urls: Vec<String>,
    pub init_range: String,
    pub index_range: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub frame_rate: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sar: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub badge: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bilibili_qn: Option<u32>,
}

/// Single MPEG-DASH audio representation paired with `VideoDashVideoTrack`s.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoDashAudioTrack {
    pub id: String,
    pub bandwidth: u64,
    pub mime_type: String,
    pub codecs: String,
    pub base_url: String,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub backup_urls: Vec<String>,
    pub init_range: String,
    pub index_range: String,
}

/// Structured MPEG-DASH descriptor synthesized into an in-memory static `<MPD>` XML on the client
/// after filtering codecs against live `MediaSource.isTypeSupported(...)`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoDashManifest {
    pub duration_ms: u64,
    #[serde(default)]
    pub min_buffer_time_ms: u64,
    #[serde(default)]
    pub http_headers: BTreeMap<String, String>,
    #[serde(default)]
    pub video_tracks: Vec<VideoDashVideoTrack>,
    #[serde(default)]
    pub audio_tracks: Vec<VideoDashAudioTrack>,
}

/// Higher quality tier advertised by the platform that requires sign-in or VIP (`大会员`), surfaced
/// inside the player's quality picker so users can unlock it in place.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoLockedQualityOption {
    pub id: String,
    pub label: String,
    pub height: u32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub fps: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub badge: Option<String>,
    #[serde(default)]
    pub requires_login: bool,
    #[serde(default)]
    pub requires_vip: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bilibili_qn: Option<u32>,
}

/// Official embedded HTML5 player fallback (zero disk download).
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoEmbedPlayer {
    pub url: String,
    pub referer: String,
    pub user_agent: Option<String>,
    pub use_iframe_wrapper: bool,
    pub embed_html: String,
}

/// Zero-download streaming playback descriptor for bookmarked video-site items
/// (YouTube, Bilibili, Vimeo, Dailymotion, Douyin, and generic rich webpages with discovered video streams).
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoStreamPlaybackPlan {
    #[serde(default)]
    pub direct_streams: Vec<VideoDirectStream>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dash_manifest: Option<VideoDashManifest>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub locked_qualities: Vec<VideoLockedQualityOption>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub platform: Option<VideoAuthPlatform>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub account: Option<VideoPlatformAccountStatus>,
    pub embed_player: Option<VideoEmbedPlayer>,
    pub watch_url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video_metadata: Option<VideoTechnicalMetadata>,
}

impl VideoStreamPlaybackPlan {
    pub fn has_playable_source(&self) -> bool {
        !self.direct_streams.is_empty()
            || self
                .dash_manifest
                .as_ref()
                .is_some_and(|m| !m.video_tracks.is_empty())
            || self.embed_player.is_some()
    }
}

/// One selectable download quality option surfaced to the Windows resolution picker UI.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoQualityOption {
    pub id: String,
    pub label: String,
    pub height: u32,
    pub width: Option<u32>,
    pub fps: Option<u32>,
    pub codec: Option<String>,
    pub file_size_bytes: Option<u64>,
    pub format_selector: Option<String>,
    pub bilibili_qn: Option<u32>,
    #[serde(default)]
    pub requires_login: bool,
    #[serde(default)]
    pub requires_vip: bool,
    #[serde(default)]
    pub requires_ffmpeg: bool,
    #[serde(default)]
    pub requires_yt_dlp: bool,
    #[serde(default)]
    pub is_progressive: bool,
    pub badge: Option<String>,
}

/// Full resolution, login-state, and toolchain probe result for a video bookmark or attachment.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoDownloadProbeResult {
    pub platform: Option<VideoAuthPlatform>,
    pub platform_label: String,
    pub title: String,
    pub duration_seconds: Option<f64>,
    pub account: Option<VideoPlatformAccountStatus>,
    pub toolchain: VideoDownloadToolchainStatus,
    #[serde(default)]
    pub options: Vec<VideoQualityOption>,
    pub recommended_option_id: Option<String>,
    pub login_guidance: Option<String>,
    pub engine_guidance: Option<String>,
}

/// Optional user-selected download quality parameters passed from the UI picker to Rust.
#[derive(Debug, Clone, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoDownloadPreference {
    pub quality_id: Option<String>,
    pub max_height: Option<u32>,
    pub format_selector: Option<String>,
    pub bilibili_qn: Option<u32>,
    /// When `Some(true)`, marks the downloaded video as `pinned_offline = true` (permanent local copy).
    /// Defaults to temporary cache (`false` / `None`) so space can be reclaimed manually or via LRU.
    #[serde(default)]
    pub pin_offline: Option<bool>,
}

const MIXIN_KEY_ENC_TAB: [usize; 64] = [
    46, 47, 18, 2, 53, 8, 23, 32, 15, 50, 10, 31, 58, 3, 45, 35, 27, 43, 5, 49, 33, 9, 42, 19, 29,
    28, 14, 39, 12, 38, 41, 13, 37, 48, 7, 16, 24, 55, 40, 61, 26, 17, 0, 1, 60, 51, 30, 4, 22, 25,
    54, 21, 56, 59, 6, 63, 57, 62, 11, 36, 20, 34, 44, 52,
];

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum VideoPlatformReference {
    Youtube {
        video_id: String,
        canonical_url: Url,
    },
    Bilibili {
        bvid: Option<String>,
        aid: Option<i64>,
        short_url: Option<Url>,
        page: Option<u32>,
        canonical_url: Url,
    },
}

impl VideoPlatformReference {
    pub fn platform(&self) -> SocialPlatform {
        match self {
            Self::Youtube { .. } => SocialPlatform::Youtube,
            Self::Bilibili { .. } => SocialPlatform::Bilibili,
        }
    }

    pub fn canonical_url(&self) -> &Url {
        match self {
            Self::Youtube { canonical_url, .. } | Self::Bilibili { canonical_url, .. } => {
                canonical_url
            }
        }
    }

    pub fn dedup_key(&self) -> String {
        match self {
            Self::Youtube { video_id, .. } => format!("yt:{video_id}"),
            Self::Bilibili {
                bvid,
                aid,
                short_url,
                page,
                canonical_url,
            } => {
                let page_suffix = match page {
                    Some(p) if *p > 1 => format!(":p{p}"),
                    _ => String::new(),
                };
                if let Some(bv) = bvid.as_deref().filter(|s| !s.is_empty()) {
                    return format!("bili:{bv}{page_suffix}");
                }
                if let Some(a) = aid {
                    return format!("bili:av{a}{page_suffix}");
                }
                let code = short_url
                    .as_ref()
                    .and_then(|u| u.path_segments()?.rfind(|s| !s.is_empty()))
                    .unwrap_or_else(|| canonical_url.as_str());
                format!("bili:short:{code}")
            }
        }
    }
}

pub struct VideoPlatformURLParser;

impl VideoPlatformURLParser {
    pub fn is_bilibili_media_host(host: Option<&str>) -> bool {
        let Some(raw) = host else { return false };
        let h = raw.trim().to_ascii_lowercase();
        h == "hdslb.com"
            || h.ends_with(".hdslb.com")
            || h == "bilivideo.com"
            || h.ends_with(".bilivideo.com")
            || h == "bilivideo.cn"
            || h.ends_with(".bilivideo.cn")
            || h == "bilibili.com"
            || h.ends_with(".bilibili.com")
    }

    pub fn is_youtube_media_host(host: Option<&str>) -> bool {
        let Some(raw) = host else { return false };
        let h = raw.trim().to_ascii_lowercase();
        h == "ytimg.com"
            || h.ends_with(".ytimg.com")
            || h == "ggpht.com"
            || h.ends_with(".ggpht.com")
    }

    pub fn parse(url: &Url) -> Option<VideoPlatformReference> {
        if !matches!(url.scheme(), "http" | "https") {
            return None;
        }
        let host = url.host_str()?.to_ascii_lowercase();
        let segments: Vec<&str> = url
            .path_segments()
            .map(|segs| segs.filter(|s| !s.is_empty()).collect())
            .unwrap_or_default();

        const YT_HOSTS: &[&str] = &[
            "youtube.com",
            "www.youtube.com",
            "m.youtube.com",
            "music.youtube.com",
            "youtu.be",
            "www.youtu.be",
            "youtube-nocookie.com",
            "www.youtube-nocookie.com",
        ];
        if YT_HOSTS.contains(&host.as_str()) {
            let video_id = Self::extract_youtube_video_id(&host, &segments, url)?;
            let canonical = Url::parse(&format!("https://www.youtube.com/watch?v={video_id}"))
                .unwrap_or_else(|_| url.clone());
            return Some(VideoPlatformReference::Youtube {
                video_id,
                canonical_url: canonical,
            });
        }

        const BILI_HOSTS: &[&str] = &["bilibili.com", "www.bilibili.com", "m.bilibili.com"];
        if BILI_HOSTS.contains(&host.as_str()) {
            let page = url
                .query_pairs()
                .find(|(k, _)| k.eq_ignore_ascii_case("p"))
                .and_then(|(_, v)| v.parse::<u32>().ok())
                .filter(|&p| p > 1);
            let suffix = page.map(|p| format!("?p={p}")).unwrap_or_default();
            for seg in &segments {
                if let Some(bvid) = Self::extract_bvid(seg) {
                    let canonical =
                        Url::parse(&format!("https://www.bilibili.com/video/{bvid}{suffix}"))
                            .unwrap_or_else(|_| url.clone());
                    return Some(VideoPlatformReference::Bilibili {
                        bvid: Some(bvid),
                        aid: None,
                        short_url: None,
                        page,
                        canonical_url: canonical,
                    });
                }
                if let Some(aid) = Self::extract_aid(seg) {
                    let canonical =
                        Url::parse(&format!("https://www.bilibili.com/video/av{aid}{suffix}"))
                            .unwrap_or_else(|_| url.clone());
                    return Some(VideoPlatformReference::Bilibili {
                        bvid: None,
                        aid: Some(aid),
                        short_url: None,
                        page,
                        canonical_url: canonical,
                    });
                }
            }
            // Also recognize Bilibili watch-later / collection / festival URLs carrying `?bvid=` or `?aid=`
            for (k, v) in url.query_pairs() {
                if k.eq_ignore_ascii_case("bvid") {
                    if let Some(bvid) = Self::extract_bvid(&v) {
                        let canonical =
                            Url::parse(&format!("https://www.bilibili.com/video/{bvid}{suffix}"))
                                .unwrap_or_else(|_| url.clone());
                        return Some(VideoPlatformReference::Bilibili {
                            bvid: Some(bvid),
                            aid: None,
                            short_url: None,
                            page,
                            canonical_url: canonical,
                        });
                    }
                } else if k.eq_ignore_ascii_case("aid") || k.eq_ignore_ascii_case("avid") {
                    let aid = Self::extract_aid(&v).or_else(|| {
                        let trimmed = v.trim();
                        (!trimmed.is_empty() && trimmed.bytes().all(|b| b.is_ascii_digit()))
                            .then(|| trimmed.parse::<i64>().ok())
                            .flatten()
                    });
                    if let Some(aid) = aid {
                        let canonical =
                            Url::parse(&format!("https://www.bilibili.com/video/av{aid}{suffix}"))
                                .unwrap_or_else(|_| url.clone());
                        return Some(VideoPlatformReference::Bilibili {
                            bvid: None,
                            aid: Some(aid),
                            short_url: None,
                            page,
                            canonical_url: canonical,
                        });
                    }
                }
            }
            return None;
        }

        const BILI_SHORT_HOSTS: &[&str] =
            &["b23.tv", "www.b23.tv", "bili2233.cn", "www.bili2233.cn"];
        if BILI_SHORT_HOSTS.contains(&host.as_str()) {
            let code = *segments.first()?;
            if code.is_empty() {
                return None;
            }
            if let Some(bvid) = Self::extract_bvid(code) {
                let canonical = Url::parse(&format!("https://www.bilibili.com/video/{bvid}"))
                    .unwrap_or_else(|_| url.clone());
                return Some(VideoPlatformReference::Bilibili {
                    bvid: Some(bvid),
                    aid: None,
                    short_url: Some(url.clone()),
                    page: None,
                    canonical_url: canonical,
                });
            }
            if let Some(aid) = Self::extract_aid(code) {
                let canonical = Url::parse(&format!("https://www.bilibili.com/video/av{aid}"))
                    .unwrap_or_else(|_| url.clone());
                return Some(VideoPlatformReference::Bilibili {
                    bvid: None,
                    aid: Some(aid),
                    short_url: Some(url.clone()),
                    page: None,
                    canonical_url: canonical,
                });
            }
            let canonical =
                Url::parse(&format!("https://b23.tv/{code}")).unwrap_or_else(|_| url.clone());
            return Some(VideoPlatformReference::Bilibili {
                bvid: None,
                aid: None,
                short_url: Some(canonical.clone()),
                page: None,
                canonical_url: canonical,
            });
        }

        None
    }

    pub fn is_valid_youtube_id(raw: &str) -> bool {
        raw.len() == 11
            && raw
                .bytes()
                .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
    }

    fn extract_youtube_video_id(host: &str, segments: &[&str], url: &Url) -> Option<String> {
        if host == "youtu.be" || host == "www.youtu.be" {
            return segments
                .first()
                .copied()
                .filter(|s| Self::is_valid_youtube_id(s))
                .map(str::to_string);
        }
        if let Some((_, v)) = url.query_pairs().find(|(k, _)| k == "v") {
            if Self::is_valid_youtube_id(&v) {
                return Some(v.into_owned());
            }
        }
        if segments.len() >= 2 {
            let prefix = segments[0].to_ascii_lowercase();
            if matches!(prefix.as_str(), "shorts" | "live" | "embed" | "v")
                && Self::is_valid_youtube_id(segments[1])
            {
                return Some(segments[1].to_string());
            }
        }
        None
    }

    pub fn extract_bvid(segment: &str) -> Option<String> {
        let clean = segment.trim_matches('/');
        if clean.len() == 12
            && (clean.starts_with("BV") || clean.starts_with("bv"))
            && clean[2..].bytes().all(|b| b.is_ascii_alphanumeric())
        {
            Some(format!("BV{}", &clean[2..]))
        } else {
            None
        }
    }

    pub fn extract_aid(segment: &str) -> Option<i64> {
        let lower = segment.trim_matches('/').to_ascii_lowercase();
        let digits = lower.strip_prefix("av")?;
        if !digits.is_empty() && digits.bytes().all(|b| b.is_ascii_digit()) {
            digits.parse::<i64>().ok()
        } else {
            None
        }
    }

    /// Returns `true` for dedicated video watch pages across both first-class video platforms
    /// (YouTube, Bilibili) and major generic video sites (Vimeo, Dailymotion, Bilibili Bangumi,
    /// Twitch, Niconico, AcFun, Tencent Video, iQiyi, Youku, TikTok) so universal webpage capture
    /// automatically marks them as video pages even when HTML scraping is restricted.
    pub fn is_known_video_site_url(url: &Url) -> bool {
        if Self::parse(url).is_some() {
            return true;
        }
        if !matches!(url.scheme(), "http" | "https") {
            return false;
        }
        let Some(host) = url.host_str().map(str::to_ascii_lowercase) else {
            return false;
        };
        let segments: Vec<&str> = url
            .path_segments()
            .map(|segs| segs.filter(|s| !s.is_empty()).collect())
            .unwrap_or_default();

        // Bilibili Bangumi / Cheese episode watch pages
        if matches!(
            host.as_str(),
            "bilibili.com" | "www.bilibili.com" | "m.bilibili.com"
        ) && segments.len() >= 3
            && matches!(
                segments[0].to_ascii_lowercase().as_str(),
                "bangumi" | "cheese"
            )
            && segments[1].eq_ignore_ascii_case("play")
        {
            let ep = segments[2].to_ascii_lowercase();
            return ep.starts_with("ep") || ep.starts_with("ss");
        }

        // Vimeo
        if matches!(host.as_str(), "vimeo.com" | "www.vimeo.com") {
            return segments.iter().rev().any(|seg| {
                seg.len() >= 5 && seg.len() <= 14 && seg.bytes().all(|b| b.is_ascii_digit())
            });
        }
        if host == "player.vimeo.com"
            && segments.len() >= 2
            && segments[0].eq_ignore_ascii_case("video")
        {
            return segments[1].bytes().all(|b| b.is_ascii_digit());
        }

        // Dailymotion
        if matches!(
            host.as_str(),
            "dailymotion.com" | "www.dailymotion.com" | "m.dailymotion.com"
        ) && segments.len() >= 2
            && segments[0].eq_ignore_ascii_case("video")
        {
            return !segments[1].is_empty();
        }
        if matches!(host.as_str(), "dai.ly" | "www.dai.ly") {
            return !segments.is_empty();
        }

        // Twitch VODs & clips
        if matches!(host.as_str(), "twitch.tv" | "www.twitch.tv" | "m.twitch.tv")
            && segments.len() >= 2
            && segments[0].eq_ignore_ascii_case("videos")
        {
            return segments[1].bytes().all(|b| b.is_ascii_digit());
        }
        if host == "clips.twitch.tv" {
            return !segments.is_empty();
        }

        // Niconico
        if matches!(
            host.as_str(),
            "nicovideo.jp" | "www.nicovideo.jp" | "sp.nicovideo.jp"
        ) && segments.len() >= 2
            && segments[0].eq_ignore_ascii_case("watch")
        {
            return !segments[1].is_empty();
        }
        if host == "nico.ms" {
            return segments.first().is_some_and(|s| {
                let l = s.to_ascii_lowercase();
                l.starts_with("sm") || l.starts_with("nm") || l.starts_with("so")
            });
        }

        // AcFun
        if matches!(host.as_str(), "acfun.cn" | "www.acfun.cn" | "m.acfun.cn")
            && segments.len() >= 2
            && segments[0].eq_ignore_ascii_case("v")
        {
            return segments[1].to_ascii_lowercase().starts_with("ac");
        }

        // Tencent Video / iQiyi / Youku
        if host == "v.qq.com"
            && segments.len() >= 2
            && segments[0].eq_ignore_ascii_case("x")
            && matches!(segments[1].to_ascii_lowercase().as_str(), "cover" | "page")
        {
            return true;
        }
        if matches!(host.as_str(), "iqiyi.com" | "www.iqiyi.com" | "m.iqiyi.com")
            && segments
                .first()
                .is_some_and(|s| s.to_ascii_lowercase().starts_with("v_"))
        {
            return true;
        }
        if host == "v.youku.com"
            && segments
                .first()
                .is_some_and(|s| s.eq_ignore_ascii_case("v_show"))
        {
            return true;
        }

        // TikTok video
        if matches!(
            host.as_str(),
            "tiktok.com" | "www.tiktok.com" | "m.tiktok.com"
        ) && segments.iter().any(|s| s.eq_ignore_ascii_case("video"))
        {
            return true;
        }

        false
    }
}

#[derive(Clone)]
struct CachedWbiKeys {
    img_key: String,
    sub_key: String,
    fetched_at: Instant,
}

static WBI_CACHE: OnceLock<Mutex<Option<CachedWbiKeys>>> = OnceLock::new();

#[derive(Debug, Clone)]
pub struct BilibiliViewInfo {
    pub bvid: String,
    pub aid: i64,
    pub cid: i64,
    pub title: String,
    pub desc: String,
    pub cover_url: Option<Url>,
    pub duration_seconds: f64,
    pub dimension: Option<(u32, u32)>,
    pub published_date_text: Option<String>,
    pub owner_name: String,
    pub owner_mid: i64,
    pub owner_face_url: Option<Url>,
    pub view_count: Option<i64>,
    pub like_count: Option<i64>,
    pub reply_count: Option<i64>,
    pub share_count: Option<i64>,
}

#[derive(Debug, Clone, Copy)]
enum YouTubeClientProfile {
    Ios,
    Android,
    TvEmbedded,
}

impl YouTubeClientProfile {
    fn client_context(self) -> Value {
        match self {
            Self::Ios => json!({
                "clientName": "IOS",
                "clientVersion": "19.29.1",
                "deviceMake": "Apple",
                "deviceModel": "iPhone16,2",
                "osName": "iPhone",
                "osVersion": "17.5.1.21F90",
                "hl": "zh-CN",
                "gl": "US"
            }),
            Self::Android => json!({
                "clientName": "ANDROID",
                "clientVersion": "19.29.37",
                "androidSdkVersion": 34,
                "hl": "zh-CN",
                "gl": "US"
            }),
            Self::TvEmbedded => json!({
                "clientName": "TVHTML5_SIMPLY_EMBEDDED_PLAYER",
                "clientVersion": "2.0",
                "hl": "zh-CN",
                "gl": "US"
            }),
        }
    }

    fn user_agent(self) -> &'static str {
        match self {
            Self::Ios => IOS_YOUTUBE_UA,
            Self::Android => ANDROID_YOUTUBE_UA,
            Self::TvEmbedded => BROWSER_UA,
        }
    }
}

type ProxyKeyedClient = OnceLock<Mutex<Option<(String, Client)>>>;

static API_CLIENT: ProxyKeyedClient = OnceLock::new();
static AUTH_API_CLIENT: ProxyKeyedClient = OnceLock::new();
static DOWNLOAD_CLIENT: ProxyKeyedClient = OnceLock::new();
static MANUAL_REDIRECT_DOWNLOAD_CLIENT: ProxyKeyedClient = OnceLock::new();
static STREAM_PROXY_CLIENT: ProxyKeyedClient = OnceLock::new();

fn cached_proxy_client(
    slot: &ProxyKeyedClient,
    build: impl FnOnce() -> Option<Client>,
) -> Option<Client> {
    let sig = crate::net_safety::configured_proxy_signature();
    let mutex = slot.get_or_init(|| Mutex::new(None));
    if let Ok(guard) = mutex.lock() {
        if let Some((ref cached_sig, ref client)) = *guard {
            if cached_sig == &sig {
                return Some(client.clone());
            }
        }
    }
    let built = build()?;
    if let Ok(mut guard) = mutex.lock() {
        *guard = Some((sig, built.clone()));
    }
    Some(built)
}

struct BoundedCommandOutput {
    status: std::process::ExitStatus,
    stdout: Vec<u8>,
    stderr: Vec<u8>,
}

#[derive(Debug)]
enum BoundedCommandError {
    Spawn(std::io::Error),
    Timeout,
    Wait(std::io::Error),
}

async fn drain_pipe_bounded<R: tokio::io::AsyncRead + Unpin>(
    mut reader: R,
    max_bytes: usize,
) -> Vec<u8> {
    use tokio::io::AsyncReadExt;

    let mut buf = Vec::with_capacity(max_bytes.min(8192));
    let mut chunk = vec![0u8; 8192].into_boxed_slice();
    loop {
        match reader.read(&mut chunk).await {
            Ok(0) | Err(_) => break,
            Ok(n) => {
                if buf.len() < max_bytes {
                    let keep = (max_bytes - buf.len()).min(n);
                    buf.extend_from_slice(&chunk[..keep]);
                }
            }
        }
    }
    buf
}

async fn run_command_bounded(
    mut cmd: tokio::process::Command,
    timeout: Duration,
    max_stdout_bytes: u64,
    max_stderr_bytes: u64,
) -> Result<BoundedCommandOutput, BoundedCommandError> {
    cmd.kill_on_drop(true)
        .stdout(if max_stdout_bytes > 0 {
            std::process::Stdio::piped()
        } else {
            std::process::Stdio::null()
        })
        .stderr(if max_stderr_bytes > 0 {
            std::process::Stdio::piped()
        } else {
            std::process::Stdio::null()
        });
    #[cfg(target_os = "windows")]
    {
        const CREATE_NO_WINDOW: u32 = 0x0800_0000;
        cmd.creation_flags(CREATE_NO_WINDOW);
    }

    let mut child = cmd.spawn().map_err(BoundedCommandError::Spawn)?;
    let stdout_pipe = child.stdout.take();
    let stderr_pipe = child.stderr.take();
    let max_out = usize::try_from(max_stdout_bytes).unwrap_or(usize::MAX);
    let max_err = usize::try_from(max_stderr_bytes).unwrap_or(usize::MAX);

    let read_stdout = async move {
        match stdout_pipe {
            Some(out) => drain_pipe_bounded(out, max_out).await,
            None => Vec::new(),
        }
    };
    let read_stderr = async move {
        match stderr_pipe {
            Some(err) => drain_pipe_bounded(err, max_err).await,
            None => Vec::new(),
        }
    };

    let io_and_wait = async {
        let (stdout, stderr, status) = tokio::join!(read_stdout, read_stderr, child.wait());
        status.map(|st| BoundedCommandOutput {
            status: st,
            stdout,
            stderr,
        })
    };

    match tokio::time::timeout(timeout, io_and_wait).await {
        Ok(Ok(output)) => Ok(output),
        Ok(Err(e)) => Err(BoundedCommandError::Wait(e)),
        Err(_) => {
            let _ = child.kill().await;
            let _ = child.wait().await;
            Err(BoundedCommandError::Timeout)
        }
    }
}

fn is_valid_bilibili_video_id(raw: &str) -> bool {
    let trimmed = raw.trim();
    if trimmed.len() >= 12
        && trimmed.len() <= 20
        && (trimmed.starts_with("BV") || trimmed.starts_with("bv"))
        && trimmed[2..].chars().all(|c| c.is_ascii_alphanumeric())
    {
        return true;
    }
    if trimmed.len() >= 3
        && trimmed.len() <= 20
        && (trimmed.starts_with("av") || trimmed.starts_with("AV"))
        && trimmed[2..].chars().all(|c| c.is_ascii_digit())
    {
        return true;
    }
    false
}

fn apply_yt_dlp_js_runtime(cmd: &mut tokio::process::Command) {
    if let Some((kind, path)) = find_js_runtime() {
        cmd.arg("--js-runtimes")
            .arg(format!("{kind}:{}", path.display()));
    }
}

pub struct VideoPlatformResolver;

impl VideoPlatformResolver {
    fn api_client() -> Option<Client> {
        cached_proxy_client(&API_CLIENT, || {
            Client::builder()
                .timeout(Duration::from_secs(12))
                .user_agent(BROWSER_UA)
                .dns_resolver(crate::net_safety::public_dns_resolver())
                .redirect(crate::net_safety::public_redirect_policy(8, false))
                .build()
                .ok()
        })
    }

    fn authenticated_api_client() -> Option<Client> {
        cached_proxy_client(&AUTH_API_CLIENT, || {
            Client::builder()
                .timeout(Duration::from_secs(12))
                .user_agent(BROWSER_UA)
                .dns_resolver(crate::net_safety::public_dns_resolver())
                .redirect(crate::net_safety::same_origin_no_downgrade_redirect_policy(
                    4,
                ))
                .build()
                .ok()
        })
    }

    fn download_client() -> Option<Client> {
        cached_proxy_client(&DOWNLOAD_CLIENT, || {
            Client::builder()
                .timeout(Duration::from_secs(240))
                .user_agent(BROWSER_UA)
                .dns_resolver(crate::net_safety::public_dns_resolver())
                .redirect(crate::net_safety::public_redirect_policy(8, false))
                .build()
                .ok()
        })
    }

    fn manual_redirect_download_client() -> Option<Client> {
        cached_proxy_client(&MANUAL_REDIRECT_DOWNLOAD_CLIENT, || {
            Client::builder()
                .timeout(Duration::from_secs(240))
                .user_agent(BROWSER_UA)
                .dns_resolver(crate::net_safety::public_dns_resolver())
                .redirect(reqwest::redirect::Policy::none())
                .build()
                .ok()
        })
    }

    fn stream_proxy_client() -> Option<Client> {
        cached_proxy_client(&STREAM_PROXY_CLIENT, || {
            Client::builder()
                .connect_timeout(Duration::from_secs(5))
                .timeout(Duration::from_secs(20))
                .pool_max_idle_per_host(8)
                .dns_resolver(crate::net_safety::public_dns_resolver())
                .redirect(crate::net_safety::public_redirect_policy(6, true))
                .build()
                .ok()
        })
    }

    /// Strips noisy video-platform suffixes appended to browser tab `<title>` strings
    /// (e.g. `_哔哩哔哩_bilibili`, ` - YouTube`).
    pub fn strip_video_site_title_suffix(platform: SocialPlatform, raw: &str) -> String {
        let mut s = raw.trim().to_string();
        match platform {
            SocialPlatform::Bilibili => {
                const SUFFIXES: &[&str] = &[
                    "_哔哩哔哩 (゜-゜)つロ 干杯~-bilibili",
                    "_哔哩哔哩_bilibili",
                    "-哔哩哔哩_bilibili",
                    " - 哔哩哔哩",
                    "_哔哩哔哩",
                    "_bilibili",
                    " - bilibili",
                    "-bilibili",
                ];
                loop {
                    let lower = s.to_ascii_lowercase();
                    let mut stripped = false;
                    for suf in SUFFIXES {
                        if lower.ends_with(&suf.to_ascii_lowercase()) && s.len() > suf.len() {
                            s.truncate(s.len() - suf.len());
                            s = s.trim_end_matches([' ', '-', '_', '·']).to_string();
                            stripped = true;
                            break;
                        }
                    }
                    if !stripped {
                        break;
                    }
                }
            }
            SocialPlatform::Youtube => {
                let lower = s.to_ascii_lowercase();
                if lower.ends_with(" - youtube") && s.len() > " - youtube".len() {
                    s.truncate(s.len() - " - youtube".len());
                    s = s.trim().to_string();
                }
            }
            _ => {}
        }
        s
    }

    /// Synthesizes a valid video-bookmark `ResolvedSocialPost` when live API/HTML enrichment
    /// fails (offline, rate-limited, or blocked) so recognized Bilibili / YouTube URLs NEVER
    /// degrade into generic `WEB` webpage screenshots and still support zero-download inline
    /// playback and one-click refresh.
    pub fn build_fallback_post(
        reference: &VideoPlatformReference,
        preferred_title: Option<&str>,
    ) -> ResolvedSocialPost {
        let platform = reference.platform();
        let canonical = reference.canonical_url().to_string();
        let clean_title = preferred_title
            .map(|t| Self::strip_video_site_title_suffix(platform.clone(), t))
            .filter(|t| !t.is_empty());

        match reference {
            VideoPlatformReference::Bilibili { bvid, aid, .. } => {
                let vid = bvid
                    .as_deref()
                    .filter(|s| !s.is_empty())
                    .map(str::to_string)
                    .or_else(|| aid.map(|a| format!("av{a}")));
                let attachment = SocialMediaAttachment::new(
                    SocialMediaAttachmentKind::Video,
                    canonical.clone(),
                    None,
                );
                let metadata = SocialPostMetadata {
                    platform: SocialPlatform::Bilibili,
                    author_name: String::new(),
                    author_handle: "bilibili".to_string(),
                    author_avatar_url: None,
                    published_at_text: None,
                    body_text: String::new(),
                    quoted_author: None,
                    quoted_text: None,
                    article_title: clean_title,
                    media_urls: Vec::new(),
                    media_thumbnail_urls: Vec::new(),
                    attachments: vec![attachment],
                    has_video: true,
                    video_url: Some(canonical.clone()),
                    reply_count: None,
                    repost_count: None,
                    like_count: None,
                    view_count: None,
                    original_url: canonical,
                    media_fetch_failed: false,
                    video_duration_seconds: None,
                    video_summary: None,
                    video_outline: Vec::new(),
                    video_id: vid,
                    video_cid: None,
                };
                ResolvedSocialPost {
                    metadata,
                    primary_media_download_url: None,
                    primary_media_kind: None,
                    primary_thumbnail_url: None,
                    extracted_tags: Vec::new(),
                }
            }
            VideoPlatformReference::Youtube { video_id, .. } => {
                let cover = format!("https://i.ytimg.com/vi/{video_id}/hqdefault.jpg");
                let attachment = SocialMediaAttachment::new(
                    SocialMediaAttachmentKind::Video,
                    canonical.clone(),
                    Some(cover.clone()),
                );
                let metadata = SocialPostMetadata {
                    platform: SocialPlatform::Youtube,
                    author_name: String::new(),
                    author_handle: "youtube".to_string(),
                    author_avatar_url: None,
                    published_at_text: None,
                    body_text: String::new(),
                    quoted_author: None,
                    quoted_text: None,
                    article_title: clean_title,
                    media_urls: vec![cover.clone()],
                    media_thumbnail_urls: vec![cover.clone()],
                    attachments: vec![attachment],
                    has_video: true,
                    video_url: Some(canonical.clone()),
                    reply_count: None,
                    repost_count: None,
                    like_count: None,
                    view_count: None,
                    original_url: canonical,
                    media_fetch_failed: false,
                    video_duration_seconds: None,
                    video_summary: None,
                    video_outline: Vec::new(),
                    video_id: Some(video_id.clone()),
                    video_cid: None,
                };
                ResolvedSocialPost {
                    metadata,
                    primary_media_download_url: None,
                    primary_media_kind: None,
                    primary_thumbnail_url: Some(cover),
                    extracted_tags: Vec::new(),
                }
            }
        }
    }

    // MARK: - 1. Default Metadata + Cover + Video Summary Resolution (ZERO Video Download)

    pub async fn resolve(reference: &VideoPlatformReference) -> Option<ResolvedSocialPost> {
        match reference {
            VideoPlatformReference::Bilibili {
                bvid,
                aid,
                short_url,
                page,
                canonical_url,
            } => {
                Self::resolve_bilibili(bvid.clone(), *aid, short_url.as_ref(), *page, canonical_url)
                    .await
            }
            VideoPlatformReference::Youtube {
                video_id,
                canonical_url,
            } => Self::resolve_youtube(video_id, canonical_url).await,
        }
    }

    async fn resolve_bilibili(
        mut bvid: Option<String>,
        mut aid: Option<i64>,
        short_url: Option<&Url>,
        mut page: Option<u32>,
        fallback_canonical: &Url,
    ) -> Option<ResolvedSocialPost> {
        if bvid.is_none() && aid.is_none() {
            if let Some(su) = short_url {
                if let Some(expanded) = Self::expand_short_redirect(su).await {
                    if let Some(VideoPlatformReference::Bilibili {
                        bvid: rbv,
                        aid: raid,
                        page: rpage,
                        ..
                    }) = VideoPlatformURLParser::parse(&expanded)
                    {
                        bvid = rbv;
                        aid = raid;
                        page = page.or(rpage);
                    }
                }
            }
        }

        let suffix = page
            .filter(|&p| p > 1)
            .map(|p| format!("?p={p}"))
            .unwrap_or_default();
        let fallback_ref = VideoPlatformReference::Bilibili {
            bvid: bvid.clone(),
            aid,
            short_url: short_url.cloned(),
            page,
            canonical_url: bvid
                .as_deref()
                .and_then(|bv| {
                    Url::parse(&format!("https://www.bilibili.com/video/{bv}{suffix}")).ok()
                })
                .or_else(|| {
                    aid.and_then(|a| {
                        Url::parse(&format!("https://www.bilibili.com/video/av{a}{suffix}")).ok()
                    })
                })
                .unwrap_or_else(|| fallback_canonical.clone()),
        };

        if bvid.is_none() && aid.is_none() {
            return Some(Self::build_fallback_post(&fallback_ref, None));
        }

        // Tier 1: Official JSON API (`x/web-interface/view`)
        // Tier 2: Desktop HTML page (`window.__INITIAL_STATE__` + `<meta itemprop="image|name">`)
        // Tier 3: Structural Bilibili video fallback (never degrades into a `WEB` webpage card)
        let info = match Self::fetch_bilibili_view_info(bvid.as_deref(), aid, page, None).await {
            Some(v) => v,
            None => {
                match Self::fetch_bilibili_view_info_from_html(bvid.as_deref(), aid, page).await {
                    Some(v) => v,
                    None => return Some(Self::build_fallback_post(&fallback_ref, None)),
                }
            }
        };
        let canonical_url = Url::parse(&format!(
            "https://www.bilibili.com/video/{}{suffix}",
            info.bvid
        ))
        .unwrap_or_else(|_| fallback_canonical.clone());

        let (ai_summary, ai_outline) =
            Self::fetch_bilibili_ai_summary(&info.bvid, info.cid, info.owner_mid).await;
        let desc_chapters = Self::extract_timestamp_chapters(&info.desc);
        let final_outline = if !ai_outline.is_empty() {
            ai_outline
        } else {
            desc_chapters
        };

        let cover_str = info.cover_url.as_ref().map(|u| u.as_str().to_string());
        let attachment = SocialMediaAttachment::new(
            SocialMediaAttachmentKind::Video,
            canonical_url.as_str(),
            cover_str.clone(),
        );

        let metadata = SocialPostMetadata {
            platform: SocialPlatform::Bilibili,
            author_name: info.owner_name,
            author_handle: if info.owner_mid > 0 {
                format!("UP {}", info.owner_mid)
            } else {
                "bilibili".to_string()
            },
            author_avatar_url: info.owner_face_url.map(|u| u.to_string()),
            published_at_text: info.published_date_text,
            body_text: info.desc,
            quoted_author: None,
            quoted_text: None,
            article_title: Some(info.title),
            media_urls: cover_str.clone().into_iter().collect(),
            media_thumbnail_urls: cover_str.into_iter().collect(),
            attachments: vec![attachment],
            has_video: true,
            video_url: Some(canonical_url.to_string()),
            reply_count: info.reply_count,
            repost_count: info.share_count,
            like_count: info.like_count,
            view_count: info.view_count,
            original_url: canonical_url.to_string(),
            media_fetch_failed: false,
            video_duration_seconds: (info.duration_seconds > 0.0).then_some(info.duration_seconds),
            video_summary: ai_summary,
            video_outline: final_outline,
            video_id: Some(info.bvid),
            video_cid: (info.cid > 0).then_some(info.cid),
        };

        // STRICT ZERO-DOWNLOAD DEFAULT CONTRACT: leave primary_media_download_url = None
        Some(ResolvedSocialPost {
            metadata,
            primary_media_download_url: None,
            primary_media_kind: None,
            primary_thumbnail_url: info.cover_url.map(|u| u.to_string()),
            extracted_tags: Vec::new(),
        })
    }

    /// Parses Bilibili video metadata offline from a desktop video HTML page (`window.__INITIAL_STATE__`
    /// `videoData` or `<meta itemprop="name|image|description">` / `<title>`), used as Tier 2 fallback
    /// whenever `api.bilibili.com/x/web-interface/view` is rate-limited or unreachable.
    pub fn parse_bilibili_html_fallback(
        html: &str,
        fallback_bvid: Option<&str>,
        fallback_aid: Option<i64>,
        page: Option<u32>,
    ) -> Option<BilibiliViewInfo> {
        if let Some(state_val) = extract_bilibili_initial_state_json(html) {
            if let Some(info) = state_val
                .get("videoData")
                .and_then(Value::as_object)
                .and_then(|vd| {
                    Self::parse_bilibili_view_object(vd, fallback_bvid, fallback_aid, page)
                })
            {
                return Some(info);
            }
        }

        let doc = scraper::Html::parse_document(html);
        let pick_meta = |selectors: &[&str]| -> Option<String> {
            for sel_str in selectors {
                if let Ok(sel) = scraper::Selector::parse(sel_str) {
                    if let Some(val) = doc
                        .select(&sel)
                        .filter_map(|el| el.value().attr("content"))
                        .map(str::trim)
                        .find(|s| !s.is_empty())
                    {
                        return Some(val.to_string());
                    }
                }
            }
            None
        };

        let raw_title = pick_meta(&[
            r#"meta[itemprop="name"]"#,
            r#"meta[property="og:title"]"#,
            r#"meta[name="title"]"#,
        ])
        .or_else(|| {
            scraper::Selector::parse("title").ok().and_then(|sel| {
                doc.select(&sel)
                    .next()
                    .map(|el| el.text().collect::<String>())
            })
        });
        let clean_title = raw_title
            .as_deref()
            .map(|t| Self::strip_video_site_title_suffix(SocialPlatform::Bilibili, t))
            .filter(|t| !t.is_empty());

        let cover_url = pick_meta(&[
            r#"meta[itemprop="image"]"#,
            r#"meta[property="og:image"]"#,
            r#"meta[property="og:image:secure_url"]"#,
        ])
        .and_then(|raw| normalized_https_url(Some(&raw)));

        if clean_title.is_none() && cover_url.is_none() {
            return None;
        }

        let desc = pick_meta(&[
            r#"meta[itemprop="description"]"#,
            r#"meta[property="og:description"]"#,
            r#"meta[name="description"]"#,
        ])
        .unwrap_or_default();
        let owner_name = pick_meta(&[r#"meta[itemprop="author"]"#, r#"meta[name="author"]"#])
            .unwrap_or_else(|| "B站 UP 主".to_string());

        let resolved_bvid = fallback_bvid
            .filter(|s| !s.is_empty())
            .map(str::to_string)
            .or_else(|| fallback_aid.map(|a| format!("av{a}")))
            .unwrap_or_default();

        Some(BilibiliViewInfo {
            title: clean_title.unwrap_or_else(|| resolved_bvid.clone()),
            bvid: resolved_bvid,
            aid: fallback_aid.unwrap_or(0),
            cid: 0,
            desc,
            cover_url,
            duration_seconds: 0.0,
            dimension: None,
            published_date_text: None,
            owner_name,
            owner_mid: 0,
            owner_face_url: None,
            view_count: None,
            like_count: None,
            reply_count: None,
            share_count: None,
        })
    }

    async fn fetch_bilibili_view_info_from_html(
        bvid: Option<&str>,
        aid: Option<i64>,
        page: Option<u32>,
    ) -> Option<BilibiliViewInfo> {
        let target = if let Some(bv) = bvid.filter(|s| !s.is_empty()) {
            format!("https://www.bilibili.com/video/{bv}/")
        } else {
            let a = aid?;
            format!("https://www.bilibili.com/video/av{a}/")
        };
        let url = Url::parse(&target).ok()?;
        let client = Self::api_client()?;
        let mut resp = client
            .get(url)
            .header(
                "Accept",
                "text/html,application/xhtml+xml,application/xml;q=0.9,*/*;q=0.8",
            )
            .header("Accept-Language", "zh-CN,zh;q=0.9,en;q=0.7")
            .header("Referer", "https://www.bilibili.com/")
            .send()
            .await
            .ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let content_type = resp
            .headers()
            .get(reqwest::header::CONTENT_TYPE)
            .and_then(|v| v.to_str().ok())
            .map(String::from);
        let bytes = crate::net_safety::read_bounded_bytes(&mut resp, 2 * 1024 * 1024)
            .await
            .ok()?;
        let html =
            crate::resolvers::WebBookmarkResolver::decode_html(&bytes, content_type.as_deref());
        Self::parse_bilibili_html_fallback(&html, bvid, aid, page)
    }

    fn parse_bilibili_view_object(
        info: &serde_json::Map<String, Value>,
        bvid: Option<&str>,
        aid: Option<i64>,
        page: Option<u32>,
    ) -> Option<BilibiliViewInfo> {
        let resolved_bvid = info
            .get("bvid")
            .and_then(Value::as_str)
            .map(str::to_string)
            .or_else(|| bvid.map(str::to_string))
            .unwrap_or_default();
        let resolved_aid = parse_i64(info.get("aid")).or(aid).unwrap_or(0);
        let mut resolved_cid = parse_i64(info.get("cid")).unwrap_or(0);
        let mut resolved_dur = parse_i64(info.get("duration")).unwrap_or(0) as f64;

        let parse_dim = |obj: Option<&Value>| -> Option<(u32, u32)> {
            let dim = obj?.as_object()?;
            let w = parse_i64(dim.get("width"))
                .and_then(|v| u32::try_from(v).ok())
                .filter(|&v| v > 0)?;
            let h = parse_i64(dim.get("height"))
                .and_then(|v| u32::try_from(v).ok())
                .filter(|&v| v > 0)?;
            let rotate = parse_i64(dim.get("rotate")).unwrap_or(0);
            if rotate == 1 {
                Some((h, w))
            } else {
                Some((w, h))
            }
        };

        let mut resolved_dimension = parse_dim(info.get("dimension"));

        if let Some(target_page) = page.filter(|&p| p > 1) {
            if let Some(pages) = info.get("pages").and_then(Value::as_array) {
                if let Some(matched) = pages
                    .iter()
                    .find(|p| parse_i64(p.get("page")) == Some(i64::from(target_page)))
                {
                    if let Some(pcid) = parse_i64(matched.get("cid")) {
                        resolved_cid = pcid;
                    }
                    if let Some(pdur) = parse_i64(matched.get("duration")).filter(|&d| d > 0) {
                        resolved_dur = pdur as f64;
                    }
                    if let Some(pdim) = parse_dim(matched.get("dimension")) {
                        resolved_dimension = Some(pdim);
                    }
                }
            }
        }

        let title = info
            .get("title")
            .and_then(Value::as_str)
            .map(str::trim)
            .unwrap_or("")
            .to_string();
        if title.is_empty() && resolved_bvid.is_empty() && resolved_aid == 0 {
            return None;
        }
        let raw_desc = info
            .get("desc")
            .and_then(Value::as_str)
            .map(str::trim)
            .unwrap_or("");
        let clean_desc = if raw_desc == "-" {
            String::new()
        } else {
            raw_desc.to_string()
        };
        let cover_url = normalized_https_url(info.get("pic").and_then(Value::as_str));

        let owner = info.get("owner").and_then(Value::as_object);
        let owner_name = owner
            .and_then(|o| o.get("name"))
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("B站 UP 主")
            .to_string();
        let owner_mid = owner.and_then(|o| parse_i64(o.get("mid"))).unwrap_or(0);
        let owner_face_url =
            normalized_https_url(owner.and_then(|o| o.get("face")).and_then(Value::as_str));

        let stat = info.get("stat").and_then(Value::as_object);
        let pub_date_text = parse_i64(info.get("pubdate"))
            .filter(|&ts| ts > 0)
            .and_then(|ts| DateTime::<Utc>::from_timestamp(ts, 0))
            .map(|dt| dt.format("%Y-%m-%d").to_string());

        let final_bvid = if resolved_bvid.is_empty() {
            format!("av{resolved_aid}")
        } else {
            resolved_bvid
        };

        Some(BilibiliViewInfo {
            bvid: final_bvid.clone(),
            aid: resolved_aid,
            cid: resolved_cid,
            title: if title.is_empty() { final_bvid } else { title },
            desc: clean_desc,
            cover_url,
            duration_seconds: resolved_dur,
            dimension: resolved_dimension,
            published_date_text: pub_date_text,
            owner_name,
            owner_mid,
            owner_face_url,
            view_count: stat.and_then(|s| parse_i64(s.get("view"))),
            like_count: stat.and_then(|s| parse_i64(s.get("like"))),
            reply_count: stat.and_then(|s| parse_i64(s.get("reply"))),
            share_count: stat.and_then(|s| parse_i64(s.get("share"))),
        })
    }

    async fn fetch_bilibili_view_info(
        bvid: Option<&str>,
        aid: Option<i64>,
        page: Option<u32>,
        cookie_header: Option<&str>,
    ) -> Option<BilibiliViewInfo> {
        let mut url = Url::parse("https://api.bilibili.com/x/web-interface/view").ok()?;
        if let Some(bv) = bvid.filter(|s| !s.is_empty()) {
            url.query_pairs_mut().append_pair("bvid", bv);
        } else {
            let a = aid?;
            url.query_pairs_mut().append_pair("aid", &a.to_string());
        }

        let client = if cookie_header.is_some() {
            Self::authenticated_api_client()?
        } else {
            Self::api_client()?
        };
        let mut req = client
            .get(url)
            .header("Referer", "https://www.bilibili.com/");
        if let Some(ck) = cookie_header.filter(|s| !s.is_empty()) {
            req = req.header("Cookie", ck);
        }
        let mut resp = req.send().await.ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let root: Value = crate::net_safety::read_bounded_json(&mut resp, 2 * 1024 * 1024)
            .await
            .ok()?;
        if root.get("code").and_then(Value::as_i64) != Some(0) {
            return None;
        }
        let info = root.get("data")?.as_object()?;
        Self::parse_bilibili_view_object(info, bvid, aid, page)
    }

    async fn fetch_wbi_keys() -> Option<(String, String)> {
        let cache = WBI_CACHE.get_or_init(|| Mutex::new(None));
        if let Ok(guard) = cache.lock() {
            if let Some(ref entry) = *guard {
                if entry.fetched_at.elapsed() < Duration::from_secs(1800) {
                    return Some((entry.img_key.clone(), entry.sub_key.clone()));
                }
            }
        }

        let mut resp = Self::api_client()?
            .get("https://api.bilibili.com/x/web-interface/nav")
            .header("Referer", "https://www.bilibili.com/")
            .send()
            .await
            .ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let root: Value = crate::net_safety::read_bounded_json(&mut resp, 512 * 1024)
            .await
            .ok()?;
        let wbi_img = root.get("data")?.get("wbi_img")?.as_object()?;
        let img_url = wbi_img.get("img_url")?.as_str()?;
        let sub_url = wbi_img.get("sub_url")?.as_str()?;
        let extract_stem = |raw: &str| -> Option<String> {
            let u = Url::parse(raw).ok()?;
            let last = u.path_segments()?.next_back()?;
            let stem = last.rsplit_once('.').map(|(s, _)| s).unwrap_or(last);
            (!stem.is_empty()).then(|| stem.to_string())
        };
        let img_key = extract_stem(img_url)?;
        let sub_key = extract_stem(sub_url)?;

        if let Ok(mut guard) = cache.lock() {
            *guard = Some(CachedWbiKeys {
                img_key: img_key.clone(),
                sub_key: sub_key.clone(),
                fetched_at: Instant::now(),
            });
        }
        Some((img_key, sub_key))
    }

    /// Computes Bilibili WBI `wts` + `w_rid` (MD5) signed query pairs.
    pub fn sign_bilibili_wbi(
        params: &BTreeMap<String, String>,
        img_key: &str,
        sub_key: &str,
        timestamp: i64,
    ) -> Vec<(String, String)> {
        let combined: Vec<char> = format!("{img_key}{sub_key}").chars().collect();
        let mut mixin = String::with_capacity(32);
        for &idx in &MIXIN_KEY_ENC_TAB {
            if let Some(&ch) = combined.get(idx) {
                mixin.push(ch);
                if mixin.len() == 32 {
                    break;
                }
            }
        }

        let mut working = params.clone();
        working.insert("wts".to_string(), timestamp.to_string());

        let mut encoded_pairs = Vec::with_capacity(working.len());
        let mut out = Vec::with_capacity(working.len() + 1);
        for (k, v) in working {
            let filtered: String = v
                .chars()
                .filter(|c| !matches!(c, '!' | '\'' | '(' | ')' | '*'))
                .collect();
            encoded_pairs.push(format!(
                "{}={}",
                wbi_percent_encode(&k),
                wbi_percent_encode(&filtered)
            ));
            out.push((k, filtered));
        }

        let query_string = encoded_pairs.join("&");
        let mut hasher = Md5::new();
        hasher.update(format!("{query_string}{mixin}").as_bytes());
        let w_rid = hex::encode(hasher.finalize());
        out.push(("w_rid".to_string(), w_rid));
        out
    }

    async fn fetch_bilibili_ai_summary(
        bvid: &str,
        cid: i64,
        up_mid: i64,
    ) -> (Option<String>, Vec<String>) {
        if cid <= 0 {
            return (None, Vec::new());
        }
        let Some((img_key, sub_key)) = Self::fetch_wbi_keys().await else {
            return (None, Vec::new());
        };
        let mut params = BTreeMap::new();
        params.insert("bvid".to_string(), bvid.to_string());
        params.insert("cid".to_string(), cid.to_string());
        if up_mid > 0 {
            params.insert("up_mid".to_string(), up_mid.to_string());
        }
        let ts = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .map(|d| d.as_secs() as i64)
            .unwrap_or(0);
        let signed = Self::sign_bilibili_wbi(&params, &img_key, &sub_key, ts);

        let Ok(mut url) =
            Url::parse("https://api.bilibili.com/x/web-interface/view/conclusion/get")
        else {
            return (None, Vec::new());
        };
        {
            let mut qp = url.query_pairs_mut();
            for (k, v) in signed {
                qp.append_pair(&k, &v);
            }
        }

        let Some(client) = Self::api_client() else {
            return (None, Vec::new());
        };
        let Ok(mut resp) = client
            .get(url)
            .header("Referer", format!("https://www.bilibili.com/video/{bvid}"))
            .send()
            .await
        else {
            return (None, Vec::new());
        };
        if !resp.status().is_success() {
            return (None, Vec::new());
        }
        let Ok(root) = crate::net_safety::read_bounded_json::<Value>(&mut resp, 1024 * 1024).await
        else {
            return (None, Vec::new());
        };
        if root.get("code").and_then(Value::as_i64) != Some(0) {
            return (None, Vec::new());
        }
        let Some(model_result) = root
            .get("data")
            .and_then(|d| d.get("model_result"))
            .and_then(Value::as_object)
        else {
            return (None, Vec::new());
        };

        let summary = model_result
            .get("summary")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string);

        let mut outline_lines = Vec::new();
        if let Some(outlines) = model_result.get("outline").and_then(Value::as_array) {
            for section in outlines {
                if let Some(sec_title) = section
                    .get("title")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                {
                    let line = match parse_i64(section.get("timestamp")) {
                        Some(ts) => format!("{} {sec_title}", format_timestamp(ts)),
                        None => sec_title.to_string(),
                    };
                    outline_lines.push(line);
                }
                if let Some(parts) = section.get("part_outline").and_then(Value::as_array) {
                    for part in parts.iter().take(4) {
                        if let Some(content) = part
                            .get("content")
                            .and_then(Value::as_str)
                            .map(str::trim)
                            .filter(|s| !s.is_empty())
                        {
                            let line = match parse_i64(part.get("timestamp")) {
                                Some(ts) => format!("  · {} {content}", format_timestamp(ts)),
                                None => format!("  · {content}"),
                            };
                            outline_lines.push(line);
                        }
                    }
                }
                if outline_lines.len() >= 16 {
                    break;
                }
            }
        }
        outline_lines.truncate(16);
        (summary, outline_lines)
    }

    // MARK: - YouTube Metadata + Chapters + Caption Digest

    async fn resolve_youtube(video_id: &str, canonical_url: &Url) -> Option<ResolvedSocialPost> {
        let has_usable_details = |payload: &Value| -> bool {
            payload
                .get("videoDetails")
                .and_then(|d| d.get("title"))
                .and_then(Value::as_str)
                .is_some_and(|s| !s.trim().is_empty())
        };
        let has_description = |payload: &Value| -> bool {
            payload
                .get("videoDetails")
                .and_then(|d| d.get("shortDescription"))
                .and_then(Value::as_str)
                .is_some_and(|s| !s.trim().is_empty())
        };

        let mut player: Option<Value> = None;
        for profile in [
            YouTubeClientProfile::Android,
            YouTubeClientProfile::Ios,
            YouTubeClientProfile::TvEmbedded,
        ] {
            if let Some(candidate) = Self::fetch_youtube_player_response(video_id, profile).await {
                if has_usable_details(&candidate) {
                    let rich_enough = has_description(&candidate);
                    if player.is_none() || rich_enough {
                        player = Some(candidate);
                    }
                    if rich_enough {
                        break;
                    }
                }
            }
        }

        // Tier 2: Desktop watch page HTML (`ytInitialPlayerResponse`) whenever InnerTube fails or
        // omits `shortDescription` (keeps video description, chapters, duration, and views intact).
        if player.as_ref().is_none_or(|p| !has_description(p)) {
            if let Some(html_player) =
                Self::fetch_youtube_watch_html_player_response(video_id).await
            {
                if has_usable_details(&html_player)
                    && (player.is_none() || has_description(&html_player))
                {
                    player = Some(html_player);
                }
            }
        }

        let oembed = if player.is_none() {
            Self::fetch_youtube_oembed(canonical_url).await
        } else {
            None
        };

        let video_details = player
            .as_ref()
            .and_then(|p| p.get("videoDetails"))
            .and_then(Value::as_object);
        let microformat = player
            .as_ref()
            .and_then(|p| p.get("microformat"))
            .and_then(|m| m.get("playerMicroformatRenderer"))
            .and_then(Value::as_object);

        let Some(title) = video_details
            .and_then(|d| d.get("title"))
            .and_then(Value::as_str)
            .or_else(|| {
                oembed
                    .as_ref()
                    .and_then(|o| o.get("title"))
                    .and_then(Value::as_str)
            })
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string)
        else {
            let yt_ref = VideoPlatformReference::Youtube {
                video_id: video_id.to_string(),
                canonical_url: canonical_url.clone(),
            };
            return Some(Self::build_fallback_post(&yt_ref, None));
        };

        let author_name = video_details
            .and_then(|d| d.get("author"))
            .and_then(Value::as_str)
            .or_else(|| {
                oembed
                    .as_ref()
                    .and_then(|o| o.get("author_name"))
                    .and_then(Value::as_str)
            })
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or("YouTube 频道")
            .to_string();

        let channel_id = video_details
            .and_then(|d| d.get("channelId"))
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_string();
        let short_desc = video_details
            .and_then(|d| d.get("shortDescription"))
            .and_then(Value::as_str)
            .map(str::trim)
            .unwrap_or("")
            .to_string();
        let duration_seconds = video_details
            .and_then(|d| parse_f64(d.get("lengthSeconds")))
            .filter(|&d| d > 0.0);
        let view_count = video_details.and_then(|d| parse_i64(d.get("viewCount")));
        let publish_date = microformat
            .and_then(|m| {
                m.get("publishDate")
                    .and_then(Value::as_str)
                    .filter(|s| !s.trim().is_empty())
                    .or_else(|| {
                        m.get("uploadDate")
                            .and_then(Value::as_str)
                            .filter(|s| !s.trim().is_empty())
                    })
            })
            .map(|s| s.chars().take(10).collect::<String>())
            .filter(|s| !s.is_empty());

        let cover_url = video_details
            .and_then(|d| d.get("thumbnail"))
            .and_then(|t| t.get("thumbnails"))
            .and_then(Value::as_array)
            .and_then(|thumbs| {
                thumbs
                    .iter()
                    .filter_map(|e| {
                        let u = normalized_https_url(e.get("url").and_then(Value::as_str))?;
                        let w = parse_i64(e.get("width")).unwrap_or(0);
                        Some((u, w))
                    })
                    .max_by_key(|(_, w)| *w)
                    .map(|(u, _)| u)
            })
            .or_else(|| {
                normalized_https_url(
                    oembed
                        .as_ref()
                        .and_then(|o| o.get("thumbnail_url"))
                        .and_then(Value::as_str),
                )
            })
            .or_else(|| {
                Url::parse(&format!("https://i.ytimg.com/vi/{video_id}/hqdefault.jpg")).ok()
            });

        let chapters = Self::extract_timestamp_chapters(&short_desc);
        let caption_digest = Self::fetch_youtube_caption_summary(player.as_ref()).await;
        let desc_digest = Self::extract_concise_description_lead(&short_desc);
        let summary_text = caption_digest.or(desc_digest);

        let cover_str = cover_url.as_ref().map(|u| u.as_str().to_string());
        let attachment = SocialMediaAttachment::new(
            SocialMediaAttachmentKind::Video,
            canonical_url.as_str(),
            cover_str.clone(),
        );

        let metadata = SocialPostMetadata {
            platform: SocialPlatform::Youtube,
            author_name: author_name.clone(),
            author_handle: if channel_id.is_empty() {
                author_name
            } else {
                channel_id
            },
            author_avatar_url: None,
            published_at_text: publish_date,
            body_text: short_desc,
            quoted_author: None,
            quoted_text: None,
            article_title: Some(title),
            media_urls: cover_str.clone().into_iter().collect(),
            media_thumbnail_urls: cover_str.into_iter().collect(),
            attachments: vec![attachment],
            has_video: true,
            video_url: Some(canonical_url.to_string()),
            reply_count: None,
            repost_count: None,
            like_count: None,
            view_count,
            original_url: canonical_url.to_string(),
            media_fetch_failed: false,
            video_duration_seconds: duration_seconds,
            video_summary: summary_text,
            video_outline: chapters,
            video_id: Some(video_id.to_string()),
            video_cid: None,
        };

        Some(ResolvedSocialPost {
            metadata,
            primary_media_download_url: None,
            primary_media_kind: None,
            primary_thumbnail_url: cover_url.map(|u| u.to_string()),
            extracted_tags: Vec::new(),
        })
    }

    async fn fetch_youtube_player_response(
        video_id: &str,
        profile: YouTubeClientProfile,
    ) -> Option<Value> {
        let context = match profile {
            YouTubeClientProfile::TvEmbedded => json!({
                "client": profile.client_context(),
                "thirdParty": { "embedUrl": "https://www.youtube.com/" }
            }),
            _ => json!({
                "client": profile.client_context()
            }),
        };
        let body = json!({
            "context": context,
            "videoId": video_id,
            "contentCheckOk": true,
            "racyCheckOk": true
        });
        let mut resp = Self::api_client()?
            .post("https://www.youtube.com/youtubei/v1/player?prettyPrint=false")
            .header("User-Agent", profile.user_agent())
            .header("Origin", "https://www.youtube.com")
            .json(&body)
            .send()
            .await
            .ok()?;
        if !resp.status().is_success() {
            return None;
        }
        crate::net_safety::read_bounded_json::<Value>(&mut resp, 4 * 1024 * 1024)
            .await
            .ok()
    }

    async fn fetch_youtube_oembed(canonical_url: &Url) -> Option<Value> {
        let mut url = Url::parse("https://www.youtube.com/oembed").ok()?;
        url.query_pairs_mut()
            .append_pair("url", canonical_url.as_str())
            .append_pair("format", "json");
        let mut resp = Self::api_client()?.get(url).send().await.ok()?;
        if !resp.status().is_success() {
            return None;
        }
        crate::net_safety::read_bounded_json::<Value>(&mut resp, 256 * 1024)
            .await
            .ok()
    }

    async fn fetch_youtube_watch_html_player_response(video_id: &str) -> Option<Value> {
        if !VideoPlatformURLParser::is_valid_youtube_id(video_id) {
            return None;
        }
        let url = Url::parse(&format!(
            "https://www.youtube.com/watch?v={video_id}&hl=zh-CN&bpctr=9999999999&has_verified=1"
        ))
        .ok()?;
        let mut resp = Self::api_client()?
            .get(url)
            .header("User-Agent", BROWSER_UA)
            .header("Accept-Language", "zh-CN,zh;q=0.9,en;q=0.8")
            .header("Cookie", "CONSENT=YES+cb.20240101-01-p0.en+FX+001")
            .send()
            .await
            .ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let bytes = crate::net_safety::read_bounded_bytes(&mut resp, 3 * 1024 * 1024)
            .await
            .ok()?;
        let html = String::from_utf8_lossy(&bytes);
        Self::parse_youtube_watch_html_player_response(&html)
    }

    /// Parses the embedded `ytInitialPlayerResponse = {...}` JSON payload from a YouTube watch
    /// page HTML document so descriptions, durations, publish dates, chapters, and captions stay
    /// available even when InnerTube API clients are restricted.
    pub fn parse_youtube_watch_html_player_response(html: &str) -> Option<Value> {
        for marker in [
            "var ytInitialPlayerResponse",
            "window[\"ytInitialPlayerResponse\"]",
            "window['ytInitialPlayerResponse']",
            "ytInitialPlayerResponse",
        ] {
            if let Some(val) = extract_assigned_json_object(html, marker) {
                if val.get("videoDetails").is_some() || val.get("streamingData").is_some() {
                    return Some(val);
                }
            }
        }
        None
    }

    async fn fetch_youtube_caption_summary(player_payload: Option<&Value>) -> Option<String> {
        let tracks = player_payload?
            .get("captions")?
            .get("playerCaptionsTracklistRenderer")?
            .get("captionTracks")?
            .as_array()?;
        if tracks.is_empty() {
            return None;
        }
        let lang_of = |t: &Value| {
            t.get("languageCode")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_ascii_lowercase()
        };
        let is_asr = |t: &Value| t.get("kind").and_then(Value::as_str) == Some("asr");

        let preferred = tracks
            .iter()
            .find(|t| lang_of(t).starts_with("zh") && !is_asr(t))
            .or_else(|| tracks.iter().find(|t| lang_of(t).starts_with("zh")))
            .or_else(|| {
                tracks
                    .iter()
                    .find(|t| lang_of(t).starts_with("en") && !is_asr(t))
            })
            .or_else(|| tracks.iter().find(|t| lang_of(t).starts_with("en")))
            .or_else(|| tracks.first())?;

        let base_str = preferred.get("baseUrl")?.as_str()?;
        let mut caption_url = Url::parse(base_str).ok()?;
        if !SocialPostResolver::is_safe_public_media_url(&caption_url) {
            return None;
        }
        if !caption_url.query_pairs().any(|(k, _)| k == "fmt") {
            caption_url.query_pairs_mut().append_pair("fmt", "json3");
        }

        let mut resp = Self::api_client()?.get(caption_url).send().await.ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let bytes = crate::net_safety::read_bounded_bytes(&mut resp, 2 * 1024 * 1024)
            .await
            .ok()?;
        if bytes.is_empty() {
            return None;
        }

        let mut pieces: Vec<String> = Vec::new();
        if let Ok(json) = serde_json::from_slice::<Value>(&bytes) {
            if let Some(events) = json.get("events").and_then(Value::as_array) {
                for ev in events {
                    let Some(segs) = ev.get("segs").and_then(Value::as_array) else {
                        continue;
                    };
                    let line: String = segs
                        .iter()
                        .filter_map(|s| s.get("utf8").and_then(Value::as_str))
                        .collect::<String>()
                        .replace('\n', " ");
                    let clean = line.trim();
                    if !clean.is_empty() && pieces.last().map(String::as_str) != Some(clean) {
                        pieces.push(clean.to_string());
                    }
                    if pieces.len() >= 48 {
                        break;
                    }
                }
            }
        }
        if pieces.is_empty() {
            return None;
        }
        let joined = pieces
            .join(" ")
            .split_whitespace()
            .collect::<Vec<_>>()
            .join(" ");
        if joined.chars().count() < 16 {
            return None;
        }
        if joined.chars().count() > 360 {
            let prefix: String = joined.chars().take(356).collect();
            Some(format!("{}…", prefix.trim()))
        } else {
            Some(joined)
        }
    }

    // MARK: - 1.5 Zero-Download Inline Streaming Playback Plan (Preview-Time Only)

    /// Resolves an inline zero-download streaming plan for a bookmarked social/video post without
    /// auth cookies (delegates to [`Self::resolve_playback_plan_with_auth`]).
    pub async fn resolve_playback_plan(post: &SocialPostMetadata) -> VideoStreamPlaybackPlan {
        Self::resolve_playback_plan_with_auth(post, None, &[], None).await
    }

    /// Resolves an inline zero-download streaming plan with optional DPAPI-stored platform cookies
    /// and a staging directory for ephemeral cookie files when probing via `yt-dlp`.
    /// - Tier 1: Adaptive DASH (`VideoDashManifest`) / HLS `.m3u8` / multi-quality HTTP Range MP4
    ///   proxied via `charkle-media://localhost/proxy-video-stream` with site-required `Referer`
    ///   and `User-Agent` (NEVER forwarding session cookies to third-party CDN hosts).
    /// - Tier 2: Official embedded HTML5 player fallback.
    pub async fn resolve_playback_plan_with_auth(
        post: &SocialPostMetadata,
        account: Option<VideoPlatformAccountStatus>,
        cookies: &[VideoCookieEntry],
        staging_dir: Option<&Path>,
    ) -> VideoStreamPlaybackPlan {
        let watch_url = Url::parse(post.original_url.trim()).ok();
        match post.platform {
            SocialPlatform::Bilibili => {
                Self::resolve_bilibili_playback_plan_with_auth(
                    post,
                    watch_url.as_ref(),
                    account,
                    cookies,
                )
                .await
            }
            SocialPlatform::Youtube => {
                Self::resolve_youtube_playback_plan_with_auth(
                    post,
                    watch_url.as_ref(),
                    account,
                    cookies,
                    staging_dir,
                )
                .await
            }
            SocialPlatform::Douyin => {
                Self::resolve_douyin_playback_plan_with_auth(
                    post,
                    watch_url.as_ref(),
                    account,
                    cookies,
                    staging_dir,
                )
                .await
            }
            _ => {
                let mut direct_streams = Vec::new();
                let mut seen = HashSet::new();
                let mut headers = BTreeMap::new();
                headers.insert("User-Agent".to_string(), BROWSER_UA.to_string());
                if post.platform == SocialPlatform::Xiaohongshu {
                    headers.insert(
                        "Referer".to_string(),
                        "https://www.xiaohongshu.com/".to_string(),
                    );
                } else if let Some(ref w) = watch_url {
                    headers.insert("Referer".to_string(), w.to_string());
                }
                for att in post.effective_attachments() {
                    if !matches!(
                        att.kind,
                        SocialMediaAttachmentKind::Video | SocialMediaAttachmentKind::Gif
                    ) {
                        continue;
                    }
                    let Ok(u) = Url::parse(att.url.trim()) else {
                        continue;
                    };
                    if !SocialPostResolver::is_safe_public_media_url(&u) {
                        continue;
                    }
                    if seen.insert(u.as_str().to_string()) {
                        let is_hls = is_hls_url(&u);
                        let mut stream =
                            VideoDirectStream::simple(u.to_string(), headers.clone(), is_hls);
                        if is_hls {
                            stream.label = Some("自适应流 (HLS)".to_string());
                        } else if let Some((w, h)) = infer_stream_dimensions_from_url(&u) {
                            let bucket_h = canonical_resolution_bucket(h);
                            stream.width = Some(w);
                            stream.height = Some(bucket_h);
                            stream.label = Some(quality_label_for_height(bucket_h, None));
                            stream.badge = quality_badge_for_height(bucket_h, None);
                        }
                        stream.stream_info = build_basic_stream_metadata(
                            None,
                            Some(u.as_str()),
                            is_hls,
                            post.video_duration_seconds,
                            stream.label.as_deref(),
                        );
                        direct_streams.push(stream);
                    }
                }
                let embed_player = watch_url
                    .as_ref()
                    .and_then(|u| Self::embed_player(u, None, None));
                let video_metadata = direct_streams
                    .first()
                    .and_then(|s| s.stream_info.clone())
                    .or_else(|| {
                        build_basic_stream_metadata(
                            None,
                            None,
                            false,
                            post.video_duration_seconds,
                            None,
                        )
                    });
                VideoStreamPlaybackPlan {
                    direct_streams,
                    dash_manifest: None,
                    locked_qualities: Vec::new(),
                    platform: None,
                    account: None,
                    embed_player,
                    watch_url: watch_url.map(|u| u.to_string()),
                    video_metadata,
                }
            }
        }
    }

    /// Resolves an inline zero-download streaming plan for Douyin video bookmarks:
    /// prefers fresh direct CDN streams captured by the extension (with Douyin `Referer`),
    /// and automatically falls back to `yt-dlp` (with multi-resolution parsing when available)
    /// when the stored stream is missing or its signed `x-expires` timestamp has expired.
    async fn resolve_douyin_playback_plan_with_auth(
        post: &SocialPostMetadata,
        watch_url: Option<&Url>,
        account: Option<VideoPlatformAccountStatus>,
        cookies: &[VideoCookieEntry],
        staging_dir: Option<&Path>,
    ) -> VideoStreamPlaybackPlan {
        let mut headers = BTreeMap::new();
        headers.insert("User-Agent".to_string(), BROWSER_UA.to_string());
        headers.insert("Referer".to_string(), DOUYIN_REFERER.to_string());

        let now_unix = Utc::now().timestamp();
        let mut fresh_streams = Vec::new();
        let mut expired_streams = Vec::new();
        let mut seen = HashSet::new();

        for att in post.effective_attachments() {
            if !matches!(
                att.kind,
                SocialMediaAttachmentKind::Video | SocialMediaAttachmentKind::Gif
            ) {
                continue;
            }
            let Ok(u) = Url::parse(att.url.trim()) else {
                continue;
            };
            if !SocialPostResolver::is_safe_public_media_url(&u) {
                continue;
            }
            // Skip canonical watch-page URLs (`/video/<id>`) — those are HTML pages, not streams.
            if DouyinURLParser::parse(&u).is_some()
                && !u.path().to_ascii_lowercase().contains("/aweme/v1/play")
            {
                continue;
            }
            if !seen.insert(u.as_str().to_string()) {
                continue;
            }
            let mut stream =
                VideoDirectStream::simple(u.to_string(), headers.clone(), is_hls_url(&u));
            stream.label = Some(if stream.is_hls {
                "自适应流 (HLS)".to_string()
            } else {
                "高清直链".to_string()
            });
            stream.stream_info = build_basic_stream_metadata(
                None,
                Some(u.as_str()),
                stream.is_hls,
                post.video_duration_seconds,
                stream.label.as_deref(),
            );
            if DouyinURLParser::is_stream_url_expired(&u, now_unix) {
                expired_streams.push(stream);
            } else {
                fresh_streams.push(stream);
            }
        }

        let mut direct_streams = fresh_streams;
        if direct_streams.is_empty() {
            if let Some(page_url) = watch_url {
                let mut probed_any = false;
                if let Some(stage_dir) = staging_dir {
                    if let Some(json) = Self::probe_formats_via_yt_dlp_json_bounded(
                        page_url.as_str(),
                        cookies,
                        stage_dir,
                        Duration::from_secs(9),
                    )
                    .await
                    {
                        let parsed = parse_yt_dlp_playback_streams(&json, Some(DOUYIN_REFERER));
                        for mut s in parsed {
                            s.http_headers
                                .entry("Referer".to_string())
                                .or_insert_with(|| DOUYIN_REFERER.to_string());
                            s.http_headers
                                .entry("User-Agent".to_string())
                                .or_insert_with(|| BROWSER_UA.to_string());
                            if seen.insert(s.url.clone()) {
                                direct_streams.push(s);
                                probed_any = true;
                            }
                        }
                    }
                }
                if !probed_any {
                    if let Some(mut ytdlp_stream) =
                        Self::resolve_direct_stream_via_yt_dlp_if_available(page_url.as_str()).await
                    {
                        ytdlp_stream
                            .http_headers
                            .entry("Referer".to_string())
                            .or_insert_with(|| DOUYIN_REFERER.to_string());
                        ytdlp_stream
                            .http_headers
                            .entry("User-Agent".to_string())
                            .or_insert_with(|| BROWSER_UA.to_string());
                        if seen.insert(ytdlp_stream.url.clone()) {
                            direct_streams.push(ytdlp_stream);
                            probed_any = true;
                        }
                    }
                }
                // Mobile / zero-yt-dlp fallback: re-resolve fresh Douyin CDN stream via native parser
                if !probed_any {
                    if let Some(douyin_ref) = DouyinURLParser::parse(page_url) {
                        if let Some(fresh_post) = DouyinPostResolver::resolve(&douyin_ref).await {
                            for att in fresh_post.metadata.effective_attachments() {
                                if !matches!(
                                    att.kind,
                                    SocialMediaAttachmentKind::Video
                                        | SocialMediaAttachmentKind::Gif
                                ) {
                                    continue;
                                }
                                let Ok(u) = Url::parse(att.url.trim()) else {
                                    continue;
                                };
                                if !SocialPostResolver::is_safe_public_media_url(&u) {
                                    continue;
                                }
                                if DouyinURLParser::parse(&u).is_some()
                                    && !u.path().to_ascii_lowercase().contains("/aweme/v1/play")
                                {
                                    continue;
                                }
                                if seen.insert(u.as_str().to_string()) {
                                    let is_hls = is_hls_url(&u);
                                    let mut stream = VideoDirectStream::simple(
                                        u.to_string(),
                                        headers.clone(),
                                        is_hls,
                                    );
                                    stream.label = Some(if is_hls {
                                        "自适应流 (HLS)".to_string()
                                    } else {
                                        "高清直链".to_string()
                                    });
                                    stream.stream_info = build_basic_stream_metadata(
                                        None,
                                        Some(u.as_str()),
                                        is_hls,
                                        post.video_duration_seconds,
                                        stream.label.as_deref(),
                                    );
                                    direct_streams.push(stream);
                                }
                            }
                        }
                    }
                }
            }
        }
        // Keep any expired URL at the tail as a last-resort fallback in case of local clock skew.
        direct_streams.extend(expired_streams);

        let video_metadata = direct_streams
            .first()
            .and_then(|s| s.stream_info.clone())
            .or_else(|| {
                build_basic_stream_metadata(None, None, false, post.video_duration_seconds, None)
            });

        VideoStreamPlaybackPlan {
            direct_streams,
            dash_manifest: None,
            locked_qualities: Vec::new(),
            platform: Some(VideoAuthPlatform::Douyin),
            account,
            embed_player: None,
            watch_url: watch_url.map(|u| u.to_string()),
            video_metadata,
        }
    }

    /// Resolves an inline zero-download streaming plan for any generic rich webpage bookmark
    /// (`WebPageRichMetadata`).
    pub async fn resolve_web_page_playback_plan(
        web: &WebPageRichMetadata,
        fallback_url: Option<&Url>,
    ) -> VideoStreamPlaybackPlan {
        let canonical = web
            .canonical_url
            .as_deref()
            .and_then(|s| Url::parse(s.trim()).ok())
            .or_else(|| fallback_url.cloned());

        let mut direct_streams = Vec::new();
        let mut seen = HashSet::new();
        let mut embed_candidate = canonical
            .as_ref()
            .and_then(|u| Self::embed_player(u, None, None));

        let mut headers = BTreeMap::new();
        headers.insert("User-Agent".to_string(), BROWSER_UA.to_string());
        if let Some(ref c) = canonical {
            headers.insert("Referer".to_string(), c.to_string());
        }

        for att in &web.attachments {
            if att.kind != SocialMediaAttachmentKind::Video {
                continue;
            }
            let Ok(u) = Url::parse(att.url.trim()) else {
                continue;
            };
            if !SocialPostResolver::is_safe_public_media_url(&u) {
                continue;
            }
            if Self::looks_like_direct_video_stream_url(&u) {
                if seen.insert(u.as_str().to_string()) {
                    let is_hls = is_hls_url(&u);
                    let mut stream =
                        VideoDirectStream::simple(u.to_string(), headers.clone(), is_hls);
                    if is_hls {
                        stream.label = Some("自适应流 (HLS)".to_string());
                    }
                    stream.stream_info = build_basic_stream_metadata(
                        None,
                        Some(u.as_str()),
                        is_hls,
                        web.duration_seconds,
                        stream.label.as_deref(),
                    );
                    direct_streams.push(stream);
                }
            } else if embed_candidate.is_none() {
                embed_candidate = Self::embed_player(&u, None, None);
            }
        }

        if direct_streams.is_empty() && web.has_video {
            if let Some(ref page_url) = canonical {
                for stream in Self::resolve_third_party_video_site_streams(page_url).await {
                    if seen.insert(stream.url.clone()) {
                        direct_streams.push(stream);
                    }
                }
                if direct_streams.is_empty() {
                    if let Some(ytdlp_stream) =
                        Self::resolve_direct_stream_via_yt_dlp_if_available(page_url.as_str()).await
                    {
                        direct_streams.push(ytdlp_stream);
                    }
                }
            }
        }

        let video_metadata = direct_streams
            .first()
            .and_then(|s| s.stream_info.clone())
            .or_else(|| build_basic_stream_metadata(None, None, false, web.duration_seconds, None));

        VideoStreamPlaybackPlan {
            direct_streams,
            dash_manifest: None,
            locked_qualities: Vec::new(),
            platform: None,
            account: None,
            embed_player: embed_candidate,
            watch_url: canonical.map(|u| u.to_string()),
            video_metadata,
        }
    }

    /// Zero-`yt-dlp` native multi-resolution stream resolver for mainstream embedded streaming
    /// platforms (`Vimeo` player config JSON and `Dailymotion` metadata JSON), enabling native
    /// ExoPlayer / AVPlayer quality switching on mobile and desktop without external binaries.
    pub async fn resolve_third_party_video_site_streams(url: &Url) -> Vec<VideoDirectStream> {
        if !SocialPostResolver::is_safe_public_media_url(url) {
            return Vec::new();
        }
        let Some(host) = url.host_str().map(str::to_ascii_lowercase) else {
            return Vec::new();
        };
        let segments: Vec<&str> = url
            .path_segments()
            .map(|segs| segs.filter(|s| !s.is_empty()).collect())
            .unwrap_or_default();

        // 1. Vimeo (`vimeo.com/<digits>` or `player.vimeo.com/video/<digits>`)
        if matches!(
            host.as_str(),
            "vimeo.com" | "www.vimeo.com" | "player.vimeo.com"
        ) {
            if let Some(numeric_id) = segments
                .iter()
                .rev()
                .copied()
                .find(|s| s.len() >= 5 && s.bytes().all(|b| b.is_ascii_digit()))
            {
                let config_url = format!("https://player.vimeo.com/video/{numeric_id}/config");
                if let (Ok(parsed), Some(client)) = (Url::parse(&config_url), Self::api_client()) {
                    if let Ok(mut resp) = client
                        .get(parsed)
                        .header("User-Agent", BROWSER_UA)
                        .header("Referer", "https://vimeo.com/")
                        .send()
                        .await
                    {
                        if resp.status().is_success() {
                            if let Ok(payload) = crate::net_safety::read_bounded_json::<Value>(
                                &mut resp,
                                2 * 1024 * 1024,
                            )
                            .await
                            {
                                let streams = parse_vimeo_player_config_streams(&payload, url);
                                if !streams.is_empty() {
                                    return streams;
                                }
                            }
                        }
                    }
                }
            }
        }

        // 2. Dailymotion (`dailymotion.com/video/<code>`, `dai.ly/<code>`, `geo.dailymotion.com`)
        if matches!(
            host.as_str(),
            "dailymotion.com"
                | "www.dailymotion.com"
                | "m.dailymotion.com"
                | "dai.ly"
                | "geo.dailymotion.com"
        ) {
            let video_code: Option<String> = if host == "dai.ly" {
                segments.first().copied().map(str::to_string)
            } else if let Some(idx) = segments.iter().position(|s| *s == "video") {
                segments.get(idx + 1).copied().map(str::to_string)
            } else {
                url.query_pairs()
                    .find(|(k, _)| k == "video")
                    .map(|(_, v)| v.into_owned())
            };
            if let Some(code) = video_code.filter(|c| {
                !c.is_empty()
                    && c.bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
            }) {
                let meta_url = format!("https://www.dailymotion.com/player/metadata/video/{code}");
                if let (Ok(parsed), Some(client)) = (Url::parse(&meta_url), Self::api_client()) {
                    if let Ok(mut resp) = client
                        .get(parsed)
                        .header("User-Agent", BROWSER_UA)
                        .header("Referer", "https://www.dailymotion.com/")
                        .send()
                        .await
                    {
                        if resp.status().is_success() {
                            if let Ok(payload) = crate::net_safety::read_bounded_json::<Value>(
                                &mut resp,
                                2 * 1024 * 1024,
                            )
                            .await
                            {
                                let streams = parse_dailymotion_metadata_streams(&payload, url);
                                if !streams.is_empty() {
                                    return streams;
                                }
                            }
                        }
                    }
                }
            }
        }

        Vec::new()
    }

    /// Pure URL recognizer returning a clean embed player descriptor for major video platforms
    /// (YouTube, Bilibili, Vimeo, Dailymotion, or explicit `/embed/` player URLs).
    pub fn embed_player(
        url: &Url,
        bvid_override: Option<&str>,
        cid_override: Option<i64>,
    ) -> Option<VideoEmbedPlayer> {
        if !SocialPostResolver::is_safe_public_media_url(url) {
            return None;
        }
        let host = url.host_str()?.to_ascii_lowercase();

        if let Some(parsed) = VideoPlatformURLParser::parse(url) {
            match parsed {
                VideoPlatformReference::Youtube { video_id, .. } => {
                    // Supply `origin=https://charkle.app` + matching Referer policy to avoid YouTube Error 153.
                    let embed_str = format!(
                        "https://www.youtube.com/embed/{video_id}?autoplay=0&playsinline=1&rel=0&modestbranding=1&origin=https://charkle.app"
                    );
                    let referer = "https://charkle.app".to_string();
                    let (embed_html, _) = Self::embed_html(&embed_str, &referer);
                    return Some(VideoEmbedPlayer {
                        url: embed_str,
                        referer,
                        user_agent: Some(BROWSER_UA.to_string()),
                        use_iframe_wrapper: true,
                        embed_html,
                    });
                }
                VideoPlatformReference::Bilibili {
                    bvid: parsed_bv,
                    aid: parsed_aid,
                    page,
                    ..
                } => {
                    let mut items: Vec<(String, String)> = Vec::new();
                    let chosen_bv = bvid_override
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                        .map(str::to_string)
                        .or(parsed_bv);
                    if let Some(bv) = chosen_bv {
                        items.push(("bvid".to_string(), bv));
                    } else if let Some(aid) = parsed_aid {
                        items.push(("aid".to_string(), aid.to_string()));
                    }
                    if let Some(cid) = cid_override.filter(|&c| c > 0) {
                        items.push(("cid".to_string(), cid.to_string()));
                    }
                    if let Some(p) = page.filter(|&p| p > 1) {
                        items.push(("page".to_string(), p.to_string()));
                    }
                    if !items.is_empty() {
                        items.push(("autoplay".to_string(), "0".to_string()));
                        items.push(("danmaku".to_string(), "0".to_string()));
                        items.push(("high_quality".to_string(), "1".to_string()));
                        if let Ok(mut embed_url) =
                            Url::parse("https://player.bilibili.com/player.html")
                        {
                            {
                                let mut qp = embed_url.query_pairs_mut();
                                for (k, v) in items {
                                    qp.append_pair(&k, &v);
                                }
                            }
                            let embed_str = embed_url.to_string();
                            let referer = "https://www.bilibili.com/".to_string();
                            let (embed_html, _) = Self::embed_html(&embed_str, &referer);
                            return Some(VideoEmbedPlayer {
                                url: embed_str,
                                referer,
                                user_agent: Some(BROWSER_UA.to_string()),
                                use_iframe_wrapper: true,
                                embed_html,
                            });
                        }
                    }
                }
            }
        }

        let segments: Vec<&str> = url
            .path_segments()
            .map(|segs| segs.filter(|s| !s.is_empty()).collect())
            .unwrap_or_default();

        // Vimeo (`vimeo.com/<digits>` or `player.vimeo.com/video/<digits>`)
        if matches!(
            host.as_str(),
            "vimeo.com" | "www.vimeo.com" | "player.vimeo.com"
        ) {
            if let Some(numeric_id) = segments
                .iter()
                .rev()
                .copied()
                .find(|s| s.len() >= 5 && s.bytes().all(|b| b.is_ascii_digit()))
            {
                let embed_str =
                    format!("https://player.vimeo.com/video/{numeric_id}?autoplay=0&playsinline=1");
                let referer = "https://vimeo.com/".to_string();
                let (embed_html, _) = Self::embed_html(&embed_str, &referer);
                return Some(VideoEmbedPlayer {
                    url: embed_str,
                    referer,
                    user_agent: Some(BROWSER_UA.to_string()),
                    use_iframe_wrapper: true,
                    embed_html,
                });
            }
        }

        // Dailymotion (`dailymotion.com/video/<id>` or `dai.ly/<id>` or `geo.dailymotion.com`)
        if matches!(
            host.as_str(),
            "dailymotion.com" | "www.dailymotion.com" | "dai.ly" | "geo.dailymotion.com"
        ) {
            let video_code: Option<String> = if host == "dai.ly" {
                segments.first().copied().map(str::to_string)
            } else if let Some(idx) = segments.iter().position(|s| *s == "video") {
                segments.get(idx + 1).copied().map(str::to_string)
            } else {
                url.query_pairs()
                    .find(|(k, _)| k == "video")
                    .map(|(_, v)| v.into_owned())
            };
            if let Some(code) = video_code.filter(|c| {
                !c.is_empty()
                    && c.bytes()
                        .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
            }) {
                let embed_str = format!("https://geo.dailymotion.com/player.html?video={code}");
                let referer = "https://www.dailymotion.com/".to_string();
                let (embed_html, _) = Self::embed_html(&embed_str, &referer);
                return Some(VideoEmbedPlayer {
                    url: embed_str,
                    referer,
                    user_agent: Some(BROWSER_UA.to_string()),
                    use_iframe_wrapper: true,
                    embed_html,
                });
            }
        }

        // Explicit embed / player URLs discovered from `og:video` / JSON-LD `embedUrl`
        let lower_path = url.path().to_ascii_lowercase();
        if (host.starts_with("player.")
            || lower_path.contains("/embed/")
            || lower_path.contains("player.html"))
            && !Self::looks_like_direct_video_stream_url(url)
        {
            let referer = format!("{}://{host}/", url.scheme());
            let embed_str = url.to_string();
            let (embed_html, _) = Self::embed_html(&embed_str, &referer);
            return Some(VideoEmbedPlayer {
                url: embed_str,
                referer,
                user_agent: Some(BROWSER_UA.to_string()),
                use_iframe_wrapper: true,
                embed_html,
            });
        }

        None
    }

    /// Generates clean full-bleed responsive iframe HTML with explicit
    /// `strict-origin-when-cross-origin` Referer policy (prevents YouTube Error 153 and Bilibili
    /// Referer rejection in embedded WebViews).
    pub fn embed_html(embed_url: &str, referer: &str) -> (String, String) {
        let safe_embed_url = Url::parse(embed_url.trim())
            .ok()
            .filter(|u| matches!(u.scheme(), "http" | "https"))
            .map(|u| u.to_string())
            .unwrap_or_else(|| "about:blank".to_string());
        let escaped_src = safe_embed_url
            .replace('&', "&amp;")
            .replace('"', "&quot;")
            .replace('<', "&lt;")
            .replace('>', "&gt;");
        let html = format!(
            r#"<!DOCTYPE html>
<html>
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1.0, maximum-scale=1.0, user-scalable=no">
  <meta name="referrer" content="strict-origin-when-cross-origin">
  <style>
    html, body {{
      margin: 0;
      padding: 0;
      width: 100%;
      height: 100%;
      background: #000;
      overflow: hidden;
    }}
    iframe {{
      position: fixed;
      inset: 0;
      width: 100%;
      height: 100%;
      border: 0;
      background: #000;
    }}
  </style>
</head>
<body>
  <iframe
    src="{escaped_src}"
    referrerpolicy="strict-origin-when-cross-origin"
    allow="accelerometer; clipboard-write; encrypted-media; gyroscope; picture-in-picture; web-share; fullscreen"
    allowfullscreen
    webkitallowfullscreen>
  </iframe>
</body>
</html>"#
        );
        let base_url = Url::parse(referer)
            .ok()
            .filter(|u| matches!(u.scheme(), "http" | "https"))
            .map(|u| u.to_string())
            .unwrap_or_else(|| "https://charkle.app".to_string());
        (html, base_url)
    }

    /// Returns `true` when `url` points directly to a playable media stream rather than an HTML
    /// watch/embed page.
    pub fn looks_like_direct_video_stream_url(url: &Url) -> bool {
        let ext = Path::new(url.path())
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        if matches!(ext.as_str(), "mp4" | "m4v" | "mov" | "m3u8" | "webm") {
            return true;
        }
        let lower = url.as_str().to_ascii_lowercase();
        lower.contains(".mp4?")
            || lower.contains(".m3u8?")
            || lower.contains(".mov?")
            || lower.contains(".webm?")
            || lower.contains("mime=video")
            || lower.contains("/videoplayback?")
    }

    /// Formats a video playhead timestamp (`MM:SS` or `H:MM:SS`) for user-facing cover toasts.
    pub fn format_video_timestamp(seconds: f64) -> String {
        if !seconds.is_finite() || seconds < 0.0 {
            return "00:00".to_string();
        }
        format_timestamp(seconds.round() as i64)
    }

    async fn resolve_bilibili_playback_plan_with_auth(
        post: &SocialPostMetadata,
        watch_url: Option<&Url>,
        account: Option<VideoPlatformAccountStatus>,
        cookies: &[VideoCookieEntry],
    ) -> VideoStreamPlaybackPlan {
        let cookie_header = build_http_cookie_header(cookies, "api.bilibili.com");
        let signed_in = account.as_ref().is_some_and(|a| a.signed_in) || cookie_header.is_some();
        let is_vip = account.as_ref().is_some_and(|a| a.is_vip);

        let mut bvid = post
            .video_id
            .as_deref()
            .map(str::trim)
            .filter(|s| is_valid_bilibili_video_id(s))
            .map(str::to_string);
        let mut aid: Option<i64> = None;
        let mut cid = post.video_cid;
        let mut page: Option<u32> = None;

        if let Some(orig) = watch_url {
            if let Some(VideoPlatformReference::Bilibili {
                bvid: parsed_bv,
                aid: parsed_aid,
                short_url,
                page: parsed_page,
                ..
            }) = VideoPlatformURLParser::parse(orig)
            {
                if bvid.is_none() {
                    bvid = parsed_bv;
                }
                aid = parsed_aid;
                page = parsed_page;
                if bvid.is_none() && aid.is_none() {
                    if let Some(su) = short_url {
                        if let Some(expanded) = Self::expand_short_redirect(&su).await {
                            if let Some(VideoPlatformReference::Bilibili {
                                bvid: rbv,
                                aid: raid,
                                page: rpage,
                                ..
                            }) = VideoPlatformURLParser::parse(&expanded)
                            {
                                bvid = rbv;
                                aid = raid;
                                page = page.or(rpage);
                            }
                        }
                    }
                }
            }
        }

        let mut view_dimension: Option<(u32, u32)> = None;
        if cid.unwrap_or(0) <= 0 || bvid.is_none() {
            if let Some(fresh) =
                Self::fetch_bilibili_view_info(bvid.as_deref(), aid, page, cookie_header.as_deref())
                    .await
            {
                bvid = Some(fresh.bvid);
                cid = Some(fresh.cid);
                view_dimension = fresh.dimension;
            }
        }

        let mut direct_streams = Vec::new();
        let mut dash_manifest: Option<VideoDashManifest> = None;
        let mut locked_qualities: Vec<VideoLockedQualityOption> = Vec::new();

        if let (Some(ref resolved_bvid), Some(resolved_cid)) = (&bvid, cid.filter(|&c| c > 0)) {
            let referer = format!("https://www.bilibili.com/video/{resolved_bvid}");
            let mut headers = BTreeMap::new();
            headers.insert("Referer".to_string(), referer);
            headers.insert("User-Agent".to_string(), BROWSER_UA.to_string());

            // Fetch full multi-resolution DASH manifest (`fnval=4048&fourk=1`) and progressive
            // MP4 fallback concurrently so MSE gets 1080P/1080P60/4K immediately while progressive
            // MP4 stays ready as a zero-latency fallback.
            let dash_fut = Self::fetch_bilibili_playurl_payload(
                resolved_bvid,
                resolved_cid,
                127,
                true,
                cookie_header.as_deref(),
            );
            let prog_fut = Self::fetch_bilibili_progressive_streams_detailed(
                resolved_bvid,
                resolved_cid,
                None,
                cookie_header.as_deref(),
                &headers,
                signed_in,
            );
            let (dash_payload, prog_streams) = tokio::join!(dash_fut, prog_fut);

            if let Some(payload) = dash_payload {
                let (manifest, locked) =
                    parse_bilibili_dash_playback(&payload, &headers, signed_in, is_vip);
                dash_manifest = manifest;
                locked_qualities = locked;
            }

            let dash_audio_meta = dash_manifest
                .as_ref()
                .and_then(video_metadata_from_dash_manifest);
            for mut stream in prog_streams {
                if let Some(ref mut info) = stream.stream_info {
                    if info.width.is_none() || info.height.is_none() {
                        if let Some((w, h)) = view_dimension {
                            if info.height.is_none() {
                                info.width = Some(w);
                                info.height = Some(h);
                            } else if let Some(sh) = info.height {
                                if h > 0 {
                                    let scaled_w = ((u64::from(w) * u64::from(sh)) / u64::from(h))
                                        .max(1)
                                        as u32;
                                    info.width = Some(scaled_w + (scaled_w % 2));
                                }
                            }
                        }
                    }
                    if info.duration_seconds.is_none() {
                        info.duration_seconds = post.video_duration_seconds;
                    }
                    if info.audio_codec.is_none() {
                        if let Some(ref dash_meta) = dash_audio_meta {
                            info.audio_codec = dash_meta.audio_codec.clone();
                        }
                    }
                    info.sanitize();
                }
                direct_streams.push(stream);
            }
        }

        let canonical_for_embed = if let Some(ref bv) = bvid {
            let suffix = page
                .filter(|&p| p > 1)
                .map(|p| format!("?p={p}"))
                .unwrap_or_default();
            Url::parse(&format!("https://www.bilibili.com/video/{bv}{suffix}"))
                .ok()
                .or_else(|| watch_url.cloned())
        } else {
            watch_url.cloned()
        };

        let embed_player = canonical_for_embed
            .as_ref()
            .and_then(|u| Self::embed_player(u, bvid.as_deref(), cid));

        let mut video_metadata = dash_manifest
            .as_ref()
            .and_then(video_metadata_from_dash_manifest);
        if let Some(prog_info) = direct_streams.first().and_then(|s| s.stream_info.as_ref()) {
            match video_metadata.as_mut() {
                Some(meta) => meta.merge_missing(prog_info),
                None => video_metadata = Some(prog_info.clone()),
            }
        }
        if let Some((w, h)) = view_dimension {
            let meta = video_metadata.get_or_insert_with(VideoTechnicalMetadata::default);
            if meta.width.is_none() && meta.height.is_none() {
                meta.width = Some(w);
                meta.height = Some(h);
            }
        }
        if let Some(dur) = post.video_duration_seconds.filter(|&d| d > 0.0) {
            let meta = video_metadata.get_or_insert_with(VideoTechnicalMetadata::default);
            if meta.duration_seconds.is_none() {
                meta.duration_seconds = Some(dur);
            }
        }
        let video_metadata = video_metadata
            .map(|mut m| {
                m.sanitize();
                m
            })
            .filter(|m| !m.is_empty());

        VideoStreamPlaybackPlan {
            direct_streams,
            dash_manifest,
            locked_qualities,
            platform: Some(VideoAuthPlatform::Bilibili),
            account,
            embed_player,
            watch_url: canonical_for_embed
                .or_else(|| watch_url.cloned())
                .map(|u| u.to_string()),
            video_metadata,
        }
    }

    async fn resolve_youtube_playback_plan_with_auth(
        post: &SocialPostMetadata,
        watch_url: Option<&Url>,
        account: Option<VideoPlatformAccountStatus>,
        cookies: &[VideoCookieEntry],
        staging_dir: Option<&Path>,
    ) -> VideoStreamPlaybackPlan {
        let video_id = post
            .video_id
            .as_deref()
            .filter(|id| VideoPlatformURLParser::is_valid_youtube_id(id))
            .map(str::to_string)
            .or_else(|| {
                let u = watch_url?;
                match VideoPlatformURLParser::parse(u)? {
                    VideoPlatformReference::Youtube { video_id, .. } => Some(video_id),
                    _ => None,
                }
            });

        let canonical_url = video_id
            .as_deref()
            .and_then(|id| Url::parse(&format!("https://www.youtube.com/watch?v={id}")).ok())
            .or_else(|| watch_url.cloned());
        let embed_player = canonical_url
            .as_ref()
            .and_then(|u| Self::embed_player(u, None, None));

        let Some(video_id) = video_id else {
            return VideoStreamPlaybackPlan {
                direct_streams: Vec::new(),
                dash_manifest: None,
                locked_qualities: Vec::new(),
                platform: Some(VideoAuthPlatform::Youtube),
                account,
                embed_player,
                watch_url: canonical_url.map(|u| u.to_string()),
                video_metadata: build_basic_stream_metadata(
                    None,
                    None,
                    false,
                    post.video_duration_seconds,
                    None,
                ),
            };
        };

        let mut direct_streams = Vec::new();
        let mut hls_streams = Vec::new();
        let mut dash_manifest: Option<VideoDashManifest> = None;
        let mut seen = HashSet::new();

        for profile in [
            YouTubeClientProfile::Ios,
            YouTubeClientProfile::Android,
            YouTubeClientProfile::TvEmbedded,
        ] {
            let Some(payload) = Self::fetch_youtube_player_response(&video_id, profile).await
            else {
                continue;
            };
            let Some(streaming_data) = payload.get("streamingData") else {
                continue;
            };

            let mut headers = BTreeMap::new();
            headers.insert("User-Agent".to_string(), profile.user_agent().to_string());
            headers.insert(
                "Referer".to_string(),
                "https://www.youtube.com/".to_string(),
            );

            if dash_manifest.is_none() {
                if let Some(parsed_dash) = parse_youtube_innertube_dash_manifest(&payload, &headers)
                {
                    dash_manifest = Some(parsed_dash);
                }
            }

            if let Some(formats) = streaming_data.get("formats").and_then(Value::as_array) {
                let mut progressive: Vec<(VideoDirectStream, i64)> = formats
                    .iter()
                    .filter_map(|entry| {
                        let url_str = entry.get("url")?.as_str()?;
                        let u = Url::parse(url_str).ok()?;
                        if !SocialPostResolver::is_safe_public_media_url(&u) {
                            return None;
                        }
                        let mime = entry
                            .get("mimeType")
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .to_ascii_lowercase();
                        if !mime.contains("video/mp4") {
                            return None;
                        }
                        let height = parse_i64(entry.get("height"))
                            .and_then(|v| u32::try_from(v).ok())
                            .filter(|&h| h >= 144);
                        let width = parse_i64(entry.get("width"))
                            .and_then(|v| u32::try_from(v).ok())
                            .filter(|&w| w > 0);
                        let fps = parse_i64(entry.get("fps"))
                            .and_then(|v| u32::try_from(v).ok())
                            .filter(|&f| f > 0);
                        let avg_bitrate = parse_i64(entry.get("averageBitrate"))
                            .and_then(|v| u64::try_from(v).ok())
                            .filter(|&b| b > 0);
                        let bitrate = avg_bitrate.or_else(|| {
                            parse_i64(entry.get("bitrate"))
                                .and_then(|v| u64::try_from(v).ok())
                                .filter(|&b| b > 0)
                        });
                        let content_length = parse_i64(entry.get("contentLength"))
                            .and_then(|v| u64::try_from(v).ok())
                            .filter(|&b| b > 0);
                        let approx_dur_s = parse_f64(entry.get("approxDurationMs"))
                            .filter(|&ms| ms > 0.0)
                            .map(|ms| ms / 1000.0);
                        let audio_sample_rate = parse_i64(entry.get("audioSampleRate"))
                            .and_then(|v| u32::try_from(v).ok())
                            .filter(|&sr| sr > 0);
                        let audio_channels = parse_i64(entry.get("audioChannels"))
                            .and_then(|v| u8::try_from(v).ok())
                            .filter(|&ch| ch > 0);
                        let codec =
                            extract_codec_from_mime(&mime).or_else(|| Some("H.264".to_string()));
                        let audio_codec = extract_audio_codec_from_mime(&mime);
                        let bucket_h = height.map(canonical_resolution_bucket);
                        let label = bucket_h.map(|h| quality_label_for_height(h, fps));
                        let quality_label = entry
                            .get("qualityLabel")
                            .and_then(Value::as_str)
                            .map(str::trim)
                            .filter(|s| !s.is_empty())
                            .map(str::to_string)
                            .or_else(|| label.clone());
                        let badge = bucket_h.and_then(|h| quality_badge_for_height(h, fps));
                        let rank = i64::from(height.unwrap_or(0)) * 10_000
                            + (bitrate.unwrap_or(0) / 1_000) as i64;
                        let mut stream_info = VideoTechnicalMetadata {
                            container_format: container_format_from_mime_or_url(
                                Some(&mime),
                                Some(u.as_str()),
                                false,
                            ),
                            mime_type: Some("video/mp4".to_string()),
                            width,
                            height,
                            duration_seconds: approx_dur_s.or(post.video_duration_seconds),
                            file_size_bytes: content_length,
                            overall_bitrate_bps: bitrate,
                            video_codec: codec.clone(),
                            frame_rate: fps.map(f64::from),
                            audio_codec,
                            audio_sample_rate,
                            audio_channels,
                            quality_label,
                            ..Default::default()
                        };
                        stream_info.sanitize();
                        let stream = VideoDirectStream {
                            url: u.to_string(),
                            http_headers: headers.clone(),
                            is_hls: false,
                            id: bucket_h.map(|h| format!("yt:prog:{h}")),
                            label,
                            height: bucket_h,
                            width,
                            fps,
                            codec,
                            bitrate,
                            badge,
                            stream_info: (!stream_info.is_empty()).then_some(stream_info),
                        };
                        Some((stream, rank))
                    })
                    .collect();
                progressive.sort_by_key(|(_, rank)| std::cmp::Reverse(*rank));

                for (stream, _) in progressive {
                    if seen.insert(stream.url.clone()) {
                        direct_streams.push(stream);
                    }
                }
            }

            if let Some(hls_str) = streaming_data.get("hlsManifestUrl").and_then(Value::as_str) {
                if let Ok(hls_url) = Url::parse(hls_str) {
                    if SocialPostResolver::is_safe_public_media_url(&hls_url)
                        && seen.insert(hls_url.as_str().to_string())
                    {
                        let mut stream =
                            VideoDirectStream::simple(hls_url.to_string(), headers.clone(), true);
                        stream.id = Some("yt:hls:auto".to_string());
                        stream.label = Some("自适应高清 (HLS)".to_string());
                        stream.badge = Some("自适应".to_string());
                        hls_streams.push(stream);
                    }
                }
            }

            if dash_manifest.is_some() || !hls_streams.is_empty() || !direct_streams.is_empty() {
                break;
            }
        }

        // When `yt-dlp` is installed and we lack high-res (>= 1080P) adaptive/HLS streams (or user
        // signed in for cookie-backed HD streams), probe with bounded timeout so YouTube's
        // signatureCipher / n-param throttling is cleanly resolved without downloading to disk.
        let has_high_res_dash = dash_manifest
            .as_ref()
            .is_some_and(|m| m.video_tracks.iter().any(|t| t.height >= 1080));
        if (!has_high_res_dash && hls_streams.is_empty()) || !cookies.is_empty() {
            if let (Some(ref c), Some(stage_dir)) = (&canonical_url, staging_dir) {
                if let Some(json) = Self::probe_formats_via_yt_dlp_json_bounded(
                    c.as_str(),
                    cookies,
                    stage_dir,
                    Duration::from_secs(10),
                )
                .await
                {
                    let parsed =
                        parse_yt_dlp_playback_streams(&json, Some("https://www.youtube.com/"));
                    for stream in parsed {
                        if seen.insert(stream.url.clone()) {
                            if stream.is_hls {
                                hls_streams.insert(0, stream);
                            } else {
                                direct_streams.push(stream);
                            }
                        }
                    }
                }
            }
        }

        // Last-resort zero-download `yt-dlp -g` fallback when no stream was resolved yet
        if dash_manifest.is_none() && hls_streams.is_empty() && direct_streams.is_empty() {
            if let Some(ref c) = canonical_url {
                if let Some(ytdlp_stream) =
                    Self::resolve_direct_stream_via_yt_dlp_if_available(c.as_str()).await
                {
                    if seen.insert(ytdlp_stream.url.clone()) {
                        if ytdlp_stream.is_hls {
                            hls_streams.push(ytdlp_stream);
                        } else {
                            direct_streams.push(ytdlp_stream);
                        }
                    }
                }
            }
        }

        // Keep multi-resolution HLS manifests first when present (Shaka Player supports HLS
        // multi-variant quality switching on Windows WebView2), followed by progressive MP4 streams
        // sorted highest-resolution first.
        direct_streams.sort_by(|a, b| {
            b.height
                .unwrap_or(0)
                .cmp(&a.height.unwrap_or(0))
                .then_with(|| b.bitrate.unwrap_or(0).cmp(&a.bitrate.unwrap_or(0)))
        });
        let mut ordered_streams = Vec::with_capacity(direct_streams.len() + hls_streams.len());
        ordered_streams.extend(direct_streams);
        ordered_streams.extend(hls_streams);

        let mut video_metadata = dash_manifest
            .as_ref()
            .and_then(video_metadata_from_dash_manifest);
        if let Some(first_info) = ordered_streams.iter().find_map(|s| s.stream_info.as_ref()) {
            match video_metadata.as_mut() {
                Some(meta) => meta.merge_missing(first_info),
                None => video_metadata = Some(first_info.clone()),
            }
        }
        if let Some(dur) = post.video_duration_seconds.filter(|&d| d > 0.0) {
            let meta = video_metadata.get_or_insert_with(VideoTechnicalMetadata::default);
            if meta.duration_seconds.is_none() {
                meta.duration_seconds = Some(dur);
            }
        }
        let video_metadata = video_metadata
            .map(|mut m| {
                m.sanitize();
                m
            })
            .filter(|m| !m.is_empty());

        VideoStreamPlaybackPlan {
            direct_streams: ordered_streams,
            dash_manifest,
            locked_qualities: Vec::new(),
            platform: Some(VideoAuthPlatform::Youtube),
            account,
            embed_player,
            watch_url: canonical_url.map(|u| u.to_string()),
            video_metadata,
        }
    }

    /// Optional zero-download helper: resolves a direct streaming URL via `yt-dlp -g` with a
    /// bounded timeout (`6s`) and `CREATE_NO_WINDOW` on Windows. Never downloads media to disk.
    async fn resolve_direct_stream_via_yt_dlp_if_available(
        page_url: &str,
    ) -> Option<VideoDirectStream> {
        let parsed = Url::parse(page_url.trim()).ok()?;
        if crate::net_safety::validate_public_url_with_dns(&parsed, false)
            .await
            .is_err()
        {
            return None;
        }
        let binary = tokio::task::spawn_blocking(find_yt_dlp_binary)
            .await
            .ok()
            .flatten()?;
        let url_owned = parsed.to_string();
        let referer = url_owned.clone();

        let mut cmd = tokio::process::Command::new(binary);
        cmd.args([
            "--ignore-config",
            "--proto",
            "+https,+http",
            "--no-playlist",
            "--no-warnings",
            "-g",
            "-f",
            "best[ext=mp4]/best[protocol*=m3u8]/best",
        ]);
        apply_yt_dlp_js_runtime(&mut cmd);
        cmd.args(["--", &url_owned]);

        let output = run_command_bounded(cmd, Duration::from_secs(7), 256 * 1024, 0)
            .await
            .ok()?;
        if !output.status.success() {
            return None;
        }
        let stdout = String::from_utf8_lossy(&output.stdout);
        let first_line = stdout
            .lines()
            .map(str::trim)
            .find(|line| line.starts_with("https://") || line.starts_with("http://"))?;
        let stream_url = Url::parse(first_line).ok()?;
        if !SocialPostResolver::is_safe_public_media_url(&stream_url) {
            return None;
        }
        let is_hls = is_hls_url(&stream_url);
        let mut headers = BTreeMap::new();
        headers.insert("Referer".to_string(), referer);
        headers.insert("User-Agent".to_string(), BROWSER_UA.to_string());
        let mut stream = VideoDirectStream::simple(stream_url.to_string(), headers, is_hls);
        if is_hls {
            stream.label = Some("自适应流 (HLS)".to_string());
        }
        Some(stream)
    }

    // MARK: - 2. Resolution Probing & Explicit On-Demand Video Download

    /// Probes available download resolutions, login status, and local high-res toolchain readiness
    /// (`yt-dlp` + `ffmpeg`) for a video bookmark or generic web video URL.
    #[allow(clippy::too_many_arguments)]
    pub async fn probe_video_download_options(
        page_url: &str,
        post: Option<&SocialPostMetadata>,
        direct_stream_url: Option<&Url>,
        title_hint: &str,
        duration_hint: Option<f64>,
        account: Option<VideoPlatformAccountStatus>,
        cookies: &[VideoCookieEntry],
        staging_dir: &Path,
    ) -> VideoDownloadProbeResult {
        let toolchain = tokio::task::spawn_blocking(probe_video_download_toolchain)
            .await
            .unwrap_or_default();

        let parsed_page = Url::parse(page_url.trim()).ok();
        let platform = post
            .and_then(|p| VideoAuthPlatform::from_social_platform(&p.platform))
            .or_else(|| {
                parsed_page
                    .as_ref()
                    .and_then(VideoAuthPlatform::detect_from_url)
            });

        let platform_label = match platform {
            Some(p) => p.display_name().to_string(),
            None => parsed_page
                .as_ref()
                .and_then(|u| u.host_str())
                .map(|h| h.trim_start_matches("www.").to_string())
                .unwrap_or_else(|| "网页视频".to_string()),
        };
        let title = post
            .and_then(|p| p.article_title.as_deref())
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .unwrap_or(title_hint.trim())
            .to_string();
        let duration_seconds = post
            .and_then(|p| p.video_duration_seconds)
            .or(duration_hint)
            .filter(|&d| d > 0.0);

        let signed_in = account.as_ref().is_some_and(|a| a.signed_in);
        let is_vip = account.as_ref().is_some_and(|a| a.is_vip);

        let mut options = match platform {
            Some(VideoAuthPlatform::Bilibili) => {
                Self::probe_bilibili_quality_options(
                    page_url,
                    post,
                    duration_seconds,
                    signed_in,
                    is_vip,
                    toolchain.ffmpeg_installed,
                    cookies,
                )
                .await
            }
            Some(VideoAuthPlatform::Youtube) => {
                Self::probe_youtube_quality_options(
                    page_url,
                    post,
                    signed_in,
                    &toolchain,
                    cookies,
                    staging_dir,
                )
                .await
            }
            Some(VideoAuthPlatform::Douyin) => {
                Self::probe_generic_or_douyin_quality_options(
                    page_url,
                    direct_stream_url,
                    Some(VideoAuthPlatform::Douyin),
                    signed_in,
                    &toolchain,
                    cookies,
                    staging_dir,
                )
                .await
            }
            None => {
                Self::probe_generic_or_douyin_quality_options(
                    page_url,
                    direct_stream_url,
                    None,
                    signed_in,
                    &toolchain,
                    cookies,
                    staging_dir,
                )
                .await
            }
        };

        if options.is_empty() {
            options = fallback_default_quality_options(platform, signed_in, &toolchain);
        }

        let recommended_option_id = select_recommended_quality_id(&options, &toolchain);

        let login_guidance = match platform {
            Some(VideoAuthPlatform::Bilibili) if !signed_in => Some(
                "当前未登录 Bilibili，默认仅可下载 480P / 720P。登录 B 站账号可解锁 1080P 高清，大会员支持 1080P60 与 4K 超清。"
                    .to_string(),
            ),
            Some(VideoAuthPlatform::Bilibili) if signed_in && !is_vip => {
                let has_vip_locked = options.iter().any(|o| o.requires_vip);
                if has_vip_locked {
                    Some("当前 B 站账号已解锁 1080P 高清；标有「大会员」的 1080P60 / 4K 规格需要大会员权限。".to_string())
                } else {
                    None
                }
            }
            Some(VideoAuthPlatform::Youtube) if !signed_in => Some(
                "登录 YouTube / Google 账号可稳定获取 1080P / 2K / 4K 高清流，并支持受年龄或风控限制的视频。"
                    .to_string(),
            ),
            Some(VideoAuthPlatform::Douyin) if !signed_in => Some(
                "登录抖音账号后可获取更稳定的高清源流，避免游客链接过期导致下载失败。".to_string(),
            ),
            _ => None,
        };

        let needs_ffmpeg_any = options.iter().any(|o| o.requires_ffmpeg);
        let needs_yt_dlp_any = options.iter().any(|o| o.requires_yt_dlp);
        let engine_guidance = if !toolchain.ready_for_high_res
            && (needs_ffmpeg_any || needs_yt_dlp_any)
        {
            if !toolchain.yt_dlp_installed && !toolchain.ffmpeg_installed {
                Some(
                    "1080P 及以上高清视频为音视频分离流，一键安装高清下载组件（yt-dlp + FFmpeg）即可自动解析并无损合并为 MP4。"
                        .to_string(),
                )
            } else if !toolchain.ffmpeg_installed {
                Some(
                    "检测到缺少 FFmpeg，一键安装后即可自动无损合并 1080P / 4K 高清音视频轨道。"
                        .to_string(),
                )
            } else {
                Some(
                    "检测到缺少 yt-dlp，一键安装后即可解析并下载 YouTube 及主流站点的高清分辨率。"
                        .to_string(),
                )
            }
        } else {
            None
        };

        VideoDownloadProbeResult {
            platform,
            platform_label,
            title,
            duration_seconds,
            account,
            toolchain,
            options,
            recommended_option_id,
            login_guidance,
            engine_guidance,
        }
    }

    async fn probe_bilibili_quality_options(
        page_url: &str,
        post: Option<&SocialPostMetadata>,
        duration_seconds: Option<f64>,
        signed_in: bool,
        is_vip: bool,
        ffmpeg_installed: bool,
        cookies: &[VideoCookieEntry],
    ) -> Vec<VideoQualityOption> {
        let cookie_header = build_http_cookie_header(cookies, "api.bilibili.com");
        let Some((bvid, cid)) =
            Self::resolve_bilibili_bvid_cid(page_url, post, cookie_header.as_deref()).await
        else {
            return Vec::new();
        };
        let Some(playurl) =
            Self::fetch_bilibili_playurl_payload(&bvid, cid, 127, true, cookie_header.as_deref())
                .await
        else {
            return Vec::new();
        };
        parse_bilibili_quality_options(
            &playurl,
            duration_seconds,
            signed_in,
            is_vip,
            ffmpeg_installed,
        )
    }

    async fn probe_youtube_quality_options(
        page_url: &str,
        post: Option<&SocialPostMetadata>,
        signed_in: bool,
        toolchain: &VideoDownloadToolchainStatus,
        cookies: &[VideoCookieEntry],
        staging_dir: &Path,
    ) -> Vec<VideoQualityOption> {
        let canonical = post
            .map(|p| p.original_url.as_str())
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(page_url);

        if toolchain.yt_dlp_installed {
            if let Some(json) =
                Self::probe_formats_via_yt_dlp_json(canonical, cookies, staging_dir).await
            {
                let parsed = parse_yt_dlp_json_quality_options(
                    &json,
                    Some(VideoAuthPlatform::Youtube),
                    signed_in,
                    toolchain.ffmpeg_installed,
                );
                if !parsed.is_empty() {
                    return parsed;
                }
            }
        }

        let video_id = post
            .and_then(|p| p.video_id.as_deref())
            .filter(|id| VideoPlatformURLParser::is_valid_youtube_id(id))
            .map(str::to_string)
            .or_else(|| {
                let u = Url::parse(canonical).ok()?;
                match VideoPlatformURLParser::parse(&u)? {
                    VideoPlatformReference::Youtube { video_id, .. } => Some(video_id),
                    _ => None,
                }
            });

        if let Some(vid) = video_id {
            for profile in [
                YouTubeClientProfile::Ios,
                YouTubeClientProfile::Android,
                YouTubeClientProfile::TvEmbedded,
            ] {
                if let Some(payload) = Self::fetch_youtube_player_response(&vid, profile).await {
                    let parsed = parse_youtube_innertube_quality_options(
                        &payload,
                        toolchain.yt_dlp_installed,
                        toolchain.ffmpeg_installed,
                    );
                    if !parsed.is_empty() {
                        return parsed;
                    }
                }
            }
        }
        Vec::new()
    }

    async fn probe_generic_or_douyin_quality_options(
        page_url: &str,
        direct_stream_url: Option<&Url>,
        platform: Option<VideoAuthPlatform>,
        signed_in: bool,
        toolchain: &VideoDownloadToolchainStatus,
        cookies: &[VideoCookieEntry],
        staging_dir: &Path,
    ) -> Vec<VideoQualityOption> {
        let mut options = Vec::new();
        if toolchain.yt_dlp_installed {
            if let Some(json) =
                Self::probe_formats_via_yt_dlp_json(page_url, cookies, staging_dir).await
            {
                options = parse_yt_dlp_json_quality_options(
                    &json,
                    platform,
                    signed_in,
                    toolchain.ffmpeg_installed,
                );
            }
        }

        if let Some(direct) = direct_stream_url {
            let now_unix = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_secs() as i64)
                .unwrap_or(0);
            let is_douyin_stream = DouyinURLParser::is_douyin_video_host(direct.host_str())
                && (DouyinURLParser::parse(direct).is_none()
                    || direct
                        .path()
                        .to_ascii_lowercase()
                        .contains("/aweme/v1/play"));
            let douyin_expired =
                is_douyin_stream && DouyinURLParser::is_stream_url_expired(direct, now_unix);
            if SocialPostResolver::is_safe_public_media_url(direct)
                && (Self::looks_like_direct_video_stream_url(direct) || is_douyin_stream)
                && !douyin_expired
            {
                let has_progressive = options.iter().any(|o| o.is_progressive);
                if !has_progressive {
                    options.push(VideoQualityOption {
                        id: "direct:default".to_string(),
                        label: if options.is_empty() {
                            "默认直链视频".to_string()
                        } else {
                            "快速直链下载".to_string()
                        },
                        height: 720,
                        width: None,
                        fps: None,
                        codec: Some("MP4".to_string()),
                        file_size_bytes: None,
                        format_selector: None,
                        bilibili_qn: None,
                        requires_login: false,
                        requires_vip: false,
                        requires_ffmpeg: false,
                        requires_yt_dlp: false,
                        is_progressive: true,
                        badge: Some("免组件直下".to_string()),
                    });
                }
            }
        }
        options
    }

    async fn probe_formats_via_yt_dlp_json(
        page_url: &str,
        cookies: &[VideoCookieEntry],
        staging_dir: &Path,
    ) -> Option<Value> {
        Self::probe_formats_via_yt_dlp_json_bounded(
            page_url,
            cookies,
            staging_dir,
            Duration::from_secs(18),
        )
        .await
    }

    async fn probe_formats_via_yt_dlp_json_bounded(
        page_url: &str,
        cookies: &[VideoCookieEntry],
        staging_dir: &Path,
        timeout: Duration,
    ) -> Option<Value> {
        let parsed = Url::parse(page_url.trim()).ok()?;
        if crate::net_safety::validate_public_url_with_dns(&parsed, false)
            .await
            .is_err()
        {
            return None;
        }
        let binary = tokio::task::spawn_blocking(find_yt_dlp_binary)
            .await
            .ok()
            .flatten()?;
        let cookie_file = if !cookies.is_empty() {
            let dir_owned = staging_dir.to_path_buf();
            let cookies_owned = cookies.to_vec();
            tokio::task::spawn_blocking(move || {
                EphemeralCookieFile::create(&dir_owned, &cookies_owned).ok()
            })
            .await
            .ok()
            .flatten()
        } else {
            None
        };
        let url_owned = parsed.to_string();

        // Keep `_cookie_guard` alive until `run_command_bounded` finishes (including explicit
        // `child.kill().await; child.wait().await;` on timeout) so Windows never locks removal.
        let _cookie_guard = cookie_file;
        let mut cmd = tokio::process::Command::new(binary);
        cmd.args([
            "--ignore-config",
            "--proto",
            "+https,+http",
            "--no-playlist",
            "--no-warnings",
            "--dump-single-json",
        ]);
        if let Some(ref cf) = _cookie_guard {
            cmd.arg("--cookies").arg(cf.path());
        }
        apply_yt_dlp_js_runtime(&mut cmd);
        cmd.args(["--", &url_owned]);

        let output = run_command_bounded(cmd, timeout, 16 * 1024 * 1024, 0)
            .await
            .ok()?;
        if !output.status.success() {
            return None;
        }
        serde_json::from_slice::<Value>(&output.stdout).ok()
    }

    pub async fn download_video(
        post: &SocialPostMetadata,
        directory: &Path,
        base_name: &str,
    ) -> CoreResult<PathBuf> {
        Self::download_video_with_options(post, directory, base_name, None, &[]).await
    }

    /// Downloads a Bilibili or YouTube video using optional resolution preference and encrypted
    /// platform session cookies (supports Bilibili DASH + FFmpeg lossless muxing and `yt-dlp`).
    pub async fn download_video_with_options(
        post: &SocialPostMetadata,
        directory: &Path,
        base_name: &str,
        preference: Option<&VideoDownloadPreference>,
        cookies: &[VideoCookieEntry],
    ) -> CoreResult<PathBuf> {
        match post.platform {
            SocialPlatform::Bilibili => {
                Self::download_bilibili_video_with_options(
                    post, directory, base_name, preference, cookies,
                )
                .await
            }
            SocialPlatform::Youtube => {
                Self::download_youtube_video_with_options(
                    post, directory, base_name, preference, cookies,
                )
                .await
            }
            _ => Err(CoreError::InvalidOperation(
                "无法识别该视频链接。".to_string(),
            )),
        }
    }

    /// Platform-agnostic helper for mobile runtimes (e.g., Android `MediaMuxer`) that lack desktop
    /// `ffmpeg` / `yt-dlp` binaries: downloads separate DASH H.264/HEVC video and AAC audio tracks
    /// into `directory` so the host platform can losslessly remux them into a single `.mp4`.
    pub async fn download_dash_tracks_for_external_mux(
        post: &SocialPostMetadata,
        directory: &Path,
        preference: Option<&VideoDownloadPreference>,
        cookies: &[VideoCookieEntry],
    ) -> CoreResult<(PathBuf, Option<PathBuf>)> {
        match post.platform {
            SocialPlatform::Bilibili => {
                let cookie_header = build_http_cookie_header(cookies, "api.bilibili.com");
                let Some((resolved_bvid, resolved_cid)) = Self::resolve_bilibili_bvid_cid(
                    &post.original_url,
                    Some(post),
                    cookie_header.as_deref(),
                )
                .await
                else {
                    return Err(CoreError::Media(
                        "无法解析 B 站视频 BV 号或分 P CID".to_string(),
                    ));
                };
                let referer = format!("https://www.bilibili.com/video/{resolved_bvid}");
                let requested_qn = preference.and_then(|p| p.bilibili_qn).or_else(|| {
                    preference
                        .and_then(|p| p.max_height)
                        .map(height_to_bilibili_qn)
                });
                let target_qn = requested_qn.unwrap_or(120);
                let Some(payload) = Self::fetch_bilibili_playurl_payload(
                    &resolved_bvid,
                    resolved_cid,
                    target_qn,
                    true,
                    cookie_header.as_deref(),
                )
                .await
                else {
                    return Err(CoreError::Media(
                        "无法获取 B 站 DASH 高清流信息，请检查网络或登录状态。".to_string(),
                    ));
                };
                let Some((video_urls, audio_urls)) =
                    select_bilibili_dash_pair(&payload, requested_qn)
                else {
                    return Err(CoreError::Media(
                        "该 B 站视频暂未返回可用的 DASH 音视频轨道。".to_string(),
                    ));
                };

                let token = uuid::Uuid::new_v4().simple().to_string();
                let video_tmp = directory.join(format!("dash-v-{token}.m4s"));
                let audio_tmp = directory.join(format!("dash-a-{token}.m4s"));
                let has_audio = !audio_urls.is_empty();

                let v_fut = async {
                    for u in &video_urls {
                        if Self::download_raw_file_to_path(
                            u,
                            &video_tmp,
                            BROWSER_UA,
                            Some(&referer),
                            &[],
                        )
                        .await
                        {
                            return true;
                        }
                    }
                    false
                };
                let a_fut = async {
                    if !has_audio {
                        return true;
                    }
                    for u in &audio_urls {
                        if Self::download_raw_file_to_path(
                            u,
                            &audio_tmp,
                            BROWSER_UA,
                            Some(&referer),
                            &[],
                        )
                        .await
                        {
                            return true;
                        }
                    }
                    false
                };

                let (v_ok, a_ok) = tokio::join!(v_fut, a_fut);
                if !v_ok || !a_ok {
                    let _ = tokio::fs::remove_file(&video_tmp).await;
                    let _ = tokio::fs::remove_file(&audio_tmp).await;
                    return Err(CoreError::Media(
                        "下载 B 站 DASH 音视频轨道失败，请稍后重试或切换其他清晰度。".to_string(),
                    ));
                }
                Ok((video_tmp, has_audio.then_some(audio_tmp)))
            }
            SocialPlatform::Youtube => {
                let video_id = post
                    .video_id
                    .as_deref()
                    .filter(|id| VideoPlatformURLParser::is_valid_youtube_id(id))
                    .map(str::to_string)
                    .or_else(|| {
                        let u = Url::parse(&post.original_url).ok()?;
                        match VideoPlatformURLParser::parse(&u)? {
                            VideoPlatformReference::Youtube { video_id, .. } => Some(video_id),
                            _ => None,
                        }
                    });
                let Some(video_id) = video_id else {
                    return Err(CoreError::Media("无法解析 YouTube 视频 ID".to_string()));
                };
                let target_max_height = preference.and_then(|p| p.max_height).map(i64::from);

                for profile in [
                    YouTubeClientProfile::Ios,
                    YouTubeClientProfile::Android,
                    YouTubeClientProfile::TvEmbedded,
                ] {
                    let Some(payload) =
                        Self::fetch_youtube_player_response(&video_id, profile).await
                    else {
                        continue;
                    };
                    let Some(adaptive) = payload
                        .get("streamingData")
                        .and_then(|s| s.get("adaptiveFormats"))
                        .and_then(Value::as_array)
                    else {
                        continue;
                    };

                    let mut video_candidates: Vec<(Url, i64, u8, i64)> = Vec::new();
                    let mut audio_candidates: Vec<(Url, i64)> = Vec::new();

                    for entry in adaptive {
                        let Some(url_str) = entry.get("url").and_then(Value::as_str) else {
                            continue;
                        };
                        let Ok(u) = Url::parse(url_str) else {
                            continue;
                        };
                        if !SocialPostResolver::is_safe_public_media_url(&u) {
                            continue;
                        }
                        let mime = entry
                            .get("mimeType")
                            .and_then(Value::as_str)
                            .unwrap_or("")
                            .to_ascii_lowercase();
                        let bitrate = parse_i64(entry.get("bitrate")).unwrap_or(0);
                        if mime.starts_with("video/mp4") {
                            let height = parse_i64(entry.get("height")).unwrap_or(0);
                            if height <= 0 {
                                continue;
                            }
                            let codec_rank = if mime.contains("avc1") {
                                3
                            } else if mime.contains("hvc1") || mime.contains("hev1") {
                                2
                            } else {
                                0
                            };
                            if codec_rank == 0 {
                                continue;
                            }
                            video_candidates.push((u, height, codec_rank, bitrate));
                        } else if mime.starts_with("audio/mp4") {
                            audio_candidates.push((u, bitrate));
                        }
                    }

                    if video_candidates.is_empty() || audio_candidates.is_empty() {
                        continue;
                    }

                    if let Some(cap) = target_max_height {
                        let bounded: Vec<_> = video_candidates
                            .iter()
                            .filter(|(_, h, _, _)| *h <= cap)
                            .cloned()
                            .collect();
                        if !bounded.is_empty() {
                            video_candidates = bounded;
                        }
                    }
                    video_candidates
                        .sort_by_key(|(_, h, c_rank, br)| std::cmp::Reverse((*h, *c_rank, *br)));
                    audio_candidates.sort_by_key(|(_, br)| std::cmp::Reverse(*br));

                    let token = uuid::Uuid::new_v4().simple().to_string();
                    let video_tmp = directory.join(format!("yt-v-{token}.mp4"));
                    let audio_tmp = directory.join(format!("yt-a-{token}.m4a"));
                    let ua = profile.user_agent();
                    let referer = Some("https://www.youtube.com/");

                    let v_urls: Vec<Url> = video_candidates
                        .into_iter()
                        .take(3)
                        .map(|(u, _, _, _)| u)
                        .collect();
                    let a_urls: Vec<Url> = audio_candidates
                        .into_iter()
                        .take(3)
                        .map(|(u, _)| u)
                        .collect();

                    let v_fut = async {
                        for u in &v_urls {
                            if Self::download_raw_file_to_path(u, &video_tmp, ua, referer, &[])
                                .await
                            {
                                return true;
                            }
                        }
                        false
                    };
                    let a_fut = async {
                        for u in &a_urls {
                            if Self::download_raw_file_to_path(u, &audio_tmp, ua, referer, &[])
                                .await
                            {
                                return true;
                            }
                        }
                        false
                    };

                    let (v_ok, a_ok) = tokio::join!(v_fut, a_fut);
                    if v_ok && a_ok {
                        return Ok((video_tmp, Some(audio_tmp)));
                    }
                    let _ = tokio::fs::remove_file(&video_tmp).await;
                    let _ = tokio::fs::remove_file(&audio_tmp).await;
                }

                Err(CoreError::Media(
                    "YouTube 当前限制了该清晰度的直接轨道获取，建议尝试较低的免组件直下清晰度，或在桌面端下载后同步至手机。".to_string(),
                ))
            }
            _ => Err(CoreError::InvalidOperation(
                "当前平台不支持原生 DASH 轨道下载。".to_string(),
            )),
        }
    }

    /// Universal on-demand video downloader for arbitrary webpage links (direct MP4/WebM/MOV HTTP
    /// download first, falling back to local `yt-dlp` on PATH when available).
    pub async fn download_generic_web_video(
        page_url: &str,
        direct_stream_url: Option<&Url>,
        directory: &Path,
        base_name: &str,
    ) -> CoreResult<PathBuf> {
        Self::download_generic_web_video_with_options(
            page_url,
            direct_stream_url,
            directory,
            base_name,
            None,
            &[],
        )
        .await
    }

    /// Universal on-demand video downloader with optional resolution preference & session cookies.
    pub async fn download_generic_web_video_with_options(
        page_url: &str,
        direct_stream_url: Option<&Url>,
        directory: &Path,
        base_name: &str,
        preference: Option<&VideoDownloadPreference>,
        cookies: &[VideoCookieEntry],
    ) -> CoreResult<PathBuf> {
        let prefer_yt_dlp_quality = preference.is_some_and(|p| {
            p.format_selector
                .as_deref()
                .is_some_and(|s| !s.trim().is_empty())
                || p.quality_id
                    .as_deref()
                    .is_some_and(|id| id.starts_with("ytdlp:"))
        });

        let mut attempted_yt_dlp = false;
        let mut yt_dlp_err: Option<CoreError> = None;

        if prefer_yt_dlp_quality {
            attempted_yt_dlp = true;
            match Self::download_via_yt_dlp_with_options(
                page_url, directory, base_name, preference, cookies,
            )
            .await
            {
                Ok(file) => return Ok(file),
                Err(yt_err) if direct_stream_url.is_none() => return Err(yt_err),
                Err(yt_err) => {
                    yt_dlp_err = Some(yt_err);
                }
            }
        }

        if let Some(direct) = direct_stream_url {
            if SocialPostResolver::is_safe_public_media_url(direct) {
                let lower = direct.as_str().to_ascii_lowercase();
                let is_douyin_stream = DouyinURLParser::is_douyin_video_host(direct.host_str())
                    && (DouyinURLParser::parse(direct).is_none()
                        || lower.contains("/aweme/v1/play"));
                let looks_direct = lower.contains(".mp4")
                    || lower.contains(".mov")
                    || lower.contains(".m4v")
                    || lower.contains(".webm")
                    || lower.contains("video")
                    || is_douyin_stream;
                let parsed_page_referer = Url::parse(page_url.trim())
                    .ok()
                    .filter(|u| matches!(u.scheme(), "http" | "https"))
                    .map(|u| u.to_string());
                let referer = if is_douyin_stream {
                    Some(DOUYIN_REFERER)
                } else {
                    parsed_page_referer.as_deref()
                };
                if looks_direct {
                    if let Some(file) = Self::download_stream_file_with_cookies(
                        direct, directory, base_name, BROWSER_UA, referer, cookies,
                    )
                    .await
                    {
                        return Ok(file);
                    }
                }
            }
        }

        if attempted_yt_dlp {
            return Err(yt_dlp_err
                .unwrap_or_else(|| CoreError::Media("视频下载失败，请稍后重试。".to_string())));
        }

        Self::download_via_yt_dlp_with_options(page_url, directory, base_name, preference, cookies)
            .await
    }

    async fn resolve_bilibili_bvid_cid(
        page_url: &str,
        post: Option<&SocialPostMetadata>,
        cookie_header: Option<&str>,
    ) -> Option<(String, i64)> {
        let mut bvid = post
            .and_then(|p| p.video_id.as_deref())
            .map(str::trim)
            .filter(|s| is_valid_bilibili_video_id(s))
            .map(str::to_string);
        let mut aid: Option<i64> = None;
        let mut cid = post.and_then(|p| p.video_cid);
        let mut page: Option<u32> = None;

        let raw_url = post
            .map(|p| p.original_url.as_str())
            .filter(|s| !s.trim().is_empty())
            .unwrap_or(page_url);

        if let Ok(orig) = Url::parse(raw_url) {
            if let Some(VideoPlatformReference::Bilibili {
                bvid: pbv,
                aid: paid,
                short_url,
                page: ppage,
                ..
            }) = VideoPlatformURLParser::parse(&orig)
            {
                if bvid.is_none() {
                    bvid = pbv;
                }
                aid = paid;
                page = ppage;
                if bvid.is_none() && aid.is_none() {
                    if let Some(su) = short_url {
                        if let Some(expanded) = Self::expand_short_redirect(&su).await {
                            if let Some(VideoPlatformReference::Bilibili {
                                bvid: rbv,
                                aid: raid,
                                page: rpage,
                                ..
                            }) = VideoPlatformURLParser::parse(&expanded)
                            {
                                bvid = rbv;
                                aid = raid;
                                page = page.or(rpage);
                            }
                        }
                    }
                }
            }
        }

        if cid.unwrap_or(0) <= 0 || bvid.is_none() {
            if let Some(fresh) =
                Self::fetch_bilibili_view_info(bvid.as_deref(), aid, page, cookie_header).await
            {
                bvid = Some(fresh.bvid);
                cid = Some(fresh.cid);
            }
        }

        let valid_bvid = bvid.filter(|b| is_valid_bilibili_video_id(b))?;
        Some((valid_bvid, cid.filter(|&c| c > 0)?))
    }

    async fn fetch_bilibili_playurl_payload(
        bvid: &str,
        cid: i64,
        qn: u32,
        dash: bool,
        cookie_header: Option<&str>,
    ) -> Option<Value> {
        let wbi_keys = Self::fetch_wbi_keys().await;
        let endpoint = if wbi_keys.is_some() {
            "https://api.bilibili.com/x/player/wbi/playurl"
        } else {
            "https://api.bilibili.com/x/player/playurl"
        };
        let mut url = Url::parse(endpoint).ok()?;

        let mut params = BTreeMap::new();
        params.insert("bvid".to_string(), bvid.to_string());
        params.insert("cid".to_string(), cid.to_string());
        params.insert("qn".to_string(), qn.to_string());
        if dash {
            params.insert("fnval".to_string(), "4048".to_string());
            params.insert("fnver".to_string(), "0".to_string());
            params.insert("fourk".to_string(), "1".to_string());
        } else {
            params.insert("fnval".to_string(), "1".to_string());
            params.insert("platform".to_string(), "html5".to_string());
            params.insert("high_quality".to_string(), "1".to_string());
        }

        if let Some((ref img_key, ref sub_key)) = wbi_keys {
            let ts = SystemTime::now()
                .duration_since(UNIX_EPOCH)
                .map(|d| d.as_secs() as i64)
                .unwrap_or(0);
            let signed = Self::sign_bilibili_wbi(&params, img_key, sub_key, ts);
            let mut qp = url.query_pairs_mut();
            for (k, v) in signed {
                qp.append_pair(&k, &v);
            }
        } else {
            let mut qp = url.query_pairs_mut();
            for (k, v) in params {
                qp.append_pair(&k, &v);
            }
        }

        let mut req = Self::authenticated_api_client()?
            .get(url)
            .header("Referer", format!("https://www.bilibili.com/video/{bvid}"));
        if let Some(ck) = cookie_header.filter(|s| !s.is_empty()) {
            req = req.header("Cookie", ck);
        }
        let mut resp = req.send().await.ok()?;
        if !resp.status().is_success() {
            return None;
        }
        let root: Value = crate::net_safety::read_bounded_json(&mut resp, 4 * 1024 * 1024)
            .await
            .ok()?;
        if root.get("code").and_then(Value::as_i64) != Some(0) {
            return None;
        }
        Some(root)
    }

    async fn download_bilibili_video_with_options(
        post: &SocialPostMetadata,
        directory: &Path,
        base_name: &str,
        preference: Option<&VideoDownloadPreference>,
        cookies: &[VideoCookieEntry],
    ) -> CoreResult<PathBuf> {
        let cookie_header = build_http_cookie_header(cookies, "api.bilibili.com");
        let Some((resolved_bvid, resolved_cid)) = Self::resolve_bilibili_bvid_cid(
            &post.original_url,
            Some(post),
            cookie_header.as_deref(),
        )
        .await
        else {
            return Err(CoreError::Media(
                "无法解析 B 站视频 BV 号或分 P CID".to_string(),
            ));
        };

        let referer = format!("https://www.bilibili.com/video/{resolved_bvid}");
        let requested_qn = preference.and_then(|p| p.bilibili_qn).or_else(|| {
            preference
                .and_then(|p| p.max_height)
                .map(height_to_bilibili_qn)
        });
        let ffmpeg_bin = tokio::task::spawn_blocking(find_ffmpeg_binary)
            .await
            .ok()
            .flatten();

        // Refuse silent 360P/480P downgrade when user explicitly requested 1080P+ without FFmpeg.
        if requested_qn.is_some_and(|qn| qn >= 80) && ffmpeg_bin.is_none() {
            return Err(CoreError::Media(
                "1080P 及以上 B 站高清视频为音视频分离流，请先点击「一键安装高清组件」安装 FFmpeg 后再下载。"
                    .to_string(),
            ));
        }

        // 1. High-resolution DASH download + lossless FFmpeg muxing when ffmpeg is installed
        //    and user selected 1080P+ (or logged in with high-res preference / auto-best).
        let wants_dash = requested_qn
            .map(|qn| qn >= 80)
            .unwrap_or(!cookies.is_empty());
        if wants_dash {
            if let Some(ref ffmpeg_path) = ffmpeg_bin {
                let target_qn = requested_qn.unwrap_or(120);
                if let Some(payload) = Self::fetch_bilibili_playurl_payload(
                    &resolved_bvid,
                    resolved_cid,
                    target_qn,
                    true,
                    cookie_header.as_deref(),
                )
                .await
                {
                    if let Some((video_urls, audio_urls)) =
                        select_bilibili_dash_pair(&payload, requested_qn)
                    {
                        // NEVER forward Bilibili `SESSDATA` cookies to third-party media/PCDN hosts;
                        // signed media URLs authenticate solely via query tokens + Referer.
                        if let Some(muxed) = Self::download_bilibili_dash_and_mux(
                            &video_urls,
                            &audio_urls,
                            directory,
                            base_name,
                            &referer,
                            ffmpeg_path,
                        )
                        .await
                        {
                            return Ok(muxed);
                        }
                    }
                }
            }
        }

        // 2. If a high-res quality was explicitly selected (e.g. 1080P/4K), try yt-dlp with cookies
        //    before falling back to lower progressive streams.
        if requested_qn.is_some_and(|qn| qn >= 80) {
            if let Ok(file) = Self::download_via_yt_dlp_with_options(
                &post.original_url,
                directory,
                base_name,
                preference,
                cookies,
            )
            .await
            {
                return Ok(file);
            }
        }

        // 3. Native progressive MP4 (`durl`) download matching requested qn (or descending fallback).
        let streams = Self::fetch_bilibili_progressive_streams_with_options(
            &resolved_bvid,
            resolved_cid,
            requested_qn,
            cookie_header.as_deref(),
        )
        .await;
        for stream in streams {
            // Do not send SESSDATA cookies to third-party CDN hosts.
            if let Some(file) = Self::download_stream_file_with_cookies(
                &stream,
                directory,
                base_name,
                BROWSER_UA,
                Some(&referer),
                &[],
            )
            .await
            {
                return Ok(file);
            }
        }

        // 4. Final fallback via yt-dlp (with encrypted session cookies if signed in).
        if let Ok(file) = Self::download_via_yt_dlp_with_options(
            &post.original_url,
            directory,
            base_name,
            preference,
            cookies,
        )
        .await
        {
            return Ok(file);
        }

        Err(CoreError::Media(if cookies.is_empty() {
            "该 B 站视频暂无法直接获取 MP4 流，请登录 Bilibili 账号并安装高清下载组件后重试。"
                .to_string()
        } else {
            "该 B 站视频暂无法下载所选清晰度（可能需要大会员权限或登录已过期），请尝试切换清晰度或重新登录。".to_string()
        }))
    }

    async fn download_bilibili_dash_and_mux(
        video_urls: &[Url],
        audio_urls: &[Url],
        directory: &Path,
        base_name: &str,
        referer: &str,
        ffmpeg_bin: &Path,
    ) -> Option<PathBuf> {
        let token = uuid::Uuid::new_v4().simple().to_string();
        let video_tmp = directory.join(format!("bili-v-{token}.m4s"));
        let audio_tmp = directory.join(format!("bili-a-{token}.m4s"));
        let has_audio = !audio_urls.is_empty();

        let v_fut = async {
            for u in video_urls {
                if Self::download_raw_file_to_path(u, &video_tmp, BROWSER_UA, Some(referer), &[])
                    .await
                {
                    return true;
                }
            }
            false
        };
        let a_fut = async {
            if !has_audio {
                return true;
            }
            for u in audio_urls {
                if Self::download_raw_file_to_path(u, &audio_tmp, BROWSER_UA, Some(referer), &[])
                    .await
                {
                    return true;
                }
            }
            false
        };

        let (v_ok, a_ok) = tokio::join!(v_fut, a_fut);
        if !v_ok || !a_ok {
            let _ = tokio::fs::remove_file(&video_tmp).await;
            let _ = tokio::fs::remove_file(&audio_tmp).await;
            return None;
        }

        let safe_base = sanitized_file_name(base_name);
        let final_mp4 = directory.join(format!("{safe_base}-{token}.mp4"));
        let mux_tmp = directory.join(format!("{safe_base}.{token}.mux.mp4"));

        let mut cmd = tokio::process::Command::new(ffmpeg_bin);
        cmd.args(["-y", "-loglevel", "error", "-i"]).arg(&video_tmp);
        if has_audio {
            cmd.arg("-i").arg(&audio_tmp);
        }
        cmd.args(["-c", "copy", "-movflags", "+faststart"])
            .arg(&mux_tmp);

        let mux_ok = matches!(
            run_command_bounded(cmd, Duration::from_secs(120), 0, 64 * 1024).await,
            Ok(out) if out.status.success()
        );

        let _ = tokio::fs::remove_file(&video_tmp).await;
        if has_audio {
            let _ = tokio::fs::remove_file(&audio_tmp).await;
        }

        if !mux_ok {
            let _ = tokio::fs::remove_file(&mux_tmp).await;
            return None;
        }

        if tokio::fs::rename(&mux_tmp, &final_mp4).await.is_err() {
            let _ = tokio::fs::remove_file(&final_mp4).await;
            if tokio::fs::rename(&mux_tmp, &final_mp4).await.is_err() {
                let _ = tokio::fs::remove_file(&mux_tmp).await;
                return None;
            }
        }
        Some(final_mp4)
    }

    async fn fetch_bilibili_progressive_streams_detailed(
        bvid: &str,
        cid: i64,
        preferred_qn: Option<u32>,
        cookie_header: Option<&str>,
        headers: &BTreeMap<String, String>,
        signed_in: bool,
    ) -> Vec<VideoDirectStream> {
        let mut qn_order: Vec<u32> = Vec::new();
        if let Some(qn) = preferred_qn {
            qn_order.push(qn);
        }
        for fallback in [80u32, 64, 32, 16] {
            if !qn_order.contains(&fallback) {
                qn_order.push(fallback);
            }
        }

        for qn in qn_order {
            let Some(root) =
                Self::fetch_bilibili_playurl_payload(bvid, cid, qn, false, cookie_header).await
            else {
                continue;
            };
            let streams = parse_bilibili_progressive_response(&root, headers, signed_in);
            if !streams.is_empty() {
                return streams;
            }
        }
        Vec::new()
    }

    async fn fetch_bilibili_progressive_streams_with_options(
        bvid: &str,
        cid: i64,
        preferred_qn: Option<u32>,
        cookie_header: Option<&str>,
    ) -> Vec<Url> {
        let headers = BTreeMap::new();
        Self::fetch_bilibili_progressive_streams_detailed(
            bvid,
            cid,
            preferred_qn,
            cookie_header,
            &headers,
            cookie_header.is_some(),
        )
        .await
        .into_iter()
        .filter_map(|s| Url::parse(&s.url).ok())
        .collect()
    }

    async fn download_youtube_video_with_options(
        post: &SocialPostMetadata,
        directory: &Path,
        base_name: &str,
        preference: Option<&VideoDownloadPreference>,
        cookies: &[VideoCookieEntry],
    ) -> CoreResult<PathBuf> {
        let (yt_dlp_available, ffmpeg_available) = tokio::task::spawn_blocking(|| {
            (
                find_yt_dlp_binary().is_some(),
                find_ffmpeg_binary().is_some(),
            )
        })
        .await
        .unwrap_or((false, false));

        let requested_high_res = preference
            .and_then(|p| p.max_height)
            .is_some_and(|h| h > 720);

        // Refuse silent 360P/480P downgrade when user explicitly requested 1080P+ without toolchain.
        if requested_high_res && (!yt_dlp_available || !ffmpeg_available) {
            return Err(CoreError::Media(
                "YouTube 1080P 及以上高清视频需要高清下载组件（yt-dlp + FFmpeg），请先在下载窗口中点击「一键安装高清组件」。"
                    .to_string(),
            ));
        }

        let wants_high_res_or_selected = requested_high_res
            || preference.is_some_and(|p| {
                p.format_selector
                    .as_deref()
                    .is_some_and(|s| !s.trim().is_empty())
            })
            || yt_dlp_available;

        // 1. Prefer yt-dlp with user cookies & exact format selection whenever available or high-res requested
        if wants_high_res_or_selected && yt_dlp_available {
            match Self::download_via_yt_dlp_with_options(
                &post.original_url,
                directory,
                base_name,
                preference,
                cookies,
            )
            .await
            {
                Ok(file) => return Ok(file),
                Err(err) if requested_high_res => {
                    return Err(err);
                }
                Err(_) => {}
            }
        }

        // 2. Fallback to native InnerTube progressive MP4 (<= 720p)
        let video_id = post
            .video_id
            .as_deref()
            .filter(|id| VideoPlatformURLParser::is_valid_youtube_id(id))
            .map(str::to_string)
            .or_else(|| {
                let u = Url::parse(&post.original_url).ok()?;
                match VideoPlatformURLParser::parse(&u)? {
                    VideoPlatformReference::Youtube { video_id, .. } => Some(video_id),
                    _ => None,
                }
            });

        let Some(video_id) = video_id else {
            return Err(CoreError::Media("无法解析 YouTube 视频 ID".to_string()));
        };

        let target_max_height = preference.and_then(|p| p.max_height).map(i64::from);

        for profile in [
            YouTubeClientProfile::Ios,
            YouTubeClientProfile::Android,
            YouTubeClientProfile::TvEmbedded,
        ] {
            let Some(payload) = Self::fetch_youtube_player_response(&video_id, profile).await
            else {
                continue;
            };
            let Some(formats) = payload
                .get("streamingData")
                .and_then(|s| s.get("formats"))
                .and_then(Value::as_array)
            else {
                continue;
            };

            let mut progressive: Vec<(Url, i64, i64)> = formats
                .iter()
                .filter_map(|entry| {
                    let url_str = entry.get("url")?.as_str()?;
                    let u = Url::parse(url_str).ok()?;
                    if !SocialPostResolver::is_safe_public_media_url(&u) {
                        return None;
                    }
                    let mime = entry
                        .get("mimeType")
                        .and_then(Value::as_str)
                        .unwrap_or("")
                        .to_ascii_lowercase();
                    if !mime.contains("video/mp4") {
                        return None;
                    }
                    let height = parse_i64(entry.get("height")).unwrap_or(0);
                    let bitrate = parse_i64(entry.get("bitrate")).unwrap_or(0);
                    Some((u, height, height * 10_000 + bitrate / 1_000))
                })
                .collect();
            if let Some(cap) = target_max_height {
                let filtered: Vec<_> = progressive
                    .iter()
                    .filter(|(_, h, _)| *h <= cap)
                    .cloned()
                    .collect();
                if !filtered.is_empty() {
                    progressive = filtered;
                }
            }
            progressive.sort_by_key(|(_, _, rank)| std::cmp::Reverse(*rank));

            for (stream_url, _, _) in progressive {
                if let Some(file) = Self::download_stream_file_with_cookies(
                    &stream_url,
                    directory,
                    base_name,
                    profile.user_agent(),
                    Some("https://www.youtube.com/"),
                    &[],
                )
                .await
                {
                    return Ok(file);
                }
            }
        }

        Err(CoreError::Media(if cookies.is_empty() {
            "YouTube 当前限制了该视频的直链获取。请登录 YouTube 账号并一键安装高清下载组件（yt-dlp + FFmpeg）后重试。".to_string()
        } else {
            "无法获取该 YouTube 视频的高清流，请确认高清下载组件（yt-dlp + FFmpeg）已安装，或尝试重新登录 YouTube 账号。".to_string()
        }))
    }

    async fn download_raw_file_to_path(
        url: &Url,
        dest_path: &Path,
        user_agent: &str,
        referer: Option<&str>,
        cookies: &[VideoCookieEntry],
    ) -> bool {
        if !SocialPostResolver::is_safe_public_media_url(url) {
            return false;
        }
        const MIN_MEDIA_BYTES: u64 = 4 * 1024;
        const MAX_MEDIA_BYTES: u64 = 2 * 1024 * 1024 * 1024;

        let mut resp = if cookies.is_empty() {
            let Some(client) = Self::download_client() else {
                return false;
            };
            let mut req = client
                .get(url.clone())
                .header("User-Agent", user_agent)
                .header("Accept", "*/*");
            if let Some(r) = referer {
                req = req.header("Referer", r);
            }
            let Ok(r) = req.send().await else {
                return false;
            };
            r
        } else {
            // Follow redirects manually so scoped `Cookie` headers are recomputed per HTTPS hop
            // and NEVER leaked to third-party CDNs or plaintext HTTP downgrades.
            let Some(client) = Self::manual_redirect_download_client() else {
                return false;
            };
            let mut current_url = url.clone();
            let mut final_resp = None;
            for _hop in 0..8 {
                if !SocialPostResolver::is_safe_public_media_url(&current_url) {
                    return false;
                }
                let mut req = client
                    .get(current_url.clone())
                    .header("User-Agent", user_agent)
                    .header("Accept", "*/*");
                if let Some(r) = referer {
                    req = req.header("Referer", r);
                }
                if current_url.scheme().eq_ignore_ascii_case("https") {
                    if let Some(ck) = current_url
                        .host_str()
                        .and_then(|h| build_http_cookie_header(cookies, h))
                    {
                        req = req.header("Cookie", ck);
                    }
                }
                let Ok(r) = req.send().await else {
                    return false;
                };
                if r.status().is_redirection() {
                    let Some(loc) = r
                        .headers()
                        .get(reqwest::header::LOCATION)
                        .and_then(|v| v.to_str().ok())
                        .and_then(|s| current_url.join(s).ok())
                    else {
                        return false;
                    };
                    if current_url.scheme().eq_ignore_ascii_case("https")
                        && !loc.scheme().eq_ignore_ascii_case("https")
                    {
                        return false;
                    }
                    current_url = loc;
                    continue;
                }
                final_resp = Some(r);
                break;
            }
            let Some(r) = final_resp else {
                return false;
            };
            r
        };

        if !resp.status().is_success() || !SocialPostResolver::is_safe_public_media_url(resp.url())
        {
            return false;
        }
        if let Some(len) = resp.content_length() {
            if !(MIN_MEDIA_BYTES..=MAX_MEDIA_BYTES).contains(&len) {
                return false;
            }
        }
        let Ok(mut out_file) = tokio::fs::File::create(dest_path).await else {
            return false;
        };
        let mut total_written: u64 = 0;
        let mut head_probe: Vec<u8> = Vec::with_capacity(64);
        use tokio::io::AsyncWriteExt;
        while let Some(chunk) = match resp.chunk().await {
            Ok(c) => c,
            Err(_) => {
                drop(out_file);
                let _ = tokio::fs::remove_file(dest_path).await;
                return false;
            }
        } {
            if head_probe.len() < 64 {
                let take = (64 - head_probe.len()).min(chunk.len());
                head_probe.extend_from_slice(&chunk[..take]);
                if head_probe.len() >= 16 {
                    let head = String::from_utf8_lossy(&head_probe).to_ascii_lowercase();
                    if head.contains("<html") || head.contains("<!doctype") {
                        drop(out_file);
                        let _ = tokio::fs::remove_file(dest_path).await;
                        return false;
                    }
                }
            }
            total_written = total_written.saturating_add(chunk.len() as u64);
            if total_written > MAX_MEDIA_BYTES || out_file.write_all(&chunk).await.is_err() {
                drop(out_file);
                let _ = tokio::fs::remove_file(dest_path).await;
                return false;
            }
        }
        if out_file.flush().await.is_err() || total_written < MIN_MEDIA_BYTES {
            drop(out_file);
            let _ = tokio::fs::remove_file(dest_path).await;
            return false;
        }
        true
    }

    async fn download_stream_file_with_cookies(
        url: &Url,
        directory: &Path,
        base_name: &str,
        user_agent: &str,
        referer: Option<&str>,
        cookies: &[VideoCookieEntry],
    ) -> Option<PathBuf> {
        let safe_base = sanitized_file_name(base_name);
        let token = uuid::Uuid::new_v4().simple().to_string();
        let dest = directory.join(format!("{safe_base}-{token}.mp4"));
        let tmp_dest = directory.join(format!("{safe_base}-{token}.part"));
        if !Self::download_raw_file_to_path(url, &tmp_dest, user_agent, referer, cookies).await {
            return None;
        }
        if tokio::fs::rename(&tmp_dest, &dest).await.is_err() {
            let _ = tokio::fs::remove_file(&dest).await;
            if tokio::fs::rename(&tmp_dest, &dest).await.is_err() {
                let _ = tokio::fs::remove_file(&tmp_dest).await;
                return None;
            }
        }
        Some(dest)
    }

    async fn download_via_yt_dlp_with_options(
        page_url: &str,
        directory: &Path,
        base_name: &str,
        preference: Option<&VideoDownloadPreference>,
        cookies: &[VideoCookieEntry],
    ) -> CoreResult<PathBuf> {
        let parsed = Url::parse(page_url.trim())
            .map_err(|_| CoreError::Media("无效的视频链接。".to_string()))?;
        if crate::net_safety::validate_public_url_with_dns(&parsed, false)
            .await
            .is_err()
        {
            return Err(CoreError::Media("已拒绝不安全的视频链接地址。".to_string()));
        }
        let (binary, ffmpeg_dir) = tokio::task::spawn_blocking(|| {
            (
                find_yt_dlp_binary(),
                find_ffmpeg_binary().and_then(|p| p.parent().map(Path::to_path_buf)),
            )
        })
        .await
        .map_err(|e| CoreError::Media(format!("探测高清下载组件失败：{e}")))?;
        let Some(binary) = binary else {
            return Err(CoreError::Media(
                "尚未安装高清下载组件（yt-dlp + FFmpeg），请在下载窗口中点击「一键安装高清组件」。"
                    .to_string(),
            ));
        };
        let cookie_file = if !cookies.is_empty() {
            let dir_owned = directory.to_path_buf();
            let cookies_owned = cookies.to_vec();
            let created = tokio::task::spawn_blocking(move || {
                EphemeralCookieFile::create(&dir_owned, &cookies_owned)
            })
            .await
            .map_err(|e| CoreError::Media(format!("创建临时会话凭据失败：{e}")))??;
            Some(created)
        } else {
            None
        };

        let safe_base = sanitized_file_name(base_name);
        let unique_prefix = format!("{safe_base}-{}", uuid::Uuid::new_v4().simple());
        let output_template = format!("{unique_prefix}.%(ext)s");
        let format_expr = build_yt_dlp_format_selector(preference, ffmpeg_dir.is_some());
        let url_owned = parsed.to_string();
        let had_cookies = !cookies.is_empty();

        // Keep `_cookie_guard` alive until `run_command_bounded` finishes & kills child on timeout.
        let _cookie_guard = cookie_file;
        let mut cmd = tokio::process::Command::new(binary);
        cmd.args([
            "--ignore-config",
            "--proto",
            "+https,+http",
            "--no-playlist",
            "--no-warnings",
            "--max-filesize",
            "2G",
        ]);
        cmd.arg(format!("--format={format_expr}"));
        if let Some(ref ff_dir) = ffmpeg_dir {
            cmd.arg("--ffmpeg-location").arg(ff_dir);
            cmd.args(["--merge-output-format", "mp4"]);
        }
        if let Some(ref cf) = _cookie_guard {
            cmd.arg("--cookies").arg(cf.path());
        }
        apply_yt_dlp_js_runtime(&mut cmd);
        cmd.arg("-P")
            .arg(directory)
            .args(["-o", &output_template, "--", &url_owned]);

        let cleanup_prefix_artifacts = |dir: PathBuf, prefix: String| async move {
            let _ = tokio::task::spawn_blocking(move || {
                if let Ok(entries) = std::fs::read_dir(&dir) {
                    for entry in entries.flatten() {
                        let p = entry.path();
                        if p.is_file()
                            && p.file_name()
                                .and_then(|n| n.to_str())
                                .is_some_and(|n| n.starts_with(&prefix))
                        {
                            let _ = std::fs::remove_file(&p);
                        }
                    }
                }
            })
            .await;
        };

        let output =
            match run_command_bounded(cmd, Duration::from_secs(420), 64 * 1024, 256 * 1024).await {
                Ok(out) => out,
                Err(BoundedCommandError::Spawn(e)) => {
                    cleanup_prefix_artifacts(directory.to_path_buf(), unique_prefix).await;
                    return Err(CoreError::Media(format!("启动 yt-dlp 失败：{e}")));
                }
                Err(BoundedCommandError::Timeout) => {
                    cleanup_prefix_artifacts(directory.to_path_buf(), unique_prefix).await;
                    return Err(CoreError::Media("视频下载超时，请稍后重试。".to_string()));
                }
                Err(BoundedCommandError::Wait(e)) => {
                    cleanup_prefix_artifacts(directory.to_path_buf(), unique_prefix).await;
                    return Err(CoreError::Media(format!("等待视频下载进程失败：{e}")));
                }
            };

        if !output.status.success() {
            cleanup_prefix_artifacts(directory.to_path_buf(), unique_prefix).await;
            let stderr = String::from_utf8_lossy(&output.stderr);
            return Err(CoreError::Media(classify_yt_dlp_error(
                &stderr,
                had_cookies,
            )));
        }

        let dir_scan = directory.to_path_buf();
        let prefix_scan = unique_prefix.clone();
        let found = tokio::task::spawn_blocking(move || -> CoreResult<Option<PathBuf>> {
            let entries = std::fs::read_dir(&dir_scan)
                .map_err(|e| CoreError::Media(format!("读取下载目录失败：{e}")))?;
            for entry in entries.flatten() {
                let p = entry.path();
                if !p.is_file() {
                    continue;
                }
                let ext = p
                    .extension()
                    .and_then(|e| e.to_str())
                    .unwrap_or("")
                    .to_ascii_lowercase();
                let stem = p.file_stem().and_then(|s| s.to_str()).unwrap_or("");
                if matches!(ext.as_str(), "mp4" | "mov" | "m4v" | "webm" | "mkv")
                    && stem.starts_with(&prefix_scan)
                {
                    return Ok(Some(p));
                }
            }
            Ok(None)
        })
        .await
        .map_err(|e| CoreError::Media(format!("扫描下载目录失败：{e}")))??;

        if let Some(p) = found {
            return Ok(p);
        }

        cleanup_prefix_artifacts(directory.to_path_buf(), unique_prefix).await;
        let combined_log = format!(
            "{}\n{}",
            String::from_utf8_lossy(&output.stdout),
            String::from_utf8_lossy(&output.stderr)
        )
        .to_ascii_lowercase();
        if combined_log.contains("larger than max-filesize")
            || combined_log.contains("file is larger than max-filesize")
        {
            return Err(CoreError::Media(
                "所选清晰度视频体积超过单文件 2 GB 安全上限，请尝试切换较低清晰度。".to_string(),
            ));
        }
        Err(CoreError::Media(
            "下载已完成但未找到生成的视频文件。".to_string(),
        ))
    }

    // MARK: - Helpers

    pub fn extract_timestamp_chapters(text: &str) -> Vec<String> {
        let mut chapters = Vec::new();
        for raw_line in text.lines() {
            let line = raw_line.trim();
            if line.is_empty() || line.chars().count() > 110 {
                continue;
            }
            if looks_like_timestamp_chapter(line) {
                chapters.push(line.to_string());
                if chapters.len() >= 16 {
                    break;
                }
            }
        }
        if chapters.len() >= 2 {
            chapters
        } else {
            Vec::new()
        }
    }

    fn extract_concise_description_lead(text: &str) -> Option<String> {
        let mut kept: Vec<&str> = Vec::new();
        let mut total_chars = 0usize;
        for raw_line in text.lines() {
            let line = raw_line.trim();
            if line.is_empty() {
                continue;
            }
            let lower = line.to_ascii_lowercase();
            if lower.starts_with("http://")
                || lower.starts_with("https://")
                || line.starts_with('#')
            {
                continue;
            }
            kept.push(line);
            total_chars += line.chars().count();
            if total_chars >= 220 || kept.len() >= 3 {
                break;
            }
        }
        let joined = kept.join("\n").trim().to_string();
        if joined.chars().count() < 18 {
            return None;
        }
        if joined.chars().count() > 300 {
            let prefix: String = joined.chars().take(296).collect();
            Some(format!("{}…", prefix.trim()))
        } else {
            Some(joined)
        }
    }

    async fn expand_short_redirect(short_url: &Url) -> Option<Url> {
        if !SocialPostResolver::is_safe_public_media_url(short_url) {
            return None;
        }
        let resp = Self::api_client()?
            .get(short_url.clone())
            .send()
            .await
            .ok()?;
        let final_url = resp.url().clone();
        SocialPostResolver::is_safe_public_media_url(&final_url).then_some(final_url)
    }
}

fn bilibili_qn_meta(qn: u32) -> (u32, &'static str, Option<&'static str>) {
    match qn {
        127 => (4320, "8K 超高清", Some("8K")),
        126 => (2160, "杜比视界", Some("杜比")),
        125 => (2160, "HDR 真彩", Some("HDR")),
        120 => (2160, "4K 超清", Some("4K")),
        116 => (1080, "1080P 60帧", Some("60fps")),
        112 => (1080, "1080P 高码率", Some("高码率")),
        80 => (1080, "1080P 高清", Some("高清")),
        64 => (720, "720P 高清", None),
        32 => (480, "480P 清晰", None),
        16 => (360, "360P 流畅", None),
        _ => (720, "标准清晰度", None),
    }
}

fn height_to_bilibili_qn(height: u32) -> u32 {
    if height >= 4320 {
        127
    } else if height >= 2160 {
        120
    } else if height >= 1080 {
        80
    } else if height >= 720 {
        64
    } else if height >= 480 {
        32
    } else {
        16
    }
}

fn normalize_video_codec_label(raw: &str) -> Option<String> {
    let lower = raw.trim().to_ascii_lowercase();
    if lower.is_empty() || lower == "none" {
        return None;
    }
    if lower.starts_with("avc") || lower.contains("h264") || lower.contains("h.264") {
        Some("H.264".to_string())
    } else if lower.starts_with("hev")
        || lower.starts_with("hvc")
        || lower.contains("hevc")
        || lower.contains("h265")
    {
        Some("HEVC".to_string())
    } else if lower.starts_with("av01") || lower.contains("av1") {
        Some("AV1".to_string())
    } else if lower.starts_with("vp09") || lower.starts_with("vp9") {
        Some("VP9".to_string())
    } else {
        Some(raw.split('.').next().unwrap_or(raw).to_ascii_uppercase())
    }
}

fn bilibili_codecid_rank(codecid: i64) -> u8 {
    // Prefer H.264/AVC (7) for universal WebView2/Windows playback, then HEVC (12), then AV1 (13).
    match codecid {
        7 => 3,
        12 => 2,
        13 => 1,
        _ => 0,
    }
}

fn bilibili_codecid_label(codecid: i64) -> Option<String> {
    match codecid {
        7 => Some("H.264".to_string()),
        12 => Some("HEVC".to_string()),
        13 => Some("AV1".to_string()),
        _ => None,
    }
}

fn select_bilibili_dash_pair(
    playurl_root: &Value,
    requested_qn: Option<u32>,
) -> Option<(Vec<Url>, Vec<Url>)> {
    let dash = playurl_root.get("data")?.get("dash")?;
    let videos = dash.get("video")?.as_array()?;
    let audios = dash.get("audio").and_then(Value::as_array);

    let mut ranked_videos: Vec<(&Value, u32, u8, i64)> = videos
        .iter()
        .filter_map(|v| {
            let id = parse_i64(v.get("id")).and_then(|n| u32::try_from(n).ok())?;
            let codecid = parse_i64(v.get("codecid")).unwrap_or(0);
            let bw = parse_i64(v.get("bandwidth")).unwrap_or(0);
            Some((v, id, bilibili_codecid_rank(codecid), bw))
        })
        .collect();
    if ranked_videos.is_empty() {
        return None;
    }

    let chosen_video = if let Some(target_qn) = requested_qn {
        ranked_videos
            .iter()
            .filter(|(_, id, _, _)| *id == target_qn)
            .max_by_key(|(_, _, c_rank, bw)| (*c_rank, *bw))
            .or_else(|| {
                ranked_videos
                    .iter()
                    .filter(|(_, id, _, _)| *id <= target_qn)
                    .max_by_key(|(_, id, c_rank, bw)| (*id, *c_rank, *bw))
            })
            .or_else(|| {
                ranked_videos
                    .iter()
                    .max_by_key(|(_, id, c_rank, bw)| (*id, *c_rank, *bw))
            })?
            .0
    } else {
        ranked_videos.sort_by_key(|(_, id, c_rank, bw)| std::cmp::Reverse((*id, *c_rank, *bw)));
        ranked_videos.first()?.0
    };

    let collect_urls = |obj: &Value| -> Vec<Url> {
        let mut out = Vec::new();
        let mut seen = HashSet::new();
        for key in ["baseUrl", "base_url", "url"] {
            if let Some(u) = normalize_bilibili_stream_url(obj.get(key).and_then(Value::as_str)) {
                if seen.insert(u.as_str().to_string()) {
                    out.push(u);
                }
            }
        }
        for key in ["backupUrl", "backup_url"] {
            if let Some(arr) = obj.get(key).and_then(Value::as_array) {
                for item in arr {
                    if let Some(u) = normalize_bilibili_stream_url(item.as_str()) {
                        if seen.insert(u.as_str().to_string()) {
                            out.push(u);
                        }
                    }
                }
            }
        }
        prioritize_bilibili_stream_urls(out)
    };

    let v_urls = collect_urls(chosen_video);
    if v_urls.is_empty() {
        return None;
    }
    // Silent Bilibili clips omit or leave `dash.audio` empty; allow remuxing video-only `.m4s`.
    let a_urls = audios
        .and_then(|list| {
            list.iter()
                .max_by_key(|a| parse_i64(a.get("bandwidth")).unwrap_or(0))
        })
        .map(collect_urls)
        .unwrap_or_default();
    Some((v_urls, a_urls))
}

/// Parses Bilibili `/x/player/wbi/playurl` JSON into user-selectable quality options, accurately
/// marking which high-resolution tiers are already unlocked vs gated by login or VIP (`大会员`).
pub fn parse_bilibili_quality_options(
    playurl_root: &Value,
    duration_seconds: Option<f64>,
    signed_in: bool,
    is_vip: bool,
    _ffmpeg_installed: bool,
) -> Vec<VideoQualityOption> {
    let Some(data) = playurl_root.get("data").and_then(Value::as_object) else {
        return Vec::new();
    };

    let dur = duration_seconds
        .or_else(|| {
            data.get("dash")
                .and_then(|d| parse_f64(d.get("duration")))
                .filter(|&d| d > 0.0)
        })
        .or_else(|| {
            parse_f64(data.get("timelength"))
                .map(|ms| ms / 1000.0)
                .filter(|&d| d > 0.0)
        });

    let best_audio_bw: u64 = data
        .get("dash")
        .and_then(|d| d.get("audio"))
        .and_then(Value::as_array)
        .and_then(|arr| {
            arr.iter()
                .filter_map(|a| parse_i64(a.get("bandwidth")).map(|v| v.max(0) as u64))
                .max()
        })
        .unwrap_or(128_000);

    // Map qn -> best DASH video entry actually returned for this session
    let mut unlocked_dash: BTreeMap<u32, (&Value, u8, i64)> = BTreeMap::new();
    if let Some(videos) = data
        .get("dash")
        .and_then(|d| d.get("video"))
        .and_then(Value::as_array)
    {
        for v in videos {
            let Some(qn) = parse_i64(v.get("id")).and_then(|n| u32::try_from(n).ok()) else {
                continue;
            };
            let codecid = parse_i64(v.get("codecid")).unwrap_or(0);
            let rank = bilibili_codecid_rank(codecid);
            let bw = parse_i64(v.get("bandwidth")).unwrap_or(0);
            let replace = unlocked_dash
                .get(&qn)
                .map(|(_, prev_rank, prev_bw)| (rank, bw) > (*prev_rank, *prev_bw))
                .unwrap_or(true);
            if replace {
                unlocked_dash.insert(qn, (v, rank, bw));
            }
        }
    }

    let mut qn_descriptions: BTreeMap<u32, String> = BTreeMap::new();
    if let (Some(qns), Some(descs)) = (
        data.get("accept_quality").and_then(Value::as_array),
        data.get("accept_description").and_then(Value::as_array),
    ) {
        for (q, d) in qns.iter().zip(descs.iter()) {
            if let (Some(qn), Some(desc)) = (
                parse_i64(Some(q)).and_then(|n| u32::try_from(n).ok()),
                d.as_str().map(str::trim).filter(|s| !s.is_empty()),
            ) {
                qn_descriptions.insert(qn, desc.to_string());
            }
        }
    }
    for &qn in unlocked_dash.keys() {
        qn_descriptions
            .entry(qn)
            .or_insert_with(|| bilibili_qn_meta(qn).1.to_string());
    }

    let mut options = Vec::new();
    // Iterate descending by qn (highest quality first)
    for (&qn, desc) in qn_descriptions.iter().rev() {
        let (default_height, _, default_badge) = bilibili_qn_meta(qn);
        let dash_entry = unlocked_dash.get(&qn).map(|(v, _, _)| *v);
        let is_high_res = qn >= 80;
        let is_vip_tier = qn >= 112;
        let unlocked_now = dash_entry.is_some() || (!is_high_res);

        let requires_login = !unlocked_now && is_high_res && (!signed_in || !is_vip_tier);
        let requires_vip = !unlocked_now && is_vip_tier && !is_vip;
        let requires_ffmpeg = is_high_res;
        let is_progressive = !is_high_res;

        let width = dash_entry
            .and_then(|v| parse_i64(v.get("width")))
            .and_then(|n| u32::try_from(n).ok());
        let height = dash_entry
            .and_then(|v| parse_i64(v.get("height")))
            .and_then(|n| u32::try_from(n).ok())
            .filter(|&h| h > 0)
            .unwrap_or(default_height);
        let fps = dash_entry
            .and_then(|v| {
                v.get("frameRate")
                    .filter(|&x| !x.is_null())
                    .or_else(|| v.get("frame_rate"))
            })
            .and_then(|val| {
                val.as_f64()
                    .or_else(|| val.as_str().and_then(|s| s.trim().parse::<f64>().ok()))
            })
            .map(|f| f.round() as u32)
            .filter(|&f| f > 0)
            .or(if qn == 116 { Some(60) } else { None });
        let codec = dash_entry.and_then(|v| {
            v.get("codecs")
                .and_then(Value::as_str)
                .and_then(normalize_video_codec_label)
                .or_else(|| parse_i64(v.get("codecid")).and_then(bilibili_codecid_label))
        });
        let file_size_bytes = dash_entry
            .and_then(|v| parse_i64(v.get("bandwidth")).map(|b| b.max(0) as u64))
            .zip(dur)
            .map(|(v_bw, d)| (((v_bw + best_audio_bw) as f64) * d / 8.0).round() as u64)
            .filter(|&sz| sz > 0);

        let badge = if requires_login {
            Some("需登录".to_string())
        } else if requires_vip {
            Some("需大会员".to_string())
        } else {
            default_badge.map(str::to_string)
        };

        options.push(VideoQualityOption {
            id: format!("bili:qn:{qn}"),
            label: desc.clone(),
            height,
            width,
            fps,
            codec,
            file_size_bytes,
            format_selector: Some(build_height_format_selector(height, is_high_res)),
            bilibili_qn: Some(qn),
            requires_login,
            requires_vip,
            requires_ffmpeg,
            requires_yt_dlp: false,
            is_progressive,
            badge,
        });
    }

    options
}

fn is_valid_dash_byte_range(raw: &str) -> bool {
    let trimmed = raw.trim();
    let Some((start, end)) = trimmed.split_once('-') else {
        return false;
    };
    let (Ok(s), Ok(e)) = (start.parse::<u64>(), end.parse::<u64>()) else {
        return false;
    };
    e >= s
}

/// Normalizes a Bilibili CDN stream URL to HTTPS while dropping plaintext `http://` PCDN URLs
/// bound to explicit non-443 ports (e.g. `:80`, `:4480`) that would fail TLS handshakes if blindly
/// rewritten to `https://`.
fn normalize_bilibili_stream_url(raw: Option<&str>) -> Option<Url> {
    let trimmed = raw?.trim();
    if trimmed.is_empty() {
        return None;
    }
    let parsed = if let Some(rest) = trimmed.strip_prefix("//") {
        Url::parse(&format!("https://{rest}")).ok()?
    } else if trimmed.starts_with("http://") || trimmed.starts_with("HTTP://") {
        let mut http_url = Url::parse(trimmed).ok()?;
        if http_url.port().is_some_and(|p| p != 443) {
            return None;
        }
        http_url.set_scheme("https").ok()?;
        http_url
    } else {
        Url::parse(trimmed).ok()?
    };
    if parsed.scheme() != "https" || !SocialPostResolver::is_safe_public_media_url(&parsed) {
        return None;
    }
    Some(parsed)
}

/// Scores Bilibili media CDN candidates so stable official `upos` / `bcache` mirrors are always
/// tried before throttled or flaky PCDN/MCDN (`*.mcdn.bilivideo.*`, `*.szbdyd.com`, custom ports)
/// nodes while keeping PCDN URLs as last-resort backups if no official CDN mirror is present.
fn bilibili_stream_url_priority(url: &Url) -> u8 {
    let host = url
        .host_str()
        .map(|h| h.trim().trim_end_matches('.').to_ascii_lowercase())
        .unwrap_or_default();
    let os_param = url
        .query_pairs()
        .find(|(k, _)| k.eq_ignore_ascii_case("os"))
        .map(|(_, v)| v.trim().to_ascii_lowercase());

    let is_pcdn_or_mcdn = host.contains(".mcdn.")
        || host.starts_with("mcdn.")
        || host == "szbdyd.com"
        || host.ends_with(".szbdyd.com")
        || host == "mountaintoys.cn"
        || host.ends_with(".mountaintoys.cn")
        || host.contains("pcdn")
        || matches!(os_param.as_deref(), Some("mcdn" | "pcdn"))
        || url.port().is_some_and(|p| p != 443);

    if is_pcdn_or_mcdn {
        return 1;
    }
    if host.starts_with("upos-") || os_param.as_deref() == Some("upos") {
        return 4;
    }
    if host.ends_with(".bilivideo.com")
        || host.ends_with(".bilivideo.cn")
        || host.ends_with(".akamaized.net")
        || os_param.as_deref() == Some("bcache")
    {
        return 3;
    }
    2
}

/// Stably reorders Bilibili CDN candidates from highest reliability (official UPOS/mirror) to
/// lowest (PCDN/MCDN fallback), preserving Bilibili's relative order within each tier.
fn prioritize_bilibili_stream_urls(mut urls: Vec<Url>) -> Vec<Url> {
    urls.sort_by_key(|a| std::cmp::Reverse(bilibili_stream_url_priority(a)));
    urls
}

fn collect_bilibili_dash_urls(obj: &Value) -> Vec<String> {
    let mut out = Vec::new();
    let mut seen = HashSet::new();
    for key in ["baseUrl", "base_url", "url"] {
        if let Some(u) = normalize_bilibili_stream_url(obj.get(key).and_then(Value::as_str)) {
            if seen.insert(u.as_str().to_string()) {
                out.push(u);
            }
        }
    }
    for key in ["backupUrl", "backup_url"] {
        if let Some(arr) = obj.get(key).and_then(Value::as_array) {
            for item in arr {
                if let Some(u) = normalize_bilibili_stream_url(item.as_str()) {
                    if seen.insert(u.as_str().to_string()) {
                        out.push(u);
                    }
                }
            }
        }
    }
    prioritize_bilibili_stream_urls(out)
        .into_iter()
        .map(|u| u.to_string())
        .collect()
}

fn extract_dash_segment_ranges(obj: &Value) -> Option<(String, String)> {
    let sb = obj
        .get("SegmentBase")
        .or_else(|| obj.get("segment_base"))
        .and_then(Value::as_object)?;
    let init = sb
        .get("Initialization")
        .or_else(|| sb.get("initialization"))
        .and_then(Value::as_str)
        .map(str::trim)?;
    let index = sb
        .get("indexRange")
        .or_else(|| sb.get("index_range"))
        .and_then(Value::as_str)
        .map(str::trim)?;
    if is_valid_dash_byte_range(init) && is_valid_dash_byte_range(index) {
        Some((init.to_string(), index.to_string()))
    } else {
        None
    }
}

fn bilibili_dash_audio_codec_rank(codecs: &str) -> u8 {
    let lower = codecs.trim().to_ascii_lowercase();
    if lower.starts_with("mp4a") {
        3
    } else if lower.starts_with("opus") {
        2
    } else if lower.contains("flac") || lower.contains("ec-3") || lower.contains("ac-3") {
        0
    } else {
        1
    }
}

/// Parses Bilibili `/x/player/wbi/playurl?fnval=4048&fourk=1` JSON into a full multi-resolution
/// `VideoDashManifest` (preserving all codec variants per unlocked `qn` so the browser can select
/// the best hardware-supported codec via `MediaSource.isTypeSupported`) plus `locked_qualities`
/// for higher tiers gated by login or VIP (`大会员`).
pub fn parse_bilibili_dash_playback(
    playurl_root: &Value,
    headers: &BTreeMap<String, String>,
    signed_in: bool,
    is_vip: bool,
) -> (Option<VideoDashManifest>, Vec<VideoLockedQualityOption>) {
    let Some(data) = playurl_root.get("data").and_then(Value::as_object) else {
        return (None, Vec::new());
    };

    let mut qn_descriptions: BTreeMap<u32, String> = BTreeMap::new();
    if let (Some(qns), Some(descs)) = (
        data.get("accept_quality").and_then(Value::as_array),
        data.get("accept_description").and_then(Value::as_array),
    ) {
        for (q, d) in qns.iter().zip(descs.iter()) {
            if let (Some(qn), Some(desc)) = (
                parse_i64(Some(q)).and_then(|n| u32::try_from(n).ok()),
                d.as_str().map(str::trim).filter(|s| !s.is_empty()),
            ) {
                qn_descriptions.insert(qn, desc.to_string());
            }
        }
    }

    let mut video_tracks: Vec<VideoDashVideoTrack> = Vec::new();
    let mut audio_tracks: Vec<VideoDashAudioTrack> = Vec::new();
    let mut unlocked_qns: HashSet<u32> = HashSet::new();
    let mut duration_ms: u64 = parse_f64(data.get("timelength"))
        .filter(|&ms| ms > 0.0)
        .map(|ms| ms.round() as u64)
        .unwrap_or(0);
    let mut min_buffer_time_ms: u64 = 1500;

    if let Some(dash) = data.get("dash").and_then(Value::as_object) {
        if let Some(d_sec) = parse_f64(dash.get("duration")).filter(|&d| d > 0.0) {
            duration_ms = (d_sec * 1000.0).round() as u64;
        }
        if let Some(mbt) = parse_f64(dash.get("minBufferTime")).filter(|&v| v > 0.0) {
            min_buffer_time_ms = ((mbt * 1000.0).round() as u64).clamp(1500, 10_000);
        }

        if let Some(videos) = dash.get("video").and_then(Value::as_array) {
            for (idx, v) in videos.iter().enumerate() {
                let Some(qn) = parse_i64(v.get("id")).and_then(|n| u32::try_from(n).ok()) else {
                    continue;
                };
                let Some((init_range, index_range)) = extract_dash_segment_ranges(v) else {
                    continue;
                };
                let urls = collect_bilibili_dash_urls(v);
                let Some((base_url, backup_slice)) = urls.split_first() else {
                    continue;
                };
                let (default_height, default_label, default_badge) = bilibili_qn_meta(qn);
                let width = parse_i64(v.get("width"))
                    .and_then(|n| u32::try_from(n).ok())
                    .filter(|&w| w > 0);
                let height = parse_i64(v.get("height"))
                    .and_then(|n| u32::try_from(n).ok())
                    .filter(|&h| h > 0)
                    .unwrap_or(default_height);
                let bandwidth = parse_i64(v.get("bandwidth"))
                    .and_then(|n| u64::try_from(n).ok())
                    .filter(|&b| b > 0)
                    .unwrap_or(1_500_000);
                let mime_type = v
                    .get("mimeType")
                    .or_else(|| v.get("mime_type"))
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| s.starts_with("video/"))
                    .unwrap_or("video/mp4")
                    .to_string();
                let codecid = parse_i64(v.get("codecid")).unwrap_or(0);
                let codecs = v
                    .get("codecs")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(str::to_string)
                    .unwrap_or_else(|| match codecid {
                        12 => "hev1.1.6.L150.90".to_string(),
                        13 => "av01.0.08M.08".to_string(),
                        _ => "avc1.640028".to_string(),
                    });
                let codec_label = normalize_video_codec_label(&codecs)
                    .or_else(|| bilibili_codecid_label(codecid));
                let frame_rate_str = v
                    .get("frameRate")
                    .filter(|&x| !x.is_null())
                    .or_else(|| v.get("frame_rate"))
                    .and_then(|val| {
                        val.as_str()
                            .map(str::trim)
                            .filter(|s| !s.is_empty())
                            .map(str::to_string)
                            .or_else(|| {
                                val.as_f64().filter(|&f| f > 0.0).map(|f| format!("{f:.3}"))
                            })
                    });
                let fps = frame_rate_str
                    .as_deref()
                    .and_then(|s| {
                        if let Some((num, den)) = s.split_once('/') {
                            let n = num.trim().parse::<f64>().ok()?;
                            let d = den.trim().parse::<f64>().ok()?;
                            (d > 0.0).then_some(n / d)
                        } else {
                            s.parse::<f64>().ok()
                        }
                    })
                    .map(|f| f.round() as u32)
                    .filter(|&f| f > 0)
                    .or(if qn == 116 { Some(60) } else { None });
                let sar = v
                    .get("sar")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .map(str::to_string);
                let label = qn_descriptions
                    .get(&qn)
                    .cloned()
                    .unwrap_or_else(|| default_label.to_string());

                unlocked_qns.insert(qn);
                video_tracks.push(VideoDashVideoTrack {
                    id: format!("bili-v-{qn}-c{codecid}-{idx}"),
                    label,
                    height,
                    width,
                    fps,
                    bandwidth,
                    mime_type,
                    codecs,
                    codec_label,
                    base_url: base_url.clone(),
                    backup_urls: backup_slice.to_vec(),
                    init_range,
                    index_range,
                    frame_rate: frame_rate_str,
                    sar,
                    badge: default_badge.map(str::to_string),
                    bilibili_qn: Some(qn),
                });
            }
        }

        if let Some(audios) = dash.get("audio").and_then(Value::as_array) {
            for (idx, a) in audios.iter().enumerate() {
                let Some((init_range, index_range)) = extract_dash_segment_ranges(a) else {
                    continue;
                };
                let urls = collect_bilibili_dash_urls(a);
                let Some((base_url, backup_slice)) = urls.split_first() else {
                    continue;
                };
                let aid = parse_i64(a.get("id")).unwrap_or(idx as i64);
                let bandwidth = parse_i64(a.get("bandwidth"))
                    .and_then(|n| u64::try_from(n).ok())
                    .filter(|&b| b > 0)
                    .unwrap_or(128_000);
                let mime_type = a
                    .get("mimeType")
                    .or_else(|| a.get("mime_type"))
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| s.starts_with("audio/"))
                    .unwrap_or("audio/mp4")
                    .to_string();
                let codecs = a
                    .get("codecs")
                    .and_then(Value::as_str)
                    .map(str::trim)
                    .filter(|s| !s.is_empty())
                    .unwrap_or("mp4a.40.2")
                    .to_string();
                if bilibili_dash_audio_codec_rank(&codecs) == 0 {
                    continue;
                }
                audio_tracks.push(VideoDashAudioTrack {
                    id: format!("bili-a-{aid}-{idx}"),
                    bandwidth,
                    mime_type,
                    codecs,
                    base_url: base_url.clone(),
                    backup_urls: backup_slice.to_vec(),
                    init_range,
                    index_range,
                });
            }
        }
    }

    video_tracks.sort_by(|a, b| {
        b.bilibili_qn
            .unwrap_or(0)
            .cmp(&a.bilibili_qn.unwrap_or(0))
            .then_with(|| {
                let rank_of = |label: Option<&str>| match label {
                    Some("H.264") => 3u8,
                    Some("AV1") => 2u8,
                    Some("HEVC") => 1u8,
                    _ => 0u8,
                };
                rank_of(b.codec_label.as_deref()).cmp(&rank_of(a.codec_label.as_deref()))
            })
            .then_with(|| b.bandwidth.cmp(&a.bandwidth))
    });
    audio_tracks.sort_by(|a, b| {
        bilibili_dash_audio_codec_rank(&b.codecs)
            .cmp(&bilibili_dash_audio_codec_rank(&a.codecs))
            .then_with(|| b.bandwidth.cmp(&a.bandwidth))
    });

    let mut locked_qualities = Vec::new();
    for (&qn, desc) in qn_descriptions.iter().rev() {
        if unlocked_qns.contains(&qn) || qn < 80 {
            continue;
        }
        let (default_height, _, default_badge) = bilibili_qn_meta(qn);
        let is_vip_tier = qn >= 112;
        let requires_login = !signed_in || !is_vip_tier;
        let requires_vip = is_vip_tier && !is_vip;
        if !requires_login && !requires_vip {
            continue;
        }
        let badge = if !signed_in {
            Some("需登录".to_string())
        } else if requires_vip {
            Some("需大会员".to_string())
        } else {
            default_badge.map(str::to_string)
        };
        locked_qualities.push(VideoLockedQualityOption {
            id: format!("bili:locked:{qn}"),
            label: desc.clone(),
            height: default_height,
            fps: if qn == 116 { Some(60) } else { None },
            badge,
            requires_login: !signed_in,
            requires_vip,
            bilibili_qn: Some(qn),
        });
    }

    let manifest = if !video_tracks.is_empty() && duration_ms > 0 {
        Some(VideoDashManifest {
            duration_ms,
            min_buffer_time_ms,
            http_headers: headers.clone(),
            video_tracks,
            audio_tracks,
        })
    } else {
        None
    };

    (manifest, locked_qualities)
}

fn split_mime_and_codecs(raw_mime: &str) -> Option<(String, String)> {
    let base = raw_mime.split(';').next()?.trim().to_ascii_lowercase();
    if base.is_empty() {
        return None;
    }
    let start = raw_mime.find("codecs=\"")? + "codecs=\"".len();
    let rest = &raw_mime[start..];
    let end = rest.find('"')?;
    let codecs = rest[..end].trim();
    if codecs.is_empty() {
        return None;
    }
    Some((base, codecs.to_string()))
}

fn extract_youtube_range_pair(obj: &Value, field: &str) -> Option<String> {
    let range = obj.get(field)?.as_object()?;
    let start = parse_i64(range.get("start")).and_then(|v| u64::try_from(v).ok())?;
    let end = parse_i64(range.get("end")).and_then(|v| u64::try_from(v).ok())?;
    (end >= start).then(|| format!("{start}-{end}"))
}

/// Parses YouTube InnerTube `/youtubei/v1/player` `streamingData.adaptiveFormats` into a
/// `VideoDashManifest` (`SegmentBase` fMP4/WebM) for zero-download MSE playback with full
/// resolution selection (`360P`–`4K`).
pub fn parse_youtube_innertube_dash_manifest(
    payload: &Value,
    headers: &BTreeMap<String, String>,
) -> Option<VideoDashManifest> {
    let adaptive = payload
        .get("streamingData")?
        .get("adaptiveFormats")?
        .as_array()?;

    let mut duration_ms: u64 = payload
        .get("videoDetails")
        .and_then(|v| parse_f64(v.get("lengthSeconds")))
        .filter(|&s| s > 0.0)
        .map(|s| (s * 1000.0).round() as u64)
        .unwrap_or(0);

    let mut video_tracks: Vec<VideoDashVideoTrack> = Vec::new();
    let mut audio_tracks: Vec<VideoDashAudioTrack> = Vec::new();

    for (idx, entry) in adaptive.iter().enumerate() {
        let Some(url_str) = entry.get("url").and_then(Value::as_str) else {
            continue;
        };
        let Ok(u) = Url::parse(url_str) else {
            continue;
        };
        if u.scheme() != "https" || !SocialPostResolver::is_safe_public_media_url(&u) {
            continue;
        }
        let Some(init_range) = extract_youtube_range_pair(entry, "initRange") else {
            continue;
        };
        let Some(index_range) = extract_youtube_range_pair(entry, "indexRange") else {
            continue;
        };
        let raw_mime = entry.get("mimeType").and_then(Value::as_str).unwrap_or("");
        let Some((mime_type, codecs)) = split_mime_and_codecs(raw_mime) else {
            continue;
        };
        if duration_ms == 0 {
            if let Some(approx) = parse_i64(entry.get("approxDurationMs"))
                .and_then(|v| u64::try_from(v).ok())
                .filter(|&v| v > 0)
            {
                duration_ms = approx;
            }
        }
        let itag = parse_i64(entry.get("itag")).unwrap_or(idx as i64);
        let bandwidth = parse_i64(entry.get("bitrate"))
            .and_then(|v| u64::try_from(v).ok())
            .filter(|&b| b > 0)
            .unwrap_or(1_000_000);

        if mime_type == "video/mp4" || mime_type == "video/webm" {
            let Some(raw_height) = parse_i64(entry.get("height"))
                .and_then(|v| u32::try_from(v).ok())
                .filter(|&h| h >= 240)
            else {
                continue;
            };
            let width = parse_i64(entry.get("width"))
                .and_then(|v| u32::try_from(v).ok())
                .filter(|&w| w > 0);
            let fps = parse_i64(entry.get("fps"))
                .and_then(|v| u32::try_from(v).ok())
                .filter(|&f| f > 0);
            let bucket_h = canonical_resolution_bucket(raw_height);
            let codec_label = normalize_video_codec_label(&codecs);
            video_tracks.push(VideoDashVideoTrack {
                id: format!("yt-v-{itag}-{idx}"),
                label: quality_label_for_height(bucket_h, fps),
                height: bucket_h,
                width,
                fps,
                bandwidth,
                mime_type,
                codecs,
                codec_label,
                base_url: u.to_string(),
                backup_urls: Vec::new(),
                init_range,
                index_range,
                frame_rate: fps.map(|f| f.to_string()),
                sar: None,
                badge: quality_badge_for_height(bucket_h, fps),
                bilibili_qn: None,
            });
        } else if mime_type == "audio/mp4" || mime_type == "audio/webm" {
            audio_tracks.push(VideoDashAudioTrack {
                id: format!("yt-a-{itag}-{idx}"),
                bandwidth,
                mime_type,
                codecs,
                base_url: u.to_string(),
                backup_urls: Vec::new(),
                init_range,
                index_range,
            });
        }
    }

    if video_tracks.is_empty() || audio_tracks.is_empty() || duration_ms == 0 {
        return None;
    }

    video_tracks.sort_by(|a, b| {
        let codec_rank = |label: Option<&str>| match label {
            Some("H.264") => 3u8,
            Some("VP9") => 2u8,
            Some("AV1") => 1u8,
            _ => 0u8,
        };
        b.height
            .cmp(&a.height)
            .then_with(|| b.fps.unwrap_or(0).cmp(&a.fps.unwrap_or(0)))
            .then_with(|| {
                codec_rank(b.codec_label.as_deref()).cmp(&codec_rank(a.codec_label.as_deref()))
            })
            .then_with(|| b.bandwidth.cmp(&a.bandwidth))
    });
    audio_tracks.sort_by(|a, b| {
        let rank = |mime: &str| if mime == "audio/mp4" { 2u8 } else { 1u8 };
        rank(&b.mime_type)
            .cmp(&rank(&a.mime_type))
            .then_with(|| b.bandwidth.cmp(&a.bandwidth))
    });

    Some(VideoDashManifest {
        duration_ms,
        min_buffer_time_ms: 1500,
        http_headers: headers.clone(),
        video_tracks,
        audio_tracks,
    })
}

/// Parses `yt-dlp --dump-single-json` output into playable multi-resolution direct streams
/// (deduplicated progressive MP4 streams sorted highest-first + adaptive HLS `.m3u8` manifests).
pub fn parse_yt_dlp_playback_streams(
    json: &Value,
    default_referer: Option<&str>,
) -> Vec<VideoDirectStream> {
    let Some(formats) = json.get("formats").and_then(Value::as_array) else {
        return Vec::new();
    };

    let mut best_progressive_by_height: BTreeMap<u32, (VideoDirectStream, (u32, u64))> =
        BTreeMap::new();
    let mut hls_manifests: Vec<(VideoDirectStream, u32)> = Vec::new();
    let mut seen_hls = HashSet::new();

    for f in formats {
        let Some(url_str) = f.get("url").and_then(Value::as_str).map(str::trim) else {
            continue;
        };
        let Ok(u) = Url::parse(url_str) else {
            continue;
        };
        if u.scheme() != "https" || !SocialPostResolver::is_safe_public_media_url(&u) {
            continue;
        }
        let vcodec = f
            .get("vcodec")
            .and_then(Value::as_str)
            .unwrap_or("none")
            .trim();
        let acodec = f
            .get("acodec")
            .and_then(Value::as_str)
            .unwrap_or("none")
            .trim();
        let has_video = !vcodec.is_empty() && !vcodec.eq_ignore_ascii_case("none");
        let has_audio = !acodec.is_empty() && !acodec.eq_ignore_ascii_case("none");
        let protocol = f
            .get("protocol")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_ascii_lowercase();
        let ext = f
            .get("ext")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_ascii_lowercase();

        let mut headers = BTreeMap::new();
        headers.insert("User-Agent".to_string(), BROWSER_UA.to_string());
        if let Some(r) = default_referer {
            headers.insert("Referer".to_string(), r.to_string());
        }
        if let Some(hobj) = f.get("http_headers").and_then(Value::as_object) {
            if let Some(r) = hobj
                .get("Referer")
                .or_else(|| hobj.get("referer"))
                .and_then(Value::as_str)
                .map(str::trim)
                .filter(|s| !s.is_empty())
            {
                headers.insert("Referer".to_string(), r.to_string());
            }
        }

        let raw_h = parse_i64(f.get("height"))
            .and_then(|v| u32::try_from(v).ok())
            .filter(|&h| h >= 144);
        let raw_w = parse_i64(f.get("width"))
            .and_then(|v| u32::try_from(v).ok())
            .filter(|&w| w > 0);
        let short_edge = match (raw_w, raw_h) {
            (Some(w), Some(h)) => Some(canonical_resolution_bucket(w.min(h))),
            (None, Some(h)) => Some(canonical_resolution_bucket(h)),
            _ => None,
        };
        let fps_f64 = parse_f64(f.get("fps")).filter(|&v| v > 0.0);
        let fps = fps_f64.map(|v| v.round() as u32);
        let bitrate = parse_f64(f.get("tbr"))
            .filter(|&v| v > 0.0)
            .map(|kbps| (kbps * 1000.0).round() as u64);
        let video_bitrate_bps = parse_f64(f.get("vbr"))
            .filter(|&v| v > 0.0)
            .map(|kbps| (kbps * 1000.0).round() as u64);
        let audio_bitrate_bps = parse_f64(f.get("abr"))
            .filter(|&v| v > 0.0)
            .map(|kbps| (kbps * 1000.0).round() as u64);
        let file_size_bytes = parse_i64(f.get("filesize"))
            .or_else(|| parse_i64(f.get("filesize_approx")))
            .and_then(|v| u64::try_from(v).ok())
            .filter(|&b| b > 0);
        let duration_seconds = parse_f64(f.get("duration"))
            .or_else(|| parse_f64(json.get("duration")))
            .filter(|&d| d > 0.0);
        let audio_sample_rate = parse_i64(f.get("asr"))
            .and_then(|v| u32::try_from(v).ok())
            .filter(|&sr| sr > 0);
        let audio_channels = parse_i64(f.get("audio_channels"))
            .and_then(|v| u8::try_from(v).ok())
            .filter(|&ch| ch > 0);
        let audio_codec = normalize_audio_codec_label(acodec);
        let format_note = f
            .get("format_note")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string);

        // Adaptive HLS manifest (`m3u8` / `m3u8_native`) carrying both video and audio
        if (protocol.contains("m3u8") || is_hls_url(&u)) && has_video && has_audio {
            if let Some(manifest_str) = f.get("manifest_url").and_then(Value::as_str) {
                if let Ok(mu) = Url::parse(manifest_str.trim()) {
                    if mu.scheme() == "https"
                        && SocialPostResolver::is_safe_public_media_url(&mu)
                        && seen_hls.insert(mu.as_str().to_string())
                    {
                        let mut master =
                            VideoDirectStream::simple(mu.to_string(), headers.clone(), true);
                        master.id = Some("ytdlp:hls:master".to_string());
                        master.label = Some("自适应高清 (HLS)".to_string());
                        master.badge = Some("自适应".to_string());
                        master.stream_info = build_basic_stream_metadata(
                            None,
                            Some(mu.as_str()),
                            true,
                            duration_seconds,
                            master.label.as_deref(),
                        );
                        hls_manifests.push((master, 10_000));
                    }
                }
            }
            if seen_hls.insert(u.as_str().to_string()) {
                let h = short_edge.unwrap_or(0);
                let vcodec_label = normalize_video_codec_label(vcodec);
                let label = short_edge
                    .map(|bh| quality_label_for_height(bh, fps))
                    .or_else(|| Some("自适应流 (HLS)".to_string()));
                let mut stream_info = VideoTechnicalMetadata {
                    container_format: Some("HLS".to_string()),
                    mime_type: Some("application/vnd.apple.mpegurl".to_string()),
                    width: raw_w,
                    height: raw_h,
                    duration_seconds,
                    file_size_bytes,
                    overall_bitrate_bps: bitrate,
                    video_codec: vcodec_label.clone(),
                    video_bitrate_bps,
                    frame_rate: fps_f64,
                    audio_codec: audio_codec.clone(),
                    audio_bitrate_bps,
                    audio_sample_rate,
                    audio_channels,
                    quality_label: format_note.clone().or_else(|| label.clone()),
                    ..Default::default()
                };
                stream_info.sanitize();
                let stream = VideoDirectStream {
                    url: u.to_string(),
                    http_headers: headers,
                    is_hls: true,
                    id: Some(format!("ytdlp:hls:{h}")),
                    label,
                    height: short_edge,
                    width: raw_w,
                    fps,
                    codec: vcodec_label,
                    bitrate,
                    badge: short_edge.and_then(|bh| quality_badge_for_height(bh, fps)),
                    stream_info: (!stream_info.is_empty()).then_some(stream_info),
                };
                hls_manifests.push((stream, h));
            }
            continue;
        }

        // Progressive muxed MP4/WebM directly playable via HTTP Range `<video>`
        if has_video
            && has_audio
            && matches!(protocol.as_str(), "" | "https" | "http")
            && matches!(ext.as_str(), "" | "mp4" | "m4v" | "webm")
        {
            let Some(bucket_h) = short_edge else {
                continue;
            };
            let codec = normalize_video_codec_label(vcodec);
            let label = Some(quality_label_for_height(bucket_h, fps));
            let container = match ext.as_str() {
                "webm" => Some("WebM".to_string()),
                "mp4" | "m4v" => Some("MP4".to_string()),
                _ => container_format_from_mime_or_url(None, Some(u.as_str()), false),
            };
            let mime_type = match container.as_deref() {
                Some("WebM") => Some("video/webm".to_string()),
                Some("MP4") => Some("video/mp4".to_string()),
                _ => None,
            };
            let mut stream_info = VideoTechnicalMetadata {
                container_format: container,
                mime_type,
                width: raw_w,
                height: raw_h,
                duration_seconds,
                file_size_bytes,
                overall_bitrate_bps: bitrate,
                video_codec: codec.clone(),
                video_bitrate_bps,
                frame_rate: fps_f64,
                audio_codec,
                audio_bitrate_bps,
                audio_sample_rate,
                audio_channels,
                quality_label: format_note.or_else(|| label.clone()),
                ..Default::default()
            };
            stream_info.sanitize();
            let stream = VideoDirectStream {
                url: u.to_string(),
                http_headers: headers,
                is_hls: false,
                id: Some(format!("ytdlp:prog:{bucket_h}")),
                label,
                height: Some(bucket_h),
                width: raw_w,
                fps,
                codec,
                bitrate,
                badge: quality_badge_for_height(bucket_h, fps),
                stream_info: (!stream_info.is_empty()).then_some(stream_info),
            };
            let score = (fps.unwrap_or(0), bitrate.unwrap_or(0));
            best_progressive_by_height
                .entry(bucket_h)
                .and_modify(|(existing, best)| {
                    if score > *best {
                        *existing = stream.clone();
                        *best = score;
                    }
                })
                .or_insert((stream, score));
        }
    }

    let mut out: Vec<VideoDirectStream> = best_progressive_by_height
        .into_values()
        .rev()
        .map(|(s, _)| s)
        .collect();
    hls_manifests.sort_by_key(|(_, h)| std::cmp::Reverse(*h));
    if let Some((best_hls, _)) = hls_manifests.into_iter().next() {
        out.push(best_hls);
    }
    out
}

/// Parses `https://player.vimeo.com/video/{id}/config` JSON into multi-resolution progressive MP4
/// streams (sorted highest-first) plus adaptive HLS `.m3u8` manifests without requiring `yt-dlp`.
pub fn parse_vimeo_player_config_streams(
    config: &Value,
    canonical_url: &Url,
) -> Vec<VideoDirectStream> {
    let Some(files) = config.get("request").and_then(|r| r.get("files")) else {
        return Vec::new();
    };
    let duration_seconds = config
        .get("video")
        .and_then(|v| parse_f64(v.get("duration")))
        .filter(|&d| d > 0.0);

    let mut headers = BTreeMap::new();
    headers.insert("User-Agent".to_string(), BROWSER_UA.to_string());
    headers.insert("Referer".to_string(), canonical_url.to_string());

    let mut progressive_by_height: BTreeMap<u32, (VideoDirectStream, u32)> = BTreeMap::new();
    let mut seen = HashSet::new();

    if let Some(list) = files.get("progressive").and_then(Value::as_array) {
        for item in list {
            let Some(url_str) = item.get("url").and_then(Value::as_str) else {
                continue;
            };
            let Ok(u) = Url::parse(url_str.trim()) else {
                continue;
            };
            if u.scheme() != "https" || !SocialPostResolver::is_safe_public_media_url(&u) {
                continue;
            }
            let raw_h = parse_i64(item.get("height"))
                .and_then(|v| u32::try_from(v).ok())
                .filter(|&h| h >= 144);
            let raw_w = parse_i64(item.get("width"))
                .and_then(|v| u32::try_from(v).ok())
                .filter(|&w| w > 0);
            let fps = parse_f64(item.get("fps"))
                .filter(|&f| f > 0.0)
                .map(|f| f.round() as u32);
            let bucket_h = raw_h.map(canonical_resolution_bucket).unwrap_or(720);
            let label = quality_label_for_height(bucket_h, fps);
            let badge = quality_badge_for_height(bucket_h, fps);
            let mut stream = VideoDirectStream::simple(u.to_string(), headers.clone(), false);
            stream.id = Some(format!("vimeo:prog:{bucket_h}"));
            stream.label = Some(label.clone());
            stream.height = Some(bucket_h);
            stream.width = raw_w;
            stream.fps = fps;
            stream.codec = Some("H.264".to_string());
            stream.badge = badge;
            stream.stream_info = build_basic_stream_metadata(
                None,
                Some(u.as_str()),
                false,
                duration_seconds,
                Some(label.as_str()),
            );
            let score = fps.unwrap_or(0);
            progressive_by_height
                .entry(bucket_h)
                .and_modify(|(existing, best_fps)| {
                    if score > *best_fps {
                        *existing = stream.clone();
                        *best_fps = score;
                    }
                })
                .or_insert((stream, score));
        }
    }

    let mut out: Vec<VideoDirectStream> = Vec::new();
    for (s, _) in progressive_by_height.into_values().rev() {
        if seen.insert(s.url.clone()) {
            out.push(s);
        }
    }

    // Also include adaptive HLS master manifest from `request.files.hls.cdns`
    if let Some(hls_obj) = files.get("hls").and_then(Value::as_object) {
        let default_cdn = hls_obj.get("default_cdn").and_then(Value::as_str);
        if let Some(cdns) = hls_obj.get("cdns").and_then(Value::as_object) {
            let preferred = default_cdn
                .and_then(|name| cdns.get(name))
                .into_iter()
                .chain(cdns.values());
            for cdn in preferred {
                let Some(url_str) = cdn.get("url").and_then(Value::as_str) else {
                    continue;
                };
                let Ok(u) = Url::parse(url_str.trim()) else {
                    continue;
                };
                if u.scheme() != "https" || !SocialPostResolver::is_safe_public_media_url(&u) {
                    continue;
                }
                if seen.insert(u.as_str().to_string()) {
                    let mut stream =
                        VideoDirectStream::simple(u.to_string(), headers.clone(), true);
                    stream.id = Some("vimeo:hls:auto".to_string());
                    stream.label = Some("自适应高清 (HLS)".to_string());
                    stream.badge = Some("自适应".to_string());
                    stream.stream_info = build_basic_stream_metadata(
                        None,
                        Some(u.as_str()),
                        true,
                        duration_seconds,
                        stream.label.as_deref(),
                    );
                    out.push(stream);
                    break;
                }
            }
        }
    }

    out
}

/// Parses `https://www.dailymotion.com/player/metadata/video/{code}` JSON into adaptive HLS `.m3u8`
/// (and any direct progressive MP4 qualities) without requiring `yt-dlp`.
pub fn parse_dailymotion_metadata_streams(
    payload: &Value,
    canonical_url: &Url,
) -> Vec<VideoDirectStream> {
    let Some(qualities) = payload.get("qualities").and_then(Value::as_object) else {
        return Vec::new();
    };
    let duration_seconds = parse_f64(payload.get("duration")).filter(|&d| d > 0.0);

    let mut headers = BTreeMap::new();
    headers.insert("User-Agent".to_string(), BROWSER_UA.to_string());
    headers.insert("Referer".to_string(), canonical_url.to_string());

    let mut out = Vec::new();
    let mut seen = HashSet::new();

    // Prioritize `auto` HLS master playlist (contains all resolutions natively in ExoPlayer)
    if let Some(auto_entries) = qualities.get("auto").and_then(Value::as_array) {
        for entry in auto_entries {
            let Some(url_str) = entry.get("url").and_then(Value::as_str) else {
                continue;
            };
            let Ok(u) = Url::parse(url_str.trim()) else {
                continue;
            };
            if u.scheme() != "https" || !SocialPostResolver::is_safe_public_media_url(&u) {
                continue;
            }
            let mime = entry
                .get("type")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_ascii_lowercase();
            let is_hls = mime.contains("mpegurl") || is_hls_url(&u);
            if seen.insert(u.as_str().to_string()) {
                let mut stream = VideoDirectStream::simple(u.to_string(), headers.clone(), is_hls);
                stream.id = Some("dm:hls:auto".to_string());
                stream.label = Some(if is_hls {
                    "自适应高清 (HLS)".to_string()
                } else {
                    "高清直链".to_string()
                });
                stream.badge = is_hls.then(|| "自适应".to_string());
                stream.stream_info = build_basic_stream_metadata(
                    None,
                    Some(u.as_str()),
                    is_hls,
                    duration_seconds,
                    stream.label.as_deref(),
                );
                out.push(stream);
                break;
            }
        }
    }

    // Collect any explicit numeric progressive MP4 qualities (`1080`, `720`, `480`, `380`)
    let mut progressive: Vec<(u32, VideoDirectStream)> = Vec::new();
    for (key, val) in qualities {
        if key == "auto" {
            continue;
        }
        let Ok(raw_h) = key.trim().parse::<u32>() else {
            continue;
        };
        if raw_h < 144 {
            continue;
        }
        let Some(entries) = val.as_array() else {
            continue;
        };
        for entry in entries {
            let Some(url_str) = entry.get("url").and_then(Value::as_str) else {
                continue;
            };
            let Ok(u) = Url::parse(url_str.trim()) else {
                continue;
            };
            if u.scheme() != "https" || !SocialPostResolver::is_safe_public_media_url(&u) {
                continue;
            }
            let mime = entry
                .get("type")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_ascii_lowercase();
            if mime.contains("mpegurl") || is_hls_url(&u) {
                continue;
            }
            if seen.insert(u.as_str().to_string()) {
                let bucket_h = canonical_resolution_bucket(raw_h);
                let label = quality_label_for_height(bucket_h, None);
                let mut stream = VideoDirectStream::simple(u.to_string(), headers.clone(), false);
                stream.id = Some(format!("dm:prog:{bucket_h}"));
                stream.label = Some(label.clone());
                stream.height = Some(bucket_h);
                stream.codec = Some("H.264".to_string());
                stream.badge = quality_badge_for_height(bucket_h, None);
                stream.stream_info = build_basic_stream_metadata(
                    None,
                    Some(u.as_str()),
                    false,
                    duration_seconds,
                    Some(label.as_str()),
                );
                progressive.push((bucket_h, stream));
            }
        }
    }
    progressive.sort_by_key(|(h, _)| std::cmp::Reverse(*h));
    for (_, s) in progressive {
        out.push(s);
    }

    out
}

/// Infers `(width, height)` hints embedded in direct CDN video URL paths (such as X/Twitter
/// `video.twimg.com/.../vid/avc1/1280x720/...mp4`) so single-stream social players display real
/// resolution tags cleanly.
pub fn infer_stream_dimensions_from_url(url: &Url) -> Option<(u32, u32)> {
    for seg in url.path_segments()? {
        if let Some((w_raw, h_raw)) = seg.split_once('x').or_else(|| seg.split_once('X')) {
            if let (Ok(w), Ok(h)) = (w_raw.parse::<u32>(), h_raw.parse::<u32>()) {
                if (144..=7680).contains(&w) && (144..=7680).contains(&h) {
                    return Some((w, h));
                }
            }
        }
    }
    None
}

/// Parses YouTube InnerTube `/youtubei/v1/player` `streamingData` into quality options when
/// `yt-dlp` is not yet installed (progressive streams are directly downloadable; adaptive 1080p+
/// streams clearly indicate one-click high-res engine installation).
pub fn parse_youtube_innertube_quality_options(
    payload: &Value,
    yt_dlp_installed: bool,
    _ffmpeg_installed: bool,
) -> Vec<VideoQualityOption> {
    let Some(streaming) = payload.get("streamingData") else {
        return Vec::new();
    };
    let mut best_by_height: BTreeMap<u32, (VideoQualityOption, (u8, u32, i64))> = BTreeMap::new();

    let codec_rank = |codec: Option<&str>| -> u8 {
        match codec {
            Some("H.264") => 3,
            Some("HEVC") => 2,
            Some("VP9") => 1,
            _ => 0,
        }
    };

    let best_audio_size: u64 = streaming
        .get("adaptiveFormats")
        .and_then(Value::as_array)
        .and_then(|arr| {
            arr.iter()
                .filter(|f| {
                    f.get("mimeType")
                        .and_then(Value::as_str)
                        .is_some_and(|m| m.to_ascii_lowercase().starts_with("audio/"))
                })
                .filter_map(|f| parse_i64(f.get("contentLength")).map(|v| v.max(0) as u64))
                .max()
        })
        .unwrap_or(0);

    if let Some(formats) = streaming.get("formats").and_then(Value::as_array) {
        for f in formats {
            let Some(height) = parse_i64(f.get("height")).and_then(|n| u32::try_from(n).ok())
            else {
                continue;
            };
            if height < 144 {
                continue;
            }
            let width = parse_i64(f.get("width")).and_then(|n| u32::try_from(n).ok());
            let fps = parse_i64(f.get("fps")).and_then(|n| u32::try_from(n).ok());
            let bitrate = parse_i64(f.get("bitrate")).unwrap_or(0);
            let mime = f
                .get("mimeType")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_ascii_lowercase();
            let codec = extract_codec_from_mime(&mime).or_else(|| Some("H.264".to_string()));
            let size = parse_i64(f.get("contentLength"))
                .filter(|&v| v > 0)
                .map(|v| v as u64);
            let rank = (codec_rank(codec.as_deref()), fps.unwrap_or(0), bitrate);
            let opt = VideoQualityOption {
                id: format!("native:height:{height}"),
                label: quality_label_for_height(height, fps),
                height,
                width,
                fps,
                codec,
                file_size_bytes: size,
                format_selector: Some(build_height_format_selector(height, false)),
                bilibili_qn: None,
                requires_login: false,
                requires_vip: false,
                requires_ffmpeg: false,
                requires_yt_dlp: false,
                is_progressive: true,
                badge: Some("免组件直下".to_string()),
            };
            best_by_height
                .entry(height)
                .and_modify(|(existing, existing_rank)| {
                    if rank > *existing_rank {
                        *existing = opt.clone();
                        *existing_rank = rank;
                    }
                })
                .or_insert((opt, rank));
        }
    }

    if let Some(adaptive) = streaming.get("adaptiveFormats").and_then(Value::as_array) {
        for f in adaptive {
            let mime = f
                .get("mimeType")
                .and_then(Value::as_str)
                .unwrap_or("")
                .to_ascii_lowercase();
            if !mime.starts_with("video/") {
                continue;
            }
            let Some(height) = parse_i64(f.get("height")).and_then(|n| u32::try_from(n).ok())
            else {
                continue;
            };
            if height < 480
                || best_by_height
                    .get(&height)
                    .is_some_and(|(e, _)| e.is_progressive)
            {
                continue;
            }
            let width = parse_i64(f.get("width")).and_then(|n| u32::try_from(n).ok());
            let fps = parse_i64(f.get("fps")).and_then(|n| u32::try_from(n).ok());
            let bitrate = parse_i64(f.get("bitrate")).unwrap_or(0);
            let size = parse_i64(f.get("contentLength"))
                .filter(|&v| v > 0)
                .map(|v| v as u64 + best_audio_size);
            let codec = extract_codec_from_mime(&mime);
            let rank = (codec_rank(codec.as_deref()), fps.unwrap_or(0), bitrate);
            let badge = quality_badge_for_height(height, fps);
            let opt = VideoQualityOption {
                id: format!("ytdlp:height:{height}"),
                label: quality_label_for_height(height, fps),
                height,
                width,
                fps,
                codec,
                file_size_bytes: size,
                format_selector: Some(build_height_format_selector(height, true)),
                bilibili_qn: None,
                requires_login: false,
                requires_vip: false,
                requires_ffmpeg: true,
                requires_yt_dlp: !yt_dlp_installed,
                is_progressive: false,
                badge,
            };
            best_by_height
                .entry(height)
                .and_modify(|(existing, existing_rank)| {
                    if rank > *existing_rank {
                        *existing = opt.clone();
                        *existing_rank = rank;
                    }
                })
                .or_insert((opt, rank));
        }
    }

    best_by_height
        .into_values()
        .rev()
        .map(|(opt, _)| opt)
        .collect()
}

fn is_safe_yt_dlp_format_id(id: &str) -> bool {
    let bytes = id.as_bytes();
    if bytes.is_empty() || bytes.len() > 64 {
        return false;
    }
    bytes[0].is_ascii_alphanumeric()
        && bytes
            .iter()
            .all(|b| b.is_ascii_alphanumeric() || matches!(b, b'.' | b'_' | b'-'))
}

fn is_safe_yt_dlp_format_selector(sel: &str) -> bool {
    let trimmed = sel.trim();
    if trimmed.is_empty() || trimmed.len() > 240 || trimmed.starts_with('-') {
        return false;
    }
    let lower = trimmed.to_ascii_lowercase();
    if lower.contains("~=")
        || lower == "all"
        || lower == "mergeall"
        || lower.starts_with("all+")
        || lower.starts_with("mergeall+")
        || lower.contains("/all")
        || lower.contains("/mergeall")
    {
        return false;
    }
    trimmed.bytes().all(|b| {
        b.is_ascii_alphanumeric()
            || matches!(
                b,
                b'_' | b'+'
                    | b'/'
                    | b'<'
                    | b'>'
                    | b'='
                    | b'!'
                    | b'['
                    | b']'
                    | b'.'
                    | b'-'
                    | b':'
                    | b','
            )
    })
}

/// Parses `yt-dlp --dump-single-json` output into clean deduplicated resolution tiers sorted from
/// highest (4K/2K/1080P60/1080P) to lowest (720P/480P/360P).
pub fn parse_yt_dlp_json_quality_options(
    json: &Value,
    _platform: Option<VideoAuthPlatform>,
    _signed_in: bool,
    _ffmpeg_installed: bool,
) -> Vec<VideoQualityOption> {
    let Some(formats) = json.get("formats").and_then(Value::as_array) else {
        return Vec::new();
    };
    let duration = parse_f64(json.get("duration")).filter(|&d| d > 0.0);

    let best_audio_bytes: u64 = formats
        .iter()
        .filter(|f| {
            let vcodec = f.get("vcodec").and_then(Value::as_str);
            let acodec = f.get("acodec").and_then(Value::as_str);
            vcodec.is_some_and(|v| v.eq_ignore_ascii_case("none"))
                && !acodec.is_some_and(|a| a.eq_ignore_ascii_case("none"))
        })
        .filter_map(|f| {
            parse_i64(f.get("filesize"))
                .filter(|&v| v > 0)
                .or_else(|| parse_i64(f.get("filesize_approx")).filter(|&v| v > 0))
                .map(|v| v as u64)
                .or_else(|| {
                    let abr = parse_f64(f.get("abr"))
                        .filter(|&v| v > 0.0)
                        .or_else(|| parse_f64(f.get("tbr")).filter(|&v| v > 0.0))?;
                    let d = duration?;
                    Some((abr * 1000.0 * d / 8.0).round() as u64)
                })
        })
        .max()
        .unwrap_or(0);

    // Group by canonical short-edge bucket (2160, 1440, 1080, 720, 480, 360) so vertical
    // 1080x1920 Douyin/Shorts videos are labeled accurately as 1080P and never filtered out.
    let mut best_by_height: BTreeMap<u32, (VideoQualityOption, i64)> = BTreeMap::new();

    for f in formats {
        let ext = f
            .get("ext")
            .and_then(Value::as_str)
            .unwrap_or("")
            .to_ascii_lowercase();
        if ext == "mhtml" {
            continue;
        }
        let vcodec_raw = f.get("vcodec").and_then(Value::as_str);
        if vcodec_raw
            .is_some_and(|v| v.eq_ignore_ascii_case("none") || v.eq_ignore_ascii_case("images"))
        {
            continue;
        }
        let Some(raw_height) = parse_i64(f.get("height")).and_then(|n| u32::try_from(n).ok())
        else {
            continue;
        };
        if raw_height < 144 {
            continue;
        }
        let width = parse_i64(f.get("width")).and_then(|n| u32::try_from(n).ok());
        let short_edge = width
            .filter(|&w| w >= 144)
            .map_or(raw_height, |w| w.min(raw_height));
        let height = canonical_resolution_bucket(short_edge);
        let fps = parse_f64(f.get("fps"))
            .map(|v| v.round() as u32)
            .filter(|&v| v > 0);
        // In yt-dlp JSON, explicit `"none"` means video-only; omitted/null means unknown (common on muxed MP4).
        let acodec_raw = f.get("acodec").and_then(Value::as_str);
        let is_progressive = !acodec_raw.is_some_and(|a| a.eq_ignore_ascii_case("none"));
        let codec = vcodec_raw.and_then(normalize_video_codec_label);
        let raw_size = parse_i64(f.get("filesize"))
            .filter(|&v| v > 0)
            .or_else(|| parse_i64(f.get("filesize_approx")).filter(|&v| v > 0))
            .map(|v| v as u64)
            .or_else(|| {
                let tbr = parse_f64(f.get("vbr"))
                    .filter(|&v| v > 0.0)
                    .or_else(|| parse_f64(f.get("tbr")).filter(|&v| v > 0.0))?;
                let d = duration?;
                Some((tbr * 1000.0 * d / 8.0).round() as u64)
            });
        let total_size = raw_size.filter(|&s| s > 0).map(|s| {
            if is_progressive {
                s
            } else {
                s + best_audio_bytes
            }
        });

        // Score preference: mp4 + H.264/HEVC + progressive + higher fps/bitrate
        let mut score: i64 = 0;
        if ext == "mp4" {
            score += 40;
        }
        if codec.as_deref() == Some("H.264") {
            score += 30;
        } else if codec.as_deref() == Some("HEVC") {
            score += 20;
        }
        if is_progressive {
            score += 15;
        }
        score += i64::from(fps.unwrap_or(30));
        score += parse_f64(f.get("tbr")).unwrap_or(0.0) as i64 / 200;

        let valid_format_id = f
            .get("format_id")
            .and_then(Value::as_str)
            .map(str::trim)
            .filter(|id| is_safe_yt_dlp_format_id(id));
        let selector_height = raw_height.max(height);
        let selector = if is_progressive {
            valid_format_id
                .map(|id| {
                    format!(
                        "{id}/{}",
                        build_height_format_selector(selector_height, false)
                    )
                })
                .unwrap_or_else(|| build_height_format_selector(selector_height, false))
        } else {
            valid_format_id
                .map(|id| {
                    format!(
                        "{id}+bestaudio[ext=m4a]/{id}+bestaudio/{}",
                        build_height_format_selector(selector_height, true)
                    )
                })
                .unwrap_or_else(|| build_height_format_selector(selector_height, true))
        };

        let opt = VideoQualityOption {
            id: format!("ytdlp:height:{height}"),
            label: quality_label_for_height(height, fps),
            height,
            width,
            fps,
            codec,
            file_size_bytes: total_size.filter(|&sz| sz > 0),
            format_selector: Some(selector),
            bilibili_qn: None,
            requires_login: false,
            requires_vip: false,
            requires_ffmpeg: !is_progressive,
            requires_yt_dlp: false,
            is_progressive,
            badge: quality_badge_for_height(height, fps),
        };

        best_by_height
            .entry(height)
            .and_modify(|(existing, best_score)| {
                if score > *best_score {
                    *existing = opt.clone();
                    *best_score = score;
                }
            })
            .or_insert((opt, score));
    }

    best_by_height
        .into_values()
        .rev()
        .map(|(opt, _)| opt)
        .collect()
}

fn canonical_resolution_bucket(raw_height: u32) -> u32 {
    if raw_height >= 4000 {
        4320
    } else if raw_height >= 2000 {
        2160
    } else if raw_height >= 1350 {
        1440
    } else if raw_height >= 1000 {
        1080
    } else if raw_height >= 680 {
        720
    } else if raw_height >= 450 {
        480
    } else if raw_height >= 340 {
        360
    } else {
        raw_height
    }
}

fn quality_label_for_height(height: u32, fps: Option<u32>) -> String {
    let fps_suffix = if fps.is_some_and(|f| f >= 50) {
        " 60帧"
    } else {
        ""
    };
    match height {
        4320.. => format!("8K 超高清{fps_suffix}"),
        2160..=4319 => format!("4K 超清{fps_suffix}"),
        1440..=2159 => format!("2K 超清{fps_suffix}"),
        1080..=1439 => format!("1080P 高清{fps_suffix}"),
        720..=1079 => format!("720P 高清{fps_suffix}"),
        480..=719 => "480P 清晰".to_string(),
        _ => format!("{height}P 流畅"),
    }
}

fn quality_badge_for_height(height: u32, fps: Option<u32>) -> Option<String> {
    if height >= 4320 {
        Some("8K".to_string())
    } else if height >= 2160 {
        Some("4K".to_string())
    } else if height >= 1440 {
        Some("2K".to_string())
    } else if height >= 1080 && fps.is_some_and(|f| f >= 50) {
        Some("60fps".to_string())
    } else if height >= 1080 {
        Some("高清".to_string())
    } else {
        None
    }
}

fn extract_codec_from_mime(mime: &str) -> Option<String> {
    let start = mime.find("codecs=\"")? + "codecs=\"".len();
    let rest = &mime[start..];
    let end = rest.find('"').unwrap_or(rest.len());
    let first = rest[..end].split(',').next()?.trim();
    normalize_video_codec_label(first)
}

fn normalize_audio_codec_label(raw: &str) -> Option<String> {
    let lower = raw.trim().to_ascii_lowercase();
    if lower.is_empty() || lower == "none" {
        return None;
    }
    if lower.starts_with("mp4a") || lower.contains("aac") {
        Some("AAC".to_string())
    } else if lower.contains("opus") {
        Some("Opus".to_string())
    } else if lower.starts_with("ec-3") || lower.contains("eac3") || lower.contains("ec3") {
        Some("E-AC-3".to_string())
    } else if lower.starts_with("ac-3") || lower.contains("ac3") {
        Some("AC-3".to_string())
    } else if lower.contains("flac") {
        Some("FLAC".to_string())
    } else if lower.contains("vorbis") {
        Some("Vorbis".to_string())
    } else if lower.contains("mp3") {
        Some("MP3".to_string())
    } else {
        Some(raw.split('.').next().unwrap_or(raw).to_ascii_uppercase())
    }
}

fn extract_audio_codec_from_mime(mime: &str) -> Option<String> {
    let start = mime.find("codecs=\"")? + "codecs=\"".len();
    let rest = &mime[start..];
    let end = rest.find('"').unwrap_or(rest.len());
    for token in rest[..end].split(',').skip(1) {
        if let Some(label) = normalize_audio_codec_label(token) {
            return Some(label);
        }
    }
    None
}

fn container_format_from_mime_or_url(
    mime: Option<&str>,
    url: Option<&str>,
    is_hls: bool,
) -> Option<String> {
    if is_hls {
        return Some("HLS".to_string());
    }
    if let Some(m) = mime.map(|s| s.to_ascii_lowercase()) {
        if m.contains("mpegurl") {
            return Some("HLS".to_string());
        }
        if m.contains("mp4") || m.contains("m4v") {
            return Some("MP4".to_string());
        }
        if m.contains("webm") {
            return Some("WebM".to_string());
        }
        if m.contains("quicktime") {
            return Some("MOV".to_string());
        }
        if m.contains("matroska") {
            return Some("MKV".to_string());
        }
        if m.contains("flv") {
            return Some("FLV".to_string());
        }
        if m.contains("mp2t") {
            return Some("MPEG-TS".to_string());
        }
    }
    if let Some(u) = url {
        let path_lower = Url::parse(u)
            .ok()
            .map(|parsed| parsed.path().to_ascii_lowercase())
            .unwrap_or_else(|| u.to_ascii_lowercase());
        if path_lower.ends_with(".m3u8") {
            return Some("HLS".to_string());
        }
        if path_lower.ends_with(".mp4") || path_lower.ends_with(".m4v") {
            return Some("MP4".to_string());
        }
        if path_lower.ends_with(".webm") {
            return Some("WebM".to_string());
        }
        if path_lower.ends_with(".mov") {
            return Some("MOV".to_string());
        }
        if path_lower.ends_with(".mkv") {
            return Some("MKV".to_string());
        }
        if path_lower.ends_with(".flv") {
            return Some("FLV".to_string());
        }
    }
    None
}

fn build_basic_stream_metadata(
    mime: Option<&str>,
    url: Option<&str>,
    is_hls: bool,
    duration_seconds: Option<f64>,
    quality_label: Option<&str>,
) -> Option<VideoTechnicalMetadata> {
    let container_format = container_format_from_mime_or_url(mime, url, is_hls);
    let mut meta = VideoTechnicalMetadata {
        container_format,
        mime_type: mime
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string),
        duration_seconds: duration_seconds.filter(|&d| d > 0.0),
        quality_label: quality_label
            .map(str::trim)
            .filter(|s| !s.is_empty())
            .map(str::to_string),
        ..Default::default()
    };
    meta.sanitize();
    (!meta.is_empty()).then_some(meta)
}

fn parse_frame_rate_str(raw: &str) -> Option<f64> {
    let trimmed = raw.trim();
    if trimmed.is_empty() {
        return None;
    }
    let val = if let Some((num, den)) = trimmed.split_once('/') {
        let n = num.trim().parse::<f64>().ok()?;
        let d = den.trim().parse::<f64>().ok()?;
        (d > 0.0).then_some(n / d)?
    } else {
        trimmed.parse::<f64>().ok()?
    };
    (val.is_finite() && val > 0.0 && val <= 480.0).then_some(val)
}

pub fn video_metadata_from_dash_manifest(
    manifest: &VideoDashManifest,
) -> Option<VideoTechnicalMetadata> {
    let video = manifest.video_tracks.first()?;
    let audio = manifest.audio_tracks.first();
    let duration_seconds =
        (manifest.duration_ms > 0).then_some(manifest.duration_ms as f64 / 1000.0);
    let frame_rate = video
        .frame_rate
        .as_deref()
        .and_then(parse_frame_rate_str)
        .or_else(|| video.fps.map(f64::from));
    let video_bitrate_bps = (video.bandwidth > 0).then_some(video.bandwidth);
    let audio_bitrate_bps = audio.and_then(|a| (a.bandwidth > 0).then_some(a.bandwidth));
    let overall_bitrate_bps = match (video_bitrate_bps, audio_bitrate_bps) {
        (Some(v), Some(a)) => Some(v.saturating_add(a)),
        (Some(v), None) => Some(v),
        _ => None,
    };
    let mut meta = VideoTechnicalMetadata {
        container_format: container_format_from_mime_or_url(Some(&video.mime_type), None, false)
            .or_else(|| Some("MP4".to_string())),
        mime_type: Some(video.mime_type.clone()),
        width: video.width,
        height: (video.height > 0).then_some(video.height),
        duration_seconds,
        overall_bitrate_bps,
        video_codec: video
            .codec_label
            .clone()
            .or_else(|| normalize_video_codec_label(&video.codecs)),
        video_bitrate_bps,
        frame_rate,
        audio_codec: audio.and_then(|a| normalize_audio_codec_label(&a.codecs)),
        audio_bitrate_bps,
        quality_label: Some(video.label.clone()),
        ..Default::default()
    };
    meta.sanitize();
    (!meta.is_empty()).then_some(meta)
}

/// Parses a Bilibili `/x/player/wbi/playurl` progressive (`durl`) JSON response into
/// `VideoDirectStream` candidates enriched with container, codec, exact stream byte size,
/// duration, derived bitrate, and quality description.
pub fn parse_bilibili_progressive_response(
    root: &Value,
    headers: &BTreeMap<String, String>,
    signed_in: bool,
) -> Vec<VideoDirectStream> {
    let Some(data) = root.get("data").and_then(Value::as_object) else {
        return Vec::new();
    };
    let Some(first) = data
        .get("durl")
        .and_then(Value::as_array)
        .and_then(|arr| arr.first())
        .and_then(Value::as_object)
    else {
        return Vec::new();
    };

    let actual_qn = parse_i64(data.get("quality"))
        .and_then(|v| u32::try_from(v).ok())
        .filter(|&v| v > 0);
    let mut qn_desc: Option<String> = None;
    if let (Some(qn), Some(qns), Some(descs)) = (
        actual_qn,
        data.get("accept_quality").and_then(Value::as_array),
        data.get("accept_description").and_then(Value::as_array),
    ) {
        for (q, d) in qns.iter().zip(descs.iter()) {
            if parse_i64(Some(q)).and_then(|v| u32::try_from(v).ok()) == Some(qn) {
                if let Some(label) = d.as_str().map(str::trim).filter(|s| !s.is_empty()) {
                    qn_desc = Some(label.to_string());
                    break;
                }
            }
        }
    }

    let (default_height, default_label, default_badge) = match actual_qn {
        Some(qn) => bilibili_qn_meta(qn),
        None => {
            if signed_in {
                (720, "720P 高清", None)
            } else {
                (480, "480P 清晰", None)
            }
        }
    };
    let quality_label = qn_desc.unwrap_or_else(|| default_label.to_string());

    let raw_format = data
        .get("format")
        .and_then(Value::as_str)
        .unwrap_or("")
        .to_ascii_lowercase();
    let container_format = if raw_format.contains("flv") {
        "FLV".to_string()
    } else {
        "MP4".to_string()
    };
    let mime_type = if container_format == "FLV" {
        "video/x-flv".to_string()
    } else {
        "video/mp4".to_string()
    };
    let codecid = parse_i64(data.get("video_codecid")).unwrap_or(7);
    let video_codec = bilibili_codecid_label(codecid).or_else(|| Some("H.264".to_string()));

    let size_bytes = parse_i64(first.get("size"))
        .and_then(|v| u64::try_from(v).ok())
        .filter(|&b| b > 0);
    let duration_ms = parse_f64(first.get("length"))
        .or_else(|| parse_f64(data.get("timelength")))
        .filter(|&ms| ms > 0.0);
    let duration_seconds = duration_ms.map(|ms| ms / 1000.0);
    let overall_bitrate_bps = match (size_bytes, duration_seconds) {
        (Some(sz), Some(dur)) if dur > 0.25 => {
            let bps = ((sz as f64) * 8.0 / dur).round();
            (bps.is_finite() && bps > 0.0).then_some(bps as u64)
        }
        _ => None,
    };

    let mut info = VideoTechnicalMetadata {
        container_format: Some(container_format),
        mime_type: Some(mime_type),
        width: None,
        height: Some(default_height),
        duration_seconds,
        file_size_bytes: size_bytes,
        overall_bitrate_bps,
        video_codec: video_codec.clone(),
        quality_label: Some(quality_label.clone()),
        ..Default::default()
    };
    info.sanitize();

    let mut urls = Vec::new();
    let mut seen = HashSet::new();
    if let Some(u) = normalize_bilibili_stream_url(first.get("url").and_then(Value::as_str)) {
        if seen.insert(u.as_str().to_string()) {
            urls.push(u);
        }
    }
    if let Some(backups) = first.get("backup_url").and_then(Value::as_array) {
        for b in backups {
            if let Some(u) = normalize_bilibili_stream_url(b.as_str()) {
                if seen.insert(u.as_str().to_string()) {
                    urls.push(u);
                }
            }
        }
    }
    let urls = prioritize_bilibili_stream_urls(urls);

    urls.into_iter()
        .enumerate()
        .map(|(idx, u)| VideoDirectStream {
            url: u.to_string(),
            http_headers: headers.clone(),
            is_hls: false,
            id: Some(format!("bili:durl:{idx}")),
            label: Some(quality_label.clone()),
            height: Some(default_height),
            width: None,
            fps: None,
            codec: video_codec.clone(),
            bitrate: overall_bitrate_bps,
            badge: default_badge.map(str::to_string),
            stream_info: (!info.is_empty()).then(|| info.clone()),
        })
        .collect()
}

fn build_height_format_selector(height: u32, allow_dash_merge: bool) -> String {
    if allow_dash_merge {
        format!(
            "bestvideo[height<={height}][ext=mp4]+bestaudio[ext=m4a]/bestvideo[height<={height}]+bestaudio/best[height<={height}][ext=mp4]/best[height<={height}]/best"
        )
    } else {
        format!("best[height<={height}][ext=mp4]/best[height<={height}]/best")
    }
}

fn build_yt_dlp_format_selector(
    preference: Option<&VideoDownloadPreference>,
    ffmpeg_available: bool,
) -> String {
    if let Some(sel) = preference
        .and_then(|p| p.format_selector.as_deref())
        .map(str::trim)
        .filter(|s| is_safe_yt_dlp_format_selector(s))
    {
        if ffmpeg_available || !sel.contains('+') {
            return sel.to_string();
        }
    }
    if let Some(h) = preference.and_then(|p| p.max_height).filter(|&h| h >= 144) {
        return build_height_format_selector(h, ffmpeg_available);
    }
    if ffmpeg_available {
        "bestvideo[height<=2160][ext=mp4]+bestaudio[ext=m4a]/bestvideo[height<=2160]+bestaudio/best[ext=mp4]/best"
            .to_string()
    } else {
        "best[height<=1080][ext=mp4]/best[ext=mp4]/best".to_string()
    }
}

fn classify_yt_dlp_error(stderr: &str, had_cookies: bool) -> String {
    let lower = stderr.to_ascii_lowercase();
    if lower.contains("sign in to confirm")
        || lower.contains("not a bot")
        || lower.contains("login required")
        || lower.contains("members-only")
        || lower.contains("age-restricted")
    {
        return if had_cookies {
            "平台要求重新验证登录状态，请重新登录账号后再下载高清视频。".to_string()
        } else {
            "该视频需要登录后才能下载高清流，请先点击「前往登录」完成平台登录。".to_string()
        };
    }
    if lower.contains("ffmpeg") {
        return "合并高清音视频轨道需要 FFmpeg，请先点击「一键安装高清组件」。".to_string();
    }
    if lower.contains("requested format is not available") {
        return "所选清晰度暂不可用，请尝试切换其他清晰度或刷新分辨率列表。".to_string();
    }
    if had_cookies {
        "视频下载失败，请检查网络连接或尝试切换清晰度后重试。".to_string()
    } else {
        "未能直接下载该视频，请尝试登录平台账号或切换清晰度后重试。".to_string()
    }
}

fn fallback_default_quality_options(
    platform: Option<VideoAuthPlatform>,
    signed_in: bool,
    toolchain: &VideoDownloadToolchainStatus,
) -> Vec<VideoQualityOption> {
    match platform {
        Some(VideoAuthPlatform::Bilibili) => vec![
            VideoQualityOption {
                id: "bili:qn:120".to_string(),
                label: "4K 超清".to_string(),
                height: 2160,
                width: Some(3840),
                fps: None,
                codec: Some("HEVC".to_string()),
                file_size_bytes: None,
                format_selector: Some(build_height_format_selector(2160, true)),
                bilibili_qn: Some(120),
                requires_login: !signed_in,
                requires_vip: true,
                requires_ffmpeg: true,
                requires_yt_dlp: false,
                is_progressive: false,
                badge: Some(
                    if signed_in {
                        "需大会员"
                    } else {
                        "需登录"
                    }
                    .to_string(),
                ),
            },
            VideoQualityOption {
                id: "bili:qn:80".to_string(),
                label: "1080P 高清".to_string(),
                height: 1080,
                width: Some(1920),
                fps: None,
                codec: Some("H.264".to_string()),
                file_size_bytes: None,
                format_selector: Some(build_height_format_selector(1080, true)),
                bilibili_qn: Some(80),
                requires_login: !signed_in,
                requires_vip: false,
                requires_ffmpeg: true,
                requires_yt_dlp: false,
                is_progressive: false,
                badge: Some(if signed_in { "高清" } else { "需登录" }.to_string()),
            },
            VideoQualityOption {
                id: "bili:qn:64".to_string(),
                label: "720P 高清".to_string(),
                height: 720,
                width: Some(1280),
                fps: None,
                codec: Some("H.264".to_string()),
                file_size_bytes: None,
                format_selector: Some(build_height_format_selector(720, false)),
                bilibili_qn: Some(64),
                requires_login: false,
                requires_vip: false,
                requires_ffmpeg: false,
                requires_yt_dlp: false,
                is_progressive: true,
                badge: Some("免组件直下".to_string()),
            },
            VideoQualityOption {
                id: "bili:qn:32".to_string(),
                label: "480P 清晰".to_string(),
                height: 480,
                width: Some(854),
                fps: None,
                codec: Some("H.264".to_string()),
                file_size_bytes: None,
                format_selector: Some(build_height_format_selector(480, false)),
                bilibili_qn: Some(32),
                requires_login: false,
                requires_vip: false,
                requires_ffmpeg: false,
                requires_yt_dlp: false,
                is_progressive: true,
                badge: None,
            },
        ],
        Some(VideoAuthPlatform::Youtube) => vec![
            VideoQualityOption {
                id: "ytdlp:height:2160".to_string(),
                label: "4K 超清".to_string(),
                height: 2160,
                width: Some(3840),
                fps: None,
                codec: None,
                file_size_bytes: None,
                format_selector: Some(build_height_format_selector(2160, true)),
                bilibili_qn: None,
                requires_login: false,
                requires_vip: false,
                requires_ffmpeg: true,
                requires_yt_dlp: !toolchain.yt_dlp_installed,
                is_progressive: false,
                badge: Some("4K".to_string()),
            },
            VideoQualityOption {
                id: "ytdlp:height:1080".to_string(),
                label: "1080P 高清".to_string(),
                height: 1080,
                width: Some(1920),
                fps: None,
                codec: None,
                file_size_bytes: None,
                format_selector: Some(build_height_format_selector(1080, true)),
                bilibili_qn: None,
                requires_login: false,
                requires_vip: false,
                requires_ffmpeg: true,
                requires_yt_dlp: !toolchain.yt_dlp_installed,
                is_progressive: false,
                badge: Some("高清".to_string()),
            },
            VideoQualityOption {
                id: "ytdlp:height:720".to_string(),
                label: "720P 高清".to_string(),
                height: 720,
                width: Some(1280),
                fps: None,
                codec: Some("H.264".to_string()),
                file_size_bytes: None,
                format_selector: Some(build_height_format_selector(720, false)),
                bilibili_qn: None,
                requires_login: false,
                requires_vip: false,
                requires_ffmpeg: false,
                requires_yt_dlp: false,
                is_progressive: true,
                badge: None,
            },
        ],
        _ => vec![
            VideoQualityOption {
                id: "ytdlp:height:1080".to_string(),
                label: "最高高清（1080P+）".to_string(),
                height: 1080,
                width: None,
                fps: None,
                codec: None,
                file_size_bytes: None,
                format_selector: Some(build_height_format_selector(2160, true)),
                bilibili_qn: None,
                requires_login: false,
                requires_vip: false,
                requires_ffmpeg: true,
                requires_yt_dlp: !toolchain.yt_dlp_installed,
                is_progressive: false,
                badge: Some("高清".to_string()),
            },
            VideoQualityOption {
                id: "direct:default".to_string(),
                label: "标准直链".to_string(),
                height: 720,
                width: None,
                fps: None,
                codec: Some("MP4".to_string()),
                file_size_bytes: None,
                format_selector: None,
                bilibili_qn: None,
                requires_login: false,
                requires_vip: false,
                requires_ffmpeg: false,
                requires_yt_dlp: false,
                is_progressive: true,
                badge: Some("免组件直下".to_string()),
            },
        ],
    }
}

fn select_recommended_quality_id(
    options: &[VideoQualityOption],
    toolchain: &VideoDownloadToolchainStatus,
) -> Option<String> {
    options
        .iter()
        .find(|o| {
            !o.requires_login
                && !o.requires_vip
                && (!o.requires_ffmpeg || toolchain.ffmpeg_installed)
                && (!o.requires_yt_dlp || toolchain.yt_dlp_installed)
        })
        .or_else(|| {
            options
                .iter()
                .find(|o| !o.requires_login && !o.requires_vip)
        })
        .or_else(|| options.first())
        .map(|o| o.id.clone())
}

fn looks_like_timestamp_chapter(line: &str) -> bool {
    let bytes = line.as_bytes();
    let mut i = 0usize;
    let mut colon_count = 0usize;
    let mut part_digits = 0usize;
    while i < bytes.len() {
        let b = bytes[i];
        if b.is_ascii_digit() {
            part_digits += 1;
            if part_digits > 2 {
                return false;
            }
            i += 1;
        } else if b == b':' {
            if part_digits == 0 || colon_count >= 2 {
                return false;
            }
            colon_count += 1;
            part_digits = 0;
            i += 1;
        } else {
            break;
        }
    }
    if colon_count == 0 || part_digits != 2 {
        return false;
    }
    let rest = line[i..].trim_start_matches(|c: char| {
        c.is_whitespace() || matches!(c, '-' | '–' | '—' | '·' | '|' | ':')
    });
    !rest.trim().is_empty()
}

fn wbi_percent_encode(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    for byte in input.as_bytes() {
        let b = *byte;
        if b.is_ascii_alphanumeric() || matches!(b, b'-' | b'_' | b'.' | b'~') {
            out.push(b as char);
        } else {
            out.push_str(&format!("%{b:02X}"));
        }
    }
    out
}

fn normalized_https_url(raw: Option<&str>) -> Option<Url> {
    let trimmed = raw?.trim();
    if trimmed.is_empty() {
        return None;
    }
    if let Some(rest) = trimmed.strip_prefix("//") {
        Url::parse(&format!("https://{rest}")).ok()
    } else if let Some(rest) = trimmed.strip_prefix("http://") {
        Url::parse(&format!("https://{rest}")).ok()
    } else {
        Url::parse(trimmed).ok()
    }
}

fn parse_i64(value: Option<&Value>) -> Option<i64> {
    match value? {
        Value::Number(n) => n.as_i64().or_else(|| n.as_f64().map(|v| v as i64)),
        Value::String(s) => s.trim().parse::<i64>().ok(),
        _ => None,
    }
}

fn parse_f64(value: Option<&Value>) -> Option<f64> {
    match value? {
        Value::Number(n) => n.as_f64(),
        Value::String(s) => s.trim().parse::<f64>().ok(),
        _ => None,
    }
}

const STREAM_PROXY_CHUNK_BYTES: u64 = 2 * 1024 * 1024;
const STREAM_PROXY_MAX_RANGE_BYTES: u64 = 16 * 1024 * 1024;
const STREAM_PROXY_MAX_BODY_BYTES: usize = 16 * 1024 * 1024;

#[derive(Debug, Clone)]
pub struct VideoStreamProxyResponse {
    pub status: u16,
    pub content_type: String,
    pub content_range: Option<String>,
    pub content_length: Option<u64>,
    pub accept_ranges: bool,
    pub bytes: Vec<u8>,
}

#[derive(Debug)]
pub enum VideoStreamProxyError {
    BadRequest(&'static str),
    Forbidden(&'static str),
    TooLarge,
    UpstreamStatus { status: u16, message: String },
    Upstream(String),
}

/// Returns the required `Origin` header for video CDN endpoints (notably Bilibili `bilivideo` /
/// `mcdn` / mirror edge nodes) when the target host or validated `Referer` belongs to Bilibili.
pub fn infer_stream_origin_header(
    target: &Url,
    safe_referer: Option<&str>,
) -> Option<&'static str> {
    let referer_is_bilibili = safe_referer
        .and_then(|r| Url::parse(r).ok())
        .and_then(|u| u.host_str().map(|h| h.to_ascii_lowercase()))
        .is_some_and(|h| h == "bilibili.com" || h.ends_with(".bilibili.com"));
    if referer_is_bilibili || VideoPlatformURLParser::is_bilibili_media_host(target.host_str()) {
        return Some("https://www.bilibili.com");
    }
    None
}

/// Computes a bounded upstream `Range` header so open-ended browser requests (`bytes=0-`) stream
/// incrementally in 2–4 MiB windows instead of buffering an entire multi-hundred-MB MP4 into RAM.
pub fn compute_bounded_upstream_range(client_range: Option<&str>) -> Option<String> {
    let raw = client_range?.trim();
    let spec = raw
        .strip_prefix("bytes=")
        .or_else(|| raw.strip_prefix("BYTES="))?;
    let first = spec.split(',').next().unwrap_or("").trim();
    let (start_str, end_str) = first.split_once('-')?;

    if start_str.is_empty() {
        let suffix = end_str.trim().parse::<u64>().ok()?;
        if suffix == 0 {
            return None;
        }
        let clamped = suffix.min(STREAM_PROXY_MAX_RANGE_BYTES);
        return Some(format!("bytes=-{clamped}"));
    }

    let start = start_str.trim().parse::<u64>().ok()?;
    if end_str.trim().is_empty() {
        let end = start.saturating_add(STREAM_PROXY_CHUNK_BYTES - 1);
        return Some(format!("bytes={start}-{end}"));
    }

    let requested_end = end_str.trim().parse::<u64>().ok()?;
    if requested_end < start {
        return None;
    }
    let bounded_end = requested_end.min(start.saturating_add(STREAM_PROXY_MAX_RANGE_BYTES - 1));
    Some(format!("bytes={start}-{bounded_end}"))
}

/// Validates and proxies a single bounded HTTP byte-range chunk from a public HTTPS video stream,
/// injecting site-required `Referer` and desktop/mobile `User-Agent` headers without saving to disk.
pub async fn fetch_video_stream_chunk(
    raw_url: &str,
    referer: Option<&str>,
    ua_preset: Option<&str>,
    client_range: Option<&str>,
    is_head: bool,
) -> Result<VideoStreamProxyResponse, VideoStreamProxyError> {
    let trimmed = raw_url.trim();
    if trimmed.is_empty() {
        return Err(VideoStreamProxyError::BadRequest("Missing url parameter"));
    }
    let parsed =
        Url::parse(trimmed).map_err(|_| VideoStreamProxyError::BadRequest("Invalid stream URL"))?;
    if parsed.scheme() != "https" || !SocialPostResolver::is_safe_public_media_url(&parsed) {
        return Err(VideoStreamProxyError::Forbidden(
            "Video stream proxy only permits public HTTPS media URLs",
        ));
    }

    let safe_referer: Option<String> = match referer.map(str::trim).filter(|s| !s.is_empty()) {
        Some(r) if !r.contains('\r') && !r.contains('\n') => Url::parse(r)
            .ok()
            .filter(|u| matches!(u.scheme(), "http" | "https"))
            .map(|u| u.to_string()),
        _ => {
            if VideoPlatformURLParser::is_bilibili_media_host(parsed.host_str()) {
                Some("https://www.bilibili.com/".to_string())
            } else if DouyinURLParser::is_douyin_video_host(parsed.host_str()) {
                Some(DOUYIN_REFERER.to_string())
            } else {
                None
            }
        }
    };

    let ua = match ua_preset.map(str::trim) {
        Some("ios-youtube") => STREAM_IOS_YOUTUBE_UA,
        Some("android-youtube") => STREAM_ANDROID_YOUTUBE_UA,
        _ => STREAM_BROWSER_UA,
    };

    let Some(client) = VideoPlatformResolver::stream_proxy_client() else {
        return Err(VideoStreamProxyError::Upstream(
            "Stream proxy HTTP client unavailable".to_string(),
        ));
    };

    let mut req = if is_head {
        client.head(parsed.clone())
    } else {
        client.get(parsed.clone())
    };
    req = req
        .header("User-Agent", ua)
        .header("Accept", "*/*")
        .header("Accept-Encoding", "identity");

    if let Some(ref r) = safe_referer {
        req = req.header("Referer", r);
    }
    if let Some(origin) = infer_stream_origin_header(&parsed, safe_referer.as_deref()) {
        req = req.header("Origin", origin);
    }
    if !is_head {
        if let Some(bounded_range) = compute_bounded_upstream_range(client_range) {
            req = req.header("Range", bounded_range);
        }
    }

    let mut resp = req.send().await.map_err(|e| {
        VideoStreamProxyError::Upstream(format!("Stream upstream failed: {}", e.without_url()))
    })?;

    if resp.url().scheme() != "https" || !SocialPostResolver::is_safe_public_media_url(resp.url()) {
        return Err(VideoStreamProxyError::Forbidden(
            "Redirected stream target blocked by SSRF guard",
        ));
    }

    let status = resp.status().as_u16();
    if status >= 400 {
        return Err(VideoStreamProxyError::UpstreamStatus {
            status,
            message: format!("Upstream returned HTTP {status}"),
        });
    }

    let raw_content_type = resp
        .headers()
        .get(reqwest::header::CONTENT_TYPE)
        .and_then(|v| v.to_str().ok())
        .map(str::to_string);
    if !is_allowed_video_stream_content_type_for_url(raw_content_type.as_deref(), resp.url()) {
        return Err(VideoStreamProxyError::Forbidden(
            "Upstream returned disallowed non-media Content-Type",
        ));
    }
    let final_url = resp.url().clone();
    let content_range = resp
        .headers()
        .get(reqwest::header::CONTENT_RANGE)
        .and_then(|v| v.to_str().ok())
        .map(str::to_string);
    let content_length = resp.content_length();
    let accept_ranges = resp
        .headers()
        .get(reqwest::header::ACCEPT_RANGES)
        .and_then(|v| v.to_str().ok())
        .map(|v| !v.eq_ignore_ascii_case("none"))
        .unwrap_or(true);

    if is_head {
        let content_type =
            normalize_video_stream_content_type(raw_content_type.as_deref(), &final_url, &[]);
        return Ok(VideoStreamProxyResponse {
            status,
            content_type,
            content_range,
            content_length,
            accept_ranges,
            bytes: Vec::new(),
        });
    }

    if let Some(len) = content_length {
        if len > STREAM_PROXY_MAX_BODY_BYTES as u64 {
            return Err(VideoStreamProxyError::TooLarge);
        }
    }

    let mut bytes = Vec::with_capacity(
        content_length
            .map(|l| l.min(STREAM_PROXY_CHUNK_BYTES) as usize)
            .unwrap_or(256 * 1024),
    );
    while let Some(chunk) = resp.chunk().await.map_err(|e| {
        VideoStreamProxyError::Upstream(format!("Stream read error: {}", e.without_url()))
    })? {
        if bytes.len().saturating_add(chunk.len()) > STREAM_PROXY_MAX_BODY_BYTES {
            return Err(VideoStreamProxyError::TooLarge);
        }
        bytes.extend_from_slice(&chunk);
    }

    let mut content_type =
        normalize_video_stream_content_type(raw_content_type.as_deref(), &final_url, &bytes);
    let is_hls_manifest = is_hls_content_type(&content_type)
        || (bytes.len() <= 2 * 1024 * 1024
            && std::str::from_utf8(&bytes).ok().is_some_and(|s| {
                s.trim_start_matches('\u{feff}')
                    .trim_start()
                    .starts_with("#EXTM3U")
            }));
    let mut final_content_range = content_range;
    if is_hls_manifest {
        if let Ok(text) = std::str::from_utf8(&bytes) {
            let rewritten = rewrite_hls_playlist_for_proxy(
                text,
                &final_url,
                safe_referer.as_deref(),
                ua_preset,
            );
            bytes = rewritten.into_bytes();
            content_type = "application/vnd.apple.mpegurl".to_string();
            final_content_range = None;
        }
    }

    Ok(VideoStreamProxyResponse {
        status,
        content_type,
        content_range: final_content_range,
        content_length: Some(bytes.len() as u64),
        accept_ranges,
        bytes,
    })
}

fn is_hls_content_type(ct: &str) -> bool {
    let base = ct
        .split(';')
        .next()
        .unwrap_or(ct)
        .trim()
        .to_ascii_lowercase();
    matches!(
        base.as_str(),
        "application/vnd.apple.mpegurl" | "application/x-mpegurl" | "audio/mpegurl"
    )
}

fn build_video_stream_proxy_url(
    target: &Url,
    referer: Option<&str>,
    ua_preset: Option<&str>,
) -> String {
    let mut serializer = url::form_urlencoded::Serializer::new(String::new());
    serializer.append_pair("url", target.as_str());
    if let Some(r) = referer.map(str::trim).filter(|s| !s.is_empty()) {
        serializer.append_pair("referer", r);
    }
    if let Some(ua) = ua_preset
        .map(str::trim)
        .filter(|s| !s.is_empty() && *s != "browser")
    {
        serializer.append_pair("ua", ua);
    }
    format!(
        "http://charkle-media.localhost/proxy-video-stream?{}",
        serializer.finish()
    )
}

fn resolve_and_proxy_hls_uri(
    raw_uri: &str,
    final_base_url: &Url,
    referer: Option<&str>,
    ua_preset: Option<&str>,
) -> Option<String> {
    let trimmed = raw_uri.trim();
    if trimmed.is_empty() {
        return None;
    }
    let resolved = final_base_url.join(trimmed).ok()?;
    if resolved.scheme() != "https" || !SocialPostResolver::is_safe_public_media_url(&resolved) {
        return None;
    }
    Some(build_video_stream_proxy_url(&resolved, referer, ua_preset))
}

fn rewrite_hls_tag_uri_attributes(
    line: &str,
    final_base_url: &Url,
    referer: Option<&str>,
    ua_preset: Option<&str>,
) -> Option<String> {
    if !line.contains("URI=\"") {
        return Some(line.to_string());
    }
    let mut out = String::with_capacity(line.len() + 96);
    let mut rest = line;
    while let Some(pos) = rest.find("URI=\"") {
        out.push_str(&rest[..pos + 5]);
        let after = &rest[pos + 5..];
        let end_quote = after.find('"')?;
        let raw_uri = &after[..end_quote];
        let proxied = resolve_and_proxy_hls_uri(raw_uri, final_base_url, referer, ua_preset)?;
        out.push_str(&proxied);
        out.push('"');
        rest = &after[end_quote + 1..];
    }
    out.push_str(rest);
    Some(out)
}

/// Rewrites every media segment URI, variant playlist URI, and `#EXT-X-*` `URI="..."` attribute
/// in an HLS `.m3u8` playlist against `final_base_url` (post-redirect) into strict-CSP
/// `http://charkle-media.localhost/proxy-video-stream?...` URLs while rejecting any non-HTTPS or
/// private-network SSRF targets.
pub fn rewrite_hls_playlist_for_proxy(
    playlist: &str,
    final_base_url: &Url,
    referer: Option<&str>,
    ua_preset: Option<&str>,
) -> String {
    let cleaned = playlist.trim_start_matches('\u{feff}');
    let mut lines_out: Vec<String> = Vec::new();
    for raw_line in cleaned.lines() {
        let trimmed = raw_line.trim();
        if trimmed.is_empty() {
            lines_out.push(String::new());
            continue;
        }
        if trimmed.starts_with('#') {
            if let Some(rewritten_tag) =
                rewrite_hls_tag_uri_attributes(trimmed, final_base_url, referer, ua_preset)
            {
                lines_out.push(rewritten_tag);
            }
            continue;
        }
        if let Some(proxied) =
            resolve_and_proxy_hls_uri(trimmed, final_base_url, referer, ua_preset)
        {
            lines_out.push(proxied);
        }
    }
    lines_out.join("\n")
}

fn is_allowed_video_stream_content_type_for_url(upstream_ct: Option<&str>, url: &Url) -> bool {
    if is_allowed_video_stream_content_type(upstream_ct) {
        return true;
    }
    if is_hls_url(url) {
        if let Some(ct) = upstream_ct {
            let base = ct
                .split(';')
                .next()
                .unwrap_or(ct)
                .trim()
                .to_ascii_lowercase();
            if base == "text/plain" || base == "application/octet-stream" {
                return true;
            }
        }
    }
    false
}

fn is_allowed_video_stream_content_type(upstream_ct: Option<&str>) -> bool {
    let Some(base) = upstream_ct
        .map(|s| s.split(';').next().unwrap_or(s).trim().to_ascii_lowercase())
        .filter(|s| !s.is_empty())
    else {
        return true;
    };
    base.starts_with("video/")
        || base.starts_with("audio/")
        || matches!(
            base.as_str(),
            "application/octet-stream"
                | "binary/octet-stream"
                | "application/vnd.apple.mpegurl"
                | "application/x-mpegurl"
                | "audio/mpegurl"
                | "application/dash+xml"
                | "application/mp4"
        )
}

/// Normalizes video stream proxy `Content-Type` headers, upgrading generic
/// `application/octet-stream` payloads (common on Douyin VOD CDNs) to `video/mp4`
/// when ISO BMFF `ftyp` magic bytes or a known video host is detected.
pub fn normalize_video_stream_content_type(
    upstream_ct: Option<&str>,
    url: &Url,
    bytes: &[u8],
) -> String {
    let trimmed = upstream_ct
        .map(|s| s.split(';').next().unwrap_or(s).trim())
        .filter(|s| !s.is_empty());
    let is_generic_octet = trimmed.is_none_or(|ct| {
        ct.eq_ignore_ascii_case("application/octet-stream")
            || ct.eq_ignore_ascii_case("binary/octet-stream")
    });
    if !is_generic_octet {
        if let Some(ct) = upstream_ct.map(str::trim).filter(|s| !s.is_empty()) {
            return ct.to_string();
        }
    }
    if is_hls_url(url) {
        return "application/vnd.apple.mpegurl".to_string();
    }
    let ext = Path::new(url.path())
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    if ext == "webm" {
        return "video/webm".to_string();
    }
    if ext == "mov" {
        return "video/quicktime".to_string();
    }
    if (bytes.len() >= 12 && &bytes[4..8] == b"ftyp")
        || DouyinURLParser::is_douyin_video_host(url.host_str())
    {
        return "video/mp4".to_string();
    }
    "video/mp4".to_string()
}

/// Crops a full-window PNG preview captured from WebView2 to the requested logical rectangle
/// (`x, y, width, height` scaled by `device_pixel_ratio`) and encodes it as a crisp JPEG cover.
pub fn crop_png_region_to_jpeg(
    png_bytes: &[u8],
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    device_pixel_ratio: f64,
) -> CoreResult<Vec<u8>> {
    if png_bytes.is_empty() {
        return Err(CoreError::InvalidPayload(
            "Empty WebView preview screenshot.".to_string(),
        ));
    }
    let decoded = image::load_from_memory(png_bytes)
        .map_err(|_| CoreError::InvalidPayload("Failed to decode WebView preview PNG.".into()))?;
    let img_w = decoded.width();
    let img_h = decoded.height();
    if img_w == 0 || img_h == 0 {
        return Err(CoreError::InvalidPayload(
            "Zero-dimension WebView preview.".to_string(),
        ));
    }
    let dpr = if device_pixel_ratio.is_finite() {
        device_pixel_ratio.clamp(0.5, 4.0)
    } else {
        1.0
    };
    let rx = ((x.max(0.0) * dpr).round() as u32).min(img_w.saturating_sub(1));
    let ry = ((y.max(0.0) * dpr).round() as u32).min(img_h.saturating_sub(1));
    let max_w = img_w.saturating_sub(rx).max(1);
    let max_h = img_h.saturating_sub(ry).max(1);
    let rw = ((width.max(1.0) * dpr).round() as u32).clamp(1, max_w);
    let rh = ((height.max(1.0) * dpr).round() as u32).clamp(1, max_h);

    let cropped = decoded.crop_imm(rx, ry, rw, rh);
    let bounded = if cropped.width().max(cropped.height()) > 1_600 {
        crate::MediaArtwork::resize(&cropped, 1_600)
    } else {
        cropped
    };
    crate::MediaArtwork::encode_jpeg(&bounded, 90)
}

fn is_hls_url(url: &Url) -> bool {
    let ext = Path::new(url.path())
        .extension()
        .and_then(|e| e.to_str())
        .unwrap_or("")
        .to_ascii_lowercase();
    ext == "m3u8" || url.as_str().to_ascii_lowercase().contains(".m3u8")
}

fn format_timestamp(seconds: i64) -> String {
    let clamped = seconds.max(0);
    let h = clamped / 3600;
    let m = (clamped % 3600) / 60;
    let s = clamped % 60;
    if h > 0 {
        format!("{h}:{m:02}:{s:02}")
    } else {
        format!("{m:02}:{s:02}")
    }
}

fn sanitized_file_name(raw: &str) -> String {
    let cleaned: String = raw
        .trim()
        .chars()
        .filter(|c| !c.is_control())
        .map(|c| {
            if matches!(
                c,
                '/' | ':' | '\\' | '?' | '%' | '*' | '|' | '"' | '<' | '>'
            ) {
                '_'
            } else {
                c
            }
        })
        .collect();
    let trimmed = cleaned
        .trim()
        .trim_start_matches(['-', '.'])
        .trim_end_matches([' ', '.']);
    if trimmed.is_empty() {
        return "CharkleVideo".to_string();
    }
    let truncated: String = trimmed
        .chars()
        .take(72)
        .collect::<String>()
        .trim_end_matches([' ', '.'])
        .to_string();
    if truncated.is_empty() {
        return "CharkleVideo".to_string();
    }
    let upper = truncated.to_ascii_uppercase();
    let stem_upper = upper.split('.').next().unwrap_or(&upper);
    let is_win_reserved = matches!(
        stem_upper,
        "CON"
            | "PRN"
            | "AUX"
            | "NUL"
            | "COM1"
            | "COM2"
            | "COM3"
            | "COM4"
            | "COM5"
            | "COM6"
            | "COM7"
            | "COM8"
            | "COM9"
            | "LPT1"
            | "LPT2"
            | "LPT3"
            | "LPT4"
            | "LPT5"
            | "LPT6"
            | "LPT7"
            | "LPT8"
            | "LPT9"
    );
    if is_win_reserved {
        format!("video_{truncated}")
    } else {
        truncated
    }
}

/// Extracts and parses a balanced JSON object assigned after `<marker> = {...}` inside an HTML
/// script tag (used by both Bilibili `window.__INITIAL_STATE__` and YouTube `ytInitialPlayerResponse`).
fn extract_assigned_json_object(html: &str, marker: &str) -> Option<Value> {
    let pos = html.find(marker)?;
    let after = &html[pos + marker.len()..];
    let eq_pos = after.find('=')?;
    let rest = after[eq_pos + 1..].trim_start();
    if !rest.starts_with('{') {
        return None;
    }

    let mut depth = 0usize;
    let mut in_string = false;
    let mut escape = false;
    let mut end_idx = None;
    for (idx, ch) in rest.char_indices() {
        if in_string {
            if escape {
                escape = false;
            } else if ch == '\\' {
                escape = true;
            } else if ch == '"' {
                in_string = false;
            }
            continue;
        }
        match ch {
            '"' => in_string = true,
            '{' => depth += 1,
            '}' => {
                depth = depth.saturating_sub(1);
                if depth == 0 {
                    end_idx = Some(idx + ch.len_utf8());
                    break;
                }
            }
            _ => {}
        }
        if idx > 1_500_000 {
            return None;
        }
    }
    let slice = &rest[..end_idx?];
    serde_json::from_str::<Value>(slice).ok()
}

/// Extracts and parses the balanced JSON object assigned to `window.__INITIAL_STATE__ = {...}`
/// in a Bilibili desktop watch page HTML document.
fn extract_bilibili_initial_state_json(html: &str) -> Option<Value> {
    extract_assigned_json_object(html, "window.__INITIAL_STATE__")
}

#[cfg(test)]
mod security_regression_tests {
    use super::*;

    #[test]
    fn sanitized_file_name_blocks_windows_reserved_names_and_leading_dashes() {
        assert_eq!(sanitized_file_name("CON"), "video_CON");
        assert_eq!(sanitized_file_name("nul.mp4"), "video_nul.mp4");
        assert_eq!(sanitized_file_name("-dangerous"), "dangerous");
        assert_eq!(sanitized_file_name("...   "), "CharkleVideo");
        assert_eq!(sanitized_file_name("normal_clip"), "normal_clip");
    }

    #[test]
    fn stream_content_type_allowlist_rejects_html_and_normalizes_webm_mov() {
        assert!(is_allowed_video_stream_content_type(Some("video/mp4")));
        assert!(is_allowed_video_stream_content_type(Some(
            "application/octet-stream"
        )));
        assert!(is_allowed_video_stream_content_type(Some(
            "application/vnd.apple.mpegurl"
        )));
        assert!(!is_allowed_video_stream_content_type(Some(
            "text/html; charset=utf-8"
        )));
        assert!(!is_allowed_video_stream_content_type(Some(
            "application/json"
        )));
        assert!(!is_allowed_video_stream_content_type(Some("image/png")));

        let webm_url = Url::parse("https://cdn.example.com/v.webm?x=1").unwrap();
        let mov_url = Url::parse("https://cdn.example.com/v.mov").unwrap();
        assert_eq!(
            normalize_video_stream_content_type(None, &webm_url, &[]),
            "video/webm"
        );
        assert_eq!(
            normalize_video_stream_content_type(None, &mov_url, &[]),
            "video/quicktime"
        );
    }

    #[test]
    fn yt_dlp_format_validators_and_bvid_guards_block_injection() {
        assert!(is_safe_yt_dlp_format_id("137"));
        assert!(is_safe_yt_dlp_format_id("hls-1080p_1"));
        assert!(!is_safe_yt_dlp_format_id("-bad"));
        assert!(!is_safe_yt_dlp_format_id("137;rm -rf /"));
        assert!(!is_safe_yt_dlp_format_id("--exec cmd"));

        assert!(is_safe_yt_dlp_format_selector(
            "bestvideo[height<=1080][ext=mp4]+bestaudio[ext=m4a]/best"
        ));
        assert!(!is_safe_yt_dlp_format_selector("-o /tmp/evil"));
        assert!(!is_safe_yt_dlp_format_selector("best;echo hi"));

        assert!(is_valid_bilibili_video_id("BV1GJ411x7h7"));
        assert!(is_valid_bilibili_video_id("av170001"));
        assert!(!is_valid_bilibili_video_id("BV1GJ411x7h7&evil=1"));
        assert!(!is_valid_bilibili_video_id("../etc/passwd"));
    }

    #[test]
    fn run_command_bounded_keeps_pipe_buffers_out_of_future() {
        let command = tokio::process::Command::new("unused");
        let future = run_command_bounded(command, Duration::from_secs(1), 8192, 8192);
        let bytes = std::mem::size_of_val(&future);
        assert!(
            bytes < 8192,
            "video subprocess future occupies {bytes} bytes"
        );
    }

    #[cfg(unix)]
    #[tokio::test]
    async fn run_command_bounded_drains_large_output_without_pipe_deadlock() {
        let mut cmd = tokio::process::Command::new("sh");
        // Emit 192 KiB of stdout (>64 KiB OS pipe buffer) and exit 0.
        cmd.args([
            "-c",
            "dd if=/dev/zero bs=1024 count=192 2>/dev/null | tr '\\0' 'A'",
        ]);
        let out = run_command_bounded(cmd, Duration::from_secs(5), 16 * 1024, 4 * 1024)
            .await
            .expect("must not deadlock or time out");
        assert!(out.status.success());
        // Output is capped at max_stdout_bytes while child completes cleanly.
        assert_eq!(out.stdout.len(), 16 * 1024);
    }

    #[test]
    fn youtube_watch_html_parser_extracts_description_duration_and_chapters() {
        let html = r#"
            <html><head><title>Test</title></head><body>
            <script>
            var ytInitialPlayerResponse = {"videoDetails":{"videoId":"dQw4w9WgXcQ","title":"Sample MV","lengthSeconds":"213","channelId":"UCuAXFkgsw1L7xaCfnd5JJOw","shortDescription":"Official music video with {braces} inside string.\n00:00 Intro\n01:05 Chorus","viewCount":"123456","author":"Sample Artist"},"microformat":{"playerMicroformatRenderer":{"publishDate":"2026-05-01"}}};
            </script>
            </body></html>
        "#;
        let parsed = VideoPlatformResolver::parse_youtube_watch_html_player_response(html)
            .expect("should parse ytInitialPlayerResponse");
        assert_eq!(parsed["videoDetails"]["title"].as_str(), Some("Sample MV"));
        assert_eq!(
            parsed["videoDetails"]["lengthSeconds"].as_str(),
            Some("213")
        );
        let desc = parsed["videoDetails"]["shortDescription"]
            .as_str()
            .unwrap_or("");
        assert!(desc.contains("{braces}"));
        let chapters = VideoPlatformResolver::extract_timestamp_chapters(desc);
        assert_eq!(chapters, vec!["00:00 Intro", "01:05 Chorus"]);
        assert!(
            VideoPlatformResolver::parse_youtube_watch_html_player_response("<html></html>")
                .is_none()
        );
    }

    #[test]
    fn bilibili_dash_parser_extracts_multi_codec_tracks_and_login_vip_locks() {
        let playurl = json!({
            "code": 0,
            "data": {
                "timelength": 185000,
                "accept_quality": [120, 116, 80, 64, 32],
                "accept_description": ["4K 超清", "1080P 60帧", "1080P 高清", "720P 高清", "480P 清晰"],
                "dash": {
                    "duration": 185,
                    "minBufferTime": 1.5,
                    "video": [
                        {
                            "id": 80,
                            "baseUrl": "https://upos-sz-mirrorcos.bilivideo.com/v1080-avc.m4s?sig=1",
                            "backupUrl": [
                                "https://upos-hz-mirrorakam.akamaized.net/v1080-avc-bak.m4s?sig=1",
                                "http://127.0.0.1/evil.m4s"
                            ],
                            "bandwidth": 3200000,
                            "mimeType": "video/mp4",
                            "codecs": "avc1.640032",
                            "width": 1920,
                            "height": 1080,
                            "frameRate": "30.000",
                            "sar": "1:1",
                            "codecid": 7,
                            "SegmentBase": { "Initialization": "0-991", "indexRange": "992-2100" }
                        },
                        {
                            "id": 80,
                            "baseUrl": "https://upos-sz-mirrorcos.bilivideo.com/v1080-hevc.m4s?sig=2",
                            "bandwidth": 2400000,
                            "mimeType": "video/mp4",
                            "codecs": "hev1.1.6.L120.90",
                            "width": 1920,
                            "height": 1080,
                            "frameRate": "30.000",
                            "codecid": 12,
                            "SegmentBase": { "Initialization": "0-1010", "indexRange": "1011-2200" }
                        },
                        {
                            "id": 64,
                            "baseUrl": "https://upos-sz-mirrorcos.bilivideo.com/v720-avc.m4s?sig=3",
                            "bandwidth": 1400000,
                            "mimeType": "video/mp4",
                            "codecs": "avc1.64001F",
                            "width": 1280,
                            "height": 720,
                            "frameRate": "30.000",
                            "codecid": 7,
                            "SegmentBase": { "Initialization": "0-980", "indexRange": "981-2000" }
                        }
                    ],
                    "audio": [
                        {
                            "id": 30280,
                            "baseUrl": "https://upos-sz-mirrorcos.bilivideo.com/a192.m4s?sig=a1",
                            "bandwidth": 192000,
                            "mimeType": "audio/mp4",
                            "codecs": "mp4a.40.2",
                            "SegmentBase": { "Initialization": "0-900", "indexRange": "901-1800" }
                        },
                        {
                            "id": 30251,
                            "baseUrl": "https://upos-sz-mirrorcos.bilivideo.com/aflac.m4s?sig=a2",
                            "bandwidth": 900000,
                            "mimeType": "audio/mp4",
                            "codecs": "fLaC",
                            "SegmentBase": { "Initialization": "0-900", "indexRange": "901-1800" }
                        }
                    ]
                }
            }
        });

        let mut headers = BTreeMap::new();
        headers.insert(
            "Referer".to_string(),
            "https://www.bilibili.com/video/BV1GJ411x7h7".to_string(),
        );

        // Signed-in regular member (non-VIP): 1080P & 720P unlocked with both AVC+HEVC preserved;
        // 4K and 1080P60 surfaced as VIP-locked qualities; private backup URL and FLAC audio filtered.
        let (manifest, locked) = parse_bilibili_dash_playback(&playurl, &headers, true, false);
        let manifest = manifest.expect("DASH manifest should parse");
        assert_eq!(manifest.duration_ms, 185_000);
        assert_eq!(manifest.video_tracks.len(), 3);
        assert_eq!(manifest.video_tracks[0].bilibili_qn, Some(80));
        assert_eq!(
            manifest.video_tracks[0].codec_label.as_deref(),
            Some("H.264")
        );
        assert_eq!(manifest.video_tracks[0].backup_urls.len(), 1);
        assert!(manifest.video_tracks[0].backup_urls[0].contains("akamaized.net"));
        assert_eq!(manifest.audio_tracks.len(), 1);
        assert_eq!(manifest.audio_tracks[0].codecs, "mp4a.40.2");

        assert_eq!(locked.len(), 2);
        assert_eq!(locked[0].bilibili_qn, Some(120));
        assert!(locked[0].requires_vip);
        assert!(!locked[0].requires_login);
        assert_eq!(locked[1].bilibili_qn, Some(116));
        assert!(locked[1].requires_vip);
        assert_eq!(locked[1].fps, Some(60));
    }

    #[test]
    fn youtube_innertube_dash_and_yt_dlp_stream_parsers_extract_adaptive_and_hls() {
        let innertube = json!({
            "videoDetails": { "lengthSeconds": "240" },
            "streamingData": {
                "adaptiveFormats": [
                    {
                        "itag": 313,
                        "url": "https://rr1---sn-demo.googlevideo.com/videoplayback?itag=313",
                        "mimeType": "video/webm; codecs=\"vp09.00.51.08.01.01.01.01.00\"",
                        "bitrate": 12000000,
                        "width": 3840,
                        "height": 2160,
                        "fps": 30,
                        "initRange": { "start": "0", "end": "219" },
                        "indexRange": { "start": "220", "end": "1480" }
                    },
                    {
                        "itag": 137,
                        "url": "https://rr1---sn-demo.googlevideo.com/videoplayback?itag=137",
                        "mimeType": "video/mp4; codecs=\"avc1.640028\"",
                        "bitrate": 4500000,
                        "width": 1920,
                        "height": 1080,
                        "fps": 30,
                        "initRange": { "start": "0", "end": "740" },
                        "indexRange": { "start": "741", "end": "1950" }
                    },
                    {
                        "itag": 140,
                        "url": "https://rr1---sn-demo.googlevideo.com/videoplayback?itag=140",
                        "mimeType": "audio/mp4; codecs=\"mp4a.40.2\"",
                        "bitrate": 130000,
                        "initRange": { "start": "0", "end": "631" },
                        "indexRange": { "start": "632", "end": "1520" }
                    }
                ]
            }
        });
        let headers = BTreeMap::new();
        let dash = parse_youtube_innertube_dash_manifest(&innertube, &headers)
            .expect("YouTube DASH manifest should parse");
        assert_eq!(dash.duration_ms, 240_000);
        assert_eq!(dash.video_tracks.len(), 2);
        assert_eq!(dash.video_tracks[0].height, 2160);
        assert_eq!(dash.video_tracks[0].codec_label.as_deref(), Some("VP9"));
        assert_eq!(dash.video_tracks[1].height, 1080);
        assert_eq!(dash.video_tracks[1].codec_label.as_deref(), Some("H.264"));
        assert_eq!(dash.audio_tracks.len(), 1);

        let ytdlp_json = json!({
            "formats": [
                {
                    "url": "https://cdn.example.com/v720.mp4",
                    "ext": "mp4",
                    "protocol": "https",
                    "vcodec": "avc1.64001F",
                    "acodec": "mp4a.40.2",
                    "width": 1280,
                    "height": 720,
                    "fps": 30.0,
                    "tbr": 1800.0
                },
                {
                    "url": "https://cdn.example.com/v1080.mp4",
                    "ext": "mp4",
                    "protocol": "https",
                    "vcodec": "avc1.640028",
                    "acodec": "mp4a.40.2",
                    "width": 1920,
                    "height": 1080,
                    "fps": 60.0,
                    "tbr": 4200.0
                },
                {
                    "url": "https://cdn.example.com/hls/v1080.m3u8",
                    "manifest_url": "https://cdn.example.com/hls/master.m3u8",
                    "ext": "mp4",
                    "protocol": "m3u8_native",
                    "vcodec": "avc1.640028",
                    "acodec": "mp4a.40.2",
                    "width": 1920,
                    "height": 1080
                }
            ]
        });
        let streams = parse_yt_dlp_playback_streams(&ytdlp_json, Some("https://www.douyin.com/"));
        assert_eq!(streams.len(), 3);
        assert_eq!(streams[0].height, Some(1080));
        assert_eq!(streams[0].fps, Some(60));
        assert!(!streams[0].is_hls);
        assert_eq!(streams[1].height, Some(720));
        assert!(streams[2].is_hls);
        assert!(streams[2].url.contains("master.m3u8"));
    }

    #[test]
    fn hls_playlist_rewriter_resolves_relative_uris_attributes_and_blocks_ssrf() {
        let base =
            Url::parse("https://manifest.googlevideo.com/api/manifest/hls_variant/index.m3u8")
                .unwrap();
        let playlist = "\
#EXTM3U
#EXT-X-VERSION:7
#EXT-X-MAP:URI=\"init/header.mp4\"
#EXT-X-MEDIA:TYPE=AUDIO,GROUP-ID=\"a1\",NAME=\"Main\",URI=\"audio/index.m3u8\"
#EXT-X-KEY:METHOD=AES-128,URI=\"http://127.0.0.1:8080/key\"
#EXTINF:4.0,
segments/seg001.m4s?token=abc
#EXTINF:4.0,
http://169.254.169.254/latest/meta-data/
#EXTINF:4.0,
https://rr1---sn-demo.googlevideo.com/seg002.m4s
#EXT-X-ENDLIST";

        let rewritten = rewrite_hls_playlist_for_proxy(
            playlist,
            &base,
            Some("https://www.youtube.com/"),
            Some("ios-youtube"),
        );

        assert!(rewritten.contains(
            "URI=\"http://charkle-media.localhost/proxy-video-stream?url=https%3A%2F%2Fmanifest.googlevideo.com%2Fapi%2Fmanifest%2Fhls_variant%2Finit%2Fheader.mp4"
        ));
        assert!(rewritten.contains("ua=ios-youtube"));
        assert!(rewritten.contains(
            "http://charkle-media.localhost/proxy-video-stream?url=https%3A%2F%2Fmanifest.googlevideo.com%2Fapi%2Fmanifest%2Fhls_variant%2Fsegments%2Fseg001.m4s%3Ftoken%3Dabc"
        ));
        assert!(rewritten.contains(
            "http://charkle-media.localhost/proxy-video-stream?url=https%3A%2F%2Frr1---sn-demo.googlevideo.com%2Fseg002.m4s"
        ));
        // SSRF / non-HTTPS targets must be completely stripped
        assert!(!rewritten.contains("127.0.0.1"));
        assert!(!rewritten.contains("169.254.169.254"));
    }

    #[test]
    fn compute_bounded_upstream_range_preserves_2mb_open_and_16mb_closed_dash_segments() {
        assert_eq!(
            compute_bounded_upstream_range(Some("bytes=0-")).as_deref(),
            Some("bytes=0-2097151")
        );
        // 6 MiB closed 4K DASH segment passes through untruncated
        assert_eq!(
            compute_bounded_upstream_range(Some("bytes=0-6291455")).as_deref(),
            Some("bytes=0-6291455")
        );
        // Oversized range is clamped to 16 MiB body cap
        assert_eq!(
            compute_bounded_upstream_range(Some("bytes=100-999999999")).as_deref(),
            Some("bytes=100-16777315")
        );
    }

    #[test]
    fn vimeo_dailymotion_and_cdn_dimension_parsers_extract_multi_quality_streams() {
        let vimeo_url = Url::parse("https://vimeo.com/123456789").unwrap();
        let vimeo_cfg = json!({
            "video": { "duration": 95.0 },
            "request": {
                "files": {
                    "progressive": [
                        { "url": "https://vod.vimeocdn.com/360.mp4", "width": 640, "height": 360, "fps": 30 },
                        { "url": "https://vod.vimeocdn.com/1080.mp4", "width": 1920, "height": 1080, "fps": 60 },
                        { "url": "http://127.0.0.1/evil.mp4", "width": 1920, "height": 1080 }
                    ],
                    "hls": {
                        "default_cdn": "fastly",
                        "cdns": {
                            "fastly": { "url": "https://skyfire.vimeocdn.com/master.m3u8" }
                        }
                    }
                }
            }
        });
        let vimeo_streams = parse_vimeo_player_config_streams(&vimeo_cfg, &vimeo_url);
        assert_eq!(vimeo_streams.len(), 3);
        assert_eq!(vimeo_streams[0].height, Some(1080));
        assert_eq!(vimeo_streams[0].fps, Some(60));
        assert!(!vimeo_streams[0].is_hls);
        assert_eq!(vimeo_streams[1].height, Some(360));
        assert!(vimeo_streams[2].is_hls);
        assert!(vimeo_streams[2].url.contains("master.m3u8"));

        let dm_url = Url::parse("https://www.dailymotion.com/video/x8abcde").unwrap();
        let dm_meta = json!({
            "duration": 180,
            "qualities": {
                "auto": [
                    { "type": "application/x-mpegURL", "url": "https://www.dailymotion.com/cdn/manifest/video/x8abcde.m3u8" }
                ],
                "720": [
                    { "type": "video/mp4", "url": "https://vod.dmcdn.net/x8abcde_720.mp4" }
                ]
            }
        });
        let dm_streams = parse_dailymotion_metadata_streams(&dm_meta, &dm_url);
        assert_eq!(dm_streams.len(), 2);
        assert!(dm_streams[0].is_hls);
        assert_eq!(dm_streams[1].height, Some(720));

        let x_url =
            Url::parse("https://video.twimg.com/ext_tw_video/12345/pu/vid/avc1/1280x720/clip.mp4")
                .unwrap();
        assert_eq!(infer_stream_dimensions_from_url(&x_url), Some((1280, 720)));
    }

    #[test]
    fn parse_bilibili_progressive_response_and_dash_manifest_populate_video_technical_metadata() {
        let mut headers = BTreeMap::new();
        headers.insert(
            "Referer".to_string(),
            "https://www.bilibili.com/video/BV1xx411c7mD".to_string(),
        );
        let prog_json = json!({
            "code": 0,
            "data": {
                "quality": 64,
                "format": "mp4720",
                "timelength": 236000,
                "video_codecid": 7,
                "accept_quality": [80, 64, 32],
                "accept_description": ["高清 1080P", "高清 720P", "清晰 480P"],
                "durl": [
                    {
                        "length": 236000,
                        "size": 44250000,
                        "url": "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/demo.mp4",
                        "backup_url": ["https://upos-sz-mirrorhw.bilivideo.com/upgcxcode/demo.mp4"]
                    }
                ]
            }
        });

        let streams = parse_bilibili_progressive_response(&prog_json, &headers, true);
        assert_eq!(streams.len(), 2);
        let info = streams[0]
            .stream_info
            .as_ref()
            .expect("progressive stream should carry VideoTechnicalMetadata");
        assert_eq!(info.container_format.as_deref(), Some("MP4"));
        assert_eq!(info.video_codec.as_deref(), Some("H.264"));
        assert_eq!(info.height, Some(720));
        assert_eq!(info.file_size_bytes, Some(44_250_000));
        assert_eq!(info.quality_label.as_deref(), Some("高清 720P"));
        assert!((info.duration_seconds.unwrap() - 236.0).abs() < 0.01);
        assert!(info.overall_bitrate_bps.unwrap() > 1_400_000);

        let dash_json = json!({
            "code": 0,
            "data": {
                "timelength": 236000,
                "accept_quality": [80],
                "accept_description": ["高清 1080P"],
                "dash": {
                    "duration": 236,
                    "minBufferTime": 1.5,
                    "video": [
                        {
                            "id": 80,
                            "baseUrl": "https://upos-sz-mirrorcos.bilivideo.com/v1080.m4s",
                            "bandwidth": 3200000,
                            "mimeType": "video/mp4",
                            "codecs": "avc1.640028",
                            "width": 1920,
                            "height": 1080,
                            "frameRate": "30000/1001",
                            "codecid": 7,
                            "SegmentBase": { "Initialization": "0-999", "indexRange": "1000-2000" }
                        }
                    ],
                    "audio": [
                        {
                            "id": 30280,
                            "baseUrl": "https://upos-sz-mirrorcos.bilivideo.com/a192.m4s",
                            "bandwidth": 192000,
                            "mimeType": "audio/mp4",
                            "codecs": "mp4a.40.2",
                            "SegmentBase": { "Initialization": "0-500", "indexRange": "501-1200" }
                        }
                    ]
                }
            }
        });
        let (manifest, _locked) = parse_bilibili_dash_playback(&dash_json, &headers, true, false);
        let dash_meta = video_metadata_from_dash_manifest(manifest.as_ref().unwrap())
            .expect("dash manifest metadata");
        assert_eq!(dash_meta.container_format.as_deref(), Some("MP4"));
        assert_eq!(dash_meta.width, Some(1920));
        assert_eq!(dash_meta.height, Some(1080));
        assert_eq!(dash_meta.video_codec.as_deref(), Some("H.264"));
        assert_eq!(dash_meta.video_bitrate_bps, Some(3_200_000));
        assert_eq!(dash_meta.audio_codec.as_deref(), Some("AAC"));
        assert_eq!(dash_meta.audio_bitrate_bps, Some(192_000));
        assert_eq!(dash_meta.overall_bitrate_bps, Some(3_392_000));
        assert!((dash_meta.frame_rate.unwrap() - 29.97).abs() < 0.05);
    }

    #[test]
    fn bilibili_cdn_prioritization_prefers_upos_over_pcdn_drops_plaintext_custom_ports_and_infers_origin(
    ) {
        let mut headers = BTreeMap::new();
        headers.insert(
            "Referer".to_string(),
            "https://www.bilibili.com/video/BV1GJ411x7h7".to_string(),
        );

        let dash_json = json!({
            "code": 0,
            "data": {
                "timelength": 120000,
                "dash": {
                    "duration": 120,
                    "minBufferTime": 1.5,
                    "video": [
                        {
                            "id": 80,
                            "baseUrl": "https://xy112x24x188x79xy.mcdn.bilivideo.cn:4483/v1/resource/1080.m4s?os=mcdn",
                            "backupUrl": [
                                "http://edge.v1d.szbdyd.com:4480/v1/resource/1080.m4s?os=pcdn",
                                "https://cn-gdgz-ct-01-12.bilivideo.com/upgcxcode/1080.m4s?os=bcache",
                                "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/1080.m4s?os=upos"
                            ],
                            "bandwidth": 3200000,
                            "mimeType": "video/mp4",
                            "codecs": "avc1.640032",
                            "width": 1920,
                            "height": 1080,
                            "codecid": 7,
                            "SegmentBase": { "Initialization": "0-999", "indexRange": "1000-2000" }
                        },
                        {
                            "id": 32,
                            "baseUrl": "https://xy112x24x188x79xy.mcdn.bilivideo.cn:4483/v1/resource/480.m4s?os=mcdn",
                            "backupUrl": [],
                            "bandwidth": 900000,
                            "mimeType": "video/mp4",
                            "codecs": "avc1.64001f",
                            "width": 852,
                            "height": 480,
                            "codecid": 7,
                            "SegmentBase": { "Initialization": "0-800", "indexRange": "801-1500" }
                        }
                    ],
                    "audio": [
                        {
                            "id": 30280,
                            "baseUrl": "https://xy112x24x188x79xy.mcdn.bilivideo.cn:4483/v1/resource/audio.m4s?os=mcdn",
                            "backupUrl": [
                                "https://upos-hz-mirrorakam.akamaized.net/upgcxcode/audio.m4s?os=upos"
                            ],
                            "bandwidth": 192000,
                            "mimeType": "audio/mp4",
                            "codecs": "mp4a.40.2",
                            "SegmentBase": { "Initialization": "0-500", "indexRange": "501-1200" }
                        }
                    ]
                }
            }
        });

        let (manifest_opt, _locked) =
            parse_bilibili_dash_playback(&dash_json, &headers, true, false);
        let manifest = manifest_opt.expect("DASH manifest should parse");

        // 1080P track: UPOS promoted to primary, bcache second, mcdn kept as last resort,
        // plaintext http://:4480 PCDN dropped instead of brokenly rewritten to https://:4480.
        let v1080 = manifest
            .video_tracks
            .iter()
            .find(|t| t.bilibili_qn == Some(80))
            .expect("1080P track");
        assert!(v1080.base_url.contains("upos-sz-mirrorcos.bilivideo.com"));
        assert_eq!(v1080.backup_urls.len(), 2);
        assert!(v1080.backup_urls[0].contains("cn-gdgz-ct-01-12.bilivideo.com"));
        assert!(v1080.backup_urls[1].contains("mcdn.bilivideo.cn:4483"));
        assert!(!v1080.backup_urls.iter().any(|u| u.contains("szbdyd.com")));

        // PCDN-only 480P track is still preserved as last-resort playable source.
        let v480 = manifest
            .video_tracks
            .iter()
            .find(|t| t.bilibili_qn == Some(32))
            .expect("480P PCDN-only track");
        assert!(v480.base_url.contains("mcdn.bilivideo.cn:4483"));

        // Audio track also promotes UPOS Akamai mirror over MCDN.
        assert!(manifest.audio_tracks[0]
            .base_url
            .contains("upos-hz-mirrorakam.akamaized.net"));
        assert!(manifest.audio_tracks[0].backup_urls[0].contains("mcdn.bilivideo.cn:4483"));

        // Download DASH selector also prioritizes UPOS over MCDN.
        let (dl_video, dl_audio) =
            select_bilibili_dash_pair(&dash_json, Some(80)).expect("dash pair");
        assert_eq!(
            dl_video[0].host_str(),
            Some("upos-sz-mirrorcos.bilivideo.com")
        );
        assert_eq!(
            dl_audio[0].host_str(),
            Some("upos-hz-mirrorakam.akamaized.net")
        );

        // Progressive durl parser also prioritizes UPOS over MCDN and drops plaintext custom ports.
        let prog_json = json!({
            "code": 0,
            "data": {
                "quality": 64,
                "format": "mp4720",
                "timelength": 120000,
                "video_codecid": 7,
                "durl": [
                    {
                        "length": 120000,
                        "size": 24000000,
                        "url": "https://xy112.mcdn.bilivideo.cn:4483/v1/resource/durl.mp4?os=mcdn",
                        "backup_url": [
                            "http://node.szbdyd.com:4480/v1/resource/durl.mp4?os=pcdn",
                            "https://upos-sz-mirrorcos.bilivideo.com/upgcxcode/durl.mp4?os=upos"
                        ]
                    }
                ]
            }
        });
        let prog = parse_bilibili_progressive_response(&prog_json, &headers, true);
        assert_eq!(prog.len(), 2);
        assert!(prog[0].url.contains("upos-sz-mirrorcos.bilivideo.com"));
        assert!(prog[1].url.contains("mcdn.bilivideo.cn:4483"));

        // Origin inference injects Bilibili Origin only for Bilibili CDN/Referer streams.
        let akamai_bili =
            Url::parse("https://upos-hz-mirrorakam.akamaized.net/upgcxcode/1080.m4s").unwrap();
        assert_eq!(
            infer_stream_origin_header(
                &akamai_bili,
                Some("https://www.bilibili.com/video/BV1GJ411x7h7")
            ),
            Some("https://www.bilibili.com")
        );
        let yt_cdn = Url::parse("https://rr1---sn-demo.googlevideo.com/videoplayback").unwrap();
        assert_eq!(
            infer_stream_origin_header(&yt_cdn, Some("https://www.youtube.com/")),
            None
        );
    }
}
