use std::collections::HashMap;
use std::fs;

use charkle_core::engine::LiveCharkleEngine;
use charkle_core::models::core::{
    AssetRecord, AssetRichMetadata, MediaKind, VideoClipAnnotation, VideoClipAnnotationInput,
};
use charkle_core::models::media::CaptureInput;
use charkle_core::models::sync::{
    AssetChanges, DriveSyncConfig, DriveTransportMode, SyncBackendProfile, SyncOperation,
    SyncOperationChange, SyncStamp, VideoClipCollectionChanges,
};
use charkle_core::sync::local_folder::LocalFolderTransport;
use charkle_core::sync::{DriveTransport, DRIVE_ROOT_ID};
use charkle_core::wire::swift_codec::format_swift_uuid;
use chrono::Utc;
use tempfile::tempdir;
use uuid::Uuid;

#[tokio::test]
async fn primary_original_download_rejects_mismatched_content() {
    use charkle_core::media::MediaPipeline;
    use charkle_core::sync::DriveSyncEngine;

    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path().join("app")).unwrap();
    let transport = LocalFolderTransport::new(tmp.path().join("remote"));
    let root = transport
        .find_or_create_folder("Mirror", DRIVE_ROOT_ID)
        .await
        .unwrap();
    let remote = transport
        .upload_data(b"WRONG", "source.png", "image/png", &root.id, None)
        .await
        .unwrap();
    let mut asset = AssetRecord::new("Source", "source.png");
    asset.content_hash = "expected-content-hash".to_string();
    asset.drive_file_id = Some(remote.id);
    engine.database().put_asset(&asset).unwrap();

    let media = MediaPipeline::new(tmp.path().join("app")).unwrap();
    let sync = DriveSyncEngine::new(engine.database().clone(), media);
    let result = sync.download_original(asset.id, &transport).await;
    assert!(
        result.is_err(),
        "mismatched primary original must be rejected"
    );
    assert!(
        !engine
            .database()
            .asset(asset.id)
            .unwrap()
            .unwrap()
            .is_local_original_cached
    );
}

#[test]
fn pending_content_without_cache_or_hash_rejects_download() {
    use std::collections::BTreeMap;

    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path()).unwrap();
    let mut asset = AssetRecord::new("Source", "source.png");
    asset.drive_file_id = Some("remote-id".to_string());
    engine.database().put_asset(&asset).unwrap();
    let mut fields = BTreeMap::new();
    fields.insert("contentHash".to_string(), serde_json::to_vec("").unwrap());
    engine
        .database()
        .record(
            SyncOperationChange::Asset(AssetChanges {
                id: asset.id,
                fields,
                tags_added: Vec::new(),
                tags_removed: Vec::new(),
                video_clip_annotations: None,
            }),
            true,
        )
        .unwrap();

    let result = engine.database().install_downloaded_original_tx(
        asset.id,
        "remote-id",
        false,
        |_| None,
        || Ok("downloaded-hash".to_string()),
        |_| Ok(tmp.path().join("installed")),
    );
    assert!(matches!(
        result,
        Err(charkle_core::error::CoreError::InvalidOperation(_))
    ));
    assert!(
        !engine
            .database()
            .asset(asset.id)
            .unwrap()
            .unwrap()
            .is_local_original_cached
    );
}

