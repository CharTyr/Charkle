use crate::{detect_environment, DisplayServer};
use serde::{Deserialize, Serialize};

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
