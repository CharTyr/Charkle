//! Native Windows OLE outbound file drag (`DoDragDrop` + Shell `IDataObject` / `CF_HDROP`
//! + Composite async virtual-file `IDataObject` (`CFSTR_FILEDESCRIPTORW` / `CFSTR_FILECONTENTS` /
//!   `IDataObjectAsyncCapability`) + hover-safe delayed `CF_HDROP` + `IDragSourceHelper` preview).
//!
//! CRITICAL WIN32 INVARIANTS:
//! 1. `DoDragDrop` MUST run on the application's Win32 UI STA thread (the same thread that owns
//!    the Tauri HWND), NEVER on a detached background `std::thread::spawn` (a detached thread has
//!    no foreground authority, fails `SetCapture`, and deadlocks inside its modal `GetMessage` loop).
//! 2. Because `WM_LBUTTONDOWN` is processed in WebView2's child process (`msedgewebview2.exe`)
//!    and the Top-Edge Drop Shelf uses `WS_EX_NOACTIVATE`, we promote the source HWND to foreground
//!    ONLY for shelf drags or when our window is already foreground (never stealing Alt+Tab /
//!    Win+Tab Task Switcher), detaching `AttachThreadInput` BEFORE `DoDragDrop`, and querying
//!    hardware button state with `GetAsyncKeyState` inside `QueryContinueDrag`.
//! 3. When dragging cloud-only originals:
//!    - `IEnumFORMATETC` lists `CFSTR_FILEDESCRIPTORW` + `CFSTR_FILECONTENTS` BEFORE `CF_HDROP`
//!      with `IDataObjectAsyncCapability` enabled (`VARIANT_TRUE`), so Explorer copies virtual
//!      streams on its background worker thread with native progress UI and zero UI stall.
//!    - `GetData(CF_HDROP)` NEVER blocks while `is_primary_mouse_down()` is true (hover probe).
//!    - After release (`!is_primary_mouse_down()`), `GetData(CF_HDROP)` shares ONE 45-second
//!      deadline per drag session with a nested pump depth counter and a safe STA slice pump
//!      (`MsgWaitForMultipleObjectsEx` processing sent/paint/timer/COM messages while filtering out
//!      new mouse/keyboard input), and NEVER substitutes thumbnails for missing originals.

#![allow(unsafe_code)]

use std::collections::HashSet;
use std::path::{Path, PathBuf};
use std::sync::atomic::{AtomicBool, AtomicUsize, Ordering};
use std::sync::{Arc, Mutex};
use std::time::{Duration, Instant};

use charkle_types::models::core::windows_disk_storage_file_name;
use serde::{Deserialize, Serialize};
use uuid::Uuid;

/// Shared drop-time deadline for waiting on delayed `CF_HDROP` resolution after mouse release.
pub const DEFAULT_HDROP_DROP_TIMEOUT: Duration = Duration::from_secs(45);

/// Maximum STA pump slice duration while waiting on drop-time `CF_HDROP` downloads.
pub const STA_PUMP_SLICE_MAX: Duration = Duration::from_millis(50);

static OUTBOUND_DRAG_IN_PROGRESS: AtomicBool = AtomicBool::new(false);

/// Returns `true` while a native Win32 OLE `DoDragDrop` initiated by Charkle is currently running.
pub fn is_outbound_drag_in_progress() -> bool {
    OUTBOUND_DRAG_IN_PROGRESS.load(Ordering::SeqCst)
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum DragOutOutcome {
    Copied,
    Moved,
    Linked,
    Cancelled,
}

/// Ordered clipboard formats advertised by the composite cloud-capable `IDataObject`.
/// Virtual file formats MUST precede `CF_HDROP` so Windows Explorer selects asynchronous
/// `CFSTR_FILECONTENTS` (`TYMED_ISTREAM`) streaming instead of blocking drop-time `CF_HDROP`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum CompositeFormatKind {
    FileGroupDescriptorW,
    FileContents,
    PreferredDropEffect,
    HDrop,
}

pub const COMPOSITE_FORMAT_ORDER: [CompositeFormatKind; 4] = [
    CompositeFormatKind::FileGroupDescriptorW,
    CompositeFormatKind::FileContents,
    CompositeFormatKind::PreferredDropEffect,
    CompositeFormatKind::HDrop,
];

/// Single item in an outbound drag batch (either already cached on disk or downloading from cloud).
#[derive(Debug, Clone)]
pub struct OutboundDragItem {
    pub asset_id: Uuid,
    /// Original display/storage file name; sanitized to a flat Win32 filename for virtual descriptors.
    pub file_name: String,
    /// Known file size in bytes (`0` when unknown).
    pub file_size_bytes: u64,
    /// Local original path if already cached on disk before drag start; `None` for cloud-only items.
    pub cached_path: Option<PathBuf>,
}

/// Terminal delivery outcome reported per cloud item so the app can emit `dragIncompleteToast`.
#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(tag = "kind", content = "detail", rename_all = "camelCase")]
pub enum OutboundItemOutcome {
    WriteFailed(String),
    SavedWithDifferentName(String),
    Delivered,
    Failed,
    TimedOut,
    Cancelled,
}

/// Live readiness snapshot for a cloud-only item during an outbound drag session.
#[derive(Debug, Clone, PartialEq, Eq)]
pub enum OutboundResolveState {
    Pending,
    Ready(PathBuf),
    Failed(String),
    Cancelled,
}

/// Decoupled resolver seam implemented by `src-tauri`'s `OriginalDownloadCenter` so
/// `charkle-platform-win` stays free of `charkle-core` and Tauri dependencies.
pub trait OutboundCloudResolver: Send + Sync + 'static {
    /// Non-blocking snapshot probe (safe during hover and fast paths).
    fn poll_item(&self, asset_id: Uuid) -> OutboundResolveState;
    /// Blocks a background worker thread (e.g. Explorer's async `IStream::Read`) until the item
    /// resolves to `Ready`, `Failed`, or `Cancelled`.
    fn wait_item_blocking(&self, asset_id: Uuid) -> OutboundResolveState;
    /// Returns `true` when every cloud item in the drag batch has settled (ready/failed/cancelled).
    fn all_settled(&self) -> bool;
    /// Waits up to `timeout` for any item in this drag batch to change state.
    fn wait_any_change(&self, timeout: Duration);
    /// Marks an item as requested by the drop target (`CFSTR_FILECONTENTS` or drop-time `CF_HDROP`).
    fn mark_requested(&self, asset_id: Uuid);
    fn begin_delivery(&self, asset_id: Uuid) {
        self.mark_requested(asset_id);
    }
    fn end_delivery(&self, asset_id: Uuid, outcome: OutboundItemOutcome) {
        self.record_outcome(asset_id, outcome);
    }
    /// Records the delivery outcome for an item (drives `dragIncompleteToast`).
    fn record_outcome(&self, asset_id: Uuid, outcome: OutboundItemOutcome);
}

/// Sanitizes and deduplicates virtual filenames for `FILEGROUPDESCRIPTORW`:
/// - Flattens any path separators, removes illegal Win32 characters & reserved DOS names
/// - Truncates safely to `<= 220` UTF-16 code units (well below `FILEDESCRIPTORW.cFileName[260]`)
/// - Appends ` 2`, ` 3`, ... before the extension when two items in the same drag share a name.
pub fn sanitize_and_deduplicate_virtual_names(items: &[OutboundDragItem]) -> Vec<String> {
    let mut seen_lower: HashSet<String> = HashSet::with_capacity(items.len());
    let mut out = Vec::with_capacity(items.len());
    for item in items {
        let base_leaf = Path::new(&item.file_name)
            .file_name()
            .and_then(|n| n.to_str())
            .unwrap_or(&item.file_name);
        let sanitized = windows_disk_storage_file_name(base_leaf, 210);
        let candidate_key = sanitized.to_ascii_lowercase();
        if seen_lower.insert(candidate_key) {
            out.push(sanitized);
            continue;
        }
        let (stem, ext_suffix) = split_filename_parts(&sanitized);
        let mut attempt = 2usize;
        loop {
            let suffix = format!(" {attempt}{ext_suffix}");
            let max_stem = 210usize.saturating_sub(suffix.len());
            let mut truncated = String::new();
            for ch in stem.chars() {
                if truncated.len() + ch.len_utf8() > max_stem {
                    break;
                }
                truncated.push(ch);
            }
            let next_name = if truncated.is_empty() {
                format!("Original{suffix}")
            } else {
                format!("{truncated}{suffix}")
            };
            if seen_lower.insert(next_name.to_ascii_lowercase()) {
                out.push(next_name);
                break;
            }
            attempt += 1;
        }
    }
    out
}

fn split_filename_parts(name: &str) -> (&str, &str) {
    if let Some(dot) = name.rfind('.') {
        if dot > 0 {
            let ext = &name[dot + 1..];
            if !ext.is_empty() && ext.len() <= 16 && ext.bytes().all(|b| b.is_ascii_alphanumeric())
            {
                return (&name[..dot], &name[dot..]);
            }
        }
    }
    (name, "")
}

/// Error variants returned by `CompositeHdropCoordinator::resolve_hdrop`.
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum HdropResolveError {
    /// Mouse button is still held down (hover probe) and at least one cloud item is not yet ready.
    HoverPending,
    /// Drop completed/timed out with zero real original files available (never returns thumbnails).
    Unavailable,
}

/// Stateful coordinator governing hover-safe + drop-time delayed `CF_HDROP` resolution for
/// a single composite drag session.
///
/// Extracted outside `#[cfg(target_os = "windows")]` so hover zero-blocking, drop-time shared
/// 45s deadline, re-entrancy guarding, and zero-thumbnail fallback are exhaustively unit-tested
/// on every platform.
pub struct CompositeHdropCoordinator {
    items: Vec<OutboundDragItem>,
    resolver: Arc<dyn OutboundCloudResolver>,
    drop_timeout: Duration,
    shared_deadline: Mutex<Option<Instant>>,
    pump_depth: AtomicUsize,
}

impl CompositeHdropCoordinator {
    pub fn new(
        items: Vec<OutboundDragItem>,
        resolver: Arc<dyn OutboundCloudResolver>,
        drop_timeout: Duration,
    ) -> Self {
        Self {
            items,
            resolver,
            drop_timeout,
            shared_deadline: Mutex::new(None),
            pump_depth: AtomicUsize::new(0),
        }
    }

    pub fn is_pumping(&self) -> bool {
        self.pump_depth.load(Ordering::SeqCst) > 0
    }

