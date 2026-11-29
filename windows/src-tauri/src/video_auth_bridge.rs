//! Native Windows WebView2 login bridge for high-resolution video platforms
//! (`Bilibili`, `YouTube`, `Douyin`).
//!
//! - Uses a dedicated persistent WebView2 profile directory (`<data_dir>/video-auth-webview2`)
//!   so QR code login, 2FA, passkeys, and captchas work natively inside official login pages.
//! - Reads all cookies (including `HttpOnly` credentials such as Bilibili `SESSDATA`, YouTube
//!   `__Secure-3PSID`/`SID`/`SAPISID`, and Douyin `sessionid`) via `ICoreWebView2CookieManager`.
//! - Persists verified sessions exclusively into `WinCredentialVault` (DPAPI / Windows
//!   Credential Manager) via `VideoAuthVaultStore` — zero plaintext cookie files on disk.
//! - Runs a lightweight 1.2s session poll ONLY while the login window is open (zero idle CPU).

#![allow(unsafe_code)]

use std::collections::HashSet;
use std::path::PathBuf;
use std::sync::atomic::{AtomicU64, Ordering};
use std::sync::{Arc, Mutex};
use std::time::Duration;

use charkle_core::error::{CoreError, CoreResult};
use charkle_core::media::{
    build_verified_account_status, has_authenticated_cookies, StoredVideoPlatformSession,
    VideoAuthPlatform, VideoAuthVaultStore, VideoCookieEntry, VideoPlatformAccountStatus,
    STREAM_BROWSER_UA,
};
use serde::Serialize;
use tauri::webview::PageLoadEvent;
use tauri::{AppHandle, Emitter, Manager, WebviewUrl, WebviewWindowBuilder, WindowEvent};
use tokio::sync::Mutex as AsyncMutex;
use url::Url;

const VIDEO_AUTH_LOGIN_LABEL: &str = "video-auth-login";
const VIDEO_AUTH_CLEAR_LABEL_PREFIX: &str = "video-auth-clear";

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct VideoAuthChangedEvent {
    pub platform: VideoAuthPlatform,
    pub status: VideoPlatformAccountStatus,
    pub auto_closed: bool,
}

pub struct VideoPlatformAuthBridge {
    app: AppHandle,
    profile_dir: PathBuf,
    vault_store: VideoAuthVaultStore,
    window_lock: Arc<AsyncMutex<()>>,
    active_platform: Arc<Mutex<Option<VideoAuthPlatform>>>,
    session_generation: Arc<AtomicU64>,
}

impl VideoPlatformAuthBridge {
    pub fn new(app: AppHandle, data_dir: PathBuf, vault_store: VideoAuthVaultStore) -> Self {
        let profile_dir = data_dir.join("video-auth-webview2");
        let _ = std::fs::create_dir_all(&profile_dir);
        Self {
            app,
            profile_dir,
            vault_store,
            window_lock: Arc::new(AsyncMutex::new(())),
            active_platform: Arc::new(Mutex::new(None)),
            session_generation: Arc::new(AtomicU64::new(0)),
        }
    }

    pub async fn list_accounts(&self) -> Vec<VideoPlatformAccountStatus> {
        self.vault_store.list_statuses().await
    }

