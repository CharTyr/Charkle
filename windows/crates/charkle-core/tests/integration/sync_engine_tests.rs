//! Multi-device `DriveSyncEngine`, transports, Windows filename sanitization,
//! WebDAV XML parsing, Google PKCE OAuth, lossless two-way `StorageMigration`,
//! and `LiveCharkleEngine` end-to-end integration tests.

use std::path::Path;
use std::sync::Arc;

use charkle_core::db::LibraryDatabase;
use charkle_core::engine::{EngineEvent, LiveCharkleEngine};
use charkle_core::error::CoreError;
use charkle_core::media::MediaPipeline;
use charkle_core::models::core::{AssetBatchPatch, FolderAssignment};
use charkle_core::models::media::CaptureInput;
use charkle_core::models::moodboard::{
    BoardConnector, BoardNode, BoardNodeKind, BoardRect, ConnectorAnchor, ConnectorStyle,
    InkStroke, InkStrokePoint, MoodboardDocument, NoteStyle,
};
use charkle_core::models::sync::{DriveSyncConfig, DriveTransportMode};
use charkle_core::sync::{
    sanitize_windows_filename, DriveSyncEngine, DriveTransport, GoogleOAuthClient,
    GoogleOAuthClientConfig, InMemoryDriveTransport, LocalFolderTransport, MountedVolumeTransport,
    WebDAVTransport,
};
use charkle_core::traits::{
    BasicVolumeMountInspector, InMemorySecretVault, NoopOcrProvider, VolumeMountInspector,
};
use chrono::Utc;
use image::{DynamicImage, ImageFormat, Rgba, RgbaImage};
use tempfile::tempdir;
use url::Url;
use uuid::Uuid;

fn sample_png(color: [u8; 4]) -> Vec<u8> {
    let img = RgbaImage::from_pixel(120, 90, Rgba(color));
    let mut cursor = std::io::Cursor::new(Vec::new());
    DynamicImage::ImageRgba8(img)
        .write_to(&mut cursor, ImageFormat::Png)
        .unwrap();
    cursor.into_inner()
}

fn make_device_engine(dir: &Path, transport: Arc<dyn DriveTransport>) -> LiveCharkleEngine {
    std::fs::create_dir_all(dir).unwrap();
    let db = Arc::new(LibraryDatabase::open(&dir.join("Library.sqlite3")).unwrap());
    let media = MediaPipeline::new(dir).unwrap();
    let engine = LiveCharkleEngine::new(
        db,
        media,
        Arc::new(InMemorySecretVault::new()),
        Arc::new(NoopOcrProvider),
        Arc::new(BasicVolumeMountInspector),
        Some(transport),
    );
    let cfg = DriveSyncConfig {
        mode: DriveTransportMode::DirectApiWithGDirect,
        root_folder_name: "Charkle".to_string(),
        ..DriveSyncConfig::default()
    };
    engine.save_sync_config(cfg).unwrap();
    engine
}

