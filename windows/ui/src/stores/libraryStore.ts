import { create } from 'zustand';
import { getTransport } from '../api/transport';
import {
  createDefaultFilterCriteria,
  formatClipboardCopyFeedback,
  formatLocalImportMoveSummary,
  formatSocialDisplayHandle,
  formatVideoTimestamp,
  hasLocalVideoOriginal,
  isPlainWebBookmark,
  isVideoSocialPlatform,
  isZeroDownloadVideoBookmark,
  matchesSmartFolderRule,
  newerThanPrimaryCount as computeNewerThanPrimaryCount,
  normalizeClipboardCopyResult,
  prefersExternalOpenOnDoubleClick,
  resolveLocalImportMode,
  formatLinkedImportSummary,
  resolvePrimaryVersionAsset,
  sortedVersionStack,
  type AIProviderStateDto,
  type AssetBatchPatch,
  type AssetRecord,
  type ClipboardCopyResult,
  type DocumentComparisonReport,
  type DocumentMergeDecision,
  type FilterCriteria,
  type FolderRecord,
  type LocalImportMode,
  type LocalImportMoveReport,
  type LocalImportSurface,
  type OpenWithDefaultAppResult,
  type SidebarDestination,
  type SmartFolderRecord,
  type SmartFolderRule,
  type SocialMediaAttachment,
  type SocialPostMetadata,
  type SortOrder,
  type StructuredDocumentPayload,
  type SynthesizeDocumentResult,
  type TagCount,
  type TypeSafeStateDto,
  type VersionStackCandidate,
  type VersionStackMutation,
} from '../types/domain';
import {
  applyCustomAssetOrder,
  computeReorderedAssetIds,
  loadStoredCustomAssetOrder,
  loadStoredSortOrder,
  normalizeCustomAssetOrder,
  persistCustomAssetOrder,
  persistSortOrder,
  sortAssetsByBuiltInOrder,
  type AssetReorderZone,
} from '../features/gallery/customAssetOrder';
import { useCoordinatorStore, type QuickLookOriginRect } from './coordinatorStore';
import { useSyncAIStore } from './syncAIStore';

export interface EnrichEngineStatus {
  canEnrich: boolean;
  jevReady: boolean;
  vlmReady: boolean;
  concurrency: number;
  label: string | null;
}

/**
 * Resolves live AI tagging engine readiness across both ordinary Cloud AI providers and
 * pure-Jev zero-hallucination closed-set tagging (unlocking tagging even when VLM is disabled).
 */
export function resolveEnrichEngineStatus(
  aiState: AIProviderStateDto | null | undefined,
  typesafeState: TypeSafeStateDto | null | undefined,
  targets: AssetRecord[] = [],
): EnrichEngineStatus {
  const tsCfg = typesafeState?.config;
  const jevReady = Boolean(
    tsCfg?.enabled && (tsCfg.enableClosedSetTagging ?? true) && typesafeState?.hasApiKey,
  );
  const aiCfg = aiState?.config;
  const isLocalOllama = (() => {
    if (!aiCfg || aiCfg.provider !== 'openAICompatible') return false;
    try {
      const host = new URL(aiCfg.baseURL.trim()).hostname.toLowerCase();
      return host === 'localhost' || host === '127.0.0.1' || host === '::1' || host === '[::1]';
    } catch {
      return false;
    }
  })();
  const vlmReady = Boolean(
    aiCfg &&
      aiCfg.provider !== 'disabled' &&
      (aiCfg.provider === 'chatGPTSubscription'
        ? aiState?.chatgptSession.status === 'connected' && aiState.chatgptSession.sharingEnabled
        : Boolean(aiState?.hasApiKey || isLocalOllama)),
  );
  const canEnrich = jevReady || vlmReady;
  const allHaveDesc =
    targets.length > 0 && targets.every((a) => Boolean(a.aiDescription?.trim()));
  const label =
    jevReady && vlmReady
      ? allHaveDesc
        ? 'Jev 闭集打标'
        : 'Jev 闭集 + 云端描述'
      : jevReady
        ? 'Jev 闭集打标'
        : vlmReady
          ? '云端 AI 打标'
          : null;
  return {
    canEnrich,
    jevReady,
    vlmReady,
    concurrency: jevReady ? 6 : 3,
    label,
  };
}

const RECENT_TAGS_STORAGE_KEY = 'charkle.win.recentTags.v1';
const TAG_FREQ_STORAGE_KEY = 'charkle.win.tagUsageFreq.v1';

function readStoredRecentTags(): string[] {
  if (typeof localStorage === 'undefined') return [];
  try {
    const raw = JSON.parse(localStorage.getItem(RECENT_TAGS_STORAGE_KEY) ?? 'null');
    if (Array.isArray(raw)) {
      return raw.filter((x): x is string => typeof x === 'string' && x.trim().length > 0).slice(0, 60);
    }
  } catch {
    // Ignore malformed localStorage
  }
  return [];
}

function readStoredTagFreq(): Record<string, number> {
  if (typeof localStorage === 'undefined') return {};
  try {
    const raw = JSON.parse(localStorage.getItem(TAG_FREQ_STORAGE_KEY) ?? 'null');
    if (raw && typeof raw === 'object' && !Array.isArray(raw)) {
      const out: Record<string, number> = {};
      for (const [k, v] of Object.entries(raw)) {
        if (typeof v === 'number' && Number.isFinite(v) && v > 0) {
          out[k.toLowerCase()] = v;
        }
      }
      return out;
    }
  } catch {
    // Ignore malformed localStorage
  }
  return {};
}

/**
 * Moves one or more assets to `targetFolderId` (or Inbox when `null`) while recording each
 * asset's exact previous folder so Undo restores mixed-origin selections cleanly.
 */
export async function moveAssetsToFolderWithUndo(
  assetIds: string[],
  targetFolderId: string | null,
  targetLabel: string,
  destination?: SidebarDestination,
): Promise<void> {
  if (assetIds.length === 0) return;
  const lib = useLibraryStore.getState();
  const coord = useCoordinatorStore.getState();
  const effectiveDest = destination ?? coord.destination;

  const folderByAssetId = new Map<string, string | null>();
  for (const a of lib.allAssets) folderByAssetId.set(a.id, a.folderID ?? null);
  for (const a of lib.assets) folderByAssetId.set(a.id, a.folderID ?? null);

  const byPrevFolder = new Map<string | null, string[]>();
  for (const id of assetIds) {
    const prev = folderByAssetId.get(id) ?? null;
    const list = byPrevFolder.get(prev) ?? [];
    list.push(id);
    byPrevFolder.set(prev, list);
  }

  const folderAssignment = targetFolderId ? { folder: targetFolderId } : ('inbox' as const);
  const message =
    targetFolderId === null
      ? `已移动 ${assetIds.length} 项至收件箱`
      : `已移动 ${assetIds.length} 项至「${targetLabel}」`;

  const prevGroups = [...byPrevFolder.entries()];
  if (prevGroups.length === 1) {
    const [onlyPrev] = prevGroups[0];
    await lib.updateAssets({ assetIDs: assetIds, folderAssignment }, effectiveDest, {
      undoMessage: message,
      undoPatch: {
        assetIDs: assetIds,
        folderAssignment: onlyPrev ? { folder: onlyPrev } : 'inbox',
      },
    });
    return;
  }

  await lib.updateAssets({ assetIDs: assetIds, folderAssignment }, effectiveDest);
  useCoordinatorStore.getState().pushToast({
    message,
    tone: 'info',
    actionLabel: '撤销',
    durationMs: 5500,
    onAction: () => {
      const liveDest = useCoordinatorStore.getState().destination;
      void Promise.all(
        prevGroups.map(([prevFolderId, ids]) =>
          useLibraryStore
            .getState()
            .updateAssets(
              {
                assetIDs: ids,
                folderAssignment: prevFolderId ? { folder: prevFolderId } : 'inbox',
              },
              liveDest,
            ),
        ),
      );
    },
  });
}

export { isPlainWebBookmark };

export function buildCriteriaForDestination(
  destination: SidebarDestination,
  base: FilterCriteria,
): FilterCriteria {
  const criteria: FilterCriteria = {
    ...base,
    folderID: null,
    includeSubfolders: false,
    onlyInbox: false,
    onlyUntagged: false,
    onlyRecentDays: null,
    includeTrashed: false,
    onlyTrashed: false,
  };

  switch (destination.type) {
    case 'allItems':
      break;
    case 'inbox':
      criteria.onlyInbox = true;
      break;
    case 'untagged':
      criteria.onlyUntagged = true;
      break;
    case 'recent':
      criteria.onlyRecentDays = 14;
      criteria.sortBy = 'newest';
      break;
    case 'trash':
      criteria.onlyTrashed = true;
      criteria.includeTrashed = true;
      break;
    case 'folder':
      criteria.folderID = destination.id;
      criteria.includeSubfolders = true;
      break;
    case 'tag':
      criteria.tags = Array.from(new Set([...criteria.tags, destination.name]));
      break;
    case 'smartFolder':
    case 'moodboardsHome':
    case 'moodboard':
    case 'pinterest':
      break;
  }

  return criteria;
}

export function countActiveVisualFilters(criteria: FilterCriteria): number {
  let count = 0;
  if (criteria.searchQuery.trim()) count += 1;
  if (criteria.kinds.length > 0) count += 1;
  if (criteria.selectedColorHex) count += 1;
  if (criteria.shape) count += 1;
  if (criteria.minRating > 0) count += 1;
  if (criteria.tags.length > 0) count += 1;
  if (criteria.onlyPinnedOffline) count += 1;
  return count;
}

export function getSubtreeFolderIds(folders: FolderRecord[], rootId: string): string[] {
  const byParent = new Map<string | null, FolderRecord[]>();
  for (const f of folders) {
    const pid = f.parentID ?? null;
    const list = byParent.get(pid) ?? [];
    list.push(f);
    byParent.set(pid, list);
  }
  const result: string[] = [];
  const visited = new Set<string>();
  const visit = (id: string) => {
    if (visited.has(id)) return;
    visited.add(id);
    for (const child of byParent.get(id) ?? []) {
      visit(child.id);
    }
    result.push(id);
  };
  visit(rootId);
  return result;
}

export function getFolderSubtreeAssetCount(
  allAssets: AssetRecord[],
  folders: FolderRecord[],
  folderId: string,
): number {
  const subtree = new Set(getSubtreeFolderIds(folders, folderId));
  let count = 0;
  for (const asset of allAssets) {
    if (!asset.isTrashed && asset.folderID && subtree.has(asset.folderID)) {
      count += 1;
    }
  }
  return count;
}

export function isFolderSubtreePinnedOffline(
  allAssets: AssetRecord[],
  folders: FolderRecord[],
  folderId: string,
): boolean {
  const subtree = new Set(getSubtreeFolderIds(folders, folderId));
  let found = false;
  for (const asset of allAssets) {
    if (!asset.isTrashed && asset.folderID && subtree.has(asset.folderID)) {
      found = true;
      if (!asset.pinnedOffline) return false;
    }
  }
  return found;
}

export function getFolderBreadcrumbs(folders: FolderRecord[], folderId: string): FolderRecord[] {
  const byId = new Map(folders.map((f) => [f.id, f]));
  const chain: FolderRecord[] = [];
  const visited = new Set<string>();
  let cursor: string | null | undefined = folderId;
  while (cursor && !visited.has(cursor)) {
    visited.add(cursor);
    const folder = byId.get(cursor);
    if (!folder) break;
    chain.push(folder);
    cursor = folder.parentID;
  }
  return chain.reverse();
}

