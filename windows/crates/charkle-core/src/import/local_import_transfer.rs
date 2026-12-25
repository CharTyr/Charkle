//! Verified local file import transfer (`ORIGINALS_AND_IMPORT_SYNC_SPEC.md` §5.2).
//!
//! Mirrors `Sources/CharkleCore/Import/LocalImportTransfer.swift`:
//! - Filters movable local sources (regular files and non-package directories), excluding symlinks /
//!   reparse points, special imports (PureRef `.pur`, EaglePack `.eaglepack`/`.library`), non-deletable
//!   paths, protected roots, and ancestor directories containing any protected root.
//! - After import finishes, verifies each source's file snapshot + SHA-256 against the actual
//!   created assets' `contentHash` set (re-verifying snapshot after hashing to block TOCTOU races),
//!   and only then invokes the caller-supplied recoverable Trash / Recycle Bin callback.

use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};
use std::time::SystemTime;

use crate::error::CoreResult;
use crate::media::{EaglePackImporter, MediaPipeline, PureRefCodec};
use crate::models::core::{LocalImportMode, LocalImportMoveReport};
use crate::models::media::CaptureInput;
use crate::models::sync::DriveSyncConfig;

const MAX_DIRECTORY_DEPTH: usize = 16;

const SKIPPED_DIRECTORY_NAMES: &[&str] = &[
    ".git",
    ".svn",
    ".hg",
    "node_modules",
    "__MACOSX",
    ".Trash",
    ".build",
    "DerivedData",
];

const PACKAGE_DIRECTORY_EXTENSIONS: &[&str] = &[
    "app",
    "bundle",
    "framework",
    "pkg",
    "mpkg",
    "kext",
    "plugin",
    "prefpane",
    "qlgenerator",
    "mdimporter",
    "key",
    "pages",
    "numbers",
    "rtfd",
    "scnassets",
    "xcodeproj",
    "xcworkspace",
    "playground",
    "eaglepack",
    "library",
];

/// Surface from which a local file import was triggered (`mainWindow` may prompt when `ask`;
/// `background` surfaces such as the Top-Edge Drop Shelf and global clipboard hotkey resolve
/// `ask` to `copy`).
#[derive(Debug, Clone, Copy, PartialEq, Eq)]
pub enum LocalImportSurface {
    MainWindow,
    Background,
}

#[derive(Debug, Clone, Copy, PartialEq, Eq)]
enum EntryKind {
    Regular,
    Directory,
}

/// TOCTOU-resistant filesystem snapshot of a local source entry.
#[derive(Debug, Clone, PartialEq, Eq)]
pub struct LocalImportFileSnapshot {
    kind: EntryKind,
    #[cfg(unix)]
    dev: u64,
    #[cfg(unix)]
    ino: u64,
    #[cfg(not(unix))]
    canonical: PathBuf,
    size: u64,
    modified: SystemTime,
}

impl LocalImportFileSnapshot {
    pub fn read(path: &Path) -> Option<Self> {
        let meta = fs::symlink_metadata(path).ok()?;
        let ft = meta.file_type();
        if ft.is_symlink() || is_windows_reparse_point(&meta) {
            return None;
        }
        let kind = if ft.is_file() {
            EntryKind::Regular
        } else if ft.is_dir() {
            EntryKind::Directory
        } else {
            return None;
        };
        let modified = meta.modified().ok()?;
        #[cfg(unix)]
        {
            use std::os::unix::fs::MetadataExt;
            Some(Self {
                kind,
                dev: meta.dev(),
                ino: meta.ino(),
                size: meta.len(),
                modified,
            })
        }
        #[cfg(not(unix))]
        {
            let canonical = fs::canonicalize(path).ok()?;
            Some(Self {
                kind,
                canonical,
                size: meta.len(),
                modified,
            })
        }
    }
}

#[derive(Debug, Clone, PartialEq, Eq)]
struct ScannedDirectory {
    files: Vec<(PathBuf, LocalImportFileSnapshot)>,
    unverified: usize,
}

pub struct LocalImportTransfer;

