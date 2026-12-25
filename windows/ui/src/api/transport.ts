//! Pluggable `CharkleTransport` seam with `TauriTransport` (Windows desktop IPC +
//! zero-copy `charkle-media://` URLs) and `InMemoryMockTransport` (Vitest / browser preview).

import { Channel, invoke as rawTauriInvoke } from '@tauri-apps/api/core';
import { listen, type UnlistenFn } from '@tauri-apps/api/event';
import { open as openDialog, save as saveDialog } from '@tauri-apps/plugin-dialog';

/**
 * Typed error raised when a Tauri Rust command rejects with a serialized `IpcError { code, message }`
 * object or raw string, ensuring every UI catch handler receives a standard `Error` instance.
 */
export class TauriIpcError extends Error {
  readonly code?: string;

  constructor(message: string, code?: string, options?: { cause?: unknown }) {
    super(message, options);
    this.name = 'TauriIpcError';
    this.code = code;
  }
}

export function normalizeIpcError(err: unknown): Error {
  if (err instanceof Error) return err;
  if (typeof err === 'string' && err.trim().length > 0) {
    return new TauriIpcError(err.trim());
  }
  if (err && typeof err === 'object') {
    const record = err as { code?: unknown; message?: unknown; error?: unknown };
    const msg =
      typeof record.message === 'string' && record.message.trim().length > 0
        ? record.message.trim()
        : typeof record.error === 'string' && record.error.trim().length > 0
          ? record.error.trim()
          : null;
    const code =
      typeof record.code === 'string' && record.code.trim().length > 0
        ? record.code.trim()
        : undefined;
    if (msg) {
      return new TauriIpcError(msg, code, { cause: err });
    }
  }
  return new TauriIpcError('操作失败，请稍后重试', undefined, { cause: err });
}

async function invoke<T>(cmd: string, args?: Record<string, unknown>): Promise<T> {
  try {
    return args !== undefined
      ? await rawTauriInvoke<T>(cmd, args)
      : await rawTauriInvoke<T>(cmd);
  } catch (err) {
    throw normalizeIpcError(err);
  }
}
import {
  LEGACY_PRIMARY_BACKEND_ID,
  areMediaKindsStackCompatible,
  backendLocationSummary,
  computeOriginalFileNameForTitle,
  enabledCloudBackends,
  extractableLinkAttachments,
  hasLocalVideoOriginal,
  matchesSmartFolderRule,
  msToCocoaSeconds,
  previewMergedDocumentText,
  resolveBackends,
  resolvePrimaryVersionAsset,
  sortedVersionStack,
  synchronizePrimaryFields,
  wireDateToMs,
  type AIConnectionTestResult,
  type AIProviderConfig,
  type AIProviderStateDto,
  type AppPreferences,
  type AppReleaseUpdate,
  type AssetBatchPatch,
  type AssetRecord,
  type AssetVersionStackMetadata,
  type BackendTestResultDto,
  type BatchLinkMediaExtractionReport,
  type CacheStats,
  type CaptureSessionInfo,
  type ChatGPTAccountSession,
  type ClientRect,
  type ClipboardCopyResult,
  type ClipboardPreview,
  type CloudAIUsageCategory,
  type CloudAIUsageSummary,
  type CollectClipboardResult,
  type DeepLinkPayload,
  type DeduplicationCleanupResult,
  type DeduplicationResolutionPlan,
  type DeduplicationScanReport,
  type DeduplicationScanScope,
  type DeduplicationSensitivity,
  type DesktopIntegrationStatus,
  type DocumentComparisonReport,
  type DocumentDiffChangeKind,
  type DocumentDiffHunk,
  type DocumentDiffRiskFlag,
  type DocumentDiffSummary,
  type DocumentFormatFamily,
  type DocumentInlineDiffToken,
  type DocumentMergeDecision,
  type DownloadedVideoCacheItem,
  type DragOutOutcome,
  type DriveSyncConfig,
  type DuplicateDisposalMode,
  type EditorialLayoutResult,
  type ExtensionBridgeStateDto,
  type ExternalAgentAccessLevel,
  type ExternalAgentConfig,
  type ExternalAgentSelfCheckDto,
  type ExternalAgentStateDto,
  type ExternalAgentToken,
  type FigmaBridgeExportReport,
  type FilterCriteria,
  type FolderRecord,
  type FolderSuggestion,
  type GDirectInstallProgress,
  type GDirectInstallResult,
  type HotkeyConfig,
  type ICloudDriveAvailability,
  type InboxTriageRecommendation,
  type LocalImportMode,
  formatLinkedImportSummary,
  type LocalImportMoveReport,
  type MaterialPackageImportResult,
  type MediaKind,
  type MintExternalAgentTokenDto,
  type BoardFragmentClipboardResult,
  type MoodboardAgentStep,
  type MoodboardCurationRequest,
  type MoodboardDocument,
  type MoodboardExportOptions,
  type MoodboardExportReport,
  type MoodboardProposal,
  type MoodboardSummary,
  type OcrDiagnostics,
  type OpenWithDefaultAppResult,
  type OriginalDownloadBackgroundStatusEvent,
  type OriginalDownloadBatchSnapshot,
  type OriginalDownloadSummaryEvent,
  type PinterestAccount,
  type PinterestBatchImportReport,
  type PinterestBoard,
  type PinterestBoardImportDestination,
  type PinterestBoardImportProgress,
  type PinterestBoardsImportReport,
  type PinterestFeedPage,
  type PinterestFeedSource,
  type PinterestPin,
  type PinterestPinDetailResult,
  type PinterestTrayImportProgress,
  type PureRefExportReport,
  type PureRefImportResult,
  type QuickJumpMatch,
  type ReleaseLocalVideoReport,
  type RebuildIndexResultDto,
  normalizeShelfPresentationMode,
  type ScoredAsset,
  type ShelfDockEdge,
  type ShelfExpandTrigger,
  type ShelfPresentationMode,
  type ShelfSettings,
  type ShelfTargetMode,
  type SmartFolderRecord,
  type SocialMediaAttachmentKind,
  type StorageMigrationReport,
  type StructuredDocumentPayload,
  type SyncAuthStateDto,
  type SyncBackendProfile,
  type SyncBackendStatus,
  type SyncReport,
  type SyncStatus,
  type SynthesizeDocumentResult,
  type SystemDiagnosticsDto,
  type TagCount,
  type ThumbnailTier,
  type TypeSafeExperimentalConfig,
  type TypeSafeStateDto,
  type TypeSafeTestResultDto,
  type UpdateCheckResponseDto,
  type UpdateDownloadProgress,
  type UpdatePreferencesDto,
  type VerifiedUpdateInstaller,
  type VersionStackCandidate,
  type VersionStackMutation,
  type VideoAuthChangedEvent,
  type VideoAuthPlatform,
  type VideoClipAnnotation,
  type VideoClipAnnotationDraftInput,
  type VideoDownloadPreference,
  type VideoDownloadProbeResult,
  type VideoDownloadToolchainStatus,
  type VideoPlatformAccountStatus,
  type VideoQualityOption,
  type VideoStreamMetadataEvent,
  type VideoStreamPlaybackPlan,
  type VideoToolInstallProgress,
  type VideoToolsInstallResult,
  type WebdavTestResultDto,
  type WindowSurfaceState,
} from '../types/domain';

export type WindowResizeDirection =
  | 'North'
  | 'South'
  | 'East'
  | 'West'
  | 'NorthEast'
  | 'NorthWest'
  | 'SouthEast'
  | 'SouthWest';

export type ClipboardCollectedPayload =
  | number
  | {
      count: number;
      message?: string | null;
      tone?: 'success' | 'warning' | 'info';
    };

export interface CharkleEventHandlers {
  onLibraryChanged?: () => void;
  onSyncStatus?: (status: SyncStatus) => void;
  onSyncProgressiveMetadata?: (payload: { hasBoards: boolean }) => void;
  onSyncProgressiveThumbnails?: (assetIds: string[]) => void;
  onAssetEnriched?: (assetId: string) => void;
  onBoardUpdated?: (boardId: string) => void;
  onClipboardChanged?: (preview: ClipboardPreview) => void;
  onClipboardCollected?: (payload: ClipboardCollectedPayload) => void;
  onExtensionImported?: (payload: {
    count: number;
    targetFolderId?: string | null;
    targetBoardId?: string | null;
  }) => void;
  onShelfState?: (state: {
    expanded: boolean;
    pinned: boolean;
    defaultTargetMode?: ShelfTargetMode;
    minimalMode?: boolean;
    dockEdge?: ShelfDockEdge;
    presentationMode?: ShelfPresentationMode;
    trigger?: ShelfExpandTrigger;
  }) => void;
  onShelfSettings?: (settings: ShelfSettings) => void;
  onShelfDragHover?: (payload: { active: boolean; count: number }) => void;
  onShelfDropStatus?: (payload: { phase: 'processing' | 'done' | 'error'; message: string }) => void;
  onLeaveCheck?: (kind: GuardedExitKind) => void;
  onMainOpenAsset?: (payload: { assetId: string; openQuickLook: boolean }) => void | Promise<void>;
  onDeepLinkNavigate?: (payload: DeepLinkPayload) => void;
  onMoodboardAgentStep?: (step: MoodboardAgentStep) => void;
  onSurfaceState?: (state: WindowSurfaceState) => void;
  onUpdateProgress?: (progress: UpdateDownloadProgress) => void;
  onUpdatePhase?: (phase: string) => void;
  onMainCheckUpdates?: () => void;
  onGDirectInstallProgress?: (progress: GDirectInstallProgress) => void;
  onPinterestAuthChanged?: (autoCloseLogin: boolean) => void;
  onPinterestTrayImportProgress?: (progress: PinterestTrayImportProgress) => void;
  onPinterestBoardImportProgress?: (progress: PinterestBoardImportProgress) => void;
  onVideoAuthChanged?: (event: VideoAuthChangedEvent) => void;
  onVideoToolsInstallProgress?: (progress: VideoToolInstallProgress) => void;
  onVideoStreamMetadata?: (event: VideoStreamMetadataEvent) => void;
  onSyncContentConflictsResolved?: (payload: { count: number }) => void;
  onAppPreferencesChanged?: (prefs: AppPreferences) => void;
  onLocalImportMoveReport?: (report: LocalImportMoveReport) => void;
  onLinkedOriginalFocus?: () => string[];
  onOriginalDownloadBatches?: (batches: OriginalDownloadBatchSnapshot[]) => void;
  onOriginalDownloadSummary?: (event: OriginalDownloadSummaryEvent) => void;
  onOriginalDownloadBackgroundStatus?: (event: OriginalDownloadBackgroundStatusEvent) => void;
}

export type GuardedExitKind = 'windowClose' | 'minimalMode' | 'appQuit';
export interface StartupFailure {
  title: string;
  stage: string;
  reasonCode: string;
  summary: string;
  technicalDetail: string;
  libraryDir: string;
  databasePath: string;
}
export type StartupMode = { mode: 'ready' } | { mode: 'recovery'; failure: StartupFailure };

export interface CharkleTransport {
  readonly kind: 'tauri' | 'mock';

  // Media zero-copy URL builders
  thumbnailUrl(assetId: string, tier?: ThumbnailTier): string;
  clipThumbnailUrl(assetId: string, clipId: string): string;
  originalUrl(assetId: string, opts?: { cachedOnly?: boolean }): string;
  captureFrameUrl(token: string): string;
  videoStreamProxyUrl(
    url: string,
    opts?: { referer?: string | null; uaPreset?: 'browser' | 'ios-youtube' | 'android-youtube' },
  ): string;

  // Assets
  fetchAssets(criteria: FilterCriteria): Promise<AssetRecord[]>;
  fetchAsset(id: string): Promise<AssetRecord | null>;
  ingestFiles(paths: string[], targetFolderId?: string | null, targetBoardId?: string | null, importMode?: LocalImportMode): Promise<AssetRecord[]>;
  ingestUrl(url: string, title?: string | null, notes?: string | null, targetFolderId?: string | null, targetBoardId?: string | null): Promise<AssetRecord[]>;
  ingestText(title: string, text: string, sourceUrl?: string | null, targetFolderId?: string | null, targetBoardId?: string | null): Promise<AssetRecord[]>;
  ingestSwatch(hex: string, title?: string | null, targetFolderId?: string | null, targetBoardId?: string | null): Promise<AssetRecord[]>;
  ingestImageBase64(dataBase64: string, suggestedName: string, sourceUrl?: string | null, targetFolderId?: string | null, targetBoardId?: string | null): Promise<AssetRecord[]>;
  updateAssets(patch: AssetBatchPatch): Promise<AssetRecord[]>;
  permanentlyDeleteAssets(ids: string[]): Promise<PermanentDeleteResult>;
  markAssetOpened(id: string): Promise<AssetRecord | null>;
  similarAssets(assetId: string, limit?: number): Promise<ScoredAsset[]>;
  suggestFolder(assetId: string): Promise<FolderSuggestion | null>;
  hydrateImageMetadata(id: string): Promise<AssetRecord | null>;
  hydrateVideoMetadata(id: string): Promise<AssetRecord | null>;
  refreshRichAsset(id: string): Promise<AssetRecord>;
  importMaterialPackages(
    paths: string[],
    targetFolderId?: string | null,
    targetBoardId?: string | null,
  ): Promise<MaterialPackageImportResult[]>;
  importPureRefScenes(
    paths: string[],
    targetFolderId?: string | null,
    createMoodboard?: boolean,
  ): Promise<PureRefImportResult[]>;
  exportAssetsToPureRef(
    assetIds: string[],
    destinationPath: string,
  ): Promise<PureRefExportReport>;
  exportMoodboardToPureRef(
    document: MoodboardDocument,
    destinationPath: string,
    selectedNodeIds?: string[] | null,
  ): Promise<PureRefExportReport>;
  extractLinkMediaAttachment(
    assetId: string,
    attachmentUrl: string,
    attachmentKind: SocialMediaAttachmentKind,
    attachmentIndex?: number | null,
    videoPreference?: VideoDownloadPreference | null,
  ): Promise<AssetRecord>;
  batchExtractLinkMedia(assetIds: string[]): Promise<BatchLinkMediaExtractionReport>;
  resolveVideoPlaybackPlan(assetId: string): Promise<VideoStreamPlaybackPlan>;
  probeVideoDownloadOptions(
    assetId: string,
    attachmentUrl?: string | null,
  ): Promise<VideoDownloadProbeResult>;
  getVideoDownloadToolchainStatus(): Promise<VideoDownloadToolchainStatus>;
  installVideoDownloadTools(forceReinstall?: boolean): Promise<VideoToolsInstallResult>;
  videoAuthListAccounts(): Promise<VideoPlatformAccountStatus[]>;
  videoAuthOpenLogin(platform: VideoAuthPlatform, clearExisting?: boolean): Promise<void>;
  videoAuthCloseLogin(): Promise<void>;
  videoAuthCheckSession(platform: VideoAuthPlatform): Promise<VideoPlatformAccountStatus>;
  videoAuthSignOut(platform: VideoAuthPlatform): Promise<VideoPlatformAccountStatus>;
  updateAssetCoverImage(assetId: string, imageBase64: string): Promise<AssetRecord>;
  upsertVideoClipAnnotation(
    assetId: string,
    input: VideoClipAnnotationDraftInput,
  ): Promise<AssetRecord>;
  deleteVideoClipAnnotation(assetId: string, clipId: string): Promise<AssetRecord>;
  captureWebviewRegionJpeg(
    x: number,
    y: number,
    width: number,
    height: number,
    devicePixelRatio?: number,
  ): Promise<string>;
  pickPureRefFilesDialog(): Promise<string[]>;
  scanDuplicates(
    scope: DeduplicationScanScope,
    sensitivity: DeduplicationSensitivity,
    mediaKinds?: MediaKind[] | null,
  ): Promise<DeduplicationScanReport>;
  resolveDuplicateGroups(
    plans: DeduplicationResolutionPlan[],
    disposal: DuplicateDisposalMode,
    mergeMetadata: boolean,
  ): Promise<DeduplicationCleanupResult>;

  // Folders, Smart Folders & Tags
  fetchFolders(): Promise<FolderRecord[]>;
  createFolder(name: string, parentId?: string | null): Promise<FolderRecord>;
  renameFolder(id: string, newName: string): Promise<FolderRecord>;
  moveFolder(id: string, newParentId: string | null, insertAtIndex?: number | null): Promise<FolderRecord[]>;
  updateFolderAppearance(id: string, colorHex: string | null, customSymbol: string | null): Promise<FolderRecord>;
  deleteFolder(id: string, trashContents?: boolean): Promise<void>;
  fetchSmartFolders(): Promise<SmartFolderRecord[]>;
  saveSmartFolder(folder: SmartFolderRecord): Promise<SmartFolderRecord[]>;
  deleteSmartFolder(id: string): Promise<SmartFolderRecord[]>;
  fetchTagCounts(): Promise<TagCount[]>;
  inboxCount(): Promise<number>;

  // Query, Boards & Seeding
  quickJump(query: string, limit?: number): Promise<QuickJumpMatch[]>;
  fetchBoards(): Promise<MoodboardSummary[]>;
  fetchBoard(id: string): Promise<MoodboardDocument | null>;
  saveBoard(doc: MoodboardDocument, base?: MoodboardDocument): Promise<MoodboardDocument>;
  deleteBoard(id: string): Promise<void>;
  setBoardPinnedOffline(id: string, pinned: boolean): Promise<MoodboardDocument>;
  getStartupState(): Promise<StartupMode>;
  retryOpenLibrary(): Promise<StartupMode>;
  openLibraryLocation(): Promise<void>;
  quitFromRecovery(): Promise<void>;
  setMoodboardDirty(dirty: boolean): Promise<void>;
  completeGuardedExit(kind: GuardedExitKind): Promise<void>;

  // Media Cache & System Actions
  cacheStats(): Promise<CacheStats>;
  setCacheBudgetBytes(bytes: number): Promise<number>;
  evictCacheNow(): Promise<CacheStats>;
  listDownloadedVideoCache(): Promise<DownloadedVideoCacheItem[]>;
  releaseBookmarkLocalVideos(
    assetIds: string[],
    allowPinned?: boolean,
  ): Promise<ReleaseLocalVideoReport>;
  releaseAllDownloadedVideoCache(includePinned?: boolean): Promise<ReleaseLocalVideoReport>;
  readAssetTextContent(id: string): Promise<string | null>;
  detectVersionStackCandidate(input: {
    filePath?: string | null;
    fileName?: string | null;
    targetFolderId?: string | null;
    assetId?: string | null;
  }): Promise<VersionStackCandidate | null>;
  manageVersionStack(mutation: VersionStackMutation): Promise<AssetRecord[]>;
  readStructuredDocument(assetId: string): Promise<StructuredDocumentPayload>;
  compareDocumentVersions(input: {
    baseAssetId: string;
    targetAssetId: string;
    sheetName?: string | null;
    primaryKeyCol?: number | null;
    useOcrIfScanned?: boolean;
  }): Promise<DocumentComparisonReport>;
  synthesizeDocumentVersion(input: {
    baseAssetId: string;
    targetAssetId: string;
    preferTargetAsTemplate?: boolean;
    decisions: DocumentMergeDecision[];
    editorName?: string | null;
    changeNote?: string | null;
  }): Promise<SynthesizeDocumentResult>;
  revealInExplorer(id: string): Promise<void>;
  openDirectoryInExplorer(path: string): Promise<void>;
  openExternalUrl(url: string): Promise<void>;
  pickFilesDialog(): Promise<string[]>;
  pickMaterialPackageFilesDialog(): Promise<string[]>;
  pickJsonFileDialog(title?: string): Promise<string | null>;

  // Sync
  syncConfig(): Promise<DriveSyncConfig>;
  saveSyncConfig(config: DriveSyncConfig): Promise<void>;
  syncStatus(): Promise<SyncStatus>;
  syncNow(): Promise<SyncReport>;
  syncQuietlyIfReady(respectAutoSyncEnabled?: boolean): Promise<SyncReport | null>;
  getSyncAuthState(): Promise<SyncAuthStateDto>;
  saveGoogleOAuthClient(clientId: string, clientSecret: string): Promise<boolean>;
  importGoogleOAuthSecretFile(filePath: string): Promise<boolean>;
  signInGoogleDrive(): Promise<SyncStatus>;
  signOutGoogleDrive(): Promise<SyncStatus>;
  testWebdavConnection(
    config: DriveSyncConfig,
    password?: string | null,
  ): Promise<WebdavTestResultDto>;
  probeICloudDriveAvailability(): Promise<ICloudDriveAvailability>;
  saveBackendWebdavPassword(backendId: string, password: string): Promise<void>;
  hasBackendWebdavPassword(backendId: string): Promise<boolean>;
  testBackendConnection(
    profile: SyncBackendProfile,
    webdavPassword?: string | null,
  ): Promise<BackendTestResultDto>;
  syncBackend(backendId: string): Promise<SyncReport>;
  removeSyncBackend(backendId: string): Promise<DriveSyncConfig>;

  // Window Chrome & Snap Layouts
  setWindowTheme(isDark: boolean): Promise<WindowSurfaceState>;
  setWindowFullscreenChrome(isFullscreen: boolean): Promise<void>;
  setMaximizeButtonRect(rect: ClientRect | null): Promise<void>;
  windowMinimize(): Promise<void>;
  windowToggleMaximize(): Promise<boolean>;
  windowClose(): Promise<void>;
  windowIsMaximized(): Promise<boolean>;
  windowStartResize(direction: WindowResizeDirection): Promise<void>;

  // M3 Native Windows Shelf, OLE Drag-Out, Region Capture, Clipboard, Hotkeys & OCR
  startOutboundDrag(assetIds: string[], opts?: { exactVersion?: boolean }): Promise<DragOutOutcome>;
  setShelfHitRect(rect: ClientRect | null): Promise<void>;
  toggleShelf(): Promise<boolean>;
  showShelf(pinned?: boolean): Promise<void>;
  hideShelf(): Promise<void>;
  setShelfPinned(pinned: boolean): Promise<boolean>;
  startRegionCapture(targetFolderId?: string | null, targetBoardId?: string | null): Promise<CaptureSessionInfo>;
  getCaptureSession(token: string): Promise<CaptureSessionInfo | null>;
  commitRegionCapture(
    token: string,
    x: number,
    y: number,
    width: number,
    height: number,
    targetFolderId?: string | null,
    targetBoardId?: string | null,
  ): Promise<AssetRecord[]>;
  cancelRegionCapture(token: string): Promise<void>;
  collectClipboardNow(targetFolderId?: string | null, targetBoardId?: string | null): Promise<number>;
  getClipboardPreview(): Promise<ClipboardPreview | null>;
  getDesktopIntegrationStatus(): Promise<DesktopIntegrationStatus>;
  setAutostartEnabled(enabled: boolean): Promise<boolean>;
  updateHotkeys(config: HotkeyConfig): Promise<HotkeyConfig>;
  getOcrDiagnostics(): Promise<OcrDiagnostics>;
  runAssetOcr(id: string): Promise<AssetRecord | null>;
  focusMainWindow(): Promise<void>;
  openMainWindow(): Promise<void>;
  openAssetInMainWindow(assetId: string, openQuickLook?: boolean): Promise<void>;
  copyAssetsToClipboard(
    assetIds: string[],
    opts?: { exactVersion?: boolean; source?: 'copy' | 'cut' },
  ): Promise<ClipboardCopyResult>;
  getOriginalDownloadBatches(): Promise<OriginalDownloadBatchSnapshot[]>;
  cancelOriginalDownloadBatch(batchId: string): Promise<void>;
  retryOriginalDownloadBatch(batchId: string): Promise<void>;
  dismissOriginalDownloadBatch(batchId: string): Promise<void>;
  takeSelfOutboundDrop(): Promise<string[] | null>;
  getShelfSettings(): Promise<ShelfSettings>;
  saveShelfSettings(settings: ShelfSettings): Promise<ShelfSettings>;
  setMinimalMode(enabled: boolean): Promise<ShelfSettings>;
  setShelfAllowActivate(allow: boolean): Promise<void>;
  // Readable Originals, Default App Launch, Preferences & Local Import Mode
  renameOriginalFile(id: string, toTitle: string): Promise<AssetRecord>;
  openAssetsWithDefaultApp(assetIds: string[]): Promise<OpenWithDefaultAppResult>;
  getAppPreferences(): Promise<AppPreferences>;
  setAppPreferences(preferences: AppPreferences): Promise<AppPreferences>;
  readClipboardFilePaths(): Promise<string[]>;
  takeMainDropModifierOverride(): Promise<LocalImportMode | null>;
  linkedOriginalAvailable(id: string): Promise<boolean>;
  inspectLocalImportSources(paths: string[]): Promise<{ movable: string[]; linkable: string[] }>;
  trashVerifiedImportSources(
    sources: string[],
    importedHashes: string[],
  ): Promise<LocalImportMoveReport>;
  collectClipboardWithMode(
    targetFolderId?: string | null,
    targetBoardId?: string | null,
    overrideMode?: LocalImportMode | null,
  ): Promise<CollectClipboardResult>;

  // M4 Moodboard Studio, Curator Harness & Exporters
  curateMoodboard(request: MoodboardCurationRequest): Promise<MoodboardProposal>;
  solveEditorialLayout(document: MoodboardDocument, containerWidth: number): Promise<EditorialLayoutResult>;
  exportBoardFile(
    document: MoodboardDocument,
    options: MoodboardExportOptions,
    destinationPath: string,
  ): Promise<MoodboardExportReport>;
  exportBoardImageFile(
    document: MoodboardDocument,
    options: MoodboardExportOptions,
    destinationPath: string,
  ): Promise<number>;
  copyBoardImageToClipboard(
    document: MoodboardDocument,
    options: MoodboardExportOptions,
  ): Promise<number>;
  writeBoardFragmentClipboard(
    fragmentJson: string,
    assetIds: string[],
  ): Promise<BoardFragmentClipboardResult>;
  readBoardFragmentClipboard(): Promise<string | null>;
  exportBoardFigmaBridge(
    document: MoodboardDocument,
    options: MoodboardExportOptions,
    destinationPath: string,
  ): Promise<FigmaBridgeExportReport>;
  saveFileDialog(
    defaultPath: string,
    filters: Array<{ name: string; extensions: string[] }>,
  ): Promise<string | null>;
  pickDirectoryDialog(title?: string): Promise<string | null>;

  // M5 Hybrid Cloud AI, TypeSafe Jev, External Agent, Storage Migration & Diagnostics
  getAiProviderState(): Promise<AIProviderStateDto>;
  saveAiProviderConfig(
    config: AIProviderConfig,
    opts?: { apiKey?: string | null; clearApiKey?: boolean },
  ): Promise<AIProviderStateDto>;
  testAiProviderConnection(): Promise<AIConnectionTestResult>;
  resetAiUsage(category?: CloudAIUsageCategory | null): Promise<CloudAIUsageSummary>;
  signInWithChatgpt(reconsent?: boolean, switchAccount?: boolean): Promise<AIProviderStateDto>;
  disconnectChatgptAccount(): Promise<ChatGPTAccountSession>;
  getTypesafeState(): Promise<TypeSafeStateDto>;
  saveTypesafeConfig(
    config: TypeSafeExperimentalConfig,
    opts?: { apiKey?: string | null; clearApiKey?: boolean },
  ): Promise<TypeSafeStateDto>;
  testTypesafeConnection(): Promise<TypeSafeTestResultDto>;
  enrichAssets(assetIds: string[]): Promise<AssetRecord[]>;
  runInboxSmartTriage(assetIds?: string[], maxCount?: number): Promise<InboxTriageRecommendation[]>;
  getExternalAgentState(): Promise<ExternalAgentStateDto>;
  saveExternalAgentConfig(config: ExternalAgentConfig): Promise<ExternalAgentStateDto>;
  mintExternalAgentToken(
    name: string,
    accessLevel: ExternalAgentAccessLevel,
  ): Promise<MintExternalAgentTokenDto>;
  toggleExternalAgentToken(tokenId: string, enabled: boolean): Promise<ExternalAgentStateDto>;
  revokeExternalAgentToken(tokenId: string): Promise<ExternalAgentStateDto>;
  runExternalAgentSelfCheck(): Promise<ExternalAgentSelfCheckDto>;
  rebuildLocalVisualIndex(): Promise<RebuildIndexResultDto>;
  saveWebdavPassword(password: string): Promise<void>;
  runStorageMigration(
    targetConfig: DriveSyncConfig,
    webdavPassword?: string | null,
  ): Promise<StorageMigrationReport>;
  getSystemDiagnostics(): Promise<SystemDiagnosticsDto>;
  installGDirectCli(): Promise<GDirectInstallResult>;
  exportFigmaPluginBundle(destinationDir: string): Promise<string>;

  // Browser Extension Bridge
  getExtensionBridgeState(): Promise<ExtensionBridgeStateDto>;
  setExtensionBridgeEnabled(enabled: boolean): Promise<ExtensionBridgeStateDto>;
  setExtensionAutoPair(allowLocalAutoPair: boolean): Promise<ExtensionBridgeStateDto>;
  regenerateExtensionBridgeToken(): Promise<ExtensionBridgeStateDto>;
  revealBundledBrowserExtension(): Promise<string>;

  // Native GitHub Releases In-App Updater
  getUpdatePreferences(): Promise<UpdatePreferencesDto>;
  setAutoCheckUpdates(enabled: boolean): Promise<UpdatePreferencesDto>;
  skipUpdateVersion(version: string): Promise<UpdatePreferencesDto>;
  clearSkippedUpdateVersion(): Promise<UpdatePreferencesDto>;
  checkForUpdates(manual?: boolean): Promise<UpdateCheckResponseDto>;
  downloadAndVerifyUpdate(update: AppReleaseUpdate): Promise<VerifiedUpdateInstaller>;
  cancelUpdateDownload(): Promise<void>;
  installAndRelaunchUpdate(installerPath: string): Promise<void>;
  openUpdateInstaller(installerPath: string): Promise<void>;
  revealUpdateInstaller(installerPath: string): Promise<void>;

  // Pinterest Infinite Spatial Browser, Collection Tray & Board Batch Import
  pinterestOpenLoginWindow(): Promise<void>;
  pinterestCloseLoginWindow(): Promise<void>;
  pinterestCheckSession(): Promise<PinterestAccount | null>;
  pinterestSignOut(): Promise<void>;
  pinterestFetchFeed(
    source: PinterestFeedSource,
    bookmark?: string | null,
    pageSize?: number,
  ): Promise<PinterestFeedPage>;
  pinterestFetchBoards(username: string): Promise<PinterestBoard[]>;
  pinterestFetchPinDetail(pin: PinterestPin): Promise<PinterestPinDetailResult>;
  pinterestFetchSimilarPins(
    pin: PinterestPin,
    bookmark?: string | null,
    pageSize?: number,
  ): Promise<PinterestFeedPage>;
  pinterestExistingImportedPinIds(): Promise<string[]>;
  pinterestImportPins(
    pins: PinterestPin[],
    targetFolderId: string | null,
    extraTags: string[],
    skipDuplicates?: boolean,
  ): Promise<PinterestBatchImportReport>;
  pinterestImportBoards(
    boards: PinterestBoard[],
    destination: PinterestBoardImportDestination,
    extraTags: string[],
    skipDuplicates?: boolean,
  ): Promise<PinterestBoardsImportReport>;
  pinterestCancelBoardImport(): Promise<void>;

  // Live Events
  subscribeEvents(handlers: CharkleEventHandlers, signal?: AbortSignal): Promise<() => void>;
}

export function isTauriRuntime(): boolean {
  return typeof window !== 'undefined' && '__TAURI_INTERNALS__' in window;
}

export class TauriTransport implements CharkleTransport {
  private mainActionDrain = Promise.resolve();
  readonly kind = 'tauri' as const;

  thumbnailUrl(assetId: string, tier: ThumbnailTier = 'grid520'): string {
    return `http://charkle-media.localhost/thumb/${encodeURIComponent(assetId)}/${tier}`;
  }

  clipThumbnailUrl(assetId: string, clipId: string): string {
    return `http://charkle-media.localhost/clip-thumb/${encodeURIComponent(assetId)}/${encodeURIComponent(clipId)}`;
  }

  originalUrl(assetId: string, opts?: { cachedOnly?: boolean }): string {
    const suffix = opts?.cachedOnly ? '?cachedOnly=1' : '';
    return `https://charkle-media.localhost/original/${encodeURIComponent(assetId)}${suffix}`;
  }

  captureFrameUrl(token: string): string {
    return `http://charkle-media.localhost/capture-frame/${encodeURIComponent(token)}`;
  }

  videoStreamProxyUrl(
    url: string,
    opts?: { referer?: string | null; uaPreset?: 'browser' | 'ios-youtube' | 'android-youtube' },
  ): string {
    const params = new URLSearchParams();
    params.set('url', url);
    if (opts?.referer) params.set('referer', opts.referer);
    if (opts?.uaPreset && opts.uaPreset !== 'browser') params.set('ua', opts.uaPreset);
    return `http://charkle-media.localhost/proxy-video-stream?${params.toString()}`;
  }

