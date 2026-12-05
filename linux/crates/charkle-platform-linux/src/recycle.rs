//! FreeDesktop.org Trash specification recycle bin support.

use std::fmt;
use std::path::Path;

use charkle_types::traits::SiblingTrashProvider;

#[derive(Debug, Clone, PartialEq, Eq)]
pub enum RecycleError {
    NotFound(String),
    UnsupportedVolume(String),
    Cancelled(String),
    Failed(String),
}

impl fmt::Display for RecycleError {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            Self::NotFound(s) => write!(f, "Not found: {s}"),
            Self::UnsupportedVolume(s) => write!(f, "Unsupported volume: {s}"),
            Self::Cancelled(s) => write!(f, "Cancelled: {s}"),
            Self::Failed(s) => write!(f, "Trash failed: {s}"),
        }
    }
}

impl std::error::Error for RecycleError {}

pub fn recycle_path_recoverable(path: &Path) -> Result<(), RecycleError> {
    if !path.exists() {
        return Err(RecycleError::NotFound(path.display().to_string()));
    }
    trash::delete(path).map_err(|e| RecycleError::Failed(e.to_string()))
}

#[derive(Debug, Default, Clone, Copy)]
pub struct LinuxSiblingTrashProvider;

impl SiblingTrashProvider for LinuxSiblingTrashProvider {
    fn trash_file(&self, path: &Path) -> Result<(), String> {
        if !path.exists() {
            return Ok(());
        }
        trash::delete(path).map_err(|e| e.to_string())
    }
}

impl LinuxSiblingTrashProvider {
    pub fn new() -> Self {
        Self
    }
}
