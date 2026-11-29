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
