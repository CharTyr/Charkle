//! Integration tests for batch original export, eviction-proof cache leases,
//! single-transaction touch, non-overwriting export copy, and multi-consumer
//! single-flight original transfers (`BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md` §5.1).

use std::collections::{HashMap, HashSet};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use async_trait::async_trait;
use charkle_core::db::LibraryDatabase;
use charkle_core::engine::LiveCharkleEngine;
use charkle_core::error::{CoreError, CoreResult};
use charkle_core::media::{
    MediaPipeline, OriginalExport, OriginalExportCancelToken, DEFAULT_ORIGINAL_EXPORT_PARALLELISM,
};
use charkle_core::models::core::AssetRecord;
use charkle_core::models::document::{VersionStackAction, VersionStackMutation};
use charkle_core::models::media::CaptureInput;
use charkle_core::models::sync::{
    DriveAccountInfo, DriveChangePage, DriveSyncConfig, DriveTransportMode, RemoteDriveFile,
};
use charkle_core::sync::{
    report_original_download_progress, with_original_download_progress, ByteRange, DriveTransport,
    InMemoryDriveTransport, MonotonicThrottledProgress, WebDAVTransport,
};
use charkle_core::traits::{BasicVolumeMountInspector, InMemorySecretVault, NoopOcrProvider};
use chrono::{Duration as ChronoDuration, Utc};
use image::{DynamicImage, ImageFormat, Rgba, RgbaImage};
use tempfile::tempdir;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::sync::Notify;
use uuid::Uuid;

fn make_png(width: u32, height: u32, color: [u8; 4]) -> Vec<u8> {
    let img = RgbaImage::from_pixel(width, height, Rgba(color));
    let mut cursor = std::io::Cursor::new(Vec::new());
    DynamicImage::ImageRgba8(img)
        .write_to(&mut cursor, ImageFormat::Png)
        .unwrap();
    cursor.into_inner()
}

fn make_engine(
    dir: &Path,
    transport: Option<Arc<dyn DriveTransport>>,
) -> (LiveCharkleEngine, Arc<LibraryDatabase>) {
    std::fs::create_dir_all(dir).unwrap();
    let db = Arc::new(LibraryDatabase::open(&dir.join("Library.sqlite3")).unwrap());
    let media = MediaPipeline::new(dir).unwrap();
    let has_transport = transport.is_some();
    let engine = LiveCharkleEngine::new(
        Arc::clone(&db),
        media,
        Arc::new(InMemorySecretVault::new()),
        Arc::new(NoopOcrProvider),
        Arc::new(BasicVolumeMountInspector),
        transport,
    );
    if has_transport {
        engine
            .save_sync_config(DriveSyncConfig {
                mode: DriveTransportMode::DirectApiWithGDirect,
                root_folder_name: "Charkle".to_string(),
                ..DriveSyncConfig::default()
            })
            .unwrap();
    }
    (engine, db)
}

