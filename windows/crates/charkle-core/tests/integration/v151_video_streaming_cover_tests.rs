use std::collections::BTreeMap;

use charkle_core::db::LibraryDatabase;
use charkle_core::engine::LiveCharkleEngine;
use charkle_core::media::{MediaArtwork, VideoPlatformResolver, VideoStreamPlaybackPlan};
use charkle_core::models::core::{
    AssetRecord, FilterCriteria, MediaKind, SocialMediaAttachment, SocialMediaAttachmentKind,
    SocialPlatform, SocialPostMetadata, WebPageRichMetadata,
};
use charkle_core::models::media::{CaptureInput, ThumbnailTier};
use charkle_core::wire::swift_codec::format_swift_uuid;
use image::{DynamicImage, Rgba, RgbaImage};
use tempfile::tempdir;
use url::Url;

fn solid_jpeg_bytes(width: u32, height: u32, rgb: [u8; 3]) -> Vec<u8> {
    let img = DynamicImage::ImageRgba8(RgbaImage::from_pixel(
        width,
        height,
        Rgba([rgb[0], rgb[1], rgb[2], 255]),
    ));
    MediaArtwork::encode_jpeg(&img, 90).expect("encode jpeg")
}

#[test]
fn video_bookmark_embed_players_and_html_contracts() {
    // 1. YouTube embed player includes valid origin + strict-origin-when-cross-origin Referer (avoids Error 153)
    let yt_url = Url::parse("https://www.youtube.com/watch?v=dQw4w9WgXcQ").unwrap();
    let yt_embed =
        VideoPlatformResolver::embed_player(&yt_url, None, None).expect("YouTube embed player");
    assert!(yt_embed.url.contains("youtube.com/embed/dQw4w9WgXcQ"));
    assert!(yt_embed.url.contains("autoplay=0"));
    assert!(!yt_embed.url.contains("autoplay=1"));
    assert!(yt_embed.url.contains("origin=https://charkle.app"));
    assert!(yt_embed
        .embed_html
        .contains("strict-origin-when-cross-origin"));
    assert!(yt_embed.embed_html.contains("<iframe"));
    assert!(!yt_embed.embed_html.contains("autoplay;"));
    let (rendered_html, base_url) =
        VideoPlatformResolver::embed_html(&yt_embed.url, &yt_embed.referer);
    assert!(base_url.starts_with("https://"));
    assert!(rendered_html.contains("strict-origin-when-cross-origin"));
    assert!(rendered_html.contains("<iframe"));
    assert!(!rendered_html.contains("autoplay;"));

    // 2. Bilibili embed player preserves bvid, cid, and page with bilibili.com Referer (default paused)
    let bili_url = Url::parse("https://www.bilibili.com/video/BV1xx411c7mD?p=2").unwrap();
    let bili_embed = VideoPlatformResolver::embed_player(&bili_url, None, Some(987_654))
        .expect("Bilibili embed player");
    assert!(bili_embed.url.contains("player.bilibili.com/player.html"));
    assert!(bili_embed.url.contains("bvid=BV1xx411c7mD"));
    assert!(bili_embed.url.contains("cid=987654"));
    assert!(bili_embed.url.contains("page=2"));
    assert!(bili_embed.url.contains("autoplay=0"));
    assert!(!bili_embed.url.contains("autoplay=1"));
    assert!(bili_embed.referer.contains("bilibili.com"));

    // 3. Generic video platforms (Vimeo, Dailymotion) and direct stream URL classifier
    let vimeo_url = Url::parse("https://vimeo.com/123456789").unwrap();
    let vimeo_embed =
        VideoPlatformResolver::embed_player(&vimeo_url, None, None).expect("Vimeo embed player");
    assert!(vimeo_embed.url.contains("player.vimeo.com/video/123456789"));
    assert!(vimeo_embed.url.contains("autoplay=0"));
    assert!(!vimeo_embed.url.contains("autoplay=1"));

    let dm_url = Url::parse("https://www.dailymotion.com/video/x8abcde").unwrap();
    let dm_embed =
        VideoPlatformResolver::embed_player(&dm_url, None, None).expect("Dailymotion embed player");
    assert!(dm_embed
        .url
        .contains("geo.dailymotion.com/player.html?video=x8abcde"));

    assert!(VideoPlatformResolver::looks_like_direct_video_stream_url(
        &Url::parse("https://cdn.example.com/reel.mp4").unwrap()
    ));
    assert!(VideoPlatformResolver::looks_like_direct_video_stream_url(
        &Url::parse("https://cdn.example.com/master.m3u8?token=1").unwrap()
    ));
    assert!(!VideoPlatformResolver::looks_like_direct_video_stream_url(
        &yt_url
    ));

    // SSRF guard rejects loopback / private IP embed targets
    let local_url = Url::parse("http://127.0.0.1:41937/embed/evil").unwrap();
    assert!(VideoPlatformResolver::embed_player(&local_url, None, None).is_none());

    // Timestamp formatting parity
    assert_eq!(VideoPlatformResolver::format_video_timestamp(84.0), "01:24");
    assert_eq!(
        VideoPlatformResolver::format_video_timestamp(3725.0),
        "1:02:05"
    );
    assert_eq!(VideoPlatformResolver::format_video_timestamp(-5.0), "00:00");
}

