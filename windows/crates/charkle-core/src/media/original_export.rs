//! Shared batch original export primitives: order-preserving stack-primary deduplication,
//! bounded sliding-window concurrent resolution, non-overwriting atomic file copy, and
//! in-memory eviction-protection leases (`OriginalCacheLeases` / `OriginalCacheLease`).

use std::collections::{HashMap, HashSet};
use std::fs::{self, OpenOptions};
use std::future::Future;
use std::io;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::{Arc, Mutex};

use tokio::sync::watch;
use tokio::task::JoinSet;
use uuid::Uuid;

use crate::error::{CoreError, CoreResult};
use crate::media::pipeline::{truncate_utf8_graphemes, MediaPipeline};

/// Default bounded concurrency for batch clipboard copy and mobile batch share downloads.
pub const DEFAULT_ORIGINAL_EXPORT_PARALLELISM: usize = 4;

/// Cancellation token shared across a batch export / download operation.
#[derive(Clone)]
pub struct OriginalExportCancelToken {
    cancelled: Arc<AtomicBool>,
    tx: Arc<watch::Sender<bool>>,
}

impl Default for OriginalExportCancelToken {
    fn default() -> Self {
        Self::new()
    }
}

impl OriginalExportCancelToken {
    pub fn new() -> Self {
        let (tx, _) = watch::channel(false);
        Self {
            cancelled: Arc::new(AtomicBool::new(false)),
            tx: Arc::new(tx),
        }
    }

    pub fn cancel(&self) {
        self.cancelled.store(true, Ordering::SeqCst);
        let _ = self.tx.send(true);
    }

    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::SeqCst)
    }

    pub fn subscribe(&self) -> watch::Receiver<bool> {
        self.tx.subscribe()
    }
}

/// Result of resolving a batch of asset originals in original selection order.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct OriginalExportResolution {
    pub resolved: Vec<(Uuid, PathBuf)>,
    pub failed: usize,
}

/// Keeps a group of cached originals protected from LRU cache eviction until dropped.
pub struct OriginalCacheLease {
    registry: OriginalCacheLeases,
    token: Option<Uuid>,
}

impl OriginalCacheLease {
    pub fn token(&self) -> Option<Uuid> {
        self.token
    }

    pub fn release(mut self) {
        if let Some(token) = self.token.take() {
            self.registry.end_token(token);
        }
    }
}

impl Drop for OriginalCacheLease {
    fn drop(&mut self) {
        if let Some(token) = self.token.take() {
            self.registry.end_token(token);
        }
    }
}

/// Thread-safe multi-asset lease registry shared between `LiveCharkleEngine` and `MediaPipeline`
/// so both candidate selection and per-file eviction atomically skip leased originals.
#[derive(Clone, Default)]
pub struct OriginalCacheLeases {
    leases: Arc<Mutex<HashMap<Uuid, HashSet<Uuid>>>>,
}

impl OriginalCacheLeases {
    pub fn new() -> Self {
        Self::default()
    }

    /// Registers a token-based lease covering `asset_ids`, returning its token (or `None` if empty).
    pub fn begin_token(&self, asset_ids: impl IntoIterator<Item = Uuid>) -> Option<Uuid> {
        let set: HashSet<Uuid> = asset_ids.into_iter().collect();
        if set.is_empty() {
            return None;
        }
        let token = Uuid::new_v4();
        let mut guard = self.leases.lock().unwrap_or_else(|e| e.into_inner());
        guard.insert(token, set);
        Some(token)
    }

    /// Releases a previously issued lease token.
    pub fn end_token(&self, token: Uuid) {
        let mut guard = self.leases.lock().unwrap_or_else(|e| e.into_inner());
        guard.remove(&token);
    }

    /// Creates an RAII `OriginalCacheLease` covering `asset_ids` that automatically releases on drop.
    pub fn begin(&self, asset_ids: impl IntoIterator<Item = Uuid>) -> OriginalCacheLease {
        let token = self.begin_token(asset_ids);
        OriginalCacheLease {
            registry: self.clone(),
            token,
        }
    }

    /// Returns the union of all currently leased asset IDs.
    pub fn asset_ids(&self) -> HashSet<Uuid> {
        let guard = self.leases.lock().unwrap_or_else(|e| e.into_inner());
        guard.values().flat_map(|ids| ids.iter().copied()).collect()
    }

    /// Returns `true` when any active lease currently covers `asset_id`.
    pub fn is_leased(&self, asset_id: Uuid) -> bool {
        let guard = self.leases.lock().unwrap_or_else(|e| e.into_inner());
        guard.values().any(|ids| ids.contains(&asset_id))
    }