    /// Resolves `CF_HDROP` paths according to hover vs drop semantics:
    /// - Hover (`is_primary_mouse_down() == true`): NEVER blocks. Succeeds immediately ONLY if
    ///   every item in the batch is already locally available; otherwise returns `HoverPending`.
    /// - Drop (`is_primary_mouse_down() == false`): marks cloud items requested, allows nested
    ///   requests and waits up to ONE shared deadline (`drop_timeout`, default 45s) via
    ///   `pump_slice(slice)`, and returns ONLY real original file paths (never thumbnails).
    pub fn resolve_hdrop<M, P>(
        &self,
        is_primary_mouse_down: M,
        mut pump_slice: P,
    ) -> Result<Vec<PathBuf>, HdropResolveError>
    where
        M: Fn() -> bool,
        P: FnMut(Duration),
    {
        // Fast hover check: NEVER block while the primary mouse button is still pressed.
        if is_primary_mouse_down() {
            let mut ready = Vec::with_capacity(self.items.len());
            for item in &self.items {
                if let Some(ref local) = item.cached_path {
                    if local.is_file() {
                        ready.push(local.clone());
                        continue;
                    }
                }
                match self.resolver.poll_item(item.asset_id) {
                    OutboundResolveState::Ready(path) if path.is_file() => ready.push(path),
                    _ => return Err(HdropResolveError::HoverPending),
                }
            }
            return if ready.is_empty() {
                Err(HdropResolveError::Unavailable)
            } else {
                Ok(ready)
            };
        }

        // A nested GetData during message dispatch belongs to this same drop.
        self.pump_depth.fetch_add(1, Ordering::SeqCst);
        struct PumpGuard<'a>(&'a AtomicUsize);
        impl Drop for PumpGuard<'_> {
            fn drop(&mut self) {
                self.0.fetch_sub(1, Ordering::SeqCst);
            }
        }
        let _pump_guard = PumpGuard(&self.pump_depth);

        for item in &self.items {
            if item.cached_path.is_none() {
                self.resolver.begin_delivery(item.asset_id);
            }
        }

        let deadline = {
            let mut slot = self
                .shared_deadline
                .lock()
                .unwrap_or_else(|e| e.into_inner());
            *slot.get_or_insert_with(|| Instant::now() + self.drop_timeout)
        };

        while !self.resolver.all_settled() {
            let now = Instant::now();
            if now >= deadline {
                break;
            }
            let remaining = deadline.saturating_duration_since(now);
            let slice = remaining.min(STA_PUMP_SLICE_MAX);
            pump_slice(slice);
        }

        let mut resolved_paths = Vec::with_capacity(self.items.len());
        for item in &self.items {
            if let Some(ref local) = item.cached_path {
                if local.is_file() {
                    resolved_paths.push(local.clone());
                }
                continue;
            }
            let outcome = match self.resolver.poll_item(item.asset_id) {
                OutboundResolveState::Ready(path) if path.is_file() => {
                    resolved_paths.push(path);
                    OutboundItemOutcome::Delivered
                }
                OutboundResolveState::Ready(_) => {
                    OutboundItemOutcome::WriteFailed("已下载的原文件不可用".into())
                }
                OutboundResolveState::Failed(_) => OutboundItemOutcome::Failed,
                OutboundResolveState::Cancelled => OutboundItemOutcome::Cancelled,
                OutboundResolveState::Pending => OutboundItemOutcome::TimedOut,
            };
            self.resolver.end_delivery(item.asset_id, outcome);
        }

        if resolved_paths.is_empty() {
            Err(HdropResolveError::Unavailable)
        } else {
            Ok(resolved_paths)
        }
    }
}