    /// Opens (or focuses / navigates) the native WebView2 login window for `platform` and starts a
    /// window-scoped completion detector that auto-captures cookies into DPAPI vault and closes
    /// the window once authenticated.
    ///
    /// When `clear_existing` is `true` (e.g., switching to a VIP account), clears stored vault
    /// credentials and WebView2 cookies for `platform` before navigating so the poller does not
    /// immediately auto-close on the previous account's cookies.
    ///
    /// MUST be called from an `async` Tauri command / Tokio worker thread (never synchronously on
    /// the Win32 WebView2 UI thread) to avoid the Windows WebView2 re-entrancy deadlock (`wry#583`).
    pub async fn open_login_window(
        &self,
        platform: VideoAuthPlatform,
        clear_existing: bool,
    ) -> CoreResult<()> {
        let _guard = self.window_lock.lock().await;
        if clear_existing {
            let _ = self.vault_store.clear_session(platform).await;
        }
        let gen_id = self.session_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let prev_platform = if let Ok(mut guard) = self.active_platform.lock() {
            let prev = *guard;
            *guard = Some(platform);
            prev
        } else {
            None
        };

        let login_url = Url::parse(platform.login_url())
            .map_err(|e| CoreError::InvalidPayload(format!("无效的登录地址：{e}")))?;
        let window_title = format!("登录 {} 以解锁高清视频", platform.display_name());

        // Reuse the existing login window cleanly instead of racing `destroy()` + immediate
        // same-label `WebviewWindowBuilder::build()` against async Win32 HWND teardown.
        if let Some(existing) = self.app.get_webview_window(VIDEO_AUTH_LOGIN_LABEL) {
            if clear_existing {
                clear_platform_cookies_from_webview(&existing, platform).await;
            }
            if prev_platform != Some(platform) || clear_existing {
                let _ = existing.set_title(&window_title);
                let _ = existing.navigate(login_url);
            }
            let _ = existing.unminimize();
            let _ = existing.show();
            let _ = existing.set_focus();
            self.spawn_login_poller(platform, gen_id);
            return Ok(());
        }

        if clear_existing {
            self.clear_cookies_via_ephemeral_webview_locked(platform)
                .await;
            // Re-advance generation after ephemeral clear helper used a sequence number.
        }
        let poll_gen_id = self.session_generation.fetch_add(1, Ordering::SeqCst) + 1;

        let _ = std::fs::create_dir_all(&self.profile_dir);

        let app_for_load = self.app.clone();
        let active_for_load = Arc::clone(&self.active_platform);
        let app_for_close = self.app.clone();
        let vault_for_close = self.vault_store.clone();
        let active_for_close = Arc::clone(&self.active_platform);
        let gen_for_close = Arc::clone(&self.session_generation);

        let win = WebviewWindowBuilder::new(
            &self.app,
            VIDEO_AUTH_LOGIN_LABEL,
            WebviewUrl::External(login_url),
        )
        .title(&window_title)
        .inner_size(1040.0, 740.0)
        .min_inner_size(760.0, 560.0)
        .center()
        .resizable(true)
        .visible(true)
        .focused(true)
        .data_directory(self.profile_dir.clone())
        .user_agent(STREAM_BROWSER_UA)
        .on_page_load(move |_win, payload| {
            if matches!(payload.event(), PageLoadEvent::Finished) {
                let current_platform = active_for_load
                    .lock()
                    .ok()
                    .and_then(|g| *g)
                    .unwrap_or(platform);
                let _ = app_for_load.emit("video-auth:page-loaded", current_platform);
            }
        })
        .build()
        .map_err(|e| {
            if let Ok(mut guard) = self.active_platform.lock() {
                if *guard == Some(platform) {
                    *guard = None;
                }
            }
            CoreError::InvalidOperation(format!(
                "无法打开 {} 登录窗口：{e}",
                platform.display_name()
            ))
        })?;

        let expected_gen_for_close = poll_gen_id;
        win.on_window_event(move |event| {
            if matches!(event, WindowEvent::Destroyed) {
                // Only clear `active_platform` if no newer login session has already superseded it.
                if gen_for_close.load(Ordering::SeqCst) > expected_gen_for_close
                    && app_for_close
                        .get_webview_window(VIDEO_AUTH_LOGIN_LABEL)
                        .is_some()
                {
                    return;
                }
                let closed_platform = active_for_close.lock().ok().and_then(|mut g| g.take());
                let Some(closed_platform) = closed_platform else {
                    return;
                };
                gen_for_close.fetch_add(1, Ordering::SeqCst);
                let app_emit = app_for_close.clone();
                let vault = vault_for_close.clone();
                tauri::async_runtime::spawn(async move {
                    let status = match vault.load_session(closed_platform).await {
                        Ok(Some(s)) => s.status,
                        _ => VideoPlatformAccountStatus::signed_out(closed_platform),
                    };
                    let _ = app_emit.emit(
                        "video-auth:changed",
                        VideoAuthChangedEvent {
                            platform: closed_platform,
                            status,
                            auto_closed: false,
                        },
                    );
                });
            }
        });

        self.spawn_login_poller(platform, poll_gen_id);
        Ok(())
    }

