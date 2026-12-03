//! Cross-platform §5.1 shared Rust Core verification suite for batch original export,
//! `OriginalCacheLease`, batch `touch_cached_originals`, non-overwriting atomic copy, and
//! multi-consumer single-flight original downloads with byte progress and isolated cancellation.

use std::collections::HashMap;
use std::fs;
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use charkle_core::engine::LiveCharkleEngine;
use charkle_core::error::CoreError;
use charkle_core::media::{
    OriginalExport, OriginalExportCancelToken, DEFAULT_ORIGINAL_EXPORT_PARALLELISM,
};
use charkle_core::models::core::{
    AssetRecord, AssetRichMetadata, AssetVersionStackMetadata, MediaKind,
};
use charkle_core::models::sync::DriveTransportMode;
use charkle_core::sync::{ByteRange, OriginalProgressReporter};
use tempfile::tempdir;
use tokio::io::{AsyncReadExt, AsyncWriteExt};
use tokio::net::TcpListener;
use tokio::sync::Notify;
use uuid::Uuid;

#[test]
fn deduplicates_primaries_in_selection_order_without_cap() {
    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path()).unwrap();
    let db = engine.database();

    // Create 110 standalone assets (> 32 legacy cap) plus two 2-version stacks:
    // - Stack A: v1 pinned primary (`is_pinned_primary = true`), v2 newer unpinned
    // - Stack B: v1 unpinned, v2 newer unpinned (so v2 is resolved primary)
    let mut standalone_ids = Vec::with_capacity(110);
    for idx in 0..110 {
        let asset = AssetRecord::new(format!("Standalone {idx}"), format!("s_{idx:03}.png"));
        standalone_ids.push(asset.id);
        db.put_asset(&asset).unwrap();
    }

    let group_a = Uuid::new_v4();
    let mut a_v1 = AssetRecord::new("Stack A v1", "stack_a_v1.docx");
    a_v1.media_kind = MediaKind::Document;
    a_v1.rich_metadata = Some(AssetRichMetadata {
        version_stack: Some(AssetVersionStackMetadata {
            group_id: group_a,
            version_number: 1,
            parent_asset_id: None,
            version_label: Some("v1".into()),
            editor_name: None,
            change_note: None,
            is_pinned_primary: true,
        }),
        ..Default::default()
    });
    let mut a_v2 = AssetRecord::new("Stack A v2", "stack_a_v2.docx");
    a_v2.media_kind = MediaKind::Document;
    a_v2.rich_metadata = Some(AssetRichMetadata {
        version_stack: Some(AssetVersionStackMetadata {
            group_id: group_a,
            version_number: 2,
            parent_asset_id: Some(a_v1.id),
            version_label: Some("v2".into()),
            editor_name: None,
            change_note: None,
            is_pinned_primary: false,
        }),
        ..Default::default()
    });
    db.put_asset(&a_v1).unwrap();
    db.put_asset(&a_v2).unwrap();

    let group_b = Uuid::new_v4();
    let mut b_v1 = AssetRecord::new("Stack B v1", "stack_b_v1.png");
    b_v1.rich_metadata = Some(AssetRichMetadata {
        version_stack: Some(AssetVersionStackMetadata {
            group_id: group_b,
            version_number: 1,
            parent_asset_id: None,
            version_label: None,
            editor_name: None,
            change_note: None,
            is_pinned_primary: false,
        }),
        ..Default::default()
    });
    let mut b_v2 = AssetRecord::new("Stack B v2", "stack_b_v2.png");
    b_v2.rich_metadata = Some(AssetRichMetadata {
        version_stack: Some(AssetVersionStackMetadata {
            group_id: group_b,
            version_number: 2,
            parent_asset_id: Some(b_v1.id),
            version_label: None,
            editor_name: None,
            change_note: None,
            is_pinned_primary: false,
        }),
        ..Default::default()
    });
    db.put_asset(&b_v1).unwrap();
    db.put_asset(&b_v2).unwrap();

    // Selection order: [a_v2, standalone[0..50], b_v1, a_v1 (dup of pinned primary), standalone[50..110], b_v2 (dup)]
    let mut selection = Vec::with_capacity(114);
    selection.push(a_v2.id);
    selection.extend_from_slice(&standalone_ids[..50]);
    selection.push(b_v1.id);
    selection.push(a_v1.id);
    selection.extend_from_slice(&standalone_ids[50..]);
    selection.push(b_v2.id);
    selection.push(standalone_ids[0]);

    let deduped = engine
        .deduplicated_export_asset_ids(&selection, false)
        .unwrap();
    assert_eq!(deduped.len(), 112, "must not truncate above 32 items");
    assert_eq!(
        deduped[0], a_v1.id,
        "pinned primary v1 keeps first-seen slot of a_v2"
    );
    assert_eq!(deduped[1], standalone_ids[0]);
    assert_eq!(
        deduped[51], b_v2.id,
        "highest versionNumber v2 keeps first-seen slot of b_v1"
    );
    assert_eq!(deduped[111], standalone_ids[109]);

    // exact_version == true preserves exact historical versions in selection order
    let exact = engine
        .deduplicated_export_asset_ids(&selection, true)
        .unwrap();
    assert_eq!(exact.len(), 114);
    assert_eq!(exact[0], a_v2.id);
    assert_eq!(exact[51], b_v1.id);
    assert_eq!(exact[52], a_v1.id);
    assert_eq!(exact[113], b_v2.id);
}

