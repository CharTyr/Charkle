//! 8-kind `MediaPipeline`, configurable LRU cache with `pinnedOffline` protection,
//! and first-launch `SampleLibrarySeeder`.
//!
//! Mirrors `MediaPipeline.swift`, `MediaPipeline+Cache.swift`, and `SampleLibrarySeeder.swift`.

use std::collections::{HashMap, HashSet};
use std::fs::{self, File};
use std::io::Read;
use std::path::{Path, PathBuf};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant, UNIX_EPOCH};

use chrono::{DateTime, Utc};
use image::{DynamicImage, Rgba, RgbaImage};
use md5::Md5;
use sha2::{Digest, Sha256};
use url::Url;
use uuid::Uuid;

use crate::db::LibraryDatabase;
use crate::error::{CoreError, CoreResult};
use crate::media::artwork::{
    draw_rect_outline, fill_circle, fill_rect, parse_hex_rgb, MediaArtwork,
};
use crate::media::audio::analyze_audio;
use crate::media::color::ColorExtractor;
use crate::media::document::DocumentTextFormat;
use crate::media::document_parser::{parse_document_file, ParsedDocumentBundle};
use crate::media::douyin::{douyin_classification_tag, DouyinURLParser};
use crate::media::metadata::ImageMetadataExtractor;
use crate::media::resolvers::{
    GitHubRepoResolver, GitHubRepoURLParser, ResolvedSocialPost, SocialPostReference,
    SocialPostResolver, SocialPostURLParser, WebBookmarkResolver, WebURLParser,
};
use crate::media::video_platform::{VideoPlatformResolver, VideoPlatformURLParser};
use crate::media::xiaohongshu::XiaohongshuURLParser;
use crate::models::core::{
    AssetRecord, AssetRichMetadata, FolderRecord, LabColor, MediaKind, SocialMediaAttachmentKind,
    SocialPlatform, WebPageRichMetadata,
};
use crate::models::media::{CacheStats, CaptureInput, ThumbnailTier};
use crate::models::moodboard::{
    BoardLayoutMode, BoardNode, BoardNodeKind, BoardPoint, BoardRect, MoodboardDocument, NoteStyle,
};
use crate::traits::{
    LegacyDocumentTextProvider, NoopLegacyDocumentTextProvider, NoopShellThumbnailProvider,
    ShellThumbnailProvider, SiblingTrashProvider, WebPageSnapshotProvider,
};
use crate::wire::swift_codec::format_swift_uuid;

pub const MIN_CACHE_BUDGET_BYTES: i64 = 2 * 1024 * 1024 * 1024;
pub const MAX_CACHE_BUDGET_BYTES: i64 = 100 * 1024 * 1024 * 1024;
const CACHE_BUDGET_STATE_KEY: &str = "cacheBudgetBytes";
const PRESERVED_SIBLINGS_FILE_NAME: &str = ".charkle-preserved-siblings";
const EXTENSIONLESS_LEGACY_SUFFIX: &str = ".readable-originals-legacy";

pub type SiblingTrashHook = Arc<dyn Fn(&Path) -> CoreResult<()> + Send + Sync>;

/// Tracks monotonic timestamps of recent Charkle-initiated writes into `Originals/`
/// so external-edit watchers and refresh logic ignore self-writes within the suppression window.
#[derive(Clone, Default)]
pub struct RecentInternalWrites {
    timestamps: Arc<Mutex<HashMap<Uuid, Instant>>>,
}

impl RecentInternalWrites {
    pub fn stamp(&self, id: Uuid) {
        let now = Instant::now();
        let mut guard = self.timestamps.lock().unwrap_or_else(|e| e.into_inner());
        if guard.len() > 512 {
            guard.retain(|_, ts| now.saturating_duration_since(*ts) < Duration::from_secs(120));
        }
        guard.insert(id, now);
    }

    pub fn contains(&self, id: Uuid, within: Duration) -> bool {
        let now = Instant::now();
        let guard = self.timestamps.lock().unwrap_or_else(|e| e.into_inner());
        guard
            .get(&id)
            .is_some_and(|ts| now.saturating_duration_since(*ts) <= within)
    }

    pub fn clear(&self, id: Uuid) {
        let mut guard = self.timestamps.lock().unwrap_or_else(|e| e.into_inner());
        guard.remove(&id);
    }
}

#[derive(Debug, Clone)]
pub struct FileDigests {
    pub sha256: String,
    pub md5: String,
    pub bytes: i64,
}

#[derive(Debug, Clone)]
pub struct MediaImportResult {
    pub asset: AssetRecord,
    pub original_path: PathBuf,
}

#[derive(Debug, Clone)]
pub struct OriginalEntry {
    pub id: Uuid,
    pub path: PathBuf,
    pub bytes: i64,
}

#[derive(Debug, Clone)]
struct StoredOriginalLocation {
    id: Uuid,
    path: PathBuf,
    is_directory: bool,
}

/// Manages local media storage (`Originals/`, `Thumbnails/`, `Previews/`, `ClipThumbnails/`,
/// `Staging/`), thumbnail generation, metadata extraction, rich URL resolution, and LRU eviction.
#[derive(Clone)]
pub struct MediaPipeline {
    pub directory: PathBuf,
    pub originals: PathBuf,
    pub staging: PathBuf,
    thumbnails: PathBuf,
    previews: PathBuf,
    clip_thumbnails: PathBuf,
    shell_thumb: Arc<dyn ShellThumbnailProvider>,
    web_snapshotter: Option<Arc<dyn WebPageSnapshotProvider>>,
    legacy_doc_provider: Arc<dyn LegacyDocumentTextProvider>,
    original_mutations: Arc<Mutex<()>>,
    recent_internal_writes: RecentInternalWrites,
    cache_leases: crate::media::OriginalCacheLeases,
    sibling_trash: SiblingTrashHook,
}

impl MediaPipeline {
    pub fn new(directory: impl Into<PathBuf>) -> CoreResult<Self> {
        Self::with_shell_thumbnail_provider(directory, Arc::new(NoopShellThumbnailProvider))
    }

    pub fn with_shell_thumbnail_provider(
        directory: impl Into<PathBuf>,
        shell_thumb: Arc<dyn ShellThumbnailProvider>,
    ) -> CoreResult<Self> {
        let directory = directory.into();
        let originals = directory.join("Originals");
        let thumbnails = directory.join("Thumbnails");
        let previews = directory.join("Previews");
        let clip_thumbnails = directory.join("ClipThumbnails");
        let staging = directory.join("Staging");
        for dir in [
            &originals,
            &thumbnails,
            &previews,
            &clip_thumbnails,
            &staging,
        ] {
            fs::create_dir_all(dir)?;
        }
        // Zero and delete any ephemeral Netscape cookie files orphaned by an abnormal crash.
        let swept = crate::media::sweep_stale_ephemeral_cookie_files(&staging);
        if swept > 0 {
            tracing::info!(
                swept,
                "Purged stale ephemeral video cookie files on startup"
            );
        }
        Ok(Self {
            directory,
            originals,
            staging,
            thumbnails,
            previews,
            clip_thumbnails,
            shell_thumb,
            web_snapshotter: None,
            legacy_doc_provider: Arc::new(NoopLegacyDocumentTextProvider),
            original_mutations: Arc::new(Mutex::new(())),
            recent_internal_writes: RecentInternalWrites::default(),
            cache_leases: crate::media::OriginalCacheLeases::new(),
            sibling_trash: Arc::new(remove_if_present),
        })
    }

    /// Returns the shared memory cache-lease registry protecting active exports/playback/clipboard
    /// items from LRU cache eviction.
    pub fn cache_leases(&self) -> &crate::media::OriginalCacheLeases {
        &self.cache_leases
    }

    /// Acquires an RAII eviction-protection lease for `asset_ids`.
    pub fn lease_originals(
        &self,
        asset_ids: impl IntoIterator<Item = Uuid>,
    ) -> crate::media::OriginalCacheLease {
        self.cache_leases.begin(asset_ids)
    }

    /// Attaches a platform-specific recoverable trash handler for Save As sibling files during
    /// explicit asset deletion (defaults to local file removal on Android/Linux).
    pub fn with_sibling_trash(mut self, hook: SiblingTrashHook) -> Self {
        self.sibling_trash = hook;
        self
    }

    /// Attaches a `SiblingTrashProvider` trait implementation for Save As sibling disposal.
    pub fn with_sibling_trash_provider(mut self, provider: Arc<dyn SiblingTrashProvider>) -> Self {
        self.sibling_trash =
            Arc::new(move |path: &Path| provider.trash_file(path).map_err(CoreError::Media));
        self
    }

    /// Creates an isolated staging `MediaPipeline` inheriting shell thumbnail and legacy document
    /// providers for rendering externally edited originals before atomic commit.
    pub fn make_staging_pipeline(&self, dir: impl Into<PathBuf>) -> CoreResult<Self> {
        let mut staged = Self::with_shell_thumbnail_provider(dir, Arc::clone(&self.shell_thumb))?;
        staged.web_snapshotter = self.web_snapshotter.clone();
        staged.legacy_doc_provider = Arc::clone(&self.legacy_doc_provider);
        staged.sibling_trash = Arc::clone(&self.sibling_trash);
        Ok(staged)
    }

    pub fn recent_internal_writes(&self) -> &RecentInternalWrites {
        &self.recent_internal_writes
    }

    /// Attaches an optional offscreen browser snapshot provider (Tier 2 web bookmark fallback).
    pub fn with_web_snapshotter(mut self, provider: Arc<dyn WebPageSnapshotProvider>) -> Self {
        self.web_snapshotter = Some(provider);
        self
    }

    pub fn web_snapshotter(&self) -> Option<&dyn WebPageSnapshotProvider> {
        self.web_snapshotter.as_deref()
    }

    /// Attaches an optional OS-specific legacy Office document text provider (Win32 `IFilter`).
    pub fn with_legacy_document_provider(
        mut self,
        provider: Arc<dyn LegacyDocumentTextProvider>,
    ) -> Self {
        self.legacy_doc_provider = provider;
        self
    }

    pub fn legacy_document_provider(&self) -> &dyn LegacyDocumentTextProvider {
        self.legacy_doc_provider.as_ref()
    }

    pub fn thumbnail_path(&self, id: Uuid, tier: ThumbnailTier) -> PathBuf {
        let dir = match tier {
            ThumbnailTier::Grid520 => &self.thumbnails,
            ThumbnailTier::Preview1400 => &self.previews,
        };
        dir.join(format!("{}.jpg", format_swift_uuid(&id)))
    }

    /// Sidecar alpha-preserving PNG thumbnail path written alongside `.jpg` when a source image
    /// or design file contains real transparency, preventing baked white borders in dark mode
    /// while preserving `.jpg` compatibility for cross-platform sync.
    pub fn alpha_thumbnail_path(&self, id: Uuid, tier: ThumbnailTier) -> PathBuf {
        let dir = match tier {
            ThumbnailTier::Grid520 => &self.thumbnails,
            ThumbnailTier::Preview1400 => &self.previews,
        };
        dir.join(format!("{}.png", format_swift_uuid(&id)))
    }

    pub fn thumbnail_url(&self, id: Uuid, tier: ThumbnailTier) -> Option<PathBuf> {
        let path = self.thumbnail_path(id, tier);
        path.is_file().then_some(path)
    }

    /// Returns the preferred local display thumbnail path (`.png` when alpha-preserved, else `.jpg`).
    pub fn display_thumbnail_url(&self, id: Uuid, tier: ThumbnailTier) -> Option<PathBuf> {
        let alpha_path = self.alpha_thumbnail_path(id, tier);
        if alpha_path.is_file() {
            return Some(alpha_path);
        }
        self.thumbnail_url(id, tier)
    }

