//! Cross-process library wake channel via Unix Domain Socket so `charkle-cli` (MCP server)
//! notifies the running Linux desktop UI immediately after library mutations.

use std::io::Write;
use std::os::unix::net::{UnixListener, UnixStream};
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, Ordering};
use std::sync::Arc;
use std::time::Duration;

fn wake_socket_path(data_dir: Option<&Path>) -> PathBuf {
    if let Some(dir) = data_dir {
        return dir.join(".charkle-wake.sock");
    }
    if let Ok(runtime_dir) = std::env::var("XDG_RUNTIME_DIR") {
        return PathBuf::from(runtime_dir).join("charkle-library-wake.sock");
    }
    std::env::temp_dir().join("charkle-library-wake.sock")
}

pub fn pulse_library_changed(data_dir: Option<&Path>) {
    let sock_path = wake_socket_path(data_dir);
    if let Ok(mut stream) = UnixStream::connect(&sock_path) {
        let _ = stream.set_write_timeout(Some(Duration::from_millis(200)));
        let _ = stream.write_all(b"wake\n");
    }
}

pub struct LibraryWakeHandle {
    stop: Arc<AtomicBool>,
    sock_path: PathBuf,
    join: Option<std::thread::JoinHandle<()>>,
}

impl Drop for LibraryWakeHandle {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        // Connect once to unblock accept if needed.
        let _ = UnixStream::connect(&self.sock_path);
        if let Some(j) = self.join.take() {
            let _ = j.join();
        }
        let _ = std::fs::remove_file(&self.sock_path);
    }
}

pub fn start_library_wake_listener<F>(data_dir: PathBuf, on_wake: F) -> LibraryWakeHandle
where
    F: Fn() + Send + Sync + 'static,
{
    let stop = Arc::new(AtomicBool::new(false));
    let sock_path = wake_socket_path(Some(&data_dir));
    let _ = std::fs::create_dir_all(&data_dir);
    let _ = std::fs::remove_file(&sock_path);

    let stop_bg = Arc::clone(&stop);
    let sock_bg = sock_path.clone();
    let join = std::thread::Builder::new()
        .name("charkle-linux-wake".to_string())
        .spawn(move || {
            let Ok(listener) = UnixListener::bind(&sock_bg) else {
                tracing::warn!(sock = %sock_bg.display(), "Failed to bind Linux wake socket");
                return;
            };
            let _ = listener.set_nonblocking(true);
            while !stop_bg.load(Ordering::Relaxed) {
                match listener.accept() {
                    Ok((_stream, _addr)) => {
                        if !stop_bg.load(Ordering::Relaxed) {
                            on_wake();
                        }
                    }
                    Err(e) if e.kind() == std::io::ErrorKind::WouldBlock => {
                        std::thread::sleep(Duration::from_millis(120));
                    }
                    Err(_) => {
                        std::thread::sleep(Duration::from_millis(250));
                    }
                }
            }
        })
        .ok();

    LibraryWakeHandle {
        stop,
        sock_path,
        join,
    }
}