#[tokio::test]
async fn web_page_playback_plan_discovers_direct_streams_and_embed_fallback() {
    let canonical = Url::parse("https://vimeo.com/987654321").unwrap();
    let web = WebPageRichMetadata {
        site_name: Some("Vimeo".to_string()),
        author_name: Some("Motion Lab".to_string()),
        published_at_text: None,
        summary: Some("Demo reel".to_string()),
        attachments: vec![
            SocialMediaAttachment::new(
                SocialMediaAttachmentKind::Video,
                "https://cdn.example.com/demo/reel.mp4?token=abc",
                Some("https://cdn.example.com/demo/poster.jpg".to_string()),
            ),
            // Unsafe localhost stream must be filtered out
            SocialMediaAttachment::new(
                SocialMediaAttachmentKind::Video,
                "http://127.0.0.1:9000/internal.mp4",
                None,
            ),
        ],
        has_video: true,
        duration_seconds: Some(95.0),
        canonical_url: Some(canonical.to_string()),
    };

    let plan: VideoStreamPlaybackPlan =
        VideoPlatformResolver::resolve_web_page_playback_plan(&web, Some(&canonical)).await;
    assert!(plan.has_playable_source());
    assert_eq!(plan.direct_streams.len(), 1);
    assert_eq!(
        plan.direct_streams[0].url,
        "https://cdn.example.com/demo/reel.mp4?token=abc"
    );
    assert!(!plan.direct_streams[0].is_hls);
    assert_eq!(
        plan.direct_streams[0]
            .http_headers
            .get("Referer")
            .map(String::as_str),
        Some("https://vimeo.com/987654321")
    );
    assert!(plan
        .embed_player
        .as_ref()
        .is_some_and(|e| e.url.contains("player.vimeo.com/video/987654321")));
}

#[tokio::test]
async fn update_asset_cover_image_regenerates_thumbnails_colors_dimensions_and_sync_projection() {
    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path()).unwrap();
    let db = LibraryDatabase::open(&tmp.path().join("Library.sqlite3")).unwrap();

    // 1. Seed a blue swatch asset (simulating a bookmark/cover update)
    let imported = engine
        .ingest(
            vec![CaptureInput::ColorSwatch {
                hex: "#1A4FD6".to_string(),
                title: Some("ClipCoverSeed".to_string()),
            }],
            None,
            None,
        )
        .await
        .unwrap();
    let asset = imported.into_iter().next().unwrap();

    // Clear thumbnail projection so we can assert update_asset_cover_image re-marks it
    let id_key = format_swift_uuid(&asset.id);
    db.set_state::<BTreeMap<String, String>>("projection.thumbnails", None)
        .unwrap();

    // Replace cover with a crisp 1280x720 solid crimson frame
    let crimson_jpeg = solid_jpeg_bytes(1280, 720, [230, 42, 42]);
    let updated = engine
        .update_asset_cover_image(asset.id, &crimson_jpeg)
        .unwrap();

    assert_eq!(updated.id, asset.id);
    assert_eq!(updated.pixel_width, 1280);
    assert_eq!(updated.pixel_height, 720);
    let top_hex = updated
        .dominant_colors
        .first()
        .map(|c| c.hex.to_ascii_uppercase())
        .unwrap_or_default();
    assert!(
        top_hex.starts_with("#E") || top_hex.starts_with("#D") || top_hex.starts_with("#F"),
        "expected crimson dominant color, got {top_hex}"
    );
    assert!(engine
        .cached_thumbnail_path(asset.id, ThumbnailTier::Grid520)
        .is_some());
    assert!(engine
        .cached_thumbnail_path(asset.id, ThumbnailTier::Preview1400)
        .is_some());

    // Thumbnail sync projection must be marked for cross-platform `/.charkle/` propagation
    let dirty_thumbs: BTreeMap<String, String> = db
        .state("projection.thumbnails")
        .unwrap()
        .unwrap_or_default();
    assert!(
        dirty_thumbs.contains_key(&id_key),
        "expected thumbnails projection dirty for {id_key}"
    );

    // 2. Local `.video` asset preserves its original native dimensions (e.g. 1920x1080) even when
    //    updated from a smaller 640x360 captured frame
    let video_path = tmp.path().join("demo.mp4");
    std::fs::write(&video_path, b"not-a-real-mp4-header-placeholder").unwrap();
    let vid_imported = engine
        .ingest(vec![CaptureInput::FilePath(video_path)], None, None)
        .await
        .unwrap();
    let mut vid = vid_imported.into_iter().next().unwrap();
    assert_eq!(vid.media_kind, MediaKind::Video);
    vid.pixel_width = 1920;
    vid.pixel_height = 1080;
    db.put_asset(&vid).unwrap();

    let small_emerald = solid_jpeg_bytes(640, 360, [24, 185, 96]);
    let vid_updated = engine
        .update_asset_cover_image(vid.id, &small_emerald)
        .unwrap();
    assert_eq!(vid_updated.pixel_width, 1920);
    assert_eq!(vid_updated.pixel_height, 1080);
    let vid_top_hex = vid_updated
        .dominant_colors
        .first()
        .map(|c| c.hex.to_ascii_uppercase())
        .unwrap_or_default();
    assert!(
        vid_top_hex.starts_with("#1") || vid_top_hex.starts_with("#2"),
        "expected emerald dominant color, got {vid_top_hex}"
    );

    // 3. Reject empty or corrupt payloads gracefully
    assert!(engine.update_asset_cover_image(asset.id, &[]).is_err());
    assert!(engine
        .update_asset_cover_image(asset.id, b"not-an-image")
        .is_err());
}

