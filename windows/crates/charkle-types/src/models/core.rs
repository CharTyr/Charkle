//! Core library domain models mirroring `Sources/CharkleCore/Contracts/CoreModels.swift`.

use std::collections::{BTreeMap, BTreeSet, HashMap, HashSet};

use chrono::{DateTime, Utc};
use serde::{Deserialize, Deserializer, Serialize, Serializer};
use uuid::Uuid;

use crate::wire::swift_codec::{cocoa_date, cocoa_date_opt, upper_uuid, upper_uuid_opt};

#[derive(Debug, Clone, Copy, PartialEq, Eq, PartialOrd, Ord, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum MediaKind {
    Image,
    AnimatedImage,
    Video,
    WebBookmark,
    Document,
    DesignFile,
    Audio,
    #[serde(rename = "model3D")]
    Model3D,
}

impl MediaKind {
    pub const ALL: [MediaKind; 8] = [
        MediaKind::Image,
        MediaKind::AnimatedImage,
        MediaKind::Video,
        MediaKind::WebBookmark,
        MediaKind::Document,
        MediaKind::DesignFile,
        MediaKind::Audio,
        MediaKind::Model3D,
    ];

    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Image => "image",
            Self::AnimatedImage => "animatedImage",
            Self::Video => "video",
            Self::WebBookmark => "webBookmark",
            Self::Document => "document",
            Self::DesignFile => "designFile",
            Self::Audio => "audio",
            Self::Model3D => "model3D",
        }
    }

    pub fn localized_label(self) -> &'static str {
        match self {
            Self::Image => "图片",
            Self::AnimatedImage => "动图",
            Self::Video => "视频",
            Self::WebBookmark => "网页",
            Self::Document => "文档",
            Self::DesignFile => "设计文件",
            Self::Audio => "音频",
            Self::Model3D => "3D 模型",
        }
    }

    pub fn detect(file_extension: &str, mime_type: Option<&str>) -> Self {
        let lower = file_extension
            .trim()
            .trim_start_matches('.')
            .to_ascii_lowercase();
        match lower.as_str() {
            "gif" | "apng" => Self::AnimatedImage,
            "jpg" | "jpeg" | "png" | "heic" | "heif" | "webp" | "tiff" | "tif" | "bmp" | "avif"
            | "jxl" => Self::Image,
            "mp4" | "mov" | "m4v" | "webm" | "mkv" | "avi" => Self::Video,
            "pdf" | "md" | "markdown" | "txt" | "rtf" | "doc" | "docx" | "docm" | "xls"
            | "xlsx" | "xlsm" | "xlsb" | "ppt" | "pptx" | "pptm" | "pps" | "ppsx" | "wps"
            | "et" | "dps" | "odt" | "ods" | "odp" | "key" | "pages" | "numbers" | "epub"
            | "ofd" | "json" | "yaml" | "yml" | "toml" | "csv" | "tsv" | "log" | "xml" | "ini" => {
                Self::Document
            }
            "svg" | "psd" | "psb" | "sketch" | "fig" | "ai" | "eps" | "xd" | "afdesign"
            | "afphoto" => Self::DesignFile,
            "mp3" | "wav" | "m4a" | "aac" | "flac" | "ogg" | "aiff" | "aif" | "opus" | "caf"
            | "alac" | "wma" | "m4b" | "mid" | "midi" => Self::Audio,
            "usdz" | "usda" | "usdc" | "obj" | "stl" | "scn" | "dae" | "gltf" | "glb" | "fbx"
            | "ply" | "3ds" | "blend" => Self::Model3D,
            "webloc" | "url" => Self::WebBookmark,
            _ => {
                if let Some(mime) = mime_type.map(|m| m.to_ascii_lowercase()) {
                    if mime.starts_with("image/gif") {
                        return Self::AnimatedImage;
                    }
                    if mime.starts_with("image/svg") {
                        return Self::DesignFile;
                    }
                    if mime.starts_with("image/") {
                        return Self::Image;
                    }
                    if mime.starts_with("video/") {
                        return Self::Video;
                    }
                    if mime.starts_with("audio/") {
                        return Self::Audio;
                    }
                    if mime.starts_with("model/") {
                        return Self::Model3D;
                    }
                    if mime == "application/pdf" || mime.starts_with("text/") {
                        return Self::Document;
                    }
                }
                Self::Document
            }
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum SocialPlatform {
    X,
    Threads,
    Bluesky,
    Xiaohongshu,
    Pixiv,
    Instagram,
    Youtube,
    Bilibili,
    Douyin,
    /// Lossless forward-compatibility bucket preserving unrecognized future wire strings
    /// across `/.charkle/` sync shards without failing or rolling back SQLite transactions.
    Unknown(String),
}

impl Serialize for SocialPlatform {
    fn serialize<S: Serializer>(&self, serializer: S) -> Result<S::Ok, S::Error> {
        serializer.serialize_str(self.raw_value())
    }
}

impl<'de> Deserialize<'de> for SocialPlatform {
    fn deserialize<D: Deserializer<'de>>(deserializer: D) -> Result<Self, D::Error> {
        let raw = String::deserialize(deserializer)?;
        let trimmed = raw.trim();
        Ok(match trimmed.to_ascii_lowercase().as_str() {
            "x" => Self::X,
            "threads" => Self::Threads,
            "bluesky" => Self::Bluesky,
            "xiaohongshu" => Self::Xiaohongshu,
            "pixiv" => Self::Pixiv,
            "instagram" => Self::Instagram,
            "youtube" => Self::Youtube,
            "bilibili" => Self::Bilibili,
            "douyin" => Self::Douyin,
            _ => Self::Unknown(raw),
        })
    }
}

impl SocialPlatform {
    /// Platforms rendered with the dedicated 16:9 horizontal video-bookmark card and native
    /// YouTube/Bilibili resolver pipeline (`YouTube` & `Bilibili`).
    pub fn is_video_platform(&self) -> bool {
        matches!(self, Self::Youtube | Self::Bilibili)
    }

    /// Platforms whose bookmark cards default to zero-download streaming (storing only cover
    /// artwork + `.md` archive + `SocialPostMetadata` at ingest, never eagerly downloading MP4s).
    /// Decoupled from `is_video_platform()` so vertical/hybrid platforms like Douyin keep
    /// `900×1440` cards and multi-image photo-note support.
    pub fn prefers_zero_download_video_bookmark(&self) -> bool {
        matches!(self, Self::Youtube | Self::Bilibili | Self::Douyin)
    }

    pub fn raw_value(&self) -> &str {
        match self {
            Self::X => "x",
            Self::Threads => "threads",
            Self::Bluesky => "bluesky",
            Self::Xiaohongshu => "xiaohongshu",
            Self::Pixiv => "pixiv",
            Self::Instagram => "instagram",
            Self::Youtube => "youtube",
            Self::Bilibili => "bilibili",
            Self::Douyin => "douyin",
            Self::Unknown(raw) => raw.as_str(),
        }
    }

    pub fn from_raw(raw: &str) -> Option<Self> {
        match raw.trim().to_ascii_lowercase().as_str() {
            "x" | "twitter" => Some(Self::X),
            "threads" => Some(Self::Threads),
            "bluesky" | "bsky" => Some(Self::Bluesky),
            "xiaohongshu" | "xhs" | "rednote" => Some(Self::Xiaohongshu),
            "pixiv" => Some(Self::Pixiv),
            "instagram" | "ig" => Some(Self::Instagram),
            "youtube" | "yt" | "youtu.be" => Some(Self::Youtube),
            "bilibili" | "bili" | "b23" => Some(Self::Bilibili),
            "douyin" | "iesdouyin" | "dy" => Some(Self::Douyin),
            _ => None,
        }
    }

    pub fn display_name(&self) -> &str {
        match self {
            Self::X => "X",
            Self::Threads => "Threads",
            Self::Bluesky => "Bluesky",
            Self::Xiaohongshu => "小红书",
            Self::Pixiv => "Pixiv",
            Self::Instagram => "Instagram",
            Self::Youtube => "YouTube",
            Self::Bilibili => "B站",
            Self::Douyin => "抖音",
            Self::Unknown(raw) => {
                let trimmed = raw.trim();
                if trimmed.is_empty() {
                    "社交动态"
                } else {
                    trimmed
                }
            }
        }
    }

    pub fn post_noun(&self) -> &'static str {
        match self {
            Self::X => "推文",
            Self::Xiaohongshu => "笔记",
            Self::Pixiv | Self::Douyin => "作品",
            Self::Youtube | Self::Bilibili => "视频",
            Self::Threads | Self::Bluesky | Self::Instagram => "贴文",
            Self::Unknown(_) => "动态",
        }
    }

    pub fn post_type_label(&self) -> &'static str {
        match self {
            Self::X => "X 推文",
            Self::Threads => "Threads 贴文",
            Self::Bluesky => "Bluesky 贴文",
            Self::Xiaohongshu => "小红书 笔记",
            Self::Pixiv => "Pixiv 作品",
            Self::Instagram => "Instagram 贴文",
            Self::Youtube => "YouTube 视频",
            Self::Bilibili => "B站 视频",
            Self::Douyin => "抖音 作品",
            Self::Unknown(_) => "社交动态",
        }
    }

    pub fn open_action_label(&self) -> &'static str {
        match self {
            Self::X => "在 X 打开",
            Self::Threads => "在 Threads 打开",
            Self::Bluesky => "在 Bluesky 打开",
            Self::Xiaohongshu => "在小红书打开",
            Self::Pixiv => "在 Pixiv 打开",
            Self::Instagram => "在 Instagram 打开",
            Self::Youtube => "在 YouTube 打开",
            Self::Bilibili => "在 B 站打开",
            Self::Douyin => "在抖音打开",
            Self::Unknown(_) => "在浏览器打开",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct GitHubRepoMetadata {
    pub owner: String,
    pub repo: String,
    pub full_name: String,
    #[serde(
        rename = "ownerAvatarURL",
        alias = "ownerAvatarUrl",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub owner_avatar_url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub description: Option<String>,
    #[serde(default)]
    pub stars: i64,
    #[serde(default)]
    pub forks: i64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub watchers: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub language: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub license_name: Option<String>,
    #[serde(default)]
    pub topics: Vec<String>,
    #[serde(default = "default_branch_main")]
    pub default_branch: String,
    #[serde(
        rename = "homepageURL",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub homepage_url: Option<String>,
    #[serde(
        rename = "openGraphImageURL",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub open_graph_image_url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub readme_markdown: Option<String>,
    #[serde(with = "cocoa_date")]
    pub fetched_at: DateTime<Utc>,
}

fn default_branch_main() -> String {
    "main".to_string()
}

impl GitHubRepoMetadata {
    pub fn new(owner: impl Into<String>, repo: impl Into<String>) -> Self {
        let owner = owner.into();
        let repo = repo.into();
        let full_name = format!("{owner}/{repo}");
        let og = format!("https://opengraph.githubassets.com/1/{owner}/{repo}");
        Self {
            owner,
            repo,
            full_name,
            owner_avatar_url: None,
            description: None,
            stars: 0,
            forks: 0,
            watchers: None,
            language: None,
            license_name: None,
            topics: Vec::new(),
            default_branch: "main".to_string(),
            homepage_url: None,
            open_graph_image_url: Some(og),
            readme_markdown: None,
            fetched_at: Utc::now(),
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SocialMediaAttachmentKind {
    Photo,
    Video,
    Gif,
}

impl SocialMediaAttachmentKind {
    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Photo => "photo",
            Self::Video => "video",
            Self::Gif => "gif",
        }
    }

    pub fn localized_label(self) -> &'static str {
        match self {
            Self::Photo => "图片",
            Self::Video => "视频",
            Self::Gif => "动图",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SocialMediaAttachment {
    pub id: String,
    pub kind: SocialMediaAttachmentKind,
    pub url: String,
    #[serde(
        rename = "thumbnailURL",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub thumbnail_url: Option<String>,
}

impl SocialMediaAttachment {
    pub fn new(
        kind: SocialMediaAttachmentKind,
        url: impl Into<String>,
        thumbnail_url: Option<String>,
    ) -> Self {
        let url = url.into();
        Self {
            id: format!("{}:{url}", kind.raw_value()),
            kind,
            url,
            thumbnail_url,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SocialPostMetadata {
    pub platform: SocialPlatform,
    pub author_name: String,
    pub author_handle: String,
    #[serde(
        rename = "authorAvatarURL",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub author_avatar_url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub published_at_text: Option<String>,
    pub body_text: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub quoted_author: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub quoted_text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub article_title: Option<String>,
    #[serde(rename = "mediaURLs", default)]
    pub media_urls: Vec<String>,
    #[serde(rename = "mediaThumbnailURLs", default)]
    pub media_thumbnail_urls: Vec<String>,
    #[serde(default)]
    pub attachments: Vec<SocialMediaAttachment>,
    #[serde(default)]
    pub has_video: bool,
    #[serde(rename = "videoURL", default, skip_serializing_if = "Option::is_none")]
    pub video_url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub reply_count: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub repost_count: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub like_count: Option<i64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub view_count: Option<i64>,
    #[serde(rename = "originalURL")]
    pub original_url: String,
    #[serde(default)]
    pub media_fetch_failed: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video_duration_seconds: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video_summary: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub video_outline: Vec<String>,
    #[serde(rename = "videoID", default, skip_serializing_if = "Option::is_none")]
    pub video_id: Option<String>,
    #[serde(rename = "videoCID", default, skip_serializing_if = "Option::is_none")]
    pub video_cid: Option<i64>,
}

fn is_douyin_internal_id(candidate: &str) -> bool {
    let trimmed = candidate.trim();
    if trimmed.is_empty() {
        return false;
    }
    if trimmed.starts_with("MS4wLjAB") {
        return true;
    }
    if trimmed.len() >= 12 && trimmed.bytes().all(|b| b.is_ascii_digit()) {
        return true;
    }
    trimmed.len() >= 32
        && trimmed
            .bytes()
            .all(|b| b.is_ascii_alphanumeric() || b == b'_' || b == b'-')
}

impl SocialPostMetadata {
    pub fn has_video_summary_content(&self) -> bool {
        self.video_summary
            .as_deref()
            .is_some_and(|s| !s.trim().is_empty())
            || !self.video_outline.is_empty()
    }

    pub fn formatted_video_duration(&self) -> Option<String> {
        let secs = self.video_duration_seconds.filter(|&d| d > 0.0)?;
        let total = secs.round() as i64;
        let h = total / 3600;
        let m = (total % 3600) / 60;
        let s = total % 60;
        if h > 0 {
            Some(format!("{h}:{m:02}:{s:02}"))
        } else {
            Some(format!("{m:02}:{s:02}"))
        }
    }

    /// Displayable handle subtitle (omits internal Xiaohongshu 24-hex IDs, Douyin `sec_uid` /
    /// long numeric IDs, and redundant video IDs).
    pub fn display_handle_line(&self) -> Option<String> {
        let trimmed = self.author_handle.trim();
        if trimmed.is_empty() {
            return None;
        }
        if self.platform == SocialPlatform::Xiaohongshu {
            let is_internal_hex =
                trimmed.len() == 24 && trimmed.bytes().all(|b| b.is_ascii_hexdigit());
            if is_internal_hex
                || trimmed.eq_ignore_ascii_case("xiaohongshu")
                || trimmed == self.author_name.trim()
            {
                return None;
            }
            return Some(format!("小红书号 {trimmed}"));
        }
        if self.platform == SocialPlatform::Douyin {
            if is_douyin_internal_id(trimmed)
                || trimmed.eq_ignore_ascii_case("douyin")
                || trimmed == self.author_name.trim()
            {
                return None;
            }
            return Some(format!("抖音号 {trimmed}"));
        }
        if self.platform == SocialPlatform::Bilibili {
            if trimmed.eq_ignore_ascii_case("bilibili") || trimmed == self.author_name.trim() {
                return None;
            }
            return Some(trimmed.to_string());
        }
        if self.platform == SocialPlatform::Youtube {
            if trimmed.starts_with("UC") && trimmed.len() >= 20 {
                return None;
            }
            if trimmed == self.author_name.trim() {
                return None;
            }
            return Some(trimmed.to_string());
        }
        Some(format!("@{trimmed}"))
    }

    /// Clean display author name that never leaks internal Xiaohongshu 24-hex or Douyin `sec_uid` IDs.
    pub fn display_author_name(&self) -> String {
        let name = self.author_name.trim();
        let is_internal_hex = name.len() == 24 && name.bytes().all(|b| b.is_ascii_hexdigit());
        let is_douyin_opaque =
            self.platform == SocialPlatform::Douyin && is_douyin_internal_id(name);
        if !name.is_empty() && !is_internal_hex && !is_douyin_opaque {
            return name.to_string();
        }
        if self.platform == SocialPlatform::Xiaohongshu {
            "小红书用户".to_string()
        } else if self.platform == SocialPlatform::Douyin {
            "抖音用户".to_string()
        } else {
            let handle = self.author_handle.trim();
            if handle.is_empty() {
                self.platform.display_name().to_string()
            } else {
                handle.to_string()
            }
        }
    }

    /// Unified typed attachment list across both newly saved posts and legacy saved social posts.
    pub fn effective_attachments(&self) -> Vec<SocialMediaAttachment> {
        if !self.attachments.is_empty() {
            return self.attachments.clone();
        }
        let mut items = Vec::new();
        let mut seen = HashSet::new();
        if let Some(ref v_url) = self.video_url {
            if !v_url.is_empty() && seen.insert(v_url.clone()) {
                items.push(SocialMediaAttachment::new(
                    SocialMediaAttachmentKind::Video,
                    v_url.clone(),
                    self.media_thumbnail_urls.first().cloned(),
                ));
            }
        }
        for (idx, url_str) in self.media_urls.iter().enumerate() {
            if !seen.insert(url_str.clone()) {
                continue;
            }
            let lower = url_str.to_ascii_lowercase();
            let is_vid = lower.contains(".mp4")
                || lower.contains(".m3u8")
                || lower.contains("/ext_tw_video/")
                || lower.contains("/amplify_video/")
                || lower.contains("video.twimg.com")
                || lower.contains("douyinvod.com")
                || lower.contains("/aweme/v1/play");
            let thumb = self.media_thumbnail_urls.get(idx).cloned();
            items.push(SocialMediaAttachment::new(
                if is_vid {
                    SocialMediaAttachmentKind::Video
                } else {
                    SocialMediaAttachmentKind::Photo
                },
                url_str.clone(),
                thumb,
            ));
        }
        items
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct PhotoExifMetadata {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub camera_make: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub camera_model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub lens_model: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub captured_at: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub exposure_time: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub f_number: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub iso: Option<i32>,
    #[serde(
        rename = "focalLengthMM",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub focal_length_mm: Option<f64>,
    #[serde(
        rename = "focalLength35mm",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub focal_length_35mm: Option<i32>,
    #[serde(
        rename = "exposureBiasEV",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub exposure_bias_ev: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub metering_mode: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub flash_fired: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub white_balance: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color_profile: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bit_depth: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub dpi_width: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub software: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub artist: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub copyright: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub latitude: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub longitude: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub altitude_meters: Option<f64>,
}

impl PhotoExifMetadata {
    pub fn camera_display_name(&self) -> Option<String> {
        let make = self.camera_make.as_deref().unwrap_or("").trim();
        let model = self.camera_model.as_deref().unwrap_or("").trim();
        if make.is_empty() && model.is_empty() {
            return None;
        }
        if model.is_empty() {
            return Some(make.to_string());
        }
        if make.is_empty() {
            return Some(model.to_string());
        }
        if model.to_lowercase().starts_with(&make.to_lowercase()) {
            return Some(model.to_string());
        }
        Some(format!("{make} {model}"))
    }

    pub fn formatted_aperture(&self) -> Option<String> {
        let f = self.f_number.filter(|&v| v > 0.0)?;
        let rounded = (f * 10.0).round() / 10.0;
        if (rounded - rounded.round()).abs() < 0.01 {
            Some(format!("f/{}", rounded.round() as i64))
        } else {
            Some(format!("f/{rounded:.1}"))
        }
    }

    pub fn formatted_focal_length(&self) -> Option<String> {
        let fl = self.focal_length_mm.filter(|&v| v > 0.0)?;
        let base = if (fl - fl.round()).abs() < 0.05 {
            format!("{}mm", fl.round() as i64)
        } else {
            format!("{fl:.1}mm")
        };
        if let Some(eq) = self.focal_length_35mm.filter(|&v| v > 0) {
            if (eq as f64 - fl).abs() >= 1.5 {
                return Some(format!("{base}（等效 {eq}mm）"));
            }
        }
        Some(base)
    }

    pub fn exposure_summary(&self) -> Option<String> {
        let mut parts = Vec::new();
        if let Some(fl) = self.focal_length_mm.filter(|&v| v > 0.0) {
            if (fl - fl.round()).abs() < 0.05 {
                parts.push(format!("{}mm", fl.round() as i64));
            } else {
                parts.push(format!("{fl:.1}mm"));
            }
        }
        if let Some(ap) = self.formatted_aperture() {
            parts.push(ap);
        }
        if let Some(ref exp) = self.exposure_time {
            if !exp.is_empty() {
                parts.push(exp.clone());
            }
        }
        if let Some(iso) = self.iso.filter(|&v| v > 0) {
            parts.push(format!("ISO {iso}"));
        }
        if parts.is_empty() {
            None
        } else {
            Some(parts.join(" · "))
        }
    }

    pub fn has_meaningful_camera_exif(&self) -> bool {
        self.camera_display_name().is_some()
            || self.lens_model.is_some()
            || self.captured_at.is_some()
            || self.exposure_time.is_some()
            || self.f_number.is_some()
            || self.iso.is_some()
            || self.focal_length_mm.is_some()
            || self.latitude.is_some()
            || self.software.is_some()
            || self.artist.is_some()
            || self.copyright.is_some()
    }

    pub fn is_empty(&self) -> bool {
        !self.has_meaningful_camera_exif()
            && self.color_profile.is_none()
            && self.bit_depth.is_none()
            && self.dpi_width.is_none()
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AIGenerationMetadata {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub generator: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub prompt: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub negative_prompt: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub model_hash: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub sampler: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub scheduler: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub steps: Option<i32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub cfg_scale: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub seed: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub size_text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub clip_skip: Option<i32>,
    #[serde(default)]
    pub loras: Vec<String>,
    #[serde(default)]
    pub extra_parameters: std::collections::BTreeMap<String, String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub raw_parameters: Option<String>,
}

impl AIGenerationMetadata {
    pub fn is_empty(&self) -> bool {
        let has_prompt = self.prompt.as_deref().is_some_and(|s| !s.trim().is_empty());
        let has_neg = self
            .negative_prompt
            .as_deref()
            .is_some_and(|s| !s.trim().is_empty());
        let has_raw = self
            .raw_parameters
            .as_deref()
            .is_some_and(|s| !s.trim().is_empty());
        !has_prompt
            && !has_neg
            && self.model_name.is_none()
            && self.sampler.is_none()
            && self.steps.is_none()
            && self.seed.is_none()
            && !has_raw
    }
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WebPageRichMetadata {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub site_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub author_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub published_at_text: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub summary: Option<String>,
    #[serde(default)]
    pub attachments: Vec<SocialMediaAttachment>,
    #[serde(default)]
    pub has_video: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration_seconds: Option<f64>,
    #[serde(
        rename = "canonicalURL",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub canonical_url: Option<String>,
}

/// Technical video & audio stream specifications extracted from a local video container
/// (`MP4`/`MOV`/`WebM`/`MKV`/`AVI` or `ffprobe`) or a resolved online video stream.
#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoTechnicalMetadata {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub container_format: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub mime_type: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub width: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub height: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration_seconds: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub file_size_bytes: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub overall_bitrate_bps: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video_codec: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video_profile: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video_bitrate_bps: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub frame_rate: Option<f64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub bit_depth: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color_space: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audio_codec: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audio_bitrate_bps: Option<u64>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audio_sample_rate: Option<u32>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub audio_channels: Option<u8>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub quality_label: Option<String>,
}

impl VideoTechnicalMetadata {
    fn clean_opt_str(slot: &mut Option<String>) {
        if let Some(ref mut s) = slot {
            let trimmed = s.trim();
            if trimmed.is_empty() {
                *slot = None;
            } else if trimmed.len() != s.len() {
                *s = trimmed.to_string();
            }
        }
    }

    /// Normalizes invalid zero / non-finite / blank values so wire payloads stay strictly valid.
    pub fn sanitize(&mut self) {
        Self::clean_opt_str(&mut self.container_format);
        Self::clean_opt_str(&mut self.mime_type);
        Self::clean_opt_str(&mut self.video_codec);
        Self::clean_opt_str(&mut self.video_profile);
        Self::clean_opt_str(&mut self.color_space);
        Self::clean_opt_str(&mut self.audio_codec);
        Self::clean_opt_str(&mut self.quality_label);
        if self.width == Some(0) {
            self.width = None;
        }
        if self.height == Some(0) {
            self.height = None;
        }
        if self
            .duration_seconds
            .is_some_and(|d| !d.is_finite() || d <= 0.0)
        {
            self.duration_seconds = None;
        }
        if self.file_size_bytes == Some(0) {
            self.file_size_bytes = None;
        }
        if self.overall_bitrate_bps == Some(0) {
            self.overall_bitrate_bps = None;
        }
        if self.video_bitrate_bps == Some(0) {
            self.video_bitrate_bps = None;
        }
        if self
            .frame_rate
            .is_some_and(|fps| !fps.is_finite() || fps <= 0.0 || fps > 1000.0)
        {
            self.frame_rate = None;
        }
        if self.bit_depth.is_some_and(|b| b == 0 || b > 32) {
            self.bit_depth = None;
        }
        if self.audio_bitrate_bps == Some(0) {
            self.audio_bitrate_bps = None;
        }
        if self.audio_sample_rate == Some(0) {
            self.audio_sample_rate = None;
        }
        if self.audio_channels == Some(0) {
            self.audio_channels = None;
        }
        // Derive overall bitrate from file size + duration when missing.
        if self.overall_bitrate_bps.is_none() {
            if let (Some(bytes), Some(dur)) = (self.file_size_bytes, self.duration_seconds) {
                if bytes > 0 && dur > 0.2 {
                    let bps = ((bytes as f64) * 8.0 / dur).round();
                    if bps.is_finite() && bps >= 1_000.0 {
                        self.overall_bitrate_bps = Some(bps as u64);
                    }
                }
            }
        }
    }

    pub fn is_empty(&self) -> bool {
        self.container_format.is_none()
            && self.mime_type.is_none()
            && self.width.is_none()
            && self.height.is_none()
            && self.duration_seconds.is_none()
            && self.file_size_bytes.is_none()
            && self.overall_bitrate_bps.is_none()
            && self.video_codec.is_none()
            && self.video_profile.is_none()
            && self.video_bitrate_bps.is_none()
            && self.frame_rate.is_none()
            && self.bit_depth.is_none()
            && self.color_space.is_none()
            && self.audio_codec.is_none()
            && self.audio_bitrate_bps.is_none()
            && self.audio_sample_rate.is_none()
            && self.audio_channels.is_none()
            && self.quality_label.is_none()
    }

    /// True when core technical stream specs (codec/bitrate/fps) are already populated.
    pub fn has_detailed_specs(&self) -> bool {
        self.video_codec.is_some()
            && (self.video_bitrate_bps.is_some() || self.overall_bitrate_bps.is_some())
            && self.width.is_some()
            && self.height.is_some()
    }

    /// Fills any missing (`None`) fields on `self` from `fallback`.
    pub fn merge_missing(&mut self, fallback: &Self) {
        if self.container_format.is_none() {
            self.container_format = fallback.container_format.clone();
        }
        if self.mime_type.is_none() {
            self.mime_type = fallback.mime_type.clone();
        }
        if self.width.is_none() || self.height.is_none() {
            if let (Some(w), Some(h)) = (fallback.width, fallback.height) {
                if w > 0 && h > 0 {
                    self.width = Some(w);
                    self.height = Some(h);
                }
            }
        }
        if self.duration_seconds.is_none() {
            self.duration_seconds = fallback.duration_seconds;
        }
        if self.file_size_bytes.is_none() {
            self.file_size_bytes = fallback.file_size_bytes;
        }
        if self.overall_bitrate_bps.is_none() {
            self.overall_bitrate_bps = fallback.overall_bitrate_bps;
        }
        if self.video_codec.is_none() {
            self.video_codec = fallback.video_codec.clone();
        }
        if self.video_profile.is_none() {
            self.video_profile = fallback.video_profile.clone();
        }
        if self.video_bitrate_bps.is_none() {
            self.video_bitrate_bps = fallback.video_bitrate_bps;
        }
        if self.frame_rate.is_none() {
            self.frame_rate = fallback.frame_rate;
        }
        if self.bit_depth.is_none() {
            self.bit_depth = fallback.bit_depth;
        }
        if self.color_space.is_none() {
            self.color_space = fallback.color_space.clone();
        }
        if self.audio_codec.is_none() {
            self.audio_codec = fallback.audio_codec.clone();
        }
        if self.audio_bitrate_bps.is_none() {
            self.audio_bitrate_bps = fallback.audio_bitrate_bps;
        }
        if self.audio_sample_rate.is_none() {
            self.audio_sample_rate = fallback.audio_sample_rate;
        }
        if self.audio_channels.is_none() {
            self.audio_channels = fallback.audio_channels;
        }
        if self.quality_label.is_none() {
            self.quality_label = fallback.quality_label.clone();
        }
        self.sanitize();
    }
}

/// Non-destructive time-range clip annotation attached to a downloaded or local video asset.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoClipAnnotation {
    pub id: String,
    pub start_seconds: f64,
    pub end_seconds: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default)]
    pub note: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color_hex: Option<String>,
    #[serde(default)]
    pub has_thumbnail: bool,
    #[serde(with = "cocoa_date")]
    pub created_at: DateTime<Utc>,
    #[serde(with = "cocoa_date")]
    pub updated_at: DateTime<Utc>,
}

/// Input payload for creating or updating a video clip annotation on an asset.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoClipAnnotationInput {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub id: Option<String>,
    pub start_seconds: f64,
    pub end_seconds: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default)]
    pub note: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color_hex: Option<String>,
    #[serde(default)]
    pub remove_thumbnail: bool,
}

fn default_version_one() -> i32 {
    1
}

fn default_true() -> bool {
    true
}

fn clamp_min_one<'de, D: Deserializer<'de>>(deserializer: D) -> Result<i32, D::Error> {
    let raw = Option::<i32>::deserialize(deserializer)?.unwrap_or(1);
    Ok(raw.max(1))
}

fn clamp_non_neg<'de, D: Deserializer<'de>>(deserializer: D) -> Result<i32, D::Error> {
    let raw = Option::<i32>::deserialize(deserializer)?.unwrap_or(0);
    Ok(raw.max(0))
}

/// Canonical wire-synced version stack metadata matching Swift `AssetVersionStackMetadata`.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AssetVersionStackMetadata {
    #[serde(rename = "groupID", with = "upper_uuid")]
    pub group_id: Uuid,
    #[serde(default = "default_version_one", deserialize_with = "clamp_min_one")]
    pub version_number: i32,
    #[serde(
        rename = "parentAssetID",
        default,
        skip_serializing_if = "Option::is_none",
        with = "upper_uuid_opt"
    )]
    pub parent_asset_id: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub version_label: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub editor_name: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub change_note: Option<String>,
    #[serde(default)]
    pub is_pinned_primary: bool,
}

impl AssetVersionStackMetadata {
    /// Orders stack siblings ascending by `(versionNumber, createdAt, id)` — 1:1 with Swift `sortedVersions(_:)`.
    pub fn sorted_versions(siblings: &[AssetRecord]) -> Vec<AssetRecord> {
        let mut ordered = siblings.to_vec();
        ordered.sort_by(|lhs, rhs| {
            let lv = lhs
                .rich_metadata
                .as_ref()
                .and_then(|m| m.version_stack.as_ref())
                .map_or(1, |s| s.version_number);
            let rv = rhs
                .rich_metadata
                .as_ref()
                .and_then(|m| m.version_stack.as_ref())
                .map_or(1, |s| s.version_number);
            lv.cmp(&rv)
                .then_with(|| lhs.created_at.cmp(&rhs.created_at))
                .then_with(|| {
                    crate::wire::swift_codec::format_swift_uuid(&lhs.id)
                        .cmp(&crate::wire::swift_codec::format_swift_uuid(&rhs.id))
                })
        });
        ordered
    }

    /// Resolves canonical Primary Version: last pinned sibling, else highest `versionNumber` sibling.
    pub fn resolve_primary_asset(siblings: &[AssetRecord]) -> Option<AssetRecord> {
        let ordered = Self::sorted_versions(siblings);
        ordered
            .iter()
            .rev()
            .find(|a| {
                a.rich_metadata
                    .as_ref()
                    .and_then(|m| m.version_stack.as_ref())
                    .is_some_and(|s| s.is_pinned_primary)
            })
            .cloned()
            .or_else(|| ordered.into_iter().last())
    }

    /// Number of newer versions stacked above the currently resolved Primary Version.
    pub fn newer_than_primary_count(siblings: &[AssetRecord]) -> usize {
        let Some(primary) = Self::resolve_primary_asset(siblings) else {
            return 0;
        };
        let Some(primary_ver) = primary
            .rich_metadata
            .as_ref()
            .and_then(|m| m.version_stack.as_ref())
            .map(|s| s.version_number)
        else {
            return 0;
        };
        siblings
            .iter()
            .filter(|a| {
                a.rich_metadata
                    .as_ref()
                    .and_then(|m| m.version_stack.as_ref())
                    .map_or(0, |s| s.version_number)
                    > primary_ver
            })
            .count()
    }

    pub fn display_version_tag(&self) -> String {
        format!("v{}", self.version_number.max(1))
    }

    /// Strips redundant leading `v1`, `v2 · `, `ver 3 - ` prefixes so UI badges never render `"v1 v1"`.
    pub fn stripping_redundant_version_prefix(raw: &str) -> String {
        let mut current = raw.trim().to_string();
        for _ in 0..4 {
            if current.is_empty() {
                break;
            }
            let lower = current.to_ascii_lowercase();
            let rest_after_tag = if let Some(r) = lower.strip_prefix("version") {
                Some(r)
            } else if let Some(r) = lower.strip_prefix("ver") {
                Some(r)
            } else {
                lower.strip_prefix('v')
            };
            let Some(after_tag) = rest_after_tag else {
                break;
            };
            let prefix_len = lower.len() - after_tag.len();
            let bytes = current.as_bytes();
            let mut idx = prefix_len;
            while idx < bytes.len() && bytes[idx].is_ascii_whitespace() {
                idx += 1;
            }
            let digits_start = idx;
            while idx < bytes.len() && bytes[idx].is_ascii_digit() {
                idx += 1;
            }
            if idx == digits_start {
                break;
            }
            if idx + 1 < bytes.len() && bytes[idx] == b'.' && bytes[idx + 1].is_ascii_digit() {
                idx += 1;
                while idx < bytes.len() && bytes[idx].is_ascii_digit() {
                    idx += 1;
                }
            }
            if idx < bytes.len() && bytes[idx].is_ascii_alphanumeric() {
                break;
            }
            let tail = current[idx..].trim_start_matches(|c: char| {
                c.is_whitespace() || matches!(c, '·' | '•' | ':' | '：' | '-' | '—' | '_')
            });
            current = tail.trim().to_string();
        }
        current
    }

    pub fn display_badge_text(&self) -> String {
        if let Some(ref label) = self.version_label {
            let trimmed = label.trim();
            if !trimmed.is_empty() {
                let cleaned = Self::stripping_redundant_version_prefix(trimmed);
                return if cleaned.is_empty() {
                    self.display_version_tag()
                } else {
                    format!("{} · {}", self.display_version_tag(), cleaned)
                };
            }
        }
        if let Some(ref editor) = self.editor_name {
            let trimmed = editor.trim();
            if !trimmed.is_empty() {
                let cleaned = Self::stripping_redundant_version_prefix(trimmed);
                return if cleaned.is_empty() {
                    self.display_version_tag()
                } else {
                    format!("{} · {}", self.display_version_tag(), cleaned)
                };
            }
        }
        self.display_version_tag()
    }
}

pub const MINIMAP_BUCKET_COUNT: usize = 12;

pub fn normalize_minimap_buckets(raw: &[i32]) -> Vec<i32> {
    if raw.is_empty() {
        return vec![0; MINIMAP_BUCKET_COUNT];
    }
    if raw.len() == MINIMAP_BUCKET_COUNT {
        return raw.iter().map(|&v| v.clamp(0, 2)).collect();
    }
    let mut out = vec![0; MINIMAP_BUCKET_COUNT];
    let len = raw.len().max(1);
    for (idx, &val) in raw.iter().enumerate() {
        let clamped = val.clamp(0, 2);
        let bucket = ((idx * MINIMAP_BUCKET_COUNT) / len).min(MINIMAP_BUCKET_COUNT - 1);
        out[bucket] = out[bucket].max(clamped);
    }
    out
}

fn deserialize_buckets<'de, D: Deserializer<'de>>(deserializer: D) -> Result<Vec<i32>, D::Error> {
    let raw = Option::<Vec<i32>>::deserialize(deserializer)?.unwrap_or_default();
    Ok(normalize_minimap_buckets(&raw))
}

fn default_buckets() -> Vec<i32> {
    vec![0; MINIMAP_BUCKET_COUNT]
}

/// Wire-synced document diff summary matching Swift `DocumentDiffSummary`.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentDiffSummary {
    #[serde(rename = "comparedToAssetID", with = "upper_uuid")]
    pub compared_to_asset_id: Uuid,
    #[serde(default, deserialize_with = "clamp_non_neg")]
    pub added_blocks: i32,
    #[serde(default, deserialize_with = "clamp_non_neg")]
    pub removed_blocks: i32,
    #[serde(default, deserialize_with = "clamp_non_neg")]
    pub modified_blocks: i32,
    #[serde(default, deserialize_with = "clamp_non_neg")]
    pub moved_blocks: i32,
    #[serde(default, deserialize_with = "clamp_non_neg")]
    pub high_risk_number_changes: i32,
    #[serde(default, deserialize_with = "clamp_non_neg")]
    pub high_risk_date_changes: i32,
    #[serde(default = "default_buckets", deserialize_with = "deserialize_buckets")]
    pub minimap_buckets: Vec<i32>,
}

impl DocumentDiffSummary {
    pub fn total_changed_blocks(&self) -> i32 {
        self.added_blocks + self.removed_blocks + self.modified_blocks + self.moved_blocks
    }

    pub fn total_high_risk_changes(&self) -> i32 {
        self.high_risk_number_changes + self.high_risk_date_changes
    }

    /// Matches Swift `DocumentDiffSummary.compactBridgeLabel` (`"Δ 6处 · 数字1 · 时间1"`).
    pub fn compact_bridge_label(&self) -> String {
        let mut parts = vec![format!("Δ {}处", self.total_changed_blocks())];
        if self.high_risk_number_changes > 0 {
            parts.push(format!("数字{}", self.high_risk_number_changes));
        }
        if self.high_risk_date_changes > 0 {
            parts.push(format!("时间{}", self.high_risk_date_changes));
        }
        parts.join(" · ")
    }
}

fn default_format_other() -> String {
    "other".to_string()
}

/// Wire-synced document summary metadata matching Swift `DocumentRichMetadata`.
#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct DocumentRichMetadata {
    #[serde(default = "default_format_other")]
    pub format_family: String,
    #[serde(default, deserialize_with = "clamp_non_neg")]
    pub word_count: i32,
    #[serde(default, deserialize_with = "clamp_non_neg")]
    pub page_count: i32,
    #[serde(default)]
    pub sheet_names: Vec<String>,
    #[serde(default)]
    pub has_native_revisions: bool,
    #[serde(default = "default_true")]
    pub has_text_layer: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub diff_summary: Option<DocumentDiffSummary>,
}

