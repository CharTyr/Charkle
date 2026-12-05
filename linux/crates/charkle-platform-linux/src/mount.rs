use std::fs;
use std::path::{Path, PathBuf};

/// Resolves the mount point for a given path by inspecting `/proc/mounts`
/// (used to detect external drives, NAS/SMB/NFS shares, and removable media).
pub fn find_mount_point(path: &Path) -> Option<PathBuf> {
    let canonical = path.canonicalize().ok()?;
    let mounts = fs::read_to_string("/proc/mounts").ok()?;

    let mut best_match: Option<PathBuf> = None;
    for line in mounts.lines() {
        let mut parts = line.split_whitespace();
        let _dev = parts.next()?;
        let mount_dir = parts.next()?;
        let mp = PathBuf::from(mount_dir.replace("\\040", " "));
        if canonical.starts_with(&mp) {
            let is_better = best_match
                .as_ref()
                .map(|cur| mp.as_os_str().len() > cur.as_os_str().len())
                .unwrap_or(true);
            if is_better {
                best_match = Some(mp);
            }
        }
    }
    best_match
}
