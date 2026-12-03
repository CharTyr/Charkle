//! Shared local file import transfer verification (`ask | copy | move`).
//!
//! Strictly OS-agnostic so both Windows (`charkle-platform-win` / `src-tauri`) and Android
//! (`charkle-android-ffi`) share identical movable-source filtering, protected-root exclusion,
//! 16-level directory scanning, TOCTOU-safe SHA-256 verification, and summary formatting.

pub mod local_import_transfer;

pub use local_import_transfer::{LocalImportFileSnapshot, LocalImportSurface, LocalImportTransfer};