#[derive(Debug, Clone, Default, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AssetRichMetadata {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub github_repo: Option<GitHubRepoMetadata>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub social_post: Option<SocialPostMetadata>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub web_page: Option<WebPageRichMetadata>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub photo_exif: Option<PhotoExifMetadata>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ai_generation: Option<AIGenerationMetadata>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub text_excerpt: Option<String>,
    #[serde(default)]
    pub is_markdown: bool,
    #[serde(
        rename = "model3DFormat",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub model_3d_format: Option<String>,
    #[serde(default, skip_serializing_if = "Vec::is_empty")]
    pub video_clip_annotations: Vec<VideoClipAnnotation>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub video_metadata: Option<VideoTechnicalMetadata>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub version_stack: Option<AssetVersionStackMetadata>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub document: Option<DocumentRichMetadata>,
    /// Preserves unrecognized future cross-platform sibling metadata keys losslessly across
    /// SQLite storage and `/.charkle/ops/*.jsonl` HLC round-trips.
    #[serde(flatten, default, skip_serializing_if = "BTreeMap::is_empty")]
    pub extra_fields: BTreeMap<String, serde_json::Value>,
}

impl AssetRichMetadata {
    /// Non-destructively overlays original-refresh-owned technical fields (`incoming`) onto the
    /// latest committed record's metadata (`current`), preserving concurrent user edits to
    /// `video_clip_annotations`, `version_stack`, `social_post`, `web_page`, `github_repo`,
    /// `document.diff_summary`, and any unrecognized `extra_fields`.
    pub fn merge_refreshed(current: Option<&Self>, incoming: &Self) -> Self {
        let mut merged = current.cloned().unwrap_or_default();
        if let Some(ref exif) = incoming.photo_exif {
            merged.photo_exif = Some(exif.clone());
        }
        if let Some(ref ai_gen) = incoming.ai_generation {
            merged.ai_generation = Some(ai_gen.clone());
        }
        if let Some(ref excerpt) = incoming.text_excerpt {
            merged.text_excerpt = Some(excerpt.clone());
        }
        if incoming.is_markdown {
            merged.is_markdown = true;
        }
        if let Some(ref format) = incoming.model_3d_format {
            merged.model_3d_format = Some(format.clone());
        }
        if let Some(ref video_meta) = incoming.video_metadata {
            merged.video_metadata = Some(video_meta.clone());
        }
        if let Some(mut doc) = incoming.document.clone() {
            if doc.diff_summary.is_none() {
                if let Some(existing_summary) = current
                    .and_then(|c| c.document.as_ref())
                    .and_then(|d| d.diff_summary.clone())
                {
                    doc.diff_summary = Some(existing_summary);
                }
            }
            merged.document = Some(doc);
        }
        merged
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum AspectShape {
    Landscape,
    Portrait,
    Square,
    Ultrawide,
}

impl AspectShape {
    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Landscape => "landscape",
            Self::Portrait => "portrait",
            Self::Square => "square",
            Self::Ultrawide => "ultrawide",
        }
    }