#[tokio::test]
async fn two_devices_converge_tags_concurrent_board_edits_renames_and_permanent_deletes() {
    let tmp = tempdir().unwrap();
    let cloud = Arc::new(InMemoryDriveTransport::default());

    let dev_a = make_device_engine(&tmp.path().join("dev_a"), cloud.clone());
    let dev_b = make_device_engine(&tmp.path().join("dev_b"), cloud.clone());

    // Device A ingests an image, adds tags, creates a folder & Moodboard, and syncs up
    let folder = dev_a.create_folder("References", None).unwrap();
    let assets = dev_a
        .ingest(
            vec![CaptureInput::ImageData {
                data: sample_png([42, 96, 224, 255]),
                suggested_name: "cobalt-study.png".to_string(),
                source_url: None,
            }],
            Some(folder.id),
            None,
        )
        .await
        .unwrap();
    let asset_id = assets[0].id;
    dev_a
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![asset_id],
            add_tags: vec!["blue".to_string(), "draft".to_string()],
            rating: Some(4),
            ..AssetBatchPatch::default()
        })
        .unwrap();

    let mut board = MoodboardDocument::new("Shared Moodboard");
    let node_a_id = Uuid::new_v4();
    board.nodes.push(BoardNode {
        id: node_a_id,
        kind: BoardNodeKind::AssetRef {
            asset_id,
            crop: None,
            weight: 1,
            autoplay_loop: false,
        },
        frame: BoardRect::new(10.0, 10.0, 200.0, 150.0),
        z_index: 0,
        rotation_degrees: 0.0,
        flip_horizontal: false,
        flip_vertical: false,
        is_locked: false,
        editorial_order: 0,
        updated_at: Utc::now(),
    });
    let board = dev_a.save_board(&board).unwrap();

    let rep_a1 = dev_a.sync_now().await.unwrap();
    assert!(rep_a1.uploaded_ops > 0);

    // Device B syncs down and sees folder, asset, tags, and board
    let rep_b1 = dev_b.sync_now().await.unwrap();
    assert!(rep_b1.downloaded_ops > 0);
    let b_asset = dev_b.fetch_asset(asset_id).unwrap().expect("asset on B");
    assert_eq!(b_asset.folder_id, Some(folder.id));
    assert_eq!(b_asset.tags, vec!["blue", "draft"]);
    assert_eq!(b_asset.rating, 4);
    assert!(dev_b.fetch_board(board.id).unwrap().is_some());

    // CONCURRENT EDIT 1: Tag tombstones + Board disjoint node/connector/stroke edits
    // Device A removes "draft" and adds "approved", plus adds a Note node and Connector
    dev_a
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![asset_id],
            add_tags: vec!["approved".to_string()],
            remove_tags: vec!["draft".to_string()],
            ..AssetBatchPatch::default()
        })
        .unwrap();
    let mut board_a = dev_a.fetch_board(board.id).unwrap().unwrap();
    let note_a_id = Uuid::new_v4();
    board_a.nodes.push(BoardNode {
        id: note_a_id,
        kind: BoardNodeKind::Note {
            title: Some("From A".to_string()),
            text: "Lighting note".to_string(),
            style: NoteStyle::Warm,
            font_size: 14.0,
        },
        frame: BoardRect::new(260.0, 20.0, 180.0, 100.0),
        z_index: 1,
        rotation_degrees: 0.0,
        flip_horizontal: false,
        flip_vertical: false,
        is_locked: false,
        editorial_order: 1,
        updated_at: Utc::now(),
    });
    board_a.connectors.push(BoardConnector {
        id: Uuid::new_v4(),
        from_node_id: note_a_id,
        from_anchor: ConnectorAnchor::Leading,
        from_normalized_point: None,
        to_node_id: node_a_id,
        to_anchor: ConnectorAnchor::Trailing,
        to_normalized_point: None,
        label: Some("ref".to_string()),
        color_hex: "#E05A47".to_string(),
        style: ConnectorStyle::Curved,
        dashed: false,
        updated_at: Utc::now(),
    });
    dev_a.save_board(&board_a).unwrap();

    // Device B concurrently adds "editorial" tag + a separate InkStroke on the same board
    dev_b
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![asset_id],
            add_tags: vec!["editorial".to_string()],
            ..AssetBatchPatch::default()
        })
        .unwrap();
    let mut board_b = dev_b.fetch_board(board.id).unwrap().unwrap();
    let stroke_b_id = Uuid::new_v4();
    board_b.ink_strokes.push(InkStroke {
        id: stroke_b_id,
        points: vec![
            InkStrokePoint {
                x: 5.0,
                y: 5.0,
                pressure: 0.5,
            },
            InkStrokePoint {
                x: 50.0,
                y: 40.0,
                pressure: 0.8,
            },
        ],
        color_hex: "#2A60E0".to_string(),
        line_width: 3.0,
        opacity: 0.9,
        z_index: 1000,
        created_at: Utc::now(),
    });
    dev_b.save_board(&board_b).unwrap();

    // Sync A -> Sync B -> Sync A: both devices must converge identically!
    dev_a.sync_now().await.unwrap();
    dev_b.sync_now().await.unwrap();
    dev_a.sync_now().await.unwrap();

    let final_a = dev_a.fetch_asset(asset_id).unwrap().unwrap();
    let final_b = dev_b.fetch_asset(asset_id).unwrap().unwrap();
    assert_eq!(final_a.tags, vec!["approved", "blue", "editorial"]);
    assert_eq!(final_b.tags, final_a.tags);

    let merged_board_a = dev_a.fetch_board(board.id).unwrap().unwrap();
    let merged_board_b = dev_b.fetch_board(board.id).unwrap().unwrap();
    assert_eq!(merged_board_a.nodes.len(), 2);
    assert_eq!(merged_board_a.connectors.len(), 1);
    assert_eq!(merged_board_a.ink_strokes.len(), 1);
    assert_eq!(merged_board_b.nodes.len(), 2);
    assert_eq!(merged_board_b.connectors.len(), 1);
    assert_eq!(merged_board_b.ink_strokes.len(), 1);
    assert_eq!(merged_board_b.ink_strokes[0].id, stroke_b_id);

    // REMOTE RENAME & MOVE TRACKING by `driveFileID` directly on cloud transport
    let drive_id = final_a.drive_file_id.clone().expect("bound driveFileID");
    let root_entries = cloud.list_files("root").await.unwrap();
    let charkle_root = root_entries.iter().find(|f| f.name == "Charkle").unwrap();
    let inbox = cloud
        .list_files(&charkle_root.id)
        .await
        .unwrap()
        .into_iter()
        .find(|f| f.name == "Inbox")
        .unwrap();
    cloud
        .move_file(&drive_id, None, &inbox.id, Some("renamed-on-drive.png"))
        .await
        .unwrap();

    let rep_rename = dev_a.sync_now().await.unwrap();
    assert!(rep_rename.reconciled_renames >= 1);
    let renamed_a = dev_a.fetch_asset(asset_id).unwrap().unwrap();
    assert_eq!(renamed_a.file_name, "renamed-on-drive.png");
    assert_eq!(renamed_a.folder_id, None); // moved into Inbox
    assert_eq!(renamed_a.rating, 4); // preserved user metadata!
    assert_eq!(renamed_a.tags, vec!["approved", "blue", "editorial"]);

    // PERMANENT DELETION TOMBSTONE: prevents respawn across devices
    dev_a
        .update_assets(&charkle_core::models::core::AssetBatchPatch {
            asset_ids: vec![asset_id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    dev_a.permanently_delete_assets(&[asset_id]).unwrap();
    dev_a.sync_now().await.unwrap();
    dev_b.sync_now().await.unwrap();
    assert!(dev_a.fetch_asset(asset_id).unwrap().is_none());
    assert!(dev_b.fetch_asset(asset_id).unwrap().is_none());
    // Syncing again must NOT resurrect deleted asset
    dev_b.sync_now().await.unwrap();
    assert!(dev_b.fetch_asset(asset_id).unwrap().is_none());
}

#[test]
fn windows_filename_sanitization_handles_illegal_chars_trailing_dots_and_reserved_names() {
    assert_eq!(sanitize_windows_filename(".charkle"), ".charkle");
    assert_eq!(
        sanitize_windows_filename("Hero: Light/Shadow? <2026>*.png"),
        "Hero_ Light_Shadow_ _2026__.png"
    );
    assert_eq!(sanitize_windows_filename("trailing...   "), "trailing");
    assert_eq!(sanitize_windows_filename("CON"), "_CON");
    assert_eq!(sanitize_windows_filename("nul.png"), "_nul.png");
    assert_eq!(sanitize_windows_filename("COM1.txt"), "_COM1.txt");
    assert_eq!(sanitize_windows_filename("lpt9.jpg"), "_lpt9.jpg");
    assert_eq!(sanitize_windows_filename("..."), "_file");
}

struct MockMountInspector {
    available: bool,
}
impl VolumeMountInspector for MockMountInspector {
    fn is_mount_available(&self, _path: &Path) -> bool {
        self.available
    }
}

#[tokio::test]
async fn mounted_volume_transport_respects_volume_mount_inspector() {
    let tmp = tempdir().unwrap();
    let offline = MountedVolumeTransport::new(
        tmp.path(),
        Arc::new(MockMountInspector { available: false }),
    );
    let err = offline.account_info().await.unwrap_err();
    assert!(matches!(err, CoreError::MountPathUnavailable(_)));

    let online =
        MountedVolumeTransport::new(tmp.path(), Arc::new(MockMountInspector { available: true }));
    let info = online.account_info().await.unwrap();
    assert_eq!(info.source, "Mounted Drive");
    assert!(online.is_mounted_volume());
    let created = online
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    assert!(created.id.starts_with("mounted-path:"));
}

#[test]
fn webdav_propfind_xml_parser_handles_mixed_namespaces_and_https_policy() {
    // Reject remote plain HTTP; allow localhost HTTP and remote HTTPS
    assert!(WebDAVTransport::new("http://dav.example.com/dav/", "u", "p", "/Charkle").is_err());
    assert!(WebDAVTransport::new("http://127.0.0.1:8080/dav/", "u", "p", "/Charkle").is_ok());
    assert!(WebDAVTransport::new("https://dav.example.com/dav/", "u", "p", "/Charkle").is_ok());

    let xml = br#"<?xml version="1.0" encoding="utf-8"?>
    <d:multistatus xmlns:d="DAV:">
      <d:response>
        <d:href>/dav/Charkle/Inbox/</d:href>
        <d:propstat>
          <d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
        </d:propstat>
      </d:response>
      <d:response>
        <d:href>/dav/Charkle/Inbox/Poster%20Study.png</d:href>
        <d:propstat>
          <d:prop>
            <d:resourcetype/>
            <d:getcontentlength>4096</d:getcontentlength>
            <d:getlastmodified>Wed, 21 Oct 2026 07:28:00 GMT</d:getlastmodified>
            <d:getcontenttype>image/png</d:getcontenttype>
          </d:prop>
        </d:propstat>
      </d:response>
      <d:response>
        <d:href>/dav/Charkle/Inbox/SubFolder/</d:href>
        <d:propstat>
          <d:prop><d:resourcetype><d:collection/></d:resourcetype></d:prop>
        </d:propstat>
      </d:response>
    </d:multistatus>"#;

    let base = Url::parse("https://dav.example.com/dav/").unwrap();
    let items =
        WebDAVTransport::parse_propfind_response(xml, &base, "Charkle/Inbox", "Charkle/Inbox")
            .expect("parse PROPFIND");
    assert_eq!(items.len(), 2);
    let poster = items.iter().find(|i| i.name == "Poster Study.png").unwrap();
    assert!(!poster.is_folder());
    assert_eq!(poster.size, Some(4096));
    assert_eq!(poster.mime_type, "image/png");
    let sub = items.iter().find(|i| i.name == "SubFolder").unwrap();
    assert!(sub.is_folder());
}

#[tokio::test]
async fn google_oauth_pkce_s256_and_client_secret_json_validation() {
    let verifier = GoogleOAuthClient::generate_code_verifier();
    assert!(verifier.len() >= 43);
    let challenge = GoogleOAuthClient::code_challenge_s256(&verifier);
    assert_eq!(challenge.len(), 43);
    assert!(!challenge.contains('='));

    let valid_json = br#"{
      "installed": {
        "client_id": "123456.apps.googleusercontent.com",
        "client_secret": "GOCSPX-test-secret",
        "auth_uri": "https://accounts.google.com/o/oauth2/v2/auth",
        "token_uri": "https://oauth2.googleapis.com/token"
      }
    }"#;
    let parsed = GoogleOAuthClientConfig::parse_client_secret_json(valid_json).unwrap();
    assert_eq!(parsed.client_id, "123456.apps.googleusercontent.com");
    assert_eq!(parsed.client_secret, "GOCSPX-test-secret");

    // Reject untrusted OAuth hosts
    let spoofed = br#"{
      "installed": {
        "client_id": "123456.apps.googleusercontent.com",
        "auth_uri": "https://evil.example.com/auth",
        "token_uri": "https://oauth2.googleapis.com/token"
      }
    }"#;
    assert!(GoogleOAuthClientConfig::parse_client_secret_json(spoofed).is_err());

    let vault = Arc::new(InMemorySecretVault::new());
    let client = GoogleOAuthClient::new(vault);
    client.save_client_config(&parsed).await.unwrap();
    assert_eq!(client.stored_config().await.unwrap(), Some(parsed));
}