#[tokio::test]
async fn attach_video_file_to_bookmark_combines_video_with_source_website_in_place() {
    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path()).unwrap();
    let db = LibraryDatabase::open(&tmp.path().join("Library.sqlite3")).unwrap();
    let folder = engine.create_folder("灵感视频", None).unwrap();

    let post_meta = SocialPostMetadata {
        platform: SocialPlatform::Bilibili,
        author_name: "光影实验室".to_string(),
        author_handle: "UP 10086".to_string(),
        author_avatar_url: None,
        published_at_text: Some("2026-11-20".to_string()),
        body_text: "完整布光拆解演示。".to_string(),
        quoted_author: None,
        quoted_text: None,
        article_title: Some("室内电影布光 3 步法".to_string()),
        media_urls: vec![],
        media_thumbnail_urls: vec![],
        attachments: vec![SocialMediaAttachment::new(
            SocialMediaAttachmentKind::Video,
            "https://www.bilibili.com/video/BV1GJ411x7h7",
            None,
        )],
        has_video: true,
        video_url: Some("https://www.bilibili.com/video/BV1GJ411x7h7".to_string()),
        reply_count: None,
        repost_count: None,
        like_count: Some(2048),
        view_count: Some(98000),
        original_url: "https://www.bilibili.com/video/BV1GJ411x7h7".to_string(),
        media_fetch_failed: true,
        video_duration_seconds: Some(754.0),
        video_summary: Some("通过主光、轮廓光与环境光比例塑造电影感。".to_string()),
        video_outline: vec!["00:00 开场".to_string(), "02:15 主光定位".to_string()],
        video_id: Some("BV1GJ411x7h7".to_string()),
        video_cid: Some(123456),
    };

    let cover_png = {
        let img =
            DynamicImage::ImageRgba8(RgbaImage::from_pixel(320, 180, Rgba([40, 80, 140, 255])));
        MediaArtwork::encode_png(&img).unwrap()
    };

    let imported = engine
        .ingest(
            vec![CaptureInput::SocialBookmark {
                metadata: Box::new(post_meta),
                cover_image_data: Some(cover_png),
                tags: vec!["布光".to_string()],
            }],
            Some(folder.id),
            None,
        )
        .await
        .unwrap();
    let mut bookmark = imported.into_iter().next().unwrap();
    assert_eq!(bookmark.media_kind, MediaKind::WebBookmark);
    assert!(bookmark.file_name.ends_with(".md"));
    assert!(!bookmark.has_local_video_original());

    // Simulate user edits & prior cloud sync of the lightweight `.md` stub
    bookmark.notes = "用户自定义学习笔记".to_string();
    bookmark.rating = 5;
    bookmark.drive_file_id = Some("drive-md-stub-123".to_string());
    let bookmark = db.save_asset_locally(&bookmark, true).unwrap();
    let old_stub_path = engine
        .cached_original_path(&bookmark)
        .expect("old .md stub should exist");
    assert!(old_stub_path.is_file());
    assert_eq!(
        old_stub_path.extension().and_then(|e| e.to_str()),
        Some("md")
    );

    // Download/stage a video file and bind it directly to the bookmark asset
    let staged_mp4 = tmp.path().join("downloaded-bili.mp4");
    let fake_mp4_bytes = b"\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom-demo-video-payload";
    std::fs::write(&staged_mp4, fake_mp4_bytes).unwrap();

    let combined = engine
        .attach_video_file_to_bookmark(bookmark.id, &staged_mp4, None)
        .await
        .unwrap();

    // Must update the EXACT same asset in-place (no re-imported duplicate!)
    assert_eq!(combined.id, bookmark.id);
    let all_assets = engine.fetch_assets(&FilterCriteria::default()).unwrap();
    assert_eq!(
        all_assets.len(),
        1,
        "video download must NOT create a separate re-imported asset"
    );

    // Website/bookmark metadata, user notes, rating, tags, folder & cover stay intact
    assert_eq!(combined.media_kind, MediaKind::WebBookmark);
    assert_eq!(combined.folder_id, Some(folder.id));
    assert_eq!(combined.notes, "用户自定义学习笔记");
    assert_eq!(combined.rating, 5);
    assert!(combined.tags.iter().any(|t| t == "布光"));
    assert_eq!(
        combined.source_url.as_deref(),
        Some("https://www.bilibili.com/video/BV1GJ411x7h7")
    );
    let combined_post = combined
        .rich_metadata
        .as_ref()
        .and_then(|r| r.social_post.as_ref())
        .expect("social_post metadata preserved");
    assert_eq!(combined_post.author_name, "光影实验室");
    assert_eq!(
        combined_post.video_summary.as_deref(),
        Some("通过主光、轮廓光与环境光比例塑造电影感。")
    );
    assert!(!combined_post.media_fetch_failed);
    assert!(engine
        .cached_thumbnail_path(combined.id, ThumbnailTier::Grid520)
        .is_some());

    // Local original is now the downloaded `.mp4` and the old `.md` stub was cleaned up
    assert!(combined.file_name.ends_with(".mp4"));
    assert_eq!(combined.mime_type, "video/mp4");
    assert_eq!(combined.file_size_bytes, fake_mp4_bytes.len() as i64);
    assert!(combined.has_local_video_original());
    assert_eq!(
        combined.drive_file_id.as_deref(),
        Some("drive-md-stub-123"),
        "existing remote drive_file_id must stay intact so DriveSyncEngine replaces the remote stub in-place without leaving an orphan"
    );
    assert!(
        !old_stub_path.exists(),
        "superseded .md stub file should be removed from Originals/"
    );
    let new_orig = engine
        .cached_original_path(&combined)
        .expect("bound .mp4 original should exist");
    assert_eq!(new_orig.extension().and_then(|e| e.to_str()), Some("mp4"));
    assert_eq!(std::fs::read(&new_orig).unwrap(), fake_mp4_bytes);

    // Batch extraction on an already-bound single-video bookmark skips cleanly (idempotent)
    let report = engine
        .batch_extract_link_media(&[combined.id])
        .await
        .unwrap();
    assert_eq!(report.source_asset_count, 0);
    assert_eq!(report.skipped_count, 1);
    assert!(report.extracted_assets.is_empty());
    assert_eq!(
        engine
            .fetch_assets(&FilterCriteria::default())
            .unwrap()
            .len(),
        1
    );
}