    pub fn localized_label(self) -> &'static str {
        match self {
            Self::Landscape => "横图",
            Self::Portrait => "竖图",
            Self::Square => "方图",
            Self::Ultrawide => "超宽",
        }
    }

    pub fn classify(width: i32, height: i32) -> Self {
        if width <= 0 || height <= 0 {
            return Self::Square;
        }
        let ratio = width as f64 / height as f64;
        if ratio >= 2.0 {
            Self::Ultrawide
        } else if ratio >= 1.15 {
            Self::Landscape
        } else if ratio <= 0.87 {
            Self::Portrait
        } else {
            Self::Square
        }
    }
}

/// Perceptually uniform CIELAB swatch paired with sRGB hex.
#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LabColor {
    pub hex: String,
    pub l: f64,
    pub a: f64,
    pub b: f64,
    #[serde(default = "default_proportion")]
    pub proportion: f64,
}

fn default_proportion() -> f64 {
    1.0
}

impl LabColor {
    pub fn new(hex: impl Into<String>, l: f64, a: f64, b: f64, proportion: f64) -> Self {
        Self {
            hex: hex.into(),
            l,
            a,
            b,
            proportion,
        }
    }

    /// CIE76 Euclidean distance in CIELAB space.
    pub fn delta_e(&self, other: &LabColor) -> f64 {
        let dl = self.l - other.l;
        let da = self.a - other.a;
        let db = self.b - other.b;
        (dl * dl + da * da + db * db).sqrt()
    }