  async fetchAssets(criteria: FilterCriteria): Promise<AssetRecord[]> {
    const wireCriteria: FilterCriteria =
      criteria.sortBy === 'custom' ? { ...criteria, sortBy: 'newest' } : criteria;
    const assets: AssetRecord[] = [];
    let receivedPages = 0;
    let expectedPages: number | undefined;
    let finish: () => void = () => {};
    const allPages = new Promise<void>((resolve) => {
      finish = resolve;
    });
    const onPage = new Channel<AssetRecord[]>((page) => {
      assets.push(...page);
      receivedPages += 1;
      if (receivedPages === expectedPages) finish();
    });
    expectedPages = await invoke<number>('fetch_assets', { criteria: wireCriteria, onPage });
    if (receivedPages !== expectedPages) await allPages;
    return assets;
  }

  fetchAsset(id: string): Promise<AssetRecord | null> {
    return invoke('fetch_asset', { id });
  }

  ingestFiles(paths: string[], targetFolderId?: string | null, targetBoardId?: string | null, importMode?: LocalImportMode): Promise<AssetRecord[]> {
    return invoke('ingest_files', { paths, importMode: importMode ?? null, targetFolderId: targetFolderId ?? null, targetBoardId: targetBoardId ?? null });
  }

  ingestUrl(url: string, title?: string | null, notes?: string | null, targetFolderId?: string | null, targetBoardId?: string | null): Promise<AssetRecord[]> {
    return invoke('ingest_url', { url, title: title ?? null, notes: notes ?? null, targetFolderId: targetFolderId ?? null, targetBoardId: targetBoardId ?? null });
  }

  ingestText(title: string, text: string, sourceUrl?: string | null, targetFolderId?: string | null, targetBoardId?: string | null): Promise<AssetRecord[]> {
    return invoke('ingest_text', { title, text, sourceUrl: sourceUrl ?? null, targetFolderId: targetFolderId ?? null, targetBoardId: targetBoardId ?? null });
  }

  ingestSwatch(hex: string, title?: string | null, targetFolderId?: string | null, targetBoardId?: string | null): Promise<AssetRecord[]> {
    return invoke('ingest_swatch', { hex, title: title ?? null, targetFolderId: targetFolderId ?? null, targetBoardId: targetBoardId ?? null });
  }

  ingestImageBase64(dataBase64: string, suggestedName: string, sourceUrl?: string | null, targetFolderId?: string | null, targetBoardId?: string | null): Promise<AssetRecord[]> {
    return invoke('ingest_image_base64', { dataBase64, suggestedName, sourceUrl: sourceUrl ?? null, targetFolderId: targetFolderId ?? null, targetBoardId: targetBoardId ?? null });
  }

  updateAssets(patch: AssetBatchPatch): Promise<AssetRecord[]> {
    return invoke('update_assets', { patch });
  }

  permanentlyDeleteAssets(ids: string[]): Promise<PermanentDeleteResult> {
    return invoke('permanently_delete_assets', { ids });
  }

  markAssetOpened(id: string): Promise<AssetRecord | null> {
    return invoke('mark_asset_opened', { id });
  }

  similarAssets(assetId: string, limit = 12): Promise<ScoredAsset[]> {
    return invoke('similar_assets', { assetId, limit });
  }

  suggestFolder(assetId: string): Promise<FolderSuggestion | null> {
    return invoke('suggest_folder', { assetId });
  }

  hydrateImageMetadata(id: string): Promise<AssetRecord | null> {
    return invoke('hydrate_image_metadata', { id });
  }

  hydrateVideoMetadata(id: string): Promise<AssetRecord | null> {
    return invoke('hydrate_video_metadata', { id });
  }

  refreshRichAsset(id: string): Promise<AssetRecord> {
    return invoke('refresh_rich_asset', { id });
  }

  importMaterialPackages(
    paths: string[],
    targetFolderId?: string | null,
    targetBoardId?: string | null,
  ): Promise<MaterialPackageImportResult[]> {
    return invoke('import_material_packages', {
      paths,
      targetFolderId: targetFolderId ?? null,
      targetBoardId: targetBoardId ?? null,
    });
  }

  importPureRefScenes(
    paths: string[],
    targetFolderId?: string | null,
    createMoodboard = true,
  ): Promise<PureRefImportResult[]> {
    return invoke('import_pureref_scenes', {
      paths,
      targetFolderId: targetFolderId ?? null,
      createMoodboard,
    });
  }

  exportAssetsToPureRef(
    assetIds: string[],
    destinationPath: string,
  ): Promise<PureRefExportReport> {
    return invoke('export_assets_to_pureref', {
      assetIds,
      destinationPath,
    });
  }

  exportMoodboardToPureRef(
    document: MoodboardDocument,
    destinationPath: string,
    selectedNodeIds?: string[] | null,
  ): Promise<PureRefExportReport> {
    return invoke('export_moodboard_to_pureref', {
      document,
      destinationPath,
      selectedNodeIds: selectedNodeIds ?? null,
    });
  }

  extractLinkMediaAttachment(
    assetId: string,
    attachmentUrl: string,
    attachmentKind: SocialMediaAttachmentKind,
    attachmentIndex?: number | null,
    videoPreference?: VideoDownloadPreference | null,
  ): Promise<AssetRecord> {
    return invoke('extract_link_media_attachment', {
      assetId,
      attachmentUrl,
      attachmentKind,
      attachmentIndex: attachmentIndex ?? null,
      videoPreference: videoPreference ?? null,
    });
  }

  batchExtractLinkMedia(assetIds: string[]): Promise<BatchLinkMediaExtractionReport> {
    return invoke('batch_extract_link_media', { assetIds });
  }

  resolveVideoPlaybackPlan(assetId: string): Promise<VideoStreamPlaybackPlan> {
    return invoke('resolve_video_playback_plan', { assetId });
  }

  probeVideoDownloadOptions(
    assetId: string,
    attachmentUrl?: string | null,
  ): Promise<VideoDownloadProbeResult> {
    return invoke('probe_video_download_options', {
      assetId,
      attachmentUrl: attachmentUrl ?? null,
    });
  }

  getVideoDownloadToolchainStatus(): Promise<VideoDownloadToolchainStatus> {
    return invoke('get_video_download_toolchain_status');
  }

  installVideoDownloadTools(forceReinstall = false): Promise<VideoToolsInstallResult> {
    return invoke('install_video_download_tools', { forceReinstall });
  }

  videoAuthListAccounts(): Promise<VideoPlatformAccountStatus[]> {
    return invoke('video_auth_list_accounts');
  }

  videoAuthOpenLogin(platform: VideoAuthPlatform, clearExisting = false): Promise<void> {
    return invoke('video_auth_open_login', { platform, clearExisting });
  }

  videoAuthCloseLogin(): Promise<void> {
    return invoke('video_auth_close_login');
  }

  videoAuthCheckSession(platform: VideoAuthPlatform): Promise<VideoPlatformAccountStatus> {
    return invoke('video_auth_check_session', { platform });
  }

  videoAuthSignOut(platform: VideoAuthPlatform): Promise<VideoPlatformAccountStatus> {
    return invoke('video_auth_sign_out', { platform });
  }

  updateAssetCoverImage(assetId: string, imageBase64: string): Promise<AssetRecord> {
    return invoke('update_asset_cover_image', { assetId, imageBase64 });
  }

  upsertVideoClipAnnotation(
    assetId: string,
    input: VideoClipAnnotationDraftInput,
  ): Promise<AssetRecord> {
    return invoke('upsert_video_clip_annotation', {
      assetId,
      clipId: input.clipId ?? null,
      startSeconds: input.startSeconds,
      endSeconds: input.endSeconds,
      title: input.title ?? null,
      note: input.note,
      colorHex: input.colorHex ?? null,
      thumbnailBase64: input.thumbnailBase64 ?? null,
      removeThumbnail: input.removeThumbnail ?? false,
    });
  }

  deleteVideoClipAnnotation(assetId: string, clipId: string): Promise<AssetRecord> {
    return invoke('delete_video_clip_annotation', { assetId, clipId });
  }

  captureWebviewRegionJpeg(
    x: number,
    y: number,
    width: number,
    height: number,
    devicePixelRatio = 1,
  ): Promise<string> {
    return invoke('capture_webview_region_jpeg', {
      x,
      y,
      width,
      height,
      devicePixelRatio,
    });
  }

  async pickPureRefFilesDialog(): Promise<string[]> {
    const selected = await openDialog({
      multiple: true,
      directory: false,
      title: '选择 PureRef 场景文件 (.pur)',
      filters: [{ name: 'PureRef 场景 (.pur)', extensions: ['pur'] }],
    });
    if (!selected) return [];
    return Array.isArray(selected) ? selected : [selected];
  }

  scanDuplicates(
    scope: DeduplicationScanScope,
    sensitivity: DeduplicationSensitivity,
    mediaKinds?: MediaKind[] | null,
  ): Promise<DeduplicationScanReport> {
    return invoke('scan_duplicates', {
      scope,
      sensitivity,
      mediaKinds: mediaKinds && mediaKinds.length > 0 ? mediaKinds : null,
    });
  }

  resolveDuplicateGroups(
    plans: DeduplicationResolutionPlan[],
    disposal: DuplicateDisposalMode,
    mergeMetadata: boolean,
  ): Promise<DeduplicationCleanupResult> {
    return invoke('resolve_duplicate_groups', {
      plans,
      disposal,
      mergeMetadata,
    });
  }

  fetchFolders(): Promise<FolderRecord[]> {
    return invoke('fetch_folders');
  }

  createFolder(name: string, parentId?: string | null): Promise<FolderRecord> {
    return invoke('create_folder', { name, parentId: parentId ?? null });
  }

  renameFolder(id: string, newName: string): Promise<FolderRecord> {
    return invoke('rename_folder', { id, newName });
  }

  moveFolder(id: string, newParentId: string | null, insertAtIndex?: number | null): Promise<FolderRecord[]> {
    return invoke('move_folder', { id, newParentId, insertAtIndex: insertAtIndex ?? null });
  }

  updateFolderAppearance(id: string, colorHex: string | null, customSymbol: string | null): Promise<FolderRecord> {
    return invoke('update_folder_appearance', { id, colorHex, customSymbol });
  }

  deleteFolder(id: string, trashContents = false): Promise<void> {
    return invoke('delete_folder', { id, trashContents });
  }

  fetchSmartFolders(): Promise<SmartFolderRecord[]> {
    return invoke('fetch_smart_folders');
  }

  saveSmartFolder(folder: SmartFolderRecord): Promise<SmartFolderRecord[]> {
    return invoke('save_smart_folder', { folder });
  }

  deleteSmartFolder(id: string): Promise<SmartFolderRecord[]> {
    return invoke('delete_smart_folder', { id });
  }

  fetchTagCounts(): Promise<TagCount[]> {
    return invoke('fetch_tag_counts');
  }

  inboxCount(): Promise<number> {
    return invoke('inbox_count');
  }

  quickJump(query: string, limit = 24): Promise<QuickJumpMatch[]> {
    return invoke('quick_jump', { query, limit });
  }

  fetchBoards(): Promise<MoodboardSummary[]> {
    return invoke('fetch_boards');
  }

  fetchBoard(id: string): Promise<MoodboardDocument | null> {
    return invoke('fetch_board', { id });
  }

  saveBoard(document: MoodboardDocument, base?: MoodboardDocument): Promise<MoodboardDocument> {
    return invoke('save_board', { document, base });
  }

  deleteBoard(id: string): Promise<void> {
    return invoke('delete_board', { id });
  }

  setBoardPinnedOffline(id: string, pinned: boolean): Promise<MoodboardDocument> {
    return invoke('set_board_pinned_offline', { id, pinned });
  }

  getStartupState(): Promise<StartupMode> { return invoke('get_startup_state'); }
  retryOpenLibrary(): Promise<StartupMode> { return invoke('retry_open_library'); }
  openLibraryLocation(): Promise<void> { return invoke('open_library_location'); }
  quitFromRecovery(): Promise<void> { return invoke('quit_from_recovery'); }
  setMoodboardDirty(dirty: boolean): Promise<void> { return invoke('set_moodboard_dirty', { dirty }); }
  completeGuardedExit(kind: GuardedExitKind): Promise<void> { return invoke('complete_guarded_exit', { kind }); }

  cacheStats(): Promise<CacheStats> {
    return invoke('cache_stats');
  }

  setCacheBudgetBytes(bytes: number): Promise<number> {
    return invoke('set_cache_budget_bytes', { bytes });
  }

  evictCacheNow(): Promise<CacheStats> {
    return invoke('evict_cache_now');
  }

  listDownloadedVideoCache(): Promise<DownloadedVideoCacheItem[]> {
    return invoke('list_downloaded_video_cache');
  }

  releaseBookmarkLocalVideos(
    assetIds: string[],
    allowPinned = true,
  ): Promise<ReleaseLocalVideoReport> {
    return invoke('release_bookmark_local_videos', { assetIds, allowPinned });
  }

  releaseAllDownloadedVideoCache(includePinned = false): Promise<ReleaseLocalVideoReport> {
    return invoke('release_all_downloaded_video_cache', { includePinned });
  }

  readAssetTextContent(id: string): Promise<string | null> {
    return invoke('read_asset_text_content', { id });
  }

  detectVersionStackCandidate(input: {
    filePath?: string | null;
    fileName?: string | null;
    targetFolderId?: string | null;
    assetId?: string | null;
  }): Promise<VersionStackCandidate | null> {
    return invoke('detect_version_stack_candidate', {
      filePath: input.filePath ?? null,
      fileName: input.fileName ?? null,
      targetFolderId: input.targetFolderId ?? null,
      assetId: input.assetId ?? null,
    });
  }

  manageVersionStack(mutation: VersionStackMutation): Promise<AssetRecord[]> {
    return invoke('manage_version_stack', {
      mutation: {
        action: mutation.action,
        assetIDs: mutation.assetIDs,
        targetAssetOrGroupID: mutation.targetAssetOrGroupID ?? null,
        primaryAssetID: mutation.primaryAssetID ?? null,
        editorName: mutation.editorName ?? null,
        changeNote: mutation.changeNote ?? null,
        versionLabel: mutation.versionLabel ?? null,
        pinAsPrimary: mutation.pinAsPrimary ?? false,
        adoptTargetFolder: mutation.adoptTargetFolder ?? true,
      },
    });
  }

  readStructuredDocument(assetId: string): Promise<StructuredDocumentPayload> {
    return invoke('read_structured_document', { assetId });
  }

  compareDocumentVersions(input: {
    baseAssetId: string;
    targetAssetId: string;
    sheetName?: string | null;
    primaryKeyCol?: number | null;
    useOcrIfScanned?: boolean;
  }): Promise<DocumentComparisonReport> {
    return invoke('compare_document_versions', {
      baseAssetId: input.baseAssetId,
      targetAssetId: input.targetAssetId,
      sheetName: input.sheetName ?? null,
      primaryKeyCol: input.primaryKeyCol ?? null,
      useOcrIfScanned: input.useOcrIfScanned ?? false,
    });
  }

  synthesizeDocumentVersion(input: {
    baseAssetId: string;
    targetAssetId: string;
    preferTargetAsTemplate?: boolean;
    decisions: DocumentMergeDecision[];
    editorName?: string | null;
    changeNote?: string | null;
  }): Promise<SynthesizeDocumentResult> {
    return invoke('synthesize_document_version', {
      baseAssetId: input.baseAssetId,
      targetAssetId: input.targetAssetId,
      preferTargetAsTemplate: input.preferTargetAsTemplate ?? true,
      decisions: input.decisions,
      editorName: input.editorName ?? null,
      changeNote: input.changeNote ?? null,
    });
  }

  revealInExplorer(id: string): Promise<void> {
    return invoke('reveal_in_explorer', { id });
  }

  openDirectoryInExplorer(path: string): Promise<void> {
    return invoke('open_directory_in_explorer', { path });
  }

  openExternalUrl(url: string): Promise<void> {
    return invoke('open_external_url', { url });
  }

  async pickFilesDialog(): Promise<string[]> {
    const selected = await openDialog({ multiple: true, directory: false });
    if (!selected) return [];
    return Array.isArray(selected) ? selected : [selected];
  }

  async pickMaterialPackageFilesDialog(): Promise<string[]> {
    const selected = await openDialog({
      multiple: true,
      directory: false,
      title: '选择外部素材包 (.eaglepack / .zip)',
      filters: [{ name: '素材包 (.eaglepack / .zip)', extensions: ['eaglepack', 'zip'] }],
    });
    if (!selected) return [];
    return Array.isArray(selected) ? selected : [selected];
  }

  async pickJsonFileDialog(title = '选择 JSON 凭证文件'): Promise<string | null> {
    const selected = await openDialog({
      multiple: false,
      directory: false,
      title,
      filters: [{ name: 'JSON', extensions: ['json'] }],
    });
    return typeof selected === 'string' && selected.length > 0 ? selected : null;
  }

  syncConfig(): Promise<DriveSyncConfig> {
    return invoke('sync_config');
  }

  saveSyncConfig(config: DriveSyncConfig): Promise<void> {
    return invoke('save_sync_config', { config });
  }

  syncStatus(): Promise<SyncStatus> {
    return invoke('sync_status');
  }

  syncNow(): Promise<SyncReport> {
    return invoke('sync_now');
  }

  syncQuietlyIfReady(respectAutoSyncEnabled = true): Promise<SyncReport | null> {
    return invoke('sync_quietly_if_ready', { respectAutoSyncEnabled });
  }

  getSyncAuthState(): Promise<SyncAuthStateDto> {
    return invoke('get_sync_auth_state');
  }

  saveGoogleOAuthClient(clientId: string, clientSecret: string): Promise<boolean> {
    return invoke('save_google_oauth_client', { clientId, clientSecret });
  }

  importGoogleOAuthSecretFile(filePath: string): Promise<boolean> {
    return invoke('import_google_oauth_secret_file', { filePath });
  }

  signInGoogleDrive(): Promise<SyncStatus> {
    return invoke('sign_in_google_drive');
  }

  signOutGoogleDrive(): Promise<SyncStatus> {
    return invoke('sign_out_google_drive');
  }

  testWebdavConnection(
    config: DriveSyncConfig,
    password?: string | null,
  ): Promise<WebdavTestResultDto> {
    return invoke('test_webdav_connection', { config, password: password ?? null });
  }

  probeICloudDriveAvailability(): Promise<ICloudDriveAvailability> {
    return invoke('probe_icloud_drive_availability');
  }

  saveBackendWebdavPassword(backendId: string, password: string): Promise<void> {
    return invoke('save_backend_webdav_password', { backendId, password });
  }

  hasBackendWebdavPassword(backendId: string): Promise<boolean> {
    return invoke('has_backend_webdav_password', { backendId });
  }

  testBackendConnection(
    profile: SyncBackendProfile,
    webdavPassword?: string | null,
  ): Promise<BackendTestResultDto> {
    return invoke('test_backend_connection', {
      profile,
      webdavPassword: webdavPassword ?? null,
    });
  }

  syncBackend(backendId: string): Promise<SyncReport> {
    return invoke('sync_backend', { backendId });
  }

  removeSyncBackend(backendId: string): Promise<DriveSyncConfig> {
    return invoke('remove_sync_backend', { backendId });
  }

  setWindowTheme(isDark: boolean): Promise<WindowSurfaceState> {
    return invoke('set_window_theme', { isDark });
  }

  setWindowFullscreenChrome(isFullscreen: boolean): Promise<void> {
    return invoke('set_window_fullscreen_chrome', { isFullscreen });
  }

  setMaximizeButtonRect(rect: ClientRect | null): Promise<void> {
    return invoke('set_maximize_button_rect', { rect });
  }

  windowMinimize(): Promise<void> {
    return invoke('window_minimize');
  }

  windowToggleMaximize(): Promise<boolean> {
    return invoke('window_toggle_maximize');
  }

  windowClose(): Promise<void> {
    return invoke('window_close');
  }

  windowIsMaximized(): Promise<boolean> {
    return invoke('window_is_maximized');
  }

  windowStartResize(direction: WindowResizeDirection): Promise<void> {
    return invoke('window_start_resize', { direction });
  }

  startOutboundDrag(
    assetIds: string[],
    opts?: { exactVersion?: boolean },
  ): Promise<DragOutOutcome> {
    return invoke('start_outbound_drag', {
      assetIds,
      exactVersion: opts?.exactVersion ?? false,
    });
  }

  setShelfHitRect(rect: ClientRect | null): Promise<void> {
    return invoke('set_shelf_hit_rect', { rect });
  }

  toggleShelf(): Promise<boolean> {
    return invoke('toggle_shelf');
  }

  showShelf(pinned = false): Promise<void> {
    return invoke('show_shelf', { pinned });
  }

  hideShelf(): Promise<void> {
    return invoke('hide_shelf');
  }

  setShelfPinned(pinned: boolean): Promise<boolean> {
    return invoke('set_shelf_pinned', { pinned });
  }

  startRegionCapture(targetFolderId?: string | null, targetBoardId?: string | null): Promise<CaptureSessionInfo> {
    return invoke('start_region_capture', {
      targetFolderId: targetFolderId ?? null,
      targetBoardId: targetBoardId ?? null,
    });
  }

  getCaptureSession(token: string): Promise<CaptureSessionInfo | null> {
    return invoke('get_capture_session', { token });
  }

  commitRegionCapture(
    token: string,
    x: number,
    y: number,
    width: number,
    height: number,
    targetFolderId?: string | null,
    targetBoardId?: string | null,
  ): Promise<AssetRecord[]> {
    return invoke('commit_region_capture', {
      token,
      x,
      y,
      width,
      height,
      targetFolderId: targetFolderId ?? null,
      targetBoardId: targetBoardId ?? null,
    });
  }

  cancelRegionCapture(token: string): Promise<void> {
    return invoke('cancel_region_capture', { token });
  }

  collectClipboardNow(targetFolderId?: string | null, targetBoardId?: string | null): Promise<number> {
    return invoke('collect_clipboard_now', {
      targetFolderId: targetFolderId ?? null,
      targetBoardId: targetBoardId ?? null,
    });
  }

  getClipboardPreview(): Promise<ClipboardPreview | null> {
    return invoke('get_clipboard_preview');
  }

  getDesktopIntegrationStatus(): Promise<DesktopIntegrationStatus> {
    return invoke('get_desktop_integration_status');
  }

  setAutostartEnabled(enabled: boolean): Promise<boolean> {
    return invoke('set_autostart_enabled', { enabled });
  }

  updateHotkeys(config: HotkeyConfig): Promise<HotkeyConfig> {
    return invoke('update_hotkeys', { config });
  }

  getOcrDiagnostics(): Promise<OcrDiagnostics> {
    return invoke('get_ocr_diagnostics');
  }

  runAssetOcr(id: string): Promise<AssetRecord | null> {
    return invoke('run_asset_ocr', { id });
  }

  focusMainWindow(): Promise<void> {
    return invoke('focus_main_window');
  }

  openMainWindow(): Promise<void> {
    return invoke('open_main_window');
  }

  openAssetInMainWindow(assetId: string, openQuickLook = true): Promise<void> {
    return invoke('open_asset_in_main_window', { assetId, openQuickLook });
  }

  copyAssetsToClipboard(
    assetIds: string[],
    opts?: { exactVersion?: boolean; source?: 'copy' | 'cut' },
  ): Promise<ClipboardCopyResult> {
    return invoke('copy_assets_to_clipboard', {
      assetIds,
      exactVersion: opts?.exactVersion ?? false,
      source: opts?.source ?? 'copy',
    });
  }

  getOriginalDownloadBatches(): Promise<OriginalDownloadBatchSnapshot[]> {
    return invoke('get_original_download_batches');
  }

  cancelOriginalDownloadBatch(batchId: string): Promise<void> {
    return invoke('cancel_original_download_batch', { batchId });
  }

  retryOriginalDownloadBatch(batchId: string): Promise<void> {
    return invoke('retry_original_download_batch', { batchId });
  }

  dismissOriginalDownloadBatch(batchId: string): Promise<void> {
    return invoke('dismiss_original_download_batch', { batchId });
  }

  takeSelfOutboundDrop(): Promise<string[] | null> {
    return invoke('take_self_outbound_drop');
  }

  getShelfSettings(): Promise<ShelfSettings> {
    return invoke('get_shelf_settings');
  }

  saveShelfSettings(settings: ShelfSettings): Promise<ShelfSettings> {
    return invoke('save_shelf_settings', { settings });
  }

  setMinimalMode(enabled: boolean): Promise<ShelfSettings> {
    return invoke('set_minimal_mode', { enabled });
  }

  setShelfAllowActivate(allow: boolean): Promise<void> {
    return invoke('set_shelf_allow_activate', { allow });
  }

  renameOriginalFile(id: string, toTitle: string): Promise<AssetRecord> {
    return invoke('rename_original_file', { id, toTitle });
  }

  openAssetsWithDefaultApp(assetIds: string[]): Promise<OpenWithDefaultAppResult> {
    return invoke('open_assets_with_default_app', { assetIds });
  }

  getAppPreferences(): Promise<AppPreferences> {
    return invoke('get_app_preferences');
  }

  setAppPreferences(preferences: AppPreferences): Promise<AppPreferences> {
    return invoke('set_app_preferences', { preferences });
  }

  readClipboardFilePaths(): Promise<string[]> {
    return invoke('read_clipboard_file_paths');
  }

  takeMainDropModifierOverride(): Promise<LocalImportMode | null> {
    return invoke('take_main_drop_modifier_override');
  }

  linkedOriginalAvailable(id: string): Promise<boolean> {
    return invoke('linked_original_available', { id });
  }

  inspectLocalImportSources(paths: string[]): Promise<{ movable: string[]; linkable: string[] }> {
    return invoke('inspect_local_import_sources', { paths });
  }

  trashVerifiedImportSources(
    sources: string[],
    importedHashes: string[],
  ): Promise<LocalImportMoveReport> {
    return invoke('trash_verified_import_sources', { sources, importedHashes });
  }

  collectClipboardWithMode(
    targetFolderId?: string | null,
    targetBoardId?: string | null,
    overrideMode?: LocalImportMode | null,
  ): Promise<CollectClipboardResult> {
    return invoke('collect_clipboard_with_mode', {
      targetFolderId: targetFolderId ?? null,
      targetBoardId: targetBoardId ?? null,
      overrideMode: overrideMode ?? null,
    });
  }

  curateMoodboard(request: MoodboardCurationRequest): Promise<MoodboardProposal> {
    return invoke('curate_moodboard', { request });
  }

  solveEditorialLayout(
    document: MoodboardDocument,
    containerWidth: number,
  ): Promise<EditorialLayoutResult> {
    return invoke('solve_editorial_layout', { document, containerWidth });
  }

  exportBoardImageFile(
    document: MoodboardDocument,
    options: MoodboardExportOptions,
    destinationPath: string,
  ): Promise<number> {
    return invoke('export_board_image_file', { document, options, destinationPath });
  }

  exportBoardFile(
    document: MoodboardDocument,
    options: MoodboardExportOptions,
    destinationPath: string,
  ): Promise<MoodboardExportReport> {
    return invoke('export_board_file', { document, options, destinationPath });
  }

  copyBoardImageToClipboard(
    document: MoodboardDocument,
    options: MoodboardExportOptions,
  ): Promise<number> {
    return invoke('copy_board_image_to_clipboard', { document, options });
  }

  writeBoardFragmentClipboard(
    fragmentJson: string,
    assetIds: string[],
  ): Promise<BoardFragmentClipboardResult> {
    return invoke('write_board_fragment_clipboard', { fragmentJson, assetIds });
  }

  readBoardFragmentClipboard(): Promise<string | null> {
    return invoke('read_board_fragment_clipboard');
  }

  exportBoardFigmaBridge(
    document: MoodboardDocument,
    options: MoodboardExportOptions,
    destinationPath: string,
  ): Promise<FigmaBridgeExportReport> {
    return invoke('export_board_figma_bridge', { document, options, destinationPath });
  }

  async saveFileDialog(
    defaultPath: string,
    filters: Array<{ name: string; extensions: string[] }>,
  ): Promise<string | null> {
    const selected = await saveDialog({ defaultPath, filters });
    return typeof selected === 'string' && selected.length > 0 ? selected : null;
  }

  async pickDirectoryDialog(title = '选择目录'): Promise<string | null> {
    const selected = await openDialog({ directory: true, multiple: false, title });
    return typeof selected === 'string' && selected.length > 0 ? selected : null;
  }

  getAiProviderState(): Promise<AIProviderStateDto> {
    return invoke('get_ai_provider_state');
  }

  saveAiProviderConfig(
    config: AIProviderConfig,
    opts?: { apiKey?: string | null; clearApiKey?: boolean },
  ): Promise<AIProviderStateDto> {
    return invoke('save_ai_provider_config', {
      payload: {
        config,
        apiKey: opts?.apiKey ?? null,
        clearApiKey: opts?.clearApiKey ?? false,
      },
    });
  }

  testAiProviderConnection(): Promise<AIConnectionTestResult> {
    return invoke('test_ai_provider_connection');
  }

  resetAiUsage(category?: CloudAIUsageCategory | null): Promise<CloudAIUsageSummary> {
    return invoke('reset_ai_usage', { category: category ?? null });
  }

  signInWithChatgpt(reconsent = false, switchAccount = false): Promise<AIProviderStateDto> {
    return invoke('sign_in_with_chatgpt', { reconsent, switchAccount });
  }

  disconnectChatgptAccount(): Promise<ChatGPTAccountSession> {
    return invoke('disconnect_chatgpt_account');
  }

  getTypesafeState(): Promise<TypeSafeStateDto> {
    return invoke('get_typesafe_state');
  }

  saveTypesafeConfig(
    config: TypeSafeExperimentalConfig,
    opts?: { apiKey?: string | null; clearApiKey?: boolean },
  ): Promise<TypeSafeStateDto> {
    return invoke('save_typesafe_config', {
      payload: {
        config,
        apiKey: opts?.apiKey ?? null,
        clearApiKey: opts?.clearApiKey ?? false,
      },
    });
  }

  testTypesafeConnection(): Promise<TypeSafeTestResultDto> {
    return invoke('test_typesafe_connection');
  }

  enrichAssets(assetIds: string[]): Promise<AssetRecord[]> {
    return invoke('enrich_assets', { assetIds });
  }

  runInboxSmartTriage(
    assetIds?: string[],
    maxCount = 24,
  ): Promise<InboxTriageRecommendation[]> {
    return invoke('run_inbox_smart_triage', {
      assetIds: assetIds && assetIds.length > 0 ? assetIds : null,
      maxCount,
    });
  }

  getExternalAgentState(): Promise<ExternalAgentStateDto> {
    return invoke('get_external_agent_state');
  }

  saveExternalAgentConfig(config: ExternalAgentConfig): Promise<ExternalAgentStateDto> {
    return invoke('save_external_agent_config', { config });
  }

  mintExternalAgentToken(
    name: string,
    accessLevel: ExternalAgentAccessLevel,
  ): Promise<MintExternalAgentTokenDto> {
    return invoke('mint_external_agent_token', { name, accessLevel });
  }

  toggleExternalAgentToken(tokenId: string, enabled: boolean): Promise<ExternalAgentStateDto> {
    return invoke('toggle_external_agent_token', { tokenId, enabled });
  }

  revokeExternalAgentToken(tokenId: string): Promise<ExternalAgentStateDto> {
    return invoke('revoke_external_agent_token', { tokenId });
  }

  runExternalAgentSelfCheck(): Promise<ExternalAgentSelfCheckDto> {
    return invoke('run_external_agent_self_check');
  }

  rebuildLocalVisualIndex(): Promise<RebuildIndexResultDto> {
    return invoke('rebuild_local_visual_index');
  }

  saveWebdavPassword(password: string): Promise<void> {
    return invoke('save_webdav_password', { password });
  }

  runStorageMigration(
    targetConfig: DriveSyncConfig,
    webdavPassword?: string | null,
  ): Promise<StorageMigrationReport> {
    return invoke('run_storage_migration', {
      targetConfig,
      webdavPassword: webdavPassword ?? null,
    });
  }

  getSystemDiagnostics(): Promise<SystemDiagnosticsDto> {
    return invoke('get_system_diagnostics');
  }

  installGDirectCli(): Promise<GDirectInstallResult> {
    return invoke('install_gdirect_cli');
  }

  exportFigmaPluginBundle(destinationDir: string): Promise<string> {
    return invoke('export_figma_plugin_bundle', { destinationDir });
  }

  getExtensionBridgeState(): Promise<ExtensionBridgeStateDto> {
    return invoke('get_extension_bridge_state');
  }

  setExtensionBridgeEnabled(enabled: boolean): Promise<ExtensionBridgeStateDto> {
    return invoke('set_extension_bridge_enabled', { enabled });
  }

  setExtensionAutoPair(allowLocalAutoPair: boolean): Promise<ExtensionBridgeStateDto> {
    return invoke('set_extension_auto_pair', { allowLocalAutoPair });
  }

  regenerateExtensionBridgeToken(): Promise<ExtensionBridgeStateDto> {
    return invoke('regenerate_extension_bridge_token');
  }

  revealBundledBrowserExtension(): Promise<string> {
    return invoke('reveal_bundled_browser_extension');
  }

