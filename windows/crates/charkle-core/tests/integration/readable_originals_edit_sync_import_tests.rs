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
    let saved = engine.fetch_asset(asset.id).unwrap().unwrap();
    let updated_drive_id = saved.drive_file_id.clone().expect("bound after replace");
    assert_eq!(
        transport.download_data(&updated_drive_id).await.unwrap(),
        edit
    );
    assert_eq!(
        transport
            .list_files(&inbox.id)
            .await
            .unwrap()
            .into_iter()
            .map(|f| f.id)
            .collect::<Vec<_>>(),
        vec![updated_drive_id.clone()]
    );
    assert!(engine
        .database()
        .pending_content_asset_ids(0, None)
        .unwrap()
        .is_empty());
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

        let synced_b_after = engine_b.fetch_asset(asset.id).unwrap().unwrap();
        let peer_drive_id = synced_b_after.drive_file_id.clone().unwrap();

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
            .find(|f| f.id == peer_drive_id)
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
        let post_conflict_drive_id = engine_a
            .fetch_asset(asset.id)
            .unwrap()
            .unwrap()
            .drive_file_id
            .unwrap();
        assert_eq!(
            transport
                .download_data(&post_conflict_drive_id)
                .await
                .unwrap(),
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
        assert_ne!(copy_drive_id, post_conflict_drive_id);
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
    let active_binding = engine
        .fetch_asset(asset.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();
    assert_eq!(
        inner_drive.download_data(&copy_drive).await.unwrap(),
        remote_bytes
    );
    assert_eq!(
        inner_drive.download_data(&active_binding).await.unwrap(),
        local_bytes
    );

    // changedAgainPendingContent + missingPendingContent
    let remote_before = inner_drive.download_data(&active_binding).await.unwrap();
    write_content_and_record(b"first edit", &orig, asset.id, &engine).await;
    fs::write(&orig, b"second edit before refresh").unwrap();
    engine.sync_now().await.unwrap();
    assert_eq!(
        inner_drive.download_data(&active_binding).await.unwrap(),
        remote_before,
        "drifted bytes must wait for newer content op"
    );

    // missingPendingContent: deleting original skips replacement without failing sync
    write_content_and_record(b"missing edit", &orig, asset.id, &engine).await;
    engine.media().remove_original_entry(&orig).unwrap();
    let missing_report = engine.sync_now().await.unwrap();
    assert!(missing_report.content_conflicts.is_empty());
    assert_eq!(
        inner_drive.download_data(&active_binding).await.unwrap(),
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
        "已导入素材；1 项无法移至系统回收站，已保留原文件"
    );
    assert_eq!(
        LocalImportTransfer::format_move_summary_with_prefix(
            charkle_core::models::LocalImportMoveReport {
                moved: 2,
                unverified: 0,
                failed: 0,
            },
            Some("已导入「收件箱」(2 项)"),
        ),
        "已导入「收件箱」(2 项)，原文件已移至系统回收站"
    );
    assert_eq!(
        LocalImportTransfer::format_link_summary_with_prefix(2, 0, Some("已导入「作品集」(2 项)")),
        Some("已导入「作品集」(2 项)，已连接原文件".to_string())
    );
    assert_eq!(
        LocalImportTransfer::format_link_summary_with_prefix(1, 2, Some("已导入「收件箱」(3 项)")),
        Some("已导入「收件箱」(3 项)（1 项已连接，2 项已复制）".to_string())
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
            true,
            true,
        ),
        Some(LocalImportMode::Copy)
    );
    assert_eq!(
        LocalImportTransfer::resolve_mode(
            LocalImportMode::Ask,
            LocalImportSurface::Background,
            Some(LocalImportMode::Move),
            true,
            false,
        ),
        Some(LocalImportMode::Move)
    );
    assert_eq!(
        LocalImportTransfer::resolve_mode(
            LocalImportMode::Ask,
            LocalImportSurface::MainWindow,
            None,
            true,
            false,
        ),
        None
    );
    assert_eq!(
        LocalImportTransfer::resolve_mode(
            LocalImportMode::Ask,
            LocalImportSurface::MainWindow,
            None,
            false,
            true,
        ),
        None
    );
    assert_eq!(
        LocalImportTransfer::resolve_mode(
            LocalImportMode::Link,
            LocalImportSurface::MainWindow,
            None,
            false,
            false,
        ),
        Some(LocalImportMode::Copy)
    );
    assert_eq!(
        LocalImportTransfer::resolve_mode(
            LocalImportMode::Link,
            LocalImportSurface::Background,
            None,
            false,
            true,
        ),
        Some(LocalImportMode::Link)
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

// =========================================================================
// Fault-injection & PRD safety hardening regression tests
// =========================================================================

#[tokio::test]
async fn deleting_externally_modified_linked_asset_does_not_trash_unrelated_remote_file() {
    let dir = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let lib = dir.path().join("lib");
    let src = dir.path().join("linked.txt");
    fs::write(&src, b"content-A-at-import").unwrap();

    let cloud = Arc::new(InMemoryDriveTransport::new("example", 50));
    let engine = make_engine_with_transport(&lib, Some(cloud.clone()));
    engine.save_sync_config(cloud_sync_config()).unwrap();

    // Seed an unrelated remote file containing bytes B on Drive.
    let root = cloud
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let inbox = cloud
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    let unrelated = cloud
        .upload_data(
            b"content-B-unrelated-remote",
            "unrelated.txt",
            "text/plain",
            &inbox.id,
            None,
        )
        .await
        .unwrap();

    // Import linked asset with bytes A (DB records SHA256(A)), then externally overwrite it with B.
    let linked_asset = engine
        .ingest_linked_local_paths(vec![src.clone()], None, None)
        .await
        .unwrap()
        .assets
        .remove(0);
    let sha_a = linked_asset.content_hash.clone();
    fs::write(&src, b"content-B-unrelated-remote").unwrap();
    let digests_b = MediaPipeline::digests(&src).unwrap();

    // Trash & permanently delete the linked asset while its on-disk file has changed to B.
    engine
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![linked_asset.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    assert_eq!(
        engine
            .permanently_delete_assets(&[linked_asset.id])
            .unwrap()
            .deleted_count,
        1
    );

    // Must NOT write a poisoned `deleted.md5.<MD5(B)>` tombstone!
    let md5_tombstone: Option<charkle_core::models::sync::DeletedAssetFingerprint> = engine
        .database()
        .state(&format!("deleted.md5.{}", digests_b.md5))
        .unwrap();
    assert!(
        md5_tombstone.is_none(),
        "externally modified linked source must not poison deleted.md5.*"
    );
    let sha_tombstone: Option<charkle_core::models::sync::DeletedAssetFingerprint> = engine
        .database()
        .state(&format!("deleted.content.{sha_a}"))
        .unwrap();
    assert!(sha_tombstone.as_ref().is_some_and(|fp| fp.md5.is_none()));

    // Even if a poisoned legacy tombstone `deleted.md5.<MD5(B)>` pointing to SHA256(A) already
    // existed in SQLite, sync reconcile must verify remote SHA-256 and spare `unrelated`.
    let poisoned = charkle_core::models::sync::DeletedAssetFingerprint {
        asset_id: linked_asset.id,
        sha256: sha_a,
        md5: Some(digests_b.md5.clone()),
        file_name: linked_asset.file_name.clone(),
        deleted_at: Utc::now(),
    };
    engine
        .database()
        .set_state(&format!("deleted.md5.{}", digests_b.md5), Some(&poisoned))
        .unwrap();

    engine.sync_now().await.unwrap();
    let remaining = cloud.list_files(&inbox.id).await.unwrap();
    assert!(
        remaining.iter().any(|f| f.id == unrelated.id && !f.trashed),
        "unrelated remote file must not be trashed by mismatched deleted.md5 tombstone"
    );
}

struct ToctouMutatingTransport {
    inner: Arc<InMemoryDriveTransport>,
    mutate_on_upload: Mutex<Option<(std::path::PathBuf, Vec<u8>)>>,
    corrupt_returned_md5: std::sync::atomic::AtomicBool,
    list_files_calls: std::sync::atomic::AtomicUsize,
}

#[async_trait]
impl DriveTransport for ToctouMutatingTransport {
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
        self.list_files_calls
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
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
        // Simulate external save occurring right before the transport reads the file to upload.
        if let Some((target, new_bytes)) = self.mutate_on_upload.lock().unwrap().take() {
            fs::write(&target, &new_bytes).unwrap();
        }
        let mut uploaded = self
            .inner
            .upload_file(local_path, name, mime_type, parent_id, existing_file_id)
            .await?;
        if self
            .corrupt_returned_md5
            .load(std::sync::atomic::Ordering::SeqCst)
        {
            uploaded.md5_checksum = Some("00000000000000000000000000000000".to_string());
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

#[tokio::test]
async fn linked_upload_snapshot_prevents_toctou_hash_mismatch_and_rejects_bad_remote_md5() {
    let dir = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let src = dir.path().join("artwork.txt");
    fs::write(&src, b"version-1-bytes").unwrap();

    let cloud_inner = Arc::new(InMemoryDriveTransport::new("example", 50));
    let transport_a = Arc::new(ToctouMutatingTransport {
        inner: cloud_inner.clone(),
        mutate_on_upload: Mutex::new(Some((src.clone(), b"version-2-saved-mid-upload".to_vec()))),
        corrupt_returned_md5: std::sync::atomic::AtomicBool::new(false),
        list_files_calls: std::sync::atomic::AtomicUsize::new(0),
    });

    let engine_a = make_engine_with_transport(&dir.path().join("dev_a"), Some(transport_a.clone()));
    engine_a.save_sync_config(cloud_sync_config()).unwrap();
    let asset = engine_a
        .ingest_linked_local_paths(vec![src.clone()], None, None)
        .await
        .unwrap()
        .assets
        .remove(0);

    // Sync uploads from immutable snapshot of version-1 even though `src` is overwritten to
    // version-2 inside `upload_file`!
    engine_a.sync_now().await.unwrap();
    assert_eq!(fs::read(&src).unwrap(), b"version-2-saved-mid-upload");
    let bound = engine_a.fetch_asset(asset.id).unwrap().unwrap();
    let remote_id = bound.drive_file_id.clone().expect("bound on cloud");
    assert_eq!(
        cloud_inner.download_data(&remote_id).await.unwrap(),
        b"version-1-bytes"
    );

    // Second device downloads the uploaded original without SHA-256 mismatch rejection!
    let engine_b = make_engine_with_transport(&dir.path().join("dev_b"), Some(cloud_inner.clone()));
    engine_b.save_sync_config(cloud_sync_config()).unwrap();
    engine_b.sync_now().await.unwrap();
    let downloaded_b = engine_b.original_path_or_download(asset.id).await.unwrap();
    assert_eq!(fs::read(&downloaded_b).unwrap(), b"version-1-bytes");

    // Corrupt remote md5_checksum must fail before binding and trash the corrupt remote upload.
    let src2 = dir.path().join("bad_md5.txt");
    fs::write(&src2, b"clean-bytes").unwrap();
    transport_a
        .corrupt_returned_md5
        .store(true, std::sync::atomic::Ordering::SeqCst);
    let asset2 = engine_a
        .ingest_linked_local_paths(vec![src2], None, None)
        .await
        .unwrap()
        .assets
        .remove(0);
    assert!(engine_a.sync_now().await.is_err());
    let still_unbound = engine_a.fetch_asset(asset2.id).unwrap().unwrap();
    assert!(
        still_unbound.drive_file_id.is_none(),
        "must not bind remote ID when returned MD5 mismatches snapshot"
    );
}

#[tokio::test]
async fn backend_switch_uploads_incompatible_linked_bindings_and_disconnected_source_keeps_fast_path(
) {
    let dir = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let mounted_src = dir.path().join("legacy_mounted.txt");
    let icloud_src = dir.path().join("legacy_icloud.txt");
    let unplugged_src = dir.path().join("unplugged_drive.txt");
    fs::write(&mounted_src, b"mounted-bytes").unwrap();
    fs::write(&icloud_src, b"icloud-bytes").unwrap();
    fs::write(&unplugged_src, b"external-drive-bytes").unwrap();

    let cloud_inner = Arc::new(InMemoryDriveTransport::new("example", 50));
    let probe = Arc::new(ToctouMutatingTransport {
        inner: cloud_inner.clone(),
        mutate_on_upload: Mutex::new(None),
        corrupt_returned_md5: std::sync::atomic::AtomicBool::new(false),
        list_files_calls: std::sync::atomic::AtomicUsize::new(0),
    });

    let engine = make_engine_with_transport(&dir.path().join("lib"), Some(probe.clone()));
    engine.save_sync_config(cloud_sync_config()).unwrap();

    let imported = engine
        .ingest_linked_local_paths(
            vec![
                mounted_src.clone(),
                icloud_src.clone(),
                unplugged_src.clone(),
            ],
            None,
            None,
        )
        .await
        .unwrap()
        .assets;
    assert_eq!(imported.len(), 3);

    // Simulate legacy incompatible remote bindings from Mounted / iCloud backends and clear
    // pending ops so only `unbound_cloud_linked_asset_ids` can discover them!
    let mut a_mounted = engine.fetch_asset(imported[0].id).unwrap().unwrap();
    a_mounted.drive_file_id = Some("mounted-path:Charkle/Inbox/legacy_mounted.txt".to_string());
    engine.database().put_asset(&a_mounted).unwrap();

    let mut a_icloud = engine.fetch_asset(imported[1].id).unwrap().unwrap();
    a_icloud.drive_file_id = Some("icloud:Charkle/Inbox/legacy_icloud.txt".to_string());
    engine.database().put_asset(&a_icloud).unwrap();

    let pending = engine
        .database()
        .pending_ops::<charkle_core::models::sync::SyncOperation>(1000)
        .unwrap();
    if let Some((last_seq, _)) = pending.last() {
        engine.database().acknowledge_ops(*last_seq).unwrap();
    }

    // Unplug the third linked source BEFORE switching to cloud sync.
    fs::remove_file(&unplugged_src).unwrap();

    // Sync #1: uploads both readable legacy-bound linked assets onto the new cloud transport.
    engine.sync_now().await.unwrap();
    let updated_mounted = engine.fetch_asset(a_mounted.id).unwrap().unwrap();
    let updated_icloud = engine.fetch_asset(a_icloud.id).unwrap().unwrap();
    let updated_unplugged = engine.fetch_asset(imported[2].id).unwrap().unwrap();
    assert!(
        updated_mounted
            .drive_file_id
            .as_deref()
            .is_some_and(|id| probe.accepts_remote_id(id)),
        "mounted-path linked asset must re-upload on cloud switch"
    );
    assert!(
        updated_icloud
            .drive_file_id
            .as_deref()
            .is_some_and(|id| probe.accepts_remote_id(id)),
        "icloud: linked asset must re-upload on cloud switch"
    );
    assert!(
        updated_unplugged.drive_file_id.is_none(),
        "disconnected linked asset remains unbound without failing sync"
    );

    // Advance start_page_token past Sync #1's own uploads so the session is warm and clean.
    assert!(engine.sync_quietly_if_ready(false).await.unwrap().is_some());

    // Steady-state background sync with `unplugged_src` STILL missing MUST hit zero-change
    // fast path (`list_files_calls` stays identical)!
    let list_calls_before_fast = probe
        .list_files_calls
        .load(std::sync::atomic::Ordering::SeqCst);
    assert!(engine.sync_quietly_if_ready(false).await.unwrap().is_some());
    let list_calls_after_fast = probe
        .list_files_calls
        .load(std::sync::atomic::Ordering::SeqCst);
    assert_eq!(
        list_calls_before_fast, list_calls_after_fast,
        "disconnected linked source must not defeat zero-change fast path"
    );

    // Reconnect external drive -> next quiet sync automatically bypasses fast path and uploads!
    fs::write(&unplugged_src, b"external-drive-bytes").unwrap();
    assert!(engine.sync_quietly_if_ready(false).await.unwrap().is_some());
    assert!(
        probe
            .list_files_calls
            .load(std::sync::atomic::Ordering::SeqCst)
            > list_calls_after_fast,
        "reconnected linked source must bypass fast path to upload"
    );
    let reconnected = engine.fetch_asset(imported[2].id).unwrap().unwrap();
    let reconnected_id = reconnected
        .drive_file_id
        .expect("reconnected linked source must upload automatically");
    assert_eq!(
        cloud_inner.download_data(&reconnected_id).await.unwrap(),
        b"external-drive-bytes"
    );
}

struct MockRelocationResolver {
    identity: String,
    resolved: Mutex<std::path::PathBuf>,
}

impl charkle_core::media::LinkedOriginalResolver for MockRelocationResolver {
    fn identity(&self, path: &Path) -> Option<String> {
        let target = self.resolved.lock().unwrap();
        let norm = |p: &Path| {
            fs::canonicalize(p)
                .map(|c| MediaPipeline::strip_windows_verbatim_prefix(&c))
                .unwrap_or_else(|_| MediaPipeline::strip_windows_verbatim_prefix(p))
        };
        (norm(path) == norm(&target)).then(|| self.identity.clone())
    }

    fn resolve(&self, identity: &str) -> Option<std::path::PathBuf> {
        (identity == self.identity).then(|| self.resolved.lock().unwrap().clone())
    }
}

#[tokio::test]
async fn linked_relocation_heals_sqlite_trash_guards_originals_boundary_and_unavailable_message() {
    // 1. Verbatim prefix stripping for both drive and UNC paths
    assert_eq!(
        MediaPipeline::strip_windows_verbatim_prefix(Path::new(
            r"\\?\C:\Workspace\Fixtures\shot.png"
        )),
        std::path::PathBuf::from(r"C:\Workspace\Fixtures\shot.png")
    );
    assert_eq!(
        MediaPipeline::strip_windows_verbatim_prefix(Path::new(r"\\?\UNC\nas\share\shot.png")),
        std::path::PathBuf::from(r"\\nas\share\shot.png")
    );

    // 2. Same-volume relocation healing writes back SQLite `linked_original_path` silently
    let dir = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let lib = dir.path().join("lib");
    let orig_src = dir.path().join("before_move.txt");
    let moved_src = dir.path().join("after_move.txt");
    fs::write(&orig_src, b"relocatable").unwrap();

    let resolver = Arc::new(MockRelocationResolver {
        identity: "vol:1:file:99".to_string(),
        resolved: Mutex::new(orig_src.clone()),
    });
    fs::create_dir_all(&lib).unwrap();
    let db = Arc::new(LibraryDatabase::open(&lib.join("Library.sqlite3")).unwrap());
    let media = MediaPipeline::new(&lib)
        .unwrap()
        .with_linked_original_resolver(resolver.clone());
    let engine = LiveCharkleEngine::new(
        db,
        media,
        Arc::new(InMemorySecretVault::default()),
        Arc::new(NoopOcrProvider),
        Arc::new(BasicVolumeMountInspector),
        None,
    );

    let asset = engine
        .ingest_linked_local_paths(vec![orig_src.clone()], None, None)
        .await
        .unwrap()
        .assets
        .remove(0);
    let pending_before = engine
        .database()
        .pending_ops::<charkle_core::models::sync::SyncOperation>(1000)
        .unwrap()
        .len();

    // Move the external file on the same volume and point the mock file-ID resolver at it.
    fs::rename(&orig_src, &moved_src).unwrap();
    *resolver.resolved.lock().unwrap() = moved_src.clone();

    let resolved = engine.original_path_or_download(asset.id).await.unwrap();
    assert_eq!(
        fs::canonicalize(&resolved).unwrap(),
        fs::canonicalize(&moved_src).unwrap()
    );
    let healed = engine.fetch_asset(asset.id).unwrap().unwrap();
    assert_eq!(
        healed.linked_original_path.as_deref(),
        Some(moved_src.to_string_lossy().as_ref()),
        "relocation healing must silently persist new linked_original_path to SQLite"
    );
    let pending_after = engine
        .database()
        .pending_ops::<charkle_core::models::sync::SyncOperation>(1000)
        .unwrap()
        .len();
    assert_eq!(
        pending_before, pending_after,
        "silent linked_original_path writeback must not enqueue a sync op"
    );

    // 3. `remove_original_entry` must refuse to delete any file outside `Originals/`!
    assert!(engine.media().remove_original_entry(&moved_src).is_err());
    assert!(
        moved_src.is_file(),
        "external linked file must remain intact"
    );

    // 4. Trash-path rejection covers `$Recycle.Bin`, `RECYCLER`, `.Trash`, `.Trashes`
    for trash_dir_name in ["$Recycle.Bin", "RECYCLER", ".Trash", ".Trashes"] {
        let trash_dir = dir.path().join(trash_dir_name);
        fs::create_dir_all(&trash_dir).unwrap();
        let trashed_file = trash_dir.join("moved.txt");
        fs::write(&trashed_file, b"in-trash").unwrap();
        *resolver.resolved.lock().unwrap() = trashed_file.clone();
        let mut probe_asset = healed.clone();
        probe_asset.linked_original_path = Some(trashed_file.to_string_lossy().into_owned());
        assert!(
            engine.media().linked_original(&probe_asset).is_none(),
            "linked_original must reject files inside {trash_dir_name}"
        );
    }

    // 5. Missing linked original with no cloud copy returns explicit Chinese availability error
    fs::remove_file(&moved_src).unwrap();
    let err = engine
        .original_path_or_download(asset.id)
        .await
        .expect_err("missing unbacked linked original must error");
    assert!(
        err.to_string()
            .contains("连接的原文件不可用，请确认原存放目录或外置磁盘已就绪。"),
        "unexpected error message: {err}"
    );
}

struct Round2FaultTransport {
    inner: Arc<InMemoryDriveTransport>,
    change_after_verify: Mutex<Option<RemoteDriveFile>>,
    corrupt_uploads: std::sync::atomic::AtomicBool,
    list_files_calls: std::sync::atomic::AtomicUsize,
}

impl Round2FaultTransport {
    fn new(email: &str) -> Arc<Self> {
        Arc::new(Self {
            inner: Arc::new(InMemoryDriveTransport::new(email, 50)),
            change_after_verify: Mutex::new(None),
            corrupt_uploads: std::sync::atomic::AtomicBool::new(false),
            list_files_calls: std::sync::atomic::AtomicUsize::new(0),
        })
    }
}

#[async_trait]
impl DriveTransport for Round2FaultTransport {
    fn display_name(&self) -> &str {
        self.inner.display_name()
    }
    fn supports_global_change_feed_fast_path(&self) -> bool {
        self.inner.supports_global_change_feed_fast_path()
    }
    fn fast_path_account_key(&self) -> Option<String> {
        self.inner.fast_path_account_key()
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
        self.list_files_calls
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
        self.inner.list_files(folder_id).await
    }
    async fn download_data(&self, file_id: &str) -> CoreResult<Vec<u8>> {
        self.inner.download_data(file_id).await
    }
    async fn download_file(&self, file_id: &str, destination: &Path) -> CoreResult<()> {
        self.inner.download_file(file_id, destination).await?;
        if destination
            .file_name()
            .is_some_and(|n| n.to_string_lossy().starts_with("verify-"))
        {
            let change = self.change_after_verify.lock().unwrap().take();
            if let Some(old) = change {
                assert_eq!(file_id, old.id);
                self.inner
                    .upload_data(
                        b"new remote B",
                        &old.name,
                        &old.mime_type,
                        &old.parents[0],
                        Some(file_id),
                    )
                    .await?;
            }
        }
        Ok(())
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
        if self
            .corrupt_uploads
            .load(std::sync::atomic::Ordering::SeqCst)
        {
            return self
                .inner
                .upload_data(
                    b"corrupt replacement",
                    name,
                    mime_type,
                    parent_id,
                    existing_file_id,
                )
                .await;
        }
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

#[tokio::test]
async fn path_tombstone_preserves_new_content_before_and_after_delete_sync() {
    use charkle_core::sync::{DriveSyncEngine, LocalFolderTransport};

    let dir = tempdir().unwrap();
    let remote_root = dir.path().join("remote");
    fs::create_dir(&remote_root).unwrap();
    let engine = make_engine_with_transport(&dir.path().join("lib"), None);
    let cfg = DriveSyncConfig {
        mode: DriveTransportMode::LocalOnly,
        ..cloud_sync_config()
    };
    engine.save_sync_config(cfg.clone()).unwrap();
    let db = Arc::new(LibraryDatabase::open(&dir.path().join("lib/Library.sqlite3")).unwrap());
    let sync = DriveSyncEngine::new(
        db.clone(),
        MediaPipeline::new(dir.path().join("lib")).unwrap(),
    );
    let transport = LocalFolderTransport::new(&remote_root);

    // Case 1: New file B placed at same path BEFORE delete sync runs must survive!
    let asset_a = engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "Draft".into(),
                text: "Initial A".into(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    sync.sync(&transport, &cfg, true).await.unwrap();
    let drive_id = db
        .asset(asset_a.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();
    let rel = drive_id
        .strip_prefix("mounted-path:")
        .expect("canonical local folder ID");
    let file = remote_root.join(rel);
    assert!(file.exists());

    engine
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![asset_a.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    assert_eq!(
        engine
            .permanently_delete_assets(&[asset_a.id])
            .unwrap()
            .deleted_count,
        1
    );

    fs::write(&file, b"new owner B").unwrap();
    sync.sync(&transport, &cfg, true).await.unwrap();
    assert!(
        file.exists(),
        "new owner B must not be deleted by path tombstone"
    );
    assert_eq!(fs::read(&file).unwrap(), b"new owner B");

    // Case 2: Delete A normally (A actually deleted on disk), then put new owner C at same path
    // BEFORE next sync sees the path absent — C must survive and never be killed by stale marker!
    let asset_a2 = engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "Second".into(),
                text: "Original A2".into(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    sync.sync(&transport, &cfg, true).await.unwrap();
    let drive_id2 = db
        .asset(asset_a2.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();
    let file2 = remote_root.join(drive_id2.strip_prefix("mounted-path:").unwrap());
    assert!(file2.exists());

    engine
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![asset_a2.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    assert_eq!(
        engine
            .permanently_delete_assets(&[asset_a2.id])
            .unwrap()
            .deleted_count,
        1
    );
    sync.sync(&transport, &cfg, true).await.unwrap();
    assert!(!file2.exists(), "matching original A2 must be removed");

    fs::write(&file2, b"new owner C after delete sync").unwrap();
    sync.sync(&transport, &cfg, true).await.unwrap();
    assert!(
        file2.exists(),
        "new owner C must survive persisted path marker"
    );
    assert_eq!(fs::read(&file2).unwrap(), b"new owner C after delete sync");
}

#[tokio::test]
async fn content_tombstone_preserves_same_id_updated_after_verify_primary_and_secondary() {
    use charkle_core::sync::{DriveSyncEngine, SyncExecutionOptions};

    // 1. Primary backend (`deleted.md5.*`): remote file changes A -> B right after `verify-*`.
    let dir = tempdir().unwrap();
    let transport = Round2FaultTransport::new("primary@example.com");
    let engine = make_engine_with_transport(dir.path(), Some(transport.clone()));
    engine.save_sync_config(cloud_sync_config()).unwrap();
    let asset = engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "Draft".into(),
                text: "Initial A".into(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    let orig_path = MediaPipeline::new(dir.path())
        .unwrap()
        .stored_original(&asset)
        .unwrap();
    let bytes_a = fs::read(orig_path).unwrap();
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

    let root = transport
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let inbox = transport
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    let same = transport
        .upload_data(&bytes_a, "other-name.md", "text/markdown", &inbox.id, None)
        .await
        .unwrap();
    *transport.change_after_verify.lock().unwrap() = Some(same.clone());

    engine.sync_now().await.unwrap();
    assert!(
        transport.change_after_verify.lock().unwrap().is_none(),
        "SHA-256 verification must have executed"
    );
    assert!(
        transport
            .list_files(&inbox.id)
            .await
            .unwrap()
            .iter()
            .any(|f| f.id == same.id),
        "concurrently updated remote B at same ID must NOT be trashed"
    );
    assert_eq!(
        transport.download_data(&same.id).await.unwrap(),
        b"new remote B"
    );
    assert_eq!(
        engine
            .database()
            .state::<bool>(&format!("deleted.drive.{}", same.id))
            .unwrap(),
        None,
        "must never write unconditional deleted.drive.<id> for content tombstone"
    );

    // 2. Secondary backend (`2a`): same-ID remote file changes A -> B right after `verify-*`.
    let sec_dir = tempdir().unwrap();
    let sec_transport = Round2FaultTransport::new("secondary@example.com");
    let sec_engine = make_engine_with_transport(sec_dir.path(), None);
    let cfg = cloud_sync_config();
    let sec_asset = sec_engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "SecDraft".into(),
                text: "Secondary A".into(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    let sec_db = Arc::new(LibraryDatabase::open(&sec_dir.path().join("Library.sqlite3")).unwrap());
    let sec_sync =
        DriveSyncEngine::new(sec_db.clone(), MediaPipeline::new(sec_dir.path()).unwrap());
    let opts = SyncExecutionOptions {
        backend_id: Some(Uuid::new_v4()),
        is_primary_backend: false,
        defer_op_pruning: true,
        ..Default::default()
    };
    sec_sync
        .sync_with_options(sec_transport.as_ref(), &cfg, false, opts.clone())
        .await
        .unwrap();
    let sec_root = sec_transport
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let sec_inbox = sec_transport
        .find_or_create_folder("Inbox", &sec_root.id)
        .await
        .unwrap();
    let sec_remote = sec_transport
        .list_files(&sec_inbox.id)
        .await
        .unwrap()
        .remove(0);

    sec_engine
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![sec_asset.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    assert_eq!(
        sec_engine
            .permanently_delete_assets(&[sec_asset.id])
            .unwrap()
            .deleted_count,
        1
    );
    *sec_transport.change_after_verify.lock().unwrap() = Some(sec_remote.clone());
    sec_sync
        .sync_with_options(sec_transport.as_ref(), &cfg, false, opts)
        .await
        .unwrap();
    assert!(sec_transport.change_after_verify.lock().unwrap().is_none());
    assert!(
        sec_transport
            .list_files(&sec_inbox.id)
            .await
            .unwrap()
            .iter()
            .any(|f| f.id == sec_remote.id),
        "secondary conditional delete must preserve concurrently updated remote B"
    );
    assert_eq!(
        sec_transport.download_data(&sec_remote.id).await.unwrap(),
        b"new remote B"
    );
}

#[tokio::test]
async fn unprojected_replacement_never_publishes_content_ops_or_advances_cursor_primary_and_secondary(
) {
    use charkle_core::models::sync::{SyncLogLine, SyncOperationChange};
    use charkle_core::sync::{DriveSyncEngine, SyncExecutionOptions};

    // 1. Primary backend: Staging failure must return Err and never publish/acknowledge B;
    // drifted local bytes must return Ok while keeping content op unpublished/unacknowledged!
    let lib = tempdir().unwrap();
    let cloud = Round2FaultTransport::new("primary-unproj@example.com");
    let engine = make_engine_with_transport(lib.path(), Some(cloud.clone()));
    engine.save_sync_config(cloud_sync_config()).unwrap();
    let asset = engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "Draft".into(),
                text: "Initial A".into(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    engine.sync_now().await.unwrap();
    let id = engine
        .fetch_asset(asset.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();
    let original = engine.original_path_or_download(asset.id).await.unwrap();
    let old = cloud.download_data(&id).await.unwrap();
    let edit_b = write_content_and_record(b"version B", &original, asset.id, &engine).await;

    let staging = lib.path().join("Staging");
    fs::remove_dir_all(&staging).unwrap();
    fs::write(&staging, "injected staging failure").unwrap();
    assert!(
        engine.sync_now().await.is_err(),
        "staging write failure must fail sync instead of swallowing error"
    );
    assert!(
        engine
            .database()
            .pending_content_asset_ids(0, None)
            .unwrap()
            .contains(&asset.id),
        "unprojected content op must stay queued after staging error"
    );
    assert_eq!(cloud.download_data(&id).await.unwrap(), old);

    // Restore Staging, then drift local file to unrecorded C before sync:
    // sync succeeds cleanly without touching remote AND without publishing B's contentHash!
    fs::remove_file(&staging).unwrap();
    fs::create_dir(&staging).unwrap();
    fs::write(&original, b"version C unrecorded").unwrap();
    let drifted_report = engine.sync_now().await.unwrap();
    assert_eq!(drifted_report.uploaded_ops, 0);
    assert!(
        engine
            .database()
            .pending_content_asset_ids(0, None)
            .unwrap()
            .contains(&asset.id),
        "drifted content op must remain unacknowledged until projected"
    );
    assert_eq!(cloud.download_data(&id).await.unwrap(), old);

    let root = cloud
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let system = cloud
        .find_or_create_folder(".charkle", &root.id)
        .await
        .unwrap();
    let ops = cloud
        .find_or_create_folder("ops", &system.id)
        .await
        .unwrap();
    let mut published = String::new();
    for file in cloud.list_files(&ops.id).await.unwrap() {
        published
            .push_str(&String::from_utf8(cloud.download_data(&file.id).await.unwrap()).unwrap());
    }
    let published_b = published.lines().any(|line| {
        let log: SyncLogLine = serde_json::from_str(line).unwrap();
        match log.operation.change {
            SyncOperationChange::Asset(delta) if delta.id == asset.id => {
                delta
                    .fields
                    .get("contentHash")
                    .and_then(|bytes| serde_json::from_slice::<String>(bytes).ok())
                    .as_deref()
                    == Some(edit_b.content_hash.as_str())
            }
            _ => false,
        }
    });
    assert!(
        !published_b,
        "remote ops log must NEVER contain unprojected contentHash B"
    );

    // 2. Secondary backend: Staging failure errors keeping cursor; drifted bytes holds cursor
    // and publishes 0 ops; refreshing C then projects C and advances cursor cleanly!
    let sec_lib = tempdir().unwrap();
    let sec_transport = Round2FaultTransport::new("secondary-unproj@example.com");
    let sec_engine = make_engine_with_transport(sec_lib.path(), None);
    let cfg = cloud_sync_config();
    let sec_asset = sec_engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "SecDraft".into(),
                text: "Initial A".into(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    let sec_db = Arc::new(LibraryDatabase::open(&sec_lib.path().join("Library.sqlite3")).unwrap());
    let sec_sync =
        DriveSyncEngine::new(sec_db.clone(), MediaPipeline::new(sec_lib.path()).unwrap());
    let backend_id = Uuid::new_v4();
    let opts = SyncExecutionOptions {
        backend_id: Some(backend_id),
        is_primary_backend: false,
        defer_op_pruning: true,
        ..Default::default()
    };
    sec_sync
        .sync_with_options(sec_transport.as_ref(), &cfg, false, opts.clone())
        .await
        .unwrap();
    let sec_orig = MediaPipeline::new(sec_lib.path())
        .unwrap()
        .stored_original(&sec_asset)
        .unwrap();
    write_content_and_record(b"version B", &sec_orig, sec_asset.id, &sec_engine).await;
    let scope: String = sec_db
        .state(&DriveSyncEngine::active_scope_state_key(backend_id))
        .unwrap()
        .unwrap();
    let cursor_key = DriveSyncEngine::scoped_op_cursor_key(&scope);
    let cursor_before = sec_db.state::<i64>(&cursor_key).unwrap().unwrap();

    // Inject Staging failure
    let sec_staging = sec_lib.path().join("Staging");
    fs::remove_dir_all(&sec_staging).unwrap();
    fs::write(&sec_staging, "injected staging failure").unwrap();
    assert!(sec_sync
        .sync_with_options(sec_transport.as_ref(), &cfg, false, opts.clone())
        .await
        .is_err());
    assert_eq!(
        sec_db.state::<i64>(&cursor_key).unwrap(),
        Some(cursor_before)
    );

    // Restore Staging & drift bytes to unrecorded C -> 0 ops uploaded, cursor NOT advanced!
    fs::remove_file(&sec_staging).unwrap();
    fs::create_dir(&sec_staging).unwrap();
    fs::write(&sec_orig, b"version C unrecorded").unwrap();
    let sec_drift_report = sec_sync
        .sync_with_options(sec_transport.as_ref(), &cfg, false, opts.clone())
        .await
        .unwrap();
    assert_eq!(
        sec_drift_report.uploaded_ops, 0,
        "secondary must not publish unprojected content op when digest drifted"
    );
    assert_eq!(
        sec_db.state::<i64>(&cursor_key).unwrap(),
        Some(cursor_before),
        "secondary cursor must NOT advance past unprojected content op"
    );

    // Record C cleanly -> next secondary sync projects C and advances cursor!
    write_content_and_record(b"version C recorded", &sec_orig, sec_asset.id, &sec_engine).await;
    let sec_recovered = sec_sync
        .sync_with_options(sec_transport.as_ref(), &cfg, false, opts)
        .await
        .unwrap();
    assert!(sec_recovered.uploaded_ops > 0);
    assert!(sec_db.state::<i64>(&cursor_key).unwrap().unwrap() > cursor_before);
    let sec_root = sec_transport
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let sec_inbox = sec_transport
        .find_or_create_folder("Inbox", &sec_root.id)
        .await
        .unwrap();
    let sec_files = sec_transport.list_files(&sec_inbox.id).await.unwrap();
    assert_eq!(sec_files.len(), 1);
    assert_eq!(
        sec_transport.download_data(&sec_files[0].id).await.unwrap(),
        b"version C recorded"
    );
}

#[tokio::test]
async fn staged_replacement_preserves_old_remote_object_on_corrupt_upload_primary_and_secondary() {
    use charkle_core::sync::{DriveSyncEngine, SyncExecutionOptions};

    for secondary in [false, true] {
        let lib = tempdir().unwrap();
        let transport = Round2FaultTransport::new("corrupt-replace@example.com");
        let engine = make_engine_with_transport(lib.path(), Some(transport.clone()));
        let cfg = cloud_sync_config();
        engine.save_sync_config(cfg.clone()).unwrap();
        let asset = engine
            .ingest(
                vec![CaptureInput::TextSnippet {
                    title: "Draft".into(),
                    text: "Good original A".into(),
                    source_url: None,
                }],
                None,
                None,
            )
            .await
            .unwrap()
            .remove(0);
        let db = Arc::new(LibraryDatabase::open(&lib.path().join("Library.sqlite3")).unwrap());
        let sync = DriveSyncEngine::new(db, MediaPipeline::new(lib.path()).unwrap());
        let opts = SyncExecutionOptions {
            backend_id: Some(Uuid::new_v4()),
            is_primary_backend: !secondary,
            defer_op_pruning: secondary,
            ..Default::default()
        };
        sync.sync_with_options(transport.as_ref(), &cfg, false, opts.clone())
            .await
            .unwrap();

        let root = transport
            .find_or_create_folder("Charkle", "root")
            .await
            .unwrap();
        let inbox = transport
            .find_or_create_folder("Inbox", &root.id)
            .await
            .unwrap();
        let remote = transport.list_files(&inbox.id).await.unwrap().remove(0);
        let original_good_bytes = transport.download_data(&remote.id).await.unwrap();
        let original_path = MediaPipeline::new(lib.path())
            .unwrap()
            .stored_original(&asset)
            .unwrap();

        write_content_and_record(b"version B", &original_path, asset.id, &engine).await;
        transport
            .corrupt_uploads
            .store(true, std::sync::atomic::Ordering::SeqCst);

        let err = sync
            .sync_with_options(transport.as_ref(), &cfg, false, opts)
            .await
            .unwrap_err();
        assert!(
            err.to_string().contains("MD5"),
            "secondary={secondary}: expected MD5 verification failure, got {err}"
        );

        let inbox_files = transport.list_files(&inbox.id).await.unwrap();
        assert_eq!(
            inbox_files.len(),
            1,
            "secondary={secondary}: bad staged upload must be cleaned up leaving only the old object"
        );
        assert_eq!(inbox_files[0].id, remote.id);
        assert_eq!(
            transport.download_data(&remote.id).await.unwrap(),
            original_good_bytes,
            "secondary={secondary}: old remote object bytes must remain 100% intact"
        );
    }
}

#[tokio::test]
async fn same_protocol_account_and_root_switch_uploads_readable_linked_assets() {
    use charkle_core::sync::{DriveSyncEngine, SyncExecutionOptions};

    let dir = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let lib = dir.path().join("lib");
    let source = dir.path().join("linked.txt");
    fs::write(&source, b"readable linked source").unwrap();

    let old_account = Round2FaultTransport::new("old@example.com");
    let new_account = Round2FaultTransport::new("new@example.com");
    // Offset ID allocation in new account so folder IDs differ while syntax stays identical.
    new_account
        .find_or_create_folder("unrelated root", "root")
        .await
        .unwrap();

    let cfg = cloud_sync_config();
    let engine = make_engine_with_transport(&lib, None);
    let db = Arc::new(LibraryDatabase::open(&lib.join("Library.sqlite3")).unwrap());
    let sync = DriveSyncEngine::new(db.clone(), MediaPipeline::new(&lib).unwrap());

    let asset_id = engine
        .ingest_linked_local_paths(vec![source], None, None)
        .await
        .unwrap()
        .assets[0]
        .id;

    // 1. Sync to old account -> uploads & binds in old scope; follow-up warm sync catches up
    // change token from that upload, then subsequent sync stays on zero-change fast path (0 `list_files`).
    sync.sync(old_account.as_ref(), &cfg, false).await.unwrap();
    let old_id = db.asset(asset_id).unwrap().unwrap().drive_file_id.unwrap();
    assert!(new_account.accepts_remote_id(&old_id));
    sync.sync_with_options(
        old_account.as_ref(),
        &cfg,
        false,
        SyncExecutionOptions {
            allow_fast_path_no_op: true,
            ..Default::default()
        },
    )
    .await
    .unwrap();

    let calls_before_fast = old_account
        .list_files_calls
        .load(std::sync::atomic::Ordering::SeqCst);
    sync.sync_with_options(
        old_account.as_ref(),
        &cfg,
        false,
        SyncExecutionOptions {
            allow_fast_path_no_op: true,
            ..Default::default()
        },
    )
    .await
    .unwrap();
    assert_eq!(
        old_account
            .list_files_calls
            .load(std::sync::atomic::Ordering::SeqCst),
        calls_before_fast,
        "same-account warm sync must stay on zero-change fast path"
    );

    // 2. Switch to a DIFFERENT account on the SAME protocol -> MUST upload readable linked asset!
    sync.sync_with_options(
        new_account.as_ref(),
        &cfg,
        false,
        SyncExecutionOptions {
            allow_fast_path_no_op: true,
            ..Default::default()
        },
    )
    .await
    .unwrap();
    let new_root = new_account
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let new_inbox = new_account
        .find_or_create_folder("Inbox", &new_root.id)
        .await
        .unwrap();
    let new_files = new_account.list_files(&new_inbox.id).await.unwrap();
    assert_eq!(
        new_files.len(),
        1,
        "switching to new account on same protocol must upload readable linked asset"
    );
    assert_eq!(
        new_account.download_data(&new_files[0].id).await.unwrap(),
        b"readable linked source"
    );
    assert_eq!(
        db.asset(asset_id)
            .unwrap()
            .unwrap()
            .drive_file_id
            .as_deref(),
        Some(new_files[0].id.as_str())
    );

    // 3. Switch ROOT FOLDER on the same new account -> MUST upload readable linked asset to new root!
    let mut alt_root_cfg = cfg.clone();
    alt_root_cfg.root_folder_name = "CharkleAltRoot".to_string();
    sync.sync_with_options(
        new_account.as_ref(),
        &alt_root_cfg,
        false,
        SyncExecutionOptions {
            allow_fast_path_no_op: true,
            ..Default::default()
        },
    )
    .await
    .unwrap();
    let alt_root = new_account
        .find_or_create_folder("CharkleAltRoot", "root")
        .await
        .unwrap();
    let alt_inbox = new_account
        .find_or_create_folder("Inbox", &alt_root.id)
        .await
        .unwrap();
    let alt_files = new_account.list_files(&alt_inbox.id).await.unwrap();
    assert_eq!(
        alt_files.len(),
        1,
        "switching root folder on same account must upload readable linked asset"
    );
    assert_eq!(
        new_account.download_data(&alt_files[0].id).await.unwrap(),
        b"readable linked source"
    );
}

struct KeylessOpsControllableTransport {
    inner: Arc<InMemoryDriveTransport>,
    fail_ops_upload: std::sync::atomic::AtomicBool,
    list_files_calls: std::sync::atomic::AtomicUsize,
}

impl KeylessOpsControllableTransport {
    fn new(email: &str) -> Arc<Self> {
        Arc::new(Self {
            inner: Arc::new(InMemoryDriveTransport::new(email, 50)),
            fail_ops_upload: std::sync::atomic::AtomicBool::new(false),
            list_files_calls: std::sync::atomic::AtomicUsize::new(0),
        })
    }
}

#[async_trait]
impl DriveTransport for KeylessOpsControllableTransport {
    fn display_name(&self) -> &str {
        self.inner.display_name()
    }
    fn supports_global_change_feed_fast_path(&self) -> bool {
        true
    }
    // Intentionally return `None` to verify `update_signed_in_account` clears fast-path cache.
    fn fast_path_account_key(&self) -> Option<String> {
        None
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
        self.list_files_calls
            .fetch_add(1, std::sync::atomic::Ordering::SeqCst);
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
        if self
            .fail_ops_upload
            .load(std::sync::atomic::Ordering::SeqCst)
            && name.ends_with(".jsonl")
        {
            return Err(CoreError::Http {
                status_code: 503,
                message: "injected ops upload failure".to_string(),
            });
        }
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

#[tokio::test]
async fn update_signed_in_account_clears_fast_path_session_and_reuploads_linked_assets() {
    use charkle_core::sync::{DriveSyncEngine, SyncExecutionOptions};

    let dir = tempfile::tempdir_in(env!("CARGO_MANIFEST_DIR")).unwrap();
    let lib = dir.path().join("lib");
    let source = dir.path().join("linked.txt");
    fs::write(&source, b"linked payload across account switch").unwrap();

    let account_1 = KeylessOpsControllableTransport::new("acct1@example.com");
    let account_2 = KeylessOpsControllableTransport::new("acct2@example.com");
    // Give account_2 enough history entries so account_1's numeric start_page_token would have
    // returned an empty change page if stale fast-path session were not invalidated!
    for i in 0..25 {
        account_2
            .find_or_create_folder(&format!("noise-{i}"), "root")
            .await
            .unwrap();
    }

    let cfg = cloud_sync_config();
    let engine = make_engine_with_transport(&lib, None);
    let db = Arc::new(LibraryDatabase::open(&lib.join("Library.sqlite3")).unwrap());
    let sync = DriveSyncEngine::new(db.clone(), MediaPipeline::new(&lib).unwrap());

    let asset_id = engine
        .ingest_linked_local_paths(vec![source], None, None)
        .await
        .unwrap()
        .assets[0]
        .id;

    // Warm up fast path on account_1.
    sync.sync(account_1.as_ref(), &cfg, false).await.unwrap();
    sync.sync_with_options(
        account_1.as_ref(),
        &cfg,
        false,
        SyncExecutionOptions {
            allow_fast_path_no_op: true,
            ..Default::default()
        },
    )
    .await
    .unwrap();
    let calls_before = account_1
        .list_files_calls
        .load(std::sync::atomic::Ordering::SeqCst);
    sync.sync_with_options(
        account_1.as_ref(),
        &cfg,
        false,
        SyncExecutionOptions {
            allow_fast_path_no_op: true,
            ..Default::default()
        },
    )
    .await
    .unwrap();
    assert_eq!(
        account_1
            .list_files_calls
            .load(std::sync::atomic::Ordering::SeqCst),
        calls_before
    );

    // Switch account via `update_signed_in_account`: must clear cached fast-path sessions even
    // when transport's `fast_path_account_key()` is `None`.
    let acct2_info = account_2.account_info().await.unwrap();
    sync.update_signed_in_account(Some(acct2_info), cfg.mode)
        .await;
    sync.sync_with_options(
        account_2.as_ref(),
        &cfg,
        false,
        SyncExecutionOptions {
            allow_fast_path_no_op: true,
            ..Default::default()
        },
    )
    .await
    .unwrap();

    let root2 = account_2
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let inbox2 = account_2
        .find_or_create_folder("Inbox", &root2.id)
        .await
        .unwrap();
    let files2 = account_2.list_files(&inbox2.id).await.unwrap();
    assert_eq!(
        files2.len(),
        1,
        "account switch must bypass stale fast path and upload linked asset to new account"
    );
    assert_eq!(
        account_2.download_data(&files2[0].id).await.unwrap(),
        b"linked payload across account switch"
    );
    assert_eq!(
        db.asset(asset_id)
            .unwrap()
            .unwrap()
            .drive_file_id
            .as_deref(),
        Some(files2[0].id.as_str())
    );
}

#[tokio::test]
async fn non_path_tombstone_mismatch_retires_markers_without_deferred_loop_and_remote_delete_persists_identity(
) {
    use charkle_core::db::library_db::DeletedRemoteIdentity;
    use charkle_core::sync::SyncExecutionOptions;

    let dir = tempdir().unwrap();
    let cloud = Round2FaultTransport::new("tombstone-nonpath@example.com");
    let dev_a = make_engine_with_transport(&dir.path().join("A"), Some(cloud.clone()));
    let dev_b = make_engine_with_transport(&dir.path().join("B"), Some(cloud.clone()));
    let cfg = cloud_sync_config();
    dev_a.save_sync_config(cfg.clone()).unwrap();
    dev_b.save_sync_config(cfg.clone()).unwrap();

    let asset = dev_a
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "DocA".into(),
                text: "Original version A".into(),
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
    let synced = dev_a.fetch_asset(asset.id).unwrap().unwrap();
    let drive_id = synced.drive_file_id.clone().unwrap();

    // Device A deletes asset permanently and syncs -> Device B pulls remote DeleteAsset op
    // and MUST record `deleted.identity.<drive_id>` with sha256 & bytes.
    dev_a
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![asset.id],
            is_trashed: Some(true),
            ..Default::default()
        })
        .unwrap();
    assert_eq!(
        dev_a
            .permanently_delete_assets(&[asset.id])
            .unwrap()
            .deleted_count,
        1
    );
    dev_a.sync_now().await.unwrap();
    dev_b.sync_now().await.unwrap();

    let b_ident = dev_b
        .database()
        .state::<DeletedRemoteIdentity>(&format!("deleted.identity.{drive_id}"))
        .unwrap()
        .expect("remote DeleteAsset op must persist deleted.identity.<id>");
    assert_eq!(
        b_ident.sha256.as_deref(),
        Some(synced.content_hash.as_str())
    );
    assert_eq!(b_ident.bytes, Some(synced.file_size_bytes));

    // Now test non-path tombstone mismatch: remote object at `other.id` is updated from A to B
    // while local DB holds `deleted.drive.<other.id>` + `deleted.identity.<other.id>` for A.
    let root = cloud
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let inbox = cloud
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    let remote_b = cloud
        .upload_data(
            b"brand new content B at same id",
            "reused.md",
            "text/markdown",
            &inbox.id,
            None,
        )
        .await
        .unwrap();
    dev_b
        .database()
        .set_state(&format!("deleted.drive.{}", remote_b.id), Some(&true))
        .unwrap();
    dev_b
        .database()
        .set_state(
            &format!("deleted.identity.{}", remote_b.id),
            Some(&DeletedRemoteIdentity {
                remote_id: remote_b.id.clone(),
                sha256: Some(synced.content_hash.clone()),
                bytes: Some(synced.file_size_bytes),
                md5: None,
            }),
        )
        .unwrap();

    // Sync 1: sees mismatch, preserves remote B, AND retires stale `deleted.drive.*` markers!
    dev_b.sync_now().await.unwrap();
    assert!(
        cloud
            .list_files(&inbox.id)
            .await
            .unwrap()
            .iter()
            .any(|f| f.id == remote_b.id),
        "mismatched non-path tombstone must preserve new remote version B"
    );
    assert_eq!(
        dev_b
            .database()
            .state::<bool>(&format!("deleted.drive.{}", remote_b.id))
            .unwrap(),
        None,
        "mismatched non-path tombstone marker must be retired"
    );
    assert_eq!(
        dev_b
            .database()
            .state::<DeletedRemoteIdentity>(&format!("deleted.identity.{}", remote_b.id))
            .unwrap(),
        None
    );

    // Sync 2: cleanly reconciles B into library and empties `deferred_file_ids`.
    dev_b.sync_now().await.unwrap();
    let discovered_b = dev_b
        .database()
        .asset_by_drive_id(&remote_b.id)
        .unwrap()
        .expect("reconciled B must be imported on next pass");
    assert!(!discovered_b.is_trashed);

    // Sync 3 (warm up token) + Sync 4 (fast path): zero `list_files` calls — NO infinite deferred loop!
    dev_b
        .sync_engine()
        .sync_with_options(
            cloud.as_ref(),
            &cfg,
            false,
            SyncExecutionOptions {
                allow_fast_path_no_op: true,
                ..Default::default()
            },
        )
        .await
        .unwrap();
    let calls_before_fast = cloud
        .list_files_calls
        .load(std::sync::atomic::Ordering::SeqCst);
    dev_b
        .sync_engine()
        .sync_with_options(
            cloud.as_ref(),
            &cfg,
            false,
            SyncExecutionOptions {
                allow_fast_path_no_op: true,
                ..Default::default()
            },
        )
        .await
        .unwrap();
    assert_eq!(
        cloud
            .list_files_calls
            .load(std::sync::atomic::Ordering::SeqCst),
        calls_before_fast,
        "after reconciling B, zero-change fast path must succeed without deferred loop"
    );
}

#[tokio::test]
async fn id_rotation_defers_old_id_cleanup_until_after_push_ops_and_refreshes_equal_size_peer_cache_and_conflicts(
) {
    let dir = tempdir().unwrap();
    let cloud = KeylessOpsControllableTransport::new("rotation@example.com");
    let dev_a = make_engine_with_transport(&dir.path().join("A"), Some(cloud.clone()));
    let dev_b = make_engine_with_transport(&dir.path().join("B"), Some(cloud.clone()));
    let dev_c = make_engine_with_transport(&dir.path().join("C"), Some(cloud.clone()));
    let cfg = cloud_sync_config();
    dev_a.save_sync_config(cfg.clone()).unwrap();
    dev_b.save_sync_config(cfg.clone()).unwrap();
    dev_c.save_sync_config(cfg.clone()).unwrap();

    // 1. All 3 devices sync the exact same 12-byte file ("Version AAAA") at id1.
    let asset = dev_a
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "RotateDoc".into(),
                text: "Version AAAA".into(),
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
    dev_c.sync_now().await.unwrap();

    let id1 = dev_a
        .fetch_asset(asset.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();
    // Ensure Device B has old bytes A cached in Originals/, and Device C has a pending equal-size
    // local edit ("Version CCCC", 12 bytes) queued before Device A's rotation arrives.
    let orig_a = dev_a.original_path_or_download(asset.id).await.unwrap();
    let orig_b = dev_b.original_path_or_download(asset.id).await.unwrap();
    let orig_c = dev_c.original_path_or_download(asset.id).await.unwrap();
    assert_eq!(fs::read(&orig_b).unwrap(), b"Version AAAA");
    write_content_and_record(b"Version CCCC", &orig_c, asset.id, &dev_c).await;

    // 2. Device A replaces with equal-size "Version BBBB" (12 bytes), while `push_ops` fails!
    // Old `id1` MUST remain alive on remote until `push_ops` succeeds!
    write_content_and_record(b"Version BBBB", &orig_a, asset.id, &dev_a).await;
    cloud
        .fail_ops_upload
        .store(true, std::sync::atomic::Ordering::SeqCst);
    assert!(
        dev_a.sync_now().await.is_err(),
        "injected ops upload failure must fail sync"
    );
    let root = cloud
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let inbox = cloud
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    let id2 = dev_a
        .fetch_asset(asset.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();
    assert_ne!(id2, id1);
    let inbox_during_failure = cloud.list_files(&inbox.id).await.unwrap();
    assert!(
        inbox_during_failure.iter().any(|f| f.id == id1),
        "old id1 must NOT be trashed before push_ops publishes driveFileID=id2"
    );
    assert!(
        inbox_during_failure.iter().any(|f| f.id == id2),
        "new verified id2 must exist on remote"
    );

    // 3. Retry Device A with ops upload restored -> `push_ops` succeeds AND cleans up old `id1`!
    cloud
        .fail_ops_upload
        .store(false, std::sync::atomic::Ordering::SeqCst);
    dev_a.sync_now().await.unwrap();
    let inbox_after_publish = cloud.list_files(&inbox.id).await.unwrap();
    assert_eq!(
        inbox_after_publish
            .iter()
            .map(|f| f.id.as_str())
            .collect::<Vec<_>>(),
        vec![id2.as_str()],
        "old id1 must be cleaned up immediately once push_ops publishes id2"
    );

    // 4. Peer Device B (clean, holding cached old "Version AAAA" of identical 12-byte size) syncs:
    // MUST refresh Originals/ to "Version BBBB" instead of staying stuck on stale A!
    dev_b.sync_now().await.unwrap();
    let b_after = dev_b.fetch_asset(asset.id).unwrap().unwrap();
    assert!(!b_after.is_trashed);
    assert_eq!(b_after.drive_file_id.as_deref(), Some(id2.as_str()));
    assert_eq!(dev_b.fetch_assets(&Default::default()).unwrap().len(), 1);
    let b_cached = dev_b.original_path_or_download(asset.id).await.unwrap();
    assert_eq!(
        fs::read(&b_cached).unwrap(),
        b"Version BBBB",
        "equal-size id1->id2 rotation must refresh peer's cached Originals/ bytes"
    );

    // 5. Peer Device C (holding pending equal-size local edit "Version CCCC") syncs:
    // MUST detect content conflict despite previous.is_none() and identical 12-byte length,
    // preserving BOTH "Version BBBB" and "Version CCCC" in a version stack!
    let c_report = dev_c.sync_now().await.unwrap();
    assert_eq!(
        c_report.content_conflicts.len(),
        1,
        "equal-size id1->id2 rotation with pending local edit must trigger conflict preservation"
    );
    let c_assets = dev_c.fetch_assets(&Default::default()).unwrap();
    assert_eq!(c_assets.len(), 2);
    let mut payloads: Vec<Vec<u8>> = Vec::new();
    for a in &c_assets {
        let p = dev_c.original_path_or_download(a.id).await.unwrap();
        payloads.push(fs::read(p).unwrap());
    }
    payloads.sort();
    assert_eq!(
        payloads,
        vec![b"Version BBBB".to_vec(), b"Version CCCC".to_vec()]
    );
}

#[tokio::test]
async fn missing_remote_inventory_with_pending_content_and_missing_local_never_publishes_unprojected_op(
) {
    let dir = tempdir().unwrap();
    let cloud = Round2FaultTransport::new("missing-remote-inv@example.com");
    let engine = make_engine_with_transport(dir.path(), Some(cloud.clone()));
    engine.save_sync_config(cloud_sync_config()).unwrap();

    let asset = engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "Vanished".into(),
                text: "Initial bytes".into(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    engine.sync_now().await.unwrap();
    let old_drive_id = engine
        .fetch_asset(asset.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();
    let orig = engine.original_path_or_download(asset.id).await.unwrap();

    // Queue a content edit, remove the remote file AND remove local original so neither remote
    // inventory nor local file exists during upload_physical.
    write_content_and_record(b"Unprojected new bytes", &orig, asset.id, &engine).await;
    cloud.trash_file(&old_drive_id).await.unwrap();
    engine.media().remove_original_entry(&orig).unwrap();

    let report = engine.sync_now().await.unwrap();
    assert_eq!(
        report.uploaded_ops, 0,
        "missing local original with missing remote file must never publish unprojected content op"
    );
    assert!(
        engine
            .database()
            .pending_content_asset_ids(0, None)
            .unwrap()
            .contains(&asset.id),
        "unprojected content op must remain unacknowledged"
    );
}

#[tokio::test]
async fn superseded_remote_waits_when_concurrent_projecting_op_truncates_publishable() {
    struct ConcurrentHookTransport {
        inner: Arc<InMemoryDriveTransport>,
        on_staged_upload: Mutex<Option<Box<dyn FnOnce() + Send>>>,
    }

    #[async_trait]
    impl DriveTransport for ConcurrentHookTransport {
        fn display_name(&self) -> &str {
            self.inner.display_name()
        }
        fn supports_global_change_feed_fast_path(&self) -> bool {
            self.inner.supports_global_change_feed_fast_path()
        }
        fn fast_path_account_key(&self) -> Option<String> {
            self.inner.fast_path_account_key()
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
            if name.starts_with(".charkle-replace-") {
                if let Some(hook) = self.on_staged_upload.lock().unwrap().take() {
                    hook();
                }
            }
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

    let dir = tempdir().unwrap();
    let inner = Arc::new(InMemoryDriveTransport::new(
        "concurrent-bind@example.com",
        50,
    ));
    let transport = Arc::new(ConcurrentHookTransport {
        inner: inner.clone(),
        on_staged_upload: Mutex::new(None),
    });
    let engine = make_engine_with_transport(dir.path(), Some(transport.clone()));
    let cfg = cloud_sync_config();
    engine.save_sync_config(cfg.clone()).unwrap();

    let asset = engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "MainDoc".into(),
                text: "Original A".into(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    engine.sync_now().await.unwrap();
    let id1 = engine
        .fetch_asset(asset.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();
    let orig = engine.original_path_or_download(asset.id).await.unwrap();
    write_content_and_record(b"Updated B", &orig, asset.id, &engine).await;

    // Right inside `replace_original`'s staged upload (BEFORE `bind_uploaded_asset_with_rename`
    // writes `S_bind`), insert a concurrent projecting local Folder op (`S_concurrent > cutoff`).
    // `publishable` breaks at `S_concurrent`, leaving `S_bind` UNPUBLISHED in Pass 1!
    let db_for_hook = Arc::clone(engine.database());
    *transport.on_staged_upload.lock().unwrap() = Some(Box::new(move || {
        let concurrent_folder =
            charkle_core::models::core::FolderRecord::new("ConcurrentDir", None);
        db_for_hook.upsert_folder(&concurrent_folder).unwrap();
        db_for_hook
            .record(
                charkle_core::models::sync::SyncOperationChange::Folder(concurrent_folder),
                true,
            )
            .unwrap();
    }));

    // Run ONE single raw sync pass (not `sync_now()` which auto-drains follow-up passes).
    engine
        .sync_engine()
        .sync(transport.as_ref(), &cfg, false)
        .await
        .unwrap();

    let id2 = engine
        .fetch_asset(asset.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();
    assert_ne!(id2, id1);

    let root = inner
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let inbox = inner
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    let inbox_pass1 = inner.list_files(&inbox.id).await.unwrap();
    assert!(
        inbox_pass1.iter().any(|f| f.id == id1),
        "old id1 MUST remain alive while S_bind was truncated behind concurrent projecting op"
    );
    assert!(
        inbox_pass1.iter().any(|f| f.id == id2),
        "new verified id2 must exist on remote"
    );

    // Follow-up pass projects the concurrent folder, publishes `S_bind`, and NOW cleans up `id1`!
    engine
        .sync_engine()
        .sync(transport.as_ref(), &cfg, false)
        .await
        .unwrap();
    let inbox_pass2 = inner.list_files(&inbox.id).await.unwrap();
    assert_eq!(
        inbox_pass2
            .iter()
            .map(|f| f.id.as_str())
            .collect::<Vec<_>>(),
        vec![id2.as_str()],
        "old id1 must be trashed cleanly once follow-up pass publishes S_bind"
    );
}

#[tokio::test]
async fn missing_remote_with_move_and_content_edit_uploads_fresh_and_blocks_on_disk_drift() {
    let dir = tempdir().unwrap();
    let cloud = Round2FaultTransport::new("move-and-edit@example.com");
    let engine = make_engine_with_transport(dir.path(), Some(cloud.clone()));
    engine.save_sync_config(cloud_sync_config()).unwrap();

    let target_folder = engine.create_folder("MovedTarget", None).unwrap();
    let asset = engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title: "Combo".into(),
                text: "Initial V1".into(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()
        .remove(0);
    engine.sync_now().await.unwrap();
    let old_id = engine
        .fetch_asset(asset.id)
        .unwrap()
        .unwrap()
        .drive_file_id
        .unwrap();
    let orig = engine.original_path_or_download(asset.id).await.unwrap();

    // 1. Remote file disappears, while locally the asset is BOTH moved to `target_folder` AND
    // content-edited (`moved_assets` + `changed_content` with `remote.is_none()`).
    // Must NOT shortcut into `move_jobs` (404 swallow); must upload fresh V2 bytes to `target_folder`!
    cloud.trash_file(&old_id).await.unwrap();
    engine
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![asset.id],
            folder_assignment: charkle_core::models::core::FolderAssignment::Folder(
                target_folder.id,
            ),
            ..Default::default()
        })
        .unwrap();
    write_content_and_record(b"Edited V2 in MovedTarget", &orig, asset.id, &engine).await;

    engine.sync_now().await.unwrap();
    let after_v2 = engine.fetch_asset(asset.id).unwrap().unwrap();
    let v2_id = after_v2.drive_file_id.clone().expect("bound new id");
    assert_ne!(v2_id, old_id);
    assert_eq!(
        cloud.download_data(&v2_id).await.unwrap(),
        b"Edited V2 in MovedTarget"
    );
    assert!(engine
        .database()
        .pending_content_asset_ids(0, None)
        .unwrap()
        .is_empty());

    // 2. Now trash `v2_id` remotely, queue another move + content edit (`V3`), then drift disk
    // bytes to unrecorded `V4` BEFORE sync: `pending_uploads` must detect drift on non-linked
    // asset, upload NOTHING, and keep the content op unpublished/unacknowledged!
    cloud.trash_file(&v2_id).await.unwrap();
    engine
        .update_assets(&AssetBatchPatch {
            asset_ids: vec![asset.id],
            folder_assignment: charkle_core::models::core::FolderAssignment::Inbox,
            ..Default::default()
        })
        .unwrap();
    write_content_and_record(b"Recorded V3", &orig, asset.id, &engine).await;
    fs::write(&orig, b"Unrecorded drifted V4").unwrap();

    let drift_report = engine.sync_now().await.unwrap();
    assert_eq!(
        drift_report.uploaded_ops, 0,
        "drifted non-linked pending upload must not publish content op"
    );
    assert!(
        engine
            .database()
            .pending_content_asset_ids(0, None)
            .unwrap()
            .contains(&asset.id),
        "content op must remain unacknowledged when pending_uploads sees drifted bytes"
    );
    let root = cloud
        .find_or_create_folder("Charkle", "root")
        .await
        .unwrap();
    let inbox = cloud
        .find_or_create_folder("Inbox", &root.id)
        .await
        .unwrap();
    assert!(
        cloud.list_files(&inbox.id).await.unwrap().is_empty(),
        "drifted unrecorded bytes must not be uploaded into Inbox"
    );
}
