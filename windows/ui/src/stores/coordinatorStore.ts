import { interceptBoardLeave } from './boardNavigation';
import { create } from 'zustand';
import { getTransport } from '../api/transport';
import {
  applyAccentToDocument,
  applyThemeToDocument,
  applyWorkspaceTintToDocument,
  resolveEffectiveTheme,
  type ThemeMode,
} from '../design-system/theme';
import {
  DEFAULT_INSPECTOR_CARD_ORDER,
  DEFAULT_INSPECTOR_EXPANDED_GROUPS,
  DEFAULT_INSPECTOR_GROUP_ORDER,
  DEFAULT_INSPECTOR_HIDDEN_GROUPS,
  persistInspectorExpandedGroups,
  persistInspectorGroupOrder,
  persistInspectorHiddenGroups,
  persistInspectorOpen,
  readStoredInspectorExpandedGroups,
  readStoredInspectorGroupOrder,
  readStoredInspectorHiddenGroups,
  readStoredInspectorOpen,
  type InspectorCardId,
  type InspectorGroupId,
} from './inspectorCategories';
import {
  DEFAULT_INSPECTOR_WIDTH,
  DEFAULT_SIDEBAR_WIDTH,
  INSPECTOR_WIDTH_STORAGE_KEY,
  SIDEBAR_WIDTH_STORAGE_KEY,
  clampInspectorWidth,
  clampSidebarWidth,
} from './sidebarResize';
import {
  DEFAULT_SIDEBAR_SECTION_ORDER,
  normalizeSidebarSectionOrder,
  persistSidebarSectionOrder,
  readStoredSidebarSectionOrder,
  reorderSidebarSectionList,
  type SidebarSectionId,
} from './sidebarSections';
import {
  DEFAULT_GALLERY_LAYOUT_METRICS,
  clampCardColSpan,
  clampCardHeightUnits,
  loadStoredCardFrameOverrides,
  persistCardFrameOverrides,
  type AssetCardFrameOverride,
  type AssetCardFrameOverridesMap,
  type GalleryLayoutMetrics,
} from '../features/gallery/cardFrameOverrides';
import {
  createDefaultQuickLookPreviewPreferences,
  loadQuickLookPreviewPreferences,
  loadVideoDownloadStoragePolicy,
  mergeVideoTechnicalMetadata,
  saveQuickLookPreviewPreferences,
  saveVideoDownloadStoragePolicy,
  type AccentSource,
  type ActiveVideoPlaybackState,
  type AppPreferences,
  type DeduplicationScanScope,
  type GalleryLayoutMode,
  type LocalImportMode,
  type QuickLookAssetFormatKey,
  type QuickLookFormatModeSetting,
  type QuickLookPreviewMode,
  type QuickLookPreviewPreferences,
  type RenameFileWithTitleMode,
  type SettingsTabId,
  type SidebarDestination,
  type VideoDownloadStoragePolicy,
  type VideoTechnicalMetadata,
  type WindowSurfaceState,
  type WorkspaceTintSource,
} from '../types/domain';

export interface ToastItem {
  id: string;
  message: string;
  tone?: 'info' | 'success' | 'warning' | 'error';
  actionLabel?: string;
  onAction?: () => void;
  durationMs?: number;
}

export interface LocalImportPromptChoice {
  action: 'copy' | 'move' | 'link' | 'cancel';
  remember: boolean;
}

export interface LocalImportPromptState {
  movableCount: number;
  linkableCount: number;
  count: number;
  resolve: (choice: LocalImportPromptChoice) => void;
}

export interface QuickLookOriginRect {
  left: number;
  top: number;
  width: number;
  height: number;
}

export interface QuickLookVersionDiffRequest {
  nonce: string;
  mode: 'diff' | 'merge';
  baseAssetId?: string | null;
  targetAssetId?: string | null;
}

/** @deprecated Top Info/Similar tabs are unified into Inspector major categories. */
export type InspectorTab = 'info' | 'similar';

export type MoodboardGeneratorEntry = 'prompt' | 'seedAssets' | 'palette' | 'selection';

export {
  DEFAULT_INSPECTOR_CARD_ORDER,
  DEFAULT_SIDEBAR_SECTION_ORDER,
  type InspectorCardId,
  type InspectorGroupId,
  type SidebarSectionId,
};

export type SettingsTab = SettingsTabId;

export interface GalleryRevealRequest {
  assetId: string;
  sourceBoardId?: string | null;
  sourceBoardTitle?: string | null;
  nonce: number;
}

export interface VideoClipSeekRequest {
  assetId: string;
  clipId: string;
  startSeconds: number;
  endSeconds: number;
  autoplay?: boolean;
  nonce: number;
}

const THEME_STORAGE_KEY = 'charkle.win.theme';
const ACCENT_SOURCE_STORAGE_KEY = 'charkle.win.accentSource';
const WORKSPACE_TINT_SOURCE_STORAGE_KEY = 'charkle.win.workspaceTintSource';
const LAYOUT_STORAGE_KEY = 'charkle.win.layout';
const COMPACT_COLUMNS_STORAGE_KEY = 'charkle.win.compactListColumns';
const RECENT_FOLDERS_STORAGE_KEY = 'charkle.win.recentFolders';
const RECENT_FOLDERS_CAPACITY = 16;
const SCALE_STORAGE_KEY = 'charkle.win.cardScale';
const ONBOARDING_DONE_KEY = 'charkle.win.onboardingDone.v2';
const SIDEBAR_COLLAPSED_KEY = 'charkle.win.sidebarCollapsed';
const INSPECTOR_ORDER_STORAGE_KEY = 'charkle.win.inspectorOrder.v3';
const LEGACY_INSPECTOR_ORDER_STORAGE_KEY = 'charkle.win.inspectorOrder.v2';

const LEGACY_CARD_ID_MAP: Record<string, InspectorCardId> = {
  core: 'previewIdentity',
  location: 'quickActions',
  palette: 'colorsAndTags',
  tags: 'colorsAndTags',
  aiGen: 'aiGeneration',
  exif: 'photoExif',
};

export function normalizeInspectorCardOrder(raw: unknown): InspectorCardId[] {
  const result: InspectorCardId[] = [];
  const seen = new Set<InspectorCardId>();
  if (Array.isArray(raw)) {
    for (const entry of raw) {
      if (typeof entry !== 'string') continue;
      const mapped = (
        DEFAULT_INSPECTOR_CARD_ORDER.includes(entry as InspectorCardId)
          ? entry
          : LEGACY_CARD_ID_MAP[entry]
      ) as InspectorCardId | undefined;
      if (mapped && !seen.has(mapped)) {
        seen.add(mapped);
        result.push(mapped);
      }
    }
  }
  for (const fallback of DEFAULT_INSPECTOR_CARD_ORDER) {
    if (!seen.has(fallback)) {
      seen.add(fallback);
      result.push(fallback);
    }
  }
  return result;
}

export function isInspectorCardOrderCustomized(order: InspectorCardId[]): boolean {
  if (order.length !== DEFAULT_INSPECTOR_CARD_ORDER.length) return true;
  return order.some((id, idx) => DEFAULT_INSPECTOR_CARD_ORDER[idx] !== id);
}

function readStoredInspectorCardOrder(): InspectorCardId[] {
  if (typeof localStorage === 'undefined') return [...DEFAULT_INSPECTOR_CARD_ORDER];
  try {
    const rawV3 = localStorage.getItem(INSPECTOR_ORDER_STORAGE_KEY);
    if (rawV3) {
      return normalizeInspectorCardOrder(JSON.parse(rawV3));
    }
    const rawV2 = localStorage.getItem(LEGACY_INSPECTOR_ORDER_STORAGE_KEY);
    if (rawV2) {
      const migrated = normalizeInspectorCardOrder(JSON.parse(rawV2));
      localStorage.setItem(INSPECTOR_ORDER_STORAGE_KEY, JSON.stringify(migrated));
      return migrated;
    }
  } catch {
    // Ignore malformed localStorage
  }
  return [...DEFAULT_INSPECTOR_CARD_ORDER];
}

function persistInspectorCardOrder(order: InspectorCardId[]): void {
  if (typeof localStorage === 'undefined') return;
  try {
    localStorage.setItem(INSPECTOR_ORDER_STORAGE_KEY, JSON.stringify(order));
  } catch {
    // Ignore quota errors
  }
}

function readOnboardingDone(): boolean {
  if (typeof localStorage === 'undefined') return true;
  return localStorage.getItem(ONBOARDING_DONE_KEY) === '1';
}