#[tokio::test]
async fn concurrent_resolution_keeps_order_bounds_parallelism_and_cancels() {
    let tmp = tempdir().unwrap();
    let ids: Vec<Uuid> = (0..18).map(|_| Uuid::new_v4()).collect();
    let mut cached = HashMap::new();
    for &id in &ids[..3] {
        let p = tmp.path().join(format!("{id}.cached"));
        fs::write(&p, b"cached").unwrap();
        cached.insert(id, p);
    }

    let fail_id = ids[7];
    let in_flight = Arc::new(AtomicUsize::new(0));
    let peak = Arc::new(AtomicUsize::new(0));
    let progress_events = Arc::new(Mutex::new(Vec::<(usize, usize)>::new()));

    let dir = tmp.path().to_path_buf();
    let in_flight_c = Arc::clone(&in_flight);
    let peak_c = Arc::clone(&peak);
    let progress_c = Arc::clone(&progress_events);

    let res = OriginalExport::resolve(
        &ids,
        &cached,
        DEFAULT_ORIGINAL_EXPORT_PARALLELISM,
        None,
        move |id| {
            let dir = dir.clone();
            let in_flight = Arc::clone(&in_flight_c);
            let peak = Arc::clone(&peak_c);
            async move {
                let active = in_flight.fetch_add(1, Ordering::SeqCst) + 1;
                peak.fetch_max(active, Ordering::SeqCst);
                tokio::time::sleep(Duration::from_millis(20)).await;
                in_flight.fetch_sub(1, Ordering::SeqCst);
                if id == fail_id {
                    return Err(CoreError::NotFound(id.to_string()));
                }
                let out = dir.join(format!("{id}.dl"));
                fs::write(&out, b"downloaded").unwrap();
                Ok(out)
            }
        },
        move |done, total| {
            progress_c.lock().unwrap().push((done, total));
        },
    )
    .await
    .expect("uncancelled resolution must complete");

    assert!(
        peak.load(Ordering::SeqCst) <= DEFAULT_ORIGINAL_EXPORT_PARALLELISM,
        "peak concurrency exceeded 4: {}",
        peak.load(Ordering::SeqCst)
    );
    assert_eq!(res.failed, 1);
    assert_eq!(res.resolved.len(), ids.len() - 1);
    let expected_order: Vec<Uuid> = ids.iter().copied().filter(|&id| id != fail_id).collect();
    let actual_order: Vec<Uuid> = res.resolved.iter().map(|(id, _)| *id).collect();
    assert_eq!(
        actual_order, expected_order,
        "resolved items must preserve selection order"
    );
    {
        let prog = progress_events.lock().unwrap();
        assert_eq!(prog.first().copied(), Some((0, 15)));
        assert_eq!(prog.last().copied(), Some((15, 15)));
    }

    // Cancellation stops scheduling remaining items and returns None
    let cancel = OriginalExportCancelToken::new();
    let started = Arc::new(AtomicUsize::new(0));
    let cancel_trigger = cancel.clone();
    let started_c = Arc::clone(&started);
    let cancel_ids: Vec<Uuid> = (0..20).map(|_| Uuid::new_v4()).collect();
    let cancelled_res = OriginalExport::resolve(
        &cancel_ids,
        &HashMap::new(),
        4,
        Some(&cancel),
        move |id| {
            let started = Arc::clone(&started_c);
            let cancel = cancel_trigger.clone();
            async move {
                let count = started.fetch_add(1, Ordering::SeqCst) + 1;
                if count >= 4 {
                    cancel.cancel();
                }
                tokio::time::sleep(Duration::from_millis(80)).await;
                Err(CoreError::NotFound(id.to_string()))
            }
        },
        |_, _| {},
    )
    .await;
    assert!(
        cancelled_res.is_none(),
        "cancelled resolve must return None"
    );
    assert!(
        started.load(Ordering::SeqCst) <= 8,
        "cancelled resolve must stop scheduling remaining items promptly (started={})",
        started.load(Ordering::SeqCst)
    );
}

