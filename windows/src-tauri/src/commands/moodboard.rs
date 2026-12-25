//! M4 Moodboard Studio IPC commands (upgraded for Moodboard v2):
//! 4+1 MMR Curation & 8-phase streaming Agent Harness, deterministic Editorial Layout solver,
//! unified async 1x/2x/3x PNG/JPEG & vector/alpha PDF export, clipboard copy, atomic full-node
//! `com.charkle.board-fragment` rich clipboard, offline `.charkleboard` Figma Bridge ZIP export,
//! and PureRef `.pur` export.

use std::collections::HashSet;
use std::path::PathBuf;

use charkle_core::export::{
    BoardImageFormat, FigmaBridgeExportReport, MoodboardExportOptions, MoodboardExportReport,
};
use charkle_core::layout::{BoardCommands, EditorialLayoutResult};
use charkle_core::media::PureRefExportReport;
use charkle_core::models::moodboard::{
    MoodboardCurationRequest, MoodboardDocument, MoodboardProposal,
};
use charkle_core::net_safety::write_bytes_atomic;
use charkle_platform_win::clipboard::{
    prepare_single_clipboard_image, read_board_fragment_from_clipboard,
    write_board_fragment_to_clipboard, write_png_to_clipboard,
};
use serde::Serialize;
use tauri::{AppHandle, Emitter, State};
use uuid::Uuid;

use crate::commands::{AppState, IpcError, IpcResult};

#[derive(Debug, Clone, Serialize)]
#[serde(rename_all = "camelCase")]
pub struct BoardFragmentClipboardResult {
    pub copied_files: usize,
    pub total_assets: usize,
    pub fragment_written: bool,
}

#[tauri::command]
pub async fn curate_moodboard(
    app: AppHandle,
    state: State<'_, AppState>,
    request: MoodboardCurationRequest,
) -> IpcResult<MoodboardProposal> {
    let proposal = state
        .engine
        .curate_moodboard(&request, |step| {
            let _ = app.emit("moodboard:agent-step", &step);
        })
        .await?;
    Ok(proposal)
}

#[tauri::command]
pub fn solve_editorial_layout(
    state: State<'_, AppState>,
    document: MoodboardDocument,
    container_width: f64,
) -> IpcResult<EditorialLayoutResult> {
    state
        .engine
        .solve_editorial_layout(&document, container_width)
        .map_err(Into::into)
}

/// Unified async export command supporting PNG (incl. transparent), JPEG, and vector/alpha PDF
/// (incl. transparent-background PDF), returning honest dimension & downscale metadata.
#[tauri::command]
pub async fn export_board_file(
    state: State<'_, AppState>,
    document: MoodboardDocument,
    options: MoodboardExportOptions,
    destination_path: String,
) -> IpcResult<MoodboardExportReport> {
    let engine = state.engine.clone();
    let path = PathBuf::from(destination_path);
    let report = tokio::task::spawn_blocking(move || {
        let output = engine.export_board_with_result(&document, &options)?;
        write_bytes_atomic(&path, &output.bytes)?;
        Ok::<MoodboardExportReport, charkle_core::error::CoreError>(MoodboardExportReport::from(
            &output,
        ))
    })
    .await
    .map_err(|e| IpcError {
        code: "EXPORT_FAILED",
        message: format!("Board export worker failed: {e}"),
    })??;
    Ok(report)
}

#[tauri::command]
pub async fn export_board_image_file(
    state: State<'_, AppState>,
    document: MoodboardDocument,
    options: MoodboardExportOptions,
    destination_path: String,
) -> IpcResult<usize> {
    let report = export_board_file(state, document, options, destination_path).await?;
    Ok(report.byte_length)
}

#[tauri::command]
pub async fn copy_board_image_to_clipboard(
    state: State<'_, AppState>,
    document: MoodboardDocument,
    mut options: MoodboardExportOptions,
) -> IpcResult<usize> {
    options.format = BoardImageFormat::Png;
    let engine = state.engine.clone();
    let byte_len = tokio::task::spawn_blocking(move || {
        let png = engine
            .export_board_image_bytes(&document, &options)
            .map_err(|e| e.to_string())?;
        let len = png.len();
        write_png_to_clipboard(&png)?;
        Ok::<usize, String>(len)
    })
    .await
    .map_err(|e| IpcError {
        code: "CLIPBOARD_EXPORT_FAILED",
        message: format!("Clipboard export worker failed: {e}"),
    })?
    .map_err(|msg| IpcError {
        code: "CLIPBOARD_EXPORT_FAILED",
        message: msg,
    })?;
    Ok(byte_len)
}