#[tokio::test]
async fn attach_video_file_to_plain_webpage_bookmark_upgrades_in_place() {
    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path()).unwrap();
    let db = LibraryDatabase::open(&tmp.path().join("Library.sqlite3")).unwrap();

    // Seed a plain WebBookmark directly (no network required)
    let mut web_asset = AssetRecord::new("Motion Reel 2026", "Motion Reel 2026.url");
    web_asset.media_kind = MediaKind::WebBookmark;
    web_asset.mime_type = "text/uri-list".to_string();
    web_asset.source_url = Some("https://vimeo.com/987654321".to_string());
    web_asset.source_domain = Some("vimeo.com".to_string());
    web_asset.notes = "灯光参考网页".to_string();
    web_asset.is_local_original_cached = true;
    let web_asset = db.save_asset_locally(&web_asset, true).unwrap();

    let staged_webm = tmp.path().join("motion-reel.webm");
    let webm_bytes = b"\x1a\x45\xdf\xa3demo-webm-video-stream-bytes";
    std::fs::write(&staged_webm, webm_bytes).unwrap();

    let updated = engine
        .attach_video_file_to_bookmark(web_asset.id, &staged_webm, None)
        .await
        .unwrap();

    assert_eq!(updated.id, web_asset.id);
    assert_eq!(updated.media_kind, MediaKind::WebBookmark);
    assert!(updated.file_name.ends_with(".webm"));
    assert_eq!(updated.mime_type, "video/webm");
    assert!(updated.has_local_video_original());
    assert_eq!(
        updated.source_url.as_deref(),
        Some("https://vimeo.com/987654321")
    );
    assert_eq!(updated.notes, "灯光参考网页");
    let wp = updated
        .rich_metadata
        .as_ref()
        .and_then(|r| r.web_page.as_ref())
        .expect("synthesized web_page metadata for plain bookmark");
    assert!(wp.has_video);
    assert_eq!(
        wp.canonical_url.as_deref(),
        Some("https://vimeo.com/987654321")
    );
    assert_eq!(
        engine
            .fetch_assets(&FilterCriteria::default())
            .unwrap()
            .len(),
        1
    );
}