    /// CIEDE2000 perceptual color difference (unit weights for lightness, chroma, hue).
    pub fn delta_e_2000(&self, other: &LabColor) -> f64 {
        let to_rad = |deg: f64| deg * std::f64::consts::PI / 180.0;
        let to_deg = |rad: f64| rad * 180.0 / std::f64::consts::PI;
        let hue = |a: f64, b: f64| {
            if a == 0.0 && b == 0.0 {
                0.0
            } else {
                let angle = to_deg(b.atan2(a));
                if angle < 0.0 {
                    angle + 360.0
                } else {
                    angle
                }
            }
        };

        let mean_chroma = (self.a.hypot(self.b) + other.a.hypot(other.b)) * 0.5;
        let chroma_power = mean_chroma.powi(7);
        let g = 0.5 * (1.0 - (chroma_power / (chroma_power + 25.0_f64.powi(7))).sqrt());
        let a1 = (1.0 + g) * self.a;
        let a2 = (1.0 + g) * other.a;
        let c1 = a1.hypot(self.b);
        let c2 = a2.hypot(other.b);
        let h1 = hue(a1, self.b);
        let h2 = hue(a2, other.b);
        let diff = h2 - h1;
        let delta_hue = if c1 * c2 == 0.0 {
            0.0
        } else if diff.abs() <= 180.0 {
            diff
        } else if diff > 180.0 {
            diff - 360.0
        } else {
            diff + 360.0
        };
        let mean_hue = if c1 * c2 == 0.0 {
            h1 + h2
        } else if diff.abs() <= 180.0 {
            (h1 + h2) * 0.5
        } else if h1 + h2 < 360.0 {
            (h1 + h2 + 360.0) * 0.5
        } else {
            (h1 + h2 - 360.0) * 0.5
        };

        let mean_lightness = (self.l + other.l) * 0.5;
        let mean_adj_chroma = (c1 + c2) * 0.5;
        let t = 1.0 - 0.17 * to_rad(mean_hue - 30.0).cos()
            + 0.24 * to_rad(2.0 * mean_hue).cos()
            + 0.32 * to_rad(3.0 * mean_hue + 6.0).cos()
            - 0.20 * to_rad(4.0 * mean_hue - 63.0).cos();
        let lightness_offset = (mean_lightness - 50.0).powi(2);
        let lightness_scale = 1.0 + 0.015 * lightness_offset / (20.0 + lightness_offset).sqrt();
        let chroma_scale = 1.0 + 0.045 * mean_adj_chroma;
        let hue_scale = 1.0 + 0.015 * mean_adj_chroma * t;
        let adj_power = mean_adj_chroma.powi(7);
        let rotation = -2.0
            * (adj_power / (adj_power + 25.0_f64.powi(7))).sqrt()
            * to_rad(60.0 * (-((mean_hue - 275.0) / 25.0).powi(2)).exp()).sin();
        let dl = (other.l - self.l) / lightness_scale;
        let dc = (c2 - c1) / chroma_scale;
        let dh = 2.0 * (c1 * c2).sqrt() * to_rad(delta_hue * 0.5).sin() / hue_scale;
        (dl * dl + dc * dc + dh * dh + rotation * dc * dh)
            .max(0.0)
            .sqrt()
    }