#[tokio::test]
async fn lossless_two_way_storage_migration_between_drive_and_local_folder() {
    let tmp = tempdir().unwrap();
    let engine_dir = tmp.path().join("engine");
    let local_mirror_parent = tmp.path().join("local_mirror_root");
    let local_library_dir = local_mirror_parent.join("Charkle");

    let cloud_a = Arc::new(InMemoryDriveTransport::new("user@example.invalid", 100));
    let engine = LiveCharkleEngine::open(&engine_dir).unwrap();
    let drive_cfg = DriveSyncConfig {
        mode: DriveTransportMode::DirectApiWithGDirect,
        root_folder_name: "Charkle".to_string(),
        ..DriveSyncConfig::default()
    };
    engine.save_sync_config(drive_cfg).unwrap();

    // Populate folder + asset + moodboard and sync to Cloud A
    let folder = engine.create_folder("Studio: Shots?", None).unwrap();
    let ingested = engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: sample_png([217, 56, 41, 255]),
                suggested_name: "CON.png".to_string(),
                source_url: None,
            }],
            Some(folder.id),
            None,
        )
        .await
        .unwrap();
    let asset = &ingested[0];
    let mut board = MoodboardDocument::new("Migration Board");
    board.nodes.push(BoardNode {
        id: Uuid::new_v4(),
        kind: BoardNodeKind::AssetRef {
            asset_id: asset.id,
            crop: None,
            weight: 1,
            autoplay_loop: false,
        },
        frame: BoardRect::new(0.0, 0.0, 200.0, 200.0),
        z_index: 0,
        rotation_degrees: 0.0,
        flip_horizontal: false,
        flip_vertical: false,
        is_locked: false,
        editorial_order: 0,
        updated_at: Utc::now(),
    });
    engine.save_board(&board).unwrap();

    engine
        .sync_with_transport(cloud_a.as_ref(), false)
        .await
        .unwrap();

    // Simulate cache eviction of original before migration so migration MUST download it first!
    let bound_asset = engine.fetch_asset(asset.id).unwrap().unwrap();
    let orig_path = engine.cached_original_path(&bound_asset).unwrap();
    std::fs::remove_file(&orig_path).unwrap();
    assert!(engine.cached_original_path(&bound_asset).is_none());

    // Migrate Cloud A -> Local Folder (with Windows filename sanitization for `Studio: Shots?` & `CON.png`)
    let local_cfg = DriveSyncConfig {
        mode: DriveTransportMode::LocalOnly,
        local_library_path: local_library_dir.to_string_lossy().into_owned(),
        ..DriveSyncConfig::default()
    };
    let local_transport = LocalFolderTransport::new(&local_mirror_parent);
    let report1 = engine
        .migrate_storage(
            local_cfg,
            None,
            Some(cloud_a.as_ref()),
            Some(&local_transport),
        )
        .await
        .unwrap();
    assert_eq!(report1.downloaded_originals, 1);
    assert_eq!(report1.migrated_assets, 1);
    assert_eq!(report1.migrated_folders, 1);
    assert_eq!(report1.migrated_boards, 1);

    // Verify sanitized Windows disk paths exist inside local mirror AND `.charkle/manifest.json` was written
    assert!(local_library_dir
        .join(".charkle")
        .join("manifest.json")
        .is_file());
    assert!(local_library_dir
        .join("Studio_ Shots_")
        .join("_CON.png")
        .is_file());

    // Migrate Local Folder -> fresh Cloud B and verify a brand-new second device restores everything!
    let cloud_b = Arc::new(InMemoryDriveTransport::new("user2@example.invalid", 100));
    let drive_b_cfg = DriveSyncConfig {
        mode: DriveTransportMode::DirectApiWithGDirect,
        root_folder_name: "Charkle".to_string(),
        ..DriveSyncConfig::default()
    };
    let report2 = engine
        .migrate_storage(drive_b_cfg.clone(), None, None, Some(cloud_b.as_ref()))
        .await
        .unwrap();
    assert_eq!(report2.migrated_assets, 1);
    assert_eq!(report2.migrated_boards, 1);

    // Brand-new Device 2 connects to Cloud B and syncs cleanly
    let device2_dir = tmp.path().join("device2");
    let db2 = Arc::new(LibraryDatabase::open(&device2_dir.join("Library.sqlite3")).unwrap());
    let media2 = MediaPipeline::new(&device2_dir).unwrap();
    let sync2 = DriveSyncEngine::new(Arc::clone(&db2), media2);
    let rep2 = sync2
        .sync(cloud_b.as_ref(), &drive_b_cfg, false)
        .await
        .unwrap();
    assert!(rep2.downloaded_ops > 0);
    assert!(db2.asset(asset.id).unwrap().is_some());
    assert!(db2.board(board.id).unwrap().is_some());
}