#[tokio::test]
async fn release_bookmark_local_video_reclaims_space_and_preserves_metadata_cover_and_clips() {
    use charkle_core::models::core::VideoClipAnnotationInput;

    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path()).unwrap();
    let db = LibraryDatabase::open(&tmp.path().join("Library.sqlite3")).unwrap();

    let post_meta = SocialPostMetadata {
        platform: SocialPlatform::Bilibili,
        author_name: "动效研究所".to_string(),
        author_handle: "UP 25740295".to_string(),
        author_avatar_url: None,
        published_at_text: Some("2026-11-20".to_string()),
        body_text: "测试视频介绍".to_string(),
        quoted_author: None,
        quoted_text: None,
        article_title: Some("片头转场拆解".to_string()),
        media_urls: vec![],
        media_thumbnail_urls: vec![],
        attachments: vec![SocialMediaAttachment::new(
            SocialMediaAttachmentKind::Video,
            "https://www.bilibili.com/video/BV1GJ411x7h7",
            None,
        )],
        has_video: true,
        video_url: Some("https://www.bilibili.com/video/BV1GJ411x7h7".to_string()),
        reply_count: None,
        repost_count: None,
        like_count: None,
        view_count: None,
        original_url: "https://www.bilibili.com/video/BV1GJ411x7h7".to_string(),
        media_fetch_failed: false,
        video_duration_seconds: Some(76.0),
        video_summary: Some("核心镜头运动参考".to_string()),
        video_outline: vec!["00:00 开场".to_string()],
        video_id: Some("BV1GJ411x7h7".to_string()),
        video_cid: Some(987654),
    };

    let cover_png = {
        let img =
            DynamicImage::ImageRgba8(RgbaImage::from_pixel(320, 180, Rgba([42, 96, 224, 255])));
        MediaArtwork::encode_png(&img).unwrap()
    };

    let imported = engine
        .ingest(
            vec![CaptureInput::SocialBookmark {
                metadata: Box::new(post_meta),
                cover_image_data: Some(cover_png),
                tags: vec!["B站".to_string()],
            }],
            None,
            None,
        )
        .await
        .unwrap();
    let mut bookmark = imported.into_iter().next().unwrap();
    bookmark.notes = "保留的个人笔记".to_string();
    bookmark.rating = 4;
    let bookmark = db.save_asset_locally(&bookmark, true).unwrap();

    // Download video as temporary cache (default `pin_offline = Some(false)`)
    let staged_mp4 = tmp.path().join("temp-cache-video.mp4");
    let big_payload = vec![0x42u8; 64 * 1024];
    std::fs::write(&staged_mp4, &big_payload).unwrap();
    let combined = engine
        .attach_video_file_to_bookmark_with_options(bookmark.id, &staged_mp4, None, Some(false))
        .await
        .unwrap();
    assert!(combined.has_local_video_original());
    assert!(!combined.pinned_offline);

    // Annotate a video clip with keyframe thumbnail
    let clip_thumb_jpeg = solid_jpeg_bytes(320, 180, [217, 119, 6]);
    let annotated = engine
        .upsert_video_clip_annotation(
            combined.id,
            VideoClipAnnotationInput {
                id: None,
                start_seconds: 12.0,
                end_seconds: 24.0,
                title: Some("关键转场".to_string()),
                note: "速度曲线先快后慢".to_string(),
                color_hex: Some("#2A60E0".to_string()),
                remove_thumbnail: false,
            },
            Some(&clip_thumb_jpeg),
        )
        .unwrap();
    let clip_id = uuid::Uuid::parse_str(
        &annotated
            .rich_metadata
            .as_ref()
            .unwrap()
            .video_clip_annotations[0]
            .id,
    )
    .unwrap();

    // Cache stats & list report the downloaded video accurately
    let stats_before = engine.cache_stats().unwrap();
    assert_eq!(stats_before.downloaded_video_count, 1);
    assert_eq!(stats_before.reclaimable_video_count, 1);
    assert_eq!(
        stats_before.downloaded_video_bytes,
        big_payload.len() as i64
    );
    let cache_list = engine.list_downloaded_video_cache().unwrap();
    assert_eq!(cache_list.len(), 1);
    assert_eq!(cache_list[0].asset_id, combined.id);
    assert_eq!(cache_list[0].clip_count, 1);
    assert!(!cache_list[0].pinned_offline);

    let old_mp4_path = engine.cached_original_path(&annotated).unwrap();
    assert!(old_mp4_path.is_file());

    // Release the local video cache back to lightweight online bookmark stub
    let (released, freed_bytes) = engine
        .release_bookmark_local_video(combined.id, false)
        .unwrap();
    assert!(freed_bytes > 60 * 1024);
    assert!(
        !old_mp4_path.exists(),
        "old mp4 file must be deleted from disk"
    );
    assert_eq!(released.media_kind, MediaKind::WebBookmark);
    assert!(released.file_name.ends_with(".md"));
    assert_eq!(released.mime_type, "text/markdown");
    assert!(!released.has_local_video_original());
    assert_eq!(released.notes, "保留的个人笔记");
    assert_eq!(released.rating, 4);
    assert!(released.tags.iter().any(|t| t == "B站"));
    assert_eq!(
        released
            .rich_metadata
            .as_ref()
            .unwrap()
            .video_clip_annotations
            .len(),
        1
    );
    assert!(engine
        .cached_thumbnail_path(released.id, ThumbnailTier::Grid520)
        .is_some());
    assert!(engine
        .cached_clip_thumbnail_path(released.id, clip_id)
        .is_some());

    let stats_after = engine.cache_stats().unwrap();
    assert_eq!(stats_after.downloaded_video_count, 0);
    assert_eq!(stats_after.reclaimable_video_count, 0);
    assert!(engine.list_downloaded_video_cache().unwrap().is_empty());
}