    /// Returns `true` if `file_name` has an extension capable of carrying alpha transparency.
    pub fn may_have_alpha_extension(file_name: &str) -> bool {
        let ext = Path::new(file_name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        matches!(
            ext.as_str(),
            "png" | "svg" | "webp" | "gif" | "apng" | "ico" | "tif" | "tiff"
        )
    }

    /// Lazily generates alpha-preserving `.png` thumbnails for an already-imported local asset
    /// when its original carries real transparency, recovering dark-mode alpha without re-import.
    pub fn ensure_alpha_thumbnail(
        &self,
        asset: &AssetRecord,
        tier: ThumbnailTier,
    ) -> Option<PathBuf> {
        let existing_png = self.alpha_thumbnail_path(asset.id, tier);
        if existing_png.is_file() {
            return Some(existing_png);
        }
        if !matches!(
            asset.media_kind,
            MediaKind::Image | MediaKind::AnimatedImage | MediaKind::DesignFile
        ) || !Self::may_have_alpha_extension(&asset.file_name)
        {
            return None;
        }
        let original = self.cached_original(asset)?;
        const MAX_LAZY_ALPHA_BYTES: u64 = 20 * 1024 * 1024;
        if fs::metadata(&original).ok()?.len() > MAX_LAZY_ALPHA_BYTES {
            return None;
        }
        let raw_bytes = fs::read(&original).ok()?;
        let ext = Path::new(&asset.file_name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        let decoded = if ext == "svg" {
            MediaArtwork::render_svg(&raw_bytes, 1400)?
        } else {
            image::load_from_memory(&raw_bytes).ok()?
        };
        if !MediaArtwork::has_transparency(&decoded) {
            return None;
        }
        let grid_max_side = ThumbnailTier::Grid520.max_side();
        let grid = MediaArtwork::resize(&decoded, grid_max_side);
        if MediaArtwork::has_transparency(&grid) {
            if let Ok(grid_png) = MediaArtwork::encode_png(&grid) {
                let _ = write_atomic(
                    &self.alpha_thumbnail_path(asset.id, ThumbnailTier::Grid520),
                    &grid_png,
                );
            }
        }
        if decoded.width().max(decoded.height()) > grid_max_side {
            let preview = MediaArtwork::resize(&decoded, ThumbnailTier::Preview1400.max_side());
            if MediaArtwork::has_transparency(&preview) {
                if let Ok(preview_png) = MediaArtwork::encode_png(&preview) {
                    let _ = write_atomic(
                        &self.alpha_thumbnail_path(asset.id, ThumbnailTier::Preview1400),
                        &preview_png,
                    );
                }
            }
        }
        let requested = self.alpha_thumbnail_path(asset.id, tier);
        if requested.is_file() {
            return Some(requested);
        }
        let grid_fallback = self.alpha_thumbnail_path(asset.id, ThumbnailTier::Grid520);
        grid_fallback.is_file().then_some(grid_fallback)
    }

    pub fn clip_thumbnail_dir(&self, asset_id: Uuid) -> PathBuf {
        self.clip_thumbnails.join(format_swift_uuid(&asset_id))
    }

    pub fn clip_thumbnail_path(&self, asset_id: Uuid, clip_id: Uuid) -> PathBuf {
        self.clip_thumbnail_dir(asset_id)
            .join(format!("{}.jpg", format_swift_uuid(&clip_id)))
    }

    pub fn clip_thumbnail_url(&self, asset_id: Uuid, clip_id: Uuid) -> Option<PathBuf> {
        let path = self.clip_thumbnail_path(asset_id, clip_id);
        path.is_file().then_some(path)
    }

    /// Writes a bounded keyframe thumbnail (`<= 480px` longest side) for a video clip annotation.
    pub fn write_clip_thumbnail(
        &self,
        asset_id: Uuid,
        clip_id: Uuid,
        image: &DynamicImage,
    ) -> CoreResult<PathBuf> {
        let dir = self.clip_thumbnail_dir(asset_id);
        fs::create_dir_all(&dir)?;
        let resized = MediaArtwork::resize(image, 480);
        let jpeg = MediaArtwork::encode_jpeg(&resized, 84)?;
        let path = self.clip_thumbnail_path(asset_id, clip_id);
        write_atomic(&path, &jpeg)?;
        Ok(path)
    }

    pub fn remove_clip_thumbnail(&self, asset_id: Uuid, clip_id: Uuid) -> CoreResult<()> {
        let path = self.clip_thumbnail_path(asset_id, clip_id);
        remove_if_present(&path)?;
        let dir = self.clip_thumbnail_dir(asset_id);
        if dir.is_dir() && fs::read_dir(&dir).is_ok_and(|mut it| it.next().is_none()) {
            let _ = fs::remove_dir(&dir);
        }
        Ok(())
    }

    pub fn remove_all_clip_thumbnails(&self, asset_id: Uuid) -> CoreResult<()> {
        let dir = self.clip_thumbnail_dir(asset_id);
        match fs::remove_dir_all(&dir) {
            Ok(()) => Ok(()),
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => Ok(()),
            Err(err) => Err(err.into()),
        }
    }

    /// Splits a raw filename into sanitized `(stem, extension_suffix)` (e.g. `("Report", ".pdf")`),
    /// mirroring Swift `MediaPipeline.storageNameParts(_:)`.
    pub fn storage_name_parts(file_name: &str) -> (String, String) {
        let cleaned_owned: String = file_name
            .chars()
            .map(|c| {
                if matches!(c, '/' | ':' | '\\') || c.is_control() {
                    '-'
                } else {
                    c
                }
            })
            .collect();
        let cleaned = cleaned_owned.trim();

        let mut stem = cleaned;
        let mut suffix = String::new();
        if let Some(dot) = cleaned.rfind('.') {
            if dot > 0 {
                let ext = &cleaned[dot + 1..];
                if !ext.is_empty()
                    && ext.len() <= 16
                    && ext.bytes().all(|b| b.is_ascii_alphanumeric())
                {
                    stem = &cleaned[..dot];
                    suffix = format!(".{ext}");
                }
            }
        }
        stem = stem.trim_start_matches(|c: char| c == '.' || c.is_whitespace());
        let stem_str = if stem.is_empty() { "Original" } else { stem };
        (stem_str.to_string(), suffix)
    }

    /// Computes the canonical readable storage filename inside `Originals/<UUID>/`,
    /// mirroring `MediaPipeline.storageFileName(for:)` in Swift.
    pub fn storage_file_name(file_name: &str) -> String {
        let (stem, suffix) = Self::storage_name_parts(file_name);
        let remaining = 255usize.saturating_sub(suffix.len());
        if !stem.is_empty() && stem.len() <= remaining {
            return format!("{stem}{suffix}");
        }
        let bounded = truncate_utf8_graphemes(&stem, remaining);
        if bounded.is_empty() {
            format!("Original{suffix}")
        } else {
            format!("{bounded}{suffix}")
        }
    }

    /// Computes the target readable `fileName` when manually renaming an asset from its title,
    /// preserving the current extension's original case.
    pub fn original_file_name_for_title(current_file_name: &str, to_title: &str) -> String {
        let ext = Path::new(current_file_name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("");
        if ext.is_empty() {
            Self::storage_file_name(to_title)
        } else {
            Self::storage_file_name(&format!("{to_title}.{ext}"))
        }
    }

    /// Returns `false` for hidden files, Office lock files, backup files, and safe-save temporaries.
    pub fn is_original_candidate(name: &str) -> bool {
        if name.is_empty() || name.starts_with('.') || name.starts_with("~$") || name.ends_with('~')
        {
            return false;
        }
        let lower = name.to_ascii_lowercase();
        if lower.ends_with(".tmp") || lower.ends_with(".swp") {
            return false;
        }
        !has_safe_save_temp_suffix(name)
    }

    /// Maps a filesystem path directly inside `Originals/<UUID>/<candidate>` to its asset UUID.
    /// Handles both POSIX `/` and Windows `\` / `\\?\` prefixes cleanly.
    pub fn original_edit_asset_id(path: &Path, originals_dir: &Path) -> Option<Uuid> {
        fn normalize_for_watch(p: &Path) -> String {
            let raw = p.to_string_lossy().replace('\\', "/");
            let stripped = raw
                .strip_prefix("//?/UNC/")
                .map(|rest| format!("//{rest}"))
                .or_else(|| raw.strip_prefix("//?/").map(str::to_string))
                .unwrap_or(raw);
            stripped.trim_end_matches('/').to_string()
        }

        let root_norm = normalize_for_watch(originals_dir);
        let path_norm = normalize_for_watch(path);
        let is_win_style = cfg!(windows)
            || (root_norm.len() >= 3
                && root_norm.as_bytes()[0].is_ascii_alphabetic()
                && root_norm.as_bytes()[1] == b':'
                && root_norm.as_bytes()[2] == b'/')
            || root_norm.starts_with("//");
        let prefix = format!("{root_norm}/");
        let rest = if is_win_style {
            let root_lower = prefix.to_ascii_lowercase();
            let path_lower = path_norm.to_ascii_lowercase();
            if path_lower.starts_with(&root_lower) {
                &path_norm[prefix.len()..]
            } else {
                return None;
            }
        } else {
            path_norm.strip_prefix(&prefix)?
        };
        let mut parts = rest.split('/');
        let first = parts.next()?;
        let second = parts.next()?;
        if parts.next().is_some() || !Self::is_original_candidate(second) {
            return None;
        }
        Uuid::parse_str(first).ok()
    }

    fn is_regular_file_no_follow(path: &Path) -> bool {
        fs::symlink_metadata(path).is_ok_and(|m| m.file_type().is_file())
    }

    fn is_real_dir_no_follow(path: &Path) -> bool {
        fs::symlink_metadata(path).is_ok_and(|m| m.file_type().is_dir())
    }

    /// Maps a logical filename to its local disk component inside `Originals/<UUID>/`.
    /// On Windows, applies deterministic Win32 constraints (illegal characters, trailing
    /// dots/spaces, DOS reserved device stems, and MAX_PATH-safe length cap) without ever
    /// modifying the logical synced `AssetRecord.file_name`.
    pub fn disk_storage_file_name(&self, file_name: &str) -> String {
        #[cfg(windows)]
        {
            let root_utf16 = self.originals.to_string_lossy().encode_utf16().count();
            let budget = 240usize.saturating_sub(root_utf16 + 1 + 36 + 1).max(64);
            crate::models::core::windows_disk_storage_file_name(file_name, budget)
        }
        #[cfg(not(windows))]
        {
            Self::storage_file_name(file_name)
        }
    }

    pub fn original_directory(&self, id: Uuid) -> PathBuf {
        self.originals.join(format_swift_uuid(&id))
    }

    pub fn original_path(&self, asset: &AssetRecord) -> PathBuf {
        self.original_directory(asset.id)
            .join(self.disk_storage_file_name(&asset.file_name))
    }

    pub fn legacy_original_path(&self, id: Uuid, file_name: &str) -> PathBuf {
        let ext = Path::new(file_name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        let safe: String = ext
            .chars()
            .filter(|c| c.is_ascii_alphanumeric())
            .take(16)
            .collect();
        let id_str = format_swift_uuid(&id);
        let legacy_name = if safe.is_empty() {
            id_str
        } else {
            format!("{id_str}.{safe}")
        };
        self.originals.join(legacy_name)
    }

    fn preserved_sibling_list_path(dir: &Path) -> PathBuf {
        dir.join(PRESERVED_SIBLINGS_FILE_NAME)
    }

    /// Reads `.charkle-preserved-siblings` inside `dir`.
    /// Returns `Some(empty)` when absent, and `None` when present but unreadable/corrupt
    /// (causing resolution to skip the directory rather than mistaking a Save As copy for the original).
    fn preserved_sibling_names(dir: &Path) -> Option<HashSet<String>> {
        let list = Self::preserved_sibling_list_path(dir);
        match fs::symlink_metadata(&list) {
            Err(err) if err.kind() == std::io::ErrorKind::NotFound => return Some(HashSet::new()),
            Err(_) => return None,
            Ok(_) => {}
        }
        let data = fs::read(&list).ok()?;
        let names: Vec<String> = serde_json::from_slice(&data).ok()?;
        Some(names.into_iter().map(|s| s.to_lowercase()).collect())
    }

    fn regular_files_in_dir(dir: &Path) -> Vec<PathBuf> {
        let Ok(entries) = fs::read_dir(dir) else {
            return Vec::new();
        };
        entries
            .flatten()
            .map(|e| e.path())
            .filter(|p| Self::is_regular_file_no_follow(p))
            .collect()
    }

    fn original_files_in_dir(dir: &Path) -> Vec<PathBuf> {
        let Some(preserved) = Self::preserved_sibling_names(dir) else {
            return Vec::new();
        };
        Self::regular_files_in_dir(dir)
            .into_iter()
            .filter(|p| {
                p.file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(|name| !preserved.contains(&name.to_lowercase()))
            })
            .collect()
    }

    fn is_unpreserved_original(path: &Path) -> bool {
        if !Self::is_regular_file_no_follow(path) {
            return false;
        }
        let Some(parent) = path.parent() else {
            return false;
        };
        if !Self::is_real_dir_no_follow(parent) {
            return false;
        }
        let Some(preserved) = Self::preserved_sibling_names(parent) else {
            return false;
        };
        let Some(name) = path.file_name().and_then(|n| n.to_str()) else {
            return false;
        };
        !preserved.contains(&name.to_lowercase())
    }

    fn resolve_original_from_files(
        files: &[PathBuf],
        expected_name: Option<&str>,
    ) -> Option<PathBuf> {
        if let Some(expected) = expected_name {
            if let Some(exact) = files
                .iter()
                .find(|p| p.file_name().and_then(|n| n.to_str()) == Some(expected))
            {
                return Some(exact.clone());
            }
            #[cfg(windows)]
            if let Some(ci) = files.iter().find(|p| {
                p.file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(|n| n.eq_ignore_ascii_case(expected))
            }) {
                return Some(ci.clone());
            }
        }
        let candidates: Vec<&PathBuf> = files
            .iter()
            .filter(|p| {
                p.file_name()
                    .and_then(|n| n.to_str())
                    .is_some_and(Self::is_original_candidate)
            })
            .collect();
        if candidates.len() <= 1 {
            return candidates.first().map(|p| (*p).clone());
        }
        candidates
            .into_iter()
            .max_by(|a, b| {
                let ma = file_mtime_key(a);
                let mb = file_mtime_key(b);
                let na = a.file_name().and_then(|n| n.to_str()).unwrap_or("");
                let nb = b.file_name().and_then(|n| n.to_str()).unwrap_or("");
                ma.cmp(&mb).then_with(|| na.cmp(nb))
            })
            .cloned()
    }

    fn legacy_flat_file_for_id(&self, id: Uuid) -> Option<PathBuf> {
        let target_stem = format_swift_uuid(&id);
        let entries = fs::read_dir(&self.originals).ok()?;
        let mut matches = Vec::new();
        for entry in entries.flatten() {
            let p = entry.path();
            if Self::is_regular_file_no_follow(&p)
                && p.file_stem()
                    .and_then(|s| s.to_str())
                    .is_some_and(|stem| stem.eq_ignore_ascii_case(&target_stem))
            {
                matches.push(p);
            }
        }
        matches.sort();
        matches.into_iter().next()
    }

    fn stored_original_locations(&self) -> CoreResult<Vec<StoredOriginalLocation>> {
        let mut out = Vec::new();
        for entry in fs::read_dir(&self.originals)? {
            let entry = entry?;
            let path = entry.path();
            let Ok(meta) = fs::symlink_metadata(&path) else {
                continue;
            };
            if meta.file_type().is_dir() {
                if let Some(name) = path.file_name().and_then(|n| n.to_str()) {
                    if let Ok(id) = Uuid::parse_str(name) {
                        out.push(StoredOriginalLocation {
                            id,
                            path,
                            is_directory: true,
                        });
                    }
                }
            } else if meta.file_type().is_file() {
                if let Some(stem) = path.file_stem().and_then(|s| s.to_str()) {
                    if let Ok(id) = Uuid::parse_str(stem) {
                        out.push(StoredOriginalLocation {
                            id,
                            path,
                            is_directory: false,
                        });
                    }
                }
            }
        }
        Ok(out)
    }

    /// Read-only resolution of an asset's local cached original:
    /// 1) Exact readable path `Originals/<UUID>/<storageFileName>` (unpreserved regular file)
    /// 2) Exact legacy flat path `Originals/<UUID>[.<ext>]`
    /// 3) Valid candidate inside `Originals/<UUID>/` (newest by `(mtime, filename)`)
    /// 4) Legacy flat file whose stem matches `<UUID>`
    pub fn cached_original(&self, asset: &AssetRecord) -> Option<PathBuf> {
        let exact = self.original_path(asset);
        if Self::is_unpreserved_original(&exact) {
            return Some(exact);
        }
        let legacy = self.legacy_original_path(asset.id, &asset.file_name);
        if Self::is_regular_file_no_follow(&legacy) {
            return Some(legacy);
        }
        let dir = self.original_directory(asset.id);
        if Self::is_real_dir_no_follow(&dir) {
            let files = Self::original_files_in_dir(&dir);
            if let Some(found) = Self::resolve_original_from_files(&files, None) {
                return Some(found);
            }
        }
        self.legacy_flat_file_for_id(asset.id)
    }

    /// Returns lowercased filenames of other entries inside `Originals/<UUID>/` excluding the
    /// currently resolved original, used to prevent remote rename collision names from colliding
    /// with local sibling files.
    pub fn original_sibling_names(&self, asset: &AssetRecord) -> HashSet<String> {
        let _guard = self
            .original_mutations
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let original_name = self
            .cached_original(asset)
            .and_then(|p| p.file_name().and_then(|n| n.to_str()).map(str::to_string));
        let dir = self.original_directory(asset.id);
        let Ok(entries) = fs::read_dir(&dir) else {
            return HashSet::new();
        };
        let mut out = HashSet::new();
        for entry in entries.flatten() {
            if let Some(name) = entry.file_name().to_str() {
                if original_name.as_deref() != Some(name) {
                    out.insert(name.to_lowercase());
                }
            }
        }
        out
    }

    fn prepare_original_directory(&self, directory: &Path) -> CoreResult<Option<PathBuf>> {
        let mut displaced_legacy = None;
        // An extensionless legacy original occupies `Originals/<UUID>` directly.
        // Move it to `<UUID>.readable-originals-legacy` first so any interruption keeps it discoverable.
        if Self::is_regular_file_no_follow(directory) {
            let dir_name = directory
                .file_name()
                .and_then(|n| n.to_str())
                .ok_or_else(|| {
                    CoreError::Io(std::io::Error::new(
                        std::io::ErrorKind::InvalidInput,
                        "Invalid original directory name",
                    ))
                })?;
            let backup = self
                .originals
                .join(format!("{dir_name}{EXTENSIONLESS_LEGACY_SUFFIX}"));
            fs::rename(directory, &backup)?;
            displaced_legacy = Some(backup);
        }
        fs::create_dir_all(directory)?;
        if !Self::is_real_dir_no_follow(directory) {
            return Err(CoreError::Io(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "Original directory path is not a directory",
            )));
        }
        Ok(displaced_legacy)
    }

    /// Renames an asset's locally cached original without ever overwriting a different file at
    /// the destination path.
    pub fn rename_cached_original(&self, from: &AssetRecord, to: &AssetRecord) -> CoreResult<()> {
        let _guard = self
            .original_mutations
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        let Some(source) = self.cached_original(from) else {
            return Ok(());
        };
        let destination = self.original_path(to);
        if source == destination {
            return Ok(());
        }
        let directory = self.original_directory(from.id);
        let source_is_extensionless_legacy = source == directory;
        let displaced = self.prepare_original_directory(&directory)?;
        let actual_source = if source_is_extensionless_legacy {
            displaced.unwrap_or(source)
        } else {
            source
        };
        if fs::symlink_metadata(&destination).is_ok()
            && !is_same_file_entry(&actual_source, &destination)
        {
            return Err(CoreError::Io(std::io::Error::new(
                std::io::ErrorKind::AlreadyExists,
                format!("目标原文件已存在：{}", destination.display()),
            )));
        }
        self.recent_internal_writes.stamp(from.id);
        fs::rename(&actual_source, &destination)?;
        Ok(())
    }

    pub fn install_original(
        &self,
        source: &Path,
        asset: &AssetRecord,
        move_source: bool,
    ) -> CoreResult<PathBuf> {
        let destination = self.original_path(asset);
        if source == destination
            || (Self::is_regular_file_no_follow(&destination)
                && is_same_file_entry(source, &destination))
        {
            return Ok(destination);
        }
        let staged_copy = if move_source {
            None
        } else {
            let tmp = self.staging.join(format_swift_uuid(&Uuid::new_v4()));
            fs::copy(source, &tmp)?;
            Some(tmp)
        };
        let temporary = staged_copy.as_deref().unwrap_or(source);

        let install_res = {
            let _guard = self
                .original_mutations
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            let previous = self.cached_original(asset);
            let directory = self.original_directory(asset.id);
            self.recent_internal_writes.stamp(asset.id);

            if Self::is_regular_file_no_follow(&destination)
                && !Self::is_unpreserved_original(&destination)
            {
                Err(CoreError::Io(std::io::Error::new(
                    std::io::ErrorKind::AlreadyExists,
                    format!("目标位置存在已保留副本：{}", destination.display()),
                )))
            } else {
                let source_is_extensionless_legacy = move_source
                    && (temporary == directory || is_same_file_entry(temporary, &directory));
                let displaced_legacy = self.prepare_original_directory(&directory)?;
                let install_source = if source_is_extensionless_legacy {
                    displaced_legacy.as_deref().unwrap_or(temporary)
                } else {
                    temporary
                };
                replace_file_atomic(install_source, &destination)?;
                if let Some(ref displaced) = displaced_legacy {
                    if displaced != &destination {
                        let _ = remove_if_present(displaced);
                    }
                }
                if let Some(ref prev) = previous {
                    if prev != &directory && prev != &destination {
                        let _ = remove_if_present(prev);
                    }
                }
                Ok(destination)
            }
        };

        if install_res.is_err() {
            if let Some(tmp) = staged_copy {
                let _ = fs::remove_file(tmp);
            }
        }
        install_res
    }

    /// Migrates legacy flat originals (`Originals/<UUID>[.<ext>]`) into readable UUID subdirectories
    /// (`Originals/<UUID>/<storageFileName>`) without modifying DB records, hashes, or sync ops.
    /// Returns `(moved, failed)`.
    pub fn migrate_legacy_originals(&self, assets: &[(Uuid, String)]) -> (usize, usize) {
        let Ok(locations) = self.stored_original_locations() else {
            return (0, 1);
        };
        let mut legacy_by_id: HashMap<Uuid, PathBuf> = HashMap::new();
        for loc in locations {
            if !loc.is_directory {
                legacy_by_id.entry(loc.id).or_insert(loc.path);
            }
        }
        let mut moved = 0usize;
        let mut failed = 0usize;
        for (id, file_name) in assets {
            let outcome: CoreResult<bool> = (|| {
                let _guard = self
                    .original_mutations
                    .lock()
                    .unwrap_or_else(|e| e.into_inner());
                let exact_legacy = self.legacy_original_path(*id, file_name);
                let source = if Self::is_regular_file_no_follow(&exact_legacy) {
                    exact_legacy
                } else if let Some(flat) = legacy_by_id.get(id) {
                    if Self::is_regular_file_no_follow(flat) {
                        flat.clone()
                    } else {
                        return Ok(false);
                    }
                } else {
                    return Ok(false);
                };

                let id_str = format_swift_uuid(id);
                let directory = self.original_directory(*id);
                let destination = directory.join(self.disk_storage_file_name(file_name));
                self.recent_internal_writes.stamp(*id);
                let displaced_legacy = self.prepare_original_directory(&directory)?;
                let legacy = if source.file_name().and_then(|n| n.to_str()) == Some(id_str.as_str())
                {
                    displaced_legacy.unwrap_or(source)
                } else {
                    source
                };

                if Self::is_regular_file_no_follow(&destination) {
                    if !Self::is_unpreserved_original(&destination) {
                        return Err(CoreError::Io(std::io::Error::new(
                            std::io::ErrorKind::AlreadyExists,
                            format!("目标位置存在已保留副本：{}", destination.display()),
                        )));
                    }
                    fs::remove_file(&legacy)?;
                    return Ok(false);
                }
                if fs::symlink_metadata(&destination).is_ok() {
                    return Err(CoreError::Io(std::io::Error::new(
                        std::io::ErrorKind::AlreadyExists,
                        format!("目标路径已被占用：{}", destination.display()),
                    )));
                }
                fs::rename(&legacy, &destination)?;
                Ok(true)
            })();
            match outcome {
                Ok(true) => moved += 1,
                Ok(false) => {}
                Err(_) => failed += 1,
            }
        }
        (moved, failed)
    }

    /// Removes a single evicted cached original. If candidate Save As sibling files coexist in
    /// `Originals/<UUID>/`, atomically records their lowercased names in `.charkle-preserved-siblings`
    /// before removing the original so later resolution never confuses them with the original.
    pub fn remove_original_entry(&self, path: &Path) -> CoreResult<()> {
        let _guard = self
            .original_mutations
            .lock()
            .unwrap_or_else(|e| e.into_inner());
        if !Self::is_regular_file_no_follow(path) {
            return Err(CoreError::Io(std::io::Error::new(
                std::io::ErrorKind::NotFound,
                format!("原文件不存在：{}", path.display()),
            )));
        }
        let parent = path.parent().ok_or_else(|| {
            CoreError::Io(std::io::Error::new(
                std::io::ErrorKind::InvalidInput,
                "Original path has no parent",
            ))
        })?;
        let is_in_original_dir = parent
            .parent()
            .is_some_and(|gp| gp == self.originals || is_same_file_entry(gp, &self.originals));
        let parent_uuid = parent
            .file_name()
            .and_then(|n| n.to_str())
            .and_then(|s| Uuid::parse_str(s).ok());

        if is_in_original_dir {
            if let Some(id) = parent_uuid {
                self.recent_internal_writes.stamp(id);
                if !Self::is_unpreserved_original(path) {
                    return Err(CoreError::Io(std::io::Error::new(
                        std::io::ErrorKind::NotFound,
                        format!("原文件已被排除或不存在：{}", path.display()),
                    )));
                }
                let target_name = path.file_name().and_then(|n| n.to_str()).unwrap_or("");
                let mut siblings = Vec::new();
                for entry in fs::read_dir(parent)? {
                    let entry = entry?;
                    if let Some(name) = entry.file_name().to_str() {
                        let is_target = if cfg!(windows) {
                            name.to_lowercase() == target_name.to_lowercase()
                        } else {
                            name == target_name
                        };
                        if !is_target && Self::is_original_candidate(name) {
                            siblings.push(name.to_string());
                        }
                    }
                }
                if !siblings.is_empty() {
                    let mut preserved = Self::preserved_sibling_names(parent).unwrap_or_default();
                    for sibling in &siblings {
                        preserved.insert(sibling.to_lowercase());
                    }
                    let mut sorted: Vec<String> = preserved.into_iter().collect();
                    sorted.sort();
                    let bytes = serde_json::to_vec(&sorted)?;
                    write_atomic(&Self::preserved_sibling_list_path(parent), &bytes)?;
                }
                remove_if_present(path)?;
                if siblings.is_empty() {
                    Self::remove_original_directory_if_only_junk(parent)?;
                }
                return Ok(());
            }
        }

        if let Some(id) = path
            .file_stem()
            .and_then(|s| s.to_str())
            .and_then(|s| Uuid::parse_str(s).ok())
        {
            self.recent_internal_writes.stamp(id);
        }
        remove_if_present(path)?;
        Ok(())
    }

    fn remove_original_directory_if_only_junk(dir: &Path) -> CoreResult<()> {
        let entries: Vec<PathBuf> = fs::read_dir(dir)?
            .filter_map(|e| e.ok().map(|entry| entry.path()))
            .collect();
        let all_junk = entries.iter().all(|p| {
            p.file_name()
                .and_then(|n| n.to_str())
                .is_none_or(|name| !Self::is_original_candidate(name))
        });
        if !all_junk {
            return Ok(());
        }
        for entry in &entries {
            if !Self::is_real_dir_no_follow(entry) {
                remove_if_present(entry)?;
            }
        }
        // Non-recursive remove_dir preserves nested user directories or concurrent Save As files.
        match fs::remove_dir(dir) {
            Ok(()) => Ok(()),
            Err(err)
                if matches!(
                    err.kind(),
                    std::io::ErrorKind::NotFound
                        | std::io::ErrorKind::DirectoryNotEmpty
                        | std::io::ErrorKind::AlreadyExists
                ) =>
            {
                Ok(())
            }
            Err(err) => {
                // ENOTEMPTY (39 Linux, 66 macOS, 145 Windows) is also safe to ignore.
                if matches!(err.raw_os_error(), Some(39 | 66 | 145)) {
                    Ok(())
                } else {
                    Err(err.into())
                }
            }
        }
    }

    fn remove_original_directory(
        &self,
        dir: &Path,
        file_name: Option<&str>,
        trash: &dyn Fn(&Path) -> CoreResult<()>,
    ) -> CoreResult<()> {
        if !Self::is_real_dir_no_follow(dir) {
            return Ok(());
        }
        if let Some(name) = file_name {
            if !name.is_empty() {
                let exact = dir.join(self.disk_storage_file_name(name));
                if Self::is_unpreserved_original(&exact) {
                    remove_if_present(&exact)?;
                }
            }
        }
        for entry in fs::read_dir(dir)? {
            let entry = entry?;
            let path = entry.path();
            if entry
                .file_name()
                .to_str()
                .is_some_and(Self::is_original_candidate)
                && trash(&path).is_err()
            {
                // Leave the directory and remaining sibling files intact when trash fails.
                return Ok(());
            }
        }
        Self::remove_original_directory_if_only_junk(dir)
    }

    pub fn remove_files_for_asset(&self, asset: &AssetRecord) {
        self.remove_files_for_asset_with_trash(asset, self.sibling_trash.as_ref());
    }

    pub fn remove_files_for_asset_with_trash(
        &self,
        asset: &AssetRecord,
        trash: &dyn Fn(&Path) -> CoreResult<()>,
    ) {
        {
            let _guard = self
                .original_mutations
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            self.recent_internal_writes.stamp(asset.id);
            let legacy = self.legacy_original_path(asset.id, &asset.file_name);
            let flat = if Self::is_regular_file_no_follow(&legacy) {
                Some(legacy)
            } else {
                self.legacy_flat_file_for_id(asset.id)
            };
            if let Some(flat_path) = flat {
                let _ = remove_if_present(&flat_path);
            }
            let _ = self.remove_original_directory(
                &self.original_directory(asset.id),
                Some(&asset.file_name),
                trash,
            );
        }
        for tier in [ThumbnailTier::Grid520, ThumbnailTier::Preview1400] {
            let _ = fs::remove_file(self.thumbnail_path(asset.id, tier));
            let _ = fs::remove_file(self.alpha_thumbnail_path(asset.id, tier));
        }
        let _ = self.remove_all_clip_thumbnails(asset.id);
    }

    pub fn remove_files_for_ids(&self, ids: &HashSet<Uuid>) -> CoreResult<()> {
        self.remove_files_for_ids_with_names(ids, None)
    }

    pub fn remove_files_for_ids_with_names(
        &self,
        ids: &HashSet<Uuid>,
        file_names: Option<&HashMap<Uuid, String>>,
    ) -> CoreResult<()> {
        let mut first_err: Option<CoreError> = None;
        {
            let _guard = self
                .original_mutations
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            for &id in ids {
                self.recent_internal_writes.stamp(id);
            }
            match self.stored_original_locations() {
                Ok(locations) => {
                    for loc in locations {
                        if !ids.contains(&loc.id) {
                            continue;
                        }
                        let res = if loc.is_directory {
                            self.remove_original_directory(
                                &loc.path,
                                file_names.and_then(|m| m.get(&loc.id)).map(String::as_str),
                                self.sibling_trash.as_ref(),
                            )
                        } else {
                            remove_if_present(&loc.path)
                        };
                        if let Err(err) = res {
                            first_err.get_or_insert(err);
                        }
                    }
                }
                Err(err) => {
                    first_err.get_or_insert(err);
                }
            }
        }
        for &id in ids {
            for tier in [ThumbnailTier::Grid520, ThumbnailTier::Preview1400] {
                if let Err(err) = remove_if_present(&self.thumbnail_path(id, tier)) {
                    first_err.get_or_insert(err);
                }
                if let Err(err) = remove_if_present(&self.alpha_thumbnail_path(id, tier)) {
                    first_err.get_or_insert(err);
                }
            }
            if let Err(err) = self.remove_all_clip_thumbnails(id) {
                first_err.get_or_insert(err);
            }
        }
        match first_err {
            Some(err) => Err(err),
            None => Ok(()),
        }
    }

    /// Best-effort deletion of cached originals and thumbnails across all `ids`.
    ///
    /// On Windows, an open preview handle or antivirus scan can transiently lock a single file
    /// (`ERROR_SHARING_VIOLATION`). Rather than aborting mid-batch and stranding all remaining
    /// deletions, every ID is attempted and only IDs with locked files are returned for retry.
    pub fn remove_files_for_ids_best_effort(&self, ids: &HashSet<Uuid>) -> HashSet<Uuid> {
        let map: HashMap<Uuid, Option<String>> = ids.iter().map(|&id| (id, None)).collect();
        self.remove_files_for_ids_best_effort_with_names(&map)
            .into_keys()
            .collect()
    }

    pub fn remove_files_for_ids_best_effort_with_names(
        &self,
        entries: &HashMap<Uuid, Option<String>>,
    ) -> HashMap<Uuid, Option<String>> {
        let mut retry_entries = HashMap::new();
        {
            let _guard = self
                .original_mutations
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            for &id in entries.keys() {
                self.recent_internal_writes.stamp(id);
            }
            if let Ok(locations) = self.stored_original_locations() {
                for loc in locations {
                    let Some(file_name) = entries.get(&loc.id) else {
                        continue;
                    };
                    let res = if loc.is_directory {
                        self.remove_original_directory(
                            &loc.path,
                            file_name.as_deref(),
                            self.sibling_trash.as_ref(),
                        )
                    } else {
                        remove_if_present(&loc.path)
                    };
                    if let Err(err) = res {
                        tracing::warn!(
                            asset_id = %loc.id,
                            path = %loc.path.display(),
                            error = %err,
                            "Deferred locked original media cleanup"
                        );
                        retry_entries.insert(loc.id, file_name.clone());
                    }
                }
            }
        }
        for (id, file_name) in entries {
            let id = *id;
            for tier in [ThumbnailTier::Grid520, ThumbnailTier::Preview1400] {
                for path in [
                    self.thumbnail_path(id, tier),
                    self.alpha_thumbnail_path(id, tier),
                ] {
                    if let Err(err) = remove_if_present(&path) {
                        tracing::warn!(
                            asset_id = %id,
                            path = %path.display(),
                            error = %err,
                            "Deferred locked thumbnail cleanup"
                        );
                        retry_entries.entry(id).or_insert_with(|| file_name.clone());
                    }
                }
            }
            if let Err(err) = self.remove_all_clip_thumbnails(id) {
                tracing::warn!(
                    asset_id = %id,
                    error = %err,
                    "Deferred locked clip thumbnail cleanup"
                );
                retry_entries.entry(id).or_insert_with(|| file_name.clone());
            }
        }
        retry_entries
    }

    /// Drains `media.cleanup.*` markers, removes files best-effort across the entire batch, and
    /// re-queues only IDs whose files were transiently locked so later sweeps finish cleanup.
    pub fn cleanup_deleted_media(&self, db: &LibraryDatabase) -> CoreResult<()> {
        let cleanup_entries = db.drain_media_cleanup_entries()?;
        if cleanup_entries.is_empty() {
            return Ok(());
        }
        let locked_entries = self.remove_files_for_ids_best_effort_with_names(&cleanup_entries);
        if !locked_entries.is_empty() {
            db.requeue_media_cleanup_entries(&locked_entries)?;
        }
        Ok(())
    }

    pub fn digests(path: &Path) -> CoreResult<FileDigests> {
        let mut file = File::open(path)?;
        let mut sha = Sha256::new();
        let mut md5 = Md5::new();
        let mut buf = vec![0u8; 256 * 1024];
        let mut total: i64 = 0;
        loop {
            let n = file.read(&mut buf)?;
            if n == 0 {
                break;
            }
            sha.update(&buf[..n]);
            md5.update(&buf[..n]);
            total += n as i64;
        }
        Ok(FileDigests {
            sha256: hex::encode(sha.finalize()),
            md5: hex::encode(md5.finalize()),
            bytes: total,
        })
    }

    pub fn mime_type(file_name: &str) -> &'static str {
        let ext = Path::new(file_name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        match ext.as_str() {
            "jpg" | "jpeg" => "image/jpeg",
            "png" => "image/png",
            "gif" => "image/gif",
            "webp" => "image/webp",
            "heic" => "image/heic",
            "heif" => "image/heif",
            "tiff" | "tif" => "image/tiff",
            "bmp" => "image/bmp",
            "avif" => "image/avif",
            "svg" => "image/svg+xml",
            "mp4" | "m4v" => "video/mp4",
            "mov" => "video/quicktime",
            "webm" => "video/webm",
            "mkv" => "video/x-matroska",
            "avi" => "video/x-msvideo",
            "mp3" => "audio/mpeg",
            "wav" => "audio/wav",
            "m4a" => "audio/mp4",
            "flac" => "audio/flac",
            "ogg" | "opus" => "audio/ogg",
            "aac" => "audio/aac",
            "pdf" => "application/pdf",
            "doc" => "application/msword",
            "docx" => "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
            "docm" => "application/vnd.ms-word.document.macroEnabled.12",
            "xls" => "application/vnd.ms-excel",
            "xlsx" => "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet",
            "xlsm" => "application/vnd.ms-excel.sheet.macroEnabled.12",
            "xlsb" => "application/vnd.ms-excel.sheet.binary.macroEnabled.12",
            "ppt" | "pps" => "application/vnd.ms-powerpoint",
            "pptx" => "application/vnd.openxmlformats-officedocument.presentationml.presentation",
            "pptm" => "application/vnd.ms-powerpoint.presentation.macroEnabled.12",
            "ppsx" => "application/vnd.openxmlformats-officedocument.presentationml.slideshow",
            "odt" => "application/vnd.oasis.opendocument.text",
            "ods" => "application/vnd.oasis.opendocument.spreadsheet",
            "odp" => "application/vnd.oasis.opendocument.presentation",
            "rtf" => "application/rtf",
            "epub" => "application/epub+zip",
            "md" | "markdown" => "text/markdown",
            "txt" | "log" | "ini" => "text/plain",
            "json" => "application/json",
            "yaml" | "yml" => "application/x-yaml",
            "toml" => "application/toml",
            "csv" => "text/csv",
            "tsv" => "text/tab-separated-values",
            "xml" => "application/xml",
            "glb" => "model/gltf-binary",
            "gltf" => "model/gltf+json",
            "obj" => "model/obj",
            "stl" => "model/stl",
            "usdz" => "model/vnd.usdz+zip",
            "webloc" | "url" => "text/uri-list",
            _ => "application/octet-stream",
        }
    }

    /// Ingests any of the 5 `CaptureInput` forms across all 8 `MediaKind` categories.
    pub async fn ingest(
        &self,
        input: CaptureInput,
        folder_id: Option<Uuid>,
        id: Option<Uuid>,
    ) -> CoreResult<MediaImportResult> {
        let asset_id = id.unwrap_or_else(Uuid::new_v4);
        let temp_dir = self.staging.join(format_swift_uuid(&asset_id));
        fs::create_dir_all(&temp_dir)?;
        let result = self
            .ingest_in_temp(&temp_dir, input, folder_id, asset_id)
            .await;
        let _ = fs::remove_dir_all(&temp_dir);
        result
    }

    async fn ingest_in_temp(
        &self,
        temp_dir: &Path,
        input: CaptureInput,
        folder_id: Option<Uuid>,
        asset_id: Uuid,
    ) -> CoreResult<MediaImportResult> {
        let mut preferred_title: Option<String> = None;
        let mut notes = String::new();
        let mut source_url: Option<Url> = None;
        let mut extra_tags: Vec<String> = Vec::new();
        let mut forced_media_kind: Option<MediaKind> = None;
        let mut pre_rich: Option<AssetRichMetadata> = None;
        let mut pre_poster: Option<DynamicImage> = None;
        let mut pre_ocr: Option<String> = None;
        let mut pre_duration: Option<f64> = None;

        // Delegate `.url` / `.webloc` shortcut file drops through the full rich URL resolution pipeline
        // so GitHub repos, X/Threads/Bluesky posts, and universal websites get covers, metadata & FTS5 text.
        let input = match input {
            CaptureInput::FilePath(ref path) if path.is_file() => {
                let ext = path
                    .extension()
                    .and_then(|e| e.to_str())
                    .unwrap_or("")
                    .to_ascii_lowercase();
                if matches!(ext.as_str(), "url" | "webloc") {
                    if let Some(extracted_url) = WebBookmarkResolver::url_in_file(path) {
                        CaptureInput::WebUrl {
                            url: extracted_url.to_string(),
                            title: None,
                            notes: None,
                        }
                    } else {
                        input
                    }
                } else {
                    input
                }
            }
            other => other,
        };

        let staged_file: PathBuf = match input {
            CaptureInput::FilePath(path) => {
                if !path.is_file() {
                    return Err(CoreError::Media(format!(
                        "Select a regular file to import: {}",
                        path.display()
                    )));
                }
                let base = path
                    .file_name()
                    .and_then(|n| n.to_str())
                    .unwrap_or("Reference");
                let dst = temp_dir.join(Self::clean_name(base));
                fs::copy(&path, &dst)?;
                dst
            }
            CaptureInput::ImageData {
                data,
                suggested_name,
                source_url: src,
            } => {
                let clean = Self::clean_name(&suggested_name);
                let detected_ext = image::guess_format(&data)
                    .ok()
                    .and_then(|fmt| fmt.extensions_str().first().copied());
                let file_name = if Path::new(&clean).extension().is_none() {
                    format!("{clean}.{}", detected_ext.unwrap_or("png"))
                } else {
                    clean
                };
                let dst = temp_dir.join(file_name);
                fs::write(&dst, &data)?;
                source_url = src.and_then(|s| Url::parse(&s).ok());
                dst
            }
            CaptureInput::WebUrl {
                url: raw_url,
                title,
                notes: supplied_notes,
            } => {
                let parsed = XiaohongshuURLParser::extract_note_url(&raw_url)
                    .or_else(|| DouyinURLParser::extract_post_url(&raw_url))
                    .or_else(|| WebURLParser::parse(&raw_url))
                    .or_else(|| Url::parse(raw_url.trim()).ok())
                    .ok_or_else(|| CoreError::Media(format!("Invalid bookmark URL `{raw_url}`")))?;
                if !WebBookmarkResolver::is_web_url(&parsed) {
                    return Err(CoreError::Media(
                        "Unsupported bookmark URL scheme.".to_string(),
                    ));
                }
                // CRITICAL (Pitfall 7): ALWAYS preserve the user's original collected URL as
                // `source_url` — never overwrite with 302 `/login` redirects.
                source_url = Some(parsed.clone());
                preferred_title = title.filter(|s| !s.trim().is_empty());
                notes = supplied_notes.unwrap_or_default();
                forced_media_kind = Some(MediaKind::WebBookmark);

                // Social Post (X / Threads / Bluesky / Xiaohongshu / Douyin / YouTube / Bilibili) —
                // Cohesive Storage Invariant: ALWAYS 1 asset with mediaKind = webBookmark + richMetadata.socialPost
                if let Some(social_ref) = SocialPostURLParser::parse(&parsed) {
                    let is_xhs_short_link = matches!(
                        &social_ref,
                        SocialPostReference::Xiaohongshu(r) if r.is_short_link
                    );
                    let is_douyin_short_link = matches!(
                        &social_ref,
                        SocialPostReference::Douyin(r) if r.is_short_link
                    );
                    let resolved = match SocialPostResolver::resolve(&social_ref).await {
                        Some(post) => Some(post),
                        None => match &social_ref {
                            SocialPostReference::Video(video_ref) => {
                                Some(VideoPlatformResolver::build_fallback_post(
                                    video_ref,
                                    preferred_title.as_deref(),
                                ))
                            }
                            _ => None,
                        },
                    };
                    if let Some(mut post) = resolved {
                        // Clean noisy browser-tab suffixes (e.g. `_哔哩哔哩_bilibili`, ` - YouTube`)
                        // on video platforms and populate fallback card titles when live API was unavailable.
                        if post.metadata.platform.is_video_platform() {
                            if let Some(raw_pref) = preferred_title.clone() {
                                let cleaned = VideoPlatformResolver::strip_video_site_title_suffix(
                                    post.metadata.platform.clone(),
                                    &raw_pref,
                                );
                                if !cleaned.is_empty() {
                                    let needs_title = post
                                        .metadata
                                        .article_title
                                        .as_deref()
                                        .map(str::trim)
                                        .is_none_or(|t| {
                                            t.is_empty()
                                                || post.metadata.video_id.as_deref() == Some(t)
                                        });
                                    if needs_title {
                                        post.metadata.article_title = Some(cleaned.clone());
                                    }
                                    if cleaned != raw_pref {
                                        preferred_title = Some(cleaned);
                                    }
                                }
                            }
                        }
                        let platform_tag = post.metadata.platform.display_name().to_string();
                        extra_tags.push(platform_tag);
                        if post.metadata.platform == SocialPlatform::Douyin {
                            extra_tags.push(
                                douyin_classification_tag(post.metadata.has_video).to_string(),
                            );
                        }
                        let mut added_tags = 0usize;
                        for tag in &post.extracted_tags {
                            let clean = tag.trim();
                            if clean.is_empty()
                                || extra_tags.iter().any(|t| t.eq_ignore_ascii_case(clean))
                            {
                                continue;
                            }
                            extra_tags.push(clean.to_string());
                            added_tags += 1;
                            if added_tags >= 12 {
                                break;
                            }
                        }
                        if is_xhs_short_link {
                            if let Ok(resolved_url) = Url::parse(&post.metadata.original_url) {
                                if XiaohongshuURLParser::parse(&resolved_url)
                                    .is_some_and(|r| r.note_id.is_some())
                                {
                                    source_url = Some(resolved_url);
                                }
                            }
                        }
                        if is_douyin_short_link {
                            if let Ok(resolved_url) = Url::parse(&post.metadata.original_url) {
                                if DouyinURLParser::parse(&resolved_url)
                                    .is_some_and(|r| r.aweme_id.is_some())
                                {
                                    source_url = Some(resolved_url);
                                }
                            }
                        }
                        if preferred_title.is_none() {
                            preferred_title = Some(post.short_title());
                        }
                        if let Some(dur) = post.metadata.video_duration_seconds {
                            if dur > 0.0 {
                                pre_duration = Some(dur);
                            }
                        }
                        let is_video_platform = post.metadata.platform.is_video_platform();
                        let skip_eager_video_download = post
                            .metadata
                            .platform
                            .prefers_zero_download_video_bookmark();
                        if notes.trim().is_empty() {
                            if is_video_platform {
                                let mut note_blocks = Vec::new();
                                if let Some(ref s) = post.metadata.video_summary {
                                    let st = s.trim();
                                    if !st.is_empty() {
                                        note_blocks.push(st.to_string());
                                    }
                                }
                                if !post.metadata.video_outline.is_empty() {
                                    note_blocks.push(post.metadata.video_outline.join("\n"));
                                }
                                let body_t = post.metadata.body_text.trim();
                                if !body_t.is_empty() && note_blocks.is_empty() {
                                    note_blocks.push(body_t.to_string());
                                }
                                notes = note_blocks.join("\n\n");
                            } else if !post.metadata.body_text.trim().is_empty() {
                                notes = post.metadata.body_text.clone();
                            }
                        }
                        let mut cover_img = None;
                        let mut downloaded_video: Option<(Vec<u8>, String)> = None;
                        if let Some(ref dl_url) = post.primary_media_download_url {
                            let kind = post
                                .primary_media_kind
                                .unwrap_or(SocialMediaAttachmentKind::Photo);
                            if matches!(
                                kind,
                                SocialMediaAttachmentKind::Video | SocialMediaAttachmentKind::Gif
                            ) {
                                // Zero-download default contract for YouTube / Bilibili / Douyin bookmarks:
                                // never download the full MP4 unless the user explicitly asks to extract it.
                                if !skip_eager_video_download {
                                    downloaded_video =
                                        SocialPostResolver::download_media_bytes(dl_url, kind)
                                            .await;
                                }
                            } else if let Some((bytes, _)) =
                                SocialPostResolver::download_media_bytes(dl_url, kind).await
                            {
                                cover_img = image::load_from_memory(&bytes).ok();
                            }
                        }
                        if cover_img.is_none() {
                            let mut cover_candidates = Vec::new();
                            if let Some(ref thumb_url) = post.primary_thumbnail_url {
                                cover_candidates.push(thumb_url.clone());
                            }
                            for att in post.metadata.effective_attachments() {
                                if att.kind == SocialMediaAttachmentKind::Photo
                                    && !cover_candidates.contains(&att.url)
                                {
                                    cover_candidates.push(att.url);
                                }
                                if let Some(ref t) = att.thumbnail_url {
                                    if !cover_candidates.contains(t) {
                                        cover_candidates.push(t.clone());
                                    }
                                }
                            }
                            for cand in cover_candidates.iter().take(4) {
                                if let Some((bytes, _)) = SocialPostResolver::download_media_bytes(
                                    cand,
                                    SocialMediaAttachmentKind::Photo,
                                )
                                .await
                                {
                                    if let Ok(img) = image::load_from_memory(&bytes) {
                                        cover_img = Some(img);
                                        break;
                                    }
                                }
                            }
                        }
                        if !post.metadata.effective_attachments().is_empty()
                            && cover_img.is_none()
                            && downloaded_video.is_none()
                        {
                            post.metadata.media_fetch_failed = true;
                        }

                        let avatar_img = match post.metadata.author_avatar_url.as_deref() {
                            Some(av_url) if !av_url.trim().is_empty() => {
                                SocialPostResolver::fetch_avatar_image(av_url).await
                            }
                            _ => None,
                        };
                        pre_poster = Some(MediaArtwork::social_post_card_with_avatar(
                            &post.metadata,
                            cover_img.as_ref(),
                            avatar_img.as_ref(),
                        ));
                        let mut ocr_parts = Vec::new();
                        if let Some(ref h) = post.metadata.article_title {
                            if !h.trim().is_empty() {
                                ocr_parts.push(h.trim().to_string());
                            }
                        }
                        if is_video_platform {
                            let author = post.metadata.display_author_name();
                            if !author.is_empty() {
                                ocr_parts.push(author);
                            }
                            if let Some(ref s) = post.metadata.video_summary {
                                if !s.trim().is_empty() {
                                    ocr_parts.push(s.trim().to_string());
                                }
                            }
                            if !post.metadata.video_outline.is_empty() {
                                ocr_parts.push(post.metadata.video_outline.join("\n"));
                            }
                        }
                        if !post.metadata.body_text.trim().is_empty() {
                            ocr_parts.push(post.metadata.body_text.trim().to_string());
                        }
                        if !post.extracted_tags.is_empty() {
                            ocr_parts.push(post.extracted_tags.join(" "));
                        }
                        if !ocr_parts.is_empty() {
                            pre_ocr = Some(ocr_parts.join("\n"));
                        }
                        let md_doc = post.markdown_document();
                        pre_rich = Some(AssetRichMetadata {
                            social_post: Some(post.metadata),
                            is_markdown: true,
                            ..AssetRichMetadata::default()
                        });

                        let base =
                            Self::clean_name(preferred_title.as_deref().unwrap_or("SocialPost"));
                        if let Some((video_bytes, ext)) = downloaded_video {
                            let dst = temp_dir.join(format!("{base}.{ext}"));
                            fs::write(&dst, video_bytes)?;
                            dst
                        } else {
                            let dst = temp_dir.join(format!("{base}.md"));
                            fs::write(&dst, md_doc.as_bytes())?;
                            dst
                        }
                    } else {
                        let base = Self::clean_name(
                            preferred_title
                                .as_deref()
                                .or_else(|| parsed.host_str())
                                .unwrap_or("Bookmark"),
                        );
                        let dst = temp_dir.join(format!("{base}.url"));
                        fs::write(&dst, format!("[InternetShortcut]\r\nURL={parsed}\r\n"))?;
                        dst
                    }
                } else if let Some(gh_ref) = GitHubRepoURLParser::parse(&parsed) {
                    let repo_meta = GitHubRepoResolver::resolve(&gh_ref).await;
                    extra_tags.push("GitHub".to_string());
                    if let Some(ref lang) = repo_meta.language {
                        if !lang.trim().is_empty() {
                            extra_tags.push(lang.clone());
                        }
                    }
                    if preferred_title.is_none() {
                        preferred_title = Some(repo_meta.full_name.clone());
                    }
                    if notes.trim().is_empty() {
                        if let Some(ref desc) = repo_meta.description {
                            if !desc.trim().is_empty() {
                                notes = desc.clone();
                            }
                        }
                    }
                    let mut gh_ocr_parts = vec![repo_meta.full_name.clone()];
                    if let Some(ref desc) = repo_meta.description {
                        gh_ocr_parts.push(desc.clone());
                    }
                    if !repo_meta.topics.is_empty() {
                        gh_ocr_parts.push(repo_meta.topics.join(" "));
                    }
                    if let Some(ref readme) = repo_meta.readme_markdown {
                        let plain = MediaArtwork::markdown_to_plain_text(readme);
                        if !plain.is_empty() {
                            gh_ocr_parts.push(plain.chars().take(4_000).collect());
                        }
                    }
                    pre_ocr = Some(gh_ocr_parts.join("\n"));
                    let og_img = GitHubRepoResolver::fetch_open_graph_image(&repo_meta).await;
                    pre_poster =
                        Some(og_img.unwrap_or_else(|| MediaArtwork::github_repo_card(&repo_meta)));
                    let base = Self::clean_name(&repo_meta.full_name.replace('/', "-"));
                    let dst = temp_dir.join(format!("{base}.url"));
                    fs::write(&dst, format!("[InternetShortcut]\r\nURL={parsed}\r\n"))?;
                    pre_rich = Some(AssetRichMetadata {
                        github_repo: Some(repo_meta),
                        ..AssetRichMetadata::default()
                    });
                    dst
                } else {
                    let bm =
                        WebBookmarkResolver::fetch_with_snapshot(&parsed, self.web_snapshotter())
                            .await;
                    let clean_domain = WebURLParser::clean_domain(&parsed).unwrap_or_else(|| {
                        parsed
                            .host_str()
                            .unwrap_or("web")
                            .trim_start_matches("www.")
                            .to_string()
                    });
                    if preferred_title.is_none() {
                        preferred_title = bm
                            .title
                            .clone()
                            .filter(|s| !s.trim().is_empty())
                            .or_else(|| Some(WebBookmarkResolver::fallback_title(&parsed)));
                    }
                    if notes.trim().is_empty() {
                        if let Some(ref desc) = bm.description {
                            if !desc.trim().is_empty() {
                                notes = desc.clone();
                            }
                        }
                    }
                    if let Some(dur) = bm.duration_seconds {
                        if dur > 0.0 {
                            pre_duration = Some(dur);
                        }
                    }
                    let mut web_ocr_parts = vec![
                        preferred_title
                            .clone()
                            .unwrap_or_else(|| clean_domain.clone()),
                        clean_domain.clone(),
                    ];
                    if let Some(ref site) = bm.site_name {
                        web_ocr_parts.push(site.clone());
                    }
                    if let Some(ref author) = bm.author_name {
                        if !author.trim().is_empty() {
                            web_ocr_parts.push(author.clone());
                        }
                    }
                    if let Some(ref desc) = bm.description {
                        web_ocr_parts.push(desc.clone());
                    }
                    pre_ocr = Some(web_ocr_parts.join("\n"));
                    let is_video_page = bm.is_video_page
                        || VideoPlatformURLParser::is_known_video_site_url(&parsed)
                        || VideoPlatformResolver::embed_player(&parsed, None, None).is_some();
                    let has_rich_web = bm.author_name.is_some()
                        || bm.published_at_text.is_some()
                        || bm.description.is_some()
                        || !bm.attachments.is_empty()
                        || is_video_page
                        || bm.duration_seconds.is_some()
                        || bm.site_name.is_some();
                    if has_rich_web {
                        pre_rich = Some(AssetRichMetadata {
                            text_excerpt: bm.description.clone(),
                            web_page: Some(WebPageRichMetadata {
                                site_name: bm.site_name.clone(),
                                author_name: bm.author_name.clone(),
                                published_at_text: bm.published_at_text.clone(),
                                summary: bm.description.clone(),
                                attachments: bm.attachments.clone(),
                                has_video: is_video_page,
                                duration_seconds: bm.duration_seconds,
                                canonical_url: bm.final_url.clone(),
                            }),
                            ..AssetRichMetadata::default()
                        });
                    }
                    let card_title = preferred_title.as_deref().unwrap_or(&clean_domain);
                    pre_poster = Some(bm.poster_image.unwrap_or_else(|| {
                        MediaArtwork::web_page_card(
                            card_title,
                            &clean_domain,
                            bm.site_name.as_deref(),
                            bm.description.as_deref(),
                            Some(parsed.as_str()),
                            bm.theme_color.as_deref(),
                            bm.favicon_image.as_ref(),
                        )
                    }));
                    let base = Self::clean_name(card_title);
                    let dst = temp_dir.join(format!("{base}.url"));
                    fs::write(&dst, format!("[InternetShortcut]\r\nURL={parsed}\r\n"))?;
                    dst
                }
            }
            CaptureInput::SocialBookmark {
                metadata,
                cover_image_data,
                tags,
            } => {
                let mut meta = *metadata;
                forced_media_kind = Some(MediaKind::WebBookmark);

                // Opportunistically enrich sparse browser-extension payloads without ever degrading
                // supplied data if remote sites throttle or are unreachable.
                let needs_live_enrich = match meta.platform {
                    SocialPlatform::X => {
                        meta.effective_attachments().is_empty()
                            || meta.has_video
                            || meta.body_text.trim().is_empty()
                    }
                    SocialPlatform::Xiaohongshu => {
                        let body_trimmed = meta.body_text.trim();
                        let title_trimmed =
                            meta.article_title.as_deref().map(str::trim).unwrap_or("");
                        meta.effective_attachments().len() <= 1
                            && (body_trimmed.is_empty() || body_trimmed == title_trimmed)
                    }
                    SocialPlatform::Youtube | SocialPlatform::Bilibili => {
                        meta.video_summary.is_none()
                            || meta.video_duration_seconds.is_none()
                            || meta.effective_attachments().is_empty()
                    }
                    SocialPlatform::Douyin => {
                        meta.effective_attachments().is_empty() && meta.body_text.trim().is_empty()
                    }
                    SocialPlatform::Threads
                    | SocialPlatform::Bluesky
                    | SocialPlatform::Pixiv
                    | SocialPlatform::Instagram
                    | SocialPlatform::Unknown(_) => false,
                };

                let mut live_extracted_tags = Vec::new();
                let mut resolved_video_url: Option<String> = None;
                if needs_live_enrich {
                    if let Ok(parsed_orig) = Url::parse(&meta.original_url) {
                        if let Some(social_ref) = SocialPostURLParser::parse(&parsed_orig) {
                            if let Some(live) = SocialPostResolver::resolve(&social_ref).await {
                                if !live
                                    .metadata
                                    .platform
                                    .prefers_zero_download_video_bookmark()
                                    && matches!(
                                        live.primary_media_kind,
                                        Some(
                                            SocialMediaAttachmentKind::Video
                                                | SocialMediaAttachmentKind::Gif
                                        )
                                    )
                                {
                                    resolved_video_url = live.primary_media_download_url.clone();
                                }
                                live_extracted_tags = live.extracted_tags;
                                meta = SocialPostResolver::merge_metadata(live.metadata, meta);
                            }
                        }
                    }
                }

                if let Some(dur) = meta.video_duration_seconds {
                    if dur > 0.0 {
                        pre_duration = Some(dur);
                    }
                }
                let is_video_platform = meta.platform.is_video_platform();
                let skip_eager_video_download =
                    meta.platform.prefers_zero_download_video_bookmark();

                extra_tags.push(meta.platform.display_name().to_string());
                if meta.platform == SocialPlatform::Douyin {
                    extra_tags.push(douyin_classification_tag(meta.has_video).to_string());
                }
                let mut added_tags = 0usize;
                for tag in tags.into_iter().chain(live_extracted_tags) {
                    let clean = tag.trim();
                    if clean.is_empty() || extra_tags.iter().any(|t| t.eq_ignore_ascii_case(clean))
                    {
                        continue;
                    }
                    extra_tags.push(clean.to_string());
                    added_tags += 1;
                    if added_tags >= 16 {
                        break;
                    }
                }

                let mut cover_img = cover_image_data
                    .as_deref()
                    .and_then(|bytes| image::load_from_memory(bytes).ok());

                if cover_img.is_none() {
                    let mut cover_urls = Vec::new();
                    for att in meta.effective_attachments() {
                        if att.kind == SocialMediaAttachmentKind::Photo
                            && !cover_urls.contains(&att.url)
                        {
                            cover_urls.push(att.url);
                        }
                        if let Some(ref thumb) = att.thumbnail_url {
                            if !cover_urls.contains(thumb) {
                                cover_urls.push(thumb.clone());
                            }
                        }
                    }
                    for raw in meta
                        .media_urls
                        .iter()
                        .chain(meta.media_thumbnail_urls.iter())
                    {
                        if !cover_urls.contains(raw) {
                            cover_urls.push(raw.clone());
                        }
                    }
                    for cand in cover_urls.iter().take(4) {
                        if let Some((bytes, _)) = SocialPostResolver::download_media_bytes(
                            cand,
                            SocialMediaAttachmentKind::Photo,
                        )
                        .await
                        {
                            if let Ok(img) = image::load_from_memory(&bytes) {
                                cover_img = Some(img);
                                break;
                            }
                        }
                    }
                }

                let mut downloaded_video: Option<(Vec<u8>, String)> = None;
                let video_candidate = resolved_video_url.or_else(|| meta.video_url.clone());
                if meta.has_video && !skip_eager_video_download {
                    if let Some(ref v_url) = video_candidate {
                        downloaded_video = SocialPostResolver::download_media_bytes(
                            v_url,
                            SocialMediaAttachmentKind::Video,
                        )
                        .await;
                    }
                }

                if !meta.effective_attachments().is_empty()
                    && cover_img.is_none()
                    && downloaded_video.is_none()
                {
                    meta.media_fetch_failed = true;
                }

                let avatar_img = match meta.author_avatar_url.as_deref() {
                    Some(av_url) if !av_url.trim().is_empty() => {
                        SocialPostResolver::fetch_avatar_image(av_url).await
                    }
                    _ => None,
                };

                let resolved = ResolvedSocialPost {
                    metadata: meta.clone(),
                    primary_media_download_url: None,
                    primary_media_kind: None,
                    primary_thumbnail_url: None,
                    extracted_tags: Vec::new(),
                };
                let short_title = resolved.short_title();
                let md_doc = resolved.markdown_document();

                preferred_title = Some(short_title.clone());
                notes = if is_video_platform {
                    let mut blocks = Vec::new();
                    if let Some(ref s) = meta.video_summary {
                        if !s.trim().is_empty() {
                            blocks.push(s.trim().to_string());
                        }
                    }
                    if !meta.video_outline.is_empty() {
                        blocks.push(meta.video_outline.join("\n"));
                    }
                    if blocks.is_empty() {
                        meta.body_text.clone()
                    } else {
                        blocks.join("\n\n")
                    }
                } else {
                    meta.body_text.clone()
                };
                source_url = Url::parse(&meta.original_url).ok();
                pre_poster = Some(MediaArtwork::social_post_card_with_avatar(
                    &meta,
                    cover_img.as_ref(),
                    avatar_img.as_ref(),
                ));

                let mut ocr_parts = Vec::new();
                if let Some(ref h) = meta.article_title {
                    if !h.trim().is_empty() {
                        ocr_parts.push(h.trim().to_string());
                    }
                }
                if is_video_platform {
                    let author = meta.display_author_name();
                    if !author.is_empty() {
                        ocr_parts.push(author);
                    }
                    if let Some(ref s) = meta.video_summary {
                        if !s.trim().is_empty() {
                            ocr_parts.push(s.trim().to_string());
                        }
                    }
                    if !meta.video_outline.is_empty() {
                        ocr_parts.push(meta.video_outline.join("\n"));
                    }
                }
                if !meta.body_text.trim().is_empty() {
                    ocr_parts.push(meta.body_text.trim().to_string());
                }
                if !extra_tags.is_empty() {
                    ocr_parts.push(extra_tags.join(" "));
                }
                if !ocr_parts.is_empty() {
                    pre_ocr = Some(ocr_parts.join("\n"));
                }

                pre_rich = Some(AssetRichMetadata {
                    social_post: Some(meta),
                    is_markdown: true,
                    ..AssetRichMetadata::default()
                });

                let base = Self::clean_name(&short_title);
                if let Some((video_bytes, ext)) = downloaded_video {
                    let dst = temp_dir.join(format!("{base}.{ext}"));
                    fs::write(&dst, video_bytes)?;
                    dst
                } else {
                    let dst = temp_dir.join(format!("{base}.md"));
                    fs::write(&dst, md_doc.as_bytes())?;
                    dst
                }
            }
            CaptureInput::TextSnippet {
                title,
                text,
                source_url: src,
            } => {
                preferred_title = Some(title.clone());
                source_url = src.and_then(|s| Url::parse(&s).ok());
                let dst = temp_dir.join(format!("{}.md", Self::clean_name(&title)));
                fs::write(&dst, text.as_bytes())?;
                dst
            }
            CaptureInput::ColorSwatch { hex, title } => {
                let color = LabColor::from_hex(&hex, 1.0);
                let label = title.unwrap_or_else(|| color.hex.clone());
                preferred_title = Some(label.clone());
                let img = MediaArtwork::swatch(&color);
                let png = MediaArtwork::encode_png(&img)?;
                let dst = temp_dir.join(format!("{}.png", Self::clean_name(&label)));
                fs::write(&dst, png)?;
                dst
            }
        };

        let file_name = staged_file
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("Reference")
            .to_string();
        let ext = Path::new(&file_name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();
        let mime = Self::mime_type(&file_name).to_string();
        let digests = Self::digests(&staged_file)?;
        let detected_kind =
            forced_media_kind.unwrap_or_else(|| MediaKind::detect(&ext, Some(&mime)));

        let default_title = Path::new(&file_name)
            .file_stem()
            .and_then(|s| s.to_str())
            .unwrap_or(&file_name)
            .to_string();

        let mut asset =
            AssetRecord::new(preferred_title.clone().unwrap_or(default_title), file_name);
        asset.id = asset_id;
        asset.folder_id = folder_id;
        asset.content_hash = digests.sha256;
        asset.media_kind = detected_kind;
        asset.mime_type = mime;
        asset.file_size_bytes = digests.bytes;
        asset.source_url = source_url.as_ref().map(Url::to_string);
        asset.source_domain = source_url.and_then(|u| u.host_str().map(String::from));
        asset.notes = notes;
        asset.is_local_original_cached = true;
        asset.rich_metadata = pre_rich;
        if let Some(dur) = pre_duration {
            asset.duration_seconds = Some(dur);
        }
        if let Some(ocr) = pre_ocr {
            asset.ocr_text = Some(ocr);
        }
        for tag in extra_tags {
            if !asset.tags.iter().any(|t| t.eq_ignore_ascii_case(&tag)) {
                asset.tags.push(tag);
            }
        }

        self.render_and_write_thumbnails(
            &staged_file,
            &mut asset,
            preferred_title.as_deref(),
            pre_poster,
        )
        .await?;
        let installed = self.install_original(&staged_file, &asset, false)?;
        Ok(MediaImportResult {
            asset,
            original_path: installed,
        })
    }

    async fn render_and_write_thumbnails(
        &self,
        file: &Path,
        asset: &mut AssetRecord,
        preferred_title: Option<&str>,
        pre_poster: Option<DynamicImage>,
    ) -> CoreResult<()> {
        let ext = Path::new(&asset.file_name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();

        let mut poster: Option<DynamicImage> = pre_poster;
        let mut natural_dims: Option<(i32, i32)> = None;

        if poster.is_none() {
            match asset.media_kind {
                MediaKind::Image | MediaKind::AnimatedImage => {
                    if let Ok(raw_bytes) = fs::read(file) {
                        if ext == "png" && ImageMetadataExtractor::is_animated_png(&raw_bytes) {
                            asset.media_kind = MediaKind::AnimatedImage;
                        }
                        if let Ok(img) = image::load_from_memory(&raw_bytes) {
                            natural_dims = Some((img.width() as i32, img.height() as i32));
                            poster = Some(img);
                        }
                        Self::attach_extracted_metadata(&raw_bytes, asset);
                    }
                    if poster.is_none() {
                        poster = self.try_shell_thumbnail(file, 1400).await;
                    }
                }
                MediaKind::DesignFile => {
                    if ext == "svg" {
                        if let Ok(svg_bytes) = fs::read(file) {
                            if let Some(img) = MediaArtwork::render_svg(&svg_bytes, 1400) {
                                natural_dims = Some((img.width() as i32, img.height() as i32));
                                poster = Some(img);
                            }
                        }
                    } else if let Ok(raw_bytes) = fs::read(file) {
                        if let Ok(img) = image::load_from_memory(&raw_bytes) {
                            natural_dims = Some((img.width() as i32, img.height() as i32));
                            poster = Some(img);
                        }
                        Self::attach_extracted_metadata(&raw_bytes, asset);
                    }
                    if poster.is_none() {
                        poster = self
                            .try_shell_thumbnail(file, 1400)
                            .await
                            .or_else(|| Some(MediaArtwork::design_file_card(&asset.title, &ext)));
                    }
                }
                MediaKind::Video => {
                    poster = self.try_shell_thumbnail(file, 1400).await;
                    let file_for_probe = file.to_path_buf();
                    let probed = tokio::task::spawn_blocking(move || {
                        crate::media::VideoMetadataExtractor::extract_from_path(&file_for_probe)
                    })
                    .await
                    .ok()
                    .flatten();
                    if let Some(meta) = probed {
                        if let (Some(w), Some(h)) = (meta.width, meta.height) {
                            if w > 0 && h > 0 {
                                natural_dims = Some((w as i32, h as i32));
                            }
                        }
                        if asset.duration_seconds.is_none() {
                            asset.duration_seconds = meta.duration_seconds;
                        }
                        let mut rich = asset.rich_metadata.clone().unwrap_or_default();
                        rich.video_metadata = Some(meta);
                        asset.rich_metadata = Some(rich);
                    }
                }
                MediaKind::WebBookmark => {
                    if let Some(social_post) = asset
                        .rich_metadata
                        .as_ref()
                        .and_then(|r| r.social_post.as_ref())
                    {
                        poster = Some(MediaArtwork::social_post_card_with_avatar(
                            social_post,
                            None,
                            None,
                        ));
                    } else {
                        let url = asset
                            .source_url
                            .as_deref()
                            .and_then(|s| Url::parse(s).ok())
                            .or_else(|| WebBookmarkResolver::url_in_file(file));
                        if let Some(ref u) = url {
                            // Preserve original source URL; only populate when previously absent.
                            if asset.source_url.is_none() {
                                asset.source_url = Some(u.to_string());
                            }
                            asset.source_domain = u.host_str().map(String::from);
                            let clean_domain = WebURLParser::clean_domain(u).unwrap_or_else(|| {
                                u.host_str()
                                    .unwrap_or("web")
                                    .trim_start_matches("www.")
                                    .to_string()
                            });
                            let bm =
                                WebBookmarkResolver::fetch_with_snapshot(u, self.web_snapshotter())
                                    .await;
                            if preferred_title.is_none() {
                                if let Some(ref t) = bm.title {
                                    if !t.trim().is_empty() {
                                        asset.title = t.clone();
                                    }
                                }
                            }
                            if let Some(ref desc) = bm.description {
                                if !desc.trim().is_empty() {
                                    if asset.notes.trim().is_empty() {
                                        asset.notes = desc.clone();
                                    }
                                    let mut rich = asset.rich_metadata.clone().unwrap_or_default();
                                    rich.text_excerpt = Some(desc.clone());
                                    asset.rich_metadata = Some(rich);
                                }
                            }
                            poster = Some(bm.poster_image.unwrap_or_else(|| {
                                MediaArtwork::web_page_card(
                                    &asset.title,
                                    &clean_domain,
                                    bm.site_name.as_deref(),
                                    bm.description.as_deref(),
                                    asset.source_url.as_deref(),
                                    bm.theme_color.as_deref(),
                                    bm.favicon_image.as_ref(),
                                )
                            }));
                        }
                    }
                }
                MediaKind::Document => {
                    if asset.is_plain_text_document() {
                        if let Some(raw_text) = DocumentTextFormat::Plain.read(file, 65_536) {
                            let is_md = asset.is_markdown_document();
                            let plain = if is_md {
                                MediaArtwork::markdown_to_plain_text(&raw_text)
                            } else {
                                raw_text.clone()
                            };
                            let mut rich = asset.rich_metadata.clone().unwrap_or_default();
                            rich.text_excerpt = Some(raw_text.chars().take(1_200).collect());
                            rich.is_markdown = is_md;
                            asset.rich_metadata = Some(rich);
                            asset.ocr_text = Some(plain.chars().take(8_000).collect());
                            poster = Some(MediaArtwork::document_card(
                                &asset.title,
                                &ext.to_ascii_uppercase(),
                                &plain,
                            ));
                        } else {
                            poster = Some(MediaArtwork::document_card(
                                &asset.title,
                                &ext.to_ascii_uppercase(),
                                &asset.notes,
                            ));
                        }
                    } else if let Some(doc_format) = DocumentTextFormat::for_asset(asset)
                        .filter(|fmt| fmt.is_embedded_text_format())
                    {
                        if let Some(raw_text) = doc_format.read(file, 65_536) {
                            let excerpt =
                                DocumentTextFormat::normalize_excerpt_text(&raw_text, 1_200);
                            if !excerpt.is_empty() {
                                let mut rich = asset.rich_metadata.clone().unwrap_or_default();
                                rich.text_excerpt = Some(excerpt.clone());
                                asset.rich_metadata = Some(rich);
                                asset.ocr_text = Some(raw_text.chars().take(8_000).collect());
                            }
                            poster = Some(MediaArtwork::document_card(
                                &asset.title,
                                &ext.to_ascii_uppercase(),
                                if excerpt.is_empty() {
                                    &asset.notes
                                } else {
                                    &excerpt
                                },
                            ));
                        } else {
                            poster = Some(MediaArtwork::document_card(
                                &asset.title,
                                &ext.to_ascii_uppercase(),
                                &asset.notes,
                            ));
                        }
                    } else {
                        poster = self.try_shell_thumbnail(file, 1400).await.or_else(|| {
                            Some(MediaArtwork::document_card(
                                &asset.title,
                                &ext.to_ascii_uppercase(),
                                &asset.notes,
                            ))
                        });
                    }
                }
                MediaKind::Audio => {
                    let analysis = analyze_audio(file);
                    asset.duration_seconds = analysis.duration_seconds;
                    asset.waveform_peaks = analysis.waveform_peaks;
                }
                MediaKind::Model3D => {
                    let mut rich = asset.rich_metadata.clone().unwrap_or_default();
                    rich.model_3d_format = Some(ext.to_ascii_uppercase());
                    asset.rich_metadata = Some(rich);
                    poster = self
                        .try_shell_thumbnail(file, 1400)
                        .await
                        .or_else(|| Some(MediaArtwork::model_3d_card(&asset.title, &ext)));
                }
            }
        }

        let image = poster.unwrap_or_else(|| {
            MediaArtwork::card(
                &asset.title,
                asset
                    .source_domain
                    .as_deref()
                    .unwrap_or_else(|| asset.media_kind.localized_label()),
                &asset.notes,
                &asset.waveform_peaks,
            )
        });

        let (w, h) = if asset.media_kind == MediaKind::Document {
            (0, 0)
        } else {
            natural_dims.unwrap_or((image.width() as i32, image.height() as i32))
        };
        asset.pixel_width = w;
        asset.pixel_height = h;

        let grid_max_side = if asset.media_kind == MediaKind::WebBookmark {
            720
        } else {
            ThumbnailTier::Grid520.max_side()
        };
        let grid = self.write_thumbnail_tiers(asset.id, &image, grid_max_side)?;

        if !matches!(asset.media_kind, MediaKind::Audio | MediaKind::Document) {
            asset.dominant_colors = ColorExtractor::extract_dominant_colors(&grid, 6);
        }
        Ok(())
    }

    fn write_thumbnail_tiers(
        &self,
        id: Uuid,
        image: &DynamicImage,
        grid_max_side: u32,
    ) -> CoreResult<DynamicImage> {
        let grid = MediaArtwork::resize(image, grid_max_side);
        let grid_jpeg = MediaArtwork::encode_jpeg(&grid, 86)?;
        write_atomic(&self.thumbnail_path(id, ThumbnailTier::Grid520), &grid_jpeg)?;
        let grid_alpha_path = self.alpha_thumbnail_path(id, ThumbnailTier::Grid520);
        let has_alpha = MediaArtwork::has_transparency(&grid);
        if has_alpha {
            let grid_png = MediaArtwork::encode_png(&grid)?;
            write_atomic(&grid_alpha_path, &grid_png)?;
        } else {
            remove_if_present(&grid_alpha_path)?;
        }

        let preview_path = self.thumbnail_path(id, ThumbnailTier::Preview1400);
        let preview_alpha_path = self.alpha_thumbnail_path(id, ThumbnailTier::Preview1400);
        if image.width().max(image.height()) > grid_max_side {
            let preview = MediaArtwork::resize(image, ThumbnailTier::Preview1400.max_side());
            let preview_jpeg = MediaArtwork::encode_jpeg(&preview, 88)?;
            write_atomic(&preview_path, &preview_jpeg)?;
            if MediaArtwork::has_transparency(&preview) {
                let preview_png = MediaArtwork::encode_png(&preview)?;
                write_atomic(&preview_alpha_path, &preview_png)?;
            } else {
                remove_if_present(&preview_alpha_path)?;
            }
        } else {
            remove_if_present(&preview_path)?;
            remove_if_present(&preview_alpha_path)?;
        }
        Ok(grid)
    }

    pub(crate) async fn try_shell_thumbnail(
        &self,
        file: &Path,
        max_side: u32,
    ) -> Option<DynamicImage> {
        let png_bytes = self
            .shell_thumb
            .generate_thumbnail_png(file, max_side)
            .await
            .ok()??;
        image::load_from_memory(&png_bytes).ok()
    }

    fn attach_extracted_metadata(bytes: &[u8], asset: &mut AssetRecord) {
        let extracted = ImageMetadataExtractor::extract_from_bytes(bytes);
        if extracted.photo_exif.is_none() && extracted.ai_generation.is_none() {
            return;
        }
        let mut rich = asset.rich_metadata.clone().unwrap_or_default();
        if let Some(exif) = extracted.photo_exif {
            rich.photo_exif = Some(exif);
        }
        if let Some(ai) = extracted.ai_generation {
            rich.ai_generation = Some(ai);
        }
        asset.rich_metadata = Some(rich);
    }

    /// Offline ingestion path for `.eaglepack`/`.library` `.url`/`.webloc` web bookmarks that
    /// already include a pre-rendered thumbnail screenshot, avoiding network/WebView stalls.
    pub async fn ingest_pre_resolved_web_page(
        &self,
        url: &Url,
        title: &str,
        notes: &str,
        domain: &str,
        poster: DynamicImage,
        folder_id: Option<Uuid>,
    ) -> CoreResult<MediaImportResult> {
        let asset_id = Uuid::new_v4();
        let temp_dir = std::env::temp_dir().join(format!("charkle-offline-bm-{}", Uuid::new_v4()));
        fs::create_dir_all(&temp_dir)?;
        struct TempGuard(PathBuf);
        impl Drop for TempGuard {
            fn drop(&mut self) {
                let _ = fs::remove_dir_all(&self.0);
            }
        }
        let _guard = TempGuard(temp_dir.clone());

        let base = Self::clean_name(if title.trim().is_empty() {
            domain
        } else {
            title
        });
        let file_name = format!("{base}.url");
        let staged = temp_dir.join(&file_name);
        fs::write(&staged, format!("[InternetShortcut]\r\nURL={url}\r\n"))?;
        let digests = Self::digests(&staged)?;

        let mut asset = AssetRecord::new(
            if title.trim().is_empty() {
                domain.to_string()
            } else {
                title.to_string()
            },
            file_name,
        );
        asset.id = asset_id;
        asset.folder_id = folder_id;
        asset.content_hash = digests.sha256;
        asset.media_kind = MediaKind::WebBookmark;
        asset.mime_type = "text/uri-list".to_string();
        asset.file_size_bytes = digests.bytes;
        asset.source_url = Some(url.to_string());
        asset.source_domain = Some(domain.to_string());
        asset.notes = notes.to_string();
        asset.is_local_original_cached = true;
        if !notes.trim().is_empty() {
            asset.rich_metadata = Some(AssetRichMetadata {
                text_excerpt: Some(notes.to_string()),
                ..AssetRichMetadata::default()
            });
        }
        asset.ocr_text = Some(format!("{}\n{}", asset.title, domain));

        let title_owned = asset.title.clone();
        self.render_and_write_thumbnails(&staged, &mut asset, Some(&title_owned), Some(poster))
            .await?;
        let installed = self.install_original(&staged, &asset, false)?;
        Ok(MediaImportResult {
            asset,
            original_path: installed,
        })
    }

    /// Re-renders thumbnails, dimensions, metadata, audio waveforms, and dominant colors for
    /// a remotely discovered/updated asset from a local file without mutating user annotations.
    pub async fn refresh_from_file(
        &self,
        mut asset: AssetRecord,
        file: &Path,
    ) -> CoreResult<AssetRecord> {
        if asset.media_kind == MediaKind::WebBookmark && asset.has_attached_video_file() {
            // Preserve bookmark identity, title, excerpt, and custom cover when refreshing
            // an in-place attached video original; only generate a video frame poster if missing.
            if self
                .thumbnail_url(asset.id, ThumbnailTier::Grid520)
                .is_none()
            {
                if let Some(poster) = self.try_shell_thumbnail(file, 1400).await {
                    self.write_custom_poster(&poster, &mut asset)?;
                }
            }
            return Ok(asset);
        }
        if asset.media_kind == MediaKind::WebBookmark
            && asset.source_url.is_some()
            && self
                .thumbnail_url(asset.id, ThumbnailTier::Grid520)
                .is_some()
        {
            // Preserve existing bookmark cover & rich metadata when a released bookmark stub
            // syncs across devices without triggering a network webpage re-fetch.
            return Ok(asset);
        }
        let preferred = asset.title.clone();
        self.render_and_write_thumbnails(file, &mut asset, Some(&preferred), None)
            .await?;
        Ok(asset)
    }

    /// Strictly renders an externally edited original into this (staging) pipeline.
    ///
    /// Unlike normal ingest/refresh, rejects corrupt or half-written files with an error instead
    /// of silently falling back to a generic placeholder card, clears stale technical metadata
    /// fields before extraction, recomputes `mime_type` from `file`, and parses documents into
    /// a `ParsedDocumentBundle` for transactional `document_content_cache` / FTS5 updates.
    pub async fn refresh_from_file_strict(
        &self,
        mut asset: AssetRecord,
        file: &Path,
    ) -> CoreResult<(AssetRecord, Option<ParsedDocumentBundle>)> {
        let file_component = file
            .file_name()
            .and_then(|n| n.to_str())
            .filter(|s| !s.is_empty())
            .unwrap_or(&asset.file_name);
        asset.mime_type = Self::mime_type(file_component).to_string();
        if let Some(ref mut rich) = asset.rich_metadata {
            rich.photo_exif = None;
            rich.ai_generation = None;
            rich.text_excerpt = None;
            rich.video_metadata = None;
        }

        let ext = Path::new(file_component)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("")
            .to_ascii_lowercase();

        let mut poster: Option<DynamicImage> = None;
        let mut natural_dims: Option<(i32, i32)> = None;
        let mut parsed_document: Option<ParsedDocumentBundle> = None;
        let mut has_video_meta = false;

        match asset.media_kind {
            MediaKind::Image | MediaKind::AnimatedImage => {
                let raw_bytes = fs::read(file)?;
                if ext == "png" && ImageMetadataExtractor::is_animated_png(&raw_bytes) {
                    asset.media_kind = MediaKind::AnimatedImage;
                }
                if let Ok(img) = image::load_from_memory(&raw_bytes) {
                    natural_dims = Some((img.width() as i32, img.height() as i32));
                    poster = Some(img);
                }
                Self::attach_extracted_metadata(&raw_bytes, &mut asset);
                if poster.is_none() {
                    poster = self.try_shell_thumbnail(file, 1400).await;
                }
            }
            MediaKind::DesignFile => {
                if ext == "svg" {
                    let svg_bytes = fs::read(file)?;
                    if let Some(img) = MediaArtwork::render_svg(&svg_bytes, 1400) {
                        natural_dims = Some((img.width() as i32, img.height() as i32));
                        poster = Some(img);
                    }
                } else if let Ok(raw_bytes) = fs::read(file) {
                    if let Ok(img) = image::load_from_memory(&raw_bytes) {
                        natural_dims = Some((img.width() as i32, img.height() as i32));
                        poster = Some(img);
                    }
                    Self::attach_extracted_metadata(&raw_bytes, &mut asset);
                }
                if poster.is_none() {
                    poster = self.try_shell_thumbnail(file, 1400).await;
                }
            }
            MediaKind::Video => {
                poster = self.try_shell_thumbnail(file, 1400).await;
                let file_for_probe = file.to_path_buf();
                let probed = tokio::task::spawn_blocking(move || {
                    crate::media::VideoMetadataExtractor::extract_from_path(&file_for_probe)
                })
                .await
                .ok()
                .flatten();
                if let Some(meta) = probed {
                    has_video_meta = true;
                    if let (Some(w), Some(h)) = (meta.width, meta.height) {
                        if w > 0 && h > 0 {
                            natural_dims = Some((w as i32, h as i32));
                        }
                    }
                    asset.duration_seconds = meta.duration_seconds;
                    let mut rich = asset.rich_metadata.clone().unwrap_or_default();
                    rich.video_metadata = Some(meta);
                    asset.rich_metadata = Some(rich);
                }
            }
            MediaKind::Document => {
                let parsed = parse_document_file(
                    file,
                    asset.id,
                    Some(&asset.title),
                    Some(self.legacy_document_provider()),
                )
                .await?;
                let is_md = asset.is_markdown_document();
                let excerpt =
                    DocumentTextFormat::normalize_excerpt_text(&parsed.payload.plain_text, 1_200);
                let mut rich = asset.rich_metadata.clone().unwrap_or_default();
                rich.document = Some(parsed.rich_metadata.clone());
                rich.text_excerpt = if excerpt.is_empty() {
                    None
                } else {
                    Some(excerpt.clone())
                };
                if is_md {
                    rich.is_markdown = true;
                }
                asset.rich_metadata = Some(rich);
                poster = self.try_shell_thumbnail(file, 1400).await.or_else(|| {
                    Some(MediaArtwork::document_card(
                        &asset.title,
                        &ext.to_ascii_uppercase(),
                        if excerpt.is_empty() {
                            &parsed.payload.plain_text
                        } else {
                            &excerpt
                        },
                    ))
                });
                parsed_document = Some(parsed);
            }
            MediaKind::Audio => {
                let analysis = analyze_audio(file);
                asset.duration_seconds = analysis.duration_seconds;
                asset.waveform_peaks = analysis.waveform_peaks;
                if asset.duration_seconds.is_some() {
                    poster = Some(MediaArtwork::card(
                        &asset.title,
                        asset.media_kind.localized_label(),
                        &asset.notes,
                        &asset.waveform_peaks,
                    ));
                }
            }
            MediaKind::Model3D => {
                let mut rich = asset.rich_metadata.clone().unwrap_or_default();
                rich.model_3d_format = Some(ext.to_ascii_uppercase());
                asset.rich_metadata = Some(rich);
                poster = self.try_shell_thumbnail(file, 1400).await;
            }
            MediaKind::WebBookmark => {
                return Err(CoreError::InvalidOperation(
                    "网页书签不支持外部编辑刷新。".to_string(),
                ));
            }
        }

        if poster.is_none()
            && !has_video_meta
            && !(asset.media_kind == MediaKind::Audio && asset.duration_seconds.is_some())
        {
            return Err(CoreError::Media(format!(
                "无法读取「{}」的新内容。",
                asset.file_name
            )));
        }

        let image = poster.unwrap_or_else(|| {
            MediaArtwork::card(
                &asset.title,
                asset
                    .source_domain
                    .as_deref()
                    .unwrap_or_else(|| asset.media_kind.localized_label()),
                &asset.notes,
                &asset.waveform_peaks,
            )
        });
        let (w, h) = if asset.media_kind == MediaKind::Document {
            (0, 0)
        } else {
            natural_dims.unwrap_or((image.width() as i32, image.height() as i32))
        };
        asset.pixel_width = w;
        asset.pixel_height = h;
        let grid_max_side = ThumbnailTier::Grid520.max_side();
        let grid = self.write_thumbnail_tiers(asset.id, &image, grid_max_side)?;
        if !matches!(asset.media_kind, MediaKind::Audio | MediaKind::Document) {
            asset.dominant_colors = ColorExtractor::extract_dominant_colors(&grid, 6);
        }
        Ok((asset, parsed_document))
    }

    fn thumbnail_slots(&self, id: Uuid) -> [PathBuf; 4] {
        [
            self.thumbnail_path(id, ThumbnailTier::Grid520),
            self.alpha_thumbnail_path(id, ThumbnailTier::Grid520),
            self.thumbnail_path(id, ThumbnailTier::Preview1400),
            self.alpha_thumbnail_path(id, ThumbnailTier::Preview1400),
        ]
    }

    /// Publishes staged thumbnails into this library after recording a rollback backup inside
    /// `staged.directory/PreviousThumbnails` so a failed DB commit can restore prior thumbnails.
    pub fn publish_refreshed_thumbnails(&self, id: Uuid, staged: &MediaPipeline) -> CoreResult<()> {
        let preparing = staged.directory.join("PreparingBackup");
        let backup = staged.directory.join("PreviousThumbnails");
        let _ = fs::remove_dir_all(&preparing);
        let _ = fs::remove_dir_all(&backup);
        fs::create_dir_all(&preparing)?;

        let dests = self.thumbnail_slots(id);
        let sources = staged.thumbnail_slots(id);
        for (idx, dest) in dests.iter().enumerate() {
            if dest.is_file() {
                fs::copy(dest, preparing.join(format!("{idx}.bak")))?;
            }
        }
        fs::rename(&preparing, &backup)?;

        for (src, dest) in sources.iter().zip(dests.iter()) {
            if src.is_file() {
                replace_file_atomic(src, dest)?;
            } else {
                remove_if_present(dest)?;
            }
        }
        Ok(())
    }

    /// Restores previous thumbnails backed up by `publish_refreshed_thumbnails` when an
    /// external-edit transaction aborts after publishing files.
    pub fn restore_thumbnails_after_failed_refresh(&self, id: Uuid, staged: &MediaPipeline) {
        let backup = staged.directory.join("PreviousThumbnails");
        if !backup.is_dir() {
            return;
        }
        for (idx, dest) in self.thumbnail_slots(id).iter().enumerate() {
            let saved = backup.join(format!("{idx}.bak"));
            if saved.is_file() {
                let _ = replace_file_atomic(&saved, dest);
            } else {
                let _ = remove_if_present(dest);
            }
        }
    }

    /// Writes raw JPEG thumbnail bytes atomically to the requested tier cache path.
    pub fn write_thumbnail_bytes(
        &self,
        id: Uuid,
        tier: ThumbnailTier,
        bytes: &[u8],
    ) -> CoreResult<()> {
        let _ = remove_if_present(&self.alpha_thumbnail_path(id, tier));
        write_atomic(&self.thumbnail_path(id, tier), bytes)
    }

    /// Writes a custom poster image for an asset and updates dimensions + dominant colors.
    pub fn write_custom_poster(
        &self,
        image: &DynamicImage,
        asset: &mut AssetRecord,
    ) -> CoreResult<()> {
        asset.pixel_width = image.width() as i32;
        asset.pixel_height = image.height() as i32;
        let grid = self.write_thumbnail_tiers(asset.id, image, 720)?;
        asset.dominant_colors = ColorExtractor::extract_dominant_colors(&grid, 6);
        Ok(())
    }

    pub fn clean_name(raw: &str) -> String {
        let replaced: String = raw
            .chars()
            .map(|c| {
                if matches!(c, '/' | ':' | '\\' | '<' | '>' | '"' | '|' | '?' | '*')
                    || c.is_control()
                {
                    '-'
                } else {
                    c
                }
            })
            .collect();
        let trimmed: String = replaced.trim().chars().take(140).collect();
        if trimmed.is_empty() || trimmed == "." || trimmed == ".." {
            "Reference".to_string()
        } else {
            trimmed
        }
    }

    // =========================================================================
    // Cache Stats & LRU Eviction (respecting pinnedOffline on assets & boards)
    // =========================================================================

    pub fn thumbnail_bytes(&self) -> i64 {
        let base_bytes: i64 = [&self.thumbnails, &self.previews]
            .into_iter()
            .flat_map(|dir| fs::read_dir(dir).ok().into_iter().flatten())
            .flatten()
            .filter_map(|e| e.metadata().ok().map(|m| m.len() as i64))
            .sum();
        let clip_bytes: i64 = fs::read_dir(&self.clip_thumbnails)
            .ok()
            .into_iter()
            .flatten()
            .flatten()
            .flat_map(|asset_dir| fs::read_dir(asset_dir.path()).ok().into_iter().flatten())
            .flatten()
            .filter_map(|e| e.metadata().ok().map(|m| m.len() as i64))
            .sum();
        base_bytes + clip_bytes
    }

    pub fn original_entries(&self) -> Vec<OriginalEntry> {
        self.collect_original_entries(None).unwrap_or_default()
    }

    pub fn original_entries_with_db(&self, db: &LibraryDatabase) -> CoreResult<Vec<OriginalEntry>> {
        self.collect_original_entries(Some(db))
    }

    fn collect_original_entries(
        &self,
        db: Option<&LibraryDatabase>,
    ) -> CoreResult<Vec<OriginalEntry>> {
        let Ok(locations) = self.stored_original_locations() else {
            return Ok(Vec::new());
        };
        let mut out = Vec::new();
        let mut ambiguous_dirs: Vec<(Uuid, Vec<PathBuf>)> = Vec::new();

        for loc in locations {
            if !loc.is_directory {
                let bytes = fs::metadata(&loc.path).map(|m| m.len() as i64).unwrap_or(0);
                out.push(OriginalEntry {
                    id: loc.id,
                    path: loc.path,
                    bytes,
                });
                continue;
            }
            let files = Self::original_files_in_dir(&loc.path);
            if files.is_empty() {
                continue;
            }
            if files.len() > 1 && db.is_some() {
                ambiguous_dirs.push((loc.id, files));
            } else if let Some(resolved) = Self::resolve_original_from_files(&files, None) {
                let bytes = fs::metadata(&resolved).map(|m| m.len() as i64).unwrap_or(0);
                out.push(OriginalEntry {
                    id: loc.id,
                    path: resolved,
                    bytes,
                });
            }
        }

        if !ambiguous_dirs.is_empty() {
            let ids: Vec<Uuid> = ambiguous_dirs.iter().map(|(id, _)| *id).collect();
            let file_names = match db {
                Some(database) => database.fetch_asset_file_names_by_ids(&ids)?,
                None => HashMap::new(),
            };
            for (id, files) in ambiguous_dirs {
                let expected = file_names
                    .get(&id)
                    .map(|name| self.disk_storage_file_name(name));
                if let Some(resolved) =
                    Self::resolve_original_from_files(&files, expected.as_deref())
                {
                    let bytes = fs::metadata(&resolved).map(|m| m.len() as i64).unwrap_or(0);
                    out.push(OriginalEntry {
                        id,
                        path: resolved,
                        bytes,
                    });
                }
            }
        }
        Ok(out)
    }

    /// Returns `true` when the file on disk may contain an external edit not yet committed to DB:
    /// unreadable attributes, mismatched positive size, or mtime > 2s newer than `original_cache` touch.
    pub fn may_hold_unrefreshed_edit(
        file: &Path,
        asset: &AssetRecord,
        last_touched: Option<DateTime<Utc>>,
    ) -> bool {
        let Ok(meta) = fs::metadata(file) else {
            return true;
        };
        if asset.file_size_bytes > 0 && meta.len() as i64 != asset.file_size_bytes {
            return true;
        }
        if let (Some(touched), Ok(modified_sys)) = (last_touched, meta.modified()) {
            let modified: DateTime<Utc> = modified_sys.into();
            if modified > touched + chrono::Duration::seconds(2) {
                return true;
            }
        }
        false
    }

    /// Sets user-facing LRU original cache budget clamped to 2–100 GB.
    pub fn set_cache_budget_bytes(db: &LibraryDatabase, bytes: i64) -> CoreResult<i64> {
        let clamped = bytes.clamp(MIN_CACHE_BUDGET_BYTES, MAX_CACHE_BUDGET_BYTES);
        db.set_state(CACHE_BUDGET_STATE_KEY, Some(&clamped))?;
        Ok(clamped)
    }

    /// Reverts a `WebBookmark` asset holding a locally downloaded video back to its lightweight
    /// `.md` / `.url` bookmark stub, deleting the local video file and returning net freed bytes.
    ///
    /// Preserves the asset UUID, title, tags, notes, rating, cover artwork, `rich_metadata`
    /// (including `social_post`, `web_page`, and `video_clip_annotations`), and clip thumbnails.
    pub fn revert_bookmark_video_original_to_stub(
        &self,
        asset: &mut AssetRecord,
    ) -> CoreResult<i64> {
        if asset.media_kind != MediaKind::WebBookmark || !asset.has_attached_video_file() {
            return Err(CoreError::InvalidOperation(
                "仅支持释放已合并到网页/视频书签的本地视频缓存。".to_string(),
            ));
        }

        let old_video_path = self.cached_original(asset);
        let old_bytes = old_video_path
            .as_ref()
            .and_then(|p| fs::metadata(p).ok().map(|m| m.len() as i64))
            .unwrap_or_else(|| asset.file_size_bytes.max(0));

        let stem_src = if !asset.title.trim().is_empty() {
            asset.title.trim().to_string()
        } else {
            Path::new(&asset.file_name)
                .file_stem()
                .and_then(|s| s.to_str())
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .unwrap_or("Bookmark")
                .to_string()
        };
        let clean_stem = Self::clean_name(&stem_src);

        let (stub_ext, stub_mime, stub_bytes): (&str, &str, Vec<u8>) = if let Some(post) = asset
            .rich_metadata
            .as_ref()
            .and_then(|r| r.social_post.as_ref())
        {
            let resolved = ResolvedSocialPost {
                metadata: post.clone(),
                primary_media_download_url: None,
                primary_media_kind: None,
                primary_thumbnail_url: None,
                extracted_tags: Vec::new(),
            };
            (
                "md",
                "text/markdown",
                resolved.markdown_document().into_bytes(),
            )
        } else {
            let target_url = asset
                .source_url
                .as_deref()
                .map(str::trim)
                .filter(|s| !s.is_empty())
                .or_else(|| {
                    asset
                        .rich_metadata
                        .as_ref()
                        .and_then(|r| r.web_page.as_ref())
                        .and_then(|w| w.canonical_url.as_deref())
                        .map(str::trim)
                        .filter(|s| !s.is_empty())
                })
                .unwrap_or("https://charkle.app");
            (
                "url",
                "text/uri-list",
                format!("[InternetShortcut]\r\nURL={target_url}\r\n").into_bytes(),
            )
        };

        let staged_stub = self.staging.join(format!(
            "release-stub-{}.{stub_ext}",
            Uuid::new_v4().simple()
        ));
        fs::write(&staged_stub, &stub_bytes)?;
        let digests = match Self::digests(&staged_stub) {
            Ok(d) => d,
            Err(err) => {
                let _ = fs::remove_file(&staged_stub);
                return Err(err);
            }
        };

        let new_file_name = Self::storage_file_name(&format!("{clean_stem}.{stub_ext}"));
        let mut stub_target = asset.clone();
        stub_target.file_name = new_file_name.clone();
        let new_dest = self.original_path(&stub_target);

        // Remove the old video file with brief retries for transient Windows sharing locks
        // (e.g. an HTML5 `<video>` element tearing down its range reader).
        if let Some(ref old_path) = old_video_path {
            if old_path != &new_dest && old_path.exists() {
                let mut last_err: Option<std::io::Error> = None;
                let mut removed = false;
                for attempt in 0..4 {
                    match fs::remove_file(old_path) {
                        Ok(()) => {
                            removed = true;
                            break;
                        }
                        Err(err) if err.kind() == std::io::ErrorKind::NotFound => {
                            removed = true;
                            break;
                        }
                        Err(err) => {
                            last_err = Some(err);
                            if attempt < 3 {
                                std::thread::sleep(std::time::Duration::from_millis(80));
                            }
                        }
                    }
                }
                if !removed {
                    let _ = fs::remove_file(&staged_stub);
                    let detail = last_err
                        .map(|e| e.to_string())
                        .unwrap_or_else(|| "文件正被占用".to_string());
                    return Err(CoreError::Media(format!(
                        "本地视频文件正被占用，暂时无法释放空间，请暂停播放后重试：{detail}"
                    )));
                }
            }
        }

        if let Err(err) = self.install_original(&staged_stub, &stub_target, true) {
            let _ = fs::remove_file(&staged_stub);
            return Err(err);
        }

        asset.file_name = new_file_name;
        asset.mime_type = stub_mime.to_string();
        asset.content_hash = digests.sha256;
        asset.file_size_bytes = digests.bytes;
        asset.is_local_original_cached = true;
        asset.pinned_offline = false;
        if let Some(ref mut rich) = asset.rich_metadata {
            rich.video_metadata = None;
        }

        Ok((old_bytes - digests.bytes).max(0))
    }

    /// Computes live cache stats and optionally runs LRU eviction when `original_cache_bytes > budget`.
    /// Never evicts assets protected by `pinned_offline` (asset or pinned Moodboard), pending local
    /// content edits, unrefreshed external edits, or unbacked local files.
    /// Downloaded video bookmarks (`WebBookmark` with bound video) are treated as reclaimable temporary cache
    /// when unpinned, reverting cleanly to lightweight online bookmark stubs on eviction.
    pub fn cache_stats_and_evict(
        &self,
        db: &LibraryDatabase,
        evict: bool,
        keeping: &HashSet<Uuid>,
        budget_override: Option<i64>,
    ) -> CoreResult<CacheStats> {
        let (stats, _, _) =
            self.cache_stats_and_evict_with_options(db, evict, keeping, budget_override, true)?;
        Ok(stats)
    }

    /// Runs `cache_stats_and_evict` and also returns `(reverted_bookmark_video_ids, evicted_other_count)`
    /// so callers can synchronize secondary backends, dedup fingerprints, and `LibraryChanged` events
    /// without re-scanning the library.
    pub fn cache_stats_and_evict_with_report(
        &self,
        db: &LibraryDatabase,
        evict: bool,
        keeping: &HashSet<Uuid>,
        budget_override: Option<i64>,
    ) -> CoreResult<(CacheStats, Vec<Uuid>, usize)> {
        self.cache_stats_and_evict_with_options(db, evict, keeping, budget_override, true)
    }

    pub fn cache_stats_and_evict_with_options(
        &self,
        db: &LibraryDatabase,
        evict: bool,
        keeping: &HashSet<Uuid>,
        budget_override: Option<i64>,
        can_evict_cloud_originals: bool,
    ) -> CoreResult<(CacheStats, Vec<Uuid>, usize)> {
        self.cleanup_deleted_media(db)?;

        let default_budget = CacheStats::default().budget_bytes;
        let persisted_budget = db
            .state::<i64>(CACHE_BUDGET_STATE_KEY)?
            .unwrap_or(default_budget);
        let budget = match budget_override {
            Some(b) => b.max(0),
            None => persisted_budget,
        };
        let sync_cfg = db.state::<crate::models::sync::DriveSyncConfig>("driveConfig")?;
        let pinned = db.protected_asset_ids()?;
        let files = self.original_entries_with_db(db)?;
        let total_size: i64 = files.iter().map(|e| e.bytes).sum();

        // Single SQL query identifies all locally cached downloaded video bookmarks (zero N+1).
        let all_video_bookmarks = db.active_video_bookmark_ids()?;
        let mut bookmark_video_ids: HashSet<Uuid> = files
            .iter()
            .filter(|e| all_video_bookmarks.contains(&e.id))
            .map(|e| e.id)
            .collect();

        let has_cloud_backend = sync_cfg
            .as_ref()
            .is_some_and(|cfg| !cfg.enabled_cloud_backends().is_empty());
        let cloud_eviction_allowed = can_evict_cloud_originals && has_cloud_backend;

        let mut planned: Vec<(Uuid, PathBuf, bool)> = Vec::new();
        if evict && total_size > budget {
            let bound: HashSet<Uuid> = db
                .asset_drive_bindings()?
                .into_iter()
                .map(|(_, id)| id)
                .collect();
            let pending = db.pending_content_asset_ids(0, None)?;
            let has_sync_destination = sync_cfg.as_ref().is_some_and(|cfg| {
                cfg.enabled_backends().iter().any(|b| {
                    b.mode != crate::models::sync::DriveTransportMode::LocalOnly
                        || !b.local_library_path.trim().is_empty()
                })
            });
            let pending_content: HashSet<Uuid> = if has_sync_destination {
                pending
            } else {
                pending.intersection(&bound).copied().collect()
            };
            let recoverable: HashSet<Uuid> = if cloud_eviction_allowed {
                bound
            } else {
                HashSet::new()
            };
            let access: HashMap<Uuid, DateTime<Utc>> = db.original_access_times()?;
            let leased = self.cache_leases.asset_ids();

            let mut candidates: Vec<&OriginalEntry> = files
                .iter()
                .filter(|e| {
                    !pinned.contains(&e.id)
                        && !keeping.contains(&e.id)
                        && !leased.contains(&e.id)
                        && !pending_content.contains(&e.id)
                        && (recoverable.contains(&e.id) || bookmark_video_ids.contains(&e.id))
                })
                .collect();

            candidates.sort_by(|a, b| {
                let ta = access.get(&a.id).copied();
                let tb = access.get(&b.id).copied();
                ta.cmp(&tb)
                    .then_with(|| format_swift_uuid(&a.id).cmp(&format_swift_uuid(&b.id)))
            });

            let mut projected_size = total_size;
            for entry in candidates {
                if projected_size <= budget {
                    break;
                }
                planned.push((
                    entry.id,
                    entry.path.clone(),
                    bookmark_video_ids.contains(&entry.id),
                ));
                projected_size -= entry.bytes;
            }
        }

        let (reverted_bookmark_ids, evicted_other_count) = if planned.is_empty() {
            (Vec::new(), 0usize)
        } else {
            db.evict_cache_candidates_tx(
                &planned,
                |asset, expected_path, is_bookmark_video, last_touched| {
                    let Some(current) = self.cached_original(asset) else {
                        return Ok(None);
                    };
                    if current != expected_path && !is_same_file_entry(&current, expected_path) {
                        return Ok(None);
                    }
                    if Self::may_hold_unrefreshed_edit(&current, asset, last_touched) {
                        return Ok(None);
                    }
                    if is_bookmark_video {
                        if asset.is_trashed || !asset.has_attached_video_file() {
                            return Ok(None);
                        }
                        match self.cache_leases.evict_if_unleased(asset.id, || {
                            self.revert_bookmark_video_original_to_stub(asset)
                        }) {
                            Some(Ok(_)) => Ok(Some(true)),
                            Some(Err(_)) | None => Ok(None),
                        }
                    } else {
                        if asset.drive_file_id.is_none() {
                            return Ok(None);
                        }
                        let removed = self
                            .cache_leases
                            .evict_if_unleased(asset.id, || {
                                self.remove_original_entry(&current).is_ok()
                            })
                            .unwrap_or(false);
                        if removed || self.cached_original(asset).is_none() {
                            Ok(Some(false))
                        } else {
                            Ok(None)
                        }
                    }
                },
            )?
        };
        for id in &reverted_bookmark_ids {
            bookmark_video_ids.remove(id);
        }

        let live_files = if evict && (!reverted_bookmark_ids.is_empty() || evicted_other_count > 0)
        {
            self.original_entries_with_db(db)?
        } else {
            files
        };
        let live_total_size: i64 = live_files.iter().map(|e| e.bytes).sum();
        let live_count = live_files.len();
        let pinned_bytes: i64 = live_files
            .iter()
            .filter(|e| pinned.contains(&e.id))
            .map(|e| e.bytes)
            .sum();

        let mut downloaded_video_bytes: i64 = 0;
        let mut downloaded_video_count: usize = 0;
        let mut reclaimable_video_bytes: i64 = 0;
        let mut reclaimable_video_count: usize = 0;
        for entry in &live_files {
            if bookmark_video_ids.contains(&entry.id) {
                downloaded_video_bytes += entry.bytes;
                downloaded_video_count += 1;
                if !pinned.contains(&entry.id) {
                    reclaimable_video_bytes += entry.bytes;
                    reclaimable_video_count += 1;
                }
            }
        }

        Ok((
            CacheStats {
                thumbnail_bytes: self.thumbnail_bytes(),
                original_cache_bytes: live_total_size,
                pinned_offline_bytes: pinned_bytes,
                budget_bytes: persisted_budget,
                cached_original_count: live_count,
                pinned_asset_count: pinned.len(),
                downloaded_video_bytes,
                downloaded_video_count,
                reclaimable_video_bytes,
                reclaimable_video_count,
            },
            reverted_bookmark_ids,
            evicted_other_count,
        ))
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
            | 0xE0100..=0xE01EF
            | 0x1F3FB..=0x1F3FF
            | 0x200D
    )
}

/// Truncates `s` to at most `max_bytes` UTF-8 bytes without splitting inside a Unicode character
/// or combining/ZWJ grapheme cluster.
pub(crate) fn truncate_utf8_graphemes(s: &str, max_bytes: usize) -> &str {
    if s.len() <= max_bytes {
        return s;
    }
    let mut end = 0usize;
    let mut chars = s.char_indices().peekable();
    while let Some((start_idx, first_ch)) = chars.next() {
        let mut cluster_end = start_idx + first_ch.len_utf8();
        let mut expect_zwj_next = first_ch == '\u{200D}';
        while let Some(&(next_idx, next_ch)) = chars.peek() {
            if expect_zwj_next || is_grapheme_extender(next_ch) {
                chars.next();
                cluster_end = next_idx + next_ch.len_utf8();
                expect_zwj_next = next_ch == '\u{200D}';
            } else {
                break;
            }
        }
        if cluster_end <= max_bytes {
            end = cluster_end;
        } else {
            break;
        }
    }
    &s[..end]
}

fn has_safe_save_temp_suffix(name: &str) -> bool {
    let bytes = name.as_bytes();
    if bytes.len() < 19 {
        return false;
    }
    let tail = &bytes[bytes.len() - 19..];
    &tail[0..4] == b".sb-"
        && tail[4..12].iter().all(u8::is_ascii_hexdigit)
        && tail[12] == b'-'
        && tail[13..19].iter().all(u8::is_ascii_alphanumeric)
}

fn file_mtime_key(path: &Path) -> (i128, u32) {
    let Ok(meta) = fs::symlink_metadata(path) else {
        return (i128::MIN, 0);
    };
    let Ok(modified) = meta.modified() else {
        return (i128::MIN, 0);
    };
    match modified.duration_since(UNIX_EPOCH) {
        Ok(d) => (d.as_secs() as i128, d.subsec_nanos()),
        Err(e) => {
            let d = e.duration();
            (-(d.as_secs() as i128) - 1, 1_000_000_000 - d.subsec_nanos())
        }
    }
}

fn is_same_file_entry(a: &Path, b: &Path) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::MetadataExt;
        if let (Ok(ma), Ok(mb)) = (fs::symlink_metadata(a), fs::symlink_metadata(b)) {
            return ma.dev() == mb.dev() && ma.ino() == mb.ino();
        }
        false
    }
    #[cfg(not(unix))]
    {
        match (fs::canonicalize(a), fs::canonicalize(b)) {
            (Ok(ca), Ok(cb)) => ca == cb,
            _ => false,
        }
    }
}

fn is_transient_replace_io_error(err: &std::io::Error) -> bool {
    matches!(
        err.kind(),
        std::io::ErrorKind::PermissionDenied | std::io::ErrorKind::AlreadyExists
    ) || matches!(err.raw_os_error(), Some(5 | 32 | 33))
}

fn replace_file_atomic(src: &Path, dst: &Path) -> CoreResult<()> {
    if let Some(parent) = dst.parent() {
        fs::create_dir_all(parent)?;
    }
    // Fast path: direct rename is atomic on POSIX and succeeds on Windows when `dst` is absent.
    if fs::rename(src, dst).is_ok() {
        return Ok(());
    }

    // Safe backup-swap path (critical on Windows where `fs::rename` fails when `dst` exists and
    // deleting `dst` first would create a 404 window for concurrent Range readers).
    // Uses dot-prefixed `.tmp` names so `is_original_candidate` never treats transient swaps as Save As copies.
    let mut last_err: Option<std::io::Error> = None;
    for attempt in 0..4 {
        let backup = dst.with_file_name(format!(".charkle-swap-{}.tmp", Uuid::new_v4().simple()));
        let moved_existing = if dst.exists() {
            match fs::rename(dst, &backup) {
                Ok(()) => true,
                Err(err) if err.kind() == std::io::ErrorKind::NotFound => false,
                Err(err) => {
                    let retryable = is_transient_replace_io_error(&err);
                    last_err = Some(err);
                    if retryable && attempt < 3 {
                        std::thread::sleep(std::time::Duration::from_millis(
                            40 * (attempt as u64 + 1),
                        ));
                        continue;
                    }
                    break;
                }
            }
        } else {
            false
        };

        match fs::rename(src, dst) {
            Ok(()) => {
                if moved_existing {
                    let _ = fs::remove_file(&backup);
                }
                return Ok(());
            }
            Err(err) => {
                if moved_existing {
                    let _ = fs::rename(&backup, dst);
                }
                let retryable = is_transient_replace_io_error(&err);
                last_err = Some(err);
                if retryable && attempt < 3 {
                    std::thread::sleep(std::time::Duration::from_millis(40 * (attempt as u64 + 1)));
                    continue;
                }
                break;
            }
        }
    }

    // Cross-volume fallback: stage into a sibling temp file on `dst`'s filesystem so the final
    // swap remains atomic instead of truncating `dst` in-place via `fs::copy(src, dst)`.
    let sibling_tmp = dst.with_file_name(format!(".charkle-copy-{}.tmp", Uuid::new_v4().simple()));
    if let Err(copy_err) = fs::copy(src, &sibling_tmp) {
        let _ = fs::remove_file(&sibling_tmp);
        return Err(last_err.unwrap_or(copy_err).into());
    }
    let backup = dst.with_file_name(format!(".charkle-swap-{}.tmp", Uuid::new_v4().simple()));
    let moved_existing = dst.exists() && fs::rename(dst, &backup).is_ok();
    match fs::rename(&sibling_tmp, dst) {
        Ok(()) => {
            if moved_existing {
                let _ = fs::remove_file(&backup);
            }
            let _ = fs::remove_file(src);
            Ok(())
        }
        Err(rename_err) => {
            if moved_existing {
                let _ = fs::rename(&backup, dst);
            }
            let _ = fs::remove_file(&sibling_tmp);
            Err(last_err.unwrap_or(rename_err).into())
        }
    }
}

fn write_atomic(dst: &Path, bytes: &[u8]) -> CoreResult<()> {
    if let Some(parent) = dst.parent() {
        fs::create_dir_all(parent)?;
    }
    let tmp = dst.with_extension(format!("tmp-{}", Uuid::new_v4().simple()));
    fs::write(&tmp, bytes)?;
    replace_file_atomic(&tmp, dst)
}

fn remove_if_present(path: &Path) -> CoreResult<()> {
    match fs::remove_file(path) {
        Ok(()) => Ok(()),
        Err(e) if e.kind() == std::io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e.into()),
    }
}

// =============================================================================
// First-Launch Curated Sample Library Seeder
// =============================================================================

struct SampleSpec {
    title: &'static str,
    file_name: &'static str,
    folder_name: &'static str,
    tags: &'static [&'static str],
    rating: i32,
    notes: &'static str,
    width: u32,
    height: u32,
    bg_hex: &'static str,
    accent_hex: &'static str,
    secondary_hex: &'static str,
}

const SAMPLE_SPECS: &[SampleSpec] = &[
    SampleSpec {
        title: "Dark Admin Dashboard",
        file_name: "Dark Admin Dashboard.png",
        folder_name: "UI Inspiration",
        tags: &["dashboard", "dark-ui", "analytics", "暗黑仪表盘"],
        rating: 5,
        notes:
            "Clean dark obsidian surfaces with electric cobalt data series and hairline dividers.",
        width: 1200,
        height: 820,
        bg_hex: "#0E1015",
        accent_hex: "#2A60E0",
        secondary_hex: "#1A1E2A",
    },
    SampleSpec {
        title: "Serif Typography Poster — Zurich 2026",
        file_name: "Serif Typography Poster.png",
        folder_name: "Typography",
        tags: &["serif", "poster", "typography", "瑞士排版", "海报"],
        rating: 5,
        notes: "High-contrast serif display type with asymmetric Swiss grid margins.",
        width: 840,
        height: 1180,
        bg_hex: "#F4EFE6",
        accent_hex: "#D93829",
        secondary_hex: "#191816",
    },
    SampleSpec {
        title: "Warm Financial Editorial Spread",
        file_name: "Warm Editorial Spread.png",
        folder_name: "Editorial",
        tags: &["editorial", "warm", "magazine", "暖色调", "排版"],
        rating: 4,
        notes: "Paper cream background with warm amber highlights and structured metrics.",
        width: 1160,
        height: 860,
        bg_hex: "#F7F1E5",
        accent_hex: "#C46A34",
        secondary_hex: "#E7C28D",
    },
    SampleSpec {
        title: "Automation Hero Blue",
        file_name: "Automation Hero Blue.png",
        folder_name: "UI Inspiration",
        tags: &["hero", "saas", "blue", "landing-page", "蓝色"],
        rating: 5,
        notes: "Deep cobalt radial lighting with crisp white typography and pill CTA.",
        width: 1280,
        height: 760,
        bg_hex: "#0A1638",
        accent_hex: "#2A60E0",
        secondary_hex: "#4EA1FF",
    },
    SampleSpec {
        title: "Bauhaus Form & Rhythm Study",
        file_name: "Bauhaus Form Study.png",
        folder_name: "Typography",
        tags: &["bauhaus", "geometric", "poster", "包豪斯", "几何"],
        rating: 4,
        notes: "Primary vermilion, ochre, and cobalt shapes balanced on matte charcoal.",
        width: 960,
        height: 960,
        bg_hex: "#1D1E22",
        accent_hex: "#DC3E2B",
        secondary_hex: "#E6A91A",
    },
    SampleSpec {
        title: "Emerald Mobile Fintech Wallet",
        file_name: "Emerald Fintech Mobile.png",
        folder_name: "UI Inspiration",
        tags: &["mobile", "fintech", "emerald", "ios", "金融App"],
        rating: 4,
        notes: "Portrait card hierarchy with translucent emerald card and tabular numbers.",
        width: 760,
        height: 1160,
        bg_hex: "#111615",
        accent_hex: "#10B981",
        secondary_hex: "#1F2A27",
    },
    SampleSpec {
        title: "Monospace Workflow Monitor",
        file_name: "Monospace Workflow Monitor.png",
        folder_name: "UI Inspiration",
        tags: &["developer", "terminal", "dark-ui", "monospace", "工具"],
        rating: 5,
        notes: "High-density technical telemetry panel with crisp status pills.",
        width: 1200,
        height: 800,
        bg_hex: "#141517",
        accent_hex: "#5B8DEF",
        secondary_hex: "#24272C",
    },
    SampleSpec {
        title: "Terracotta Studio — Ceramic Glaze Studies",
        file_name: "Terracotta Studio Identity.png",
        folder_name: "",
        tags: &["ceramic", "terracotta", "minimal", "品牌", "陶土色"],
        rating: 4,
        notes: "Earthy terracotta primary swatch paired with chalk off-white stationery.",
        width: 900,
        height: 1100,
        bg_hex: "#F2ECE3",
        accent_hex: "#BA6B55",
        secondary_hex: "#D4A373",
    },
    SampleSpec {
        title: "Limestone Courtyard — Study in Shadow",
        file_name: "Limestone Courtyard.png",
        folder_name: "Architecture",
        tags: &["architecture", "limestone", "建筑", "午后"],
        rating: 5,
        notes: "A low sun cuts across three stone thresholds.",
        width: 1200,
        height: 900,
        bg_hex: "#E8E2D6",
        accent_hex: "#8C7D6B",
        secondary_hex: "#C8B8A6",
    },
    SampleSpec {
        title: "Herbarium — Silver Eucalyptus",
        file_name: "Silver Eucalyptus.png",
        folder_name: "",
        tags: &["botanical", "sage", "植物", "叶片"],
        rating: 4,
        notes: "An archival plate studying stems and paired leaves.",
        width: 900,
        height: 1160,
        bg_hex: "#F4F3EE",
        accent_hex: "#6B8E76",
        secondary_hex: "#A8BEB0",
    },
];

pub struct SampleLibrarySeeder;

impl SampleLibrarySeeder {
    /// Seeds the 10 curated starter assets, folders, and starter Freeform Moodboard if DB is empty.
    pub async fn seed_if_empty(db: &LibraryDatabase, media: &MediaPipeline) -> CoreResult<bool> {
        if !db.is_empty()? {
            return Ok(false);
        }

        let mut folder_ids: HashMap<&str, Uuid> = HashMap::new();
        for (idx, name) in ["UI Inspiration", "Typography", "Editorial", "Architecture"]
            .into_iter()
            .enumerate()
        {
            let mut folder = FolderRecord::new(name, None);
            folder.sort_order = idx as i32;
            db.record(
                crate::models::sync::SyncOperationChange::Folder(folder.clone()),
                true,
            )?;
            folder_ids.insert(name, folder.id);
        }

        let mut seeded_assets = Vec::with_capacity(SAMPLE_SPECS.len());
        for spec in SAMPLE_SPECS {
            let png = Self::render_sample_png(spec)?;
            let folder_id = if spec.folder_name.is_empty() {
                None
            } else {
                folder_ids.get(spec.folder_name).copied()
            };
            let mut imported = media
                .ingest(
                    CaptureInput::ImageData {
                        data: png,
                        suggested_name: spec.file_name.to_string(),
                        source_url: None,
                    },
                    folder_id,
                    None,
                )
                .await?;
            imported.asset.title = spec.title.to_string();
            imported.asset.tags = spec.tags.iter().map(|t| (*t).to_string()).collect();
            imported.asset.rating = spec.rating;
            imported.asset.notes = spec.notes.to_string();
            let saved = db.save_asset_locally(&imported.asset, true)?;
            db.touch_original(saved.id, Utc::now())?;
            seeded_assets.push(saved);
        }

        // Starter Freeform Moodboard matching DELTA_SYNC_SPEC.md §1.2
        let mut board = MoodboardDocument::new("光、纸与泥 · Light, Paper & Clay");
        board.subtitle = "自由画布示例情绪板 · 光影与材质参考".to_string();
        board.mode = BoardLayoutMode::Freeform;
        board.viewport_center = BoardPoint::new(540.0, 360.0);
        board.viewport_zoom = 1.0;

        let mut palette = Vec::new();
        let starter_picks: Vec<&AssetRecord> = seeded_assets.iter().rev().take(4).collect();
        for (idx, asset) in starter_picks.iter().enumerate() {
            let col = (idx % 2) as f64;
            let row = (idx / 2) as f64;
            let w = 320.0;
            let h = (w / asset.aspect_ratio().clamp(0.6, 1.8)).round();
            board.nodes.push(BoardNode {
                id: Uuid::new_v4(),
                kind: BoardNodeKind::AssetRef {
                    asset_id: asset.id,
                    crop: None,
                    weight: if idx == 0 { 2 } else { 1 },
                    autoplay_loop: true,
                },
                frame: BoardRect::new(40.0 + col * 356.0, 40.0 + row * 380.0, w, h),
                z_index: idx as i32,
                rotation_degrees: 0.0,
                flip_horizontal: false,
                flip_vertical: false,
                is_locked: false,
                editorial_order: idx as i32,
                updated_at: Utc::now(),
            });
            if let Some(first_color) = asset.dominant_colors.first() {
                palette.push(first_color.clone());
            }
        }
        board.nodes.push(BoardNode {
            id: Uuid::new_v4(),
            kind: BoardNodeKind::Note {
                title: Some("方向说明".to_string()),
                text: "克制中性画布上的材质光影与版式节奏参考。".to_string(),
                style: NoteStyle::Warm,
                font_size: 14.0,
            },
            frame: BoardRect::new(760.0, 40.0, 240.0, 150.0),
            z_index: 10,
            rotation_degrees: 0.0,
            flip_horizontal: false,
            flip_vertical: false,
            is_locked: false,
            editorial_order: 10,
            updated_at: Utc::now(),
        });
        board.extracted_palette = palette;
        let _ = db.save_board_locally(&board)?;
        Ok(true)
    }

