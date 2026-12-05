//! Linux drop shelf placement, edge geometry, and X11/Wayland trigger monitoring.

use std::path::PathBuf;
use std::process::Command;
use std::sync::atomic::{AtomicBool, AtomicIsize, AtomicU64, AtomicU8, Ordering};
use std::sync::Arc;
use std::time::Duration;

use serde::{Deserialize, Serialize};

use crate::windowing::ClientRect;
use crate::{detect_display_server, DisplayServer};

pub const SHELF_LOGICAL_WIDTH: i32 = 1040;
pub const SHELF_LOGICAL_HEIGHT: i32 = 620;
pub const SHELF_COMPACT_LOGICAL_WIDTH: i32 = 668;
pub const SHELF_COMPACT_LOGICAL_HEIGHT: i32 = 330;
pub const SHELF_DROP_ONLY_LOGICAL_HEIGHT: i32 = 200;
pub const SIDE_SHELF_LOGICAL_WIDTH: i32 = 560;
pub const SIDE_SHELF_LOGICAL_HEIGHT: i32 = 760;
pub const SIDE_COMPACT_LOGICAL_WIDTH: i32 = 344;
pub const SIDE_COMPACT_LOGICAL_HEIGHT: i32 = 560;
pub const SIDE_DROP_ONLY_LOGICAL_HEIGHT: i32 = 296;

static SHELF_VISIBLE: AtomicBool = AtomicBool::new(false);

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "snake_case")]
pub enum ShelfTriggerMode {
    TopEdgeHover,
    ShortcutAndTray,
}

pub fn recommended_shelf_mode() -> ShelfTriggerMode {
    match detect_display_server() {
        DisplayServer::X11 => ShelfTriggerMode::TopEdgeHover,
        DisplayServer::Wayland | DisplayServer::Unknown => ShelfTriggerMode::ShortcutAndTray,
    }
}

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ShelfPresentationMode {
    #[default]
    AlwaysShowRecent,
    DropOnlyOnDrag,
    AlwaysDropOnlyUntilExpanded,
}

impl ShelfPresentationMode {
    pub fn from_str_lossy(raw: &str) -> Self {
        match raw.trim() {
            "dropOnlyOnDrag" => Self::DropOnlyOnDrag,
            "alwaysDropOnlyUntilExpanded" => Self::AlwaysDropOnlyUntilExpanded,
            _ => Self::AlwaysShowRecent,
        }
    }

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::AlwaysShowRecent => "alwaysShowRecent",
            Self::DropOnlyOnDrag => "dropOnlyOnDrag",
            Self::AlwaysDropOnlyUntilExpanded => "alwaysDropOnlyUntilExpanded",
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ShelfExpandTrigger {
    Drag,
    Hover,
    Manual,
    StatusBanner,
}

impl ShelfExpandTrigger {
    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Drag => "drag",
            Self::Hover => "hover",
            Self::Manual => "manual",
            Self::StatusBanner => "statusBanner",
        }
    }
}

pub const fn should_show_recent_strip_on_expand(
    mode: ShelfPresentationMode,
    trigger: ShelfExpandTrigger,
) -> bool {
    match mode {
        ShelfPresentationMode::AlwaysShowRecent => true,
        ShelfPresentationMode::DropOnlyOnDrag => !matches!(trigger, ShelfExpandTrigger::Drag),
        ShelfPresentationMode::AlwaysDropOnlyUntilExpanded => {
            matches!(trigger, ShelfExpandTrigger::Manual)
        }
    }
}

#[derive(Debug, Default, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum ShelfDockEdge {
    #[default]
    Top,
    Left,
    Right,
}

impl ShelfDockEdge {
    pub fn from_str_lossy(raw: &str) -> Self {
        match raw.trim().to_ascii_lowercase().as_str() {
            "left" => Self::Left,
            "right" => Self::Right,
            _ => Self::Top,
        }
    }