#[tokio::test]
async fn release_all_downloaded_video_cache_respects_pinned_and_protects_standalone_videos() {
    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path()).unwrap();
    let db = LibraryDatabase::open(&tmp.path().join("Library.sqlite3")).unwrap();

    // 1. Temporary downloaded web video bookmark
    let mut temp_bm = AssetRecord::new("Temp Bookmark Video", "Temp Bookmark Video.url");
    temp_bm.media_kind = MediaKind::WebBookmark;
    temp_bm.mime_type = "text/uri-list".to_string();
    temp_bm.source_url = Some("https://vimeo.com/111111".to_string());
    let temp_bm = db.save_asset_locally(&temp_bm, true).unwrap();

    // 2. Pinned downloaded web video bookmark
    let mut pinned_bm = AssetRecord::new("Pinned Bookmark Video", "Pinned Bookmark Video.url");
    pinned_bm.media_kind = MediaKind::WebBookmark;
    pinned_bm.mime_type = "text/uri-list".to_string();
    pinned_bm.source_url = Some("https://vimeo.com/222222".to_string());
    let pinned_bm = db.save_asset_locally(&pinned_bm, true).unwrap();

    let mp4_bytes = vec![0x55u8; 32 * 1024];
    let stage1 = tmp.path().join("v1.mp4");
    let stage2 = tmp.path().join("v2.mp4");
    let standalone_src = tmp.path().join("standalone.mp4");
    std::fs::write(&stage1, &mp4_bytes).unwrap();
    std::fs::write(&stage2, &mp4_bytes).unwrap();
    std::fs::write(&standalone_src, &mp4_bytes).unwrap();

    let temp_attached = engine
        .attach_video_file_to_bookmark_with_options(temp_bm.id, &stage1, None, Some(false))
        .await
        .unwrap();
    let pinned_attached = engine
        .attach_video_file_to_bookmark_with_options(pinned_bm.id, &stage2, None, Some(true))
        .await
        .unwrap();
    assert!(!temp_attached.pinned_offline);
    assert!(pinned_attached.pinned_offline);

    // 3. Standalone user-imported local `.video` file (must NEVER be deleted by video cache release)
    let standalone = engine
        .ingest(vec![CaptureInput::FilePath(standalone_src)], None, None)
        .await
        .unwrap()
        .into_iter()
        .next()
        .unwrap();
    assert_eq!(standalone.media_kind, MediaKind::Video);

    // Releasing temporary video cache frees only the unpinned bookmark video
    let report = engine.release_all_downloaded_video_cache(false).unwrap();
    assert_eq!(report.released_asset_ids.len(), 1);
    assert_eq!(report.skipped_pinned_count, 1);
    assert!(report.freed_bytes > 28 * 1024);
    assert_eq!(report.cache_stats.downloaded_video_count, 1);
    assert_eq!(report.cache_stats.reclaimable_video_count, 0);

    // Standalone local video file is completely untouched
    assert!(engine.cached_original_path(&standalone).is_some());

    // Releasing including pinned frees the remaining bookmark video, still preserving standalone
    let report_all = engine.release_all_downloaded_video_cache(true).unwrap();
    assert_eq!(report_all.released_asset_ids.len(), 1);
    assert_eq!(report_all.cache_stats.downloaded_video_count, 0);
    assert!(engine.cached_original_path(&standalone).is_some());

    // Re-attach temp video and verify `evict_cache_now` reclaims it while keeping persisted budget intact
    let stage3 = tmp.path().join("v3.mp4");
    std::fs::write(&stage3, &mp4_bytes).unwrap();
    let _ = engine
        .attach_video_file_to_bookmark_with_options(temp_bm.id, &stage3, None, Some(false))
        .await
        .unwrap();
    let configured_budget = engine.cache_stats().unwrap().budget_bytes;
    let evicted = engine.evict_cache_now().unwrap();
    assert_eq!(evicted.downloaded_video_count, 0);
    assert_eq!(evicted.budget_bytes, configured_budget);
    assert!(engine.cached_original_path(&standalone).is_some());
}

fn mp4_box(fourcc: &[u8; 4], payload: &[u8]) -> Vec<u8> {
    let mut out = Vec::with_capacity(8 + payload.len());
    out.extend_from_slice(&((8 + payload.len()) as u32).to_be_bytes());
    out.extend_from_slice(fourcc);
    out.extend_from_slice(payload);
    out
}

fn mp4_full_box(fourcc: &[u8; 4], version: u8, flags: [u8; 3], payload: &[u8]) -> Vec<u8> {
    let mut body = Vec::with_capacity(4 + payload.len());
    body.push(version);
    body.extend_from_slice(&flags);
    body.extend_from_slice(payload);
    mp4_box(fourcc, &body)
}

