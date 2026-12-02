//! External-edit filesystem watcher for `Originals/` (`ORIGINALS_AND_IMPORT_SYNC_SPEC.md` §3 & §6).
//!
//! Architecture:
//! - Live watching on Windows via overlapped `ReadDirectoryChangesW` (recursive subtree on
//!   `Originals/`, filtering filename/size/last-write notifications strictly to direct
//!   `<UUID>/<candidate>` children).
//! - Offline replay on NTFS/ReFS volumes via `FSCTL_QUERY_USN_JOURNAL` / `FSCTL_READ_USN_JOURNAL`
//!   with per-root SHA-256 cursor persistence (`originals-watcher-cursors.json`).
//! - Conservative degradation without full-library scans whenever the volume does not support USN
//!   journals, the non-elevated process lacks raw volume handle permission, or the journal ID /
//!   cursor wrapped or changed.
//! - Per-asset 2-second quiet-period debounce, serial per asset, max-2 concurrent refresh workers,
//!   persisting cursor checkpoints only once both pending and active queues drain cleanly.

use std::collections::{BTreeMap, HashMap, HashSet};
use std::future::Future;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};
use tokio::sync::mpsc;
use uuid::Uuid;

use charkle_types::models::core::is_original_candidate;

use crate::shell_open::strip_windows_verbatim_prefix;

pub const DEFAULT_DEBOUNCE_WINDOW: Duration = Duration::from_secs(2);
pub const MAX_CONCURRENT_REFRESHES: usize = 2;

/// Persisted NTFS/ReFS USN Journal cursor bound to one resolved `Originals/` root path.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct UsnCursorRecord {
    pub volume_serial: u32,
    pub journal_id: u64,
    pub next_usn: i64,
}

/// Explicit reason when offline USN journal replay cannot run and gracefully degrades to live watch.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum UsnDegradeReason {
    UnsupportedPlatform,
    UnsupportedVolume(String),
    AccessDenied,
    InitialCheckpoint,
    JournalChangedOrWrapped,
    ReadFailed(String),
}

/// Result of attempting offline USN journal replay on startup after layout migration.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct UsnReplayResult {
    pub replayed_asset_ids: Vec<Uuid>,
    pub checkpoint: Option<UsnCursorRecord>,
    pub degraded: Option<UsnDegradeReason>,
}

/// Per-device JSON store holding `originalsWatcher.usnCursor.<sha256(resolvedOriginalsPath)>`.
#[derive(Debug, Clone)]
pub struct WatcherCursorStore {
    path: PathBuf,
}

impl WatcherCursorStore {
    pub fn new(data_dir: &Path) -> Self {
        Self {
            path: data_dir.join("originals-watcher-cursors.json"),
        }
    }

    pub fn cursor_key(originals_root: &Path) -> String {
        let resolved =
            std::fs::canonicalize(originals_root).unwrap_or_else(|_| originals_root.to_path_buf());
        let normalized = strip_windows_verbatim_prefix(&resolved)
            .to_string_lossy()
            .replace('\\', "/");
        let canonical = if cfg!(windows) {
            normalized.to_lowercase()
        } else {
            normalized
        };
        let mut hasher = Sha256::new();
        hasher.update(canonical.as_bytes());
        format!(
            "originalsWatcher.usnCursor.{}",
            hex::encode(hasher.finalize())
        )
    }

    pub fn load(&self, originals_root: &Path) -> Option<UsnCursorRecord> {
        let data = std::fs::read(&self.path).ok()?;
        let map: BTreeMap<String, UsnCursorRecord> = serde_json::from_slice(&data).ok()?;
        map.get(&Self::cursor_key(originals_root)).cloned()
    }

    pub fn save(
        &self,
        originals_root: &Path,
        cursor: Option<&UsnCursorRecord>,
    ) -> Result<(), String> {
        let mut map: BTreeMap<String, UsnCursorRecord> = std::fs::read(&self.path)
            .ok()
            .and_then(|d| serde_json::from_slice(&d).ok())
            .unwrap_or_default();
        let key = Self::cursor_key(originals_root);
        match cursor {
            Some(rec) => {
                map.insert(key, rec.clone());
            }
            None => {
                map.remove(&key);
            }
        }
        if let Some(parent) = self.path.parent() {
            std::fs::create_dir_all(parent).map_err(|e| e.to_string())?;
        }
        let bytes = serde_json::to_vec_pretty(&map).map_err(|e| e.to_string())?;
        let tmp = self
            .path
            .with_file_name(format!(".charkle-cursor-{}.tmp", Uuid::new_v4().simple()));
        std::fs::write(&tmp, &bytes).map_err(|e| e.to_string())?;
        if std::fs::rename(&tmp, &self.path).is_err() {
            let _ = std::fs::remove_file(&self.path);
            std::fs::rename(&tmp, &self.path).map_err(|e| {
                let _ = std::fs::remove_file(&tmp);
                e.to_string()
            })?;
        }
        Ok(())
    }
}