#[test]
fn non_overwriting_export_copy_uses_numbered_siblings() {
    let tmp = tempdir().unwrap();
    let dest_dir = tmp.path().join("dest");
    fs::create_dir_all(&dest_dir).unwrap();

    let existing = dest_dir.join("样稿.png");
    fs::write(&existing, b"original-existing-bytes").unwrap();

    let src1 = tmp.path().join("src1.png");
    let src2 = tmp.path().join("src2.png");
    fs::write(&src1, b"export-one").unwrap();
    fs::write(&src2, b"export-two").unwrap();

    let out1 = OriginalExport::copy_non_overwriting(&src1, &existing, || false).unwrap();
    let out2 = OriginalExport::copy_non_overwriting(&src2, &existing, || false).unwrap();

    assert_eq!(fs::read(&existing).unwrap(), b"original-existing-bytes");
    assert_eq!(out1, dest_dir.join("样稿 2.png"));
    assert_eq!(out2, dest_dir.join("样稿 3.png"));
    assert_eq!(fs::read(&out1).unwrap(), b"export-one");
    assert_eq!(fs::read(&out2).unwrap(), b"export-two");

    // Long UTF-8 CJK filename truncates safely on character boundaries within 255 UTF-8 bytes
    let long_name = format!("{}.docx", "中".repeat(120));
    let long_proposed = dest_dir.join(&long_name);
    let sibling = OriginalExport::destination(&long_proposed, 2);
    let sibling_name = sibling.file_name().unwrap().to_str().unwrap();
    assert!(sibling_name.len() <= 255);
    assert!(sibling_name.ends_with(" 2.docx"));
    assert!(sibling_name.starts_with('中'));

    // Cancelled copy aborts cleanly without leaving partial files
    let cancelled = AtomicBool::new(true);
    let err = OriginalExport::copy_non_overwriting(&src1, &dest_dir.join("new.png"), || {
        cancelled.load(Ordering::SeqCst)
    });
    assert!(err.is_err());
    assert!(!dest_dir.join("new.png").exists());
}

#[test]
fn original_cache_lease_protects_batch_from_eviction() {
    let tmp = tempdir().unwrap();
    let engine = LiveCharkleEngine::open(tmp.path()).unwrap();

    // Configure an enabled cloud backend so cloud eviction is active
    let mut cfg = engine.sync_config();
    cfg.mode = DriveTransportMode::WebDav;
    cfg.webdav_server_url = "https://dav.example.com/".to_string();
    cfg.webdav_username = "tester".to_string();
    if let Some(primary) = cfg.backends.first_mut() {
        primary.mode = DriveTransportMode::WebDav;
        primary.webdav_server_url = cfg.webdav_server_url.clone();
        primary.webdav_username = cfg.webdav_username.clone();
    }
    engine.save_sync_config(cfg).unwrap();

    let payload = vec![0xABu8; 4096];
    let mut asset_ids = Vec::new();
    let mut installed_paths = Vec::new();
    for idx in 0..3 {
        let mut asset = AssetRecord::new(format!("Cloud {idx}"), format!("cloud_{idx}.bin"));
        asset.drive_file_id = Some(format!("remote/cloud_{idx}.bin"));
        asset.is_local_original_cached = true;
        asset.file_size_bytes = payload.len() as i64;
        let staged = tmp.path().join(format!("staged_{idx}.bin"));
        fs::write(&staged, &payload).unwrap();
        let installed = engine
            .media()
            .install_original(&staged, &asset, true)
            .unwrap();
        engine.database().put_asset(&asset).unwrap();
        asset_ids.push(asset.id);
        installed_paths.push(installed);
    }

    // Batch touch updates all access timestamps in one single SQLite transaction
    engine.touch_cached_originals(&asset_ids).unwrap();
    let times = engine.database().original_access_times().unwrap();
    for id in &asset_ids {
        assert!(
            times.contains_key(id),
            "batch touch must record access time"
        );
    }

    // Hold OriginalCacheLease for items 0 and 1; evict with budget = 1 byte
    let lease = engine.lease_originals([asset_ids[0], asset_ids[1]]);
    let _ = engine
        .media()
        .cache_stats_and_evict(engine.database(), true, &Default::default(), Some(1))
        .unwrap();

    assert!(
        installed_paths[0].is_file(),
        "leased asset 0 must survive eviction"
    );
    assert!(
        installed_paths[1].is_file(),
        "leased asset 1 must survive eviction"
    );
    assert!(
        !installed_paths[2].is_file(),
        "unleased asset 2 must be evicted"
    );

    // Releasing the lease restores normal LRU eviction
    drop(lease);
    let _ = engine
        .media()
        .cache_stats_and_evict(engine.database(), true, &Default::default(), Some(1))
        .unwrap();
    assert!(
        !installed_paths[0].is_file(),
        "released asset 0 must now evict"
    );
    assert!(
        !installed_paths[1].is_file(),
        "released asset 1 must now evict"
    );
}