export function getFolderDisplayPath(folders: FolderRecord[], folderId: string): string {
  const crumbs = getFolderBreadcrumbs(folders, folderId);
  return crumbs.length > 0 ? crumbs.map((c) => c.name).join(' / ') : '文件夹';
}

export function getSmartFolderMatchCount(
  allAssets: AssetRecord[],
  rule: SmartFolderRule,
): number {
  let count = 0;
  for (const asset of allAssets) {
    if (matchesSmartFolderRule(asset, rule)) {
      count += 1;
    }
  }
  return count;
}

export function getTopTenSidebarTags(tagCounts: TagCount[]): TagCount[] {
  return [...tagCounts]
    .sort((a, b) => {
      if (a.count !== b.count) return b.count - a.count;
      return a.name.localeCompare(b.name, 'zh-CN');
    })
    .slice(0, 10);
}

export function getRecentFrequentSidebarTags(
  tagCounts: TagCount[],
  recentlyTouchedTags: string[],
  tagUsageFrequency: Record<string, number>,
): TagCount[] {
  const byLower = new Map(tagCounts.map((t) => [t.name.toLowerCase(), t]));
  const ranked: Array<{ item: TagCount; score: number }> = [];
  recentlyTouchedTags.forEach((name, idx) => {
    const key = name.toLowerCase();
    const item = byLower.get(key);
    if (!item) return;
    const recencyBonus = Math.max(0, 60 - idx) * 1.5;
    const freqBonus = (tagUsageFrequency[key] ?? 1) * 4.0;
    ranked.push({ item, score: recencyBonus + freqBonus });
  });
  ranked.sort((a, b) => b.score - a.score);
  const seen = new Set<string>();
  const out: TagCount[] = [];
  for (const entry of ranked) {
    const key = entry.item.name.toLowerCase();
    if (!seen.has(key)) {
      seen.add(key);
      out.push(entry.item);
      if (out.length >= 5) break;
    }
  }
  return out;
}

export function getEffectiveSocialAttachments(
  post: SocialPostMetadata | null | undefined,
): SocialMediaAttachment[] {
  if (!post) return [];
  if (post.attachments && post.attachments.length > 0) {
    return post.attachments;
  }
  const out: SocialMediaAttachment[] = [];
  if (post.videoURL) {
    out.push({
      id: 'video-0',
      kind: 'video',
      url: post.videoURL,
      thumbnailURL: post.mediaThumbnailURLs[0] ?? post.mediaURLs[0] ?? null,
    });
  }
  post.mediaURLs.forEach((url, idx) => {
    if (url === post.videoURL) return;
    out.push({
      id: `media-${idx}`,
      kind: 'photo',
      url,
      thumbnailURL: post.mediaThumbnailURLs[idx] ?? url,
    });
  });
  return out;
}

function applyOptimisticPatch(assets: AssetRecord[], patch: AssetBatchPatch): AssetRecord[] {
  const idSet = new Set(patch.assetIDs);
  return assets.map((a) => {
    if (!idSet.has(a.id)) return a;
    const next: AssetRecord = { ...a };
    if (patch.title != null) next.title = patch.title;
    if (patch.notes != null) next.notes = patch.notes;
    if (patch.rating != null) next.rating = patch.rating;
    if (patch.pinnedOffline != null) next.pinnedOffline = patch.pinnedOffline;
    if (patch.isTrashed != null) next.isTrashed = patch.isTrashed;
    if (patch.folderAssignment === 'inbox') {
      next.folderID = null;
    } else if (patch.folderAssignment && typeof patch.folderAssignment === 'object') {
      next.folderID = patch.folderAssignment.folder;
    }

    const tags = new Set(next.tags);
    if (patch.acceptSuggestedTags) {
      for (const s of next.suggestedTags) tags.add(s);
      next.suggestedTags = [];
    }
    if (patch.dismissSuggestedTags?.length) {
      const drop = new Set(patch.dismissSuggestedTags.map((t) => t.toLowerCase()));
      next.suggestedTags = next.suggestedTags.filter((s) => !drop.has(s.toLowerCase()));
    }
    for (const t of patch.addTags ?? []) {
      const trimmed = t.trim();
      if (trimmed) tags.add(trimmed);
    }
    for (const t of patch.removeTags ?? []) {
      tags.delete(t.trim());
    }
    next.tags = [...tags].sort();
    return next;
  });
}

export function buildVersionStacksByGroupId(
  pool: readonly AssetRecord[],
): Record<string, AssetRecord[]> {
  const map: Record<string, AssetRecord[]> = {};
  for (const asset of pool) {
    const gid = asset.richMetadata?.versionStack?.groupID;
    if (!gid) continue;
    (map[gid] ??= []).push(asset);
  }
  for (const gid of Object.keys(map)) {
    map[gid] = sortedVersionStack(map[gid]!);
  }
  return map;
}

export function getVersionStackSiblingsFromPool(
  pool: readonly AssetRecord[],
  assetId: string,
): AssetRecord[] {
  const target = pool.find((a) => a.id === assetId);
  if (!target) return [];
  const gid = target.richMetadata?.versionStack?.groupID;
  if (!gid) return [target];
  const siblings = pool.filter(
    (a) => a.richMetadata?.versionStack?.groupID === gid && a.isTrashed === target.isTrashed,
  );
  return siblings.length > 0 ? sortedVersionStack(siblings) : [target];
}

export function foldVersionStackedAssets(
  rawAssets: readonly AssetRecord[],
  allAssets: readonly AssetRecord[],
  destination: SidebarDestination,
): AssetRecord[] {
  if (rawAssets.length === 0) return [];
  const inListByGroup = new Map<string, AssetRecord[]>();
  for (const item of rawAssets) {
    const gid = item.richMetadata?.versionStack?.groupID;
    if (!gid) continue;
    const list = inListByGroup.get(gid) ?? [];
    list.push(item);
    inListByGroup.set(gid, list);
  }
  if (inListByGroup.size === 0) {
    return [...rawAssets];
  }

  const allByGroup = buildVersionStacksByGroupId(allAssets.length > 0 ? allAssets : rawAssets);
  const emittedGroups = new Set<string>();
  const out: AssetRecord[] = [];

  for (const item of rawAssets) {
    const gid = item.richMetadata?.versionStack?.groupID;
    if (!gid) {
      out.push(item);
      continue;
    }
    if (emittedGroups.has(gid)) {
      continue;
    }
    emittedGroups.add(gid);

    const inListMembers = inListByGroup.get(gid) ?? [item];
    const allMembers = allByGroup[gid] ?? inListMembers;
    const scopeCompatible = allMembers.filter((member) => {
      if (destination.type === 'trash') return Boolean(member.isTrashed);
      if (member.isTrashed) return false;
      if (destination.type === 'inbox') return member.folderID == null;
      return true;
    });
    const inListIds = new Set(inListMembers.map((m) => m.id));
    const candidatePrimary = resolvePrimaryVersionAsset(scopeCompatible);
    const chosen =
      candidatePrimary && (destination.type === 'allItems' || destination.type === 'inbox' || inListIds.has(candidatePrimary.id))
        ? candidatePrimary
        : (resolvePrimaryVersionAsset(inListMembers) ?? item);
    out.push(chosen);
  }

  return out;
}

export interface LibraryState {
  assets: AssetRecord[];
  assetsDestination: SidebarDestination | null;
  allAssets: AssetRecord[];
  versionStacksByGroupId: Record<string, AssetRecord[]>;
  folders: FolderRecord[];
  smartFolders: SmartFolderRecord[];
  tagCounts: TagCount[];
  inboxCount: number;
  cutAssetIds: string[];
  recentlyTouchedTags: string[];
  tagUsageFrequency: Record<string, number>;
  customAssetOrder: string[];
  reorderAnimationNonce: number;
  criteria: FilterCriteria;
  semanticSearch: boolean;
  loading: boolean;
  bootstrapped: boolean;
  error: string | null;
  mediaRevision: number;
  thumbnailRevisions: Record<string, number>;
  videoRevisions: Record<string, number>;
  enrichingAssetIds: string[];
  enrichProgress: { completed: number; total: number } | null;
  enrichEngineLabel: string | null;