/// Validates a relative path under `Originals/` (e.g. `<UUID>\Notes.docx` or `<UUID>/Notes.docx`)
/// and returns its asset UUID only when it is a direct candidate file inside a UUID directory.
pub fn map_relative_original_edit_path(relative_path: &str) -> Option<Uuid> {
    let normalized = relative_path.replace('\\', "/");
    let trimmed = normalized.trim_start_matches('/');
    let mut parts = trimmed.split('/');
    let dir_part = parts.next()?;
    let file_part = parts.next()?;
    if parts.next().is_some() || !is_original_candidate(file_part) {
        return None;
    }
    Uuid::parse_str(dir_part).ok()
}

pub type AsyncRefreshFn =
    Arc<dyn Fn(Uuid) -> Pin<Box<dyn Future<Output = ()> + Send>> + Send + Sync>;

/// Handle keeping a running `OriginalsEditWatcher` alive; dropping or calling `stop()` cleanly
/// aborts the debounced coordinator and signals the native `ReadDirectoryChangesW` thread to exit.
pub struct OriginalsEditWatcherHandle {
    stopped: Arc<AtomicBool>,
    stop_signal: Option<Box<dyn FnOnce() + Send>>,
    coordinator_task: Option<tokio::task::JoinHandle<()>>,
    native_thread: Option<std::thread::JoinHandle<()>>,
    pub replay_degraded: Option<UsnDegradeReason>,
}

impl OriginalsEditWatcherHandle {
    pub fn stop(&mut self) {
        self.stopped.store(true, Ordering::SeqCst);
        if let Some(sig) = self.stop_signal.take() {
            sig();
        }
        if let Some(task) = self.coordinator_task.take() {
            task.abort();
        }
        if let Some(thread) = self.native_thread.take() {
            let _ = thread.join();
        }
    }
}

impl Drop for OriginalsEditWatcherHandle {
    fn drop(&mut self) {
        self.stop();
    }
}

/// Starts the debounced external-edit coordinator (2s quiet period, serial per asset, max-2
/// concurrent) fed by optional offline USN replay + live `ReadDirectoryChangesW` on Windows.
pub fn start_originals_edit_watcher(
    data_dir: PathBuf,
    originals_dir: PathBuf,
    debounce: Duration,
    refresh_asset: AsyncRefreshFn,
) -> OriginalsEditWatcherHandle {
    let stopped = Arc::new(AtomicBool::new(false));
    let cursor_store = WatcherCursorStore::new(&data_dir);
    let replay = attempt_usn_offline_replay(&originals_dir, &cursor_store);
    let replay_degraded = replay.degraded.clone();
    if let Some(ref reason) = replay_degraded {
        tracing::info!(
            originals = %originals_dir.display(),
            ?reason,
            "Originals offline USN journal replay degraded conservatively to live watcher"
        );
    }

    let (event_tx, event_rx) = mpsc::unbounded_channel::<(Uuid, Option<UsnCursorRecord>)>();

    // Seed any offline-replayed asset IDs immediately with the pending checkpoint so cursor only
    // advances once the entire replay batch finishes draining.
    if replay.replayed_asset_ids.is_empty() {
        if let Some(ref checkpoint) = replay.checkpoint {
            let _ = cursor_store.save(&originals_dir, Some(checkpoint));
        } else if matches!(
            replay_degraded,
            Some(UsnDegradeReason::JournalChangedOrWrapped)
        ) {
            let _ = cursor_store.save(&originals_dir, None);
        }
    } else {
        for (idx, asset_id) in replay.replayed_asset_ids.iter().enumerate() {
            let cp = if idx + 1 == replay.replayed_asset_ids.len() {
                replay.checkpoint.clone()
            } else {
                None
            };
            let _ = event_tx.send((*asset_id, cp));
        }
    }

    let originals_for_coord = originals_dir.clone();
    let store_for_coord = cursor_store.clone();
    let coordinator_task = tokio::spawn(run_debounced_coordinator(
        event_rx,
        debounce,
        MAX_CONCURRENT_REFRESHES,
        refresh_asset,
        Arc::new(move |cursor: UsnCursorRecord| {
            let _ = store_for_coord.save(&originals_for_coord, Some(&cursor));
        }),
    ));

    #[cfg(target_os = "windows")]
    let (native_thread, stop_signal) = {
        win_impl::spawn_read_directory_changes_thread(originals_dir, Arc::clone(&stopped), event_tx)
    };
    #[cfg(not(target_os = "windows"))]
    let (native_thread, stop_signal) = {
        type NativeWatcherParts = (
            Option<std::thread::JoinHandle<()>>,
            Option<Box<dyn FnOnce() + Send>>,
        );
        let _ = event_tx;
        let parts: NativeWatcherParts = (None, None);
        parts
    };

    OriginalsEditWatcherHandle {
        stopped,
        stop_signal,
        coordinator_task: Some(coordinator_task),
        native_thread,
        replay_degraded,
    }
}