    /// Atomically verifies `asset_id` is not leased before running `perform`.
    /// Returns `None` if any active lease holds `asset_id`.
    pub fn evict_if_unleased<T>(&self, asset_id: Uuid, perform: impl FnOnce() -> T) -> Option<T> {
        let guard = self.leases.lock().unwrap_or_else(|e| e.into_inner());
        if guard.values().any(|ids| ids.contains(&asset_id)) {
            return None;
        }
        Some(perform())
    }
}

/// Platform-agnostic batch original export utilities matching Swift `OriginalExport`.
pub struct OriginalExport;

impl OriginalExport {
    /// Maps each selected asset ID through `primary_id` and deduplicates while preserving the
    /// exact first-seen selection order, with no upper item cap.
    pub fn deduplicated_primary_ids<F>(ids: &[Uuid], mut primary_id: F) -> Vec<Uuid>
    where
        F: FnMut(Uuid) -> Uuid,
    {
        let mut seen = HashSet::with_capacity(ids.len());
        let mut out = Vec::with_capacity(ids.len());
        for &id in ids {
            let resolved = primary_id(id);
            if seen.insert(resolved) {
                out.push(resolved);
            }
        }
        out
    }

    /// Resolves missing originals with bounded sliding-window concurrency (`parallelism`, default 4),
    /// starting a new download only after a slot finishes, returning results in original selection
    /// order. Cancelling via `cancel` aborts in-flight work and returns `None`.
    pub async fn resolve<D, Fut, P>(
        ids: &[Uuid],
        cached: &HashMap<Uuid, PathBuf>,
        parallelism: usize,
        cancel: Option<&OriginalExportCancelToken>,
        download: D,
        mut progress: P,
    ) -> Option<OriginalExportResolution>
    where
        D: Fn(Uuid) -> Fut + Send + Sync + 'static,
        Fut: Future<Output = CoreResult<PathBuf>> + Send + 'static,
        P: FnMut(usize, usize),
    {
        if cancel.is_some_and(OriginalExportCancelToken::is_cancelled) {
            return None;
        }
        let mut cancel_rx = cancel.map(OriginalExportCancelToken::subscribe);
        let max_concurrency = parallelism.max(1);
        let mut urls: Vec<Option<PathBuf>> = ids.iter().map(|id| cached.get(id).cloned()).collect();
        let missing: Vec<(usize, Uuid)> = ids
            .iter()
            .copied()
            .enumerate()
            .filter(|(_, id)| !cached.contains_key(id))
            .collect();
        let missing_total = missing.len();

        if missing_total == 0 {
            let resolved: Vec<(Uuid, PathBuf)> = ids
                .iter()
                .copied()
                .zip(urls)
                .filter_map(|(id, path)| path.map(|p| (id, p)))
                .collect();
            let failed = ids.len().saturating_sub(resolved.len());
            return Some(OriginalExportResolution { resolved, failed });
        }

        progress(0, missing_total);
        let download = Arc::new(download);
        let mut next_idx = 0usize;
        let mut group: JoinSet<(usize, Option<PathBuf>)> = JoinSet::new();

        while next_idx < missing_total && group.len() < max_concurrency {
            let (slot, id) = missing[next_idx];
            next_idx += 1;
            let dl = Arc::clone(&download);
            group.spawn(async move { (slot, dl(id).await.ok()) });
        }

        let mut completed = 0usize;
        loop {
            if cancel.is_some_and(OriginalExportCancelToken::is_cancelled) {
                group.abort_all();
                return None;
            }
            let joined = if let Some(rx) = cancel_rx.as_mut() {
                tokio::select! {
                    biased;
                    changed = rx.changed() => {
                        if changed.is_err() || *rx.borrow() {
                            group.abort_all();
                            return None;
                        }
                        continue;
                    }
                    res = group.join_next() => res,
                }
            } else {
                group.join_next().await
            };

            let Some(task_res) = joined else {
                break;
            };
            if cancel.is_some_and(OriginalExportCancelToken::is_cancelled) {
                group.abort_all();
                return None;
            }
            if let Ok((slot, maybe_path)) = task_res {
                urls[slot] = maybe_path;
            }
            completed += 1;
            progress(completed, missing_total);

            if next_idx < missing_total {
                let (slot, id) = missing[next_idx];
                next_idx += 1;
                let dl = Arc::clone(&download);
                group.spawn(async move { (slot, dl(id).await.ok()) });
            }
        }

        if cancel.is_some_and(OriginalExportCancelToken::is_cancelled) {
            return None;
        }
        let resolved: Vec<(Uuid, PathBuf)> = ids
            .iter()
            .copied()
            .zip(urls)
            .filter_map(|(id, path)| path.map(|p| (id, p)))
            .collect();
        let failed = ids.len().saturating_sub(resolved.len());
        Some(OriginalExportResolution { resolved, failed })
    }