impl LocalImportTransfer {
    /// Resolves effective transfer mode from preference, surface, explicit modifier/command
    /// override, and whether movable or linkable local sources are present.
    ///
    /// Returns `None` when `MainWindow` must ask the user (`Ask` with no override and at least one
    /// movable or linkable source).
    pub fn resolve_mode(
        preference: LocalImportMode,
        surface: LocalImportSurface,
        override_mode: Option<LocalImportMode>,
        has_movable_sources: bool,
        has_linkable_sources: bool,
    ) -> Option<LocalImportMode> {
        match override_mode.unwrap_or(preference) {
            LocalImportMode::Copy => Some(LocalImportMode::Copy),
            LocalImportMode::Move => Some(if has_movable_sources {
                LocalImportMode::Move
            } else {
                LocalImportMode::Copy
            }),
            LocalImportMode::Link => Some(if has_linkable_sources {
                LocalImportMode::Link
            } else {
                LocalImportMode::Copy
            }),
            LocalImportMode::Ask => match surface {
                LocalImportSurface::MainWindow if has_movable_sources || has_linkable_sources => {
                    None
                }
                _ => Some(LocalImportMode::Copy),
            },
        }
    }

    /// Windows drop modifier mapping (`ORIGINALS_AND_IMPORT_SYNC_SPEC.md` §6.1):
    /// - `Ctrl` only -> `Some(Copy)`
    /// - `Shift` only -> `Some(Move)`
    /// - `Ctrl+Shift` -> Some(Link), neither -> `None` (follow user preference)
    /// - `Alt` is never used as a move modifier.
    pub fn windows_drop_modifier_override(ctrl: bool, shift: bool) -> Option<LocalImportMode> {
        match (ctrl, shift) {
            (true, false) => Some(LocalImportMode::Copy),
            (false, true) => Some(LocalImportMode::Move),
            (true, true) => Some(LocalImportMode::Link),
            _ => None,
        }
    }

    /// Builds the default protected roots list for a library data directory and sync config.
    pub fn protected_roots(data_dir: &Path, config: &DriveSyncConfig) -> Vec<PathBuf> {
        let mut roots = Vec::new();
        roots.push(data_dir.to_path_buf());
        roots.push(std::env::temp_dir());
        for env_key in ["TEMP", "TMP", "TMPDIR"] {
            if let Some(val) = std::env::var_os(env_key) {
                let p = PathBuf::from(val);
                if !p.as_os_str().is_empty() {
                    roots.push(p);
                }
            }
        }
        let mut push_if_non_empty = |raw: &str| {
            let trimmed = raw.trim();
            if !trimmed.is_empty() {
                roots.push(PathBuf::from(trimmed));
            }
        };
        push_if_non_empty(&config.local_library_path);
        push_if_non_empty(&config.icloud_custom_folder_path);
        push_if_non_empty(&config.mount_path);
        for profile in config.resolved_backends() {
            push_if_non_empty(&profile.local_library_path);
            push_if_non_empty(&profile.icloud_custom_folder_path);
            push_if_non_empty(&profile.mount_path);
        }
        roots
    }

    /// Filters `CaptureInput` items down to movable local file/directory roots.
    pub fn movable_sources_from_inputs(
        inputs: &[CaptureInput],
        protected_roots: &[PathBuf],
    ) -> Vec<PathBuf> {
        let paths: Vec<PathBuf> = inputs
            .iter()
            .filter_map(|input| match input {
                CaptureInput::FilePath(p) => Some(p.clone()),
                _ => None,
            })
            .collect();
        Self::movable_sources(&paths, protected_roots)
    }

    /// Resolve junctions before checking both directions of the protected-root boundary.
    pub fn linkable_sources(paths: &[PathBuf], protected_roots: &[PathBuf]) -> Vec<PathBuf> {
        let roots: Vec<_> = protected_roots
            .iter()
            .filter_map(|p| canonical_comparison_key(p))
            .collect();
        let mut seen = HashSet::new();
        paths
            .iter()
            .filter(|path| {
                let Ok(real) = fs::canonicalize(path) else {
                    return false;
                };
                let dir = real.is_dir();
                if !(dir || real.is_file())
                    || is_special_import(path)
                    || is_special_import(&real)
                    || (dir && (is_package_directory(path) || is_package_directory(&real)))
                {
                    return false;
                }
                let Some(key) = canonical_comparison_key(&real) else {
                    return false;
                };
                !roots
                    .iter()
                    .any(|root| key.starts_with(root) || (dir && root.starts_with(&key)))
                    && seen.insert(key)
            })
            .cloned()
            .collect()
    }

