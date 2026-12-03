//! Task-local byte-level progress propagation, Range `200`/`206` accounting,
//! 100ms throttled monotonic sampling, and multi-consumer progress multiplexing
//! for on-demand cloud original downloads.
//!
//! Mirrors macOS `OriginalDownloadProgress.swift` and `DriveSyncEngine.OriginalTransferProgress`.

use std::collections::HashMap;
use std::future::Future;
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use uuid::Uuid;

/// Callback invoked with cumulative `(received_bytes, expected_total_bytes)`.
pub type OriginalProgressReporter = Arc<dyn Fn(i64, Option<i64>) + Send + Sync>;

/// Minimum broadcast cadence for intermediate byte-progress samples.
pub const PROGRESS_THROTTLE_INTERVAL: Duration = Duration::from_millis(100);

tokio::task_local! {
    static ORIGINAL_DOWNLOAD_PROGRESS: OriginalProgressReporter;
}

/// Runs `future` with `reporter` installed as the current task-local original download reporter.
pub async fn with_original_download_progress<F>(
    reporter: OriginalProgressReporter,
    future: F,
) -> F::Output
where
    F: Future,
{
    ORIGINAL_DOWNLOAD_PROGRESS.scope(reporter, future).await
}

/// Clones the currently installed task-local original download reporter, if any.
pub fn current_original_download_reporter() -> Option<OriginalProgressReporter> {
    ORIGINAL_DOWNLOAD_PROGRESS.try_with(Arc::clone).ok()
}

/// Emits a byte-progress sample to the active task-local reporter, if installed.
pub fn report_original_download_progress(received: i64, expected: Option<i64>) {
    let _ = ORIGINAL_DOWNLOAD_PROGRESS.try_with(|reporter| {
        reporter(received, expected);
    });
}

/// Byte-range mapping for resumable / partial HTTP downloads (`206 Partial Content` vs `200 OK`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct ByteRange {
    pub offset: i64,
    pub total: i64,
}

impl ByteRange {
    /// Converts `bytes` read from the HTTP body into cumulative file bytes based on HTTP status:
    /// - `206 Partial Content`: `offset + min(bytes, total - offset)`
    /// - `200 OK`: `min(bytes, total)` (server ignored Range and sent full body)
    /// - any other status: `None`
    pub fn received(&self, bytes: i64, status: u16) -> Option<i64> {
        let clamped_bytes = bytes.max(0);
        let safe_total = self.total.max(0);
        let safe_offset = self.offset.clamp(0, safe_total);
        match status {
            206 => Some(safe_offset.saturating_add(clamped_bytes.min(safe_total - safe_offset))),
            200 => Some(clamped_bytes.min(safe_total)),
            _ => None,
        }
    }

    /// Parses an HTTP `Content-Range` header such as `bytes 1024-4095/8192`.
    pub fn parse_content_range(header: &str) -> Option<Self> {
        let rest = header.trim().strip_prefix("bytes ")?.trim();
        let (range_part, total_part) = rest.split_once('/')?;
        let total = total_part.trim().parse::<i64>().ok()?;
        if total <= 0 {
            return None;
        }
        let (start_part, _end_part) = range_part.trim().split_once('-')?;
        let offset = start_part.trim().parse::<i64>().ok()?;
        if offset < 0 || offset > total {
            return None;
        }
        Some(Self { offset, total })
    }
}

/// Enforces strictly monotonic byte progress with ~100ms intermediate throttling
/// while guaranteeing final completion bytes are flushed immediately.
pub struct MonotonicThrottledProgress {
    reporter: Option<OriginalProgressReporter>,
    throttle: Duration,
    last_emitted_bytes: i64,
    last_emitted_at: Option<Instant>,
    status: u16,
    range: Option<ByteRange>,
    expected_from_header: Option<i64>,
}

