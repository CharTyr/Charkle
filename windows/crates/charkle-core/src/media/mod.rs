//! 8-kind media pipeline, EXIF/AI prompt metadata extractor, CIELAB color extraction,
//! audio waveform analysis, native rich URL resolvers, LRU cache, and sample seeder.

pub use charkle_media::{
    artwork, audio, color, dedup, document, douyin, eaglepack, metadata, pureref, resolvers,
    video_auth, video_platform, video_tools, visual_fingerprint, xiaohongshu,
};

pub mod pipeline;

pub use charkle_media::{
    analyze_audio, build_http_cookie_header, build_verified_account_status, canonical_dedup_key,
    compute_bounded_upstream_range, crop_png_region_to_jpeg, douyin_classification_tag,
    extract_ffmpeg_zip_to_dir, fetch_or_cache_social_media, fetch_or_cache_xhs_media,
    fetch_video_stream_chunk, find_ffmpeg_binary, find_js_runtime, find_yt_dlp_binary,
    format_netscape_cookies_txt, has_authenticated_cookies, install_video_download_tools_windows,
    normalize_video_stream_content_type, parse_bilibili_quality_options,
    parse_youtube_innertube_quality_options, parse_yt_dlp_json_quality_options,
    probe_video_download_toolchain, resolve_media_extension, select_windows_ffmpeg_asset,
    select_windows_yt_dlp_asset, social_proxy_cache_key, sweep_stale_ephemeral_cookie_files,
    validate_social_proxy_url, validate_xhs_proxy_url, verify_bilibili_session_account,
    verify_bilibili_session_account_detailed, AudioAnalysis, BilibiliSessionVerifyOutcome,
    CachedDedupFingerprintEntry, ClassicalImageFingerprint, ColorExtractor,
    DeduplicationCleanupResult, DeduplicationResolutionPlan, DeduplicationScanReport,
    DeduplicationScanScope, DeduplicationSensitivity, DouyinPostReference, DouyinPostResolver,
    DouyinURLParser, DuplicateAssetCandidate, DuplicateDisposalMode, DuplicateGroup,
    DuplicateMatchKind, EaglePackImporter, EphemeralCookieFile, ExtractedImageMetadata,
    GitHubRepoReference, GitHubRepoResolver, GitHubRepoURLParser, ImageMetadataExtractor,
    IndexedMediaAsset, LocalVisualDescriptor, MaterialPackageImportResult, MediaArtwork,
    ParsedEagleAsset, ParsedEagleFolder, ParsedEaglePackage, ParsedWebHtml, PureRefAssetInput,
    PureRefCodec, PureRefColor, PureRefExportReport, PureRefImageBlob, PureRefImageFormat,
    PureRefImagePlacement, PureRefImportResult, PureRefScene, PureRefTextNote, ResolvedSocialPost,
    ResolvedWebBookmark, SmartDeduplicator, SocialPostReference, SocialPostResolver,
    SocialPostURLParser, StagingDirGuard, StoredVideoPlatformSession, VideoAuthPlatform,
    VideoAuthVaultStore, VideoCookieEntry, VideoDirectStream, VideoDownloadPreference,
    VideoDownloadProbeResult, VideoDownloadToolchainStatus, VideoEmbedPlayer,
    VideoPlatformAccountStatus, VideoPlatformReference, VideoPlatformResolver,
    VideoPlatformURLParser, VideoQualityOption, VideoStreamPlaybackPlan, VideoStreamProxyError,
    VideoStreamProxyResponse, VideoToolInstallProgress, VideoToolsInstallResult,
    WebBookmarkResolver, WebURLParser, XPostReference, XPostURLParser, XhsProxyError,
    XhsProxyResponse, XiaohongshuNoteReference, XiaohongshuPostResolver, XiaohongshuURLParser,
    DOUYIN_PHOTO_NOTE_TAG, DOUYIN_REFERER, DOUYIN_VIDEO_TAG, STREAM_ANDROID_YOUTUBE_UA,
    STREAM_BROWSER_UA, STREAM_IOS_YOUTUBE_UA, WAVEFORM_BARS, XIAOHONGSHU_REFERER,
};
pub use pipeline::{
    FileDigests, MediaImportResult, MediaPipeline, OriginalEntry, SampleLibrarySeeder,
    MAX_CACHE_BUDGET_BYTES, MIN_CACHE_BUDGET_BYTES,
};
