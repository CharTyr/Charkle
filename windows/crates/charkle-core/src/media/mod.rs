//! 8-kind media pipeline, EXIF/AI prompt metadata extractor, CIELAB color extraction,
//! audio waveform analysis, native rich URL resolvers, LRU cache, and sample seeder.

pub use charkle_media::{
    artwork, audio, color, dedup, document, document_diff, document_merge, document_parser, douyin,
    eaglepack, metadata, pureref, resolvers, version_stack, video_auth, video_metadata,
    video_platform, video_tools, visual_fingerprint, xiaohongshu,
};

pub mod original_export;
pub mod pipeline;

pub use original_export::{
    OriginalCacheLease, OriginalCacheLeases, OriginalExport, OriginalExportCancelToken,
    OriginalExportResolution, DEFAULT_ORIGINAL_EXPORT_PARALLELISM,
};

pub use charkle_media::{
    analyze_audio, are_media_kinds_stack_compatible, build_http_cookie_header,
    build_verified_account_status, canonical_dedup_key, compare_documents,
    compute_bounded_upstream_range, count_document_words, crop_png_region_to_jpeg,
    decode_multi_encoding_text, douyin_classification_tag, extract_ffmpeg_zip_to_dir,
    extract_ole_utf16_fallback, fetch_or_cache_social_media, fetch_or_cache_xhs_media,
    fetch_video_stream_chunk, find_ffmpeg_binary, find_ffprobe_binary, find_js_runtime,
    find_yt_dlp_binary, format_netscape_cookies_txt, has_authenticated_cookies,
    install_video_download_tools_windows, normalize_video_stream_content_type,
    parse_bilibili_dash_playback, parse_bilibili_quality_options, parse_document_file, parse_docx,
    parse_youtube_innertube_dash_manifest, parse_youtube_innertube_quality_options,
    parse_yt_dlp_json_quality_options, parse_yt_dlp_playback_streams,
    probe_video_download_toolchain, resolve_media_extension, rewrite_hls_playlist_for_proxy,
    select_windows_ffmpeg_asset, select_windows_yt_dlp_asset, social_proxy_cache_key,
    split_plain_paragraphs, sweep_stale_ephemeral_cookie_files, synthesize_merged_document_file,
    tokenize_inline_atoms, validate_social_proxy_url, validate_xhs_proxy_url,
    verify_bilibili_session_account, verify_bilibili_session_account_detailed, AudioAnalysis,
    BilibiliSessionVerifyOutcome, CachedDedupFingerprintEntry, ClassicalImageFingerprint,
    ColorExtractor, DeduplicationCleanupResult, DeduplicationResolutionPlan,
    DeduplicationScanReport, DeduplicationScanScope, DeduplicationSensitivity, DocumentSimHash,
    DouyinPostReference, DouyinPostResolver, DouyinURLParser, DuplicateAssetCandidate,
    DuplicateDisposalMode, DuplicateGroup, DuplicateMatchKind, EaglePackImporter,
    EphemeralCookieFile, ExtractedImageMetadata, GitHubRepoReference, GitHubRepoResolver,
    GitHubRepoURLParser, ImageMetadataExtractor, IndexedMediaAsset, LocalVisualDescriptor,
    MaterialPackageImportResult, MediaArtwork, NormalizedVersionStem, ParsedDocumentBundle,
    ParsedEagleAsset, ParsedEagleFolder, ParsedEaglePackage, ParsedWebHtml, PureRefAssetInput,
    PureRefCodec, PureRefColor, PureRefExportReport, PureRefImageBlob, PureRefImageFormat,
    PureRefImagePlacement, PureRefImportResult, PureRefScene, PureRefTextNote, ResolvedSocialPost,
    ResolvedWebBookmark, SmartDeduplicator, SocialPostReference, SocialPostResolver,
    SocialPostURLParser, StagingDirGuard, StoredVideoPlatformSession, VersionStemNormalizer,
    VideoAuthPlatform, VideoAuthVaultStore, VideoCookieEntry, VideoDashAudioTrack,
    VideoDashManifest, VideoDashVideoTrack, VideoDirectStream, VideoDownloadPreference,
    VideoDownloadProbeResult, VideoDownloadToolchainStatus, VideoEmbedPlayer,
    VideoLockedQualityOption, VideoMetadataExtractor, VideoPlatformAccountStatus,
    VideoPlatformReference, VideoPlatformResolver, VideoPlatformURLParser, VideoQualityOption,
    VideoStreamPlaybackPlan, VideoStreamProxyError, VideoStreamProxyResponse,
    VideoToolInstallProgress, VideoToolsInstallResult, WebBookmarkResolver, WebURLParser,
    XPostReference, XPostURLParser, XhsProxyError, XhsProxyResponse, XiaohongshuNoteReference,
    XiaohongshuPostResolver, XiaohongshuURLParser, DOUYIN_PHOTO_NOTE_TAG, DOUYIN_REFERER,
    DOUYIN_VIDEO_TAG, STREAM_ANDROID_YOUTUBE_UA, STREAM_BROWSER_UA, STREAM_IOS_YOUTUBE_UA,
    WAVEFORM_BARS, XIAOHONGSHU_REFERER,
};
pub use pipeline::{
    FileDigests, LinkedOriginalResolver, MediaImportResult, MediaPipeline, OriginalEntry,
    MAX_CACHE_BUDGET_BYTES, MIN_CACHE_BUDGET_BYTES,
};