    fn spawn_login_poller(&self, platform: VideoAuthPlatform, gen_id: u64) {
        // Window-scoped completion poller (terminates immediately once window closes or authenticates).
        let app_poll = self.app.clone();
        let vault_poll = self.vault_store.clone();
        let gen_poll = Arc::clone(&self.session_generation);
        let active_poll = Arc::clone(&self.active_platform);
        tauri::async_runtime::spawn(async move {
            // Brief initial grace window so existing session or login page finishes loading.
            tokio::time::sleep(Duration::from_millis(1200)).await;
            for _ in 0..300 {
                if gen_poll.load(Ordering::SeqCst) != gen_id {
                    return;
                }
                let Some(login_win) = app_poll.get_webview_window(VIDEO_AUTH_LOGIN_LABEL) else {
                    return;
                };
                let Some(cookies) = read_platform_cookies_from_webview(&login_win, platform).await
                else {
                    return;
                };
                if has_authenticated_cookies(platform, &cookies) {
                    let status = build_verified_account_status(platform, &cookies, None).await;
                    if status.signed_in {
                        let session = StoredVideoPlatformSession {
                            status: status.clone(),
                            cookies,
                        };
                        if vault_poll.save_session(&session).await.is_ok() {
                            if let Ok(mut guard) = active_poll.lock() {
                                if *guard == Some(platform) {
                                    *guard = None;
                                }
                            }
                            // Bump generation before closing so Destroyed handler doesn't emit a duplicate event.
                            gen_poll.fetch_add(1, Ordering::SeqCst);
                            let _ = login_win.close();
                            let _ = app_poll.emit(
                                "video-auth:changed",
                                VideoAuthChangedEvent {
                                    platform,
                                    status,
                                    auto_closed: true,
                                },
                            );
                            return;
                        }
                    }
                }
                tokio::time::sleep(Duration::from_millis(1200)).await;
            }
        });
    }

    pub async fn close_login_window(&self) {
        let _guard = self.window_lock.lock().await;
        self.session_generation.fetch_add(1, Ordering::SeqCst);
        if let Some(win) = self.app.get_webview_window(VIDEO_AUTH_LOGIN_LABEL) {
            let _ = win.close();
        }
    }

    pub fn destroy_all_windows(&self) {
        self.session_generation.fetch_add(1, Ordering::SeqCst);
        if let Ok(mut guard) = self.active_platform.lock() {
            *guard = None;
        }
        for (label, win) in self.app.webview_windows() {
            if label == VIDEO_AUTH_LOGIN_LABEL || label.starts_with(VIDEO_AUTH_CLEAR_LABEL_PREFIX) {
                let _ = win.destroy();
            }
        }
    }