    /// Filters local candidate paths down to deletable regular files and non-package directories,
    /// deduplicated by canonical volume-aware comparison key and excluding:
    /// - symlinks / Windows reparse points
    /// - packages (`.app`, `.bundle`, `.eaglepack`, `.library`, etc.) and PureRef `.pur` files
    /// - non-deletable / read-only parent directories
    /// - anything inside a protected root OR any ancestor directory containing a protected root.
    pub fn movable_sources(paths: &[PathBuf], protected_roots: &[PathBuf]) -> Vec<PathBuf> {
        let protected_keys: Vec<String> = protected_roots
            .iter()
            .filter_map(|root| canonical_comparison_key(root))
            .collect();

        let mut seen = HashSet::new();
        let mut result = Vec::new();
        for path in paths {
            let Ok(meta) = fs::symlink_metadata(path) else {
                continue;
            };
            let ft = meta.file_type();
            if ft.is_symlink() || is_windows_reparse_point(&meta) {
                continue;
            }
            let is_dir = ft.is_dir();
            if !ft.is_file() && (!is_dir || is_package_directory(path)) {
                continue;
            }
            if is_special_import(path) {
                continue;
            }
            if !is_deletable_path(path, &meta) {
                continue;
            }
            let Some(key) = canonical_comparison_key(path) else {
                continue;
            };
            let touches_protected = protected_keys.iter().any(|prot| {
                key.starts_with(prot.as_str()) || (is_dir && prot.starts_with(key.as_str()))
            });
            if touches_protected {
                continue;
            }
            if seen.insert(key) {
                result.push(path.clone());
            }
        }
        result
    }

    /// Verifies each source against `imported_hashes` (with pre/post-hash snapshot checks) and
    /// invokes `trash` only on still-matching verified entries.
    pub fn trash_verified_sources<F>(
        sources: &[PathBuf],
        imported_hashes: &HashSet<String>,
        mut trash: F,
    ) -> LocalImportMoveReport
    where
        F: FnMut(&Path) -> CoreResult<()>,
    {
        let mut report = LocalImportMoveReport::default();
        if sources.is_empty() || imported_hashes.is_empty() {
            return report;
        }

        for source in sources {
            if is_special_import(source) {
                continue;
            }
            let Some(snapshot) = LocalImportFileSnapshot::read(source) else {
                report.unverified += 1;
                continue;
            };

            match snapshot.kind {
                EntryKind::Regular => {
                    if verify_regular_file(source, &snapshot, imported_hashes) {
                        if trash(source).is_ok() {
                            report.moved += 1;
                        } else {
                            report.failed += 1;
                        }
                    } else {
                        report.unverified += 1;
                    }
                }
                EntryKind::Directory => {
                    if is_package_directory(source) {
                        report.unverified += 1;
                        continue;
                    }
                    let contents = scan_directory(source, 0);
                    let mut verified: Vec<(PathBuf, LocalImportFileSnapshot)> = Vec::new();
                    let mut file_unverified = contents.unverified;
                    for (file_path, file_snap) in &contents.files {
                        if verify_regular_file(file_path, file_snap, imported_hashes) {
                            verified.push((file_path.clone(), file_snap.clone()));
                        } else {
                            file_unverified += 1;
                        }
                    }

                    if contents.files.is_empty() && contents.unverified == 0 {
                        report.unverified += 1;
                        continue;
                    }

                    let can_trash_whole_dir = file_unverified == 0
                        && !verified.is_empty()
                        && verified.len() == contents.files.len();
                    if can_trash_whole_dir {
                        let rescan = scan_directory(source, 0);
                        let unchanged = rescan.unverified == 0
                            && rescan.files == contents.files
                            && LocalImportFileSnapshot::read(source).as_ref() == Some(&snapshot);
                        if unchanged {
                            if trash(source).is_ok() {
                                report.moved += 1;
                            } else {
                                report.failed += 1;
                            }
                            continue;
                        }
                    }

                    report.unverified += file_unverified;
                    for (file_path, file_snap) in verified {
                        if LocalImportFileSnapshot::read(&file_path).as_ref() == Some(&file_snap) {
                            if trash(&file_path).is_ok() {
                                report.moved += 1;
                            } else {
                                report.failed += 1;
                            }
                        } else {
                            report.unverified += 1;
                        }
                    }
                }
            }
        }
        report
    }

