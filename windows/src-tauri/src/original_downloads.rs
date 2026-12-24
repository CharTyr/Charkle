//! Application-level original download coordinator, drag-out cloud resolver/feedback,
//! and sequence-checked clipboard coordinator (`OriginalDownloadCenter` + `ClipboardCoordinator`).
//!
//! Mirrors macOS `OriginalDownloadCenter.swift`, `MasonryDragExport.swift`, and
//! `LibraryStore.swift` clipboard preparation while bridging Win32 OLE `drag_out.rs`
//! and `clipboard.rs`.

use std::collections::{HashMap, HashSet, VecDeque};
use std::path::PathBuf;
use std::sync::atomic::{AtomicBool, AtomicU64, Ordering};
use std::sync::{Arc, Condvar, Mutex};
use std::time::{Duration, Instant};

use charkle_core::engine::LiveCharkleEngine;
use charkle_core::media::{
    OriginalCacheLease, OriginalExportCancelToken, DEFAULT_ORIGINAL_EXPORT_PARALLELISM,
};
use charkle_core::models::core::AssetRecord;
use charkle_core::wire::swift_codec::format_swift_uuid;
use charkle_platform_win::clipboard::{
    clipboard_sequence_number, copy_files_to_clipboard_checked, prepare_single_clipboard_image,
    ClipboardWriteOutcome, SingleClipboardImage,
};
use charkle_platform_win::drag_out::{
    OutboundCloudResolver, OutboundItemOutcome, OutboundResolveState,
};
use chrono::Utc;
use serde::{Deserialize, Serialize};
use tokio::sync::Notify;
use tokio::task::AbortHandle;
use uuid::Uuid;

const STATE_EMIT_THROTTLE: Duration = Duration::from_millis(100);
const BACKGROUND_STATUS_THROTTLE: Duration = Duration::from_secs(1);
const DRAG_FEEDBACK_SETTLE_DELAY: Duration = Duration::from_secs(2);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OriginalDownloadSource {
    Drag,
    Copy,
    Cut,
}

impl OriginalDownloadSource {
    pub const fn label(self) -> &'static str {
        match self {
            Self::Drag => "拖出到其他应用",
            Self::Copy => "拷贝到剪贴板",
            Self::Cut => "剪切到剪贴板",
        }
    }

    pub fn from_optional_str(raw: Option<&str>) -> Self {
        match raw.map(str::trim) {
            Some("cut") => Self::Cut,
            Some("drag") => Self::Drag,
            _ => Self::Copy,
        }
    }
}

#[derive(Debug, Clone)]
pub struct OriginalDownloadFile {
    pub id: Uuid,
    pub name: String,
    pub size: i64,
}