/// Core platform-agnostic debounced refresh coordinator (2s quiet period per asset, serial per
/// asset, bounded concurrency, persisting the highest pending USN checkpoint only once empty).
pub async fn run_debounced_coordinator(
    mut rx: mpsc::UnboundedReceiver<(Uuid, Option<UsnCursorRecord>)>,
    debounce: Duration,
    max_concurrent: usize,
    refresh_asset: AsyncRefreshFn,
    on_checkpoint: Arc<dyn Fn(UsnCursorRecord) + Send + Sync>,
) {
    let max_concurrent = max_concurrent.max(1);
    let mut pending: HashMap<Uuid, Instant> = HashMap::new();
    let mut active: HashSet<Uuid> = HashSet::new();
    let mut pending_checkpoint: Option<UsnCursorRecord> = None;
    let (done_tx, mut done_rx) = mpsc::unbounded_channel::<Uuid>();

    loop {
        let next_ready_deadline = pending
            .iter()
            .filter(|(id, _)| !active.contains(*id))
            .map(|(_, deadline)| *deadline)
            .min();

        let sleep_fut = async {
            if let Some(deadline) = next_ready_deadline {
                let now = Instant::now();
                if deadline > now {
                    tokio::time::sleep(deadline - now).await;
                }
            } else {
                std::future::pending::<()>().await;
            }
        };

        tokio::select! {
            maybe_event = rx.recv() => {
                match maybe_event {
                    Some((id, maybe_cursor)) => {
                        pending.insert(id, Instant::now() + debounce);
                        if let Some(cursor) = maybe_cursor {
                            pending_checkpoint = Some(cursor);
                        }
                    }
                    None => {
                        if pending.is_empty() && active.is_empty() {
                            break;
                        }
                    }
                }
            }
            Some(finished_id) = done_rx.recv() => {
                active.remove(&finished_id);
                if pending.is_empty() && active.is_empty() {
                    if let Some(cp) = pending_checkpoint.take() {
                        on_checkpoint(cp);
                    }
                }
            }
            _ = sleep_fut, if next_ready_deadline.is_some() => {}
        }

        // Dispatch ready assets up to `max_concurrent` (never running two refreshes for the same ID).
        let now = Instant::now();
        while active.len() < max_concurrent {
            let next_id = pending
                .iter()
                .filter(|(id, deadline)| !active.contains(*id) && **deadline <= now)
                .min_by_key(|(_, deadline)| **deadline)
                .map(|(id, _)| *id);
            let Some(id) = next_id else {
                break;
            };
            pending.remove(&id);
            active.insert(id);
            let worker = Arc::clone(&refresh_asset);
            let tx = done_tx.clone();
            tokio::spawn(async move {
                worker(id).await;
                let _ = tx.send(id);
            });
        }
    }
}

fn attempt_usn_offline_replay(originals_dir: &Path, store: &WatcherCursorStore) -> UsnReplayResult {
    #[cfg(target_os = "windows")]
    {
        win_impl::replay_ntfs_usn_journal(originals_dir, store)
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = (originals_dir, store);
        UsnReplayResult {
            replayed_asset_ids: Vec::new(),
            checkpoint: None,
            degraded: Some(UsnDegradeReason::UnsupportedPlatform),
        }
    }
}

#[cfg(target_os = "windows")]
#[allow(unsafe_code)]
mod win_impl {
    use super::*;
    use std::ffi::c_void;
    use std::mem::size_of;
    use std::os::windows::ffi::OsStrExt;