    /// Checks and refreshes the active login status for `platform`, capturing live cookies if the
    /// login window is currently open or re-verifying stored encrypted session cookies.
    pub async fn check_session(
        &self,
        platform: VideoAuthPlatform,
    ) -> CoreResult<VideoPlatformAccountStatus> {
        // 1. If the login window is currently open for THIS platform, capture live cookies directly.
        let active_for_this_platform = self
            .active_platform
            .lock()
            .ok()
            .is_some_and(|g| *g == Some(platform));
        if active_for_this_platform {
            if let Some(win) = self.app.get_webview_window(VIDEO_AUTH_LOGIN_LABEL) {
                let cookies = read_platform_cookies_from_webview(&win, platform)
                    .await
                    .unwrap_or_default();
                if has_authenticated_cookies(platform, &cookies) {
                    let status = build_verified_account_status(platform, &cookies, None).await;
                    if status.signed_in {
                        let session = StoredVideoPlatformSession {
                            status: status.clone(),
                            cookies,
                        };
                        self.vault_store.save_session(&session).await?;
                        if let Ok(mut guard) = self.active_platform.lock() {
                            if *guard == Some(platform) {
                                *guard = None;
                            }
                        }
                        self.session_generation.fetch_add(1, Ordering::SeqCst);
                        let _ = win.close();
                        let _ = self.app.emit(
                            "video-auth:changed",
                            VideoAuthChangedEvent {
                                platform,
                                status: status.clone(),
                                auto_closed: true,
                            },
                        );
                        return Ok(status);
                    }
                }
            }
        }

        // 2. Otherwise inspect the stored encrypted vault session and refresh Bilibili VIP info.
        if let Some(stored) = self.vault_store.load_session(platform).await? {
            if platform == VideoAuthPlatform::Bilibili {
                let refreshed = build_verified_account_status(
                    platform,
                    &stored.cookies,
                    stored.status.display_name.clone(),
                )
                .await;
                if refreshed.signed_in {
                    let updated = StoredVideoPlatformSession {
                        status: refreshed.clone(),
                        cookies: stored.cookies,
                    };
                    let _ = self.vault_store.save_session(&updated).await;
                    return Ok(refreshed);
                } else {
                    // Server explicitly rejected expired/revoked SESSDATA: clear stale vault entry.
                    let _ = self.vault_store.clear_session(platform).await;
                    let signed_out = VideoPlatformAccountStatus::signed_out(platform);
                    let _ = self.app.emit(
                        "video-auth:changed",
                        VideoAuthChangedEvent {
                            platform,
                            status: signed_out.clone(),
                            auto_closed: false,
                        },
                    );
                    return Ok(signed_out);
                }
            }
            return Ok(stored.status);
        }

        Ok(VideoPlatformAccountStatus::signed_out(platform))
    }

    /// Signs out of `platform`: removes encrypted credentials from `WinCredentialVault` and
    /// clears matching cookies from the dedicated WebView2 profile so re-login allows switching
    /// accounts cleanly.
    pub async fn sign_out(
        &self,
        platform: VideoAuthPlatform,
    ) -> CoreResult<VideoPlatformAccountStatus> {
        self.vault_store.clear_session(platform).await?;

        {
            let _guard = self.window_lock.lock().await;
            if let Some(win) = self.app.get_webview_window(VIDEO_AUTH_LOGIN_LABEL) {
                clear_platform_cookies_from_webview(&win, platform).await;
                let was_active_for_platform = if let Ok(mut active) = self.active_platform.lock() {
                    if *active == Some(platform) {
                        *active = None;
                        true
                    } else {
                        false
                    }
                } else {
                    false
                };
                if was_active_for_platform {
                    self.session_generation.fetch_add(1, Ordering::SeqCst);
                    let _ = win.close();
                }
            } else {
                // Briefly spin up an offscreen hidden WebView2 bound to the same profile to purge cookies.
                self.clear_cookies_via_ephemeral_webview_locked(platform)
                    .await;
            }
        }

        let signed_out = VideoPlatformAccountStatus::signed_out(platform);
        let _ = self.app.emit(
            "video-auth:changed",
            VideoAuthChangedEvent {
                platform,
                status: signed_out.clone(),
                auto_closed: false,
            },
        );
        Ok(signed_out)
    }

    async fn clear_cookies_via_ephemeral_webview_locked(&self, platform: VideoAuthPlatform) {
        let Ok(url) = Url::parse("about:blank") else {
            return;
        };
        let _ = std::fs::create_dir_all(&self.profile_dir);
        let seq = self.session_generation.fetch_add(1, Ordering::SeqCst) + 1;
        let label = format!("{VIDEO_AUTH_CLEAR_LABEL_PREFIX}-{seq}");
        let Ok(win) = WebviewWindowBuilder::new(&self.app, &label, WebviewUrl::External(url))
            .title("")
            .inner_size(320.0, 200.0)
            .position(-32000.0, -32000.0)
            .decorations(false)
            .shadow(false)
            .visible(false)
            .focused(false)
            .skip_taskbar(true)
            .disable_drag_drop_handler()
            .data_directory(self.profile_dir.clone())
            .build()
        else {
            return;
        };

        // Retry with brief backoff until WebView2 finishes cold initialization and confirms deletion.
        for attempt in 0..6 {
            tokio::time::sleep(Duration::from_millis(if attempt == 0 { 180 } else { 200 })).await;
            if clear_platform_cookies_from_webview(&win, platform).await {
                break;
            }
        }
        let _ = win.destroy();
    }
}