    pub const fn as_str(self) -> &'static str {
        match self {
            Self::Top => "top",
            Self::Left => "left",
            Self::Right => "right",
        }
    }

    pub const fn to_u8(self) -> u8 {
        match self {
            Self::Top => 0,
            Self::Left => 1,
            Self::Right => 2,
        }
    }

    pub const fn from_u8(raw: u8) -> Self {
        match raw {
            1 => Self::Left,
            2 => Self::Right,
            _ => Self::Top,
        }
    }
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub struct MonitorRect {
    pub left: i32,
    pub top: i32,
    pub right: i32,
    pub bottom: i32,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct ShelfWindowPlacement {
    pub x: i32,
    pub y: i32,
    pub width: i32,
    pub height: i32,
    pub dpi_scale_percent: u32,
}

pub fn compute_shelf_window_rect_for_edge(
    monitor: MonitorRect,
    work_area: MonitorRect,
    dpi_scale: f64,
    edge: ShelfDockEdge,
) -> ShelfWindowPlacement {
    let scale = dpi_scale.clamp(1.0, 3.0);
    let mon_w = (monitor.right - monitor.left).max(320);
    let mon_h = (monitor.bottom - monitor.top).max(240);
    let work_h = (work_area.bottom - work_area.top).max(240);

    let (width, height, x, y) = match edge {
        ShelfDockEdge::Top => {
            let w = ((SHELF_LOGICAL_WIDTH as f64) * scale).round() as i32;
            let h = ((SHELF_LOGICAL_HEIGHT as f64) * scale).round() as i32;
            let clamped_w = w.min(mon_w);
            let clamped_h = h.min(mon_h);
            let x = monitor.left + (mon_w - clamped_w) / 2;
            (clamped_w, clamped_h, x, monitor.top)
        }
        ShelfDockEdge::Left => {
            let w = ((SIDE_SHELF_LOGICAL_WIDTH as f64) * scale).round() as i32;
            let h = ((SIDE_SHELF_LOGICAL_HEIGHT as f64) * scale).round() as i32;
            let clamped_w = w.min(mon_w);
            let clamped_h = h.min(work_h);
            let y = work_area.top + (work_h - clamped_h) / 2;
            (clamped_w, clamped_h, monitor.left, y)
        }
        ShelfDockEdge::Right => {
            let w = ((SIDE_SHELF_LOGICAL_WIDTH as f64) * scale).round() as i32;
            let h = ((SIDE_SHELF_LOGICAL_HEIGHT as f64) * scale).round() as i32;
            let clamped_w = w.min(mon_w);
            let clamped_h = h.min(work_h);
            let x = monitor.right - clamped_w;
            let y = work_area.top + (work_h - clamped_h) / 2;
            (clamped_w, clamped_h, x, y)
        }
    };

    ShelfWindowPlacement {
        x,
        y,
        width,
        height,
        dpi_scale_percent: (scale * 100.0).round() as u32,
    }
}

pub fn default_compact_capsule_rect_for_edge(
    placement: ShelfWindowPlacement,
    edge: ShelfDockEdge,
) -> ClientRect {
    let scale = (placement.dpi_scale_percent.max(100) as f64) / 100.0;
    match edge {
        ShelfDockEdge::Top => {
            let w = ((SHELF_COMPACT_LOGICAL_WIDTH as f64) * scale)
                .round()
                .min(placement.width as f64) as i32;
            let h = ((SHELF_COMPACT_LOGICAL_HEIGHT as f64) * scale)
                .round()
                .min(placement.height as f64) as i32;
            ClientRect {
                x: (placement.width - w) / 2,
                y: 0,
                width: w,
                height: h,
            }
        }
        ShelfDockEdge::Left => {
            let w = ((SIDE_COMPACT_LOGICAL_WIDTH as f64) * scale)
                .round()
                .min(placement.width as f64) as i32;
            let h = ((SIDE_COMPACT_LOGICAL_HEIGHT as f64) * scale)
                .round()
                .min(placement.height as f64) as i32;
            ClientRect {
                x: 0,
                y: (placement.height - h) / 2,
                width: w,
                height: h,
            }
        }
        ShelfDockEdge::Right => {
            let w = ((SIDE_COMPACT_LOGICAL_WIDTH as f64) * scale)
                .round()
                .min(placement.width as f64) as i32;
            let h = ((SIDE_COMPACT_LOGICAL_HEIGHT as f64) * scale)
                .round()
                .min(placement.height as f64) as i32;
            ClientRect {
                x: placement.width - w,
                y: (placement.height - h) / 2,
                width: w,
                height: h,
            }
        }
    }
}

pub fn default_drop_only_capsule_rect_for_edge(
    placement: ShelfWindowPlacement,
    edge: ShelfDockEdge,
) -> ClientRect {
    let scale = (placement.dpi_scale_percent.max(100) as f64) / 100.0;
    let mut rect = default_compact_capsule_rect_for_edge(placement, edge);
    match edge {
        ShelfDockEdge::Top => {
            rect.height = ((SHELF_DROP_ONLY_LOGICAL_HEIGHT as f64) * scale)
                .round()
                .min(placement.height as f64) as i32;
        }
        ShelfDockEdge::Left | ShelfDockEdge::Right => {
            rect.height = ((SIDE_DROP_ONLY_LOGICAL_HEIGHT as f64) * scale)
                .round()
                .min(placement.height as f64) as i32;
            rect.y = (placement.height - rect.height) / 2;
        }
    }
    rect
}

pub fn configure_shelf_window_for_edge(
    _hwnd_raw: isize,
    edge: ShelfDockEdge,
) -> Result<ShelfWindowPlacement, String> {
    let monitors = crate::capture::enumerate_monitors();
    let primary = monitors
        .iter()
        .find(|m| m.is_primary)
        .or_else(|| monitors.first());
    let mon = match primary {
        Some(m) => MonitorRect {
            left: m.left,
            top: m.top,
            right: m.left + m.width,
            bottom: m.top + m.height,
        },
        None => MonitorRect {
            left: 0,
            top: 0,
            right: 1920,
            bottom: 1080,
        },
    };
    let scale = primary.map(|m| m.scale_factor).unwrap_or(1.0);
    Ok(compute_shelf_window_rect_for_edge(mon, mon, scale, edge))
}

pub fn reposition_shelf_to_cursor_monitor_for_edge(
    hwnd_raw: isize,
    edge: ShelfDockEdge,
) -> Result<ShelfWindowPlacement, String> {
    configure_shelf_window_for_edge(hwnd_raw, edge)
}

pub fn set_shelf_hit_rect(_hwnd_raw: isize, _rect: Option<ClientRect>) {}
pub fn set_shelf_allow_activate_state_only(_hwnd_raw: isize, _allow: bool) {}
pub fn apply_shelf_no_activate_style(_hwnd_raw: isize, _allow: bool) {}
pub fn show_shelf_no_activate(_hwnd_raw: isize) {
    SHELF_VISIBLE.store(true, Ordering::SeqCst);
}
pub fn hide_shelf_native(_hwnd_raw: isize) {
    SHELF_VISIBLE.store(false, Ordering::SeqCst);
}
pub fn is_shelf_window_visible(_hwnd_raw: isize) -> bool {
    SHELF_VISIBLE.load(Ordering::SeqCst)
}
pub fn active_shelf_screen_rect(_hwnd_raw: isize) -> Option<ClientRect> {
    None
}
pub fn install_shelf_subclass(_hwnd_raw: isize) -> bool {
    false
}
pub fn is_external_drag_active() -> bool {
    false
}

#[derive(Clone)]
pub struct ShelfMonitorConfig {
    pub enabled: Arc<AtomicBool>,
    pub hover_trigger_enabled: Arc<AtomicBool>,
    pub dock_edge: Arc<AtomicU8>,
    pub shelf_expanded: Arc<AtomicBool>,
    pub shelf_pinned: Arc<AtomicBool>,
    pub shelf_drag_hovering: Arc<AtomicBool>,
    pub shelf_busy: Arc<AtomicBool>,
    pub shelf_hold_until_ms: Arc<AtomicU64>,
    pub shelf_hwnd: Arc<AtomicIsize>,
}

pub struct TopEdgeDragMonitorHandle {
    stop: Arc<AtomicBool>,
    join: Option<std::thread::JoinHandle<()>>,
}

impl Drop for TopEdgeDragMonitorHandle {
    fn drop(&mut self) {
        self.stop.store(true, Ordering::SeqCst);
        if let Some(j) = self.join.take() {
            let _ = j.join();
        }
    }
}

fn query_x11_cursor_xy() -> Option<(i32, i32)> {
    let out = Command::new("xdotool")
        .args(["getmouselocation", "--shell"])
        .output()
        .ok()?;
    if !out.status.success() {
        return None;
    }
    let text = String::from_utf8_lossy(&out.stdout);
    let mut x = None;
    let mut y = None;
    for line in text.lines() {
        if let Some(v) = line.strip_prefix("X=") {
            x = v.trim().parse().ok();
        } else if let Some(v) = line.strip_prefix("Y=") {
            y = v.trim().parse().ok();
        }
    }
    Some((x?, y?))
}

pub fn start_top_edge_monitor_with_trigger<FOpen, FClose, FYield, FSyncCatcher>(
    config: ShelfMonitorConfig,
    on_open: FOpen,
    on_auto_collapse: FClose,
    _on_system_yield: FYield,
    _on_sync_catcher: FSyncCatcher,
) -> TopEdgeDragMonitorHandle
where
    FOpen: Fn(ShelfExpandTrigger) + Send + 'static,
    FClose: Fn() + Send + 'static,
    FYield: Fn() + Send + 'static,
    FSyncCatcher: Fn(Option<ClientRect>) + Send + 'static,
{
    let stop = Arc::new(AtomicBool::new(false));
    let stop_bg = Arc::clone(&stop);

    let join = if detect_display_server() == DisplayServer::X11 {
        std::thread::Builder::new()
            .name("charkle-linux-shelf-monitor".to_string())
            .spawn(move || {
                let mut consecutive_edge_hits: u8 = 0;
                while !stop_bg.load(Ordering::Relaxed) {
                    if !config.enabled.load(Ordering::Relaxed)
                        || !config.hover_trigger_enabled.load(Ordering::Relaxed)
                    {
                        std::thread::sleep(Duration::from_millis(300));
                        continue;
                    }
                    if let Some((cx, cy)) = query_x11_cursor_xy() {
                        let edge = ShelfDockEdge::from_u8(config.dock_edge.load(Ordering::Relaxed));
                        let at_edge = match edge {
                            ShelfDockEdge::Top => cy <= 2,
                            ShelfDockEdge::Left => cx <= 2,
                            ShelfDockEdge::Right => cx >= 1917,
                        };
                        if at_edge && !config.shelf_expanded.load(Ordering::Relaxed) {
                            consecutive_edge_hits = consecutive_edge_hits.saturating_add(1);
                            if consecutive_edge_hits >= 2 {
                                consecutive_edge_hits = 0;
                                on_open(ShelfExpandTrigger::Hover);
                            }
                        } else {
                            consecutive_edge_hits = 0;
                            if config.shelf_expanded.load(Ordering::Relaxed)
                                && !config.shelf_pinned.load(Ordering::Relaxed)
                                && !config.shelf_drag_hovering.load(Ordering::Relaxed)
                                && !config.shelf_busy.load(Ordering::Relaxed)
                                && cy > 420
                            {
                                on_auto_collapse();
                            }
                        }
                    } else {
                        // xdotool unavailable; avoid busy looping
                        std::thread::sleep(Duration::from_secs(2));
                    }
                    std::thread::sleep(Duration::from_millis(120));
                }
            })
            .ok()
    } else {
        None
    };

    TopEdgeDragMonitorHandle { stop, join }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ShelfDropPayload {
    Files(Vec<PathBuf>),
    Url(String),
    Text(String),
}

impl ShelfDropPayload {
    pub fn item_count(&self) -> usize {
        match self {
            Self::Files(paths) => paths.len().max(1),
            Self::Url(_) | Self::Text(_) => 1,
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum ShelfDropEvent {
    Enter {
        count: usize,
    },
    Over,
    Leave,
    Drop {
        payload: ShelfDropPayload,
        modifier_override: Option<charkle_types::models::core::LocalImportMode>,
    },
}

pub type ShelfDropCallback = Arc<dyn Fn(ShelfDropEvent) + Send + Sync>;

pub fn sync_shelf_drop_catcher(_shelf_hwnd_raw: isize, _screen_rect: Option<ClientRect>) {}
pub fn install_shelf_drop_target(_shelf_hwnd_raw: isize, _callback: ShelfDropCallback) -> usize {
    0
}
pub fn refresh_shelf_drop_targets(_shelf_hwnd_raw: isize) -> usize {
    0
}