    use windows::core::PCWSTR;
    use windows::Win32::Foundation::{
        CloseHandle, GetLastError, ERROR_ACCESS_DENIED, ERROR_IO_PENDING, ERROR_NOTIFY_ENUM_DIR,
        HANDLE, INVALID_HANDLE_VALUE, WAIT_OBJECT_0,
    };
    use windows::Win32::Storage::FileSystem::{
        CreateFileW, GetFinalPathNameByHandleW, GetVolumeInformationW, OpenFileById,
        ReadDirectoryChangesW, FILE_FLAG_BACKUP_SEMANTICS, FILE_FLAG_OVERLAPPED,
        FILE_ID_DESCRIPTOR, FILE_ID_DESCRIPTOR_0, FILE_ID_TYPE, FILE_LIST_DIRECTORY,
        FILE_NOTIFY_CHANGE_FILE_NAME, FILE_NOTIFY_CHANGE_LAST_WRITE, FILE_NOTIFY_CHANGE_SIZE,
        FILE_NOTIFY_INFORMATION, FILE_SHARE_DELETE, FILE_SHARE_READ, FILE_SHARE_WRITE,
        OPEN_EXISTING,
    };
    use windows::Win32::System::Ioctl::{
        FSCTL_QUERY_USN_JOURNAL, FSCTL_READ_USN_JOURNAL, READ_USN_JOURNAL_DATA_V0,
        USN_JOURNAL_DATA_V0, USN_REASON_CLOSE, USN_REASON_DATA_EXTEND, USN_REASON_DATA_OVERWRITE,
        USN_REASON_DATA_TRUNCATION, USN_REASON_RENAME_NEW_NAME, USN_RECORD_V2,
    };
    use windows::Win32::System::Threading::{
        CreateEventW, ResetEvent, SetEvent, WaitForMultipleObjects, INFINITE,
    };
    use windows::Win32::System::IO::{
        CancelIoEx, DeviceIoControl, GetOverlappedResult, OVERLAPPED,
    };

    use crate::recycle::windows_drive_root;

    const GENERIC_READ_FLAG: u32 = 0x8000_0000;

    struct OwnedHandle(HANDLE);
    impl Drop for OwnedHandle {
        fn drop(&mut self) {
            if !self.0.is_invalid() && self.0 != HANDLE(std::ptr::null_mut()) {
                unsafe {
                    let _ = CloseHandle(self.0);
                }
            }
        }
    }

    fn to_wide_nul(s: &std::ffi::OsStr) -> Vec<u16> {
        s.encode_wide().chain(std::iter::once(0)).collect()
    }

