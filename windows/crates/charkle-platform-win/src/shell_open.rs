//! System default-application file launch via Win32 `ShellExecuteExW` (`"open"`) and direct
//! Windows executable launching for verified local installers (without `powershell.exe` or
//! `\\?\` verbatim path hazards).
//!
//! Uses `SEE_MASK_FLAG_NO_UI` so missing file associations return a clean error back to Charkle
//! (allowing double-click to fall back smoothly to Quick Look instead of popping a blocking OS modal).

use std::path::{Path, PathBuf};

/// Strips Windows extended-length verbatim path prefixes (`\\?\` and `\\?\UNC\`) so Shell APIs
/// (`ShellExecuteExW`, `IFileOperation`, `explorer.exe`) and process launchers receive standard paths.
pub fn strip_windows_verbatim_prefix(path: &Path) -> PathBuf {
    let raw = path.to_string_lossy();
    if let Some(rest) = raw.strip_prefix(r"\\?\UNC\") {
        PathBuf::from(format!(r"\\{rest}"))
    } else if let Some(rest) = raw.strip_prefix(r"\\?\") {
        PathBuf::from(rest)
    } else {
        path.to_path_buf()
    }
}

/// Normalizes a canonicalized local executable path for Windows process/shell APIs:
/// - Rejects UNC / network share paths (`\\server\share`, `\\?\UNC\...`).
/// - Strips `\\?\` extended-length verbatim prefixes so `CreateProcessW` / `ShellExecuteExW`
///   and NSIS `$EXEDIR` never receive device-namespace paths.
pub fn normalize_local_executable_path(path: &Path) -> Result<PathBuf, String> {
    let raw = path.to_string_lossy();
    if raw.starts_with(r"\\?\UNC\") || (raw.starts_with(r"\\") && !raw.starts_with(r"\\?\")) {
        return Err("拒绝从网络共享路径启动安装程序。".to_string());
    }
    let normalized = strip_windows_verbatim_prefix(path);
    let norm_str = normalized.to_string_lossy();
    if norm_str.trim().is_empty() || norm_str.starts_with(r"\\") {
        return Err("无效的本地安装程序路径。".to_string());
    }
    Ok(normalized)
}

/// Quotes a single Windows command-line argument following Win32 `CommandLineToArgvW` rules.
pub fn quote_windows_cmdline_arg(arg: &str) -> String {
    if !arg.is_empty() && !arg.chars().any(|c| matches!(c, ' ' | '\t' | '"')) {
        return arg.to_string();
    }
    let mut out = String::with_capacity(arg.len() + 2);
    out.push('"');
    let mut backslashes = 0usize;
    for ch in arg.chars() {
        match ch {
            '\\' => backslashes += 1,
            '"' => {
                for _ in 0..(backslashes * 2 + 1) {
                    out.push('\\');
                }
                out.push('"');
                backslashes = 0;
            }
            _ => {
                for _ in 0..backslashes {
                    out.push('\\');
                }
                backslashes = 0;
                out.push(ch);
            }
        }
    }
    for _ in 0..(backslashes * 2) {
        out.push('\\');
    }
    out.push('"');
    out
}

/// Joins arguments into a single Win32 `lpParameters` string for `ShellExecuteExW`.
pub fn join_windows_cmdline_args(args: &[String]) -> String {
    args.iter()
        .map(|arg| quote_windows_cmdline_arg(arg))
        .collect::<Vec<_>>()
        .join(" ")
}

/// Launches a verified local Windows GUI executable directly via `CreateProcessW`
/// (`CREATE_NEW_PROCESS_GROUP`, staging directory as CWD, null stdio) with automatic
/// STA `ShellExecuteExW("runas")` fallback if Windows reports `ERROR_ELEVATION_REQUIRED` (740).
pub fn launch_windows_executable(exe_path: &Path, args: &[String]) -> Result<(), String> {
    let normalized = normalize_local_executable_path(exe_path)?;
    if !normalized.is_file() {
        return Err(format!("安装程序文件不存在：{}", normalized.display()));
    }

    #[cfg(target_os = "windows")]
    {
        win_impl::launch_executable(&normalized, args)
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = (normalized, args);
        Err("安装程序启动仅支持在 Windows 上执行".to_string())
    }
}

