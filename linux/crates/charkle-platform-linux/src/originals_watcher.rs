//! Linux `inotify` originals directory edit watcher with debounced asset refresh.

use std::collections::HashMap;
use std::future::Future;
use std::path::{Path, PathBuf};
use std::pin::Pin;
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::{Duration, Instant};

use notify::{Event, EventKind, RecommendedWatcher, RecursiveMode, Watcher};
use tokio::sync::{mpsc, Semaphore};
use uuid::Uuid;

pub const DEFAULT_DEBOUNCE_WINDOW: Duration = Duration::from_secs(2);
pub const MAX_CONCURRENT_REFRESHES: usize = 2;

pub type AsyncRefreshFn =
    Arc<dyn Fn(Uuid) -> Pin<Box<dyn Future<Output = ()> + Send>> + Send + Sync>;

pub fn map_relative_original_edit_path(relative_path: &str) -> Option<Uuid> {
    let normalized = relative_path.replace('\\', "/");
    let first_component = normalized.split('/').next()?;
    let stem = first_component.split('.').next()?;
    Uuid::parse_str(stem).ok()
}

pub struct OriginalsEditWatcherHandle {
    stopped: Arc<AtomicBool>,
    _watcher: Option<RecommendedWatcher>,
    coordinator_task: Option<tokio::task::JoinHandle<()>>,
}

impl OriginalsEditWatcherHandle {
    pub fn stop(&mut self) {
        self.stopped.store(true, Ordering::SeqCst);
        self._watcher = None;
        if let Some(task) = self.coordinator_task.take() {
            task.abort();
        }
    }
}

impl Drop for OriginalsEditWatcherHandle {
    fn drop(&mut self) {
        self.stop();
    }
}

pub fn start_originals_edit_watcher(
    _data_dir: PathBuf,
    originals_dir: PathBuf,
    debounce: Duration,
    refresh_asset: AsyncRefreshFn,
) -> OriginalsEditWatcherHandle {
    let stopped = Arc::new(AtomicBool::new(false));
    let (tx, mut rx) = mpsc::unbounded_channel::<Uuid>();

    let watch_root = originals_dir.clone();
    let tx_events = tx.clone();
    let watcher_res = notify::recommended_watcher(move |res: Result<Event, notify::Error>| {
        if let Ok(event) = res {
            match event.kind {
                EventKind::Modify(_) | EventKind::Create(_) | EventKind::Remove(_) => {
                    for path in event.paths {
                        if let Ok(rel) = path.strip_prefix(&watch_root) {
                            if let Some(id) = map_relative_original_edit_path(&rel.to_string_lossy())
                            {
                                let _ = tx_events.send(id);
                            }
                        }
                    }
                }
                _ => {}
            }
        }
    });

    let watcher = match watcher_res {
        Ok(mut w) => {
            if originals_dir.is_dir() {
                if let Err(err) = w.watch(&originals_dir, RecursiveMode::Recursive) {
                    tracing::warn!(%err, dir = %originals_dir.display(), "Failed to watch Linux originals dir");
                }
            }
            Some(w)
        }
        Err(err) => {
            tracing::warn!(%err, "Failed to initialize Linux inotify originals watcher");
            None
        }
    };

    let stopped_bg = Arc::clone(&stopped);
    let coordinator_task = tokio::runtime::Handle::try_current().ok().map(|handle| {
        handle.spawn(async move {
            let sem = Arc::new(Semaphore::new(MAX_CONCURRENT_REFRESHES));
            let mut pending: HashMap<Uuid, Instant> = HashMap::new();
            let mut tick = tokio::time::interval(Duration::from_millis(250));

            loop {
                if stopped_bg.load(Ordering::Relaxed) {
                    break;
                }
                tokio::select! {
                    maybe_id = rx.recv() => {
                        match maybe_id {
                            Some(id) => {
                                pending.insert(id, Instant::now() + debounce);
                            }
                            None => break,
                        }
                    }
                    _ = tick.tick() => {
                        let now = Instant::now();
                        let due: Vec<Uuid> = pending
                            .iter()
                            .filter_map(|(id, deadline)| (*deadline <= now).then_some(*id))
                            .collect();
                        for id in due {
                            pending.remove(&id);
                            let sem_clone = Arc::clone(&sem);
                            let refresh = Arc::clone(&refresh_asset);
                            tokio::spawn(async move {
                                let Ok(_permit) = sem_clone.acquire_owned().await else {
                                    return;
                                };
                                refresh(id).await;
                            });
                        }
                    }
                }
            }
        })
    });

    let _ = Path::new("");
    OriginalsEditWatcherHandle {
        stopped,
        _watcher: watcher,
        coordinator_task,
    }
}