/// Atomically writes a full-node Moodboard v2 `BoardFragment` (`com.charkle.board-fragment`)
/// alongside cached original file paths (`CF_HDROP` + single-image `CF_DIB`/`PNG`) in a single
/// OS clipboard transaction. Falls back cleanly to fragment-only when cloud assets are not cached.
#[tauri::command]
pub async fn write_board_fragment_clipboard(
    state: State<'_, AppState>,
    fragment_json: String,
    asset_ids: Vec<String>,
) -> IpcResult<BoardFragmentClipboardResult> {
    let engine = state.engine.clone();
    let parsed_ids: Vec<Uuid> = asset_ids
        .iter()
        .filter_map(|raw| Uuid::parse_str(raw).ok())
        .collect();
    let total_assets = parsed_ids.len();

    let copied_files = tokio::task::spawn_blocking(move || -> Result<usize, String> {
        let mut paths: Vec<PathBuf> = Vec::new();
        let mut seen: HashSet<PathBuf> = HashSet::new();
        for id in &parsed_ids {
            if let Ok(Some(asset)) = engine.fetch_asset(*id) {
                if let Some(orig) = engine.cached_original_path(&asset) {
                    if orig.is_file() && seen.insert(orig.clone()) {
                        paths.push(orig);
                    }
                }
            }
        }
        let single_img = if paths.len() == 1 {
            prepare_single_clipboard_image(&paths[0])
        } else {
            None
        };
        write_board_fragment_to_clipboard(&fragment_json, &paths, single_img.as_ref())
    })
    .await
    .map_err(|e| IpcError {
        code: "CLIPBOARD_FRAGMENT_FAILED",
        message: format!("Clipboard fragment worker failed: {e}"),
    })?
    .map_err(|msg| IpcError {
        code: "CLIPBOARD_FRAGMENT_FAILED",
        message: msg,
    })?;

    Ok(BoardFragmentClipboardResult {
        copied_files,
        total_assets,
        fragment_written: true,
    })
}

/// Reads the Moodboard v2 `"com.charkle.board-fragment"` UTF-8 JSON payload from the system
/// clipboard if available.
#[tauri::command]
pub async fn read_board_fragment_clipboard() -> IpcResult<Option<String>> {
    let result = tokio::task::spawn_blocking(read_board_fragment_from_clipboard)
        .await
        .map_err(|e| IpcError {
            code: "CLIPBOARD_FRAGMENT_FAILED",
            message: format!("Clipboard fragment read worker failed: {e}"),
        })?;
    Ok(result)
}

#[tauri::command]
pub async fn export_board_figma_bridge(
    state: State<'_, AppState>,
    document: MoodboardDocument,
    options: MoodboardExportOptions,
    destination_path: String,
) -> IpcResult<FigmaBridgeExportReport> {
    let engine = state.engine.clone();
    let path = PathBuf::from(destination_path);
    let report = tokio::task::spawn_blocking(move || {
        engine.export_board_figma_bridge(&document, &options, &path)
    })
    .await
    .map_err(|e| IpcError {
        code: "FIGMA_EXPORT_FAILED",
        message: format!("Figma bridge export worker failed: {e}"),
    })??;
    Ok(report)
}

#[tauri::command]
pub async fn export_moodboard_to_pureref(
    state: State<'_, AppState>,
    document: MoodboardDocument,
    destination_path: String,
    selected_node_ids: Option<Vec<String>>,
) -> IpcResult<PureRefExportReport> {
    let engine = state.engine.clone();
    let path = PathBuf::from(destination_path);
    let effective_doc = match selected_node_ids {
        Some(raw_ids) => {
            if raw_ids.is_empty() {
                return Err(charkle_core::error::CoreError::InvalidOperation(
                    "当前选区为空，没有可导出的画布元素".to_string(),
                )
                .into());
            }
            let ids: HashSet<Uuid> = raw_ids
                .iter()
                .filter_map(|s| Uuid::parse_str(s).ok())
                .collect();
            if ids.is_empty() || !document.nodes.iter().any(|n| ids.contains(&n.id)) {
                return Err(charkle_core::error::CoreError::InvalidOperation(
                    "当前选区未匹配到任何可导出的画布元素".to_string(),
                )
                .into());
            }
            BoardCommands::export_subset(&document, &ids)
        }
        None => document,
    };
    let report = tokio::task::spawn_blocking(move || {
        engine.export_moodboard_to_pure_ref(&effective_doc, &path)
    })
    .await
    .map_err(|e| IpcError {
        code: "PUREREF_EXPORT_FAILED",
        message: format!("PureRef board export worker failed: {e}"),
    })??;
    Ok(report)
}