#[cfg(target_os = "windows")]
struct CoTaskMemPwstr(windows::core::PWSTR);

#[cfg(target_os = "windows")]
impl CoTaskMemPwstr {
    fn into_string_or(self, fallback: &str) -> String {
        if self.0.is_null() {
            return fallback.to_string();
        }
        // SAFETY: `self.0` was populated by a successful WebView2 COM getter returning a
        // NUL-terminated UTF-16 CoTaskMem buffer, and remains valid until `Drop` frees it.
        let s = unsafe { self.0.to_string() }.unwrap_or_default();
        if s.is_empty() {
            fallback.to_string()
        } else {
            s
        }
    }
}

#[cfg(target_os = "windows")]
impl Drop for CoTaskMemPwstr {
    fn drop(&mut self) {
        if !self.0.is_null() {
            // SAFETY: Non-null PWSTR returned by WebView2 COM getters is allocated with
            // `CoTaskMemAlloc` and owned by the caller to release once via `CoTaskMemFree`.
            unsafe {
                windows::Win32::System::Com::CoTaskMemFree(Some(self.0 .0 as _));
            }
            self.0 = windows::core::PWSTR::null();
        }
    }
}

#[cfg(target_os = "windows")]
async fn read_cookies_for_uri(
    win: &tauri::WebviewWindow,
    uri: &str,
) -> Option<Vec<VideoCookieEntry>> {
    use tokio::sync::oneshot;
    use webview2_com::GetCookiesCompletedHandler;
    use webview2_com::Microsoft::Web::WebView2::Win32::ICoreWebView2_2;
    use windows::core::{Interface, BOOL, HSTRING, PWSTR};

    let (tx, rx) = oneshot::channel::<Vec<VideoCookieEntry>>();
    let slot = Arc::new(Mutex::new(Some(tx)));
    let uri_hstring = HSTRING::from(uri);

    let dispatch = win.with_webview(move |platform_wv| {
        let send_now = |items: Vec<VideoCookieEntry>| {
            if let Ok(mut guard) = slot.lock() {
                if let Some(sender) = guard.take() {
                    let _ = sender.send(items);
                }
            }
        };

        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            // SAFETY: `with_webview` runs on the Win32 UI thread owning the live WebView2 controller.
            let Ok(core) = (unsafe { platform_wv.controller().CoreWebView2() }) else {
                send_now(Vec::new());
                return;
            };
            let Ok(core2) = core.cast::<ICoreWebView2_2>() else {
                send_now(Vec::new());
                return;
            };
            // SAFETY: `core2` is a valid `ICoreWebView2_2` COM interface on its owning UI thread.
            let Ok(manager) = (unsafe { core2.CookieManager() }) else {
                send_now(Vec::new());
                return;
            };

            let slot_cb = Arc::clone(&slot);
            let handler = GetCookiesCompletedHandler::create(Box::new(move |hr, list| {
                let items = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    let mut items = Vec::new();
                    if hr.is_ok() {
                        if let Some(list) = list {
                            let mut count = 0u32;
                            // SAFETY: `list` is a valid `ICoreWebView2CookieList` passed by WebView2.
                            if unsafe { list.Count(&mut count) }.is_ok() {
                                for idx in 0..count {
                                    // SAFETY: `idx < count` verified by `list.Count` above.
                                    if let Ok(cookie) = unsafe { list.GetValueAtIndex(idx) } {
                                        let mut name_ptr = PWSTR::null();
                                        // SAFETY: COM out-param `name_ptr` receives an owned CoTaskMem UTF-16 string.
                                        let name = if unsafe { cookie.Name(&mut name_ptr) }.is_ok()
                                        {
                                            CoTaskMemPwstr(name_ptr).into_string_or("")
                                        } else {
                                            String::new()
                                        };

                                        let mut val_ptr = PWSTR::null();
                                        // SAFETY: COM out-param `val_ptr` receives an owned CoTaskMem UTF-16 string.
                                        let value = if unsafe { cookie.Value(&mut val_ptr) }.is_ok()
                                        {
                                            CoTaskMemPwstr(val_ptr).into_string_or("")
                                        } else {
                                            String::new()
                                        };

                                        let mut domain_ptr = PWSTR::null();
                                        // SAFETY: COM out-param `domain_ptr` receives an owned CoTaskMem UTF-16 string.
                                        let domain =
                                            if unsafe { cookie.Domain(&mut domain_ptr) }.is_ok() {
                                                CoTaskMemPwstr(domain_ptr).into_string_or("")
                                            } else {
                                                String::new()
                                            };

                                        let mut path_ptr = PWSTR::null();
                                        // SAFETY: COM out-param `path_ptr` receives an owned CoTaskMem UTF-16 string.
                                        let path = if unsafe { cookie.Path(&mut path_ptr) }.is_ok()
                                        {
                                            CoTaskMemPwstr(path_ptr).into_string_or("/")
                                        } else {
                                            "/".to_string()
                                        };

                                        let mut expires_f64: f64 = -1.0;
                                        // SAFETY: `cookie` is a valid `ICoreWebView2Cookie`; primitive out-param is stack-owned.
                                        let _ = unsafe { cookie.Expires(&mut expires_f64) };
                                        let mut is_session = BOOL(0);
                                        // SAFETY: `cookie` is a valid `ICoreWebView2Cookie`; `BOOL` out-param is stack-owned.
                                        let _ = unsafe { cookie.IsSession(&mut is_session) };
                                        let expires = if is_session.as_bool()
                                            || !expires_f64.is_finite()
                                            || expires_f64 <= 0.0
                                        {
                                            0
                                        } else {
                                            expires_f64.round() as i64
                                        };

                                        let mut is_secure = BOOL(0);
                                        // SAFETY: `cookie` is a valid `ICoreWebView2Cookie`; `BOOL` out-param is stack-owned.
                                        let _ = unsafe { cookie.IsSecure(&mut is_secure) };

                                        if !name.is_empty() && !domain.is_empty() {
                                            let include_subdomains = domain.starts_with('.');
                                            items.push(VideoCookieEntry {
                                                domain,
                                                include_subdomains,
                                                path,
                                                secure: is_secure.as_bool(),
                                                expires,
                                                name,
                                                value,
                                            });
                                        }
                                    }
                                }
                            }
                        }
                    }
                    items
                }))
                .unwrap_or_default();
                let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    if let Ok(mut guard) = slot_cb.lock() {
                        if let Some(sender) = guard.take() {
                            let _ = sender.send(items);
                        }
                    }
                }));
                Ok(())
            }));

            // SAFETY: `manager` is a live `ICoreWebView2CookieManager`; `&uri_hstring` and `&handler`
            // are valid COM parameters for the duration of the `GetCookies` call.
            if unsafe { manager.GetCookies(&uri_hstring, &handler) }.is_err() {
                send_now(Vec::new());
            }
        }));
    });

    if dispatch.is_err() {
        return None;
    }
    Some(
        tokio::time::timeout(Duration::from_secs(4), rx)
            .await
            .ok()
            .and_then(Result::ok)
            .unwrap_or_default(),
    )
}