    /// Queries the volume's NTFS/ReFS USN Journal and replays changes inside `originals_dir` since
    /// the last persisted cursor, degrading conservatively without full-library scans on any
    /// unsupported volume, permission error (e.g. non-elevated UAC token), or journal wrap.
    pub fn replay_ntfs_usn_journal(
        originals_dir: &Path,
        store: &WatcherCursorStore,
    ) -> UsnReplayResult {
        let resolved_root =
            std::fs::canonicalize(originals_dir).unwrap_or_else(|_| originals_dir.to_path_buf());
        let clean_root = strip_windows_verbatim_prefix(&resolved_root);
        let Some(drive_root) = windows_drive_root(&clean_root) else {
            return UsnReplayResult {
                replayed_asset_ids: Vec::new(),
                checkpoint: None,
                degraded: Some(UsnDegradeReason::UnsupportedVolume(
                    "Non-drive path".to_string(),
                )),
            };
        };

        let root_wide: Vec<u16> = drive_root
            .encode_utf16()
            .chain(std::iter::once(0))
            .collect();
        let mut volume_serial: u32 = 0;
        let mut fs_name_buf = [0u16; 64];
        // SAFETY: Output buffers are stack-owned with exact lengths.
        let vol_ok = unsafe {
            GetVolumeInformationW(
                PCWSTR(root_wide.as_ptr()),
                None,
                Some(&mut volume_serial),
                None,
                None,
                Some(&mut fs_name_buf),
            )
            .is_ok()
        };
        if !vol_ok {
            return UsnReplayResult {
                replayed_asset_ids: Vec::new(),
                checkpoint: None,
                degraded: Some(UsnDegradeReason::UnsupportedVolume(
                    "GetVolumeInformationW failed".to_string(),
                )),
            };
        }
        let fs_nul = fs_name_buf
            .iter()
            .position(|&c| c == 0)
            .unwrap_or(fs_name_buf.len());
        let fs_name = String::from_utf16_lossy(&fs_name_buf[..fs_nul]);
        if !fs_name.eq_ignore_ascii_case("NTFS") && !fs_name.eq_ignore_ascii_case("ReFS") {
            return UsnReplayResult {
                replayed_asset_ids: Vec::new(),
                checkpoint: None,
                degraded: Some(UsnDegradeReason::UnsupportedVolume(fs_name)),
            };
        }

        let vol_device = format!(r"\\.\{}:", &drive_root[..1]);
        let vol_wide: Vec<u16> = vol_device
            .encode_utf16()
            .chain(std::iter::once(0))
            .collect();
        // SAFETY: Read-only volume handle for USN Journal query/read; closed by `OwnedHandle`.
        let vol_handle = unsafe {
            CreateFileW(
                PCWSTR(vol_wide.as_ptr()),
                GENERIC_READ_FLAG,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                None,
                OPEN_EXISTING,
                Default::default(),
                None,
            )
        };
        let vol_handle = match vol_handle {
            Ok(h) if h != INVALID_HANDLE_VALUE => OwnedHandle(h),
            _ => {
                let err = unsafe { GetLastError() };
                let reason = if err == ERROR_ACCESS_DENIED {
                    UsnDegradeReason::AccessDenied
                } else {
                    UsnDegradeReason::ReadFailed(format!("CreateFileW volume failed: {err:?}"))
                };
                return UsnReplayResult {
                    replayed_asset_ids: Vec::new(),
                    checkpoint: None,
                    degraded: Some(reason),
                };
            }
        };

        let mut journal = USN_JOURNAL_DATA_V0::default();
        let mut returned: u32 = 0;
        let query_ok = unsafe {
            DeviceIoControl(
                vol_handle.0,
                FSCTL_QUERY_USN_JOURNAL,
                None,
                0,
                Some((&mut journal as *mut USN_JOURNAL_DATA_V0).cast::<c_void>()),
                size_of::<USN_JOURNAL_DATA_V0>() as u32,
                Some(&mut returned),
                None,
            )
            .is_ok()
        };
        if !query_ok {
            return UsnReplayResult {
                replayed_asset_ids: Vec::new(),
                checkpoint: None,
                degraded: Some(UsnDegradeReason::UnsupportedVolume(
                    "USN Journal inactive".to_string(),
                )),
            };
        }

        let latest_checkpoint = UsnCursorRecord {
            volume_serial,
            journal_id: journal.UsnJournalID,
            next_usn: journal.NextUsn,
        };

        let Some(previous) = store.load(originals_dir) else {
            return UsnReplayResult {
                replayed_asset_ids: Vec::new(),
                checkpoint: Some(latest_checkpoint),
                degraded: Some(UsnDegradeReason::InitialCheckpoint),
            };
        };

        if previous.volume_serial != volume_serial
            || previous.journal_id != journal.UsnJournalID
            || previous.next_usn < journal.LowestValidUsn
            || previous.next_usn > journal.NextUsn
        {
            return UsnReplayResult {
                replayed_asset_ids: Vec::new(),
                checkpoint: Some(latest_checkpoint),
                degraded: Some(UsnDegradeReason::JournalChangedOrWrapped),
            };
        }

        if previous.next_usn == journal.NextUsn {
            return UsnReplayResult {
                replayed_asset_ids: Vec::new(),
                checkpoint: Some(latest_checkpoint),
                degraded: None,
            };
        }

        let clean_root_lower = clean_root
            .to_string_lossy()
            .replace('\\', "/")
            .to_lowercase();
        let root_prefix_lower = format!("{}/", clean_root_lower.trim_end_matches('/'));
        let reason_mask = USN_REASON_CLOSE
            | USN_REASON_DATA_OVERWRITE
            | USN_REASON_DATA_EXTEND
            | USN_REASON_DATA_TRUNCATION
            | USN_REASON_RENAME_NEW_NAME;

        let mut read_data = READ_USN_JOURNAL_DATA_V0 {
            StartUsn: previous.next_usn,
            ReasonMask: reason_mask,
            ReturnOnlyOnClose: 0,
            Timeout: 0,
            BytesToWaitFor: 0,
            UsnJournalID: journal.UsnJournalID,
        };

        let mut buffer = vec![0u8; 64 * 1024];
        let mut parent_cache: HashMap<u64, Option<Uuid>> = HashMap::new();
        let mut asset_ids = Vec::new();
        let mut seen_ids = HashSet::new();
        let mut pages = 0usize;

        while pages < 256 {
            pages += 1;
            let mut bytes_out: u32 = 0;
            let ok = unsafe {
                DeviceIoControl(
                    vol_handle.0,
                    FSCTL_READ_USN_JOURNAL,
                    Some((&read_data as *const READ_USN_JOURNAL_DATA_V0).cast::<c_void>()),
                    size_of::<READ_USN_JOURNAL_DATA_V0>() as u32,
                    Some(buffer.as_mut_ptr().cast::<c_void>()),
                    buffer.len() as u32,
                    Some(&mut bytes_out),
                    None,
                )
                .is_ok()
            };
            if !ok || (bytes_out as usize) <= size_of::<i64>() {
                break;
            }
            let next_usn = i64::from_le_bytes(buffer[0..8].try_into().unwrap_or([0; 8]));
            let mut offset = size_of::<i64>();
            let total = bytes_out as usize;
            while offset + size_of::<USN_RECORD_V2>() <= total {
                // SAFETY: `offset` is bounded within `buffer[..total]` and aligned to 8 bytes by NTFS.
                let rec = unsafe { &*(buffer.as_ptr().add(offset).cast::<USN_RECORD_V2>()) };
                let rec_len = rec.RecordLength as usize;
                if rec_len == 0 || offset + rec_len > total {
                    break;
                }
                if rec.MajorVersion == 2 {
                    let name_off = offset + rec.FileNameOffset as usize;
                    let name_len = rec.FileNameLength as usize;
                    if name_off + name_len <= offset + rec_len && name_len % 2 == 0 {
                        let utf16: Vec<u16> = buffer[name_off..name_off + name_len]
                            .chunks_exact(2)
                            .map(|c| u16::from_le_bytes([c[0], c[1]]))
                            .collect();
                        let file_name = String::from_utf16_lossy(&utf16);
                        if is_original_candidate(&file_name) {
                            let parent_frn = rec.ParentFileReferenceNumber;
                            let asset_id = *parent_cache.entry(parent_frn).or_insert_with(|| {
                                resolve_parent_frn_asset_id(
                                    vol_handle.0,
                                    parent_frn,
                                    &root_prefix_lower,
                                )
                            });
                            if let Some(id) = asset_id {
                                if seen_ids.insert(id) {
                                    asset_ids.push(id);
                                }
                            }
                        }
                    }
                }
                offset += rec_len;
            }
            if next_usn <= read_data.StartUsn || next_usn >= journal.NextUsn {
                break;
            }
            read_data.StartUsn = next_usn;
        }

        UsnReplayResult {
            replayed_asset_ids: asset_ids,
            checkpoint: Some(latest_checkpoint),
            degraded: None,
        }
    }

