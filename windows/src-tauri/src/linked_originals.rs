//! Short-lived Windows file identities. No external directory stays open between lookups.
use charkle_core::media::LinkedOriginalResolver;
use std::path::{Path, PathBuf};

pub struct NativeResolver;

#[cfg(not(windows))]
impl LinkedOriginalResolver for NativeResolver {
    fn identity(&self, _: &Path) -> Option<String> {
        None
    }
    fn resolve(&self, _: &str) -> Option<PathBuf> {
        None
    }
}

#[cfg(windows)]
#[allow(unsafe_code)]
mod win {
    use super::*;
    use std::fs::{File, OpenOptions};
    use std::mem::size_of;
    use std::os::windows::ffi::OsStringExt;
    use std::os::windows::fs::OpenOptionsExt;
    use std::os::windows::io::{AsRawHandle, FromRawHandle};
    use std::path::{Component, Prefix};
    use windows::Win32::Foundation::HANDLE;
    use windows::Win32::Storage::FileSystem::{
        ExtendedFileIdType, FileIdInfo, FileIdType, GetFileInformationByHandleEx,
        GetFinalPathNameByHandleW, OpenFileById, FILE_FLAGS_AND_ATTRIBUTES,
        FILE_FLAG_BACKUP_SEMANTICS, FILE_ID_128, FILE_ID_DESCRIPTOR, FILE_ID_DESCRIPTOR_0,
        FILE_ID_INFO, FILE_NAME_NORMALIZED, FILE_READ_ATTRIBUTES, FILE_SHARE_DELETE,
        FILE_SHARE_READ, FILE_SHARE_WRITE,
    };

    #[derive(serde::Serialize, serde::Deserialize)]
    struct Identity {
        drive: u8,
        serial: u64,
        id: [u8; 16],
    }

    fn info(file: &File) -> Option<FILE_ID_INFO> {
        let mut info = FILE_ID_INFO::default();
        // SAFETY: the file outlives this synchronous call and the buffer matches FileIdInfo.
        unsafe {
            GetFileInformationByHandleEx(
                HANDLE(file.as_raw_handle()),
                FileIdInfo,
                (&raw mut info).cast(),
                size_of::<FILE_ID_INFO>() as u32,
            )
        }
        .ok()?;
        Some(info)
    }

    impl LinkedOriginalResolver for NativeResolver {
        fn identity(&self, path: &Path) -> Option<String> {
            let canonical = path.canonicalize().ok()?;
            let Component::Prefix(prefix) = canonical.components().next()? else {
                return None;
            };
            let (Prefix::Disk(drive) | Prefix::VerbatimDisk(drive)) = prefix.kind() else {
                return None;
            };
            let file = OpenOptions::new()
                .access_mode(FILE_READ_ATTRIBUTES.0)
                .open(&canonical)
                .ok()?;
            let data = info(&file)?;
            serde_json::to_string(&Identity {
                drive,
                serial: data.VolumeSerialNumber,
                id: data.FileId.Identifier,
            })
            .ok()
        }

        fn resolve(&self, identity: &str) -> Option<PathBuf> {
            let key: Identity = serde_json::from_str(identity).ok()?;
            if !key.drive.is_ascii_alphabetic() {
                return None;
            }
            let root = OpenOptions::new()
                .access_mode(FILE_READ_ATTRIBUTES.0)
                .custom_flags(FILE_FLAG_BACKUP_SEMANTICS.0)
                .open(format!(r"{}:\", char::from(key.drive)))
                .ok()?;
            if info(&root)?.VolumeSerialNumber != key.serial {
                return None;
            }
            let mut descriptor = FILE_ID_DESCRIPTOR {
                dwSize: size_of::<FILE_ID_DESCRIPTOR>() as u32,
                Type: ExtendedFileIdType,
                Anonymous: FILE_ID_DESCRIPTOR_0 {
                    ExtendedFileId: FILE_ID_128 { Identifier: key.id },
                },
            };
            // SAFETY: root is a live volume hint, descriptor is initialized for the chosen ID type.
            let open = |desc: &FILE_ID_DESCRIPTOR| unsafe {
                OpenFileById(
                    HANDLE(root.as_raw_handle()),
                    desc,
                    FILE_READ_ATTRIBUTES.0,
                    FILE_SHARE_READ | FILE_SHARE_WRITE | FILE_SHARE_DELETE,
                    None,
                    FILE_FLAGS_AND_ATTRIBUTES(0),
                )
            };
            let handle = match open(&descriptor) {
                Ok(handle) => handle,
                // Some NTFS volumes accept only the original 64-bit file-ID format.
                Err(_) if key.id[8..] == [0; 8] => {
                    descriptor.Type = FileIdType;
                    descriptor.Anonymous = FILE_ID_DESCRIPTOR_0 {
                        FileId: i64::from_le_bytes(key.id[..8].try_into().ok()?),
                    };
                    open(&descriptor).ok()?
                }
                Err(_) => return None,
            };
            // SAFETY: OpenFileById returned a new owned file handle, now closed by File.
            let file = unsafe { File::from_raw_handle(handle.0) };
            let current = info(&file)?;
            if current.VolumeSerialNumber != key.serial || current.FileId.Identifier != key.id {
                return None;
            }
            let mut buffer = vec![0u16; 32768];
            // SAFETY: the buffer remains valid and File owns the handle during the call.
            let n = unsafe {
                GetFinalPathNameByHandleW(
                    HANDLE(file.as_raw_handle()),
                    &mut buffer,
                    FILE_NAME_NORMALIZED,
                )
            } as usize;
            if n == 0 || n >= buffer.len() {
                return None;
            }
            let path = PathBuf::from(std::ffi::OsString::from_wide(&buffer[..n]));
            if path.components().any(|c| {
                c.as_os_str().eq_ignore_ascii_case("$Recycle.Bin")
                    || c.as_os_str().eq_ignore_ascii_case("RECYCLER")
            }) {
                return None;
            }
            Some(crate::commands::media::strip_windows_verbatim_prefix(&path))
        }
    }

    #[test]
    fn finds_renamed_original_and_excludes_recycle_bin() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("source.txt");
        std::fs::write(&source, b"linked").unwrap();
        let key = NativeResolver.identity(&source).unwrap();
        let renamed = dir.path().join("new.txt");
        std::fs::rename(source, &renamed).unwrap();
        assert_eq!(
            NativeResolver
                .resolve(&key)
                .unwrap()
                .canonicalize()
                .unwrap(),
            renamed.canonicalize().unwrap()
        );
        let bin = dir.path().join("$Recycle.Bin");
        std::fs::create_dir(&bin).unwrap();
        std::fs::rename(&renamed, bin.join("new.txt")).unwrap();
        assert!(NativeResolver.resolve(&key).is_none());
    }
}
