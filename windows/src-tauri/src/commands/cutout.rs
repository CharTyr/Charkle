//! On-demand local ONNX subject cutout Tauri IPC commands (Linux ARM64/x86_64).
//!
//! Never transmits Base64 image payloads over JSON IPC; writes Straight Alpha PNG directly to
//! clipboard or ingests into `LiveCharkleEngine` as a new asset / version stack entry.

use std::sync::OnceLock;

use serde::{Deserialize, Serialize};
use tauri::State;
use tokio::sync::Semaphore;
use uuid::Uuid;

use charkle_core::models::core::{AssetBatchPatch, MediaKind};
use charkle_core::models::document::VersionStackMutation;
use charkle_core::wire::swift_codec::format_swift_uuid;

use super::{AppState, IpcError, IpcResult};

static CUTOUT_CONCURRENCY_GATE: OnceLock<Semaphore> = OnceLock::new();

fn cutout_gate() -> &'static Semaphore {
    CUTOUT_CONCURRENCY_GATE.get_or_init(|| Semaphore::new(2))
}

#[derive(Debug, Clone, Copy, PartialEq, Eq, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub enum SubjectCutoutModeDto {
    StandaloneTrimmed,
    StandaloneFullCanvas,
    NewVersion,
    CopyToPasteboard,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct CutoutModelStatusDto {
    pub model_id: String,
    pub license: String,
    pub installed: bool,
    pub model_path: String,
    pub file_size_bytes: u64,
    pub download_url: String,
}

#[derive(Debug, Clone, Serialize, Deserialize)]
#[serde(rename_all = "camelCase")]
pub struct SubjectCutoutResultDto {
    pub asset_id: Option<String>,
    pub width: u32,
    pub height: u32,
    pub foreground_ratio: f64,
    pub copied_to_clipboard: bool,
}

fn cutout_err(msg: impl Into<String>) -> IpcError {
    IpcError {
        code: "CUTOUT_ERROR",
        message: msg.into(),
    }
}

#[tauri::command]
pub async fn cutout_model_status() -> IpcResult<CutoutModelStatusDto> {
    #[cfg(target_os = "linux")]
    {
        let st = crate::charkle_platform_win::cutout::probe_cutout_model_status(None);
        Ok(CutoutModelStatusDto {
            model_id: st.model_id,
            license: st.license,
            installed: st.installed,
            model_path: st.model_path,
            file_size_bytes: st.file_size_bytes,
            download_url: st.download_url,
        })
    }
    #[cfg(not(target_os = "linux"))]
    {
        Ok(CutoutModelStatusDto {
            model_id: "isnet-general-use".to_string(),
            license: "Apache-2.0".to_string(),
            installed: false,
            model_path: String::new(),
            file_size_bytes: 0,
            download_url: String::new(),
        })
    }
}

#[tauri::command]
pub async fn download_cutout_model() -> IpcResult<CutoutModelStatusDto> {
    #[cfg(target_os = "linux")]
    {
        let st = crate::charkle_platform_win::cutout::download_cutout_model_async(None)
            .await
            .map_err(|e| cutout_err(e.to_string()))?;
        Ok(CutoutModelStatusDto {
            model_id: st.model_id,
            license: st.license,
            installed: st.installed,
            model_path: st.model_path,
            file_size_bytes: st.file_size_bytes,
            download_url: st.download_url,
        })
    }
    #[cfg(not(target_os = "linux"))]
    {
        Err(cutout_err(
            "Local ONNX cutout download is currently enabled on Linux builds.",
        ))
    }
}