#[cfg(not(target_os = "windows"))]
async fn read_cookies_for_uri(
    _win: &tauri::WebviewWindow,
    _uri: &str,
) -> Option<Vec<VideoCookieEntry>> {
    Some(Vec::new())
}

async fn read_platform_cookies_from_webview(
    win: &tauri::WebviewWindow,
    platform: VideoAuthPlatform,
) -> Option<Vec<VideoCookieEntry>> {
    let mut combined = Vec::new();
    let mut seen = HashSet::new();
    for uri in platform.cookie_query_urls() {
        let batch = read_cookies_for_uri(win, uri).await?;
        for cookie in batch {
            let key = format!("{}|{}|{}", cookie.domain, cookie.path, cookie.name);
            if seen.insert(key) {
                combined.push(cookie);
            }
        }
    }
    Some(combined)
}

#[cfg(target_os = "windows")]
async fn clear_cookies_for_uri(win: &tauri::WebviewWindow, uri: &str) -> bool {
    use tokio::sync::oneshot;
    use webview2_com::GetCookiesCompletedHandler;
    use webview2_com::Microsoft::Web::WebView2::Win32::ICoreWebView2_2;
    use windows::core::{Interface, HSTRING};

    let (tx, rx) = oneshot::channel::<bool>();
    let slot = Arc::new(Mutex::new(Some(tx)));
    let uri_hstring = HSTRING::from(uri);

    let dispatch = win.with_webview(move |platform_wv| {
        let finish = |ok: bool| {
            if let Ok(mut guard) = slot.lock() {
                if let Some(sender) = guard.take() {
                    let _ = sender.send(ok);
                }
            }
        };
        let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
            // SAFETY: `with_webview` runs on the Win32 UI thread owning the live WebView2 controller.
            let Ok(core) = (unsafe { platform_wv.controller().CoreWebView2() }) else {
                finish(false);
                return;
            };
            let Ok(core2) = core.cast::<ICoreWebView2_2>() else {
                finish(false);
                return;
            };
            // SAFETY: `core2` is a valid `ICoreWebView2_2` COM interface on its owning UI thread.
            let Ok(manager) = (unsafe { core2.CookieManager() }) else {
                finish(false);
                return;
            };
            let manager_cb = manager.clone();
            let slot_cb = Arc::clone(&slot);
            let handler = GetCookiesCompletedHandler::create(Box::new(move |hr, list| {
                let completed = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    if hr.is_ok() {
                        if let Some(list) = list {
                            let mut count = 0u32;
                            // SAFETY: `list` is a valid `ICoreWebView2CookieList` passed by WebView2.
                            if unsafe { list.Count(&mut count) }.is_ok() {
                                for idx in 0..count {
                                    // SAFETY: `idx < count` verified by `list.Count` above.
                                    if let Ok(cookie) = unsafe { list.GetValueAtIndex(idx) } {
                                        // SAFETY: `manager_cb` and `cookie` are valid COM objects on the UI thread.
                                        let _ = unsafe { manager_cb.DeleteCookie(&cookie) };
                                    }
                                }
                            }
                        }
                        true
                    } else {
                        false
                    }
                }))
                .unwrap_or(false);
                let _ = std::panic::catch_unwind(std::panic::AssertUnwindSafe(|| {
                    if let Ok(mut guard) = slot_cb.lock() {
                        if let Some(sender) = guard.take() {
                            let _ = sender.send(completed);
                        }
                    }
                }));
                Ok(())
            }));

            // SAFETY: `manager` is a live `ICoreWebView2CookieManager`; `&uri_hstring` and `&handler`
            // are valid COM parameters for the duration of the `GetCookies` call.
            if unsafe { manager.GetCookies(&uri_hstring, &handler) }.is_err() {
                finish(false);
            }
        }));
    });

    if dispatch.is_err() {
        return false;
    }
    tokio::time::timeout(Duration::from_secs(4), rx)
        .await
        .ok()
        .and_then(Result::ok)
        .unwrap_or(false)
}

#[cfg(not(target_os = "windows"))]
async fn clear_cookies_for_uri(_win: &tauri::WebviewWindow, _uri: &str) -> bool {
    true
}

async fn clear_platform_cookies_from_webview(
    win: &tauri::WebviewWindow,
    platform: VideoAuthPlatform,
) -> bool {
    let mut all_ok = true;
    for uri in platform.cookie_query_urls() {
        if !clear_cookies_for_uri(win, uri).await {
            all_ok = false;
        }
    }
    all_ok
}