/// Serializes one or more file paths into an exact Win32 `DROPFILES` UTF-16LE binary buffer
/// (`CF_HDROP` format: 20-byte `DROPFILES` header + NUL-separated UTF-16 paths + extra NUL).
pub fn build_hdrop_bytes(paths: &[PathBuf]) -> Vec<u8> {
    const DROPFILES_HEADER_BYTES: usize = 20;
    let mut out = Vec::with_capacity(DROPFILES_HEADER_BYTES + paths.len() * 64);
    // pFiles: u32 = 20
    out.extend_from_slice(&(DROPFILES_HEADER_BYTES as u32).to_le_bytes());
    // pt.x: i32 = 0, pt.y: i32 = 0
    out.extend_from_slice(&0i32.to_le_bytes());
    out.extend_from_slice(&0i32.to_le_bytes());
    // fNC: BOOL = 0
    out.extend_from_slice(&0i32.to_le_bytes());
    // fWide: BOOL = 1 (Unicode UTF-16)
    out.extend_from_slice(&1i32.to_le_bytes());

    for path in paths {
        for unit in path.to_string_lossy().encode_utf16() {
            out.extend_from_slice(&unit.to_le_bytes());
        }
        out.extend_from_slice(&0u16.to_le_bytes());
    }
    // Double NUL terminator
    out.extend_from_slice(&0u16.to_le_bytes());
    out
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub struct PredecodedDragPreview {
    pub width: u32,
    pub height: u32,
    pub rgba: Vec<u8>,
}

/// Decodes and resizes an optional drag preview thumbnail (`<= 112px`) into raw RGBA pixels.
/// Safe and recommended to run on a background blocking thread (`tokio::task::spawn_blocking`)
/// BEFORE entering `app.run_on_main_thread(...)` so `DoDragDrop` setup never stalls the Win32 UI thread.
pub fn decode_drag_preview_thumbnail(path: &Path) -> Option<PredecodedDragPreview> {
    const MAX_PREVIEW_SOURCE_BYTES: u64 = 8 * 1024 * 1024;
    let meta = std::fs::metadata(path).ok()?;
    if !meta.is_file() || meta.len() == 0 || meta.len() > MAX_PREVIEW_SOURCE_BYTES {
        return None;
    }
    let img = image::open(path).ok()?;
    let thumb = img.thumbnail(112, 112).to_rgba8();
    let (width, height) = thumb.dimensions();
    if width == 0 || height == 0 {
        return None;
    }
    Some(PredecodedDragPreview {
        width,
        height,
        rgba: thumb.into_raw(),
    })
}

/// Executes a synchronous Win32 OLE `DoDragDrop` directly on the caller's UI STA thread using
/// an already-decoded RGBA preview thumbnail (fast Shell path for all-local cached originals).
/// MUST be invoked inside `app.run_on_main_thread(...)` from Tauri!
pub fn run_outbound_file_drag_with_preview_on_ui_thread(
    paths: &[PathBuf],
    preview: Option<&PredecodedDragPreview>,
    source_hwnd: isize,
    is_shelf_window: bool,
) -> Result<DragOutOutcome, String> {
    let existing: Vec<PathBuf> = paths.iter().filter(|p| p.is_file()).cloned().collect();
    if existing.is_empty() {
        return Err("所选素材尚未缓存在本地磁盘，无法拖出到外部应用".to_string());
    }
    #[cfg(target_os = "windows")]
    {
        win_ole::run_local_fast_path(&existing, preview, source_hwnd, is_shelf_window)
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = (preview, source_hwnd, is_shelf_window);
        Ok(DragOutOutcome::Cancelled)
    }
}

/// Executes a synchronous Win32 OLE `DoDragDrop` directly on the caller's UI STA thread for
/// batches that may contain cloud-only originals:
/// - If every item already has a cached local file, uses the `< 5ms` Shell `IShellItemArray` fast path.
/// - Otherwise constructs a composite `IDataObject` + `IDataObjectAsyncCapability` exposing
///   `CFSTR_FILEDESCRIPTORW` + `CFSTR_FILECONTENTS` (`TYMED_ISTREAM`) first and hover-safe
///   delayed `CF_HDROP` second.
pub fn run_outbound_composite_drag_on_ui_thread(
    items: Vec<OutboundDragItem>,
    resolver: Option<Arc<dyn OutboundCloudResolver>>,
    preview: Option<&PredecodedDragPreview>,
    source_hwnd: isize,
    is_shelf_window: bool,
) -> Result<DragOutOutcome, String> {
    if items.is_empty() {
        return Err("没有可拖出的素材原文件".to_string());
    }
    let all_local = items
        .iter()
        .all(|item| item.cached_path.as_ref().is_some_and(|p| p.is_file()));
    if all_local {
        let local_paths: Vec<PathBuf> = items
            .into_iter()
            .filter_map(|item| item.cached_path)
            .collect();
        return run_outbound_file_drag_with_preview_on_ui_thread(
            &local_paths,
            preview,
            source_hwnd,
            is_shelf_window,
        );
    }

    let Some(resolver) = resolver else {
        return Err("所选素材尚未缓存在本地磁盘，无法拖出到外部应用".to_string());
    };

    #[cfg(target_os = "windows")]
    {
        win_ole::run_composite_cloud_path(items, resolver, preview, source_hwnd, is_shelf_window)
    }
    #[cfg(not(target_os = "windows"))]
    {
        let _ = (items, resolver, preview, source_hwnd, is_shelf_window);
        Ok(DragOutOutcome::Cancelled)
    }
}

/// Executes a synchronous Win32 OLE `DoDragDrop` directly on the caller's UI STA thread.
/// MUST be invoked inside `app.run_on_main_thread(...)` from Tauri!
pub fn run_outbound_file_drag_on_ui_thread(
    paths: &[PathBuf],
    preview_image_path: Option<&Path>,
    source_hwnd: isize,
    is_shelf_window: bool,
) -> Result<DragOutOutcome, String> {
    let preview = preview_image_path
        .or_else(|| paths.first().map(PathBuf::as_path))
        .and_then(decode_drag_preview_thumbnail);
    run_outbound_file_drag_with_preview_on_ui_thread(
        paths,
        preview.as_ref(),
        source_hwnd,
        is_shelf_window,
    )
}

/// Backward-compatible helper (prefer `run_outbound_file_drag_on_ui_thread` from Tauri UI thread).
pub async fn start_outbound_file_drag(paths: Vec<PathBuf>) -> Result<DragOutOutcome, String> {
    let existing: Vec<PathBuf> = paths.into_iter().filter(|p| p.is_file()).collect();
    if existing.is_empty() {
        return Err("No cached local files available for outbound drag".to_string());
    }
    run_outbound_file_drag_on_ui_thread(&existing, None, 0, false)
}

#[cfg(target_os = "windows")]
fn normalize_shell_path(path: &Path) -> PathBuf {
    let abs = std::fs::canonicalize(path).unwrap_or_else(|_| path.to_path_buf());
    let s = abs.to_string_lossy();
    if let Some(stripped) = s.strip_prefix(r"\\?\UNC\") {
        PathBuf::from(format!(r"\\{stripped}"))
    } else if let Some(stripped) = s.strip_prefix(r"\\?\") {
        PathBuf::from(stripped)
    } else {
        abs
    }
}

#[cfg(target_os = "windows")]
mod win_ole {
    use super::*;
    use crate::shelf_win::{
        get_shelf_allow_activate, set_shelf_allow_activate, set_shelf_outbound_dragging,
    };
    use std::ffi::c_void;
    use std::fs::File;
    use std::io::{Read, Seek, SeekFrom};
    use std::mem::ManuallyDrop;
    use std::sync::atomic::AtomicUsize;
    use windows::core::{implement, Error, Ref, BOOL, HRESULT, PCWSTR, PWSTR};
    use windows::Win32::Foundation::{
        GlobalFree, COLORREF, DATA_S_SAMEFORMATETC, DRAGDROP_S_CANCEL, DRAGDROP_S_DROP,
        DRAGDROP_S_USEDEFAULTCURSORS, DV_E_FORMATETC, ERROR_CANCELLED, E_FAIL, E_INVALIDARG,
        E_NOTIMPL, E_OUTOFMEMORY, HGLOBAL, HWND, LPARAM, OLE_E_ADVISENOTSUPPORTED, POINT, SIZE,
        STG_E_READFAULT, S_FALSE, S_OK, WPARAM,
    };
    use windows::Win32::Graphics::Gdi::{
        CreateDIBSection, DeleteObject, BITMAPINFO, BITMAPINFOHEADER, BI_RGB, DIB_RGB_COLORS,
    };
    use windows::Win32::Storage::FileSystem::FILE_ATTRIBUTE_NORMAL;
    use windows::Win32::System::Com::{
        CoCreateInstance, CoTaskMemAlloc, IAdviseSink, IBindCtx, IDataObject, IDataObject_Impl,
        IEnumFORMATETC, IEnumFORMATETC_Impl, IEnumSTATDATA, ISequentialStream_Impl, IStream,
        IStream_Impl, CLSCTX_INPROC_SERVER, DATADIR_GET, DVASPECT_CONTENT, FORMATETC, LOCKTYPE,
        STATFLAG, STATFLAG_NONAME, STATSTG, STGC, STGMEDIUM, STGMEDIUM_0, STGTY_STREAM,
        STREAM_SEEK, STREAM_SEEK_CUR, STREAM_SEEK_END, STREAM_SEEK_SET, TYMED_HGLOBAL,
        TYMED_ISTREAM,
    };
    use windows::Win32::System::DataExchange::RegisterClipboardFormatW;
    use windows::Win32::System::Memory::{
        GlobalAlloc, GlobalLock, GlobalSize, GlobalUnlock, GMEM_MOVEABLE,
    };
    use windows::Win32::System::Ole::{
        DoDragDrop, IDropSource, IDropSource_Impl, OleInitialize, OleUninitialize,
        ReleaseStgMedium, CF_HDROP, DROPEFFECT, DROPEFFECT_COPY, DROPEFFECT_LINK, DROPEFFECT_MOVE,
    };
    use windows::Win32::System::SystemServices::MODIFIERKEYS_FLAGS;
    use windows::Win32::System::Threading::{AttachThreadInput, GetCurrentThreadId};
    use windows::Win32::UI::Input::KeyboardAndMouse::{
        GetAsyncKeyState, ReleaseCapture, VK_ESCAPE, VK_LBUTTON, VK_RBUTTON,
    };
    use windows::Win32::UI::Shell::Common::ITEMIDLIST;
    use windows::Win32::UI::Shell::{
        BHID_DataObject, CLSID_DragDropHelper, IDataObjectAsyncCapability,
        IDataObjectAsyncCapability_Impl, IDragSourceHelper, ILCreateFromPathW, ILFree,
        IShellItemArray, SHCreateShellItemArrayFromIDLists, CFSTR_FILECONTENTS,
        CFSTR_FILEDESCRIPTORW, CFSTR_PREFERREDDROPEFFECT, FD_ATTRIBUTES, FD_FILESIZE,
        FD_PROGRESSUI, FD_UNICODE, FILEDESCRIPTORW, SHDRAGIMAGE,
    };
    use windows::Win32::UI::WindowsAndMessaging::{
        DispatchMessageW, EnumChildWindows, GetForegroundWindow, GetSystemMetrics,
        GetWindowLongPtrW, GetWindowThreadProcessId, IsWindow, MsgWaitForMultipleObjectsEx,
        PeekMessageW, PostMessageW, SetForegroundWindow, SetWindowLongPtrW, TranslateMessage,
        GWL_EXSTYLE, MSG, MSG_WAIT_FOR_MULTIPLE_OBJECTS_EX_FLAGS, PM_NOREMOVE, PM_REMOVE, QS_PAINT,
        QS_POSTMESSAGE, QS_SENDMESSAGE, QS_TIMER, SM_SWAPBUTTON, WM_CANCELMODE, WM_PAINT, WM_TIMER,
        WM_USER, WS_EX_NOACTIVATE,
    };

    const VARIANT_TRUE_BOOL: BOOL = BOOL(-1);
    const VARIANT_FALSE_BOOL: BOOL = BOOL(0);

    fn primary_mouse_vk() -> i32 {
        // SAFETY: Stateless Win32 query.
        if unsafe { GetSystemMetrics(SM_SWAPBUTTON) } != 0 {
            VK_RBUTTON.0 as i32
        } else {
            VK_LBUTTON.0 as i32
        }
    }

    pub(super) fn is_primary_mouse_down() -> bool {
        let vk = primary_mouse_vk();
        // SAFETY: Stateless hardware key probe.
        ((unsafe { GetAsyncKeyState(vk) } as u16) & 0x8000) != 0
    }

    /// Safe STA pump slice during drop-time `CF_HDROP` wait:
    /// processes cross-thread COM `SendMessage`, `WM_PAINT`, `WM_TIMER`, and `WM_USER..=0xFFFF`
    /// (WebView2/Tauri dispatch so the Download Activity Panel stays live) while explicitly
    /// leaving keyboard and mouse input messages queued so no nested drags or clicks can fire.
    fn pump_sta_slice_win32(slice: Duration, resolver: &dyn OutboundCloudResolver) {
        let ms = slice.as_millis().clamp(1, 50) as u32;
        // SAFETY: Standard Win32 message-queue wait & selective PeekMessageW on UI STA thread.
        unsafe {
            let _ = MsgWaitForMultipleObjectsEx(
                None,
                ms.min(16),
                QS_SENDMESSAGE | QS_PAINT | QS_TIMER | QS_POSTMESSAGE,
                MSG_WAIT_FOR_MULTIPLE_OBJECTS_EX_FLAGS(0),
            );
            let mut msg = MSG::default();
            // Dispatch any pending cross-thread sent messages without removing queued input.
            let _ = PeekMessageW(&mut msg, None, 0, 0, PM_NOREMOVE);

            // Pump only safe non-input ranges (WM_PAINT, WM_TIMER, and WM_USER..=0xFFFF).
            let safe_ranges = [
                (WM_PAINT, WM_PAINT),
                (WM_TIMER, WM_TIMER),
                (WM_USER, 0xFFFF),
            ];
            let mut processed = 0usize;
            for (min_msg, max_msg) in safe_ranges {
                while processed < 64
                    && PeekMessageW(&mut msg, None, min_msg, max_msg, PM_REMOVE).as_bool()
                {
                    let _ = TranslateMessage(&msg);
                    let _ = DispatchMessageW(&msg);
                    processed += 1;
                }
            }
        }
        if !resolver.all_settled() {
            resolver.wait_any_change(Duration::from_millis(8));
        }
    }

    struct OleGuard(bool);

    impl Drop for OleGuard {
        fn drop(&mut self) {
            if self.0 {
                // SAFETY: Pairs with our own `OleInitialize` call.
                unsafe {
                    OleUninitialize();
                }
            }
        }
    }

    struct OutboundDragActiveGuard;

    impl Drop for OutboundDragActiveGuard {
        fn drop(&mut self) {
            OUTBOUND_DRAG_IN_PROGRESS.store(false, Ordering::SeqCst);
        }
    }

    struct ShelfDragGuard {
        hwnd_raw: isize,
        orig_ex_style: Option<isize>,
        orig_allow_activate: bool,
        is_shelf: bool,
    }

    impl Drop for ShelfDragGuard {
        fn drop(&mut self) {
            if !self.is_shelf || self.hwnd_raw == 0 {
                return;
            }
            set_shelf_outbound_dragging(self.hwnd_raw, false);
            set_shelf_allow_activate(self.hwnd_raw, self.orig_allow_activate);
            if let Some(orig) = self.orig_ex_style {
                let hwnd = HWND(self.hwnd_raw as *mut c_void);
                // SAFETY: Restoring original WS_EX_NOACTIVATE style on our own shelf HWND.
                unsafe {
                    let _ = SetWindowLongPtrW(hwnd, GWL_EXSTYLE, orig);
                }
            }
        }
    }

    struct PidlList(Vec<*mut ITEMIDLIST>);

    impl Drop for PidlList {
        fn drop(&mut self) {
            for pidl in self.0.drain(..) {
                if !pidl.is_null() {
                    // SAFETY: Each pointer came from `ILCreateFromPathW`.
                    unsafe {
                        ILFree(Some(pidl.cast_const()));
                    }
                }
            }
        }
    }

    fn alloc_hglobal_bytes(bytes: &[u8]) -> Result<HGLOBAL, HRESULT> {
        // SAFETY: Allocates movable HGLOBAL of `bytes.len()` and copies bytes before unlocking.
        unsafe {
            let hmem = GlobalAlloc(GMEM_MOVEABLE, bytes.len().max(1)).map_err(|_| E_OUTOFMEMORY)?;
            let ptr = GlobalLock(hmem);
            if ptr.is_null() {
                let _ = GlobalFree(Some(hmem));
                return Err(E_OUTOFMEMORY);
            }
            if !bytes.is_empty() {
                std::ptr::copy_nonoverlapping(bytes.as_ptr(), ptr.cast::<u8>(), bytes.len());
            }
            let _ = GlobalUnlock(hmem);
            Ok(hmem)
        }
    }

    fn clone_hglobal(src: HGLOBAL) -> Result<HGLOBAL, HRESULT> {
        // SAFETY: Reads source HGLOBAL size and duplicates its bytes into a fresh movable HGLOBAL.
        unsafe {
            let size = GlobalSize(src);
            let hmem = GlobalAlloc(GMEM_MOVEABLE, size.max(1)).map_err(|_| E_OUTOFMEMORY)?;
            let src_ptr = GlobalLock(src);
            if src_ptr.is_null() {
                let _ = GlobalFree(Some(hmem));
                return Err(E_FAIL);
            }
            let dst_ptr = GlobalLock(hmem);
            if dst_ptr.is_null() {
                let _ = GlobalUnlock(src);
                let _ = GlobalFree(Some(hmem));
                return Err(E_OUTOFMEMORY);
            }
            if size > 0 {
                std::ptr::copy_nonoverlapping(src_ptr.cast::<u8>(), dst_ptr.cast::<u8>(), size);
            }
            let _ = GlobalUnlock(hmem);
            let _ = GlobalUnlock(src);
            Ok(hmem)
        }
    }

    fn make_hglobal_medium(hmem: HGLOBAL) -> STGMEDIUM {
        STGMEDIUM {
            tymed: TYMED_HGLOBAL.0 as u32,
            u: STGMEDIUM_0 { hGlobal: hmem },
            pUnkForRelease: ManuallyDrop::new(None),
        }
    }

    fn make_istream_medium(stream: IStream) -> STGMEDIUM {
        STGMEDIUM {
            tymed: TYMED_ISTREAM.0 as u32,
            u: STGMEDIUM_0 {
                pstm: ManuallyDrop::new(Some(stream)),
            },
            pUnkForRelease: ManuallyDrop::new(None),
        }
    }

    /// Builds an exact Win32 `FILEGROUPDESCRIPTORW` binary payload for `items` + `virtual_names`.
    fn build_file_group_descriptor_w_bytes(
        items: &[OutboundDragItem],
        virtual_names: &[String],
    ) -> Vec<u8> {
        let count = items.len();
        let entry_size = std::mem::size_of::<FILEDESCRIPTORW>();
        let mut buf = vec![0u8; 4 + count * entry_size];
        buf[0..4].copy_from_slice(&(count as u32).to_le_bytes());

        for (idx, (item, name)) in items.iter().zip(virtual_names.iter()).enumerate() {
            let mut fd = FILEDESCRIPTORW::default();
            let mut flags =
                (FD_UNICODE.0 as u32) | (FD_ATTRIBUTES.0 as u32) | (FD_PROGRESSUI.0 as u32);
            let size = item
                .cached_path
                .as_ref()
                .and_then(|p| std::fs::metadata(p).ok().map(|m| m.len()))
                .unwrap_or(item.file_size_bytes);
            if size > 0 {
                flags |= FD_FILESIZE.0 as u32;
                fd.nFileSizeHigh = (size >> 32) as u32;
                fd.nFileSizeLow = (size & 0xFFFF_FFFF) as u32;
            }
            fd.dwFlags = flags;
            fd.dwFileAttributes = FILE_ATTRIBUTE_NORMAL.0;

            let mut name_buf = [0u16; 260];
            for (slot, unit) in name_buf.iter_mut().take(259).zip(name.encode_utf16()) {
                *slot = unit;
            }
            fd.cFileName = name_buf;

            let offset = 4 + idx * entry_size;
            // SAFETY: `buf` has exact capacity `4 + count * entry_size`; `write_unaligned`
            // safely writes packed `FILEDESCRIPTORW` bytes without alignment assumptions.
            unsafe {
                std::ptr::write_unaligned(
                    buf.as_mut_ptr().add(offset).cast::<FILEDESCRIPTORW>(),
                    fd,
                );
            }
        }
        buf
    }

    enum LazyStreamState {
        Unopened,
        Opened(File),
        Terminal(HRESULT),
    }

    /// Background-thread-safe `IStream` served for `CFSTR_FILECONTENTS`.
    /// Waits off the Charkle UI thread when a cloud original is still downloading, streams real
    /// bytes once verified on disk, and maps cancellation to `ERROR_CANCELLED` / failures to
    /// `STG_E_READFAULT` so Explorer never produces 0-byte corrupted files or substitutes thumbnails.
    #[implement(IStream)]
    struct LazyOriginalStream {
        item: OutboundDragItem,
        virtual_name: String,
        resolver: Arc<dyn OutboundCloudResolver>,
        state: Mutex<LazyStreamState>,
        delivering: AtomicBool,
    }

    impl Drop for LazyOriginalStream {
        fn drop(&mut self) {
            if self.delivering.load(Ordering::SeqCst) {
                self.finish(OutboundItemOutcome::WriteFailed("文件传输中断".into()));
            }
        }
    }

    impl LazyOriginalStream {
        fn finish(&self, outcome: OutboundItemOutcome) {
            if self.delivering.swap(false, Ordering::SeqCst) {
                self.resolver.end_delivery(self.item.asset_id, outcome);
            }
        }

        fn check_complete(&self, file: &mut File, eof: bool) {
            if eof
                || matches!((file.stream_position(), file.metadata()), (Ok(pos), Ok(meta)) if pos >= meta.len())
            {
                self.finish(OutboundItemOutcome::Delivered);
            }
        }

        fn ensure_opened(&self, guard: &mut LazyStreamState) -> Result<(), HRESULT> {
            match guard {
                LazyStreamState::Opened(_) => return Ok(()),
                LazyStreamState::Terminal(hr) => return Err(*hr),
                LazyStreamState::Unopened => {}
            }

            if let Some(ref local) = self.item.cached_path {
                match File::open(local) {
                    Ok(file) => {
                        *guard = LazyStreamState::Opened(file);
                        return Ok(());
                    }
                    Err(_) => {
                        *guard = LazyStreamState::Terminal(STG_E_READFAULT);
                        return Err(STG_E_READFAULT);
                    }
                }
            }

            self.resolver.begin_delivery(self.item.asset_id);
            self.delivering.store(true, Ordering::SeqCst);
            match self.resolver.wait_item_blocking(self.item.asset_id) {
                OutboundResolveState::Ready(path) => match File::open(&path) {
                    Ok(file) => {
                        *guard = LazyStreamState::Opened(file);
                        Ok(())
                    }
                    Err(error) => {
                        self.finish(OutboundItemOutcome::WriteFailed(error.to_string()));
                        *guard = LazyStreamState::Terminal(STG_E_READFAULT);
                        Err(STG_E_READFAULT)
                    }
                },
                OutboundResolveState::Cancelled => {
                    self.finish(OutboundItemOutcome::Cancelled);
                    let hr = HRESULT::from_win32(ERROR_CANCELLED.0);
                    *guard = LazyStreamState::Terminal(hr);
                    Err(hr)
                }
                OutboundResolveState::Pending => {
                    self.finish(OutboundItemOutcome::TimedOut);
                    *guard = LazyStreamState::Terminal(STG_E_READFAULT);
                    Err(STG_E_READFAULT)
                }
                OutboundResolveState::Failed(_) => {
                    self.finish(OutboundItemOutcome::Failed);
                    *guard = LazyStreamState::Terminal(STG_E_READFAULT);
                    Err(STG_E_READFAULT)
                }
            }
        }
    }

    #[allow(non_snake_case)]
    impl ISequentialStream_Impl for LazyOriginalStream_Impl {
        fn Read(&self, pv: *mut c_void, cb: u32, pcbread: *mut u32) -> HRESULT {
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                if !pcbread.is_null() {
                    // SAFETY: Caller-provided out parameter.
                    unsafe {
                        *pcbread = 0;
                    }
                }
                if cb == 0 {
                    return S_OK;
                }
                if pv.is_null() {
                    return E_INVALIDARG;
                }

                let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
                if let Err(hr) = self.ensure_opened(&mut guard) {
                    return hr;
                }
                let LazyStreamState::Opened(ref mut file) = *guard else {
                    return STG_E_READFAULT;
                };

                // SAFETY: COM guarantees `pv` is writable for at least `cb` bytes.
                let slice = unsafe { std::slice::from_raw_parts_mut(pv.cast::<u8>(), cb as usize) };
                let mut total_read = 0usize;
                while total_read < slice.len() {
                    match file.read(&mut slice[total_read..]) {
                        Ok(0) => break,
                        Ok(n) => total_read += n,
                        Err(err) if err.kind() == std::io::ErrorKind::Interrupted => continue,
                        Err(error) => {
                            self.finish(OutboundItemOutcome::WriteFailed(error.to_string()));
                            return STG_E_READFAULT;
                        }
                    }
                }
                if !pcbread.is_null() {
                    unsafe {
                        *pcbread = total_read as u32;
                    }
                }
                self.check_complete(file, total_read < slice.len());
                if total_read == slice.len() {
                    S_OK
                } else {
                    S_FALSE
                }
            }))
            .unwrap_or(STG_E_READFAULT)
        }

        fn Write(&self, _pv: *const c_void, _cb: u32, _pcbwritten: *mut u32) -> HRESULT {
            E_NOTIMPL
        }
    }

    #[allow(non_snake_case)]
    impl IStream_Impl for LazyOriginalStream_Impl {
        fn Seek(
            &self,
            dlibmove: i64,
            dworigin: STREAM_SEEK,
            plibnewposition: *mut u64,
        ) -> windows::core::Result<()> {
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
                self.ensure_opened(&mut guard).map_err(Error::from)?;
                let LazyStreamState::Opened(ref mut file) = *guard else {
                    return Err(Error::from(STG_E_READFAULT));
                };
                let seek_from = if dworigin == STREAM_SEEK_SET {
                    SeekFrom::Start(dlibmove.max(0) as u64)
                } else if dworigin == STREAM_SEEK_CUR {
                    SeekFrom::Current(dlibmove)
                } else if dworigin == STREAM_SEEK_END {
                    SeekFrom::End(dlibmove)
                } else {
                    return Err(Error::from(E_INVALIDARG));
                };
                let new_pos = file
                    .seek(seek_from)
                    .map_err(|_| Error::from(STG_E_READFAULT))?;
                if !plibnewposition.is_null() {
                    unsafe {
                        *plibnewposition = new_pos;
                    }
                }
                Ok(())
            }))
            .unwrap_or_else(|_| Err(Error::from(STG_E_READFAULT)))
        }

        fn SetSize(&self, _libnewsize: u64) -> windows::core::Result<()> {
            Err(Error::from(E_NOTIMPL))
        }

        fn CopyTo(
            &self,
            pstm: Ref<'_, IStream>,
            cb: u64,
            pcbread: *mut u64,
            pcbwritten: *mut u64,
        ) -> windows::core::Result<()> {
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                let Some(dest) = pstm.as_ref() else {
                    return Err(Error::from(E_INVALIDARG));
                };
                let mut guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
                self.ensure_opened(&mut guard).map_err(Error::from)?;
                let LazyStreamState::Opened(ref mut file) = *guard else {
                    return Err(Error::from(STG_E_READFAULT));
                };

                let mut remaining = cb;
                let mut total_read = 0u64;
                let mut total_written = 0u64;
                let mut buf = [0u8; 64 * 1024];
                while remaining > 0 {
                    let want = (remaining as usize).min(buf.len());
                    let n = match file.read(&mut buf[..want]) {
                        Ok(0) => break,
                        Ok(n) => n,
                        Err(err) if err.kind() == std::io::ErrorKind::Interrupted => continue,
                        Err(error) => {
                            self.finish(OutboundItemOutcome::WriteFailed(error.to_string()));
                            return Err(Error::from(STG_E_READFAULT));
                        }
                    };
                    total_read += n as u64;
                    remaining -= n as u64;
                    let mut written = 0u32;
                    let hr = unsafe {
                        dest.Write(buf.as_ptr().cast::<c_void>(), n as u32, Some(&mut written))
                    };
                    if hr.is_err() || written != n as u32 {
                        let reason = if hr.is_err() {
                            Error::from(hr).to_string()
                        } else {
                            "目标程序未完整写入文件".into()
                        };
                        self.finish(OutboundItemOutcome::WriteFailed(reason));
                        return Err(Error::from(if hr.is_err() { hr } else { STG_E_READFAULT }));
                    }
                    total_written += written as u64;
                }
                self.check_complete(file, remaining > 0);
                if !pcbread.is_null() {
                    unsafe {
                        *pcbread = total_read;
                    }
                }
                if !pcbwritten.is_null() {
                    unsafe {
                        *pcbwritten = total_written;
                    }
                }
                Ok(())
            }))
            .unwrap_or_else(|_| Err(Error::from(STG_E_READFAULT)))
        }

        fn Commit(&self, _grfcommitflags: &STGC) -> windows::core::Result<()> {
            Ok(())
        }

        fn Revert(&self) -> windows::core::Result<()> {
            Err(Error::from(E_NOTIMPL))
        }

        fn LockRegion(
            &self,
            _liboffset: u64,
            _cb: u64,
            _dwlocktype: &LOCKTYPE,
        ) -> windows::core::Result<()> {
            Err(Error::from(E_NOTIMPL))
        }

        fn UnlockRegion(
            &self,
            _liboffset: u64,
            _cb: u64,
            _dwlocktype: u32,
        ) -> windows::core::Result<()> {
            Err(Error::from(E_NOTIMPL))
        }

        fn Stat(
            &self,
            pstatstg: *mut STATSTG,
            grfstatflag: &STATFLAG,
        ) -> windows::core::Result<()> {
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                if pstatstg.is_null() {
                    return Err(Error::from(E_INVALIDARG));
                }
                let size = {
                    let guard = self.state.lock().unwrap_or_else(|e| e.into_inner());
                    match *guard {
                        LazyStreamState::Opened(ref file) => file
                            .metadata()
                            .map(|m| m.len())
                            .unwrap_or(self.item.file_size_bytes),
                        _ => self
                            .item
                            .cached_path
                            .as_ref()
                            .and_then(|p| std::fs::metadata(p).ok().map(|m| m.len()))
                            .unwrap_or(self.item.file_size_bytes),
                    }
                };
                let mut stat = STATSTG {
                    r#type: STGTY_STREAM.0 as u32,
                    cbSize: size,
                    ..Default::default()
                };
                if *grfstatflag != STATFLAG_NONAME {
                    let wide: Vec<u16> = self
                        .virtual_name
                        .encode_utf16()
                        .chain(std::iter::once(0))
                        .collect();
                    let bytes = wide.len() * std::mem::size_of::<u16>();
                    let mem = unsafe { CoTaskMemAlloc(bytes) };
                    if !mem.is_null() {
                        unsafe {
                            std::ptr::copy_nonoverlapping(
                                wide.as_ptr(),
                                mem.cast::<u16>(),
                                wide.len(),
                            );
                        }
                        stat.pwcsName = PWSTR(mem.cast::<u16>());
                    }
                }
                unsafe {
                    pstatstg.write(stat);
                }
                Ok(())
            }))
            .unwrap_or_else(|_| Err(Error::from(E_FAIL)))
        }

        fn Clone(&self) -> windows::core::Result<IStream> {
            Err(Error::from(E_NOTIMPL))
        }
    }

    #[implement(IEnumFORMATETC)]
    struct CompositeFormatEnumerator {
        formats: Vec<FORMATETC>,
        index: AtomicUsize,
    }

    #[allow(non_snake_case)]
    impl IEnumFORMATETC_Impl for CompositeFormatEnumerator_Impl {
        fn Next(&self, celt: u32, rgelt: *mut FORMATETC, pceltfetched: *mut u32) -> HRESULT {
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                if rgelt.is_null() {
                    return E_INVALIDARG;
                }
                if celt > 1 && pceltfetched.is_null() {
                    return E_INVALIDARG;
                }
                let mut fetched = 0u32;
                while fetched < celt {
                    let cur = self.index.load(Ordering::SeqCst);
                    if cur >= self.formats.len() {
                        break;
                    }
                    if self
                        .index
                        .compare_exchange(cur, cur + 1, Ordering::SeqCst, Ordering::SeqCst)
                        .is_ok()
                    {
                        unsafe {
                            rgelt.add(fetched as usize).write(self.formats[cur]);
                        }
                        fetched += 1;
                    }
                }
                if !pceltfetched.is_null() {
                    unsafe {
                        *pceltfetched = fetched;
                    }
                }
                if fetched == celt {
                    S_OK
                } else {
                    S_FALSE
                }
            }))
            .unwrap_or(E_FAIL)
        }

        fn Skip(&self, celt: u32) -> windows::core::Result<()> {
            let cur = self.index.load(Ordering::SeqCst);
            let next = cur.saturating_add(celt as usize);
            if next <= self.formats.len() {
                self.index.store(next, Ordering::SeqCst);
                Ok(())
            } else {
                self.index.store(self.formats.len(), Ordering::SeqCst);
                Err(Error::from(S_FALSE))
            }
        }

        fn Reset(&self) -> windows::core::Result<()> {
            self.index.store(0, Ordering::SeqCst);
            Ok(())
        }

        fn Clone(&self) -> windows::core::Result<IEnumFORMATETC> {
            let cloned = CompositeFormatEnumerator {
                formats: self.formats.clone(),
                index: AtomicUsize::new(self.index.load(Ordering::SeqCst)),
            };
            Ok(cloned.into())
        }
    }

    struct StoredExtraMedium {
        format: FORMATETC,
        medium: STGMEDIUM,
    }

    // SAFETY: `StoredExtraMedium` is exclusively accessed under a `Mutex` on COM drag objects
    // whose lifetimes are bounded by COM reference counting.
    unsafe impl Send for StoredExtraMedium {}

    impl Drop for StoredExtraMedium {
        fn drop(&mut self) {
            // SAFETY: Releases COM storage medium owned by this entry.
            unsafe {
                ReleaseStgMedium(&mut self.medium);
            }
        }
    }

    /// Composite OLE `IDataObject` + `IDataObjectAsyncCapability` supporting both:
    /// 1. Asynchronous virtual file streaming (`CFSTR_FILEDESCRIPTORW` + `CFSTR_FILECONTENTS` +
    ///    `CFSTR_PREFERREDDROPEFFECT`) for Windows Explorer with native progress UI;
    /// 2. Hover-safe delayed `CF_HDROP` for desktop apps that only accept local file paths.
    #[implement(IDataObject, IDataObjectAsyncCapability)]
    struct CompositeDragDataObject {
        items: Vec<OutboundDragItem>,
        virtual_names: Vec<String>,
        resolver: Arc<dyn OutboundCloudResolver>,
        hdrop: CompositeHdropCoordinator,
        cf_file_descriptor_w: u16,
        cf_file_contents: u16,
        cf_preferred_drop_effect: u16,
        async_mode: AtomicBool,
        in_operation: AtomicBool,
        extra_data: Mutex<Vec<StoredExtraMedium>>,
    }

    impl CompositeDragDataObject {
        fn new(items: Vec<OutboundDragItem>, resolver: Arc<dyn OutboundCloudResolver>) -> Self {
            let virtual_names = sanitize_and_deduplicate_virtual_names(&items);
            let cf_file_descriptor_w =
                unsafe { RegisterClipboardFormatW(CFSTR_FILEDESCRIPTORW) } as u16;
            let cf_file_contents = unsafe { RegisterClipboardFormatW(CFSTR_FILECONTENTS) } as u16;
            let cf_preferred_drop_effect =
                unsafe { RegisterClipboardFormatW(CFSTR_PREFERREDDROPEFFECT) } as u16;
            let hdrop = CompositeHdropCoordinator::new(
                items.clone(),
                Arc::clone(&resolver),
                DEFAULT_HDROP_DROP_TIMEOUT,
            );
            Self {
                items,
                virtual_names,
                resolver,
                hdrop,
                cf_file_descriptor_w,
                cf_file_contents,
                cf_preferred_drop_effect,
                async_mode: AtomicBool::new(true),
                in_operation: AtomicBool::new(false),
                extra_data: Mutex::new(Vec::new()),
            }
        }

        fn base_formats(&self) -> Vec<FORMATETC> {
            let mut formats = Vec::with_capacity(COMPOSITE_FORMAT_ORDER.len());
            for kind in COMPOSITE_FORMAT_ORDER {
                let fmt = match kind {
                    CompositeFormatKind::FileGroupDescriptorW => FORMATETC {
                        cfFormat: self.cf_file_descriptor_w,
                        ptd: std::ptr::null_mut(),
                        dwAspect: DVASPECT_CONTENT.0,
                        lindex: -1,
                        tymed: TYMED_HGLOBAL.0 as u32,
                    },
                    CompositeFormatKind::FileContents => FORMATETC {
                        cfFormat: self.cf_file_contents,
                        ptd: std::ptr::null_mut(),
                        dwAspect: DVASPECT_CONTENT.0,
                        lindex: -1,
                        tymed: TYMED_ISTREAM.0 as u32,
                    },
                    CompositeFormatKind::PreferredDropEffect => FORMATETC {
                        cfFormat: self.cf_preferred_drop_effect,
                        ptd: std::ptr::null_mut(),
                        dwAspect: DVASPECT_CONTENT.0,
                        lindex: -1,
                        tymed: TYMED_HGLOBAL.0 as u32,
                    },
                    CompositeFormatKind::HDrop => FORMATETC {
                        cfFormat: CF_HDROP.0,
                        ptd: std::ptr::null_mut(),
                        dwAspect: DVASPECT_CONTENT.0,
                        lindex: -1,
                        tymed: TYMED_HGLOBAL.0 as u32,
                    },
                };
                if fmt.cfFormat != 0 {
                    formats.push(fmt);
                }
            }
            formats
        }

        fn matches_extra(a: &FORMATETC, b: &FORMATETC) -> bool {
            a.cfFormat == b.cfFormat
                && a.dwAspect == b.dwAspect
                && a.lindex == b.lindex
                && (a.tymed & b.tymed) != 0
        }
    }

    #[allow(non_snake_case)]
    impl IDataObject_Impl for CompositeDragDataObject_Impl {
        fn GetData(&self, pformatetcin: *const FORMATETC) -> windows::core::Result<STGMEDIUM> {
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                if pformatetcin.is_null() {
                    return Err(Error::from(E_INVALIDARG));
                }
                let fmt = unsafe { *pformatetcin };
                if fmt.dwAspect != DVASPECT_CONTENT.0 {
                    return Err(Error::from(DV_E_FORMATETC));
                }

                // 1. CFSTR_FILEDESCRIPTORW (instant, zero network wait)
                if fmt.cfFormat == self.cf_file_descriptor_w
                    && self.cf_file_descriptor_w != 0
                    && (fmt.tymed & (TYMED_HGLOBAL.0 as u32)) != 0
                {
                    let bytes =
                        build_file_group_descriptor_w_bytes(&self.items, &self.virtual_names);
                    let hmem = alloc_hglobal_bytes(&bytes).map_err(Error::from)?;
                    return Ok(make_hglobal_medium(hmem));
                }

                // 2. CFSTR_FILECONTENTS (TYMED_ISTREAM per lindex; streams lazily on background thread)
                if fmt.cfFormat == self.cf_file_contents
                    && self.cf_file_contents != 0
                    && (fmt.tymed & (TYMED_ISTREAM.0 as u32)) != 0
                {
                    let idx =
                        usize::try_from(fmt.lindex).map_err(|_| Error::from(DV_E_FORMATETC))?;
                    let Some(item) = self.items.get(idx) else {
                        return Err(Error::from(DV_E_FORMATETC));
                    };
                    let Some(name) = self.virtual_names.get(idx) else {
                        return Err(Error::from(DV_E_FORMATETC));
                    };
                    if item.cached_path.is_none() {
                        self.resolver.mark_requested(item.asset_id);
                    }
                    let stream: IStream = LazyOriginalStream {
                        item: item.clone(),
                        virtual_name: name.clone(),
                        resolver: Arc::clone(&self.resolver),
                        state: Mutex::new(LazyStreamState::Unopened),
                        delivering: AtomicBool::new(false),
                    }
                    .into();
                    return Ok(make_istream_medium(stream));
                }

                // 3. CFSTR_PREFERREDDROPEFFECT = DROPEFFECT_COPY
                if fmt.cfFormat == self.cf_preferred_drop_effect
                    && self.cf_preferred_drop_effect != 0
                    && (fmt.tymed & (TYMED_HGLOBAL.0 as u32)) != 0
                {
                    let bytes = DROPEFFECT_COPY.0.to_le_bytes();
                    let hmem = alloc_hglobal_bytes(&bytes).map_err(Error::from)?;
                    return Ok(make_hglobal_medium(hmem));
                }

                // 4. CF_HDROP (hover-safe zero-wait + drop-time shared 45s safe STA pump)
                if fmt.cfFormat == CF_HDROP.0 && (fmt.tymed & (TYMED_HGLOBAL.0 as u32)) != 0 {
                    let resolver_for_pump = Arc::clone(&self.resolver);
                    return match self.hdrop.resolve_hdrop(is_primary_mouse_down, |slice| {
                        pump_sta_slice_win32(slice, resolver_for_pump.as_ref());
                    }) {
                        Ok(paths) => {
                            let normalized: Vec<PathBuf> =
                                paths.iter().map(|p| normalize_shell_path(p)).collect();
                            let bytes = build_hdrop_bytes(&normalized);
                            let hmem = alloc_hglobal_bytes(&bytes).map_err(Error::from)?;
                            Ok(make_hglobal_medium(hmem))
                        }
                        Err(HdropResolveError::HoverPending) => Err(Error::from(DV_E_FORMATETC)),
                        Err(HdropResolveError::Unavailable) => Err(Error::from(DV_E_FORMATETC)),
                    };
                }

                // 5. Extra formats stored via SetData (e.g. IDragSourceHelper drag thumbnail data)
                let extras = self.extra_data.lock().unwrap_or_else(|e| e.into_inner());
                for entry in extras.iter() {
                    if CompositeDragDataObject::matches_extra(&entry.format, &fmt) {
                        if entry.medium.tymed == (TYMED_HGLOBAL.0 as u32) {
                            let dup = clone_hglobal(unsafe { entry.medium.u.hGlobal })
                                .map_err(Error::from)?;
                            return Ok(make_hglobal_medium(dup));
                        }
                        if entry.medium.tymed == (TYMED_ISTREAM.0 as u32) {
                            if let Some(ref stream) = unsafe { &*entry.medium.u.pstm } {
                                return Ok(make_istream_medium(stream.clone()));
                            }
                        }
                    }
                }
                Err(Error::from(DV_E_FORMATETC))
            }))
            .unwrap_or_else(|_| Err(Error::from(E_FAIL)))
        }

        fn GetDataHere(
            &self,
            _pformatetc: *const FORMATETC,
            _pmedium: *mut STGMEDIUM,
        ) -> windows::core::Result<()> {
            Err(Error::from(DV_E_FORMATETC))
        }

        fn QueryGetData(&self, pformatetc: *const FORMATETC) -> HRESULT {
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                if pformatetc.is_null() {
                    return E_INVALIDARG;
                }
                let fmt = unsafe { *pformatetc };
                if fmt.dwAspect != DVASPECT_CONTENT.0 {
                    return DV_E_FORMATETC;
                }
                if fmt.cfFormat == self.cf_file_descriptor_w
                    && self.cf_file_descriptor_w != 0
                    && (fmt.tymed & (TYMED_HGLOBAL.0 as u32)) != 0
                {
                    return S_OK;
                }
                if fmt.cfFormat == self.cf_file_contents
                    && self.cf_file_contents != 0
                    && (fmt.tymed & (TYMED_ISTREAM.0 as u32)) != 0
                    && (fmt.lindex == -1
                        || usize::try_from(fmt.lindex).is_ok_and(|i| i < self.items.len()))
                {
                    return S_OK;
                }
                if fmt.cfFormat == self.cf_preferred_drop_effect
                    && self.cf_preferred_drop_effect != 0
                    && (fmt.tymed & (TYMED_HGLOBAL.0 as u32)) != 0
                {
                    return S_OK;
                }
                if fmt.cfFormat == CF_HDROP.0 && (fmt.tymed & (TYMED_HGLOBAL.0 as u32)) != 0 {
                    return S_OK;
                }
                let extras = self.extra_data.lock().unwrap_or_else(|e| e.into_inner());
                if extras
                    .iter()
                    .any(|e| CompositeDragDataObject::matches_extra(&e.format, &fmt))
                {
                    return S_OK;
                }
                DV_E_FORMATETC
            }))
            .unwrap_or(E_FAIL)
        }

        fn GetCanonicalFormatEtc(
            &self,
            _pformatectin: *const FORMATETC,
            pformatetcout: *mut FORMATETC,
        ) -> HRESULT {
            if !pformatetcout.is_null() {
                unsafe {
                    (*pformatetcout).ptd = std::ptr::null_mut();
                }
            }
            DATA_S_SAMEFORMATETC
        }

        fn SetData(
            &self,
            pformatetc: *const FORMATETC,
            pmedium: *const STGMEDIUM,
            frelease: BOOL,
        ) -> windows::core::Result<()> {
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                if pformatetc.is_null() || pmedium.is_null() {
                    return Err(Error::from(E_INVALIDARG));
                }
                let fmt = unsafe { *pformatetc };
                let src = unsafe { &*pmedium };
                let stored_medium = if frelease.as_bool() {
                    // Caller transfers ownership directly to us; `StoredExtraMedium::drop` releases it.
                    unsafe { std::ptr::read(src) }
                } else if src.tymed == (TYMED_HGLOBAL.0 as u32) {
                    let dup = clone_hglobal(unsafe { src.u.hGlobal }).map_err(Error::from)?;
                    make_hglobal_medium(dup)
                } else if src.tymed == (TYMED_ISTREAM.0 as u32) {
                    if let Some(ref stream) = unsafe { &*src.u.pstm } {
                        make_istream_medium(stream.clone())
                    } else {
                        return Err(Error::from(DV_E_FORMATETC));
                    }
                } else {
                    return Err(Error::from(DV_E_FORMATETC));
                };

                let mut extras = self.extra_data.lock().unwrap_or_else(|e| e.into_inner());
                if let Some(existing) = extras
                    .iter_mut()
                    .find(|e| CompositeDragDataObject::matches_extra(&e.format, &fmt))
                {
                    *existing = StoredExtraMedium {
                        format: fmt,
                        medium: stored_medium,
                    };
                } else {
                    extras.push(StoredExtraMedium {
                        format: fmt,
                        medium: stored_medium,
                    });
                }
                Ok(())
            }))
            .unwrap_or_else(|_| Err(Error::from(E_FAIL)))
        }

        fn EnumFormatEtc(&self, dwdirection: u32) -> windows::core::Result<IEnumFORMATETC> {
            if dwdirection != (DATADIR_GET.0 as u32) {
                return Err(Error::from(E_NOTIMPL));
            }
            let mut formats = self.base_formats();
            let extras = self.extra_data.lock().unwrap_or_else(|e| e.into_inner());
            for entry in extras.iter() {
                if !formats.iter().any(|f| f.cfFormat == entry.format.cfFormat) {
                    formats.push(entry.format);
                }
            }
            let enumerator = CompositeFormatEnumerator {
                formats,
                index: AtomicUsize::new(0),
            };
            Ok(enumerator.into())
        }

        fn DAdvise(
            &self,
            _pformatetc: *const FORMATETC,
            _advf: u32,
            _padvsink: Ref<'_, IAdviseSink>,
        ) -> windows::core::Result<u32> {
            Err(Error::from(OLE_E_ADVISENOTSUPPORTED))
        }

        fn DUnadvise(&self, _dwconnection: u32) -> windows::core::Result<()> {
            Err(Error::from(OLE_E_ADVISENOTSUPPORTED))
        }

        fn EnumDAdvise(&self) -> windows::core::Result<IEnumSTATDATA> {
            Err(Error::from(OLE_E_ADVISENOTSUPPORTED))
        }
    }

    #[allow(non_snake_case)]
    impl IDataObjectAsyncCapability_Impl for CompositeDragDataObject_Impl {
        fn SetAsyncMode(&self, fdoopasync: BOOL) -> windows::core::Result<()> {
            self.async_mode.store(fdoopasync.0 != 0, Ordering::SeqCst);
            Ok(())
        }

        fn GetAsyncMode(&self) -> windows::core::Result<BOOL> {
            Ok(if self.async_mode.load(Ordering::SeqCst) {
                VARIANT_TRUE_BOOL
            } else {
                VARIANT_FALSE_BOOL
            })
        }

        fn StartOperation(&self, _pbcreserved: Ref<'_, IBindCtx>) -> windows::core::Result<()> {
            self.in_operation.store(true, Ordering::SeqCst);
            Ok(())
        }

        fn InOperation(&self) -> windows::core::Result<BOOL> {
            Ok(if self.in_operation.load(Ordering::SeqCst) {
                VARIANT_TRUE_BOOL
            } else {
                VARIANT_FALSE_BOOL
            })
        }

        fn EndOperation(
            &self,
            _hresult: HRESULT,
            _pbcreserved: Ref<'_, IBindCtx>,
            _dweffects: u32,
        ) -> windows::core::Result<()> {
            self.in_operation.store(false, Ordering::SeqCst);
            Ok(())
        }
    }

    #[implement(IDropSource)]
    struct CharkleDropSource;

    impl IDropSource_Impl for CharkleDropSource_Impl {
        fn QueryContinueDrag(
            &self,
            fescapepressed: BOOL,
            _grfkeystate: MODIFIERKEYS_FLAGS,
        ) -> HRESULT {
            std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                let esc = fescapepressed.as_bool()
                    || ((unsafe { GetAsyncKeyState(VK_ESCAPE.0 as i32) } as u16) & 0x8000) != 0;
                if esc {
                    return DRAGDROP_S_CANCEL;
                }
                // Query true physical mouse state via GetAsyncKeyState rather than `grfkeystate`
                // because WebView2's child process received the original WM_LBUTTONDOWN.
                if !is_primary_mouse_down() {
                    return DRAGDROP_S_DROP;
                }
                S_OK
            }))
            .unwrap_or(DRAGDROP_S_CANCEL)
        }

        fn GiveFeedback(&self, _dweffect: DROPEFFECT) -> HRESULT {
            DRAGDROP_S_USEDEFAULTCURSORS
        }
    }

    /// Best-effort attaches a crisp translucent Shell drag thumbnail (`<= 112px`) to `data_object`
    /// so Windows renders a floating image preview next to the cursor while dragging.
    fn attach_drag_preview_bitmap(
        data_object: &IDataObject,
        preview: Option<&PredecodedDragPreview>,
    ) {
        let Some(preview) = preview else {
            return;
        };
        let (w, h) = (preview.width, preview.height);
        let Some(expected_len) = (w as usize)
            .checked_mul(h as usize)
            .and_then(|px| px.checked_mul(4))
        else {
            return;
        };
        if w == 0 || h == 0 || preview.rgba.len() != expected_len {
            return;
        }

        let bmi = BITMAPINFO {
            bmiHeader: BITMAPINFOHEADER {
                biSize: std::mem::size_of::<BITMAPINFOHEADER>() as u32,
                biWidth: w as i32,
                biHeight: -(h as i32), // top-down DIB
                biPlanes: 1,
                biBitCount: 32,
                biCompression: BI_RGB.0,
                ..Default::default()
            },
            ..Default::default()
        };

        let mut bits_ptr: *mut c_void = std::ptr::null_mut();
        // SAFETY: Valid BITMAPINFO; `CreateDIBSection` allocates pixel buffer owned by `hbmp`.
        let Ok(hbmp) =
            (unsafe { CreateDIBSection(None, &bmi, DIB_RGB_COLORS, &mut bits_ptr, None, 0) })
        else {
            return;
        };
        if hbmp.is_invalid() {
            return;
        }
        if bits_ptr.is_null() {
            unsafe {
                let _ = DeleteObject(hbmp.into());
            }
            return;
        }

        // Convert RGBA -> premultiplied BGRA for Windows Shell alpha drag image
        let pixel_count = (w * h) as usize;
        // SAFETY: `bits_ptr` points to `w * h * 4` writable bytes allocated by `CreateDIBSection`.
        let dst = unsafe { std::slice::from_raw_parts_mut(bits_ptr as *mut u8, pixel_count * 4) };
        let src = preview.rgba.as_slice();
        for i in 0..pixel_count {
            let r = src[i * 4] as u16;
            let g = src[i * 4 + 1] as u16;
            let b = src[i * 4 + 2] as u16;
            let a = src[i * 4 + 3] as u16;
            dst[i * 4] = ((b * a) / 255) as u8;
            dst[i * 4 + 1] = ((g * a) / 255) as u8;
            dst[i * 4 + 2] = ((r * a) / 255) as u8;
            dst[i * 4 + 3] = a as u8;
        }

        let helper: Result<IDragSourceHelper, _> =
            unsafe { CoCreateInstance(&CLSID_DragDropHelper, None, CLSCTX_INPROC_SERVER) };
        if let Ok(helper) = helper {
            let sdi = SHDRAGIMAGE {
                sizeDragImage: SIZE {
                    cx: w as i32,
                    cy: h as i32,
                },
                ptOffset: POINT {
                    x: (w / 2) as i32,
                    y: (h / 2) as i32,
                },
                hbmpDragImage: hbmp,
                crColorKey: COLORREF(0x00FF_00FF),
            };
            // On success, Windows Shell takes ownership of `hbmpDragImage`; on failure we free it.
            let ok = unsafe { helper.InitializeFromBitmap(&sdi, data_object) }.is_ok();
            if !ok {
                unsafe {
                    let _ = DeleteObject(hbmp.into());
                }
            }
        } else {
            unsafe {
                let _ = DeleteObject(hbmp.into());
            }
        }
    }

    fn prepare_hwnd_for_outbound_drag(source_hwnd: isize, is_shelf_window: bool) -> ShelfDragGuard {
        let mut shelf_guard = ShelfDragGuard {
            hwnd_raw: source_hwnd,
            orig_ex_style: None,
            orig_allow_activate: if is_shelf_window && source_hwnd != 0 {
                get_shelf_allow_activate(source_hwnd)
            } else {
                false
            },
            is_shelf: is_shelf_window,
        };
        if source_hwnd != 0 {
            let hwnd = HWND(source_hwnd as *mut c_void);
            // SAFETY: Validating `hwnd` via `IsWindow` before reading/updating styles or enumerating children.
            unsafe {
                if IsWindow(Some(hwnd)).as_bool() {
                    if is_shelf_window {
                        let cur_ex = GetWindowLongPtrW(hwnd, GWL_EXSTYLE);
                        shelf_guard.orig_ex_style = Some(cur_ex);
                        set_shelf_allow_activate(source_hwnd, true);
                        let _ = SetWindowLongPtrW(
                            hwnd,
                            GWL_EXSTYLE,
                            cur_ex & !(WS_EX_NOACTIVATE.0 as isize),
                        );
                    }

                    let mut child_hwnds: Vec<HWND> = Vec::new();
                    unsafe extern "system" fn collect_child_hwnd(
                        child: HWND,
                        lparam: LPARAM,
                    ) -> BOOL {
                        std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                            if lparam.0 == 0 {
                                return BOOL::from(false);
                            }
                            let list = unsafe { &mut *(lparam.0 as *mut Vec<HWND>) };
                            list.push(child);
                            BOOL::from(true)
                        }))
                        .unwrap_or(BOOL::from(false))
                    }
                    let _ = EnumChildWindows(
                        Some(hwnd),
                        Some(collect_child_hwnd),
                        LPARAM(&mut child_hwnds as *mut Vec<HWND> as isize),
                    );

                    // Only promote foreground for shelf drags or when our window is ALREADY
                    // foreground — never steal focus back from Alt+Tab / Win+Tab Task Switcher.
                    let cur_tid = GetCurrentThreadId();
                    let mut remote_tids: Vec<u32> = Vec::new();
                    let fg = GetForegroundWindow();
                    let should_promote_fg = is_shelf_window || fg == hwnd;
                    if should_promote_fg && !fg.0.is_null() {
                        let fg_tid = GetWindowThreadProcessId(fg, None);
                        if fg_tid != 0 && fg_tid != cur_tid {
                            remote_tids.push(fg_tid);
                        }
                    }
                    for &child in &child_hwnds {
                        let child_tid = GetWindowThreadProcessId(child, None);
                        if child_tid != 0
                            && child_tid != cur_tid
                            && !remote_tids.contains(&child_tid)
                        {
                            remote_tids.push(child_tid);
                        }
                    }

                    for &tid in &remote_tids {
                        let attached = AttachThreadInput(cur_tid, tid, true).as_bool();
                        let _ = ReleaseCapture();
                        if should_promote_fg {
                            let _ = SetForegroundWindow(hwnd);
                        }
                        if attached {
                            let _ = AttachThreadInput(cur_tid, tid, false);
                        }
                    }
                    let _ = ReleaseCapture();
                    if should_promote_fg {
                        let _ = SetForegroundWindow(hwnd);
                    }

                    let _ = PostMessageW(Some(hwnd), WM_CANCELMODE, WPARAM(0), LPARAM(0));
                    for child in child_hwnds {
                        let _ = PostMessageW(Some(child), WM_CANCELMODE, WPARAM(0), LPARAM(0));
                    }
                }
            }
        }
        shelf_guard
    }

    fn execute_do_drag_drop(
        data_object: &IDataObject,
        item_count: usize,
        is_composite: bool,
        preview: Option<&PredecodedDragPreview>,
        source_hwnd: isize,
        is_shelf_window: bool,
    ) -> Result<DragOutOutcome, String> {
        attach_drag_preview_bitmap(data_object, preview);

        // Re-check mouse button right before entering DoDragDrop
        if !is_primary_mouse_down() {
            return Ok(DragOutOutcome::Cancelled);
        }

        // Make the shelf click-through while DoDragDrop runs so you can drop behind the shelf too
        if is_shelf_window && source_hwnd != 0 {
            set_shelf_outbound_dragging(source_hwnd, true);
        }

        let drop_source: IDropSource = CharkleDropSource.into();
        let mut performed = DROPEFFECT::default();

        // SAFETY: Running directly on the foreground UI STA thread with valid COM interfaces.
        let hr = unsafe {
            DoDragDrop(
                data_object,
                &drop_source,
                DROPEFFECT_COPY | DROPEFFECT_LINK,
                &mut performed,
            )
        };
        tracing::info!(
            target: "OriginalDownload",
            count = item_count,
            composite = is_composite,
            is_shelf = is_shelf_window,
            hr = format_args!("0x{:08X}", hr.0 as u32),
            performed = performed.0,
            "Completed native Win32 OLE outbound DoDragDrop"
        );

        if hr == DRAGDROP_S_DROP {
            if (performed.0 & DROPEFFECT_MOVE.0) != 0 {
                Ok(DragOutOutcome::Moved)
            } else if (performed.0 & DROPEFFECT_LINK.0) != 0 {
                Ok(DragOutOutcome::Linked)
            } else {
                Ok(DragOutOutcome::Copied)
            }
        } else {
            Ok(DragOutOutcome::Cancelled)
        }
    }

    pub fn run_local_fast_path(
        paths: &[PathBuf],
        preview: Option<&PredecodedDragPreview>,
        source_hwnd: isize,
        is_shelf_window: bool,
    ) -> Result<DragOutOutcome, String> {
        if !is_primary_mouse_down() {
            return Ok(DragOutOutcome::Cancelled);
        }
        if OUTBOUND_DRAG_IN_PROGRESS
            .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
            .is_err()
        {
            return Ok(DragOutOutcome::Cancelled);
        }
        let _active_guard = OutboundDragActiveGuard;

        let init_hr = unsafe { OleInitialize(None) };
        let _ole_guard = OleGuard(init_hr.is_ok());
        let _shelf_guard = prepare_hwnd_for_outbound_drag(source_hwnd, is_shelf_window);

        let mut pidls = PidlList(Vec::with_capacity(paths.len()));
        for path in paths {
            let clean = normalize_shell_path(path);
            let wide: Vec<u16> = clean
                .to_string_lossy()
                .encode_utf16()
                .chain(std::iter::once(0))
                .collect();
            // SAFETY: `wide` is NUL-terminated UTF-16; returned PIDL is owned by `PidlList`.
            let pidl = unsafe { ILCreateFromPathW(PCWSTR(wide.as_ptr())) };
            if !pidl.is_null() {
                pidls.0.push(pidl);
            }
        }

        if pidls.0.is_empty() {
            return Err("Failed to resolve Shell PIDLs for outbound drag".to_string());
        }

        let const_pidls: Vec<*const ITEMIDLIST> = pidls.0.iter().map(|p| p.cast_const()).collect();

        // SAFETY: `const_pidls` stays valid for the duration of `SHCreateShellItemArrayFromIDLists`.
        let item_array: IShellItemArray =
            unsafe { SHCreateShellItemArrayFromIDLists(&const_pidls) }
                .map_err(|e| format!("SHCreateShellItemArrayFromIDLists failed: {e}"))?;

        let data_object: IDataObject = unsafe { item_array.BindToHandler(None, &BHID_DataObject) }
            .map_err(|e| format!("BindToHandler(BHID_DataObject) failed: {e}"))?;

        execute_do_drag_drop(
            &data_object,
            paths.len(),
            false,
            preview,
            source_hwnd,
            is_shelf_window,
        )
    }

    pub fn run_composite_cloud_path(
        items: Vec<OutboundDragItem>,
        resolver: Arc<dyn OutboundCloudResolver>,
        preview: Option<&PredecodedDragPreview>,
        source_hwnd: isize,
        is_shelf_window: bool,
    ) -> Result<DragOutOutcome, String> {
        if !is_primary_mouse_down() {
            return Ok(DragOutOutcome::Cancelled);
        }
        if OUTBOUND_DRAG_IN_PROGRESS
            .compare_exchange(false, true, Ordering::SeqCst, Ordering::SeqCst)
            .is_err()
        {
            return Ok(DragOutOutcome::Cancelled);
        }
        let _active_guard = OutboundDragActiveGuard;

        let init_hr = unsafe { OleInitialize(None) };
        let _ole_guard = OleGuard(init_hr.is_ok());
        let _shelf_guard = prepare_hwnd_for_outbound_drag(source_hwnd, is_shelf_window);

        let count = items.len();
        let composite = CompositeDragDataObject::new(items, resolver);
        let data_object: IDataObject = composite.into();

        execute_do_drag_drop(
            &data_object,
            count,
            true,
            preview,
            source_hwnd,
            is_shelf_window,
        )
    }

    #[cfg(test)]
    pub fn build_hdrop_data_object(paths: &[PathBuf]) -> Result<IDataObject, String> {
        let mut pidls = PidlList(Vec::with_capacity(paths.len()));
        for path in paths {
            let clean = normalize_shell_path(path);
            let wide: Vec<u16> = clean
                .to_string_lossy()
                .encode_utf16()
                .chain(std::iter::once(0))
                .collect();
            let pidl = unsafe { ILCreateFromPathW(PCWSTR(wide.as_ptr())) };
            if !pidl.is_null() {
                pidls.0.push(pidl);
            }
        }
        if pidls.0.is_empty() {
            return Err("No valid Shell PIDLs".to_string());
        }
        let const_pidls: Vec<*const ITEMIDLIST> = pidls.0.iter().map(|p| p.cast_const()).collect();
        let item_array: IShellItemArray =
            unsafe { SHCreateShellItemArrayFromIDLists(&const_pidls) }
                .map_err(|e| format!("SHCreateShellItemArrayFromIDLists failed: {e}"))?;
        unsafe { item_array.BindToHandler(None, &BHID_DataObject) }
            .map_err(|e| format!("BindToHandler(BHID_DataObject) failed: {e}"))
    }

    #[cfg(test)]
    pub fn test_read_only_stream(id: Uuid, resolver: Arc<dyn OutboundCloudResolver>) -> IStream {
        LazyOriginalStream {
            item: OutboundDragItem {
                asset_id: id,
                file_name: "test.png".into(),
                file_size_bytes: 4,
                cached_path: None,
            },
            virtual_name: "test.png".into(),
            resolver,
            state: Mutex::new(LazyStreamState::Unopened),
            delivering: AtomicBool::new(false),
        }
        .into()
    }

    #[cfg(test)]
    pub fn build_composite_data_object(
        items: Vec<OutboundDragItem>,
        resolver: Arc<dyn OutboundCloudResolver>,
    ) -> IDataObject {
        CompositeDragDataObject::new(items, resolver).into()
    }
}

