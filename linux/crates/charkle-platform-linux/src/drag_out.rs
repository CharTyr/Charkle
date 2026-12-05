use std::path::PathBuf;

/// Formats file paths as RFC 2483 `text/uri-list` for GTK3/Wayland drag-out interoperability
/// with Krita, GIMP, Blender, Inkscape, and browsers.
pub fn encode_uri_list(paths: &[PathBuf]) -> String {
    paths
        .iter()
        .map(|p| format!("file://{}", p.to_string_lossy()))
        .collect::<Vec<_>>()
        .join("\r\n")
}