#[tokio::test]
async fn deduplicates_primaries_in_selection_order_without_cap() {
    let tmp = tempdir().unwrap();
    let (engine, db) = make_engine(tmp.path(), None);

    // Seed 105 standalone assets directly so we verify zero 32-item cap cleanly and fast.
    let mut standalone_ids = Vec::with_capacity(105);
    let mut records = Vec::with_capacity(105);
    let now = Utc::now();
    for idx in 0..105usize {
        let mut rec = AssetRecord::new(format!("素材-{idx:03}"), format!("素材-{idx:03}.png"));
        rec.mime_type = "image/png".to_string();
        rec.created_at = now;
        rec.updated_at = now;
        standalone_ids.push(rec.id);
        records.push(rec);
    }
    db.upsert_assets(&records).unwrap();

    // Create version stack 1 (default primary = v2)
    let s1_v1 = engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: make_png(32, 32, [10, 20, 30, 255]),
                suggested_name: "banner_v1.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()[0]
        .id;
    let s1_v2 = engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: make_png(32, 32, [40, 50, 60, 255]),
                suggested_name: "banner_v2.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()[0]
        .id;
    engine
        .manage_version_stack(VersionStackMutation {
            action: VersionStackAction::Join,
            asset_ids: vec![s1_v2],
            target_asset_or_group_id: Some(s1_v1),
            primary_asset_id: None,
            editor_name: None,
            change_note: None,
            version_label: None,
            pin_as_primary: false,
            adopt_target_folder: true,
        })
        .await
        .unwrap();

    // Create version stack 2 with v1 pinned as primary (`isPinnedPrimary = true`)
    let s2_v1 = engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: make_png(32, 32, [70, 80, 90, 255]),
                suggested_name: "hero_v1.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()[0]
        .id;
    let s2_v2 = engine
        .ingest(
            vec![CaptureInput::ImageData {
                data: make_png(32, 32, [100, 110, 120, 255]),
                suggested_name: "hero_v2.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()[0]
        .id;
    let stacked2 = engine
        .manage_version_stack(VersionStackMutation {
            action: VersionStackAction::Join,
            asset_ids: vec![s2_v2],
            target_asset_or_group_id: Some(s2_v1),
            primary_asset_id: None,
            editor_name: None,
            change_note: None,
            version_label: None,
            pin_as_primary: false,
            adopt_target_folder: true,
        })
        .await
        .unwrap();
    let group2 = stacked2[0].version_group_id().unwrap();
    engine
        .manage_version_stack(VersionStackMutation {
            action: VersionStackAction::SetPrimary,
            asset_ids: vec![s2_v1],
            target_asset_or_group_id: Some(group2),
            primary_asset_id: Some(s2_v1),
            editor_name: None,
            change_note: None,
            version_label: None,
            pin_as_primary: true,
            adopt_target_folder: true,
        })
        .await
        .unwrap();

    // Build a selection of 112 IDs including duplicates and both stack members in deliberate order.
    let mut selection = Vec::new();
    selection.push(standalone_ids[50]);
    selection.push(s1_v1); // resolves to s1_v2
    selection.push(s2_v2); // resolves to pinned primary s2_v1
    selection.push(standalone_ids[50]); // duplicate
    selection.push(s1_v2); // duplicate primary of stack 1
    selection.push(s2_v1); // duplicate primary of stack 2
    for &id in &standalone_ids {
        selection.push(id);
    }

    let primary_dedup = engine
        .deduplicated_export_asset_ids(&selection, false)
        .unwrap();
    // Expect 105 standalone + 2 stack primaries = 107 (zero 32-item truncation!)
    assert_eq!(primary_dedup.len(), 107);
    assert_eq!(primary_dedup[0], standalone_ids[50]);
    assert_eq!(primary_dedup[1], s1_v2);
    assert_eq!(primary_dedup[2], s2_v1);
    assert_eq!(primary_dedup[3], standalone_ids[0]);
    assert_eq!(primary_dedup[106], standalone_ids[104]);

    // `exact_version = true` keeps exact requested version IDs (still order-preserving deduplicated).
    let exact_dedup = engine
        .deduplicated_export_asset_ids(&selection, true)
        .unwrap();
    assert_eq!(exact_dedup.len(), 109);
    assert_eq!(exact_dedup[0], standalone_ids[50]);
    assert_eq!(exact_dedup[1], s1_v1);
    assert_eq!(exact_dedup[2], s2_v2);
    assert_eq!(exact_dedup[3], s1_v2);
    assert_eq!(exact_dedup[4], s2_v1);
}

#[tokio::test]
async fn concurrent_resolution_keeps_order_bounds_parallelism_and_cancels() {
    let ids: Vec<Uuid> = (0..12).map(|_| Uuid::new_v4()).collect();
    let mut cached = HashMap::new();
    cached.insert(ids[0], PathBuf::from("/cached/0.png"));
    cached.insert(ids[5], PathBuf::from("/cached/5.png"));

    let fail_set: Arc<HashSet<Uuid>> = Arc::new([ids[3], ids[8]].into_iter().collect());
    let index_by_id: Arc<HashMap<Uuid, usize>> = Arc::new(
        ids.iter()
            .copied()
            .enumerate()
            .map(|(idx, id)| (id, idx))
            .collect(),
    );

    let in_flight = Arc::new(AtomicUsize::new(0));
    let peak_in_flight = Arc::new(AtomicUsize::new(0));
    let mut progress_samples = Vec::new();

    let res = OriginalExport::resolve(
        &ids,
        &cached,
        DEFAULT_ORIGINAL_EXPORT_PARALLELISM,
        None,
        {
            let fail_set = Arc::clone(&fail_set);
            let index_by_id = Arc::clone(&index_by_id);
            let in_flight = Arc::clone(&in_flight);
            let peak_in_flight = Arc::clone(&peak_in_flight);
            move |id| {
                let fail_set = Arc::clone(&fail_set);
                let idx = index_by_id[&id];
                let in_flight = Arc::clone(&in_flight);
                let peak_in_flight = Arc::clone(&peak_in_flight);
                async move {
                    let cur = in_flight.fetch_add(1, Ordering::SeqCst) + 1;
                    peak_in_flight.fetch_max(cur, Ordering::SeqCst);
                    // Finish later indices faster so out-of-order completion tests ordering.
                    let delay_ms = ((12 - idx) * 8) as u64;
                    tokio::time::sleep(Duration::from_millis(delay_ms)).await;
                    in_flight.fetch_sub(1, Ordering::SeqCst);
                    if fail_set.contains(&id) {
                        Err(CoreError::Io(std::io::Error::other("simulated failure")))
                    } else {
                        Ok(PathBuf::from(format!("/downloaded/{idx}.png")))
                    }
                }
            }
        },
        |done, total| progress_samples.push((done, total)),
    )
    .await
    .expect("uncancelled resolution must return Some");

    assert!(
        peak_in_flight.load(Ordering::SeqCst) <= DEFAULT_ORIGINAL_EXPORT_PARALLELISM,
        "peak concurrency exceeded bound: {}",
        peak_in_flight.load(Ordering::SeqCst)
    );
    assert!(
        peak_in_flight.load(Ordering::SeqCst) >= 2,
        "expected concurrent execution"
    );
    assert_eq!(res.failed, 2);
    assert_eq!(res.resolved.len(), 10);

    // Exact selection order preserved (with cached + downloaded interleaved, failed omitted).
    let expected_ids: Vec<Uuid> = ids
        .iter()
        .copied()
        .filter(|id| !fail_set.contains(id))
        .collect();
    let actual_ids: Vec<Uuid> = res.resolved.iter().map(|(id, _)| *id).collect();
    assert_eq!(actual_ids, expected_ids);
    assert_eq!(progress_samples.first(), Some(&(0, 10)));
    assert_eq!(progress_samples.last(), Some(&(10, 10)));

    // Now test cancellation stops further scheduling and returns None cleanly.
    let cancel_ids: Vec<Uuid> = (0..20).map(|_| Uuid::new_v4()).collect();
    let cancel = OriginalExportCancelToken::new();
    let started = Arc::new(AtomicUsize::new(0));
    let gate = Arc::new(Notify::new());

    let cancel_trigger = cancel.clone();
    let started_watch = Arc::clone(&started);
    let gate_watch = Arc::clone(&gate);
    tokio::spawn(async move {
        while started_watch.load(Ordering::SeqCst) < 4 {
            tokio::time::sleep(Duration::from_millis(5)).await;
        }
        cancel_trigger.cancel();
        gate_watch.notify_waiters();
    });

    let cancelled_res = OriginalExport::resolve(
        &cancel_ids,
        &HashMap::new(),
        4,
        Some(&cancel),
        {
            let started = Arc::clone(&started);
            let gate = Arc::clone(&gate);
            move |_id| {
                let started = Arc::clone(&started);
                let gate = Arc::clone(&gate);
                async move {
                    started.fetch_add(1, Ordering::SeqCst);
                    gate.notified().await;
                    tokio::time::sleep(Duration::from_secs(5)).await;
                    Ok(PathBuf::from("/never.png"))
                }
            }
        },
        |_, _| {},
    )
    .await;

    assert!(
        cancelled_res.is_none(),
        "cancelled resolve must discard partial results and return None"
    );
    assert!(
        started.load(Ordering::SeqCst) <= 4,
        "cancellation must prevent scheduling remaining queued items, started={}",
        started.load(Ordering::SeqCst)
    );
}

#[test]
fn non_overwriting_export_copy_uses_numbered_siblings() {
    let tmp = tempdir().unwrap();
    let src_path = tmp.path().join("source.png");
    let src_bytes = b"NEW-EXPORTED-ORIGINAL-BYTES-1234567890";
    std::fs::write(&src_path, src_bytes).unwrap();

    let dest_dir = tmp.path().join("dest");
    std::fs::create_dir_all(&dest_dir).unwrap();
    let proposed = dest_dir.join("海报.png");
    let pre_existing_bytes = b"PRE-EXISTING-USER-FILE-DO-NOT-TOUCH";
    std::fs::write(&proposed, pre_existing_bytes).unwrap();

    // Run 4 concurrent export copies targeting the same proposed path.
    let barrier = Arc::new(std::sync::Barrier::new(4));
    let mut handles = Vec::new();
    for _ in 0..4 {
        let src = src_path.clone();
        let target = proposed.clone();
        let b = Arc::clone(&barrier);
        handles.push(std::thread::spawn(move || {
            b.wait();
            OriginalExport::copy_non_overwriting(&src, &target, || false).unwrap()
        }));
    }

    let mut produced_names: Vec<String> = handles
        .into_iter()
        .map(|h| {
            let p = h.join().unwrap();
            assert_eq!(std::fs::read(&p).unwrap(), src_bytes);
            p.file_name().unwrap().to_string_lossy().into_owned()
        })
        .collect();
    produced_names.sort();

    // Original existing file must remain byte-for-byte untouched!
    assert_eq!(std::fs::read(&proposed).unwrap(), pre_existing_bytes);
    assert_eq!(
        produced_names,
        vec![
            "海报 2.png".to_string(),
            "海报 3.png".to_string(),
            "海报 4.png".to_string(),
            "海报 5.png".to_string(),
        ]
    );

    // Long multi-byte UTF-8 filename truncation must respect character/grapheme boundaries <= 255 bytes.
    let long_stem = "设计规范🎨".repeat(40);
    let long_proposed = dest_dir.join(format!("{long_stem}.png"));
    let sibling = OriginalExport::destination(&long_proposed, 2);
    let sibling_name = sibling.file_name().unwrap().to_str().unwrap();
    assert!(
        sibling_name.len() <= 255,
        "truncated UTF-8 filename exceeded 255 bytes: {}",
        sibling_name.len()
    );
    assert!(sibling_name.ends_with(" 2.png"));

    // Cancelled copy fails cleanly without leaving staging directories.
    let err = OriginalExport::copy_non_overwriting(&src_path, &proposed, || true).unwrap_err();
    assert!(err.to_string().contains("取消"));
    let leftover_staging = std::fs::read_dir(&dest_dir)
        .unwrap()
        .filter_map(Result::ok)
        .any(|e| {
            e.file_name()
                .to_string_lossy()
                .starts_with(".charkle-export-")
        });
    assert!(
        !leftover_staging,
        "cancelled export left staging dir behind"
    );
}

#[tokio::test]
async fn original_cache_lease_protects_batch_from_eviction() {
    let tmp = tempdir().unwrap();
    let cloud = Arc::new(InMemoryDriveTransport::default());
    let (engine, db) = make_engine(&tmp.path().join("local"), Some(cloud.clone()));

    // Ingest 4 distinct images (~10KB+ each) and sync to cloud so they become eligible for cache eviction.
    let mut ids = Vec::new();
    for i in 0..4u8 {
        let img = make_png(220, 220, [i * 50, 90, 200 - i * 30, 255]);
        let rec = engine
            .ingest(
                vec![CaptureInput::ImageData {
                    data: img,
                    suggested_name: format!("asset-{i}.png"),
                    source_url: None,
                }],
                None,
                None,
            )
            .await
            .unwrap()[0]
            .clone();
        ids.push(rec.id);
    }

    // Sync up so all 4 assets have remote cloud bindings and clean upload state.
    engine.sync_now().await.unwrap();

    // Mark leased assets (ids[0], ids[1]) as OLDER than ids[2], ids[3], while keeping all touch
    // timestamps >= file mtime so the unrefreshed-external-edit guard allows normal LRU eviction.
    let now = Utc::now();
    let older = now + ChronoDuration::seconds(10);
    let newer = now + ChronoDuration::seconds(60);
    db.touch_originals_batch(&[ids[0], ids[1]], older).unwrap();
    db.touch_originals_batch(&[ids[2], ids[3]], newer).unwrap();

    // Verify single-transaction batch touch persisted accurate `original_cache` timestamps.
    let access_times = db.original_access_times().unwrap();
    assert!(access_times[&ids[0]] < access_times[&ids[2]]);
    assert!(access_times[&ids[1]] < access_times[&ids[3]]);

    // Persist a tiny 1-byte cache budget so both explicit eviction and post-download automatic
    // cache trimming aggressively reclaim any unleased cloud-backed originals.
    db.set_state("cacheBudgetBytes", Some(&1i64)).unwrap();

    // Acquire lease for ids[0] & ids[1], then run cache eviction!
    let lease = engine.lease_originals([ids[0], ids[1]]);
    let keeping = HashSet::new();
    engine
        .media()
        .cache_stats_and_evict_with_options(&db, true, &keeping, Some(1), true)
        .unwrap();

    // Leased assets MUST remain on disk even though they are oldest and exceed budget.
    let p0 = engine.cached_original_path(&engine.fetch_asset(ids[0]).unwrap().unwrap());
    let p1 = engine.cached_original_path(&engine.fetch_asset(ids[1]).unwrap().unwrap());
    let p2 = engine.cached_original_path(&engine.fetch_asset(ids[2]).unwrap().unwrap());
    let p3 = engine.cached_original_path(&engine.fetch_asset(ids[3]).unwrap().unwrap());
    assert!(p0.is_some(), "leased asset 0 must not be evicted");
    assert!(p1.is_some(), "leased asset 1 must not be evicted");
    assert!(
        p2.is_none(),
        "unleased asset 2 should be evicted under 1-byte budget"
    );
    assert!(
        p3.is_none(),
        "unleased asset 3 should be evicted under 1-byte budget"
    );

    // Re-downloading an evicted cloud asset triggers automatic post-download cache eviction;
    // the active lease must STILL protect ids[0] & ids[1] from being evicted during that download!
    let downloaded_p2 = engine
        .original_path_or_download_with_progress(ids[2], None)
        .await
        .unwrap();
    assert!(downloaded_p2.is_file());
    assert!(
        engine
            .cached_original_path(&engine.fetch_asset(ids[0]).unwrap().unwrap())
            .is_some(),
        "leased asset 0 must survive automatic eviction triggered by subsequent download"
    );
    assert!(
        engine
            .cached_original_path(&engine.fetch_asset(ids[1]).unwrap().unwrap())
            .is_some(),
        "leased asset 1 must survive automatic eviction triggered by subsequent download"
    );

    // Verify `touch_cached_originals` batch-updates `original_cache` timestamps in one transaction.
    let before_touch = Utc::now() - ChronoDuration::seconds(1);
    db.touch_originals_batch(&[ids[0], ids[1]], before_touch)
        .unwrap();
    engine.touch_cached_originals(&[ids[0], ids[1]]).unwrap();
    let after_times = db.original_access_times().unwrap();
    assert!(after_times[&ids[0]] > before_touch);
    assert!(after_times[&ids[1]] > before_touch);

    // Release lease -> normal LRU eviction now reclaims ids[0] & ids[1] (with touch >= mtime).
    db.touch_originals_batch(&[ids[0], ids[1]], Utc::now() + ChronoDuration::seconds(120))
        .unwrap();
    drop(lease);
    engine
        .media()
        .cache_stats_and_evict_with_options(&db, true, &keeping, Some(1), true)
        .unwrap();
    assert!(
        engine
            .cached_original_path(&engine.fetch_asset(ids[0]).unwrap().unwrap())
            .is_none(),
        "asset 0 must evict once lease is released"
    );
    assert!(
        engine
            .cached_original_path(&engine.fetch_asset(ids[1]).unwrap().unwrap())
            .is_none(),
        "asset 1 must evict once lease is released"
    );
}

/// Custom DriveTransport wrapping `InMemoryDriveTransport` to deterministically test
/// multi-consumer single-flight downloads, progress replay, and consumer-isolated cancellation.
struct ControlledDownloadTransport {
    inner: Arc<InMemoryDriveTransport>,
    download_calls: Arc<AtomicUsize>,
    chunk1_emitted: Arc<Notify>,
    allow_finish: Arc<Notify>,
    aborted_flag: Arc<AtomicBool>,
    stall_indefinitely: Arc<AtomicBool>,
}

#[async_trait]
impl DriveTransport for ControlledDownloadTransport {
    fn display_name(&self) -> &str {
        "ControlledMockDrive"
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
        self.download_calls.fetch_add(1, Ordering::SeqCst);

        struct AbortDetector {
            finished: bool,
            flag: Arc<AtomicBool>,
        }
        impl Drop for AbortDetector {
            fn drop(&mut self) {
                if !self.finished {
                    self.flag.store(true, Ordering::SeqCst);
                }
            }
        }
        let mut detector = AbortDetector {
            finished: false,
            flag: Arc::clone(&self.aborted_flag),
        };

        let bytes = self.inner.download_data(file_id).await?;
        let total = bytes.len() as i64;
        let part1 = (total / 4).max(1);
        report_original_download_progress(part1, Some(total));
        self.chunk1_emitted.notify_waiters();

        if self.stall_indefinitely.load(Ordering::SeqCst) {
            // Stay pending until aborted by last consumer cancelling.
            std::future::pending::<()>().await;
        }

        self.allow_finish.notified().await;
        let part2 = (total / 2).max(part1 + 1).min(total);
        report_original_download_progress(part2, Some(total));
        tokio::time::sleep(Duration::from_millis(10)).await;
        std::fs::write(destination, &bytes)?;
        report_original_download_progress(total, Some(total));
        detector.finished = true;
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
async fn multiplexed_original_transfer_shares_progress_and_isolates_consumer_cancel() {
    let tmp = tempdir().unwrap();
    let backing = Arc::new(InMemoryDriveTransport::default());

    // Device A creates two assets and uploads them to cloud.
    let (dev_a, _db_a) = make_engine(&tmp.path().join("dev_a"), Some(backing.clone()));
    let asset1 = dev_a
        .ingest(
            vec![CaptureInput::ImageData {
                data: make_png(160, 160, [15, 110, 220, 255]),
                suggested_name: "shared-one.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()[0]
        .id;
    let asset2 = dev_a
        .ingest(
            vec![CaptureInput::ImageData {
                data: make_png(160, 160, [220, 90, 40, 255]),
                suggested_name: "shared-two.png".to_string(),
                source_url: None,
            }],
            None,
            None,
        )
        .await
        .unwrap()[0]
        .id;
    dev_a.sync_now().await.unwrap();

    // Device B syncs metadata only (originals stay cloud-only until requested).
    let download_calls = Arc::new(AtomicUsize::new(0));
    let chunk1_emitted = Arc::new(Notify::new());
    let allow_finish = Arc::new(Notify::new());
    let aborted_flag = Arc::new(AtomicBool::new(false));
    let stall_indefinitely = Arc::new(AtomicBool::new(false));
    let controlled = Arc::new(ControlledDownloadTransport {
        inner: backing.clone(),
        download_calls: Arc::clone(&download_calls),
        chunk1_emitted: Arc::clone(&chunk1_emitted),
        allow_finish: Arc::clone(&allow_finish),
        aborted_flag: Arc::clone(&aborted_flag),
        stall_indefinitely: Arc::clone(&stall_indefinitely),
    });

    let (dev_b_raw, _db_b) = make_engine(&tmp.path().join("dev_b"), Some(controlled.clone()));
    let dev_b = Arc::new(dev_b_raw);
    dev_b.sync_now().await.unwrap();
    // Ensure originals are cloud-only on dev_b before testing.
    for id in [asset1, asset2] {
        let rec = dev_b.fetch_asset(id).unwrap().unwrap();
        if let Some(local) = dev_b.cached_original_path(&rec) {
            let _ = std::fs::remove_file(local);
        }
    }

    // --- Part 1: 2 consumers share 1 download, late joiner replays latest progress,
    // cancelling consumer A does NOT interrupt consumer B! ---
    let samples_a = Arc::new(Mutex::new(Vec::<(i64, Option<i64>)>::new()));
    let samples_b = Arc::new(Mutex::new(Vec::<(i64, Option<i64>)>::new()));

    let chunk1_wait = chunk1_emitted.notified();
    let engine_a = Arc::clone(&dev_b);
    let sa = Arc::clone(&samples_a);
    let task_a = tokio::spawn(async move {
        engine_a
            .original_path_or_download_with_progress(
                asset1,
                Some(Arc::new(move |bytes, expected| {
                    sa.lock().unwrap().push((bytes, expected));
                })),
            )
            .await
    });

    // Wait until first progress chunk has been recorded by the shared hub.
    chunk1_wait.await;
    assert_eq!(download_calls.load(Ordering::SeqCst), 1);

    // Consumer B joins AFTER chunk 1 -> must immediately replay chunk 1 and NOT start a 2nd download!
    let engine_b = Arc::clone(&dev_b);
    let sb = Arc::clone(&samples_b);
    let task_b = tokio::spawn(async move {
        engine_b
            .original_path_or_download_with_progress(
                asset1,
                Some(Arc::new(move |bytes, expected| {
                    sb.lock().unwrap().push((bytes, expected));
                })),
            )
            .await
    });

    // Give B a moment to attach and receive replayed progress.
    tokio::time::sleep(Duration::from_millis(40)).await;
    assert_eq!(
        download_calls.load(Ordering::SeqCst),
        1,
        "second consumer must multiplex onto the single in-flight transfer"
    );
    {
        let replayed = samples_b.lock().unwrap();
        assert!(
            !replayed.is_empty() && replayed[0].0 > 0,
            "late joiner must immediately replay latest byte progress, got {:?}",
            *replayed
        );
    }

    // Cancel Consumer A -> must NOT abort the shared transfer while Consumer B is still awaiting!
    task_a.abort();
    let _ = task_a.await;
    tokio::time::sleep(Duration::from_millis(30)).await;
    assert!(
        !aborted_flag.load(Ordering::SeqCst),
        "cancelling consumer A must not abort underlying download while B is active"
    );

    // Allow download to finish and verify Consumer B completes with strictly monotonic samples.
    allow_finish.notify_waiters();
    let path_b = task_b.await.unwrap().expect("consumer B must succeed");
    assert!(path_b.is_file());
    assert_eq!(download_calls.load(Ordering::SeqCst), 1);
    {
        let seq = samples_b.lock().unwrap();
        assert!(
            seq.len() >= 2,
            "expected multiple monotonic samples, got {:?}",
            *seq
        );
        for w in seq.windows(2) {
            assert!(
                w[1].0 > w[0].0,
                "progress samples must be strictly monotonic: {:?}",
                *seq
            );
        }
        let last = seq.last().unwrap();
        assert_eq!(Some(last.0), last.1);
    }

    // --- Part 2: Cancelling the LAST consumer aborts the underlying download immediately ---
    stall_indefinitely.store(true, Ordering::SeqCst);
    aborted_flag.store(false, Ordering::SeqCst);
    let chunk2_wait = chunk1_emitted.notified();
    let engine_c = Arc::clone(&dev_b);
    let task_c = tokio::spawn(async move {
        engine_c
            .original_path_or_download_with_progress(asset2, None)
            .await
    });
    chunk2_wait.await;

    let engine_d = Arc::clone(&dev_b);
    let task_d = tokio::spawn(async move {
        engine_d
            .original_path_or_download_with_progress(asset2, None)
            .await
    });
    tokio::time::sleep(Duration::from_millis(30)).await;

    // Cancel C -> D still active -> NOT aborted yet.
    task_c.abort();
    let _ = task_c.await;
    tokio::time::sleep(Duration::from_millis(30)).await;
    assert!(!aborted_flag.load(Ordering::SeqCst));

    // Cancel D (last consumer) -> underlying transfer MUST abort promptly!
    task_d.abort();
    let _ = task_d.await;
    let mut observed_abort = false;
    for _ in 0..40 {
        if aborted_flag.load(Ordering::SeqCst) {
            observed_abort = true;
            break;
        }
        tokio::time::sleep(Duration::from_millis(15)).await;
    }
    assert!(
        observed_abort,
        "cancelling the last consumer must abort the underlying transfer"
    );

    // --- Part 3: Range `206 Partial Content` and `200 OK` byte accounting & WebDAV streaming ---
    let range = ByteRange::parse_content_range("bytes 1000-1999/4000").unwrap();
    assert_eq!(
        range,
        ByteRange {
            offset: 1000,
            total: 4000
        }
    );
    assert_eq!(range.received(500, 206), Some(1500));
    assert_eq!(range.received(3500, 206), Some(4000)); // clamped at total
    assert_eq!(range.received(1200, 200), Some(1200)); // 200 OK ignores offset
    assert_eq!(range.received(500, 416), None);

    let mut throttled_samples = Vec::new();
    let sink = Arc::new(Mutex::new(Vec::<(i64, Option<i64>)>::new()));
    {
        let sink_c = Arc::clone(&sink);
        let mut tracker = MonotonicThrottledProgress::new(
            Some(Arc::new(move |b, exp| {
                sink_c.lock().unwrap().push((b, exp))
            })),
            206,
            Some(range),
            Some(1000),
        )
        .with_throttle(Duration::from_secs(10));
        tracker.record_body_bytes(200); // emitted immediately as first positive sample -> 1200/4000
        tracker.record_body_bytes(400); // suppressed by throttle
        tracker.record_body_bytes(600); // suppressed by throttle
        tracker.flush_final(1000); // final flush -> 2000/4000
    }
    throttled_samples.extend(sink.lock().unwrap().iter().copied());
    assert_eq!(
        throttled_samples,
        vec![(1200, Some(4000)), (2000, Some(4000))]
    );

    // Real local HTTP check for WebDAVTransport::download_file reporting both 200 and 206 accurately.
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();
    let server = tokio::spawn(async move {
        for status_mode in [200u16, 206u16] {
            let (mut socket, _) = listener.accept().await.unwrap();
            let mut req_buf = [0u8; 2048];
            let _ = socket.read(&mut req_buf).await;
            let body = vec![0xABu8; 2048];
            let resp = if status_mode == 200 {
                format!(
                    "HTTP/1.1 200 OK\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                )
            } else {
                format!(
                    "HTTP/1.1 206 Partial Content\r\nContent-Range: bytes 1024-3071/4096\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    body.len()
                )
            };
            socket.write_all(resp.as_bytes()).await.unwrap();
            socket.write_all(&body).await.unwrap();
            socket.shutdown().await.unwrap();
        }
    });

    let webdav = WebDAVTransport::new(&format!("http://{addr}/dav"), "", "", "/Charkle").unwrap();

    // 200 OK
    let dst_200 = tmp.path().join("dav_200.bin");
    let rec_200 = Arc::new(Mutex::new(Vec::<(i64, Option<i64>)>::new()));
    let rec_200_c = Arc::clone(&rec_200);
    with_original_download_progress(
        Arc::new(move |b, exp| rec_200_c.lock().unwrap().push((b, exp))),
        webdav.download_file("originals/test.bin", &dst_200),
    )
    .await
    .unwrap();
    assert_eq!(
        rec_200.lock().unwrap().last().copied(),
        Some((2048, Some(2048)))
    );

    // 206 Partial Content
    let dst_206 = tmp.path().join("dav_206.bin");
    let rec_206 = Arc::new(Mutex::new(Vec::<(i64, Option<i64>)>::new()));
    let rec_206_c = Arc::clone(&rec_206);
    with_original_download_progress(
        Arc::new(move |b, exp| rec_206_c.lock().unwrap().push((b, exp))),
        webdav.download_file("originals/test.bin", &dst_206),
    )
    .await
    .unwrap();
    assert_eq!(
        rec_206.lock().unwrap().last().copied(),
        Some((3072, Some(4096)))
    );
    server.await.unwrap();
}
