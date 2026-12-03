//! Recoverable Windows Recycle Bin helper via STA COM `IFileOperation`
//! (`FOFX_RECYCLEONDELETE | FOF_ALLOWUNDO | FOFX_EARLYFAILURE`).
//!
//! Strictly refuses permanent deletion: if a volume does not support the Recycle Bin (UNC shares,
//! network drives, optical media, or removable drives lacking a Recycle Bin) or if the operation
//! is cancelled/aborted, returns an error and leaves the original file untouched on disk.

use std::path::Path;

use charkle_types::traits::SiblingTrashProvider;

use crate::shell_open::strip_windows_verbatim_prefix;

/// Typed outcome for Windows recoverable Recycle Bin operations.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RecycleError {
    NotFound(String),
    UnsupportedVolume(String),
    Cancelled(String),
    Failed(String),
}

impl std::fmt::Display for RecycleError {
    fn fmt(&self, f: &mut std::fmt::Formatter<'_>) -> std::fmt::Result {
        match self {
            Self::NotFound(m)
            | Self::UnsupportedVolume(m)
            | Self::Cancelled(m)
            | Self::Failed(m) => f.write_str(m),
        }
    }
}

impl std::error::Error for RecycleError {}

/// Returns true when a normalized path string points to a UNC network share (`\\server\share`)
/// which cannot be recovered via the local Windows Recycle Bin.
pub fn is_unc_network_path(path: &Path) -> bool {
    let raw = strip_windows_verbatim_prefix(path);
    let s = raw.to_string_lossy();
    s.starts_with(r"\\") || s.starts_with("//")
}

/// Extracts the root drive string (e.g. `C:\`) for `GetDriveTypeW` capability probing.
pub fn windows_drive_root(path: &Path) -> Option<String> {
    let raw = strip_windows_verbatim_prefix(path);
    let s = raw.to_string_lossy();
    let bytes = s.as_bytes();
    if bytes.len() >= 2 && bytes[0].is_ascii_alphabetic() && bytes[1] == b':' {
        Some(format!("{}:\\", (bytes[0] as char).to_ascii_uppercase()))
    } else {
        None
    }
}

/// Moves a local file or directory to the Windows Recycle Bin using `IFileOperation` with
/// `FOFX_RECYCLEONDELETE` + `FOF_ALLOWUNDO`, verifying completion and refusing permanent delete.
pub fn recycle_path_recoverable(path: &Path) -> Result<(), RecycleError> {
    if std::fs::symlink_metadata(path).is_err() {
        return Err(RecycleError::NotFound(format!(
            "文件不存在：{}",
            path.display()
        )));
    }
    if is_unc_network_path(path) {
        return Err(RecycleError::UnsupportedVolume(
            "网络共享位置不支持回收站，已保留原文件".to_string(),
        ));
    }

    #[cfg(target_os = "windows")]
    {
        win_impl::recycle_via_ifileoperation(path)
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = path;
        Err(RecycleError::UnsupportedVolume(
            "当前平台不支持 Windows 回收站，已保留原文件".to_string(),
        ))
    }
}

/// `SiblingTrashProvider` implementation for `MediaPipeline` on Windows so external Save As
/// copies inside `Originals/<UUID>/` go to the Recycle Bin during permanent asset deletion.
#[derive(Debug, Default, Clone, Copy)]
pub struct WinSiblingTrashProvider;

impl SiblingTrashProvider for WinSiblingTrashProvider {
    fn trash_file(&self, path: &Path) -> Result<(), String> {
        recycle_path_recoverable(path).map_err(|e| e.to_string())
    }
}

#[cfg(target_os = "windows")]
#[allow(unsafe_code)]
mod win_impl {
    use super::*;
    use std::os::windows::ffi::OsStrExt;

    use windows::core::PCWSTR;
    use windows::Win32::Storage::FileSystem::GetDriveTypeW;
    use windows::Win32::System::Com::{
        CoCreateInstance, CoInitializeEx, CoUninitialize, CLSCTX_ALL, COINIT_APARTMENTTHREADED,
        COINIT_DISABLE_OLE1DDE,
    };
    use windows::Win32::UI::Shell::{
        FileOperation, IFileOperation, IFileOperationProgressSink, IShellItem,
        SHCreateItemFromParsingName, FOFX_EARLYFAILURE, FOFX_RECYCLEONDELETE, FOF_ALLOWUNDO,
        FOF_NOCONFIRMATION, FOF_NOERRORUI, FOF_SILENT,
    };

    const DRIVE_NO_ROOT_DIR: u32 = 1;
    const DRIVE_REMOVABLE: u32 = 2;
    const DRIVE_REMOTE: u32 = 4;
    const DRIVE_CDROM: u32 = 5;

    fn to_wide_nul(s: &std::ffi::OsStr) -> Vec<u16> {
        s.encode_wide().chain(std::iter::once(0)).collect()
    }

