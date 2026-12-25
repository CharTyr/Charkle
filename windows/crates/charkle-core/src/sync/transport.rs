//! `DriveTransport` async trait and Windows-safe filesystem filename projection helpers.

use std::path::Path;
use std::sync::Arc;

use async_trait::async_trait;
use chrono::{DateTime, Utc};
use serde::{Deserialize, Serialize};
use sha2::{Digest, Sha256};

use crate::error::{CoreError, CoreResult};
use crate::models::sync::{DriveAccountInfo, DriveChangePage, RemoteDriveFile};
use crate::wire::swift_codec::cocoa_date_opt;

pub const DRIVE_ROOT_ID: &str = "root";

/// Truncates a UTC timestamp to whole-millisecond precision matching `cocoa_date_opt`
/// JSON serialization so disk `mtime` comparisons never fail on sub-millisecond nanoseconds.
pub fn truncate_to_millis(dt: DateTime<Utc>) -> DateTime<Utc> {
    DateTime::<Utc>::from_timestamp_millis(dt.timestamp_millis()).unwrap_or(dt)
}

/// Version & content precondition checked immediately before deleting a remote object so a
/// concurrent overwrite at the same remote ID or path is never destroyed.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct RemoteDeletePrecondition {
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub parent_id: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expected_sha256: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expected_md5: Option<String>,
    #[serde(default, skip_serializing_if = "Option::is_none")]
    pub expected_size: Option<i64>,
    #[serde(
        default,
        skip_serializing_if = "Option::is_none",
        with = "cocoa_date_opt"
    )]
    pub expected_modified_time: Option<DateTime<Utc>>,
}

impl RemoteDeletePrecondition {
    /// Returns `true` when `current` metadata contradicts any non-empty expected version field.
    pub fn metadata_matches(&self, current: &RemoteDriveFile) -> bool {
        if let Some(ref expected_md5) = self.expected_md5 {
            if let Some(ref cur_md5) = current.md5_checksum {
                if !cur_md5.is_empty() && !cur_md5.eq_ignore_ascii_case(expected_md5) {
                    return false;
                }
            }
        }
        if let Some(expected_size) = self.expected_size {
            if current.size.is_some_and(|s| s != expected_size) {
                return false;
            }
        }
        if let Some(expected_mtime) = self.expected_modified_time {
            if current
                .modified_time
                .is_some_and(|m| m.timestamp_millis() != expected_mtime.timestamp_millis())
            {
                return false;
            }
        }
        true
    }
}

/// Opens platform-backed local folders for locations outside the ordinary filesystem.
#[async_trait]
pub trait LocalFolderTransportFactory: Send + Sync {
    async fn open(&self, location: &str) -> CoreResult<Option<Arc<dyn DriveTransport>>>;
}

/// Validates a logical POSIX filename / folder name stored inside SQLite or `/.charkle/`.
pub fn validate_drive_name(name: &str) -> CoreResult<()> {
    if name.is_empty()
        || name == "."
        || name == ".."
        || name.contains('/')
        || name.chars().any(char::is_control)
    {
        return Err(CoreError::InvalidPayload(format!(
            "Invalid Drive file name: `{name}`"
        )));
    }
    Ok(())
}

/// Deterministic Windows filename sanitization applied ONLY during local disk projection
/// (`LocalFolderTransport` / `MountedVolumeTransport`), preserving logical titles/names in metadata.
///
/// Handles:
/// - Illegal characters: `< > : " / \ | ? *` and ASCII control characters `0x00..=0x1F`
/// - Trailing dots and spaces (forbidden on NTFS/FAT32)
/// - Windows reserved device names: `CON`, `PRN`, `AUX`, `NUL`, `COM1`..`COM9`, `LPT1`..`LPT9`
pub fn sanitize_windows_filename(name: &str) -> String {
    if name == ".charkle" {
        return ".charkle".to_string();
    }
    let mut cleaned: String = name
        .chars()
        .map(|ch| {
            if matches!(ch, '<' | '>' | ':' | '"' | '/' | '\\' | '|' | '?' | '*') || ch.is_control()
            {
                '_'
            } else {
                ch
            }
        })
        .collect();

    // Trim trailing spaces and dots (Windows silently strips them, causing path mismatches)
    while cleaned.ends_with([' ', '.']) {
        cleaned.pop();
    }
    let trimmed = cleaned.trim_start();
    let mut candidate = if trimmed.is_empty() || trimmed == "." || trimmed == ".." {
        "_file".to_string()
    } else {
        trimmed.to_string()
    };

    // Check reserved DOS/Win32 device names (match stem before first dot, trimming trailing spaces)
    let stem = candidate
        .split('.')
        .next()
        .unwrap_or("")
        .trim_end_matches(' ');
    if is_windows_reserved_device_name(stem) {
        candidate = format!("_{candidate}");
    }

    candidate
}

