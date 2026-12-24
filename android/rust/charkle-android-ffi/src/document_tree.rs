use std::collections::BTreeMap;
use std::path::Path;
use std::sync::Arc;

use async_trait::async_trait;
use base64::{engine::general_purpose::STANDARD, Engine};
use charkle_core::error::{CoreError, CoreResult};
use charkle_core::models::sync::{DriveAccountInfo, DriveChange, DriveChangePage, RemoteDriveFile};
use charkle_core::sync::transport::LocalFolderTransportFactory;
use charkle_core::sync::{
    sanitize_windows_filename, validate_drive_name, DriveTransport, DRIVE_ROOT_ID,
    MOUNTED_PATH_ID_PREFIX,
};
use chrono::{DateTime, Utc};
use uuid::Uuid;

use crate::CharkleFfiError;

const ANDROID_DIRECTORY_MIME_TYPE: &str = "vnd.android.document/directory";

#[derive(uniffi::Record)]
pub struct AndroidTreeDocument {
    pub name: String,
    pub mime_type: String,
    pub size: Option<i64>,
    pub modified_at_ms: Option<i64>,
}

/// Document paths are relative to the granted tree URI. Large media streams via local files.
#[uniffi::export(callback_interface)]
pub trait AndroidDocumentTreeBridge: Send + Sync {
    fn root(&self, tree: String) -> Result<AndroidTreeDocument, CharkleFfiError>;
    fn list(
        &self,
        tree: String,
        folder: String,
    ) -> Result<Vec<AndroidTreeDocument>, CharkleFfiError>;
    fn ensure_folder(
        &self,
        tree: String,
        folder: String,
        name: String,
    ) -> Result<AndroidTreeDocument, CharkleFfiError>;
    fn read(&self, tree: String, file: String) -> Result<Vec<u8>, CharkleFfiError>;
    fn download(
        &self,
        tree: String,
        file: String,
        destination: String,
    ) -> Result<(), CharkleFfiError>;
    fn upload(
        &self,
        tree: String,
        folder: String,
        name: String,
        mime_type: String,
        bytes: Option<Vec<u8>>,
        local_path: Option<String>,
    ) -> Result<AndroidTreeDocument, CharkleFfiError>;
    fn move_document(
        &self,
        tree: String,
        source: String,
        target_folder: String,
        new_name: Option<String>,
    ) -> Result<AndroidTreeDocument, CharkleFfiError>;
    fn delete(&self, tree: String, file: String) -> Result<(), CharkleFfiError>;
}

pub(crate) struct DocumentTreeTransportFactory(pub Arc<dyn AndroidDocumentTreeBridge>);

#[async_trait]
impl LocalFolderTransportFactory for DocumentTreeTransportFactory {
    async fn open(&self, location: &str) -> CoreResult<Option<Arc<dyn DriveTransport>>> {
        if !location.starts_with("content://") {
            return Ok(None);
        }
        let uri = location.to_owned();
        let root = call(&self.0, &uri, |bridge, tree| bridge.root(tree)).await?;
        let name = root.name.trim().to_owned();
        validate_drive_name(&name)?;
        Ok(Some(Arc::new(DocumentTreeTransport {
            bridge: Arc::clone(&self.0),
            uri,
            root_name: name,
            root,
        })))
    }
}

struct DocumentTreeTransport {
    bridge: Arc<dyn AndroidDocumentTreeBridge>,
    uri: String,
    root_name: String,
    root: AndroidTreeDocument,
}

async fn call<T: Send + 'static>(
    bridge: &Arc<dyn AndroidDocumentTreeBridge>,
    uri: &str,
    work: impl FnOnce(&dyn AndroidDocumentTreeBridge, String) -> Result<T, CharkleFfiError>
        + Send
        + 'static,
) -> CoreResult<T> {
    let bridge = Arc::clone(bridge);
    let tree = uri.to_owned();
    tokio::task::spawn_blocking(move || work(bridge.as_ref(), tree))
        .await
        .map_err(|error| CoreError::Io(std::io::Error::other(error)))?
        .map_err(|error| match error {
            CharkleFfiError::NotFound { detail } => CoreError::NotFound(detail),
            error => CoreError::Io(std::io::Error::other(error.to_string())),
        })
}

impl DocumentTreeTransport {
    fn root_id(&self) -> String {
        format!("{MOUNTED_PATH_ID_PREFIX}{}", self.root_name)
    }

