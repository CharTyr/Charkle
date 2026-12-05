//! Linux window chrome, surface state, TTL-cached GNOME accent detection, and resize hit-test constants.

use std::process::Command;
use std::sync::{Arc, Mutex, OnceLock};
use std::time::{Duration, Instant};

use serde::{Deserialize, Serialize};

use crate::{detect_environment, DisplayServer};

const ACCENT_CACHE_TTL: Duration = Duration::from_secs(15);
static ACCENT_CACHE: OnceLock<Mutex<Option<(Instant, Option<String>)>>> = OnceLock::new();

pub const HIT_LEFT: isize = 10;
pub const HIT_RIGHT: isize = 11;
pub const HIT_TOP: isize = 12;
pub const HIT_TOPLEFT: isize = 13;
pub const HIT_TOPRIGHT: isize = 14;
pub const HIT_BOTTOM: isize = 15;
pub const HIT_BOTTOMLEFT: isize = 16;
pub const HIT_BOTTOMRIGHT: isize = 17;

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum BackdropKind {
    Mica,
    SolidFallback,
}

#[derive(Debug, Clone, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct WindowSurfaceState {
    pub build_number: u32,
    pub backdrop: BackdropKind,
    pub is_dark: bool,
    pub transparency_enabled: bool,
    pub animations_enabled: bool,
    pub snap_layouts_supported: bool,
    #[serde(default)]
    pub system_accent_hex: Option<String>,
    #[serde(default)]
    pub desktop_backdrop_hex: Option<String>,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ClientRect {
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
}

impl ClientRect {
    pub fn contains(self, px: i32, py: i32) -> bool {
        self.width > 0
            && self.height > 0
            && px >= self.x
            && px < self.x.saturating_add(self.width)
            && py >= self.y
            && py < self.y.saturating_add(self.height)
    }
}

#[derive(Debug, Clone, Serialize, Deserialize)]
pub struct LinuxWindowHints {
    pub use_custom_titlebar: bool,
    pub disable_dmabuf_renderer: bool,
    pub supports_window_positioning: bool,
}

pub fn recommended_window_hints() -> LinuxWindowHints {
    let env = detect_environment();
    LinuxWindowHints {
        use_custom_titlebar: true,
        disable_dmabuf_renderer: env.is_kylin_or_xinchuang || env.arch == "aarch64",
        supports_window_positioning: env.display_server == DisplayServer::X11,
    }
}

pub type SurfaceChangeCallback = Arc<dyn Fn(WindowSurfaceState) + Send + Sync + 'static>;

fn read_gnome_accent_hex_uncached() -> Option<String> {
    let out = Command::new("gsettings")
        .args(["get", "org.gnome.desktop.interface", "accent-color"])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let name = String::from_utf8_lossy(&out.stdout)
        .trim()
        .trim_matches('\'')
        .to_ascii_lowercase();
    let hex = match name.as_str() {
        "blue" => "#3584E4",
        "teal" => "#2190A4",
        "green" => "#3A944A",
        "yellow" => "#C88800",
        "orange" => "#ED5B00",
        "red" => "#E62D42",
        "pink" => "#D56199",
        "purple" => "#9141AC",
        "slate" => "#6F8396",
        _ => return None,
    };
    Some(hex.to_string())
}

fn read_gnome_accent_hex() -> Option<String> {
    let cache = ACCENT_CACHE.get_or_init(|| Mutex::new(None));
    if let Ok(guard) = cache.lock() {
        if let Some((ts, ref cached)) = *guard {
            if ts.elapsed() < ACCENT_CACHE_TTL {
                return cached.clone();
            }
        }
    }
    let fresh = read_gnome_accent_hex_uncached();
    if let Ok(mut guard) = cache.lock() {
        *guard = Some((Instant::now(), fresh.clone()));
    }
    fresh
}

pub fn read_desktop_backdrop_hex() -> Option<String> {
    read_gnome_accent_hex()
}

pub fn apply_window_chrome(_hwnd_raw: isize, is_dark: bool) -> WindowSurfaceState {
    let accent = read_gnome_accent_hex();
    WindowSurfaceState {
        build_number: 0,
        backdrop: BackdropKind::SolidFallback,
        is_dark,
        transparency_enabled: true,
        animations_enabled: true,
        snap_layouts_supported: false,
        system_accent_hex: accent.clone(),
        desktop_backdrop_hex: accent,
    }
}

pub fn set_window_fullscreen_chrome(hwnd_raw: isize, _is_fullscreen: bool) -> WindowSurfaceState {
    apply_window_chrome(hwnd_raw, false)
}

pub fn is_window_fullscreen_chrome_active(_hwnd_raw: isize) -> bool {
    false
}

pub fn update_maximize_button_rect(_hwnd: isize, _rect: Option<ClientRect>) {}

pub fn update_cached_window_desktop_backdrop(_hwnd: isize, _hex: Option<String>) -> bool {
    false
}

pub fn register_surface_change_callback<F>(_hwnd: isize, _callback: F)
where
    F: Fn(WindowSurfaceState) + Send + Sync + 'static,
{
}

pub fn install_snap_layout_subclass(_hwnd_raw: isize) -> bool {
    false
}

pub fn start_native_window_resize(_hwnd_raw: isize, _hit_test: isize) -> bool {
    false
}