  bumpMediaRevision: () => void;
  bumpThumbnailRevisions: (assetIds: string[]) => void;
  bumpVideoRevisions: (assetIds: readonly string[]) => void;
  bootstrap: (destination: SidebarDestination) => Promise<void>;
  refreshAll: (destination: SidebarDestination) => Promise<void>;
  refreshAssets: (destination: SidebarDestination) => Promise<void>;
  refreshSidebarMeta: () => Promise<void>;
  setCriteria: (patch: Partial<FilterCriteria>, destination: SidebarDestination) => Promise<void>;
  clearVisualFilters: (destination: SidebarDestination) => Promise<void>;
  reorderCustomAssets: (
    draggedIds: readonly string[],
    targetAssetId: string,
    zone: AssetReorderZone,
  ) => { changed: boolean; previousSortBy: SortOrder; previousCustomOrder: string[] };
  restoreCustomSortState: (
    order: readonly string[],
    sortBy: SortOrder,
    destination: SidebarDestination,
  ) => Promise<void>;
  setSemanticSearch: (enabled: boolean) => void;
  updateAssets: (
    patch: AssetBatchPatch,
    destination: SidebarDestination,
    opts?: { undoMessage?: string; undoPatch?: AssetBatchPatch },
  ) => Promise<AssetRecord[]>;
  permanentlyDeleteAssets: (ids: string[], destination: SidebarDestination) => Promise<void>;
  copyAssetsWithFeedback: (
    ids: string[],
    opts?: { exactVersion?: boolean; source?: 'copy' | 'cut' },
  ) => Promise<ClipboardCopyResult>;
  cutAssets: (ids: string[]) => Promise<number>;
  pasteCutAssets: (
    targetFolderId: string | null,
    destination: SidebarDestination,
  ) => Promise<number>;
  clearCutAssets: () => void;
  recordTouchedTags: (tags: string[]) => void;
  setFoldersPinnedOffline: (
    folderIds: string[],
    pinned: boolean,
    destination: SidebarDestination,
  ) => Promise<number>;
  createFolder: (name: string, parentId?: string | null) => Promise<FolderRecord>;
  renameFolder: (id: string, newName: string) => Promise<FolderRecord>;
  moveFolder: (
    id: string,
    newParentId: string | null,
    insertAtIndex?: number | null,
  ) => Promise<FolderRecord[]>;
  updateFolderAppearance: (
    id: string,
    colorHex: string | null,
    customSymbol: string | null,
  ) => Promise<FolderRecord>;
  deleteFolder: (
    id: string,
    trashContents: boolean,
    destination: SidebarDestination,
  ) => Promise<void>;
  saveSmartFolder: (
    folder: SmartFolderRecord,
    destination: SidebarDestination,
  ) => Promise<void>;
  deleteSmartFolder: (id: string, destination: SidebarDestination) => Promise<void>;
  ingestFiles: (
    paths: string[],
    targetFolderId?: string | null,
    destination?: SidebarDestination,
  ) => Promise<AssetRecord[]>;
  importLocalFilesWithMode: (
    paths: string[],
    opts?: {
      targetFolderId?: string | null;
      targetBoardId?: string | null;
      destination?: SidebarDestination;
      surface?: LocalImportSurface;
      overrideMode?: LocalImportMode | null;
      summaryFormatter?: (count: number) => string;
    },
  ) => Promise<AssetRecord[]>;
  showLocalImportMoveReportToast: (
    report: LocalImportMoveReport,
    importedSummary?: string | null,
  ) => void;
  openAssetsWithDefaultApp: (
    assetIds: string[],
    opts?: { preferStackPrimary?: boolean; silentErrorToast?: boolean },
  ) => Promise<OpenWithDefaultAppResult>;
  activateAssetFromDoubleClick: (
    asset: AssetRecord,
    opts?: { preferStackPrimary?: boolean; originRect?: QuickLookOriginRect | null },
  ) => Promise<void>;
  renameOriginalFile: (assetId: string, toTitle: string) => Promise<AssetRecord | null>;
  ingestUrl: (
    url: string,
    title?: string | null,
    notes?: string | null,
    targetFolderId?: string | null,
    destination?: SidebarDestination,
    opts?: { silentToast?: boolean },
  ) => Promise<AssetRecord[]>;
  ingestText: (
    title: string,
    text: string,
    sourceUrl?: string | null,
    targetFolderId?: string | null,
    destination?: SidebarDestination,
  ) => Promise<AssetRecord[]>;
  ingestSwatch: (
    hex: string,
    title?: string | null,
    targetFolderId?: string | null,
    destination?: SidebarDestination,
  ) => Promise<AssetRecord[]>;
  ingestImageBase64: (
    dataBase64: string,
    suggestedName: string,
    sourceUrl?: string | null,
    targetFolderId?: string | null,
    destination?: SidebarDestination,
    opts?: { silentToast?: boolean },
  ) => Promise<AssetRecord[]>;
  extractSocialAttachment: (
    postAsset: AssetRecord,
    attachment: SocialMediaAttachment,
    index: number,
    destination: SidebarDestination,
    videoPreference?: import('../types/domain').VideoDownloadPreference | null,
    opts?: { rethrow?: boolean; silentToast?: boolean },
  ) => Promise<AssetRecord | null>;
  extractAllSocialAttachments: (
    postAsset: AssetRecord,
    destination: SidebarDestination,
  ) => Promise<AssetRecord[]>;
  extractWebAttachment: (
    webAsset: AssetRecord,
    attachment: SocialMediaAttachment,
    index: number,
    destination: SidebarDestination,
    videoPreference?: import('../types/domain').VideoDownloadPreference | null,
    opts?: { rethrow?: boolean; silentToast?: boolean },
  ) => Promise<AssetRecord | null>;
  batchExtractLinkMedia: (
    assetIds: string[],
    destination: SidebarDestination,
  ) => Promise<import('../types/domain').BatchLinkMediaExtractionReport>;
  releaseBookmarkLocalVideos: (
    assetIds: string[],
    destination?: SidebarDestination,
    opts?: { allowPinned?: boolean; silentToast?: boolean },
  ) => Promise<import('../types/domain').ReleaseLocalVideoReport | null>;
  releaseAllDownloadedVideoCache: (
    includePinned?: boolean,
    destination?: SidebarDestination,
  ) => Promise<import('../types/domain').ReleaseLocalVideoReport | null>;
  importPureRefScenes: (
    paths: string[],
    targetFolderId?: string | null,
    createMoodboard?: boolean,
    destination?: SidebarDestination,
  ) => Promise<import('../types/domain').PureRefImportResult[]>;
  exportAssetsToPureRef: (
    assetIds: string[],
    destinationPath: string,
  ) => Promise<import('../types/domain').PureRefExportReport>;
  refreshRichAsset: (id: string) => Promise<AssetRecord>;
  updateAssetCoverImage: (
    assetId: string,
    imageBase64: string,
    timestampSeconds?: number | null,
  ) => Promise<AssetRecord | null>;
  upsertVideoClipAnnotation: (
    assetId: string,
    input: import('../types/domain').VideoClipAnnotationDraftInput,
  ) => Promise<AssetRecord | null>;
  deleteVideoClipAnnotation: (assetId: string, clipId: string) => Promise<AssetRecord | null>;
  hydrateImageMetadata: (id: string) => Promise<AssetRecord | null>;
  hydrateVideoMetadata: (id: string) => Promise<AssetRecord | null>;
  enrichAssets: (assetIds: string[], destination: SidebarDestination) => Promise<AssetRecord[]>;
  markAssetOpened: (id: string) => Promise<void>;
  patchSingleAssetInMemory: (asset: AssetRecord) => void;
  // Universal File & Document Version Management
  versionStackSiblings: (assetId: string) => AssetRecord[];
  primaryVersionAsset: (assetId: string) => AssetRecord | null;
  newerThanPrimaryCount: (assetId: string) => number;
  detectVersionStackCandidate: (input: {
    filePath?: string | null;
    fileName?: string | null;
    targetFolderId?: string | null;
    assetId?: string | null;
  }) => Promise<VersionStackCandidate | null>;
  manageVersionStack: (
    mutation: VersionStackMutation,
    destination?: SidebarDestination,
  ) => Promise<AssetRecord[]>;
  joinVersionStack: (input: {
    assetIds: string[];
    targetAssetOrGroupId: string;
    editorName?: string | null;
    changeNote?: string | null;
    versionLabel?: string | null;
    pinAsPrimary?: boolean;
    adoptTargetFolder?: boolean;
    destination?: SidebarDestination;
  }) => Promise<AssetRecord[]>;
  createVersionStack: (input: {
    assetIds: string[];
    primaryAssetId?: string | null;
    editorName?: string | null;
    changeNote?: string | null;
    destination?: SidebarDestination;
  }) => Promise<AssetRecord[]>;
  setPrimaryVersion: (
    assetId: string,
    destination?: SidebarDestination,
  ) => Promise<AssetRecord[]>;
  unstackVersion: (
    assetId: string,
    destination?: SidebarDestination,
  ) => Promise<AssetRecord[]>;
  updateVersionMetadata: (input: {
    assetId: string;
    versionLabel?: string | null;
    editorName?: string | null;
    changeNote?: string | null;
    destination?: SidebarDestination;
  }) => Promise<AssetRecord[]>;
  importNewVersionForAsset: (input: {
    targetAssetId: string;
    filePaths: string[];
    editorName?: string | null;
    changeNote?: string | null;
    pinAsPrimary?: boolean;
    destination?: SidebarDestination;
  }) => Promise<AssetRecord[]>;
  readStructuredDocument: (assetId: string) => Promise<StructuredDocumentPayload>;
  compareDocumentVersions: (input: {
    baseAssetId: string;
    targetAssetId: string;
    sheetName?: string | null;
    primaryKeyCol?: number | null;
    useOcrIfScanned?: boolean;
  }) => Promise<DocumentComparisonReport>;
  synthesizeDocumentVersion: (input: {
    baseAssetId: string;
    targetAssetId: string;
    preferTargetAsTemplate?: boolean;
    decisions: DocumentMergeDecision[];
    editorName?: string | null;
    changeNote?: string | null;
    destination?: SidebarDestination;
  }) => Promise<SynthesizeDocumentResult>;
}

function computeLeavingAssetIds(
  patch: AssetBatchPatch,
  destination: SidebarDestination,
  folders: FolderRecord[],
): Set<string> {
  const ids = patch.assetIDs ?? [];
  if (ids.length === 0) return new Set();

  if (patch.isTrashed === true && destination.type !== 'trash') {
    return new Set(ids);
  }
  if (patch.isTrashed === false && destination.type === 'trash') {
    return new Set(ids);
  }
  if (patch.folderAssignment && patch.folderAssignment !== 'unchanged') {
    if (destination.type === 'inbox' && typeof patch.folderAssignment === 'object') {
      return new Set(ids);
    }
    if (destination.type === 'folder') {
      if (patch.folderAssignment === 'inbox') {
        return new Set(ids);
      }
      if (typeof patch.folderAssignment === 'object') {
        const subtree = new Set(getSubtreeFolderIds(folders, destination.id));
        if (!subtree.has(patch.folderAssignment.folder)) {
          return new Set(ids);
        }
      }
    }
  }
  return new Set();
}

export function detachLiveVideoElementsForAssets(assetIds: readonly string[]): void {
  if (typeof document === 'undefined' || assetIds.length === 0) return;
  const targets = assetIds
    .map((id) => id.trim().toLowerCase())
    .filter(Boolean);
  if (targets.length === 0) return;
  const videos = document.querySelectorAll<HTMLVideoElement>('video');
  for (const video of videos) {
    const src = (video.currentSrc || video.getAttribute('src') || '').toLowerCase();
    if (!src) continue;
    const matchesTarget = targets.some((id) => {
      const encoded = encodeURIComponent(id).toLowerCase();
      return (
        src.endsWith(`/original/${id}`) ||
        src.includes(`/original/${id}?`) ||
        src.includes(`/original/${id}#`) ||
        src.endsWith(`/original/${encoded}`) ||
        src.includes(`/original/${encoded}?`) ||
        src.includes(`/original/${encoded}#`)
      );
    });
    if (!matchesTarget) continue;
    try {
      video.pause();
    } catch {
      // Ignore in jsdom
    }
    video.removeAttribute('src');
    try {
      video.load();
    } catch {
      // Ignore in jsdom
    }
  }
}

function pruneSelectionAndStepQuickLook(
  previousAssets: AssetRecord[],
  leavingSet: Set<string>,
): void {
  if (leavingSet.size === 0) return;
  const coord = useCoordinatorStore.getState();

  const nextSelection = coord.selectedAssetIds.filter((id) => !leavingSet.has(id));
  if (nextSelection.length !== coord.selectedAssetIds.length) {
    const nextLast =
      coord.lastSelectedAssetId && !leavingSet.has(coord.lastSelectedAssetId)
        ? coord.lastSelectedAssetId
        : (nextSelection[nextSelection.length - 1] ?? null);
    coord.setSelection(nextSelection, nextLast);
  }

  if (coord.quickLookAssetId && leavingSet.has(coord.quickLookAssetId)) {
    const currentIdx = previousAssets.findIndex((a) => a.id === coord.quickLookAssetId);
    const remaining = previousAssets.filter((a) => !leavingSet.has(a.id));
    if (currentIdx < 0 || remaining.length === 0) {
      coord.closeQuickLook();
    } else {
      const nextAsset = remaining[Math.min(currentIdx, remaining.length - 1)] ?? remaining[0];
      if (nextAsset) {
        coord.openQuickLook(nextAsset.id, null);
        coord.setSelection([nextAsset.id], nextAsset.id);
      } else {
        coord.closeQuickLook();
      }
    }
  }
}