    fn resolve_parent_frn_asset_id(
        vol_handle: HANDLE,
        parent_frn: u64,
        root_prefix_lower: &str,
    ) -> Option<Uuid> {
        let desc = FILE_ID_DESCRIPTOR {
            dwSize: size_of::<FILE_ID_DESCRIPTOR>() as u32,
            Type: FILE_ID_TYPE(0), // FileIdType
            Anonymous: FILE_ID_DESCRIPTOR_0 {
                FileId: parent_frn as i64,
            },
        };
        let dir_handle = unsafe {
            OpenFileById(
                vol_handle,
                &desc,
                0,
                FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                None,
                FILE_FLAG_BACKUP_SEMANTICS,
            )
            .ok()?
        };
        let dir_handle = OwnedHandle(dir_handle);
        let mut path_buf = vec![0u16; 1024];
        let len =
            unsafe { GetFinalPathNameByHandleW(dir_handle.0, &mut path_buf, Default::default()) };
        if len == 0 || (len as usize) >= path_buf.len() {
            return None;
        }
        let raw = String::from_utf16_lossy(&path_buf[..len as usize]);
        let clean = strip_windows_verbatim_prefix(Path::new(&raw))
            .to_string_lossy()
            .replace('\\', "/")
            .to_lowercase();
        let rest = clean.strip_prefix(root_prefix_lower)?;
        if rest.contains('/') {
            return None;
        }
        Uuid::parse_str(rest).ok()
    }