    pub fn recycle_via_ifileoperation(path: &Path) -> Result<(), RecycleError> {
        let abs = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        let normalized = strip_windows_verbatim_prefix(&abs);
        if is_unc_network_path(&normalized) {
            return Err(RecycleError::UnsupportedVolume(
                "网络共享位置不支持回收站，已保留原文件".to_string(),
            ));
        }

        if let Some(root) = windows_drive_root(&normalized) {
            let root_wide: Vec<u16> = root.encode_utf16().chain(std::iter::once(0)).collect();
            // SAFETY: `root_wide` is NUL-terminated UTF-16.
            let drive_type = unsafe { GetDriveTypeW(PCWSTR(root_wide.as_ptr())) };
            if matches!(
                drive_type,
                DRIVE_NO_ROOT_DIR | DRIVE_REMOVABLE | DRIVE_REMOTE | DRIVE_CDROM
            ) {
                return Err(RecycleError::UnsupportedVolume(format!(
                    "卷 {root} 不支持可恢复回收站，已保留原文件"
                )));
            }
        }

        let target_for_thread = normalized.clone();
        // Run COM IFileOperation on a dedicated STA thread so Tokio MTA workers never hit RPC_E_CHANGED_MODE.
        let handle = std::thread::Builder::new()
            .name("charkle-win-recycle".to_string())
            .spawn(move || -> Result<(), RecycleError> {
                // SAFETY: Dedicated STA thread initializes and balances COM before exit.
                unsafe {
                    CoInitializeEx(None, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE)
                        .ok()
                        .map_err(|e| RecycleError::Failed(format!("初始化 COM STA 失败：{e}")))?;
                    struct ComGuard;
                    impl Drop for ComGuard {
                        fn drop(&mut self) {
                            unsafe { CoUninitialize() };
                        }
                    }
                    let _com_guard = ComGuard;

                    let op: IFileOperation = CoCreateInstance(&FileOperation, None, CLSCTX_ALL)
                        .map_err(|e| {
                            RecycleError::Failed(format!("创建 IFileOperation 失败：{e}"))
                        })?;

                    // Explicit FOFX_RECYCLEONDELETE + FOF_ALLOWUNDO + FOFX_EARLYFAILURE guarantees
                    // recoverable Recycle Bin semantics with zero silent permanent-delete fallback.
                    let flags = FOF_ALLOWUNDO
                        | FOF_NOCONFIRMATION
                        | FOF_SILENT
                        | FOF_NOERRORUI
                        | FOFX_RECYCLEONDELETE
                        | FOFX_EARLYFAILURE;
                    op.SetOperationFlags(flags)
                        .map_err(|e| RecycleError::Failed(format!("设置回收站标志失败：{e}")))?;

                    let wide_path = to_wide_nul(target_for_thread.as_os_str());
                    let item: IShellItem =
                        SHCreateItemFromParsingName(PCWSTR(wide_path.as_ptr()), None)
                            .map_err(|e| RecycleError::Failed(format!("解析文件路径失败：{e}")))?;

                    op.DeleteItem(&item, None::<&IFileOperationProgressSink>)
                        .map_err(|e| RecycleError::Failed(format!("排队回收操作失败：{e}")))?;

                    if let Err(err) = op.PerformOperations() {
                        let aborted = op.GetAnyOperationsAborted().is_ok_and(|b| b.as_bool());
                        if aborted {
                            return Err(RecycleError::Cancelled(
                                "已取消回收操作，原文件已保留".to_string(),
                            ));
                        }
                        return Err(RecycleError::Failed(format!(
                            "移到回收站失败，已保留原文件：{err}"
                        )));
                    }

                    if op.GetAnyOperationsAborted().is_ok_and(|b| b.as_bool()) {
                        return Err(RecycleError::Cancelled(
                            "已取消回收操作，原文件已保留".to_string(),
                        ));
                    }
                    Ok(())
                }
            })
            .map_err(|e| RecycleError::Failed(format!("启动回收线程失败：{e}")))?;

        let outcome = handle
            .join()
            .map_err(|_| RecycleError::Failed("回收线程异常退出，原文件已保留".to_string()))?;
        outcome?;

        // Final post-condition verification: never report moved if the path still exists.
        if std::fs::symlink_metadata(&normalized).is_ok() {
            return Err(RecycleError::Failed(
                "文件未能移到回收站，已保留原文件".to_string(),
            ));
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn detects_unc_and_windows_drive_roots() {
        assert!(is_unc_network_path(Path::new(r"\\server\share\doc.md")));
        assert!(is_unc_network_path(Path::new(
            r"\\?\UNC\server\share\doc.md"
        )));
        assert!(!is_unc_network_path(Path::new(r"C:\Users\Alice\doc.md")));
        assert_eq!(
            windows_drive_root(Path::new(r"\\?\d:\Projects\art.psd")).as_deref(),
            Some(r"D:\")
        );
        assert_eq!(windows_drive_root(Path::new("/tmp/foo.txt")), None);
    }
}
