//! Cross-platform §7.1 Core integration test suite for:
//! - Readable originals layout (`Originals/<UUID>/<storageFileName>`), legacy fallback & migration
//! - Win32 disk-component mapping separated from logical synced `fileName`
//! - External-edit refresh, 15s self-write suppression, verified-state memoization, Save As protection
//! - Double-click routing, title-to-file rename & remote rename/move collision resolution
//! - Content replacement across all media kinds (primary & secondary), pending-content protection,
//!   divergent content conflict capture, version-stack draining, second-round upload & download retry
//! - Shared `LocalImportTransfer` movable-source filtering, SHA-256 verification & partial folders.

use std::collections::HashSet;
use std::fs::{self, File};
use std::path::Path;
use std::sync::{Arc, Mutex};
use std::time::{Duration as StdDuration, SystemTime, UNIX_EPOCH};

use async_trait::async_trait;
use chrono::{Duration, Local, Utc};
use image::{DynamicImage, ImageFormat, Rgba, RgbaImage};
use tempfile::tempdir;
use uuid::Uuid;

use charkle_core::db::LibraryDatabase;
use charkle_core::engine::{LiveCharkleEngine, OriginalFileState};
use charkle_core::error::{CoreError, CoreResult};
use charkle_core::import::{LocalImportSurface, LocalImportTransfer};
use charkle_core::media::MediaPipeline;
use charkle_core::models::core::{
    windows_disk_storage_file_name, AssetBatchPatch, AssetRecord, AssetRichMetadata,
    AssetVersionStackMetadata, FilterCriteria, LocalImportMode, MediaKind,
};
use charkle_core::models::media::{CaptureInput, ThumbnailTier};
use charkle_core::models::sync::{
    DriveAccountInfo, DriveChangePage, DriveSyncConfig, DriveTransportMode, RemoteDriveFile,
    SyncBackendProfile, SyncContentConflict,
};
use charkle_core::sync::{DriveTransport, InMemoryDriveTransport};
use charkle_core::traits::{BasicVolumeMountInspector, InMemorySecretVault, NoopOcrProvider};
use charkle_core::wire::swift_codec::format_swift_uuid;

fn make_png(w: u32, h: u32, rgba: [u8; 4]) -> Vec<u8> {
    let img = RgbaImage::from_pixel(w, h, Rgba(rgba));
    let mut out = Vec::new();
    DynamicImage::ImageRgba8(img)
        .write_to(&mut std::io::Cursor::new(&mut out), ImageFormat::Png)
        .unwrap();
    out
}

fn make_engine_with_transport(
    dir: &Path,
    transport: Option<Arc<dyn DriveTransport>>,
) -> LiveCharkleEngine {
    fs::create_dir_all(dir).unwrap();
    let db = Arc::new(LibraryDatabase::open(&dir.join("Library.sqlite3")).unwrap());
    let media = MediaPipeline::new(dir).unwrap();
    LiveCharkleEngine::new(
        db,
        media,
        Arc::new(InMemorySecretVault::default()),
        Arc::new(NoopOcrProvider),
        Arc::new(BasicVolumeMountInspector),
        transport,
    )
}

fn cloud_sync_config() -> DriveSyncConfig {
    DriveSyncConfig {
        mode: DriveTransportMode::DirectApiWithGDirect,
        root_folder_name: "Charkle".to_string(),
        auto_sync_interval_seconds: 0,
        sync_thumbnails: true,
        sync_embeddings: false,
        ..DriveSyncConfig::default()
    }
}

fn set_mtime(path: &Path, time: SystemTime) {
    let f = File::options().write(true).open(path).unwrap();
    f.set_modified(time).unwrap();
}

async fn write_content_and_record(
    bytes: &[u8],
    path: &Path,
    asset_id: Uuid,
    engine: &LiveCharkleEngine,
) -> AssetRecord {
    fs::write(path, bytes).unwrap();
    let digest = MediaPipeline::digests(path).unwrap();
    let mut asset = engine.fetch_asset(asset_id).unwrap().unwrap();
    asset.content_hash = digest.sha256;
    asset.file_size_bytes = digest.bytes;
    engine.database().save_asset_locally(&asset, true).unwrap()
}

struct FailingDownloadTransport {
    inner: Arc<InMemoryDriveTransport>,
    fail_download_id: Mutex<Option<String>>,
}

#[async_trait]
impl DriveTransport for FailingDownloadTransport {
    fn display_name(&self) -> &str {
        self.inner.display_name()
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
        if self.fail_download_id.lock().unwrap().as_deref() == Some(file_id) {
            return Err(CoreError::Http {
                status_code: 503,
                message: "temporary".to_string(),
            });
        }
        self.inner.download_data(file_id).await
    }

