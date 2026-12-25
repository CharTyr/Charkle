//! Pure OS-agnostic media codecs, artwork renderers, EXIF/AI metadata extractors,
//! CIELAB color analysis, audio waveform extraction, rich URL/social/video resolvers,
//! smart deduplication, and material package codecs for `charkle-core`.

pub(crate) use charkle_types::{error, models, net_safety, release_helpers, traits, wire};

pub mod artwork;
pub mod audio;
pub mod color;
pub mod dedup;
pub mod document;
pub mod document_diff;
pub mod document_merge;
pub mod document_parser;
pub mod douyin;
pub mod eaglepack;
pub mod metadata;
pub mod pureref;
pub mod resolvers;
pub mod version_stack;
pub mod video_auth;
pub mod video_metadata;
pub mod video_platform;
pub mod video_tools;
pub mod visual_fingerprint;
pub mod xiaohongshu;

pub use artwork::MediaArtwork;
pub use audio::{analyze_audio, AudioAnalysis, WAVEFORM_BARS};
pub use color::ColorExtractor;
pub use dedup::{
    CachedDedupFingerprintEntry, ClassicalImageFingerprint, DeduplicationCleanupResult,
    DeduplicationResolutionPlan, DeduplicationScanReport, DeduplicationScanScope,
    DeduplicationSensitivity, DuplicateAssetCandidate, DuplicateDisposalMode, DuplicateGroup,
    DuplicateMatchKind, IndexedMediaAsset, SmartDeduplicator,
};
pub use document_diff::{compare_documents, tokenize_inline_atoms};
pub use document_merge::synthesize_merged_document_file;
pub use document_parser::{
    count_document_words, decode_multi_encoding_text, extract_ole_utf16_fallback,
    parse_document_file, parse_docx, split_plain_paragraphs, ParsedDocumentBundle,
};
pub use douyin::{
    douyin_classification_tag, DouyinPostReference, DouyinPostResolver, DouyinURLParser,
    DOUYIN_PHOTO_NOTE_TAG, DOUYIN_REFERER, DOUYIN_VIDEO_TAG,
};
pub use eaglepack::{
    EaglePackImporter, MaterialPackageImportResult, ParsedEagleAsset, ParsedEagleFolder,
    ParsedEaglePackage, StagingDirGuard,
};
pub use metadata::{ExtractedImageMetadata, ImageMetadataExtractor};
pub use pureref::{
    PureRefAssetInput, PureRefCodec, PureRefColor, PureRefExportReport, PureRefImageBlob,
    PureRefImageFormat, PureRefImagePlacement, PureRefImportResult, PureRefScene, PureRefTextNote,
};
pub use resolvers::{
    canonical_dedup_key, fetch_or_cache_social_media, resolve_media_extension,
    social_proxy_cache_key, validate_social_proxy_url, GitHubRepoReference, GitHubRepoResolver,
    GitHubRepoURLParser, ParsedWebHtml, ResolvedSocialPost, ResolvedWebBookmark,
    SocialPostReference, SocialPostResolver, SocialPostURLParser, WebBookmarkResolver,
    WebURLParser, XPostReference, XPostURLParser,
};
pub use resvg::tiny_skia;
pub use version_stack::{
    are_media_kinds_stack_compatible, DocumentSimHash, NormalizedVersionStem, VersionStemNormalizer,
};
pub use video_auth::{
    build_http_cookie_header, build_verified_account_status, format_netscape_cookies_txt,
    has_authenticated_cookies, sweep_stale_ephemeral_cookie_files, verify_bilibili_session_account,
    verify_bilibili_session_account_detailed, BilibiliSessionVerifyOutcome, EphemeralCookieFile,
    StoredVideoPlatformSession, VideoAuthPlatform, VideoAuthVaultStore, VideoCookieEntry,
    VideoPlatformAccountStatus,
};
pub use video_metadata::VideoMetadataExtractor;
pub use video_platform::{
    compute_bounded_upstream_range, crop_png_region_to_jpeg, fetch_video_stream_chunk,
    normalize_video_stream_content_type, parse_bilibili_dash_playback,
    parse_bilibili_quality_options, parse_youtube_innertube_dash_manifest,
    parse_youtube_innertube_quality_options, parse_yt_dlp_json_quality_options,
    parse_yt_dlp_playback_streams, rewrite_hls_playlist_for_proxy, VideoDashAudioTrack,
    VideoDashManifest, VideoDashVideoTrack, VideoDirectStream, VideoDownloadPreference,
    VideoDownloadProbeResult, VideoEmbedPlayer, VideoLockedQualityOption, VideoPlatformReference,
    VideoPlatformResolver, VideoPlatformURLParser, VideoQualityOption, VideoStreamPlaybackPlan,
    VideoStreamProxyError, VideoStreamProxyResponse, STREAM_ANDROID_YOUTUBE_UA, STREAM_BROWSER_UA,
    STREAM_IOS_YOUTUBE_UA,
};
pub use video_tools::{
    extract_ffmpeg_zip_to_dir, find_ffmpeg_binary, find_ffprobe_binary, find_js_runtime,
    find_yt_dlp_binary, install_video_download_tools_windows, probe_video_download_toolchain,
    select_windows_ffmpeg_asset, select_windows_yt_dlp_asset, VideoDownloadToolchainStatus,
    VideoToolInstallProgress, VideoToolsInstallResult,
};
pub use visual_fingerprint::LocalVisualDescriptor;
pub use xiaohongshu::{
    fetch_or_cache_xhs_media, validate_xhs_proxy_url, XhsProxyError, XhsProxyResponse,
    XiaohongshuNoteReference, XiaohongshuPostResolver, XiaohongshuURLParser, XIAOHONGSHU_REFERER,
};