#[tokio::test]
async fn p0_secondary_candidate_claiming_and_legacy_deletion_verify_content_and_target_root() {
    let root = tempdir().unwrap();
    let app_dir = root.path().join("App");
    let primary_dir = root.path().join("Primary");
    let secondary_a = root.path().join("SecondaryA");
    let secondary_b = root.path().join("SecondaryB");
    let input_dir = root.path().join("Input");
    fs::create_dir_all(&input_dir).unwrap();

    let engine = LiveCharkleEngine::open(&app_dir).unwrap();
    let mut primary = SyncBackendProfile::new(DriveTransportMode::LocalOnly);
    primary.name = "Primary".to_string();
    primary.is_enabled = true;
    primary.is_primary = true;
    primary.local_library_path = primary_dir.to_string_lossy().to_string();

    let mut secondary = SyncBackendProfile::new(DriveTransportMode::LocalOnly);
    secondary.name = "Secondary".to_string();
    secondary.is_enabled = true;
    secondary.is_primary = false;
    secondary.local_library_path = secondary_a.to_string_lossy().to_string();

    let mut cfg = DriveSyncConfig {
        auto_sync_interval_seconds: 0,
        sync_thumbnails: false,
        sync_embeddings: false,
        backends: vec![primary.clone(), secondary.clone()],
        ..DriveSyncConfig::default()
    };
    cfg.synchronize_primary_fields();
    engine.save_sync_config(cfg.clone()).unwrap();

    // 1. Ingest a local file whose content is "LOCAL" (5 bytes).
    let local_src = input_dir.join("note.txt");
    fs::write(&local_src, b"LOCAL").unwrap();
    let asset = engine
        .ingest(vec![CaptureInput::FilePath(local_src)], None, None)
        .await
        .unwrap()
        .remove(0);

    // 2. Pre-populate SecondaryA/Inbox with BOTH:
    //    (a) a same-name, same-size, DIFFERENT-content file (`note.txt` = "OTHER")
    //    (b) an unrelated file whose name contains asset's 8-char short ID (`unrelated-<shortid>.txt` = "NOISE")
    let short_id = format_swift_uuid(&asset.id)[..8].to_lowercase();
    let inbox_a = secondary_a.join("Inbox");
    fs::create_dir_all(&inbox_a).unwrap();
    let same_name_collision = inbox_a.join("note.txt");
    let short_id_collision = inbox_a.join(format!("unrelated-{short_id}.txt"));
    fs::write(&same_name_collision, b"OTHER").unwrap();
    fs::write(&short_id_collision, b"NOISE").unwrap();

    // Sync -> neither unrelated file may be claimed; our actual copy must be uploaded alongside them!
    engine.sync_now().await.unwrap();
    assert_eq!(fs::read(&same_name_collision).unwrap(), b"OTHER");
    assert_eq!(fs::read(&short_id_collision).unwrap(), b"NOISE");

    let inbox_entries: Vec<_> = fs::read_dir(&inbox_a)
        .unwrap()
        .filter_map(|e| e.ok())
        .map(|e| e.path())
        .collect();
    assert_eq!(inbox_entries.len(), 3, "must upload distinct suffixed copy");
    let mirrored_in_a = inbox_entries
        .iter()
        .find(|p| *p != &same_name_collision && *p != &short_id_collision)
        .expect("mirrored copy should exist");
    assert_eq!(fs::read(mirrored_in_a).unwrap(), b"LOCAL");

    // 3. Retarget the SAME secondary backend from SecondaryA -> SecondaryB.
    secondary.local_library_path = secondary_b.to_string_lossy().to_string();
    cfg.backends = vec![primary.clone(), secondary.clone()];
    cfg.synchronize_primary_fields();
    engine.save_sync_config(cfg.clone()).unwrap();

    engine.sync_now().await.unwrap();
    let mirrored_in_b = secondary_b.join("Inbox").join("note.txt");
    assert!(
        mirrored_in_b.exists(),
        "SecondaryB must receive mirrored original"
    );
    assert_eq!(fs::read(&mirrored_in_b).unwrap(), b"LOCAL");

    // 4. Permanently delete locally and sync -> SecondaryB deletes its verified copy,
    //    while SecondaryA keeps ALL files untouched (zero cross-root deletion!).
    engine
        .update_assets(&charkle_core::models::core::AssetBatchPatch {
            asset_ids: vec![asset.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    engine.permanently_delete_assets(&[asset.id]).unwrap();
    engine.sync_now().await.unwrap();
    assert!(!mirrored_in_b.exists(), "SecondaryB copy should be removed");
    assert!(
        mirrored_in_a.exists(),
        "SecondaryA old copy MUST NOT be deleted after retarget"
    );
    assert_eq!(fs::read(&same_name_collision).unwrap(), b"OTHER");
    assert_eq!(fs::read(&short_id_collision).unwrap(), b"NOISE");
}

#[tokio::test]
async fn p0_legacy_unverified_secondary_binding_never_deletes_wrong_content_file() {
    let root = tempdir().unwrap();
    let app_dir = root.path().join("App");
    let primary_dir = root.path().join("Primary");
    let secondary_dir = root.path().join("Secondary");
    let input_dir = root.path().join("Input");
    fs::create_dir_all(&input_dir).unwrap();

    let engine = LiveCharkleEngine::open(&app_dir).unwrap();
    let mut primary = SyncBackendProfile::new(DriveTransportMode::LocalOnly);
    primary.name = "Primary".to_string();
    primary.is_enabled = true;
    primary.is_primary = true;
    primary.local_library_path = primary_dir.to_string_lossy().to_string();

    let mut secondary = SyncBackendProfile::new(DriveTransportMode::LocalOnly);
    let secondary_id = secondary.id;
    secondary.name = "Secondary".to_string();
    secondary.is_enabled = true;
    secondary.is_primary = false;
    secondary.local_library_path = secondary_dir.to_string_lossy().to_string();

    let mut cfg = DriveSyncConfig {
        auto_sync_interval_seconds: 0,
        sync_thumbnails: false,
        sync_embeddings: false,
        backends: vec![primary, secondary],
        ..DriveSyncConfig::default()
    };
    cfg.synchronize_primary_fields();
    engine.save_sync_config(cfg).unwrap();

    let local_src = input_dir.join("doc.txt");
    fs::write(&local_src, b"LOCAL").unwrap();
    let asset = engine
        .ingest(vec![CaptureInput::FilePath(local_src)], None, None)
        .await
        .unwrap()
        .remove(0);

    let unrelated = secondary_dir.join("Inbox").join("doc.txt");
    fs::create_dir_all(unrelated.parent().unwrap()).unwrap();
    fs::write(&unrelated, b"OTHER").unwrap();

    engine.sync_now().await.unwrap();
    assert_eq!(fs::read(&unrelated).unwrap(), b"OTHER");

    // Simulate an upgraded legacy binding (plain string remote ID without contentHash) pointing at `unrelated`
    let transport = LocalFolderTransport::new(secondary_dir.parent().unwrap());
    let root_file = transport
        .find_or_create_folder(
            secondary_dir.file_name().unwrap().to_str().unwrap(),
            DRIVE_ROOT_ID,
        )
        .await
        .unwrap();
    let inbox_file = transport
        .find_or_create_folder("Inbox", &root_file.id)
        .await
        .unwrap();
    let wrong_remote = transport
        .list_files(&inbox_file.id)
        .await
        .unwrap()
        .into_iter()
        .find(|f| f.name == "doc.txt")
        .unwrap();

    let legacy_key = format!("backend.remoteAssets.{}", format_swift_uuid(&secondary_id));
    let mut legacy_map: HashMap<String, String> = HashMap::new();
    legacy_map.insert(format_swift_uuid(&asset.id), wrong_remote.id);
    engine
        .database()
        .set_state(&legacy_key, Some(&legacy_map))
        .unwrap();

    engine
        .update_assets(&charkle_core::models::core::AssetBatchPatch {
            asset_ids: vec![asset.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    engine.permanently_delete_assets(&[asset.id]).unwrap();
    engine.sync_now().await.unwrap();

    // Unrelated file MUST survive because its SHA-256 ("OTHER") != deleted asset's SHA-256 ("LOCAL")!
    assert!(unrelated.exists());
    assert_eq!(fs::read(&unrelated).unwrap(), b"OTHER");
}

#[tokio::test]
async fn p1_rust_core_consumes_and_merges_video_clip_annotation_hlc_deltas_and_legacy_snapshots() {
    let dir_a = tempdir().unwrap();
    let dir_b = tempdir().unwrap();
    let engine_a = LiveCharkleEngine::open(dir_a.path()).unwrap();
    let engine_b = LiveCharkleEngine::open(dir_b.path()).unwrap();

    // Create identical base video asset on both engines
    let mut base = AssetRecord::new("Scene Study", "scene.mp4");
    base.media_kind = MediaKind::Video;
    base.mime_type = "video/mp4".to_string();
    base.content_hash = "deadbeef".to_string();
    engine_a.database().save_asset_locally(&base, true).unwrap();
    engine_b.database().put_asset(&base).unwrap();

    // Engine A creates Clip 1; Engine B concurrently creates Clip 2
    let saved_a = engine_a
        .upsert_video_clip_annotation(
            base.id,
            VideoClipAnnotationInput {
                id: None,
                start_seconds: 4.0,
                end_seconds: 10.0,
                title: Some("A 片段".to_string()),
                note: "来自设备 A".to_string(),
                color_hex: Some("#2A60E0".to_string()),
                remove_thumbnail: false,
            },
            None,
        )
        .unwrap();
    let clip1 = saved_a.rich_metadata.unwrap().video_clip_annotations[0].clone();

    let saved_b = engine_b
        .upsert_video_clip_annotation(
            base.id,
            VideoClipAnnotationInput {
                id: None,
                start_seconds: 15.0,
                end_seconds: 22.0,
                title: Some("B 片段".to_string()),
                note: "来自设备 B".to_string(),
                color_hex: Some("#16A34A".to_string()),
                remove_thumbnail: false,
            },
            None,
        )
        .unwrap();
    let clip2 = saved_b.rich_metadata.unwrap().video_clip_annotations[0].clone();

    // Exchange pending ops across both engines (confirming AssetChanges emits videoClipAnnotations delta!)
    let ops_a: Vec<(i64, SyncOperation)> = engine_a.database().pending_ops(100).unwrap();
    let ops_b: Vec<(i64, SyncOperation)> = engine_b.database().pending_ops(100).unwrap();
    assert!(
        ops_a.iter().any(|(_, op)| matches!(
            &op.change,
            SyncOperationChange::Asset(d) if d.video_clip_annotations.as_ref().is_some_and(|c| !c.updated.is_empty())
        )),
        "Rust AssetChanges::diff must emit incremental videoClipAnnotations delta"
    );

    // Round-trip through JSON wire format (simulating Swift/Web JSONL shard)
    for (_, op) in &ops_b {
        let wire = serde_json::to_string(op).unwrap();
        let decoded: SyncOperation = serde_json::from_str(&wire).unwrap();
        engine_a.database().apply_op(&decoded).unwrap();
    }
    for (_, op) in &ops_a {
        let wire = serde_json::to_string(op).unwrap();
        let decoded: SyncOperation = serde_json::from_str(&wire).unwrap();
        engine_b.database().apply_op(&decoded).unwrap();
    }

    let merged_a = engine_a.database().asset(base.id).unwrap().unwrap();
    let merged_b = engine_b.database().asset(base.id).unwrap().unwrap();
    let ids_a: Vec<String> = merged_a
        .rich_metadata
        .as_ref()
        .unwrap()
        .video_clip_annotations
        .iter()
        .map(|c| c.id.clone())
        .collect();
    let ids_b: Vec<String> = merged_b
        .rich_metadata
        .as_ref()
        .unwrap()
        .video_clip_annotations
        .iter()
        .map(|c| c.id.clone())
        .collect();
    assert_eq!(ids_a, vec![clip1.id.clone(), clip2.id.clone()]);
    assert_eq!(ids_b, vec![clip1.id.clone(), clip2.id.clone()]);

    // Now delete clip1 on Engine A, apply to Engine B, then replay an OLD legacy snapshot op (no videoClipAnnotations field)
    // containing clip1 -> clip1 MUST NOT resurrect!
    let clip1_uuid = Uuid::parse_str(&clip1.id).unwrap();
    let _ = engine_a
        .delete_video_clip_annotation(base.id, clip1_uuid)
        .unwrap();
    let delete_ops: Vec<(i64, SyncOperation)> = engine_a.database().pending_ops(100).unwrap();
    let latest_del = &delete_ops.last().unwrap().1;
    engine_b.database().apply_op(latest_del).unwrap();

    let mut legacy_record = base.clone();
    legacy_record.rich_metadata = Some(AssetRichMetadata {
        video_clip_annotations: vec![VideoClipAnnotation {
            id: clip1.id.clone(),
            start_seconds: 4.0,
            end_seconds: 10.0,
            title: Some("A 片段".to_string()),
            note: "旧快照重放".to_string(),
            color_hex: Some("#2A60E0".to_string()),
            has_thumbnail: false,
            created_at: Utc::now(),
            updated_at: Utc::now(),
        }],
        ..AssetRichMetadata::default()
    });
    let mut legacy_delta = AssetChanges::diff(&legacy_record, Some(&base)).unwrap();
    legacy_delta.video_clip_annotations = None; // simulate legacy client snapshot without delta field
    let legacy_op = SyncOperation {
        stamp: SyncStamp {
            time: latest_del.stamp.time + 100,
            device: "legacy-peer".to_string(),
        },
        change: SyncOperationChange::Asset(legacy_delta),
        project_location: None,
    };
    engine_b.database().apply_op(&legacy_op).unwrap();

    let final_b = engine_b.database().asset(base.id).unwrap().unwrap();
    let final_ids: Vec<String> = final_b
        .rich_metadata
        .unwrap()
        .video_clip_annotations
        .into_iter()
        .map(|c| c.id)
        .collect();
    assert_eq!(
        final_ids,
        vec![clip2.id],
        "deleted clip must never resurrect from legacy snapshot"
    );
    assert!(VideoClipCollectionChanges::default().is_empty());
}

fn make_backend(mode: DriveTransportMode, is_primary: bool) -> SyncBackendProfile {
    let mut p = SyncBackendProfile::new(mode);
    p.is_primary = is_primary;
    p.is_enabled = true;
    p
}

fn test_png_bytes(rgba: [u8; 4]) -> Vec<u8> {
    let img = image::RgbaImage::from_pixel(64, 48, image::Rgba(rgba));
    let mut cursor = std::io::Cursor::new(Vec::new());
    image::DynamicImage::ImageRgba8(img)
        .write_to(&mut cursor, image::ImageFormat::Png)
        .unwrap();
    cursor.into_inner()
}

#[tokio::test]
async fn c1_windows_preserves_macos_version_stack_document_and_extra_rich_metadata_across_hlc_sync()
{
    use base64::Engine;
    use charkle_core::models::core::{
        AssetVersionStackMetadata, DocumentDiffSummary, DocumentRichMetadata,
    };
    use charkle_core::models::sync::AssetChanges;
    use std::collections::BTreeMap;

    let dir = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(dir.path()).unwrap();

    let asset_id = Uuid::new_v4();
    let group_id = Uuid::new_v4();
    let parent_id = Uuid::new_v4();
    let compared_id = Uuid::new_v4();

    // Simulate a macOS `SyncOperation` writing `versionStack`, `document`, and an unknown future key
    let rich_json = serde_json::json!({
        "textExcerpt": "2026年预算核定正文",
        "versionStack": {
            "groupID": format_swift_uuid(&group_id),
            "versionNumber": 4,
            "parentAssetID": format_swift_uuid(&parent_id),
            "versionLabel": "v4 · 审定稿",
            "editorName": "张主任",
            "changeNote": "核定第三部分预算数字",
            "isPinnedPrimary": true
        },
        "document": {
            "formatFamily": "docx",
            "wordCount": 3420,
            "pageCount": 6,
            "sheetNames": ["2026预算汇总", "部门明细"],
            "hasNativeRevisions": true,
            "hasTextLayer": true,
            "diffSummary": {
                "comparedToAssetID": format_swift_uuid(&compared_id),
                "addedBlocks": 2,
                "removedBlocks": 1,
                "modifiedBlocks": 5,
                "movedBlocks": 1,
                "highRiskNumberChanges": 2,
                "highRiskDateChanges": 1,
                "minimapBuckets": [0, 0, 1, 0, 0, 2, 2, 0, 1, 0, 2, 0]
            }
        },
        "futureMacV3Extension": {
            "schema": 3,
            "pinnedRegions": [1, 2, 3]
        }
    });

    let mut fields = BTreeMap::new();
    fields.insert("title".to_string(), serde_json::to_vec("预算报告").unwrap());
    fields.insert(
        "fileName".to_string(),
        serde_json::to_vec("budget_v4.docx").unwrap(),
    );
    fields.insert(
        "mediaKind".to_string(),
        serde_json::to_vec("document").unwrap(),
    );
    fields.insert(
        "mimeType".to_string(),
        serde_json::to_vec(
            "application/vnd.openxmlformats-officedocument.wordprocessingml.document",
        )
        .unwrap(),
    );
    fields.insert(
        "richMetadata".to_string(),
        serde_json::to_vec(&rich_json).unwrap(),
    );

    let mac_op = SyncOperation {
        stamp: SyncStamp {
            time: 1_000_000,
            device: "macos-peer".to_string(),
        },
        change: SyncOperationChange::Asset(AssetChanges {
            id: asset_id,
            fields,
            tags_added: vec!["预算".to_string()],
            tags_removed: Vec::new(),
            video_clip_annotations: None,
        }),
        project_location: None,
    };
    engine.database().apply_op(&mac_op).unwrap();

    // Verify typed decoding on Windows
    let stored = engine.database().asset(asset_id).unwrap().unwrap();
    let rich = stored.rich_metadata.as_ref().unwrap();
    assert_eq!(
        rich.version_stack,
        Some(AssetVersionStackMetadata {
            group_id,
            version_number: 4,
            parent_asset_id: Some(parent_id),
            version_label: Some("v4 · 审定稿".to_string()),
            editor_name: Some("张主任".to_string()),
            change_note: Some("核定第三部分预算数字".to_string()),
            is_pinned_primary: true,
        })
    );
    assert_eq!(
        rich.document,
        Some(DocumentRichMetadata {
            format_family: "docx".to_string(),
            word_count: 3420,
            page_count: 6,
            sheet_names: vec!["2026预算汇总".to_string(), "部门明细".to_string()],
            has_native_revisions: true,
            has_text_layer: true,
            diff_summary: Some(DocumentDiffSummary {
                compared_to_asset_id: compared_id,
                added_blocks: 2,
                removed_blocks: 1,
                modified_blocks: 5,
                moved_blocks: 1,
                high_risk_number_changes: 2,
                high_risk_date_changes: 1,
                minimap_buckets: vec![0, 0, 1, 0, 0, 2, 2, 0, 1, 0, 2, 0],
            }),
        })
    );
    assert!(rich.extra_fields.contains_key("futureMacV3Extension"));

    // Mutate `richMetadata` on Windows (updating `textExcerpt`) and verify the emitted wire op
    // preserves `versionStack`, `document`, AND `futureMacV3Extension` 100% losslessly!
    let mut edited = stored.clone();
    edited.rich_metadata.as_mut().unwrap().text_excerpt = Some("Windows 端补充摘录".to_string());
    engine.database().save_asset_locally(&edited, true).unwrap();

    let ops: Vec<(i64, SyncOperation)> = engine.database().pending_ops(50).unwrap();
    let latest_op = &ops.last().unwrap().1;
    let wire_json: serde_json::Value = serde_json::to_value(latest_op).unwrap();
    let b64 = wire_json["change"]["asset"]["_0"]["fields"]["richMetadata"]
        .as_str()
        .expect("Windows edit must emit richMetadata field");
    let decoded_rich: serde_json::Value = serde_json::from_slice(
        &base64::engine::general_purpose::STANDARD
            .decode(b64)
            .unwrap(),
    )
    .unwrap();
    assert_eq!(
        decoded_rich["versionStack"]["groupID"],
        format_swift_uuid(&group_id)
    );
    assert_eq!(decoded_rich["versionStack"]["isPinnedPrimary"], true);
    assert_eq!(decoded_rich["document"]["wordCount"], 3420);
    assert_eq!(
        decoded_rich["document"]["diffSummary"]["comparedToAssetID"],
        format_swift_uuid(&compared_id)
    );
    assert_eq!(decoded_rich["futureMacV3Extension"]["schema"], 3);
    assert_eq!(decoded_rich["textExcerpt"], "Windows 端补充摘录");
}

#[tokio::test]
async fn c2_bookmark_video_attach_and_release_sync_in_place_preserving_web_bookmark_identity() {
    use charkle_core::media::MediaPipeline;
    use charkle_core::models::core::WebPageRichMetadata;
    use charkle_core::sync::{DriveSyncEngine, InMemoryDriveTransport};
    use std::sync::Arc;

    let tmp = tempdir().unwrap();
    let dev_a = LiveCharkleEngine::open(tmp.path().join("devA")).unwrap();
    let dev_b = LiveCharkleEngine::open(tmp.path().join("devB")).unwrap();
    let cloud = Arc::new(InMemoryDriveTransport::new("sync@example.invalid", 100));
    let drive_cfg = DriveSyncConfig {
        mode: DriveTransportMode::DirectApiWithGDirect,
        root_folder_name: "Charkle".to_string(),
        ..DriveSyncConfig::default()
    };

    // Device A creates a video webBookmark stub + custom cover + clip annotation
    let mut bookmark = AssetRecord::new("Cinema Study", "Cinema Study.md");
    bookmark.media_kind = MediaKind::WebBookmark;
    bookmark.mime_type = "text/markdown".to_string();
    bookmark.source_url = Some("https://www.youtube.com/watch?v=dQw4w9WgXcQ".to_string());
    bookmark.source_domain = Some("www.youtube.com".to_string());
    bookmark.notes = "光影构图笔记".to_string();
    bookmark.tags = vec!["分镜".to_string()];
    bookmark.rich_metadata = Some(AssetRichMetadata {
        web_page: Some(WebPageRichMetadata {
            site_name: Some("YouTube".to_string()),
            author_name: Some("Director".to_string()),
            published_at_text: None,
            summary: Some("光影构图笔记".to_string()),
            attachments: Vec::new(),
            has_video: true,
            duration_seconds: Some(120.0),
            canonical_url: bookmark.source_url.clone(),
        }),
        ..AssetRichMetadata::default()
    });
    let stub_src = tmp.path().join("stub.md");
    fs::write(
        &stub_src,
        "# Cinema Study\n\nhttps://www.youtube.com/watch?v=dQw4w9WgXcQ\n",
    )
    .unwrap();
    let digests = MediaPipeline::digests(&stub_src).unwrap();
    bookmark.content_hash = digests.sha256;
    bookmark.file_size_bytes = digests.bytes;
    let media_a = MediaPipeline::new(tmp.path().join("devA")).unwrap();
    media_a
        .install_original(&stub_src, &bookmark, false)
        .unwrap();
    bookmark.is_local_original_cached = true;
    let cover_img = image::load_from_memory(&test_png_bytes([42, 96, 224, 255])).unwrap();
    media_a
        .write_custom_poster(&cover_img, &mut bookmark)
        .unwrap();
    dev_a
        .database()
        .save_asset_locally(&bookmark, true)
        .unwrap();
    let _ = dev_a
        .upsert_video_clip_annotation(
            bookmark.id,
            VideoClipAnnotationInput {
                id: None,
                start_seconds: 5.0,
                end_seconds: 12.0,
                title: Some("开场运镜".to_string()),
                note: "慢推镜头".to_string(),
                color_hex: Some("#2A60E0".to_string()),
                remove_thumbnail: false,
            },
            None,
        )
        .unwrap();

    let sync_a = DriveSyncEngine::new(dev_a.database().clone(), media_a);
    let sync_b = DriveSyncEngine::new(
        dev_b.database().clone(),
        MediaPipeline::new(tmp.path().join("devB")).unwrap(),
    );

    // Initial sync A -> Cloud -> B
    sync_a
        .sync(cloud.as_ref(), &drive_cfg, false)
        .await
        .unwrap();
    sync_b
        .sync(cloud.as_ref(), &drive_cfg, false)
        .await
        .unwrap();

    let b_initial = dev_b.fetch_asset(bookmark.id).unwrap().unwrap();
    assert_eq!(b_initial.media_kind, MediaKind::WebBookmark);
    let remote_id_before = dev_a
        .fetch_asset(bookmark.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .expect("bookmark must be bound to Drive");

    // Device A downloads & binds MP4 video in-place -> drive_file_id stays intact and replaces remote stub in-place!
    let mp4_path = tmp.path().join("downloaded.mp4");
    let fake_mp4 = vec![
        0x00, 0x00, 0x00, 0x18, b'f', b't', b'y', b'p', b'm', b'p', b'4', b'2',
    ]
    .into_iter()
    .chain(std::iter::repeat_n(0xAB, 4096))
    .collect::<Vec<u8>>();
    fs::write(&mp4_path, &fake_mp4).unwrap();
    let attached = dev_a
        .attach_video_file_to_bookmark_with_options(bookmark.id, &mp4_path, None, Some(false))
        .await
        .unwrap();
    assert_eq!(
        attached.drive_file_id.as_deref(),
        Some(remote_id_before.as_str())
    );

    sync_a
        .sync(cloud.as_ref(), &drive_cfg, false)
        .await
        .unwrap();

    // Verify ONLY ONE file exists in Drive Inbox (stub was replaced in-place, zero orphan!)
    let root_folder = cloud
        .find_or_create_folder("Charkle", DRIVE_ROOT_ID)
        .await
        .unwrap();
    let inbox_folder = cloud
        .find_or_create_folder("Inbox", &root_folder.id)
        .await
        .unwrap();
    let inbox_after_attach = cloud.list_files(&inbox_folder.id).await.unwrap();
    assert_eq!(
        inbox_after_attach.len(),
        1,
        "in-place bookmark MP4 upload must replace remote stub instead of leaving an orphan"
    );
    assert!(inbox_after_attach[0].name.ends_with(".mp4"));

    // Device B syncs -> downloads MP4 while strictly preserving WebBookmark identity, notes, tags, clips!
    sync_b
        .sync(cloud.as_ref(), &drive_cfg, false)
        .await
        .unwrap();
    let b_after_attach = dev_b.fetch_asset(bookmark.id).unwrap().unwrap();
    assert_eq!(b_after_attach.media_kind, MediaKind::WebBookmark);
    assert_eq!(b_after_attach.mime_type, "video/mp4");
    assert_eq!(b_after_attach.notes, "光影构图笔记");
    assert_eq!(b_after_attach.tags, vec!["分镜".to_string()]);
    assert_eq!(
        b_after_attach
            .rich_metadata
            .as_ref()
            .unwrap()
            .video_clip_annotations
            .len(),
        1
    );
    assert_eq!(
        dev_b.fetch_assets(&Default::default()).unwrap().len(),
        1,
        "no duplicate asset may be spawned on Device B"
    );

    // Device A releases video back to stub -> replaces remote MP4 cleanly with `.md` stub!
    let (released, _) = dev_a
        .release_bookmark_local_video(bookmark.id, false)
        .unwrap();
    assert_eq!(
        released.drive_file_id.as_deref(),
        Some(inbox_after_attach[0].id.as_str())
    );
    sync_a
        .sync(cloud.as_ref(), &drive_cfg, false)
        .await
        .unwrap();

    let inbox_after_release = cloud.list_files(&inbox_folder.id).await.unwrap();
    assert_eq!(
        inbox_after_release.len(),
        1,
        "releasing bookmark video must replace remote MP4 in-place without leaving an orphan MP4"
    );
    assert!(
        inbox_after_release[0].name.ends_with(".url")
            || inbox_after_release[0].name.ends_with(".md"),
        "expected lightweight bookmark stub extension, got {}",
        inbox_after_release[0].name
    );

    // Device B syncs release -> stays WebBookmark with clips/notes/tags intact and still 1 asset!
    sync_b
        .sync(cloud.as_ref(), &drive_cfg, false)
        .await
        .unwrap();
    let b_after_release = dev_b.fetch_asset(bookmark.id).unwrap().unwrap();
    assert_eq!(b_after_release.media_kind, MediaKind::WebBookmark);
    assert_eq!(b_after_release.notes, "光影构图笔记");
    assert_eq!(
        b_after_release
            .rich_metadata
            .as_ref()
            .unwrap()
            .video_clip_annotations
            .len(),
        1
    );
    assert_eq!(dev_b.fetch_assets(&Default::default()).unwrap().len(), 1);
}

#[tokio::test]
async fn c3_local_folder_transport_emits_macos_mounted_path_ids_and_accepts_legacy_unprefixed_ids()
{
    use charkle_core::sync::MOUNTED_PATH_ID_PREFIX;

    let tmp = tempdir().unwrap();
    let shared_parent = tmp.path().join("SharedDrive");
    let shared_root = shared_parent.join("Charkle");
    fs::create_dir_all(&shared_root).unwrap();

    let transport = LocalFolderTransport::new(&shared_parent);
    let root = transport
        .find_or_create_folder("Charkle", DRIVE_ROOT_ID)
        .await
        .unwrap();
    assert_eq!(root.id, format!("{MOUNTED_PATH_ID_PREFIX}Charkle"));

    let inbox = transport
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    assert_eq!(inbox.id, format!("{MOUNTED_PATH_ID_PREFIX}Charkle/Inbox"));

    let uploaded = transport
        .upload_data(
            b"cross-platform-bytes",
            "poster.png",
            "image/png",
            &inbox.id,
            None,
        )
        .await
        .unwrap();
    assert_eq!(
        uploaded.id,
        format!("{MOUNTED_PATH_ID_PREFIX}Charkle/Inbox/poster.png")
    );
    assert!(transport.accepts_remote_id(&uploaded.id));
    assert!(transport.accepts_remote_id("Charkle/Inbox/poster.png"));
    assert!(!transport.accepts_remote_id("icloud-path:Charkle/Inbox/poster.png"));

    // Both macOS `mounted-path:` IDs and legacy unprefixed Windows IDs resolve identically
    assert_eq!(
        transport.download_data(&uploaded.id).await.unwrap(),
        b"cross-platform-bytes"
    );
    assert_eq!(
        transport
            .download_data("Charkle/Inbox/poster.png")
            .await
            .unwrap(),
        b"cross-platform-bytes"
    );

    // Two engines syncing through the same shared LocalOnly folder converge creations & deletions
    let dev_a = LiveCharkleEngine::open(tmp.path().join("A")).unwrap();
    let dev_b = LiveCharkleEngine::open(tmp.path().join("B")).unwrap();
    let shared_cfg = DriveSyncConfig {
        mode: DriveTransportMode::LocalOnly,
        local_library_path: shared_root.to_string_lossy().into_owned(),
        auto_sync_interval_seconds: 0,
        ..DriveSyncConfig::default()
    };
    dev_a.save_sync_config(shared_cfg.clone()).unwrap();
    dev_b.save_sync_config(shared_cfg).unwrap();

    let created = dev_a
        .ingest(
            vec![CaptureInput::ImageData {
                data: test_png_bytes([18, 128, 96, 255]),
                suggested_name: "shared_ref.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);

    dev_a.sync_now().await.unwrap();
    dev_b.sync_now().await.unwrap();
    assert!(dev_b.fetch_asset(created.id).unwrap().is_some());

    // Permanent delete on Device A propagates cleanly to shared disk and Device B
    dev_a
        .update_assets(&charkle_core::models::core::AssetBatchPatch {
            asset_ids: vec![created.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    dev_a.permanently_delete_assets(&[created.id]).unwrap();
    dev_a.sync_now().await.unwrap();
    dev_b.sync_now().await.unwrap();
    assert!(dev_b.fetch_asset(created.id).unwrap().is_none());
}

#[tokio::test]
async fn c4_persist_remote_media_and_secondary_download_preserve_concurrent_edits_and_verify_hash()
{
    use charkle_core::media::MediaPipeline;
    use charkle_core::models::core::{
        AssetVersionStackMetadata, DocumentDiffSummary, DocumentRichMetadata,
    };
    use charkle_core::sync::DriveSyncEngine;

    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path().join("app")).unwrap();
    let group_id = Uuid::new_v4();
    let compared_id = Uuid::new_v4();

    // Base asset before async refresh started
    let mut base = AssetRecord::new("Poster", "poster.png");
    base.drive_file_id = Some("drive-1".to_string());
    base.content_hash = "old-hash".to_string();
    engine.database().put_asset(&base).unwrap();

    // Concurrent user edits land in SQLite while async download/render is in-flight
    let mut concurrent = base.clone();
    concurrent.notes = "并发用户笔记".to_string();
    concurrent.tags = vec!["并发标签".to_string()];
    concurrent.rating = 5;
    concurrent.source_url = Some("https://example.com/study".to_string());
    concurrent.source_domain = Some("example.com".to_string());
    concurrent.ocr_text = Some("已有离线OCR".to_string());
    concurrent.pinned_offline = true;
    let mut extra = std::collections::BTreeMap::new();
    extra.insert("customSyncField".to_string(), serde_json::json!("keep-me"));
    concurrent.rich_metadata = Some(AssetRichMetadata {
        version_stack: Some(AssetVersionStackMetadata {
            group_id,
            version_number: 2,
            parent_asset_id: None,
            version_label: Some("v2".to_string()),
            editor_name: None,
            change_note: None,
            is_pinned_primary: true,
        }),
        document: Some(DocumentRichMetadata {
            format_family: "pdf".to_string(),
            word_count: 100,
            page_count: 2,
            sheet_names: Vec::new(),
            has_native_revisions: false,
            has_text_layer: true,
            diff_summary: Some(DocumentDiffSummary {
                compared_to_asset_id: compared_id,
                added_blocks: 1,
                removed_blocks: 0,
                modified_blocks: 2,
                moved_blocks: 0,
                high_risk_number_changes: 1,
                high_risk_date_changes: 0,
                minimap_buckets: vec![0; 12],
            }),
        }),
        video_clip_annotations: vec![VideoClipAnnotation {
            id: format_swift_uuid(&Uuid::new_v4()),
            start_seconds: 1.0,
            end_seconds: 3.0,
            title: Some("并发片段".to_string()),
            note: "不要覆盖".to_string(),
            color_hex: Some("#2A60E0".to_string()),
            has_thumbnail: false,
            created_at: Utc::now(),
            updated_at: Utc::now(),
        }],
        extra_fields: extra,
        ..AssetRichMetadata::default()
    });
    engine.database().put_asset(&concurrent).unwrap();

    // Stale pre-await rendered snapshot arrives with new hash & exif, missing concurrent edits
    let mut rendered = base.clone();
    rendered.content_hash = "new-hash".to_string();
    rendered.file_size_bytes = 2048;
    rendered.pixel_width = 800;
    rendered.pixel_height = 600;
    rendered.rich_metadata = Some(AssetRichMetadata {
        text_excerpt: Some("新摘录".to_string()),
        ..AssetRichMetadata::default()
    });

    let saved = engine
        .database()
        .persist_remote_media_tx(&rendered, Some(&base), true, |_| Ok(true))
        .unwrap()
        .expect("asset must persist");

    assert_eq!(saved.content_hash, "new-hash");
    assert_eq!(saved.pixel_width, 800);
    assert_eq!(saved.notes, "并发用户笔记");
    assert_eq!(saved.tags, vec!["并发标签".to_string()]);
    assert_eq!(saved.rating, 5);
    assert_eq!(
        saved.source_url.as_deref(),
        Some("https://example.com/study")
    );
    assert_eq!(saved.ocr_text.as_deref(), Some("已有离线OCR"));
    assert!(saved.pinned_offline);
    let saved_rich = saved.rich_metadata.as_ref().unwrap();
    assert_eq!(saved_rich.text_excerpt.as_deref(), Some("新摘录"));
    assert_eq!(saved_rich.video_clip_annotations.len(), 1);
    assert_eq!(
        saved_rich.version_stack.as_ref().unwrap().group_id,
        group_id
    );
    assert_eq!(
        saved_rich
            .document
            .as_ref()
            .unwrap()
            .diff_summary
            .as_ref()
            .unwrap()
            .compared_to_asset_id,
        compared_id
    );
    assert_eq!(saved_rich.extra_fields["customSyncField"], "keep-me");

    // Secondary download_original_with_override must reject tampered remote content on SHA-256 mismatch
    let sec_parent = tmp.path().join("Secondary");
    let transport = LocalFolderTransport::new(&sec_parent);
    let root = transport
        .find_or_create_folder("Mirror", DRIVE_ROOT_ID)
        .await
        .unwrap();
    let tampered = transport
        .upload_data(b"TAMPERED_BYTES", "poster.png", "image/png", &root.id, None)
        .await
        .unwrap();
    let sync = DriveSyncEngine::new(
        engine.database().clone(),
        MediaPipeline::new(tmp.path().join("app")).unwrap(),
    );
    let err = sync
        .download_original_with_override(saved.id, &transport, Some(&tampered.id))
        .await
        .expect_err("mismatched secondary original SHA-256 must be rejected");
    assert!(matches!(
        err,
        charkle_core::error::CoreError::InvalidPayload(_)
    ));
    assert!(err.to_string().contains("不一致"));
}

#[tokio::test]
async fn partial_multi_backend_sync_failure_preserves_last_synced_at_and_reports_failed_backends() {
    let tmp = tempdir().unwrap();
    let primary_dir = tmp.path().join("Primary");
    let engine = LiveCharkleEngine::open(tmp.path().join("app")).unwrap();

    // First do a clean single-backend sync to establish an earlier `last_synced_at`
    let initial_cfg = DriveSyncConfig {
        mode: DriveTransportMode::LocalOnly,
        local_library_path: primary_dir.to_string_lossy().into_owned(),
        auto_sync_interval_seconds: 0,
        ..DriveSyncConfig::default()
    };
    engine.save_sync_config(initial_cfg).unwrap();
    engine.sync_now().await.unwrap();
    let baseline_ts = engine.sync_status().await.last_synced_at;
    assert!(baseline_ts.is_some());

    // Now add a misconfigured secondary WebDAV backend so primary succeeds while secondary fails
    let mut primary = make_backend(DriveTransportMode::LocalOnly, true);
    primary.name = "主本地库".to_string();
    primary.local_library_path = primary_dir.to_string_lossy().into_owned();
    let mut broken_sec = make_backend(DriveTransportMode::WebDav, false);
    broken_sec.name = "故障副WebDAV".to_string();
    broken_sec.webdav_server_url = String::new(); // intentionally unconfigured

    let multi_cfg = DriveSyncConfig {
        mode: DriveTransportMode::LocalOnly,
        local_library_path: primary_dir.to_string_lossy().into_owned(),
        auto_sync_interval_seconds: 0,
        backends: vec![primary, broken_sec],
        ..DriveSyncConfig::default()
    };
    engine.save_sync_config(multi_cfg).unwrap();

    tokio::time::sleep(std::time::Duration::from_millis(20)).await;
    let report = engine.sync_now().await.unwrap();
    assert!(report.is_partial_success);
    assert_eq!(
        report.failed_backend_names,
        vec!["故障副WebDAV".to_string()]
    );
    assert_eq!(report.backend_statuses.len(), 2);

    let after_status = engine.sync_status().await;
    assert_eq!(
        after_status.last_synced_at, baseline_ts,
        "global last_synced_at must NOT advance when any enabled backend fails"
    );
    assert!(after_status
        .last_error
        .as_deref()
        .is_some_and(|e| e.contains("故障副WebDAV")));
}

#[tokio::test]
async fn h1_failed_remote_download_persists_deferred_file_id_and_retries_on_empty_change_feed() {
    use async_trait::async_trait;
    use charkle_core::error::{CoreError, CoreResult};
    use charkle_core::media::MediaPipeline;
    use charkle_core::models::sync::{DriveAccountInfo, DriveChangePage, RemoteDriveFile};
    use charkle_core::sync::{DriveSyncEngine, InMemoryDriveTransport};
    use std::path::Path;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    struct FlakyOnceTransport {
        inner: Arc<InMemoryDriveTransport>,
        fail_file_id: String,
        remaining_failures: AtomicUsize,
    }

    #[async_trait]
    impl DriveTransport for FlakyOnceTransport {
        fn display_name(&self) -> &str {
            self.inner.display_name()
        }
        fn supports_global_change_feed_fast_path(&self) -> bool {
            self.inner.supports_global_change_feed_fast_path()
        }
        fn accepts_remote_id(&self, id: &str) -> bool {
            self.inner.accepts_remote_id(id)
        }
        async fn account_info(&self) -> CoreResult<DriveAccountInfo> {
            self.inner.account_info().await
        }
        async fn fetch_start_page_token(&self) -> CoreResult<String> {
            self.inner.fetch_start_page_token().await
        }
        async fn list_changes(&self, page_token: &str) -> CoreResult<DriveChangePage> {
            self.inner.list_changes(page_token).await
        }
        async fn find_or_create_folder(
            &self,
            name: &str,
            parent_id: &str,
        ) -> CoreResult<RemoteDriveFile> {
            self.inner.find_or_create_folder(name, parent_id).await
        }
        async fn list_files(&self, folder_id: &str) -> CoreResult<Vec<RemoteDriveFile>> {
            self.inner.list_files(folder_id).await
        }
        async fn download_data(&self, file_id: &str) -> CoreResult<Vec<u8>> {
            self.inner.download_data(file_id).await
        }
        async fn download_file(&self, file_id: &str, destination: &Path) -> CoreResult<()> {
            if file_id == self.fail_file_id
                && self
                    .remaining_failures
                    .compare_exchange(1, 0, Ordering::SeqCst, Ordering::SeqCst)
                    .is_ok()
            {
                return Err(CoreError::Http {
                    status_code: 503,
                    message: "Transient 503".to_string(),
                });
            }
            self.inner.download_file(file_id, destination).await
        }
        async fn upload_data(
            &self,
            data: &[u8],
            name: &str,
            mime_type: &str,
            parent_id: &str,
            existing_file_id: Option<&str>,
        ) -> CoreResult<RemoteDriveFile> {
            self.inner
                .upload_data(data, name, mime_type, parent_id, existing_file_id)
                .await
        }
        async fn upload_file(
            &self,
            local_path: &Path,
            name: &str,
            mime_type: &str,
            parent_id: &str,
            existing_file_id: Option<&str>,
        ) -> CoreResult<RemoteDriveFile> {
            self.inner
                .upload_file(local_path, name, mime_type, parent_id, existing_file_id)
                .await
        }
        async fn move_file(
            &self,
            file_id: &str,
            from_parent_id: Option<&str>,
            to_parent_id: &str,
            new_name: Option<&str>,
        ) -> CoreResult<RemoteDriveFile> {
            self.inner
                .move_file(file_id, from_parent_id, to_parent_id, new_name)
                .await
        }
        async fn trash_file(&self, file_id: &str) -> CoreResult<()> {
            self.inner.trash_file(file_id).await
        }
    }

    let tmp = tempdir().unwrap();
    let cloud = Arc::new(InMemoryDriveTransport::new("retry@example.invalid", 100));
    let root = cloud
        .find_or_create_folder("Charkle", DRIVE_ROOT_ID)
        .await
        .unwrap();
    let inbox = cloud
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    let remote_img = cloud
        .upload_data(
            &test_png_bytes([210, 80, 90, 255]),
            "retry_poster.png",
            "image/png",
            &inbox.id,
            None,
        )
        .await
        .unwrap();

    let flaky = FlakyOnceTransport {
        inner: Arc::clone(&cloud),
        fail_file_id: remote_img.id.clone(),
        remaining_failures: AtomicUsize::new(1),
    };
    let engine = LiveCharkleEngine::open(tmp.path().join("app")).unwrap();
    let sync = DriveSyncEngine::new(
        engine.database().clone(),
        MediaPipeline::new(tmp.path().join("app")).unwrap(),
    );
    let cfg = DriveSyncConfig {
        mode: DriveTransportMode::DirectApiWithGDirect,
        root_folder_name: "Charkle".to_string(),
        ..DriveSyncConfig::default()
    };

    // Round 1: download fails transiently (503) -> deferred_file_ids persists `remote_img.id`
    let rep1 = sync.sync(&flaky, &cfg, false).await.unwrap();
    assert_eq!(rep1.discovered_remote_assets, 0);
    assert!(engine.fetch_assets(&Default::default()).unwrap().is_empty());

    // Round 2: ZERO new remote changes on Drive (`list_changes` is empty), yet deferred file retries & succeeds!
    let rep2 = sync.sync(&flaky, &cfg, false).await.unwrap();
    assert_eq!(rep2.discovered_remote_assets, 1);
    assert_eq!(engine.fetch_assets(&Default::default()).unwrap().len(), 1);
}

#[tokio::test]
async fn h2_path_based_folder_rename_rewrites_descendant_primary_and_secondary_bindings() {
    use charkle_core::sync::DriveSyncEngine;

    let tmp = tempdir().unwrap();
    let primary_dir = tmp.path().join("Primary");
    let secondary_dir = tmp.path().join("Secondary");
    let engine = LiveCharkleEngine::open(tmp.path().join("app")).unwrap();

    let mut primary = make_backend(DriveTransportMode::LocalOnly, true);
    primary.local_library_path = primary_dir.to_string_lossy().into_owned();
    let mut secondary = make_backend(DriveTransportMode::LocalOnly, false);
    let secondary_id = secondary.id;
    secondary.local_library_path = secondary_dir.to_string_lossy().into_owned();
    let cfg = DriveSyncConfig {
        mode: DriveTransportMode::LocalOnly,
        local_library_path: primary_dir.to_string_lossy().into_owned(),
        auto_sync_interval_seconds: 0,
        backends: vec![primary, secondary],
        ..DriveSyncConfig::default()
    };
    engine.save_sync_config(cfg).unwrap();

    let parent = engine.create_folder("Parent", None).unwrap();
    let child = engine.create_folder("Child", Some(parent.id)).unwrap();
    let asset = engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: test_png_bytes([30, 150, 220, 255]),
                suggested_name: "nested.png".to_string(),
                source_url: None,
            }],
            Some(child.id),
            None,
        )
        .await
        .unwrap()
        .remove(0);

    engine.sync_now().await.unwrap();
    assert!(primary_dir
        .join("Parent")
        .join("Child")
        .join("nested.png")
        .is_file());
    assert!(secondary_dir
        .join("Parent")
        .join("Child")
        .join("nested.png")
        .is_file());

    // Rename Parent -> ParentRenamed and sync again
    engine.rename_folder(parent.id, "ParentRenamed").unwrap();
    engine.sync_now().await.unwrap();

    assert!(primary_dir
        .join("ParentRenamed")
        .join("Child")
        .join("nested.png")
        .is_file());
    assert!(secondary_dir
        .join("ParentRenamed")
        .join("Child")
        .join("nested.png")
        .is_file());
    assert!(!primary_dir.join("Parent").exists());
    assert!(!secondary_dir.join("Parent").exists());

    // Descendant folder & child asset bindings MUST be rewritten to `ParentRenamed/Child/...`
    let updated_child = engine.database().folder(child.id).unwrap().unwrap();
    assert!(updated_child
        .drive_folder_id
        .as_deref()
        .is_some_and(|id| id.contains("ParentRenamed/Child")));
    let updated_asset = engine.fetch_asset(asset.id).unwrap().unwrap();
    assert!(updated_asset
        .drive_file_id
        .as_deref()
        .is_some_and(|id| id.contains("ParentRenamed/Child/nested.png")));

    // Secondary backend scoped remoteAssets map must also rewrite prefix
    let sec_assets_key =
        DriveSyncEngine::active_secondary_remote_assets_key(engine.database(), secondary_id);
    let sec_assets: HashMap<String, charkle_core::models::sync::SecondaryAssetBinding> = engine
        .database()
        .state(&sec_assets_key)
        .unwrap()
        .unwrap_or_default();
    assert!(sec_assets
        .get(&format_swift_uuid(&asset.id))
        .is_some_and(|b| b.id.contains("ParentRenamed/Child/nested.png")));

    // Next sync must produce 0 duplicates
    let rep = engine.sync_now().await.unwrap();
    assert_eq!(rep.discovered_remote_assets, 0);
    assert_eq!(engine.fetch_assets(&Default::default()).unwrap().len(), 1);
}

#[tokio::test]
async fn h3_primary_sync_publishes_folder_and_collision_renamed_asset_bindings_in_same_cycle() {
    use charkle_core::media::MediaPipeline;
    use charkle_core::sync::{DriveSyncEngine, InMemoryDriveTransport};
    use std::sync::Arc;

    let tmp = tempdir().unwrap();
    let cloud = Arc::new(InMemoryDriveTransport::new("h3@example.invalid", 100));
    let engine = LiveCharkleEngine::open(tmp.path().join("app")).unwrap();
    let sync = DriveSyncEngine::new(
        engine.database().clone(),
        MediaPipeline::new(tmp.path().join("app")).unwrap(),
    );
    let cfg = DriveSyncConfig {
        mode: DriveTransportMode::DirectApiWithGDirect,
        root_folder_name: "Charkle".to_string(),
        ..DriveSyncConfig::default()
    };

    // Create a brand-new folder and two distinct images sharing the exact same filename (forcing collision rename!)
    let folder = engine.create_folder("Posters", None).unwrap();
    let a1 = engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: test_png_bytes([250, 40, 40, 255]),
                suggested_name: "cover.png".to_string(),
                source_url: None,
            }],
            Some(folder.id),
            None,
        )
        .await
        .unwrap()
        .remove(0);
    let a2 = engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: test_png_bytes([40, 220, 40, 255]),
                suggested_name: "cover.png".to_string(),
                source_url: None,
            }],
            Some(folder.id),
            None,
        )
        .await
        .unwrap()
        .remove(0);

    // ONE sync cycle must publish folder binding AND both asset bindings (including the collision-renamed one)
    sync.sync(cloud.as_ref(), &cfg, false).await.unwrap();
    assert_eq!(
        engine.database().pending_op_count().unwrap(),
        0,
        "folder and collision-renamed asset binding ops must publish in the same sync cycle"
    );
    assert!(engine
        .database()
        .folder(folder.id)
        .unwrap()
        .unwrap()
        .drive_folder_id
        .is_some());
    assert!(engine
        .fetch_asset(a1.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .is_some());
    assert!(engine
        .fetch_asset(a2.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .is_some());
}

#[tokio::test]
async fn h4_secondary_backend_initialization_backfills_missing_cloud_thumbnails() {
    let tmp = tempdir().unwrap();
    let primary_dir = tmp.path().join("Primary");
    let secondary_dir = tmp.path().join("Secondary");
    let engine = LiveCharkleEngine::open(tmp.path().join("app")).unwrap();

    // 1. Primary-only sync clears dirty thumbnail projections
    let primary_cfg = DriveSyncConfig {
        mode: DriveTransportMode::LocalOnly,
        local_library_path: primary_dir.to_string_lossy().into_owned(),
        auto_sync_interval_seconds: 0,
        sync_thumbnails: true,
        ..DriveSyncConfig::default()
    };
    engine.save_sync_config(primary_cfg).unwrap();
    let asset = engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: test_png_bytes([90, 60, 210, 255]),
                suggested_name: "thumb_backfill.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    engine.sync_now().await.unwrap();

    let expected_thumb_name = format!("{}.jpg", format_swift_uuid(&asset.id).to_lowercase());
    assert!(primary_dir
        .join(".charkle")
        .join("thumbnails")
        .join(&expected_thumb_name)
        .is_file());

    // 2. Now attach a brand-new secondary backend (dirty thumbnail queue is already empty!)
    let mut primary = make_backend(DriveTransportMode::LocalOnly, true);
    primary.local_library_path = primary_dir.to_string_lossy().into_owned();
    let mut secondary = make_backend(DriveTransportMode::LocalOnly, false);
    secondary.local_library_path = secondary_dir.to_string_lossy().into_owned();
    let multi_cfg = DriveSyncConfig {
        mode: DriveTransportMode::LocalOnly,
        local_library_path: primary_dir.to_string_lossy().into_owned(),
        auto_sync_interval_seconds: 0,
        sync_thumbnails: true,
        backends: vec![primary, secondary],
        ..DriveSyncConfig::default()
    };
    engine.save_sync_config(multi_cfg).unwrap();
    engine.sync_now().await.unwrap();

    // Secondary backend MUST have backfilled the pre-existing thumbnail!
    assert!(
        secondary_dir
            .join(".charkle")
            .join("thumbnails")
            .join(&expected_thumb_name)
            .is_file(),
        "initializing a secondary replica must backfill missing cloud thumbnails"
    );
}

#[tokio::test]
async fn drive_zero_change_fast_path_and_m2_m4_m6_m7_interop_regressions() {
    use async_trait::async_trait;
    use charkle_core::agent::CharkleExternalAgentService;
    use charkle_core::db::search_text;
    use charkle_core::error::CoreResult;
    use charkle_core::media::MediaPipeline;
    use charkle_core::models::core::{
        AssetBatchPatch, SocialMediaAttachmentKind, SocialPostMetadata,
    };
    use charkle_core::models::sync::{DriveAccountInfo, DriveChangePage, RemoteDriveFile};
    use charkle_core::sync::{DriveSyncEngine, InMemoryDriveTransport, SyncExecutionOptions};
    use std::path::Path;
    use std::sync::atomic::{AtomicUsize, Ordering};
    use std::sync::Arc;

    // M2: MCP query_assets schema must advertise `ultrawide`, never `panoramic`
    let defs = CharkleExternalAgentService::mcp_tool_definitions();
    let defs_str = serde_json::to_string(&defs).unwrap();
    assert!(defs_str.contains("\"ultrawide\""));
    assert!(!defs_str.contains("\"panoramic\""));

    // M6: Douyin legacy video URLs in SocialPostMetadata::effective_attachments classify as Video
    let post: SocialPostMetadata = serde_json::from_value(serde_json::json!({
        "platform": "douyin",
        "authorName": "作者",
        "authorHandle": "",
        "bodyText": "",
        "originalURL": "https://www.douyin.com/video/123",
        "mediaURLs": [
            "https://v26-web.douyinvod.com/stream/12345",
            "https://www.douyin.com/aweme/v1/play/?video_id=abc"
        ],
        "hasVideo": true,
        "videoDurationSeconds": 15.0
    }))
    .unwrap();
    let atts = post.effective_attachments();
    assert_eq!(atts.len(), 2);
    assert!(atts
        .iter()
        .all(|a| a.kind == SocialMediaAttachmentKind::Video));

    // M7: Extended diacritic & NFD combining-mark folding matches Swift `.diacriticInsensitive`
    assert_eq!(
        search_text::normalize("Český Łódź Şehir"),
        "cesky lodz sehir"
    );
    assert_eq!(search_text::normalize("Cafe\u{0301}"), "cafe");

    // M4: Backend migration clears stale `drive_file_id` on trashed assets too
    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path().join("app")).unwrap();
    let asset = engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: test_png_bytes([12, 34, 56, 255]),
                suggested_name: "trashed.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    let mut bound = engine.fetch_asset(asset.id).unwrap().unwrap();
    bound.drive_file_id = Some("old-backend-drive-id".to_string());
    engine.database().put_asset(&bound).unwrap();
    engine
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![asset.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    engine
        .database()
        .requeue_library_for_backend_migration(true, false)
        .unwrap();
    let after_mig = engine.fetch_asset(asset.id).unwrap().unwrap();
    assert!(
        after_mig.drive_file_id.is_none(),
        "backend migration must clear stale drive_file_id on trashed assets too"
    );

    // Drive zero-change fast-path: warm & clean sync performs ONLY 1 `list_changes` call (0 `account_info` / `list_files`)
    struct CountingTransport {
        inner: Arc<InMemoryDriveTransport>,
        account_calls: AtomicUsize,
        list_files_calls: AtomicUsize,
        list_changes_calls: AtomicUsize,
    }

    #[async_trait]
    impl DriveTransport for CountingTransport {
        fn display_name(&self) -> &str {
            self.inner.display_name()
        }
        fn supports_global_change_feed_fast_path(&self) -> bool {
            self.inner.supports_global_change_feed_fast_path()
        }
        fn accepts_remote_id(&self, id: &str) -> bool {
            self.inner.accepts_remote_id(id)
        }
        async fn account_info(&self) -> CoreResult<DriveAccountInfo> {
            self.account_calls.fetch_add(1, Ordering::SeqCst);
            self.inner.account_info().await
        }
        async fn fetch_start_page_token(&self) -> CoreResult<String> {
            self.inner.fetch_start_page_token().await
        }
        async fn list_changes(&self, page_token: &str) -> CoreResult<DriveChangePage> {
            self.list_changes_calls.fetch_add(1, Ordering::SeqCst);
            self.inner.list_changes(page_token).await
        }
        async fn find_or_create_folder(
            &self,
            name: &str,
            parent_id: &str,
        ) -> CoreResult<RemoteDriveFile> {
            self.inner.find_or_create_folder(name, parent_id).await
        }
        async fn list_files(&self, folder_id: &str) -> CoreResult<Vec<RemoteDriveFile>> {
            self.list_files_calls.fetch_add(1, Ordering::SeqCst);
            self.inner.list_files(folder_id).await
        }
        async fn download_data(&self, file_id: &str) -> CoreResult<Vec<u8>> {
            self.inner.download_data(file_id).await
        }
        async fn download_file(&self, file_id: &str, destination: &Path) -> CoreResult<()> {
            self.inner.download_file(file_id, destination).await
        }
        async fn upload_data(
            &self,
            data: &[u8],
            name: &str,
            mime_type: &str,
            parent_id: &str,
            existing_file_id: Option<&str>,
        ) -> CoreResult<RemoteDriveFile> {
            self.inner
                .upload_data(data, name, mime_type, parent_id, existing_file_id)
                .await
        }
        async fn upload_file(
            &self,
            local_path: &Path,
            name: &str,
            mime_type: &str,
            parent_id: &str,
            existing_file_id: Option<&str>,
        ) -> CoreResult<RemoteDriveFile> {
            self.inner
                .upload_file(local_path, name, mime_type, parent_id, existing_file_id)
                .await
        }
        async fn move_file(
            &self,
            file_id: &str,
            from_parent_id: Option<&str>,
            to_parent_id: &str,
            new_name: Option<&str>,
        ) -> CoreResult<RemoteDriveFile> {
            self.inner
                .move_file(file_id, from_parent_id, to_parent_id, new_name)
                .await
        }
        async fn trash_file(&self, file_id: &str) -> CoreResult<()> {
            self.inner.trash_file(file_id).await
        }
    }

    let fp_dir = tempdir().unwrap();
    let fp_engine = LiveCharkleEngine::open(fp_dir.path()).unwrap();
    let sync = DriveSyncEngine::new(
        fp_engine.database().clone(),
        MediaPipeline::new(fp_dir.path()).unwrap(),
    );
    let cloud = Arc::new(InMemoryDriveTransport::new("fp@example.invalid", 100));
    let counted = CountingTransport {
        inner: Arc::clone(&cloud),
        account_calls: AtomicUsize::new(0),
        list_files_calls: AtomicUsize::new(0),
        list_changes_calls: AtomicUsize::new(0),
    };
    let cfg = DriveSyncConfig {
        mode: DriveTransportMode::DirectApiWithGDirect,
        root_folder_name: "Charkle".to_string(),
        ..DriveSyncConfig::default()
    };

    // Warm-up sync #1 creates `.charkle/manifest.json`; sync #2 settles the change token past it
    sync.sync(&counted, &cfg, false).await.unwrap();
    sync.sync(&counted, &cfg, false).await.unwrap();
    counted.account_calls.store(0, Ordering::SeqCst);
    counted.list_files_calls.store(0, Ordering::SeqCst);
    counted.list_changes_calls.store(0, Ordering::SeqCst);

    // Add an unrelated file outside Charkle root -> fast-path should STILL short-circuit in 1 request!
    let other_dir = cloud
        .find_or_create_folder("UnrelatedFolder", DRIVE_ROOT_ID)
        .await
        .unwrap();
    cloud
        .upload_data(b"hello", "outside.txt", "text/plain", &other_dir.id, None)
        .await
        .unwrap();

    let fast_rep = sync
        .sync_with_options(
            &counted,
            &cfg,
            false,
            SyncExecutionOptions {
                silent_until_activity: true,
                allow_fast_path_no_op: true,
                ..SyncExecutionOptions::default()
            },
        )
        .await
        .unwrap();
    assert_eq!(fast_rep.uploaded_ops, 0);
    assert_eq!(fast_rep.downloaded_ops, 0);
    assert_eq!(counted.list_changes_calls.load(Ordering::SeqCst), 1);
    assert_eq!(counted.account_calls.load(Ordering::SeqCst), 0);
    assert_eq!(counted.list_files_calls.load(Ordering::SeqCst), 0);
}

#[tokio::test]
async fn reconcile_non_projecting_ops_do_not_truncate_publishable_tail_or_strand_bindings() {
    use charkle_core::db::LibraryDatabase;
    use charkle_core::media::MediaPipeline;
    use charkle_core::models::core::FilterCriteria;
    use charkle_core::sync::InMemoryDriveTransport;
    use charkle_core::traits::{BasicVolumeMountInspector, InMemorySecretVault, NoopOcrProvider};
    use std::sync::Arc;

    let cloud = Arc::new(InMemoryDriveTransport::new("drive@example.invalid", 100));

    let dir_a = tempdir().unwrap();
    let db_a = Arc::new(LibraryDatabase::open(&dir_a.path().join("Library.sqlite3")).unwrap());
    let media_a = MediaPipeline::new(dir_a.path()).unwrap();
    let engine_a = LiveCharkleEngine::new(
        db_a,
        media_a,
        Arc::new(InMemorySecretVault::default()),
        Arc::new(NoopOcrProvider),
        Arc::new(BasicVolumeMountInspector),
        Some(cloud.clone()),
    );
    let cfg = DriveSyncConfig {
        mode: DriveTransportMode::DirectApiWithGDirect,
        root_folder_name: "Charkle".to_string(),
        auto_sync_interval_seconds: 120,
        ..DriveSyncConfig::default()
    };
    engine_a.save_sync_config(cfg.clone()).unwrap();

    // 1. Seed one already-synced asset so we can rename it remotely in Google Drive.
    let existing = engine_a
        .ingest(
            vec![CaptureInput::ImageData {
                data: test_png_bytes([10, 20, 30, 255]),
                suggested_name: "existing.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    engine_a.sync_now().await.unwrap();
    assert_eq!(engine_a.database().pending_op_count().unwrap(), 0);
    let existing_bound = engine_a.fetch_asset(existing.id).unwrap().unwrap();
    let existing_drive_id = existing_bound
        .drive_file_id
        .clone()
        .expect("synced asset must have drive_file_id");

    // 2. Simultaneously create 6 pending local assets AND mutate remote Google Drive directly:
    //    - Rename `existing.png` -> `renamed_remote.png` (triggers `apply_remote_location_updates_batch`)
    //    - Drop 3 brand-new images into `Charkle/Inbox/` (triggers `persist_remote_media_tx`)
    //    Both append `project_location: Some(false)` Asset ops AFTER `cutoff` and BEFORE
    //    `upload_physical` writes the 6 new assets' `driveFileID` bindings.
    let mut local_ids = Vec::new();
    for idx in 0..6u8 {
        let asset = engine_a
            .ingest(
                vec![CaptureInput::ImageData {
                    data: test_png_bytes([50 + idx * 20, 80, 140, 255]),
                    suggested_name: format!("local_{idx}.png"),
                    source_url: None,
                }],
                None,
                None,
            )
            .await
            .unwrap()
            .remove(0);
        local_ids.push(asset.id);
    }
    assert_eq!(engine_a.database().pending_op_count().unwrap(), 6);

    let root = cloud
        .find_or_create_folder("Charkle", DRIVE_ROOT_ID)
        .await
        .unwrap();
    let inbox = cloud
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    cloud
        .move_file(
            &existing_drive_id,
            Some(&inbox.id),
            &inbox.id,
            Some("renamed_remote.png"),
        )
        .await
        .unwrap();
    for idx in 0..3u8 {
        cloud
            .upload_data(
                &test_png_bytes([200, 40 + idx * 30, 60, 255]),
                &format!("remote_new_{idx}.png"),
                "image/png",
                &inbox.id,
                None,
            )
            .await
            .unwrap();
    }

    // 3. A SINGLE `sync_now()` must drain EVERY original op, EVERY reconcile op, AND EVERY
    //    upload binding — leaving 0 unsynced items instead of stranding a tail in `sync_ops`.
    let report = engine_a.sync_now().await.unwrap();
    assert_eq!(report.discovered_remote_assets, 3);
    assert_eq!(
        engine_a.database().pending_op_count().unwrap(),
        0,
        "reconcile non-projecting ops must not truncate publishable tail or strand upload bindings"
    );
    assert_eq!(engine_a.sync_status().await.pending_op_count, 0);

    for id in &local_ids {
        let fetched = engine_a.fetch_asset(*id).unwrap().unwrap();
        assert!(
            fetched.drive_file_id.is_some(),
            "every local asset must receive a bound drive_file_id"
        );
    }

    // 4. A fresh second device syncing from the same cloud sees all 10 assets cleanly.
    let dir_b = tempdir().unwrap();
    let db_b = Arc::new(LibraryDatabase::open(&dir_b.path().join("Library.sqlite3")).unwrap());
    let media_b = MediaPipeline::new(dir_b.path()).unwrap();
    let engine_b = LiveCharkleEngine::new(
        db_b,
        media_b,
        Arc::new(InMemorySecretVault::default()),
        Arc::new(NoopOcrProvider),
        Arc::new(BasicVolumeMountInspector),
        Some(cloud.clone()),
    );
    engine_b.save_sync_config(cfg).unwrap();
    engine_b.sync_now().await.unwrap();

    let all_b = engine_b.fetch_assets(&FilterCriteria::default()).unwrap();
    assert_eq!(all_b.len(), 10);
    assert_eq!(engine_b.database().pending_op_count().unwrap(), 0);
}

#[tokio::test]
async fn follow_up_drain_uploads_concurrent_projecting_asset_recorded_mid_upload() {
    use async_trait::async_trait;
    use charkle_core::db::LibraryDatabase;
    use charkle_core::error::CoreResult;
    use charkle_core::media::MediaPipeline;
    use charkle_core::models::core::FilterCriteria;
    use charkle_core::models::sync::{DriveAccountInfo, DriveChangePage, RemoteDriveFile};
    use charkle_core::sync::InMemoryDriveTransport;
    use charkle_core::traits::{BasicVolumeMountInspector, InMemorySecretVault, NoopOcrProvider};
    use std::path::Path;
    use std::sync::atomic::{AtomicBool, Ordering};
    use std::sync::{Arc, Mutex};

    struct MidUploadInjectingTransport {
        inner: Arc<InMemoryDriveTransport>,
        did_inject: AtomicBool,
        engine_slot: Arc<Mutex<Option<Arc<LiveCharkleEngine>>>>,
    }

    #[async_trait]
    impl DriveTransport for MidUploadInjectingTransport {
        fn display_name(&self) -> &str {
            self.inner.display_name()
        }
        fn supports_global_change_feed_fast_path(&self) -> bool {
            self.inner.supports_global_change_feed_fast_path()
        }
        fn accepts_remote_id(&self, id: &str) -> bool {
            self.inner.accepts_remote_id(id)
        }
        async fn account_info(&self) -> CoreResult<DriveAccountInfo> {
            self.inner.account_info().await
        }
        async fn fetch_start_page_token(&self) -> CoreResult<String> {
            self.inner.fetch_start_page_token().await
        }
        async fn list_changes(&self, page_token: &str) -> CoreResult<DriveChangePage> {
            self.inner.list_changes(page_token).await
        }
        async fn find_or_create_folder(
            &self,
            name: &str,
            parent_id: &str,
        ) -> CoreResult<RemoteDriveFile> {
            self.inner.find_or_create_folder(name, parent_id).await
        }
        async fn list_files(&self, folder_id: &str) -> CoreResult<Vec<RemoteDriveFile>> {
            self.inner.list_files(folder_id).await
        }
        async fn download_data(&self, file_id: &str) -> CoreResult<Vec<u8>> {
            self.inner.download_data(file_id).await
        }
        async fn download_file(&self, file_id: &str, destination: &Path) -> CoreResult<()> {
            self.inner.download_file(file_id, destination).await
        }
        async fn upload_data(
            &self,
            data: &[u8],
            name: &str,
            mime_type: &str,
            parent_id: &str,
            existing_file_id: Option<&str>,
        ) -> CoreResult<RemoteDriveFile> {
            self.inner
                .upload_data(data, name, mime_type, parent_id, existing_file_id)
                .await
        }
        async fn upload_file(
            &self,
            local_path: &Path,
            name: &str,
            mime_type: &str,
            parent_id: &str,
            existing_file_id: Option<&str>,
        ) -> CoreResult<RemoteDriveFile> {
            let uploaded = self
                .inner
                .upload_file(local_path, name, mime_type, parent_id, existing_file_id)
                .await?;
            // Simulate a user importing a new projecting image while pass 0 is mid-upload.
            if !self.did_inject.swap(true, Ordering::SeqCst) {
                let eng = self.engine_slot.lock().unwrap().clone();
                if let Some(engine) = eng {
                    engine
                        .ingest(
                            vec![CaptureInput::ImageData {
                                data: test_png_bytes([12, 220, 90, 255]),
                                suggested_name: "concurrent_mid_upload.png".to_string(),
                                source_url: None,
                            }],
                            None,
                            None,
                        )
                        .await
                        .unwrap();
                }
            }
            Ok(uploaded)
        }
        async fn move_file(
            &self,
            file_id: &str,
            from_parent_id: Option<&str>,
            to_parent_id: &str,
            new_name: Option<&str>,
        ) -> CoreResult<RemoteDriveFile> {
            self.inner
                .move_file(file_id, from_parent_id, to_parent_id, new_name)
                .await
        }
        async fn trash_file(&self, file_id: &str) -> CoreResult<()> {
            self.inner.trash_file(file_id).await
        }
    }

    let cloud = Arc::new(InMemoryDriveTransport::new("drain@example.invalid", 100));
    let engine_slot: Arc<Mutex<Option<Arc<LiveCharkleEngine>>>> = Arc::new(Mutex::new(None));
    let transport = Arc::new(MidUploadInjectingTransport {
        inner: Arc::clone(&cloud),
        did_inject: AtomicBool::new(false),
        engine_slot: Arc::clone(&engine_slot),
    });

    let dir = tempdir().unwrap();
    let db = Arc::new(LibraryDatabase::open(&dir.path().join("Library.sqlite3")).unwrap());
    let media = MediaPipeline::new(dir.path()).unwrap();
    let engine = Arc::new(LiveCharkleEngine::new(
        db,
        media,
        Arc::new(InMemorySecretVault::default()),
        Arc::new(NoopOcrProvider),
        Arc::new(BasicVolumeMountInspector),
        Some(transport),
    ));
    *engine_slot.lock().unwrap() = Some(Arc::clone(&engine));

    engine
        .save_sync_config(DriveSyncConfig {
            mode: DriveTransportMode::DirectApiWithGDirect,
            root_folder_name: "Charkle".to_string(),
            auto_sync_interval_seconds: 120,
            ..DriveSyncConfig::default()
        })
        .unwrap();

    engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: test_png_bytes([90, 40, 200, 255]),
                suggested_name: "initial_before_sync.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap();

    // A single `sync_now()` must run the follow-up drain pass so the concurrently ingested
    // asset is also uploaded and `pending_op_count` converges cleanly to 0.
    engine.sync_now().await.unwrap();
    assert_eq!(engine.database().pending_op_count().unwrap(), 0);
    let assets = engine.fetch_assets(&FilterCriteria::default()).unwrap();
    assert_eq!(assets.len(), 2);
    assert!(
        assets.iter().all(|a| a.drive_file_id.is_some()),
        "both initial and concurrently ingested assets must be physically uploaded and bound"
    );

    // Break reference cycle in test wrapper before drop
    *engine_slot.lock().unwrap() = None;
}

#[tokio::test]
async fn auto_sync_scheduler_drains_pending_ops_and_quiet_errors_preserve_idle_phase() {
    use async_trait::async_trait;
    use charkle_core::db::LibraryDatabase;
    use charkle_core::error::{CoreError, CoreResult};
    use charkle_core::media::MediaPipeline;
    use charkle_core::models::sync::{
        DriveAccountInfo, DriveChangePage, RemoteDriveFile, SyncPhase,
    };
    use charkle_core::sync::InMemoryDriveTransport;
    use charkle_core::traits::{BasicVolumeMountInspector, InMemorySecretVault, NoopOcrProvider};
    use std::path::Path;
    use std::sync::Arc;

    // 1. Periodic scheduler drains newly ingested ops automatically and stops when set to 0.
    let cloud = Arc::new(InMemoryDriveTransport::new("auto@example.invalid", 100));
    let dir = tempdir().unwrap();
    let db = Arc::new(LibraryDatabase::open(&dir.path().join("Library.sqlite3")).unwrap());
    let media = MediaPipeline::new(dir.path()).unwrap();
    let engine = Arc::new(LiveCharkleEngine::new(
        db,
        media,
        Arc::new(InMemorySecretVault::default()),
        Arc::new(NoopOcrProvider),
        Arc::new(BasicVolumeMountInspector),
        Some(cloud),
    ));

    engine
        .save_sync_config(DriveSyncConfig {
            mode: DriveTransportMode::DirectApiWithGDirect,
            root_folder_name: "Charkle".to_string(),
            auto_sync_interval_seconds: 1,
            ..DriveSyncConfig::default()
        })
        .unwrap();
    engine.refresh_auto_sync();

    let first = engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: test_png_bytes([30, 140, 220, 255]),
                suggested_name: "auto_synced.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    assert_eq!(engine.database().pending_op_count().unwrap(), 1);

    let mut drained = false;
    for _ in 0..40 {
        if engine.database().pending_op_count().unwrap() == 0 {
            drained = true;
            break;
        }
        tokio::time::sleep(std::time::Duration::from_millis(100)).await;
    }
    assert!(
        drained,
        "background auto-sync scheduler must automatically drain pending ops"
    );
    assert!(engine
        .fetch_asset(first.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .is_some());

    // Disable auto-sync (interval = 0) -> scheduler must stop cleanly and not sync new ops.
    engine
        .save_sync_config(DriveSyncConfig {
            mode: DriveTransportMode::DirectApiWithGDirect,
            root_folder_name: "Charkle".to_string(),
            auto_sync_interval_seconds: 0,
            ..DriveSyncConfig::default()
        })
        .unwrap();
    engine.refresh_auto_sync();

    engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: test_png_bytes([180, 30, 90, 255]),
                suggested_name: "manual_only.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap();
    tokio::time::sleep(std::time::Duration::from_millis(1300)).await;
    assert_eq!(
        engine.database().pending_op_count().unwrap(),
        1,
        "manual-only interval (0) must not trigger background auto-sync"
    );
    assert!(
        engine.sync_quietly_if_ready(true).await.unwrap().is_none(),
        "sync_quietly_if_ready(true) must skip when auto_sync_interval_seconds == 0"
    );

    // 2. Transient background failure in `sync_quietly_if_ready` must stay quiet (Idle, no red Error).
    struct OfflineTransport;

    #[async_trait]
    impl DriveTransport for OfflineTransport {
        fn display_name(&self) -> &str {
            "Offline"
        }
        async fn account_info(&self) -> CoreResult<DriveAccountInfo> {
            Err(CoreError::Http {
                status_code: 503,
                message: "simulated offline".to_string(),
            })
        }
        async fn find_or_create_folder(
            &self,
            _name: &str,
            _parent_id: &str,
        ) -> CoreResult<RemoteDriveFile> {
            Err(CoreError::Http {
                status_code: 503,
                message: "simulated offline".to_string(),
            })
        }
        async fn list_files(&self, _folder_id: &str) -> CoreResult<Vec<RemoteDriveFile>> {
            Err(CoreError::Http {
                status_code: 503,
                message: "simulated offline".to_string(),
            })
        }
        async fn download_data(&self, _file_id: &str) -> CoreResult<Vec<u8>> {
            Err(CoreError::Http {
                status_code: 503,
                message: "simulated offline".to_string(),
            })
        }
        async fn download_file(&self, _file_id: &str, _destination: &Path) -> CoreResult<()> {
            Err(CoreError::Http {
                status_code: 503,
                message: "simulated offline".to_string(),
            })
        }
        async fn upload_data(
            &self,
            _data: &[u8],
            _name: &str,
            _mime_type: &str,
            _parent_id: &str,
            _existing_file_id: Option<&str>,
        ) -> CoreResult<RemoteDriveFile> {
            Err(CoreError::Http {
                status_code: 503,
                message: "simulated offline".to_string(),
            })
        }
        async fn upload_file(
            &self,
            _local_path: &Path,
            _name: &str,
            _mime_type: &str,
            _parent_id: &str,
            _existing_file_id: Option<&str>,
        ) -> CoreResult<RemoteDriveFile> {
            Err(CoreError::Http {
                status_code: 503,
                message: "simulated offline".to_string(),
            })
        }
        async fn move_file(
            &self,
            _file_id: &str,
            _from_parent_id: Option<&str>,
            _to_parent_id: &str,
            _new_name: Option<&str>,
        ) -> CoreResult<RemoteDriveFile> {
            Err(CoreError::Http {
                status_code: 503,
                message: "simulated offline".to_string(),
            })
        }
        async fn trash_file(&self, _file_id: &str) -> CoreResult<()> {
            Err(CoreError::Http {
                status_code: 503,
                message: "simulated offline".to_string(),
            })
        }
        async fn fetch_start_page_token(&self) -> CoreResult<String> {
            Err(CoreError::Http {
                status_code: 503,
                message: "simulated offline".to_string(),
            })
        }
        async fn list_changes(&self, _page_token: &str) -> CoreResult<DriveChangePage> {
            Err(CoreError::Http {
                status_code: 503,
                message: "simulated offline".to_string(),
            })
        }
    }

    let off_dir = tempdir().unwrap();
    let off_db = Arc::new(LibraryDatabase::open(&off_dir.path().join("Library.sqlite3")).unwrap());
    let off_media = MediaPipeline::new(off_dir.path()).unwrap();
    let off_engine = LiveCharkleEngine::new(
        off_db,
        off_media,
        Arc::new(InMemorySecretVault::default()),
        Arc::new(NoopOcrProvider),
        Arc::new(BasicVolumeMountInspector),
        Some(Arc::new(OfflineTransport)),
    );
    off_engine
        .save_sync_config(DriveSyncConfig {
            mode: DriveTransportMode::DirectApiWithGDirect,
            root_folder_name: "Charkle".to_string(),
            auto_sync_interval_seconds: 120,
            ..DriveSyncConfig::default()
        })
        .unwrap();

    let quiet_res = off_engine.sync_quietly_if_ready(true).await.unwrap();
    assert!(quiet_res.is_none());
    let st = off_engine.sync_status().await;
    assert_eq!(st.phase, SyncPhase::Idle);
    assert!(st.last_error.is_none());
}