    async fn download_file(&self, file_id: &str, destination: &Path) -> CoreResult<()> {
        if self.fail_download_id.lock().unwrap().as_deref() == Some(file_id) {
            return Err(CoreError::Http {
                status_code: 503,
                message: "temporary".to_string(),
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

#[test]
fn readable_originals_storage_names_ignored_candidates_and_win32_mapping() {
    // Swift ReadableOriginalsLayoutTests.storageNames parity
    assert_eq!(
        MediaPipeline::storage_file_name("  ..a/b:c\\d\te.PdF  "),
        "a-b-c-d-e.PdF"
    );
    assert_eq!(MediaPipeline::storage_file_name("  ...  "), "Original");
    assert_eq!(MediaPipeline::storage_file_name("...PDF"), "Original.PDF");
    let long_name = format!("{}.PnG", "稿".repeat(150));
    let bounded = MediaPipeline::storage_file_name(&long_name);
    assert!(bounded.len() <= 255);
    assert_eq!(bounded, format!("{}.PnG", "稿".repeat(83)));

    // Win32 local disk mapping separates OS constraints from synced logical fileName
    assert_eq!(windows_disk_storage_file_name("CON.txt", 140), "_CON.txt");
    assert_eq!(windows_disk_storage_file_name("nul", 140), "_nul");
    assert_eq!(
        windows_disk_storage_file_name("draft<1>|?.md", 140),
        "draft-1---.md"
    );
    assert_eq!(
        windows_disk_storage_file_name("trailing. .docx", 140),
        "trailing.docx"
    );
    let win_long = windows_disk_storage_file_name(&long_name, 64);
    assert!(win_long.encode_utf16().count() <= 64);
    assert!(win_long.ends_with(".PnG"));

    // Swift ReadableOriginalsLayoutTests.ignoredCandidates parity
    for ignored in [
        "",
        ".hidden",
        ".~lock.notes",
        ".sb-notes",
        "~$x.docx",
        "notes~",
        "notes.TMP",
        "notes.swp",
        "Notes.docx.sb-6b7f1446-t2Wdhu",
    ] {
        assert!(
            !MediaPipeline::is_original_candidate(ignored),
            "expected `{ignored}` to be rejected"
        );
    }
    assert!(MediaPipeline::is_original_candidate("Notes.docx"));

    // Watcher path mapping on both POSIX and Windows paths
    let id = Uuid::new_v4();
    let id_str = format_swift_uuid(&id);
    let posix_root = Path::new("/Library/Originals");
    assert_eq!(
        MediaPipeline::original_edit_asset_id(
            Path::new(&format!("/Library/Originals/{id_str}/Notes.docx")),
            posix_root
        ),
        Some(id)
    );
    assert_eq!(
        MediaPipeline::original_edit_asset_id(
            Path::new(&format!(
                r"\\?\C:\Users\Alice\Originals\{id_str}\Notes.docx"
            )),
            Path::new(r"C:\Users\Alice\Originals")
        ),
        Some(id)
    );
    for bad in [
        "/Library/Originals".to_string(),
        format!("/Library/Originals/{id_str}"),
        format!("/Library/Originals/{id_str}.docx"),
        format!("/Library/Originals/{id_str}/"),
        format!("/Library/Originals/{id_str}/sub/Notes.docx"),
        "/Library/Originals/bogus/Notes.docx".to_string(),
        format!("/Library/Originals/{id_str}/~$Notes.docx"),
        format!("/Library/Originals/{id_str}/Notes.docx.sb-6b7f1446-t2Wdhu"),
        format!("/Other/Library/Originals/{id_str}/Notes.docx"),
    ] {
        assert_eq!(
            MediaPipeline::original_edit_asset_id(Path::new(&bad), posix_root),
            None,
            "expected `{bad}` to be ignored"
        );
    }
}

#[tokio::test]
async fn readable_originals_import_both_layouts_fallback_stats_and_migration() {
    let dir = tempdir().unwrap();
    let media = MediaPipeline::new(dir.path().join("Library")).unwrap();
    let source = dir.path().join("Field Notes.TXT");
    let contents = b"original content";
    fs::write(&source, contents).unwrap();

    // importsWithReadableName
    let imported = media
        .ingest(CaptureInput::FilePath(source), None, None)
        .await
        .unwrap();
    assert_eq!(
        imported.original_path.file_name().and_then(|n| n.to_str()),
        Some("Field Notes.TXT")
    );
    assert_eq!(
        imported
            .original_path
            .parent()
            .and_then(|p| p.file_name())
            .and_then(|n| n.to_str()),
        Some(format_swift_uuid(&imported.asset.id).as_str())
    );
    assert_eq!(
        media.cached_original(&imported.asset),
        Some(imported.original_path.clone())
    );
    assert_eq!(fs::read(&imported.original_path).unwrap(), contents);
    assert!(media
        .recent_internal_writes()
        .contains(imported.asset.id, StdDuration::from_secs(60)));

    // readsBothLayouts
    let legacy_asset = AssetRecord::new("Legacy", "Legacy.TXT");
    let legacy_file = media.legacy_original_path(legacy_asset.id, &legacy_asset.file_name);
    fs::write(&legacy_file, contents).unwrap();
    assert_eq!(
        media.cached_original(&legacy_asset),
        Some(legacy_file.clone())
    );
    assert!(!media.original_directory(legacy_asset.id).exists());
    let entries = media.original_entries();
    assert_eq!(entries.len(), 2);

    // resolvesRenamedOriginal
    let renamed_asset = AssetRecord::new("Notes", "Notes.docx");
    let folder = media.original_directory(renamed_asset.id);
    fs::create_dir_all(&folder).unwrap();
    let exact = folder.join("Notes.docx");
    let older = folder.join("Older.docx");
    let newer = folder.join("Newer.docx");
    let lock = folder.join("~$x.docx");
    for (idx, p) in [&exact, &older, &newer, &lock].iter().enumerate() {
        fs::write(p, contents).unwrap();
        set_mtime(
            p,
            UNIX_EPOCH + StdDuration::from_secs((idx as u64 + 1) * 60_000),
        );
    }
    assert_eq!(media.cached_original(&renamed_asset), Some(exact.clone()));
    fs::remove_file(&exact).unwrap();
    let legacy_renamed = media.legacy_original_path(renamed_asset.id, &renamed_asset.file_name);
    fs::write(&legacy_renamed, contents).unwrap();
    assert_eq!(
        media.cached_original(&renamed_asset),
        Some(legacy_renamed.clone())
    );
    fs::remove_file(&legacy_renamed).unwrap();
    assert_eq!(media.cached_original(&renamed_asset), Some(newer.clone()));
    fs::remove_file(&older).unwrap();
    fs::remove_file(&newer).unwrap();
    assert_eq!(media.cached_original(&renamed_asset), None);

    // cacheStatsUseExactStorageName + migrationRetriesPartialFailure + migratesExtensionlessAndPrefersNew
    let engine_dir = tempdir().unwrap();
    let engine = make_engine_with_transport(engine_dir.path(), None);
    let em = engine.media();
    let db = engine.database();

    let exact_stat_asset = AssetRecord::new("Notes", "Notes.docx");
    fs::create_dir_all(em.original_directory(exact_stat_asset.id)).unwrap();
    fs::write(em.original_path(&exact_stat_asset), contents).unwrap();
    let extra = em
        .original_directory(exact_stat_asset.id)
        .join("Another.docx");
    fs::write(&extra, b"Extra content with a different size").unwrap();
    set_mtime(&extra, SystemTime::now() + StdDuration::from_secs(60));
    db.put_asset(&exact_stat_asset).unwrap();
    let stats_entries = em.original_entries_with_db(db).unwrap();
    assert_eq!(stats_entries.len(), 1);
    assert_eq!(
        stats_entries[0].path.file_name().and_then(|n| n.to_str()),
        Some("Notes.docx")
    );
    assert_eq!(stats_entries[0].bytes, contents.len() as i64);

    // Migration with partial failure (including trashed record) & extensionless flat original
    let mig_dir = tempdir().unwrap();
    let mig_engine = make_engine_with_transport(mig_dir.path(), None);
    let mm = mig_engine.media();
    let mdb = mig_engine.database();
    let alternate = AssetRecord::new("Notes", "Notes.md");
    let mut blocked = AssetRecord::new("Trashed", "Trashed.txt");
    blocked.is_trashed = true;
    let extensionless = AssetRecord::new("Extless", "Extless.md");
    let duplicate = AssetRecord::new("Dup", "Dup.txt");

    fs::write(mm.legacy_original_path(alternate.id, "alt.txt"), contents).unwrap();
    fs::write(mm.legacy_original_path(blocked.id, "blocked.txt"), contents).unwrap();
    fs::write(
        mm.originals.join(format_swift_uuid(&extensionless.id)),
        contents,
    )
    .unwrap();
    fs::write(mm.legacy_original_path(duplicate.id, "Dup.txt"), contents).unwrap();
    fs::create_dir_all(mm.original_directory(duplicate.id)).unwrap();
    fs::write(mm.original_path(&duplicate), b"new content").unwrap();

    // Block `blocked`'s destination with a directory
    let collision_dir = mm.original_path(&blocked);
    fs::create_dir_all(&collision_dir).unwrap();
    for a in [&alternate, &blocked, &extensionless, &duplicate] {
        mdb.put_asset(a).unwrap();
    }

    assert_eq!(
        mig_engine
            .migrate_originals_to_readable_layout_if_needed()
            .await,
        2
    );
    assert_eq!(
        mdb.state::<bool>("migration.readableOriginalsV1").unwrap(),
        None
    );
    assert_eq!(fs::read(mm.original_path(&alternate)).unwrap(), contents);
    assert_eq!(
        fs::read(mm.original_path(&extensionless)).unwrap(),
        contents
    );
    assert_eq!(
        fs::read(mm.original_path(&duplicate)).unwrap(),
        b"new content"
    );
    assert!(!mm.legacy_original_path(duplicate.id, "Dup.txt").exists());

    fs::remove_dir_all(&collision_dir).unwrap();
    assert_eq!(
        mig_engine
            .migrate_originals_to_readable_layout_if_needed()
            .await,
        1
    );
    assert_eq!(
        mdb.state::<bool>("migration.readableOriginalsV1").unwrap(),
        Some(true)
    );
    assert_eq!(fs::read(&collision_dir).unwrap(), contents);
    // Already completed -> never reruns
    assert_eq!(
        mig_engine
            .migrate_originals_to_readable_layout_if_needed()
            .await,
        0
    );
}

#[tokio::test]
async fn open_and_rename_routing_local_cloud_boundaries_and_collision() {
    // doubleClickRouting
    for (name, expected) in [
        ("notes.md", true),
        ("report.docx", true),
        ("budget.xlsx", true),
        ("layout.psd", true),
        ("icon.svg", true),
        ("composition.fig", true),
        ("read-me.PDF", false),
        ("photo.jpg", false),
        ("animation.gif", false),
        ("clip.mp4", false),
        ("voice.mp3", false),
        ("page.webloc", false),
        ("object.usdz", false),
    ] {
        let ext = Path::new(name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("");
        let mut a = AssetRecord::new(name, name);
        a.media_kind = MediaKind::detect(ext, None);
        assert_eq!(
            a.prefers_external_open_on_double_click(),
            expected,
            "mismatch for `{name}`"
        );
    }

    // renameLocalOriginal + collision + boundaries
    let dir = tempdir().unwrap();
    let engine = make_engine_with_transport(dir.path(), None);
    let src = dir.path().join("Source.docx");
    fs::write(&src, b"document").unwrap();
    let asset = engine
        .ingest(vec![CaptureInput::FilePath(src)], None, None)
        .await
        .unwrap()
        .remove(0);
    let old_path = engine.cached_original_path(&asset).unwrap();
    assert_eq!(
        old_path.file_name().and_then(|n| n.to_str()),
        Some("Source.docx")
    );

    let renamed = engine.rename_original_file(asset.id, "首页/终稿").unwrap();
    assert_eq!(renamed.title, asset.title);
    assert_eq!(renamed.file_name, "首页-终稿.docx");
    assert!(!old_path.exists());
    assert_eq!(
        engine
            .cached_original_path(&renamed)
            .unwrap()
            .file_name()
            .and_then(|n| n.to_str()),
        Some("首页-终稿.docx")
    );

    let ops_count_before = engine.database().pending_op_count().unwrap();
    let unchanged = engine.rename_original_file(asset.id, "首页/终稿").unwrap();
    assert_eq!(unchanged.file_name, "首页-终稿.docx");
    assert_eq!(
        engine.database().pending_op_count().unwrap(),
        ops_count_before
    );

    // Title patch does NOT rename file
    let _ = engine
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![asset.id],
            title: Some("Different title".to_string()),
            ..AssetBatchPatch::default()
        })
        .unwrap();
    assert_eq!(
        engine.fetch_asset(asset.id).unwrap().unwrap().file_name,
        "首页-终稿.docx"
    );

    // Collision refuses to overwrite unrelated file and rolls back DB `fileName`
    let collision = engine
        .media()
        .original_directory(asset.id)
        .join("Existing.docx");
    fs::write(&collision, b"unrelated").unwrap();
    assert!(engine.rename_original_file(asset.id, "Existing").is_err());
    assert_eq!(
        engine.fetch_asset(asset.id).unwrap().unwrap().file_name,
        "首页-终稿.docx"
    );
    assert_eq!(fs::read(&collision).unwrap(), b"unrelated");

    // Bookmark is never renamed
    let mut bookmark = AssetRecord::new("Page", "page.url");
    bookmark.media_kind = MediaKind::WebBookmark;
    bookmark.source_url = Some("https://example.invalid".to_string());
    engine.database().put_asset(&bookmark).unwrap();
    assert_eq!(
        engine
            .rename_original_file(bookmark.id, "New page")
            .unwrap()
            .file_name,
        "page.url"
    );

    // renameCloudOnlyOriginal
    let cloud_dir = tempdir().unwrap();
    let transport = Arc::new(InMemoryDriveTransport::new("test@example.com", 50));
    let cloud_engine = make_engine_with_transport(cloud_dir.path(), Some(transport));
    cloud_engine.save_sync_config(cloud_sync_config()).unwrap();
    let cloud_asset = cloud_engine
        .ingest(
            vec![CaptureInput::ColorSwatch {
                hex: "#365879".to_string(),
                title: Some("Cloud".to_string()),
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    cloud_engine.sync_now().await.unwrap();
    // Ensure mtime <= touch so eviction runs cleanly
    let cached_cloud = cloud_engine.cached_original_path(&cloud_asset).unwrap();
    cloud_engine
        .database()
        .touch_original(cloud_asset.id, Utc::now() + Duration::seconds(10))
        .unwrap();
    cloud_engine.evict_cache_now().unwrap();
    assert!(!cached_cloud.exists());
    assert!(cloud_engine.cached_original_path(&cloud_asset).is_none());

    let cloud_renamed = cloud_engine
        .rename_original_file(cloud_asset.id, "Cloud Renamed")
        .unwrap();
    assert_eq!(cloud_renamed.file_name, "Cloud Renamed.png");
    assert!(!cloud_engine
        .media()
        .original_directory(cloud_asset.id)
        .exists());
    let redownloaded = cloud_engine
        .original_path_or_download(cloud_asset.id)
        .await
        .unwrap();
    assert_eq!(
        redownloaded.file_name().and_then(|n| n.to_str()),
        Some("Cloud Renamed.png")
    );
}

#[tokio::test]
async fn rename_sync_mounted_collision_and_in_memory_rename() {
    // 1. Mounted local-folder parallel rename with collisions (normal + 251-char stem)
    for title in ["Same Name".to_string(), "a".repeat(251)] {
        let dir = tempdir().unwrap();
        let remote_lib = dir.path().join("Remote").join("Charkle");
        fs::create_dir_all(&remote_lib).unwrap();
        let engine = make_engine_with_transport(&dir.path().join("Library"), None);
        engine
            .save_sync_config(DriveSyncConfig {
                mode: DriveTransportMode::LocalOnly,
                local_library_path: remote_lib.to_string_lossy().into_owned(),
                auto_sync_interval_seconds: 0,
                sync_thumbnails: false,
                sync_embeddings: false,
                ..DriveSyncConfig::default()
            })
            .unwrap();

        let assets = engine
            .ingest(
                vec![
                    CaptureInput::ColorSwatch {
                        hex: "#365879".to_string(),
                        title: Some("First".to_string()),
                    },
                    CaptureInput::ColorSwatch {
                        hex: "#6C8759".to_string(),
                        title: Some("Second".to_string()),
                    },
                    CaptureInput::ColorSwatch {
                        hex: "#87596C".to_string(),
                        title: Some("Third".to_string()),
                    },
                ],
                None,
                None,
            )
            .await
            .unwrap();
        engine.sync_now().await.unwrap();

        let preferred = format!("{title}.png");
        engine.rename_original_file(assets[0].id, &title).unwrap();
        engine.sync_now().await.unwrap();
        let first = engine.fetch_asset(assets[0].id).unwrap().unwrap();
        assert_eq!(first.file_name, preferred);
        assert!(first
            .drive_file_id
            .as_deref()
            .is_some_and(|id| id.ends_with(&format!("/{preferred}"))));

        for asset in &assets[1..] {
            engine.rename_original_file(asset.id, &title).unwrap();
        }
        let third_short = format_swift_uuid(&assets[2].id)[..8].to_lowercase();
        let prefix_242: String = title.chars().take(242).collect();
        let sibling_path = engine
            .media()
            .original_directory(assets[2].id)
            .join(format!("{prefix_242}-{third_short}.png"));
        fs::write(&sibling_path, b"Unrelated local file").unwrap();

        engine.sync_now().await.unwrap();
        let mut expected_names = HashSet::new();
        expected_names.insert(preferred.clone());
        for asset in &assets[1..] {
            let saved = engine.fetch_asset(asset.id).unwrap().unwrap();
            let short = format_swift_uuid(&asset.id)[..8].to_lowercase();
            let expected = if asset.id == assets[2].id {
                let p240: String = title.chars().take(240).collect();
                format!("{p240}-{short}-2.png")
            } else {
                format!("{prefix_242}-{short}.png")
            };
            assert_eq!(saved.file_name, expected);
            let cached = engine.cached_original_path(&saved).unwrap();
            let expected_disk_name = engine.media().disk_storage_file_name(&expected);
            assert_eq!(
                cached.file_name().and_then(|n| n.to_str()),
                Some(expected_disk_name.as_str())
            );
            expected_names.insert(expected);
        }
        assert_eq!(fs::read(&sibling_path).unwrap(), b"Unrelated local file");
        let remote_pngs: HashSet<String> = fs::read_dir(remote_lib.join("Inbox"))
            .unwrap()
            .flatten()
            .filter_map(|e| e.file_name().into_string().ok())
            .filter(|n| n.ends_with(".png"))
            .collect();
        assert_eq!(remote_pngs, expected_names);
    }

    // 2. In-memory rename keeps remote ID and replaces old name
    let dir = tempdir().unwrap();
    let transport = Arc::new(InMemoryDriveTransport::new("test@example.com", 50));
    let engine = make_engine_with_transport(dir.path(), Some(transport.clone()));
    let mut cfg = cloud_sync_config();
    cfg.sync_thumbnails = false;
    engine.save_sync_config(cfg).unwrap();
    let asset = engine
        .ingest(
            vec![CaptureInput::ColorSwatch {
                hex: "#365879".to_string(),
                title: Some("Before".to_string()),
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    engine.sync_now().await.unwrap();
    let remote_id = engine
        .fetch_asset(asset.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();

    engine.rename_original_file(asset.id, "After").unwrap();
    engine.sync_now().await.unwrap();
    let renamed = engine.fetch_asset(asset.id).unwrap().unwrap();
    assert_eq!(renamed.drive_file_id.as_deref(), Some(remote_id.as_str()));
    assert_eq!(renamed.file_name, "After.png");
    let root = transport
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let inbox = transport
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    let files = transport.list_files(&inbox.id).await.unwrap();
    assert_eq!(
        files
            .iter()
            .filter(|f| f.id == remote_id)
            .map(|f| f.name.as_str())
            .collect::<Vec<_>>(),
        vec!["After.png"]
    );
}

#[tokio::test]
async fn sync_pending_content_replaces_primary_and_secondary_and_guards_download() {
    // Primary replacement for non-bookmark document + pending protection across remote rename & eviction
    let dir = tempdir().unwrap();
    let transport = Arc::new(InMemoryDriveTransport::new("test@example.com", 50));
    let engine = make_engine_with_transport(&dir.path().join("A"), Some(transport.clone()));
    engine.save_sync_config(cloud_sync_config()).unwrap();
    let asset = engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "Draft".to_string(),
                text: "Initial".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    engine.sync_now().await.unwrap();
    let synced = engine.fetch_asset(asset.id).unwrap().unwrap();
    let drive_id = synced.drive_file_id.clone().unwrap();
    let original = engine.original_path_or_download(asset.id).await.unwrap();
    let edit = b"local content after editing";
    let pending = write_content_and_record(edit, &original, asset.id, &engine).await;

    let root = transport
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let inbox = transport
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    transport
        .move_file(
            &drive_id,
            Some(&inbox.id),
            &inbox.id,
            Some("Remote rename.md"),
        )
        .await
        .unwrap();
    engine
        .database()
        .touch_original(asset.id, Utc::now() + Duration::seconds(10))
        .unwrap();
    engine.evict_cache_now().unwrap();
    assert_eq!(
        fs::read(&original).unwrap(),
        edit,
        "pending content must survive eviction"
    );

    // On-demand download with pending content returns local original without overwriting
    let resolved = engine.original_path_or_download(asset.id).await.unwrap();
    assert_eq!(fs::read(&resolved).unwrap(), edit);

    let report = engine.sync_now().await.unwrap();
    assert!(report.content_conflicts.is_empty());
    assert_eq!(transport.download_data(&drive_id).await.unwrap(), edit);
    assert_eq!(
        transport
            .list_files(&inbox.id)
            .await
            .unwrap()
            .into_iter()
            .map(|f| f.id)
            .collect::<Vec<_>>(),
        vec![drive_id.clone()]
    );
    let saved = engine.fetch_asset(asset.id).unwrap().unwrap();
    assert!(engine
        .database()
        .pending_content_asset_ids(0, None)
        .unwrap()
        .is_empty());
    assert_eq!(saved.drive_file_id.as_deref(), Some(drive_id.as_str()));
    assert_eq!(saved.content_hash, pending.content_hash);

    // Secondary backend replaces edited document in place
    let sec_dir = tempdir().unwrap();
    let primary_root = sec_dir.path().join("Primary");
    let secondary_root = sec_dir.path().join("Secondary");
    fs::create_dir_all(&primary_root).unwrap();
    fs::create_dir_all(&secondary_root).unwrap();
    let sec_engine = make_engine_with_transport(&sec_dir.path().join("Lib"), None);
    let mut cfg = cloud_sync_config();
    cfg.mode = DriveTransportMode::LocalOnly;
    cfg.backends = vec![
        SyncBackendProfile {
            id: SyncBackendProfile::LEGACY_PRIMARY_ID,
            name: "Primary".to_string(),
            mode: DriveTransportMode::LocalOnly,
            is_enabled: true,
            is_primary: true,
            local_library_path: primary_root.to_string_lossy().into_owned(),
            ..SyncBackendProfile::from_legacy_config(&cfg)
        },
        SyncBackendProfile {
            id: Uuid::new_v4(),
            name: "Mirror".to_string(),
            mode: DriveTransportMode::LocalOnly,
            is_enabled: true,
            is_primary: false,
            local_library_path: secondary_root.to_string_lossy().into_owned(),
            ..SyncBackendProfile::from_legacy_config(&cfg)
        },
    ];
    sec_engine.save_sync_config(cfg).unwrap();
    let doc = sec_engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "MirrorDoc".to_string(),
                text: "v1".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    sec_engine.sync_now().await.unwrap();
    let orig = sec_engine.original_path_or_download(doc.id).await.unwrap();
    let edit2 = b"new document contents in both backends";
    write_content_and_record(edit2, &orig, doc.id, &sec_engine).await;
    let sec_report = sec_engine.sync_now().await.unwrap();
    assert!(sec_report.failed_backend_names.is_empty());
    assert_eq!(
        fs::read(primary_root.join("Inbox").join(&doc.file_name)).unwrap(),
        edit2
    );
    assert_eq!(
        fs::read(secondary_root.join("Inbox").join(&doc.file_name)).unwrap(),
        edit2
    );
    let mirror_entries: Vec<String> = fs::read_dir(secondary_root.join("Inbox"))
        .unwrap()
        .flatten()
        .filter_map(|e| e.file_name().into_string().ok())
        .collect();
    assert_eq!(mirror_entries, vec![doc.file_name]);
}

#[tokio::test]
async fn sync_concurrent_content_versions_both_orders_launch_recovery_and_retry() {
    for local_is_newer in [false, true] {
        let dir = tempdir().unwrap();
        let transport = Arc::new(InMemoryDriveTransport::new("test@example.com", 50));
        let engine_a = make_engine_with_transport(&dir.path().join("A"), Some(transport.clone()));
        let engine_b = make_engine_with_transport(&dir.path().join("B"), Some(transport.clone()));
        engine_a.save_sync_config(cloud_sync_config()).unwrap();
        engine_b.save_sync_config(cloud_sync_config()).unwrap();

        let folder = engine_a.create_folder("Drafts", None).unwrap();
        let asset = engine_a
            .ingest(
                vec![CaptureInput::TextSnippet {
                    title: "Draft".to_string(),
                    text: "Before both edits".to_string(),
                    source_url: None,
                }],
                Some(folder.id),
                None,
            )
            .await
            .unwrap()
            .remove(0);
        engine_a.sync_now().await.unwrap();
        engine_b.sync_now().await.unwrap();
        let synced_a = engine_a.fetch_asset(asset.id).unwrap().unwrap();
        let drive_id = synced_a.drive_file_id.clone().unwrap();

        let orig_a = engine_a.original_path_or_download(asset.id).await.unwrap();
        let orig_b = engine_b.original_path_or_download(asset.id).await.unwrap();
        let local_bytes = b"locally edited draft";
        let remote_bytes = b"independently edited draft on the other device";
        let pending = write_content_and_record(local_bytes, &orig_a, asset.id, &engine_a).await;
        engine_b
            .database()
            .set_state("hlc", Some(&(pending.updated_hlc + 1_024)))
            .unwrap();
        write_content_and_record(remote_bytes, &orig_b, asset.id, &engine_b).await;
        engine_b.sync_now().await.unwrap();

        let root = transport
            .find_or_create_folder("Charkle", "root")
            .await
            .unwrap();
        let remote_folder = transport
            .list_files(&root.id)
            .await
            .unwrap()
            .into_iter()
            .find(|f| f.name == "Drafts")
            .unwrap();
        let remote_file = transport
            .list_files(&remote_folder.id)
            .await
            .unwrap()
            .into_iter()
            .find(|f| f.id == drive_id)
            .unwrap();
        let remote_date = remote_file.modified_time.unwrap();
        let local_date = if local_is_newer {
            remote_date + Duration::seconds(120)
        } else {
            remote_date - Duration::seconds(120)
        };
        let local_sys: SystemTime = local_date.into();
        set_mtime(&orig_a, local_sys);

        // Low-level sync persists pending conflict without draining yet
        let raw_report = engine_a
            .sync_engine()
            .sync(transport.as_ref(), &cloud_sync_config(), false)
            .await
            .unwrap();
        assert_eq!(raw_report.content_conflicts.len(), 1);
        let conflict = raw_report.content_conflicts[0].clone();
        assert_eq!(conflict.existing_id, asset.id);
        assert_ne!(conflict.conflict_id, asset.id);
        assert_eq!(
            engine_a
                .database()
                .state::<Vec<SyncContentConflict>>(SyncContentConflict::PENDING_STATE_KEY)
                .unwrap(),
            Some(vec![conflict.clone()])
        );
        assert_eq!(
            transport.download_data(&drive_id).await.unwrap(),
            local_bytes
        );

        // syncNow drains conflict into version stack and uploads conflict copy on pass 2
        let resolution = engine_a.sync_now().await.unwrap();
        assert_eq!(resolution.content_conflicts, vec![conflict.clone()]);
        assert_eq!(
            engine_a
                .database()
                .state::<Vec<SyncContentConflict>>(SyncContentConflict::PENDING_STATE_KEY)
                .unwrap(),
            None
        );

        let saved_orig = engine_a.fetch_asset(asset.id).unwrap().unwrap();
        let saved_copy = engine_a.fetch_asset(conflict.conflict_id).unwrap().unwrap();
        let group = saved_orig.version_group_id().unwrap();
        assert_eq!(saved_copy.version_group_id(), Some(group));
        assert_eq!(
            saved_orig.version_stack().unwrap().is_pinned_primary,
            local_is_newer
        );
        assert_eq!(
            saved_copy.version_stack().unwrap().is_pinned_primary,
            !local_is_newer
        );
        let (primary, older) = if local_is_newer {
            (&saved_orig, &saved_copy)
        } else {
            (&saved_copy, &saved_orig)
        };
        assert_eq!(primary.version_stack().unwrap().change_note, None);
        let expected_note = if local_is_newer {
            format!(
                "同步冲突 · 另一台设备于 {} 保存",
                remote_date.with_timezone(&Local).format("%Y-%m-%d %H:%M")
            )
        } else {
            format!(
                "同步冲突 · 本机于 {} 保存",
                conflict
                    .local_modified_at
                    .with_timezone(&Local)
                    .format("%Y-%m-%d %H:%M")
            )
        };
        assert_eq!(
            older.version_stack().unwrap().change_note.as_deref(),
            Some(expected_note.as_str())
        );

        let copy_drive_id = saved_copy.drive_file_id.clone().unwrap();
        assert_ne!(copy_drive_id, drive_id);
        assert_eq!(
            transport.download_data(&copy_drive_id).await.unwrap(),
            remote_bytes
        );

        // Peer B receives both versions in the same group
        engine_b.sync_now().await.unwrap();
        let peer_assets = engine_b
            .fetch_assets(&FilterCriteria {
                folder_id: Some(folder.id),
                ..FilterCriteria::default()
            })
            .unwrap();
        assert_eq!(peer_assets.len(), 2);
        assert!(peer_assets
            .iter()
            .all(|a| a.version_group_id() == Some(group)));
    }

    // Launch recovery + conflictDownloadRetry + missingPendingContent + changedAgainPendingContent
    let retry_dir = tempdir().unwrap();
    let inner_drive = Arc::new(InMemoryDriveTransport::new("test@example.com", 50));
    let flaky = Arc::new(FailingDownloadTransport {
        inner: inner_drive.clone(),
        fail_download_id: Mutex::new(None),
    });
    let engine = make_engine_with_transport(&retry_dir.path().join("Lib"), Some(flaky.clone()));
    engine.save_sync_config(cloud_sync_config()).unwrap();
    let asset = engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "RetryDoc".to_string(),
                text: "Original".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    engine.sync_now().await.unwrap();
    let binding = engine
        .fetch_asset(asset.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();
    let root = inner_drive
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let inbox = inner_drive
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    let orig = engine.original_path_or_download(asset.id).await.unwrap();
    let local_bytes = b"Local copy";
    write_content_and_record(local_bytes, &orig, asset.id, &engine).await;
    let remote_bytes = b"Remote copy";
    inner_drive
        .upload_data(
            remote_bytes,
            &asset.file_name,
            &asset.mime_type,
            &inbox.id,
            Some(&binding),
        )
        .await
        .unwrap();

    // Failing conflict download must block replacement until recovered
    *flaky.fail_download_id.lock().unwrap() = Some(binding.clone());
    let err = engine.sync_now().await.unwrap_err();
    assert!(err.to_string().contains("无法保留"));
    assert_eq!(
        inner_drive.download_data(&binding).await.unwrap(),
        remote_bytes
    );
    assert_eq!(fs::read(&orig).unwrap(), local_bytes);

    // Retry succeeds and preserves both sides
    *flaky.fail_download_id.lock().unwrap() = None;
    let retried = engine.sync_now().await.unwrap();
    assert_eq!(retried.content_conflicts.len(), 1);
    let copy_id = retried.content_conflicts[0].conflict_id;
    let copy_drive = engine
        .fetch_asset(copy_id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();
    assert_eq!(
        inner_drive.download_data(&copy_drive).await.unwrap(),
        remote_bytes
    );
    assert_eq!(
        inner_drive.download_data(&binding).await.unwrap(),
        local_bytes
    );

    // changedAgainPendingContent + missingPendingContent
    let remote_before = inner_drive.download_data(&binding).await.unwrap();
    write_content_and_record(b"first edit", &orig, asset.id, &engine).await;
    fs::write(&orig, b"second edit before refresh").unwrap();
    engine.sync_now().await.unwrap();
    assert_eq!(
        inner_drive.download_data(&binding).await.unwrap(),
        remote_before,
        "drifted bytes must wait for newer content op"
    );

    // missingPendingContent: deleting original skips replacement without failing sync
    write_content_and_record(b"missing edit", &orig, asset.id, &engine).await;
    engine.media().remove_original_entry(&orig).unwrap();
    let missing_report = engine.sync_now().await.unwrap();
    assert!(missing_report.content_conflicts.is_empty());
    assert_eq!(
        inner_drive.download_data(&binding).await.unwrap(),
        remote_before
    );
}

#[tokio::test]
async fn external_edit_refresh_eviction_and_save_as_protection() {
    // 1. refreshesEditedImage + ignoresRecentInternalWrites + keepsPreviousStateOnRenderFailure + previewless
    let dir = tempdir().unwrap();
    let lib_dir = dir.path().join("Library");
    let src = dir.path().join("card.png");
    fs::write(&src, make_png(28, 40, [40, 120, 40, 255])).unwrap();
    let importer = MediaPipeline::new(&lib_dir).unwrap();
    let imported = importer
        .ingest(CaptureInput::FilePath(src), None, None)
        .await
        .unwrap();
    let engine = make_engine_with_transport(&lib_dir, None);
    engine.database().put_asset(&imported.asset).unwrap();
    engine.save_sync_config(cloud_sync_config()).unwrap();

    let id = imported.asset.id;
    let thumb_path = engine.media().thumbnail_path(id, ThumbnailTier::Grid520);
    let old_thumb = fs::read(&thumb_path).unwrap();

    // Recent internal write is ignored
    engine.media().recent_internal_writes().stamp(id);
    fs::write(
        &imported.original_path,
        make_png(110, 44, [200, 80, 40, 255]),
    )
    .unwrap();
    assert!(engine
        .refresh_original_after_external_edit(id)
        .await
        .unwrap()
        .is_none());

    // Clearing self-write stamp allows external refresh to run
    engine.media().recent_internal_writes().clear(id);
    let updated = engine
        .refresh_original_after_external_edit(id)
        .await
        .unwrap()
        .expect("should refresh edited image");
    assert_eq!(updated.pixel_width, 110);
    assert_eq!(updated.pixel_height, 44);
    assert_ne!(fs::read(&thumb_path).unwrap(), old_thumb);
    assert!(engine
        .database()
        .pending_content_asset_ids(0, None)
        .unwrap()
        .contains(&id));
    assert!(engine
        .database()
        .state::<std::collections::HashMap<String, String>>("projection.thumbnails")
        .unwrap()
        .unwrap_or_default()
        .contains_key(&format_swift_uuid(&id)));

    // Corrupt half-written save rejected when grid thumbnail exists
    let before_corrupt = engine.fetch_asset(id).unwrap().unwrap();
    let thumb_before_corrupt = fs::read(&thumb_path).unwrap();
    fs::write(&imported.original_path, b"incomplete").unwrap();
    assert!(engine
        .refresh_original_after_external_edit(id)
        .await
        .is_err());
    assert_eq!(engine.fetch_asset(id).unwrap().unwrap(), before_corrupt);
    assert_eq!(fs::read(&thumb_path).unwrap(), thumb_before_corrupt);

    // Previewless format (no existing grid thumbnail) still records new hash & size
    fs::remove_file(&thumb_path).unwrap();
    let previewless_bytes = b"bytes only its own app can read";
    fs::write(&imported.original_path, previewless_bytes).unwrap();
    let expected_digest = MediaPipeline::digests(&imported.original_path).unwrap();
    let refreshed_previewless = engine
        .refresh_original_after_external_edit(id)
        .await
        .unwrap()
        .expect("previewless format should commit hash and size");
    assert_eq!(refreshed_previewless.content_hash, expected_digest.sha256);
    assert_eq!(refreshed_previewless.file_size_bytes, expected_digest.bytes);
    assert!(!thumb_path.exists());

    // 2. memoizesVerifiedState + mergesAfterConcurrentUserEdits + ignoresUnrefreshableAssets
    let doc_dir = tempdir().unwrap();
    let doc_lib = doc_dir.path().join("Lib");
    let doc_src = doc_dir.path().join("Notes.txt");
    fs::write(&doc_src, "obsolete draft §").unwrap();
    let doc_importer = MediaPipeline::new(&doc_lib).unwrap();
    let doc_imported = doc_importer
        .ingest(CaptureInput::FilePath(doc_src), None, None)
        .await
        .unwrap();
    let doc_engine = make_engine_with_transport(&doc_lib, None);
    doc_engine
        .database()
        .put_asset(&doc_imported.asset)
        .unwrap();
    let doc_id = doc_imported.asset.id;

    // Equal hash memoizes verified state; identical size & mtime skips re-hash in same process
    let fixed_mtime = UNIX_EPOCH + StdDuration::from_secs(100_000);
    set_mtime(&doc_imported.original_path, fixed_mtime);
    let snap = OriginalFileState::read(&doc_imported.original_path).unwrap();
    assert!(doc_engine
        .refresh_original_after_external_edit(doc_id)
        .await
        .unwrap()
        .is_none());
    fs::write(&doc_imported.original_path, "OBSOLETE DRAFT !").unwrap(); // exact same 16 UTF-8 bytes? Wait: "obsolete draft §" is 17 bytes!
    let same_len_bytes = "12345678901234567"; // 17 bytes
    assert_eq!(same_len_bytes.len(), "obsolete draft §".len());
    fs::write(&doc_imported.original_path, same_len_bytes).unwrap();
    set_mtime(&doc_imported.original_path, fixed_mtime);
    assert_eq!(
        OriginalFileState::read(&doc_imported.original_path).unwrap(),
        snap
    );
    assert!(doc_engine
        .refresh_original_after_external_edit(doc_id)
        .await
        .unwrap()
        .is_none());

    // Fresh reopened engine MUST hash unverified file even with old mtime
    let reopened = make_engine_with_transport(&doc_lib, None);
    let reopened_updated = reopened
        .refresh_original_after_external_edit(doc_id)
        .await
        .unwrap()
        .expect("fresh engine must hash unverified original");
    assert_eq!(
        reopened_updated.content_hash,
        MediaPipeline::digests(&doc_imported.original_path)
            .unwrap()
            .sha256
    );

    // Concurrent user edit preservation + version-scoped document FTS5 & punctuation search
    let previous = reopened.fetch_asset(doc_id).unwrap().unwrap();
    fs::write(&doc_imported.original_path, "revised document ¶").unwrap();
    let file_state = OriginalFileState::read(&doc_imported.original_path).unwrap();
    let digest = MediaPipeline::digests(&doc_imported.original_path).unwrap();
    let mut edited = previous.clone();
    edited.content_hash = digest.sha256.clone();
    edited.file_size_bytes = digest.bytes;
    let stage_dir = doc_dir.path().join("RenderStage");
    let staged = reopened.media().make_staging_pipeline(&stage_dir).unwrap();
    let (rendered, parsed_doc) = staged
        .refresh_from_file_strict(edited, &doc_imported.original_path)
        .await
        .unwrap();

    // Mutate user fields concurrently in DB
    let mut user_changed = previous.clone();
    user_changed.title = "User title".to_string();
    user_changed.notes = "User notes".to_string();
    user_changed.tags = vec!["reviewed".to_string()];
    user_changed.rating = 4;
    user_changed.pinned_offline = true;
    let stack = AssetVersionStackMetadata {
        group_id: Uuid::new_v4(),
        version_number: 2,
        parent_asset_id: None,
        version_label: None,
        editor_name: None,
        change_note: None,
        is_pinned_primary: false,
    };
    user_changed.rich_metadata = Some(AssetRichMetadata {
        version_stack: Some(stack.clone()),
        ..AssetRichMetadata::default()
    });
    reopened.database().put_asset(&user_changed).unwrap();

    let merged = reopened
        .persist_external_original_refresh(
            &rendered,
            parsed_doc.as_ref(),
            &previous,
            &doc_imported.original_path,
            &file_state,
            true,
            &staged,
        )
        .unwrap()
        .expect("refresh commit should succeed");
    assert_eq!(merged.title, "User title");
    assert_eq!(merged.notes, "User notes");
    assert_eq!(merged.tags, vec!["reviewed".to_string()]);
    assert_eq!(merged.rating, 4);
    assert!(merged.pinned_offline);
    assert_eq!(merged.version_stack(), Some(&stack));
    assert_eq!(
        merged
            .rich_metadata
            .as_ref()
            .and_then(|r| r.text_excerpt.as_deref()),
        Some("revised document ¶")
    );
    let cached_doc = reopened
        .database()
        .cached_structured_document(doc_id, &digest.sha256)
        .unwrap()
        .expect("document_content_cache updated");
    assert_eq!(cached_doc.0.title, "User title");
    assert_eq!(cached_doc.0.plain_text, "revised document ¶");
    for q in ["revised", "¶"] {
        let hits = reopened
            .fetch_assets(&FilterCriteria {
                search_query: q.to_string(),
                ..FilterCriteria::default()
            })
            .unwrap();
        assert_eq!(hits.iter().map(|a| a.id).collect::<Vec<_>>(), vec![doc_id]);
    }
    for q in ["obsolete", "§"] {
        let hits = reopened
            .fetch_assets(&FilterCriteria {
                search_query: q.to_string(),
                ..FilterCriteria::default()
            })
            .unwrap();
        assert!(hits.is_empty(), "stale term `{q}` must not match");
    }

    // 3. evictionKeepsUnrefreshedEdit + evictionKeepsSavedCopy + deletionTrashesSavedCopy + failedTrash + junkOnly
    let ev_dir = tempdir().unwrap();
    let transport = Arc::new(InMemoryDriveTransport::new("test@example.com", 50));
    let ev_engine = make_engine_with_transport(&ev_dir.path().join("Lib"), Some(transport));
    ev_engine.save_sync_config(cloud_sync_config()).unwrap();
    let ev_asset = ev_engine
        .ingest(
            vec![CaptureInput::ColorSwatch {
                hex: "#365879".to_string(),
                title: Some("Original".to_string()),
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    ev_engine.sync_now().await.unwrap();
    let orig_path = ev_engine.cached_original_path(&ev_asset).unwrap();
    let orig_dir = orig_path.parent().unwrap().to_path_buf();
    let orig_bytes = fs::read(&orig_path).unwrap();

    // Unrefreshed edit size mismatch protects cache from eviction
    fs::write(&orig_path, vec![7u8; orig_bytes.len() + 5]).unwrap();
    ev_engine.evict_cache_now().unwrap();
    assert!(orig_path.exists());

    // Restore exact bytes & add newer Save As sibling -> eviction removes original but preserves Save As
    fs::write(&orig_path, &orig_bytes).unwrap();
    ev_engine
        .database()
        .touch_original(ev_asset.id, Utc::now() + Duration::seconds(10))
        .unwrap();
    let save_as = orig_dir.join("Save As.png");
    fs::write(&save_as, b"user saved copy").unwrap();
    set_mtime(&save_as, SystemTime::now() + StdDuration::from_secs(60));
    ev_engine.evict_cache_now().unwrap();
    assert!(!orig_path.exists());
    assert!(save_as.exists());
    assert_eq!(ev_engine.cached_original_path(&ev_asset), None);
    assert!(ev_engine.media().original_entries().is_empty());

    // Redownloading restores original without clobbering Save As copy
    let reloaded = ev_engine
        .original_path_or_download(ev_asset.id)
        .await
        .unwrap();
    assert_eq!(reloaded, orig_path);
    assert_eq!(fs::read(&save_as).unwrap(), b"user saved copy");

    // failedTrashKeepsSavedCopy
    let latest_ev = ev_engine.fetch_asset(ev_asset.id).unwrap().unwrap();
    ev_engine
        .media()
        .remove_files_for_asset_with_trash(&latest_ev, &|_| {
            Err(CoreError::Media("trash rejected".to_string()))
        });
    assert!(!orig_path.exists(), "exact original is unlinked directly");
    assert!(save_as.exists(), "failed trash preserves Save As copy");
    assert!(orig_dir.exists());

    // deletionTrashesSavedCopy
    let trash_dir = ev_dir.path().join("Trash");
    fs::create_dir_all(&trash_dir).unwrap();
    fs::write(orig_dir.join(".DS_Store"), b"").unwrap();
    ev_engine
        .media()
        .remove_files_for_asset_with_trash(&latest_ev, &|p| {
            let name = p.file_name().unwrap();
            fs::rename(p, trash_dir.join(name))?;
            Ok(())
        });
    assert!(!orig_dir.exists());
    assert_eq!(
        fs::read(trash_dir.join("Save As.png")).unwrap(),
        b"user saved copy"
    );

    // evictsJunkOnlyDirectory
    let junk_asset = ev_engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "JunkDir".to_string(),
                text: "body".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    let junk_orig = ev_engine.cached_original_path(&junk_asset).unwrap();
    let junk_parent = junk_orig.parent().unwrap().to_path_buf();
    fs::write(junk_parent.join(".DS_Store"), b"").unwrap();
    fs::write(junk_parent.join("~$JunkDir.md"), b"").unwrap();
    ev_engine.media().remove_original_entry(&junk_orig).unwrap();
    assert!(!junk_parent.exists());
}

#[test]
fn local_import_transfer_filters_verifies_whole_partial_and_trash_failure() {
    let dir = tempdir().unwrap();
    let temp = dir.path().join("Temporary");
    let library = dir.path().join("Library");
    let sync = dir.path().join("Sync");
    for d in [&temp, &library, &sync] {
        fs::create_dir_all(d).unwrap();
    }
    let protected_file = library.join("protected.txt");
    fs::write(&protected_file, b"p").unwrap();
    let plain = dir.path().join("plain.txt");
    fs::write(&plain, b"plain").unwrap();
    let sibling_folder = dir.path().join("Sync-Other");
    fs::create_dir_all(&sibling_folder).unwrap();
    let app_pkg = dir.path().join("Example.app");
    fs::create_dir_all(&app_pkg).unwrap();
    let mat_dir = dir.path().join("Materials");
    fs::create_dir_all(&mat_dir).unwrap();
    fs::write(mat_dir.join("pack.json"), b"{}").unwrap();
    let eagle = dir.path().join("Bundle.eaglepack");
    fs::write(&eagle, b"e").unwrap();
    let scene = dir.path().join("board.pur");
    fs::write(&scene, b"pur").unwrap();

    #[cfg(unix)]
    let (read_only_dir, locked_file) = {
        use std::os::unix::fs::PermissionsExt;
        let ro = dir.path().join("ReadOnly");
        fs::create_dir_all(&ro).unwrap();
        let lf = ro.join("locked.txt");
        fs::write(&lf, b"l").unwrap();
        fs::set_permissions(&ro, fs::Permissions::from_mode(0o500)).unwrap();
        (ro, lf)
    };

    let candidates = vec![
        plain.clone(),
        sibling_folder.clone(),
        plain.clone(),            // duplicate
        dir.path().to_path_buf(), // ancestor of protected roots!
        app_pkg,
        mat_dir,
        eagle,
        scene,
        protected_file,
        dir.path().join("missing.txt"),
        #[cfg(unix)]
        locked_file,
    ];

    let movable = LocalImportTransfer::movable_sources(&candidates, &[temp, library, sync]);
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = fs::set_permissions(&read_only_dir, fs::Permissions::from_mode(0o700));
    }
    assert_eq!(movable, vec![plain.clone(), sibling_folder.clone()]);

    // movesOnlyMatchingFiles
    let fdir = tempdir().unwrap();
    let matching = fdir.path().join("matching.txt");
    let different = fdir.path().join("different.txt");
    fs::write(&matching, b"abc").unwrap();
    fs::write(&different, b"changed").unwrap();
    let hash = MediaPipeline::digests(&matching).unwrap().sha256;
    let mut trashed = Vec::new();
    let report = LocalImportTransfer::trash_verified_sources(
        &[matching.clone(), different.clone()],
        &HashSet::from([hash]),
        |p| {
            trashed.push(p.to_path_buf());
            Ok(())
        },
    );
    assert_eq!((report.moved, report.unverified, report.failed), (1, 1, 0));
    assert_eq!(trashed, vec![matching]);

    // movesVerifiedFolderOnceIgnoringSystemFiles
    let wdir = tempdir().unwrap();
    let target_folder = wdir.path().join("DropFolder");
    let nested = target_folder.join("Nested");
    fs::create_dir_all(&nested).unwrap();
    let one = target_folder.join("one.png");
    let two = nested.join("two.txt");
    fs::write(&one, b"one").unwrap();
    fs::write(&two, b"two").unwrap();
    for junk in [".DS_Store", "._two.txt", ".localized"] {
        fs::write(nested.join(junk), b"").unwrap();
    }
    #[cfg(not(windows))]
    fs::write(nested.join("Icon\r"), b"").unwrap();
    let hashes = HashSet::from([
        MediaPipeline::digests(&one).unwrap().sha256,
        MediaPipeline::digests(&two).unwrap().sha256,
    ]);
    let mut whole_trashed = Vec::new();
    let whole_report = LocalImportTransfer::trash_verified_sources(
        std::slice::from_ref(&target_folder),
        &hashes,
        |p| {
            whole_trashed.push(p.to_path_buf());
            Ok(())
        },
    );
    assert_eq!(
        (
            whole_report.moved,
            whole_report.unverified,
            whole_report.failed
        ),
        (1, 0, 0)
    );
    assert_eq!(whole_trashed, vec![target_folder]);

    // movesOnlyVerifiedFilesInPartialFolder
    let pdir = tempdir().unwrap();
    let pfolder = pdir.path().join("Partial");
    let pnested = pfolder.join("Nested");
    fs::create_dir_all(&pnested).unwrap();
    let pmatch = pnested.join("matching.txt");
    let pdiff = pfolder.join("different.txt");
    let phidden = pfolder.join(".hidden");
    fs::write(&pmatch, b"saved").unwrap();
    fs::write(&pdiff, b"changed").unwrap();
    fs::write(&phidden, b"saved").unwrap();
    let phash = MediaPipeline::digests(&pmatch).unwrap().sha256;
    let mut partial_trashed = Vec::new();
    let partial_report =
        LocalImportTransfer::trash_verified_sources(&[pfolder], &HashSet::from([phash]), |p| {
            partial_trashed.push(p.to_path_buf());
            Ok(())
        });
    assert_eq!(
        (
            partial_report.moved,
            partial_report.unverified,
            partial_report.failed
        ),
        (1, 2, 0)
    );
    assert_eq!(partial_trashed, vec![pmatch]);

    // reportsTrashFailureAndLeavesFileInPlace
    let fail_file = pdir.path().join("fail.txt");
    fs::write(&fail_file, b"fixture").unwrap();
    let fhash = MediaPipeline::digests(&fail_file).unwrap().sha256;
    let fail_report = LocalImportTransfer::trash_verified_sources(
        std::slice::from_ref(&fail_file),
        &HashSet::from([fhash]),
        |_| Err(CoreError::Media("recycle unavailable".to_string())),
    );
    assert_eq!(
        (
            fail_report.moved,
            fail_report.unverified,
            fail_report.failed
        ),
        (0, 0, 1)
    );
    assert!(fail_file.exists());
    assert_eq!(
        LocalImportTransfer::format_move_summary(fail_report),
        "已把 0 项原文件移到废纸篓；1 项无法移到废纸篓，已保留原文件"
    );

    // Windows modifier mapping & background surface resolution
    assert_eq!(
        LocalImportTransfer::windows_drop_modifier_override(true, false),
        Some(LocalImportMode::Copy)
    );
    assert_eq!(
        LocalImportTransfer::windows_drop_modifier_override(false, true),
        Some(LocalImportMode::Move)
    );
    assert_eq!(
        LocalImportTransfer::windows_drop_modifier_override(true, true),
        Some(LocalImportMode::Link)
    );
    assert_eq!(
        LocalImportTransfer::windows_drop_modifier_override(false, false),
        None
    );
    assert_eq!(
        LocalImportTransfer::resolve_mode(
            LocalImportMode::Ask,
            LocalImportSurface::Background,
            None,
            true
        ),
        Some(LocalImportMode::Copy)
    );
    assert_eq!(
        LocalImportTransfer::resolve_mode(
            LocalImportMode::Ask,
            LocalImportSurface::Background,
            Some(LocalImportMode::Move),
            true
        ),
        Some(LocalImportMode::Move)
    );
    assert_eq!(
        LocalImportTransfer::resolve_mode(
            LocalImportMode::Ask,
            LocalImportSurface::MainWindow,
            None,
            true
        ),
        None
    );
}

#[tokio::test]
async fn remote_link_cleanup_forgets_local_path_without_touching_source() {
    let dir = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let lib = dir.path().join("lib");
    let file = dir.path().join("source.txt");
    fs::write(&file, b"external").unwrap();
    let engine = make_engine_with_transport(&lib, None);
    let records = engine
        .ingest_linked_local_paths(vec![file.clone()], None, None)
        .await
        .unwrap();
    let id = records.assets[0].id;
    let descriptors = lib.join("LinkedOriginals");
    assert_eq!(fs::read_dir(&descriptors).unwrap().count(), 1);
    let pending = engine
        .media()
        .remove_files_for_ids_best_effort(&[id].into());
    assert!(pending.is_empty());
    assert_eq!(fs::read_dir(descriptors).unwrap().count(), 0);
    assert_eq!(fs::read(file).unwrap(), b"external");
}

#[tokio::test]
async fn linked_folder_preserves_source_and_uploads_latest_bytes_without_local_path() {
    // The system temporary directory is deliberately excluded from linked imports.
    let dir = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let lib = dir.path().join("lib");
    let src = dir.path().join("sources");
    fs::create_dir_all(src.join("nested")).unwrap();
    let file = src.join("nested/draft.txt");
    fs::write(&file, b"original").unwrap();
    let cloud = Arc::new(InMemoryDriveTransport::new("example", 50));
    let engine = make_engine_with_transport(&lib, Some(cloud.clone()));
    let records = engine
        .ingest_linked_local_paths(vec![src], None, None)
        .await
        .unwrap();
    assert_eq!(records.created_folders.len(), 2);
    let asset = &records.assets[0];
    assert!(asset.linked_original_path.is_some());
    assert_eq!(fs::read_dir(lib.join("Originals")).unwrap().count(), 0);
    let diff = charkle_core::models::sync::AssetChanges::diff(asset, None).unwrap();
    assert!(!diff.fields.contains_key("linkedOriginalPath"));
    fs::write(&file, b"first local edit").unwrap();
    assert!(engine
        .refresh_original_after_external_edit(asset.id)
        .await
        .unwrap()
        .is_some());
    fs::write(&file, b"updated before upload").unwrap();
    engine.save_sync_config(cloud_sync_config()).unwrap();
    engine.sync_now().await.unwrap();
    let uploaded = engine.fetch_asset(asset.id).unwrap().unwrap();
    assert_eq!(
        uploaded.content_hash,
        MediaPipeline::digests(&file).unwrap().sha256
    );
    assert_eq!(
        cloud
            .download_data(uploaded.drive_file_id.as_deref().unwrap())
            .await
            .unwrap(),
        b"updated before upload"
    );
    assert_eq!(fs::read_dir(lib.join("Originals")).unwrap().count(), 0);
    engine
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![asset.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    assert_eq!(
        engine
            .permanently_delete_assets(&[asset.id])
            .unwrap()
            .deleted_count,
        1
    );
    assert_eq!(fs::read(file).unwrap(), b"updated before upload");
}

#[tokio::test]
async fn primary_download_rejects_wrong_bytes_before_installing() {
    let dir = tempdir().unwrap();
    let cloud = Arc::new(InMemoryDriveTransport::new("example", 50));
    let engine = make_engine_with_transport(dir.path(), Some(cloud.clone()));
    engine.save_sync_config(cloud_sync_config()).unwrap();
    let id = engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "Example".into(),
                text: "valid".into(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()[0]
        .id;
    engine.sync_now().await.unwrap();
    let asset = engine.fetch_asset(id).unwrap().unwrap();
    let root = cloud
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let inbox = cloud
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    cloud
        .upload_data(
            b"different",
            &asset.file_name,
            &asset.mime_type,
            &inbox.id,
            Some(asset.drive_file_id.as_deref().unwrap()),
        )
        .await
        .unwrap();
    let path = engine.cached_original_path(&asset).unwrap();
    fs::remove_file(&path).unwrap();
    assert!(engine.original_path_or_download(id).await.is_err());
    assert!(!path.exists());
}
