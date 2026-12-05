//! Linux mount inspection (`/proc/mounts`) and `gdirect` binary discovery.

use std::path::{Path, PathBuf};

use charkle_types::traits::VolumeMountInspector;
use serde::{Deserialize, Serialize};

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum WindowsDriveKind {
    Unknown,
    NoRootDir,
    Removable,
    Fixed,
    Remote,
    CdRom,
    RamDisk,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct MountInspection {
    pub path: String,
    pub available: bool,
    pub drive_kind: WindowsDriveKind,
    pub volume_label: Option<String>,
    pub file_system: Option<String>,
}

pub fn inspect_mount(path: &Path) -> MountInspection {
    let available = path.exists() && std::fs::read_dir(path).is_ok();
    let canonical = path.canonicalize().unwrap_or_else(|_| path.to_path_buf());
    let canonical_str = canonical.to_string_lossy();

    let mut best_mount: Option<(usize, String, String)> = None;
    if let Ok(mounts) = std::fs::read_to_string("/proc/mounts") {
        for line in mounts.lines() {
            let parts: Vec<&str> = line.split_whitespace().collect();
            if parts.len() < 3 {
                continue;
            }
            let device = parts[0];
            let mount_point = parts[1].replace("\\040", " ");
            let fs_type = parts[2];
            if canonical_str.starts_with(&mount_point) {
                let len = mount_point.len();
                if best_mount.as_ref().map(|b| len > b.0).unwrap_or(true) {
                    best_mount = Some((len, device.to_string(), fs_type.to_string()));
                }
            }
        }
    }

    let (drive_kind, file_system, volume_label) = match best_mount {
        Some((_, device, fs)) => {
            let fs_lower = fs.to_ascii_lowercase();
            let kind = if fs_lower.starts_with("nfs")
                || fs_lower == "cifs"
                || fs_lower == "smb3"
                || fs_lower.contains("sshfs")
                || fs_lower.contains("rclone")
                || fs_lower.contains("davfs")
                || fs_lower.contains("gvfs")
            {
                WindowsDriveKind::Remote
            } else if fs_lower == "tmpfs" || fs_lower == "ramfs" {
                WindowsDriveKind::RamDisk
            } else if fs_lower == "iso9660" || fs_lower == "udf" {
                WindowsDriveKind::CdRom
            } else if canonical_str.starts_with("/media/")
                || canonical_str.starts_with("/run/media/")
                || fs_lower == "vfat"
                || fs_lower == "exfat"
            {
                WindowsDriveKind::Removable
            } else {
                WindowsDriveKind::Fixed
            };
            (kind, Some(fs), Some(device))
        }
        None => (WindowsDriveKind::Unknown, None, None),
    };

    MountInspection {
        path: path.to_string_lossy().to_string(),
        available,
        drive_kind,
        volume_label,
        file_system,
    }
}

pub fn detect_gdirect_binary() -> Option<PathBuf> {
    if let Some(path_var) = std::env::var_os("PATH") {
        for dir in std::env::split_paths(&path_var) {
            let candidate = dir.join("gdirect");
            if candidate.is_file() {
                return Some(candidate);
            }
        }
    }
    if let Some(home) = dirs::home_dir() {
        let local_bin = home.join(".local/bin/gdirect");
        if local_bin.is_file() {
            return Some(local_bin);
        }
    }
    None
}

#[derive(Debug, Default, Clone, Copy)]
pub struct LinuxVolumeMountInspector;

impl VolumeMountInspector for LinuxVolumeMountInspector {
    fn is_mount_available(&self, path: &Path) -> bool {
        path.is_dir() && std::fs::read_dir(path).is_ok()
    }
}

impl LinuxVolumeMountInspector {
    pub fn new() -> Self {
        Self
    }
}
