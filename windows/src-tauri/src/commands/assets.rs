use std::path::PathBuf;
use std::sync::Arc;

use base64::engine::general_purpose::STANDARD as BASE64_STD;
use base64::Engine;
use charkle_core::engine::BatchLinkMediaExtractionReport;
use charkle_core::media::{
    DeduplicationCleanupResult, DeduplicationResolutionPlan, DeduplicationScanReport,
    DeduplicationScanScope, DeduplicationSensitivity, DuplicateDisposalMode,
    MaterialPackageImportResult, PureRefExportReport, PureRefImportResult, VideoDownloadPreference,
    VideoStreamPlaybackPlan,
};
use charkle_core::models::core::{
    AssetBatchPatch, AssetRecord, FilterCriteria, FolderSuggestion, MediaKind, ScoredAsset,
    SocialMediaAttachmentKind, VideoClipAnnotationInput,
};
use charkle_core::models::media::CaptureInput;
use tauri::State;

use super::{parse_optional_uuid, parse_uuid, AppState, IpcError, IpcResult};

#[tauri::command]
pub async fn fetch_assets(
    state: State<'_, AppState>,
    criteria: FilterCriteria,
    on_page: tauri::ipc::Channel<Vec<AssetRecord>>,
) -> IpcResult<usize> {
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || {
        let mut pages = 0;
        engine.visit_asset_pages(&criteria, |page| {
            on_page
                .send(page)
                .map_err(|err| charkle_core::error::CoreError::InvalidOperation(err.to_string()))?;
            pages += 1;
            Ok(())
        })?;
        Ok(pages)
    })
    .await
    .map_err(asset_query_join_error)?
}

#[tauri::command]
pub async fn fetch_asset(state: State<'_, AppState>, id: String) -> IpcResult<Option<AssetRecord>> {
    let uuid = parse_uuid(&id)?;
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || engine.fetch_asset(uuid))
        .await
        .map_err(asset_query_join_error)?
        .map_err(Into::into)
}

fn asset_query_join_error(err: tokio::task::JoinError) -> IpcError {
    IpcError {
        code: "ASSET_QUERY_FAILED",
        message: format!("读取素材失败：{err}"),
    }
}

#[tauri::command]
pub async fn ingest_files(
    state: State<'_, AppState>,
    paths: Vec<String>,
    import_mode: Option<charkle_core::models::core::LocalImportMode>,
    target_folder_id: Option<String>,
    target_board_id: Option<String>,
) -> IpcResult<Vec<AssetRecord>> {
    let folder = parse_optional_uuid(target_folder_id)?;
    let board = parse_optional_uuid(target_board_id)?;
    let path_bufs: Vec<PathBuf> = paths.into_iter().map(PathBuf::from).collect();
    let report = if import_mode == Some(charkle_core::models::core::LocalImportMode::Link) {
        state
            .engine
            .ingest_linked_local_paths(path_bufs, folder, board)
            .await?
    } else {
        state
            .engine
            .ingest_local_paths(path_bufs, folder, board)
            .await?
    };
    super::settings::spawn_auto_analyze_if_enabled(&state, &report.assets);
    Ok(report.assets)
}

#[tauri::command]
pub async fn ingest_url(
    state: State<'_, AppState>,
    url: String,
    title: Option<String>,
    notes: Option<String>,
    target_folder_id: Option<String>,
    target_board_id: Option<String>,
) -> IpcResult<Vec<AssetRecord>> {
    let folder = parse_optional_uuid(target_folder_id)?;
    let board = parse_optional_uuid(target_board_id)?;
    let assets = state
        .engine
        .ingest(
            vec![CaptureInput::WebUrl { url, title, notes }],
            folder,
            board,
        )
        .await?;
    super::settings::spawn_auto_analyze_if_enabled(&state, &assets);
    Ok(assets)
}