    #[allow(clippy::type_complexity)]
    pub fn spawn_read_directory_changes_thread(
        originals_dir: PathBuf,
        stopped: Arc<AtomicBool>,
        event_tx: mpsc::UnboundedSender<(Uuid, Option<UsnCursorRecord>)>,
    ) -> (
        Option<std::thread::JoinHandle<()>>,
        Option<Box<dyn FnOnce() + Send>>,
    ) {
        let stop_event_raw = unsafe {
            CreateEventW(None, true, false, PCWSTR::null())
                .ok()
                .map(|h| h.0 as isize)
                .unwrap_or(0)
        };
        if stop_event_raw == 0 {
            return (None, None);
        }

        let stop_signal: Box<dyn FnOnce() + Send> = Box::new(move || {
            let h = HANDLE(stop_event_raw as *mut c_void);
            unsafe {
                let _ = SetEvent(h);
            }
        });

        let thread = std::thread::Builder::new()
            .name("charkle-originals-watcher".to_string())
            .spawn(move || {
                let stop_event = OwnedHandle(HANDLE(stop_event_raw as *mut c_void));
                let _ = std::fs::create_dir_all(&originals_dir);
                let wide_dir = to_wide_nul(originals_dir.as_os_str());
                let dir_handle = unsafe {
                    CreateFileW(
                        PCWSTR(wide_dir.as_ptr()),
                        FILE_LIST_DIRECTORY.0,
                        FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                        None,
                        OPEN_EXISTING,
                        FILE_FLAG_BACKUP_SEMANTICS | FILE_FLAG_OVERLAPPED,
                        None,
                    )
                };
                let Ok(dir_raw) = dir_handle else {
                    tracing::warn!(
                        dir = %originals_dir.display(),
                        "Failed to open Originals directory for ReadDirectoryChangesW"
                    );
                    return;
                };
                let dir_handle = OwnedHandle(dir_raw);
                let Ok(io_event_raw) = (unsafe { CreateEventW(None, true, false, PCWSTR::null()) })
                else {
                    return;
                };
                let io_event = OwnedHandle(io_event_raw);

                // 64 KiB DWORD-aligned buffer for `FILE_NOTIFY_INFORMATION` records.
                let mut buffer = vec![0u32; 16 * 1024];
                let notify_filter = FILE_NOTIFY_CHANGE_FILE_NAME
                    | FILE_NOTIFY_CHANGE_SIZE
                    | FILE_NOTIFY_CHANGE_LAST_WRITE;

                while !stopped.load(Ordering::SeqCst) {
                    let _ = unsafe { ResetEvent(io_event.0) };
                    let mut overlapped = OVERLAPPED {
                        hEvent: io_event.0,
                        ..Default::default()
                    };
                    let mut bytes_returned: u32 = 0;
                    let issued = unsafe {
                        ReadDirectoryChangesW(
                            dir_handle.0,
                            buffer.as_mut_ptr().cast::<c_void>(),
                            (buffer.len() * size_of::<u32>()) as u32,
                            true,
                            notify_filter,
                            Some(&mut bytes_returned as *mut u32),
                            Some(&mut overlapped as *mut OVERLAPPED),
                            None,
                        )
                    };
                    if let Err(err) = issued {
                        let code = unsafe { GetLastError() };
                        if code != ERROR_IO_PENDING {
                            if code == ERROR_NOTIFY_ENUM_DIR {
                                tracing::warn!(
                                    "ReadDirectoryChangesW buffer overflowed; continuing without full scan"
                                );
                                continue;
                            }
                            tracing::warn!(?err, "ReadDirectoryChangesW exited");
                            break;
                        }
                    }

                    let handles = [io_event.0, stop_event.0];
                    let wait = unsafe { WaitForMultipleObjects(&handles, false, INFINITE) };
                    if wait.0 == WAIT_OBJECT_0.0 + 1 || stopped.load(Ordering::SeqCst) {
                        unsafe {
                            let _ = CancelIoEx(dir_handle.0, Some(&overlapped as *const OVERLAPPED));
                        }
                        break;
                    }
                    if wait != WAIT_OBJECT_0 {
                        break;
                    }

                    let mut transferred: u32 = 0;
                    if unsafe {
                        GetOverlappedResult(dir_handle.0, &overlapped, &mut transferred, false)
                    }
                    .is_err()
                    {
                        let code = unsafe { GetLastError() };
                        if code == ERROR_NOTIFY_ENUM_DIR {
                            tracing::warn!("Originals watcher notification overflow; skipping gap");
                            continue;
                        }
                        break;
                    }
                    if transferred == 0 {
                        continue;
                    }

                    let byte_slice = unsafe {
                        std::slice::from_raw_parts(
                            buffer.as_ptr().cast::<u8>(),
                            transferred as usize,
                        )
                    };
                    let mut offset = 0usize;
                    while offset + size_of::<FILE_NOTIFY_INFORMATION>() <= byte_slice.len() {
                        let info = unsafe {
                            &*(byte_slice.as_ptr().add(offset).cast::<FILE_NOTIFY_INFORMATION>())
                        };
                        let name_bytes = info.FileNameLength as usize;
                        let name_ptr = info.FileName.as_ptr();
                        let name_end = offset + 12 + name_bytes;
                        if name_bytes % 2 == 0 && name_end <= byte_slice.len() {
                            let utf16 = unsafe {
                                std::slice::from_raw_parts(name_ptr, name_bytes / 2)
                            };
                            let rel = String::from_utf16_lossy(utf16);
                            if let Some(asset_id) = map_relative_original_edit_path(&rel) {
                                let _ = event_tx.send((asset_id, None));
                            }
                        }
                        if info.NextEntryOffset == 0 {
                            break;
                        }
                        offset += info.NextEntryOffset as usize;
                    }
                }
            })
            .ok();

        (thread, Some(stop_signal))
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::sync::atomic::AtomicUsize;

    #[test]
    fn maps_relative_paths_and_persists_per_root_cursor() {
        let id = Uuid::new_v4();
        let id_str = charkle_types::wire::swift_codec::format_swift_uuid(&id);
        assert_eq!(
            map_relative_original_edit_path(&format!(r"{id_str}\Notes.docx")),
            Some(id)
        );
        assert_eq!(
            map_relative_original_edit_path(&format!("{id_str}/Notes.docx")),
            Some(id)
        );
        for ignored in [
            format!("{id_str}.docx"),
            format!("{id_str}/"),
            format!("{id_str}/sub/Notes.docx"),
            format!("{id_str}/~$Notes.docx"),
            format!("{id_str}/.hidden"),
            format!("{id_str}/Notes.TMP"),
            format!("{id_str}/Notes.docx.sb-6b7f1446-t2Wdhu"),
            "not-a-uuid/Notes.docx".to_string(),
        ] {
            assert_eq!(map_relative_original_edit_path(&ignored), None);
        }

        let tmp = tempfile::tempdir().unwrap();
        let store = WatcherCursorStore::new(tmp.path());
        let root_a = tmp.path().join("OriginalsA");
        std::fs::create_dir_all(&root_a).unwrap();
        let cursor = UsnCursorRecord {
            volume_serial: 42,
            journal_id: 999,
            next_usn: 123456,
        };
        store.save(&root_a, Some(&cursor)).unwrap();
        assert_eq!(store.load(&root_a), Some(cursor));
        store.save(&root_a, None).unwrap();
        assert_eq!(store.load(&root_a), None);
    }

    #[tokio::test]
    async fn debounces_per_asset_caps_concurrency_at_two_and_checkpoints_after_drain() {
        let (tx, rx) = mpsc::unbounded_channel();
        let active_now = Arc::new(AtomicUsize::new(0));
        let max_seen = Arc::new(AtomicUsize::new(0));
        let calls = Arc::new(std::sync::Mutex::new(Vec::<Uuid>::new()));
        let checkpointed = Arc::new(std::sync::Mutex::new(None::<UsnCursorRecord>));

        let a = Uuid::new_v4();
        let b = Uuid::new_v4();
        let c = Uuid::new_v4();
        let cp = UsnCursorRecord {
            volume_serial: 1,
            journal_id: 2,
            next_usn: 300,
        };

        // Burst events for `a`, plus `b` and `c`
        tx.send((a, None)).unwrap();
        tx.send((a, None)).unwrap();
        tx.send((b, None)).unwrap();
        tx.send((c, Some(cp.clone()))).unwrap();
        drop(tx);

        let active_c = Arc::clone(&active_now);
        let max_c = Arc::clone(&max_seen);
        let calls_c = Arc::clone(&calls);
        let cp_c = Arc::clone(&checkpointed);

        run_debounced_coordinator(
            rx,
            Duration::from_millis(40),
            2,
            Arc::new(move |id| {
                let active_c = Arc::clone(&active_c);
                let max_c = Arc::clone(&max_c);
                let calls_c = Arc::clone(&calls_c);
                Box::pin(async move {
                    let cur = active_c.fetch_add(1, Ordering::SeqCst) + 1;
                    max_c.fetch_max(cur, Ordering::SeqCst);
                    tokio::time::sleep(Duration::from_millis(30)).await;
                    calls_c.lock().unwrap().push(id);
                    active_c.fetch_sub(1, Ordering::SeqCst);
                })
            }),
            Arc::new(move |cursor| {
                *cp_c.lock().unwrap() = Some(cursor);
            }),
        )
        .await;

        let executed = calls.lock().unwrap().clone();
        assert_eq!(
            executed.len(),
            3,
            "burst events for `a` must coalesce to one refresh"
        );
        assert!(max_seen.load(Ordering::SeqCst) <= 2);
        assert_eq!(*checkpointed.lock().unwrap(), Some(cp));
    }
}