function readStoredTheme(): ThemeMode {
  if (typeof localStorage === 'undefined') return 'system';
  const raw = localStorage.getItem(THEME_STORAGE_KEY);
  if (raw === 'light' || raw === 'dark' || raw === 'system') return raw;
  return 'system';
}

function readStoredAccentSource(): AccentSource {
  if (typeof localStorage === 'undefined') return 'studio';
  const raw = localStorage.getItem(ACCENT_SOURCE_STORAGE_KEY);
  return raw === 'windows' ? 'windows' : 'studio';
}

function readStoredWorkspaceTintSource(): WorkspaceTintSource {
  if (typeof localStorage === 'undefined') return 'backdrop';
  const raw = localStorage.getItem(WORKSPACE_TINT_SOURCE_STORAGE_KEY);
  return raw === 'neutral' ? 'neutral' : 'backdrop';
}

function readStoredLayout(): GalleryLayoutMode {
  if (typeof localStorage === 'undefined') return 'verticalMasonry';
  const raw = localStorage.getItem(LAYOUT_STORAGE_KEY);
  if (
    raw === 'verticalMasonry' ||
    raw === 'horizontalJustified' ||
    raw === 'galleryFilmstrip' ||
    raw === 'ringGallery' ||
    raw === 'compactList'
  ) {
    return raw;
  }
  return 'verticalMasonry';
}

function readStoredCompactListColumns(): 1 | 2 {
  if (typeof localStorage === 'undefined') return 2;
  const raw = Number(localStorage.getItem(COMPACT_COLUMNS_STORAGE_KEY));
  return raw === 1 ? 1 : 2;
}

export function normalizeRecentFolderIds(raw: unknown, capacity = RECENT_FOLDERS_CAPACITY): string[] {
  const cap = Math.max(2, capacity);
  const out: string[] = [];
  const seen = new Set<string>();
  if (Array.isArray(raw)) {
    for (const item of raw) {
      if (typeof item !== 'string') continue;
      const clean = item.trim();
      if (!clean || seen.has(clean)) continue;
      seen.add(clean);
      out.push(clean);
      if (out.length >= cap) break;
    }
  }
  return out;
}

export function recordRecentFolderVisit(
  history: readonly string[],
  folderId: string,
  capacity = RECENT_FOLDERS_CAPACITY,
): string[] {
  const clean = folderId.trim();
  if (!clean) return [...history];
  if (history[0] === clean) return [...history];
  const cap = Math.max(2, capacity);
  return [clean, ...history.filter((id) => id !== clean)].slice(0, cap);
}

/**
 * Resolves the target folder for `Ctrl+Tab`:
 * - When currently inside `activeFolderId`, returns the other most recently opened valid folder.
 * - When outside folders (`activeFolderId === null`), returns the most recently opened valid folder.
 */
export function resolveNextRecentFolderTarget(
  history: readonly string[],
  activeFolderId: string | null,
  validFolderIds: ReadonlySet<string>,
): string | null {
  const validHistory = history.filter((id) => validFolderIds.has(id));
  if (activeFolderId) {
    return validHistory.find((id) => id !== activeFolderId) ?? null;
  }
  return validHistory[0] ?? null;
}

function readStoredRecentFolderIds(): string[] {
  if (typeof localStorage === 'undefined') return [];
  try {
    const raw = localStorage.getItem(RECENT_FOLDERS_STORAGE_KEY);
    if (!raw) return [];
    return normalizeRecentFolderIds(JSON.parse(raw));
  } catch {
    return [];
  }
}

function persistRecentFolderIds(ids: readonly string[]): void {
  if (typeof localStorage === 'undefined') return;
  try {
    localStorage.setItem(RECENT_FOLDERS_STORAGE_KEY, JSON.stringify(ids));
  } catch {
    // Ignore quota errors
  }
}

function readStoredScale(): number {
  if (typeof localStorage === 'undefined') return 236;
  const raw = Number(localStorage.getItem(SCALE_STORAGE_KEY));
  if (Number.isFinite(raw) && raw >= 130 && raw <= 420) return raw;
  return 236;
}

function readStoredSidebarCollapsed(): boolean {
  if (typeof localStorage === 'undefined') return false;
  return localStorage.getItem(SIDEBAR_COLLAPSED_KEY) === '1';
}

function readStoredSidebarWidth(): number {
  if (typeof localStorage === 'undefined') return DEFAULT_SIDEBAR_WIDTH;
  const raw = Number(localStorage.getItem(SIDEBAR_WIDTH_STORAGE_KEY));
  if (!Number.isFinite(raw) || raw <= 0) return DEFAULT_SIDEBAR_WIDTH;
  return clampSidebarWidth(raw);
}

function readStoredInspectorWidth(): number {
  if (typeof localStorage === 'undefined') return DEFAULT_INSPECTOR_WIDTH;
  const raw = Number(localStorage.getItem(INSPECTOR_WIDTH_STORAGE_KEY));
  if (!Number.isFinite(raw) || raw <= 0) return DEFAULT_INSPECTOR_WIDTH;
  return clampInspectorWidth(raw);
}

function persistSidebarWidth(width: number): void {
  if (typeof localStorage === 'undefined') return;
  try {
    localStorage.setItem(SIDEBAR_WIDTH_STORAGE_KEY, String(Math.round(width)));
  } catch {
    // Ignore quota errors
  }
}

function persistInspectorWidth(width: number): void {
  if (typeof localStorage === 'undefined') return;
  try {
    localStorage.setItem(INSPECTOR_WIDTH_STORAGE_KEY, String(Math.round(width)));
  } catch {
    // Ignore quota errors
  }
}

export interface CoordinatorState {
  themeMode: ThemeMode;
  accentSource: AccentSource;
  workspaceTintSource: WorkspaceTintSource;
  surfaceState: WindowSurfaceState | null;
  windowMaximized: boolean;
  sidebarOpen: boolean;
  sidebarCollapsed: boolean;
  sidebarWidth: number;
  sidebarSectionOrder: SidebarSectionId[];
  sidebarExpandedFolderIds: string[];
  hasSeededSidebarExpandedFolders: boolean;
  recentFolderIds: string[];
  searchFocusNonce: number;
  inspectorOpen: boolean;
  inspectorWidth: number;
  inspectorTab: InspectorTab;
  isResizingPane: 'sidebar' | 'inspector' | null;
  inspectorCardOrder: InspectorCardId[];
  inspectorGroupOrder: InspectorGroupId[];
  inspectorExpandedGroups: InspectorGroupId[];
  inspectorHiddenGroups: InspectorGroupId[];
  visualFilterBarOpen: boolean;
  layoutMode: GalleryLayoutMode;
  compactListColumns: 1 | 2;
  cardScale: number;
  assetCardFrameOverrides: AssetCardFrameOverridesMap;
  galleryLayoutMetrics: GalleryLayoutMetrics;
  resizingAssetCardId: string | null;
  destination: SidebarDestination;
  selectedAssetIds: string[];
  lastSelectedAssetId: string | null;
  quickLookAssetId: string | null;
  quickLookOriginRect: QuickLookOriginRect | null;
  quickLookVersionDiffRequest: QuickLookVersionDiffRequest | null;
  quickLookPreviewPrefs: QuickLookPreviewPreferences;
  videoDownloadStoragePolicy: VideoDownloadStoragePolicy;
  pendingVideoClipSeek: VideoClipSeekRequest | null;
  activeVideoPlayback: ActiveVideoPlaybackState | null;
  streamVideoMetadataByUrl: Record<string, VideoTechnicalMetadata>;
  cachedVideoMetadataByAssetId: Record<string, VideoTechnicalMetadata>;
  pendingGalleryReveal: GalleryRevealRequest | null;
  jumpOpen: boolean;
  captureOpen: boolean;
  settingsOpen: boolean;
  settingsTab: SettingsTabId;
  onboardingOpen: boolean;
  onboardingDone: boolean;
  onboardingStep: number;
  onboardingRunId: number;
  resumeOnboardingOnSettingsClose: boolean;
  moodboardGeneratorOpen: boolean;
  moodboardGeneratorEntry: MoodboardGeneratorEntry;
  dedupOpen: boolean;
  dedupInitialScope: DeduplicationScanScope;
  activeMoodboardId: string | null;
  destinationClearSearchNonce: number;
  localImportMode: LocalImportMode;
  renameFileWithTitle: RenameFileWithTitleMode;
  autostartSilent: boolean;
  appPreferencesLoaded: boolean;
  localImportPrompt: LocalImportPromptState | null;
  toasts: ToastItem[];