    fn render_sample_png(spec: &SampleSpec) -> CoreResult<Vec<u8>> {
        let bg = parse_hex_rgb(spec.bg_hex).unwrap_or([246, 246, 245]);
        let accent = parse_hex_rgb(spec.accent_hex).unwrap_or([42, 96, 224]);
        let sec = parse_hex_rgb(spec.secondary_hex).unwrap_or([220, 220, 218]);

        let (w, h) = (spec.width, spec.height);
        let mut img = RgbaImage::from_pixel(w, h, Rgba([bg[0], bg[1], bg[2], 255]));
        fill_rect(
            &mut img,
            w / 14,
            h / 14,
            w - (w / 7),
            h - (h / 7),
            Rgba([sec[0], sec[1], sec[2], 255]),
        );
        fill_circle(
            &mut img,
            (w * 2) / 3,
            h / 3,
            w.min(h) / 4,
            Rgba([accent[0], accent[1], accent[2], 255]),
        );
        draw_rect_outline(
            &mut img,
            w / 14,
            h / 14,
            w - (w / 7),
            h - (h / 7),
            3,
            Rgba([accent[0], accent[1], accent[2], 180]),
        );
        MediaArtwork::encode_png(&DynamicImage::ImageRgba8(img))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use tempfile::tempdir;

    #[test]
    fn replace_file_atomic_swaps_existing_file_cleanly_without_leftover_backups() {
        let tmp = tempdir().unwrap();
        let dst = tmp.path().join("video.mp4");
        let src = tmp.path().join("staged-video.mp4");

        fs::write(&dst, b"old-bytes-0123456789").unwrap();
        fs::write(&src, b"new-cloud-video-payload-abcdef").unwrap();

        replace_file_atomic(&src, &dst).unwrap();

        assert_eq!(fs::read(&dst).unwrap(), b"new-cloud-video-payload-abcdef");
        assert!(!src.exists(), "source staged file should be moved");
        let entries: Vec<String> = fs::read_dir(tmp.path())
            .unwrap()
            .filter_map(|e| e.ok())
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .collect();
        assert_eq!(
            entries,
            vec!["video.mp4".to_string()],
            "no temporary .bak files should remain after atomic swap"
        );
    }
}
