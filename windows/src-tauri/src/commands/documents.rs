//! Version stack management, structured document inspection, multi-modal diff,
//! and Scheme B 2-Way merge IPC commands.

use std::path::PathBuf;

use charkle_core::models::core::AssetRecord;
use charkle_core::models::document::{
    DocumentComparisonReport, DocumentMergeDecision, StructuredDocumentPayload,
    SynthesizeDocumentResult, VersionStackCandidate, VersionStackMutation,
};
use tauri::State;

use super::{parse_optional_uuid, parse_uuid, AppState, IpcResult};

#[tauri::command]
pub async fn detect_version_stack_candidate(
    state: State<'_, AppState>,
    file_path: Option<String>,
    file_name: Option<String>,
    target_folder_id: Option<String>,
    asset_id: Option<String>,
) -> IpcResult<Option<VersionStackCandidate>> {
    if let Some(raw_asset_id) = asset_id.filter(|s| !s.trim().is_empty()) {
        let uuid = parse_uuid(&raw_asset_id)?;
        return state
            .engine
            .detect_version_stack_candidate_for_asset(uuid)
            .await
            .map_err(Into::into);
    }

    let folder_uuid = parse_optional_uuid(target_folder_id)?;
    if let Some(raw_path) = file_path.filter(|s| !s.trim().is_empty()) {
        return state
            .engine
            .detect_version_stack_candidate_for_path(&PathBuf::from(raw_path), folder_uuid)
            .await
            .map_err(Into::into);
    }

    if let Some(raw_name) = file_name.filter(|s| !s.trim().is_empty()) {
        return state
            .engine
            .detect_version_stack_candidate_for_path(&PathBuf::from(raw_name), folder_uuid)
            .await
            .map_err(Into::into);
    }

    Ok(None)
}

#[tauri::command]
pub async fn manage_version_stack(
    state: State<'_, AppState>,
    mutation: VersionStackMutation,
) -> IpcResult<Vec<AssetRecord>> {
    state
        .engine
        .manage_version_stack(mutation)
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub async fn read_structured_document(
    state: State<'_, AppState>,
    asset_id: String,
) -> IpcResult<StructuredDocumentPayload> {
    let uuid = parse_uuid(&asset_id)?;
    state
        .engine
        .read_structured_document(uuid)
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub async fn compare_document_versions(
    state: State<'_, AppState>,
    base_asset_id: String,
    target_asset_id: String,
    sheet_name: Option<String>,
    primary_key_col: Option<usize>,
    use_ocr_if_scanned: Option<bool>,
) -> IpcResult<DocumentComparisonReport> {
    let base_uuid = parse_uuid(&base_asset_id)?;
    let target_uuid = parse_uuid(&target_asset_id)?;
    state
        .engine
        .compare_document_versions(
            base_uuid,
            target_uuid,
            sheet_name.as_deref(),
            primary_key_col,
            use_ocr_if_scanned.unwrap_or(false),
        )
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub async fn synthesize_document_version(
    state: State<'_, AppState>,
    base_asset_id: String,
    target_asset_id: String,
    prefer_target_as_template: Option<bool>,
    decisions: Vec<DocumentMergeDecision>,
    editor_name: Option<String>,
    change_note: Option<String>,
) -> IpcResult<SynthesizeDocumentResult> {
    let base_uuid = parse_uuid(&base_asset_id)?;
    let target_uuid = parse_uuid(&target_asset_id)?;
    state
        .engine
        .synthesize_document_version(
            base_uuid,
            target_uuid,
            prefer_target_as_template.unwrap_or(true),
            &decisions,
            editor_name.as_deref(),
            change_note.as_deref(),
        )
        .await
        .map_err(Into::into)
}