/// Launches `path` with its registered Windows default application via `ShellExecuteExW("open")`.
pub fn open_file_with_default_app(path: &Path) -> Result<(), String> {
    if !path.exists() {
        return Err(format!("原文件不存在：{}", path.display()));
    }

    #[cfg(target_os = "windows")]
    {
        win_impl::shell_open(path)
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = path;
        Err("默认应用打开仅支持在 Windows 上执行".to_string())
    }
}

#[cfg(target_os = "windows")]
#[allow(unsafe_code)]
mod win_impl {
    use super::*;
    use std::os::windows::ffi::OsStrExt;
    use std::os::windows::process::CommandExt;
    use std::process::Stdio;

    use windows::core::{w, PCWSTR};
    use windows::Win32::System::Com::{
        CoInitializeEx, CoUninitialize, COINIT_APARTMENTTHREADED, COINIT_DISABLE_OLE1DDE,
    };
    use windows::Win32::UI::Shell::{
        ShellExecuteExW, SEE_MASK_FLAG_NO_UI, SEE_MASK_NOASYNC, SHELLEXECUTEINFOW,
    };
    use windows::Win32::UI::WindowsAndMessaging::SW_SHOWNORMAL;

    const CREATE_NEW_PROCESS_GROUP: u32 = 0x0000_0200;
    const ERROR_ELEVATION_REQUIRED: i32 = 740;

    struct ComStaGuard(bool);

    impl Drop for ComStaGuard {
        fn drop(&mut self) {
            if self.0 {
                // SAFETY: Matches successful `CoInitializeEx` on this dedicated thread.
                unsafe {
                    CoUninitialize();
                }
            }
        }
    }

    fn encode_wide_null(s: &std::ffi::OsStr) -> Vec<u16> {
        s.encode_wide().chain(std::iter::once(0)).collect()
    }

    pub fn launch_executable(exe_path: &Path, args: &[String]) -> Result<(), String> {
        let mut cmd = std::process::Command::new(exe_path);
        cmd.args(args)
            .stdin(Stdio::null())
            .stdout(Stdio::null())
            .stderr(Stdio::null())
            .creation_flags(CREATE_NEW_PROCESS_GROUP);
        if let Some(parent) = exe_path.parent() {
            cmd.current_dir(parent);
        }

        match cmd.spawn() {
            Ok(_child) => Ok(()),
            Err(err) if err.raw_os_error() == Some(ERROR_ELEVATION_REQUIRED) => {
                shell_execute_elevated(exe_path, args)
            }
            Err(err) => Err(format!("无法启动更新安装程序：{err}")),
        }
    }

    fn shell_execute_elevated(exe_path: &Path, args: &[String]) -> Result<(), String> {
        let exe = exe_path.to_path_buf();
        let params_str = join_windows_cmdline_args(args);

        // `ShellExecuteExW` expects an STA COM apartment; spawn a dedicated short-lived thread
        // so calling from an async Tokio worker thread never collides with an MTA apartment.
        std::thread::Builder::new()
            .name("charkle-updater-shell-exec".to_string())
            .spawn(move || {
                // SAFETY: Dedicated STA thread initializes COM once and releases it via `Drop`.
                let hr = unsafe {
                    CoInitializeEx(None, COINIT_APARTMENTTHREADED | COINIT_DISABLE_OLE1DDE)
                };
                let _com_guard = ComStaGuard(hr.is_ok());

                let wide_file = encode_wide_null(exe.as_os_str());
                let wide_params: Option<Vec<u16>> = if params_str.is_empty() {
                    None
                } else {
                    Some(encode_wide_null(std::ffi::OsStr::new(&params_str)))
                };
                let wide_dir: Option<Vec<u16>> =
                    exe.parent().map(|p| encode_wide_null(p.as_os_str()));

                let mut sei = SHELLEXECUTEINFOW {
                    cbSize: std::mem::size_of::<SHELLEXECUTEINFOW>() as u32,
                    fMask: SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC,
                    lpVerb: w!("runas"),
                    lpFile: PCWSTR(wide_file.as_ptr()),
                    lpParameters: wide_params
                        .as_ref()
                        .map_or(PCWSTR::null(), |p| PCWSTR(p.as_ptr())),
                    lpDirectory: wide_dir
                        .as_ref()
                        .map_or(PCWSTR::null(), |d| PCWSTR(d.as_ptr())),
                    nShow: SW_SHOWNORMAL.0,
                    ..Default::default()
                };

                // SAFETY: All wide buffers remain alive for the entire synchronous `ShellExecuteExW` call.
                unsafe {
                    if let Err(err) = ShellExecuteExW(&mut sei) {
                        return Err(format!("请求管理员权限启动更新安装程序失败：{err}"));
                    }
                    if (sei.hInstApp.0 as isize) <= 32 {
                        return Err(format!(
                            "更新安装程序未能启动（ShellExecute 错误码 {}）",
                            sei.hInstApp.0 as isize
                        ));
                    }
                }
                Ok(())
            })
            .map_err(|err| format!("无法创建安装程序启动线程：{err}"))?
            .join()
            .map_err(|_| "更新安装程序启动线程异常中止".to_string())?
    }