#[tauri::command]
pub async fn extract_subject_cutout(
    state: State<'_, AppState>,
    asset_id: String,
    mode: SubjectCutoutModeDto,
) -> IpcResult<SubjectCutoutResultDto> {
    #[cfg(not(target_os = "linux"))]
    {
        let _ = (state, asset_id, mode);
        Err(cutout_err(
            "Local ONNX subject cutout is currently enabled on Linux builds.",
        ))
    }

    #[cfg(target_os = "linux")]
    {
        use crate::charkle_platform_win::clipboard::write_png_to_clipboard;
        use crate::charkle_platform_win::cutout::{
            run_subject_cutout_from_path, SubjectCutoutMode,
        };

        let uuid = Uuid::parse_str(asset_id.trim())
            .map_err(|_| cutout_err(format!("无效的素材 ID: {asset_id}")))?;
        let asset = state
            .engine
            .fetch_asset(uuid)
            .map_err(|e| cutout_err(e.to_string()))?
            .ok_or_else(|| cutout_err("未找到指定素材"))?;

        if asset.is_trashed || asset.media_kind != MediaKind::Image {
            return Err(cutout_err("仅支持对未删除的静态图片执行主体提取"));
        }
        let ext = std::path::Path::new(&asset.file_name).extension().and_then(|s| s.to_str()).unwrap_or("").to_ascii_lowercase();
        if ext == "svg" || ext == "ico" {
            return Err(cutout_err("不支持对 SVG 或 ICO 格式执行主体提取"));
        }

        // Resolve local original or download SHA-256-verified cloud original (never thumbnail)
        let original_path = state
            .engine
            .original_path_or_download(uuid)
            .await
            .map_err(|e| cutout_err(format!("无法获取原图文件：{e}")))?;

        let platform_mode = match mode {
            SubjectCutoutModeDto::StandaloneTrimmed => SubjectCutoutMode::StandaloneTrimmed,
            SubjectCutoutModeDto::StandaloneFullCanvas => SubjectCutoutMode::StandaloneFullCanvas,
            SubjectCutoutModeDto::NewVersion => SubjectCutoutMode::NewVersion,
            SubjectCutoutModeDto::CopyToPasteboard => SubjectCutoutMode::CopyToPasteboard,
        };

        let _permit = cutout_gate()
            .acquire()
            .await
            .map_err(|_| cutout_err("主体提取并发队列不可用"))?;

        let output = tokio::task::spawn_blocking(move || {
            run_subject_cutout_from_path(&original_path, platform_mode, None)
        })
        .await
        .map_err(|e| cutout_err(format!("主体提取线程异常：{e}")))?
        .map_err(|e| cutout_err(e.to_string()))?;

        if mode == SubjectCutoutModeDto::CopyToPasteboard {
            let png = output.png_bytes;
            tokio::task::spawn_blocking(move || write_png_to_clipboard(&png))
                .await
                .map_err(|e| cutout_err(e.to_string()))?
                .map_err(cutout_err)?;
            return Ok(SubjectCutoutResultDto {
                asset_id: None,
                width: output.width,
                height: output.height,
                foreground_ratio: output.foreground_ratio,
                copied_to_clipboard: true,
            });
        }

        let tmp_dir = std::env::temp_dir().join(format!("charkle-cutout-{}", Uuid::new_v4()));
        tokio::fs::create_dir_all(&tmp_dir)
            .await
            .map_err(|e| cutout_err(e.to_string()))?;
        let safe_stem: String = asset
            .title
            .chars()
            .map(|c| {
                if c.is_alphanumeric() || c == '-' || c == '_' || c == ' ' {
                    c
                } else {
                    '_'
                }
            })
            .take(64)
            .collect();
        let stem = if safe_stem.trim().is_empty() {
            "cutout".to_string()
        } else {
            safe_stem.trim().to_string()
        };
        let out_file = tmp_dir.join(format!("{stem}_cutout.png"));
        tokio::fs::write(&out_file, &output.png_bytes)
            .await
            .map_err(|e| cutout_err(format!("写入临时透明 PNG 失败：{e}")))?;

        let report_res = state
            .engine
            .ingest_local_paths(vec![out_file], asset.folder_id, None)
            .await;
        let _ = tokio::fs::remove_dir_all(&tmp_dir).await;
        let report = report_res.map_err(|e| cutout_err(format!("主体入库失败：{e}")))?;

        let created = report
            .assets
            .into_iter()
            .next()
            .ok_or_else(|| cutout_err("主体入库未生成新素材记录"))?;

        // Inherit metadata without injecting hardcoded tags
        let inherited_title = format!("{} (主体)", asset.title.trim());
        let patch = AssetBatchPatch {
            asset_ids: vec![created.id],
            title: Some(inherited_title),
            notes: (!asset.notes.is_empty()).then(|| asset.notes.clone()),
            add_tags: asset.tags.clone(),
            ..Default::default()
        };
        let _ = state.engine.update_assets(&patch);

        if mode == SubjectCutoutModeDto::NewVersion {
            let mutation = VersionStackMutation::join(
                created.id,
                asset.version_group_id().unwrap_or(asset.id),
                None,
                Some("提取透明主体".to_string()),
                Some("主体".to_string()),
                false,
                true,
            );
            state
                .engine
                .manage_version_stack(mutation)
                .await
                .map_err(|e| cutout_err(format!("加入历史版本栈失败：{e}")))?;
        }

        Ok(SubjectCutoutResultDto {
            asset_id: Some(format_swift_uuid(&created.id)),
            width: output.width,
            height: output.height,
            foreground_ratio: output.foreground_ratio,
            copied_to_clipboard: false,
        })
    }
}
