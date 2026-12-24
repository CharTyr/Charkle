use std::fs;
use std::io::Cursor;

use charkle_core::engine::LiveCharkleEngine;
use charkle_core::error::CoreError;
use charkle_core::media::{DeduplicationResolutionPlan, DuplicateDisposalMode};
use charkle_core::models::core::{
    AssetRecord, AssetRichMetadata, FilterCriteria, MediaKind, SmartFolderMatchMode,
    SmartFolderRule, SocialPlatform, SocialPostMetadata, VideoClipAnnotationInput,
};
use charkle_core::models::sync::{SyncClocks, SyncStamp};
use charkle_core::wire::swift_codec::SyncFields;
use image::{ImageFormat, Rgb, RgbImage};
use tempfile::tempdir;
use uuid::Uuid;

fn make_test_jpeg(width: u32, height: u32, rgb: [u8; 3]) -> Vec<u8> {
    let img = RgbImage::from_fn(width, height, |_, _| Rgb(rgb));
    let mut buf = Cursor::new(Vec::new());
    img.write_to(&mut buf, ImageFormat::Jpeg).unwrap();
    buf.into_inner()
}

fn make_bilibili_bookmark() -> AssetRecord {
    let mut asset = AssetRecord::new("光线追踪材质分解", "bilibili-study.url");
    asset.media_kind = MediaKind::WebBookmark;
    asset.mime_type = "text/uri-list".to_string();
    asset.source_url = Some("https://www.bilibili.com/video/BV1GJ411x7h7".to_string());
    asset.source_domain = Some("www.bilibili.com".to_string());
    asset.duration_seconds = Some(180.0);
    asset.rich_metadata = Some(AssetRichMetadata {
        social_post: Some(SocialPostMetadata {
            platform: SocialPlatform::Bilibili,
            author_name: "光影研究所".to_string(),
            author_handle: "UP 1024".to_string(),
            author_avatar_url: None,
            published_at_text: None,
            body_text: "材质与灯光工作流解析".to_string(),
            quoted_author: None,
            quoted_text: None,
            article_title: Some("光线追踪材质分解".to_string()),
            media_urls: vec![],
            media_thumbnail_urls: vec![],
            attachments: vec![],
            has_video: true,
            video_url: None,
            reply_count: None,
            repost_count: None,
            like_count: Some(1024),
            view_count: Some(50_000),
            original_url: "https://www.bilibili.com/video/BV1GJ411x7h7".to_string(),
            media_fetch_failed: false,
            video_duration_seconds: Some(180.0),
            video_summary: Some("三点布光与反射粗糙度调节。".to_string()),
            video_outline: vec!["00:00 开场".to_string()],
            video_id: Some("BV1GJ411x7h7".to_string()),
            video_cid: Some(998877),
        }),
        ..AssetRichMetadata::default()
    });
    asset
}