  setThemeMode: (mode: ThemeMode) => Promise<void>;
  setAccentSource: (source: AccentSource) => void;
  setWorkspaceTintSource: (source: WorkspaceTintSource) => void;
  applySurfaceState: (surface: WindowSurfaceState) => void;
  syncWindowChrome: () => Promise<void>;
  setSidebarOpen: (open: boolean) => void;
  toggleSidebar: () => void;
  setSidebarCollapsed: (collapsed: boolean) => void;
  toggleSidebarCollapsed: () => void;
  setSidebarWidth: (width: number) => void;
  commitSidebarWidth: (width?: number) => void;
  resetSidebarWidth: () => void;
  setSidebarSectionOrder: (order: readonly SidebarSectionId[]) => void;
  moveSidebarSection: (dragged: SidebarSectionId, target: SidebarSectionId) => void;
  moveSidebarSectionToTop: (id: SidebarSectionId) => void;
  moveSidebarSectionToBottom: (id: SidebarSectionId) => void;
  stepSidebarSection: (
    id: SidebarSectionId,
    delta: number,
    visibleIds: readonly SidebarSectionId[],
  ) => void;
  resetSidebarSectionOrder: () => void;
  toggleSidebarExpandedFolder: (folderId: string) => void;
  ensureSidebarExpandedFolders: (folderIds: readonly string[]) => void;
  seedSidebarExpandedFolders: (folderIds: readonly string[]) => void;
  recordFolderVisit: (folderId: string) => void;
  nextRecentFolderTarget: (validFolderIds: ReadonlySet<string>) => string | null;
  requestSearchFocus: () => void;
  setInspectorOpen: (open: boolean) => void;
  toggleInspector: () => void;
  setInspectorWidth: (width: number) => void;
  commitInspectorWidth: (width?: number) => void;
  resetInspectorWidth: () => void;
  setResizingPane: (pane: 'sidebar' | 'inspector' | null) => void;
  setWindowMaximized: (maximized: boolean) => void;
  setInspectorTab: (tab: InspectorTab) => void;
  setInspectorGroupExpanded: (id: InspectorGroupId, expanded: boolean) => void;
  toggleInspectorGroup: (id: InspectorGroupId) => void;
  setAllInspectorGroupsExpanded: (expanded: boolean) => void;
  resetInspectorExpandedGroups: () => void;
  setInspectorGroupHidden: (id: InspectorGroupId, hidden: boolean) => void;
  toggleInspectorGroupHidden: (id: InspectorGroupId) => void;
  showAllInspectorGroups: () => void;
  moveInspectorGroup: (dragged: InspectorGroupId, target: InspectorGroupId) => void;
  moveInspectorGroupToTop: (id: InspectorGroupId) => void;
  moveInspectorGroupToBottom: (id: InspectorGroupId) => void;
  stepInspectorGroup: (id: InspectorGroupId, delta: number, visibleIds: InspectorGroupId[]) => void;
  resetInspectorGroupOrder: () => void;
  resetInspectorGroupLayout: () => void;
  moveInspectorCard: (dragged: InspectorCardId, target: InspectorCardId) => void;
  moveInspectorCardToTop: (id: InspectorCardId) => void;
  moveInspectorCardToBottom: (id: InspectorCardId) => void;
  stepInspectorCard: (id: InspectorCardId, delta: number, visibleIds: InspectorCardId[]) => void;
  resetInspectorCardOrder: () => void;
  setVisualFilterBarOpen: (open: boolean) => void;
  toggleVisualFilterBar: () => void;
  setLayoutMode: (mode: GalleryLayoutMode) => void;
  setCompactListColumns: (columns: 1 | 2) => void;
  setCardScale: (scale: number) => void;
  setAssetCardFrameOverride: (assetId: string, override: AssetCardFrameOverride) => void;
  commitAssetCardFrameOverride: (assetId: string, override?: AssetCardFrameOverride) => void;
  resetAssetCardFrameOverride: (assetId: string) => void;
  resetAllAssetCardFrameOverrides: () => void;
  restoreAssetCardFrameOverrides: (overrides: AssetCardFrameOverridesMap) => void;
  pruneAssetCardFrameOverrides: (removedIds: readonly string[]) => void;
  setGalleryLayoutMetrics: (metrics: GalleryLayoutMetrics) => void;
  setResizingAssetCardId: (assetId: string | null) => void;
  setDestination: (
    dest: SidebarDestination,
    opts?: { preserveSelection?: boolean; preserveSearch?: boolean },
  ) => void;
  selectAsset: (
    id: string,
    orderedIds: string[],
    opts?: { multi?: boolean; range?: boolean },
  ) => void;
  setSelection: (ids: string[], lastId?: string | null) => void;
  clearSelection: () => void;
  openQuickLook: (id: string, originRect?: QuickLookOriginRect | null) => void;
  openQuickLookInDiff: (input: {
    assetId: string;
    baseAssetId?: string | null;
    targetAssetId?: string | null;
    mode?: 'diff' | 'merge';
    originRect?: QuickLookOriginRect | null;
  }) => void;
  clearQuickLookVersionDiffRequest: () => void;
  closeQuickLook: () => void;
  setQuickLookGlobalMode: (mode: QuickLookPreviewMode) => void;
  setQuickLookFormatMode: (
    format: QuickLookAssetFormatKey,
    mode: QuickLookFormatModeSetting,
  ) => void;
  setQuickLookAutoPlayVideo: (enabled: boolean) => void;
  resetQuickLookPreviewPrefs: () => void;
  setVideoDownloadStoragePolicy: (policy: VideoDownloadStoragePolicy) => void;
  requestVideoClipSeek: (req: Omit<VideoClipSeekRequest, 'nonce'>) => void;
  clearPendingVideoClipSeek: () => void;
  setActiveVideoPlayback: (state: ActiveVideoPlaybackState | null) => void;
  clearActiveVideoPlayback: (assetId?: string) => void;
  recordStreamVideoMetadata: (streamUrl: string, metadata: VideoTechnicalMetadata) => void;
  requestGalleryReveal: (req: Omit<GalleryRevealRequest, 'nonce'>) => void;
  clearPendingGalleryReveal: () => void;
  setJumpOpen: (open: boolean) => void;
  setCaptureOpen: (open: boolean) => void;
  openSettings: (tab?: SettingsTabId) => void;
  openSettingsFromOnboarding: (tab: SettingsTabId) => void;
  closeSettings: () => void;
  setSettingsTab: (tab: SettingsTabId) => void;
  openOnboarding: () => void;
  setOnboardingOpen: (open: boolean) => void;
  setOnboardingStep: (step: number) => void;
  completeOnboarding: () => void;
  setMoodboardGeneratorOpen: (open: boolean) => void;
  openMoodboardGenerator: (entry?: MoodboardGeneratorEntry) => void;
  openDeduplication: (scope?: DeduplicationScanScope) => void;
  closeDeduplication: () => void;
  setActiveMoodboardId: (id: string | null) => void;
  loadAppPreferences: () => Promise<AppPreferences>;
  setLocalImportMode: (mode: LocalImportMode) => Promise<void>;
  setRenameFileWithTitle: (mode: RenameFileWithTitleMode) => Promise<void>;
  setAutostartSilent: (enabled: boolean) => Promise<void>;
  applyAppPreferencesFromEvent: (prefs: AppPreferences) => void;
  promptLocalImportMode: (count: number, movableCount: number, linkableCount: number) => Promise<LocalImportPromptChoice>;
  resolveLocalImportPrompt: (choice: LocalImportPromptChoice) => void;
  pushToast: (toast: Omit<ToastItem, 'id'>) => string;
  dismissToast: (id: string) => void;
}

let toastSeq = 0;
let revealSeq = 0;
let clipSeekSeq = 0;
let onboardingRunSeq = 0;