    /// Construct a `LabColor` from an sRGB hex string such as `"#3B82F6"` or `"3B82F6"`.
    pub fn from_hex(hex_string: &str, proportion: f64) -> Self {
        let cleaned = hex_string.trim().replace('#', "");
        if cleaned.len() != 6 {
            return Self::new("#808080", 53.59, 0.0, 0.0, proportion);
        }
        let Ok(value) = u32::from_str_radix(&cleaned, 16) else {
            return Self::new("#808080", 53.59, 0.0, 0.0, proportion);
        };
        let r = ((value >> 16) & 0xFF) as f64 / 255.0;
        let g = ((value >> 8) & 0xFF) as f64 / 255.0;
        let b = (value & 0xFF) as f64 / 255.0;
        let (l, a, b_val) = Self::srgb_to_lab(r, g, b);
        Self::new(
            format!("#{}", cleaned.to_ascii_uppercase()),
            l,
            a,
            b_val,
            proportion,
        )
    }

    pub fn srgb_to_lab(r: f64, g: f64, b: f64) -> (f64, f64, f64) {
        let linearize = |c: f64| {
            if c <= 0.04045 {
                c / 12.92
            } else {
                ((c + 0.055) / 1.055).powf(2.4)
            }
        };
        let rl = linearize(r);
        let gl = linearize(g);
        let bl = linearize(b);

        let x = (rl * 0.4124564 + gl * 0.3575761 + bl * 0.1804375) / 0.95047;
        let y = (rl * 0.2126729 + gl * 0.7151522 + bl * 0.0721750) / 1.00000;
        let z = (rl * 0.0193339 + gl * 0.1191920 + bl * 0.9503041) / 1.08883;

        let f = |t: f64| {
            if t > 0.008856 {
                t.cbrt()
            } else {
                7.787 * t + 16.0 / 116.0
            }
        };
        let fx = f(x);
        let fy = f(y);
        let fz = f(z);

        let l = (116.0 * fy) - 16.0;
        let a = 500.0 * (fx - fy);
        let b_val = 200.0 * (fy - fz);
        (l, a, b_val)
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AssetRecord {
    #[serde(with = "upper_uuid")]
    pub id: Uuid,
    pub title: String,
    pub file_name: String,
    #[serde(
        rename = "folderID",
        default,
        skip_serializing_if = "Option::is_none",
        with = "upper_uuid_opt"
    )]
    pub folder_id: Option<Uuid>,
    #[serde(
        rename = "driveFileID",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub drive_file_id: Option<String>,
    #[serde(default)]
    pub content_hash: String,
    #[serde(default = "default_media_kind")]
    pub media_kind: MediaKind,
    #[serde(default = "default_mime_type")]
    pub mime_type: String,
    #[serde(default)]
    pub file_size_bytes: i64,
    #[serde(default = "default_pixel_width")]
    pub pixel_width: i32,
    #[serde(default = "default_pixel_height")]
    pub pixel_height: i32,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub duration_seconds: Option<f64>,
    #[serde(default)]
    pub waveform_peaks: Vec<f32>,
    #[serde(rename = "sourceURL", default, skip_serializing_if = "Option::is_none")]
    pub source_url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub source_domain: Option<String>,
    #[serde(default)]
    pub notes: String,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub suggested_tags: Vec<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ai_description: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ocr_text: Option<String>,
    #[serde(default)]
    pub dominant_colors: Vec<LabColor>,
    #[serde(default)]
    pub rating: i32,
    #[serde(default)]
    pub pinned_offline: bool,
    #[serde(default)]
    pub is_local_original_cached: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub linked_original_path: Option<String>,
    #[serde(default)]
    pub is_trashed: bool,
    #[serde(with = "cocoa_date")]
    pub created_at: DateTime<Utc>,
    #[serde(with = "cocoa_date")]
    pub updated_at: DateTime<Utc>,
    #[serde(rename = "updatedHLC", default)]
    pub updated_hlc: i64,
    #[serde(
        default,
        skip_serializing_if = "Option::is_none",
        with = "cocoa_date_opt"
    )]
    pub last_opened_at: Option<DateTime<Utc>>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rich_metadata: Option<AssetRichMetadata>,
}

fn default_media_kind() -> MediaKind {
    MediaKind::Image
}
fn default_mime_type() -> String {
    "image/jpeg".to_string()
}
fn default_pixel_width() -> i32 {
    1200
}
fn default_pixel_height() -> i32 {
    900
}

impl AssetRecord {
    /// True when desktop double-click should prefer opening the original in the system default app
    /// (design files and non-PDF documents), matching `AssetRecord.prefersExternalOpenOnDoubleClick`.
    pub fn prefers_external_open_on_double_click(&self) -> bool {
        match self.media_kind {
            MediaKind::DesignFile => true,
            MediaKind::Document => {
                let ext = std::path::Path::new(&self.file_name)
                    .extension()
                    .and_then(|e| e.to_str())
                    .unwrap_or("")
                    .to_ascii_lowercase();
                ext != "pdf"
            }
            _ => false,
        }
    }

    /// Computes the sanitized logical storage filename when renaming the stored original from a
    /// user-committed title, preserving the current extension's case.
    /// Matches `AssetRecord.originalFileName(forTitle:)`.
    pub fn original_file_name_for_title(&self, title: &str) -> String {
        let ext = std::path::Path::new(&self.file_name)
            .extension()
            .and_then(|e| e.to_str())
            .filter(|e| !e.is_empty());
        match ext {
            Some(ext) => storage_file_name(&format!("{title}.{ext}")),
            None => storage_file_name(title),
        }
    }