#[tokio::test]
async fn upsert_edit_delete_clip_annotations_with_thumbnails_and_cleanup() {
    let dir = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(dir.path()).unwrap();

    let saved_bookmark = engine
        .database()
        .save_asset_locally(&make_bilibili_bookmark(), false)
        .unwrap();

    // Simulate downloaded local video merged onto the Bilibili bookmark
    let mp4_path = dir.path().join("downloaded-bili.mp4");
    fs::write(
        &mp4_path,
        b"\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom",
    )
    .unwrap();
    let bound = engine
        .attach_video_file_to_bookmark(saved_bookmark.id, &mp4_path, None)
        .await
        .unwrap();
    assert!(bound.has_attached_video_file());

    // Add two clips out of chronological order; second has an oversized 960x540 JPEG to verify <=480 resize
    let jpeg1 = make_test_jpeg(640, 360, [42, 96, 224]);
    let after_first = engine
        .upsert_video_clip_annotation(
            bound.id,
            VideoClipAnnotationInput {
                id: None,
                start_seconds: 42.5,
                end_seconds: 58.0,
                title: Some("  结尾运镜  ".to_string()),
                note: "慢速推镜头配合暖光".to_string(),
                color_hex: Some("#d97706".to_string()),
                remove_thumbnail: false,
            },
            Some(&jpeg1),
        )
        .unwrap();

    let clips_1 = &after_first
        .rich_metadata
        .as_ref()
        .unwrap()
        .video_clip_annotations;
    assert_eq!(clips_1.len(), 1);
    let second_clip_id = clips_1[0].id.clone();
    assert_eq!(clips_1[0].title.as_deref(), Some("结尾运镜"));
    assert_eq!(clips_1[0].color_hex.as_deref(), Some("#D97706"));
    assert!(clips_1[0].has_thumbnail);

    let jpeg2 = make_test_jpeg(960, 540, [22, 163, 74]);
    let after_second = engine
        .upsert_video_clip_annotation(
            bound.id,
            VideoClipAnnotationInput {
                id: None,
                start_seconds: 8.0,
                end_seconds: 19.5,
                title: Some("开场转场".to_string()),
                note: "遮罩衔接非常干净".to_string(),
                color_hex: Some("#2A60E0".to_string()),
                remove_thumbnail: false,
            },
            Some(&jpeg2),
        )
        .unwrap();

    let clips_2 = &after_second
        .rich_metadata
        .as_ref()
        .unwrap()
        .video_clip_annotations;
    assert_eq!(clips_2.len(), 2);
    // Sorted chronologically: 8.0-19.5 first, 42.5-58.0 second
    assert!((clips_2[0].start_seconds - 8.0).abs() < 1e-6);
    assert!((clips_2[1].start_seconds - 42.5).abs() < 1e-6);
    let first_clip_uuid = Uuid::parse_str(&clips_2[0].id).unwrap();
    let second_clip_uuid = Uuid::parse_str(&second_clip_id).unwrap();

    // Verify bounded <= 480px thumbnail written to disk
    let thumb_path = engine
        .cached_clip_thumbnail_path(bound.id, first_clip_uuid)
        .expect("clip thumbnail written on disk");
    let thumb_img = image::open(&thumb_path).unwrap();
    assert!(thumb_img.width().max(thumb_img.height()) <= 480);

    // Update existing clip without re-uploading thumbnail: keeps created_at & has_thumbnail
    let original_created_at = clips_2[0].created_at;
    let updated = engine
        .upsert_video_clip_annotation(
            bound.id,
            VideoClipAnnotationInput {
                id: Some(clips_2[0].id.clone()),
                start_seconds: 9.0,
                end_seconds: 21.0,
                title: Some("开场转场（修订）".to_string()),
                note: "遮罩速度曲线先慢后快".to_string(),
                color_hex: Some("#16A34A".to_string()),
                remove_thumbnail: false,
            },
            None,
        )
        .unwrap();
    let clips_3 = &updated
        .rich_metadata
        .as_ref()
        .unwrap()
        .video_clip_annotations;
    assert_eq!(clips_3.len(), 2);
    assert_eq!(clips_3[0].created_at, original_created_at);
    assert!(clips_3[0].has_thumbnail);
    assert_eq!(clips_3[0].title.as_deref(), Some("开场转场（修订）"));

    // Delete first clip -> removes from metadata and deletes thumbnail file
    let after_del = engine
        .delete_video_clip_annotation(bound.id, first_clip_uuid)
        .unwrap();
    let clips_4 = &after_del
        .rich_metadata
        .as_ref()
        .unwrap()
        .video_clip_annotations;
    assert_eq!(clips_4.len(), 1);
    assert_eq!(clips_4[0].id, second_clip_id);
    assert!(engine
        .cached_clip_thumbnail_path(bound.id, first_clip_uuid)
        .is_none());
    assert!(engine
        .cached_clip_thumbnail_path(bound.id, second_clip_uuid)
        .is_some());

    // Permanently deleting the asset cleans up remaining ClipThumbnails/<ASSET_UUID> directory
    engine
        .update_assets(&charkle_core::models::core::AssetBatchPatch {
            asset_ids: vec![bound.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    engine.permanently_delete_assets(&[bound.id]).unwrap();
    assert!(engine
        .cached_clip_thumbnail_path(bound.id, second_clip_uuid)
        .is_none());
}

#[test]
fn rejects_invalid_video_clip_annotation_inputs() {
    let dir = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(dir.path()).unwrap();
    let asset = engine
        .database()
        .save_asset_locally(&make_bilibili_bookmark(), false)
        .unwrap();

    let err_neg = engine.upsert_video_clip_annotation(
        asset.id,
        VideoClipAnnotationInput {
            id: None,
            start_seconds: -1.0,
            end_seconds: 5.0,
            title: None,
            note: "bad".to_string(),
            color_hex: None,
            remove_thumbnail: false,
        },
        None,
    );
    assert!(matches!(err_neg, Err(CoreError::InvalidPayload(_))));

    let err_order = engine.upsert_video_clip_annotation(
        asset.id,
        VideoClipAnnotationInput {
            id: None,
            start_seconds: 20.0,
            end_seconds: 10.0,
            title: Some("reversed".to_string()),
            note: String::new(),
            color_hex: None,
            remove_thumbnail: false,
        },
        None,
    );
    assert!(matches!(err_order, Err(CoreError::InvalidPayload(_))));

    let err_empty = engine.upsert_video_clip_annotation(
        asset.id,
        VideoClipAnnotationInput {
            id: None,
            start_seconds: 5.0,
            end_seconds: 5.0,
            title: Some("   ".to_string()),
            note: "   ".to_string(),
            color_hex: None,
            remove_thumbnail: false,
        },
        None,
    );
    assert!(matches!(err_empty, Err(CoreError::InvalidPayload(_))));

    // Contract alignment: empty title + empty note MUST be rejected even when end_seconds > start_seconds.
    let err_empty_range = engine.upsert_video_clip_annotation(
        asset.id,
        VideoClipAnnotationInput {
            id: None,
            start_seconds: 5.0,
            end_seconds: 18.0,
            title: Some("   ".to_string()),
            note: "   ".to_string(),
            color_hex: None,
            remove_thumbnail: false,
        },
        None,
    );
    assert!(matches!(err_empty_range, Err(CoreError::InvalidPayload(_))));

    // Reject implausibly large timestamps beyond 7 days.
    let err_huge_ts = engine.upsert_video_clip_annotation(
        asset.id,
        VideoClipAnnotationInput {
            id: None,
            start_seconds: 1.0,
            end_seconds: 700_000.0,
            title: Some("too long".to_string()),
            note: String::new(),
            color_hex: None,
            remove_thumbnail: false,
        },
        None,
    );
    assert!(matches!(err_huge_ts, Err(CoreError::InvalidPayload(_))));

    let err_color = engine.upsert_video_clip_annotation(
        asset.id,
        VideoClipAnnotationInput {
            id: None,
            start_seconds: 1.0,
            end_seconds: 4.0,
            title: None,
            note: "color check".to_string(),
            color_hex: Some("not-a-hex".to_string()),
            remove_thumbnail: false,
        },
        None,
    );
    assert!(matches!(err_color, Err(CoreError::InvalidPayload(_))));

    let err_id = engine.upsert_video_clip_annotation(
        asset.id,
        VideoClipAnnotationInput {
            id: Some("../escape".to_string()),
            start_seconds: 1.0,
            end_seconds: 4.0,
            title: None,
            note: "path traversal guard".to_string(),
            color_hex: None,
            remove_thumbnail: false,
        },
        None,
    );
    assert!(matches!(err_id, Err(CoreError::InvalidPayload(_))));
}

#[tokio::test]
async fn clip_annotations_support_fts5_pinyin_smart_folders_sync_and_dedup_preservation() {
    let dir = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(dir.path()).unwrap();

    // Asset without clips must omit `videoClipAnnotations` from JSON for wire parity
    let plain = engine
        .database()
        .save_asset_locally(&make_bilibili_bookmark(), false)
        .unwrap();
    let plain_json = serde_json::to_string(&plain).unwrap();
    assert!(!plain_json.contains("videoClipAnnotations"));

    let annotated = engine
        .upsert_video_clip_annotation(
            plain.id,
            VideoClipAnnotationInput {
                id: None,
                start_seconds: 12.0,
                end_seconds: 26.0,
                title: Some("运镜转场".to_string()),
                note: "赛博朋克霓虹打光参考".to_string(),
                color_hex: Some("#2A60E0".to_string()),
                remove_thumbnail: false,
            },
            None,
        )
        .unwrap();

    // FTS5 Chinese + Pinyin search matches clip annotation text
    let by_cn = engine
        .fetch_assets(&FilterCriteria {
            search_query: "霓虹打光".to_string(),
            ..FilterCriteria::default()
        })
        .unwrap();
    assert_eq!(by_cn.len(), 1);
    assert_eq!(by_cn[0].id, annotated.id);

    let by_py = engine
        .fetch_assets(&FilterCriteria {
            search_query: "yunjing".to_string(),
            ..FilterCriteria::default()
        })
        .unwrap();
    assert_eq!(by_py.len(), 1);
    assert_eq!(by_py[0].id, annotated.id);

    // Smart Folder description query matches clip note
    let rule = SmartFolderRule {
        match_mode: SmartFolderMatchMode::All,
        tags: vec![],
        description_query: "打光参考".to_string(),
        color_hexes: vec![],
        color_tolerance: 24.0,
        media_kinds: vec![],
        min_rating: 0,
    };
    assert!(rule.matches(&annotated));

    // SyncFields LWW diff/merge preserves clip annotations losslessly
    let delta = SyncFields::diff(
        &annotated,
        Some(&plain),
        &["id", "tags", "updatedAt", "updatedHLC"],
    )
    .unwrap();
    assert!(delta.contains_key("richMetadata"));
    let mut clocks = SyncClocks::default();
    let merged = SyncFields::merge(
        &delta,
        &plain,
        &["id", "tags", "updatedAt", "updatedHLC"],
        &SyncStamp {
            time: 100,
            device: "WIN-TEST".to_string(),
        },
        &mut clocks,
    )
    .unwrap();
    let merged_clips = &merged
        .rich_metadata
        .as_ref()
        .unwrap()
        .video_clip_annotations;
    assert_eq!(merged_clips.len(), 1);
    assert_eq!(merged_clips[0].title.as_deref(), Some("运镜转场"));

    // Attaching a local MP4 onto an already-annotated bookmark preserves clips
    let mp4_path = dir.path().join("late-download.mp4");
    fs::write(
        &mp4_path,
        b"\x00\x00\x00\x18ftypmp42\x00\x00\x00\x00mp42isom",
    )
    .unwrap();
    let bound = engine
        .attach_video_file_to_bookmark(annotated.id, &mp4_path, None)
        .await
        .unwrap();
    assert_eq!(
        bound
            .rich_metadata
            .as_ref()
            .unwrap()
            .video_clip_annotations
            .len(),
        1
    );

    // Dedup merge preserves clip annotations from discarded duplicate onto keeper,
    // distinguishing same-timestamp clips that have different titles with empty notes.
    let keeper = engine
        .database()
        .save_asset_locally(&AssetRecord::new("Master Copy", "master.mp4"), false)
        .unwrap();
    let keeper = engine
        .upsert_video_clip_annotation(
            keeper.id,
            VideoClipAnnotationInput {
                id: None,
                start_seconds: 12.0,
                end_seconds: 26.0,
                title: Some("镜头 A".to_string()),
                note: String::new(),
                color_hex: None,
                remove_thumbnail: false,
            },
            None,
        )
        .unwrap();
    let dup_titled = engine
        .upsert_video_clip_annotation(
            bound.id,
            VideoClipAnnotationInput {
                id: None,
                start_seconds: 12.0,
                end_seconds: 26.0,
                title: Some("镜头 B".to_string()),
                note: String::new(),
                color_hex: None,
                remove_thumbnail: false,
            },
            None,
        )
        .unwrap();
    let cleanup = engine
        .resolve_duplicate_groups(
            &[DeduplicationResolutionPlan {
                keep_asset_id: keeper.id,
                remove_asset_ids: vec![dup_titled.id],
            }],
            DuplicateDisposalMode::MoveToTrash,
            true,
        )
        .unwrap();
    assert_eq!(cleanup.merged_metadata_count, 1);
    let merged_keeper = engine.fetch_asset(keeper.id).unwrap().unwrap();
    let keeper_clips = &merged_keeper
        .rich_metadata
        .as_ref()
        .unwrap()
        .video_clip_annotations;
    assert_eq!(keeper_clips.len(), 3);
    assert!(keeper_clips
        .iter()
        .any(|c| c.title.as_deref() == Some("镜头 A")));
    assert!(keeper_clips
        .iter()
        .any(|c| c.title.as_deref() == Some("镜头 B")));
    assert!(keeper_clips
        .iter()
        .any(|c| c.note == "赛博朋克霓虹打光参考"));
}