    pub fn shell_open(path: &Path) -> Result<(), String> {
        let abs = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
        let normalized = strip_windows_verbatim_prefix(&abs);
        let wide_file = encode_wide_null(normalized.as_os_str());
        let wide_dir: Option<Vec<u16>> =
            normalized.parent().map(|p| encode_wide_null(p.as_os_str()));

        let mut sei = SHELLEXECUTEINFOW {
            cbSize: std::mem::size_of::<SHELLEXECUTEINFOW>() as u32,
            fMask: SEE_MASK_FLAG_NO_UI | SEE_MASK_NOASYNC,
            lpVerb: w!("open"),
            lpFile: PCWSTR(wide_file.as_ptr()),
            lpDirectory: wide_dir
                .as_ref()
                .map_or(PCWSTR::null(), |d| PCWSTR(d.as_ptr())),
            nShow: SW_SHOWNORMAL.0,
            ..Default::default()
        };

        // SAFETY: `wide_file` and `wide_dir` remain alive for the entire synchronous `ShellExecuteExW` call.
        unsafe {
            if let Err(err) = ShellExecuteExW(&mut sei) {
                return Err(format!("无法用默认应用打开文件：{err}"));
            }
            if (sei.hInstApp.0 as isize) <= 32 {
                return Err(format!(
                    "未找到可用的关联应用（错误码 {}）",
                    sei.hInstApp.0 as isize
                ));
            }
        }
        Ok(())
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn strips_verbatim_and_unc_prefixes() {
        assert_eq!(
            strip_windows_verbatim_prefix(Path::new(r"\\?\C:\Temp\Demo\Doc.docx")),
            PathBuf::from(r"C:\Temp\Demo\Doc.docx")
        );
        assert_eq!(
            strip_windows_verbatim_prefix(Path::new(r"\\?\UNC\nas\share\Doc.docx")),
            PathBuf::from(r"\\nas\share\Doc.docx")
        );
        assert_eq!(
            strip_windows_verbatim_prefix(Path::new(r"C:\Temp\a.png")),
            PathBuf::from(r"C:\Temp\a.png")
        );
    }

    #[test]
    fn normalizes_local_executable_paths_and_rejects_unc() {
        assert_eq!(
            normalize_local_executable_path(Path::new(
                r"\\?\C:\Temp\小明\charkle-updater\update-1\Charkle_1.7.0_x64-setup.exe"
            ))
            .unwrap(),
            PathBuf::from(r"C:\Temp\小明\charkle-updater\update-1\Charkle_1.7.0_x64-setup.exe")
        );
        assert_eq!(
            normalize_local_executable_path(Path::new(
                r"D:\Apps\O'Brien & Co\Temp\Charkle_1.7.0_x64-setup.exe"
            ))
            .unwrap(),
            PathBuf::from(r"D:\Apps\O'Brien & Co\Temp\Charkle_1.7.0_x64-setup.exe")
        );
        assert!(normalize_local_executable_path(Path::new(
            r"\\?\UNC\server\share\Charkle_1.7.0_x64-setup.exe"
        ))
        .is_err());
        assert!(normalize_local_executable_path(Path::new(
            r"\\server\share\Charkle_1.7.0_x64-setup.exe"
        ))
        .is_err());
        assert!(normalize_local_executable_path(Path::new("")).is_err());
    }

    #[test]
    fn quotes_windows_cmdline_args_accurately() {
        let args = vec![
            "/P".to_string(),
            "/UPDATE".to_string(),
            "/R".to_string(),
            "/WAITPID=4242".to_string(),
        ];
        assert_eq!(
            join_windows_cmdline_args(&args),
            "/P /UPDATE /R /WAITPID=4242"
        );
        assert_eq!(
            quote_windows_cmdline_arg(r#"hello "world"\"#),
            r#""hello \"world\"\\""#
        );
    }
}