    /// True when this asset's original file is a video (including a `.mp4`/`.webm`/`.mov`
    /// downloaded and combined directly onto a website or social `WebBookmark` asset).
    pub fn has_attached_video_file(&self) -> bool {
        if self.mime_type.to_ascii_lowercase().starts_with("video/") {
            return true;
        }
        let ext = std::path::Path::new(&self.file_name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        matches!(ext.as_str(), "mp4" | "mov" | "m4v" | "webm" | "mkv" | "avi")
    }

    /// True when this asset currently has a locally cached video file bound as its original.
    pub fn has_local_video_original(&self) -> bool {
        self.is_local_original_cached && self.has_attached_video_file()
    }

    /// Unified extractable link media across social posts, YouTube/Bilibili/Douyin video bookmarks,
    /// and rich webpages (`rich_metadata.web_page.attachments`).
    pub fn extractable_link_attachments(&self) -> Vec<SocialMediaAttachment> {
        if let Some(ref rich) = self.rich_metadata {
            if let Some(ref post) = rich.social_post {
                let effective = post.effective_attachments();
                if !effective.is_empty() {
                    return effective;
                }
                if (post.platform.is_video_platform()
                    || (post.platform.prefers_zero_download_video_bookmark() && post.has_video))
                    && !post.original_url.trim().is_empty()
                {
                    return vec![SocialMediaAttachment::new(
                        SocialMediaAttachmentKind::Video,
                        post.original_url.clone(),
                        post.media_thumbnail_urls.first().cloned(),
                    )];
                }
            }
            if let Some(ref wp) = rich.web_page {
                if !wp.attachments.is_empty() {
                    return wp.attachments.clone();
                }
                if wp.has_video {
                    if let Some(url) = wp.canonical_url.as_ref().or(self.source_url.as_ref()) {
                        if !url.trim().is_empty() {
                            return vec![SocialMediaAttachment::new(
                                SocialMediaAttachmentKind::Video,
                                url.clone(),
                                None,
                            )];
                        }
                    }
                }
            }
        }
        Vec::new()
    }

    pub fn new(title: impl Into<String>, file_name: impl Into<String>) -> Self {
        let now = Utc::now();
        Self {
            id: Uuid::new_v4(),
            title: title.into(),
            file_name: file_name.into(),
            folder_id: None,
            drive_file_id: None,
            content_hash: String::new(),
            media_kind: MediaKind::Image,
            mime_type: "image/jpeg".to_string(),
            file_size_bytes: 0,
            pixel_width: 1200,
            pixel_height: 900,
            duration_seconds: None,
            waveform_peaks: Vec::new(),
            source_url: None,
            source_domain: None,
            notes: String::new(),
            tags: Vec::new(),
            suggested_tags: Vec::new(),
            ai_description: None,
            ocr_text: None,
            dominant_colors: Vec::new(),
            rating: 0,
            pinned_offline: false,
            is_local_original_cached: false,
            linked_original_path: None,
            is_trashed: false,
            created_at: now,
            updated_at: now,
            updated_hlc: 0,
            last_opened_at: None,
            rich_metadata: None,
        }
    }

    pub fn aspect_ratio(&self) -> f64 {
        if self.pixel_width > 0 && self.pixel_height > 0 {
            self.pixel_width as f64 / self.pixel_height as f64
        } else {
            1.0
        }
    }

    pub fn aspect_shape(&self) -> AspectShape {
        AspectShape::classify(self.pixel_width, self.pixel_height)
    }

    pub fn is_in_inbox(&self) -> bool {
        self.folder_id.is_none() && !self.is_trashed
    }

    pub fn recent_activity_date(&self) -> DateTime<Utc> {
        match self.last_opened_at {
            Some(opened) if opened > self.created_at => opened,
            _ => self.created_at,
        }
    }

    pub fn is_github_repo(&self) -> bool {
        self.rich_metadata
            .as_ref()
            .is_some_and(|m| m.github_repo.is_some())
    }

    pub fn is_social_post(&self) -> bool {
        self.rich_metadata
            .as_ref()
            .is_some_and(|m| m.social_post.is_some())
    }

    pub fn version_stack(&self) -> Option<&AssetVersionStackMetadata> {
        self.rich_metadata
            .as_ref()
            .and_then(|m| m.version_stack.as_ref())
    }

    pub fn version_group_id(&self) -> Option<Uuid> {
        self.version_stack().map(|s| s.group_id)
    }

    pub fn display_type_label(&self) -> String {
        if let Some(post) = self
            .rich_metadata
            .as_ref()
            .and_then(|m| m.social_post.as_ref())
        {
            return post.platform.post_type_label().to_string();
        }
        if self.is_github_repo() {
            return "GitHub 仓库".to_string();
        }
        self.media_kind.localized_label().to_string()
    }

    pub fn is_markdown_document(&self) -> bool {
        if self.rich_metadata.as_ref().is_some_and(|m| m.is_markdown) {
            return true;
        }
        let ext = std::path::Path::new(&self.file_name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        self.media_kind == MediaKind::Document && (ext == "md" || ext == "markdown")
    }

    pub fn is_plain_text_document(&self) -> bool {
        let ext = std::path::Path::new(&self.file_name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        self.media_kind == MediaKind::Document
            && matches!(
                ext.as_str(),
                "txt"
                    | "md"
                    | "markdown"
                    | "json"
                    | "yaml"
                    | "yml"
                    | "toml"
                    | "csv"
                    | "tsv"
                    | "log"
                    | "xml"
                    | "ini"
            )
    }
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderRecord {
    #[serde(with = "upper_uuid")]
    pub id: Uuid,
    pub name: String,
    #[serde(
        rename = "parentID",
        default,
        skip_serializing_if = "Option::is_none",
        with = "upper_uuid_opt"
    )]
    pub parent_id: Option<Uuid>,
    #[serde(
        rename = "driveFolderID",
        default,
        skip_serializing_if = "Option::is_none"
    )]
    pub drive_folder_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color_hex: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub custom_symbol: Option<String>,
    #[serde(default)]
    pub sort_order: i32,
    #[serde(default)]
    pub asset_count: i32,
    #[serde(with = "cocoa_date")]
    pub created_at: DateTime<Utc>,
    #[serde(with = "cocoa_date")]
    pub updated_at: DateTime<Utc>,
}

impl FolderRecord {
    pub fn new(name: impl Into<String>, parent_id: Option<Uuid>) -> Self {
        let now = Utc::now();
        Self {
            id: Uuid::new_v4(),
            name: name.into(),
            parent_id,
            drive_folder_id: None,
            color_hex: None,
            custom_symbol: None,
            sort_order: 0,
            asset_count: 0,
            created_at: now,
            updated_at: now,
        }
    }
}

/// Cycle-safe, orphan-tolerant hierarchical tree node for `FolderRecord`.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct FolderHierarchyNode {
    pub folder: FolderRecord,
    pub depth: usize,
    pub children: Vec<FolderHierarchyNode>,
}

impl FolderHierarchyNode {
    pub fn sorted_siblings(items: &[FolderRecord]) -> Vec<FolderRecord> {
        let mut sorted = items.to_vec();
        sorted.sort_by(|lhs, rhs| {
            lhs.sort_order
                .cmp(&rhs.sort_order)
                .then_with(|| lhs.name.to_lowercase().cmp(&rhs.name.to_lowercase()))
                .then_with(|| lhs.id.cmp(&rhs.id))
        });
        sorted
    }

    pub fn build_tree(folders: &[FolderRecord]) -> Vec<FolderHierarchyNode> {
        let mut by_parent: HashMap<Option<Uuid>, Vec<FolderRecord>> = HashMap::new();
        let mut known_ids = HashSet::new();
        for f in folders {
            known_ids.insert(f.id);
            by_parent.entry(f.parent_id).or_default().push(f.clone());
        }

        let mut visited = HashSet::new();
        fn make_nodes(
            records: &[FolderRecord],
            depth: usize,
            by_parent: &HashMap<Option<Uuid>, Vec<FolderRecord>>,
            visited: &mut HashSet<Uuid>,
        ) -> Vec<FolderHierarchyNode> {
            let mut nodes = Vec::new();
            for folder in FolderHierarchyNode::sorted_siblings(records) {
                if !visited.insert(folder.id) {
                    continue;
                }
                let child_records = by_parent
                    .get(&Some(folder.id))
                    .map(Vec::as_slice)
                    .unwrap_or(&[]);
                let children = make_nodes(child_records, depth + 1, by_parent, visited);
                nodes.push(FolderHierarchyNode {
                    folder,
                    depth,
                    children,
                });
            }
            nodes
        }

        let roots: Vec<FolderRecord> = folders
            .iter()
            .filter(|f| f.parent_id.is_none_or(|pid| !known_ids.contains(&pid)))
            .cloned()
            .collect();
        let mut forest = make_nodes(&roots, 0, &by_parent, &mut visited);

        let remaining: Vec<FolderRecord> = folders
            .iter()
            .filter(|f| !visited.contains(&f.id))
            .cloned()
            .collect();
        if !remaining.is_empty() {
            forest.extend(make_nodes(&remaining, 0, &by_parent, &mut visited));
        }
        forest
    }

    pub fn flattened(folders: &[FolderRecord]) -> Vec<FolderHierarchyNode> {
        fn append(nodes: &[FolderHierarchyNode], out: &mut Vec<FolderHierarchyNode>) {
            for node in nodes {
                out.push(node.clone());
                append(&node.children, out);
            }
        }
        let mut result = Vec::new();
        append(&Self::build_tree(folders), &mut result);
        result
    }

    pub fn contains(&self, folder_id: Option<Uuid>) -> bool {
        let Some(target) = folder_id else {
            return false;
        };
        if self.folder.id == target {
            return true;
        }
        self.children.iter().any(|c| c.contains(Some(target)))
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum InspectorInfoSection {
    PreviewIdentity,
    QuickActions,
    ColorsAndTags,
    #[serde(rename = "notesAndOCR")]
    NotesAndOcr,
    AiGeneration,
    PhotoExif,
    MediaSpecs,
    GithubRepo,
    SocialMediaExtract,
}

impl InspectorInfoSection {
    pub const DEFAULT_ORDER: [InspectorInfoSection; 9] = [
        Self::PreviewIdentity,
        Self::QuickActions,
        Self::ColorsAndTags,
        Self::NotesAndOcr,
        Self::AiGeneration,
        Self::PhotoExif,
        Self::MediaSpecs,
        Self::GithubRepo,
        Self::SocialMediaExtract,
    ];
}

#[derive(Debug, Clone, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct TagCount {
    pub name: String,
    pub count: i64,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize, Default)]