impl OriginalDownloadFile {
    pub fn from_asset(id: Uuid, asset: Option<&AssetRecord>) -> Self {
        let name = asset
            .map(|a| a.file_name.clone())
            .filter(|s| !s.trim().is_empty())
            .unwrap_or_else(|| format_swift_uuid(&id));
        let size = asset.map(|a| a.file_size_bytes.max(0)).unwrap_or(0);
        Self { id, name, size }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum OriginalDownloadItemStatus {
    Waiting,
    Downloading,
    Completed,
    Failed,
    Cancelled,
}

impl OriginalDownloadItemStatus {
    pub const fn is_active(self) -> bool {
        matches!(self, Self::Waiting | Self::Downloading)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OriginalDownloadItemSnapshot {
    pub id: String,
    pub name: String,
    pub size: i64,
    pub status: OriginalDownloadItemStatus,
    pub failure_reason: Option<String>,
    pub started_at_ms: Option<i64>,
    pub bytes: i64,
    pub expected: Option<i64>,
    pub received_byte_progress: bool,
    pub delivery_status: Option<OutboundItemOutcome>,
    pub can_retry_download: bool,
    pub has_issue: bool,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OriginalDownloadBatchSnapshot {
    pub id: String,
    pub source: OriginalDownloadSource,
    pub source_label: String,
    pub started_at_ms: i64,
    pub is_active: bool,
    pub has_pending_downloads: bool,
    pub awaiting_delivery: bool,
    pub completed_count: usize,
    pub failed_count: usize,
    pub items: Vec<OriginalDownloadItemSnapshot>,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OriginalDownloadSummaryEvent {
    pub message: String,
    pub tone: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct OriginalDownloadBackgroundStatusEvent {
    pub message: String,
    pub is_active: bool,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClipboardCopyResult {
    pub copied: usize,
    pub failed: usize,
    pub cancelled: bool,
}

#[derive(Debug, Clone, Default, PartialEq, Eq)]
pub struct DragIncompleteReport {
    pub failed: usize,
    pub write_failed: usize,
    pub timed_out: usize,
    pub renamed: Vec<String>,
    pub downloading: usize,
    pub downloaded: usize,
}

impl DragIncompleteReport {
    pub fn is_empty(&self) -> bool {
        self.failed == 0
            && self.write_failed == 0
            && self.timed_out == 0
            && self.renamed.is_empty()
            && self.downloading == 0
            && self.downloaded == 0
    }

    /// Formats the exact cross-platform drag-out summary toast (`BATCH_ORIGINAL_EXPORT_SYNC_SPEC.md` §2.2).
    pub fn to_toast(&self) -> Option<OriginalDownloadSummaryEvent> {
        let mut messages: Vec<String> = Vec::new();
        if self.failed > 0 {
            messages.push(format!("{} 项原文件下载失败，未导出", self.failed));
        }
        if self.write_failed > 0 {
            messages.push(format!("{} 项原文件无法写入目标位置", self.write_failed));
        }
        if self.timed_out > 0 {
            messages.push(format!(
                "{} 项原文件还在下载，下载完成后再拖一次即可",
                self.timed_out
            ));
        }
        for name in &self.renamed {
            if name.starts_with("目标位置已有同名文件") {
                messages.push(name.clone());
            } else {
                messages.push(format!("目标位置已有同名文件，已另存为「{name}」"));
            }
        }
        if self.downloading > 0 && self.downloaded > 0 {
            messages.push(format!(
                "{} 项原文件正在下载，{} 项已下载，下载完成后再拖一次即可",
                self.downloading, self.downloaded
            ));
        } else if self.downloading > 0 {
            messages.push(format!(
                "{} 项原文件正在下载，下载完成后再拖一次即可",
                self.downloading
            ));
        } else if self.downloaded > 0 {
            messages.push(format!("{} 项原文件已下载，再拖一次即可", self.downloaded));
        }
        if messages.is_empty() {
            return None;
        }
        let is_warning = self.failed > 0
            || self.write_failed > 0
            || self.timed_out > 0
            || !self.renamed.is_empty();
        Some(OriginalDownloadSummaryEvent {
            message: messages.join("；"),
            tone: if is_warning { "warning" } else { "info" }.to_string(),
        })
    }
}

/// Callback hooks connecting `OriginalDownloadCenter` to Tauri events (or test harnesses).
#[derive(Clone)]
pub struct DownloadCenterCallbacks {
    pub on_batches: Arc<dyn Fn(Vec<OriginalDownloadBatchSnapshot>) + Send + Sync>,
    pub on_summary: Arc<dyn Fn(OriginalDownloadSummaryEvent) + Send + Sync>,
    pub on_background_status: Arc<dyn Fn(OriginalDownloadBackgroundStatusEvent) + Send + Sync>,
    pub is_main_window_hidden: Arc<dyn Fn() -> bool + Send + Sync>,
}

impl Default for DownloadCenterCallbacks {
    fn default() -> Self {
        Self {
            on_batches: Arc::new(|_| {}),
            on_summary: Arc::new(|_| {}),
            on_background_status: Arc::new(|_| {}),
            is_main_window_hidden: Arc::new(|| false),
        }
    }
}

struct TicketState {
    resolve: OutboundResolveState,
    wait_aborted: bool,
}

/// Per-item ticket returned when submitting a batch to `OriginalDownloadCenter`.
pub struct OriginalDownloadTicket {
    pub asset_id: Uuid,
    pub batch_id: Uuid,
    state: Mutex<TicketState>,
    cancelled: AtomicBool,
    condvar: Condvar,
    async_notify: Notify,
    batch_change_signal: Arc<(Mutex<u64>, Condvar)>,
    on_cancel: Arc<dyn Fn(Uuid, Uuid) + Send + Sync>,
}

impl OriginalDownloadTicket {
    pub fn is_cancelled(&self) -> bool {
        self.cancelled.load(Ordering::SeqCst)
    }

    pub fn poll_state(&self) -> OutboundResolveState {
        self.state
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .resolve
            .clone()
    }

    pub fn cancel(&self) {
        if self.cancelled.swap(true, Ordering::SeqCst) {
            return;
        }
        {
            let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
            if matches!(guard.resolve, OutboundResolveState::Pending) {
                guard.resolve = OutboundResolveState::Cancelled;
            }
            guard.wait_aborted = true;
            self.condvar.notify_all();
        }
        self.async_notify.notify_waiters();
        bump_signal(&self.batch_change_signal);
        (self.on_cancel)(self.batch_id, self.asset_id);
    }

    fn resolve(&self, next: OutboundResolveState) {
        {
            let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
            if !matches!(guard.resolve, OutboundResolveState::Pending) {
                return;
            }
            guard.resolve = next;
            self.condvar.notify_all();
        }
        self.async_notify.notify_waiters();
        bump_signal(&self.batch_change_signal);
    }

    /// Atomically marks waiting streams aborted under the ticket `Mutex` and wakes all
    /// threads blocked in `wait_blocking_until` without lost-wakeup races.
    pub fn abort_wait(&self) {
        {
            let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
            guard.wait_aborted = true;
            self.condvar.notify_all();
        }
        self.async_notify.notify_waiters();
    }

    /// Blocks a background worker thread (e.g. Explorer's async `IStream::Read`) until settled,
    /// until `deadline` expires, or until `abort_wait()` / `cancel()` is invoked.
    pub fn wait_blocking_until(&self, deadline: Instant) -> OutboundResolveState {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        while matches!(guard.resolve, OutboundResolveState::Pending) && !guard.wait_aborted {
            let Some(remaining) = deadline.checked_duration_since(Instant::now()) else {
                break;
            };
            if remaining.is_zero() {
                break;
            }
            let (next, timeout_res) = self
                .condvar
                .wait_timeout(guard, remaining)
                .unwrap_or_else(|e| e.into_inner());
            guard = next;
            if timeout_res.timed_out() {
                break;
            }
        }
        guard.resolve.clone()
    }

    /// Blocks a background worker thread until settled or until the 45-second drag deadline elapses.
    pub fn wait_blocking(&self) -> OutboundResolveState {
        self.wait_blocking_until(
            Instant::now() + charkle_platform_win::drag_out::DEFAULT_HDROP_DROP_TIMEOUT,
        )
    }

    /// Awaits completion without blocking a Tokio worker thread.
    pub async fn wait_async(&self) -> OutboundResolveState {
        loop {
            let notified = self.async_notify.notified();
            {
                let guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
                if !matches!(guard.resolve, OutboundResolveState::Pending) {
                    return guard.resolve.clone();
                }
            }
            notified.await;
        }
    }
}

fn bump_signal(signal: &(Mutex<u64>, Condvar)) {
    let mut seq = signal.0.lock().unwrap_or_else(|e| e.into_inner());
    *seq = seq.wrapping_add(1);
    signal.1.notify_all();
}

/// Handle for a submitted download batch.
#[derive(Clone)]
pub struct DownloadBatchRequest {
    pub batch_id: Uuid,
    pub tickets: HashMap<Uuid, Arc<OriginalDownloadTicket>>,
    pub change_signal: Arc<(Mutex<u64>, Condvar)>,
}

impl DownloadBatchRequest {
    pub fn cancel(&self) {
        for ticket in self.tickets.values() {
            ticket.cancel();
        }
    }

    pub fn any_cancelled(&self) -> bool {
        self.tickets.values().any(|t| t.is_cancelled())
    }
}

struct BatchItemState {
    file: OriginalDownloadFile,
    delivery: Option<OutboundItemOutcome>,
    status: OriginalDownloadItemStatus,
    failure_reason: Option<String>,
    started_at_ms: Option<i64>,
    bytes: i64,
    expected: Option<i64>,
    received_byte_progress: bool,
}

impl BatchItemState {
    fn can_retry_download(&self) -> bool {
        self.status == OriginalDownloadItemStatus::Failed
            || self.delivery == Some(OutboundItemOutcome::TimedOut)
    }

    fn has_issue(&self) -> bool {
        self.can_retry_download()
            || matches!(
                self.delivery,
                Some(
                    OutboundItemOutcome::WriteFailed(_)
                        | OutboundItemOutcome::SavedWithDifferentName(_)
                )
            )
    }

    fn to_snapshot(&self) -> OriginalDownloadItemSnapshot {
        OriginalDownloadItemSnapshot {
            id: format_swift_uuid(&self.file.id),
            name: self.file.name.clone(),
            size: self.file.size,
            status: self.status,
            delivery_status: self.delivery.clone(),
            can_retry_download: self.can_retry_download(),
            has_issue: self.has_issue(),
            failure_reason: self.failure_reason.clone(),
            started_at_ms: self.started_at_ms,
            bytes: self.bytes,
            expected: self.expected,
            received_byte_progress: self.received_byte_progress,
        }
    }
}

struct BatchState {
    id: Uuid,
    source: OriginalDownloadSource,
    awaiting_delivery: bool,
    shows_success_summary: bool,
    started_at_ms: i64,
    items: Vec<BatchItemState>,
    tickets: HashMap<Uuid, Arc<OriginalDownloadTicket>>,
    /// Cache eviction lease held strictly while this batch is active; cleared as soon as the
    /// batch settles (including retained failed/issue batches awaiting optional user retry).
    lease: Option<OriginalCacheLease>,
}

impl BatchState {
    fn is_active(&self) -> bool {
        self.awaiting_delivery || self.has_pending_downloads()
    }

    fn release_runtime_resources(&mut self) {
        self.lease = None;
        self.tickets.clear();
    }

    fn has_pending_downloads(&self) -> bool {
        self.items.iter().any(|i| i.status.is_active())
    }

    fn completed_count(&self) -> usize {
        self.items
            .iter()
            .filter(|i| i.status == OriginalDownloadItemStatus::Completed)
            .count()
    }

    fn failed_count(&self) -> usize {
        self.items
            .iter()
            .filter(|i| i.status == OriginalDownloadItemStatus::Failed)
            .count()
    }

    fn terminal_status(&self) -> (OriginalDownloadBackgroundStatusEvent, bool) {
        let failed = self.failed_count();
        let delivery_issues = self
            .items
            .iter()
            .filter(|i| i.status != OriginalDownloadItemStatus::Failed && i.has_issue())
            .count();
        let delivered = self
            .items
            .iter()
            .filter(|i| matches!(i.delivery, Some(OutboundItemOutcome::Delivered)))
            .count();
        let mut issues = Vec::new();
        if failed > 0 {
            issues.push(format!("{failed} 项原文件下载失败"));
        }
        if delivery_issues > 0 {
            issues.push(format!("{delivery_issues} 项原文件交付需处理"));
        }
        let success = issues.is_empty()
            && self.completed_count() == self.items.len()
            && !self.has_cancelled_delivery();
        let message = if !issues.is_empty() {
            issues.join("；")
        } else if !success {
            if self.has_cancelled_delivery() {
                "已取消原文件交付"
            } else {
                "已取消原文件下载"
            }
            .into()
        } else if delivered > 0 {
            format!("已导出 {delivered} 项原文件")
        } else {
            format!("已下载 {} 项原文件", self.items.len())
        };
        (
            OriginalDownloadBackgroundStatusEvent {
                message,
                is_active: false,
            },
            success,
        )
    }

    fn has_cancelled_delivery(&self) -> bool {
        self.items
            .iter()
            .any(|i| i.delivery == Some(OutboundItemOutcome::Cancelled))
    }

    fn to_snapshot(&self) -> OriginalDownloadBatchSnapshot {
        OriginalDownloadBatchSnapshot {
            id: format_swift_uuid(&self.id),
            source: self.source,
            source_label: self.source.label().to_string(),
            started_at_ms: self.started_at_ms,
            is_active: self.is_active(),
            has_pending_downloads: self.has_pending_downloads(),
            awaiting_delivery: self.awaiting_delivery,
            completed_count: self.completed_count(),
            failed_count: self.failed_count(),
            items: self.items.iter().map(BatchItemState::to_snapshot).collect(),
        }
    }
}

struct WorkEntry {
    file: OriginalDownloadFile,
    tickets: HashMap<Uuid, Arc<OriginalDownloadTicket>>,
    transfer_id: Option<Uuid>,
    abort_handle: Option<AbortHandle>,
    cancelling: bool,
    bytes: i64,
    expected: Option<i64>,
}

struct CenterState {
    batches: Vec<BatchState>,
    entries: HashMap<Uuid, WorkEntry>,
    waiting: VecDeque<Uuid>,
    running: usize,
    last_state_emit: Option<Instant>,
    emit_flush_scheduled: bool,
    last_background_emit: Option<Instant>,
}

impl CenterState {
    fn new() -> Self {
        Self {
            batches: Vec::new(),
            entries: HashMap::new(),
            waiting: VecDeque::new(),
            running: 0,
            last_state_emit: None,
            emit_flush_scheduled: false,
            last_background_emit: None,
        }
    }

    fn snapshots(&self) -> Vec<OriginalDownloadBatchSnapshot> {
        self.batches.iter().map(BatchState::to_snapshot).collect()
    }
}

/// Application-wide coordinator deduplicating on-demand cloud original downloads across
/// outbound drags, `Ctrl+C`, `Ctrl+X`, and manual retries with bounded concurrency (`4`)
/// and live UI / Shelf progress notifications.
pub struct OriginalDownloadCenter {
    engine: Arc<LiveCharkleEngine>,
    parallelism: usize,
    inner: Arc<Mutex<CenterState>>,
    callbacks: Arc<DownloadCenterCallbacks>,
}

impl OriginalDownloadCenter {
    pub fn new(engine: Arc<LiveCharkleEngine>, callbacks: DownloadCenterCallbacks) -> Arc<Self> {
        Self::with_parallelism(engine, DEFAULT_ORIGINAL_EXPORT_PARALLELISM, callbacks)
    }

    pub fn with_parallelism(
        engine: Arc<LiveCharkleEngine>,
        parallelism: usize,
        callbacks: DownloadCenterCallbacks,
    ) -> Arc<Self> {
        Arc::new(Self {
            engine,
            parallelism: parallelism.max(1),
            inner: Arc::new(Mutex::new(CenterState::new())),
            callbacks: Arc::new(callbacks),
        })
    }

    pub fn batches_snapshot(&self) -> Vec<OriginalDownloadBatchSnapshot> {
        self.inner
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .snapshots()
    }

    /// Starts (or joins existing in-flight transfers for) a batch of cloud-missing originals.
    pub fn start(
        self: &Arc<Self>,
        files: Vec<OriginalDownloadFile>,
        source: OriginalDownloadSource,
        shows_success_summary: bool,
    ) -> DownloadBatchRequest {
        self.start_batch(files, source, shows_success_summary, false)
    }

    fn start_batch(
        self: &Arc<Self>,
        files: Vec<OriginalDownloadFile>,
        source: OriginalDownloadSource,
        shows_success_summary: bool,
        awaiting_delivery: bool,
    ) -> DownloadBatchRequest {
        let mut seen = HashSet::with_capacity(files.len());
        let unique_files: Vec<OriginalDownloadFile> =
            files.into_iter().filter(|f| seen.insert(f.id)).collect();

        let batch_id = Uuid::new_v4();
        let change_signal = Arc::new((Mutex::new(0u64), Condvar::new()));
        if unique_files.is_empty() {
            return DownloadBatchRequest {
                batch_id,
                tickets: HashMap::new(),
                change_signal,
            };
        }

        let lease = self.engine.lease_originals(seen);
        let center_weak = Arc::downgrade(self);
        let on_cancel: Arc<dyn Fn(Uuid, Uuid) + Send + Sync> = Arc::new(move |bid, fid| {
            if let Some(center) = center_weak.upgrade() {
                center.withdraw_ticket(bid, fid);
            }
        });

        let mut tickets: HashMap<Uuid, Arc<OriginalDownloadTicket>> =
            HashMap::with_capacity(unique_files.len());
        let mut items: Vec<BatchItemState> = Vec::with_capacity(unique_files.len());
        let now_ms = Utc::now().timestamp_millis();

        for file in &unique_files {
            let ticket = Arc::new(OriginalDownloadTicket {
                asset_id: file.id,
                batch_id,
                state: Mutex::new(TicketState {
                    resolve: OutboundResolveState::Pending,
                    wait_aborted: false,
                }),
                cancelled: AtomicBool::new(false),
                condvar: Condvar::new(),
                async_notify: Notify::new(),
                batch_change_signal: Arc::clone(&change_signal),
                on_cancel: Arc::clone(&on_cancel),
            });
            tickets.insert(file.id, ticket);
            items.push(BatchItemState {
                file: file.clone(),
                delivery: None,
                status: OriginalDownloadItemStatus::Waiting,
                failure_reason: None,
                started_at_ms: None,
                bytes: 0,
                expected: None,
                received_byte_progress: false,
            });
        }

        let snapshot_to_emit = {
            let mut state = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            state.batches.push(BatchState {
                id: batch_id,
                source,
                awaiting_delivery,
                shows_success_summary,
                started_at_ms: now_ms,
                items,
                tickets: tickets.clone(),
                lease: Some(lease),
            });

            let batch_idx = state.batches.len() - 1;
            for file in unique_files {
                let Some(ticket) = tickets.get(&file.id).cloned() else {
                    continue;
                };
                if let Some(entry) = state.entries.get_mut(&file.id) {
                    entry.tickets.insert(batch_id, ticket);
                    let replay_running = entry.transfer_id.is_some() && !entry.cancelling;
                    let replay_bytes = entry.bytes;
                    let replay_expected = entry.expected;
                    if replay_running {
                        if let Some(item) = state.batches[batch_idx]
                            .items
                            .iter_mut()
                            .find(|i| i.file.id == file.id)
                        {
                            item.status = OriginalDownloadItemStatus::Downloading;
                            item.started_at_ms.get_or_insert(now_ms);
                            if replay_bytes > 0 {
                                item.bytes = replay_bytes;
                                item.expected = replay_expected;
                                item.received_byte_progress = true;
                            }
                        }
                    }
                } else {
                    let mut entry_tickets = HashMap::new();
                    entry_tickets.insert(batch_id, ticket);
                    state.entries.insert(
                        file.id,
                        WorkEntry {
                            file: file.clone(),
                            tickets: entry_tickets,
                            transfer_id: None,
                            abort_handle: None,
                            cancelling: false,
                            bytes: 0,
                            expected: None,
                        },
                    );
                    state.waiting.push_back(file.id);
                }
            }

            self.drain_locked(&mut state);
            state.last_state_emit = Some(Instant::now());
            state.snapshots()
        };

        (self.callbacks.on_batches)(snapshot_to_emit);

        DownloadBatchRequest {
            batch_id,
            tickets,
            change_signal,
        }
    }

    fn finish_delivery(
        &self,
        batch_id: Uuid,
        outcomes: &HashMap<Uuid, OutboundItemOutcome>,
        report_success: bool,
    ) {
        let (snapshots, status, summary) = {
            let mut state = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            let Some(index) = state
                .batches
                .iter()
                .position(|b| b.id == batch_id && b.awaiting_delivery)
            else {
                return;
            };
            let batch = &mut state.batches[index];
            batch.awaiting_delivery = false;
            for item in &mut batch.items {
                item.delivery = outcomes.get(&item.file.id).cloned();
            }
            if batch.has_pending_downloads() {
                (state.snapshots(), None, None)
            } else {
                batch.release_runtime_resources();
                let (status, success) = batch.terminal_status();
                let summary = (success && report_success && !outcomes.is_empty()).then(|| {
                    OriginalDownloadSummaryEvent {
                        message: status.message.clone(),
                        tone: "info".into(),
                    }
                });
                if success {
                    state.batches.remove(index);
                }
                (state.snapshots(), Some(status), summary)
            }
        };
        (self.callbacks.on_batches)(snapshots);
        if let Some(summary) = summary {
            (self.callbacks.on_summary)(summary);
        }
        if let Some(status) = status.filter(|_| (self.callbacks.is_main_window_hidden)()) {
            (self.callbacks.on_background_status)(status);
        }
    }

    pub fn cancel_batch(&self, batch_id: Uuid) {
        let tickets: Vec<Arc<OriginalDownloadTicket>> = {
            let state = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            state
                .batches
                .iter()
                .find(|b| b.id == batch_id)
                .map(|b| b.tickets.values().cloned().collect())
                .unwrap_or_default()
        };
        for ticket in tickets {
            ticket.cancel();
        }
    }

    pub fn retry_batch(self: &Arc<Self>, batch_id: Uuid) -> Option<DownloadBatchRequest> {
        let retry_spec = {
            let mut state = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            let idx = state.batches.iter().position(|b| b.id == batch_id)?;
            if state.batches[idx].is_active() {
                return None;
            }
            let failed_files: Vec<OriginalDownloadFile> = state.batches[idx]
                .items
                .iter()
                .filter(|i| i.can_retry_download())
                .map(|i| i.file.clone())
                .collect();
            if failed_files.is_empty() {
                return None;
            }
            let source = state.batches[idx].source;
            let batch = &mut state.batches[idx];
            batch.items.retain(|i| !i.can_retry_download());
            for file in &failed_files {
                batch.tickets.remove(&file.id);
            }
            if !batch.items.iter().any(BatchItemState::has_issue) {
                state.batches.remove(idx);
            }
            Some((failed_files, source))
        };

        let (failed_files, source) = retry_spec?;
        Some(self.start(failed_files, source, true))
    }

    pub fn dismiss_batch(&self, batch_id: Uuid) {
        let snapshots = {
            let mut state = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            let before = state.batches.len();
            state
                .batches
                .retain(|b| !(b.id == batch_id && !b.is_active()));
            if state.batches.len() == before {
                return;
            }
            state.last_state_emit = Some(Instant::now());
            state.snapshots()
        };
        (self.callbacks.on_batches)(snapshots);
    }

    fn withdraw_ticket(&self, batch_id: Uuid, file_id: Uuid) {
        let (abort_handle, snapshots, bg_event) = {
            let mut state = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            let mut abort_handle = None;
            if let Some(entry) = state.entries.get_mut(&file_id) {
                if entry.tickets.remove(&batch_id).is_some() {
                    tracing::warn!(
                        target: "OriginalDownload",
                        asset_id = %format_swift_uuid(&file_id),
                        file_name = %entry.file.name,
                        "Cancelled original download consumer"
                    );
                    if entry.tickets.is_empty() {
                        if let Some(handle) = entry.abort_handle.clone() {
                            entry.cancelling = true;
                            abort_handle = Some(handle);
                        } else {
                            state.entries.remove(&file_id);
                        }
                    }
                }
            }

            let mut bg_event = None;
            if let Some(batch) = state.batches.iter_mut().find(|b| b.id == batch_id) {
                if let Some(item) = batch.items.iter_mut().find(|i| i.file.id == file_id) {
                    if item.status.is_active() {
                        item.status = OriginalDownloadItemStatus::Cancelled;
                    }
                }
                if !batch.is_active() {
                    batch.release_runtime_resources();
                    if batch.failed_count() > 0 {
                        bg_event = Some(OriginalDownloadBackgroundStatusEvent {
                            message: format!("{} 项原文件下载失败", batch.failed_count()),
                            is_active: false,
                        });
                    } else if batch.completed_count() < batch.items.len() {
                        bg_event = Some(OriginalDownloadBackgroundStatusEvent {
                            message: "已取消原文件下载".to_string(),
                            is_active: false,
                        });
                    }
                }
            }
            state.last_state_emit = Some(Instant::now());
            (abort_handle, state.snapshots(), bg_event)
        };

        if let Some(handle) = abort_handle {
            handle.abort();
        }
        (self.callbacks.on_batches)(snapshots);
        if let Some(ev) = bg_event {
            if (self.callbacks.is_main_window_hidden)() {
                (self.callbacks.on_background_status)(ev);
            }
        }
    }

    fn drain_locked(self: &Arc<Self>, state: &mut CenterState) {
        while state.running < self.parallelism {
            let Some(file_id) = state.waiting.pop_front() else {
                break;
            };
            let Some(entry) = state.entries.get_mut(&file_id) else {
                continue;
            };
            if entry.transfer_id.is_some() || entry.tickets.is_empty() {
                continue;
            }
            state.running += 1;
            let transfer_id = Uuid::new_v4();
            entry.transfer_id = Some(transfer_id);
            entry.cancelling = false;
            let file = entry.file.clone();
            let batch_ids: Vec<Uuid> = entry.tickets.keys().copied().collect();
            let now_ms = Utc::now().timestamp_millis();

            for bid in batch_ids {
                if let Some(batch) = state.batches.iter_mut().find(|b| b.id == bid) {
                    if let Some(item) = batch.items.iter_mut().find(|i| i.file.id == file_id) {
                        if item.status.is_active() {
                            item.status = OriginalDownloadItemStatus::Downloading;
                            item.started_at_ms.get_or_insert(now_ms);
                        }
                    }
                }
            }

            let center = Arc::clone(self);
            let center_for_progress = Arc::clone(self);
            let engine = Arc::clone(&self.engine);
            let file_for_task = file.clone();

            let handle = tokio::spawn(async move {
                struct WorkerFinishGuard {
                    center: Arc<OriginalDownloadCenter>,
                    file_id: Uuid,
                    transfer_id: Uuid,
                    completed: bool,
                }
                impl Drop for WorkerFinishGuard {
                    fn drop(&mut self) {
                        if !self.completed {
                            self.center.finish_work(
                                self.file_id,
                                self.transfer_id,
                                Err("已取消".to_string()),
                                0,
                                true,
                            );
                        }
                    }
                }

                let mut guard = WorkerFinishGuard {
                    center: Arc::clone(&center),
                    file_id,
                    transfer_id,
                    completed: false,
                };

                let started = Instant::now();
                tracing::info!(
                    target: "OriginalDownload",
                    asset_id = %format_swift_uuid(&file_id),
                    file_name = %file_for_task.name,
                    "Starting batch original download"
                );
                let reporter: charkle_core::sync::OriginalProgressReporter =
                    Arc::new(move |received, expected| {
                        center_for_progress.report_progress(
                            file_id,
                            transfer_id,
                            received,
                            expected,
                        );
                    });
                match engine
                    .original_path_or_download_with_progress(file_id, Some(reporter))
                    .await
                {
                    Ok(path) => {
                        let bytes = std::fs::metadata(&path)
                            .map(|m| m.len() as i64)
                            .unwrap_or(file_for_task.size);
                        tracing::info!(
                            target: "OriginalDownload",
                            asset_id = %format_swift_uuid(&file_id),
                            file_name = %file_for_task.name,
                            bytes,
                            elapsed_ms = started.elapsed().as_millis() as u64,
                            "Finished batch original download"
                        );
                        guard.completed = true;
                        center.finish_work(file_id, transfer_id, Ok(path), bytes, false);
                    }
                    Err(err) => {
                        let reason = err.to_string();
                        tracing::error!(
                            target: "OriginalDownload",
                            asset_id = %format_swift_uuid(&file_id),
                            file_name = %file_for_task.name,
                            error = %reason,
                            "Failed batch original download"
                        );
                        guard.completed = true;
                        center.finish_work(file_id, transfer_id, Err(reason), 0, false);
                    }
                }
            });

            if let Some(entry) = state.entries.get_mut(&file_id) {
                entry.abort_handle = Some(handle.abort_handle());
            }
        }
    }

    fn report_progress(
        self: &Arc<Self>,
        file_id: Uuid,
        transfer_id: Uuid,
        bytes: i64,
        expected: Option<i64>,
    ) {
        let now_ms = Utc::now().timestamp_millis();
        let (emit_now, schedule_flush, bg_event) = {
            let mut state = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            let (latest_bytes, latest_expected, batch_ids) = {
                let Some(entry) = state.entries.get_mut(&file_id) else {
                    return;
                };
                if entry.transfer_id != Some(transfer_id) || entry.cancelling {
                    return;
                }
                if bytes <= entry.bytes && expected == entry.expected {
                    return;
                }
                entry.bytes = bytes.max(entry.bytes);
                if expected.is_some() {
                    entry.expected = expected;
                }
                (
                    entry.bytes,
                    entry.expected,
                    entry.tickets.keys().copied().collect::<Vec<Uuid>>(),
                )
            };

            let mut active_summary: Option<(usize, usize)> = None;
            for bid in batch_ids {
                if let Some(batch) = state.batches.iter_mut().find(|b| b.id == bid) {
                    if let Some(item) = batch.items.iter_mut().find(|i| i.file.id == file_id) {
                        if item.status.is_active() {
                            item.status = OriginalDownloadItemStatus::Downloading;
                            item.started_at_ms.get_or_insert(now_ms);
                            item.bytes = latest_bytes;
                            item.expected = latest_expected;
                            item.received_byte_progress = true;
                        }
                    }
                    if batch.is_active() {
                        active_summary = Some((batch.completed_count(), batch.items.len()));
                    }
                }
            }

            let now = Instant::now();
            let due = state
                .last_state_emit
                .map(|prev| now.saturating_duration_since(prev) >= STATE_EMIT_THROTTLE)
                .unwrap_or(true);
            let emit_now = if due {
                state.last_state_emit = Some(now);
                state.emit_flush_scheduled = false;
                Some(state.snapshots())
            } else {
                None
            };
            let schedule_flush = if emit_now.is_none() && !state.emit_flush_scheduled {
                state.emit_flush_scheduled = true;
                true
            } else {
                false
            };

            let bg_due = state
                .last_background_emit
                .map(|prev| now.saturating_duration_since(prev) >= BACKGROUND_STATUS_THROTTLE)
                .unwrap_or(true);
            let bg_event = if bg_due {
                active_summary.map(|(done, total)| {
                    state.last_background_emit = Some(now);
                    OriginalDownloadBackgroundStatusEvent {
                        message: format!("正在准备原文件 {done}/{total}…"),
                        is_active: true,
                    }
                })
            } else {
                None
            };
            (emit_now, schedule_flush, bg_event)
        };

        if let Some(snapshots) = emit_now {
            (self.callbacks.on_batches)(snapshots);
        } else if schedule_flush {
            let center = Arc::clone(self);
            tokio::spawn(async move {
                tokio::time::sleep(STATE_EMIT_THROTTLE).await;
                let snapshots = {
                    let mut state = center.inner.lock().unwrap_or_else(|e| e.into_inner());
                    if !state.emit_flush_scheduled {
                        return;
                    }
                    state.emit_flush_scheduled = false;
                    state.last_state_emit = Some(Instant::now());
                    state.snapshots()
                };
                (center.callbacks.on_batches)(snapshots);
            });
        }

        if let Some(ev) = bg_event {
            if (self.callbacks.is_main_window_hidden)() {
                (self.callbacks.on_background_status)(ev);
            }
        }
    }

    fn finish_work(
        self: &Arc<Self>,
        file_id: Uuid,
        transfer_id: Uuid,
        outcome: Result<PathBuf, String>,
        completed_bytes: i64,
        was_cancelled: bool,
    ) {
        let mut to_resolve: Vec<(Arc<OriginalDownloadTicket>, OutboundResolveState)> = Vec::new();
        let mut summaries: Vec<OriginalDownloadSummaryEvent> = Vec::new();
        let mut bg_events: Vec<OriginalDownloadBackgroundStatusEvent> = Vec::new();

        let snapshots = {
            let mut state = self.inner.lock().unwrap_or_else(|e| e.into_inner());
            state.running = state.running.saturating_sub(1);

            if let Some(entry) = state.entries.remove(&file_id) {
                if entry.transfer_id == Some(transfer_id) {
                    let remaining: HashMap<Uuid, Arc<OriginalDownloadTicket>> = entry
                        .tickets
                        .into_iter()
                        .filter(|(_, t)| !t.is_cancelled())
                        .collect();
                    if was_cancelled && !remaining.is_empty() {
                        // A new consumer arrived while the previous cancellation was winding down;
                        // re-queue cleanly without leaking the old cancellation error.
                        state.entries.insert(
                            file_id,
                            WorkEntry {
                                file: entry.file,
                                tickets: remaining,
                                transfer_id: None,
                                abort_handle: None,
                                cancelling: false,
                                bytes: 0,
                                expected: None,
                            },
                        );
                        state.waiting.push_back(file_id);
                    } else {
                        for (batch_id, ticket) in remaining {
                            let resolved_state = match &outcome {
                                Ok(path) => OutboundResolveState::Ready(path.clone()),
                                Err(reason) if was_cancelled => {
                                    let _ = reason;
                                    OutboundResolveState::Cancelled
                                }
                                Err(reason) => OutboundResolveState::Failed(reason.clone()),
                            };
                            to_resolve.push((ticket, resolved_state));

                            if let Some(batch_idx) =
                                state.batches.iter().position(|b| b.id == batch_id)
                            {
                                if let Some(item) = state.batches[batch_idx]
                                    .items
                                    .iter_mut()
                                    .find(|i| i.file.id == file_id)
                                {
                                    if item.status.is_active() {
                                        match &outcome {
                                            Ok(_) => {
                                                item.status = OriginalDownloadItemStatus::Completed;
                                                item.bytes = completed_bytes;
                                                if completed_bytes > 0 {
                                                    item.expected = Some(completed_bytes);
                                                }
                                            }
                                            Err(_) if was_cancelled => {
                                                item.status = OriginalDownloadItemStatus::Cancelled;
                                            }
                                            Err(reason) => {
                                                item.status = OriginalDownloadItemStatus::Failed;
                                                item.failure_reason = Some(reason.clone());
                                            }
                                        }
                                    }
                                }

                                let batch = &state.batches[batch_idx];
                                if batch.awaiting_delivery && !batch.has_pending_downloads() {
                                    bg_events.push(OriginalDownloadBackgroundStatusEvent {
                                        message: "正在交付原文件…".into(),
                                        is_active: true,
                                    });
                                } else if batch.has_pending_downloads() {
                                    let now = Instant::now();
                                    let bg_due = state
                                        .last_background_emit
                                        .map(|prev| {
                                            now.saturating_duration_since(prev)
                                                >= BACKGROUND_STATUS_THROTTLE
                                        })
                                        .unwrap_or(true);
                                    if bg_due {
                                        let done = batch.completed_count();
                                        let total = batch.items.len();
                                        state.last_background_emit = Some(now);
                                        bg_events.push(OriginalDownloadBackgroundStatusEvent {
                                            message: format!("正在准备原文件 {done}/{total}…"),
                                            is_active: true,
                                        });
                                    }
                                } else {
                                    let (status, success) = {
                                        let batch = &mut state.batches[batch_idx];
                                        batch.release_runtime_resources();
                                        let (status, success) = batch.terminal_status();
                                        if success && batch.shows_success_summary {
                                            summaries.push(OriginalDownloadSummaryEvent {
                                                message: status.message.clone(),
                                                tone: "info".into(),
                                            });
                                        }
                                        (status, success)
                                    };
                                    if success {
                                        state.batches.remove(batch_idx);
                                    }
                                    bg_events.push(status);
                                }
                            }
                        }
                    }
                }
            }

            self.drain_locked(&mut state);
            state.last_state_emit = Some(Instant::now());
            state.emit_flush_scheduled = false;
            state.snapshots()
        };

        // Publish the download snapshot before waking a waiting stream. It can immediately
        // finish delivery on another thread and publish a newer terminal snapshot.
        (self.callbacks.on_batches)(snapshots);
        for summary in summaries {
            (self.callbacks.on_summary)(summary);
        }
        if !bg_events.is_empty() && (self.callbacks.is_main_window_hidden)() {
            for ev in bg_events {
                (self.callbacks.on_background_status)(ev);
            }
        }
        for (ticket, next_state) in to_resolve {
            ticket.resolve(next_state);
        }
    }
}

#[derive(Default)]
struct DragFeedbackState {
    requested: HashSet<Uuid>,
    outcomes: HashMap<Uuid, OutboundItemOutcome>,
    pending_deliveries: usize,
    drag_ended: bool,
    dropped_in_app: bool,
    accepted_by_target: bool,
    request_window_closed: bool,
    finished: bool,
}

fn outcome_priority(outcome: &OutboundItemOutcome) -> u8 {
    match outcome {
        OutboundItemOutcome::Cancelled => 0,
        OutboundItemOutcome::TimedOut => 1,
        OutboundItemOutcome::Failed => 2,
        OutboundItemOutcome::WriteFailed(_) => 3,
        OutboundItemOutcome::Delivered => 4,
        OutboundItemOutcome::SavedWithDifferentName(_) => 5,
    }
}

/// One request window per drop, including asynchronous streams retained by the recipient.
pub struct OutboundDragBridge {
    request: DownloadBatchRequest,
    feedback: Mutex<DragFeedbackState>,
    center: Arc<OriginalDownloadCenter>,
    delivery_timeout: Duration,
    delivery_deadline: Mutex<Option<Instant>>,
}

impl OutboundDragBridge {
    pub fn new(center: Arc<OriginalDownloadCenter>, files: Vec<OriginalDownloadFile>) -> Arc<Self> {
        Self::new_with_timeout(
            center,
            files,
            charkle_platform_win::drag_out::DEFAULT_HDROP_DROP_TIMEOUT,
        )
    }

    pub fn new_with_timeout(
        center: Arc<OriginalDownloadCenter>,
        files: Vec<OriginalDownloadFile>,
        delivery_timeout: Duration,
    ) -> Arc<Self> {
        Arc::new(Self {
            request: center.start_batch(files, OriginalDownloadSource::Drag, false, true),
            feedback: Mutex::default(),
            center,
            delivery_timeout,
            delivery_deadline: Mutex::new(None),
        })
    }

    fn abort_pending_waits(&self) {
        for ticket in self.request.tickets.values() {
            ticket.abort_wait();
        }
    }

    pub fn drag_ended(self: &Arc<Self>, dropped_in_app: bool, accepted_by_target: bool) {
        {
            let mut st = self.feedback.lock().unwrap_or_else(|e| e.into_inner());
            if st.drag_ended {
                return;
            }
            st.drag_ended = true;
            st.dropped_in_app = dropped_in_app;
            st.accepted_by_target = accepted_by_target;
        }
        if dropped_in_app {
            self.abort_pending_waits();
        } else {
            let deadline = Instant::now() + self.delivery_timeout;
            *self
                .delivery_deadline
                .lock()
                .unwrap_or_else(|e| e.into_inner()) = Some(deadline);
        }
        if self.finish_if_ready(false, false) {
            return;
        }
        let bridge = Arc::clone(self);
        let timeout = self.delivery_timeout;
        tokio::spawn(async move {
            let deadline = tokio::time::Instant::now() + timeout;
            if !accepted_by_target {
                tokio::time::sleep(DRAG_FEEDBACK_SETTLE_DELAY.min(timeout)).await;
                if bridge.finish_if_ready(true, false) {
                    return;
                }
            }
            tokio::time::sleep_until(deadline).await;
            bridge.abort_pending_waits();
            bridge.finish_if_ready(false, true);
        });
    }

    fn finish_if_ready(&self, close_if_idle: bool, force_close_window: bool) -> bool {
        let (outcomes, internal) = {
            let mut st = self.feedback.lock().unwrap_or_else(|e| e.into_inner());
            if st.finished {
                return true;
            }
            if !st.drag_ended {
                return false;
            }
            if force_close_window
                || (close_if_idle && !st.accepted_by_target && st.requested.is_empty())
            {
                st.request_window_closed = true;
            }
            if st.pending_deliveries > 0
                || !(st.dropped_in_app
                    || st.request_window_closed
                    || st.outcomes.len() == self.request.tickets.len())
            {
                return false;
            }
            st.finished = true;
            (std::mem::take(&mut st.outcomes), st.dropped_in_app)
        };
        let mut report = DragIncompleteReport::default();
        if !internal {
            for (&id, ticket) in &self.request.tickets {
                match outcomes.get(&id) {
                    Some(OutboundItemOutcome::Failed) => report.failed += 1,
                    Some(OutboundItemOutcome::WriteFailed(_)) => report.write_failed += 1,
                    Some(OutboundItemOutcome::TimedOut) => report.timed_out += 1,
                    Some(OutboundItemOutcome::SavedWithDifferentName(name)) => {
                        report.renamed.push(name.clone())
                    }
                    Some(OutboundItemOutcome::Cancelled | OutboundItemOutcome::Delivered) => {}
                    None => match ticket.poll_state() {
                        OutboundResolveState::Pending => report.downloading += 1,
                        OutboundResolveState::Ready(_) => report.downloaded += 1,
                        OutboundResolveState::Failed(_) => report.failed += 1,
                        OutboundResolveState::Cancelled => {}
                    },
                }
            }
        }
        self.center.finish_delivery(
            self.request.batch_id,
            &outcomes,
            !internal && report.is_empty(),
        );
        if let Some(toast) = report.to_toast() {
            (self.center.callbacks.on_summary)(toast);
        }
        true
    }

    fn complete(&self, id: Uuid, outcome: OutboundItemOutcome, was_pending: bool) {
        {
            let mut st = self.feedback.lock().unwrap_or_else(|e| e.into_inner());
            if st.finished || !self.request.tickets.contains_key(&id) {
                return;
            }
            if was_pending {
                st.pending_deliveries = st.pending_deliveries.saturating_sub(1);
            }
            st.requested.insert(id);
            if st
                .outcomes
                .get(&id)
                .is_none_or(|current| outcome_priority(current) < outcome_priority(&outcome))
            {
                st.outcomes.insert(id, outcome);
            }
        }
        self.finish_if_ready(false, false);
    }
}

impl OutboundCloudResolver for OutboundDragBridge {
    fn poll_item(&self, asset_id: Uuid) -> OutboundResolveState {
        self.request
            .tickets
            .get(&asset_id)
            .map(|t| t.poll_state())
            .unwrap_or(OutboundResolveState::Failed("原文件不可用".to_string()))
    }

    fn wait_item_blocking(&self, asset_id: Uuid) -> OutboundResolveState {
        let Some(ticket) = self.request.tickets.get(&asset_id) else {
            return OutboundResolveState::Failed("原文件不可用".to_string());
        };
        let deadline = self
            .delivery_deadline
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .unwrap_or_else(|| Instant::now() + self.delivery_timeout);
        let state = ticket.wait_blocking_until(deadline);
        if matches!(state, OutboundResolveState::Pending)
            && self
                .feedback
                .lock()
                .unwrap_or_else(|e| e.into_inner())
                .dropped_in_app
        {
            return OutboundResolveState::Cancelled;
        }
        state
    }

    fn all_settled(&self) -> bool {
        self.request
            .tickets
            .values()
            .all(|t| !matches!(t.poll_state(), OutboundResolveState::Pending))
    }

    fn wait_any_change(&self, timeout: Duration) {
        let (lock, cvar) = &*self.request.change_signal;
        let guard = lock.lock().unwrap_or_else(|e| e.into_inner());
        let _ = cvar.wait_timeout(guard, timeout);
    }

    fn mark_requested(&self, asset_id: Uuid) {
        let mut st = self.feedback.lock().unwrap_or_else(|e| e.into_inner());
        if !st.finished {
            st.requested.insert(asset_id);
        }
    }

    fn begin_delivery(&self, id: Uuid) {
        let mut st = self.feedback.lock().unwrap_or_else(|e| e.into_inner());
        if !st.finished && self.request.tickets.contains_key(&id) {
            st.requested.insert(id);
            st.pending_deliveries += 1;
        }
    }

    fn end_delivery(&self, id: Uuid, outcome: OutboundItemOutcome) {
        self.complete(id, outcome, true);
    }

    fn record_outcome(&self, id: Uuid, outcome: OutboundItemOutcome) {
        self.complete(id, outcome, false);
    }
}

struct ActiveClipboardPrep {
    generation: u64,
    cancel: OriginalExportCancelToken,
    batch_id: Mutex<Option<Uuid>>,
}

struct HeldClipboardLease {
    _lease: OriginalCacheLease,
    sequence_number: u32,
}

/// Coordinates concurrent `Ctrl+C` / `Ctrl+X` clipboard preparations:
/// - New request immediately cancels any older in-flight preparation
/// - Fast path single-transaction `touch_cached_originals` for local hits
/// - Bounded 4-way download via `OriginalDownloadCenter` for cloud-missing items
/// - Verifies generation AND `GetClipboardSequenceNumber()` before committing to clipboard
/// - Holds `OriginalCacheLease` for as long as Charkle owns the clipboard sequence number
/// - Leaves existing OS clipboard untouched if every selected item fails.
pub struct ClipboardCoordinator {
    generation: AtomicU64,
    active_prep: Mutex<Option<Arc<ActiveClipboardPrep>>>,
    held_lease: Mutex<Option<HeldClipboardLease>>,
}

impl Default for ClipboardCoordinator {
    fn default() -> Self {
        Self::new()
    }
}

impl ClipboardCoordinator {
    pub fn new() -> Self {
        Self {
            generation: AtomicU64::new(0),
            active_prep: Mutex::new(None),
            held_lease: Mutex::new(None),
        }
    }

    /// Releases the held clipboard cache lease as soon as the system clipboard changes externally.
    pub fn on_clipboard_sequence_changed(&self, current_sequence: u32) {
        let mut guard = self.held_lease.lock().unwrap_or_else(|e| e.into_inner());
        if let Some(ref held) = *guard {
            if held.sequence_number != current_sequence {
                *guard = None;
            }
        }
    }

    /// Returns `true` if a clipboard eviction-protection lease is currently held.
    pub fn has_active_lease(&self) -> bool {
        self.held_lease
            .lock()
            .unwrap_or_else(|e| e.into_inner())
            .is_some()
    }

    pub async fn copy_assets(
        &self,
        engine: &Arc<LiveCharkleEngine>,
        downloads: &Arc<OriginalDownloadCenter>,
        asset_ids: Vec<Uuid>,
        exact_version: bool,
        source: OriginalDownloadSource,
    ) -> Result<ClipboardCopyResult, String> {
        self.copy_assets_with_hooks(
            engine,
            downloads,
            asset_ids,
            exact_version,
            source,
            clipboard_sequence_number,
            |paths, expected_seq, single_image| {
                copy_files_to_clipboard_checked(paths, expected_seq, single_image)
            },
        )
        .await
    }

    #[allow(clippy::too_many_arguments)]
    pub async fn copy_assets_with_hooks<S, W>(
        &self,
        engine: &Arc<LiveCharkleEngine>,
        downloads: &Arc<OriginalDownloadCenter>,
        asset_ids: Vec<Uuid>,
        exact_version: bool,
        source: OriginalDownloadSource,
        read_sequence: S,
        write_clipboard: W,
    ) -> Result<ClipboardCopyResult, String>
    where
        S: Fn() -> u32 + Send + Sync + 'static,
        W: Fn(
                &[PathBuf],
                Option<u32>,
                Option<&SingleClipboardImage>,
            ) -> Result<ClipboardWriteOutcome, String>
            + Send
            + Sync
            + 'static,
    {
        if asset_ids.is_empty() {
            return Ok(ClipboardCopyResult {
                copied: 0,
                failed: 0,
                cancelled: false,
            });
        }

        let my_gen = self.generation.fetch_add(1, Ordering::SeqCst) + 1;
        let prep = Arc::new(ActiveClipboardPrep {
            generation: my_gen,
            cancel: OriginalExportCancelToken::new(),
            batch_id: Mutex::new(None),
        });

        let previous_prep = {
            let mut active = self.active_prep.lock().unwrap_or_else(|e| e.into_inner());
            active.replace(Arc::clone(&prep))
        };
        if let Some(prev) = previous_prep {
            prev.cancel.cancel();
            if let Some(prev_batch) = *prev.batch_id.lock().unwrap_or_else(|e| e.into_inner()) {
                downloads.cancel_batch(prev_batch);
            }
        }

        let initial_seq = read_sequence();

        let resolved_ids = engine
            .deduplicated_export_asset_ids(&asset_ids, exact_version)
            .map_err(|e| e.to_string())?;
        if resolved_ids.is_empty() {
            return Ok(ClipboardCopyResult {
                copied: 0,
                failed: 0,
                cancelled: false,
            });
        }

        // Acquire cache lease BEFORE checking cached paths so nothing in this batch can be evicted.
        let lease = engine.lease_originals(resolved_ids.iter().copied());

        let mut cached_map: HashMap<Uuid, PathBuf> = HashMap::with_capacity(resolved_ids.len());
        let mut cached_ids: Vec<Uuid> = Vec::with_capacity(resolved_ids.len());
        let mut missing_files: Vec<OriginalDownloadFile> = Vec::new();
        let mut non_downloadable_missing = 0usize;

        for &id in &resolved_ids {
            if prep.cancel.is_cancelled() || self.generation.load(Ordering::SeqCst) != my_gen {
                return Ok(ClipboardCopyResult {
                    copied: 0,
                    failed: 0,
                    cancelled: true,
                });
            }
            let asset = engine.fetch_asset(id).map_err(|e| e.to_string())?;
            if let Some(ref rec) = asset {
                if let Some(local_path) = engine.cached_original_path(rec) {
                    cached_map.insert(id, local_path);
                    cached_ids.push(id);
                } else if engine.has_remote_original_binding(rec) {
                    missing_files.push(OriginalDownloadFile::from_asset(id, Some(rec)));
                } else {
                    non_downloadable_missing += 1;
                }
            } else {
                non_downloadable_missing += 1;
            }
        }

        // Single-transaction batch touch for all locally cached hits.
        if !cached_ids.is_empty() {
            if let Err(err) = engine.touch_cached_originals(&cached_ids) {
                tracing::warn!(
                    target: "OriginalDownload",
                    error = %err,
                    "Failed to batch-touch cached originals for clipboard"
                );
            }
        }

        let mut downloaded_map: HashMap<Uuid, PathBuf> = HashMap::new();
        if !missing_files.is_empty() {
            if prep.cancel.is_cancelled() || self.generation.load(Ordering::SeqCst) != my_gen {
                return Ok(ClipboardCopyResult {
                    copied: 0,
                    failed: 0,
                    cancelled: true,
                });
            }
            let request = downloads.start(missing_files, source, false);
            *prep.batch_id.lock().unwrap_or_else(|e| e.into_inner()) = Some(request.batch_id);

            // Re-check cancellation right after storing batch_id so a racing newer request cancels it.
            if prep.cancel.is_cancelled() || self.generation.load(Ordering::SeqCst) != my_gen {
                request.cancel();
                return Ok(ClipboardCopyResult {
                    copied: 0,
                    failed: 0,
                    cancelled: true,
                });
            }

            let mut cancel_rx = prep.cancel.subscribe();
            for (&id, ticket) in &request.tickets {
                let state = tokio::select! {
                    biased;
                    _ = cancel_rx.changed() => {
                        request.cancel();
                        return Ok(ClipboardCopyResult {
                            copied: 0,
                            failed: 0,
                            cancelled: true,
                        });
                    }
                    st = ticket.wait_async() => st,
                };
                if let OutboundResolveState::Ready(path) = state {
                    downloaded_map.insert(id, path);
                }
            }

            if prep.cancel.is_cancelled()
                || request.any_cancelled()
                || self.generation.load(Ordering::SeqCst) != my_gen
            {
                return Ok(ClipboardCopyResult {
                    copied: 0,
                    failed: 0,
                    cancelled: true,
                });
            }
        }

        let mut final_paths: Vec<PathBuf> = Vec::with_capacity(resolved_ids.len());
        for &id in &resolved_ids {
            if let Some(p) = cached_map.get(&id).or_else(|| downloaded_map.get(&id)) {
                if p.is_file() {
                    final_paths.push(p.clone());
                }
            }
        }

        let copied_target = final_paths.len();
        let failed = resolved_ids
            .len()
            .saturating_sub(copied_target)
            .max(non_downloadable_missing.min(resolved_ids.len().saturating_sub(copied_target)));

        if final_paths.is_empty() {
            // Preserve existing system clipboard untouched when every item fails!
            return Ok(ClipboardCopyResult {
                copied: 0,
                failed,
                cancelled: false,
            });
        }

        let single_image = if final_paths.len() == 1 {
            let single_path = final_paths[0].clone();
            tokio::task::spawn_blocking(move || prepare_single_clipboard_image(&single_path))
                .await
                .ok()
                .flatten()
        } else {
            None
        };

        if prep.cancel.is_cancelled()
            || self.generation.load(Ordering::SeqCst) != my_gen
            || read_sequence() != initial_seq
        {
            return Ok(ClipboardCopyResult {
                copied: 0,
                failed: 0,
                cancelled: true,
            });
        }

        let write_paths = final_paths.clone();
        let write_outcome = tokio::task::spawn_blocking(move || {
            write_clipboard(&write_paths, Some(initial_seq), single_image.as_ref())
        })
        .await
        .map_err(|e| format!("Clipboard worker failed: {e}"))??;

        match write_outcome {
            ClipboardWriteOutcome::SupersededByExternal => Ok(ClipboardCopyResult {
                copied: 0,
                failed: 0,
                cancelled: true,
            }),
            ClipboardWriteOutcome::Written {
                count,
                sequence_number,
            } => {
                // Hold the lease until another clipboard update changes sequence_number.
                if self.generation.load(Ordering::SeqCst) == my_gen {
                    let mut guard = self.held_lease.lock().unwrap_or_else(|e| e.into_inner());
                    *guard = Some(HeldClipboardLease {
                        _lease: lease,
                        sequence_number,
                    });
                }

                // Clear active_prep if we are still the latest generation.
                let mut active = self.active_prep.lock().unwrap_or_else(|e| e.into_inner());
                if active.as_ref().is_some_and(|p| p.generation == my_gen) {
                    *active = None;
                }

                Ok(ClipboardCopyResult {
                    copied: count,
                    failed,
                    cancelled: false,
                })
            }
        }
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use async_trait::async_trait;
    use charkle_core::db::LibraryDatabase;
    use charkle_core::error::CoreResult;
    use charkle_core::media::MediaPipeline;
    use charkle_core::models::media::CaptureInput;
    use charkle_core::models::sync::{
        DriveAccountInfo, DriveChangePage, DriveSyncConfig, DriveTransportMode, RemoteDriveFile,
    };
    use charkle_core::sync::{DriveTransport, InMemoryDriveTransport};
    use charkle_core::traits::{BasicVolumeMountInspector, InMemorySecretVault, NoopOcrProvider};
    use std::path::Path;
    use std::sync::atomic::{AtomicU32, AtomicUsize};
    use tempfile::tempdir;

    fn tiny_png(_byte_seed: u8) -> Vec<u8> {
        // Minimal valid 1x1 PNG bytes (67 bytes)
        vec![
            0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x48,
            0x44, 0x52, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x01, 0x08, 0x06, 0x00, 0x00,
            0x00, 0x1F, 0x15, 0xC4, 0x89, 0x00, 0x00, 0x00, 0x0D, 0x49, 0x44, 0x41, 0x54, 0x78,
            0x9C, 0x63, 0xF8, 0xCF, 0xC0, 0xF0, 0x1F, 0x00, 0x05, 0x00, 0x01, 0xFF, 0x89, 0x99,
            0x3D, 0x1D, 0x00, 0x00, 0x00, 0x00, 0x49, 0x45, 0x4E, 0x44, 0xAE, 0x42, 0x60, 0x82,
        ]
    }

    struct DelayedDriveTransport {
        inner: Arc<InMemoryDriveTransport>,
        delay_ms: Arc<AtomicU64>,
        fail_all: Arc<AtomicBool>,
        download_started: Arc<Notify>,
    }

    #[async_trait]
    impl DriveTransport for DelayedDriveTransport {
        fn display_name(&self) -> &str {
            "DelayedTestDrive"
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
            self.download_started.notify_waiters();
            let ms = self.delay_ms.load(Ordering::SeqCst);
            if ms > 0 {
                tokio::time::sleep(Duration::from_millis(ms)).await;
            }
            if self.fail_all.load(Ordering::SeqCst) {
                return Err(charkle_core::error::CoreError::Io(std::io::Error::other(
                    "模拟网络超时",
                )));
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

    fn make_engine(dir: &Path, transport: Arc<dyn DriveTransport>) -> Arc<LiveCharkleEngine> {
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
        engine
            .save_sync_config(DriveSyncConfig {
                mode: DriveTransportMode::DirectApiWithGDirect,
                root_folder_name: "Charkle".to_string(),
                ..DriveSyncConfig::default()
            })
            .unwrap();
        Arc::new(engine)
    }

    #[test]
    fn drag_incomplete_report_matches_spec_copy_verbatim() {
        let mut r = DragIncompleteReport::default();
        assert!(r.to_toast().is_none());

        r.failed = 2;
        let t1 = r.to_toast().unwrap();
        assert_eq!(t1.message, "2 项原文件下载失败，未导出");
        assert_eq!(t1.tone, "warning");

        r.timed_out = 1;
        r.renamed.push("海报 2.png".to_string());
        let t2 = r.to_toast().unwrap();
        assert_eq!(
            t2.message,
            "2 项原文件下载失败，未导出；1 项原文件还在下载，下载完成后再拖一次即可；目标位置已有同名文件，已另存为「海报 2.png」"
        );
        assert_eq!(t2.tone, "warning");

        let r_neutral = DragIncompleteReport {
            downloading: 3,
            ..DragIncompleteReport::default()
        };
        let t3 = r_neutral.to_toast().unwrap();
        assert_eq!(t3.message, "3 项原文件正在下载，下载完成后再拖一次即可");
        assert_eq!(t3.tone, "info");

        let r_both = DragIncompleteReport {
            downloading: 2,
            downloaded: 4,
            ..DragIncompleteReport::default()
        };
        let t4 = r_both.to_toast().unwrap();
        assert_eq!(
            t4.message,
            "2 项原文件正在下载，4 项已下载，下载完成后再拖一次即可"
        );
        assert_eq!(t4.tone, "info");

        let r_done = DragIncompleteReport {
            downloaded: 5,
            ..DragIncompleteReport::default()
        };
        let t5 = r_done.to_toast().unwrap();
        assert_eq!(t5.message, "5 项原文件已下载，再拖一次即可");
        assert_eq!(t5.tone, "info");
    }

    #[tokio::test]
    async fn clipboard_coordinator_races_and_lease_lifecycle() {
        let tmp = tempdir().unwrap();
        let cloud = Arc::new(InMemoryDriveTransport::default());
        let dev_a = make_engine(&tmp.path().join("a"), cloud.clone());

        // Seed 2 assets on A and sync to cloud: a1 (will be cloud-only on B) and a2 (stays local on B).
        let a1 = dev_a
            .ingest(
                vec![CaptureInput::ImageData {
                    data: tiny_png(1),
                    suggested_name: "cloud-slow.png".to_string(),
                    source_url: None,
                }],
                None,
                None,
            )
            .await
            .unwrap()[0]
            .id;
        let a2 = dev_a
            .ingest(
                vec![CaptureInput::ImageData {
                    data: tiny_png(2),
                    suggested_name: "local-fast.png".to_string(),
                    source_url: None,
                }],
                None,
                None,
            )
            .await
            .unwrap()[0]
            .id;
        dev_a.sync_now().await.unwrap();

        let delay_ms = Arc::new(AtomicU64::new(300));
        let fail_all = Arc::new(AtomicBool::new(false));
        let download_started = Arc::new(Notify::new());
        let transport_b = Arc::new(DelayedDriveTransport {
            inner: cloud.clone(),
            delay_ms: Arc::clone(&delay_ms),
            fail_all: Arc::clone(&fail_all),
            download_started: Arc::clone(&download_started),
        });
        let dev_b = make_engine(&tmp.path().join("b"), transport_b);
        dev_b.sync_now().await.unwrap();

        // Ensure a1 is cloud-only and a2 is cached locally on B.
        if let Some(p) = dev_b.cached_original_path(&dev_b.fetch_asset(a1).unwrap().unwrap()) {
            let _ = std::fs::remove_file(p);
        }
        let a2_local = dev_b.original_path_or_download(a2).await.unwrap();
        assert!(a2_local.is_file());

        let downloads =
            OriginalDownloadCenter::new(Arc::clone(&dev_b), DownloadCenterCallbacks::default());
        let coordinator = Arc::new(ClipboardCoordinator::new());

        // 1. Double Ctrl+C race: slow first (a1 cloud) followed immediately by fast second (a2 local).
        let seq = Arc::new(AtomicU32::new(10));
        let written_history = Arc::new(Mutex::new(Vec::<Vec<PathBuf>>::new()));

        let start_wait = download_started.notified();
        let coord1 = Arc::clone(&coordinator);
        let eng1 = Arc::clone(&dev_b);
        let dl1 = Arc::clone(&downloads);
        let seq1 = Arc::clone(&seq);
        let hist1 = Arc::clone(&written_history);
        let first_task = tokio::spawn(async move {
            coord1
                .copy_assets_with_hooks(
                    &eng1,
                    &dl1,
                    vec![a1],
                    false,
                    OriginalDownloadSource::Copy,
                    move || seq1.load(Ordering::SeqCst),
                    move |paths, expected, _| {
                        let cur = expected.unwrap_or(0);
                        hist1.lock().unwrap().push(paths.to_vec());
                        Ok(ClipboardWriteOutcome::Written {
                            count: paths.len(),
                            sequence_number: cur + 1,
                        })
                    },
                )
                .await
        });

        start_wait.await;

        let seq2 = Arc::clone(&seq);
        let seq2_w = Arc::clone(&seq);
        let hist2 = Arc::clone(&written_history);
        let second_res = coordinator
            .copy_assets_with_hooks(
                &dev_b,
                &downloads,
                vec![a2],
                false,
                OriginalDownloadSource::Copy,
                move || seq2.load(Ordering::SeqCst),
                move |paths, expected, _| {
                    let cur = seq2_w.load(Ordering::SeqCst);
                    if expected.is_some_and(|e| e != cur) {
                        return Ok(ClipboardWriteOutcome::SupersededByExternal);
                    }
                    let next = seq2_w.fetch_add(1, Ordering::SeqCst) + 1;
                    hist2.lock().unwrap().push(paths.to_vec());
                    Ok(ClipboardWriteOutcome::Written {
                        count: paths.len(),
                        sequence_number: next,
                    })
                },
            )
            .await
            .unwrap();

        let first_res = first_task.await.unwrap().unwrap();
        assert!(first_res.cancelled, "slow first Ctrl+C must be cancelled");
        assert!(!second_res.cancelled);
        assert_eq!(second_res.copied, 1);
        assert_eq!(second_res.failed, 0);
        assert_eq!(
            written_history.lock().unwrap().len(),
            1,
            "only the second fast Ctrl+C may write the clipboard"
        );
        assert!(coordinator.has_active_lease());
        // External sequence change releases the held clipboard lease!
        let current_seq = seq.load(Ordering::SeqCst);
        coordinator.on_clipboard_sequence_changed(current_seq + 1);
        assert!(!coordinator.has_active_lease());

        // 2. External clipboard sequence change during cloud download prevents overwrite!
        if let Some(p) = dev_b.cached_original_path(&dev_b.fetch_asset(a1).unwrap().unwrap()) {
            let _ = std::fs::remove_file(p);
        }
        delay_ms.store(120, Ordering::SeqCst);
        let write_calls = Arc::new(AtomicUsize::new(0));
        let seq_ext = Arc::new(AtomicU32::new(50));
        let seq_ext_bumper = Arc::clone(&seq_ext);
        let start_wait2 = Arc::clone(&download_started).notified_owned();
        tokio::spawn(async move {
            start_wait2.await;
            seq_ext_bumper.fetch_add(1, Ordering::SeqCst);
        });
        let seq_ext_r = Arc::clone(&seq_ext);
        let wc = Arc::clone(&write_calls);
        let ext_res = coordinator
            .copy_assets_with_hooks(
                &dev_b,
                &downloads,
                vec![a1],
                false,
                OriginalDownloadSource::Copy,
                move || seq_ext_r.load(Ordering::SeqCst),
                move |paths, _, _| {
                    wc.fetch_add(1, Ordering::SeqCst);
                    Ok(ClipboardWriteOutcome::Written {
                        count: paths.len(),
                        sequence_number: 99,
                    })
                },
            )
            .await
            .unwrap();
        assert!(
            ext_res.cancelled,
            "external clipboard edit must cancel stale write"
        );
        assert_eq!(write_calls.load(Ordering::SeqCst), 0);

        // A same-named file in the sync directory must not stand in for an unavailable
        // original. Any future fallback here must check the asset content hash first.
        let sync_root = tmp.path().join("sync");
        std::fs::create_dir_all(&sync_root).unwrap();
        let asset = dev_b.fetch_asset(a1).unwrap().unwrap();
        std::fs::write(sync_root.join(&asset.file_name), b"unrelated contents").unwrap();
        let mut config = dev_b.sync_config();
        config.local_library_path = sync_root.to_string_lossy().into_owned();
        dev_b.save_sync_config(config).unwrap();
        // 3. All-fail leaves existing clipboard untouched and returns copied=0, failed=1.
        if let Some(p) = dev_b.cached_original_path(&dev_b.fetch_asset(a1).unwrap().unwrap()) {
            let _ = std::fs::remove_file(p);
        }
        delay_ms.store(10, Ordering::SeqCst);
        fail_all.store(true, Ordering::SeqCst);
        let fail_write_calls = Arc::new(AtomicUsize::new(0));
        let fwc = Arc::clone(&fail_write_calls);
        let fail_res = coordinator
            .copy_assets_with_hooks(
                &dev_b,
                &downloads,
                vec![a1],
                false,
                OriginalDownloadSource::Copy,
                || 100,
                move |paths, _, _| {
                    fwc.fetch_add(1, Ordering::SeqCst);
                    Ok(ClipboardWriteOutcome::Written {
                        count: paths.len(),
                        sequence_number: 101,
                    })
                },
            )
            .await
            .unwrap();
        assert!(!fail_res.cancelled);
        assert_eq!(fail_res.copied, 0);
        assert_eq!(fail_res.failed, 1);
        assert_eq!(
            fail_write_calls.load(Ordering::SeqCst),
            0,
            "all-fail must never touch or clear the existing system clipboard"
        );
    }

    #[tokio::test]
    async fn drag_waits_for_slow_deliveries_and_retries_only_timeouts() {
        let tmp = tempdir().unwrap();
        let engine = make_engine(tmp.path(), Arc::new(InMemoryDriveTransport::default()));
        let assets = engine
            .ingest(
                vec![
                    CaptureInput::TextSnippet {
                        title: "first".into(),
                        text: "first".into(),
                        source_url: None,
                    },
                    CaptureInput::TextSnippet {
                        title: "second".into(),
                        text: "second".into(),
                        source_url: None,
                    },
                ],
                None,
                None,
            )
            .await
            .unwrap();
        let reports = Arc::new(Mutex::new(Vec::new()));
        let captured = reports.clone();
        let center = OriginalDownloadCenter::new(
            engine,
            DownloadCenterCallbacks {
                on_summary: Arc::new(move |event| captured.lock().unwrap().push(event.message)),
                ..Default::default()
            },
        );
        let bridge = OutboundDragBridge::new(
            center.clone(),
            assets
                .iter()
                .map(|a| OriginalDownloadFile::from_asset(a.id, Some(a)))
                .collect(),
        );
        for ticket in bridge.request.tickets.values() {
            assert!(matches!(
                ticket.wait_async().await,
                OutboundResolveState::Ready(_)
            ));
        }
        let active = &center.batches_snapshot()[0];
        assert!(active.awaiting_delivery && active.is_active && !active.has_pending_downloads);
        let first = assets[0].id;
        let second = assets[1].id;
        bridge.drag_ended(false, true);
        bridge.begin_delivery(first);
        bridge.end_delivery(first, OutboundItemOutcome::WriteFailed("磁盘已满".into()));
        assert!(!bridge.finish_if_ready(true, false));
        bridge.begin_delivery(second);
        assert!(!bridge.finish_if_ready(false, true));
        assert!(reports.lock().unwrap().is_empty());
        bridge.end_delivery(second, OutboundItemOutcome::TimedOut);
        bridge.record_outcome(first, OutboundItemOutcome::Delivered);
        assert!(bridge.finish_if_ready(false, true));
        assert_eq!(
            *reports.lock().unwrap(),
            ["1 项原文件无法写入目标位置；1 项原文件还在下载，下载完成后再拖一次即可"]
        );
        let retry = center.retry_batch(bridge.request.batch_id).unwrap();
        assert_eq!(retry.tickets.len(), 1);
        assert!(matches!(
            retry.tickets[&second].wait_async().await,
            OutboundResolveState::Ready(_)
        ));
        let retained = center.batches_snapshot();
        assert_eq!(retained.len(), 1);
        let issue = &retained[0].items[0];
        assert!(issue.has_issue && !issue.can_retry_download);
        assert!(matches!(
            issue.delivery_status,
            Some(OutboundItemOutcome::WriteFailed(_))
        ));
    }

    #[tokio::test]
    async fn download_center_cancel_retry_and_background_status() {
        let tmp = tempdir().unwrap();
        let cloud = Arc::new(InMemoryDriveTransport::default());
        let dev_a = make_engine(&tmp.path().join("a"), cloud.clone());
        let a1 = dev_a
            .ingest(
                vec![CaptureInput::ImageData {
                    data: tiny_png(7),
                    suggested_name: "retry-item.png".to_string(),
                    source_url: None,
                }],
                None,
                None,
            )
            .await
            .unwrap()[0]
            .id;
        dev_a.sync_now().await.unwrap();

        let delay_ms = Arc::new(AtomicU64::new(10));
        let fail_all = Arc::new(AtomicBool::new(true));
        let transport_b = Arc::new(DelayedDriveTransport {
            inner: cloud.clone(),
            delay_ms: Arc::clone(&delay_ms),
            fail_all: Arc::clone(&fail_all),
            download_started: Arc::new(Notify::new()),
        });
        let dev_b = make_engine(&tmp.path().join("b"), transport_b);
        dev_b.sync_now().await.unwrap();
        if let Some(p) = dev_b.cached_original_path(&dev_b.fetch_asset(a1).unwrap().unwrap()) {
            let _ = std::fs::remove_file(p);
        }

        let bg_events = Arc::new(Mutex::new(
            Vec::<OriginalDownloadBackgroundStatusEvent>::new(),
        ));
        let summaries = Arc::new(Mutex::new(Vec::<OriginalDownloadSummaryEvent>::new()));
        let bg_c = Arc::clone(&bg_events);
        let sum_c = Arc::clone(&summaries);

        let center = OriginalDownloadCenter::new(
            Arc::clone(&dev_b),
            DownloadCenterCallbacks {
                on_batches: Arc::new(|_| {}),
                on_summary: Arc::new(move |ev| sum_c.lock().unwrap().push(ev)),
                on_background_status: Arc::new(move |ev| bg_c.lock().unwrap().push(ev)),
                is_main_window_hidden: Arc::new(|| true),
            },
        );

        let req = center.start(
            vec![OriginalDownloadFile {
                id: a1,
                name: "retry-item.png".to_string(),
                size: 67,
            }],
            OriginalDownloadSource::Drag,
            true,
        );
        let st = req.tickets.get(&a1).unwrap().wait_async().await;
        assert!(matches!(st, OutboundResolveState::Failed(_)));

        // Failed batch must be retained so the user can retry or select failed items!
        let batches = center.batches_snapshot();
        assert_eq!(batches.len(), 1);
        assert_eq!(batches[0].failed_count, 1);
        assert!(bg_events
            .lock()
            .unwrap()
            .iter()
            .any(|e| !e.is_active && e.message == "1 项原文件下载失败"));

        // Retry after network recovers -> succeeds, clears batch, and emits "已下载 1 项原文件".
        fail_all.store(false, Ordering::SeqCst);
        let batch_id = Uuid::parse_str(&batches[0].id).unwrap();
        assert!(center.retry_batch(batch_id).is_some());
        for _ in 0..50 {
            if center.batches_snapshot().is_empty() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        assert!(center.batches_snapshot().is_empty());
        assert!(summaries
            .lock()
            .unwrap()
            .iter()
            .any(|s| s.message == "已下载 1 项原文件"));
        assert!(bg_events
            .lock()
            .unwrap()
            .iter()
            .any(|e| !e.is_active && e.message == "已下载 1 项原文件"));
    }

    #[tokio::test]
    async fn drag_wait_blocking_respects_deadline_and_releases_leases_on_failure_or_timeout() {
        let tmp = tempdir().unwrap();
        let cloud = Arc::new(InMemoryDriveTransport::default());
        let dev_a = make_engine(&tmp.path().join("a"), cloud.clone());
        let a1 = dev_a
            .ingest(
                vec![CaptureInput::ImageData {
                    data: tiny_png(9),
                    suggested_name: "slow-drag.png".to_string(),
                    source_url: None,
                }],
                None,
                None,
            )
            .await
            .unwrap()[0]
            .id;
        dev_a.sync_now().await.unwrap();

        // 1. Slow download exceeds drag deadline: `wait_item_blocking` unblocks promptly,
        // delivery finishes with TimedOut, batch closes, and cache lease is released!
        let delay_ms = Arc::new(AtomicU64::new(5_000));
        let fail_all = Arc::new(AtomicBool::new(false));
        let transport_b = Arc::new(DelayedDriveTransport {
            inner: cloud.clone(),
            delay_ms: Arc::clone(&delay_ms),
            fail_all: Arc::clone(&fail_all),
            download_started: Arc::new(Notify::new()),
        });
        let dev_b = make_engine(&tmp.path().join("b"), transport_b);
        dev_b.sync_now().await.unwrap();
        if let Some(p) = dev_b.cached_original_path(&dev_b.fetch_asset(a1).unwrap().unwrap()) {
            let _ = std::fs::remove_file(p);
        }

        let center = OriginalDownloadCenter::new(Arc::clone(&dev_b), Default::default());
        let asset = dev_b.fetch_asset(a1).unwrap().unwrap();
        let bridge = OutboundDragBridge::new_with_timeout(
            Arc::clone(&center),
            vec![OriginalDownloadFile::from_asset(a1, Some(&asset))],
            Duration::from_millis(80),
        );
        assert!(
            dev_b.media().cache_leases().asset_ids().contains(&a1),
            "active drag batch must hold cache lease"
        );

        let bridge_thread = Arc::clone(&bridge);
        let started = Instant::now();
        let waiter = std::thread::spawn(move || {
            bridge_thread.begin_delivery(a1);
            let res = bridge_thread.wait_item_blocking(a1);
            bridge_thread.end_delivery(a1, OutboundItemOutcome::TimedOut);
            res
        });

        bridge.drag_ended(false, true);
        let wait_res = tokio::task::spawn_blocking(move || waiter.join().unwrap())
            .await
            .unwrap();
        assert!(
            matches!(wait_res, OutboundResolveState::Pending),
            "blocking stream wait must wake on drag deadline instead of hanging forever"
        );
        assert!(
            started.elapsed() < Duration::from_secs(2),
            "blocking wait must exit near deadline"
        );

        // Cancel remaining slow background download and verify failed/cancelled batch releases lease!
        center.cancel_batch(bridge.request.batch_id);
        for _ in 0..50 {
            if dev_b.media().cache_leases().asset_ids().is_empty() {
                break;
            }
            tokio::time::sleep(Duration::from_millis(20)).await;
        }
        assert!(
            dev_b.media().cache_leases().asset_ids().is_empty(),
            "settled/cancelled drag batch must release cache leases"
        );
        // Timed-out drag batch stays visible for optional retry without holding any lease;
        // dismiss it cleanly before testing the failed-batch lease lifecycle below.
        let drag_batches = center.batches_snapshot();
        assert_eq!(drag_batches.len(), 1);
        assert!(!drag_batches[0].is_active);
        center.dismiss_batch(bridge.request.batch_id);
        assert!(center.batches_snapshot().is_empty());

        // 2. Failed batch stays visible for retry in UI but releases cache leases immediately;
        // clicking retry acquires a fresh lease and releases it again upon completion.
        delay_ms.store(10, Ordering::SeqCst);
        fail_all.store(true, Ordering::SeqCst);
        let req = center.start(
            vec![OriginalDownloadFile::from_asset(a1, Some(&asset))],
            OriginalDownloadSource::Drag,
            true,
        );
        assert!(matches!(
            req.tickets[&a1].wait_async().await,
            OutboundResolveState::Failed(_)
        ));
        assert_eq!(center.batches_snapshot().len(), 1);
        assert!(
            dev_b.media().cache_leases().asset_ids().is_empty(),
            "failed retained batch must NOT hold cache leases"
        );

        fail_all.store(false, Ordering::SeqCst);
        let retry_req = center.retry_batch(req.batch_id).expect("retry batch");
        assert!(matches!(
            retry_req.tickets[&a1].wait_async().await,
            OutboundResolveState::Ready(_)
        ));
        assert!(
            dev_b.media().cache_leases().asset_ids().is_empty(),
            "completed retry batch must release cache lease"
        );
    }

    #[test]
    fn ticket_abort_wait_under_mutex_never_misses_wakeup() {
        let change_signal = Arc::new((Mutex::new(0u64), Condvar::new()));
        let on_cancel: Arc<dyn Fn(Uuid, Uuid) + Send + Sync> = Arc::new(|_, _| {});

        // 1. abort_wait invoked BEFORE wait_blocking_until returns immediately.
        let pre_aborted = Arc::new(OriginalDownloadTicket {
            asset_id: Uuid::new_v4(),
            batch_id: Uuid::new_v4(),
            state: Mutex::new(TicketState {
                resolve: OutboundResolveState::Pending,
                wait_aborted: false,
            }),
            cancelled: AtomicBool::new(false),
            condvar: Condvar::new(),
            async_notify: Notify::new(),
            batch_change_signal: Arc::clone(&change_signal),
            on_cancel: Arc::clone(&on_cancel),
        });
        pre_aborted.abort_wait();
        let started = Instant::now();
        let res = pre_aborted.wait_blocking_until(Instant::now() + Duration::from_secs(30));
        assert!(matches!(res, OutboundResolveState::Pending));
        assert!(started.elapsed() < Duration::from_secs(1));

        // 2. Stress concurrent abort_wait vs wait_blocking_until across 64 races: no lost wakeup.
        for _ in 0..64 {
            let ticket = Arc::new(OriginalDownloadTicket {
                asset_id: Uuid::new_v4(),
                batch_id: Uuid::new_v4(),
                state: Mutex::new(TicketState {
                    resolve: OutboundResolveState::Pending,
                    wait_aborted: false,
                }),
                cancelled: AtomicBool::new(false),
                condvar: Condvar::new(),
                async_notify: Notify::new(),
                batch_change_signal: Arc::clone(&change_signal),
                on_cancel: Arc::clone(&on_cancel),
            });
            let waiter_ticket = Arc::clone(&ticket);
            let started = Instant::now();
            let handle = std::thread::spawn(move || {
                waiter_ticket.wait_blocking_until(Instant::now() + Duration::from_secs(30))
            });
            ticket.abort_wait();
            let out = handle.join().unwrap();
            assert!(matches!(out, OutboundResolveState::Pending));
            assert!(
                started.elapsed() < Duration::from_secs(2),
                "lost condvar wakeup must never stall until the 30s deadline"
            );
        }
    }
}