export const useCoordinatorStore = create<CoordinatorState>((set, get) => ({
  themeMode: readStoredTheme(),
  accentSource: readStoredAccentSource(),
  workspaceTintSource: readStoredWorkspaceTintSource(),
  surfaceState: null,
  windowMaximized: false,
  sidebarOpen: true,
  sidebarCollapsed: readStoredSidebarCollapsed(),
  sidebarWidth: readStoredSidebarWidth(),
  sidebarSectionOrder: readStoredSidebarSectionOrder(),
  sidebarExpandedFolderIds: [],
  hasSeededSidebarExpandedFolders: false,
  recentFolderIds: readStoredRecentFolderIds(),
  searchFocusNonce: 0,
  inspectorOpen: readStoredInspectorOpen(),
  inspectorWidth: readStoredInspectorWidth(),
  inspectorTab: 'info',
  isResizingPane: null,
  inspectorCardOrder: readStoredInspectorCardOrder(),
  inspectorGroupOrder: readStoredInspectorGroupOrder(),
  inspectorExpandedGroups: readStoredInspectorExpandedGroups(),
  inspectorHiddenGroups: readStoredInspectorHiddenGroups(),
  visualFilterBarOpen: false,
  layoutMode: readStoredLayout(),
  compactListColumns: readStoredCompactListColumns(),
  cardScale: readStoredScale(),
  assetCardFrameOverrides: loadStoredCardFrameOverrides(),
  galleryLayoutMetrics: DEFAULT_GALLERY_LAYOUT_METRICS,
  resizingAssetCardId: null,
  destination: { type: 'allItems' },
  selectedAssetIds: [],
  lastSelectedAssetId: null,
  quickLookAssetId: null,
  quickLookOriginRect: null,
  quickLookVersionDiffRequest: null,
  quickLookPreviewPrefs: loadQuickLookPreviewPreferences(),
  videoDownloadStoragePolicy: loadVideoDownloadStoragePolicy(),
  pendingVideoClipSeek: null,
  activeVideoPlayback: null,
  streamVideoMetadataByUrl: {},
  cachedVideoMetadataByAssetId: {},
  pendingGalleryReveal: null,
  jumpOpen: false,
  captureOpen: false,
  settingsOpen: false,
  settingsTab: 'general',
  onboardingOpen: false,
  onboardingDone: readOnboardingDone(),
  onboardingStep: 0,
  onboardingRunId: 0,
  resumeOnboardingOnSettingsClose: false,
  moodboardGeneratorOpen: false,
  moodboardGeneratorEntry: 'prompt',
  dedupOpen: false,
  dedupInitialScope: { type: 'allActive' },
  activeMoodboardId: null,
  destinationClearSearchNonce: 0,
  localImportMode: 'ask',
  renameFileWithTitle: 'ask',
  autostartSilent: true,
  appPreferencesLoaded: false,
  localImportPrompt: null,
  toasts: [],

  async setThemeMode(mode) {
    set({ themeMode: mode });
    if (typeof localStorage !== 'undefined') {
      localStorage.setItem(THEME_STORAGE_KEY, mode);
    }
    const effective = applyThemeToDocument(mode);
    const isDark = effective === 'dark';
    const currentSurface = get().surfaceState;
    applyAccentToDocument(get().accentSource, currentSurface?.systemAccentHex, isDark);
    applyWorkspaceTintToDocument(
      get().workspaceTintSource,
      currentSurface?.desktopBackdropHex,
      currentSurface?.systemAccentHex,
      isDark,
    );
    try {
      const surface = await getTransport().setWindowTheme(isDark);
      set({ surfaceState: surface });
      if (typeof document !== 'undefined') {
        document.documentElement.dataset.backdrop = surface.backdrop;
        document.documentElement.dataset.animations = surface.animationsEnabled
          ? 'enabled'
          : 'disabled';
      }
      applyAccentToDocument(get().accentSource, surface.systemAccentHex, isDark);
      applyWorkspaceTintToDocument(
        get().workspaceTintSource,
        surface.desktopBackdropHex,
        surface.systemAccentHex,
        isDark,
      );
    } catch {
      if (typeof document !== 'undefined') {
        document.documentElement.dataset.backdrop = 'solidFallback';
      }
      const fallbackSurface = get().surfaceState;
      applyAccentToDocument(get().accentSource, fallbackSurface?.systemAccentHex, isDark);
      applyWorkspaceTintToDocument(
        get().workspaceTintSource,
        fallbackSurface?.desktopBackdropHex,
        fallbackSurface?.systemAccentHex,
        isDark,
      );
    }
  },

  setAccentSource(source) {
    set({ accentSource: source });
    if (typeof localStorage !== 'undefined') {
      localStorage.setItem(ACCENT_SOURCE_STORAGE_KEY, source);
    }
    const mode = get().themeMode;
    const surface = get().surfaceState;
    const isDark =
      mode === 'system'
        ? (surface?.isDark ?? resolveEffectiveTheme(mode) === 'dark')
        : mode === 'dark';
    applyAccentToDocument(source, surface?.systemAccentHex, isDark);
  },

  setWorkspaceTintSource(source) {
    set({ workspaceTintSource: source });
    if (typeof localStorage !== 'undefined') {
      localStorage.setItem(WORKSPACE_TINT_SOURCE_STORAGE_KEY, source);
    }
    const mode = get().themeMode;
    const surface = get().surfaceState;
    const isDark =
      mode === 'system'
        ? (surface?.isDark ?? resolveEffectiveTheme(mode) === 'dark')
        : mode === 'dark';
    applyWorkspaceTintToDocument(
      source,
      surface?.desktopBackdropHex,
      surface?.systemAccentHex,
      isDark,
    );
  },

  applySurfaceState(surface) {
    set({ surfaceState: surface });
    const mode = get().themeMode;
    const isDark = mode === 'system' ? surface.isDark : mode === 'dark';
    if (typeof document !== 'undefined') {
      const root = document.documentElement;
      root.dataset.backdrop = surface.backdrop;
      root.dataset.animations = surface.animationsEnabled ? 'enabled' : 'disabled';
      if (mode === 'system') {
        root.dataset.theme = isDark ? 'dark' : 'light';
        root.classList.toggle('dark', isDark);
        const favicon = document.querySelector<HTMLLinkElement>('link[rel="icon"]');
        if (favicon) {
          favicon.href = isDark ? '/app-icons/Charkle-Dark.svg' : '/app-icons/Charkle-Light.svg';
        }
      }
    }
    applyAccentToDocument(get().accentSource, surface.systemAccentHex, isDark);
    applyWorkspaceTintToDocument(
      get().workspaceTintSource,
      surface.desktopBackdropHex,
      surface.systemAccentHex,
      isDark,
    );
  },

  async syncWindowChrome() {
    const mode = get().themeMode;
    const effective = applyThemeToDocument(mode);
    const isDark = effective === 'dark';
    const currentSurface = get().surfaceState;
    applyAccentToDocument(get().accentSource, currentSurface?.systemAccentHex, isDark);
    applyWorkspaceTintToDocument(
      get().workspaceTintSource,
      currentSurface?.desktopBackdropHex,
      currentSurface?.systemAccentHex,
      isDark,
    );
    try {
      const surface = await getTransport().setWindowTheme(isDark);
      set({ surfaceState: surface });
      if (typeof document !== 'undefined') {
        document.documentElement.dataset.backdrop = surface.backdrop;
        document.documentElement.dataset.animations = surface.animationsEnabled
          ? 'enabled'
          : 'disabled';
      }
      applyAccentToDocument(get().accentSource, surface.systemAccentHex, isDark);
      applyWorkspaceTintToDocument(
        get().workspaceTintSource,
        surface.desktopBackdropHex,
        surface.systemAccentHex,
        isDark,
      );
    } catch {
      if (typeof document !== 'undefined') {
        document.documentElement.dataset.backdrop = 'solidFallback';
      }
      const fallbackSurface = get().surfaceState;
      applyAccentToDocument(get().accentSource, fallbackSurface?.systemAccentHex, isDark);
      applyWorkspaceTintToDocument(
        get().workspaceTintSource,
        fallbackSurface?.desktopBackdropHex,
        fallbackSurface?.systemAccentHex,
        isDark,
      );
    }
  },

  setSidebarOpen(open) {
    set({ sidebarOpen: open });
  },

  toggleSidebar() {
    set((s) => ({ sidebarOpen: !s.sidebarOpen }));
  },

  setSidebarCollapsed(collapsed) {
    set({ sidebarCollapsed: collapsed });
    if (typeof localStorage !== 'undefined') {
      localStorage.setItem(SIDEBAR_COLLAPSED_KEY, collapsed ? '1' : '0');
    }
  },

  toggleSidebarCollapsed() {
    const next = !get().sidebarCollapsed;
    get().setSidebarCollapsed(next);
  },

  setSidebarWidth(width) {
    set({ sidebarWidth: clampSidebarWidth(width) });
  },

  commitSidebarWidth(width) {
    const next = clampSidebarWidth(width ?? get().sidebarWidth);
    set({ sidebarWidth: next });
    persistSidebarWidth(next);
  },

  resetSidebarWidth() {
    set({ sidebarWidth: DEFAULT_SIDEBAR_WIDTH });
    persistSidebarWidth(DEFAULT_SIDEBAR_WIDTH);
  },

  setSidebarSectionOrder(order) {
    const normalized = normalizeSidebarSectionOrder(order);
    persistSidebarSectionOrder(normalized);
    set({ sidebarSectionOrder: normalized });
  },

  moveSidebarSection(dragged, target) {
    if (dragged === target) return;
    const current = get().sidebarSectionOrder;
    const next = reorderSidebarSectionList(current, dragged, target);
    if (next.every((id, idx) => id === current[idx])) return;
    persistSidebarSectionOrder(next);
    set({ sidebarSectionOrder: next });
  },

  moveSidebarSectionToTop(id) {
    const current = get().sidebarSectionOrder;
    const idx = current.indexOf(id);
    if (idx <= 0) return;
    const next = [...current];
    const [item] = next.splice(idx, 1);
    next.unshift(item);
    persistSidebarSectionOrder(next);
    set({ sidebarSectionOrder: next });
  },

  moveSidebarSectionToBottom(id) {
    const current = get().sidebarSectionOrder;
    const idx = current.indexOf(id);
    if (idx === -1 || idx === current.length - 1) return;
    const next = [...current];
    const [item] = next.splice(idx, 1);
    next.push(item);
    persistSidebarSectionOrder(next);
    set({ sidebarSectionOrder: next });
  },

  stepSidebarSection(id, delta, visibleIds) {
    if (delta === 0) return;
    const visIdx = visibleIds.indexOf(id);
    if (visIdx === -1) return;
    const targetVisIdx = visIdx + (delta > 0 ? 1 : -1);
    if (targetVisIdx < 0 || targetVisIdx >= visibleIds.length) return;
    get().moveSidebarSection(id, visibleIds[targetVisIdx]);
  },

  resetSidebarSectionOrder() {
    const next = [...DEFAULT_SIDEBAR_SECTION_ORDER];
    persistSidebarSectionOrder(next);
    set({ sidebarSectionOrder: next });
  },

  toggleSidebarExpandedFolder(folderId) {
    if (!folderId) return;
    set((s) => {
      const exists = s.sidebarExpandedFolderIds.includes(folderId);
      return {
        sidebarExpandedFolderIds: exists
          ? s.sidebarExpandedFolderIds.filter((id) => id !== folderId)
          : [...s.sidebarExpandedFolderIds, folderId],
      };
    });
  },

  ensureSidebarExpandedFolders(folderIds) {
    if (folderIds.length === 0) return;
    set((s) => {
      const existing = new Set(s.sidebarExpandedFolderIds);
      let changed = false;
      const next = [...s.sidebarExpandedFolderIds];
      for (const id of folderIds) {
        if (id && !existing.has(id)) {
          existing.add(id);
          next.push(id);
          changed = true;
        }
      }
      return changed ? { sidebarExpandedFolderIds: next } : s;
    });
  },

  seedSidebarExpandedFolders(folderIds) {
    if (get().hasSeededSidebarExpandedFolders) return;
    set((s) => {
      const merged = Array.from(new Set([...s.sidebarExpandedFolderIds, ...folderIds]));
      return {
        hasSeededSidebarExpandedFolders: true,
        sidebarExpandedFolderIds: merged,
      };
    });
  },

  recordFolderVisit(folderId) {
    const current = get().recentFolderIds;
    const next = recordRecentFolderVisit(current, folderId);
    if (next.length === current.length && next.every((id, idx) => id === current[idx])) {
      return;
    }
    persistRecentFolderIds(next);
    set({ recentFolderIds: next });
  },

  nextRecentFolderTarget(validFolderIds) {
    const dest = get().destination;
    const activeFolderId = dest.type === 'folder' ? dest.id : null;
    return resolveNextRecentFolderTarget(get().recentFolderIds, activeFolderId, validFolderIds);
  },

  requestSearchFocus() {
    set((state) => ({ searchFocusNonce: state.searchFocusNonce + 1 }));
  },

  setInspectorOpen(open) {
    set({ inspectorOpen: open });
    persistInspectorOpen(open);
  },

  toggleInspector() {
    const next = !get().inspectorOpen;
    set({ inspectorOpen: next });
    persistInspectorOpen(next);
  },

  setInspectorWidth(width) {
    set({ inspectorWidth: clampInspectorWidth(width) });
  },

  commitInspectorWidth(width) {
    const next = clampInspectorWidth(width ?? get().inspectorWidth);
    set({ inspectorWidth: next });
    persistInspectorWidth(next);
  },

  resetInspectorWidth() {
    set({ inspectorWidth: DEFAULT_INSPECTOR_WIDTH });
    persistInspectorWidth(DEFAULT_INSPECTOR_WIDTH);
  },

  setResizingPane(pane) {
    set({ isResizingPane: pane });
  },

  setWindowMaximized(maximized) {
    set({ windowMaximized: maximized });
  },

  setInspectorTab(tab) {
    set({ inspectorTab: tab });
  },

  setInspectorGroupExpanded(id, expanded) {
    const current = get().inspectorExpandedGroups;
    const exists = current.includes(id);
    if (expanded === exists) return;
    const next = expanded ? [...current, id] : current.filter((item) => item !== id);
    persistInspectorExpandedGroups(next);
    set({ inspectorExpandedGroups: next });
  },

  toggleInspectorGroup(id) {
    const expanded = !get().inspectorExpandedGroups.includes(id);
    get().setInspectorGroupExpanded(id, expanded);
  },

  setAllInspectorGroupsExpanded(expanded) {
    const next = expanded ? [...DEFAULT_INSPECTOR_GROUP_ORDER] : [];
    persistInspectorExpandedGroups(next);
    set({ inspectorExpandedGroups: next });
  },

  resetInspectorExpandedGroups() {
    const next = [...DEFAULT_INSPECTOR_EXPANDED_GROUPS];
    persistInspectorExpandedGroups(next);
    set({ inspectorExpandedGroups: next });
  },

  setInspectorGroupHidden(id, hidden) {
    const current = get().inspectorHiddenGroups;
    const exists = current.includes(id);
    if (hidden === exists) return;
    const next = hidden ? [...current, id] : current.filter((item) => item !== id);
    persistInspectorHiddenGroups(next);
    set({ inspectorHiddenGroups: next });
  },

  toggleInspectorGroupHidden(id) {
    const hidden = !get().inspectorHiddenGroups.includes(id);
    get().setInspectorGroupHidden(id, hidden);
  },

  showAllInspectorGroups() {
    const next = [...DEFAULT_INSPECTOR_HIDDEN_GROUPS];
    persistInspectorHiddenGroups(next);
    set({ inspectorHiddenGroups: next });
  },

  moveInspectorGroup(dragged, target) {
    if (dragged === target) return;
    const current = get().inspectorGroupOrder;
    const fromIdx = current.indexOf(dragged);
    const toIdx = current.indexOf(target);
    if (fromIdx === -1 || toIdx === -1) return;
    const next = [...current];
    const [item] = next.splice(fromIdx, 1);
    next.splice(toIdx, 0, item);
    persistInspectorGroupOrder(next);
    set({ inspectorGroupOrder: next });
  },

  moveInspectorGroupToTop(id) {
    const current = get().inspectorGroupOrder;
    const idx = current.indexOf(id);
    if (idx <= 0) return;
    const next = [...current];
    const [item] = next.splice(idx, 1);
    next.unshift(item);
    persistInspectorGroupOrder(next);
    set({ inspectorGroupOrder: next });
  },

  moveInspectorGroupToBottom(id) {
    const current = get().inspectorGroupOrder;
    const idx = current.indexOf(id);
    if (idx === -1 || idx === current.length - 1) return;
    const next = [...current];
    const [item] = next.splice(idx, 1);
    next.push(item);
    persistInspectorGroupOrder(next);
    set({ inspectorGroupOrder: next });
  },

  stepInspectorGroup(id, delta, visibleIds) {
    if (delta === 0) return;
    const visIdx = visibleIds.indexOf(id);
    if (visIdx === -1) return;
    const targetVisIdx = visIdx + (delta > 0 ? 1 : -1);
    if (targetVisIdx < 0 || targetVisIdx >= visibleIds.length) return;
    get().moveInspectorGroup(id, visibleIds[targetVisIdx]);
  },

  resetInspectorGroupOrder() {
    const next = [...DEFAULT_INSPECTOR_GROUP_ORDER];
    persistInspectorGroupOrder(next);
    set({ inspectorGroupOrder: next });
  },

  resetInspectorGroupLayout() {
    const nextOrder = [...DEFAULT_INSPECTOR_GROUP_ORDER];
    const nextExpanded = [...DEFAULT_INSPECTOR_EXPANDED_GROUPS];
    const nextHidden = [...DEFAULT_INSPECTOR_HIDDEN_GROUPS];
    persistInspectorGroupOrder(nextOrder);
    persistInspectorExpandedGroups(nextExpanded);
    persistInspectorHiddenGroups(nextHidden);
    set({
      inspectorGroupOrder: nextOrder,
      inspectorExpandedGroups: nextExpanded,
      inspectorHiddenGroups: nextHidden,
    });
  },

  moveInspectorCard(dragged, target) {
    if (dragged === target) return;
    const current = get().inspectorCardOrder;
    const fromIdx = current.indexOf(dragged);
    const toIdx = current.indexOf(target);
    if (fromIdx === -1 || toIdx === -1) return;
    const next = [...current];
    const [item] = next.splice(fromIdx, 1);
    next.splice(toIdx, 0, item);
    persistInspectorCardOrder(next);
    set({ inspectorCardOrder: next });
  },

  moveInspectorCardToTop(id) {
    const current = get().inspectorCardOrder;
    const idx = current.indexOf(id);
    if (idx <= 0) return;
    const next = [...current];
    const [item] = next.splice(idx, 1);
    next.unshift(item);
    persistInspectorCardOrder(next);
    set({ inspectorCardOrder: next });
  },

  moveInspectorCardToBottom(id) {
    const current = get().inspectorCardOrder;
    const idx = current.indexOf(id);
    if (idx === -1 || idx === current.length - 1) return;
    const next = [...current];
    const [item] = next.splice(idx, 1);
    next.push(item);
    persistInspectorCardOrder(next);
    set({ inspectorCardOrder: next });
  },

  stepInspectorCard(id, delta, visibleIds) {
    if (delta === 0) return;
    const visIdx = visibleIds.indexOf(id);
    if (visIdx === -1) return;
    const targetVisIdx = visIdx + (delta > 0 ? 1 : -1);
    if (targetVisIdx < 0 || targetVisIdx >= visibleIds.length) return;
    get().moveInspectorCard(id, visibleIds[targetVisIdx]);
  },

  resetInspectorCardOrder() {
    const next = [...DEFAULT_INSPECTOR_CARD_ORDER];
    persistInspectorCardOrder(next);
    set({ inspectorCardOrder: next });
  },

  setVisualFilterBarOpen(open) {
    set({ visualFilterBarOpen: open });
  },

  toggleVisualFilterBar() {
    set((s) => ({ visualFilterBarOpen: !s.visualFilterBarOpen }));
  },

  setLayoutMode(mode) {
    set({ layoutMode: mode });
    if (typeof localStorage !== 'undefined') {
      localStorage.setItem(LAYOUT_STORAGE_KEY, mode);
    }
  },

  setCompactListColumns(columns) {
    const normalized: 1 | 2 = columns === 1 ? 1 : 2;
    if (get().compactListColumns === normalized) return;
    set({ compactListColumns: normalized });
    if (typeof localStorage !== 'undefined') {
      try {
        localStorage.setItem(COMPACT_COLUMNS_STORAGE_KEY, String(normalized));
      } catch {
        // Ignore quota errors
      }
    }
  },

  setCardScale(scale) {
    const clamped = Math.max(130, Math.min(420, Math.round(scale)));
    if (get().cardScale === clamped) return;
    set({ cardScale: clamped });
    if (typeof localStorage !== 'undefined') {
      localStorage.setItem(SCALE_STORAGE_KEY, String(clamped));
    }
  },

  setAssetCardFrameOverride(assetId, override) {
    if (!assetId) return;
    const normalized: AssetCardFrameOverride = {
      colSpan: clampCardColSpan(override.colSpan),
      heightUnits: clampCardHeightUnits(override.heightUnits),
    };
    const prev = get().assetCardFrameOverrides[assetId];
    if (
      prev &&
      prev.colSpan === normalized.colSpan &&
      Math.abs(prev.heightUnits - normalized.heightUnits) < 0.0005
    ) {
      return;
    }
    set((s) => ({
      assetCardFrameOverrides: {
        ...s.assetCardFrameOverrides,
        [assetId]: normalized,
      },
    }));
  },

  commitAssetCardFrameOverride(assetId, override) {
    if (!assetId) return;
    if (override) {
      const normalized: AssetCardFrameOverride = {
        colSpan: clampCardColSpan(override.colSpan),
        heightUnits: clampCardHeightUnits(override.heightUnits),
      };
      const next = {
        ...get().assetCardFrameOverrides,
        [assetId]: normalized,
      };
      set({ assetCardFrameOverrides: next });
      persistCardFrameOverrides(next);
      return;
    }
    persistCardFrameOverrides(get().assetCardFrameOverrides);
  },

  resetAssetCardFrameOverride(assetId) {
    if (!assetId) return;
    const current = get().assetCardFrameOverrides;
    if (!(assetId in current)) return;
    const next = { ...current };
    delete next[assetId];
    set({ assetCardFrameOverrides: next });
    persistCardFrameOverrides(next);
  },

  resetAllAssetCardFrameOverrides() {
    if (Object.keys(get().assetCardFrameOverrides).length === 0) return;
    set({ assetCardFrameOverrides: {} });
    persistCardFrameOverrides({});
  },

  restoreAssetCardFrameOverrides(overrides) {
    const next: AssetCardFrameOverridesMap = {};
    for (const [assetId, value] of Object.entries(overrides)) {
      if (!assetId.trim()) continue;
      next[assetId] = {
        colSpan: clampCardColSpan(value.colSpan),
        heightUnits: clampCardHeightUnits(value.heightUnits),
      };
    }
    set({ assetCardFrameOverrides: next });
    persistCardFrameOverrides(next);
  },

  pruneAssetCardFrameOverrides(removedIds) {
    if (removedIds.length === 0) return;
    const current = get().assetCardFrameOverrides;
    let changed = false;
    const next: AssetCardFrameOverridesMap = { ...current };
    for (const id of removedIds) {
      if (id in next) {
        delete next[id];
        changed = true;
      }
    }
    if (!changed) return;
    set({ assetCardFrameOverrides: next });
    persistCardFrameOverrides(next);
  },

  setGalleryLayoutMetrics(metrics) {
    const safeColumnCount = Math.max(1, Math.floor(metrics.columnCount));
    const safeColumnWidth = Math.max(80, Math.round(metrics.columnWidth));
    const safeGap = Math.max(4, Math.round(metrics.gap));
    const prev = get().galleryLayoutMetrics;
    if (
      prev.columnCount === safeColumnCount &&
      Math.abs(prev.columnWidth - safeColumnWidth) < 1 &&
      prev.gap === safeGap
    ) {
      return;
    }
    set({
      galleryLayoutMetrics: {
        columnCount: safeColumnCount,
        columnWidth: safeColumnWidth,
        gap: safeGap,
      },
    });
  },

  setResizingAssetCardId(assetId) {
    if (get().resizingAssetCardId === assetId) return;
    set({ resizingAssetCardId: assetId });
  },

  setDestination(dest, opts) {
    const from = get().destination;
    if (from.type === 'moodboard' && (dest.type !== 'moodboard' || dest.id !== from.id) &&
      interceptBoardLeave(() => get().setDestination(dest, opts))) return;
    let nextRecentToPersist: string[] | null = null;
    set((s) => {
      const sameDest =
        s.destination.type === dest.type &&
        (('id' in s.destination ? s.destination.id : undefined) ===
          ('id' in dest ? dest.id : undefined)) &&
        (('name' in s.destination ? s.destination.name : undefined) ===
          ('name' in dest ? dest.name : undefined));
      const shouldClearSearch = !sameDest && !opts?.preserveSearch;
      let recentFolderIds = s.recentFolderIds;
      if (dest.type === 'folder') {
        const updated = recordRecentFolderVisit(s.recentFolderIds, dest.id);
        if (
          updated.length !== s.recentFolderIds.length ||
          updated.some((id, idx) => id !== s.recentFolderIds[idx])
        ) {
          recentFolderIds = updated;
          nextRecentToPersist = updated;
        }
      }
      return {
        destination: dest,
        recentFolderIds,
        selectedAssetIds: opts?.preserveSelection ? s.selectedAssetIds : [],
        lastSelectedAssetId: opts?.preserveSelection ? s.lastSelectedAssetId : null,
        activeMoodboardId: dest.type === 'moodboard' ? dest.id : s.activeMoodboardId,
        destinationClearSearchNonce: shouldClearSearch
          ? s.destinationClearSearchNonce + 1
          : s.destinationClearSearchNonce,
      };
    });
    if (nextRecentToPersist) {
      persistRecentFolderIds(nextRecentToPersist);
    }
  },

  selectAsset(id, orderedIds, opts) {
    const { selectedAssetIds, lastSelectedAssetId } = get();
    if (opts?.range && lastSelectedAssetId) {
      const a = orderedIds.indexOf(lastSelectedAssetId);
      const b = orderedIds.indexOf(id);
      if (a !== -1 && b !== -1) {
        const [start, end] = a < b ? [a, b] : [b, a];
        const slice = orderedIds.slice(start, end + 1);
        const merged = opts.multi
          ? Array.from(new Set([...selectedAssetIds, ...slice]))
          : slice;
        set({ selectedAssetIds: merged, lastSelectedAssetId: id });
        return;
      }
    }
    if (opts?.multi) {
      const exists = selectedAssetIds.includes(id);
      const next = exists
        ? selectedAssetIds.filter((x) => x !== id)
        : [...selectedAssetIds, id];
      set({ selectedAssetIds: next, lastSelectedAssetId: id });
      return;
    }
    set({ selectedAssetIds: [id], lastSelectedAssetId: id });
  },

  setSelection(ids, lastId) {
    set({
      selectedAssetIds: Array.from(new Set(ids)),
      lastSelectedAssetId: lastId !== undefined ? lastId : (ids[ids.length - 1] ?? null),
    });
  },

  clearSelection() {
    set({ selectedAssetIds: [], lastSelectedAssetId: null });
  },

  openQuickLook(id, originRect = null) {
    // Resign stale text focus (e.g. search bar) so Spacebar dismiss always works deterministically
    if (typeof document !== 'undefined' && document.activeElement instanceof HTMLElement) {
      document.activeElement.blur();
    }
    const prevPlayback = get().activeVideoPlayback;
    set({
      quickLookAssetId: id,
      quickLookOriginRect: originRect,
      quickLookVersionDiffRequest: null,
      activeVideoPlayback: prevPlayback?.assetId === id ? prevPlayback : null,
    });
  },

  openQuickLookInDiff({ assetId, baseAssetId = null, targetAssetId = null, mode = 'diff', originRect = null }) {
    if (typeof document !== 'undefined' && document.activeElement instanceof HTMLElement) {
      document.activeElement.blur();
    }
    const nonce = `${Date.now()}-${Math.random().toString(36).slice(2, 8)}`;
    const prevPlayback = get().activeVideoPlayback;
    set({
      quickLookAssetId: assetId,
      quickLookOriginRect: originRect,
      quickLookVersionDiffRequest: {
        nonce,
        mode,
        baseAssetId,
        targetAssetId,
      },
      activeVideoPlayback: prevPlayback?.assetId === assetId ? prevPlayback : null,
    });
  },

  clearQuickLookVersionDiffRequest() {
    set({ quickLookVersionDiffRequest: null });
  },

  closeQuickLook() {
    set({
      quickLookAssetId: null,
      quickLookOriginRect: null,
      quickLookVersionDiffRequest: null,
      pendingVideoClipSeek: null,
      activeVideoPlayback: null,
    });
  },

  setQuickLookGlobalMode(mode) {
    const current = get().quickLookPreviewPrefs;
    const next: QuickLookPreviewPreferences = {
      ...current,
      globalMode: mode,
      formatModes: { ...current.formatModes },
    };
    saveQuickLookPreviewPreferences(next);
    set({ quickLookPreviewPrefs: next });
  },

  setQuickLookFormatMode(format, mode) {
    const current = get().quickLookPreviewPrefs;
    const next: QuickLookPreviewPreferences = {
      ...current,
      formatModes: {
        ...current.formatModes,
        [format]: mode,
      },
    };
    saveQuickLookPreviewPreferences(next);
    set({ quickLookPreviewPrefs: next });
  },

  setQuickLookAutoPlayVideo(enabled) {
    const current = get().quickLookPreviewPrefs;
    const next: QuickLookPreviewPreferences = {
      ...current,
      formatModes: { ...current.formatModes },
      autoPlayVideo: Boolean(enabled),
    };
    saveQuickLookPreviewPreferences(next);
    set({ quickLookPreviewPrefs: next });
  },

  resetQuickLookPreviewPrefs() {
    const next = createDefaultQuickLookPreviewPreferences();
    saveQuickLookPreviewPreferences(next);
    set({ quickLookPreviewPrefs: next });
  },

  setVideoDownloadStoragePolicy(policy) {
    saveVideoDownloadStoragePolicy(policy);
    set({ videoDownloadStoragePolicy: policy });
  },

  requestVideoClipSeek(req) {
    set({
      pendingVideoClipSeek: {
        ...req,
        nonce: ++clipSeekSeq,
      },
    });
  },

  clearPendingVideoClipSeek() {
    set({ pendingVideoClipSeek: null });
  },

  setActiveVideoPlayback(next) {
    if (!next) {
      if (get().activeVideoPlayback !== null) {
        set({ activeVideoPlayback: null });
      }
      return;
    }
    const state = get();
    const sniffed = next.streamUrl ? state.streamVideoMetadataByUrl[next.streamUrl] : undefined;
    const mergedMeta = mergeVideoTechnicalMetadata(next.metadata, sniffed);
    const normalized: ActiveVideoPlaybackState = {
      ...next,
      metadata: mergedMeta,
    };

    const prev = state.activeVideoPlayback;
    const samePlayback =
      prev !== null &&
      prev.assetId === normalized.assetId &&
      prev.playbackMode === normalized.playbackMode &&
      (prev.streamUrl ?? null) === (normalized.streamUrl ?? null) &&
      (prev.attachmentIndex ?? null) === (normalized.attachmentIndex ?? null) &&
      (prev.attachmentCount ?? null) === (normalized.attachmentCount ?? null) &&
      Boolean(prev.isPlaying) === Boolean(normalized.isPlaying) &&
      JSON.stringify(prev.metadata) === JSON.stringify(normalized.metadata);

    let nextCachedByAsset = state.cachedVideoMetadataByAssetId;
    if (
      normalized.playbackMode !== 'socialAttachment' &&
      Object.keys(mergedMeta).length > 0
    ) {
      const prevCached = state.cachedVideoMetadataByAssetId[normalized.assetId];
      const combinedCached = mergeVideoTechnicalMetadata(mergedMeta, prevCached);
      if (JSON.stringify(prevCached ?? {}) !== JSON.stringify(combinedCached)) {
        const entries = Object.entries(state.cachedVideoMetadataByAssetId);
        const trimmed = entries.length >= 128 ? Object.fromEntries(entries.slice(-96)) : { ...state.cachedVideoMetadataByAssetId };
        trimmed[normalized.assetId] = combinedCached;
        nextCachedByAsset = trimmed;
      }
    }

    if (samePlayback && nextCachedByAsset === state.cachedVideoMetadataByAssetId) {
      return;
    }
    set({
      activeVideoPlayback: normalized,
      cachedVideoMetadataByAssetId: nextCachedByAsset,
    });
  },

  clearActiveVideoPlayback(assetId) {
    const cur = get().activeVideoPlayback;
    if (!cur) return;
    if (assetId && cur.assetId !== assetId) return;
    set({ activeVideoPlayback: null });
  },

  recordStreamVideoMetadata(streamUrl, metadata) {
    const cleanUrl = streamUrl.trim();
    if (!cleanUrl) return;
    const state = get();
    const existing = state.streamVideoMetadataByUrl[cleanUrl];
    const merged = mergeVideoTechnicalMetadata(metadata, existing);
    if (Object.keys(merged).length === 0) return;
    if (existing && JSON.stringify(existing) === JSON.stringify(merged)) {
      return;
    }

    const entries = Object.entries(state.streamVideoMetadataByUrl);
    const nextByUrl =
      entries.length >= 64
        ? Object.fromEntries(entries.slice(-48))
        : { ...state.streamVideoMetadataByUrl };
    nextByUrl[cleanUrl] = merged;

    let nextPlayback = state.activeVideoPlayback;
    let nextCachedByAsset = state.cachedVideoMetadataByAssetId;
    if (nextPlayback && nextPlayback.streamUrl === cleanUrl) {
      const updatedMeta = mergeVideoTechnicalMetadata(nextPlayback.metadata, merged);
      nextPlayback = {
        ...nextPlayback,
        metadata: updatedMeta,
      };
      if (nextPlayback.playbackMode !== 'socialAttachment') {
        const prevCached = state.cachedVideoMetadataByAssetId[nextPlayback.assetId];
        const combinedCached = mergeVideoTechnicalMetadata(updatedMeta, prevCached);
        const cacheEntries = Object.entries(state.cachedVideoMetadataByAssetId);
        const trimmed =
          cacheEntries.length >= 128
            ? Object.fromEntries(cacheEntries.slice(-96))
            : { ...state.cachedVideoMetadataByAssetId };
        trimmed[nextPlayback.assetId] = combinedCached;
        nextCachedByAsset = trimmed;
      }
    }

    set({
      streamVideoMetadataByUrl: nextByUrl,
      activeVideoPlayback: nextPlayback,
      cachedVideoMetadataByAssetId: nextCachedByAsset,
    });
  },

  requestGalleryReveal(req) {
    set({
      pendingGalleryReveal: {
        ...req,
        nonce: ++revealSeq,
      },
    });
  },

  clearPendingGalleryReveal() {
    set({ pendingGalleryReveal: null });
  },

  setJumpOpen(open) {
    set({ jumpOpen: open });
  },

  setCaptureOpen(open) {
    set(
      open
        ? {
            captureOpen: true,
            jumpOpen: false,
            quickLookAssetId: null,
            quickLookOriginRect: null,
            pendingVideoClipSeek: null,
          }
        : { captureOpen: false },
    );
  },

  openSettings(tab) {
    set((s) => ({
      settingsOpen: true,
      settingsTab: tab ?? s.settingsTab,
      jumpOpen: false,
      quickLookAssetId: null,
      quickLookOriginRect: null,
      pendingVideoClipSeek: null,
      resumeOnboardingOnSettingsClose: false,
    }));
  },

  openSettingsFromOnboarding(tab) {
    set({
      onboardingOpen: false,
      settingsOpen: true,
      settingsTab: tab,
      jumpOpen: false,
      quickLookAssetId: null,
      quickLookOriginRect: null,
      pendingVideoClipSeek: null,
      resumeOnboardingOnSettingsClose: true,
    });
  },

  closeSettings() {
    if (get().resumeOnboardingOnSettingsClose) {
      set({
        settingsOpen: false,
        resumeOnboardingOnSettingsClose: false,
        onboardingOpen: true,
      });
      return;
    }
    set({ settingsOpen: false });
  },

  setSettingsTab(tab) {
    set({ settingsTab: tab });
  },

  openOnboarding() {
    set({
      settingsOpen: false,
      jumpOpen: false,
      quickLookAssetId: null,
      quickLookOriginRect: null,
      pendingVideoClipSeek: null,
      onboardingStep: 0,
      onboardingRunId: ++onboardingRunSeq,
      resumeOnboardingOnSettingsClose: false,
      onboardingOpen: true,
    });
  },

  setOnboardingOpen(open) {
    set({ onboardingOpen: open });
  },

  setOnboardingStep(step) {
    const next = Number.isFinite(step) ? Math.max(0, Math.floor(step)) : 0;
    set({ onboardingStep: next });
  },

  completeOnboarding() {
    if (typeof localStorage !== 'undefined') {
      localStorage.setItem(ONBOARDING_DONE_KEY, '1');
    }
    set({
      onboardingOpen: false,
      onboardingDone: true,
      resumeOnboardingOnSettingsClose: false,
      onboardingStep: 0,
    });
  },

  setMoodboardGeneratorOpen(open) {
    set(
      open
        ? {
            moodboardGeneratorOpen: true,
            jumpOpen: false,
            quickLookAssetId: null,
            quickLookOriginRect: null,
            pendingVideoClipSeek: null,
          }
        : { moodboardGeneratorOpen: false },
    );
  },

  openMoodboardGenerator(entry = 'prompt') {
    set({
      moodboardGeneratorEntry: entry,
      moodboardGeneratorOpen: true,
      jumpOpen: false,
      quickLookAssetId: null,
      quickLookOriginRect: null,
      pendingVideoClipSeek: null,
    });
  },

  openDeduplication(scope) {
    const dest = get().destination;
    const resolvedScope: DeduplicationScanScope =
      scope ??
      (dest.type === 'folder'
        ? { type: 'folder', folderID: dest.id, includeSubfolders: true }
        : dest.type === 'inbox'
          ? { type: 'inbox' }
          : { type: 'allActive' });
    set({
      dedupOpen: true,
      dedupInitialScope: resolvedScope,
      jumpOpen: false,
      settingsOpen: false,
    });
  },

  closeDeduplication() {
    set({ dedupOpen: false });
  },

  setActiveMoodboardId(id) {
    set({ activeMoodboardId: id });
  },

  async loadAppPreferences() {
    try {
      const prefs = await getTransport().getAppPreferences();
      const autostartSilent = prefs.autostartSilent ?? true;
      set({
        localImportMode: prefs.localImportMode,
        renameFileWithTitle: prefs.renameFileWithTitle,
        autostartSilent,
        appPreferencesLoaded: true,
      });
      return { ...prefs, autostartSilent };
    } catch {
      const fallback: AppPreferences = {
        localImportMode: get().localImportMode,
        renameFileWithTitle: get().renameFileWithTitle,
        autostartSilent: get().autostartSilent,
      };
      set({ appPreferencesLoaded: true });
      return fallback;
    }
  },

  async setLocalImportMode(mode) {
    const next: AppPreferences = {
      localImportMode: mode,
      renameFileWithTitle: get().renameFileWithTitle,
      autostartSilent: get().autostartSilent,
    };
    set({ localImportMode: mode, appPreferencesLoaded: true });
    try {
      const saved = await getTransport().setAppPreferences(next);
      set({
        localImportMode: saved.localImportMode,
        renameFileWithTitle: saved.renameFileWithTitle,
        autostartSilent: saved.autostartSilent ?? next.autostartSilent,
      });
    } catch {
      // Keep optimistic state if transport is unavailable
    }
  },

  async setRenameFileWithTitle(mode) {
    const next: AppPreferences = {
      localImportMode: get().localImportMode,
      renameFileWithTitle: mode,
      autostartSilent: get().autostartSilent,
    };
    set({ renameFileWithTitle: mode, appPreferencesLoaded: true });
    try {
      const saved = await getTransport().setAppPreferences(next);
      set({
        localImportMode: saved.localImportMode,
        renameFileWithTitle: saved.renameFileWithTitle,
        autostartSilent: saved.autostartSilent ?? next.autostartSilent,
      });
    } catch {
      // Keep optimistic state if transport is unavailable
    }
  },

  async setAutostartSilent(enabled) {
    const next: AppPreferences = {
      localImportMode: get().localImportMode,
      renameFileWithTitle: get().renameFileWithTitle,
      autostartSilent: enabled,
    };
    set({ autostartSilent: enabled, appPreferencesLoaded: true });
    try {
      const saved = await getTransport().setAppPreferences(next);
      set({
        localImportMode: saved.localImportMode,
        renameFileWithTitle: saved.renameFileWithTitle,
        autostartSilent: saved.autostartSilent ?? enabled,
      });
    } catch {
      // Keep optimistic state if transport is unavailable
    }
  },

  applyAppPreferencesFromEvent(prefs) {
    set({
      localImportMode: prefs.localImportMode,
      renameFileWithTitle: prefs.renameFileWithTitle,
      autostartSilent: prefs.autostartSilent ?? true,
      appPreferencesLoaded: true,
    });
  },

  promptLocalImportMode(count, movableCount, linkableCount) {
    const existing = get().localImportPrompt;
    if (existing) {
      existing.resolve({ action: 'cancel', remember: false });
    }
    return new Promise<LocalImportPromptChoice>((resolve) => {
      set({
        localImportPrompt: {
          count,
          movableCount,
          linkableCount,
          resolve,
        },
      });
    });
  },

  resolveLocalImportPrompt(choice) {
    const current = get().localImportPrompt;
    set({ localImportPrompt: null });
    current?.resolve(choice);
  },

  pushToast(toast) {
    const id = `toast-${++toastSeq}`;
    set((s) => ({
      toasts: [...s.toasts.slice(-3), { ...toast, id }],
    }));
    return id;
  },

  dismissToast(id) {
    set((s) => ({
      toasts: s.toasts.filter((t) => t.id !== id),
    }));
  },
}));
