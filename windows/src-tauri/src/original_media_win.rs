//! Streams local originals into WebView2 without putting the body on the IPC or UI thread.

#![allow(unsafe_code)]

use std::cell::RefCell;
use std::collections::HashMap;
use std::ffi::c_void;
use std::fmt::Write;
use std::io::{Cursor, Read, Seek, SeekFrom};
use std::sync::{Arc, Mutex};

use tauri::http::{header, Request, Response};
use tauri::{Manager, WebviewWindow};
use uuid::Uuid;
use webview2_com::{
    take_pwstr, Microsoft::Web::WebView2::Win32::*, WebResourceRequestedEventHandler,
};
use windows::core::{implement, Error, Interface, Result, BOOL, HRESULT, HSTRING, PWSTR};
use windows::Win32::Foundation::{
    E_INVALIDARG, E_NOTIMPL, STG_E_ACCESSDENIED, STG_E_INVALIDFUNCTION, STG_E_INVALIDPOINTER,
    STG_E_READFAULT, S_FALSE, S_OK,
};
use windows::Win32::System::Com::{
    IAgileObject, IAgileObject_Impl, ISequentialStream_Impl, IStream, IStream_Impl, LOCKTYPE,
    STATFLAG, STATSTG, STGC, STGTY_STREAM, STREAM_SEEK, STREAM_SEEK_CUR, STREAM_SEEK_END,
    STREAM_SEEK_SET,
};

use crate::commands::AppState;
use crate::protocol::{handle_original_request, MediaBody, ORIGINAL_MEDIA_ORIGIN};

struct PendingResponse {
    args: ICoreWebView2WebResourceRequestedEventArgs,
    environment: ICoreWebView2Environment,
    deferral: ICoreWebView2Deferral,
}

impl Drop for PendingResponse {
    fn drop(&mut self) {
        // SAFETY: PendingResponse is created, used, and dropped on the owning STA.
        let _ = unsafe { self.deferral.Complete() };
    }
}

thread_local! {
    // WebView2 objects stay in their owning STA. Only the HTTP request and opened file cross threads.
    static PENDING: RefCell<HashMap<Uuid, PendingResponse>> = RefCell::new(HashMap::new());
}

pub(crate) fn install(window: &WebviewWindow) {
    let app = window.app_handle().clone();
    let engine = Arc::clone(&app.state::<AppState>().engine);
    if let Err(err) =
        window.with_webview(move |view| {
            let environment = view.environment();
            // SAFETY: with_webview dispatches onto the thread that owns the controller.
            let install = || unsafe {
                let core = view.controller().CoreWebView2()?;
                // Wry owns the HTTP mapping. HTTPS gives the file stream its own WebView2 filter.
                let filter = HSTRING::from(format!("{ORIGINAL_MEDIA_ORIGIN}/original/*"));
                if let Ok(core22) = core.cast::<ICoreWebView2_22>() {
                    core22.AddWebResourceRequestedFilterWithRequestSourceKinds(
                        &filter,
                        COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL,
                        COREWEBVIEW2_WEB_RESOURCE_REQUEST_SOURCE_KINDS_ALL,
                    )?;
                } else {
                    core.AddWebResourceRequestedFilter(
                        &filter,
                        COREWEBVIEW2_WEB_RESOURCE_CONTEXT_ALL,
                    )?;
                }
                let handler =
                    WebResourceRequestedEventHandler::create(Box::new(move |sender, args| {
                        let Some(args) = args else { return Ok(()) };
                        let Some(request) = original_request(&args)? else {
                            return Ok(());
                        };
                        let trusted_view = sender.as_ref().is_some_and(|core| {
                            let mut source = PWSTR::null();
                            core.Source(&mut source).is_ok()
                                && crate::protocol::is_trusted_media_view(&take_pwstr(source))
                        });
                        if !trusted_view {
                            let response = environment.CreateWebResourceResponse(
                                None,
                                403,
                                &HSTRING::from("Forbidden"),
                                &HSTRING::from("Cache-Control: no-store\r\n"),
                            )?;
                            return args.SetResponse(&response);
                        }

                        let id = Uuid::new_v4();
                        let deferral = args.GetDeferral()?;
                        PENDING.with_borrow_mut(|pending| {
                            pending.insert(
                                id,
                                PendingResponse {
                                    args,
                                    environment: environment.clone(),
                                    deferral,
                                },
                            );
                        });
                        let engine = Arc::clone(&engine);
                        let app = app.clone();
                        tauri::async_runtime::spawn(async move {
                            let response = handle_original_request(&engine, request).await;
                            if let Err(err) = app.run_on_main_thread(move || {
                        let pending = PENDING.with_borrow_mut(|pending| pending.remove(&id));
                        if let Some(pending) = pending {
                            if let Err(err) = finish_response(&pending, response) {
                                tracing::warn!(%err, "Failed to return original media stream");
                            }
                        }
                    }) {
                        tracing::debug!(%err, "WebView2 dispatcher closed during media request");
                    }
                        });
                        Ok(())
                    }));
                let mut token = 0;
                core.add_WebResourceRequested(&handler, &mut token)
            };
            if let Err(err) = install() {
                tracing::warn!(%err, "Failed to install WebView2 original media handler");
            }
        })
    {
        tracing::warn!(%err, "Failed to dispatch WebView2 original media handler installation");
    }
}