#[tokio::test]
async fn multiplexed_original_transfer_shares_progress_and_isolates_consumer_cancel() {
    // 1) Verify HTTP 206 / 200 Range progress accounting
    let range = ByteRange::parse_content_range("bytes 1000-2999/5000").expect("valid range");
    assert_eq!(
        range,
        ByteRange {
            offset: 1000,
            total: 5000
        }
    );
    assert_eq!(range.received(500, 206), Some(1500));
    assert_eq!(range.received(9999, 206), Some(5000));
    assert_eq!(range.received(1200, 200), Some(1200));
    assert_eq!(range.received(9999, 200), Some(5000));
    assert_eq!(range.received(500, 404), None);

    // 2) Live streaming mock WebDAV server with chunk gate for multiplexing & cancel tests
    let tmp = tempdir().unwrap();
    let engine = Arc::new(LiveCharkleEngine::open(tmp.path()).unwrap());

    let chunk1 = vec![0x11u8; 8192];
    let chunk2 = vec![0x22u8; 8192];
    let full_payload: Vec<u8> = chunk1.iter().chain(chunk2.iter()).copied().collect();

    let server_hits = Arc::new(AtomicUsize::new(0));
    let chunk1_sent = Arc::new(Notify::new());
    let allow_chunk2 = Arc::new(Notify::new());
    let listener = TcpListener::bind("127.0.0.1:0").await.unwrap();
    let addr = listener.local_addr().unwrap();

    let s_hits = Arc::clone(&server_hits);
    let s_chunk1 = chunk1.clone();
    let s_chunk2 = chunk2.clone();
    let s_sent = Arc::clone(&chunk1_sent);
    let s_allow = Arc::clone(&allow_chunk2);
    let server = tokio::spawn(async move {
        loop {
            let Ok((mut socket, _)) = listener.accept().await else {
                break;
            };
            let hits = Arc::clone(&s_hits);
            let c1 = s_chunk1.clone();
            let c2 = s_chunk2.clone();
            let sent = Arc::clone(&s_sent);
            let allow = Arc::clone(&s_allow);
            tokio::spawn(async move {
                let mut req_buf = [0u8; 2048];
                let _ = socket.read(&mut req_buf).await;
                hits.fetch_add(1, Ordering::SeqCst);
                let header = format!(
                    "HTTP/1.1 200 OK\r\nContent-Type: application/octet-stream\r\nContent-Length: {}\r\nConnection: close\r\n\r\n",
                    c1.len() + c2.len()
                );
                let _ = socket.write_all(header.as_bytes()).await;
                let _ = socket.write_all(&c1).await;
                let _ = socket.flush().await;
                sent.notify_waiters();
                allow.notified().await;
                let _ = socket.write_all(&c2).await;
                let _ = socket.shutdown().await;
            });
        }
    });

    let mut cfg = engine.sync_config();
    cfg.mode = DriveTransportMode::WebDav;
    cfg.webdav_server_url = format!("http://127.0.0.1:{}/dav/", addr.port());
    cfg.webdav_username = "tester".to_string();
    cfg.webdav_remote_path = "Charkle".to_string();
    if let Some(primary) = cfg.backends.first_mut() {
        primary.mode = DriveTransportMode::WebDav;
        primary.webdav_server_url = cfg.webdav_server_url.clone();
        primary.webdav_username = cfg.webdav_username.clone();
        primary.webdav_remote_path = cfg.webdav_remote_path.clone();
    }
    engine.save_sync_config(cfg).unwrap();

    // Asset 1: Consumer A joins first, Consumer B joins mid-download -> gets replayed bytes,
    // Consumer A cancels -> Consumer B STILL succeeds with only 1 server hit!
    let mut asset1 = AssetRecord::new("Streamed Original", "streamed.bin");
    asset1.drive_file_id = Some("Charkle/Originals/streamed.bin".to_string());
    asset1.is_local_original_cached = false;
    asset1.file_size_bytes = full_payload.len() as i64;
    let id1 = asset1.id;
    engine.database().put_asset(&asset1).unwrap();

    let prog_a = Arc::new(Mutex::new(Vec::<(i64, Option<i64>)>::new()));
    let prog_a_c = Arc::clone(&prog_a);
    let rep_a: OriginalProgressReporter = Arc::new(move |r, e| {
        prog_a_c.lock().unwrap().push((r, e));
    });
    let eng_a = Arc::clone(&engine);
    let task_a = tokio::spawn(async move {
        eng_a
            .original_path_or_download_with_progress(id1, Some(rep_a))
            .await
    });

    chunk1_sent.notified().await;
    // Wait briefly for chunk1 progress sample to reach hub
    for _ in 0..40 {
        if !prog_a.lock().unwrap().is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }

    let prog_b = Arc::new(Mutex::new(Vec::<(i64, Option<i64>)>::new()));
    let prog_b_c = Arc::clone(&prog_b);
    let rep_b: OriginalProgressReporter = Arc::new(move |r, e| {
        prog_b_c.lock().unwrap().push((r, e));
    });
    let eng_b = Arc::clone(&engine);
    let task_b = tokio::spawn(async move {
        eng_b
            .original_path_or_download_with_progress(id1, Some(rep_b))
            .await
    });

    // Wait briefly for late-joining Consumer B to subscribe and receive replayed chunk1 bytes
    for _ in 0..40 {
        if !prog_b.lock().unwrap().is_empty() {
            break;
        }
        tokio::time::sleep(Duration::from_millis(10)).await;
    }
    assert!(
        prog_b
            .lock()
            .unwrap()
            .first()
            .is_some_and(|&(r, e)| r > 0 && r <= 8192 && e == Some(16384)),
        "late-joining consumer B must immediately replay latest byte progress: {:?}",
        prog_b.lock().unwrap()
    );

    // Abort Consumer A -> MUST NOT cancel Consumer B
    task_a.abort();
    let _ = task_a.await;
    tokio::time::sleep(Duration::from_millis(25)).await;

    allow_chunk2.notify_waiters();
    let path_b = task_b
        .await
        .unwrap()
        .expect("consumer B must complete after consumer A cancels");
    assert_eq!(fs::read(&path_b).unwrap(), full_payload);
    assert_eq!(
        server_hits.load(Ordering::SeqCst),
        1,
        "only 1 underlying transfer allowed"
    );
    {
        let samples_b = prog_b.lock().unwrap();
        for pair in samples_b.windows(2) {
            assert!(
                pair[1].0 > pair[0].0,
                "byte samples must stay strictly monotonic"
            );
        }
        assert_eq!(samples_b.last().copied(), Some((16384, Some(16384))));
    }

    // Asset 2: Cancelling the SOLE consumer aborts the underlying download; a subsequent consumer
    // starts a fresh transfer cleanly without inheriting stale cancellation!
    let mut asset2 = AssetRecord::new("Cancel Then Retry", "cancel_retry.bin");
    asset2.drive_file_id = Some("Charkle/Originals/cancel_retry.bin".to_string());
    asset2.is_local_original_cached = false;
    asset2.file_size_bytes = full_payload.len() as i64;
    let id2 = asset2.id;
    engine.database().put_asset(&asset2).unwrap();

    let eng_c1 = Arc::clone(&engine);
    let task_c1 = tokio::spawn(async move {
        eng_c1
            .original_path_or_download_with_progress(id2, None)
            .await
    });
    chunk1_sent.notified().await;
    task_c1.abort();
    let _ = task_c1.await;
    tokio::time::sleep(Duration::from_millis(40)).await;

    let eng_c2 = Arc::clone(&engine);
    let task_c2 = tokio::spawn(async move {
        eng_c2
            .original_path_or_download_with_progress(id2, None)
            .await
    });
    chunk1_sent.notified().await;
    allow_chunk2.notify_waiters();
    let path_c2 = task_c2
        .await
        .unwrap()
        .expect("fresh consumer after full cancellation must succeed cleanly");
    assert_eq!(fs::read(&path_c2).unwrap(), full_payload);
    assert_eq!(
        server_hits.load(Ordering::SeqCst),
        3,
        "1 hit for asset1 + 1 aborted + 1 retried for asset2"
    );

    server.abort();
}