function pruneGhostSelectionForDestination(
  destination: SidebarDestination,
  visibleAssets: AssetRecord[],
  allAssets: AssetRecord[],
): void {
  const coord = useCoordinatorStore.getState();
  const sourcePool = allAssets.length > 0 ? allAssets : visibleAssets;
  const byId = new Map(sourcePool.map((a) => [a.id, a]));
  const inMoodboard =
    destination.type === 'moodboard' || destination.type === 'moodboardsHome';
  const expectTrashed = destination.type === 'trash';

  // Ensure Quick Look never stays stuck on a deleted/missing or wrong-trash-state ghost asset
  if (coord.quickLookAssetId && sourcePool.length > 0) {
    const qlRec = byId.get(coord.quickLookAssetId);
    if (!qlRec || (!inMoodboard && Boolean(qlRec.isTrashed) !== expectTrashed)) {
      coord.closeQuickLook();
    }
  } else if (coord.quickLookAssetId && allAssets.length === 0 && visibleAssets.length === 0) {
    coord.closeQuickLook();
  }

  if (inMoodboard || coord.selectedAssetIds.length === 0) {
    return;
  }

  const pruned = coord.selectedAssetIds.filter((id) => {
    const rec = byId.get(id);
    if (!rec) return false;
    return Boolean(rec.isTrashed) === expectTrashed;
  });

  if (pruned.length !== coord.selectedAssetIds.length) {
    const nextLast =
      coord.lastSelectedAssetId && pruned.includes(coord.lastSelectedAssetId)
        ? coord.lastSelectedAssetId
        : (pruned[pruned.length - 1] ?? null);
    coord.setSelection(pruned, nextLast);
  }
}

let fetchSeq = 0;
let sidebarMetaSeq = 0;
let sidebarMetaInFlight: Promise<void> | null = null;
let indexRefreshRequested = false;
let indexRefreshInFlight: Promise<void> | null = null;
let bootstrapInFlight: Promise<void> | null = null;
// Tracks folder IDs currently being deleted so an early `library:changed` event from Rust
// cannot query the just-deleted active folder and flash an empty-folder screen before
// `deleteFolder` transitions destination back to `allItems`.
const pendingDeletedFolderIds = new Set<string>();

function resolvePostAwaitDestination(
  initialCoordDest: SidebarDestination,
  explicitDest?: SidebarDestination,
): SidebarDestination {
  const currentCoordDest = useCoordinatorStore.getState().destination;
  if (currentCoordDest !== initialCoordDest) {
    return currentCoordDest;
  }
  return explicitDest ?? currentCoordDest;
}

function isSameDestination(
  a: SidebarDestination | null | undefined,
  b: SidebarDestination,
): boolean {
  if (!a || a.type !== b.type) return false;
  if (a.type === 'folder' && b.type === 'folder') return a.id === b.id;
  if (a.type === 'smartFolder' && b.type === 'smartFolder') return a.id === b.id;
  if (a.type === 'moodboard' && b.type === 'moodboard') return a.id === b.id;
  if (a.type === 'tag' && b.type === 'tag') return a.name === b.name;
  return true;
}