fn build_synthetic_mp4_1080p_30fps() -> Vec<u8> {
    let ftyp = mp4_box(b"ftyp", b"isom\x00\x00\x02\x00isomavc1mp41");

    // mvhd: timescale 1000, duration 10_000 (10.0s)
    let mut mvhd_payload = vec![0u8; 96];
    mvhd_payload[8..12].copy_from_slice(&1000u32.to_be_bytes());
    mvhd_payload[12..16].copy_from_slice(&10_000u32.to_be_bytes());
    let mvhd = mp4_full_box(b"mvhd", 0, [0, 0, 0], &mvhd_payload);

    // Video track: 1920x1080 H.264 30fps, 300 samples * 10000 bytes = 2.4 Mbps
    let mut v_tkhd = vec![0u8; 80];
    v_tkhd[8..12].copy_from_slice(&1u32.to_be_bytes());
    v_tkhd[36..40].copy_from_slice(&0x0001_0000u32.to_be_bytes());
    v_tkhd[52..56].copy_from_slice(&0x0001_0000u32.to_be_bytes());
    v_tkhd[68..72].copy_from_slice(&0x4000_0000u32.to_be_bytes());
    v_tkhd[72..76].copy_from_slice(&(1920u32 << 16).to_be_bytes());
    v_tkhd[76..80].copy_from_slice(&(1080u32 << 16).to_be_bytes());
    let tkhd_v = mp4_full_box(b"tkhd", 0, [0, 0, 3], &v_tkhd);

    let mut v_mdhd = vec![0u8; 20];
    v_mdhd[8..12].copy_from_slice(&30_000u32.to_be_bytes());
    v_mdhd[12..16].copy_from_slice(&300_000u32.to_be_bytes());
    let mdhd_v = mp4_full_box(b"mdhd", 0, [0, 0, 0], &v_mdhd);

    let mut v_hdlr = vec![0u8; 21];
    v_hdlr[4..8].copy_from_slice(b"vide");
    let hdlr_v = mp4_full_box(b"hdlr", 0, [0, 0, 0], &v_hdlr);

    let avcc = mp4_box(b"avcC", &[1, 100, 0, 40, 0xFF, 0xE0, 0]);
    let mut avc1_payload = vec![0u8; 78];
    avc1_payload[24..26].copy_from_slice(&1920u16.to_be_bytes());
    avc1_payload[26..28].copy_from_slice(&1080u16.to_be_bytes());
    avc1_payload.extend_from_slice(&avcc);
    let avc1 = mp4_box(b"avc1", &avc1_payload);
    let mut v_stsd = vec![0u8; 4];
    v_stsd[0..4].copy_from_slice(&1u32.to_be_bytes());
    v_stsd.extend_from_slice(&avc1);
    let stsd_v = mp4_full_box(b"stsd", 0, [0, 0, 0], &v_stsd);

    let mut v_stts = Vec::new();
    v_stts.extend_from_slice(&1u32.to_be_bytes());
    v_stts.extend_from_slice(&300u32.to_be_bytes());
    v_stts.extend_from_slice(&1000u32.to_be_bytes());
    let stts_v = mp4_full_box(b"stts", 0, [0, 0, 0], &v_stts);

    let mut v_stsz = Vec::new();
    v_stsz.extend_from_slice(&10_000u32.to_be_bytes());
    v_stsz.extend_from_slice(&300u32.to_be_bytes());
    let stsz_v = mp4_full_box(b"stsz", 0, [0, 0, 0], &v_stsz);

    let stbl_v = mp4_box(b"stbl", &[stsd_v, stts_v, stsz_v].concat());
    let minf_v = mp4_box(b"minf", &stbl_v);
    let mdia_v = mp4_box(b"mdia", &[mdhd_v, hdlr_v, minf_v].concat());
    let trak_v = mp4_box(b"trak", &[tkhd_v, mdia_v].concat());

    // Audio track: AAC 48kHz stereo, 160 kbps
    let mut a_mdhd = vec![0u8; 20];
    a_mdhd[8..12].copy_from_slice(&48_000u32.to_be_bytes());
    a_mdhd[12..16].copy_from_slice(&480_000u32.to_be_bytes());
    let mdhd_a = mp4_full_box(b"mdhd", 0, [0, 0, 0], &a_mdhd);

    let mut a_hdlr = vec![0u8; 21];
    a_hdlr[4..8].copy_from_slice(b"soun");
    let hdlr_a = mp4_full_box(b"hdlr", 0, [0, 0, 0], &a_hdlr);

    let mut mp4a_payload = vec![0u8; 28];
    mp4a_payload[16..18].copy_from_slice(&2u16.to_be_bytes());
    mp4a_payload[24..26].copy_from_slice(&48_000u16.to_be_bytes());
    let mp4a = mp4_box(b"mp4a", &mp4a_payload);
    let mut a_stsd = vec![0u8; 4];
    a_stsd[0..4].copy_from_slice(&1u32.to_be_bytes());
    a_stsd.extend_from_slice(&mp4a);
    let stsd_a = mp4_full_box(b"stsd", 0, [0, 0, 0], &a_stsd);

    let mut a_stsz = Vec::new();
    a_stsz.extend_from_slice(&400u32.to_be_bytes());
    a_stsz.extend_from_slice(&500u32.to_be_bytes());
    let stsz_a = mp4_full_box(b"stsz", 0, [0, 0, 0], &a_stsz);

    let stbl_a = mp4_box(b"stbl", &[stsd_a, stsz_a].concat());
    let minf_a = mp4_box(b"minf", &stbl_a);
    let mdia_a = mp4_box(b"mdia", &[mdhd_a, hdlr_a, minf_a].concat());
    let trak_a = mp4_box(b"trak", &mdia_a);

    let moov = mp4_box(b"moov", &[mvhd, trak_v, trak_a].concat());
    let mdat = mp4_box(b"mdat", &vec![0u8; 512]);
    [ftyp, moov, mdat].concat()
}