  getUpdatePreferences(): Promise<UpdatePreferencesDto> {
    return invoke('get_update_preferences');
  }

  setAutoCheckUpdates(enabled: boolean): Promise<UpdatePreferencesDto> {
    return invoke('set_auto_check_updates', { enabled });
  }

  skipUpdateVersion(version: string): Promise<UpdatePreferencesDto> {
    return invoke('skip_update_version', { version });
  }

  clearSkippedUpdateVersion(): Promise<UpdatePreferencesDto> {
    return invoke('clear_skipped_update_version');
  }

  checkForUpdates(manual = true): Promise<UpdateCheckResponseDto> {
    return invoke('check_for_updates', { manual });
  }

  downloadAndVerifyUpdate(update: AppReleaseUpdate): Promise<VerifiedUpdateInstaller> {
    return invoke('download_and_verify_update', { update });
  }

  cancelUpdateDownload(): Promise<void> {
    return invoke('cancel_update_download');
  }

  installAndRelaunchUpdate(installerPath: string): Promise<void> {
    return invoke('install_and_relaunch_update', { installerPath });
  }

  openUpdateInstaller(installerPath: string): Promise<void> {
    return invoke('open_update_installer', { installerPath });
  }

  revealUpdateInstaller(installerPath: string): Promise<void> {
    return invoke('reveal_update_installer', { installerPath });
  }

  pinterestOpenLoginWindow(): Promise<void> {
    return invoke('pinterest_open_login_window');
  }

  pinterestCloseLoginWindow(): Promise<void> {
    return invoke('pinterest_close_login_window');
  }

  pinterestCheckSession(): Promise<PinterestAccount | null> {
    return invoke('pinterest_check_session');
  }

  pinterestSignOut(): Promise<void> {
    return invoke('pinterest_sign_out');
  }

  pinterestFetchFeed(
    source: PinterestFeedSource,
    bookmark?: string | null,
    pageSize?: number,
  ): Promise<PinterestFeedPage> {
    return invoke('pinterest_fetch_feed', {
      source,
      bookmark: bookmark ?? null,
      pageSize: pageSize ?? 32,
    });
  }

  pinterestFetchBoards(username: string): Promise<PinterestBoard[]> {
    return invoke('pinterest_fetch_boards', { username });
  }

  pinterestFetchPinDetail(pin: PinterestPin): Promise<PinterestPinDetailResult> {
    return invoke('pinterest_fetch_pin_detail', { pin });
  }

  pinterestFetchSimilarPins(
    pin: PinterestPin,
    bookmark?: string | null,
    pageSize?: number,
  ): Promise<PinterestFeedPage> {
    return invoke('pinterest_fetch_similar_pins', {
      pin,
      bookmark: bookmark ?? null,
      pageSize: pageSize ?? 28,
    });
  }

  pinterestExistingImportedPinIds(): Promise<string[]> {
    return invoke('pinterest_existing_imported_pin_ids');
  }

  pinterestImportPins(
    pins: PinterestPin[],
    targetFolderId: string | null,
    extraTags: string[],
    skipDuplicates = true,
  ): Promise<PinterestBatchImportReport> {
    return invoke('pinterest_import_pins', {
      pins,
      targetFolderId,
      extraTags,
      skipDuplicates,
    });
  }

  pinterestImportBoards(
    boards: PinterestBoard[],
    destination: PinterestBoardImportDestination,
    extraTags: string[],
    skipDuplicates = true,
  ): Promise<PinterestBoardsImportReport> {
    return invoke('pinterest_import_boards', {
      boards,
      destination,
      extraTags,
      skipDuplicates,
    });
  }

  pinterestCancelBoardImport(): Promise<void> {
    return invoke('pinterest_cancel_board_import');
  }

  async subscribeEvents(handlers: CharkleEventHandlers, signal?: AbortSignal): Promise<() => void> {
    let disposed = false;
    const unsubs: UnlistenFn[] = [];
    const cleanup = () => {
      if (disposed) return;
      disposed = true;
      for (const unsub of unsubs.splice(0)) {
        try {
          unsub();
        } catch {
          // Ignore already-unregistered Tauri listener errors during teardown.
        }
      }
    };

    const registrations: Array<() => Promise<UnlistenFn>> = [];
    const receivesMainActions = handlers.onMainOpenAsset || handlers.onDeepLinkNavigate || handlers.onMainCheckUpdates;
    type MainWindowAction =
      | { type: 'openAsset'; assetId: string; openQuickLook: boolean }
      | { type: 'navigate'; destination: DeepLinkPayload }
      | { type: 'checkUpdates' };
    const drainMainActions = () => {
      this.mainActionDrain = this.mainActionDrain.then(async () => {
        if (disposed || signal?.aborted) return;
        type PendingAction = { id: number; action: MainWindowAction };
        let pending = await invoke<PendingAction | null>('pending_main_actions');
        while (pending && !disposed && !signal?.aborted) {
          const { id, action } = pending;
          switch (action.type) {
            case 'openAsset':
              await handlers.onMainOpenAsset?.({
                assetId: action.assetId,
                openQuickLook: action.openQuickLook,
              });
              break;
            case 'navigate':
              handlers.onDeepLinkNavigate?.(action.destination);
              break;
            case 'checkUpdates':
              handlers.onMainCheckUpdates?.();
              break;
          }
          if (disposed || signal?.aborted) return;
          pending = await invoke<PendingAction | null>('pending_main_actions', { acknowledgedId: id });
        }
      }).catch((err: unknown) => {
        console.warn('Failed to receive main window actions', err);
      });
    };
    if (receivesMainActions) {
      registrations.push(() => listen('main:actions-available', drainMainActions));
    }
    if (handlers.onLeaveCheck) {
      registrations.push(() =>
        listen<{ kind: GuardedExitKind; nonce: number }>('app:request-leave-check', ({ payload }) => {
          if (disposed) return;
          void invoke('ack_leave_check', { nonce: payload.nonce });
          handlers.onLeaveCheck?.(payload.kind);
        }),
      );
    }
    if (handlers.onLibraryChanged) {
      registrations.push(() =>
        listen('library:changed', () => {
          if (!disposed) handlers.onLibraryChanged?.();
        }),
      );
    }
    if (handlers.onSyncStatus) {
      registrations.push(() =>
        listen<SyncStatus>('sync:status', (e) => {
          if (!disposed) handlers.onSyncStatus?.(e.payload);
        }),
      );
    }
    if (handlers.onSyncContentConflictsResolved) {
      registrations.push(() =>
        listen<{ count: number }>('sync:content-conflicts-resolved', (e) => {
          if (!disposed) handlers.onSyncContentConflictsResolved?.(e.payload);
        }),
      );
    }
    if (handlers.onAppPreferencesChanged) {
      registrations.push(() =>
        listen<AppPreferences>('app:preferences-changed', (e) => {
          if (!disposed) handlers.onAppPreferencesChanged?.(e.payload);
        }),
      );
    }
    if (handlers.onLocalImportMoveReport) {
      registrations.push(() =>
        listen<LocalImportMoveReport>('local-import:move-report', (e) => {
          if (!disposed) handlers.onLocalImportMoveReport?.(e.payload);
        }),
      );
    }
    if (handlers.onLinkedOriginalFocus) {
      registrations.push(() =>
        listen('linked-original:focus', () => {
          if (disposed) return;
          const selected = handlers.onLinkedOriginalFocus?.() ?? [];
          void invoke('refresh_linked_originals', { selected }).catch(() => {});
        }),
      );
    }
    if (handlers.onOriginalDownloadBatches) {
      registrations.push(() =>
        listen<OriginalDownloadBatchSnapshot[]>('original-download:state', (e) => {
          if (!disposed) handlers.onOriginalDownloadBatches?.(e.payload);
        }),
      );
    }
    if (handlers.onOriginalDownloadSummary) {
      registrations.push(() =>
        listen<OriginalDownloadSummaryEvent>('original-download:summary', (e) => {
          if (!disposed) handlers.onOriginalDownloadSummary?.(e.payload);
        }),
      );
    }
    if (handlers.onOriginalDownloadBackgroundStatus) {
      registrations.push(() =>
        listen<OriginalDownloadBackgroundStatusEvent>(
          'original-download:background-status',
          (e) => {
            if (!disposed) handlers.onOriginalDownloadBackgroundStatus?.(e.payload);
          },
        ),
      );
    }
    if (handlers.onSyncProgressiveMetadata) {
      registrations.push(() =>
        listen<{ hasBoards: boolean }>('sync:progressive-metadata', (e) => {
          if (!disposed) handlers.onSyncProgressiveMetadata?.(e.payload);
        }),
      );
    }
    if (handlers.onSyncProgressiveThumbnails) {
      registrations.push(() =>
        listen<string[]>('sync:progressive-thumbnails', (e) => {
          if (!disposed) handlers.onSyncProgressiveThumbnails?.(e.payload);
        }),
      );
    }
    if (handlers.onAssetEnriched) {
      registrations.push(() =>
        listen<string>('asset:enriched', (e) => {
          if (!disposed) handlers.onAssetEnriched?.(e.payload);
        }),
      );
    }
    if (handlers.onBoardUpdated) {
      registrations.push(() =>
        listen<string>('board:updated', (e) => {
          if (!disposed) handlers.onBoardUpdated?.(e.payload);
        }),
      );
    }
    if (handlers.onClipboardChanged) {
      registrations.push(() =>
        listen<ClipboardPreview>('clipboard:changed', (e) => {
          if (!disposed) handlers.onClipboardChanged?.(e.payload);
        }),
      );
    }
    if (handlers.onClipboardCollected) {
      registrations.push(() =>
        listen<ClipboardCollectedPayload>('clipboard:collected', (e) => {
          if (!disposed) handlers.onClipboardCollected?.(e.payload);
        }),
      );
    }
    if (handlers.onExtensionImported) {
      registrations.push(() =>
        listen<{
          count: number;
          targetFolderId?: string | null;
          targetBoardId?: string | null;
        }>('extension:imported', (e) => {
          if (!disposed) handlers.onExtensionImported?.(e.payload);
        }),
      );
    }
    if (handlers.onShelfState) {
      registrations.push(() =>
        listen<{
          expanded: boolean;
          pinned: boolean;
          defaultTargetMode?: ShelfTargetMode;
          minimalMode?: boolean;
          dockEdge?: ShelfDockEdge;
          presentationMode?: ShelfPresentationMode;
          trigger?: ShelfExpandTrigger;
        }>('shelf:state', (e) => {
          if (!disposed) handlers.onShelfState?.(e.payload);
        }),
      );
    }
    if (handlers.onShelfSettings) {
      registrations.push(() =>
        listen<ShelfSettings>('shelf:settings', (e) => {
          if (!disposed) handlers.onShelfSettings?.(e.payload);
        }),
      );
    }
    if (handlers.onShelfDragHover) {
      registrations.push(() =>
        listen<{ active: boolean; count: number }>('shelf:drag-hover', (e) => {
          if (!disposed) handlers.onShelfDragHover?.(e.payload);
        }),
      );
    }
    if (handlers.onShelfDropStatus) {
      registrations.push(() =>
        listen<{ phase: 'processing' | 'done' | 'error'; message: string }>(
          'shelf:drop-status',
          (e) => {
            if (!disposed) handlers.onShelfDropStatus?.(e.payload);
          },
        ),
      );
    }
    if (handlers.onMoodboardAgentStep) {
      registrations.push(() =>
        listen<MoodboardAgentStep>('moodboard:agent-step', (e) => {
          if (!disposed) handlers.onMoodboardAgentStep?.(e.payload);
        }),
      );
    }
    if (handlers.onSurfaceState) {
      registrations.push(() =>
        listen<WindowSurfaceState>('charkle://surface-changed', (e) => {
          if (!disposed) handlers.onSurfaceState?.(e.payload);
        }),
      );
    }
    if (handlers.onUpdateProgress) {
      registrations.push(() =>
        listen<UpdateDownloadProgress>('updater:progress', (e) => {
          if (!disposed) handlers.onUpdateProgress?.(e.payload);
        }),
      );
    }
    if (handlers.onUpdatePhase) {
      registrations.push(() =>
        listen<string>('updater:phase', (e) => {
          if (!disposed) handlers.onUpdatePhase?.(e.payload);
        }),
      );
    }
    if (handlers.onGDirectInstallProgress) {
      registrations.push(() =>
        listen<GDirectInstallProgress>('gdirect:install-progress', (e) => {
          if (!disposed) handlers.onGDirectInstallProgress?.(e.payload);
        }),
      );
    }
    if (handlers.onPinterestAuthChanged) {
      registrations.push(() =>
        listen<boolean>('pinterest:auth-changed', (e) => {
          if (!disposed) handlers.onPinterestAuthChanged?.(Boolean(e.payload));
        }),
      );
    }
    if (handlers.onPinterestTrayImportProgress) {
      registrations.push(() =>
        listen<PinterestTrayImportProgress>('pinterest:tray-import-progress', (e) => {
          if (!disposed) handlers.onPinterestTrayImportProgress?.(e.payload);
        }),
      );
    }
    if (handlers.onPinterestBoardImportProgress) {
      registrations.push(() =>
        listen<PinterestBoardImportProgress>('pinterest:board-import-progress', (e) => {
          if (!disposed) handlers.onPinterestBoardImportProgress?.(e.payload);
        }),
      );
    }
    if (handlers.onVideoAuthChanged) {
      registrations.push(() =>
        listen<VideoAuthChangedEvent>('video-auth:changed', (e) => {
          if (!disposed) handlers.onVideoAuthChanged?.(e.payload);
        }),
      );
    }
    if (handlers.onVideoToolsInstallProgress) {
      registrations.push(() =>
        listen<VideoToolInstallProgress>('video-tools:install-progress', (e) => {
          if (!disposed) handlers.onVideoToolsInstallProgress?.(e.payload);
        }),
      );
    }
    if (handlers.onVideoStreamMetadata) {
      registrations.push(() =>
        listen<VideoStreamMetadataEvent>('video:stream-metadata', (e) => {
          if (!disposed) handlers.onVideoStreamMetadata?.(e.payload);
        }),
      );
    }

    try {
      await Promise.all(
        registrations.map(async (register) => {
          const unsub = await register();
          if (disposed) {
            try {
              unsub();
            } catch {
              // Ignore teardown error if already cleaned up.
            }
          } else {
            unsubs.push(unsub);
          }
        }),
      );
    } catch (err) {
      cleanup();
      throw err;
    }

    if (receivesMainActions) drainMainActions();
    return cleanup;
  }
}

function makeUuid(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return crypto.randomUUID().toUpperCase();
  }
  return 'XXXXXXXX-XXXX-4XXX-8XXX-XXXXXXXXXXXX'.replace(/X/g, () =>
    Math.floor(Math.random() * 16)
      .toString(16)
      .toUpperCase(),
  );
}

export function makeSvgDataUrl(bg: string, accent: string, title: string, w = 480, h = 360): string {
  const svg = `<svg xmlns="http://www.w3.org/2000/svg" width="${w}" height="${h}"><rect width="100%" height="100%" fill="${bg}"/><circle cx="${Math.round(w * 0.65)}" cy="${Math.round(h * 0.38)}" r="${Math.round(Math.min(w, h) * 0.25)}" fill="${accent}" opacity="0.85"/><text x="24" y="${h - 28}" fill="#ffffff" font-family="sans-serif" font-size="16" opacity="0.72">${title.replace(/[<>&]/g, '')}</text></svg>`;
  return `data:image/svg+xml;charset=utf-8,${encodeURIComponent(svg)}`;
}

/**
 * Full in-memory mock transport for Vitest suites and standalone Vite browser previews.
 */
export class InMemoryMockTransport implements CharkleTransport {
  readonly kind = 'mock' as const;
  private assets: AssetRecord[] = [];
  private folders: FolderRecord[] = [];
  private smartFolders: SmartFolderRecord[] = [];
  private boards: MoodboardDocument[] = [];
  private textContent = new Map<string, string>();
  private thumbs = new Map<string, string>();
  private clipThumbs = new Map<string, string>();
  private mockClipSeq = 0;
  private maximized = false;
  private shelfVisible = false;
  private shelfPinned = false;
  private autostartEnabled = false;
  private hotkeyConfig: HotkeyConfig = {
    enabled: true,
    captureArea: 'Alt+Shift+A',
    toggleShelf: 'Alt+Shift+S',
    collectClipboard: 'Alt+Shift+V',
  };
  private clipboardPreview: ClipboardPreview | null = {
    kind: 'url',
    label: 'https://x.com/charkle_design/status/1900000001',
    url: 'https://x.com/charkle_design/status/1900000001',
    hex: null,
    fileCount: 0,
    isSocialOrGithubUrl: true,
  };
  public lastOutboundDragIds: string[] = [];
  public lastShelfHitRect: ClientRect | null = null;
  public lastCommittedCrop: { token: string; x: number; y: number; width: number; height: number } | null = null;
  public lastExportedPath: string | null = null;
  public lastExportedOptions: MoodboardExportOptions | null = null;
  public lastClipboardExportCount = 0;
  public mockBoardFragmentJson: string | null = null;
  private syncCfg: DriveSyncConfig = {
    mode: 'localOnly',
    rootFolderName: 'Charkle',
    sharedFolderURLOrID: '',
    mountPath: 'G:\\',
    useGDirectIPAcceleration: true,
    webDAVServerURL: '',
    webDAVUsername: '',
    webDAVRemotePath: '/Charkle',
    localLibraryPath: 'Pictures\\Charkle',
    autoSyncIntervalSeconds: 120,
    syncThumbnails: true,
    syncEmbeddings: true,
  };

  static testLibrary?: () => {
    assets: AssetRecord[];
    folders: FolderRecord[];
    smartFolders: SmartFolderRecord[];
    boards: MoodboardDocument[];
    thumbs: Map<string, string>;
    textContent: Map<string, string>;
  };

  constructor(seed = true) {
    if (seed && InMemoryMockTransport.testLibrary) {
      Object.assign(this, InMemoryMockTransport.testLibrary());
    }
  }

  thumbnailUrl(assetId: string): string {
    return this.thumbs.get(assetId) ?? makeSvgDataUrl('#24272C', '#5B8DEF', 'Charkle');
  }

  clipThumbnailUrl(assetId: string, clipId: string): string {
    const normalizedId = clipId.trim().toUpperCase();
    return (
      this.clipThumbs.get(`${assetId}:${normalizedId}`) ??
      this.clipThumbs.get(`${assetId}:${clipId}`) ??
      makeSvgDataUrl('#181B20', '#2A60E0', 'Clip Frame', 320, 180)
    );
  }

  originalUrl(assetId: string): string {
    return this.thumbnailUrl(assetId);
  }

  captureFrameUrl(_token: string): string {
    return makeSvgDataUrl('#141517', '#2A60E0', 'Desktop Snapshot', 1920, 1080);
  }

  async fetchAssets(criteria: FilterCriteria): Promise<AssetRecord[]> {
    let list = [...this.assets];
    if (criteria.onlyTrashed) {
      list = list.filter((a) => a.isTrashed);
    } else if (!criteria.includeTrashed) {
      list = list.filter((a) => !a.isTrashed);
    }
    if (criteria.onlyInbox) {
      list = list.filter((a) => !a.folderID);
    } else if (criteria.folderID) {
      const ids = new Set<string>([criteria.folderID]);
      if (criteria.includeSubfolders) {
        let added = true;
        while (added) {
          added = false;
          for (const f of this.folders) {
            if (f.parentID && ids.has(f.parentID) && !ids.has(f.id)) {
              ids.add(f.id);
              added = true;
            }
          }
        }
      }
      list = list.filter((a) => a.folderID && ids.has(a.folderID));
    }
    if (criteria.onlyUntagged) list = list.filter((a) => a.tags.length === 0);
    if (criteria.onlyPinnedOffline) list = list.filter((a) => a.pinnedOffline);
    if (criteria.kinds.length > 0) {
      const includesVideo = criteria.kinds.includes('video');
      list = list.filter((a) => {
        if (criteria.kinds.includes(a.mediaKind)) return true;
        if (!includesVideo || a.mediaKind !== 'webBookmark') return false;
        const post = a.richMetadata?.socialPost;
        if (
          post &&
          (post.hasVideo || post.platform === 'youtube' || post.platform === 'bilibili')
        ) {
          return true;
        }
        return Boolean(a.richMetadata?.webPage?.hasVideo);
      });
    }
    if (criteria.minRating > 0) list = list.filter((a) => a.rating >= criteria.minRating);
    if (criteria.tags.length > 0) {
      list = list.filter((a) =>
        criteria.tags.every((t) => a.tags.some((at) => at.toLowerCase() === t.toLowerCase())),
      );
    }
    if (criteria.searchQuery.trim()) {
      const q = criteria.searchQuery.trim().toLowerCase();
      list = list.filter((a) =>
        [
          a.title,
          a.fileName,
          a.notes,
          a.tags.join(' '),
          a.richMetadata?.githubRepo?.readmeMarkdown ?? '',
          ...(a.richMetadata?.videoClipAnnotations ?? []).map((c) => `${c.title ?? ''} ${c.note}`),
        ]
          .join(' ')
          .toLowerCase()
          .includes(q),
      );
    }
    if (criteria.sortBy === 'oldest') {
      list.sort((a, b) => wireDateToMs(a.createdAt) - wireDateToMs(b.createdAt));
    } else if (criteria.sortBy === 'nameAsc') {
      list.sort((a, b) => a.title.localeCompare(b.title));
    } else if (criteria.sortBy === 'ratingDesc') {
      list.sort((a, b) => b.rating - a.rating);
    } else if (criteria.sortBy === 'fileSizeDesc') {
      list.sort((a, b) => b.fileSizeBytes - a.fileSizeBytes);
    } else {
      list.sort((a, b) => wireDateToMs(b.createdAt) - wireDateToMs(a.createdAt));
    }
    return list;
  }

  async fetchAsset(id: string): Promise<AssetRecord | null> {
    return this.assets.find((a) => a.id === id) ?? null;
  }

  async ingestFiles(paths: string[], targetFolderId?: string | null, _boardId?: string | null, importMode?: LocalImportMode): Promise<AssetRecord[]> {
    const eligible = importMode === 'link' ? (await this.inspectLocalImportSources(paths)).linkable : [];
    const now = msToCocoaSeconds(Date.now());
    const created = paths.map((p) => {
      const name = p.split(/[\\/]/).pop() ?? 'Untitled.png';
      const id = makeUuid();
      const asset: AssetRecord = {
        id,
        contentHash: id,
        linkedOriginalPath: eligible.includes(p) ? p : null,
        folderID: targetFolderId ?? null,
        mediaKind: 'image',
        mimeType: 'image/png',
        title: name.replace(/\.[^.]+$/, ''),
        fileName: name,
        notes: '',
        tags: [],
        suggestedTags: [],
        rating: 0,
        pixelWidth: 800,
        pixelHeight: 600,
        fileSizeBytes: 12000,
        dominantColors: [{ hex: '#2A60E0', l: 44, a: 18, b: -58, proportion: 1 }],
        waveformPeaks: [],
        pinnedOffline: false,
        isLocalOriginalCached: true,
        isTrashed: false,
        createdAt: now,
        updatedAt: now,
        updatedHLC: 10,
      };
      this.thumbs.set(id, makeSvgDataUrl('#24272C', '#2A60E0', asset.title));
      return asset;
    });
    this.assets = [...created, ...this.assets];
    return created;
  }