#[tokio::test]
async fn live_engine_broadcasts_events_and_handles_batch_patch_and_folder_ops() {
    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path().join("app")).unwrap();
    let mut rx = engine.subscribe_events();

    let f_parent = engine.create_folder("Projects", None).unwrap();
    let f_child = engine.create_folder("Brand", Some(f_parent.id)).unwrap();
    assert!(matches!(rx.try_recv(), Ok(EngineEvent::LibraryChanged)));
    assert!(matches!(rx.try_recv(), Ok(EngineEvent::LibraryChanged)));

    let ingested = engine
        .ingest(
            vec![CaptureInput::ColorSwatch {
                hex: "#10B981".to_string(),
                title: Some("Emerald".to_string()),
            }],
            Some(f_child.id),
            None,
        )
        .await
        .unwrap();
    let aid = ingested[0].id;
    assert!(matches!(rx.try_recv(), Ok(EngineEvent::LibraryChanged)));

    let patched = engine
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![aid],
            title: Some("Emerald Primary".to_string()),
            notes: Some("Primary accent".to_string()),
            rating: Some(5),
            add_tags: vec!["green".to_string()],
            folder_assignment: FolderAssignment::Inbox,
            pinned_offline: Some(true),
            ..AssetBatchPatch::default()
        })
        .unwrap();
    assert_eq!(patched[0].title, "Emerald Primary");
    assert_eq!(patched[0].folder_id, None);
    assert!(patched[0].pinned_offline);
    assert_eq!(engine.inbox_count().unwrap(), 1);

    // Deleting parent folder with `trash_contents = false` reparents `f_child` to root
    engine.delete_folder(f_parent.id, false).unwrap();
    let remaining = engine.fetch_folders().unwrap();
    assert_eq!(remaining.len(), 1);
    assert_eq!(remaining[0].id, f_child.id);
    assert_eq!(remaining[0].parent_id, None);
}