#[tauri::command]
pub async fn ingest_text(
    state: State<'_, AppState>,
    title: String,
    text: String,
    source_url: Option<String>,
    target_folder_id: Option<String>,
    target_board_id: Option<String>,
) -> IpcResult<Vec<AssetRecord>> {
    let folder = parse_optional_uuid(target_folder_id)?;
    let board = parse_optional_uuid(target_board_id)?;
    state
        .engine
        .ingest(
            vec![CaptureInput::TextSnippet {
                title,
                text,
                source_url,
            }],
            folder,
            board,
        )
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub async fn ingest_swatch(
    state: State<'_, AppState>,
    hex: String,
    title: Option<String>,
    target_folder_id: Option<String>,
    target_board_id: Option<String>,
) -> IpcResult<Vec<AssetRecord>> {
    let folder = parse_optional_uuid(target_folder_id)?;
    let board = parse_optional_uuid(target_board_id)?;
    state
        .engine
        .ingest(
            vec![CaptureInput::ColorSwatch { hex, title }],
            folder,
            board,
        )
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub async fn ingest_image_base64(
    state: State<'_, AppState>,
    data_base64: String,
    suggested_name: String,
    source_url: Option<String>,
    target_folder_id: Option<String>,
    target_board_id: Option<String>,
) -> IpcResult<Vec<AssetRecord>> {
    let folder = parse_optional_uuid(target_folder_id)?;
    let board = parse_optional_uuid(target_board_id)?;
    let clean = data_base64
        .split_once(',')
        .map(|(_, b64)| b64)
        .unwrap_or(&data_base64);
    let data = BASE64_STD.decode(clean.trim()).map_err(|e| IpcError {
        code: "INVALID_BASE64",
        message: format!("Invalid base64 image payload: {e}"),
    })?;
    let assets = state
        .engine
        .ingest(
            vec![CaptureInput::ImageData {
                data,
                suggested_name,
                source_url,
            }],
            folder,
            board,
        )
        .await?;
    super::settings::spawn_auto_analyze_if_enabled(&state, &assets);
    Ok(assets)
}

#[tauri::command]
pub fn update_assets(
    state: State<'_, AppState>,
    patch: AssetBatchPatch,
) -> IpcResult<Vec<AssetRecord>> {
    state.engine.update_assets(&patch).map_err(Into::into)
}

#[tauri::command]
pub fn permanently_delete_assets(
    state: State<'_, AppState>,
    ids: Vec<String>,
) -> IpcResult<charkle_core::models::core::PermanentDeleteResult> {
    let uuids: Vec<_> = ids
        .iter()
        .map(|s| parse_uuid(s))
        .collect::<IpcResult<Vec<_>>>()?;
    state
        .engine
        .permanently_delete_assets(&uuids)
        .map_err(Into::into)
}

#[tauri::command]
pub fn mark_asset_opened(state: State<'_, AppState>, id: String) -> IpcResult<Option<AssetRecord>> {
    let uuid = parse_uuid(&id)?;
    state.engine.mark_asset_opened(uuid).map_err(Into::into)
}

#[tauri::command]
pub fn similar_assets(
    state: State<'_, AppState>,
    asset_id: String,
    limit: Option<usize>,
) -> IpcResult<Vec<ScoredAsset>> {
    let uuid = parse_uuid(&asset_id)?;
    state
        .engine
        .similar_assets(uuid, limit.unwrap_or(12))
        .map_err(Into::into)
}

#[tauri::command]
pub fn suggest_folder(
    state: State<'_, AppState>,
    asset_id: String,
) -> IpcResult<Option<FolderSuggestion>> {
    let uuid = parse_uuid(&asset_id)?;
    state.engine.suggest_folder(uuid).map_err(Into::into)
}

#[tauri::command]
pub fn hydrate_image_metadata(
    state: State<'_, AppState>,
    id: String,
) -> IpcResult<Option<AssetRecord>> {
    let uuid = parse_uuid(&id)?;
    state
        .engine
        .hydrate_image_metadata(uuid)
        .map_err(Into::into)
}

#[tauri::command]
pub async fn hydrate_video_metadata(
    state: State<'_, AppState>,
    id: String,
) -> IpcResult<Option<AssetRecord>> {
    let uuid = parse_uuid(&id)?;
    let engine = Arc::clone(&state.engine);
    tokio::task::spawn_blocking(move || engine.hydrate_video_metadata(uuid))
        .await
        .map_err(|e| IpcError {
            code: "VIDEO_METADATA_HYDRATE_FAILED",
            message: format!("提取视频元数据任务异常：{e}"),
        })?
        .map_err(Into::into)
}

#[tauri::command]
pub async fn refresh_rich_asset(state: State<'_, AppState>, id: String) -> IpcResult<AssetRecord> {
    let uuid = parse_uuid(&id)?;
    state
        .engine
        .refresh_rich_asset(uuid)
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub async fn import_material_packages(
    state: State<'_, AppState>,
    paths: Vec<String>,
    target_folder_id: Option<String>,
    target_board_id: Option<String>,
) -> IpcResult<Vec<MaterialPackageImportResult>> {
    let folder = parse_optional_uuid(target_folder_id)?;
    let board = parse_optional_uuid(target_board_id)?;
    let mut results = Vec::with_capacity(paths.len());
    for raw in paths {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        let path = PathBuf::from(trimmed);
        let imported = state
            .engine
            .import_material_package(&path, folder, board)
            .await?;
        results.push(imported);
    }
    Ok(results)
}

#[tauri::command]
pub async fn scan_duplicates(
    state: State<'_, AppState>,
    scope: DeduplicationScanScope,
    sensitivity: DeduplicationSensitivity,
    media_kinds: Option<Vec<MediaKind>>,
) -> IpcResult<DeduplicationScanReport> {
    state
        .engine
        .scan_duplicates(scope, sensitivity, media_kinds)
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub fn resolve_duplicate_groups(
    state: State<'_, AppState>,
    plans: Vec<DeduplicationResolutionPlan>,
    disposal: DuplicateDisposalMode,
    merge_metadata: bool,
) -> IpcResult<DeduplicationCleanupResult> {
    state
        .engine
        .resolve_duplicate_groups(&plans, disposal, merge_metadata)
        .map_err(Into::into)
}

#[tauri::command]
pub async fn import_pureref_scenes(
    state: State<'_, AppState>,
    paths: Vec<String>,
    target_folder_id: Option<String>,
    create_moodboard: Option<bool>,
) -> IpcResult<Vec<PureRefImportResult>> {
    let folder = parse_optional_uuid(target_folder_id)?;
    let make_board = create_moodboard.unwrap_or(true);
    let mut results = Vec::with_capacity(paths.len());
    for raw in paths {
        let trimmed = raw.trim();
        if trimmed.is_empty() {
            continue;
        }
        let path = PathBuf::from(trimmed);
        let res = state
            .engine
            .import_pure_ref_scene(&path, folder, make_board)
            .await?;
        results.push(res);
    }
    Ok(results)
}

#[tauri::command]
pub async fn export_assets_to_pureref(
    state: State<'_, AppState>,
    asset_ids: Vec<String>,
    destination_path: String,
) -> IpcResult<PureRefExportReport> {
    let uuids: Vec<_> = asset_ids
        .iter()
        .map(|s| parse_uuid(s))
        .collect::<IpcResult<Vec<_>>>()?;
    let engine = state.engine.clone();
    let dest = PathBuf::from(destination_path);
    let report =
        tokio::task::spawn_blocking(move || engine.export_assets_to_pure_ref(&uuids, &dest))
            .await
            .map_err(|e| IpcError {
                code: "PUREREF_EXPORT_FAILED",
                message: format!("PureRef export worker failed: {e}"),
            })??;
    Ok(report)
}

#[tauri::command]
pub async fn extract_link_media_attachment(
    state: State<'_, AppState>,
    asset_id: String,
    attachment_url: String,
    attachment_kind: SocialMediaAttachmentKind,
    attachment_index: Option<usize>,
    video_preference: Option<VideoDownloadPreference>,
) -> IpcResult<AssetRecord> {
    let uuid = parse_uuid(&asset_id)?;
    state
        .engine
        .extract_link_media_attachment_with_options(
            uuid,
            attachment_url,
            attachment_kind,
            attachment_index,
            video_preference,
        )
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub async fn batch_extract_link_media(
    state: State<'_, AppState>,
    asset_ids: Vec<String>,
) -> IpcResult<BatchLinkMediaExtractionReport> {
    let uuids: Vec<_> = asset_ids
        .iter()
        .map(|s| parse_uuid(s))
        .collect::<IpcResult<Vec<_>>>()?;
    state
        .engine
        .batch_extract_link_media(&uuids)
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub async fn resolve_video_playback_plan(
    state: State<'_, AppState>,
    asset_id: String,
) -> IpcResult<VideoStreamPlaybackPlan> {
    let uuid = parse_uuid(&asset_id)?;
    state
        .engine
        .resolve_video_playback_plan(uuid)
        .await
        .map_err(Into::into)
}

#[tauri::command]
pub async fn update_asset_cover_image(
    state: State<'_, AppState>,
    asset_id: String,
    image_base64: String,
) -> IpcResult<AssetRecord> {
    let uuid = parse_uuid(&asset_id)?;
    let clean = image_base64
        .split_once(',')
        .map(|(_, b64)| b64)
        .unwrap_or(&image_base64);
    let data = BASE64_STD.decode(clean.trim()).map_err(|e| IpcError {
        code: "INVALID_BASE64",
        message: format!("封面图片编码无效: {e}"),
    })?;
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || engine.update_asset_cover_image(uuid, &data))
        .await
        .map_err(|e| IpcError {
            code: "COVER_UPDATE_FAILED",
            message: format!("更新封面任务失败: {e}"),
        })?
        .map_err(Into::into)
}

#[tauri::command]
pub async fn capture_webview_region_jpeg(
    window: tauri::WebviewWindow,
    x: f64,
    y: f64,
    width: f64,
    height: f64,
    device_pixel_ratio: Option<f64>,
) -> IpcResult<String> {
    let dpr = device_pixel_ratio.unwrap_or(1.0);
    let jpeg = crate::web_snapshot::capture_window_region_jpeg(&window, x, y, width, height, dpr)
        .await
        .map_err(|message| IpcError {
            code: "CAPTURE_REGION_FAILED",
            message,
        })?;
    Ok(BASE64_STD.encode(jpeg))
}

#[tauri::command]
#[allow(clippy::too_many_arguments)]
pub async fn upsert_video_clip_annotation(
    state: State<'_, AppState>,
    asset_id: String,
    clip_id: Option<String>,
    start_seconds: f64,
    end_seconds: f64,
    title: Option<String>,
    note: String,
    color_hex: Option<String>,
    thumbnail_base64: Option<String>,
    remove_thumbnail: Option<bool>,
) -> IpcResult<AssetRecord> {
    let uuid = parse_uuid(&asset_id)?;
    let thumbnail_bytes = match thumbnail_base64
        .as_deref()
        .map(str::trim)
        .filter(|s| !s.is_empty())
    {
        Some(raw) => {
            let clean = raw.split_once(',').map(|(_, b64)| b64).unwrap_or(raw);
            if clean.len() > 6 * 1024 * 1024 {
                return Err(IpcError {
                    code: "PAYLOAD_TOO_LARGE",
                    message: "片段缩略图体积过大（上限 4 MB）".to_string(),
                });
            }
            let data = BASE64_STD.decode(clean.trim()).map_err(|e| IpcError {
                code: "INVALID_BASE64",
                message: format!("片段缩略图编码无效: {e}"),
            })?;
            Some(data)
        }
        None => None,
    };
    let input = VideoClipAnnotationInput {
        id: clip_id,
        start_seconds,
        end_seconds,
        title,
        note,
        color_hex,
        remove_thumbnail: remove_thumbnail.unwrap_or(false),
    };
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || {
        engine.upsert_video_clip_annotation(uuid, input, thumbnail_bytes.as_deref())
    })
    .await
    .map_err(|e| IpcError {
        code: "VIDEO_CLIP_SAVE_FAILED",
        message: format!("保存视频片段标注任务失败: {e}"),
    })?
    .map_err(Into::into)
}

#[tauri::command]
pub async fn delete_video_clip_annotation(
    state: State<'_, AppState>,
    asset_id: String,
    clip_id: String,
) -> IpcResult<AssetRecord> {
    let asset_uuid = parse_uuid(&asset_id)?;
    let clip_uuid = parse_uuid(&clip_id)?;
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || engine.delete_video_clip_annotation(asset_uuid, clip_uuid))
        .await
        .map_err(|e| IpcError {
            code: "VIDEO_CLIP_DELETE_FAILED",
            message: format!("删除视频片段标注任务失败: {e}"),
        })?
        .map_err(Into::into)
}

#[derive(Debug, Clone, serde::Serialize)]
#[serde(rename_all = "camelCase")]
pub struct OpenWithDefaultAppResult {
    pub opened: usize,
    pub failed: usize,
    pub error: Option<String>,
}

/// Renames an asset's cached original file on disk (and its synced `file_name` metadata) to match
/// an updated title without overwriting sibling files.
#[tauri::command]
pub async fn rename_original_file(
    state: State<'_, AppState>,
    id: String,
    to_title: String,
) -> IpcResult<AssetRecord> {
    let uuid = parse_uuid(&id)?;
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || engine.rename_original_file(uuid, &to_title))
        .await
        .map_err(|e| IpcError {
            code: "RENAME_ORIGINAL_FAILED",
            message: format!("重命名原文件失败：{e}"),
        })?
        .map_err(Into::into)
}

/// Opens one or more assets' cached originals (downloading cloud-only originals on demand first)
/// using their registered Windows default application via `ShellExecuteExW("open")`.
#[tauri::command]
pub async fn open_assets_with_default_app(
    state: State<'_, AppState>,
    asset_ids: Vec<String>,
) -> IpcResult<OpenWithDefaultAppResult> {
    let mut seen = std::collections::HashSet::new();
    let mut uuids = Vec::with_capacity(asset_ids.len());
    for raw in asset_ids {
        let id = parse_uuid(&raw)?;
        if seen.insert(id) {
            uuids.push(id);
        }
    }

    let mut opened = 0usize;
    let mut failed = 0usize;
    let mut first_error: Option<String> = None;

    for uuid in uuids {
        match state.engine.original_path_or_download(uuid).await {
            Ok(path) => {
                let open_res = tokio::task::spawn_blocking(move || {
                    charkle_platform_win::open_file_with_default_app(&path)
                })
                .await
                .map_err(|e| format!("启动默认应用线程失败：{e}"))
                .and_then(|r| r);

                match open_res {
                    Ok(()) => {
                        opened += 1;
                        if state
                            .engine
                            .fetch_asset(uuid)
                            .ok()
                            .flatten()
                            .is_some_and(|a| a.linked_original_path.is_some())
                        {
                            state
                                .opened_links
                                .lock()
                                .unwrap_or_else(|e| e.into_inner())
                                .insert(uuid);
                        }
                        let _ = state.engine.mark_asset_opened(uuid);
                    }
                    Err(err) => {
                        failed += 1;
                        if first_error.is_none() {
                            first_error = Some(err);
                        }
                    }
                }
            }
            Err(err) => {
                failed += 1;
                if first_error.is_none() {
                    first_error = Some(match err {
                        charkle_core::error::CoreError::NotFound(msg)
                        | charkle_core::error::CoreError::Media(msg)
                        | charkle_core::error::CoreError::InvalidOperation(msg)
                            if msg.contains("连接的原文件不可用") =>
                        {
                            msg
                        }
                        other => other.to_string(),
                    });
                }
            }
        }
    }

    Ok(OpenWithDefaultAppResult {
        opened,
        failed,
        error: first_error,
    })
}

/// A downloaded fallback does not imply that the external source is connected.
#[tauri::command]
pub async fn linked_original_available(state: State<'_, AppState>, id: String) -> IpcResult<bool> {
    let id = parse_uuid(&id)?;
    let engine = state.engine.clone();
    tokio::task::spawn_blocking(move || engine.linked_original_available(id))
        .await
        .map_err(asset_query_join_error)?
        .map_err(Into::into)
}

/// Include links opened in other applications even after the selection has changed.
#[tauri::command]
pub async fn refresh_linked_originals(
    state: State<'_, AppState>,
    selected: Vec<String>,
) -> IpcResult<()> {
    let mut ids = state
        .opened_links
        .lock()
        .unwrap_or_else(|e| e.into_inner())
        .clone();
    ids.extend(selected.iter().filter_map(|id| parse_uuid(id).ok()));
    for id in ids {
        let Ok(Some(asset)) = state.engine.fetch_asset(id) else {
            continue;
        };
        if asset.linked_original_path.is_some() && !asset.is_trashed {
            let _ = state.engine.refresh_original_after_external_edit(id).await;
        }
    }
    Ok(())
}