impl MonotonicThrottledProgress {
    pub fn new(
        reporter: Option<OriginalProgressReporter>,
        status: u16,
        content_range: Option<ByteRange>,
        content_length: Option<u64>,
    ) -> Self {
        let expected_from_header = content_range.map(|r| r.total).or_else(|| {
            content_length
                .and_then(|v| i64::try_from(v).ok())
                .filter(|&v| v > 0)
        });
        Self {
            reporter,
            throttle: PROGRESS_THROTTLE_INTERVAL,
            last_emitted_bytes: -1,
            last_emitted_at: None,
            status,
            range: content_range,
            expected_from_header,
        }
    }

    /// Creates a sampler using the current task-local reporter (if installed).
    pub fn from_task_local(
        status: u16,
        content_range: Option<ByteRange>,
        content_length: Option<u64>,
    ) -> Self {
        Self::new(
            current_original_download_reporter(),
            status,
            content_range,
            content_length,
        )
    }

    pub fn with_throttle(mut self, throttle: Duration) -> Self {
        self.throttle = throttle;
        self
    }

    fn map_sample(&self, body_bytes: i64) -> Option<(i64, Option<i64>)> {
        if let Some(range) = self.range {
            let received = range.received(body_bytes, self.status)?;
            Some((received, Some(range.total)))
        } else {
            Some((body_bytes.max(0), self.expected_from_header))
        }
    }

    /// Records cumulative body bytes received so far; emits if strictly greater than the last
    /// emitted count AND the throttle window has elapsed (or this is the first positive sample).
    pub fn record_body_bytes(&mut self, body_bytes: i64) {
        let Some(ref reporter) = self.reporter else {
            return;
        };
        let Some((received, expected)) = self.map_sample(body_bytes) else {
            return;
        };
        if received <= self.last_emitted_bytes || received <= 0 {
            return;
        }
        let now = Instant::now();
        let due = match self.last_emitted_at {
            None => true,
            Some(prev) => now.saturating_duration_since(prev) >= self.throttle,
        };
        if due {
            self.last_emitted_bytes = received;
            self.last_emitted_at = Some(now);
            reporter(received, expected);
        }
    }

    /// Unconditionally flushes the final cumulative byte count on stream completion
    /// (still enforcing strict monotonicity).
    pub fn flush_final(&mut self, body_bytes: i64) {
        let Some(ref reporter) = self.reporter else {
            return;
        };
        let Some((received, expected)) = self.map_sample(body_bytes) else {
            return;
        };
        if received > self.last_emitted_bytes {
            self.last_emitted_bytes = received;
            self.last_emitted_at = Some(Instant::now());
            reporter(received, expected);
        }
    }
}

/// Multi-consumer progress hub shared by all callers awaiting the same in-flight original download.
///
/// Serializes updates and subscriber registration under one mutex so late joiners receive the
/// latest sample immediately and subsequent live samples stay strictly monotonic and ordered.
#[derive(Default)]
pub struct TransferProgressHub {
    state: Mutex<HubState>,
}

#[derive(Default)]
struct HubState {
    latest: Option<(i64, Option<i64>)>,
    subscribers: HashMap<Uuid, OriginalProgressReporter>,
}

impl TransferProgressHub {
    pub fn new() -> Self {
        Self::default()
    }

    pub fn subscribe(&self, consumer_id: Uuid, reporter: Option<OriginalProgressReporter>) {
        let Some(reporter) = reporter else {
            return;
        };
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if let Some((received, expected)) = guard.latest {
            reporter(received, expected);
        }
        guard.subscribers.insert(consumer_id, reporter);
    }

    pub fn unsubscribe(&self, consumer_id: Uuid) {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        guard.subscribers.remove(&consumer_id);
    }

    pub fn report(&self, received: i64, expected: Option<i64>) {
        let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        if let Some((prev, _)) = guard.latest {
            if received <= prev {
                return;
            }
        } else if received < 0 {
            return;
        }
        guard.latest = Some((received, expected));
        for reporter in guard.subscribers.values() {
            reporter(received, expected);
        }
    }

    pub fn latest(&self) -> Option<(i64, Option<i64>)> {
        let guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
        guard.latest
    }
}