    fn root_file(&self) -> RemoteDriveFile {
        self.remote_file(DRIVE_ROOT_ID, &self.root_name, &self.root)
    }

    fn relative_path(&self, id: &str) -> CoreResult<String> {
        let path = id.strip_prefix(MOUNTED_PATH_ID_PREFIX).unwrap_or(id);
        let relative = if path == self.root_name {
            ""
        } else {
            path.strip_prefix(&self.root_name)
                .and_then(|rest| rest.strip_prefix('/'))
                .ok_or_else(|| CoreError::NotFound(id.to_owned()))?
        };
        if !relative.is_empty() {
            for name in relative.split('/') {
                validate_drive_name(name)?;
            }
        }
        Ok(relative.to_owned())
    }

    fn file_path(&self, id: &str) -> CoreResult<String> {
        let path = self.relative_path(id)?;
        if path.is_empty() {
            return Err(CoreError::InvalidOperation(
                "Cannot modify the selected directory".into(),
            ));
        }
        Ok(path)
    }

    fn remote_file(&self, parent: &str, name: &str, doc: &AndroidTreeDocument) -> RemoteDriveFile {
        let id = if parent == DRIVE_ROOT_ID {
            self.root_id()
        } else {
            let parent_path = parent
                .strip_prefix(MOUNTED_PATH_ID_PREFIX)
                .unwrap_or(parent);
            format!("{MOUNTED_PATH_ID_PREFIX}{parent_path}/{name}")
        };
        RemoteDriveFile {
            id,
            name: name.to_owned(),
            mime_type: if doc.mime_type == ANDROID_DIRECTORY_MIME_TYPE {
                RemoteDriveFile::FOLDER_MIME_TYPE.to_owned()
            } else {
                doc.mime_type.clone()
            },
            size: doc.size,
            modified_time: doc
                .modified_at_ms
                .and_then(DateTime::<Utc>::from_timestamp_millis),
            md5_checksum: None,
            parents: vec![parent.to_owned()],
            trashed: false,
            web_view_link: None,
            thumbnail_link: None,
        }
    }

    async fn snapshot(&self) -> CoreResult<BTreeMap<String, RemoteDriveFile>> {
        let mut snapshot = BTreeMap::new();
        let mut pending = vec![DRIVE_ROOT_ID.to_owned()];
        while let Some(folder) = pending.pop() {
            for item in self.list_files(&folder).await? {
                if item.is_folder()
                    && !item.name.starts_with('.')
                    && !snapshot.contains_key(&item.id)
                {
                    pending.push(item.id.clone());
                }
                snapshot.insert(item.id.clone(), item);
            }
        }
        Ok(snapshot)
    }

    async fn upload(
        &self,
        name: &str,
        mime_type: &str,
        parent_id: &str,
        existing_file_id: Option<&str>,
        bytes: Option<Vec<u8>>,
        local_path: Option<String>,
    ) -> CoreResult<RemoteDriveFile> {
        validate_drive_name(name)?;
        let folder = self.relative_path(parent_id)?;
        let name = if let Some(id) = existing_file_id {
            let file = self.file_path(id)?;
            let (existing_parent, existing_name) = file.rsplit_once('/').unwrap_or(("", &file));
            if existing_parent != folder {
                return Err(CoreError::InvalidOperation(
                    "Existing document is in a different folder".into(),
                ));
            }
            existing_name.to_owned()
        } else {
            sanitize_windows_filename(name)
        };
        let mime = mime_type.to_owned();
        let doc = call(&self.bridge, &self.uri, move |bridge, tree| {
            bridge.upload(tree, folder, name, mime, bytes, local_path)
        })
        .await?;
        Ok(self.remote_file(parent_id, &doc.name, &doc))
    }
}

#[async_trait]
impl DriveTransport for DocumentTreeTransport {
    fn display_name(&self) -> &str {
        "Android document tree"
    }
    fn local_library_root_name(&self) -> Option<&str> {
        Some(&self.root_name)
    }
    fn is_path_based_transport(&self) -> bool {
        true
    }
    fn uses_mounted_path_ids(&self) -> bool {
        true
    }
    fn concurrency_limit(&self, direct_default: usize) -> usize {
        direct_default.clamp(1, 2)
    }
    fn accepts_remote_id(&self, id: &str) -> bool {
        id == DRIVE_ROOT_ID || self.relative_path(id).is_ok()
    }