fn is_windows_reserved_device_name(stem: &str) -> bool {
    let upper = stem.to_ascii_uppercase();
    matches!(
        upper.as_str(),
        "CON"
            | "PRN"
            | "AUX"
            | "NUL"
            | "COM1"
            | "COM2"
            | "COM3"
            | "COM4"
            | "COM5"
            | "COM6"
            | "COM7"
            | "COM8"
            | "COM9"
            | "LPT1"
            | "LPT2"
            | "LPT3"
            | "LPT4"
            | "LPT5"
            | "LPT6"
            | "LPT7"
            | "LPT8"
            | "LPT9"
    )
}

/// Primary storage/sync transport abstraction implemented by all 5 backends.
#[async_trait]
pub trait DriveTransport: Send + Sync {
    fn display_name(&self) -> &str;

    /// Name of a library root selected through an opaque platform location.
    fn local_library_root_name(&self) -> Option<&str> {
        None
    }

    /// True for mounted drive/rclone transports that require a dedicated volume mount and lower concurrency.
    fn is_mounted_volume(&self) -> bool {
        false
    }

    /// True for filesystem transports (`LocalFolderTransport` & `MountedVolumeTransport`) that
    /// emit `mounted-path:` local path bindings matching macOS `MountedVolumeTransport` (both
    /// `requireDedicatedMount: true` and `false`).
    fn uses_mounted_path_ids(&self) -> bool {
        self.is_mounted_volume()
    }

    /// True for iCloud Drive filesystem-coordinated transports using `icloud-path:` IDs.
    fn is_icloud_drive(&self) -> bool {
        false
    }

    /// True for path-addressed transports (WebDAV, MountedVolume, LocalFolder, iCloudDrive)
    /// where renaming a folder changes descendant path IDs.
    fn is_path_based_transport(&self) -> bool {
        false
    }

    /// True when the transport exposes a global `changes.list` feed across all directories
    /// (Google Drive DirectAPI), allowing a single-request zero-change fast-path check.
    fn supports_global_change_feed_fast_path(&self) -> bool {
        false
    }

    /// Optional synchronous account/instance key distinguishing sessions on the same transport
    /// protocol without issuing network I/O during fast-path lookup.
    fn fast_path_account_key(&self) -> Option<String> {
        None
    }

    /// Maximum safe parallel I/O concurrency for this transport.
    fn concurrency_limit(&self, direct_default: usize) -> usize {
        if self.is_mounted_volume() || self.is_icloud_drive() {
            2
        } else {
            direct_default.max(1)
        }
    }

    /// Returns true if `id` is syntactically compatible with this transport's remote ID space.
    /// Prevents path-based IDs from `LocalFolderTransport` / `WebDAVTransport` (containing `/`),
    /// `icloud-path:` IDs, or `mounted-path:` IDs from being sent to opaque-ID APIs such as Google Drive v3.
    fn accepts_remote_id(&self, id: &str) -> bool {
        !id.is_empty()
            && !id.starts_with("mounted-")
            && !id.starts_with("icloud-path:")
            && !id.starts_with("icloud:")
    }

    async fn account_info(&self) -> CoreResult<DriveAccountInfo>;
    async fn fetch_start_page_token(&self) -> CoreResult<String>;
    async fn list_changes(&self, page_token: &str) -> CoreResult<DriveChangePage>;
    async fn find_or_create_folder(
        &self,
        name: &str,
        parent_id: &str,
    ) -> CoreResult<RemoteDriveFile>;
    async fn list_files(&self, folder_id: &str) -> CoreResult<Vec<RemoteDriveFile>>;
    async fn download_data(&self, file_id: &str) -> CoreResult<Vec<u8>>;
    async fn download_file(&self, file_id: &str, destination: &Path) -> CoreResult<()>;