#[cfg(all(test, target_os = "windows"))]
pub(crate) fn build_hdrop_data_object_for_test(
    paths: &[PathBuf],
) -> Result<windows::Win32::System::Com::IDataObject, String> {
    win_ole::build_hdrop_data_object(paths)
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashMap;
    use std::sync::atomic::AtomicUsize;

    struct MockCloudResolver {
        states: Mutex<HashMap<Uuid, OutboundResolveState>>,
        requested: Mutex<Vec<Uuid>>,
        outcomes: Mutex<Vec<(Uuid, OutboundItemOutcome)>>,
    }

    impl MockCloudResolver {
        fn new(entries: Vec<(Uuid, OutboundResolveState)>) -> Self {
            Self {
                states: Mutex::new(entries.into_iter().collect()),
                requested: Mutex::new(Vec::new()),
                outcomes: Mutex::new(Vec::new()),
            }
        }

        fn set_state(&self, id: Uuid, state: OutboundResolveState) {
            self.states.lock().unwrap().insert(id, state);
        }
    }

    impl OutboundCloudResolver for MockCloudResolver {
        fn poll_item(&self, asset_id: Uuid) -> OutboundResolveState {
            self.states
                .lock()
                .unwrap()
                .get(&asset_id)
                .cloned()
                .unwrap_or(OutboundResolveState::Pending)
        }

        fn wait_item_blocking(&self, asset_id: Uuid) -> OutboundResolveState {
            self.poll_item(asset_id)
        }

        fn all_settled(&self) -> bool {
            self.states
                .lock()
                .unwrap()
                .values()
                .all(|s| !matches!(s, OutboundResolveState::Pending))
        }

        fn wait_any_change(&self, _timeout: Duration) {}

        fn mark_requested(&self, asset_id: Uuid) {
            self.requested.lock().unwrap().push(asset_id);
        }

        fn record_outcome(&self, asset_id: Uuid, outcome: OutboundItemOutcome) {
            self.outcomes.lock().unwrap().push((asset_id, outcome));
        }
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn copy_to_a_read_only_stream_reports_one_write_failure() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("source");
        std::fs::write(&path, b"data").unwrap();
        let id = Uuid::new_v4();
        let resolver = Arc::new(MockCloudResolver::new(vec![(
            id,
            OutboundResolveState::Ready(path),
        )]));
        let source = win_ole::test_read_only_stream(id, resolver.clone());
        let dest = win_ole::test_read_only_stream(Uuid::new_v4(), resolver.clone());
        // SAFETY: both stream interfaces are live and the byte counters are optional.
        assert!(unsafe { source.CopyTo(&dest, 4, None, None) }.is_err());
        drop(source);
        assert!(
            matches!(resolver.outcomes.lock().unwrap().as_slice(), [(asset_id, OutboundItemOutcome::WriteFailed(reason))] if *asset_id == id && !reason.is_empty())
        );
    }

    #[test]
    fn composite_format_order_places_virtual_files_before_hdrop() {
        let fd_idx = COMPOSITE_FORMAT_ORDER
            .iter()
            .position(|k| *k == CompositeFormatKind::FileGroupDescriptorW)
            .unwrap();
        let fc_idx = COMPOSITE_FORMAT_ORDER
            .iter()
            .position(|k| *k == CompositeFormatKind::FileContents)
            .unwrap();
        let hdrop_idx = COMPOSITE_FORMAT_ORDER
            .iter()
            .position(|k| *k == CompositeFormatKind::HDrop)
            .unwrap();
        assert!(fd_idx < hdrop_idx);
        assert!(fc_idx < hdrop_idx);
    }

    #[test]
    fn virtual_names_are_flat_sanitized_and_deduplicated_in_order() {
        let items = vec![
            OutboundDragItem {
                asset_id: Uuid::new_v4(),
                file_name: r"../nested/海报:01.png".to_string(),
                file_size_bytes: 100,
                cached_path: None,
            },
            OutboundDragItem {
                asset_id: Uuid::new_v4(),
                file_name: "海报:01.png".to_string(),
                file_size_bytes: 100,
                cached_path: None,
            },
            OutboundDragItem {
                asset_id: Uuid::new_v4(),
                file_name: "CON.txt".to_string(),
                file_size_bytes: 50,
                cached_path: None,
            },
        ];
        let names = sanitize_and_deduplicate_virtual_names(&items);
        assert_eq!(names.len(), 3);
        for name in &names {
            assert!(!name.contains('/'));
            assert!(!name.contains('\\'));
            assert!(!name.contains(".."));
        }
        assert_ne!(names[0].to_ascii_lowercase(), names[1].to_ascii_lowercase());
        assert!(names[1].ends_with(" 2.png"));
    }

    #[test]
    fn hdrop_hover_never_blocks_and_drop_waits_safely_with_shared_deadline() {
        let dir = tempfile::tempdir().expect("tempdir");
        let cached_file = dir.path().join("local.png");
        let cloud_file = dir.path().join("cloud.png");
        std::fs::write(&cached_file, b"local-bytes").unwrap();
        std::fs::write(&cloud_file, b"cloud-bytes").unwrap();

        let local_id = Uuid::new_v4();
        let cloud_id = Uuid::new_v4();
        let resolver = Arc::new(MockCloudResolver::new(vec![(
            cloud_id,
            OutboundResolveState::Pending,
        )]));
        let coordinator = CompositeHdropCoordinator::new(
            vec![
                OutboundDragItem {
                    asset_id: local_id,
                    file_name: "local.png".to_string(),
                    file_size_bytes: 11,
                    cached_path: Some(cached_file.clone()),
                },
                OutboundDragItem {
                    asset_id: cloud_id,
                    file_name: "cloud.png".to_string(),
                    file_size_bytes: 11,
                    cached_path: None,
                },
            ],
            Arc::clone(&resolver) as Arc<dyn OutboundCloudResolver>,
            Duration::from_millis(80),
        );

        // Hover phase (`is_primary_mouse_down == true`): MUST return immediately without pumping.
        let pump_calls = AtomicUsize::new(0);
        let hover_res = coordinator.resolve_hdrop(
            || true,
            |_| {
                pump_calls.fetch_add(1, Ordering::SeqCst);
            },
        );
        assert_eq!(hover_res, Err(HdropResolveError::HoverPending));
        assert_eq!(pump_calls.load(Ordering::SeqCst), 0);

        // Drop phase (`is_primary_mouse_down == false`): pumps until cloud item finishes,
        // A nested request can drive the same transfer to completion.
        let resolver_clone = Arc::clone(&resolver);
        let reentrant_seen = AtomicBool::new(false);
        let drop_res = coordinator.resolve_hdrop(
            || false,
            |_| {
                let count = pump_calls.fetch_add(1, Ordering::SeqCst);
                if count == 0 {
                    // Simulate re-entrant GetData(CF_HDROP) inside message pump
                    assert!(coordinator.is_pumping());
                    let nested = coordinator.resolve_hdrop(
                        || false,
                        |_| {
                            assert_eq!(coordinator.pump_depth.load(Ordering::SeqCst), 2);
                            resolver_clone.set_state(
                                cloud_id,
                                OutboundResolveState::Ready(cloud_file.clone()),
                            );
                        },
                    );
                    assert_eq!(nested, Ok(vec![cached_file.clone(), cloud_file.clone()]));
                    assert!(coordinator.is_pumping());
                    reentrant_seen.store(true, Ordering::SeqCst);
                }
            },
        );
        assert!(!coordinator.is_pumping());
        assert!(reentrant_seen.load(Ordering::SeqCst));
        assert_eq!(drop_res, Ok(vec![cached_file, cloud_file]));
    }

    #[test]
    fn hdrop_drop_timeout_never_substitutes_thumbnail_and_shares_single_deadline() {
        let cloud_id = Uuid::new_v4();
        let resolver = Arc::new(MockCloudResolver::new(vec![(
            cloud_id,
            OutboundResolveState::Pending,
        )]));
        let coordinator = CompositeHdropCoordinator::new(
            vec![OutboundDragItem {
                asset_id: cloud_id,
                file_name: "missing.psd".to_string(),
                file_size_bytes: 4096,
                cached_path: None,
            }],
            Arc::clone(&resolver) as Arc<dyn OutboundCloudResolver>,
            Duration::from_millis(40),
        );

        let first = coordinator.resolve_hdrop(
            || false,
            |slice| std::thread::sleep(slice.min(Duration::from_millis(15))),
        );
        assert_eq!(first, Err(HdropResolveError::Unavailable));
        assert_eq!(
            resolver.outcomes.lock().unwrap().as_slice(),
            &[(cloud_id, OutboundItemOutcome::TimedOut)]
        );

        // Second drop-time call reuses the ALREADY expired shared deadline -> returns immediately!
        let second_start = Instant::now();
        let second = coordinator.resolve_hdrop(|| false, std::thread::sleep);
        assert_eq!(second, Err(HdropResolveError::Unavailable));
        assert!(
            second_start.elapsed() < Duration::from_millis(30),
            "expected shared expired deadline to avoid sleeping another full timeout"
        );
    }

    #[test]
    fn hdrop_buffer_encodes_dropfiles_header_and_double_null_utf16_paths() {
        let paths = vec![
            PathBuf::from(r"C:\Temp\a.png"),
            PathBuf::from(r"C:\Temp\海报.jpg"),
        ];
        let buf = build_hdrop_bytes(&paths);
        // Header offset == 20, fWide == 1
        assert_eq!(u32::from_le_bytes(buf[0..4].try_into().unwrap()), 20);
        assert_eq!(i32::from_le_bytes(buf[16..20].try_into().unwrap()), 1);
        // Ends with double UTF-16 NUL (4 zero bytes)
        assert_eq!(&buf[buf.len() - 4..], &[0, 0, 0, 0]);
        // Decode UTF-16 payload
        let units: Vec<u16> = buf[20..]
            .chunks_exact(2)
            .map(|c| u16::from_le_bytes([c[0], c[1]]))
            .collect();
        let parts: Vec<String> = units
            .split(|&u| u == 0)
            .filter(|s| !s.is_empty())
            .map(String::from_utf16_lossy)
            .collect();
        assert_eq!(parts, vec![r"C:\Temp\a.png", r"C:\Temp\海报.jpg"]);
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn shell_data_object_builds_valid_hdrop_and_preview_for_real_file() {
        use windows::core::PCWSTR;
        use windows::Win32::System::Com::{
            IDataObject, DVASPECT_CONTENT, FORMATETC, TYMED_HGLOBAL,
        };
        use windows::Win32::System::Ole::{
            OleInitialize, OleUninitialize, ReleaseStgMedium, CF_HDROP,
        };
        use windows::Win32::UI::Shell::Common::ITEMIDLIST;
        use windows::Win32::UI::Shell::{
            BHID_DataObject, DragQueryFileW, ILCreateFromPathW, ILFree, IShellItemArray,
            SHCreateShellItemArrayFromIDLists, HDROP,
        };

        let dir = tempfile::tempdir().expect("tempdir");
        let file_path = dir.path().join("charkle_drag_test.png");
        let img = image::RgbaImage::from_pixel(16, 16, image::Rgba([42, 96, 224, 255]));
        img.save(&file_path).expect("save png");

        let clean = normalize_shell_path(&file_path);
        let init_hr = unsafe { OleInitialize(None) };
        assert!(init_hr.is_ok(), "OleInitialize failed: {init_hr:?}");

        let wide: Vec<u16> = clean
            .to_string_lossy()
            .encode_utf16()
            .chain(std::iter::once(0))
            .collect();
        let pidl: *mut ITEMIDLIST = unsafe { ILCreateFromPathW(PCWSTR(wide.as_ptr())) };
        assert!(
            !pidl.is_null(),
            "ILCreateFromPathW returned null for {clean:?}"
        );

        let list = [pidl.cast_const()];
        let item_array: IShellItemArray =
            unsafe { SHCreateShellItemArrayFromIDLists(&list) }.expect("shell item array");
        let data_object: IDataObject =
            unsafe { item_array.BindToHandler(None, &BHID_DataObject) }.expect("BHID_DataObject");

        let fmt = FORMATETC {
            cfFormat: CF_HDROP.0,
            ptd: std::ptr::null_mut(),
            dwAspect: DVASPECT_CONTENT.0,
            lindex: -1,
            tymed: TYMED_HGLOBAL.0 as u32,
        };
        let mut medium = unsafe { data_object.GetData(&fmt) }.expect("CF_HDROP GetData");
        let hdrop = HDROP(unsafe { medium.u.hGlobal.0 });
        let count = unsafe { DragQueryFileW(hdrop, 0xFFFF_FFFF, None) };
        assert_eq!(count, 1);

        let preview = decode_drag_preview_thumbnail(&file_path);
        assert!(preview.is_some(), "expected decoded drag preview");

        unsafe {
            ReleaseStgMedium(&mut medium);
            ILFree(Some(pidl.cast_const()));
            OleUninitialize();
        }
    }

    #[cfg(target_os = "windows")]
    #[test]
    fn composite_data_object_advertises_virtual_files_before_hdrop_and_async_mode() {
        use windows::core::Interface;
        use windows::Win32::System::Com::{DATADIR_GET, FORMATETC};
        use windows::Win32::System::DataExchange::RegisterClipboardFormatW;
        use windows::Win32::System::Ole::CF_HDROP;
        use windows::Win32::UI::Shell::{
            IDataObjectAsyncCapability, CFSTR_FILECONTENTS, CFSTR_FILEDESCRIPTORW,
        };

        let cloud_id = Uuid::new_v4();
        let resolver = Arc::new(MockCloudResolver::new(vec![(
            cloud_id,
            OutboundResolveState::Pending,
        )]));
        let data_obj = win_ole::build_composite_data_object(
            vec![OutboundDragItem {
                asset_id: cloud_id,
                file_name: "remote.png".to_string(),
                file_size_bytes: 1024,
                cached_path: None,
            }],
            resolver,
        );

        let async_cap: IDataObjectAsyncCapability = data_obj
            .cast()
            .expect("IDataObjectAsyncCapability supported");
        let async_mode = unsafe { async_cap.GetAsyncMode() }.expect("GetAsyncMode");
        assert_ne!(async_mode.0, 0, "expected async mode VARIANT_TRUE");

        let enumerator =
            unsafe { data_obj.EnumFormatEtc(DATADIR_GET.0 as u32) }.expect("EnumFormatEtc");
        let mut collected = Vec::new();
        loop {
            let mut fmt = FORMATETC::default();
            let mut fetched = 0u32;
            let hr = unsafe { enumerator.Next(std::slice::from_mut(&mut fmt), Some(&mut fetched)) };
            if fetched == 0 || hr.is_err() {
                break;
            }
            collected.push(fmt.cfFormat);
        }
        let cf_desc = unsafe { RegisterClipboardFormatW(CFSTR_FILEDESCRIPTORW) } as u16;
        let cf_contents = unsafe { RegisterClipboardFormatW(CFSTR_FILECONTENTS) } as u16;
        let desc_pos = collected.iter().position(|&c| c == cf_desc).unwrap();
        let contents_pos = collected.iter().position(|&c| c == cf_contents).unwrap();
        let hdrop_pos = collected.iter().position(|&c| c == CF_HDROP.0).unwrap();
        assert!(desc_pos < hdrop_pos);
        assert!(contents_pos < hdrop_pos);
    }
}
