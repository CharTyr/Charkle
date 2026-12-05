use crate::{PlatformError, PlatformResult};
use notify::{Config, Event, RecommendedWatcher, RecursiveMode, Watcher};
use std::path::{Path, PathBuf};
use tokio::sync::mpsc;

pub struct OriginalsWatcher {
    _watcher: RecommendedWatcher,
}

impl OriginalsWatcher {
    /// Starts watching a readable originals directory via Linux `inotify`.
    pub fn start(root: &Path) -> PlatformResult<(Self, mpsc::UnboundedReceiver<Vec<PathBuf>>)> {
        let (tx, rx) = mpsc::unbounded_channel();

        let mut watcher = RecommendedWatcher::new(
            move |res: Result<Event, notify::Error>| {
                if let Ok(event) = res {
                    if !event.paths.is_empty() {
                        let _ = tx.send(event.paths);
                    }
                }
            },
            Config::default(),
        )
        .map_err(|e| {
            PlatformError::DesktopService(format!(
                "inotify init failed (check fs.inotify.max_user_watches): {e}"
            ))
        })?;

        watcher
            .watch(root, RecursiveMode::Recursive)
            .map_err(|e| PlatformError::DesktopService(format!("inotify watch failed: {e}")))?;

        Ok((Self { _watcher: watcher }, rx))
    }
}