#[serde(rename_all = "camelCase")]
pub enum SmartFolderMatchMode {
    #[default]
    All,
    Any,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SmartFolderRule {
    #[serde(default)]
    pub match_mode: SmartFolderMatchMode,
    #[serde(default)]
    pub tags: Vec<String>,
    #[serde(default)]
    pub description_query: String,
    #[serde(default)]
    pub color_hexes: Vec<String>,
    #[serde(default = "default_smart_folder_tolerance")]
    pub color_tolerance: f64,
    #[serde(default)]
    pub media_kinds: Vec<MediaKind>,
    #[serde(default)]
    pub min_rating: i32,
}

fn default_smart_folder_tolerance() -> f64 {
    24.0
}

impl Default for SmartFolderRule {
    fn default() -> Self {
        Self {
            match_mode: SmartFolderMatchMode::All,
            tags: Vec::new(),
            description_query: String::new(),
            color_hexes: Vec::new(),
            color_tolerance: 24.0,
            media_kinds: Vec::new(),
            min_rating: 0,
        }
    }
}

impl SmartFolderRule {
    pub fn has_any_condition(&self) -> bool {
        !self.tags.is_empty()
            || !self.description_query.trim().is_empty()
            || !self.color_hexes.is_empty()
            || !self.media_kinds.is_empty()
            || self.min_rating > 0
    }