#[tokio::test]
async fn cloud_sync_ignores_stale_local_path_ids_and_downloads_remote_thumbnails() {
    use charkle_core::models::media::ThumbnailTier;
    use charkle_core::models::sync::SyncOperationChange;

    let tmp = tempdir().unwrap();
    let cloud = Arc::new(InMemoryDriveTransport::new("cloud@example.invalid", 200));
    let drive_cfg = DriveSyncConfig {
        mode: DriveTransportMode::DirectApiWithGDirect,
        root_folder_name: "Charkle".to_string(),
        sync_thumbnails: true,
        ..DriveSyncConfig::default()
    };

    // Device 1 uploads one real asset + its `.charkle/thumbnails/<uuid>.jpg`
    let dev1 = make_device_engine(&tmp.path().join("dev1"), cloud.clone());
    let created = dev1
        .ingest(
            vec![CaptureInput::ImageData {
                data: sample_png([240, 80, 70, 255]),
                suggested_name: "poster.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap();
    let asset = created[0].clone();
    dev1.sync_now().await.unwrap();

    // Device 2 previously had a local-folder sync leaving a slash-path delete op + folder path ID
    let dev2_dir = tmp.path().join("dev2");
    let db2 = Arc::new(LibraryDatabase::open(&dev2_dir.join("Library.sqlite3")).unwrap());
    let media2 = MediaPipeline::new(&dev2_dir).unwrap();
    let mut stale_folder = charkle_core::models::core::FolderRecord::new("Typography", None);
    stale_folder.drive_folder_id = Some("Charkle/Typography".to_string());
    db2.upsert_folder(&stale_folder).unwrap();
    db2.record(
        SyncOperationChange::DeleteAsset {
            id: uuid::Uuid::new_v4(),
            drive_id: Some("Charkle/Typography/Serif Typography Poster.png".to_string()),
        },
        true,
    )
    .unwrap();

    // Syncing Device 2 against opaque-ID cloud must ignore the slash-path ID and fetch thumbnails!
    let sync2 = DriveSyncEngine::new(Arc::clone(&db2), media2.clone());
    let report = sync2.sync(cloud.as_ref(), &drive_cfg, false).await.unwrap();

    assert!(report.downloaded_ops > 0);
    assert!(report.downloaded_thumbnails >= 1);
    assert!(report.has_visible_library_changes());
    assert!(db2.asset(asset.id).unwrap().is_some());
    assert!(
        media2
            .thumbnail_url(asset.id, ThumbnailTier::Grid520)
            .is_some(),
        "remote thumbnail must be cached on disk after sync"
    );
}

#[tokio::test]
async fn fast_initial_sync_emits_progressive_metadata_then_thumbnails_newest_first() {
    use std::sync::Mutex as StdMutex;

    use charkle_core::models::media::ThumbnailTier;
    use charkle_core::sync::SyncProgressiveEvent;

    let tmp = tempdir().unwrap();
    let cloud = Arc::new(InMemoryDriveTransport::new("fast@example.invalid", 300));
    let drive_cfg = DriveSyncConfig {
        mode: DriveTransportMode::DirectApiWithGDirect,
        root_folder_name: "Charkle".to_string(),
        sync_thumbnails: true,
        ..DriveSyncConfig::default()
    };

    // Device 1 creates 3 assets with distinct creation order and syncs to cloud
    let dev1 = make_device_engine(&tmp.path().join("dev1"), cloud.clone());
    let mut created_ids = Vec::new();
    for idx in 0..3u8 {
        let created = dev1
            .ingest(
                vec![CaptureInput::ImageData {
                    data: sample_png([40 + idx * 60, 120, 200, 255]),
                    suggested_name: format!("card-{idx}.png"),
                    source_url: None,
                }],
                None,
                None,
            )
            .await
            .unwrap();
        created_ids.push(created[0].id);
        tokio::time::sleep(std::time::Duration::from_millis(15)).await;
    }
    dev1.sync_now().await.unwrap();

    // Fresh Device 2 records progressive events while bootstrapping
    let dev2_dir = tmp.path().join("dev2");
    let db2 = Arc::new(LibraryDatabase::open(&dev2_dir.join("Library.sqlite3")).unwrap());
    let media2 = MediaPipeline::new(&dev2_dir).unwrap();
    let recorded: Arc<StdMutex<Vec<String>>> = Arc::new(StdMutex::new(Vec::new()));
    let recorded_cb = Arc::clone(&recorded);
    let sync2 = DriveSyncEngine::with_callbacks(
        Arc::clone(&db2),
        media2.clone(),
        Arc::new(|_| {}),
        Arc::new(move |evt| {
            let mut guard = recorded_cb.lock().unwrap();
            match evt {
                SyncProgressiveEvent::Metadata { .. } => guard.push("metadata".to_string()),
                SyncProgressiveEvent::Thumbnails { asset_ids } => {
                    guard.push(format!("thumbnails:{}", asset_ids.len()));
                }
            }
        }),
    );

    let report = sync2.sync(cloud.as_ref(), &drive_cfg, false).await.unwrap();
    assert!(report.downloaded_ops > 0);
    assert_eq!(report.downloaded_thumbnails, 3);
    for id in &created_ids {
        assert!(media2.thumbnail_url(*id, ThumbnailTier::Grid520).is_some());
    }

    let events = recorded.lock().unwrap().clone();
    assert!(
        events.len() >= 2,
        "expected progressive metadata and thumbnail events, got {events:?}"
    );
    assert_eq!(events[0], "metadata");
    assert!(events.iter().any(|e| e.starts_with("thumbnails:")));
}

#[tokio::test]
async fn fresh_install_never_resurrects_deleted_items() {
    use charkle_core::models::core::FilterCriteria;

    let tmp = tempdir().unwrap();
    let cloud = Arc::new(InMemoryDriveTransport::default());

    // Force Creator deviceID ("ffff...") > Deleter deviceID ("0000...") to test out-of-order cross-device replay!
    let creator_dir = tmp.path().join("creator");
    let deleter_dir = tmp.path().join("deleter");
    let creator = make_device_engine(&creator_dir, cloud.clone());
    let deleter = make_device_engine(&deleter_dir, cloud.clone());
    creator
        .database()
        .set_state(
            "deviceID",
            Some(&"ffffffffffffffffffffffffffffffff".to_string()),
        )
        .unwrap();
    deleter
        .database()
        .set_state(
            "deviceID",
            Some(&"00000000000000000000000000000000".to_string()),
        )
        .unwrap();

    // 1. Creator creates nested folders Parent/Child, GhostFolder, and 4 distinct assets
    let parent = creator.create_folder("Parent", None).unwrap();
    let child = creator.create_folder("Child", Some(parent.id)).unwrap();
    let orphan_folder = creator.create_folder("GhostFolder", None).unwrap();

    let keep = creator
        .ingest(
            vec![CaptureInput::ImageData {
                data: sample_png([46, 111, 149, 255]),
                suggested_name: "keep.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    let perm_del = creator
        .ingest(
            vec![CaptureInput::ImageData {
                data: sample_png([184, 74, 57, 255]),
                suggested_name: "perm-del.png".to_string(),
                source_url: None,
            }],
            Some(child.id),
            None,
        )
        .await
        .unwrap()
        .remove(0);
    let soft_trash = creator
        .ingest(
            vec![CaptureInput::ImageData {
                data: sample_png([77, 124, 91, 255]),
                suggested_name: "soft-trash.png".to_string(),
                source_url: None,
            }],
            Some(child.id),
            None,
        )
        .await
        .unwrap()
        .remove(0);
    let leftover_payload = sample_png([158, 119, 64, 255]);
    let leftover_asset = creator
        .ingest(
            vec![CaptureInput::ImageData {
                data: leftover_payload.clone(),
                suggested_name: "leftover-del.png".to_string(),
                source_url: None,
            }],
            Some(orphan_folder.id),
            None,
        )
        .await
        .unwrap()
        .remove(0);
    creator.sync_now().await.unwrap();

    let leftover_remote_file_id = creator
        .fetch_asset(leftover_asset.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .expect("leftover bound driveFileID");
    let orphan_remote_folder_id = creator
        .fetch_folders()
        .unwrap()
        .into_iter()
        .find(|f| f.id == orphan_folder.id)
        .unwrap()
        .drive_folder_id
        .expect("orphan bound driveFolderID");
    assert!(!leftover_remote_file_id.is_empty());
    assert!(!orphan_remote_folder_id.is_empty());

    // 2. Deleter pulls everything, then deletes nested folders, permanently deletes perm_del + leftover_asset,
    //    and soft-trashes soft_trash (moving it to Inbox).
    deleter.sync_now().await.unwrap();
    deleter
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![soft_trash.id],
            folder_assignment: FolderAssignment::Inbox,
            is_trashed: Some(true),
            ..AssetBatchPatch::default()
        })
        .unwrap();
    deleter
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![perm_del.id, leftover_asset.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    deleter
        .permanently_delete_assets(&[perm_del.id, leftover_asset.id])
        .unwrap();
    deleter.delete_folder(child.id, false).unwrap();
    deleter.delete_folder(parent.id, false).unwrap();
    deleter.delete_folder(orphan_folder.id, false).unwrap();
    deleter.sync_now().await.unwrap();

    // Verify deepest-first physical deletion removed Parent, Child, and GhostFolder from Drive!
    let root = cloud
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let root_children_after_delete = cloud.list_files(&root.id).await.unwrap();
    assert!(!root_children_after_delete
        .iter()
        .any(|f| f.name == "Parent"));
    assert!(!root_children_after_delete
        .iter()
        .any(|f| f.name == "GhostFolder"));

    // 3. Simulate a legacy/403/network-glitch leftover deleted folder & deleted file STILL sitting on Drive
    let ghost_dir_still_on_drive = cloud
        .find_or_create_folder("GhostFolder", &root.id)
        .await
        .unwrap();
    cloud
        .upload_data(
            &leftover_payload,
            "leftover-del.png",
            "image/png",
            &ghost_dir_still_on_drive.id,
            None,
        )
        .await
        .unwrap();

    // 4. Fresh Install (Device C) connects to Drive and syncs!
    let fresh = make_device_engine(&tmp.path().join("fresh_install"), cloud.clone());
    let fresh_report = fresh.sync_now().await.unwrap();

    // Verify ZERO deleted folders resurrected and ZERO permanently deleted assets resurrected!
    assert!(fresh.fetch_folders().unwrap().is_empty());

    let fresh_live = fresh
        .fetch_assets(&FilterCriteria {
            include_trashed: false,
            ..FilterCriteria::default()
        })
        .unwrap();
    assert_eq!(
        fresh_live.iter().map(|a| a.id).collect::<Vec<_>>(),
        vec![keep.id]
    );

    let fresh_trashed = fresh
        .fetch_assets(&FilterCriteria {
            only_trashed: true,
            ..FilterCriteria::default()
        })
        .unwrap();
    assert_eq!(
        fresh_trashed.iter().map(|a| a.id).collect::<Vec<_>>(),
        vec![soft_trash.id]
    );

    // Verify self-healing cleaned up leftover file & empty GhostFolder on Drive and pushed zero resurrection ops
    let root_children_after_fresh = cloud.list_files(&root.id).await.unwrap();
    assert!(!root_children_after_fresh
        .iter()
        .any(|f| f.name == "GhostFolder"));
    assert_eq!(fresh_report.discovered_remote_assets, 0);
    assert_eq!(fresh_report.uploaded_ops, 0);

    // A second sync stays completely steady (idempotent)
    let second_report = fresh.sync_now().await.unwrap();
    assert_eq!(second_report.discovered_remote_assets, 0);
    assert_eq!(second_report.uploaded_ops, 0);
}

#[tokio::test]
async fn fresh_install_handles_nil_drive_id_deletions_and_unbound_trashed() {
    use charkle_core::models::core::FilterCriteria;
    use charkle_core::models::sync::{SyncLogLine, SyncOperation};
    use charkle_core::wire::swift_codec::{canonical_json_bytes, format_ops_shard_file_name};

    let tmp = tempdir().unwrap();
    let cloud = Arc::new(InMemoryDriveTransport::default());

    let root = cloud
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let inbox = cloud
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    let stale_folder = cloud
        .find_or_create_folder("MountedDeleted", &root.id)
        .await
        .unwrap();
    assert!(!inbox.id.is_empty());

    // Pre-place two physical files on Drive (as if uploaded via gdirectMount where ops lack Google Drive IDs)
    let deleted_png = sample_png([170, 51, 68, 255]);
    let trashed_png = sample_png([51, 102, 153, 255]);
    cloud
        .upload_data(
            &deleted_png,
            "mounted-del.png",
            "image/png",
            &stale_folder.id,
            None,
        )
        .await
        .unwrap();
    cloud
        .upload_data(
            &trashed_png,
            "mounted-trash.png",
            "image/png",
            &stale_folder.id,
            None,
        )
        .await
        .unwrap();

    // Device A writes ops with driveFileID == None & driveFolderID == None, permanently deletes
    // mounted-del.png, soft-trashes mounted-trash.png (moving to Inbox), and deletes MountedDeleted.
    let dev_a = make_device_engine(&tmp.path().join("dev_a"), cloud.clone());
    let folder_a = dev_a.create_folder("MountedDeleted", None).unwrap();
    let imported = dev_a
        .ingest(
            vec![
                CaptureInput::ImageData {
                    data: deleted_png,
                    suggested_name: "mounted-del.png".to_string(),
                    source_url: None,
                },
                CaptureInput::ImageData {
                    data: trashed_png,
                    suggested_name: "mounted-trash.png".to_string(),
                    source_url: None,
                },
            ],
            Some(folder_a.id),
            None,
        )
        .await
        .unwrap();
    let del_asset = &imported[0];
    let trash_asset = &imported[1];
    dev_a
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![trash_asset.id],
            folder_assignment: FolderAssignment::Inbox,
            is_trashed: Some(true),
            ..AssetBatchPatch::default()
        })
        .unwrap();
    dev_a
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![del_asset.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    dev_a.permanently_delete_assets(&[del_asset.id]).unwrap();
    dev_a.delete_folder(folder_a.id, false).unwrap();

    // Push ONLY the ops shard directly (simulating a mount device whose remote delete didn't run on Drive)
    let meta = cloud
        .find_or_create_folder(".charkle", &root.id)
        .await
        .unwrap();
    let ops_dir = cloud.find_or_create_folder("ops", &meta.id).await.unwrap();
    let dev_id = dev_a.database().device_id().unwrap();
    let pending_ops = dev_a.database().pending_ops::<SyncOperation>(500).unwrap();
    let mut bytes = Vec::new();
    for (seq, op) in &pending_ops {
        bytes.extend_from_slice(
            &canonical_json_bytes(&SyncLogLine {
                seq: *seq,
                operation: op.clone(),
            })
            .unwrap(),
        );
        bytes.push(b'\n');
    }
    let last_seq = pending_ops.last().unwrap().0;
    let shard_name = format_ops_shard_file_name(&dev_id, last_seq);
    cloud
        .upload_data(
            &bytes,
            &shard_name,
            "application/x-ndjson",
            &ops_dir.id,
            None,
        )
        .await
        .unwrap();

    // Fresh install (Device B) connects via Direct API
    let dev_b = make_device_engine(&tmp.path().join("dev_b"), cloud.clone());
    dev_b.sync_now().await.unwrap();

    // 1. Deleted folder must NOT be resurrected
    assert!(dev_b.fetch_folders().unwrap().is_empty());
    // 2. Permanently deleted asset must NOT be resurrected AND soft-trashed asset must NOT duplicate into live gallery
    let live_b = dev_b
        .fetch_assets(&FilterCriteria {
            include_trashed: false,
            ..FilterCriteria::default()
        })
        .unwrap();
    assert!(live_b.is_empty());
    let trashed_b = dev_b
        .fetch_assets(&FilterCriteria {
            only_trashed: true,
            ..FilterCriteria::default()
        })
        .unwrap();
    assert_eq!(trashed_b.len(), 1);
    assert_eq!(trashed_b[0].id, trash_asset.id);
    assert!(trashed_b[0].is_trashed);
}

#[tokio::test]
async fn icloud_drive_transport_roundtrip_and_path_id_prefix() {
    use charkle_core::sync::{ICloudDriveTransport, ICLOUD_PATH_ID_PREFIX};

    let tmp = tempdir().unwrap();
    let transport = ICloudDriveTransport::new(tmp.path(), "Charkle", None);
    let account = transport.account_info().await.unwrap();
    assert_eq!(account.source, "iCloud Drive");
    assert!(transport.is_icloud_drive());
    assert!(transport.is_path_based_transport());

    let root = transport
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let sub = transport
        .find_or_create_folder("References", &root.id)
        .await
        .unwrap();
    assert!(sub.is_folder());
    assert!(sub.id.starts_with(ICLOUD_PATH_ID_PREFIX));

    let payload = b"hello-icloud-charkle".to_vec();
    let uploaded = transport
        .upload_data(&payload, "note.txt", "text/plain", &sub.id, None)
        .await
        .unwrap();
    assert!(uploaded.id.starts_with(ICLOUD_PATH_ID_PREFIX));
    assert!(transport.accepts_remote_id(&uploaded.id));
    assert!(!transport.accepts_remote_id("mounted-path:Charkle/note.txt"));

    let downloaded = transport.download_data(&uploaded.id).await.unwrap();
    assert_eq!(downloaded, payload);

    let listed = transport.list_files(&sub.id).await.unwrap();
    assert!(listed.iter().any(|f| f.name == "note.txt"));

    let moved = transport
        .move_file(&uploaded.id, Some(&sub.id), &root.id, Some("renamed.txt"))
        .await
        .unwrap();
    assert_eq!(moved.name, "renamed.txt");
    assert_eq!(transport.download_data(&moved.id).await.unwrap(), payload);

    transport.trash_file(&moved.id).await.unwrap();
    let after_trash = transport.list_files(&root.id).await.unwrap();
    assert!(!after_trash.iter().any(|f| f.name == "renamed.txt"));
}

#[test]
fn drive_sync_config_backwards_compatible_decode_and_sync_primary() {
    use charkle_core::models::sync::SyncBackendProfile;

    let legacy_json = r#"{"mode":"directAPIWithGDirect","rootFolderName":"StudioLib"}"#;
    let decoded: DriveSyncConfig = serde_json::from_str(legacy_json).unwrap();
    assert_eq!(decoded.mode, DriveTransportMode::DirectApiWithGDirect);
    let resolved = decoded.resolved_backends();
    assert_eq!(resolved.len(), 1);
    assert_eq!(resolved[0].id, SyncBackendProfile::LEGACY_PRIMARY_ID);
    assert!(resolved[0].is_primary);

    let mut icloud_profile = SyncBackendProfile::new(DriveTransportMode::ICloudDrive);
    icloud_profile.name = "iCloud Drive".to_string();
    icloud_profile.is_enabled = true;
    icloud_profile.is_primary = false;
    icloud_profile.icloud_folder_name = "Charkle".to_string();

    let mut multi = decoded;
    multi.backends = vec![resolved[0].clone(), icloud_profile];
    multi.synchronize_primary_fields();
    assert_eq!(multi.enabled_backends().len(), 2);
    assert_eq!(multi.enabled_cloud_backends().len(), 2);
    assert!(multi
        .active_storage_location_summary()
        .contains("2 个同步后端"));

    let encoded = serde_json::to_string(&multi).unwrap();
    let roundtripped: DriveSyncConfig = serde_json::from_str(&encoded).unwrap();
    assert_eq!(roundtripped.backends.len(), 2);
    assert!(roundtripped
        .backends
        .iter()
        .any(|b| b.mode == DriveTransportMode::ICloudDrive));
}

#[tokio::test]
async fn simultaneous_multi_backend_sync_local_primary_and_icloud_secondary() {
    use charkle_core::models::sync::SyncBackendProfile;
    use charkle_core::sync::ICLOUD_PATH_ID_PREFIX;

    let tmp = tempdir().unwrap();
    let app_dir = tmp.path().join("app_support");
    let primary_dir = tmp.path().join("primary_local");
    let icloud_dir = tmp.path().join("secondary_icloud");
    let sample_dir = tmp.path().join("sample_input");
    std::fs::create_dir_all(&app_dir).unwrap();
    std::fs::create_dir_all(&primary_dir).unwrap();
    std::fs::create_dir_all(&icloud_dir).unwrap();
    std::fs::create_dir_all(&sample_dir).unwrap();

    let engine = LiveCharkleEngine::open(&app_dir).unwrap();

    let mut primary_profile = SyncBackendProfile::new(DriveTransportMode::LocalOnly);
    primary_profile.id = SyncBackendProfile::LEGACY_PRIMARY_ID;
    primary_profile.name = "本地主库".to_string();
    primary_profile.is_enabled = true;
    primary_profile.is_primary = true;
    primary_profile.local_library_path = primary_dir
        .join("CharklePrimary")
        .to_string_lossy()
        .into_owned();

    let mut icloud_profile = SyncBackendProfile::new(DriveTransportMode::ICloudDrive);
    icloud_profile.name = "iCloud Drive".to_string();
    icloud_profile.is_enabled = true;
    icloud_profile.is_primary = false;
    icloud_profile.icloud_folder_name = "CharkleICloud".to_string();
    icloud_profile.icloud_custom_folder_path = icloud_dir
        .join("CharkleICloud")
        .to_string_lossy()
        .into_owned();

    let mut config = DriveSyncConfig {
        auto_sync_interval_seconds: 0,
        sync_thumbnails: true,
        sync_embeddings: false,
        backends: vec![primary_profile, icloud_profile],
        ..DriveSyncConfig::default()
    };
    config.synchronize_primary_fields();
    engine.save_sync_config(config).unwrap();

    let folder = engine.create_folder("Editorial", None).unwrap();
    let png_path = sample_dir.join("poster.png");
    std::fs::write(&png_path, sample_png([48, 92, 180, 255])).unwrap();
    let imported = engine
        .ingest(
            vec![CaptureInput::FilePath(png_path)],
            Some(folder.id),
            None,
        )
        .await
        .unwrap();
    assert_eq!(imported.len(), 1);

    let report = engine.sync_now().await.unwrap();
    assert!(report.uploaded_ops > 0);

    let status = engine.sync_status().await;
    assert_eq!(status.backend_statuses.len(), 2);
    assert!(status
        .backend_statuses
        .iter()
        .all(|s| s.last_synced_at.is_some() && s.last_error.is_none()));

    // Verify BOTH primary local folder AND secondary iCloud folder received folder + original + .charkle ops!
    let primary_asset_file = primary_dir
        .join("CharklePrimary")
        .join("Editorial")
        .join("poster.png");
    let icloud_asset_file = icloud_dir
        .join("CharkleICloud")
        .join("Editorial")
        .join("poster.png");
    let icloud_ops_dir = icloud_dir
        .join("CharkleICloud")
        .join(".charkle")
        .join("ops");
    assert!(
        primary_asset_file.exists(),
        "primary local asset file should exist"
    );
    assert!(
        icloud_asset_file.exists(),
        "secondary iCloud asset file should exist"
    );
    let ops_count = std::fs::read_dir(&icloud_ops_dir)
        .unwrap()
        .filter_map(Result::ok)
        .count();
    assert!(
        ops_count > 0,
        "secondary iCloud .charkle/ops should contain shards"
    );

    // Verify primary asset's drive_file_id remained bound to primary (not clobbered by secondary iCloud path)
    let reloaded = engine.fetch_asset(imported[0].id).unwrap().unwrap();
    assert!(
        !reloaded
            .drive_file_id
            .as_deref()
            .unwrap_or("")
            .starts_with(ICLOUD_PATH_ID_PREFIX),
        "primary drive_file_id must not be clobbered by secondary iCloud path"
    );

    // Permanently delete asset & folder and sync again: verify BOTH primary AND secondary remove them cleanly!
    engine
        .update_assets(&charkle_core::models::core::AssetBatchPatch {
            asset_ids: vec![imported[0].id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    engine.permanently_delete_assets(&[imported[0].id]).unwrap();
    engine.delete_folder(folder.id, false).unwrap();
    engine.sync_now().await.unwrap();

    assert!(!primary_asset_file.exists());
    assert!(!icloud_asset_file.exists());
    assert!(!primary_dir
        .join("CharklePrimary")
        .join("Editorial")
        .exists());
    assert!(!icloud_dir.join("CharkleICloud").join("Editorial").exists());
}

#[tokio::test]
async fn icloud_reused_path_after_deletion_ingests_new_file_without_trashing_it() {
    use charkle_core::models::core::FilterCriteria;
    use charkle_core::models::sync::SyncBackendProfile;

    let dir = tempdir().unwrap();
    let icloud_root = dir.path().join("CharkleReuse");
    std::fs::create_dir_all(&icloud_root).unwrap();

    let engine = LiveCharkleEngine::open(dir.path().join("app")).unwrap();
    let mut profile = SyncBackendProfile::new(DriveTransportMode::ICloudDrive);
    profile.id = SyncBackendProfile::LEGACY_PRIMARY_ID;
    profile.name = "iCloud".to_string();
    profile.is_enabled = true;
    profile.is_primary = true;
    profile.icloud_folder_name = "CharkleReuse".to_string();
    profile.icloud_custom_folder_path = icloud_root.to_string_lossy().into_owned();
    let mut cfg = DriveSyncConfig {
        auto_sync_interval_seconds: 0,
        sync_thumbnails: true,
        sync_embeddings: false,
        backends: vec![profile],
        ..DriveSyncConfig::default()
    };
    cfg.synchronize_primary_fields();
    engine.save_sync_config(cfg).unwrap();

    // 1. Place first image at Inbox/reused.png and sync into library
    let inbox_dir = icloud_root.join("Inbox");
    std::fs::create_dir_all(&inbox_dir).unwrap();
    let reused_file = inbox_dir.join("reused.png");
    std::fs::write(&reused_file, sample_png([220, 40, 40, 255])).unwrap();

    let first_sync = engine.sync_now().await.unwrap();
    assert_eq!(first_sync.discovered_remote_assets, 1);
    let initial_assets = engine.fetch_assets(&FilterCriteria::default()).unwrap();
    assert_eq!(initial_assets.len(), 1);
    let old_id = initial_assets[0].id;

    // 2. Permanently delete old asset and sync (removes remote file & writes deleted.drive marker)
    engine
        .update_assets(&charkle_core::models::core::AssetBatchPatch {
            asset_ids: vec![old_id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    engine.permanently_delete_assets(&[old_id]).unwrap();
    engine.sync_now().await.unwrap();
    assert!(
        !reused_file.exists(),
        "remote file should be deleted after permanent delete sync"
    );

    // 3. One clean sync pass while absent clears stale path-based deleted.drive marker
    engine.sync_now().await.unwrap();

    // 4. User creates a brand-new image with DIFFERENT content at the exact same path
    std::fs::write(&reused_file, sample_png([40, 180, 90, 255])).unwrap();

    let reuse_sync = engine.sync_now().await.unwrap();
    assert_eq!(
        reuse_sync.discovered_remote_assets, 1,
        "new file at reused iCloud path must be discovered instead of skipped or trashed"
    );
    assert!(
        reused_file.exists(),
        "new file at reused iCloud path must NOT be silently deleted"
    );
    let after_assets = engine.fetch_assets(&FilterCriteria::default()).unwrap();
    assert_eq!(after_assets.len(), 1);
    assert_ne!(after_assets[0].id, old_id);
}

#[tokio::test]
async fn multi_backend_defers_projection_clearing_and_remote_grid520_invalidates_preview1400() {
    use charkle_core::models::media::CaptureInput;
    use charkle_core::models::moodboard::MoodboardDocument;
    use charkle_core::models::sync::SyncBackendProfile;

    let dir = tempdir().unwrap();
    let primary_root = dir.path().join("PrimaryLib");
    let secondary_root = dir.path().join("SecondaryLib");
    std::fs::create_dir_all(&primary_root).unwrap();
    std::fs::create_dir_all(&secondary_root).unwrap();

    let engine = LiveCharkleEngine::open(dir.path().join("app")).unwrap();
    let mut primary_profile = SyncBackendProfile::new(DriveTransportMode::LocalOnly);
    primary_profile.id = SyncBackendProfile::LEGACY_PRIMARY_ID;
    primary_profile.name = "Primary".to_string();
    primary_profile.is_enabled = true;
    primary_profile.is_primary = true;
    primary_profile.local_library_path = primary_root.to_string_lossy().into_owned();

    let mut secondary_profile = SyncBackendProfile::new(DriveTransportMode::ICloudDrive);
    secondary_profile.name = "Secondary".to_string();
    secondary_profile.is_enabled = true;
    secondary_profile.is_primary = false;
    secondary_profile.icloud_folder_name = "SecondaryLib".to_string();
    secondary_profile.icloud_custom_folder_path = secondary_root.to_string_lossy().into_owned();

    let mut cfg = DriveSyncConfig {
        auto_sync_interval_seconds: 0,
        sync_thumbnails: true,
        sync_embeddings: false,
        backends: vec![primary_profile, secondary_profile],
        ..DriveSyncConfig::default()
    };
    cfg.synchronize_primary_fields();
    engine.save_sync_config(cfg).unwrap();

    // Create an asset + board so BOTH projection.boards and projection.thumbnails are dirty
    let src_img = dir.path().join("hero.png");
    std::fs::write(&src_img, sample_png([60, 120, 210, 255])).unwrap();
    let imported = engine
        .ingest(vec![CaptureInput::FilePath(src_img)], None, None)
        .await
        .unwrap();
    let asset_id = imported[0].id;
    let board = engine
        .save_board(&MoodboardDocument::new("Dual Board"))
        .unwrap();

    engine.sync_now().await.unwrap();

    let board_file = format!("{}.json", board.id.to_string().to_lowercase());
    let thumb_file = format!("{}.jpg", asset_id.to_string().to_lowercase());
    assert!(
        primary_root
            .join(".charkle/boards")
            .join(&board_file)
            .exists(),
        "primary backend must receive board projection"
    );
    assert!(
        secondary_root
            .join(".charkle/boards")
            .join(&board_file)
            .exists(),
        "secondary backend must ALSO receive board projection (not cleared early by primary)"
    );
    assert!(
        secondary_root
            .join(".charkle/thumbnails")
            .join(&thumb_file)
            .exists(),
        "secondary backend must ALSO receive thumbnail projection"
    );

    // Seed a local Preview1400 file, then overwrite remote Grid520 with new bytes on primary
    let preview_path = engine.media().thumbnail_path(
        asset_id,
        charkle_core::models::media::ThumbnailTier::Preview1400,
    );
    std::fs::write(&preview_path, b"stale-preview-1400").unwrap();
    assert!(preview_path.exists());

    let remote_thumb_path = primary_root.join(".charkle/thumbnails").join(&thumb_file);
    std::thread::sleep(std::time::Duration::from_millis(1100));
    std::fs::write(&remote_thumb_path, sample_png([250, 180, 15, 255])).unwrap();

    engine.sync_now().await.unwrap();
    assert!(
        !preview_path.exists(),
        "downloading an updated remote Grid520 must remove stale local Preview1400"
    );
}