#[tokio::test]
async fn video_ingest_attach_hydrate_and_release_manage_technical_video_metadata() {
    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path()).unwrap();
    let db = LibraryDatabase::open(&tmp.path().join("Library.sqlite3")).unwrap();

    let mp4_bytes = build_synthetic_mp4_1080p_30fps();
    let standalone_path = tmp.path().join("demo-1080p.mp4");
    std::fs::write(&standalone_path, &mp4_bytes).unwrap();

    // 1. Standalone local video ingest extracts full video specs and native dimensions
    let imported = engine
        .ingest(vec![CaptureInput::FilePath(standalone_path)], None, None)
        .await
        .unwrap();
    let video = imported.into_iter().next().unwrap();
    assert_eq!(video.media_kind, MediaKind::Video);
    assert_eq!(video.pixel_width, 1920);
    assert_eq!(video.pixel_height, 1080);
    assert!((video.duration_seconds.unwrap() - 10.0).abs() < 0.05);
    let meta = video
        .rich_metadata
        .as_ref()
        .and_then(|r| r.video_metadata.as_ref())
        .expect("standalone video ingest should persist video_metadata");
    assert_eq!(meta.container_format.as_deref(), Some("MP4"));
    assert_eq!(meta.video_codec.as_deref(), Some("H.264"));
    assert_eq!(meta.width, Some(1920));
    assert_eq!(meta.height, Some(1080));
    assert!((meta.frame_rate.unwrap() - 30.0).abs() < 0.05);
    assert_eq!(meta.audio_codec.as_deref(), Some("AAC"));
    assert_eq!(meta.audio_sample_rate, Some(48_000));
    assert_eq!(meta.audio_channels, Some(2));
    assert!(meta.video_bitrate_bps.unwrap() > 2_000_000);

    // 2. Simulate legacy video asset lacking `video_metadata` and lazily hydrate it
    let mut legacy = video.clone();
    legacy.pixel_width = 0;
    legacy.pixel_height = 0;
    legacy.duration_seconds = None;
    if let Some(ref mut rich) = legacy.rich_metadata {
        rich.video_metadata = None;
    }
    db.save_asset_locally(&legacy, false).unwrap();
    let hydrated = engine
        .hydrate_video_metadata(video.id)
        .unwrap()
        .expect("hydrate_video_metadata should restore specs");
    assert_eq!(hydrated.pixel_width, 1920);
    assert_eq!(hydrated.pixel_height, 1080);
    assert_eq!(
        hydrated
            .rich_metadata
            .as_ref()
            .and_then(|r| r.video_metadata.as_ref())
            .and_then(|m| m.video_codec.as_deref()),
        Some("H.264")
    );

    // 3. Attaching local video to a Bilibili bookmark stores video_metadata WITHOUT clobbering
    //    the bookmark's 1280x720 cover aspect ratio, and releasing cache clears local video_metadata
    let cover_png = {
        let img =
            DynamicImage::ImageRgba8(RgbaImage::from_pixel(1280, 720, Rgba([20, 30, 50, 255])));
        MediaArtwork::encode_png(&img).unwrap()
    };
    let post_meta = SocialPostMetadata {
        platform: SocialPlatform::Bilibili,
        author_name: "monet".to_string(),
        author_handle: "UP 370703069".to_string(),
        author_avatar_url: None,
        published_at_text: Some("2026-08-14".to_string()),
        body_text: "MV".to_string(),
        quoted_author: None,
        quoted_text: None,
        article_title: Some("MV Bookmark".to_string()),
        media_urls: vec![],
        media_thumbnail_urls: vec![],
        attachments: vec![SocialMediaAttachment::new(
            SocialMediaAttachmentKind::Video,
            "https://www.bilibili.com/video/BV1GJ411x7h7",
            None,
        )],
        has_video: true,
        video_url: Some("https://www.bilibili.com/video/BV1GJ411x7h7".to_string()),
        reply_count: None,
        repost_count: None,
        like_count: None,
        view_count: None,
        original_url: "https://www.bilibili.com/video/BV1GJ411x7h7".to_string(),
        media_fetch_failed: false,
        video_duration_seconds: Some(236.0),
        video_summary: None,
        video_outline: vec![],
        video_id: Some("BV1GJ411x7h7".to_string()),
        video_cid: Some(998877),
    };
    let bm = engine
        .ingest(
            vec![CaptureInput::SocialBookmark {
                metadata: Box::new(post_meta),
                cover_image_data: Some(cover_png),
                tags: vec![],
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .into_iter()
        .next()
        .unwrap();
    assert_eq!(bm.pixel_width, 1280);
    assert_eq!(bm.pixel_height, 720);

    let staged_bm_mp4 = tmp.path().join("bm-download.mp4");
    std::fs::write(&staged_bm_mp4, &mp4_bytes).unwrap();
    let attached = engine
        .attach_video_file_to_bookmark(bm.id, &staged_bm_mp4, None)
        .await
        .unwrap();
    // Cover dims preserved for Masonry layout
    assert_eq!(attached.pixel_width, 1280);
    assert_eq!(attached.pixel_height, 720);
    // True video specs attached in rich_metadata.video_metadata
    let bm_vmeta = attached
        .rich_metadata
        .as_ref()
        .and_then(|r| r.video_metadata.as_ref())
        .expect("bookmark video_metadata should be extracted on attach");
    assert_eq!(bm_vmeta.width, Some(1920));
    assert_eq!(bm_vmeta.height, Some(1080));
    assert_eq!(bm_vmeta.video_codec.as_deref(), Some("H.264"));
    assert_eq!(bm_vmeta.container_format.as_deref(), Some("MP4"));

    // Releasing downloaded bookmark video back to online stub clears stale local video_metadata
    let release = engine
        .release_bookmark_local_videos(&[attached.id], true)
        .unwrap();
    assert_eq!(release.released_asset_ids.len(), 1);
    let after_release = engine.fetch_asset(attached.id).unwrap().unwrap();
    assert!(after_release
        .rich_metadata
        .as_ref()
        .and_then(|r| r.video_metadata.as_ref())
        .is_none());
}