    /// Computes the non-colliding sibling filename for `attempt` (`attempt <= 1` keeps `proposed`;
    /// `attempt >= 2` produces `stem 2.ext`, `stem 3.ext`, truncating `stem` on valid UTF-8
    /// grapheme boundaries to keep the filename within 255 UTF-8 bytes).
    pub fn destination(proposed: &Path, attempt: usize) -> PathBuf {
        if attempt <= 1 {
            return proposed.to_path_buf();
        }
        let file_name = proposed
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or("Original");
        let (stem, ext_suffix) = MediaPipeline::storage_name_parts(file_name);
        let suffix = format!(" {attempt}{ext_suffix}");
        let budget = 255usize.saturating_sub(suffix.len());
        let bounded = truncate_utf8_graphemes(&stem, budget);
        let candidate_name = format!("{bounded}{suffix}");
        match proposed.parent() {
            Some(parent) if !parent.as_os_str().is_empty() => parent.join(candidate_name),
            _ => PathBuf::from(candidate_name),
        }
    }

    /// Stages `source` on the destination volume and publishes it to `proposed` (or a numbered
    /// sibling `name 2.ext`, `name 3.ext`, ...) without ever overwriting an existing entry.
    pub fn copy_non_overwriting(
        source: &Path,
        proposed: &Path,
        is_cancelled: impl Fn() -> bool,
    ) -> CoreResult<PathBuf> {
        if is_cancelled() {
            return Err(CoreError::Io(io::Error::new(
                io::ErrorKind::Interrupted,
                "已取消导出",
            )));
        }
        let directory = proposed
            .parent()
            .filter(|p| !p.as_os_str().is_empty())
            .unwrap_or_else(|| Path::new("."));
        fs::create_dir_all(directory)?;

        struct StagingGuard {
            staging_dir: PathBuf,
            staged_file: PathBuf,
        }
        impl Drop for StagingGuard {
            fn drop(&mut self) {
                let _ = fs::remove_file(&self.staged_file);
                let _ = fs::remove_dir(&self.staging_dir);
            }
        }

        let staging_dir = directory.join(format!(".charkle-export-{}", Uuid::new_v4()));
        fs::create_dir(&staging_dir)?;
        let staged_file = staging_dir.join("original");
        let _guard = StagingGuard {
            staging_dir,
            staged_file: staged_file.clone(),
        };

        fs::copy(source, &staged_file)?;

        let mut attempt = 1usize;
        loop {
            if is_cancelled() {
                return Err(CoreError::Io(io::Error::new(
                    io::ErrorKind::Interrupted,
                    "已取消导出",
                )));
            }
            let target = Self::destination(proposed, attempt);
            match publish_exclusive(&staged_file, &target) {
                Ok(()) => return Ok(target),
                Err(err) if err.kind() == io::ErrorKind::AlreadyExists => {
                    attempt += 1;
                }
                Err(err) => return Err(CoreError::Io(err)),
            }
        }
    }
}

fn publish_exclusive(staged: &Path, target: &Path) -> io::Result<()> {
    match fs::hard_link(staged, target) {
        Ok(()) => {
            let _ = fs::remove_file(staged);
            Ok(())
        }
        Err(err) if err.kind() == io::ErrorKind::AlreadyExists => Err(err),
        Err(err) if is_hard_link_unsupported(&err) => {
            let mut dest = OpenOptions::new()
                .write(true)
                .create_new(true)
                .open(target)?;
            let mut src = fs::File::open(staged)?;
            if let Err(copy_err) = io::copy(&mut src, &mut dest) {
                drop(dest);
                let _ = fs::remove_file(target);
                return Err(copy_err);
            }
            dest.sync_data().ok();
            let _ = fs::remove_file(staged);
            Ok(())
        }
        Err(err) => Err(err),
    }
}

fn is_hard_link_unsupported(err: &io::Error) -> bool {
    matches!(
        err.kind(),
        io::ErrorKind::Unsupported | io::ErrorKind::PermissionDenied
    ) || matches!(err.raw_os_error(), Some(18 | 95 | 38 | 1))
}