fn original_request(
    args: &ICoreWebView2WebResourceRequestedEventArgs,
) -> Result<Option<Request<Vec<u8>>>> {
    // SAFETY: The event handler runs on the WebView2 owning thread. The string out parameters
    // are freed by take_pwstr after each successful call.
    unsafe {
        let request = args.Request()?;
        let mut uri = PWSTR::null();
        request.Uri(&mut uri)?;
        let uri = take_pwstr(uri);
        if !uri
            .strip_prefix(ORIGINAL_MEDIA_ORIGIN)
            .is_some_and(|path| path.starts_with("/original/"))
        {
            return Ok(None);
        }
        let mut method = PWSTR::null();
        request.Method(&mut method)?;
        let method = take_pwstr(method);
        let mut builder = Request::builder().uri(uri).method(method.as_str());
        let headers = request.Headers()?;
        for name in [header::ORIGIN, header::RANGE, header::IF_NONE_MATCH] {
            let wide_name = HSTRING::from(name.as_str());
            let mut present = BOOL::default();
            headers.Contains(&wide_name, &mut present)?;
            if present.as_bool() {
                let mut value = PWSTR::null();
                headers.GetHeader(&wide_name, &mut value)?;
                builder = builder.header(name, take_pwstr(value));
            }
        }
        builder
            .body(Vec::new())
            .map(Some)
            .map_err(|err| Error::new(E_INVALIDARG, err.to_string()))
    }
}

fn finish_response(pending: &PendingResponse, response: Response<MediaBody>) -> Result<()> {
    let (parts, body) = response.into_parts();
    let mut headers = String::new();
    for (name, value) in &parts.headers {
        if let Ok(value) = value.to_str() {
            let _ = write!(headers, "{name}: {value}\r\n");
        }
    }
    let stream = match body {
        MediaBody::Bytes(ref bytes) if bytes.is_empty() => None,
        body => Some(MediaStream::into_istream(body)),
    };
    // SAFETY: The dispatcher is on the STA that received the request.
    unsafe {
        let response = pending.environment.CreateWebResourceResponse(
            stream.as_ref(),
            i32::from(parts.status.as_u16()),
            &HSTRING::from(parts.status.canonical_reason().unwrap_or("")),
            &HSTRING::from(headers),
        )?;
        pending.args.SetResponse(&response)
    }
}

trait ReadSeek: Read + Seek + Send {}
impl<T: Read + Seek + Send> ReadSeek for T {}

// WebView2 reads response streams from a background thread. The mutex serializes cursor access.
#[implement(IStream, IAgileObject)]
struct MediaStream {
    source: Mutex<Box<dyn ReadSeek>>,
    length: u64,
}