    /// Formats the canonical Chinese move summary (`ORIGINALS_AND_IMPORT_SYNC_SPEC.md` §5.2.4
    /// & macOS `305de02`), preserving an optional import destination prefix (`imported_summary`)
    /// so users never confuse moving source files to the OS Recycle Bin with trashing imported assets.
    pub fn format_move_summary_with_prefix(
        report: LocalImportMoveReport,
        imported_summary: Option<&str>,
    ) -> String {
        let prefix = imported_summary.map(str::trim).filter(|s| !s.is_empty());
        let has_unmoved = report.unverified > 0 || report.failed > 0;

        if !has_unmoved {
            if report.moved > 0 {
                if let Some(p) = prefix {
                    return format!("{p}，原文件已移至系统回收站");
                }
                return format!("已导入素材，{} 项原文件已移至系统回收站", report.moved);
            }
            return prefix.unwrap_or("已导入素材").to_string();
        }

        let mut details: Vec<String> = Vec::new();
        if report.moved > 0 {
            details.push(format!("{} 项原文件已移至系统回收站", report.moved));
        }
        if report.unverified > 0 {
            details.push(format!(
                "{} 项与导入内容不一致，已保留原文件",
                report.unverified
            ));
        }
        if report.failed > 0 {
            details.push(format!(
                "{} 项无法移至系统回收站，已保留原文件",
                report.failed
            ));
        }
        let detail_text = details.join("；");
        if let Some(p) = prefix {
            format!("{p}；{detail_text}")
        } else {
            format!("已导入素材；{detail_text}")
        }
    }

    /// Formats the canonical Chinese link-import summary while preserving an optional import
    /// destination prefix (matching macOS `305de02`).
    pub fn format_link_summary_with_prefix(
        linked_count: usize,
        copied_count: usize,
        imported_summary: Option<&str>,
    ) -> Option<String> {
        let prefix = imported_summary.map(str::trim).filter(|s| !s.is_empty());
        if let Some(p) = prefix {
            if linked_count > 0 && copied_count == 0 {
                return Some(format!("{p}，已连接原文件"));
            } else if linked_count > 0 {
                return Some(format!(
                    "{p}（{linked_count} 项已连接，{copied_count} 项已复制）"
                ));
            } else {
                return Some(p.to_string());
            }
        }
        if linked_count > 0 && copied_count == 0 {
            Some(format!(
                "已连接导入 {linked_count} 项素材，原文件保留在原目录"
            ))
        } else if linked_count > 0 {
            Some(format!(
                "已连接导入 {linked_count} 项素材，其余 {copied_count} 项已复制入库"
            ))
        } else {
            None
        }
    }

    /// Formats the canonical Chinese move summary without a custom destination prefix.
    pub fn format_move_summary(report: LocalImportMoveReport) -> String {
        Self::format_move_summary_with_prefix(report, None)
    }
}

fn verify_regular_file(
    path: &Path,
    expected: &LocalImportFileSnapshot,
    imported_hashes: &HashSet<String>,
) -> bool {
    if expected.kind != EntryKind::Regular {
        return false;
    }
    if LocalImportFileSnapshot::read(path).as_ref() != Some(expected) {
        return false;
    }
    let Ok(digests) = MediaPipeline::digests(path) else {
        return false;
    };
    if !imported_hashes.contains(&digests.sha256) {
        return false;
    }
    LocalImportFileSnapshot::read(path).as_ref() == Some(expected)
}

fn scan_directory(dir: &Path, depth: usize) -> ScannedDirectory {
    if depth >= MAX_DIRECTORY_DEPTH {
        return ScannedDirectory {
            files: Vec::new(),
            unverified: 1,
        };
    }
    let Ok(entries) = fs::read_dir(dir) else {
        return ScannedDirectory {
            files: Vec::new(),
            unverified: 1,
        };
    };
    let mut children: Vec<PathBuf> = Vec::new();
    let mut unverified = 0usize;
    for entry in entries {
        match entry {
            Ok(e) => children.push(e.path()),
            Err(_) => unverified += 1,
        }
    }
    children.sort();

    let mut files = Vec::new();
    for child in children {
        let Some(name) = child.file_name().and_then(|n| n.to_str()) else {
            unverified += 1;
            continue;
        };
        let Ok(meta) = fs::symlink_metadata(&child) else {
            unverified += 1;
            continue;
        };
        let ft = meta.file_type();
        if ft.is_symlink() || is_windows_reparse_point(&meta) {
            unverified += 1;
            continue;
        }
        if ft.is_file() && is_ignored_system_regular_file(name) {
            continue;
        }
        if is_hidden_entry(name, &meta) || is_special_import(&child) {
            unverified += 1;
            continue;
        }
        if ft.is_file() {
            if let Some(snap) = LocalImportFileSnapshot::read(&child) {
                files.push((child, snap));
            } else {
                unverified += 1;
            }
        } else if ft.is_dir() {
            if is_package_directory(&child) || is_skipped_directory_name(name) {
                unverified += 1;
                continue;
            }
            let sub = scan_directory(&child, depth + 1);
            files.extend(sub.files);
            unverified += sub.unverified;
        } else {
            unverified += 1;
        }
    }

    ScannedDirectory { files, unverified }
}