    /// Optional fast server-side thumbnail fetch (e.g. Google Drive `thumbnailLink`) used when
    /// `.charkle/thumbnails/<uuid>.jpg` is absent, avoiding multi-MB original downloads.
    async fn download_thumbnail_data(
        &self,
        _file: &RemoteDriveFile,
        _max_pixel_size: u32,
    ) -> CoreResult<Option<Vec<u8>>> {
        Ok(None)
    }

    async fn download_remote_file(
        &self,
        file: &RemoteDriveFile,
        destination: &Path,
    ) -> CoreResult<()> {
        self.download_file(&file.id, destination).await
    }

    async fn upload_data(
        &self,
        data: &[u8],
        name: &str,
        mime_type: &str,
        parent_id: &str,
        existing_file_id: Option<&str>,
    ) -> CoreResult<RemoteDriveFile>;

    async fn upload_file(
        &self,
        local_path: &Path,
        name: &str,
        mime_type: &str,
        parent_id: &str,
        existing_file_id: Option<&str>,
    ) -> CoreResult<RemoteDriveFile>;

    async fn move_file(
        &self,
        file_id: &str,
        from_parent_id: Option<&str>,
        to_parent_id: &str,
        new_name: Option<&str>,
    ) -> CoreResult<RemoteDriveFile>;

    async fn trash_file(&self, file_id: &str) -> CoreResult<()>;

    /// Fetches live metadata for `file_id` when supported (or falls back to listing `parent_id`).
    async fn fetch_file_metadata(
        &self,
        file_id: &str,
        parent_id: Option<&str>,
    ) -> CoreResult<Option<RemoteDriveFile>> {
        if let Some(pid) = parent_id {
            let entries = self.list_files(pid).await?;
            return Ok(entries.into_iter().find(|f| f.id == file_id && !f.trashed));
        }
        Ok(None)
    }

    /// Conditionally trashes `file_id` ONLY when live remote version/content still satisfies
    /// `precondition`. Returns `Ok(true)` if trashed (or already absent), `Ok(false)` if the
    /// remote object changed concurrently and was preserved.
    async fn trash_file_if_matches(
        &self,
        file_id: &str,
        precondition: &RemoteDeletePrecondition,
    ) -> CoreResult<bool> {
        let current = self
            .fetch_file_metadata(file_id, precondition.parent_id.as_deref())
            .await?;
        let mut verified_by_md5 = false;
        if let Some(ref cur) = current {
            if !precondition.metadata_matches(cur) {
                return Ok(false);
            }
            if precondition.expected_md5.is_some()
                && cur.md5_checksum.as_deref().is_some_and(|m| !m.is_empty())
            {
                verified_by_md5 = true;
            }
        } else if precondition.parent_id.is_some() {
            // File is already absent/trashed in its parent directory.
            return Ok(true);
        }

        if let Some(ref expected_sha) = precondition.expected_sha256 {
            if !verified_by_md5 {
                let bytes = match self.download_data(file_id).await {
                    Ok(b) => b,
                    Err(CoreError::NotFound(_))
                    | Err(CoreError::Http {
                        status_code: 404, ..
                    }) => return Ok(true),
                    Err(err) => return Err(err),
                };
                let sha = hex::encode(Sha256::digest(&bytes));
                if sha != *expected_sha {
                    return Ok(false);
                }
            }
        }

        match self.trash_file(file_id).await {
            Ok(()) => Ok(true),
            Err(CoreError::NotFound(_))
            | Err(CoreError::Http {
                status_code: 404 | 403,
                ..
            }) => Ok(true),
            Err(err) => Err(err),
        }
    }

    /// Promotes an already-verified staged replacement file to `(target_parent_id, final_name)`.
    /// Path-based transports override this to perform atomic rename/MOVE replacement while
    /// preserving the old file untouched until the staged copy is verified.
    async fn commit_staged_replacement(
        &self,
        staged_file_id: &str,
        target_parent_id: &str,
        final_name: &str,
        _old_remote_id: Option<&str>,
    ) -> CoreResult<RemoteDriveFile> {
        self.move_file(
            staged_file_id,
            Some(target_parent_id),
            target_parent_id,
            Some(final_name),
        )
        .await
    }

    async fn resolve_folder(&self, _id: &str) -> CoreResult<RemoteDriveFile> {
        Err(CoreError::NotConfigured(format!(
            "{} does not support direct shared folder ID resolution.",
            self.display_name()
        )))
    }

    async fn list_shared_folders(&self) -> CoreResult<Vec<RemoteDriveFile>> {
        Ok(Vec::new())
    }
}