impl MediaStream {
    fn into_istream(body: MediaBody) -> IStream {
        let (source, length): (Box<dyn ReadSeek>, u64) = match body {
            MediaBody::File(file) => {
                let length = file.len();
                (Box::new(file), length)
            }
            MediaBody::Bytes(bytes) => {
                let length = bytes.len() as u64;
                (Box::new(Cursor::new(bytes)), length)
            }
        };
        Self {
            source: Mutex::new(source),
            length,
        }
        .into()
    }
}

impl IAgileObject_Impl for MediaStream_Impl {}

#[allow(non_snake_case)]
impl ISequentialStream_Impl for MediaStream_Impl {
    fn Read(&self, buffer: *mut c_void, count: u32, bytes_read: *mut u32) -> HRESULT {
        // SAFETY: ISequentialStream callers supply a writable buffer and an optional out pointer.
        unsafe {
            if let Some(out) = bytes_read.as_mut() {
                *out = 0;
            }
        }
        if count == 0 {
            return S_OK;
        }
        if buffer.is_null() || count as usize > isize::MAX as usize {
            return STG_E_INVALIDPOINTER;
        }
        let Ok(mut source) = self.source.lock() else {
            return STG_E_READFAULT;
        };
        let target = unsafe {
            let bytes = buffer.cast::<u8>();
            // Read::read takes initialized memory, whereas the COM output buffer may be uninitialized.
            bytes.write_bytes(0, count as usize);
            std::slice::from_raw_parts_mut(bytes, count as usize)
        };
        let mut total = 0;
        while total < target.len() {
            match source.read(&mut target[total..]) {
                Ok(0) => break,
                Ok(read) => total += read,
                Err(err) if err.kind() == std::io::ErrorKind::Interrupted => continue,
                Err(_) => return STG_E_READFAULT,
            }
        }
        unsafe {
            if let Some(out) = bytes_read.as_mut() {
                *out = total as u32;
            }
        }
        if total == target.len() {
            S_OK
        } else {
            S_FALSE
        }
    }

    fn Write(&self, _: *const c_void, _: u32, _: *mut u32) -> HRESULT {
        STG_E_ACCESSDENIED
    }
}

#[allow(non_snake_case)]
impl IStream_Impl for MediaStream_Impl {
    fn Seek(&self, offset: i64, origin: STREAM_SEEK, position: *mut u64) -> Result<()> {
        let from = match origin {
            STREAM_SEEK_SET if offset >= 0 => SeekFrom::Start(offset as u64),
            STREAM_SEEK_CUR => SeekFrom::Current(offset),
            STREAM_SEEK_END => SeekFrom::End(offset),
            _ => return Err(STG_E_INVALIDFUNCTION.into()),
        };
        let new_position = self
            .source
            .lock()
            .map_err(|_| Error::from(STG_E_READFAULT))?
            .seek(from)
            .map_err(|_| Error::from(STG_E_INVALIDFUNCTION))?;
        // SAFETY: IStream callers may pass an optional pointer to receive the new position.
        if let Some(out) = unsafe { position.as_mut() } {
            *out = new_position;
        }
        Ok(())
    }

    fn Stat(&self, stat: *mut STATSTG, _: &STATFLAG) -> Result<()> {
        if stat.is_null() {
            return Err(STG_E_INVALIDPOINTER.into());
        }
        // SAFETY: A non-null STATSTG out pointer is writable per IStream::Stat.
        unsafe {
            stat.write(STATSTG {
                r#type: STGTY_STREAM.0 as u32,
                cbSize: self.length,
                ..STATSTG::default()
            })
        };
        Ok(())
    }

    fn SetSize(&self, _: u64) -> Result<()> {
        Err(STG_E_ACCESSDENIED.into())
    }
    fn CopyTo(
        &self,
        _: windows::core::Ref<IStream>,
        _: u64,
        _: *mut u64,
        _: *mut u64,
    ) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn Commit(&self, _: &STGC) -> Result<()> {
        Ok(())
    }
    fn Revert(&self) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn LockRegion(&self, _: u64, _: u64, _: &LOCKTYPE) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn UnlockRegion(&self, _: u64, _: u64, _: u32) -> Result<()> {
        Err(E_NOTIMPL.into())
    }
    fn Clone(&self) -> Result<IStream> {
        Err(E_NOTIMPL.into())
    }
}