export const useLibraryStore = create<LibraryState>((set, get) => ({
  assets: [],
  assetsDestination: null,
  allAssets: [],
  versionStacksByGroupId: {},
  folders: [],
  smartFolders: [],
  tagCounts: [],
  inboxCount: 0,
  cutAssetIds: [],
  recentlyTouchedTags: readStoredRecentTags(),
  tagUsageFrequency: readStoredTagFreq(),
  customAssetOrder: loadStoredCustomAssetOrder(),
  reorderAnimationNonce: 0,
  criteria: createDefaultFilterCriteria({ sortBy: loadStoredSortOrder() }),
  semanticSearch: false,
  loading: false,
  bootstrapped: false,
  error: null,
  mediaRevision: 0,
  thumbnailRevisions: {},
  videoRevisions: {},
  enrichingAssetIds: [],
  enrichProgress: null,
  enrichEngineLabel: null,

  bumpMediaRevision() {
    set((s) => ({ mediaRevision: s.mediaRevision + 1 }));
  },

  bumpThumbnailRevisions(assetIds) {
    if (!assetIds || assetIds.length === 0) return;
    set((s) => {
      const next = { ...s.thumbnailRevisions };
      for (const id of assetIds) {
        next[id] = (next[id] ?? 0) + 1;
      }
      return { thumbnailRevisions: next };
    });
  },

  bumpVideoRevisions(assetIds) {
    if (!assetIds || assetIds.length === 0) return;
    set((s) => {
      const next = { ...s.videoRevisions };
      for (const id of assetIds) {
        next[id] = (next[id] ?? 0) + 1;
      }
      return { videoRevisions: next };
    });
  },

  async bootstrap(destination) {
    if (get().bootstrapped) return;
    if (bootstrapInFlight) return bootstrapInFlight;
    const initialCoordDest = useCoordinatorStore.getState().destination;
    set({ loading: true, error: null });
    bootstrapInFlight = (async () => {
      try {
        await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
        set({ bootstrapped: true });
      } catch (err) {
        set({
          loading: false,
          bootstrapped: true,
          error: err instanceof Error ? err.message : String(err),
        });
      } finally {
        bootstrapInFlight = null;
      }
    })();
    return bootstrapInFlight;
  },

  async refreshSidebarMeta() {
    const metaSeq = ++sidebarMetaSeq;
    const transport = getTransport();
    const refresh = Promise.all([
      transport.fetchFolders(),
      transport.fetchSmartFolders(),
      transport.fetchTagCounts(),
      transport.inboxCount(),
    ]).then(([folders, smartFolders, tagCounts, inboxCount]) => {
      if (metaSeq === sidebarMetaSeq) set({ folders, smartFolders, tagCounts, inboxCount });
    });
    sidebarMetaInFlight = refresh;
    try {
      await refresh;
    } finally {
      if (sidebarMetaInFlight === refresh) sidebarMetaInFlight = null;
    }
  },

  async refreshAssets(destination) {
    if (destination.type === 'folder' && pendingDeletedFolderIds.has(destination.id)) {
      return;
    }
    const seq = ++fetchSeq;
    const transport = getTransport();
    const prevDest = get().assetsDestination;
    const enteringOrLeavingTrash =
      (destination.type === 'trash' && prevDest?.type !== 'trash') ||
      (destination.type !== 'trash' && prevDest?.type === 'trash');
    const showLoading = !get().bootstrapped;
    if (enteringOrLeavingTrash) {
      set({
        assets: [],
        assetsDestination: null,
        error: null,
        ...(showLoading ? { loading: true } : {}),
      });
    } else if (showLoading) {
      set({ loading: true, error: null });
    } else if (!isSameDestination(prevDest, destination)) {
      set({ error: null });
    } else {
      set({ error: null });
    }
    try {
      const effectiveCriteria = buildCriteriaForDestination(destination, get().criteria);
      const [results] = await Promise.all([
        transport.fetchAssets(effectiveCriteria),
        indexRefreshInFlight,
        destination.type === 'smartFolder' ? sidebarMetaInFlight?.catch(() => {}) : undefined,
      ]);
      let fetched = results;
      if (destination.type === 'trash') {
        fetched = fetched.filter((asset) => asset.isTrashed === true);
      }
      if (destination.type === 'smartFolder') {
        const sf = get().smartFolders.find((item) => item.id === destination.id);
        if (sf) {
          fetched = fetched.filter((asset) => matchesSmartFolderRule(asset, sf.rule));
        }
      }
      if (effectiveCriteria.sortBy === 'custom') {
        fetched = applyCustomAssetOrder(fetched, get().customAssetOrder);
      }
      fetched = foldVersionStackedAssets(fetched, get().allAssets, destination);
      if (seq === fetchSeq) {
        set({ assets: fetched, assetsDestination: destination, loading: false });
        pruneGhostSelectionForDestination(destination, fetched, get().allAssets);
      }
    } catch (err) {
      if (seq === fetchSeq) {
        set({
          loading: false,
          error: err instanceof Error ? err.message : String(err),
        });
      }
    }
  },

  async refreshAll(destination) {
    indexRefreshRequested = true;
    if (!indexRefreshInFlight) {
      indexRefreshInFlight = (async () => {
        try {
          while (indexRefreshRequested) {
            indexRefreshRequested = false;
            try {
              const allAssets = await getTransport().fetchAssets(
                createDefaultFilterCriteria({ includeTrashed: true }),
              );
              set({ allAssets, versionStacksByGroupId: buildVersionStacksByGroupId(allAssets) });
            } catch (err) {
              set({ error: err instanceof Error ? err.message : String(err) });
            }
          }
        } finally {
          indexRefreshInFlight = null;
        }
      })();
    }
    const sidebar = get().refreshSidebarMeta().catch((err) => {
      set({ error: err instanceof Error ? err.message : String(err) });
    });
    await Promise.all([indexRefreshInFlight, sidebar, get().refreshAssets(destination)]);
  },

  async setCriteria(patch, destination) {
    if (patch.sortBy !== undefined) {
      persistSortOrder(patch.sortBy);
    }
    set((s) => ({ criteria: { ...s.criteria, ...patch } }));
    await get().refreshAssets(destination);
  },

  async clearVisualFilters(destination) {
    set((s) => ({
      criteria: createDefaultFilterCriteria({ sortBy: s.criteria.sortBy }),
    }));
    await get().refreshAssets(destination);
  },

  reorderCustomAssets(draggedIds, targetAssetId, zone) {
    const state = get();
    const previousSortBy = state.criteria.sortBy;
    const previousCustomOrder = [...state.customAssetOrder];
    const visibleAssets = state.assets;
    if (visibleAssets.length < 2 || draggedIds.length === 0) {
      return { changed: false, previousSortBy, previousCustomOrder };
    }

    const visibleIds = visibleAssets.map((a) => a.id);
    const visibleSet = new Set(visibleIds);
    const nonTrashedAll = state.allAssets.filter((a) => !a.isTrashed);

    let fullBaselineIds: string[];
    if (nonTrashedAll.length > visibleAssets.length) {
      const sortedAll =
        previousSortBy === 'custom'
          ? applyCustomAssetOrder(nonTrashedAll, previousCustomOrder)
          : sortAssetsByBuiltInOrder(nonTrashedAll, previousSortBy);
      const merged: string[] = [];
      let visCursor = 0;
      for (const item of sortedAll) {
        if (visibleSet.has(item.id)) {
          if (visCursor < visibleIds.length) {
            merged.push(visibleIds[visCursor++]);
          }
        } else {
          merged.push(item.id);
        }
      }
      while (visCursor < visibleIds.length) {
        merged.push(visibleIds[visCursor++]);
      }
      fullBaselineIds = normalizeCustomAssetOrder(merged);
    } else {
      fullBaselineIds = visibleIds;
    }

    const { order: nextFullOrder, changed } = computeReorderedAssetIds(
      fullBaselineIds,
      draggedIds,
      targetAssetId,
      zone,
    );
    if (!changed) {
      return { changed: false, previousSortBy, previousCustomOrder };
    }

    const nextVisibleAssets = applyCustomAssetOrder(visibleAssets, nextFullOrder);
    persistCustomAssetOrder(nextFullOrder);
    persistSortOrder('custom');
    set((s) => ({
      customAssetOrder: nextFullOrder,
      assets: nextVisibleAssets,
      criteria:
        s.criteria.sortBy === 'custom' ? s.criteria : { ...s.criteria, sortBy: 'custom' },
      reorderAnimationNonce: s.reorderAnimationNonce + 1,
    }));

    return { changed: true, previousSortBy, previousCustomOrder };
  },

  async restoreCustomSortState(order, sortBy, destination) {
    const normalized = normalizeCustomAssetOrder(order);
    persistCustomAssetOrder(normalized);
    persistSortOrder(sortBy);
    set((s) => ({
      customAssetOrder: normalized,
      criteria: { ...s.criteria, sortBy },
      reorderAnimationNonce: s.reorderAnimationNonce + 1,
    }));
    await get().refreshAssets(destination);
  },

  setSemanticSearch(enabled) {
    set({ semanticSearch: enabled });
  },

  recordTouchedTags(tags) {
    const cleaned = tags
      .map((t) => t.replace(/^[#＃]+/, '').trim())
      .filter(Boolean);
    if (cleaned.length === 0) return;

    let next = [...get().recentlyTouchedTags];
    const freq = { ...get().tagUsageFrequency };
    for (const tag of [...cleaned].reverse()) {
      const key = tag.toLowerCase();
      next = next.filter((t) => t.toLowerCase() !== key);
      next.unshift(tag);
      freq[key] = (freq[key] ?? 0) + 1;
    }
    if (next.length > 60) next = next.slice(0, 60);

    set({ recentlyTouchedTags: next, tagUsageFrequency: freq });
    if (typeof localStorage !== 'undefined') {
      try {
        localStorage.setItem(RECENT_TAGS_STORAGE_KEY, JSON.stringify(next));
        localStorage.setItem(TAG_FREQ_STORAGE_KEY, JSON.stringify(freq));
      } catch {
        // Ignore quota errors
      }
    }
  },

  async updateAssets(patch, destination, opts) {
    const initialCoordDest = useCoordinatorStore.getState().destination;
    const previous = get().assets;
    const previousAll = get().allAssets;
    const folders = get().folders;

    if (patch.addTags?.length) {
      get().recordTouchedTags(patch.addTags);
    } else if (patch.acceptSuggestedTags) {
      const idSet = new Set(patch.assetIDs);
      const accepted = previous
        .filter((a) => idSet.has(a.id))
        .flatMap((a) => a.suggestedTags);
      if (accepted.length > 0) get().recordTouchedTags(accepted);
    }

    const leavingSet = computeLeavingAssetIds(patch, destination, folders);
    const optimisticAssets = applyOptimisticPatch(previous, patch);
    const nextVisibleAssets =
      leavingSet.size > 0
        ? optimisticAssets.filter((a) => !leavingSet.has(a.id))
        : optimisticAssets;

    set({
      assets: nextVisibleAssets,
      allAssets: applyOptimisticPatch(previousAll, patch),
    });

    if (leavingSet.size > 0) {
      pruneSelectionAndStepQuickLook(previous, leavingSet);
    }

    try {
      const updated = await getTransport().updateAssets(patch);
      await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));

      if (opts?.undoMessage && opts.undoPatch) {
        const undoPatch = opts.undoPatch;
        useCoordinatorStore.getState().pushToast({
          message: opts.undoMessage,
          tone: 'info',
          actionLabel: '撤销',
          durationMs: 5500,
          onAction: () => {
            void get().updateAssets(undoPatch, useCoordinatorStore.getState().destination);
          },
        });
      }

      return updated;
    } catch (err) {
      if (useCoordinatorStore.getState().destination === initialCoordDest) {
        set({ assets: previous, allAssets: previousAll });
      } else {
        void get().refreshAll(useCoordinatorStore.getState().destination);
      }
      useCoordinatorStore.getState().pushToast({
        message: `更新失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
      throw err;
    }
  },

  async permanentlyDeleteAssets(ids, destination) {
    if (ids.length === 0) return;
    const knownById = new Map<string, AssetRecord>();
    for (const asset of get().allAssets) knownById.set(asset.id, asset);
    for (const asset of get().assets) knownById.set(asset.id, asset);
    const trashedIds = ids.filter((id) => knownById.get(id)?.isTrashed === true);
    const coord = useCoordinatorStore.getState();
    if (trashedIds.length === 0) {
      coord.pushToast({
        message: '所选素材已不在回收站，未删除',
        tone: 'warning',
      });
      return;
    }
    detachLiveVideoElementsForAssets(trashedIds);
    const initialCoordDest = coord.destination;
    try {
      const result = await getTransport().permanentlyDeleteAssets(trashedIds);
      const deleted = new Set(result.deletedIds);
      const preSkipped = ids.length - trashedIds.length;
      const skipped = preSkipped + result.skippedNonTrashedCount + result.notFoundCount;
      if (deleted.size > 0) {
        const { assets, allAssets, customAssetOrder } = get();
        const order = customAssetOrder.filter((id) => !deleted.has(id));
        if (order.length !== customAssetOrder.length) persistCustomAssetOrder(order);
        set({ assets: assets.filter((a) => !deleted.has(a.id)),
          allAssets: allAssets.filter((a) => !deleted.has(a.id)), customAssetOrder: order });
        pruneSelectionAndStepQuickLook(assets, deleted);
        coord.pruneAssetCardFrameOverrides(result.deletedIds);
      }
      await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
      coord.pushToast({
        message: !deleted.size ? '所选素材已不在回收站，未删除'
          : '已彻底删除 ' + deleted.size + ' 项素材' + (skipped ? '，' + skipped + ' 项已不在回收站，未删除' : ''),
        tone: deleted.size ? 'success' : 'warning',
      });
    } catch (err) {
      coord.pushToast({
        message: `删除失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
      throw err;
    }
  },

  async copyAssetsWithFeedback(ids, opts) {
    if (ids.length === 0) {
      return { copied: 0, failed: 0, cancelled: false };
    }
    const coord = useCoordinatorStore.getState();
    try {
      const transportOpts: { exactVersion?: boolean; source?: 'copy' | 'cut' } = {};
      if (opts?.exactVersion !== undefined) {
        transportOpts.exactVersion = opts.exactVersion;
      }
      if (opts?.source !== undefined) {
        transportOpts.source = opts.source;
      }
      const raw =
        Object.keys(transportOpts).length > 0
          ? await getTransport().copyAssetsToClipboard(ids, transportOpts)
          : await getTransport().copyAssetsToClipboard(ids);
      const result = normalizeClipboardCopyResult(raw);
      if (result.cancelled) {
        return result;
      }
      if ((opts?.source ?? 'copy') !== 'cut' && result.copied > 0) {
        set({ cutAssetIds: [] });
      }
      const feedback = formatClipboardCopyFeedback(result);
      if (feedback) {
        coord.pushToast({
          message: feedback.message,
          tone: feedback.tone,
        });
      }
      return result;
    } catch (err) {
      coord.pushToast({
        message: err instanceof Error && err.message ? err.message : '原文件下载失败，没有拷贝任何素材',
        tone: 'warning',
      });
      return { copied: 0, failed: ids.length, cancelled: false };
    }
  },

  async cutAssets(ids) {
    if (ids.length === 0) return 0;
    const unique = Array.from(new Set(ids));
    try {
      await getTransport().copyAssetsToClipboard(unique, { source: 'cut' });
    } catch {
      // Clipboard file export may fail for remote-only bookmarks; internal cut move still works
    }
    set({ cutAssetIds: unique });
    return unique.length;
  },

  async pasteCutAssets(targetFolderId, destination) {
    const ids = [...get().cutAssetIds];
    if (ids.length === 0) return 0;
    set({ cutAssetIds: [] });
    await get().updateAssets(
      {
        assetIDs: ids,
        folderAssignment: targetFolderId ? { folder: targetFolderId } : 'inbox',
      },
      destination,
    );
    return ids.length;
  },

  clearCutAssets() {
    set({ cutAssetIds: [] });
  },

  async setFoldersPinnedOffline(folderIds, pinned, destination) {
    const { folders, allAssets } = get();
    const subtreeSet = new Set<string>();
    for (const fid of folderIds) {
      for (const id of getSubtreeFolderIds(folders, fid)) {
        subtreeSet.add(id);
      }
    }
    const targetAssetIDs = allAssets
      .filter((a) => !a.isTrashed && a.folderID && subtreeSet.has(a.folderID))
      .map((a) => a.id);
    if (targetAssetIDs.length === 0) return 0;

    await get().updateAssets(
      { assetIDs: targetAssetIDs, pinnedOffline: pinned },
      destination,
    );
    if (!pinned) {
      try {
        await getTransport().evictCacheNow();
      } catch {
        // Non-fatal
      }
      await get().refreshAll(destination);
    }
    return targetAssetIDs.length;
  },

  async createFolder(name, parentId = null) {
    const folder = await getTransport().createFolder(name, parentId);
    await get().refreshSidebarMeta();
    return folder;
  },

  async renameFolder(id, newName) {
    const folder = await getTransport().renameFolder(id, newName);
    await get().refreshSidebarMeta();
    return folder;
  },

  async moveFolder(id, newParentId, insertAtIndex = null) {
    if (newParentId) {
      const subtree = getSubtreeFolderIds(get().folders, id);
      if (subtree.includes(newParentId)) {
        return get().folders;
      }
    }
    const folders = await getTransport().moveFolder(id, newParentId, insertAtIndex);
    set({ folders });
    return folders;
  },

  async updateFolderAppearance(id, colorHex, customSymbol) {
    const folder = await getTransport().updateFolderAppearance(id, colorHex, customSymbol);
    await get().refreshSidebarMeta();
    return folder;
  },

  async deleteFolder(id, trashContents, destination) {
    const folderName = get().folders.find((f) => f.id === id)?.name;
    const subtreeIds = new Set(getSubtreeFolderIds(get().folders, id));
    const removedIds = trashContents ? subtreeIds : new Set([id]);
    for (const rid of removedIds) {
      pendingDeletedFolderIds.add(rid);
    }
    try {
      await getTransport().deleteFolder(id, trashContents);
      const liveDest = useCoordinatorStore.getState().destination ?? destination;
      const resolvedDest: SidebarDestination =
        liveDest.type === 'folder' && removedIds.has(liveDest.id)
          ? { type: 'allItems' }
          : liveDest;
      if (resolvedDest !== liveDest) {
        useCoordinatorStore.getState().setDestination(resolvedDest);
      }
      for (const rid of removedIds) {
        pendingDeletedFolderIds.delete(rid);
      }
      await get().refreshAll(resolvedDest);
      useCoordinatorStore.getState().pushToast({
        message: trashContents
          ? folderName
            ? `已删除「${folderName}」及其中素材（已移至回收站）`
            : '已删除文件夹及其中素材'
          : folderName
            ? `已删除「${folderName}」，素材已退回收件箱`
            : '文件夹已删除，素材已退回收件箱',
        tone: 'info',
      });
    } catch (err) {
      for (const rid of removedIds) {
        pendingDeletedFolderIds.delete(rid);
      }
      useCoordinatorStore.getState().pushToast({
        message: `删除文件夹失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
      throw err;
    }
  },

  async saveSmartFolder(folder, destination) {
    const smartFolders = await getTransport().saveSmartFolder(folder);
    set({ smartFolders });
    if (destination.type === 'smartFolder' && destination.id === folder.id) {
      await get().refreshAssets(destination);
    }
  },

  async deleteSmartFolder(id, destination) {
    const smartFolders = await getTransport().deleteSmartFolder(id);
    set({ smartFolders });
    if (destination.type === 'smartFolder' && destination.id === id) {
      useCoordinatorStore.getState().setDestination({ type: 'allItems' });
      await get().refreshAssets({ type: 'allItems' });
    }
  },

  async ingestFiles(paths, targetFolderId = null, destination) {
    if (paths.length === 0) return [];
    const initialCoordDest = useCoordinatorStore.getState().destination;
    const prevFolderIds = new Set(get().folders.map((f) => f.id));
    const created = await getTransport().ingestFiles(paths, targetFolderId, null);
    await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
    const newFolders = get().folders.filter((f) => !prevFolderIds.has(f.id));
    let message: string;
    if (newFolders.length > 0 && created.length > 0) {
      message =
        newFolders.length === 1
          ? `已建文件夹「${newFolders[0].name}」并导入 ${created.length} 项素材`
          : `已建 ${newFolders.length} 个文件夹并导入 ${created.length} 项素材`;
    } else if (newFolders.length > 0) {
      message =
        newFolders.length === 1
          ? `已建立文件夹「${newFolders[0].name}」`
          : `已建立 ${newFolders.length} 个文件夹`;
    } else {
      message = `已导入 ${created.length} 项素材`;
    }
    useCoordinatorStore.getState().pushToast({
      message,
      tone: 'success',
    });
    return created;
  },

  async ingestUrl(url, title = null, notes = null, targetFolderId = null, destination, opts = {}) {
    const initialCoordDest = useCoordinatorStore.getState().destination;
    const created = await getTransport().ingestUrl(url, title, notes, targetFolderId, null);
    await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
    if (!opts.silentToast) {
      useCoordinatorStore.getState().pushToast({
        message: '已采集网页链接',
        tone: 'success',
      });
    }
    return created;
  },

  async ingestText(title, text, sourceUrl = null, targetFolderId = null, destination) {
    const initialCoordDest = useCoordinatorStore.getState().destination;
    const created = await getTransport().ingestText(title, text, sourceUrl, targetFolderId, null);
    await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
    useCoordinatorStore.getState().pushToast({
      message: '已保存文本笔记',
      tone: 'success',
    });
    return created;
  },

  async ingestSwatch(hex, title = null, targetFolderId = null, destination) {
    const initialCoordDest = useCoordinatorStore.getState().destination;
    const created = await getTransport().ingestSwatch(hex, title, targetFolderId, null);
    await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
    useCoordinatorStore.getState().pushToast({
      message: `已保存色卡 ${hex.toUpperCase()}`,
      tone: 'success',
    });
    return created;
  },

  async ingestImageBase64(
    dataBase64,
    suggestedName,
    sourceUrl = null,
    targetFolderId = null,
    destination,
    opts = {},
  ) {
    const initialCoordDest = useCoordinatorStore.getState().destination;
    const created = await getTransport().ingestImageBase64(
      dataBase64,
      suggestedName,
      sourceUrl,
      targetFolderId,
      null,
    );
    await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
    if (!opts.silentToast) {
      useCoordinatorStore.getState().pushToast({
        message: '已从剪贴板导入图片',
        tone: 'success',
      });
    }
    return created;
  },

  async extractSocialAttachment(
    postAsset,
    attachment,
    index,
    destination,
    videoPreference,
    opts,
  ) {
    const post = postAsset.richMetadata?.socialPost;
    if (!post || !attachment.url) return null;
    const isXiaohongshu = post.platform === 'xiaohongshu';
    const isDouyin = post.platform === 'douyin';
    const isVideoPlatform = isVideoSocialPlatform(post.platform);
    const isStreamingVideo = isZeroDownloadVideoBookmark(post);
    const platformLabel = isXiaohongshu
      ? '小红书'
      : isDouyin
        ? '抖音'
        : post.platform === 'youtube'
          ? 'YouTube'
          : post.platform === 'bilibili'
            ? 'Bilibili'
            : post.platform === 'pixiv'
              ? 'Pixiv'
              : post.platform === 'instagram'
                ? 'Instagram'
                : post.platform === 'x'
                  ? 'X'
                  : post.platform === 'threads'
                    ? 'Threads'
                    : post.platform === 'bluesky'
                      ? 'Bluesky'
                      : typeof post.platform === 'string' && post.platform.trim()
                        ? post.platform.trim()
                        : '社交动态';
    const postNoun = isXiaohongshu
      ? '笔记'
      : isVideoPlatform
        ? '视频'
        : isDouyin || post.platform === 'pixiv'
          ? '作品'
          : post.platform === 'x' ||
              post.platform === 'threads' ||
              post.platform === 'bluesky' ||
              post.platform === 'instagram'
            ? '推文'
            : '动态';
    const kindLabel =
      attachment.kind === 'video' ? '视频' : attachment.kind === 'gif' ? '动图' : '图片';
    const displayHandle = formatSocialDisplayHandle(post);
    const authorLabel = displayHandle ?? (post.authorName?.trim() || platformLabel);
    const extractedTitle = isStreamingVideo
      ? post.articleTitle?.trim() || postAsset.title || `${authorLabel} 视频`
      : `${authorLabel} ${kindLabel} #${index + 1}`;
    const authorLine = displayHandle
      ? `${post.authorName} (${displayHandle})`
      : post.authorName?.trim() || platformLabel;
    const attributionNotes = [
      `来源${postNoun}：${authorLine} · ${platformLabel}`,
      isVideoPlatform ? post.videoSummary?.trim() || post.bodyText.trim() : post.bodyText.trim(),
      `原${postNoun}链接：${post.originalURL}`,
    ]
      .filter(Boolean)
      .join('\n\n');

    const initialCoordDest = useCoordinatorStore.getState().destination;
    const attachments = getEffectiveSocialAttachments(post);
    const detachedExistingLocalVideo =
      attachment.kind === 'video' && hasLocalVideoOriginal(postAsset);
    if (detachedExistingLocalVideo) {
      detachLiveVideoElementsForAssets([postAsset.id]);
    }
    try {
      const result = videoPreference
        ? await getTransport().extractLinkMediaAttachment(
            postAsset.id,
            attachment.url,
            attachment.kind,
            attachments.length > 1 ? index : null,
            videoPreference,
          )
        : await getTransport().extractLinkMediaAttachment(
            postAsset.id,
            attachment.url,
            attachment.kind,
            attachments.length > 1 ? index : null,
          );
      if (!result) {
        if (detachedExistingLocalVideo) {
          get().bumpVideoRevisions([postAsset.id]);
          get().bumpMediaRevision();
        }
        return null;
      }
      if (result.id === postAsset.id) {
        // Video was downloaded and combined directly onto this source website/post asset.
        // Preserve the user's existing title/notes/tags without overwriting them.
        get().patchSingleAssetInMemory(result);
        get().bumpVideoRevisions([postAsset.id]);
        get().bumpMediaRevision();
        await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
        void useSyncAIStore.getState().refreshDownloadedVideoCache();
        return result;
      }
      if (detachedExistingLocalVideo) {
        get().bumpVideoRevisions([postAsset.id]);
        get().bumpMediaRevision();
      }
      await getTransport().updateAssets({
        assetIDs: [result.id],
        title: extractedTitle,
        notes: attributionNotes,
        addTags: [platformLabel],
      });
      await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
      return { ...result, title: extractedTitle, notes: attributionNotes };
    } catch (err) {
      if (detachedExistingLocalVideo) {
        get().bumpVideoRevisions([postAsset.id]);
        get().bumpMediaRevision();
      }
      if (!opts?.silentToast) {
        useCoordinatorStore.getState().pushToast({
          message: `提取${postNoun}媒体失败：${err instanceof Error ? err.message : String(err)}`,
          tone: 'error',
        });
      }
      if (opts?.rethrow) throw err;
      return null;
    }
  },

  async extractAllSocialAttachments(postAsset, destination) {
    const report = await get().batchExtractLinkMedia([postAsset.id], destination);
    return report.extractedAssets;
  },

  async extractWebAttachment(
    webAsset,
    attachment,
    index,
    destination,
    videoPreference,
    opts,
  ) {
    if (!attachment.url) return null;
    const initialCoordDest = useCoordinatorStore.getState().destination;
    const total = webAsset.richMetadata?.webPage?.attachments?.length ?? 1;
    const detachedExistingLocalVideo =
      attachment.kind === 'video' && hasLocalVideoOriginal(webAsset);
    if (detachedExistingLocalVideo) {
      detachLiveVideoElementsForAssets([webAsset.id]);
    }
    try {
      const result = videoPreference
        ? await getTransport().extractLinkMediaAttachment(
            webAsset.id,
            attachment.url,
            attachment.kind,
            total > 1 ? index : null,
            videoPreference,
          )
        : await getTransport().extractLinkMediaAttachment(
            webAsset.id,
            attachment.url,
            attachment.kind,
            total > 1 ? index : null,
          );
      if (result && result.id === webAsset.id) {
        get().patchSingleAssetInMemory(result);
        get().bumpVideoRevisions([webAsset.id]);
        get().bumpMediaRevision();
      } else if (detachedExistingLocalVideo) {
        get().bumpVideoRevisions([webAsset.id]);
        get().bumpMediaRevision();
      }
      await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
      void useSyncAIStore.getState().refreshDownloadedVideoCache();
      return result;
    } catch (err) {
      if (detachedExistingLocalVideo) {
        get().bumpVideoRevisions([webAsset.id]);
        get().bumpMediaRevision();
      }
      if (!opts?.silentToast) {
        useCoordinatorStore.getState().pushToast({
          message: `提取网页媒体失败：${err instanceof Error ? err.message : String(err)}`,
          tone: 'error',
        });
      }
      if (opts?.rethrow) throw err;
      return null;
    }
  },

  async batchExtractLinkMedia(assetIds, destination) {
    const initialCoordDest = useCoordinatorStore.getState().destination;
    const report = await getTransport().batchExtractLinkMedia(assetIds);
    const idSet = new Set(assetIds);
    for (const item of report.extractedAssets) {
      if (idSet.has(item.id)) {
        get().patchSingleAssetInMemory(item);
      }
    }
    await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
    void useSyncAIStore.getState().refreshDownloadedVideoCache();
    return report;
  },

  async releaseBookmarkLocalVideos(assetIds, destination, opts) {
    if (assetIds.length === 0) return null;
    const allowPinned = opts?.allowPinned ?? true;
    const state = get();
    const byId = new Map<string, AssetRecord>();
    for (const a of state.allAssets) byId.set(a.id, a);
    for (const a of state.assets) byId.set(a.id, a);
    const detachIds = assetIds.filter((id) => {
      const rec = byId.get(id);
      if (!rec) return true;
      if (rec.mediaKind !== 'webBookmark') return false;
      return allowPinned || !rec.pinnedOffline;
    });
    if (detachIds.length > 0) {
      detachLiveVideoElementsForAssets(detachIds);
    }
    const initialCoordDest = useCoordinatorStore.getState().destination;
    const targetDest = destination ?? initialCoordDest;
    try {
      const transport = getTransport();
      const report = await transport.releaseBookmarkLocalVideos(assetIds, allowPinned);
      const nextList = await transport.listDownloadedVideoCache().catch(() => undefined);
      useSyncAIStore.getState().applyCacheStatsSnapshot(report.cacheStats, nextList);
      await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, targetDest));
      if (report.releasedAssetIds.length > 0) {
        get().bumpVideoRevisions(report.releasedAssetIds);
      } else if (detachIds.length > 0) {
        get().bumpVideoRevisions(detachIds);
        get().bumpMediaRevision();
      }
      if (!opts?.silentToast) {
        const count = report.releasedAssetIds.length;
        if (count > 0) {
          const mb =
            report.freedBytes >= 1024 ** 3
              ? `${(report.freedBytes / 1024 ** 3).toFixed(2)} GB`
              : report.freedBytes >= 1024 ** 2
                ? `${(report.freedBytes / 1024 ** 2).toFixed(1)} MB`
                : report.freedBytes >= 1024
                  ? `${(report.freedBytes / 1024).toFixed(1)} KB`
                  : `${report.freedBytes} B`;
          useCoordinatorStore.getState().pushToast({
            message:
              count === 1
                ? `已释放本地视频空间（${mb}），封面、笔记与片段标注已完整保留`
                : `已释放 ${count} 个本地视频（共 ${mb}），书签与片段标注已完整保留`,
            tone: 'success',
            durationMs: 3600,
          });
        } else if (report.skippedPinnedCount > 0) {
          useCoordinatorStore.getState().pushToast({
            message: '所选视频均已设为「始终保留在本地」，未释放',
            tone: 'info',
          });
        } else {
          useCoordinatorStore.getState().pushToast({
            message: '没有可释放的已下载本地视频缓存',
            tone: 'info',
          });
        }
      }
      return report;
    } catch (err) {
      useCoordinatorStore.getState().pushToast({
        message: err instanceof Error ? err.message : '释放本地视频空间失败',
        tone: 'error',
      });
      return null;
    }
  },

  async releaseAllDownloadedVideoCache(includePinned = false, destination) {
    const cachedVideoItems = useSyncAIStore.getState().downloadedVideoCache;
    const targetIds = new Set<string>();
    for (const item of cachedVideoItems) {
      if (includePinned || !item.pinnedOffline) {
        targetIds.add(item.assetId);
      }
    }
    const libState = get();
    for (const a of [...libState.allAssets, ...libState.assets]) {
      if (
        !a.isTrashed &&
        a.mediaKind === 'webBookmark' &&
        hasLocalVideoOriginal(a) &&
        (includePinned || !a.pinnedOffline)
      ) {
        targetIds.add(a.id);
      }
    }
    if (targetIds.size > 0) {
      detachLiveVideoElementsForAssets([...targetIds]);
    }
    const initialCoordDest = useCoordinatorStore.getState().destination;
    const targetDest = destination ?? initialCoordDest;
    try {
      const transport = getTransport();
      const report = await transport.releaseAllDownloadedVideoCache(includePinned);
      const nextList = await transport.listDownloadedVideoCache().catch(() => undefined);
      useSyncAIStore.getState().applyCacheStatsSnapshot(report.cacheStats, nextList);
      await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, targetDest));
      if (report.releasedAssetIds.length > 0) {
        get().bumpVideoRevisions(report.releasedAssetIds);
      } else if (targetIds.size > 0) {
        get().bumpVideoRevisions([...targetIds]);
        get().bumpMediaRevision();
      }
      const count = report.releasedAssetIds.length;
      if (count > 0) {
        const mb =
          report.freedBytes >= 1024 ** 3
            ? `${(report.freedBytes / 1024 ** 3).toFixed(2)} GB`
            : report.freedBytes >= 1024 ** 2
              ? `${(report.freedBytes / 1024 ** 2).toFixed(1)} MB`
              : report.freedBytes >= 1024
                ? `${(report.freedBytes / 1024).toFixed(1)} KB`
                : `${report.freedBytes} B`;
        const skippedNote =
          report.skippedPinnedCount > 0
            ? `（已跳过 ${report.skippedPinnedCount} 个常驻本地视频）`
            : '';
        useCoordinatorStore.getState().pushToast({
          message: `已释放 ${count} 个本地视频缓存，共释放 ${mb} 空间${skippedNote}`,
          tone: 'success',
          durationMs: 3800,
        });
      } else if (report.skippedPinnedCount > 0) {
        useCoordinatorStore.getState().pushToast({
          message: `当前 ${report.skippedPinnedCount} 个已下载视频均已设为常驻本地，暂无可释放的临时视频缓存`,
          tone: 'info',
        });
      } else {
        useCoordinatorStore.getState().pushToast({
          message: '当前没有已下载的本地视频缓存',
          tone: 'info',
        });
      }
      return report;
    } catch (err) {
      useCoordinatorStore.getState().pushToast({
        message: err instanceof Error ? err.message : '批量释放视频缓存失败',
        tone: 'error',
      });
      return null;
    }
  },

  async importPureRefScenes(paths, targetFolderId = null, createMoodboard = true, destination) {
    if (paths.length === 0) return [];
    const initialCoordDest = useCoordinatorStore.getState().destination;
    const results = await getTransport().importPureRefScenes(
      paths,
      targetFolderId,
      createMoodboard,
    );
    await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
    return results;
  },

  async exportAssetsToPureRef(assetIds, destinationPath) {
    return getTransport().exportAssetsToPureRef(assetIds, destinationPath);
  },

  async refreshRichAsset(id) {
    const updated = await getTransport().refreshRichAsset(id);
    get().patchSingleAssetInMemory(updated);
    get().bumpThumbnailRevisions([id]);
    useCoordinatorStore.getState().pushToast({
      message: '已刷新外部元数据',
      tone: 'success',
    });
    return updated;
  },

  async updateAssetCoverImage(assetId, imageBase64, timestampSeconds = null) {
    try {
      const updated = await getTransport().updateAssetCoverImage(assetId, imageBase64);
      get().patchSingleAssetInMemory(updated);
      get().bumpThumbnailRevisions([assetId]);
      const msg =
        typeof timestampSeconds === 'number' &&
        Number.isFinite(timestampSeconds) &&
        timestampSeconds > 0
          ? `已将 ${formatVideoTimestamp(timestampSeconds)} 画面设为素材封面`
          : '已将当前画面设为素材封面';
      useCoordinatorStore.getState().pushToast({
        message: msg,
        tone: 'success',
      });
      return updated;
    } catch (err) {
      useCoordinatorStore.getState().pushToast({
        message: `设置封面失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
      return null;
    }
  },

  async upsertVideoClipAnnotation(assetId, input) {
    try {
      const updated = await getTransport().upsertVideoClipAnnotation(assetId, input);
      get().patchSingleAssetInMemory(updated);
      useCoordinatorStore.getState().pushToast({
        message: input.clipId ? '已更新视频片段标注' : '已保存视频片段标注',
        tone: 'success',
      });
      return updated;
    } catch (err) {
      useCoordinatorStore.getState().pushToast({
        message: `保存片段标注失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
      return null;
    }
  },

  async deleteVideoClipAnnotation(assetId, clipId) {
    try {
      const updated = await getTransport().deleteVideoClipAnnotation(assetId, clipId);
      get().patchSingleAssetInMemory(updated);
      useCoordinatorStore.getState().pushToast({
        message: '已删除视频片段标注',
        tone: 'info',
      });
      return updated;
    } catch (err) {
      useCoordinatorStore.getState().pushToast({
        message: `删除片段标注失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
      return null;
    }
  },

  async hydrateImageMetadata(id) {
    const updated = await getTransport().hydrateImageMetadata(id);
    if (updated) {
      get().patchSingleAssetInMemory(updated);
    }
    return updated;
  },

  async hydrateVideoMetadata(id) {
    const updated = await getTransport().hydrateVideoMetadata(id);
    if (updated) {
      get().patchSingleAssetInMemory(updated);
    }
    return updated;
  },

  async enrichAssets(assetIds, destination) {
    const uniqueIds = [...new Set(assetIds.filter((id) => Boolean(id && id.trim())))];
    if (uniqueIds.length === 0) return [];

    const syncAI = useSyncAIStore.getState();
    const byId = new Map<string, AssetRecord>();
    for (const a of get().allAssets) byId.set(a.id, a);
    for (const a of get().assets) byId.set(a.id, a);
    const targets = uniqueIds
      .map((id) => byId.get(id))
      .filter((a): a is AssetRecord => Boolean(a));
    const status = resolveEnrichEngineStatus(syncAI.aiState, syncAI.typesafeState, targets);
    if (!status.canEnrich) {
      useCoordinatorStore.getState().pushToast({
        message: '请先在「设置 → AI 智能」配置云端 AI 或开启 Jev 零幻觉闭集打标',
        tone: 'info',
      });
      return [];
    }

    const label = status.label ?? 'AI 打标';
    const chunkSize = status.concurrency;
    const initialCoordDest = useCoordinatorStore.getState().destination;

    set({
      enrichingAssetIds: uniqueIds,
      enrichProgress: { completed: 0, total: uniqueIds.length },
      enrichEngineLabel: label,
    });

    const enrichedAll: AssetRecord[] = [];
    try {
      let completed = 0;
      for (let i = 0; i < uniqueIds.length; i += chunkSize) {
        const slice = uniqueIds.slice(i, i + chunkSize);
        const batch = await getTransport().enrichAssets(slice);
        for (const item of batch) {
          get().patchSingleAssetInMemory(item);
          enrichedAll.push(item);
        }
        completed = Math.min(uniqueIds.length, completed + slice.length);
        set({ enrichProgress: { completed, total: uniqueIds.length } });
      }
      await get().refreshSidebarMeta();
      if (enrichedAll.length > 0) {
        useCoordinatorStore.getState().pushToast({
          message: `${label}完成（已更新 ${enrichedAll.length} 项素材）`,
          tone: 'success',
        });
      } else {
        useCoordinatorStore.getState().pushToast({
          message: `${label}已完成，未产生新的候选标签`,
          tone: 'info',
        });
      }
      if (destination.type === 'untagged' && enrichedAll.some((a) => a.tags.length > 0)) {
        await get().refreshAssets(resolvePostAwaitDestination(initialCoordDest, destination));
      }
      return enrichedAll;
    } catch (err) {
      useCoordinatorStore.getState().pushToast({
        message: `${label}失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
      return enrichedAll;
    } finally {
      set({
        enrichingAssetIds: [],
        enrichProgress: null,
        enrichEngineLabel: null,
      });
    }
  },

  async markAssetOpened(id) {
    const updated = await getTransport().markAssetOpened(id);
    if (updated) {
      get().patchSingleAssetInMemory(updated);
    }
  },

  patchSingleAssetInMemory(asset) {
    set((s) => {
      const inAssets = s.assets.some((item) => item.id === asset.id);
      const inAllAssets = s.allAssets.some((item) => item.id === asset.id);
      const nextAll = inAllAssets
        ? s.allAssets.map((item) => (item.id === asset.id ? asset : item))
        : [...s.allAssets, asset];
      return {
        assets: inAssets ? s.assets.map((item) => (item.id === asset.id ? asset : item)) : s.assets,
        allAssets: nextAll,
        versionStacksByGroupId: buildVersionStacksByGroupId(nextAll),
      };
    });
  },

  versionStackSiblings(assetId) {
    const state = get();
    const pool = state.allAssets.length > 0 ? state.allAssets : state.assets;
    return getVersionStackSiblingsFromPool(pool, assetId);
  },

  primaryVersionAsset(assetId) {
    const siblings = get().versionStackSiblings(assetId);
    return resolvePrimaryVersionAsset(siblings);
  },

  newerThanPrimaryCount(assetId) {
    const siblings = get().versionStackSiblings(assetId);
    return computeNewerThanPrimaryCount(siblings);
  },

  async detectVersionStackCandidate(input) {
    return getTransport().detectVersionStackCandidate(input);
  },

  async manageVersionStack(mutation, destination) {
    const coord = useCoordinatorStore.getState();
    const initialCoordDest = coord.destination;
    const updated = await getTransport().manageVersionStack(mutation);
    for (const item of updated) {
      get().patchSingleAssetInMemory(item);
    }
    await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
    return updated;
  },

  async joinVersionStack({
    assetIds,
    targetAssetOrGroupId,
    editorName = null,
    changeNote = null,
    versionLabel = null,
    pinAsPrimary = false,
    adoptTargetFolder = true,
    destination,
  }) {
    return get().manageVersionStack(
      {
        action: 'join',
        assetIDs: assetIds,
        targetAssetOrGroupID: targetAssetOrGroupId,
        editorName,
        changeNote,
        versionLabel,
        pinAsPrimary,
        adoptTargetFolder,
      },
      destination,
    );
  },

  async createVersionStack({
    assetIds,
    primaryAssetId = null,
    editorName = null,
    changeNote = null,
    destination,
  }) {
    return get().manageVersionStack(
      {
        action: 'create',
        assetIDs: assetIds,
        primaryAssetID: primaryAssetId,
        editorName,
        changeNote,
        adoptTargetFolder: true,
      },
      destination,
    );
  },

  async setPrimaryVersion(assetId, destination) {
    return get().manageVersionStack(
      {
        action: 'setPrimary',
        assetIDs: [assetId],
        primaryAssetID: assetId,
        pinAsPrimary: true,
      },
      destination,
    );
  },

  async unstackVersion(assetId, destination) {
    return get().manageVersionStack(
      {
        action: 'unstack',
        assetIDs: [assetId],
      },
      destination,
    );
  },

  async updateVersionMetadata({
    assetId,
    versionLabel = null,
    editorName = null,
    changeNote = null,
    destination,
  }) {
    return get().manageVersionStack(
      {
        action: 'updateMeta',
        assetIDs: [assetId],
        versionLabel,
        editorName,
        changeNote,
      },
      destination,
    );
  },

  async importNewVersionForAsset({
    targetAssetId,
    filePaths,
    editorName = null,
    changeNote = null,
    pinAsPrimary = true,
    destination,
  }) {
    if (filePaths.length === 0) return [];
    const coord = useCoordinatorStore.getState();
    const initialCoordDest = coord.destination;
    const pool = get().allAssets.length > 0 ? get().allAssets : get().assets;
    const targetAsset = pool.find((a) => a.id === targetAssetId) ?? null;
    const targetFolderId = targetAsset?.folderID ?? null;
    const ingested = await getTransport().ingestFiles(filePaths, targetFolderId, null);
    if (ingested.length === 0) return [];
    const targetGroupOrId = targetAsset?.richMetadata?.versionStack?.groupID ?? targetAssetId;
    return get().manageVersionStack(
      {
        action: 'join',
        assetIDs: ingested.map((a) => a.id),
        targetAssetOrGroupID: targetGroupOrId,
        editorName,
        changeNote,
        pinAsPrimary,
        adoptTargetFolder: true,
      },
      resolvePostAwaitDestination(initialCoordDest, destination),
    );
  },

  async readStructuredDocument(assetId) {
    return getTransport().readStructuredDocument(assetId);
  },

  async compareDocumentVersions(input) {
    return getTransport().compareDocumentVersions(input);
  },

  async synthesizeDocumentVersion({ destination, ...input }) {
    const coord = useCoordinatorStore.getState();
    const initialCoordDest = coord.destination;
    const result = await getTransport().synthesizeDocumentVersion(input);
    for (const item of result.updatedStackAssets) {
      get().patchSingleAssetInMemory(item);
    }
    await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, destination));
    return result;
  },

  showLocalImportMoveReportToast(report, importedSummary) {
    const summary = formatLocalImportMoveSummary(report, importedSummary);
    if (!summary) return;
    useCoordinatorStore.getState().pushToast({
      message: summary,
      tone: report.unverified > 0 || report.failed > 0 ? 'warning' : 'success',
      durationMs: report.unverified > 0 || report.failed > 0 ? 5200 : 3200,
    });
  },

  async importLocalFilesWithMode(paths, opts = {}) {
    if (paths.length === 0) return [];
    const transport = getTransport();
    const coord = useCoordinatorStore.getState();
    if (!coord.appPreferencesLoaded) {
      await coord.loadAppPreferences();
    }
    const surface: LocalImportSurface = opts.surface ?? 'mainWindow';
    let movable: string[] = [];
    let linkable: string[] = [];
    try {
      ({ movable, linkable } = await transport.inspectLocalImportSources(paths));
    } catch {
      movable = [];
    }
    const preference = useCoordinatorStore.getState().localImportMode;
    const resolution = resolveLocalImportMode(
      preference,
      surface,
      opts.overrideMode ?? null,
      movable.length > 0,
      linkable.length > 0,
    );

    let mode = resolution;
    if (resolution === 'ask') {
      const choice = await useCoordinatorStore.getState().promptLocalImportMode(paths.length, movable.length, linkable.length);
      if (choice.action === 'cancel') {
        return [];
      }
      if (choice.remember) {
        await useCoordinatorStore.getState().setLocalImportMode(choice.action);
      }
      mode = choice.action;
    }

    const targetFolderId = opts.targetFolderId ?? null;
    const targetBoardId = opts.targetBoardId ?? null;
    const destLabel = targetFolderId
      ? get().folders.find((f) => f.id === targetFolderId)?.name ?? '文件夹'
      : '收件箱';
    const formatSummary = (count: number) =>
      opts.summaryFormatter ? opts.summaryFormatter(count) : `已导入「${destLabel}」(${count} 项)`;
    let created: AssetRecord[];
    if (targetBoardId || mode === 'link' || mode === 'move' || opts.summaryFormatter) {
      const initialCoordDest = useCoordinatorStore.getState().destination;
      created = await transport.ingestFiles(paths, targetFolderId, targetBoardId, mode);
      await get().refreshAll(resolvePostAwaitDestination(initialCoordDest, opts.destination));
      const importedSummary = formatSummary(created.length);
      if (created.length > 0 && mode === 'link') {
        useCoordinatorStore.getState().pushToast({
          message: formatLinkedImportSummary(created, importedSummary) ?? importedSummary,
          tone: 'success',
        });
      } else if (created.length > 0 && mode !== 'move') {
        useCoordinatorStore.getState().pushToast({
          message: importedSummary,
          tone: 'success',
        });
      }
    } else {
      created = await get().ingestFiles(paths, targetFolderId, opts.destination);
    }

    if (mode === 'move' && created.length > 0) {
      const importedSummary = formatSummary(created.length);
      if (movable.length > 0) {
        try {
          const importedHashes = created
            .map((a) => a.contentHash)
            .filter((h): h is string => typeof h === 'string' && h.length > 0);
          const report = await transport.trashVerifiedImportSources(movable, importedHashes);
          get().showLocalImportMoveReportToast(report, importedSummary);
        } catch (err) {
          const errMsg = err instanceof Error ? err.message : String(err ?? '').trim();
          useCoordinatorStore.getState().pushToast({
            message: errMsg
              ? `${importedSummary}；无法将原文件移至系统回收站，已保留原文件（${errMsg}）`
              : `${importedSummary}；无法将原文件移至系统回收站，已保留原文件`,
            tone: 'warning',
          });
        }
      } else {
        useCoordinatorStore.getState().pushToast({
          message: importedSummary,
          tone: 'success',
        });
      }
    }

    return created;
  },

  async openAssetsWithDefaultApp(assetIds, opts = {}) {
    const preferStackPrimary = opts.preferStackPrimary ?? true;
    const silentErrorToast = opts.silentErrorToast ?? false;
    const pool = get().allAssets.length > 0 ? get().allAssets : get().assets;
    const byId = new Map(pool.map((a) => [a.id, a]));
    const resolvedIds: string[] = [];
    const seen = new Set<string>();

    for (const rawId of assetIds) {
      const asset = byId.get(rawId);
      let targetId = rawId;
      if (asset && preferStackPrimary && asset.richMetadata?.versionStack?.groupID) {
        const groupId = asset.richMetadata.versionStack.groupID;
        const members = pool.filter((a) => a.richMetadata?.versionStack?.groupID === groupId);
        const primary = resolvePrimaryVersionAsset(members);
        if (primary) {
          targetId = primary.id;
        }
      }
      if (!seen.has(targetId)) {
        seen.add(targetId);
        resolvedIds.push(targetId);
      }
    }

    if (resolvedIds.length === 0) {
      return { opened: 0, failed: 0, error: null };
    }

    try {
      const result = await getTransport().openAssetsWithDefaultApp(resolvedIds);
      if (result.failed > 0 && !silentErrorToast) {
        useCoordinatorStore.getState().pushToast({
          message: result.error?.includes('连接的原文件不可用')
            ? result.error
            : '无法打开：原文件不可用',
          tone: 'error',
        });
      }
      return result;
    } catch {
      if (!silentErrorToast) {
        useCoordinatorStore.getState().pushToast({
          message: '无法打开：原文件不可用',
          tone: 'error',
        });
      }
      return { opened: 0, failed: resolvedIds.length, error: '原文件不可用' };
    }
  },

  async activateAssetFromDoubleClick(asset, opts = {}) {
    const preferStackPrimary = opts.preferStackPrimary ?? true;
    const pool = get().allAssets.length > 0 ? get().allAssets : get().assets;
    let target = asset;
    if (preferStackPrimary && asset.richMetadata?.versionStack?.groupID) {
      const groupId = asset.richMetadata.versionStack.groupID;
      const members = pool.filter((a) => a.richMetadata?.versionStack?.groupID === groupId);
      const primary = resolvePrimaryVersionAsset(members);
      if (primary) {
        target = primary;
      }
    }

    if (isPlainWebBookmark(target) && target.sourceURL) {
      const transport = getTransport();
      const domain = (() => {
        if (target.sourceDomain) return target.sourceDomain.replace(/^www\./i, '');
        try {
          return new URL(target.sourceURL).hostname.replace(/^www\./i, '');
        } catch {
          return '网页书签';
        }
      })();
      void transport.markAssetOpened(target.id);
      try {
        await transport.openExternalUrl(target.sourceURL);
        useCoordinatorStore.getState().pushToast({
          message: `已在默认浏览器中打开 ${domain}`,
          tone: 'info',
        });
        return;
      } catch {
        // Fall back to Quick Look below
      }
    }

    if (prefersExternalOpenOnDoubleClick(target)) {
      const result = await get().openAssetsWithDefaultApp([target.id], {
        preferStackPrimary: false,
        silentErrorToast: true,
      });
      if (result.opened > 0) {
        return;
      }
    }

    useCoordinatorStore.getState().openQuickLook(target.id, opts.originRect ?? null);
  },

  async renameOriginalFile(assetId, toTitle) {
    try {
      const updated = await getTransport().renameOriginalFile(assetId, toTitle);
      get().patchSingleAssetInMemory(updated);
      return updated;
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      useCoordinatorStore.getState().pushToast({
        message: `无法重命名文件：${msg}`,
        tone: 'error',
      });
      return null;
    }
  },
}));

// Synchronously clear stale search text whenever the user navigates to a different sidebar
// destination (unless `preserveSearch: true` was explicitly passed, e.g. searching from Moodboards).
useCoordinatorStore.subscribe((state, prev) => {
  if (state.destinationClearSearchNonce !== prev.destinationClearSearchNonce) {
    const current = useLibraryStore.getState();
    if (current.criteria.searchQuery !== '') {
      useLibraryStore.setState({
        criteria: { ...current.criteria, searchQuery: '' },
      });
    }
  }
});
