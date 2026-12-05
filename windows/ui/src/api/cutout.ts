/**
 * On-demand local ONNX subject cutout IPC client (Apache-2.0 `isnet-general-use`).
 *
 * Uses Tauri v2 `invoke` directly when running in desktop runtime and provides a safe
 * in-memory mock response for browser/Vitest environments.
 */
import { invoke } from '@tauri-apps/api/core';
import { isTauriRuntime } from './transport';

export type SubjectCutoutMode =
  | 'standaloneTrimmed'
  | 'standaloneFullCanvas'
  | 'newVersion'
  | 'copyToPasteboard';

export interface CutoutModelStatus {
  modelId: string;
  license: string;
  installed: boolean;
  modelPath: string;
  fileSizeBytes: number;
  downloadUrl: string;
}

export interface SubjectCutoutResult {
  assetId: string | null;
  width: number;
  height: number;
  foregroundRatio: number;
  copiedToClipboard: boolean;
}

export async function cutoutModelStatus(): Promise<CutoutModelStatus> {
  if (!isTauriRuntime()) {
    return {
      modelId: 'isnet-general-use',
      license: 'Apache-2.0',
      installed: true,
      modelPath: '/mock/isnet-general-use.onnx',
      fileSizeBytes: 170_000_000,
      downloadUrl:
        'https://github.com/danielgatis/rembg/releases/download/v0.0.0/isnet-general-use.onnx',
    };
  }
  return invoke<CutoutModelStatus>('cutout_model_status');
}

export async function downloadCutoutModel(): Promise<CutoutModelStatus> {
  if (!isTauriRuntime()) {
    return cutoutModelStatus();
  }
  return invoke<CutoutModelStatus>('download_cutout_model');
}

export async function extractSubjectCutout(
  assetId: string,
  mode: SubjectCutoutMode,
): Promise<SubjectCutoutResult> {
  if (!isTauriRuntime()) {
    return {
      assetId: mode === 'copyToPasteboard' ? null : assetId,
      width: 512,
      height: 512,
      foregroundRatio: 0.42,
      copiedToClipboard: mode === 'copyToPasteboard',
    };
  }
  return invoke<SubjectCutoutResult>('extract_subject_cutout', { assetId, mode });
}