    async fn account_info(&self) -> CoreResult<DriveAccountInfo> {
        Ok(DriveAccountInfo {
            email: self.uri.clone(),
            display_name: Some(self.root_name.clone()),
            storage_used_bytes: None,
            storage_limit_bytes: None,
            source: "Local Folder".to_owned(),
        })
    }

    async fn fetch_start_page_token(&self) -> CoreResult<String> {
        Ok(STANDARD.encode(serde_json::to_vec(&self.snapshot().await?)?))
    }

    async fn list_changes(&self, page_token: &str) -> CoreResult<DriveChangePage> {
        let previous = STANDARD
            .decode(page_token)
            .ok()
            .and_then(|bytes| {
                serde_json::from_slice::<BTreeMap<String, RemoteDriveFile>>(&bytes).ok()
            })
            .ok_or_else(|| CoreError::Http {
                status_code: 410,
                message: "Invalid document tree change token".into(),
            })?;
        let current = self.snapshot().await?;
        let mut changes: Vec<_> = current
            .iter()
            .filter(|(id, file)| previous.get(*id) != Some(*file))
            .map(|(id, file)| DriveChange {
                file_id: id.clone(),
                removed: false,
                file: Some(file.clone()),
            })
            .collect();
        changes.extend(
            previous
                .keys()
                .filter(|id| !current.contains_key(*id))
                .map(|id| DriveChange {
                    file_id: id.clone(),
                    removed: true,
                    file: None,
                }),
        );
        Ok(DriveChangePage {
            changes,
            next_page_token: None,
            new_start_page_token: Some(STANDARD.encode(serde_json::to_vec(&current)?)),
        })
    }

    async fn find_or_create_folder(
        &self,
        name: &str,
        parent_id: &str,
    ) -> CoreResult<RemoteDriveFile> {
        if parent_id == DRIVE_ROOT_ID {
            return if name == self.root_name {
                Ok(self.root_file())
            } else {
                Err(CoreError::NotFound(name.to_owned()))
            };
        }
        validate_drive_name(name)?;
        let folder = self.relative_path(parent_id)?;
        let name = sanitize_windows_filename(name);
        let doc = call(&self.bridge, &self.uri, move |bridge, tree| {
            bridge.ensure_folder(tree, folder, name)
        })
        .await?;
        Ok(self.remote_file(parent_id, &doc.name, &doc))
    }

    async fn list_files(&self, folder_id: &str) -> CoreResult<Vec<RemoteDriveFile>> {
        if folder_id == DRIVE_ROOT_ID {
            return Ok(vec![self.root_file()]);
        }
        let folder = self.relative_path(folder_id)?;
        let docs = call(&self.bridge, &self.uri, move |bridge, tree| {
            bridge.list(tree, folder)
        })
        .await?;
        Ok(docs
            .iter()
            .filter(|doc| {
                doc.name != ".DS_Store"
                    && !doc.name.starts_with(".charkle-write-")
                    && !doc.name.starts_with(".charkle-replace-")
                    && !doc.name.starts_with(".charkle-backup-")
            })
            .map(|doc| self.remote_file(folder_id, &doc.name, doc))
            .collect())
    }

    async fn download_data(&self, file_id: &str) -> CoreResult<Vec<u8>> {
        let file = self.file_path(file_id)?;
        call(&self.bridge, &self.uri, move |bridge, tree| {
            bridge.read(tree, file)
        })
        .await
    }

    async fn download_file(&self, file_id: &str, destination: &Path) -> CoreResult<()> {
        let file = self.file_path(file_id)?;
        let destination = destination.to_string_lossy().into_owned();
        call(&self.bridge, &self.uri, move |bridge, tree| {
            bridge.download(tree, file, destination)
        })
        .await
    }

    async fn upload_data(
        &self,
        data: &[u8],
        name: &str,
        mime_type: &str,
        parent_id: &str,
        existing_file_id: Option<&str>,
    ) -> CoreResult<RemoteDriveFile> {
        self.upload(
            name,
            mime_type,
            parent_id,
            existing_file_id,
            Some(data.to_owned()),
            None,
        )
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
        self.upload(
            name,
            mime_type,
            parent_id,
            existing_file_id,
            None,
            Some(local_path.to_string_lossy().into_owned()),
        )
        .await
    }