    /// Evaluates whether a non-trashed asset satisfies this smart folder rule.
    pub fn matches(&self, asset: &AssetRecord) -> bool {
        if asset.is_trashed {
            return false;
        }
        let mut checks = Vec::new();

        let clean_tags: Vec<String> = self
            .tags
            .iter()
            .map(|t| t.trim().to_lowercase())
            .filter(|t| !t.is_empty())
            .collect();
        if !clean_tags.is_empty() {
            let asset_tags: HashSet<String> =
                asset.tags.iter().map(|t| t.trim().to_lowercase()).collect();
            let matched = match self.match_mode {
                SmartFolderMatchMode::All => clean_tags.iter().all(|t| asset_tags.contains(t)),
                SmartFolderMatchMode::Any => clean_tags.iter().any(|t| asset_tags.contains(t)),
            };
            checks.push(matched);
        }

        let query = self.description_query.trim().to_lowercase();
        if !query.is_empty() {
            let tokens: Vec<&str> = query.split_whitespace().collect();
            let mut parts = vec![
                asset.title.as_str(),
                asset.notes.as_str(),
                asset.ai_description.as_deref().unwrap_or(""),
                asset.ocr_text.as_deref().unwrap_or(""),
            ];
            if let Some(ref rich) = asset.rich_metadata {
                if let Some(ref repo) = rich.github_repo {
                    parts.push(repo.full_name.as_str());
                    parts.push(repo.description.as_deref().unwrap_or(""));
                }
                if let Some(ref post) = rich.social_post {
                    parts.push(post.author_name.as_str());
                    parts.push(post.body_text.as_str());
                }
                for clip in &rich.video_clip_annotations {
                    if let Some(ref clip_title) = clip.title {
                        parts.push(clip_title.as_str());
                    }
                    if !clip.note.is_empty() {
                        parts.push(clip.note.as_str());
                    }
                }
            }
            let haystack = parts.join("\n").to_lowercase();
            let matched = tokens.iter().all(|tok| haystack.contains(tok));
            checks.push(matched);
        }

        let clean_colors: Vec<&str> = self
            .color_hexes
            .iter()
            .map(|c| c.trim())
            .filter(|c| !c.is_empty())
            .collect();
        if !clean_colors.is_empty() {
            let target_labs: Vec<LabColor> = clean_colors
                .iter()
                .map(|hex| LabColor::from_hex(hex, 1.0))
                .collect();
            let tolerance = self.color_tolerance.max(4.0);
            let matched = !asset.dominant_colors.is_empty()
                && target_labs.iter().any(|target| {
                    asset
                        .dominant_colors
                        .iter()
                        .any(|c| c.delta_e(target) <= tolerance)
                });
            checks.push(matched);
        }

        if !self.media_kinds.is_empty() {
            checks.push(self.media_kinds.contains(&asset.media_kind));
        }

        if self.min_rating > 0 {
            checks.push(asset.rating >= self.min_rating);
        }

        if checks.is_empty() {
            return false;
        }
        match self.match_mode {
            SmartFolderMatchMode::All => checks.into_iter().all(|c| c),
            SmartFolderMatchMode::Any => checks.into_iter().any(|c| c),
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SmartFolderRecord {
    #[serde(with = "upper_uuid")]
    pub id: Uuid,
    pub name: String,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub color_hex: Option<String>,
    #[serde(default)]
    pub rule: SmartFolderRule,
    #[serde(default)]
    pub sort_order: i32,
    #[serde(with = "cocoa_date")]
    pub created_at: DateTime<Utc>,
    #[serde(with = "cocoa_date")]
    pub updated_at: DateTime<Utc>,
}

impl SmartFolderRecord {
    pub fn new(name: impl Into<String>, rule: SmartFolderRule) -> Self {
        let now = Utc::now();
        Self {
            id: Uuid::new_v4(),
            name: name.into(),
            color_hex: None,
            rule,
            sort_order: 0,
            created_at: now,
            updated_at: now,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SortOrder {
    #[default]
    Newest,
    Oldest,
    NameAsc,
    RatingDesc,
    FileSizeDesc,
    Relevance,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum GalleryLayoutMode {
    #[default]
    VerticalMasonry,
    HorizontalJustified,
    GalleryFilmstrip,
    RingGallery,
    CompactList,
}

#[derive(Debug, Clone, PartialEq, Eq, Hash)]
pub enum SidebarDestination {
    AllItems,
    Inbox,
    MoodboardsHome,
    Moodboard(Uuid),
    Untagged,
    Recent,
    Trash,
    Folder(Uuid),
    SmartFolder(Uuid),
    Tag(String),
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FilterCriteria {
    #[serde(default)]
    pub search_query: String,
    #[serde(default)]
    pub kinds: BTreeSet<MediaKind>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub selected_color_hex: Option<String>,
    #[serde(default = "default_color_tolerance")]
    pub color_tolerance: f64,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub shape: Option<AspectShape>,
    #[serde(default)]
    pub min_rating: i32,
    #[serde(default)]
    pub tags: BTreeSet<String>,
    #[serde(
        rename = "folderID",
        default,
        skip_serializing_if = "Option::is_none",
        with = "upper_uuid_opt"
    )]
    pub folder_id: Option<Uuid>,
    #[serde(default)]
    pub include_subfolders: bool,
    #[serde(default)]
    pub only_inbox: bool,
    #[serde(default)]
    pub only_untagged: bool,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub only_recent_days: Option<i32>,
    #[serde(default)]
    pub only_pinned_offline: bool,
    #[serde(default)]
    pub include_trashed: bool,
    #[serde(default)]
    pub only_trashed: bool,
    #[serde(default)]
    pub sort_by: SortOrder,
}

fn default_color_tolerance() -> f64 {
    28.0
}

impl Default for FilterCriteria {
    fn default() -> Self {
        Self {
            search_query: String::new(),
            kinds: BTreeSet::new(),
            selected_color_hex: None,
            color_tolerance: 28.0,
            shape: None,
            min_rating: 0,
            tags: BTreeSet::new(),
            folder_id: None,
            include_subfolders: false,
            only_inbox: false,
            only_untagged: false,
            only_recent_days: None,
            only_pinned_offline: false,
            include_trashed: false,
            only_trashed: false,
            sort_by: SortOrder::Newest,
        }
    }
}

impl FilterCriteria {
    pub fn has_active_visual_filters(&self) -> bool {
        !self.kinds.is_empty()
            || self.selected_color_hex.is_some()
            || self.shape.is_some()
            || self.min_rating > 0
            || !self.tags.is_empty()
            || self.only_pinned_offline
    }

    pub fn clear_visual_filters(&mut self) {
        self.kinds.clear();
        self.selected_color_hex = None;
        self.shape = None;
        self.min_rating = 0;
        self.tags.clear();
        self.only_pinned_offline = false;
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Default, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum FolderAssignment {
    #[default]
    Unchanged,
    Inbox,
    Folder(#[serde(with = "upper_uuid")] Uuid),
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct AssetBatchPatch {
    #[serde(rename = "assetIDs", with = "crate::wire::swift_codec::upper_uuid_vec")]
    pub asset_ids: Vec<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub title: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub notes: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub ai_description: Option<String>,
    #[serde(rename = "sourceURL", default, skip_serializing_if = "Option::is_none")]
    pub source_url: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub rating: Option<i32>,
    #[serde(default)]
    pub add_tags: Vec<String>,
    #[serde(default)]
    pub remove_tags: Vec<String>,
    #[serde(default)]
    pub accept_suggested_tags: bool,
    #[serde(default)]
    pub dismiss_suggested_tags: Vec<String>,
    #[serde(default)]
    pub folder_assignment: FolderAssignment,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub pinned_offline: Option<bool>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub is_trashed: Option<bool>,
    /// Propagate `folder_assignment` and `is_trashed` across sibling versions sharing the same `versionStack.groupID`.
    #[serde(default = "default_true")]
    pub propagate_to_version_stack: bool,
}

impl Default for AssetBatchPatch {
    fn default() -> Self {
        Self {
            asset_ids: Vec::new(),
            title: None,
            notes: None,
            ai_description: None,
            source_url: None,
            rating: None,
            add_tags: Vec::new(),
            remove_tags: Vec::new(),
            accept_suggested_tags: false,
            dismiss_suggested_tags: Vec::new(),
            folder_assignment: FolderAssignment::Unchanged,
            pinned_offline: None,
            is_trashed: None,
            propagate_to_version_stack: true,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum QuickJumpKind {
    Folder,
    Moodboard,
    Tag,
    Asset,
}

impl QuickJumpKind {
    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Folder => "folder",
            Self::Moodboard => "moodboard",
            Self::Tag => "tag",
            Self::Asset => "asset",
        }
    }
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct QuickJumpMatch {
    pub id: String,
    pub kind: QuickJumpKind,
    pub title: String,
    pub subtitle: String,
    #[serde(
        rename = "targetUUID",
        default,
        skip_serializing_if = "Option::is_none",
        with = "upper_uuid_opt"
    )]
    pub target_uuid: Option<Uuid>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub tag_name: Option<String>,
    pub score: f64,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ScoredAsset {
    pub asset: AssetRecord,
    pub score: f64,
    #[serde(default)]
    pub match_reasons: Vec<String>,
}

#[derive(Debug, Clone, PartialEq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct FolderSuggestion {
    #[serde(rename = "folderID", with = "upper_uuid")]
    pub folder_id: Uuid,
    pub folder_name: String,
    pub confidence: f64,
    pub reason: String,
}

// =============================================================================
// Readable Originals Storage Naming & Local Import Modes (Cross-Platform Spec)
// =============================================================================

/// User preference for importing external local files (`ask` | `copy` | `move`).
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum LocalImportMode {
    #[default]
    Ask,
    Copy,
    Move,
    Link,
}

impl LocalImportMode {
    pub fn parse_lossy(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            "copy" => Self::Copy,
            "move" => Self::Move,
            "link" => Self::Link,
            _ => Self::Ask,
        }
    }

    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Ask => "ask",
            Self::Copy => "copy",
            Self::Move => "move",
            Self::Link => "link",
        }
    }

    pub fn localized_title(self) -> &'static str {
        match self {
            Self::Ask => "每次询问",
            Self::Copy => "复制",
            Self::Move => "移动",
            Self::Link => "连接",
        }
    }
}

/// User preference for renaming the stored original file after a manual single-asset title edit.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Hash, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum RenameFileWithTitleMode {
    #[default]
    Ask,
    Always,
}

impl RenameFileWithTitleMode {
    pub fn parse_lossy(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            "always" => Self::Always,
            _ => Self::Ask,
        }
    }

    pub fn raw_value(self) -> &'static str {
        match self {
            Self::Ask => "ask",
            Self::Always => "always",
        }
    }
}

/// Outcome counters after moving verified local import sources to the system Recycle Bin / Trash.
#[derive(Debug, Clone, Copy, Default, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct LocalImportMoveReport {
    pub moved: usize,
    pub unverified: usize,
    pub failed: usize,
}

impl LocalImportMoveReport {
    pub fn has_unmoved(self) -> bool {
        self.unverified > 0 || self.failed > 0
    }
}

fn is_grapheme_extender(c: char) -> bool {
    let cp = c as u32;
    matches!(
        cp,
        0x0300..=0x036F
            | 0x1AB0..=0x1AFF
            | 0x1DC0..=0x1DFF
            | 0x20D0..=0x20FF
            | 0xFE00..=0xFE0F
            | 0xFE20..=0xFE2F
            | 0x1F3FB..=0x1F3FF
            | 0xE0020..=0xE007F
            | 0xE0100..=0xE01EF
    )
}

fn is_regional_indicator(c: char) -> bool {
    matches!(c as u32, 0x1F1E6..=0x1F1FF)
}

/// Truncates `input` on extended grapheme-like cluster boundaries so the result fits within
/// `max_utf8_bytes` and `max_utf16_units`.
pub fn truncate_utf8_graphemes(input: &str, max_utf8_bytes: usize, max_utf16_units: usize) -> &str {
    if input.len() <= max_utf8_bytes && input.encode_utf16().count() <= max_utf16_units {
        return input;
    }
    let mut chars = input.char_indices().peekable();
    let mut end_byte = 0usize;
    let mut used_utf16 = 0usize;

    while let Some((start, first)) = chars.next() {
        let mut cluster_end = start + first.len_utf8();
        let mut cluster_utf16 = first.len_utf16();

        if is_regional_indicator(first) {
            if let Some(&(next_idx, next_ch)) = chars.peek() {
                if is_regional_indicator(next_ch) {
                    chars.next();
                    cluster_end = next_idx + next_ch.len_utf8();
                    cluster_utf16 += next_ch.len_utf16();
                }
            }
        }

        loop {
            match chars.peek().copied() {
                Some((idx, '\u{200D}')) => {
                    chars.next();
                    cluster_end = idx + '\u{200D}'.len_utf8();
                    cluster_utf16 += 1;
                    if let Some((joined_idx, joined_ch)) = chars.next() {
                        cluster_end = joined_idx + joined_ch.len_utf8();
                        cluster_utf16 += joined_ch.len_utf16();
                    }
                }
                Some((idx, ch)) if is_grapheme_extender(ch) => {
                    chars.next();
                    cluster_end = idx + ch.len_utf8();
                    cluster_utf16 += ch.len_utf16();
                }
                _ => break,
            }
        }

        if cluster_end > max_utf8_bytes || used_utf16 + cluster_utf16 > max_utf16_units {
            break;
        }
        end_byte = cluster_end;
        used_utf16 += cluster_utf16;
    }

    &input[..end_byte]
}

fn split_valid_storage_extension(cleaned: &str) -> (&str, &str) {
    if let Some(dot) = cleaned.rfind('.') {
        if dot > 0 {
            let ext = &cleaned[dot + 1..];
            if !ext.is_empty() && ext.len() <= 16 && ext.bytes().all(|b| b.is_ascii_alphanumeric())
            {
                return (&cleaned[..dot], &cleaned[dot..]);
            }
        }
    }
    (cleaned, "")
}

/// Cross-platform canonical storage filename matching Swift `MediaPipeline.storageFileName(for:)`.
///
/// Replaces `/`, `:`, `\`, and control characters with `-`, trims surrounding whitespace/newlines,
/// preserves a valid 1–16 ASCII alphanumeric extension with its original case, strips leading dots
/// and whitespace from the stem, caps the total length to 255 UTF-8 bytes on grapheme boundaries,
/// and falls back to `"Original"` (+ extension) when the stem is empty.
pub fn storage_file_name(file_name: &str) -> String {
    let mut current = storage_file_name_once(file_name);
    let second = storage_file_name_once(&current);
    if second != current {
        current = second;
    }
    current
}

fn storage_file_name_once(file_name: &str) -> String {
    let replaced: String = file_name
        .chars()
        .map(|c| {
            if matches!(c, '/' | ':' | '\\') || c.is_control() {
                '-'
            } else {
                c
            }
        })
        .collect();
    let cleaned = replaced.trim();
    let (raw_stem, suffix) = split_valid_storage_extension(cleaned);
    let trimmed_stem = raw_stem
        .trim_start_matches(|c: char| c == '.' || c.is_whitespace())
        .trim_end();
    let max_stem_bytes = 255usize.saturating_sub(suffix.len());
    let bounded_stem = truncate_utf8_graphemes(trimmed_stem, max_stem_bytes, usize::MAX).trim_end();
    if bounded_stem.is_empty() {
        format!("Original{suffix}")
    } else {
        format!("{bounded_stem}{suffix}")
    }
}

fn is_windows_reserved_device_stem(stem: &str) -> bool {
    let prefix = stem.split('.').next().unwrap_or(stem).trim_end_matches(' ');
    let upper = prefix.to_ascii_uppercase();
    matches!(
        upper.as_str(),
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
    )
}

/// Deterministic Win32 local-disk component mapping derived strictly from the logical storage name
/// (`ORIGINALS_AND_IMPORT_SYNC_SPEC.md` §6.1).
///
/// This is applied ONLY to the local filesystem path inside `Originals/<UUID>/` on Windows and
/// NEVER modifies the logical synced `AssetRecord.file_name`.
pub fn windows_disk_storage_file_name(logical_name: &str, max_component_utf16: usize) -> String {
    let mut current = windows_disk_storage_file_name_once(logical_name, max_component_utf16);
    for _ in 0..2 {
        let next = windows_disk_storage_file_name_once(&current, max_component_utf16);
        if next == current {
            break;
        }
        current = next;
    }
    current
}

fn windows_disk_storage_file_name_once(logical_name: &str, max_component_utf16: usize) -> String {
    let base = storage_file_name(logical_name);
    let win_cleaned: String = base
        .chars()
        .map(|c| match c {
            '<' | '>' | '"' | '|' | '?' | '*' => '-',
            _ => c,
        })
        .collect();
    let (raw_stem, suffix) = split_valid_storage_extension(&win_cleaned);
    let mut stem = raw_stem
        .trim_start_matches(|c: char| c == '.' || c.is_whitespace())
        .trim_end_matches(['.', ' '])
        .to_string();
    if stem.is_empty() {
        stem = "Original".to_string();
    }
    if is_windows_reserved_device_stem(&stem) {
        stem.insert(0, '_');
    }

    let utf16_cap = max_component_utf16.max(32);
    let suffix_utf16 = suffix.encode_utf16().count();
    let max_stem_bytes = 255usize.saturating_sub(suffix.len());
    let max_stem_utf16 = utf16_cap.saturating_sub(suffix_utf16);
    let bounded =
        truncate_utf8_graphemes(&stem, max_stem_bytes, max_stem_utf16).trim_end_matches(['.', ' ']);
    let final_stem = if bounded.is_empty() {
        "Original".to_string()
    } else if is_windows_reserved_device_stem(bounded) {
        let mut prefixed = format!("_{bounded}");
        let rebounded = truncate_utf8_graphemes(&prefixed, max_stem_bytes, max_stem_utf16)
            .trim_end_matches(['.', ' '])
            .to_string();
        if rebounded.is_empty() {
            "Original".to_string()
        } else {
            prefixed = rebounded;
            prefixed
        }
    } else {
        bounded.to_string()
    };

    format!("{final_stem}{suffix}")
}

/// Returns true iff a directory entry name inside `Originals/<UUID>/` is a valid candidate
/// original file rather than hidden/lock/temporary/safe-save editor junk.
/// Matches Swift `MediaPipeline.isOriginalCandidate(name:)`.
pub fn is_original_candidate(name: &str) -> bool {
    if name.is_empty() || name.starts_with('.') || name.starts_with("~$") || name.ends_with('~') {
        return false;
    }
    let lower = name.to_ascii_lowercase();
    if lower.ends_with(".tmp") || lower.ends_with(".swp") {
        return false;
    }
    // Reject Apple / cross-platform safe-save temp suffix `\.sb-[0-9a-fA-F]{8}-[a-zA-Z0-9]{6}$`.
    let bytes = name.as_bytes();
    if bytes.len() >= 19 {
        let tail = &bytes[bytes.len() - 19..];
        if &tail[0..4] == b".sb-"
            && tail[4..12].iter().all(u8::is_ascii_hexdigit)
            && tail[12] == b'-'
            && tail[13..19].iter().all(u8::is_ascii_alphanumeric)
        {
            return false;
        }
    }
    true
}

#[derive(Debug, Clone, Default, Serialize, Deserialize, PartialEq, Eq)]
#[serde(rename_all = "camelCase")]
pub struct PermanentDeleteResult {
    #[serde(with = "crate::wire::swift_codec::upper_uuid_vec")]
    pub deleted_ids: Vec<Uuid>,
    pub deleted_count: usize,
    #[serde(with = "crate::wire::swift_codec::upper_uuid_vec")]
    pub skipped_non_trashed_ids: Vec<Uuid>,
    pub skipped_non_trashed_count: usize,
    pub not_found_count: usize,
}