fn is_windows_ignored_system_regular_file(name: &str) -> bool {
    #[cfg(windows)]
    {
        name.eq_ignore_ascii_case("thumbs.db") || name.eq_ignore_ascii_case("desktop.ini")
    }
    #[cfg(not(windows))]
    {
        let _ = name;
        false
    }
}

fn is_ignored_system_regular_file(name: &str) -> bool {
    name == ".DS_Store"
        || name.starts_with("._")
        || name == "Icon\r"
        || name == ".localized"
        || is_windows_ignored_system_regular_file(name)
}

fn is_windows_skipped_directory_name(name: &str) -> bool {
    #[cfg(windows)]
    {
        name.eq_ignore_ascii_case("$RECYCLE.BIN")
            || name.eq_ignore_ascii_case("System Volume Information")
    }
    #[cfg(not(windows))]
    {
        let _ = name;
        false
    }
}

fn is_skipped_directory_name(name: &str) -> bool {
    SKIPPED_DIRECTORY_NAMES
        .iter()
        .any(|s| s.eq_ignore_ascii_case(name))
        || is_windows_skipped_directory_name(name)
}

fn is_hidden_entry(name: &str, meta: &fs::Metadata) -> bool {
    if name.starts_with('.') {
        return true;
    }
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        const FILE_ATTRIBUTE_HIDDEN: u32 = 0x2;
        if (meta.file_attributes() & FILE_ATTRIBUTE_HIDDEN) != 0 {
            return true;
        }
    }
    let _ = meta;
    false
}

fn is_windows_reparse_point(meta: &fs::Metadata) -> bool {
    #[cfg(windows)]
    {
        use std::os::windows::fs::MetadataExt;
        const FILE_ATTRIBUTE_REPARSE_POINT: u32 = 0x400;
        (meta.file_attributes() & FILE_ATTRIBUTE_REPARSE_POINT) != 0
    }
    #[cfg(not(windows))]
    {
        let _ = meta;
        false
    }
}

fn is_package_directory(path: &Path) -> bool {
    let Some(ext) = path.extension().and_then(|e| e.to_str()) else {
        return false;
    };
    let lower = ext.to_ascii_lowercase();
    PACKAGE_DIRECTORY_EXTENSIONS.contains(&lower.as_str())
}

fn is_special_import(path: &Path) -> bool {
    PureRefCodec::is_pure_ref_path(path)
        || EaglePackImporter::is_recognized_material_package(path, false)
}

fn is_deletable_path(path: &Path, meta: &fs::Metadata) -> bool {
    #[cfg(unix)]
    {
        use std::os::unix::fs::PermissionsExt;
        let _ = meta;
        let Some(parent) = path.parent() else {
            return false;
        };
        let Ok(parent_meta) = fs::metadata(parent) else {
            return false;
        };
        let mode = parent_meta.permissions().mode();
        // Deleting a child requires write + execute permission on the parent directory.
        (mode & 0o222) != 0 && (mode & 0o111) != 0
    }
    #[cfg(windows)]
    {
        if meta.file_type().is_file() && meta.permissions().readonly() {
            return false;
        }
        path.parent().is_some_and(Path::exists)
    }
}

fn canonical_comparison_key(path: &Path) -> Option<String> {
    let resolved = fs::canonicalize(path).ok()?;
    let raw = resolved.to_string_lossy().replace('\\', "/");
    let stripped = raw
        .strip_prefix("//?/UNC/")
        .map(|rest| format!("//{rest}"))
        .or_else(|| raw.strip_prefix("//?/").map(str::to_string))
        .unwrap_or(raw);
    let mut key = if cfg!(any(windows, target_os = "macos")) {
        stripped.to_lowercase()
    } else {
        stripped
    };
    if !key.ends_with('/') {
        key.push('/');
    }
    Some(key)
}
