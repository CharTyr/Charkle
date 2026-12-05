use crate::{PlatformError, PlatformResult};
use std::path::Path;

/// Moves a file or directory to the FreeDesktop.org Trash.
pub fn move_to_trash(path: &Path) -> PlatformResult<()> {
    trash::delete(path).map_err(|e| PlatformError::DesktopService(format!("trash delete failed: {e}")))
}

/// Moves multiple paths to the FreeDesktop.org Trash in one operation.
pub fn move_all_to_trash<P: AsRef<Path>>(paths: &[P]) -> PlatformResult<()> {
    trash::delete_all(paths)
        .map_err(|e| PlatformError::DesktopService(format!("trash delete_all failed: {e}")))
}
