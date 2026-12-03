//! Windows native platform bridge (`charkle-platform-win`).
//!
//! Provides concrete Windows 10/11 implementations of every `charkle-core` OS seam plus
//! desktop UX subsystems:
//! - `windowing`: Win11 22H2+ Mica backdrop, Win10 solid fallback, Snap Layouts (`HTMAXBUTTON`)
//! - `vault`: Windows Credential Manager + DPAPI encrypted `SecretVault`
//! - `ocr`: Offline WinRT `Windows.Media.Ocr.OcrEngine` (`NativeOcrProvider`)
//! - `shell_thumb`: Dedicated STA COM `IShellItemImageFactory` thumbnails (`ShellThumbnailProvider`)
//! - `mount`: Win32 `GetDriveTypeW` / `GetVolumeInformationW` mount checks + `gdirect.exe` detection
//! - `shelf_win`: Top-Edge Drop Shelf fixed transparent non-activating window + click-through
//! - `drag_out`: Native Win32 OLE `DoDragDrop` (`CF_HDROP` + Shell `IDataObject`)
//! - `capture`: Multi-DPI DXGI Desktop Duplication + GDI `BitBlt` virtual desktop capture
//! - `clipboard`: Native clipboard reader (`CF_HDROP`/`CF_DIB`/`CF_UNICODETEXT`) + `AddClipboardFormatListener`

pub mod capture;
pub mod clipboard;
#[cfg(target_os = "windows")]
pub mod document_filter;
pub mod drag_out;
pub mod ifilter;
pub mod mount;
pub mod ocr;
pub mod originals_watcher;
pub mod recycle;
pub mod shelf_win;
pub mod shell_open;
pub mod shell_thumb;
pub mod vault;
pub mod wake;
pub mod windowing;

pub use ifilter::Win32IFilterDocumentProvider;
pub use mount::WinVolumeMountInspector;
pub use ocr::{probe_ocr_diagnostics, OcrDiagnostics, WinRtOcrProvider};
pub use recycle::{recycle_path_recoverable, WinSiblingTrashProvider};
pub use shell_open::{
    launch_windows_executable, normalize_local_executable_path, open_file_with_default_app,
    strip_windows_verbatim_prefix,
};
pub use shell_thumb::WinShellThumbnailProvider;
pub use vault::WinCredentialVault;

// Legacy M1 stub aliases retained as type aliases for backwards compatibility with any caller.
pub type WinSecretVaultStub = WinCredentialVault;
pub type WinOcrProviderStub = WinRtOcrProvider;
pub type WinShellThumbnailStub = WinShellThumbnailProvider;
pub type WinVolumeMountInspectorStub = WinVolumeMountInspector;

/// Reads active Windows `HKCU\Software\Microsoft\Windows\CurrentVersion\Internet Settings`
/// system proxy hosts (`ProxyEnable != 0` + `ProxyServer`) so `charkle_types::net_safety`
/// permits `reqwest` to connect through the user's configured desktop HTTP/SOCKS proxy while
/// keeping strict SSRF validation on all target URLs and redirects.
#[cfg(target_os = "windows")]
#[allow(unsafe_code)]
pub fn read_windows_system_proxy_hosts() -> Vec<String> {
    use std::ffi::c_void;
    use std::mem::size_of;

    use windows::core::w;
    use windows::Win32::System::Registry::{
        RegGetValueW, HKEY_CURRENT_USER, RRF_RT_REG_DWORD, RRF_RT_REG_SZ,
    };

    const SUBKEY: windows::core::PCWSTR =
        w!("Software\\Microsoft\\Windows\\CurrentVersion\\Internet Settings");

    // SAFETY: `RegGetValueW` writes into stack-owned buffers bounded by `size` in bytes
    // and guarantees NUL-termination for `RRF_RT_REG_SZ` strings.
    unsafe {
        let mut enabled: u32 = 0;
        let mut enabled_size = size_of::<u32>() as u32;
        if RegGetValueW(
            HKEY_CURRENT_USER,
            SUBKEY,
            w!("ProxyEnable"),
            RRF_RT_REG_DWORD,
            None,
            Some((&mut enabled as *mut u32).cast::<c_void>()),
            Some(&mut enabled_size),
        )
        .is_err()
            || enabled == 0
        {
            return Vec::new();
        }

        let mut buf = [0u16; 1024];
        let mut buf_size = (buf.len() * size_of::<u16>()) as u32;
        if RegGetValueW(
            HKEY_CURRENT_USER,
            SUBKEY,
            w!("ProxyServer"),
            RRF_RT_REG_SZ,
            None,
            Some(buf.as_mut_ptr().cast::<c_void>()),
            Some(&mut buf_size),
        )
        .is_err()
        {
            return Vec::new();
        }
        let nul = buf.iter().position(|&c| c == 0).unwrap_or(buf.len());
        let raw = String::from_utf16_lossy(&buf[..nul]);
        charkle_types::net_safety::parse_windows_proxy_server_hosts(&raw)
    }
}

#[cfg(not(target_os = "windows"))]
pub fn read_windows_system_proxy_hosts() -> Vec<String> {
    Vec::new()
}