    async fn move_file(
        &self,
        file_id: &str,
        _from_parent_id: Option<&str>,
        to_parent_id: &str,
        new_name: Option<&str>,
    ) -> CoreResult<RemoteDriveFile> {
        let source = self.file_path(file_id)?;
        let target = self.relative_path(to_parent_id)?;
        let name = new_name
            .map(|name| {
                validate_drive_name(name)?;
                Ok::<_, CoreError>(sanitize_windows_filename(name))
            })
            .transpose()?;
        let doc = call(&self.bridge, &self.uri, move |bridge, tree| {
            bridge.move_document(tree, source, target, name)
        })
        .await?;
        Ok(self.remote_file(to_parent_id, &doc.name, &doc))
    }

    async fn trash_file(&self, file_id: &str) -> CoreResult<()> {
        let file = self.file_path(file_id)?;
        call(&self.bridge, &self.uri, move |bridge, tree| {
            bridge.delete(tree, file)
        })
        .await
    }

    async fn commit_staged_replacement(
        &self,
        staged_file_id: &str,
        target_parent_id: &str,
        final_name: &str,
        old_remote_id: Option<&str>,
    ) -> CoreResult<RemoteDriveFile> {
        validate_drive_name(final_name)?;
        let disk_name = sanitize_windows_filename(final_name);
        let target_dir = self.relative_path(target_parent_id)?;
        let expected_target = if target_dir.is_empty() {
            disk_name.clone()
        } else {
            format!("{target_dir}/{disk_name}")
        };

        // On real Android SAF, `move_document` rejects an existing destination with
        // `CharkleFfiError::Core` -> `CoreError::Io`, never `CoreError::AlreadyExists`.
        // When replacing `old_remote_id` at the same path, proactively move `old_id` to a
        // hidden backup first, promote the verified staged file, then delete the backup (or
        // roll back the backup if promotion fails).
        let old_rel = old_remote_id.and_then(|id| self.file_path(id).ok());
        let replacing_old_in_place = old_rel
            .as_deref()
            .is_some_and(|rel| rel.eq_ignore_ascii_case(&expected_target));

        if replacing_old_in_place {
            if let Some(old_id) = old_remote_id {
                let rollback_name = old_rel
                    .as_deref()
                    .and_then(|rel| rel.rsplit('/').next())
                    .filter(|s| !s.is_empty())
                    .unwrap_or(final_name);
                let backup_name = format!(".charkle-backup-{}.tmp", Uuid::new_v4().simple());
                match self
                    .move_file(
                        old_id,
                        Some(target_parent_id),
                        target_parent_id,
                        Some(&backup_name),
                    )
                    .await
                {
                    Ok(backup) => {
                        match self
                            .move_file(
                                staged_file_id,
                                Some(target_parent_id),
                                target_parent_id,
                                Some(final_name),
                            )
                            .await
                        {
                            Ok(committed) => {
                                let _ = self.trash_file(&backup.id).await;
                                return Ok(committed);
                            }
                            Err(err) => {
                                let _ = self
                                    .move_file(
                                        &backup.id,
                                        Some(target_parent_id),
                                        target_parent_id,
                                        Some(rollback_name),
                                    )
                                    .await;
                                return Err(err);
                            }
                        }
                    }
                    Err(CoreError::NotFound(_)) => {
                        // Old remote entry disappeared concurrently; promote staged directly below.
                    }
                    Err(err) => return Err(err),
                }
            }
        }

        self.move_file(
            staged_file_id,
            Some(target_parent_id),
            target_parent_id,
            Some(final_name),
        )
        .await
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::fs;
    use std::io;
    use std::path::PathBuf;
    use std::sync::{mpsc, Mutex};
    use std::time::Duration;

    use charkle_core::models::sync::{DriveSyncConfig, DriveTransportMode, SyncPhase};

    use crate::{tests::TestVault, AndroidEngineHandle};

    const TREE: &str = "content://test.documents/tree/opaque%3A123";

    struct TransferGate {
        started: tokio::sync::oneshot::Sender<()>,
        release: mpsc::Receiver<()>,
    }

    struct TestDocumentTree {
        path: PathBuf,
        gate: Mutex<Option<TransferGate>>,
        adjusted_rename: Option<String>,
        reject_rename: bool,
        fail_move_source_prefix: Option<String>,
    }

    impl TestDocumentTree {
        fn new(path: PathBuf, gate: Option<TransferGate>) -> Self {
            Self {
                path,
                gate: Mutex::new(gate),
                adjusted_rename: None,
                reject_rename: false,
                fail_move_source_prefix: None,
            }
        }
    }

    fn ffi_io(error: io::Error) -> CharkleFfiError {
        if error.kind() == io::ErrorKind::NotFound {
            CharkleFfiError::NotFound {
                detail: error.to_string(),
            }
        } else {
            CharkleFfiError::Core {
                detail: error.to_string(),
            }
        }
    }

    fn describe(path: &Path) -> Result<AndroidTreeDocument, CharkleFfiError> {
        let metadata = fs::metadata(path).map_err(ffi_io)?;
        Ok(AndroidTreeDocument {
            name: path.file_name().unwrap().to_string_lossy().into_owned(),
            mime_type: if metadata.is_dir() {
                ANDROID_DIRECTORY_MIME_TYPE.into()
            } else {
                "application/octet-stream".into()
            },
            size: Some(metadata.len() as i64),
            modified_at_ms: metadata.modified().ok().map(|time| {
                let time: DateTime<Utc> = time.into();
                time.timestamp_millis()
            }),
        })
    }

    impl AndroidDocumentTreeBridge for TestDocumentTree {
        fn root(&self, tree: String) -> Result<AndroidTreeDocument, CharkleFfiError> {
            assert_eq!(tree, TREE);
            describe(&self.path)
        }

        fn list(
            &self,
            _: String,
            folder: String,
        ) -> Result<Vec<AndroidTreeDocument>, CharkleFfiError> {
            fs::read_dir(self.path.join(folder))
                .map_err(ffi_io)?
                .map(|entry| describe(&entry.map_err(ffi_io)?.path()))
                .collect()
        }

        fn ensure_folder(
            &self,
            _: String,
            folder: String,
            name: String,
        ) -> Result<AndroidTreeDocument, CharkleFfiError> {
            let path = self.path.join(folder).join(name);
            fs::create_dir_all(&path).map_err(ffi_io)?;
            describe(&path)
        }

        fn read(&self, _: String, file: String) -> Result<Vec<u8>, CharkleFfiError> {
            fs::read(self.path.join(file)).map_err(ffi_io)
        }

        fn download(
            &self,
            _: String,
            file: String,
            destination: String,
        ) -> Result<(), CharkleFfiError> {
            fs::copy(self.path.join(file), destination).map_err(ffi_io)?;
            Ok(())
        }

        fn upload(
            &self,
            _: String,
            folder: String,
            name: String,
            _: String,
            bytes: Option<Vec<u8>>,
            local_path: Option<String>,
        ) -> Result<AndroidTreeDocument, CharkleFfiError> {
            let path = self.path.join(folder).join(name);
            if let Some(local) = local_path {
                let gate = self.gate.lock().unwrap().take();
                if let Some(gate) = gate {
                    let _ = gate.started.send(());
                    gate.release.recv_timeout(Duration::from_secs(10)).unwrap();
                }
                fs::copy(local, &path).map_err(ffi_io)?;
            } else {
                fs::write(&path, bytes.unwrap()).map_err(ffi_io)?;
            }
            describe(&path)
        }

        fn move_document(
            &self,
            _: String,
            source: String,
            target_folder: String,
            new_name: Option<String>,
        ) -> Result<AndroidTreeDocument, CharkleFfiError> {
            if self.reject_rename {
                return Err(CharkleFfiError::Core {
                    detail: "此目录提供方不支持重命名文件".into(),
                });
            }
            let source_name = Path::new(&source)
                .file_name()
                .and_then(|n| n.to_str())
                .unwrap_or("");
            if let Some(ref prefix) = self.fail_move_source_prefix {
                if source_name.starts_with(prefix) {
                    return Err(CharkleFfiError::Core {
                        detail: format!("injected SAF move failure for {source_name}"),
                    });
                }
            }
            let source = self.path.join(source);
            let name = self
                .adjusted_rename
                .clone()
                .or(new_name)
                .unwrap_or_else(|| source.file_name().unwrap().to_string_lossy().into_owned());
            let target = self.path.join(target_folder).join(name);
            // Mirror real Android `SafMoveRenameCoordinator.moveOrRename`: refuse to overwrite
            // an existing destination with `CharkleFfiError::Core` (never `AlreadyExists`).
            if source != target && target.exists() {
                return Err(CharkleFfiError::Core {
                    detail: format!("目标路径已存在同名文件：{}", target.display()),
                });
            }
            fs::rename(source, &target).map_err(ffi_io)?;
            describe(&target)
        }

        fn delete(&self, _: String, file: String) -> Result<(), CharkleFfiError> {
            let path = self.path.join(file);
            if path.is_dir() {
                fs::remove_dir_all(path).map_err(ffi_io)
            } else {
                fs::remove_file(path).map_err(ffi_io)
            }
        }
    }

    #[tokio::test]
    async fn scheduled_tree_sync_leaves_work_pending_after_an_inflight_transfer() {
        let temp = tempfile::tempdir().unwrap();
        let tree_path = temp.path().join("Selected Library");
        fs::create_dir(&tree_path).unwrap();
        let data_dir = temp
            .path()
            .join("App Library")
            .to_string_lossy()
            .into_owned();
        let (started, transfer_started) = tokio::sync::oneshot::channel();
        let (release, transfer_release) = mpsc::channel();
        let handle = AndroidEngineHandle::open_with_platform_bridges(
            data_dir.clone(),
            Box::new(TestVault::default()),
            None,
            None,
            Some(Box::new(TestDocumentTree::new(
                tree_path.clone(),
                Some(TransferGate {
                    started,
                    release: transfer_release,
                }),
            ))),
        )
        .unwrap();
        let config = DriveSyncConfig {
            mode: DriveTransportMode::LocalOnly,
            local_library_path: TREE.into(),
            auto_sync_interval_seconds: 900,
            ..DriveSyncConfig::default()
        };
        handle
            .save_sync_config_json(serde_json::to_string(&config).unwrap())
            .unwrap();
        handle
            .ingest_text_note_json("Test sync".into(), None, None)
            .await
            .unwrap();
        let pending = handle.engine.database().pending_op_count().unwrap();
        assert!(pending > 0);

        let (cancel, cancellation) = tokio::sync::watch::channel(true);
        assert!(matches!(
            handle.engine.sync_scheduled(cancellation).await,
            Err(CoreError::Io(ref error)) if error.kind() == io::ErrorKind::Interrupted
        ));
        assert!(!tree_path.join(".charkle").exists());

        cancel.send_replace(false);
        let engine = Arc::clone(&handle.engine);
        let cancellation = cancel.subscribe();
        let task = tokio::spawn(async move { engine.sync_scheduled(cancellation).await });
        tokio::time::timeout(Duration::from_secs(10), transfer_started)
            .await
            .unwrap()
            .unwrap();
        cancel.send_replace(true);
        release.send(()).unwrap();
        assert!(matches!(
            task.await.unwrap(),
            Err(CoreError::Io(ref error)) if error.kind() == io::ErrorKind::Interrupted
        ));
        assert_eq!(
            handle.engine.database().pending_op_count().unwrap(),
            pending
        );
        assert_eq!(handle.engine.sync_status().await.phase, SyncPhase::Idle);
        assert!(tree_path.join(".charkle").is_dir());
        assert!(!tree_path.join("Selected Library").exists());

        drop(handle);
        let reopened = AndroidEngineHandle::open_with_platform_bridges(
            data_dir,
            Box::new(TestVault::default()),
            None,
            None,
            Some(Box::new(TestDocumentTree::new(tree_path, None))),
        )
        .unwrap();
        let report = reopened.sync_now_json().await.unwrap();
        let report: charkle_core::models::sync::SyncReport = serde_json::from_str(&report).unwrap();
        assert!(report.uploaded_ops > 0);
        assert_eq!(reopened.engine.database().pending_op_count().unwrap(), 0);
    }

    #[tokio::test]
    async fn document_tree_factory_defers_plain_filesystem_paths() {
        let directory = tempfile::tempdir().unwrap();
        let factory = DocumentTreeTransportFactory(Arc::new(TestDocumentTree::new(
            directory.path().to_owned(),
            None,
        )));
        assert!(factory
            .open(directory.path().to_str().unwrap())
            .await
            .unwrap()
            .is_none());
    }

    #[tokio::test]
    async fn saf_rename_updates_binding_and_local_cache_when_provider_adjusts_name() {
        let temp = tempfile::tempdir().unwrap();
        let tree_path = temp.path().join("Selected Library");
        fs::create_dir(&tree_path).unwrap();
        let data_dir = temp
            .path()
            .join("App Library")
            .to_string_lossy()
            .into_owned();
        let mut tree = TestDocumentTree::new(tree_path.clone(), None);
        tree.adjusted_rename = Some("Provider Adjusted (1).txt".to_string());
        let handle = AndroidEngineHandle::open_with_platform_bridges(
            data_dir,
            Box::new(TestVault::default()),
            None,
            None,
            Some(Box::new(tree)),
        )
        .unwrap();
        let config = DriveSyncConfig {
            mode: DriveTransportMode::LocalOnly,
            local_library_path: TREE.into(),
            ..DriveSyncConfig::default()
        };
        handle
            .save_sync_config_json(serde_json::to_string(&config).unwrap())
            .unwrap();
        let created_json = handle
            .ingest_text_note_json("Original content".into(), None, None)
            .await
            .unwrap();
        let created =
            serde_json::from_str::<Vec<charkle_core::models::core::AssetRecord>>(&created_json)
                .unwrap()
                .pop()
                .unwrap();
        let ext = Path::new(&created.file_name)
            .extension()
            .and_then(|e| e.to_str())
            .unwrap_or("txt");
        handle.sync_now_json().await.unwrap();

        let renamed_json = handle
            .rename_original_file_json(created.id.to_string(), "Requested Title".into())
            .unwrap();
        let renamed: charkle_core::models::core::AssetRecord =
            serde_json::from_str(&renamed_json).unwrap();
        assert_eq!(renamed.file_name, format!("Requested Title.{ext}"));

        handle.sync_now_json().await.unwrap();
        let after = handle.engine.fetch_asset(created.id).unwrap().unwrap();
        assert_eq!(after.id, created.id);
        assert_eq!(after.file_name, "Provider Adjusted (1).txt");
        assert!(
            after
                .drive_file_id
                .as_deref()
                .unwrap_or("")
                .ends_with("/Provider Adjusted (1).txt"),
            "unexpected drive_file_id: {:?}",
            after.drive_file_id
        );
        let cached = handle.engine.cached_original_path(&after).unwrap();
        assert_eq!(
            cached.file_name().and_then(|n| n.to_str()),
            Some("Provider Adjusted (1).txt")
        );
    }

    #[tokio::test]
    async fn saf_rename_rejection_preserves_old_binding_and_asset() {
        let temp = tempfile::tempdir().unwrap();
        let tree_path = temp.path().join("Selected Library");
        fs::create_dir(&tree_path).unwrap();
        let data_dir = temp
            .path()
            .join("App Library")
            .to_string_lossy()
            .into_owned();
        let mut tree = TestDocumentTree::new(tree_path.clone(), None);
        tree.reject_rename = true;
        let handle = AndroidEngineHandle::open_with_platform_bridges(
            data_dir,
            Box::new(TestVault::default()),
            None,
            None,
            Some(Box::new(tree)),
        )
        .unwrap();
        let config = DriveSyncConfig {
            mode: DriveTransportMode::LocalOnly,
            local_library_path: TREE.into(),
            ..DriveSyncConfig::default()
        };
        handle
            .save_sync_config_json(serde_json::to_string(&config).unwrap())
            .unwrap();
        let created_json = handle
            .ingest_text_note_json("Keep old binding".into(), None, None)
            .await
            .unwrap();
        let created =
            serde_json::from_str::<Vec<charkle_core::models::core::AssetRecord>>(&created_json)
                .unwrap()
                .pop()
                .unwrap();
        handle.sync_now_json().await.unwrap();
        let before = handle.engine.fetch_asset(created.id).unwrap().unwrap();
        let old_drive_id = before.drive_file_id.clone().unwrap();

        handle
            .rename_original_file_json(created.id.to_string(), "Blocked Rename".into())
            .unwrap();
        let _ = handle.sync_now_json().await;
        let after = handle.engine.fetch_asset(created.id).unwrap().unwrap();
        assert_eq!(after.id, created.id);
        assert_eq!(after.drive_file_id.as_deref(), Some(old_drive_id.as_str()));
        assert!(handle.engine.cached_original_path(&after).is_some());
    }

    #[tokio::test]
    async fn saf_staged_replacement_swaps_in_place_and_rolls_back_on_failure() {
        // 1. Successful in-place replacement when SAF bridge rejects overwriting existing target
        // with `CharkleFfiError::Core` (real `SafMoveRenameCoordinator` behavior).
        let temp = tempfile::tempdir().unwrap();
        let tree_path = temp.path().join("Selected Library");
        fs::create_dir(&tree_path).unwrap();
        let data_dir = temp
            .path()
            .join("App Library")
            .to_string_lossy()
            .into_owned();
        let tree = TestDocumentTree::new(tree_path.clone(), None);
        let handle = AndroidEngineHandle::open_with_platform_bridges(
            data_dir,
            Box::new(TestVault::default()),
            None,
            None,
            Some(Box::new(tree)),
        )
        .unwrap();
        let config = DriveSyncConfig {
            mode: DriveTransportMode::LocalOnly,
            local_library_path: TREE.into(),
            ..DriveSyncConfig::default()
        };
        handle
            .save_sync_config_json(serde_json::to_string(&config).unwrap())
            .unwrap();
        let created_json = handle
            .ingest_text_note_json("Version A".into(), None, None)
            .await
            .unwrap();
        let created =
            serde_json::from_str::<Vec<charkle_core::models::core::AssetRecord>>(&created_json)
                .unwrap()
                .pop()
                .unwrap();
        handle.sync_now_json().await.unwrap();

        let original_path = handle
            .engine
            .cached_original_path(&handle.engine.fetch_asset(created.id).unwrap().unwrap())
            .unwrap();
        fs::write(&original_path, b"Version B replaced via SAF backup swap").unwrap();
        let digests = charkle_core::media::MediaPipeline::digests(&original_path).unwrap();
        let mut updated = handle.engine.fetch_asset(created.id).unwrap().unwrap();
        updated.content_hash = digests.sha256;
        updated.file_size_bytes = digests.bytes;
        handle
            .engine
            .database()
            .save_asset_locally(&updated, true)
            .unwrap();

        handle.sync_now_json().await.unwrap();
        let inbox_dir = tree_path.join("Inbox");
        let target_file = inbox_dir.join(&updated.file_name);
        assert_eq!(
            fs::read(&target_file).unwrap(),
            b"Version B replaced via SAF backup swap"
        );
        let leftover: Vec<String> = fs::read_dir(&inbox_dir)
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .filter(|n| n.starts_with(".charkle-"))
            .collect();
        assert!(
            leftover.is_empty(),
            "leftover staging/backup files: {leftover:?}"
        );

        // 2. When promoting the staged file fails after moving `old_id` to backup, backup MUST be
        // restored back to the original filename with zero data loss and staged file cleaned up.
        let temp_rb = tempfile::tempdir().unwrap();
        let rb_tree_path = temp_rb.path().join("Selected Library");
        fs::create_dir(&rb_tree_path).unwrap();
        fs::create_dir_all(rb_tree_path.join("Inbox")).unwrap();
        let old_disk = rb_tree_path.join("Inbox").join("note.txt");
        let staged_disk = rb_tree_path.join("Inbox").join(".charkle-replace-test.tmp");
        fs::write(&old_disk, b"Original Safe Bytes").unwrap();
        fs::write(&staged_disk, b"New Staged Bytes").unwrap();

        let mut fail_tree = TestDocumentTree::new(rb_tree_path.clone(), None);
        fail_tree.fail_move_source_prefix = Some(".charkle-replace-".to_string());
        let factory = DocumentTreeTransportFactory(Arc::new(fail_tree));
        let transport = factory.open(TREE).await.unwrap().unwrap();

        let err = transport
            .commit_staged_replacement(
                "mounted-path:Selected Library/Inbox/.charkle-replace-test.tmp",
                "mounted-path:Selected Library/Inbox",
                "note.txt",
                Some("mounted-path:Selected Library/Inbox/note.txt"),
            )
            .await
            .expect_err("injected staged promotion failure must error");
        assert!(err.to_string().contains("injected SAF move failure"));
        assert!(
            old_disk.is_file(),
            "rollback must restore original file after failed promotion"
        );
        assert_eq!(fs::read(&old_disk).unwrap(), b"Original Safe Bytes");
        let backups: Vec<String> = fs::read_dir(rb_tree_path.join("Inbox"))
            .unwrap()
            .flatten()
            .map(|e| e.file_name().to_string_lossy().into_owned())
            .filter(|n| n.starts_with(".charkle-backup-"))
            .collect();
        assert!(
            backups.is_empty(),
            "backup must be restored, not orphaned: {backups:?}"
        );
    }
}