  async ingestUrl(url: string, title?: string | null, notes?: string | null, targetFolderId?: string | null): Promise<AssetRecord[]> {
    const now = msToCocoaSeconds(Date.now());
    const id = makeUuid();
    const isXiaohongshu = /(?:^|\/\/)(?:[^/]*\.)?(?:xiaohongshu\.com|xhslink\.com)\b/i.test(url);
    if (isXiaohongshu) {
      const noteTitle = title?.trim() || '小红书视觉灵感笔记';
      const coverUrl = makeSvgDataUrl('#F8F5F1', '#FF2442', noteTitle, 900, 1200);
      const asset: AssetRecord = {
        id,
        contentHash: id,
        folderID: targetFolderId ?? null,
        mediaKind: 'webBookmark',
        mimeType: 'text/uri-list',
        title: noteTitle,
        fileName: 'xiaohongshu-note.url',
        notes: notes ?? '',
        tags: ['小红书'],
        suggestedTags: [],
        rating: 0,
        pixelWidth: 900,
        pixelHeight: 1440,
        fileSizeBytes: 512,
        dominantColors: [{ hex: '#FF2442', l: 54, a: 74, b: 40, proportion: 0.4 }],
        waveformPeaks: [],
        sourceURL: url,
        sourceDomain: 'www.xiaohongshu.com',
        richMetadata: {
          socialPost: {
            platform: 'xiaohongshu',
            authorName: '小红书创作者',
            authorHandle: '',
            articleTitle: noteTitle,
            bodyText: notes?.trim() || '已通过链接采集的小红书视觉笔记。',
            mediaURLs: [coverUrl],
            mediaThumbnailURLs: [coverUrl],
            attachments: [{ id: `${id}-img-0`, kind: 'photo', url: coverUrl, thumbnailURL: coverUrl }],
            hasVideo: false,
            likeCount: 1280,
            originalURL: url,
          },
        },
        pinnedOffline: false,
        isLocalOriginalCached: true,
        isTrashed: false,
        createdAt: now,
        updatedAt: now,
        updatedHLC: 11,
      };
      this.thumbs.set(id, makeSvgDataUrl('#FFFFFF', '#FF2442', noteTitle, 900, 1440));
      this.assets = [asset, ...this.assets];
      return [asset];
    }
    const isDouyin = /(?:^|\/\/)(?:[^/]*\.)?(?:douyin\.com|iesdouyin\.com)\b/i.test(url);
    if (isDouyin) {
      const isPhotoNote = /\/note\/\d+/i.test(url);
      const idMatch = url.match(/(?:\/(?:video|note)\/|modal_id=)(\d{15,22})/);
      const awemeId = idMatch?.[1] ?? '7412345678901234567';
      const postTitle = title?.trim() || (isPhotoNote ? '抖音图文灵感合集' : '抖音视觉短片作品');
      const coverUrl = makeSvgDataUrl('#F8F5F1', '#161823', postTitle, 900, 1200);
      const asset: AssetRecord = {
        id,
        contentHash: id,
        folderID: targetFolderId ?? null,
        mediaKind: 'webBookmark',
        mimeType: 'text/uri-list',
        title: postTitle,
        fileName: 'douyin-post.url',
        notes: notes ?? '',
        tags: ['抖音'],
        suggestedTags: [],
        rating: 0,
        pixelWidth: 900,
        pixelHeight: 1440,
        durationSeconds: isPhotoNote ? undefined : 42,
        fileSizeBytes: 512,
        dominantColors: [{ hex: '#161823', l: 10, a: 1, b: -5, proportion: 0.45 }],
        waveformPeaks: [],
        sourceURL: url,
        sourceDomain: 'www.douyin.com',
        richMetadata: {
          socialPost: {
            platform: 'douyin',
            authorName: '抖音创作者',
            authorHandle: 'dy_studio',
            articleTitle: postTitle,
            bodyText: notes?.trim() || '已通过链接采集的抖音作品。',
            mediaURLs: [coverUrl],
            mediaThumbnailURLs: [coverUrl],
            attachments: isPhotoNote
              ? [
                  { id: `${id}-img-0`, kind: 'photo', url: coverUrl, thumbnailURL: coverUrl },
                  { id: `${id}-img-1`, kind: 'photo', url: coverUrl, thumbnailURL: coverUrl },
                ]
              : [
                  {
                    id: `${id}-vid-0`,
                    kind: 'video',
                    url: `https://v26-web.douyinvod.com/mock/${awemeId}.mp4`,
                    thumbnailURL: coverUrl,
                  },
                ],
            hasVideo: !isPhotoNote,
            videoURL: isPhotoNote ? null : `https://v26-web.douyinvod.com/mock/${awemeId}.mp4`,
            videoDurationSeconds: isPhotoNote ? null : 42,
            videoID: awemeId,
            likeCount: 2560,
            originalURL: url,
          },
        },
        pinnedOffline: false,
        isLocalOriginalCached: true,
        isTrashed: false,
        createdAt: now,
        updatedAt: now,
        updatedHLC: 11,
      };
      this.thumbs.set(id, makeSvgDataUrl('#FFFFFF', '#161823', postTitle, 900, 1440));
      this.assets = [asset, ...this.assets];
      return [asset];
    }
    const asset: AssetRecord = {
      id,
      contentHash: id,
      folderID: targetFolderId ?? null,
      mediaKind: 'webBookmark',
      mimeType: 'text/uri-list',
      title: title || url,
      fileName: 'bookmark.url',
      notes: notes ?? '',
      tags: [],
      suggestedTags: [],
      rating: 0,
      pixelWidth: 1200,
      pixelHeight: 630,
      fileSizeBytes: 256,
      dominantColors: [],
      waveformPeaks: [],
      sourceURL: url,
      sourceDomain: url.replace(/^https?:\/\//, '').split('/')[0] ?? '',
      pinnedOffline: false,
      isLocalOriginalCached: true,
      isTrashed: false,
      createdAt: now,
      updatedAt: now,
      updatedHLC: 11,
    };
    this.thumbs.set(id, makeSvgDataUrl('#1E2025', '#5B8DEF', asset.title));
    this.assets = [asset, ...this.assets];
    return [asset];
  }

  async ingestText(title: string, text: string, _sourceUrl?: string | null, targetFolderId?: string | null): Promise<AssetRecord[]> {
    const now = msToCocoaSeconds(Date.now());
    const id = makeUuid();
    const asset: AssetRecord = {
      id,
      contentHash: id,
      folderID: targetFolderId ?? null,
      mediaKind: 'document',
      mimeType: 'text/markdown',
      title: title || '文本笔记',
      fileName: `${title || 'note'}.md`,
      notes: '',
      tags: [],
      suggestedTags: [],
      rating: 0,
      pixelWidth: 640,
      pixelHeight: 800,
      fileSizeBytes: text.length,
      dominantColors: [],
      waveformPeaks: [],
      richMetadata: { isMarkdown: true, textExcerpt: text.slice(0, 400) },
      pinnedOffline: false,
      isLocalOriginalCached: true,
      isTrashed: false,
      createdAt: now,
      updatedAt: now,
      updatedHLC: 12,
    };
    this.textContent.set(id, text);
    this.thumbs.set(id, makeSvgDataUrl('#1E2025', '#6B8E76', asset.title));
    this.assets = [asset, ...this.assets];
    return [asset];
  }

  async ingestSwatch(hex: string, title?: string | null, targetFolderId?: string | null): Promise<AssetRecord[]> {
    const now = msToCocoaSeconds(Date.now());
    const id = makeUuid();
    const clean = hex.startsWith('#') ? hex.toUpperCase() : `#${hex.toUpperCase()}`;
    const asset: AssetRecord = {
      id,
      contentHash: id,
      folderID: targetFolderId ?? null,
      mediaKind: 'image',
      mimeType: 'image/png',
      title: title || clean,
      fileName: `${clean}.png`,
      notes: '',
      tags: [],
      suggestedTags: [],
      rating: 0,
      pixelWidth: 600,
      pixelHeight: 600,
      fileSizeBytes: 2048,
      dominantColors: [{ hex: clean, l: 50, a: 0, b: 0, proportion: 1 }],
      waveformPeaks: [],
      pinnedOffline: false,
      isLocalOriginalCached: true,
      isTrashed: false,
      createdAt: now,
      updatedAt: now,
      updatedHLC: 13,
    };
    this.thumbs.set(id, makeSvgDataUrl(clean, '#ffffff', asset.title, 400, 400));
    this.assets = [asset, ...this.assets];
    return [asset];
  }

  async ingestImageBase64(_dataBase64: string, suggestedName: string, _sourceUrl?: string | null, targetFolderId?: string | null): Promise<AssetRecord[]> {
    return this.ingestFiles([suggestedName], targetFolderId);
  }

  async updateAssets(patch: AssetBatchPatch): Promise<AssetRecord[]> {
    const changed: AssetRecord[] = [];
    const directIds = new Set(patch.assetIDs);
    const touchedGroups = new Set<string>();
    for (const a of this.assets) {
      if (directIds.has(a.id) && a.richMetadata?.versionStack?.groupID) {
        touchedGroups.add(a.richMetadata.versionStack.groupID);
      }
    }
    const propagate =
      (patch.propagateToVersionStack ?? true) &&
      (patch.folderAssignment !== undefined && patch.folderAssignment !== 'unchanged' ||
        patch.isTrashed != null);

    this.assets = this.assets.map((a) => {
      const isDirect = directIds.has(a.id);
      const isSiblingPropagate =
        !isDirect &&
        propagate &&
        Boolean(a.richMetadata?.versionStack?.groupID) &&
        touchedGroups.has(a.richMetadata!.versionStack!.groupID);
      if (!isDirect && !isSiblingPropagate) return a;
      const next: AssetRecord = { ...a };
      if (isDirect) {
        if (patch.title) next.title = patch.title;
        if (patch.notes != null) next.notes = patch.notes;
        if (patch.rating != null) next.rating = patch.rating;
        if (patch.pinnedOffline != null) next.pinnedOffline = patch.pinnedOffline;
        const tags = new Set(next.tags);
        if (patch.acceptSuggestedTags) {
          for (const s of next.suggestedTags) tags.add(s);
          next.suggestedTags = [];
        }
        for (const t of patch.addTags ?? []) tags.add(t.trim());
        for (const t of patch.removeTags ?? []) tags.delete(t.trim());
        next.tags = [...tags].filter(Boolean).sort();
      }
      if (patch.isTrashed != null) next.isTrashed = patch.isTrashed;
      if (patch.folderAssignment === 'inbox') next.folderID = null;
      else if (patch.folderAssignment && typeof patch.folderAssignment === 'object') {
        next.folderID = patch.folderAssignment.folder;
      }
      changed.push(next);
      return next;
    });
    return changed;
  }

  async permanentlyDeleteAssets(ids: string[]): Promise<PermanentDeleteResult> {
    const requested = new Set(ids);
    const matched = this.assets.filter((a) => requested.has(a.id));
    const deletedIds = matched.filter((a) => a.isTrashed).map((a) => a.id);
    const skippedNonTrashedIds = matched.filter((a) => !a.isTrashed).map((a) => a.id);
    this.assets = this.assets.filter((a) => !a.isTrashed || !requested.has(a.id));
    return { deletedIds, deletedCount: deletedIds.length, skippedNonTrashedIds,
      skippedNonTrashedCount: skippedNonTrashedIds.length, notFoundCount: requested.size - matched.length };
  }

  async markAssetOpened(id: string): Promise<AssetRecord | null> {
    const asset = this.assets.find((a) => a.id === id);
    if (asset) asset.lastOpenedAt = msToCocoaSeconds(Date.now());
    return asset ?? null;
  }

  async similarAssets(assetId: string, limit = 12): Promise<ScoredAsset[]> {
    const anchor = this.assets.find((a) => a.id === assetId);
    if (!anchor) return [];
    const anchorTags = new Set(
      [...anchor.tags, ...anchor.suggestedTags].map((t) => t.trim().toLowerCase()).filter(Boolean),
    );
    const anchorPrimary = anchor.dominantColors[0];
    const scored: ScoredAsset[] = [];
    for (const cand of this.assets) {
      if (cand.id === assetId || cand.isTrashed) continue;
      const reasons: string[] = [];
      let score = 0;
      const candTags = new Set(
        [...cand.tags, ...cand.suggestedTags].map((t) => t.trim().toLowerCase()).filter(Boolean),
      );
      const shared = [...anchorTags].filter((t) => candTags.has(t));
      if (shared.length > 0) {
        const jaccard = shared.length / Math.max(1, new Set([...anchorTags, ...candTags]).size);
        if (jaccard >= 0.18) {
          score += jaccard * 0.55;
          reasons.push(`相同标签：${shared.slice(0, 2).join('、')}`);
        }
      }
      const candPrimary = cand.dominantColors[0];
      if (anchorPrimary && candPrimary) {
        const de = Math.hypot(
          anchorPrimary.l - candPrimary.l,
          anchorPrimary.a - candPrimary.a,
          anchorPrimary.b - candPrimary.b,
        );
        if (de < 22) {
          score += ((22 - de) / 22) * 0.45;
          reasons.push('配色相近');
        }
      }
      if (reasons.length > 0 && score >= 0.24) {
        scored.push({ asset: cand, score: Math.min(1, score), matchReasons: reasons });
      }
    }
    scored.sort((a, b) => b.score - a.score);
    return scored.slice(0, limit);
  }

  async suggestFolder(assetId: string): Promise<FolderSuggestion | null> {
    const asset = this.assets.find((a) => a.id === assetId);
    if (!asset || this.folders.length === 0) return null;
    const hay = `${asset.title} ${asset.notes} ${asset.tags.join(' ')} ${asset.suggestedTags.join(' ')}`.toLowerCase();
    const words = new Set(hay.match(/[a-z0-9]{2,}/g) ?? []);
    const assetTags = new Set(
      [...asset.tags, ...asset.suggestedTags].map((t) => t.trim().toLowerCase()).filter(Boolean),
    );
    let best: FolderSuggestion | null = null;
    for (const folder of this.folders) {
      if (folder.id === asset.folderID) continue;
      let score = 0;
      let reason = '';
      const fname = folder.name.trim().toLowerCase();
      const fWords = fname.match(/[a-z0-9]{2,}/g) ?? [];
      if (fname && !/^[\x00-\x7f]+$/.test(fname) && hay.includes(fname)) {
        score = 0.84;
        reason = `标题或标签与目录「${folder.name}」主题吻合`;
      } else if (fWords.length > 0 && fWords.every((w) => words.has(w))) {
        score = 0.82;
        reason = `标题或标签与目录「${folder.name}」主题吻合`;
      }
      const peers = this.assets.filter((a) => !a.isTrashed && a.folderID === folder.id && a.id !== asset.id);
      let sharedTag: string | null = null;
      for (const peer of peers) {
        for (const tag of peer.tags) {
          if (assetTags.has(tag.trim().toLowerCase())) {
            sharedTag = tag;
            break;
          }
        }
        if (sharedTag) break;
      }
      if (sharedTag && score < 0.72) {
        score = 0.72;
        reason = `与「${folder.name}」中标签「${sharedTag}」一致`;
      }
      if (score >= 0.34 && (!best || score > best.confidence)) {
        best = {
          folderID: folder.id,
          folderName: folder.name,
          confidence: score,
          reason,
        };
      }
    }
    return best;
  }

  async hydrateImageMetadata(id: string): Promise<AssetRecord | null> {
    return this.fetchAsset(id);
  }

  async hydrateVideoMetadata(id: string): Promise<AssetRecord | null> {
    return this.fetchAsset(id);
  }

  async refreshRichAsset(id: string): Promise<AssetRecord> {
    const found = this.assets.find((a) => a.id === id);
    if (!found) throw new Error('Asset not found');
    return found;
  }

  async fetchFolders(): Promise<FolderRecord[]> {
    return this.folders.map((f) => ({
      ...f,
      assetCount: this.assets.filter((a) => !a.isTrashed && a.folderID === f.id).length,
    }));
  }

  async createFolder(name: string, parentId?: string | null): Promise<FolderRecord> {
    const now = msToCocoaSeconds(Date.now());
    const f: FolderRecord = {
      id: makeUuid(),
      name,
      parentID: parentId ?? null,
      sortOrder: this.folders.length,
      assetCount: 0,
      createdAt: now,
      updatedAt: now,
    };
    this.folders = [...this.folders, f];
    return f;
  }

  async renameFolder(id: string, newName: string): Promise<FolderRecord> {
    const found = this.folders.find((f) => f.id === id);
    if (!found) throw new Error('Folder not found');
    found.name = newName;
    return { ...found };
  }

  async moveFolder(id: string, newParentId: string | null): Promise<FolderRecord[]> {
    this.folders = this.folders.map((f) => (f.id === id ? { ...f, parentID: newParentId } : f));
    return this.fetchFolders();
  }

  async updateFolderAppearance(id: string, colorHex: string | null, customSymbol: string | null): Promise<FolderRecord> {
    const found = this.folders.find((f) => f.id === id);
    if (!found) throw new Error('Folder not found');
    found.colorHex = colorHex;
    found.customSymbol = customSymbol;
    return { ...found };
  }

  async deleteFolder(id: string, trashContents = false): Promise<void> {
    const target = this.folders.find((f) => f.id === id);
    if (!target) return;
    if (!trashContents) {
      this.folders = this.folders
        .filter((f) => f.id !== id)
        .map((f) => (f.parentID === id ? { ...f, parentID: target.parentID ?? null } : f));
      this.assets = this.assets.map((a) =>
        a.folderID === id ? { ...a, folderID: null } : a,
      );
      return;
    }
    const subtree = new Set<string>([id]);
    let grew = true;
    while (grew) {
      grew = false;
      for (const f of this.folders) {
        if (f.parentID && subtree.has(f.parentID) && !subtree.has(f.id)) {
          subtree.add(f.id);
          grew = true;
        }
      }
    }
    this.folders = this.folders.filter((f) => !subtree.has(f.id));
    this.assets = this.assets.map((a) =>
      a.folderID && subtree.has(a.folderID) ? { ...a, folderID: null, isTrashed: true } : a,
    );
  }

  async fetchSmartFolders(): Promise<SmartFolderRecord[]> {
    return [...this.smartFolders];
  }

  async saveSmartFolder(folder: SmartFolderRecord): Promise<SmartFolderRecord[]> {
    const exists = this.smartFolders.some((s) => s.id === folder.id);
    this.smartFolders = exists
      ? this.smartFolders.map((s) => (s.id === folder.id ? folder : s))
      : [...this.smartFolders, folder];
    return [...this.smartFolders];
  }

  async deleteSmartFolder(id: string): Promise<SmartFolderRecord[]> {
    this.smartFolders = this.smartFolders.filter((s) => s.id !== id);
    return [...this.smartFolders];
  }

  async fetchTagCounts(): Promise<TagCount[]> {
    const counts = new Map<string, number>();
    for (const a of this.assets) {
      if (a.isTrashed) continue;
      for (const t of a.tags) counts.set(t, (counts.get(t) ?? 0) + 1);
    }
    return [...counts.entries()]
      .map(([name, count]) => ({ name, count }))
      .sort((a, b) => b.count - a.count || a.name.localeCompare(b.name));
  }

  async inboxCount(): Promise<number> {
    const distinctKeys = new Set<string>();
    for (const a of this.assets) {
      if (a.isTrashed || a.folderID) continue;
      distinctKeys.add(a.richMetadata?.versionStack?.groupID ?? a.id);
    }
    return distinctKeys.size;
  }

  async quickJump(query: string, limit = 24): Promise<QuickJumpMatch[]> {
    const q = query.trim().toLowerCase();
    const out: QuickJumpMatch[] = [];
    for (const f of this.folders) {
      if (!q || f.name.toLowerCase().includes(q)) {
        out.push({ id: `folder-${f.id}`, kind: 'folder', title: f.name, subtitle: '文件夹', targetUUID: f.id, score: 0.9 });
      }
    }
    for (const b of this.boards) {
      if (!q || b.title.toLowerCase().includes(q)) {
        out.push({ id: `moodboard-${b.id}`, kind: 'moodboard', title: b.title, subtitle: `情绪板 · ${b.nodes.length} 项`, targetUUID: b.id, score: 0.85 });
      }
    }
    for (const t of await this.fetchTagCounts()) {
      if (!q || t.name.toLowerCase().includes(q)) {
        out.push({ id: `tag-${t.name}`, kind: 'tag', title: t.name, subtitle: `标签 · ${t.count} 项`, tagName: t.name, score: 0.8 });
      }
    }
    for (const a of this.assets.filter((x) => !x.isTrashed)) {
      if (!q || a.title.toLowerCase().includes(q) || a.notes.toLowerCase().includes(q)) {
        out.push({ id: `asset-${a.id}`, kind: 'asset', title: a.title, subtitle: a.fileName, targetUUID: a.id, score: 0.75 });
      }
    }
    return out.slice(0, limit);
  }

  async fetchBoards(): Promise<MoodboardSummary[]> {
    return this.boards.map((b) => {
      const refIds = b.nodes
        .map((n) => ('assetRef' in n.kind ? n.kind.assetRef.assetID : null))
        .filter((x): x is string => Boolean(x));
      return {
        id: b.id,
        title: b.title,
        subtitle: b.subtitle,
        mode: b.mode,
        itemCount: b.nodes.length,
        previewAssetIDs: (refIds.length > 0 ? refIds : b.candidateAssetIDs).slice(0, 4),
        paletteHexes: b.extractedPalette.map((c) => c.hex),
        pinnedOffline: b.pinnedOffline,
        updatedAt: b.updatedAt,
      };
    });
  }

  async fetchBoard(id: string): Promise<MoodboardDocument | null> {
    return this.boards.find((b) => b.id === id) ?? null;
  }

  async saveBoard(doc: MoodboardDocument, base?: MoodboardDocument): Promise<MoodboardDocument> {
    const idx = this.boards.findIndex((b) => b.id === doc.id);
    if (base) {
      if (base.id !== doc.id || idx < 0) throw new Error('Invalid board edit baseline');
      const current = this.boards[idx];
      const equal = (a: unknown, b: unknown) => JSON.stringify(a) === JSON.stringify(b);
      const applyCollection = <T extends { id: string }>(before: T[], after: T[], latest: T[]) => {
        const beforeById = new Map(before.map((item) => [item.id, item]));
        const afterIds = new Set(after.map((item) => item.id));
        const merged = new Map(latest.map((item) => [item.id, item]));
        for (const item of before) {
          if (!afterIds.has(item.id)) merged.delete(item.id);
        }
        for (const item of after) {
          if (!equal(item, beforeById.get(item.id))) merged.set(item.id, item);
        }
        return [...merged.values()];
      };
      const { nodes, connectors, inkStrokes, ...fields } = doc;
      doc = {
        ...current,
        ...Object.fromEntries(
          Object.entries(fields).filter(([key, value]) => !equal(value, base[key as keyof typeof base])),
        ),
        nodes: applyCollection(base.nodes, nodes, current.nodes),
        connectors: applyCollection(base.connectors, connectors, current.connectors),
        inkStrokes: applyCollection(base.inkStrokes, inkStrokes, current.inkStrokes),
      };
    }
    if (idx >= 0) this.boards[idx] = doc;
    else this.boards.push(doc);
    return doc;
  }

  async deleteBoard(id: string): Promise<void> {
    this.boards = this.boards.filter((b) => b.id !== id);
  }

  async setBoardPinnedOffline(id: string, pinned: boolean): Promise<MoodboardDocument> {
    const b = this.boards.find((x) => x.id === id);
    if (!b) throw new Error('Board not found');
    b.pinnedOffline = pinned;
    return { ...b };
  }

  async getStartupState(): Promise<StartupMode> { return { mode: 'ready' }; }
  async retryOpenLibrary(): Promise<StartupMode> { return { mode: 'ready' }; }
  async openLibraryLocation(): Promise<void> {}
  async quitFromRecovery(): Promise<void> {}
  async setMoodboardDirty(): Promise<void> {}
  async completeGuardedExit(): Promise<void> {}

  async cacheStats(): Promise<CacheStats> {
    const downloadedVideos = this.assets.filter(
      (a) => !a.isTrashed && a.mediaKind === 'webBookmark' && hasLocalVideoOriginal(a),
    );
    const downloadedVideoBytes = downloadedVideos.reduce(
      (sum, a) => sum + Math.max(0, a.fileSizeBytes),
      0,
    );
    const reclaimableVideos = downloadedVideos.filter((a) => !a.pinnedOffline);
    const reclaimableVideoBytes = reclaimableVideos.reduce(
      (sum, a) => sum + Math.max(0, a.fileSizeBytes),
      0,
    );
    return {
      thumbnailBytes: 1_200_000,
      originalCacheBytes: 12_400_000 + downloadedVideoBytes,
      pinnedOfflineBytes:
        245_000 +
        downloadedVideos
          .filter((a) => a.pinnedOffline)
          .reduce((sum, a) => sum + Math.max(0, a.fileSizeBytes), 0),
      budgetBytes: 10 * 1024 * 1024 * 1024,
      cachedOriginalCount: this.assets.length,
      pinnedAssetCount: this.assets.filter((a) => a.pinnedOffline).length,
      downloadedVideoBytes,
      downloadedVideoCount: downloadedVideos.length,
      reclaimableVideoBytes,
      reclaimableVideoCount: reclaimableVideos.length,
    };
  }

  async setCacheBudgetBytes(bytes: number): Promise<number> {
    return bytes;
  }

  async evictCacheNow(): Promise<CacheStats> {
    await this.releaseAllDownloadedVideoCache(false);
    return this.cacheStats();
  }

  async listDownloadedVideoCache(): Promise<DownloadedVideoCacheItem[]> {
    return this.assets
      .filter((a) => !a.isTrashed && a.mediaKind === 'webBookmark' && hasLocalVideoOriginal(a))
      .map((a) => {
        const post = a.richMetadata?.socialPost;
        const platformLabel = post?.platform
          ? post.platform === 'bilibili'
            ? 'Bilibili'
            : post.platform === 'youtube'
              ? 'YouTube'
              : post.platform === 'douyin'
                ? '抖音'
                : post.platform.toUpperCase()
          : a.richMetadata?.webPage?.siteName || a.sourceDomain || '网页视频';
        return {
          assetId: a.id,
          title: a.title,
          platformLabel,
          fileName: a.fileName,
          fileSizeBytes: Math.max(0, a.fileSizeBytes),
          durationSeconds: a.durationSeconds ?? null,
          pinnedOffline: Boolean(a.pinnedOffline),
          clipCount: a.richMetadata?.videoClipAnnotations?.length ?? 0,
          sourceUrl: a.sourceURL ?? null,
        };
      })
      .sort((a, b) => b.fileSizeBytes - a.fileSizeBytes || a.title.localeCompare(b.title));
  }

  async releaseBookmarkLocalVideos(
    assetIds: string[],
    allowPinned = true,
  ): Promise<ReleaseLocalVideoReport> {
    const idSet = new Set(assetIds);
    const releasedAssetIds: string[] = [];
    let freedBytes = 0;
    let skippedPinnedCount = 0;
    let skippedUnsupportedCount = 0;
    const now = msToCocoaSeconds(Date.now());

    this.assets = this.assets.map((asset) => {
      if (!idSet.has(asset.id)) return asset;
      if (asset.mediaKind !== 'webBookmark' || !hasLocalVideoOriginal(asset)) {
        skippedUnsupportedCount += 1;
        return asset;
      }
      if (!allowPinned && asset.pinnedOffline) {
        skippedPinnedCount += 1;
        return asset;
      }
      const isSocial = Boolean(asset.richMetadata?.socialPost);
      const ext = isSocial ? 'md' : 'url';
      const mimeType = isSocial ? 'text/markdown' : 'text/uri-list';
      const cleanStem =
        (asset.title || 'Bookmark').replace(/[<>:"/\\|?*]+/g, '_').trim() || 'Bookmark';
      const stubBytes = 128;
      freedBytes += Math.max(0, (asset.fileSizeBytes || 0) - stubBytes);
      releasedAssetIds.push(asset.id);
      return {
        ...asset,
        fileName: `${cleanStem}.${ext}`,
        mimeType,
        fileSizeBytes: stubBytes,
        contentHash: `hash-stub-${asset.id}`,
        isLocalOriginalCached: true,
        pinnedOffline: false,
        driveFileID: null,
        updatedAt: now,
        updatedHLC: Date.now(),
      };
    });

    for (const id of idSet) {
      if (!this.assets.some((a) => a.id === id)) {
        skippedUnsupportedCount += 1;
      }
    }

    const cacheStats = await this.cacheStats();
    return {
      releasedAssetIds,
      freedBytes,
      skippedPinnedCount,
      skippedUnsupportedCount,
      cacheStats,
    };
  }

  async releaseAllDownloadedVideoCache(includePinned = false): Promise<ReleaseLocalVideoReport> {
    const items = await this.listDownloadedVideoCache();
    return this.releaseBookmarkLocalVideos(
      items.map((item) => item.assetId),
      includePinned,
    );
  }

  async readAssetTextContent(id: string): Promise<string | null> {
    return this.textContent.get(id) ?? null;
  }

  private mockStructuredDocs = new Map<string, StructuredDocumentPayload>();

  seedDocumentText(assetId: string, text: string): void {
    this.textContent.set(assetId, text);
    this.mockStructuredDocs.delete(assetId);
  }

  seedStructuredDocument(assetId: string, payload: StructuredDocumentPayload): void {
    this.mockStructuredDocs.set(assetId, payload);
    this.textContent.set(assetId, payload.plainText);
  }

  private normalizeMockStem(raw: string): { canonical: string; display: string; editor: string | null } {
    const noExt = raw.replace(/\.[A-Za-z0-9]{1,12}$/, '').trim();
    let work = noExt;
    let editor: string | null = null;
    for (let i = 0; i < 6; i += 1) {
      const prev = work;
      work = work.replace(/[\s_-]*(?:\(\d{1,3}\)|（\d{1,3}）)\s*$/, '').trim();
      const edMatch = work.match(
        /(?:[\s_\-—·]+[（(\[【]?|[（(\[【])([\u4e00-\u9fffA-Za-z]{2,8}?)(?:修改稿|修改版|修订版|核定版|改稿|修改|修订|核定|审定|改)[）)\]】]?\s*$/,
      );
      if (edMatch && edMatch[1] && !editor) {
        editor = edMatch[1];
        work = work.slice(0, edMatch.index).trim();
      }
      work = work
        .replace(/(?:[\s_.\-—·（(\[【]*(?:v|ver|version)\s*\d+(?:\.\d+)?[）)\]】]?|[\s_.\-—·（(\[【]*第\s*\d+\s*[版稿次][）)\]】]?)\s*$/i, '')
        .replace(/[\s_.\-—·]*(?:[（(\[【]?(?:初稿|草稿|修改稿|修订稿|核定稿|定稿|终稿|最终版|final|draft|revised)[）)\]】]?)\s*$/i, '')
        .replace(/[\s_.\-—·]+$/g, '')
        .trim();
      if (work === prev || !work) break;
    }
    const display = work || noExt;
    const canonical = display.toLowerCase().replace(/[^\u4e00-\u9fffa-z0-9]/gi, '');
    return { canonical, display, editor };
  }

  private detectMockFormatFamily(fileName: string): DocumentFormatFamily {
    const ext = fileName.split('.').pop()?.toLowerCase() ?? '';
    if (ext === 'docx' || ext === 'docm' || ext === 'odt') return 'docx';
    if (ext === 'xlsx' || ext === 'xlsm' || ext === 'csv' || ext === 'tsv') return 'xlsx';
    if (ext === 'pptx' || ext === 'ppt') return 'pptx';
    if (ext === 'pdf') return 'pdf';
    if (ext === 'md' || ext === 'markdown') return 'markdown';
    if (ext === 'txt' || ext === 'json' || ext === 'yaml' || ext === 'yml' || ext === 'log') {
      return 'plainText';
    }
    if (ext === 'doc' || ext === 'wps' || ext === 'xls' || ext === 'et') return 'legacyOffice';
    return 'other';
  }

  async detectVersionStackCandidate(input: {
    filePath?: string | null;
    fileName?: string | null;
    targetFolderId?: string | null;
    assetId?: string | null;
  }): Promise<VersionStackCandidate | null> {
    let sourceName = input.fileName ?? input.filePath?.split(/[\\/]/).pop() ?? '';
    let sourceKind: MediaKind = 'document';
    let excludingId: string | null = null;
    let excludedGroup: string | null = null;

    if (input.assetId) {
      const asset = this.assets.find((a) => a.id === input.assetId && !a.isTrashed);
      if (!asset) return null;
      sourceName = asset.fileName || asset.title;
      sourceKind = asset.mediaKind;
      excludingId = asset.id;
      excludedGroup = asset.richMetadata?.versionStack?.groupID ?? null;
    } else if (!sourceName) {
      return null;
    } else {
      const ext = sourceName.split('.').pop()?.toLowerCase() ?? '';
      if (['png', 'jpg', 'jpeg', 'webp', 'avif'].includes(ext)) sourceKind = 'image';
      else if (['psd', 'fig', 'ai', 'sketch'].includes(ext)) sourceKind = 'designFile';
      else sourceKind = 'document';
    }

    const incoming = this.normalizeMockStem(sourceName);
    if (incoming.canonical.length < 2) return null;

    const groups = new Map<string, AssetRecord[]>();
    for (const a of this.assets) {
      if (a.isTrashed || a.id === excludingId) continue;
      if (excludedGroup && a.richMetadata?.versionStack?.groupID === excludedGroup) continue;
      if (!areMediaKindsStackCompatible(sourceKind, a.mediaKind)) continue;
      const key = a.richMetadata?.versionStack?.groupID ?? a.id;
      const list = groups.get(key) ?? [];
      list.push(a);
      groups.set(key, list);
    }

    for (const [, members] of groups) {
      const primary = resolvePrimaryVersionAsset(members);
      if (!primary) continue;
      const matched = members.some((m) => {
        const s1 = this.normalizeMockStem(m.fileName).canonical;
        const s2 = this.normalizeMockStem(m.title).canonical;
        return s1 === incoming.canonical || s2 === incoming.canonical;
      });
      if (!matched) continue;
      const existingGroupID = members.find((m) => m.richMetadata?.versionStack?.groupID)?.richMetadata
        ?.versionStack?.groupID;
      const maxVer = Math.max(
        1,
        ...members.map((m) => m.richMetadata?.versionStack?.versionNumber ?? 1),
      );
      const nextVer = maxVer + 1;
      return {
        targetGroupID: existingGroupID ?? primary.id,
        targetAssetID: primary.id,
        targetTitle: this.normalizeMockStem(primary.title).display || primary.title,
        targetFolderID: members.find((m) => m.folderID)?.folderID ?? input.targetFolderId ?? null,
        nextVersionNumber: nextVer,
        suggestedEditorName: incoming.editor,
        suggestedVersionLabel: incoming.editor ? `v${nextVer} · ${incoming.editor}` : `v${nextVer}`,
        normalizedStem: incoming.canonical,
        similarityScore: 0.9,
        matchReason: 'exactStem',
        existingStackExists: Boolean(existingGroupID),
      };
    }
    return null;
  }

  async manageVersionStack(mutation: VersionStackMutation): Promise<AssetRecord[]> {
    const byId = new Map(this.assets.map((a) => [a.id, a]));
    const saveRecord = (next: AssetRecord) => {
      next.updatedAt = msToCocoaSeconds(Date.now());
      next.updatedHLC += 1;
      byId.set(next.id, next);
      this.assets = this.assets.map((item) => (item.id === next.id ? next : item));
    };

    if (mutation.action === 'join') {
      const targetKey = mutation.targetAssetOrGroupID;
      if (!targetKey) throw new Error('缺少目标历史版本或素材 ID');
      const joiningIds = Array.from(new Set(mutation.assetIDs)).filter((id) => id !== targetKey);
      let existing = this.assets.filter(
        (a) =>
          !joiningIds.includes(a.id) &&
          (a.richMetadata?.versionStack?.groupID === targetKey || a.id === targetKey),
      );
      const discoveredGid = existing.find((a) => a.richMetadata?.versionStack?.groupID)
        ?.richMetadata?.versionStack?.groupID;
      if (discoveredGid) {
        existing = this.assets.filter(
          (a) =>
            !joiningIds.includes(a.id) &&
            a.richMetadata?.versionStack?.groupID === discoveredGid,
        );
      }
      if (existing.length === 0) throw new Error(`未找到目标素材：${targetKey}`);
      const groupID = discoveredGid ?? crypto.randomUUID().toUpperCase();
      const orderedExisting = sortedVersionStack(existing);
      let maxVer = Math.max(
        1,
        ...orderedExisting.map((a) => a.richMetadata?.versionStack?.versionNumber ?? 1),
      );
      const joiningAssets = joiningIds
        .map((id) => byId.get(id))
        .filter((a): a is AssetRecord => Boolean(a));
      const unifiedFolder =
        mutation.adoptTargetFolder !== false
          ? (orderedExisting.find((a) => a.folderID)?.folderID ??
            joiningAssets.find((a) => a.folderID)?.folderID ??
            null)
          : undefined;

      const savedMembers: AssetRecord[] = [];
      for (const ex of orderedExisting) {
        const next: AssetRecord = {
          ...ex,
          folderID: unifiedFolder !== undefined && unifiedFolder !== null ? unifiedFolder : ex.folderID,
          richMetadata: { ...(ex.richMetadata ?? {}) },
        };
        if (next.richMetadata!.versionStack) {
          next.richMetadata!.versionStack = {
            ...next.richMetadata!.versionStack,
            isPinnedPrimary: mutation.pinAsPrimary
              ? false
              : next.richMetadata!.versionStack.isPinnedPrimary,
          };
        } else {
          next.richMetadata!.versionStack = {
            groupID,
            versionNumber: 1,
            parentAssetID: null,
            versionLabel: 'v1',
            editorName: this.normalizeMockStem(ex.fileName).editor,
            changeNote: null,
            isPinnedPrimary: false,
          };
        }
        saveRecord(next);
        savedMembers.push(next);
      }

      let parentID = savedMembers[savedMembers.length - 1]?.id ?? null;
      for (let i = 0; i < joiningAssets.length; i += 1) {
        const src = joiningAssets[i]!;
        maxVer += 1;
        let diffSummary: DocumentDiffSummary | null = null;
        if (src.mediaKind === 'document' && parentID) {
          const prevAsset = byId.get(parentID);
          if (prevAsset?.mediaKind === 'document') {
            const report = await this.compareDocumentVersions({
              baseAssetId: prevAsset.id,
              targetAssetId: src.id,
            });
            diffSummary = report.summary;
          }
        }
        const next: AssetRecord = {
          ...src,
          folderID:
            unifiedFolder !== undefined && unifiedFolder !== null ? unifiedFolder : src.folderID,
          richMetadata: {
            ...(src.richMetadata ?? {}),
            versionStack: {
              groupID,
              versionNumber: maxVer,
              parentAssetID: parentID,
              versionLabel: mutation.versionLabel?.trim() || null,
              editorName:
                mutation.editorName?.trim() || this.normalizeMockStem(src.fileName).editor || null,
              changeNote: mutation.changeNote?.trim() || null,
              isPinnedPrimary: Boolean(mutation.pinAsPrimary && i === joiningAssets.length - 1),
            },
            ...(diffSummary
              ? {
                  document: {
                    formatFamily:
                      src.richMetadata?.document?.formatFamily ??
                      this.detectMockFormatFamily(src.fileName),
                    wordCount: src.richMetadata?.document?.wordCount ?? 0,
                    pageCount: src.richMetadata?.document?.pageCount ?? 1,
                    sheetNames: src.richMetadata?.document?.sheetNames ?? [],
                    hasNativeRevisions: src.richMetadata?.document?.hasNativeRevisions ?? false,
                    hasTextLayer: src.richMetadata?.document?.hasTextLayer ?? true,
                    diffSummary,
                  },
                }
              : {}),
          },
        };
        saveRecord(next);
        savedMembers.push(next);
        parentID = next.id;
      }
      return sortedVersionStack(savedMembers);
    }

    if (mutation.action === 'create') {
      const uniqueIds = Array.from(new Set(mutation.assetIDs));
      const fetched = uniqueIds
        .map((id) => byId.get(id))
        .filter((a): a is AssetRecord => Boolean(a));
      if (fetched.length === 0) return [];
      const groupID = crypto.randomUUID().toUpperCase();
      const targetFolder =
        fetched.find((a) => a.id === mutation.primaryAssetID)?.folderID ??
        fetched.find((a) => a.folderID)?.folderID ??
        null;
      const saved: AssetRecord[] = [];
      for (let i = 0; i < fetched.length; i += 1) {
        const cur = fetched[i]!;
        const prev = i > 0 ? fetched[i - 1]! : null;
        let diffSummary: DocumentDiffSummary | null = null;
        if (prev && prev.mediaKind === 'document' && cur.mediaKind === 'document') {
          const rep = await this.compareDocumentVersions({
            baseAssetId: prev.id,
            targetAssetId: cur.id,
          });
          diffSummary = rep.summary;
        }
        const next: AssetRecord = {
          ...cur,
          folderID:
            mutation.adoptTargetFolder !== false && targetFolder !== null
              ? targetFolder
              : cur.folderID,
          richMetadata: {
            ...(cur.richMetadata ?? {}),
            versionStack: {
              groupID,
              versionNumber: i + 1,
              parentAssetID: prev?.id ?? null,
              versionLabel: null,
              editorName:
                (i === fetched.length - 1 ? mutation.editorName?.trim() : null) ||
                this.normalizeMockStem(cur.fileName).editor ||
                null,
              changeNote: i === fetched.length - 1 ? mutation.changeNote?.trim() || null : null,
              isPinnedPrimary: mutation.primaryAssetID === cur.id,
            },
            ...(diffSummary
              ? {
                  document: {
                    formatFamily:
                      cur.richMetadata?.document?.formatFamily ??
                      this.detectMockFormatFamily(cur.fileName),
                    wordCount: cur.richMetadata?.document?.wordCount ?? 0,
                    pageCount: cur.richMetadata?.document?.pageCount ?? 1,
                    sheetNames: cur.richMetadata?.document?.sheetNames ?? [],
                    hasNativeRevisions: cur.richMetadata?.document?.hasNativeRevisions ?? false,
                    hasTextLayer: cur.richMetadata?.document?.hasTextLayer ?? true,
                    diffSummary,
                  },
                }
              : {}),
          },
        };
        saveRecord(next);
        saved.push(next);
      }
      return sortedVersionStack(saved);
    }

    if (mutation.action === 'setPrimary') {
      const primaryId = mutation.primaryAssetID ?? mutation.assetIDs[0];
      if (!primaryId) return [];
      const target = byId.get(primaryId);
      if (!target) return [];
      const gid = target.richMetadata?.versionStack?.groupID ?? crypto.randomUUID().toUpperCase();
      const siblings = this.assets.filter(
        (a) => a.richMetadata?.versionStack?.groupID === gid || a.id === primaryId,
      );
      const updated: AssetRecord[] = [];
      for (const s of siblings) {
        const prevStack: AssetVersionStackMetadata = s.richMetadata?.versionStack ?? {
          groupID: gid,
          versionNumber: 1,
          isPinnedPrimary: false,
        };
        const next: AssetRecord = {
          ...s,
          richMetadata: {
            ...(s.richMetadata ?? {}),
            versionStack: {
              ...prevStack,
              isPinnedPrimary: s.id === primaryId,
            },
          },
        };
        saveRecord(next);
        updated.push(next);
      }
      return sortedVersionStack(updated);
    }

    if (mutation.action === 'unstack') {
      const removeSet = new Set(mutation.assetIDs);
      const affectedGroups = new Set<string>();
      const out: AssetRecord[] = [];
      for (const id of removeSet) {
        const cur = byId.get(id);
        if (!cur) continue;
        if (cur.richMetadata?.versionStack?.groupID) {
          affectedGroups.add(cur.richMetadata.versionStack.groupID);
        }
        const nextDoc = cur.richMetadata?.document
          ? { ...cur.richMetadata.document, diffSummary: null }
          : cur.richMetadata?.document;
        const next: AssetRecord = {
          ...cur,
          richMetadata: {
            ...(cur.richMetadata ?? {}),
            versionStack: null,
            ...(nextDoc !== undefined ? { document: nextDoc } : {}),
          },
        };
        saveRecord(next);
        out.push(next);
      }
      for (const gid of affectedGroups) {
        const remaining = this.assets.filter(
          (a) => !removeSet.has(a.id) && a.richMetadata?.versionStack?.groupID === gid,
        );
        if (remaining.length === 1) {
          const sole = remaining[0]!;
          const stack = sole.richMetadata?.versionStack;
          if (!stack?.isPinnedPrimary && !stack?.changeNote?.trim()) {
            const nextDoc = sole.richMetadata?.document
              ? { ...sole.richMetadata.document, diffSummary: null }
              : sole.richMetadata?.document;
            const next: AssetRecord = {
              ...sole,
              richMetadata: {
                ...(sole.richMetadata ?? {}),
                versionStack: null,
                ...(nextDoc !== undefined ? { document: nextDoc } : {}),
              },
            };
            saveRecord(next);
            out.push(next);
          }
        }
      }
      return out;
    }

    if (mutation.action === 'updateMeta') {
      const updatedIds = Array.from(new Set(mutation.assetIDs));
      const groups = new Set<string>();
      const direct: AssetRecord[] = [];
      for (const id of updatedIds) {
        const cur = byId.get(id);
        if (!cur) continue;
        const prevStack: AssetVersionStackMetadata = cur.richMetadata?.versionStack ?? {
          groupID: crypto.randomUUID().toUpperCase(),
          versionNumber: 1,
          isPinnedPrimary: false,
        };
        const nextStack: AssetVersionStackMetadata = {
          ...prevStack,
          ...(mutation.versionLabel !== undefined
            ? { versionLabel: mutation.versionLabel?.trim() || null }
            : {}),
          ...(mutation.editorName !== undefined
            ? { editorName: mutation.editorName?.trim() || null }
            : {}),
          ...(mutation.changeNote !== undefined
            ? { changeNote: mutation.changeNote?.trim() || null }
            : {}),
        };
        groups.add(nextStack.groupID);
        const next: AssetRecord = {
          ...cur,
          richMetadata: {
            ...(cur.richMetadata ?? {}),
            versionStack: nextStack,
          },
        };
        saveRecord(next);
        direct.push(next);
      }
      if (groups.size === 1) {
        const [gid] = [...groups];
        return sortedVersionStack(
          this.assets.filter((a) => a.richMetadata?.versionStack?.groupID === gid),
        );
      }
      return direct;
    }

    return [];
  }

  async readStructuredDocument(assetId: string): Promise<StructuredDocumentPayload> {
    const seeded = this.mockStructuredDocs.get(assetId);
    if (seeded) return seeded;
    const asset = this.assets.find((a) => a.id === assetId);
    const spiedText = await this.readAssetTextContent(assetId).catch(() => null);
    if (!asset && spiedText == null) throw new Error(`未找到素材：${assetId}`);
    const rawText =
      spiedText ??
      this.textContent.get(assetId) ??
      asset?.richMetadata?.textExcerpt ??
      asset?.ocrText ??
      '';
    const paras = rawText
      .replace(/\r\n/g, '\n')
      .split(/\n{2,}|\n/)
      .map((s) => s.trim())
      .filter(Boolean);
    const family =
      asset?.richMetadata?.document?.formatFamily ??
      this.detectMockFormatFamily(asset?.fileName ?? 'document.txt');
    const isEditableDocx = family === 'docx';
    return {
      assetID: asset?.id ?? assetId,
      formatFamily: family,
      title: asset?.title ?? '',
      authorOrEditor: asset?.richMetadata?.versionStack?.editorName ?? null,
      wordCount: rawText.replace(/\s+/g, '').length,
      pageCount: asset?.richMetadata?.document?.pageCount ?? Math.max(1, Math.ceil(paras.length / 8)),
      hasTextLayer: rawText.trim().length > 0,
      hasNativeRevisions: asset?.richMetadata?.document?.hasNativeRevisions ?? false,
      isRedHeaderStyle: false,
      blocks: paras.map((text, idx) => ({
        id: `b-${idx}`,
        index: idx,
        kind: text.startsWith('#') ? 'heading' : 'paragraph',
        headingLevel: text.startsWith('#') ? Math.min(6, text.match(/^#+/)?.[0].length ?? 1) : null,
        sectionTitle: null,
        text: text.replace(/^#+\s*/, ''),
        tableRows: [],
        pageNumber: 1,
        nativeRevisions: [],
        commentIDs: [],
        isProtectedComplex: !['markdown', 'plainText', 'docx'].includes(family),
        protectionReason: !['markdown', 'plainText', 'docx'].includes(family)
          ? '当前格式仅支持只读对比'
          : null,
        xmlParagraphIndex: isEditableDocx ? idx : null,
      })),
      sheets: [],
      comments: [],
      plainText: rawText,
    };
  }

  async compareDocumentVersions(input: {
    baseAssetId: string;
    targetAssetId: string;
    sheetName?: string | null;
    primaryKeyCol?: number | null;
    useOcrIfScanned?: boolean;
  }): Promise<DocumentComparisonReport> {
    const base = await this.readStructuredDocument(input.baseAssetId);
    const target = await this.readStructuredDocument(input.targetAssetId);
    const maxLen = Math.max(base.blocks.length, target.blocks.length);
    const hunks: DocumentDiffHunk[] = [];
    let added = 0;
    let removed = 0;
    let modified = 0;
    let highRiskNum = 0;
    let highRiskDate = 0;
    const buckets = new Array<number>(12).fill(0);

    const dateRe = /(?:20\d{2}[年\-/.]\d{1,2}[月\-/.]\d{1,2}日?|\d{1,2}月\d{1,2}日|\d{1,2}:\d{2}|Q[1-4])/g;
    const numRe = /(?:[¥￥$]\s*\d[\d,]*(?:\.\d+)?(?:万元|元)?|\d[\d,]*(?:\.\d+)?(?:%|‰|万元|元|人|项))/g;

    for (let i = 0; i < maxLen; i += 1) {
      const bb = base.blocks[i] ?? null;
      const tb = target.blocks[i] ?? null;
      const bText = bb?.text ?? null;
      const tText = tb?.text ?? null;
      let changeKind: DocumentDiffChangeKind = 'unchanged';
      if (bText == null && tText != null) {
        changeKind = 'added';
        added += 1;
      } else if (bText != null && tText == null) {
        changeKind = 'removed';
        removed += 1;
      } else if (bText !== tText) {
        changeKind = 'modified';
        modified += 1;
      }
      const riskFlags: DocumentDiffRiskFlag[] = [];
      const highRiskPairs: DocumentDiffHunk['highRiskPairs'] = [];
      const inlineTokens: DocumentInlineDiffToken[] = [];
      if (changeKind !== 'unchanged') {
        const bDates = (bText ?? '').match(dateRe) ?? [];
        const tDates = (tText ?? '').match(dateRe) ?? [];
        if (bDates.join('|') !== tDates.join('|')) {
          riskFlags.push('dateOrDeadline');
          highRiskDate += 1;
          highRiskPairs.push({
            id: `hunk-${i}-date`,
            flag: 'dateOrDeadline',
            oldValue: bDates[0] ?? null,
            newValue: tDates[0] ?? null,
          });
        }
        const bNums = (bText ?? '').replace(dateRe, '').match(numRe) ?? [];
        const tNums = (tText ?? '').replace(dateRe, '').match(numRe) ?? [];
        if (bNums.join('|') !== tNums.join('|')) {
          riskFlags.push('numberOrCurrency');
          highRiskNum += 1;
          highRiskPairs.push({
            id: `hunk-${i}-num`,
            flag: 'numberOrCurrency',
            oldValue: bNums[0] ?? null,
            newValue: tNums[0] ?? null,
          });
        }
        if (bText) {
          inlineTokens.push({
            id: `hunk-${i}-del`,
            kind: 'deleted',
            text: bText,
            isHighRiskNumber: riskFlags.includes('numberOrCurrency'),
            isHighRiskDate: riskFlags.includes('dateOrDeadline'),
          });
        }
        if (tText) {
          inlineTokens.push({
            id: `hunk-${i}-ins`,
            kind: 'inserted',
            text: tText,
            isHighRiskNumber: riskFlags.includes('numberOrCurrency'),
            isHighRiskDate: riskFlags.includes('dateOrDeadline'),
          });
        }
        const slot = Math.min(11, Math.floor((i * 12) / Math.max(1, maxLen)));
        buckets[slot] = Math.max(buckets[slot]!, riskFlags.length > 0 ? 2 : 1);
      }

      hunks.push({
        id: `hunk-${i}`,
        hunkIndex: i,
        changeKind,
        blockKind: tb?.kind ?? bb?.kind ?? 'paragraph',
        sectionTitle: tb?.sectionTitle ?? bb?.sectionTitle ?? null,
        baseBlockIndex: bb?.index ?? null,
        targetBlockIndex: tb?.index ?? null,
        baseText: bText,
        targetText: tText,
        baseTableRows: bb?.tableRows ?? [],
        targetTableRows: tb?.tableRows ?? [],
        inlineTokens,
        tableCellDiffs: [],
        highRiskPairs,
        riskFlags,
        isProtectedComplex: Boolean(bb?.isProtectedComplex || tb?.isProtectedComplex),
        protectionReason: tb?.protectionReason ?? bb?.protectionReason ?? null,
        baseXMLParagraphIndex: bb?.xmlParagraphIndex ?? null,
        targetXMLParagraphIndex: tb?.xmlParagraphIndex ?? null,
      });
    }

    const family = target.formatFamily;
    const canSynthesizeTwoWay =
      family === 'markdown' ||
      family === 'plainText' ||
      (family === 'docx' && hunks.some((h) => h.changeKind !== 'unchanged' && !h.isProtectedComplex));

    return {
      baseAssetID: base.assetID,
      targetAssetID: target.assetID,
      baseTitle: base.title,
      targetTitle: target.title,
      formatFamily: family,
      summary: {
        comparedToAssetID: base.assetID,
        addedBlocks: added,
        removedBlocks: removed,
        modifiedBlocks: modified,
        movedBlocks: 0,
        highRiskNumberChanges: highRiskNum,
        highRiskDateChanges: highRiskDate,
        minimapBuckets: buckets,
      },
      hunks,
      sheetDiffs: [],
      commentDiffs: [],
      usedOCR: Boolean(input.useOcrIfScanned),
      supportsVisualPageOverlay: family === 'pdf',
      canSynthesizeTwoWay,
      synthesisUnavailableReason: canSynthesizeTwoWay
        ? null
        : '当前格式仅支持只读精细对比，请使用系统默认应用修改原稿。',
    };
  }

  async synthesizeDocumentVersion(input: {
    baseAssetId: string;
    targetAssetId: string;
    preferTargetAsTemplate?: boolean;
    decisions: DocumentMergeDecision[];
    editorName?: string | null;
    changeNote?: string | null;
  }): Promise<SynthesizeDocumentResult> {
    const target = this.assets.find((a) => a.id === input.targetAssetId);
    const base = this.assets.find((a) => a.id === input.baseAssetId);
    if (!target || !base) throw new Error('未找到对比源文档');
    const report = await this.compareDocumentVersions({
      baseAssetId: base.id,
      targetAssetId: target.id,
    });
    const mergedText = previewMergedDocumentText(
      report,
      input.preferTargetAsTemplate ?? true,
      input.decisions,
    );
    const existingGroup =
      target.richMetadata?.versionStack?.groupID ?? base.richMetadata?.versionStack?.groupID;
    const siblings = existingGroup
      ? this.assets.filter((a) => a.richMetadata?.versionStack?.groupID === existingGroup)
      : [base, target];
    const nextV =
      Math.max(
        siblings.length,
        ...siblings.map((s) => s.richMetadata?.versionStack?.versionNumber ?? 1),
      ) + 1;
    const ext = target.fileName.split('.').pop() ?? 'md';
    const newId = crypto.randomUUID().toUpperCase();
    const now = msToCocoaSeconds(Date.now());
    const cleanTitle = this.normalizeMockStem(target.title).display || target.title;
    const created: AssetRecord = {
      ...target,
      id: newId,
      contentHash: `merged-${newId.slice(0, 8)}`,
      title: cleanTitle,
      fileName: `${cleanTitle}_v${nextV}.${ext}`,
      fileSizeBytes: mergedText.length,
      createdAt: now,
      updatedAt: now,
      updatedHLC: target.updatedHLC + 1,
      richMetadata: {
        ...(target.richMetadata ?? {}),
        textExcerpt: mergedText.slice(0, 1200),
        versionStack: null,
      },
    };
    this.textContent.set(newId, mergedText);
    this.assets = [created, ...this.assets];

    let joinTarget = existingGroup;
    if (!joinTarget) {
      const createdStack = await this.manageVersionStack({
        action: 'create',
        assetIDs: [base.id, target.id],
      });
      joinTarget = createdStack[0]?.richMetadata?.versionStack?.groupID ?? target.id;
    }
    const updatedStack = await this.manageVersionStack({
      action: 'join',
      assetIDs: [newId],
      targetAssetOrGroupID: joinTarget,
      editorName: input.editorName?.trim() || null,
      changeNote: input.changeNote?.trim() || null,
      pinAsPrimary: true,
      adoptTargetFolder: true,
    });
    const finalCreated = updatedStack.find((a) => a.id === newId) ?? created;
    return { createdAsset: finalCreated, updatedStackAssets: updatedStack };
  }

  private mockHasGoogleOAuthClient = false;
  private mockHasWebdavPassword = false;
  private mockGoogleAccountEmail: string | null = null;

  async revealInExplorer(): Promise<void> {}
  async openDirectoryInExplorer(): Promise<void> {}
  async openExternalUrl(): Promise<void> {}
  async pickFilesDialog(): Promise<string[]> {
    return [];
  }
  async pickJsonFileDialog(): Promise<string | null> {
    return 'mock-exports/client_secret.json';
  }

  public mockICloudAvailability: ICloudDriveAvailability = {
    isUbiquityContainerAvailable: false,
    ubiquityDocumentsPath: null,
    systemCloudDocsPath: '%USERPROFILE%\\iCloudDrive',
    defaultDisplayLocation: 'iCloud Drive / Charkle',
  };
  private mockBackendWebdavPasswords = new Map<string, string>();
  private mockBackendLastSynced = new Map<string, number>();

  async syncConfig(): Promise<DriveSyncConfig> {
    return {
      ...this.syncCfg,
      backends: this.syncCfg.backends ? this.syncCfg.backends.map((b) => ({ ...b })) : undefined,
    };
  }

  async saveSyncConfig(config: DriveSyncConfig): Promise<void> {
    this.syncCfg = synchronizePrimaryFields({ ...config });
  }

  async syncStatus(): Promise<SyncStatus> {
    const resolved = resolveBackends(this.syncCfg);
    const backendStatuses: SyncBackendStatus[] = resolved.map((profile) => {
      const lastSyncedAt = this.mockBackendLastSynced.get(profile.id) ?? null;
      return {
        backendID: profile.id,
        name: profile.name?.trim() || profile.mode,
        mode: profile.mode,
        isEnabled: profile.isEnabled,
        isPrimary: profile.isPrimary,
        locationSummary: backendLocationSummary(profile),
        phase: 'idle',
        lastSyncedAt,
        lastError: null,
        currentDetail: null,
        progressFraction: null,
        account:
          profile.mode === 'iCloudDrive'
            ? {
                email: backendLocationSummary(profile),
                displayName: 'iCloud Drive',
                source: 'iCloud Drive',
              }
            : profile.mode === 'directAPIWithGDirect' && this.mockGoogleAccountEmail
              ? {
                  email: this.mockGoogleAccountEmail,
                  displayName: 'Charkle Designer',
                  source: 'Google Drive API',
                }
              : null,
      };
    });

    const primaryAccount =
      this.syncCfg.mode === 'iCloudDrive'
        ? {
            email: backendLocationSummary(resolved[0]),
            displayName: 'iCloud Drive',
            source: 'iCloud Drive',
          }
        : this.syncCfg.mode === 'directAPIWithGDirect' && this.mockGoogleAccountEmail
          ? {
              email: this.mockGoogleAccountEmail,
              displayName: 'Charkle Designer',
              source: 'Google Drive API',
            }
          : null;

    return {
      phase: 'idle',
      pendingOpCount: 0,
      activeMode: this.syncCfg.mode,
      account: primaryAccount,
      backendStatuses,
    };
  }

  async syncNow(): Promise<SyncReport> {
    const now = msToCocoaSeconds(Date.now());
    for (const b of resolveBackends(this.syncCfg)) {
      if (b.isEnabled) {
        this.mockBackendLastSynced.set(b.id, now);
      }
    }
    return {
      uploadedOps: 0,
      downloadedOps: 0,
      discoveredRemoteAssets: 0,
      discoveredAssetIDs: [],
      updatedBoards: 0,
      reconciledRenames: 0,
      durationSeconds: 0.01,
    };
  }

  async syncQuietlyIfReady(respectAutoSyncEnabled = true): Promise<SyncReport | null> {
    if (respectAutoSyncEnabled && this.syncCfg.autoSyncIntervalSeconds <= 0) {
      return null;
    }
    if (enabledCloudBackends(this.syncCfg).length === 0) {
      return null;
    }
    return this.syncNow();
  }

  async getSyncAuthState(): Promise<SyncAuthStateDto> {
    return {
      hasGoogleOAuthClient: this.mockHasGoogleOAuthClient,
      hasWebdavPassword: this.mockHasWebdavPassword,
    };
  }

  async saveGoogleOAuthClient(clientId: string): Promise<boolean> {
    if (!clientId.trim()) throw new Error('请输入有效的 Google OAuth Client ID。');
    this.mockHasGoogleOAuthClient = true;
    return true;
  }

  async importGoogleOAuthSecretFile(filePath: string): Promise<boolean> {
    if (!filePath.trim()) throw new Error('请选择有效的 JSON 凭证文件。');
    this.mockHasGoogleOAuthClient = true;
    return true;
  }

  async signInGoogleDrive(): Promise<SyncStatus> {
    this.mockHasGoogleOAuthClient = true;
    this.mockGoogleAccountEmail = 'designer@example.com';
    return this.syncStatus();
  }

  async signOutGoogleDrive(): Promise<SyncStatus> {
    this.mockGoogleAccountEmail = null;
    return this.syncStatus();
  }

  async testWebdavConnection(
    config: DriveSyncConfig,
    password?: string | null,
  ): Promise<WebdavTestResultDto> {
    if (password && password.trim()) {
      this.mockHasWebdavPassword = true;
    }
    if (!config.webDAVServerURL.trim()) {
      return { ok: false, message: '请输入有效的 WebDAV 服务器地址。' };
    }
    return { ok: true, message: '连接成功，远程目录可正常访问。' };
  }

  async probeICloudDriveAvailability(): Promise<ICloudDriveAvailability> {
    return { ...this.mockICloudAvailability };
  }

  async saveBackendWebdavPassword(backendId: string, password: string): Promise<void> {
    const trimmed = password.trim();
    if (trimmed) {
      this.mockBackendWebdavPasswords.set(backendId, trimmed);
      this.mockHasWebdavPassword = true;
    } else {
      this.mockBackendWebdavPasswords.delete(backendId);
    }
  }

  async hasBackendWebdavPassword(backendId: string): Promise<boolean> {
    return this.mockBackendWebdavPasswords.has(backendId) || this.mockHasWebdavPassword;
  }

  async testBackendConnection(
    profile: SyncBackendProfile,
    webdavPassword?: string | null,
  ): Promise<BackendTestResultDto> {
    if (profile.mode === 'webDAV') {
      if (webdavPassword && webdavPassword.trim()) {
        this.mockBackendWebdavPasswords.set(profile.id, webdavPassword.trim());
      }
      if (!profile.webDAVServerURL.trim()) {
        return { ok: false, message: '请输入有效的 WebDAV 服务器地址。', account: null };
      }
      const account = {
        email: profile.webDAVUsername || profile.webDAVServerURL,
        displayName: profile.name || 'WebDAV',
        source: 'WebDAV',
      };
      return { ok: true, message: `连接成功：${account.displayName}（WebDAV）`, account };
    }
    if (profile.mode === 'iCloudDrive') {
      const hasPath =
        Boolean(profile.iCloudCustomFolderPath.trim()) ||
        Boolean(this.mockICloudAvailability.systemCloudDocsPath) ||
        this.mockICloudAvailability.isUbiquityContainerAvailable;
      if (!hasPath) {
        return {
          ok: false,
          message: '未检测到本机 iCloud Drive 目录，请先安装 Windows 版 iCloud 或手动选择目录。',
          account: null,
        };
      }
      const account = {
        email: backendLocationSummary(profile),
        displayName: 'iCloud Drive',
        source: 'iCloud Drive',
      };
      return { ok: true, message: `连接成功：${account.email}（iCloud Drive）`, account };
    }
    if (profile.mode === 'localOnly') {
      if (!profile.localLibraryPath.trim()) {
        return { ok: false, message: '请选择有效的本机目录路径。', account: null };
      }
      const account = {
        email: profile.localLibraryPath,
        displayName: profile.name || '本地文件夹',
        source: 'Local Folder',
      };
      return { ok: true, message: `连接成功：${profile.localLibraryPath}`, account };
    }
    const account = {
      email: this.mockGoogleAccountEmail ?? 'designer@example.com',
      displayName: 'Charkle Designer',
      source: 'Google Drive API',
    };
    return { ok: true, message: `连接成功：${account.email}（Google Drive）`, account };
  }

  async syncBackend(backendId: string): Promise<SyncReport> {
    this.mockBackendLastSynced.set(backendId, msToCocoaSeconds(Date.now()));
    return {
      uploadedOps: 1,
      downloadedOps: 0,
      discoveredRemoteAssets: 0,
      discoveredAssetIDs: [],
      updatedBoards: 0,
      reconciledRenames: 0,
      durationSeconds: 0.02,
    };
  }

  async removeSyncBackend(backendId: string): Promise<DriveSyncConfig> {
    const existing = resolveBackends(this.syncCfg);
    const removed = existing.find((b) => b.id === backendId);
    if (!removed) {
      throw new Error('未找到指定的同步后端。');
    }
    if (existing.length === 1 && removed.mode === 'localOnly') {
      throw new Error('当前已是纯本地素材库，没有可删除的同步后端。');
    }
    const remaining = existing.filter((b) => b.id !== backendId);
    let next: DriveSyncConfig;
    if (remaining.length === 0) {
      next = {
        ...this.syncCfg,
        mode: 'localOnly',
        backends: [],
        rootFolderName: 'Charkle',
        sharedFolderURLOrID: '',
        selectedGDirectAccount: null,
        iCloudFolderName: 'Charkle',
        iCloudCustomFolderPath: '',
        webDAVServerURL: '',
        webDAVUsername: '',
        webDAVRemotePath: '/Charkle',
      };
    } else {
      if (!remaining.some((b) => b.isPrimary)) {
        const promoteIdx = remaining.findIndex((b) => b.isEnabled);
        const targetIdx = promoteIdx >= 0 ? promoteIdx : 0;
        remaining[targetIdx] = { ...remaining[targetIdx], isPrimary: true };
      }
      next = synchronizePrimaryFields({ ...this.syncCfg, backends: remaining });
      if (next.backends && next.backends.length === 1 && next.backends[0].mode === 'localOnly') {
        next = { ...next, backends: [] };
      }
      const remainingResolved = resolveBackends(next);
      if (
        !remainingResolved.some(
          (b) => b.mode === 'directAPIWithGDirect' || b.mode === 'gdirectMount',
        )
      ) {
        next = { ...next, sharedFolderURLOrID: '', selectedGDirectAccount: null };
      }
      if (!remainingResolved.some((b) => b.mode === 'iCloudDrive')) {
        next = { ...next, iCloudCustomFolderPath: '' };
      }
      if (!remainingResolved.some((b) => b.mode === 'webDAV')) {
        next = { ...next, webDAVServerURL: '', webDAVUsername: '', webDAVRemotePath: '/Charkle' };
      }
    }
    this.syncCfg = next;
    this.mockBackendLastSynced.delete(backendId);
    if (removed.mode === 'webDAV') {
      this.mockBackendWebdavPasswords.delete(backendId);
      if (
        removed.id === LEGACY_PRIMARY_BACKEND_ID &&
        !resolveBackends(next).some((b) => b.mode === 'webDAV' && b.id === LEGACY_PRIMARY_BACKEND_ID)
      ) {
        this.mockHasWebdavPassword = false;
      }
    }
    return this.syncConfig();
  }

  public mockSystemAccentHex: string | null = '#0078D4';
  public mockDesktopBackdropHex: string | null = '#2E6E6B';
  private surfaceListeners = new Set<(state: WindowSurfaceState) => void>();

  async setWindowTheme(isDark: boolean): Promise<WindowSurfaceState> {
    return {
      buildNumber: 22631,
      backdrop: 'mica',
      isDark,
      transparencyEnabled: true,
      animationsEnabled: true,
      snapLayoutsSupported: true,
      systemAccentHex: this.mockSystemAccentHex,
      desktopBackdropHex: this.mockDesktopBackdropHex,
    };
  }

  public lastWindowFullscreenChrome: boolean | null = null;
  async setWindowFullscreenChrome(isFullscreen: boolean): Promise<void> {
    this.lastWindowFullscreenChrome = isFullscreen;
  }

  async setMaximizeButtonRect(): Promise<void> {}
  async windowMinimize(): Promise<void> {}
  async windowToggleMaximize(): Promise<boolean> {
    this.maximized = !this.maximized;
    return this.maximized;
  }
  async windowClose(): Promise<void> {}
  async windowIsMaximized(): Promise<boolean> {
    return this.maximized;
  }
  public lastWindowResizeDirection: WindowResizeDirection | null = null;
  async windowStartResize(direction: WindowResizeDirection): Promise<void> {
    this.lastWindowResizeDirection = direction;
  }

  public lastCopiedAssetIds: string[] = [];

  private resolvePrimaryForMock(assetId: string, exactVersion?: boolean): string {
    if (exactVersion) return assetId;
    const asset = this.assets.find((a) => a.id === assetId);
    const gid = asset?.richMetadata?.versionStack?.groupID;
    if (!gid) return assetId;
    const siblings = this.assets.filter(
      (a) => a.richMetadata?.versionStack?.groupID === gid && a.isTrashed === asset.isTrashed,
    );
    return resolvePrimaryVersionAsset(siblings)?.id ?? assetId;
  }

  async startOutboundDrag(
    assetIds: string[],
    opts?: { exactVersion?: boolean },
  ): Promise<DragOutOutcome> {
    const resolved = assetIds.map((id) => this.resolvePrimaryForMock(id, opts?.exactVersion));
    this.lastOutboundDragIds = [...resolved];
    return resolved.length > 0 ? 'copied' : 'cancelled';
  }

  async setShelfHitRect(rect: ClientRect | null): Promise<void> {
    this.lastShelfHitRect = rect;
  }

  async toggleShelf(): Promise<boolean> {
    this.shelfVisible = !this.shelfVisible;
    return this.shelfVisible;
  }

  async showShelf(pinned = false): Promise<void> {
    this.shelfVisible = true;
    if (pinned) this.shelfPinned = true;
  }

  async hideShelf(): Promise<void> {
    this.shelfVisible = false;
    this.shelfPinned = false;
  }

  async setShelfPinned(pinned: boolean): Promise<boolean> {
    this.shelfPinned = pinned;
    return this.shelfPinned;
  }

  async startRegionCapture(
    targetFolderId?: string | null,
    targetBoardId?: string | null,
  ): Promise<CaptureSessionInfo> {
    return {
      token: 'MOCK-CAPTURE-TOKEN',
      bounds: { left: 0, top: 0, width: 1920, height: 1080 },
      monitors: [
        {
          index: 0,
          left: 0,
          top: 0,
          width: 1920,
          height: 1080,
          dpiX: 96,
          dpiY: 96,
          scaleFactor: 1,
          isPrimary: true,
        },
      ],
      width: 1920,
      height: 1080,
      targetFolderId: targetFolderId ?? null,
      targetBoardId: targetBoardId ?? null,
    };
  }

  async getCaptureSession(token: string): Promise<CaptureSessionInfo | null> {
    return {
      token,
      bounds: { left: 0, top: 0, width: 1920, height: 1080 },
      monitors: [
        {
          index: 0,
          left: 0,
          top: 0,
          width: 1920,
          height: 1080,
          dpiX: 96,
          dpiY: 96,
          scaleFactor: 1,
          isPrimary: true,
        },
      ],
      width: 1920,
      height: 1080,
    };
  }

  async commitRegionCapture(
    token: string,
    x: number,
    y: number,
    width: number,
    height: number,
    targetFolderId?: string | null,
  ): Promise<AssetRecord[]> {
    this.lastCommittedCrop = { token, x, y, width, height };
    return this.ingestFiles([`screenshot-${width}x${height}.png`], targetFolderId);
  }

  async cancelRegionCapture(_token: string): Promise<void> {}

  async collectClipboardNow(targetFolderId?: string | null): Promise<number> {
    if (this.clipboardPreview?.url) {
      await this.ingestUrl(this.clipboardPreview.url, null, null, targetFolderId);
      return 1;
    }
    return 0;
  }

  async getClipboardPreview(): Promise<ClipboardPreview | null> {
    return this.clipboardPreview;
  }

  async getDesktopIntegrationStatus(): Promise<DesktopIntegrationStatus> {
    return {
      hotkeys: { ...this.hotkeyConfig },
      autostartEnabled: this.autostartEnabled,
      trayActive: true,
      deepLinkScheme: 'charkle',
      ocr: {
        availableLanguages: ['zh-Hans-CN', 'en-US'],
        selectedLanguage: 'zh-Hans-CN',
        hasChinese: true,
        hasEnglish: true,
        diagnosticMessage: null,
      },
      gdirectPath: null,
      shelfVisible: this.shelfVisible,
      shelfPinned: this.shelfPinned,
    };
  }

  async setAutostartEnabled(enabled: boolean): Promise<boolean> {
    this.autostartEnabled = enabled;
    return this.autostartEnabled;
  }

  async updateHotkeys(config: HotkeyConfig): Promise<HotkeyConfig> {
    this.hotkeyConfig = { ...config };
    return { ...this.hotkeyConfig };
  }

  async getOcrDiagnostics(): Promise<OcrDiagnostics> {
    return {
      availableLanguages: ['zh-Hans-CN', 'en-US'],
      selectedLanguage: 'zh-Hans-CN',
      hasChinese: true,
      hasEnglish: true,
      diagnosticMessage: null,
    };
  }

  async runAssetOcr(id: string): Promise<AssetRecord | null> {
    const asset = this.assets.find((a) => a.id === id);
    if (!asset) return null;
    asset.ocrText = '识别文字：Charkle 视觉灵感参考';
    return { ...asset };
  }

  async focusMainWindow(): Promise<void> {}

  async openMainWindow(): Promise<void> {
    this.mockShelfSettings = { ...this.mockShelfSettings, minimalMode: false };
  }

  async curateMoodboard(request: MoodboardCurationRequest): Promise<MoodboardProposal> {
    const now = msToCocoaSeconds(Date.now());
    const active = this.assets.filter((a) => !a.isTrashed);
    const primaryAssets = active.slice(0, Math.min(request.preferredCount || 4, Math.max(2, active.length - 1)));
    const candidateAssets = active.filter((a) => !primaryAssets.some((p) => p.id === a.id));
    const palette = primaryAssets.flatMap((a) => a.dominantColors).slice(0, 6);

    const nodes = primaryAssets.map((a, idx) => ({
      id: makeUuid(),
      kind: {
        assetRef: {
          assetID: a.id,
          crop: null,
          weight: idx === 0 ? 2 : 1,
          autoplayLoop: true,
        },
      },
      frame: { x: 40 + (idx % 3) * 320, y: 40 + Math.floor(idx / 3) * 260, width: 290, height: 220 },
      zIndex: idx,
      rotationDegrees: 0,
      flipHorizontal: false,
      flipVertical: false,
      isLocked: false,
      editorialOrder: idx,
      updatedAt: now,
    }));

    const draftDocument: MoodboardDocument = {
      id: request.existingBoard?.id ?? makeUuid(),
      title: request.prompt.trim() || '智能灵感情绪板',
      subtitle: request.prompt.trim() ? `主题策展 · ${request.prompt.trim()}` : '色彩与构图精选',
      mode: request.useFreeformLayout
        ? { freeform: {} }
        : {
            autoEditorial: {
              _0: {
                columns: 3,
                spacing: 16,
                style: request.layoutStyle,
                showPaletteStrip: true,
              },
            },
          },
      nodes,
      connectors: [],
      inkStrokes: [],
      extractedPalette: palette,
      candidateAssetIDs: candidateAssets.map((a) => a.id),
      pinnedOffline: false,
      viewportCenter: { x: 560, y: 360 },
      viewportZoom: 1,
      createdAt: now,
      updatedAt: now,
      updatedHLC: Date.now(),
    };

    const phases: MoodboardAgentStep[] = [
      { id: makeUuid(), phase: 'planning', title: '拆解主题与构图策略', detail: '解析关键词与构图目标', status: 'done', timestamp: now },
      { id: makeUuid(), phase: 'retrieving', title: '召回候选素材与色彩匹配', detail: `召回 ${primaryAssets.length} 项主选 + ${candidateAssets.length} 项候选`, status: 'done', timestamp: now },
      { id: makeUuid(), phase: 'inspectingVisuals', title: '视觉构图与色板分析', detail: '完成色彩和谐度与 MMR 多样性评估', status: 'done', timestamp: now },
      { id: makeUuid(), phase: 'composing', title: '编排情绪板版面与策展分区', detail: `生成 ${nodes.length} 个画布节点`, status: 'done', timestamp: now },
      { id: makeUuid(), phase: 'verifying', title: '校验视觉均衡与坐标完整性', detail: '全部节点坐标有效', status: 'done', timestamp: now },
      { id: makeUuid(), phase: 'repairing', title: '版面微调与间距收敛', detail: '版面节奏均衡', status: 'done', timestamp: now },
      { id: makeUuid(), phase: 'fallbackOffline', title: '本地离线策展完成', detail: '已生成可编辑情绪板', status: 'done', timestamp: now },
    ];

    return {
      draftDocument,
      primaryMatches: primaryAssets.map((asset, i) => ({ asset, score: 0.95 - i * 0.05, matchReasons: ['主题契合', '色彩和谐'] })),
      candidatePool: candidateAssets.map((asset, i) => ({ asset, score: 0.8 - i * 0.04, matchReasons: ['风格补充'] })),
      extractedPalette: palette,
      usedCloudAi: false,
      curatedSummary: `围绕「${request.prompt || '当前灵感'}」生成 ${primaryAssets.length} 项主选素材与 ${candidateAssets.length} 项候选替换池`,
      agentTrace: phases,
      sections: [],
      rejectedSummary: null,
      cachedVisualInsightsCount: primaryAssets.length,
    };
  }

  async solveEditorialLayout(
    document: MoodboardDocument,
    containerWidth: number,
  ): Promise<EditorialLayoutResult> {
    const frames: Record<string, { x: number; y: number; width: number; height: number }> = {};
    document.nodes.forEach((n, i) => {
      frames[n.id] = { x: 28 + (i % 3) * 320, y: 28 + Math.floor(i / 3) * 260, width: 300, height: 220 };
    });
    return {
      frames,
      orderedNodeIds: document.nodes.map((n) => n.id),
      contentSize: { width: containerWidth, height: 680 },
      columnWidth: 300,
      columnCount: 3,
    };
  }

  async exportBoardImageFile(
    _document: MoodboardDocument,
    options: MoodboardExportOptions,
    destinationPath: string,
  ): Promise<number> {
    this.lastExportedPath = destinationPath;
    this.lastExportedOptions = { ...options };
    return 128_000;
  }

  async exportBoardFile(
    _document: MoodboardDocument,
    options: MoodboardExportOptions,
    destinationPath: string,
  ): Promise<MoodboardExportReport> {
    this.lastExportedPath = destinationPath;
    this.lastExportedOptions = { ...options };
    const format = options.format ?? 'png';
    const requestedScale = Math.max(1, Math.min(3, options.scale || 2));
    const transparentBackground =
      options.background === 'transparent' && (format === 'png' || format === 'pdf');
    return {
      byteLength: format === 'pdf' ? 96_000 : 128_000,
      width: format === 'pdf' ? 1200 : Math.round(1200 * requestedScale),
      height: format === 'pdf' ? 900 : Math.round(900 * requestedScale),
      requestedScale,
      effectiveScale: format === 'pdf' ? 1 : requestedScale,
      wasDownscaled: false,
      format,
      transparentBackground,
    };
  }

  async copyBoardImageToClipboard(): Promise<number> {
    this.lastClipboardExportCount += 1;
    return 128_000;
  }

  async writeBoardFragmentClipboard(
    fragmentJson: string,
    assetIds: string[],
  ): Promise<BoardFragmentClipboardResult> {
    this.mockBoardFragmentJson = fragmentJson;
    const copiedFiles = assetIds.filter((id) => {
      const asset = this.assets.find((a) => a.id === id);
      return asset ? asset.isLocalOriginalCached : false;
    }).length;
    return {
      copiedFiles,
      totalAssets: assetIds.length,
      fragmentWritten: true,
    };
  }

  async readBoardFragmentClipboard(): Promise<string | null> {
    return this.mockBoardFragmentJson;
  }

  async exportBoardFigmaBridge(
    document: MoodboardDocument,
    _options: MoodboardExportOptions,
    destinationPath: string,
  ): Promise<FigmaBridgeExportReport> {
    this.lastExportedPath = destinationPath;
    return {
      objectCount: document.nodes.length,
      imageCount: document.nodes.filter((n) => 'assetRef' in n.kind).length,
      noteCount: document.nodes.filter((n) => 'note' in n.kind).length,
      groupCount: document.nodes.filter((n) => 'groupFrame' in n.kind).length,
      paletteCount: document.nodes.filter((n) => 'paletteStrip' in n.kind).length,
      connectorCount: document.connectors.length,
      strokeCount: document.inkStrokes.length,
      reviewCount: 0,
      bundlePath: destinationPath,
    };
  }

  async saveFileDialog(defaultPath: string): Promise<string | null> {
    return `mock-exports/${defaultPath}`;
  }

  async pickDirectoryDialog(): Promise<string | null> {
    return 'mock-exports/selected-folder';
  }

  private mockAiState: AIProviderStateDto = {
    config: {
      provider: 'disabled',
      customEndpointFormat: 'openAIChatCompletions',
      baseURL: 'https://generativelanguage.googleapis.com',
      chatModel: 'gemini-2.5-flash',
      embeddingModel: 'gemini-embedding-001',
      autoAnalyzeOnImport: false,
      sendThumbnailsToCloud: true,
    },
    hasApiKey: false,
    chatgptSession: { status: 'disconnected', sharingEnabled: false },
    usage: {
      dayKey: '2026-11-23',
      todayRequests: 3,
      todayInputTokens: 420,
      todayOutputTokens: 110,
      todayTotalTokens: 530,
      totalRequests: 12,
      totalInputTokens: 1800,
      totalOutputTokens: 480,
      totalTokens: 2280,
      lastProviderLabel: 'Google Gemini',
      lastModel: 'gemini-2.5-flash',
      lastCallTokens: 180,
      standard: {
        dayKey: '2026-11-23',
        todayRequests: 2,
        todayInputTokens: 240,
        todayOutputTokens: 80,
        todayTotalTokens: 320,
        totalRequests: 10,
        totalInputTokens: 1400,
        totalOutputTokens: 400,
        totalTokens: 1800,
        lastProviderLabel: 'Google Gemini',
        lastModel: 'gemini-2.5-flash',
        lastCallTokens: 180,
      },
      jev: {
        dayKey: '2026-11-23',
        todayRequests: 1,
        todayInputTokens: 180,
        todayOutputTokens: 30,
        todayTotalTokens: 210,
        totalRequests: 2,
        totalInputTokens: 400,
        totalOutputTokens: 80,
        totalTokens: 480,
        lastProviderLabel: 'TypeSafe (Jev)',
        lastModel: 'jev-latest',
        lastCallTokens: 210,
      },
    },
  };

  private mockTypesafeState: TypeSafeStateDto = {
    config: {
      enabled: false,
      baseURL: 'https://api.typesafe.ai',
      model: 'jev-latest',
      minConfidence: 0.6,
      lowConfidencePadding: 0.05,
      minPresenceProbability: 0.45,
      enableMoodboardFocusCrop: true,
      enableAutoCleanCrop: true,
      enableSubjectPalette: true,
      enablePinpointAnnotations: true,
      enableSemanticSearch: true,
      enableInboxSmartTriage: true,
      enableCuratorVisualRerank: true,
      enableClosedSetTagging: true,
      autoApplyHighConfidenceTags: false,
      highConfidenceTagThreshold: 0.82,
      suggestedTagThreshold: 0.52,
    },
    hasApiKey: false,
  };

  private mockAgentConfig: ExternalAgentConfig = {
    mcpEnabled: true,
    httpMCPEnabled: true,
    allowRemoteHTTPMCP: false,
    accessLevel: 'readOnly',
    tokens: [],
  };

  async getAiProviderState(): Promise<AIProviderStateDto> {
    return structuredClone(this.mockAiState);
  }

  async saveAiProviderConfig(
    config: AIProviderConfig,
    opts?: { apiKey?: string | null; clearApiKey?: boolean },
  ): Promise<AIProviderStateDto> {
    this.mockAiState.config = { ...config };
    if (opts?.clearApiKey) this.mockAiState.hasApiKey = false;
    else if (opts?.apiKey && opts.apiKey.trim()) this.mockAiState.hasApiKey = true;
    return structuredClone(this.mockAiState);
  }

  async testAiProviderConnection(): Promise<AIConnectionTestResult> {
    const p = this.mockAiState.config.provider;
    return {
      ok: true,
      providerLabel: p === 'disabled' ? '纯本机离线模式' : p,
      model: this.mockAiState.config.chatModel,
      message: p === 'disabled' ? '纯本机离线模式已就绪' : '模拟连接校验成功',
      latencyMs: 42,
    };
  }

  async resetAiUsage(category?: CloudAIUsageCategory | null): Promise<CloudAIUsageSummary> {
    const empty = {
      dayKey: '2026-11-23',
      todayRequests: 0,
      todayInputTokens: 0,
      todayOutputTokens: 0,
      todayTotalTokens: 0,
      totalRequests: 0,
      totalInputTokens: 0,
      totalOutputTokens: 0,
      totalTokens: 0,
      lastCallTokens: 0,
    };
    if (!category || category === 'standard') this.mockAiState.usage.standard = { ...empty };
    if (!category || category === 'jev') this.mockAiState.usage.jev = { ...empty };
    this.mockAiState.usage.todayRequests =
      this.mockAiState.usage.standard.todayRequests + this.mockAiState.usage.jev.todayRequests;
    this.mockAiState.usage.todayTotalTokens =
      this.mockAiState.usage.standard.todayTotalTokens + this.mockAiState.usage.jev.todayTotalTokens;
    this.mockAiState.usage.totalRequests =
      this.mockAiState.usage.standard.totalRequests + this.mockAiState.usage.jev.totalRequests;
    this.mockAiState.usage.totalTokens =
      this.mockAiState.usage.standard.totalTokens + this.mockAiState.usage.jev.totalTokens;
    return structuredClone(this.mockAiState.usage);
  }

  async signInWithChatgpt(_reconsent = false, switchAccount = false): Promise<AIProviderStateDto> {
    const email = switchAccount ? 'studio@example.com' : 'designer@example.com';
    this.mockAiState.chatgptSession = {
      status: 'connected',
      sharingEnabled: true,
      email,
      name: switchAccount ? 'Studio Account' : 'Charkle Designer',
      subject: switchAccount ? 'sub-studio' : 'sub-designer',
      lastUpdatedAt: msToCocoaSeconds(Date.now()),
    };
    this.mockAiState.config = {
      ...this.mockAiState.config,
      provider: 'chatGPTSubscription',
      baseURL: 'https://api.openai.com/v1',
      chatModel: this.mockAiState.config.chatModel || 'gpt-5.4-mini',
    };
    return structuredClone(this.mockAiState);
  }

  async disconnectChatgptAccount(): Promise<ChatGPTAccountSession> {
    this.mockAiState.chatgptSession = { status: 'disconnected', sharingEnabled: false };
    return { ...this.mockAiState.chatgptSession };
  }

  async getTypesafeState(): Promise<TypeSafeStateDto> {
    return structuredClone(this.mockTypesafeState);
  }

  async saveTypesafeConfig(
    config: TypeSafeExperimentalConfig,
    opts?: { apiKey?: string | null; clearApiKey?: boolean },
  ): Promise<TypeSafeStateDto> {
    this.mockTypesafeState.config = { ...config };
    if (opts?.clearApiKey) this.mockTypesafeState.hasApiKey = false;
    else if (opts?.apiKey && opts.apiKey.trim()) this.mockTypesafeState.hasApiKey = true;
    return structuredClone(this.mockTypesafeState);
  }

  async testTypesafeConnection(): Promise<TypeSafeTestResultDto> {
    return {
      ok: this.mockTypesafeState.hasApiKey,
      message: this.mockTypesafeState.hasApiKey
        ? '已连接 TypeSafe System One，可用模型 2 个。'
        : '尚未配置 TypeSafe API 密钥（离线显著性兜底仍可用）。',
      models: this.mockTypesafeState.hasApiKey
        ? [
            { name: 'jev-latest', description: 'System One 视觉定位', release_date: '2026-09' },
            { name: 'jev-fast', description: '低延迟视觉定位', release_date: '2026-08' },
          ]
        : [],
    };
  }

  async enrichAssets(assetIds: string[]): Promise<AssetRecord[]> {
    const ts = this.mockTypesafeState;
    const ai = this.mockAiState;
    const canJev = Boolean(ts.config.enabled && ts.config.enableClosedSetTagging && ts.hasApiKey);
    const canVlm =
      ai.config.provider !== 'disabled' &&
      (ai.config.provider === 'chatGPTSubscription'
        ? ai.chatgptSession.sharingEnabled
        : ai.hasApiKey);
    if (!canJev && !canVlm) return [];

    // Canonical pool from existing assets for zero-hallucination mock behavior
    const vocabCounts = new Map<string, number>();
    for (const a of this.assets) {
      if (a.isTrashed) continue;
      for (const t of a.tags) {
        const clean = t.trim();
        if (clean) vocabCounts.set(clean, (vocabCounts.get(clean) ?? 0) + 1);
      }
    }
    const topCanonical = [...vocabCounts.entries()]
      .sort((a, b) => b[1] - a[1] || a[0].localeCompare(b[0]))
      .map(([name]) => name);

    const updated: AssetRecord[] = [];
    for (const id of assetIds) {
      const idx = this.assets.findIndex((a) => a.id === id);
      if (idx < 0 || this.assets[idx].isTrashed) continue;
      const cur = { ...this.assets[idx] };
      const existingLower = new Set(cur.tags.map((t) => t.toLowerCase()));
      const candidates = topCanonical.filter((t) => !existingLower.has(t.toLowerCase())).slice(0, 2);

      if (canVlm && (!canJev || !cur.aiDescription?.trim())) {
        cur.aiDescription = cur.aiDescription?.trim() || `AI 画面摘要：${cur.title}`;
      }
      if (canJev && candidates.length > 0) {
        if (ts.config.autoApplyHighConfidenceTags) {
          cur.tags = [...new Set([...cur.tags, candidates[0]])].sort();
          cur.suggestedTags = candidates.slice(1);
        } else {
          cur.suggestedTags = candidates;
        }
      } else if (canVlm) {
        cur.suggestedTags = candidates.length > 0 ? candidates : ['视觉参考'];
      }
      this.assets[idx] = cur;
      updated.push(structuredClone(cur));
    }
    return updated;
  }

  async runInboxSmartTriage(
    assetIds?: string[],
    maxCount = 24,
  ): Promise<InboxTriageRecommendation[]> {
    const targets =
      assetIds && assetIds.length > 0
        ? this.assets
            .filter((a) => !a.isTrashed && assetIds.includes(a.id))
            .slice(0, maxCount)
        : this.assets.filter((a) => !a.isTrashed && !a.folderID).slice(0, maxCount);
    const recs: InboxTriageRecommendation[] = [];
    for (const a of targets) {
      const sug = await this.suggestFolder(a.id);
      if (sug) {
        recs.push({
          assetID: a.id,
          assetTitle: a.title,
          recommendedFolderID: sug.folderID,
          recommendedFolderName: sug.folderName,
          confidence: sug.confidence,
          fitProbability: sug.confidence,
          reason: sug.reason,
          source: 'appleVisionSaliency',
        });
      } else {
        recs.push({
          assetID: a.id,
          assetTitle: a.title,
          recommendedFolderID: null,
          recommendedFolderName: null,
          confidence: 0,
          fitProbability: 0,
          reason: '离线未匹配到明确目录，建议暂留收件箱',
          source: 'appleVisionSaliency',
        });
      }
    }
    recs.sort((a, b) => Number(Boolean(b.recommendedFolderID)) - Number(Boolean(a.recommendedFolderID)) || b.confidence - a.confidence);
    return recs;
  }

  async getExternalAgentState(): Promise<ExternalAgentStateDto> {
    const cliBinaryPath = 'C:\\Program Files\\Charkle\\charkle-cli.exe';
    const libraryDir = '%LOCALAPPDATA%\\Charkle';
    const httpMcpEndpointUrl = 'http://127.0.0.1:41937/api/v1/mcp';
    return {
      config: {
        ...this.mockAgentConfig,
        tokens: this.mockAgentConfig.tokens.map((t) => ({ ...t })),
      },
      cliBinaryPath,
      libraryDir,
      mcpConfigJson: JSON.stringify(
        {
          mcpServers: {
            charkle: {
              command: cliBinaryPath,
              args: ['--library-dir', libraryDir, 'mcp'],
            },
          },
        },
        null,
        2,
      ),
      httpMcpEndpointUrl,
      httpMcpRunning: this.mockAgentConfig.httpMCPEnabled,
      httpMcpConfigJson: JSON.stringify(
        {
          mcpServers: {
            'charkle-http': {
              type: 'http',
              url: httpMcpEndpointUrl,
              headers: {
                Authorization: 'Bearer <YOUR_SCOPED_MCP_TOKEN>',
              },
            },
          },
        },
        null,
        2,
      ),
      readToolCount: 4,
      writeToolCount: 6,
      resourceCount: 7,
    };
  }

  async saveExternalAgentConfig(config: ExternalAgentConfig): Promise<ExternalAgentStateDto> {
    this.mockAgentConfig = {
      ...config,
      tokens: (config.tokens ?? this.mockAgentConfig.tokens).map((t) => ({ ...t })),
    };
    return this.getExternalAgentState();
  }

  async mintExternalAgentToken(
    name: string,
    accessLevel: ExternalAgentAccessLevel,
  ): Promise<MintExternalAgentTokenDto> {
    const rawHex = crypto.randomUUID().replace(/-/g, '') + '0123456789abcdef';
    const plaintext = `ck_mcp_${rawHex.slice(0, 48)}`;
    const token: ExternalAgentToken = {
      id: crypto.randomUUID().toUpperCase(),
      name: name.trim() || '远程 Agent 密钥',
      tokenPrefix: plaintext.slice(0, 15),
      tokenHash: `mock_sha256_${rawHex.slice(0, 32)}`,
      accessLevel,
      isEnabled: true,
      createdAt: new Date().toISOString(),
    };
    this.mockAgentConfig = {
      ...this.mockAgentConfig,
      tokens: [...this.mockAgentConfig.tokens, token],
    };
    const state = await this.getExternalAgentState();
    return { state, token, plaintext };
  }

  async toggleExternalAgentToken(
    tokenId: string,
    enabled: boolean,
  ): Promise<ExternalAgentStateDto> {
    this.mockAgentConfig = {
      ...this.mockAgentConfig,
      tokens: this.mockAgentConfig.tokens.map((t) =>
        t.id === tokenId ? { ...t, isEnabled: enabled } : t,
      ),
    };
    return this.getExternalAgentState();
  }

  async revokeExternalAgentToken(tokenId: string): Promise<ExternalAgentStateDto> {
    this.mockAgentConfig = {
      ...this.mockAgentConfig,
      tokens: this.mockAgentConfig.tokens.filter((t) => t.id !== tokenId),
    };
    return this.getExternalAgentState();
  }

  async runExternalAgentSelfCheck(): Promise<ExternalAgentSelfCheckDto> {
    const activeAssets = this.assets.filter((a) => !a.isTrashed).length;
    return {
      ok: true,
      summary: `自检通过：素材库含 ${activeAssets} 项素材、${this.folders.length} 个目录、${this.boards.length} 个灵感板。`,
    };
  }

  async rebuildLocalVisualIndex(): Promise<RebuildIndexResultDto> {
    const eligible = this.assets.filter(
      (a) =>
        !a.isTrashed &&
        (a.mediaKind === 'image' || a.mediaKind === 'animatedImage' || a.mediaKind === 'designFile'),
    ).length;
    return { processed: eligible, total: eligible };
  }

  async saveWebdavPassword(password: string): Promise<void> {
    this.mockHasWebdavPassword = password.trim().length > 0;
  }

  async runStorageMigration(
    targetConfig: DriveSyncConfig,
    webdavPassword?: string | null,
  ): Promise<StorageMigrationReport> {
    const sourceMode = this.syncCfg.mode;
    this.syncCfg = { ...targetConfig };
    if (webdavPassword && webdavPassword.trim()) {
      this.mockHasWebdavPassword = true;
    }
    const targetLocation =
      targetConfig.mode === 'webDAV'
        ? targetConfig.webDAVServerURL.trim() || targetConfig.webDAVRemotePath || '/Charkle'
        : targetConfig.mode === 'iCloudDrive'
          ? targetConfig.iCloudCustomFolderPath?.trim() ||
            `iCloud Drive / ${targetConfig.iCloudFolderName?.trim() || 'Charkle'}`
          : targetConfig.mode === 'localOnly'
            ? targetConfig.localLibraryPath.trim() || '%LOCALAPPDATA%\\Charkle'
            : targetConfig.mode === 'gdirectMount'
              ? targetConfig.mountPath.trim() || 'G:\\'
              : targetConfig.rootFolderName.trim() || 'Charkle';
    return {
      sourceMode,
      targetMode: targetConfig.mode,
      targetLocation,
      downloadedOriginals: this.assets.length,
      migratedAssets: this.assets.length,
      migratedFolders: this.folders.length,
      migratedBoards: this.boards.length,
      durationSeconds: 0.84,
    };
  }

  async getSystemDiagnostics(): Promise<SystemDiagnosticsDto> {
    return {
      appVersion: '1.6.2',
      schemaVersion: 2,
      dataDir: '%LOCALAPPDATA%\\Charkle',
      databasePath: '%LOCALAPPDATA%\\Charkle\\Library.sqlite3',
      gdirect: {
        cliPath: this.mockGDirectCliPath,
        cliVersion: this.mockGDirectCliVersion,
        appVersion: null,
        hasVersionMismatch: false,
        rclonePath: null,
        accounts: [],
        defaultAccount: null,
        endpoints: [],
        mountPath: 'G:\\',
        isMountActive: false,
        bypassTunEnabled: true,
      },
      ocr: {
        availableLanguages: ['zh-Hans-CN', 'en-US'],
        selectedLanguage: 'zh-Hans-CN',
        hasChinese: true,
        hasEnglish: true,
        diagnosticMessage: null,
      },
    };
  }

  async exportFigmaPluginBundle(destinationDir: string): Promise<string> {
    return `${destinationDir}/Charkle-Figma-Plugin`;
  }

  private extensionBridge: ExtensionBridgeStateDto = {
    enabled: true,
    running: true,
    port: 41937,
    baseUrl: 'http://127.0.0.1:41937',
    allowLocalAutoPair: true,
    accessToken: 'charkle_mock_bridge_token_41937',
    lastError: null,
    bundledExtensionDir: 'C:\\Program Files\\Charkle\\Resources\\BrowserExtension',
    bundledExtensionManifestPath:
      'C:\\Program Files\\Charkle\\Resources\\BrowserExtension\\manifest.json',
  };

  private mockBridgeTokenCounter = 0;

  async getExtensionBridgeState(): Promise<ExtensionBridgeStateDto> {
    return { ...this.extensionBridge };
  }

  async setExtensionBridgeEnabled(enabled: boolean): Promise<ExtensionBridgeStateDto> {
    this.extensionBridge = {
      ...this.extensionBridge,
      enabled,
      running: enabled,
      lastError: null,
    };
    return { ...this.extensionBridge };
  }

  async setExtensionAutoPair(allowLocalAutoPair: boolean): Promise<ExtensionBridgeStateDto> {
    this.extensionBridge = {
      ...this.extensionBridge,
      allowLocalAutoPair,
    };
    return { ...this.extensionBridge };
  }

  async regenerateExtensionBridgeToken(): Promise<ExtensionBridgeStateDto> {
    this.mockBridgeTokenCounter += 1;
    const hex = `${Date.now().toString(16)}${this.mockBridgeTokenCounter.toString(16).padStart(4, '0')}${Math.floor(Math.random() * 0xffffffff).toString(16).padStart(8, '0')}`.slice(-24);
    this.extensionBridge = {
      ...this.extensionBridge,
      accessToken: `charkle_${hex}`,
    };
    return { ...this.extensionBridge };
  }

  async revealBundledBrowserExtension(): Promise<string> {
    return (
      this.extensionBridge.bundledExtensionManifestPath ??
      this.extensionBridge.bundledExtensionDir ??
      ''
    );
  }

  private mockShelfSettings: ShelfSettings = {
    enabled: true,
    hoverTriggerEnabled: true,
    defaultTargetMode: 'inbox',
    minimalMode: false,
    dockEdge: 'top',
    presentationMode: 'alwaysShowRecent',
  };

  async openAssetInMainWindow(): Promise<void> {}

  public mockOriginalDownloadBatches: OriginalDownloadBatchSnapshot[] = [];
  public mockCancelledDownloadBatchIds: string[] = [];
  public mockRetriedDownloadBatchIds: string[] = [];
  public mockDismissedDownloadBatchIds: string[] = [];
  public mockSelfOutboundDropIds: string[] | null = null;
  public mockCopyAssetsHandler:
    | ((
        assetIds: string[],
        opts?: { exactVersion?: boolean; source?: 'copy' | 'cut' },
      ) => ClipboardCopyResult | Promise<ClipboardCopyResult>)
    | null = null;
  private originalDownloadBatchListeners = new Set<
    (batches: OriginalDownloadBatchSnapshot[]) => void
  >();
  private originalDownloadSummaryListeners = new Set<
    (event: OriginalDownloadSummaryEvent) => void
  >();
  private originalDownloadBgListeners = new Set<
    (event: OriginalDownloadBackgroundStatusEvent) => void
  >();

  public emitOriginalDownloadBatches(batches: OriginalDownloadBatchSnapshot[]): void {
    this.mockOriginalDownloadBatches = batches.map((b) => ({
      ...b,
      items: b.items.map((i) => ({ ...i })),
    }));
    for (const listener of this.originalDownloadBatchListeners) {
      listener(this.mockOriginalDownloadBatches);
    }
  }

  public emitOriginalDownloadSummary(event: OriginalDownloadSummaryEvent): void {
    for (const listener of this.originalDownloadSummaryListeners) {
      listener(event);
    }
  }

  public emitOriginalDownloadBackgroundStatus(event: OriginalDownloadBackgroundStatusEvent): void {
    for (const listener of this.originalDownloadBgListeners) {
      listener(event);
    }
  }

  async copyAssetsToClipboard(
    assetIds: string[],
    opts?: { exactVersion?: boolean; source?: 'copy' | 'cut' },
  ): Promise<ClipboardCopyResult> {
    const resolved = Array.from(
      new Set(assetIds.map((id) => this.resolvePrimaryForMock(id, opts?.exactVersion))),
    );
    this.lastCopiedAssetIds = resolved;
    if (this.mockCopyAssetsHandler) {
      return await this.mockCopyAssetsHandler(resolved, opts);
    }
    return {
      copied: resolved.length,
      failed: 0,
      cancelled: false,
    };
  }

  async getOriginalDownloadBatches(): Promise<OriginalDownloadBatchSnapshot[]> {
    return this.mockOriginalDownloadBatches.map((b) => ({
      ...b,
      items: b.items.map((i) => ({ ...i })),
    }));
  }

  async cancelOriginalDownloadBatch(batchId: string): Promise<void> {
    this.mockCancelledDownloadBatchIds.push(batchId);
  }

  async retryOriginalDownloadBatch(batchId: string): Promise<void> {
    this.mockRetriedDownloadBatchIds.push(batchId);
  }

  async dismissOriginalDownloadBatch(batchId: string): Promise<void> {
    this.mockDismissedDownloadBatchIds.push(batchId);
    this.emitOriginalDownloadBatches(
      this.mockOriginalDownloadBatches.filter((b) => !(b.id === batchId && !b.isActive)),
    );
  }

  async takeSelfOutboundDrop(): Promise<string[] | null> {
    const next = this.mockSelfOutboundDropIds;
    this.mockSelfOutboundDropIds = null;
    return next ? [...next] : null;
  }

  async getShelfSettings(): Promise<ShelfSettings> {
    return { ...this.mockShelfSettings };
  }

  async saveShelfSettings(settings: ShelfSettings): Promise<ShelfSettings> {
    this.mockShelfSettings = {
      ...settings,
      dockEdge: settings.dockEdge ?? this.mockShelfSettings.dockEdge ?? 'top',
      presentationMode: normalizeShelfPresentationMode(
        settings.presentationMode ?? this.mockShelfSettings.presentationMode,
      ),
    };
    return { ...this.mockShelfSettings };
  }

  async setMinimalMode(enabled: boolean): Promise<ShelfSettings> {
    this.mockShelfSettings = { ...this.mockShelfSettings, minimalMode: enabled };
    return { ...this.mockShelfSettings };
  }

  async setShelfAllowActivate(): Promise<void> {}

  // Readable Originals, Default App Launch, Preferences & Local Import Mode mock state
  public mockAppPreferences: AppPreferences = {
    localImportMode: 'ask',
    renameFileWithTitle: 'ask',
    autostartSilent: true,
  };
  public mockClipboardFilePaths: string[] = [];
  public mockMainDropModifierOverride: LocalImportMode | null = null;
  public mockOpenedWithDefaultAppIds: string[][] = [];
  public mockOpenWithDefaultAppHandler:
    | ((assetIds: string[]) => OpenWithDefaultAppResult | Promise<OpenWithDefaultAppResult>)
    | null = null;
  public mockRenameOriginalFileError: string | null = null;
  public mockLinkableSourceFilter: ((paths: string[]) => string[]) | null = null;
  public mockMovableSourceFilter: ((paths: string[]) => string[]) | null = null;
  public mockTrashVerifiedHandler:
    | ((sources: string[], importedHashes: string[]) => LocalImportMoveReport)
    | null = null;
  public mockTrashedBatches: Array<{ sources: string[]; importedHashes: string[] }> = [];
  public mockCollectClipboardWithModeCalls: Array<{
    targetFolderId: string | null;
    targetBoardId: string | null;
    overrideMode: LocalImportMode | null;
  }> = [];
  private syncConflictListeners = new Set<(payload: { count: number }) => void>();
  private appPreferencesListeners = new Set<(prefs: AppPreferences) => void>();
  private localImportMoveListeners = new Set<(report: LocalImportMoveReport) => void>();
  private clipboardCollectedListeners = new Set<(payload: ClipboardCollectedPayload) => void>();

  public emitSyncContentConflictsResolved(count: number): void {
    for (const listener of this.syncConflictListeners) {
      listener({ count });
    }
  }

  public emitLocalImportMoveReport(report: LocalImportMoveReport): void {
    for (const listener of this.localImportMoveListeners) {
      listener(report);
    }
  }

  public emitClipboardCollected(payload: ClipboardCollectedPayload): void {
    for (const listener of this.clipboardCollectedListeners) {
      listener(payload);
    }
  }

  public seedAssetsForTest(items: AssetRecord[]): void {
    this.assets = items.map((a) => ({ ...a }));
  }

  async renameOriginalFile(id: string, toTitle: string): Promise<AssetRecord> {
    if (this.mockRenameOriginalFileError) {
      throw new Error(this.mockRenameOriginalFileError);
    }
    const idx = this.assets.findIndex((a) => a.id === id);
    if (idx < 0) {
      throw new Error('Asset not found');
    }
    const existing = this.assets[idx];
    const nextFileName = computeOriginalFileNameForTitle(existing.fileName, toTitle);
    const updated: AssetRecord = {
      ...existing,
      fileName: nextFileName,
      updatedAt: msToCocoaSeconds(Date.now()),
    };
    this.assets[idx] = updated;
    return { ...updated };
  }

  async openAssetsWithDefaultApp(assetIds: string[]): Promise<OpenWithDefaultAppResult> {
    this.mockOpenedWithDefaultAppIds.push([...assetIds]);
    if (this.mockOpenWithDefaultAppHandler) {
      return await this.mockOpenWithDefaultAppHandler(assetIds);
    }
    let opened = 0;
    let failed = 0;
    let error: string | null = null;
    for (const id of assetIds) {
      const found = this.assets.find((a) => a.id === id);
      if (found && found.mediaKind !== 'webBookmark') {
        opened += 1;
      } else {
        failed += 1;
        if (!error) error = '原文件不可用';
      }
    }
    return { opened, failed, error };
  }

  async getAppPreferences(): Promise<AppPreferences> {
    return { ...this.mockAppPreferences };
  }

  async setAppPreferences(preferences: AppPreferences): Promise<AppPreferences> {
    this.mockAppPreferences = { ...preferences };
    for (const listener of this.appPreferencesListeners) {
      listener({ ...this.mockAppPreferences });
    }
    return { ...this.mockAppPreferences };
  }

  async readClipboardFilePaths(): Promise<string[]> {
    return [...this.mockClipboardFilePaths];
  }

  async takeMainDropModifierOverride(): Promise<LocalImportMode | null> {
    const val = this.mockMainDropModifierOverride;
    this.mockMainDropModifierOverride = null;
    return val;
  }

  async linkedOriginalAvailable(id: string): Promise<boolean> {
    return Boolean((await this.fetchAsset(id))?.isLocalOriginalCached);
  }

  async inspectLocalImportSources(paths: string[]): Promise<{ movable: string[]; linkable: string[] }> {
    return {
      movable: this.mockMovableSourceFilter?.(paths) ?? [...paths],
      linkable: this.mockLinkableSourceFilter?.(paths) ?? paths.filter((p) => !/\.(pur|eaglepack|library)$/i.test(p)),
    };
  }

  async trashVerifiedImportSources(
    sources: string[],
    importedHashes: string[],
  ): Promise<LocalImportMoveReport> {
    this.mockTrashedBatches.push({
      sources: [...sources],
      importedHashes: [...importedHashes],
    });
    if (this.mockTrashVerifiedHandler) {
      return this.mockTrashVerifiedHandler(sources, importedHashes);
    }
    return { moved: sources.length, unverified: 0, failed: 0 };
  }

  async collectClipboardWithMode(
    targetFolderId?: string | null,
    targetBoardId?: string | null,
    overrideMode?: LocalImportMode | null,
  ): Promise<CollectClipboardResult> {
    this.mockCollectClipboardWithModeCalls.push({
      targetFolderId: targetFolderId ?? null,
      targetBoardId: targetBoardId ?? null,
      overrideMode: overrideMode ?? null,
    });
    if (this.mockClipboardFilePaths.length > 0) {
      const created = await this.ingestFiles(
        this.mockClipboardFilePaths,
        targetFolderId ?? null,
        targetBoardId,
        overrideMode ?? this.mockAppPreferences.localImportMode,
      );
      const shouldMove =
        overrideMode === 'move' ||
        (overrideMode == null && this.mockAppPreferences.localImportMode === 'move');
      const moveReport =
        shouldMove && created.length > 0
          ? await this.trashVerifiedImportSources(
              this.mockClipboardFilePaths,
              created.map((a) => a.contentHash),
            )
          : null;
      const linkedCount = created.filter((a) => a.linkedOriginalPath != null).length;
      const copiedCount = created.length - linkedCount;
      return {
        count: created.length,
        linkedCount,
        copiedCount,
        moveReport,
        linkSummary: formatLinkedImportSummary(created),
      };
    }
    const count = await this.collectClipboardNow(targetFolderId ?? null);
    return { count, linkedCount: 0, copiedCount: count, moveReport: null };
  }

  // Native GitHub Releases Updater mock state
  private mockUpdatePrefs: UpdatePreferencesDto = {
    currentVersion: '1.6.2',
    autoCheckUpdates: true,
    lastUpdateCheckAtMs: null,
    skippedVersion: null,
    releasesPageUrl: 'https://github.com/CharTyr/Charkle/releases',
  };
  public mockAvailableUpdate: AppReleaseUpdate | null = null;
  public mockCheckError: string | null = null;
  public mockInstallError: string | null = null;
  public mockInstalledPaths: string[] = [];
  public mockOpenedInstallerPaths: string[] = [];
  public mockRevealedInstallerPaths: string[] = [];
  private updateProgressListeners = new Set<(progress: UpdateDownloadProgress) => void>();
  private updatePhaseListeners = new Set<(phase: string) => void>();

  async getUpdatePreferences(): Promise<UpdatePreferencesDto> {
    return { ...this.mockUpdatePrefs };
  }

  async setAutoCheckUpdates(enabled: boolean): Promise<UpdatePreferencesDto> {
    this.mockUpdatePrefs = { ...this.mockUpdatePrefs, autoCheckUpdates: enabled };
    return { ...this.mockUpdatePrefs };
  }

  async skipUpdateVersion(version: string): Promise<UpdatePreferencesDto> {
    this.mockUpdatePrefs = {
      ...this.mockUpdatePrefs,
      skippedVersion: version.trim() || null,
    };
    return { ...this.mockUpdatePrefs };
  }

  async clearSkippedUpdateVersion(): Promise<UpdatePreferencesDto> {
    this.mockUpdatePrefs = { ...this.mockUpdatePrefs, skippedVersion: null };
    return { ...this.mockUpdatePrefs };
  }

  async checkForUpdates(manual = true): Promise<UpdateCheckResponseDto> {
    if (this.mockCheckError) {
      throw new Error(this.mockCheckError);
    }
    const now = Date.now();
    this.mockUpdatePrefs = { ...this.mockUpdatePrefs, lastUpdateCheckAtMs: now };
    if (this.mockAvailableUpdate) {
      const skipped = this.mockUpdatePrefs.skippedVersion;
      const isSkipped =
        Boolean(skipped) &&
        (skipped === this.mockAvailableUpdate.version ||
          skipped === this.mockAvailableUpdate.tagName);
      return {
        currentVersion: this.mockUpdatePrefs.currentVersion,
        outcome: { kind: 'updateAvailable', update: this.mockAvailableUpdate },
        checkedAtMs: now,
        shouldNotify: manual || !isSkipped,
        preferences: { ...this.mockUpdatePrefs },
      };
    }
    return {
      currentVersion: this.mockUpdatePrefs.currentVersion,
      outcome: { kind: 'upToDate', latestVersion: this.mockUpdatePrefs.currentVersion },
      checkedAtMs: now,
      shouldNotify: false,
      preferences: { ...this.mockUpdatePrefs },
    };
  }

  async downloadAndVerifyUpdate(update: AppReleaseUpdate): Promise<VerifiedUpdateInstaller> {
    const total = update.assetSizeBytes || 20_000_000;
    for (const listener of this.updateProgressListeners) {
      listener({
        tagName: update.tagName,
        downloadedBytes: Math.round(total * 0.5),
        totalBytes: total,
        fraction: 0.5,
      });
      listener({
        tagName: update.tagName,
        downloadedBytes: total,
        totalBytes: total,
        fraction: 1,
      });
    }
    for (const listener of this.updatePhaseListeners) {
      listener('verifying');
    }
    return {
      tagName: update.tagName,
      version: update.version,
      installerPath: `C:\\Temp\\charkle-updater\\${update.assetName}`,
      fileName: update.assetName,
      verifiedSha256:
        update.expectedSha256 ??
        '1dc089f37e073529daeb95cb4709896132ebe045b557bb03ac8326c3ee00620b',
      sizeBytes: total,
      checksumVerifiedAgainstRelease: Boolean(update.expectedSha256),
    };
  }

  async cancelUpdateDownload(): Promise<void> {}

  async installAndRelaunchUpdate(installerPath: string): Promise<void> {
    if (this.mockInstallError) {
      throw new Error(this.mockInstallError);
    }
    this.mockInstalledPaths.push(installerPath);
  }

  async openUpdateInstaller(installerPath: string): Promise<void> {
    this.mockOpenedInstallerPaths.push(installerPath);
  }

  async revealUpdateInstaller(installerPath: string): Promise<void> {
    this.mockRevealedInstallerPaths.push(installerPath);
  }

  private mockGDirectCliPath: string | null = null;
  private mockGDirectCliVersion: string | null = null;
  private gdirectProgressListeners = new Set<(progress: GDirectInstallProgress) => void>();

  async installGDirectCli(): Promise<GDirectInstallResult> {
    for (const listener of this.gdirectProgressListeners) {
      listener({
        phase: 'downloading',
        message: '正在下载 gdirect-0.13.2-x86_64-pc-windows-gnu.zip…',
        downloadedBytes: 6_800_000,
        totalBytes: 13_600_000,
        fraction: 0.5,
      });
      listener({
        phase: 'done',
        message: '已安装 gdirect v0.13.2',
        downloadedBytes: 13_600_000,
        totalBytes: 13_600_000,
        fraction: 1,
      });
    }
    this.mockGDirectCliPath = 'C:\\Users\\demo\\AppData\\Local\\Charkle\\bin\\gdirect.exe';
    this.mockGDirectCliVersion = '0.13.2';
    return {
      tagName: 'v0.13.2',
      version: '0.13.2',
      cliPath: this.mockGDirectCliPath,
      assetName: 'gdirect-0.13.2-x86_64-pc-windows-gnu.zip',
      verifiedSha256: '006b409608bf0681045fee71430006876f4332625bd8403014f4d21756838b73',
      sizeBytes: 13_624_719,
    };
  }

  async subscribeEvents(handlers?: CharkleEventHandlers): Promise<() => void> {
    const surfaceHandler = handlers?.onSurfaceState;
    if (surfaceHandler) {
      this.surfaceListeners.add(surfaceHandler);
    }
    const progressHandler = handlers?.onUpdateProgress;
    if (progressHandler) {
      this.updateProgressListeners.add(progressHandler);
    }
    const phaseHandler = handlers?.onUpdatePhase;
    if (phaseHandler) {
      this.updatePhaseListeners.add(phaseHandler);
    }
    const gdirectHandler = handlers?.onGDirectInstallProgress;
    if (gdirectHandler) {
      this.gdirectProgressListeners.add(gdirectHandler);
    }
    const videoAuthHandler = handlers?.onVideoAuthChanged;
    if (videoAuthHandler) {
      this.videoAuthListeners.add(videoAuthHandler);
    }
    const videoToolsHandler = handlers?.onVideoToolsInstallProgress;
    if (videoToolsHandler) {
      this.videoToolsProgressListeners.add(videoToolsHandler);
    }
    const syncConflictHandler = handlers?.onSyncContentConflictsResolved;
    if (syncConflictHandler) {
      this.syncConflictListeners.add(syncConflictHandler);
    }
    const appPrefsHandler = handlers?.onAppPreferencesChanged;
    if (appPrefsHandler) {
      this.appPreferencesListeners.add(appPrefsHandler);
    }
    const localMoveHandler = handlers?.onLocalImportMoveReport;
    if (localMoveHandler) {
      this.localImportMoveListeners.add(localMoveHandler);
    }
    const clipboardCollectedHandler = handlers?.onClipboardCollected;
    if (clipboardCollectedHandler) {
      this.clipboardCollectedListeners.add(clipboardCollectedHandler);
    }
    const dlBatchesHandler = handlers?.onOriginalDownloadBatches;
    if (dlBatchesHandler) {
      this.originalDownloadBatchListeners.add(dlBatchesHandler);
    }
    const dlSummaryHandler = handlers?.onOriginalDownloadSummary;
    if (dlSummaryHandler) {
      this.originalDownloadSummaryListeners.add(dlSummaryHandler);
    }
    const dlBgHandler = handlers?.onOriginalDownloadBackgroundStatus;
    if (dlBgHandler) {
      this.originalDownloadBgListeners.add(dlBgHandler);
    }
    return () => {
      if (surfaceHandler) {
        this.surfaceListeners.delete(surfaceHandler);
      }
      if (progressHandler) {
        this.updateProgressListeners.delete(progressHandler);
      }
      if (phaseHandler) {
        this.updatePhaseListeners.delete(phaseHandler);
      }
      if (gdirectHandler) {
        this.gdirectProgressListeners.delete(gdirectHandler);
      }
      if (videoAuthHandler) {
        this.videoAuthListeners.delete(videoAuthHandler);
      }
      if (videoToolsHandler) {
        this.videoToolsProgressListeners.delete(videoToolsHandler);
      }
      if (syncConflictHandler) {
        this.syncConflictListeners.delete(syncConflictHandler);
      }
      if (appPrefsHandler) {
        this.appPreferencesListeners.delete(appPrefsHandler);
      }
      if (localMoveHandler) {
        this.localImportMoveListeners.delete(localMoveHandler);
      }
      if (clipboardCollectedHandler) {
        this.clipboardCollectedListeners.delete(clipboardCollectedHandler);
      }
      if (dlBatchesHandler) {
        this.originalDownloadBatchListeners.delete(dlBatchesHandler);
      }
      if (dlSummaryHandler) {
        this.originalDownloadSummaryListeners.delete(dlSummaryHandler);
      }
      if (dlBgHandler) {
        this.originalDownloadBgListeners.delete(dlBgHandler);
      }
    };
  }

  /** Helper for tests simulating live Windows DWM surface/accent/wallpaper changes. */
  emitSurfaceState(state: WindowSurfaceState): void {
    if (state.systemAccentHex !== undefined) {
      this.mockSystemAccentHex = state.systemAccentHex;
    }
    if (state.desktopBackdropHex !== undefined) {
      this.mockDesktopBackdropHex = state.desktopBackdropHex;
    }
    for (const listener of this.surfaceListeners) {
      listener(state);
    }
  }

  /** Mock helpers for tests inspecting material package import & smart dedup flows. */
  public mockMaterialPackagePaths: string[] = [];
  public mockLibraryDirectoryPath: string | null = null;
  public mockDuplicateReport: DeduplicationScanReport | null = null;
  public mockResolvedDedupCalls: Array<{
    plans: DeduplicationResolutionPlan[];
    disposal: DuplicateDisposalMode;
    mergeMetadata: boolean;
  }> = [];
  public mockImportedPackagePaths: string[] = [];
  public mockPureRefPaths: string[] = [];
  public mockImportedPureRefPaths: string[] = [];
  public mockExportedPureRefPaths: string[] = [];
  public mockExtractedAttachments: Array<{
    assetId: string;
    attachmentUrl: string;
    attachmentKind: SocialMediaAttachmentKind;
    attachmentIndex: number | null;
    videoPreference?: VideoDownloadPreference | null;
  }> = [];
  public mockBatchExtractedAssetIds: string[][] = [];

  async pickMaterialPackageFilesDialog(): Promise<string[]> {
    return [...this.mockMaterialPackagePaths];
  }

  async pickPureRefFilesDialog(): Promise<string[]> {
    return [...this.mockPureRefPaths];
  }

  async importPureRefScenes(
    paths: string[],
    targetFolderId?: string | null,
    createMoodboard = true,
  ): Promise<PureRefImportResult[]> {
    this.mockImportedPureRefPaths.push(...paths);
    const results: PureRefImportResult[] = [];
    for (const p of paths) {
      const base = p.split(/[\\/]/).pop() ?? 'PureRef.pur';
      const sceneName = base.replace(/\.pur$/i, '') || 'PureRef 场景';
      const folder = await this.createFolder(sceneName, targetFolderId ?? null);
      const created = await this.ingestText(
        `${sceneName} 参考图`,
        `Imported from ${base}`,
        null,
        folder.id,
      );
      let createdBoardID: string | null = null;
      let createdBoardTitle: string | null = null;
      if (createMoodboard) {
        const now = msToCocoaSeconds(Date.now());
        const boardId = `PURE-${Math.random().toString(16).slice(2, 10).toUpperCase()}`;
        const saved = await this.saveBoard({
          id: boardId,
          title: sceneName,
          subtitle: 'PureRef 导入场景',
          mode: { freeform: {} },
          nodes: created.map((asset, idx) => ({
            id: `NODE-${idx}-${boardId}`,
            kind: { assetRef: { assetID: asset.id, weight: 1, autoplayLoop: false } },
            frame: { x: 80 + idx * 320, y: 80, width: 280, height: 220 },
            zIndex: idx,
            rotationDegrees: 0,
            flipHorizontal: false,
            flipVertical: false,
            isLocked: false,
            editorialOrder: idx,
            updatedAt: now,
          })),
          connectors: [],
          inkStrokes: [],
          extractedPalette: [],
          candidateAssetIDs: [],
          pinnedOffline: false,
          viewportCenter: { x: 0, y: 0 },
          viewportZoom: 1,
          createdAt: now,
          updatedAt: now,
          updatedHLC: Date.now(),
        });
        createdBoardID = saved.id;
        createdBoardTitle = saved.title;
      }
      results.push({
        sceneName,
        formatVersion: '1.10',
        usedFallbackExtraction: false,
        importedAssets: created,
        rootFolderID: folder.id,
        createdBoardID,
        createdBoardTitle,
        importedNoteCount: 1,
        skippedMissingLinkCount: 0,
      });
    }
    return results;
  }

  async exportAssetsToPureRef(
    assetIds: string[],
    destinationPath: string,
  ): Promise<PureRefExportReport> {
    this.lastExportedPath = destinationPath;
    this.mockExportedPureRefPaths.push(destinationPath);
    return {
      filePath: destinationPath,
      imageCount: assetIds.length,
      placementCount: assetIds.length,
      noteCount: 0,
      skippedCount: 0,
      byteCount: Math.max(1024, assetIds.length * 4096),
    };
  }

  async exportMoodboardToPureRef(
    document: MoodboardDocument,
    destinationPath: string,
    selectedNodeIds?: string[] | null,
  ): Promise<PureRefExportReport> {
    this.lastExportedPath = destinationPath;
    this.mockExportedPureRefPaths.push(destinationPath);
    const filterSet =
      selectedNodeIds && selectedNodeIds.length > 0 ? new Set(selectedNodeIds) : null;
    const nodes = filterSet
      ? document.nodes.filter((n) => filterSet.has(n.id))
      : document.nodes;
    const imageCount = nodes.filter((n) => 'assetRef' in n.kind).length;
    const noteCount = nodes.filter((n) => 'note' in n.kind).length;
    return {
      filePath: destinationPath,
      imageCount,
      placementCount: imageCount,
      noteCount,
      skippedCount: 0,
      byteCount: Math.max(1024, imageCount * 4096 + noteCount * 256),
    };
  }

  async extractLinkMediaAttachment(
    assetId: string,
    attachmentUrl: string,
    attachmentKind: SocialMediaAttachmentKind,
    attachmentIndex?: number | null,
    videoPreference?: VideoDownloadPreference | null,
  ): Promise<AssetRecord> {
    this.mockExtractedAttachments.push({
      assetId,
      attachmentUrl,
      attachmentKind,
      attachmentIndex: attachmentIndex ?? null,
      videoPreference: videoPreference ?? null,
    });
    const parent = this.assets.find((a) => a.id === assetId);
    const bindVideoToParent =
      parent != null &&
      parent.mediaKind === 'webBookmark' &&
      attachmentKind === 'video' &&
      (!hasLocalVideoOriginal(parent) || (attachmentIndex ?? 0) === 0);

    if (bindVideoToParent && parent) {
      const cleanStem =
        (parent.title || 'video').replace(/[<>:"/\\|?*]+/g, '_').trim() || 'video';
      const now = msToCocoaSeconds(Date.now());
      const nextRich = { ...(parent.richMetadata ?? {}) };
      if (nextRich.socialPost) {
        nextRich.socialPost = {
          ...nextRich.socialPost,
          hasVideo: true,
          mediaFetchFailed: false,
        };
      } else if (nextRich.webPage) {
        nextRich.webPage = {
          ...nextRich.webPage,
          hasVideo: true,
        };
      } else if (!nextRich.githubRepo) {
        nextRich.webPage = {
          siteName: parent.sourceDomain ?? null,
          summary: parent.notes.trim() || null,
          attachments: [],
          hasVideo: true,
          durationSeconds: parent.durationSeconds ?? null,
          canonicalURL: parent.sourceURL ?? attachmentUrl,
        };
      }
      const updated: AssetRecord = {
        ...parent,
        fileName: `${cleanStem}.mp4`,
        mimeType: 'video/mp4',
        contentHash: `hash-video-${parent.id}`,
        fileSizeBytes: Math.max(parent.fileSizeBytes || 0, 4 * 1024 * 1024),
        durationSeconds: parent.durationSeconds ?? 120,
        isLocalOriginalCached: true,
        pinnedOffline:
          videoPreference?.pinOffline != null ? Boolean(videoPreference.pinOffline) : parent.pinnedOffline,
        driveFileID: null,
        richMetadata: nextRich,
        updatedAt: now,
        updatedHLC: Date.now(),
      };
      this.assets = this.assets.map((a) => (a.id === updated.id ? updated : a));
      return updated;
    }

    const suffix = attachmentIndex != null ? ` (${attachmentIndex + 1})` : '';
    const title = `${parent?.title ?? '提取素材'}${suffix}`;
    const ext = attachmentKind === 'video' ? 'mp4' : attachmentKind === 'gif' ? 'gif' : 'jpg';
    const mediaKind: MediaKind =
      attachmentKind === 'video' ? 'video' : attachmentKind === 'gif' ? 'animatedImage' : 'image';
    const now = msToCocoaSeconds(Date.now());
    const id = `EXT-${Math.random().toString(16).slice(2, 10).toUpperCase()}`;
    const record: AssetRecord = {
      id,
      contentHash: `hash-${id}`,
      folderID: parent?.folderID ?? null,
      mediaKind,
      mimeType:
        attachmentKind === 'video'
          ? 'video/mp4'
          : attachmentKind === 'gif'
            ? 'image/gif'
            : 'image/jpeg',
      title,
      fileName: `${title}.${ext}`,
      notes: parent?.sourceURL ? `提取自：${parent.sourceURL}` : '',
      tags: parent ? [...parent.tags] : [],
      suggestedTags: [],
      rating: 0,
      pixelWidth: 1280,
      pixelHeight: 720,
      durationSeconds: attachmentKind === 'video' ? (parent?.durationSeconds ?? 120) : null,
      fileSizeBytes: 65_536,
      dominantColors: parent?.dominantColors ?? [],
      waveformPeaks: [],
      sourceURL: parent?.sourceURL ?? attachmentUrl,
      sourceDomain: parent?.sourceDomain ?? null,
      ocrText: null,
      aiDescription: null,
      richMetadata: null,
      pinnedOffline: false,
      isLocalOriginalCached: true,
      isTrashed: false,
      createdAt: now,
      updatedAt: now,
      lastOpenedAt: null,
      updatedHLC: Date.now(),
    };
    this.assets.unshift(record);
    return record;
  }

  async batchExtractLinkMedia(assetIds: string[]): Promise<BatchLinkMediaExtractionReport> {
    this.mockBatchExtractedAssetIds.push([...assetIds]);
    const extractedAssets: AssetRecord[] = [];
    let sourceAssetCount = 0;
    let skippedCount = 0;
    for (const id of assetIds) {
      const parent = this.assets.find((a) => a.id === id);
      const atts = extractableLinkAttachments(parent);
      if (!parent || atts.length === 0) {
        skippedCount += 1;
        continue;
      }
      const alreadyHasLocalVideo =
        parent.mediaKind === 'webBookmark' && hasLocalVideoOriginal(parent);
      const firstVideoIdx = atts.findIndex((a) => a.kind === 'video');
      let processedAny = false;
      for (let i = 0; i < atts.length; i += 1) {
        if (alreadyHasLocalVideo && atts[i].kind === 'video' && i === firstVideoIdx) {
          continue;
        }
        processedAny = true;
        const created = await this.extractLinkMediaAttachment(
          id,
          atts[i].url,
          atts[i].kind,
          atts.length > 1 ? i : null,
        );
        extractedAssets.push(created);
      }
      if (processedAny) {
        sourceAssetCount += 1;
      } else {
        skippedCount += 1;
      }
    }
    return {
      sourceAssetCount,
      extractedAssets,
      failedCount: 0,
      skippedCount,
    };
  }

  async importMaterialPackages(
    paths: string[],
    targetFolderId?: string | null,
  ): Promise<MaterialPackageImportResult[]> {
    this.mockImportedPackagePaths.push(...paths);
    const out: MaterialPackageImportResult[] = [];
    for (const p of paths) {
      const base = p.split(/[\\/]/).pop() ?? 'MaterialPack';
      const packageName = base.replace(/\.(eaglepack|library|zip)$/i, '') || 'MaterialPack';
      const folder = await this.createFolder(packageName, targetFolderId ?? null);
      const created = await this.ingestText(
        `${packageName} 示例`,
        `Imported from ${base}`,
        null,
        folder.id,
      );
      out.push({
        packageName,
        importedAssetCount: created.length,
        createdFolderCount: 1,
        rootFolderID: folder.id,
        skippedDeletedCount: 0,
        skippedMissingCount: 0,
      });
    }
    return out;
  }

  async scanDuplicates(
    scope: DeduplicationScanScope,
    _sensitivity: DeduplicationSensitivity,
    mediaKinds?: MediaKind[] | null,
  ): Promise<DeduplicationScanReport> {
    if (this.mockDuplicateReport) {
      const allowedKinds = mediaKinds && mediaKinds.length > 0 ? new Set(mediaKinds) : null;
      const groups = allowedKinds
        ? this.mockDuplicateReport.groups.filter((g) => allowedKinds.has(g.primaryMediaKind))
        : this.mockDuplicateReport.groups;
      return {
        ...this.mockDuplicateReport,
        groups,
        totalDuplicateItems: groups.reduce((s, g) => s + Math.max(0, g.candidates.length - 1), 0),
        totalReclaimableBytes: groups.reduce((s, g) => s + g.reclaimableBytes, 0),
      };
    }

    const active = this.assets.filter((a) => {
      if (a.isTrashed) return false;
      if (scope.type === 'inbox' && a.folderID != null) return false;
      if (scope.type === 'folder' && a.folderID !== scope.folderID) return false;
      if (mediaKinds && mediaKinds.length > 0 && !mediaKinds.includes(a.mediaKind)) return false;
      return true;
    });

    const byKey = new Map<string, AssetRecord[]>();
    for (const asset of active) {
      const key =
        asset.contentHash?.trim() ||
        `${asset.mediaKind}:${asset.title.trim().toLowerCase()}`;
      const list = byKey.get(key) ?? [];
      list.push(asset);
      byKey.set(key, list);
    }

    const groups: DeduplicationScanReport['groups'] = [];
    for (const members of byKey.values()) {
      if (members.length < 2) continue;
      const sorted = [...members].sort(
        (a, b) =>
          b.pixelWidth * b.pixelHeight - a.pixelWidth * a.pixelHeight ||
          b.fileSizeBytes - a.fileSizeBytes,
      );
      const keeper = sorted[0];
      const reclaimableBytes = sorted.slice(1).reduce((s, a) => s + Math.max(0, a.fileSizeBytes), 0);
      groups.push({
        id: `dup-${keeper.id}`,
        primaryMediaKind: keeper.mediaKind,
        matchKind: keeper.contentHash ? 'exactBinary' : 'nearIdentical',
        similarityScore: 1,
        recommendedKeepAssetID: keeper.id,
        reclaimableBytes,
        candidates: sorted.map((asset, idx) => ({
          asset,
          qualityScore: 1000 - idx * 50,
          resolutionPixels: Math.max(1, asset.pixelWidth * asset.pixelHeight),
          formatLabel: asset.fileName.split('.').pop()?.toUpperCase() || 'FILE',
          isLosslessFormat: /\.png$/i.test(asset.fileName),
          sharpnessScore: 42,
          isRecommendedKeep: idx === 0,
          isReferencedByBoard: false,
          similarityToKeeper: 1,
          qualityReasons: idx === 0 ? ['最高画质'] : [],
        })),
      });
    }

    return {
      scannedAssetCount: active.length,
      skippedNonVisualCount: 0,
      groups,
      totalDuplicateItems: groups.reduce((s, g) => s + Math.max(0, g.candidates.length - 1), 0),
      totalReclaimableBytes: groups.reduce((s, g) => s + g.reclaimableBytes, 0),
      durationSeconds: 0.02,
    };
  }

  async resolveDuplicateGroups(
    plans: DeduplicationResolutionPlan[],
    disposal: DuplicateDisposalMode,
    mergeMetadata: boolean,
  ): Promise<DeduplicationCleanupResult> {
    this.mockResolvedDedupCalls.push({ plans, disposal, mergeMetadata });
    let resolvedGroupCount = 0;
    let removedAssetCount = 0;
    let reclaimedBytes = 0;
    let mergedMetadataCount = 0;
    let updatedBoardCount = 0;

    for (const plan of plans) {
      const keeper = this.assets.find((a) => a.id === plan.keepAssetID && !a.isTrashed);
      if (!keeper) continue;
      const toRemove = plan.removeAssetIDs
        .filter((id) => id !== plan.keepAssetID)
        .map((id) => this.assets.find((a) => a.id === id && !a.isTrashed))
        .filter((a): a is AssetRecord => Boolean(a));
      if (toRemove.length === 0) continue;
      resolvedGroupCount += 1;

      if (mergeMetadata) {
        const tagSet = new Set(keeper.tags);
        let mutated = false;
        for (const dup of toRemove) {
          for (const t of dup.tags) {
            if (!tagSet.has(t)) {
              tagSet.add(t);
              mutated = true;
            }
          }
          if (dup.rating > keeper.rating) {
            keeper.rating = dup.rating;
            mutated = true;
          }
          if (!keeper.folderID && dup.folderID) {
            keeper.folderID = dup.folderID;
            mutated = true;
          }
          if (!keeper.sourceURL && dup.sourceURL) {
            keeper.sourceURL = dup.sourceURL;
            keeper.sourceDomain = dup.sourceDomain;
            mutated = true;
          }
          if (dup.notes.trim() && !keeper.notes.includes(dup.notes.trim())) {
            keeper.notes = keeper.notes.trim()
              ? `${keeper.notes.trim()}\n\n${dup.notes.trim()}`
              : dup.notes.trim();
            mutated = true;
          }
        }
        if (mutated) {
          keeper.tags = Array.from(tagSet).sort();
          mergedMetadataCount += 1;
        }
      }

      const removeSet = new Set(toRemove.map((a) => a.id));
      for (const board of this.boards) {
        let changed = false;
        const seenKeeper = new Set<string>();
        board.nodes = board.nodes.filter((n) => {
          if ('assetRef' in n.kind) {
            const aid = n.kind.assetRef.assetID;
            if (removeSet.has(aid)) {
              changed = true;
              if (seenKeeper.has(keeper.id)) return false;
              n.kind.assetRef.assetID = keeper.id;
              seenKeeper.add(keeper.id);
            } else if (aid === keeper.id) {
              seenKeeper.add(keeper.id);
            }
          }
          return true;
        });
        if (changed) updatedBoardCount += 1;
      }

      for (const dup of toRemove) {
        reclaimedBytes += Math.max(0, dup.fileSizeBytes);
        removedAssetCount += 1;
        if (disposal === 'moveToTrash') {
          dup.isTrashed = true;
        }
      }
      if (disposal === 'permanentlyDelete') {
        this.assets = this.assets.filter((a) => !removeSet.has(a.id));
      }
    }

    if (this.mockDuplicateReport) {
      const removedAll = new Set(plans.flatMap((p) => p.removeAssetIDs));
      this.mockDuplicateReport = {
        ...this.mockDuplicateReport,
        groups: this.mockDuplicateReport.groups.filter(
          (g) => !g.candidates.some((c) => removedAll.has(c.asset.id)),
        ),
      };
    }

    return {
      resolvedGroupCount,
      removedAssetCount,
      reclaimedBytes,
      mergedMetadataCount,
      updatedBoardCount,
    };
  }

  // MARK: - Pinterest Mock State & Methods (Vitest / Browser Preview)
  public mockPinterestAccount: PinterestAccount | null = {
    id: 'mock-pin-user-1',
    username: 'studio_charkle',
    fullName: 'Studio Charkle',
    avatarURL: null,
    email: null,
  };
  public mockPinterestBoards: PinterestBoard[] = [
    {
      id: 'mock-board-1',
      name: 'Editorial / Type',
      urlPath: '/studio_charkle/editorial-type/',
      description: 'Typography & editorial grids',
      pinCount: 24,
      coverImageURL: makeSvgDataUrl('#252B36', '#E07A5F', 'Editorial', 320, 240),
      isSecret: false,
      ownerUsername: 'studio_charkle',
    },
    {
      id: 'mock-board-2',
      name: 'Spatial Packaging',
      urlPath: '/studio_charkle/spatial-packaging/',
      description: 'Tactile packaging & ceramics',
      pinCount: 16,
      coverImageURL: makeSvgDataUrl('#2F3E3A', '#D4A373', 'Packaging', 320, 240),
      isSecret: false,
      ownerUsername: 'studio_charkle',
    },
  ];
  public mockPinterestPins: PinterestPin[] = Array.from({ length: 18 }, (_, idx) => {
    const w = 800;
    const h = idx % 3 === 0 ? 1200 : idx % 3 === 1 ? 800 : 620;
    const palette = ['#264653', '#2A9D8F', '#8D5B4C', '#3D405B', '#6B705C', '#4A4E69'];
    const bg = palette[idx % palette.length];
    const svgUrl = makeSvgDataUrl(bg, '#F4A261', `Pin ${idx + 1}`, w, h);
    return {
      id: `900000${100 + idx}`,
      title: `Pinterest 灵感样本 ${idx + 1}`,
      description: `视觉构图与色彩层次参考样本 #${idx + 1}`,
      authorName: idx % 2 === 0 ? 'Atelier Nord' : 'Studio Sol',
      authorUsername: idx % 2 === 0 ? 'atelier_nord' : 'studio_sol',
      authorAvatarURL: null,
      boardName: idx % 2 === 0 ? 'Editorial / Type' : 'Spatial Packaging',
      boardID: idx % 2 === 0 ? 'mock-board-1' : 'mock-board-2',
      domain: 'pinterest.com',
      linkURL: `https://example.com/ref/${idx + 1}`,
      pinPageURL: `https://www.pinterest.com/pin/900000${100 + idx}/`,
      originalURL: svgUrl,
      previewURL: svgUrl,
      thumbnailURL: svgUrl,
      videoURL: null,
      pixelWidth: w,
      pixelHeight: h,
      dominantColorHex: bg,
    };
  });
  public mockPinterestBoardImportCancelled = false;

  async pinterestOpenLoginWindow(): Promise<void> {
    if (!this.mockPinterestAccount) {
      this.mockPinterestAccount = {
        id: 'mock-pin-user-1',
        username: 'studio_charkle',
        fullName: 'Studio Charkle',
        avatarURL: null,
        email: null,
      };
    }
  }

  async pinterestCloseLoginWindow(): Promise<void> {}

  async pinterestCheckSession(): Promise<PinterestAccount | null> {
    return this.mockPinterestAccount;
  }

  async pinterestSignOut(): Promise<void> {
    this.mockPinterestAccount = null;
  }

  async pinterestFetchFeed(
    source: PinterestFeedSource,
    bookmark?: string | null,
    _pageSize?: number,
  ): Promise<PinterestFeedPage> {
    if (bookmark === 'page-2') {
      return {
        pins: [],
        nextBookmark: null,
        hasMore: false,
        sourceDescription: 'mock',
      };
    }
    let filtered = this.mockPinterestPins;
    if (source.kind === 'search') {
      const q = source.query.trim().toLowerCase();
      filtered = filtered.filter(
        (p) =>
          p.title.toLowerCase().includes(q) ||
          p.description.toLowerCase().includes(q) ||
          (p.boardName ?? '').toLowerCase().includes(q),
      );
      if (filtered.length === 0) filtered = this.mockPinterestPins.slice(0, 6);
    } else if (source.kind === 'board') {
      filtered = filtered.filter((p) => p.boardID === source.board.id);
    } else if (source.kind === 'similar') {
      filtered = filtered.filter((p) => p.id !== source.seedPin.id);
    }
    return {
      pins: filtered,
      nextBookmark: null,
      hasMore: false,
      sourceDescription: source.kind,
    };
  }

  async pinterestFetchBoards(_username: string): Promise<PinterestBoard[]> {
    return [...this.mockPinterestBoards];
  }

  async pinterestFetchPinDetail(pin: PinterestPin): Promise<PinterestPinDetailResult> {
    const similarPins = this.mockPinterestPins.filter((p) => p.id !== pin.id).slice(0, 8);
    return {
      pin,
      similarPins,
      nextSimilarBookmark: null,
      hasMoreSimilar: false,
    };
  }

  async pinterestFetchSimilarPins(
    pin: PinterestPin,
    _bookmark?: string | null,
    _pageSize?: number,
  ): Promise<PinterestFeedPage> {
    return {
      pins: this.mockPinterestPins.filter((p) => p.id !== pin.id).slice(0, 6),
      nextBookmark: null,
      hasMore: false,
      sourceDescription: 'similar',
    };
  }

  async pinterestExistingImportedPinIds(): Promise<string[]> {
    const ids: string[] = [];
    for (const a of this.assets) {
      if (a.isTrashed || !a.sourceURL) continue;
      const m = a.sourceURL.match(/pinterest\.[^/]+\/pin\/(\d{6,})/i);
      if (m) ids.push(m[1]);
    }
    return ids;
  }

  async pinterestImportPins(
    pins: PinterestPin[],
    targetFolderId: string | null,
    extraTags: string[],
    skipDuplicates = true,
  ): Promise<PinterestBatchImportReport> {
    const existing = new Set(skipDuplicates ? await this.pinterestExistingImportedPinIds() : []);
    const importedAssets: AssetRecord[] = [];
    const skippedDuplicatePinIDs: string[] = [];

    for (const pin of pins) {
      if (skipDuplicates && existing.has(pin.id)) {
        skippedDuplicatePinIDs.push(pin.id);
        continue;
      }
      const id = makeUuid();
      const now = msToCocoaSeconds(Date.now());
      const tags = Array.from(
        new Set(['Pinterest', ...(pin.boardName ? [pin.boardName] : []), ...extraTags]),
      );
      const record: AssetRecord = {
        id,
        contentHash: `pin-${pin.id}`,
        folderID: targetFolderId,
        mediaKind: 'image',
        mimeType: 'image/png',
        title: pin.title || `Pinterest ${pin.id}`,
        fileName: `pinterest_${pin.id}.png`,
        notes: pin.description,
        tags,
        suggestedTags: [],
        rating: 0,
        pixelWidth: pin.pixelWidth || 800,
        pixelHeight: pin.pixelHeight || 1000,
        fileSizeBytes: 120_000,
        dominantColors: [],
        waveformPeaks: [],
        sourceURL: pin.pinPageURL,
        sourceDomain: 'pinterest.com',
        pinnedOffline: true,
        isLocalOriginalCached: true,
        isTrashed: false,
        createdAt: now,
        updatedAt: now,
        updatedHLC: Date.now(),
      };
      this.assets.unshift(record);
      if (pin.previewURL) this.thumbs.set(id, pin.previewURL);
      importedAssets.push(record);
      existing.add(pin.id);
    }

    return {
      importedAssets,
      skippedDuplicatePinIDs,
      failedPinIDs: [],
      errors: [],
    };
  }

  async pinterestImportBoards(
    boards: PinterestBoard[],
    destination: PinterestBoardImportDestination,
    extraTags: string[],
    skipDuplicates = true,
  ): Promise<PinterestBoardsImportReport> {
    this.mockPinterestBoardImportCancelled = false;
    const createdOrReusedFolderIDs: string[] = [];
    let parentId: string | null = null;

    if (destination.kind === 'existingFolder') {
      parentId = destination.folderID;
    } else if (destination.kind === 'pinterestRootFolder') {
      const existingRoot = this.folders.find(
        (f) => !f.parentID && f.name.toLowerCase() === 'pinterest',
      );
      const root = existingRoot ?? (await this.createFolder('Pinterest', null));
      parentId = root.id;
      createdOrReusedFolderIDs.push(root.id);
    }

    let importedAssetCount = 0;
    let skippedDuplicateCount = 0;

    for (const board of boards) {
      if (this.mockPinterestBoardImportCancelled) {
        return {
          createdOrReusedFolderIDs,
          importedAssetCount,
          skippedDuplicateCount,
          failedPinCount: 0,
          errors: [],
          wasCancelled: true,
        };
      }
      const cleanName = board.name.replace(/\//g, '·').replace(/:/g, '-').slice(0, 64);
      const existingSub = this.folders.find(
        (f) => (f.parentID ?? null) === parentId && f.name.toLowerCase() === cleanName.toLowerCase(),
      );
      const targetFolder = existingSub ?? (await this.createFolder(cleanName, parentId));
      createdOrReusedFolderIDs.push(targetFolder.id);

      const boardPins = this.mockPinterestPins.filter((p) => p.boardID === board.id);
      const pinsToImport = boardPins.length > 0 ? boardPins : this.mockPinterestPins.slice(0, 2);
      const res = await this.pinterestImportPins(
        pinsToImport,
        targetFolder.id,
        [board.name, ...extraTags],
        skipDuplicates,
      );
      importedAssetCount += res.importedAssets.length;
      skippedDuplicateCount += res.skippedDuplicatePinIDs.length;
    }

    return {
      createdOrReusedFolderIDs,
      importedAssetCount,
      skippedDuplicateCount,
      failedPinCount: 0,
      errors: [],
      wasCancelled: false,
    };
  }

  async pinterestCancelBoardImport(): Promise<void> {
    this.mockPinterestBoardImportCancelled = true;
  }

  seedAssets(assets: AssetRecord[]): void {
    this.assets = [...assets];
  }

  mockPlaybackPlans: Record<string, VideoStreamPlaybackPlan> = {};
  mockCoverUpdates: Array<{ assetId: string; imageBase64: string }> = [];
  mockCapturedRegionJpeg = '/9j/4AAQSkZJRgABAQAAAQABAAD/2wBDAAgGBgcGBQgHBwcJCQgKDBQNDAsLDBkSEw8UHRofHh0aHBwgJC4nICIsIxwcKDcpLDAxNDQ0Hyc5PTgyPC4zNDL/wAALCAABAAEBAREA/8QAFAABAAAAAAAAAAAAAAAAAAAACf/EABQQAQAAAAAAAAAAAAAAAAAAAAD/2gAIAQEAAD8AVN//2Q==';

  videoStreamProxyUrl(
    url: string,
    opts?: { referer?: string | null; uaPreset?: 'browser' | 'ios-youtube' | 'android-youtube' },
  ): string {
    const params = new URLSearchParams();
    params.set('url', url);
    if (opts?.referer) params.set('referer', opts.referer);
    if (opts?.uaPreset && opts.uaPreset !== 'browser') params.set('ua', opts.uaPreset);
    return `http://charkle-media.localhost/proxy-video-stream?${params.toString()}`;
  }

  async resolveVideoPlaybackPlan(assetId: string): Promise<VideoStreamPlaybackPlan> {
    if (this.mockPlaybackPlans[assetId]) {
      return this.mockPlaybackPlans[assetId];
    }
    const asset = this.assets.find((a) => a.id === assetId);
    if (!asset) {
      return { directStreams: [], embedPlayer: null, watchUrl: null };
    }
    const post = asset.richMetadata?.socialPost;
    const rawUrl = post?.originalURL || asset.sourceURL || null;
    if (post?.platform === 'youtube' || (rawUrl && /youtu\.?be/i.test(rawUrl))) {
      const idMatch = rawUrl?.match(/(?:v=|youtu\.be\/|shorts\/|embed\/)([A-Za-z0-9_-]{11})/);
      const vid = post?.videoID || idMatch?.[1] || 'dQw4w9WgXcQ';
      const embedUrl = `https://www.youtube.com/embed/${vid}?autoplay=0&playsinline=1&rel=0&modestbranding=1&origin=https://charkle.app`;
      return {
        directStreams: [],
        embedPlayer: {
          url: embedUrl,
          referer: 'https://charkle.app',
          useIframeWrapper: true,
          embedHtml: `<iframe src="${embedUrl}" referrerpolicy="strict-origin-when-cross-origin"></iframe>`,
        },
        watchUrl: rawUrl,
      };
    }
    if (post?.platform === 'bilibili' || (rawUrl && /bilibili\.com/i.test(rawUrl))) {
      const bvMatch = rawUrl?.match(/(BV[0-9A-Za-z]{10})/);
      const bv = post?.videoID || bvMatch?.[1] || 'BV1GJ411x7h7';
      const cidQuery = post?.videoCID ? `&cid=${post.videoCID}` : '';
      const embedUrl = `https://player.bilibili.com/player.html?bvid=${bv}${cidQuery}&autoplay=0&danmaku=0&high_quality=1`;
      return {
        directStreams: [],
        embedPlayer: {
          url: embedUrl,
          referer: 'https://www.bilibili.com/',
          useIframeWrapper: true,
          embedHtml: `<iframe src="${embedUrl}" referrerpolicy="strict-origin-when-cross-origin"></iframe>`,
        },
        watchUrl: rawUrl,
      };
    }
    if (post?.platform === 'douyin' && post.hasVideo) {
      const candidateUrls: string[] = [];
      for (const att of post.attachments ?? []) {
        if ((att.kind === 'video' || att.kind === 'gif') && att.url.trim()) {
          candidateUrls.push(att.url.trim());
        }
      }
      if (post.videoURL?.trim() && !candidateUrls.includes(post.videoURL.trim())) {
        candidateUrls.push(post.videoURL.trim());
      }
      const directStreams = candidateUrls.map((url) => ({
        url,
        httpHeaders: { Referer: 'https://www.douyin.com/' },
        isHls: /\.m3u8(\?|$)/i.test(url),
      }));
      return {
        directStreams,
        embedPlayer: null,
        watchUrl: rawUrl,
      };
    }
    const web = asset.richMetadata?.webPage;
    const directStreams = (web?.attachments ?? [])
      .filter((att) => att.kind === 'video' && /\.(mp4|m4v|mov|m3u8|webm)(\?|$)/i.test(att.url))
      .map((att) => {
        const httpHeaders: Record<string, string> = {};
        if (rawUrl) httpHeaders.Referer = rawUrl;
        return {
          url: att.url,
          httpHeaders,
          isHls: /\.m3u8(\?|$)/i.test(att.url),
        };
      });
    return {
      directStreams,
      embedPlayer: null,
      watchUrl: rawUrl,
    };
  }

  async updateAssetCoverImage(assetId: string, imageBase64: string): Promise<AssetRecord> {
    this.mockCoverUpdates.push({ assetId, imageBase64 });
    const found = this.assets.find((a) => a.id === assetId);
    if (!found) throw new Error('Asset not found');
    const clean = imageBase64.includes(',') ? imageBase64.split(',')[1] : imageBase64;
    this.thumbs.set(assetId, `data:image/jpeg;base64,${clean}`);
    const updated: AssetRecord = {
      ...found,
      updatedAt: msToCocoaSeconds(Date.now() + this.mockCoverUpdates.length * 1000),
      dominantColors: [
        { hex: '#E03232', l: 50, a: 62, b: 42, proportion: 0.65 },
        ...found.dominantColors.slice(0, 3),
      ],
    };
    this.assets = this.assets.map((a) => (a.id === assetId ? updated : a));
    return updated;
  }

  async upsertVideoClipAnnotation(
    assetId: string,
    input: VideoClipAnnotationDraftInput,
  ): Promise<AssetRecord> {
    const found = this.assets.find((a) => a.id === assetId);
    if (!found) throw new Error('Asset not found');
    if (!Number.isFinite(input.startSeconds) || input.startSeconds < 0) {
      throw new Error('片段开始时间必须是有效的非负秒数。');
    }
    if (!Number.isFinite(input.endSeconds) || input.endSeconds < input.startSeconds) {
      throw new Error('片段结束时间不能早于开始时间。');
    }
    if (!input.title?.trim() && !input.note.trim()) {
      throw new Error('请填写片段标题或标注说明（至少一项非空）。');
    }
    this.mockClipSeq += 1;
    const clipId =
      input.clipId?.trim().toUpperCase() ||
      `40000000-0000-4000-8000-${String(this.mockClipSeq).padStart(12, '0')}`;
    const thumbKey = `${assetId}:${clipId}`;
    let hasThumbnail = false;
    if (input.thumbnailBase64?.trim()) {
      const clean = input.thumbnailBase64.includes(',')
        ? input.thumbnailBase64.split(',')[1]
        : input.thumbnailBase64;
      this.clipThumbs.set(thumbKey, `data:image/jpeg;base64,${clean.trim()}`);
      hasThumbnail = true;
    } else if (input.removeThumbnail) {
      this.clipThumbs.delete(thumbKey);
      hasThumbnail = false;
    } else {
      hasThumbnail = this.clipThumbs.has(thumbKey);
    }

    const now = msToCocoaSeconds(Date.now() + this.mockClipSeq * 1000);
    const existingList = found.richMetadata?.videoClipAnnotations ?? [];
    const existing = existingList.find((c) => c.id.toUpperCase() === clipId);
    const nextClip: VideoClipAnnotation = {
      id: clipId,
      startSeconds: Math.round(input.startSeconds * 1000) / 1000,
      endSeconds: Math.round(input.endSeconds * 1000) / 1000,
      title: input.title?.trim() || null,
      note: input.note.trim(),
      colorHex: input.colorHex?.trim() ? input.colorHex.trim().toUpperCase() : null,
      hasThumbnail:
        input.thumbnailBase64?.trim()
          ? true
          : input.removeThumbnail
            ? false
            : Boolean(existing?.hasThumbnail || hasThumbnail),
      createdAt: existing?.createdAt ?? now,
      updatedAt: now,
    };

    const nextList = [
      ...existingList.filter((c) => c.id.toUpperCase() !== clipId),
      nextClip,
    ].sort((a, b) => a.startSeconds - b.startSeconds || a.endSeconds - b.endSeconds);

    const updated: AssetRecord = {
      ...found,
      updatedAt: now,
      richMetadata: {
        ...(found.richMetadata ?? {}),
        videoClipAnnotations: nextList,
      },
    };
    this.assets = this.assets.map((a) => (a.id === assetId ? updated : a));
    return updated;
  }

  async deleteVideoClipAnnotation(assetId: string, clipId: string): Promise<AssetRecord> {
    const found = this.assets.find((a) => a.id === assetId);
    if (!found) throw new Error('Asset not found');
    const canonical = clipId.trim().toUpperCase();
    this.clipThumbs.delete(`${assetId}:${canonical}`);
    const existingList = found.richMetadata?.videoClipAnnotations ?? [];
    const nextList = existingList.filter((c) => c.id.toUpperCase() !== canonical);
    const updated: AssetRecord = {
      ...found,
      updatedAt: msToCocoaSeconds(Date.now()),
      richMetadata: {
        ...(found.richMetadata ?? {}),
        videoClipAnnotations: nextList,
      },
    };
    this.assets = this.assets.map((a) => (a.id === assetId ? updated : a));
    return updated;
  }

  async captureWebviewRegionJpeg(
    _x: number,
    _y: number,
    _width: number,
    _height: number,
    _devicePixelRatio = 1,
  ): Promise<string> {
    return this.mockCapturedRegionJpeg;
  }

  // MARK: - High-Resolution Video Download, Managed Toolchain & Platform Auth Mock
  private videoAuthListeners = new Set<(event: VideoAuthChangedEvent) => void>();
  private videoToolsProgressListeners = new Set<(progress: VideoToolInstallProgress) => void>();

  public mockVideoToolchain: VideoDownloadToolchainStatus = {
    ytDlpInstalled: true,
    ytDlpPath: 'C:\\Users\\Demo\\AppData\\Local\\Charkle\\bin\\yt-dlp.exe',
    ytDlpVersion: '2026.11.01',
    ffmpegInstalled: true,
    ffmpegPath: 'C:\\Users\\Demo\\AppData\\Local\\Charkle\\bin\\ffmpeg.exe',
    ffmpegVersion: '7.1',
    jsRuntime: 'node',
    readyForHighRes: true,
    installDir: 'C:\\Users\\Demo\\AppData\\Local\\Charkle\\bin',
  };

  public mockVideoAccounts: Record<VideoAuthPlatform, VideoPlatformAccountStatus> = {
    bilibili: {
      platform: 'bilibili',
      signedIn: false,
      displayName: null,
      handle: null,
      avatarUrl: null,
      isVip: false,
      vipLabel: null,
      cookieCount: 0,
      updatedAt: null,
    },
    youtube: {
      platform: 'youtube',
      signedIn: false,
      displayName: null,
      handle: null,
      avatarUrl: null,
      isVip: false,
      vipLabel: null,
      cookieCount: 0,
      updatedAt: null,
    },
    douyin: {
      platform: 'douyin',
      signedIn: false,
      displayName: null,
      handle: null,
      avatarUrl: null,
      isVip: false,
      vipLabel: null,
      cookieCount: 0,
      updatedAt: null,
    },
  };

  public mockVideoProbeResults: Record<string, VideoDownloadProbeResult> = {};
  public mockOpenedVideoLoginPlatforms: VideoAuthPlatform[] = [];
  public mockOpenedVideoLoginCalls: Array<{ platform: VideoAuthPlatform; clearExisting: boolean }> = [];
  public mockAutoCompleteVideoLogin = false;

  /** Test helper to simulate completing login inside the native WebView2 window. */
  emitMockVideoAuthChanged(
    platform: VideoAuthPlatform,
    overrides: Partial<VideoPlatformAccountStatus> = {},
    autoClosed = true,
  ): VideoPlatformAccountStatus {
    const defaultNames: Record<VideoAuthPlatform, string> = {
      bilibili: 'Charkle 创作者',
      youtube: 'Charkle Studio',
      douyin: '抖音创作者',
    };
    const next: VideoPlatformAccountStatus = {
      platform,
      signedIn: true,
      displayName: defaultNames[platform],
      handle: platform === 'bilibili' ? 'UID 880123' : null,
      avatarUrl: null,
      isVip: false,
      vipLabel: null,
      cookieCount: 6,
      updatedAt: new Date().toISOString(),
      ...overrides,
    };
    this.mockVideoAccounts[platform] = next;
    const evt: VideoAuthChangedEvent = { platform, status: next, autoClosed };
    for (const listener of this.videoAuthListeners) {
      listener(evt);
    }
    return next;
  }

  async probeVideoDownloadOptions(
    assetId: string,
    attachmentUrl?: string | null,
  ): Promise<VideoDownloadProbeResult> {
    if (this.mockVideoProbeResults[assetId]) {
      return this.mockVideoProbeResults[assetId];
    }
    const found = this.assets.find((a) => a.id === assetId);
    const post = found?.richMetadata?.socialPost;
    const rawUrl = (
      post?.originalURL ??
      found?.sourceURL ??
      attachmentUrl ??
      ''
    ).toLowerCase();

    let platform: VideoAuthPlatform | null = null;
    if (post?.platform === 'bilibili' || rawUrl.includes('bilibili.com') || rawUrl.includes('b23.tv')) {
      platform = 'bilibili';
    } else if (
      post?.platform === 'youtube' ||
      rawUrl.includes('youtube.com') ||
      rawUrl.includes('youtu.be')
    ) {
      platform = 'youtube';
    } else if (post?.platform === 'douyin' || rawUrl.includes('douyin.com')) {
      platform = 'douyin';
    }

    const account = platform ? this.mockVideoAccounts[platform] : null;
    const signedIn = Boolean(account?.signedIn);
    const isVip = Boolean(account?.isVip);
    const tc = this.mockVideoToolchain;

    let options: VideoQualityOption[];
    let loginGuidance: string | null = null;

    if (platform === 'bilibili') {
      options = [
        {
          id: 'bili:qn:120',
          label: '4K 超清',
          height: 2160,
          width: 3840,
          fps: 60,
          codec: 'HEVC',
          fileSizeBytes: 185 * 1024 * 1024,
          formatSelector: 'bestvideo[height<=2160]+bestaudio/best',
          bilibiliQn: 120,
          requiresLogin: !signedIn,
          requiresVip: !isVip,
          requiresFfmpeg: true,
          requiresYtDlp: false,
          isProgressive: false,
          badge: !signedIn ? '需登录' : !isVip ? '需大会员' : '4K',
        },
        {
          id: 'bili:qn:80',
          label: '1080P 高清',
          height: 1080,
          width: 1920,
          fps: 30,
          codec: 'H.264',
          fileSizeBytes: 64 * 1024 * 1024,
          formatSelector: 'bestvideo[height<=1080]+bestaudio/best',
          bilibiliQn: 80,
          requiresLogin: !signedIn,
          requiresVip: false,
          requiresFfmpeg: true,
          requiresYtDlp: false,
          isProgressive: false,
          badge: !signedIn ? '需登录' : '高清',
        },
        {
          id: 'bili:qn:64',
          label: '720P 高清',
          height: 720,
          width: 1280,
          fps: 30,
          codec: 'H.264',
          fileSizeBytes: 28 * 1024 * 1024,
          formatSelector: 'best[height<=720][ext=mp4]/best',
          bilibiliQn: 64,
          requiresLogin: false,
          requiresVip: false,
          requiresFfmpeg: false,
          requiresYtDlp: false,
          isProgressive: true,
          badge: '免组件直下',
        },
        {
          id: 'bili:qn:32',
          label: '480P 清晰',
          height: 480,
          width: 854,
          fps: 30,
          codec: 'H.264',
          fileSizeBytes: 14 * 1024 * 1024,
          formatSelector: 'best[height<=480][ext=mp4]/best',
          bilibiliQn: 32,
          requiresLogin: false,
          requiresVip: false,
          requiresFfmpeg: false,
          requiresYtDlp: false,
          isProgressive: true,
          badge: null,
        },
      ];
      if (!signedIn) {
        loginGuidance =
          '当前未登录 Bilibili，默认仅可下载 480P / 720P。登录 B 站账号可解锁 1080P 高清，大会员支持 1080P60 与 4K 超清。';
      } else if (!isVip) {
        loginGuidance =
          '当前 B 站账号已解锁 1080P 高清；标有「大会员」的 1080P60 / 4K 规格需要大会员权限。';
      }
    } else if (platform === 'youtube') {
      options = [
        {
          id: 'ytdlp:height:2160',
          label: '4K 超清',
          height: 2160,
          width: 3840,
          fps: 60,
          codec: 'VP9',
          fileSizeBytes: 210 * 1024 * 1024,
          formatSelector: 'bestvideo[height<=2160]+bestaudio/best',
          bilibiliQn: null,
          requiresLogin: false,
          requiresVip: false,
          requiresFfmpeg: true,
          requiresYtDlp: !tc.ytDlpInstalled,
          isProgressive: false,
          badge: '4K',
        },
        {
          id: 'ytdlp:height:1080',
          label: '1080P 高清',
          height: 1080,
          width: 1920,
          fps: 60,
          codec: 'H.264',
          fileSizeBytes: 72 * 1024 * 1024,
          formatSelector: 'bestvideo[height<=1080][ext=mp4]+bestaudio[ext=m4a]/best',
          bilibiliQn: null,
          requiresLogin: false,
          requiresVip: false,
          requiresFfmpeg: true,
          requiresYtDlp: !tc.ytDlpInstalled,
          isProgressive: false,
          badge: '60fps',
        },
        {
          id: 'ytdlp:height:720',
          label: '720P 高清',
          height: 720,
          width: 1280,
          fps: 30,
          codec: 'H.264',
          fileSizeBytes: 31 * 1024 * 1024,
          formatSelector: 'best[height<=720][ext=mp4]/best',
          bilibiliQn: null,
          requiresLogin: false,
          requiresVip: false,
          requiresFfmpeg: false,
          requiresYtDlp: false,
          isProgressive: true,
          badge: '免组件直下',
        },
      ];
      if (!signedIn) {
        loginGuidance =
          '登录 YouTube / Google 账号可稳定获取 1080P / 2K / 4K 高清流，并支持受年龄或风控限制的视频。';
      }
    } else {
      options = [
        {
          id: 'direct:default',
          label: platform === 'douyin' ? '1080P 源流直下' : '默认高清直链',
          height: 1080,
          width: 1920,
          fps: 30,
          codec: 'H.264',
          fileSizeBytes: 24 * 1024 * 1024,
          formatSelector: null,
          bilibiliQn: null,
          requiresLogin: false,
          requiresVip: false,
          requiresFfmpeg: false,
          requiresYtDlp: false,
          isProgressive: true,
          badge: '免组件直下',
        },
      ];
      if (platform === 'douyin' && !signedIn) {
        loginGuidance = '登录抖音账号后可获取更稳定的高清源流，避免游客链接过期导致下载失败。';
      }
    }

    const recommended =
      options.find(
        (o) =>
          !o.requiresLogin &&
          !o.requiresVip &&
          (!o.requiresFfmpeg || tc.ffmpegInstalled) &&
          (!o.requiresYtDlp || tc.ytDlpInstalled),
      ) ?? options[0];

    const engineGuidance =
      !tc.readyForHighRes && options.some((o) => o.requiresFfmpeg || o.requiresYtDlp)
        ? '1080P 及以上高清视频为音视频分离流，一键安装高清下载组件（yt-dlp + FFmpeg）即可自动解析并无损合并为 MP4。'
        : null;

    return {
      platform,
      platformLabel:
        platform === 'bilibili'
          ? 'Bilibili'
          : platform === 'youtube'
            ? 'YouTube'
            : platform === 'douyin'
              ? '抖音'
              : found?.sourceDomain ?? '网页视频',
      title: post?.articleTitle ?? found?.title ?? '视频素材',
      durationSeconds: post?.videoDurationSeconds ?? found?.durationSeconds ?? null,
      account,
      toolchain: { ...tc },
      options,
      recommendedOptionId: recommended?.id ?? null,
      loginGuidance,
      engineGuidance,
    };
  }

  async getVideoDownloadToolchainStatus(): Promise<VideoDownloadToolchainStatus> {
    return { ...this.mockVideoToolchain };
  }

  async installVideoDownloadTools(_forceReinstall = false): Promise<VideoToolsInstallResult> {
    const emit = (progress: VideoToolInstallProgress) => {
      for (const listener of this.videoToolsProgressListeners) {
        listener(progress);
      }
    };
    emit({
      tool: 'yt-dlp',
      phase: 'downloading',
      message: '正在下载 yt-dlp.exe…',
      downloadedBytes: 8_400_000,
      totalBytes: 16_800_000,
      fraction: 0.35,
    });
    emit({
      tool: 'ffmpeg',
      phase: 'extracting',
      message: '正在解压并部署 FFmpeg…',
      downloadedBytes: 82_000_000,
      totalBytes: 82_000_000,
      fraction: 0.92,
    });
    this.mockVideoToolchain = {
      ...this.mockVideoToolchain,
      ytDlpInstalled: true,
      ytDlpPath: 'C:\\Users\\Demo\\AppData\\Local\\Charkle\\bin\\yt-dlp.exe',
      ytDlpVersion: '2026.11.01',
      ffmpegInstalled: true,
      ffmpegPath: 'C:\\Users\\Demo\\AppData\\Local\\Charkle\\bin\\ffmpeg.exe',
      ffmpegVersion: '7.1',
      readyForHighRes: true,
    };
    emit({
      tool: 'all',
      phase: 'done',
      message: '高清下载组件安装完成',
      downloadedBytes: 0,
      totalBytes: 0,
      fraction: 1,
    });
    return {
      toolchain: { ...this.mockVideoToolchain },
      ytDlpVersion: this.mockVideoToolchain.ytDlpVersion,
      ffmpegVersion: this.mockVideoToolchain.ffmpegVersion,
    };
  }

  async videoAuthListAccounts(): Promise<VideoPlatformAccountStatus[]> {
    return [
      { ...this.mockVideoAccounts.bilibili },
      { ...this.mockVideoAccounts.youtube },
      { ...this.mockVideoAccounts.douyin },
    ];
  }

  async videoAuthOpenLogin(platform: VideoAuthPlatform, clearExisting = false): Promise<void> {
    this.mockOpenedVideoLoginPlatforms.push(platform);
    this.mockOpenedVideoLoginCalls.push({ platform, clearExisting });
    if (clearExisting) {
      this.mockVideoAccounts[platform] = {
        platform,
        signedIn: false,
        displayName: null,
        handle: null,
        avatarUrl: null,
        isVip: false,
        vipLabel: null,
        cookieCount: 0,
        updatedAt: null,
      };
    }
    if (this.mockAutoCompleteVideoLogin) {
      this.emitMockVideoAuthChanged(platform);
    }
  }

  async videoAuthCloseLogin(): Promise<void> {}

  async videoAuthCheckSession(platform: VideoAuthPlatform): Promise<VideoPlatformAccountStatus> {
    return { ...this.mockVideoAccounts[platform] };
  }

  async videoAuthSignOut(platform: VideoAuthPlatform): Promise<VideoPlatformAccountStatus> {
    const signedOut: VideoPlatformAccountStatus = {
      platform,
      signedIn: false,
      displayName: null,
      handle: null,
      avatarUrl: null,
      isVip: false,
      vipLabel: null,
      cookieCount: 0,
      updatedAt: null,
    };
    this.mockVideoAccounts[platform] = signedOut;
    for (const listener of this.videoAuthListeners) {
      listener({ platform, status: signedOut, autoClosed: false });
    }
    return signedOut;
  }

  /** Helper for tests inspecting smart folder evaluation. */
  filterBySmartFolder(rule: SmartFolderRecord['rule']): AssetRecord[] {
    return this.assets.filter((a) => matchesSmartFolderRule(a, rule));
  }
}

let activeTransport: CharkleTransport = isTauriRuntime()
  ? new TauriTransport()
  : new InMemoryMockTransport(false);

export function getTransport(): CharkleTransport {
  return activeTransport;
}

export function setTransport(transport: CharkleTransport): void {
  activeTransport = transport;
}

export interface PermanentDeleteResult {
  deletedIds: string[];
  deletedCount: number;
  skippedNonTrashedIds: string[];
  skippedNonTrashedCount: number;
  notFoundCount: number;
}
