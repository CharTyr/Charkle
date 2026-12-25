import { setBoardLeaveGuard } from './boardNavigation';
import { create } from 'zustand';
import { getTransport, isTauriRuntime } from '../api/transport';
import {
  alignBoardNodes,
  clampMoodboardZoom,
  dealFrames,
  distributeBoardNodes,
  duplicateBoardNodes,
  groupBoardNodes,
  moveBoardNodeLayer,
  nodeBoundingBox,
  nudgeBoardNodes,
  parseBoardFragmentJson,
  pasteBoardFragment,
  reverseBoardConnector,
  scaleBoardNodes,
  ungroupBoardNodes,
  type BoardAlignEdge,
  type BoardDistributeAxis,
  type BoardFragment,
  type BoardLayerAction,
} from '../features/moodboard/boardCommands';
import {
  extractBoardPaletteFromAssets,
  freezeIntoFreeform,
  normalizeDegrees,
  tidyNodesInFreeform,
} from '../features/moodboard/editorial';
import {
  isAutoEditorialMode,
  msToCocoaSeconds,
  type AssetRecord,
  type AutoLayoutConfig,
  type BoardConnector,
  type BoardLayoutMode,
  type BoardNode,
  type BoardPoint,
  type BoardRect,
  type GroupTint,
  type InkStroke,
  type MoodboardAgentStep,
  type MoodboardCurationRequest,
  type MoodboardDocument,
  type MoodboardProposal,
  type MoodboardSummary,
  type NoteStyle,
  type ScoredAsset,
} from '../types/domain';
import { useCoordinatorStore } from './coordinatorStore';
import { useLibraryStore } from './libraryStore';

const MAX_UNDO_HISTORY = 80;
const UNDO_COALESCE_WINDOW_MS = 1200;

export interface MoodboardUndoMeta {
  actionName?: string;
  coalescingKey?: string;
  timestamp: number;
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

function finiteOr(value: unknown, fallback: number): number {
  return typeof value === 'number' && Number.isFinite(value) ? value : fallback;
}

function normalizeNode(raw: BoardNode): BoardNode {
  const frame = raw.frame ?? { x: 40, y: 40, width: 240, height: 180 };
  const safeFrame = {
    x: finiteOr(frame.x, 40),
    y: finiteOr(frame.y, 40),
    width: Math.max(24, finiteOr(frame.width, 240)),
    height: Math.max(24, finiteOr(frame.height, 180)),
  };

  let safeKind = raw.kind;
  if (safeKind && 'paletteStrip' in safeKind) {
    safeKind = {
      paletteStrip: {
        colors: Array.isArray(safeKind.paletteStrip.colors)
          ? safeKind.paletteStrip.colors
          : [],
        autoSyncWithBoard: Boolean(safeKind.paletteStrip.autoSyncWithBoard),
      },
    };
  } else if (safeKind && 'note' in safeKind) {
    safeKind = {
      note: {
        title: safeKind.note.title ?? null,
        text: typeof safeKind.note.text === 'string' ? safeKind.note.text : '',
        style: safeKind.note.style ?? 'paper',
        fontSize: Math.max(12, Math.min(96, finiteOr(safeKind.note.fontSize, 14))),
      },
    };
  } else if (safeKind && 'groupFrame' in safeKind) {
    safeKind = {
      groupFrame: {
        title: typeof safeKind.groupFrame.title === 'string' ? safeKind.groupFrame.title : '',
        tint: safeKind.groupFrame.tint ?? 'neutral',
      },
    };
  } else if (safeKind && 'assetRef' in safeKind) {
    safeKind = {
      assetRef: {
        assetID: safeKind.assetRef.assetID,
        crop: safeKind.assetRef.crop ?? null,
        weight: Math.max(1, finiteOr(safeKind.assetRef.weight, 1)),
        autoplayLoop: Boolean(safeKind.assetRef.autoplayLoop),
      },
    };
  }

  return {
    ...raw,
    kind: safeKind,
    frame: safeFrame,
    zIndex: finiteOr(raw.zIndex, 0),
    rotationDegrees: normalizeDegrees(finiteOr(raw.rotationDegrees, 0)),
    flipHorizontal: Boolean(raw.flipHorizontal),
    flipVertical: Boolean(raw.flipVertical),
    isLocked: Boolean(raw.isLocked),
    editorialOrder: finiteOr(raw.editorialOrder, 0),
  };
}

export function normalizeMoodboardDocument(doc: MoodboardDocument): MoodboardDocument {
  const safeMode: BoardLayoutMode =
    doc.mode && ('freeform' in doc.mode || 'autoEditorial' in doc.mode)
      ? doc.mode
      : { freeform: {} };
  const rawCenter = doc.viewportCenter ?? { x: 0, y: 0 };
  const safeZoom = clampMoodboardZoom(finiteOr(doc.viewportZoom, 1) || 1);

  const nodes = Array.isArray(doc.nodes)
    ? doc.nodes.filter((n): n is BoardNode => Boolean(n && n.id && n.kind)).map(normalizeNode)
    : [];
  const connectors = Array.isArray(doc.connectors)
    ? doc.connectors.filter((c): c is BoardConnector => Boolean(c && c.id))
    : [];
  const inkStrokes = Array.isArray(doc.inkStrokes)
    ? doc.inkStrokes
        .filter((s): s is InkStroke => Boolean(s && s.id && Array.isArray(s.points)))
        .map((s) => ({
          ...s,
          colorHex: s.colorHex || '#D95D48',
          lineWidth: Math.max(1, finiteOr(s.lineWidth, 3.5)),
          opacity: Math.max(0.1, Math.min(1, finiteOr(s.opacity, 0.92))),
        }))
    : [];
  const extractedPalette = Array.isArray(doc.extractedPalette)
    ? doc.extractedPalette.filter((c) => Boolean(c && typeof c.hex === 'string'))
    : [];
  const candidateAssetIDs = Array.isArray(doc.candidateAssetIDs)
    ? doc.candidateAssetIDs.filter((id): id is string => typeof id === 'string')
    : [];

  return {
    ...doc,
    title: typeof doc.title === 'string' ? doc.title : '未命名情绪板',
    subtitle: typeof doc.subtitle === 'string' ? doc.subtitle : '',
    mode: safeMode,
    nodes,
    connectors,
    inkStrokes,
    extractedPalette,
    candidateAssetIDs,
    pinnedOffline: Boolean(doc.pinnedOffline),
    viewportCenter: {
      x: finiteOr(rawCenter.x, 0),
      y: finiteOr(rawCenter.y, 0),
    },
    viewportZoom: safeZoom,
  };
}

export function normalizeMoodboardSummary(summary: MoodboardSummary): MoodboardSummary {
  return {
    ...summary,
    title: typeof summary.title === 'string' ? summary.title : '未命名情绪板',
    subtitle: typeof summary.subtitle === 'string' ? summary.subtitle : '',
    itemCount: finiteOr(summary.itemCount, 0),
    previewAssetIDs: Array.isArray(summary.previewAssetIDs) ? summary.previewAssetIDs : [],
    paletteHexes: Array.isArray(summary.paletteHexes) ? summary.paletteHexes : [],
    pinnedOffline: Boolean(summary.pinnedOffline),
  };
}

let saveTimer: number | null = null;
let retryTimer: number | null = null;
let retryCount = 0;
let commitDrafts: (() => void) | null = null;
let inlineDirty = false;
let hostDirty = false;
let hostSync: Promise<void> = Promise.resolve();
let leavePending: ((allow: boolean) => void) | null = null;
let deletingId: string | null = null;
let viewportSaveTimer: number | null = null;
let viewportDirty = false;
let latestViewportOverride: { boardId: string; center: BoardPoint; zoom: number } | null = null;
let inFlightSavePromise: Promise<boolean> | null = null;
let openBoardRequestSeq = 0;
let refinementGeneration = 0;
let lifecycleFlushHooksInstalled = false;

function resolveBoardCenter(doc: MoodboardDocument): BoardPoint {
  if (latestViewportOverride && latestViewportOverride.boardId === doc.id) {
    return latestViewportOverride.center;
  }
  if (doc.viewportCenter.x !== 0 || doc.viewportCenter.y !== 0) {
    return doc.viewportCenter;
  }
  return { x: 520, y: 340 };
}

function occupiedNonGroupRects(nodes: BoardNode[]): BoardRect[] {
  return nodes.filter((n) => !('groupFrame' in n.kind)).map((n) => nodeBoundingBox(n));
}

export function makeDuplicateBoardTitle(sourceTitle: string, existingTitles: Iterable<string>): string {
  const existing = new Set<string>();
  for (const t of existingTitles) existing.add(t.trim());
  const base = sourceTitle.trim() || '未命名情绪板';
  const first = `${base} 副本`;
  if (!existing.has(first)) return first;
  for (let i = 2; i < 1000; i += 1) {
    const candidate = `${base} 副本 ${i}`;
    if (!existing.has(candidate)) return candidate;
  }
  return `${base} 副本 ${Date.now()}`;
}

/**
 * Pick a non-overlapping frame centered on `desiredCenter` using `dealFrames` cluster placement.
 */
function findNonOverlappingOrigin(
  nodes: BoardNode[],
  desiredCenter: BoardPoint,
  width: number,
  height: number,
): BoardPoint {
  const [placed] = dealFrames(
    [{ width, height }],
    desiredCenter,
    occupiedNonGroupRects(nodes),
    20,
  );
  return placed
    ? { x: Math.round(placed.x), y: Math.round(placed.y) }
    : { x: Math.round(desiredCenter.x - width * 0.5), y: Math.round(desiredCenter.y - height * 0.5) };
}

function reportBoardError(prefix: string, err: unknown) {
  const message = err instanceof Error ? err.message : String(err);
  useCoordinatorStore.getState().pushToast({
    message: `${prefix}：${message}`,
    tone: 'error',
  });
}

function buildSummaryFromDocument(doc: MoodboardDocument): MoodboardSummary {
  const previewAssetIDs: string[] = [];
  const seen = new Set<string>();
  const ordered = [...doc.nodes].sort((a, b) => a.editorialOrder - b.editorialOrder);
  for (const node of ordered) {
    if ('assetRef' in node.kind && node.kind.assetRef.assetID) {
      const aid = node.kind.assetRef.assetID;
      if (!seen.has(aid)) {
        seen.add(aid);
        previewAssetIDs.push(aid);
        if (previewAssetIDs.length >= 4) break;
      }
    }
  }
  return {
    id: doc.id,
    title: doc.title,
    subtitle: doc.subtitle,
    mode: doc.mode,
    itemCount: doc.nodes.length,
    previewAssetIDs,
    paletteHexes: doc.extractedPalette.slice(0, 6).map((c) => c.hex),
    pinnedOffline: doc.pinnedOffline,
    updatedAt: doc.updatedAt,
  };
}

function upsertBoardSummary(
  boards: MoodboardSummary[],
  doc: MoodboardDocument,
): MoodboardSummary[] {
  const nextSummary = buildSummaryFromDocument(doc);
  if (boards.some((b) => b.id === doc.id)) {
    return boards.map((b) => (b.id === doc.id ? nextSummary : b));
  }
  return [nextSummary, ...boards];
}

function resolveAssetsMap(
  provided?: Map<string, AssetRecord>,
  extraAsset?: AssetRecord | null,
): Map<string, AssetRecord> {
  if (provided && provided.size > 0) {
    if (extraAsset && !provided.has(extraAsset.id)) {
      const merged = new Map(provided);
      merged.set(extraAsset.id, extraAsset);
      return merged;
    }
    return provided;
  }
  const lib = useLibraryStore.getState();
  const source = lib.allAssets.length > 0 ? lib.allAssets : lib.assets;
  const map = new Map<string, AssetRecord>();
  for (const a of source) {
    map.set(a.id, a);
  }
  if (extraAsset) {
    map.set(extraAsset.id, extraAsset);
  }
  return map;
}

function applySyncedPaletteToDoc(
  doc: MoodboardDocument,
  assetsById: Map<string, AssetRecord>,
): MoodboardDocument {
  let assetRefCount = 0;
  const refAssets: AssetRecord[] = [];
  for (const node of doc.nodes) {
    if ('assetRef' in node.kind) {
      assetRefCount += 1;
      const asset = assetsById.get(node.kind.assetRef.assetID);
      if (asset) refAssets.push(asset);
    }
  }

  // If no assetRef nodes remain (or library is loaded and none match), clear stale palette cleanly
  if (assetRefCount === 0 || (refAssets.length === 0 && assetsById.size > 0)) {
    return {
      ...doc,
      extractedPalette: [],
      nodes: doc.nodes.map((n) =>
        'paletteStrip' in n.kind && n.kind.paletteStrip.autoSyncWithBoard
          ? {
              ...n,
              kind: {
                paletteStrip: {
                  colors: [],
                  autoSyncWithBoard: true,
                },
              },
            }
          : n,
      ),
    };
  }

  // Library not hydrated yet while assetRefs still exist -> keep current palette untouched
  if (refAssets.length === 0) return doc;

  const palette = extractBoardPaletteFromAssets(refAssets, 6);
  return {
    ...doc,
    extractedPalette: palette,
    nodes: doc.nodes.map((n) =>
      'paletteStrip' in n.kind && n.kind.paletteStrip.autoSyncWithBoard
        ? {
            ...n,
            kind: {
              paletteStrip: {
                colors: palette,
                autoSyncWithBoard: true,
              },
            },
          }
        : n,
    ),
  };
}

function dirty() {
  const s = useMoodboardStore.getState();
  return !!s.activeBoard && s.editRevision > s.persistedRevision;
}

function syncDirtyFlag() {
  const next = inlineDirty || dirty();
  if (next === hostDirty) return;
  hostDirty = next;
  hostSync = hostSync.then(() => getTransport().setMoodboardDirty(next)).catch(() => {
    if (next === hostDirty) hostDirty = !next;
  });
}

function setInlineDirtyState(next: boolean) {
  inlineDirty = next;
  if (useMoodboardStore.getState().inlineDirty !== next) {
    useMoodboardStore.setState({ inlineDirty: next });
  }
  syncDirtyFlag();
}

export function registerBoardDrafts(committer: () => void, hasDraft: boolean) {
  commitDrafts = committer;
  setInlineDirtyState(hasDraft);
  return () => {
    if (commitDrafts === committer) commitDrafts = null;
    queueMicrotask(() => {
      if (!commitDrafts) { setInlineDirtyState(false); }
    });
  };
}

function commitInlineDrafts() {
  commitDrafts?.();
  setInlineDirtyState(false);
}

function clearSaveTimers() {
  if (saveTimer !== null) window.clearTimeout(saveTimer);
  if (retryTimer !== null) window.clearTimeout(retryTimer);
  if (viewportSaveTimer !== null) window.clearTimeout(viewportSaveTimer);
  retryTimer = saveTimer = viewportSaveTimer = null;
}

function scheduleRetry() {
  if (retryTimer !== null || document.visibilityState === 'hidden' || leavePending) return;
  const delay = [3000, 6000, 12000, 30000][Math.min(retryCount++, 3)];
  retryTimer = window.setTimeout(() => {
    retryTimer = null;
    if (dirty()) void flushPendingBoardSaves();
  }, delay);
}

function cleanBoard(doc: MoodboardDocument | null) {
  clearSaveTimers();
  retryCount = 0;
  viewportDirty = false;
  latestViewportOverride = null;
  return {
    activeBoard: doc, lastPersistedDoc: doc, editRevision: 0, persistedRevision: 0,
    saveStatus: 'saved' as const, saveError: null,
  };
}

// Undo/redo snapshots predate concurrent appends returned by the engine. Preserve
// those objects in every snapshot so the next delta cannot treat them as deletions.
function rebaseBoardHistory(attempt: MoodboardDocument, saved: MoodboardDocument, state: MoodboardState) {
  const additions = <T extends { id: string }>(before: T[], after: T[]) => {
    const submitted = new Set(before.map((item) => item.id));
    return after.filter((item) => !submitted.has(item.id));
  };
  const nodes = additions(attempt.nodes, saved.nodes);
  const connectors = additions(attempt.connectors, saved.connectors);
  const ink = additions(attempt.inkStrokes, saved.inkStrokes);
  if (!nodes.length && !connectors.length && !ink.length) return {};
  const append = <T extends { id: string }>(items: T[], extra: T[]) => {
    if (!extra.length) return items;
    const ids = new Set(items.map((item) => item.id));
    return [...items, ...extra.filter((item) => !ids.has(item.id))];
  };
  const rebase = (snapshot: MoodboardDocument) => ({
    ...snapshot,
    nodes: append(snapshot.nodes, nodes),
    connectors: append(snapshot.connectors, connectors),
    inkStrokes: append(snapshot.inkStrokes, ink),
  });
  return { historyPast: state.historyPast.map(rebase), historyFuture: state.historyFuture.map(rebase) };
}

async function drainSaves(): Promise<boolean> {
  const store = useMoodboardStore;
  while (dirty() || viewportDirty) {
    const { activeBoard, lastPersistedDoc, editRevision } = store.getState();
    if (!activeBoard || activeBoard.id === deletingId) return false;
    const content = dirty();
    const base = lastPersistedDoc?.id === activeBoard.id ? lastPersistedDoc : activeBoard;
    const attempt = viewportDirty && latestViewportOverride?.boardId === activeBoard.id
      ? { ...activeBoard, viewportCenter: latestViewportOverride.center, viewportZoom: latestViewportOverride.zoom }
      : activeBoard;
    viewportDirty = false;
    if (content) store.setState({ saveStatus: 'saving' });
    try {
      const saved = normalizeMoodboardDocument(await getTransport().saveBoard(attempt, base));
      const live = store.getState();
      if (live.activeBoard?.id !== activeBoard.id) return false;
      // Newer edits descend from the submitted document, without remote additions.
      // Only adopt the merged reply when no newer local revision exists.
      if (live.editRevision !== editRevision) {
        store.setState({ persistedRevision: editRevision, lastPersistedDoc: attempt });
        continue;
      }
      const mergedActive =
        viewportDirty && latestViewportOverride?.boardId === activeBoard.id
          ? {
              ...saved,
              viewportCenter: latestViewportOverride.center,
              viewportZoom: latestViewportOverride.zoom,
            }
          : saved;
      store.setState({
        ...rebaseBoardHistory(attempt, saved, live),
        persistedRevision: editRevision,
        lastPersistedDoc: saved,
        activeBoard: mergedActive,
        saveStatus: 'saved',
        saveError: null,
        boards: upsertBoardSummary(live.boards, mergedActive),
      });
      retryCount = 0;
      syncDirtyFlag();
    } catch (err) {
      if (!content) continue;
      const message = (err as { message?: string })?.message || String(err);
      store.setState({ saveStatus: 'failed', saveError: message });
      clearSaveTimers();
      if (deletingId !== activeBoard.id) scheduleRetry();
      return false;
    }
  }
  return true;
}

function flushPendingBoardSaves(): Promise<boolean> {
  clearSaveTimers();
  if (inFlightSavePromise) return inFlightSavePromise;
  if (!dirty() && !viewportDirty) return Promise.resolve(true);
  const run = drainSaves().finally(() => { inFlightSavePromise = null; });
  inFlightSavePromise = run;
  return run;
}

function recordEdit(base: MoodboardDocument, immediate = false) {
  const store = useMoodboardStore;
  store.setState((s) => ({
    editRevision: s.editRevision + 1,
    lastPersistedDoc: s.lastPersistedDoc?.id === base.id ? s.lastPersistedDoc : base,
    saveStatus: s.saveError || s.saveStatus === 'saving' ? s.saveStatus : 'dirty',
  }));
  syncDirtyFlag();
  if (immediate || typeof window === 'undefined') {
    void flushPendingBoardSaves();
  } else if (!inFlightSavePromise && retryTimer === null) {
    if (saveTimer !== null) window.clearTimeout(saveTimer);
    saveTimer = window.setTimeout(() => void flushPendingBoardSaves(), 220);
  }
}

export function prepareBoardLeave(): boolean {
  commitInlineDrafts();
  return dirty();
}

function finishLeave(allow: boolean) {
  const resolve = leavePending;
  leavePending = null;
  useMoodboardStore.setState({ showUnsavedGuard: false });
  resolve?.(allow);
  if (!allow && dirty()) scheduleRetry();
}

export function requestBoardLeave(): Promise<boolean> {
  if (leavePending) return Promise.resolve(false);
  if (!prepareBoardLeave()) return Promise.resolve(true);
  return new Promise((resolve) => {
    leavePending = resolve;
    void flushPendingBoardSaves().then((ok) => {
      if (ok && !dirty()) finishLeave(true);
      else useMoodboardStore.setState({ showUnsavedGuard: true });
    });
  });
}

export async function requestHostExit(kind: import('../api/transport').GuardedExitKind) {
  if (!(await requestBoardLeave())) return;
  await hostSync;
  if (!dirty() && !inlineDirty) await getTransport().completeGuardedExit(kind);
}

function ensureLifecycleFlushHooks() {
  if (lifecycleFlushHooksInstalled || typeof window === 'undefined') return;
  lifecycleFlushHooksInstalled = true;
  window.addEventListener('beforeunload', () => {
    void flushPendingBoardSaves();
  });
  if (typeof document !== 'undefined') {
    document.addEventListener('visibilitychange', () => {
      if (document.visibilityState === 'hidden') {
        if (retryTimer !== null) window.clearTimeout(retryTimer);
        retryTimer = null;
        if (!useMoodboardStore.getState().saveError) void flushPendingBoardSaves();
      } else if (useMoodboardStore.getState().saveError && !leavePending) {
        void flushPendingBoardSaves();
      }
    });
  }
}

export interface MoodboardState {
  boards: MoodboardSummary[];
  activeBoard: MoodboardDocument | null;
  historyPast: MoodboardDocument[];
  historyFuture: MoodboardDocument[];
  historyPastMeta: MoodboardUndoMeta[];
  historyFutureMeta: MoodboardUndoMeta[];
  selectedNodeIds: string[];
  selectedConnectorId: string | null;
  swappingNodeId: string | null;
  candidatePool: ScoredAsset[];
  agentTrace: MoodboardAgentStep[];
  activeBoardAgentTrace: MoodboardAgentStep[];
  activeBoardLastSummary: string | null;
  curating: boolean;
  isRefiningActiveBoard: boolean;
  lastProposal: MoodboardProposal | null;
  loading: boolean;
  openBoardFailedId: string | null;
  lastError: string | null;
  clipboardAssetIds: string[];
  clipboardIsCut: boolean;
  clipboardFragmentJson: string | null;

  fetchBoards: () => Promise<MoodboardSummary[]>;
  lastPersistedDoc: MoodboardDocument | null;
  editRevision: number;
  persistedRevision: number;
  inlineDirty: boolean;
  saveStatus: 'saved' | 'dirty' | 'saving' | 'failed';
  saveError: string | null;
  showUnsavedGuard: boolean;
  flushPendingSaves: () => Promise<boolean>;
  retrySaveNow: () => Promise<boolean>;
  discardUnsavedChanges: () => void;
  cancelLeave: () => void;
  openBoard: (id: string) => Promise<MoodboardDocument | null>;
  createBoard: (
    title: string,
    subtitle?: string,
    mode?: 'autoEditorial' | 'freeform',
  ) => Promise<MoodboardDocument>;
  duplicateBoard: (id: string) => Promise<MoodboardDocument | null>;
  renameBoard: (id: string, title: string, subtitle?: string) => Promise<void>;
  deleteBoard: (id: string) => Promise<void>;
  setBoardPinnedOffline: (id: string, pinned: boolean) => Promise<void>;
  addAssetsToBoard: (
    boardId: string,
    assetIds: string[],
    opts?: { silentToast?: boolean },
  ) => Promise<void>;

  // Studio editing, Undo/Redo, Curation, Palette & Swap
  setSelectedNodeIds: (ids: string[]) => void;
  setSelectedConnectorId: (id: string | null) => void;
  setSwappingNodeId: (nodeId: string | null) => void;
  setBoardClipboard: (assetIds: string[], isCut: boolean) => void;
  setBoardFragmentClipboard: (json: string | null) => void;
  pushAgentStep: (step: MoodboardAgentStep) => void;
  curateMoodboard: (request: MoodboardCurationRequest) => Promise<MoodboardProposal>;
  refineActiveBoard: (
    instruction: string,
    assetsById?: Map<string, AssetRecord>,
  ) => Promise<MoodboardProposal | null>;
  cancelRefinement: () => void;
  mutateActiveBoard: (
    updater: (doc: MoodboardDocument) => MoodboardDocument,
    opts?: {
      recordUndo?: boolean;
      immediateSave?: boolean;
      actionName?: string;
      coalescingKey?: string;
    },
  ) => void;
  persistViewportQuietly: (center: BoardPoint, zoom: number) => void;
  undo: () => void;
  redo: () => void;
  cancelEmptyNodeCreation: (nodeId: string, expectedActionName?: string) => void;
  swapNodeAsset: (
    nodeId: string,
    replacementAssetId: string,
    assetsById?: Map<string, AssetRecord>,
  ) => void;
  syncBoardPalette: (assetsById?: Map<string, AssetRecord>) => void;
  addAssetNodeAt: (
    assetId: string,
    point?: BoardPoint,
    asset?: AssetRecord | null,
    assetsById?: Map<string, AssetRecord>,
  ) => void;
  addNoteNode: (
    style?: NoteStyle,
    point?: BoardPoint,
    opts?: { empty?: boolean; actionName?: string },
  ) => string;
  addGroupFrameNode: (tint?: GroupTint, point?: BoardPoint) => void;
  addPaletteStripNode: (point?: BoardPoint) => void;
  addConnector: (conn: Omit<BoardConnector, 'id' | 'updatedAt'>) => void;
  updateConnectorLabel: (connectorId: string, label: string | null) => void;
  updateConnector: (
    connectorId: string,
    patch: Partial<Pick<BoardConnector, 'label' | 'colorHex' | 'dashed' | 'fromAnchor' | 'toAnchor'>>,
  ) => void;
  reverseConnector: (connectorId: string) => void;
  removeConnector: (connectorId: string) => void;
  addInkStroke: (stroke: Omit<InkStroke, 'id' | 'createdAt'>) => void;
  eraseInkAndConnectors: (strokeIds: string[], connectorIds: string[]) => void;
  removeNodes: (
    nodeIds: string[],
    opts?: {
      assetsById?: Map<string, AssetRecord>;
      showUndoToast?: boolean;
      forceLocked?: boolean;
    },
  ) => number;
  switchBoardMode: (
    nextMode: 'autoEditorial' | 'freeform',
    containerWidth: number,
    assetsById: Map<string, AssetRecord>,
    autoConfig?: Partial<AutoLayoutConfig>,
  ) => void;
  tidyActiveBoard: (assetsById: Map<string, AssetRecord>) => void;
  alignSelectedNodes: (edge: BoardAlignEdge) => void;
  distributeSelectedNodes: (axis: BoardDistributeAxis) => void;
  moveSelectedLayer: (action: BoardLayerAction) => void;
  scaleSelectedNodes: (factor: number, anchor: BoardPoint) => void;
  groupSelectedNodes: (title?: string, tint?: GroupTint) => string | null;
  ungroupSelectedNodes: () => void;
  nudgeSelectedNodes: (dx: number, dy: number) => void;
  duplicateSelectedNodes: (offset?: BoardPoint) => string[];
  pasteBoardFragment: (
    fragment: BoardFragment,
    targetCenter?: BoardPoint | null,
    assetsById?: Map<string, AssetRecord>,
  ) => string[];
}

export const useMoodboardStore = create<MoodboardState>((set, get) => ({
  boards: [],
  ...cleanBoard(null),
  inlineDirty: false,
  showUnsavedGuard: false,
  historyPast: [],
  historyFuture: [],
  historyPastMeta: [],
  historyFutureMeta: [],
  selectedNodeIds: [],
  selectedConnectorId: null,
  swappingNodeId: null,
  candidatePool: [],
  agentTrace: [],
  activeBoardAgentTrace: [],
  activeBoardLastSummary: null,
  curating: false,
  isRefiningActiveBoard: false,
  lastProposal: null,
  loading: false,
  openBoardFailedId: null,
  lastError: null,
  clipboardAssetIds: [],
  clipboardIsCut: false,
  clipboardFragmentJson: null,

  async fetchBoards() {
    set({ loading: true });
    try {
      const rawBoards = await getTransport().fetchBoards();
      const boards = Array.isArray(rawBoards) ? rawBoards.map(normalizeMoodboardSummary) : [];
      set({ boards, loading: false });
      const coord = useCoordinatorStore.getState();
      if (!coord.activeMoodboardId && boards[0]) {
        coord.setActiveMoodboardId(boards[0].id);
      }
      return boards;
    } catch (err) {
      set({
        loading: false,
        lastError: err instanceof Error ? err.message : String(err),
      });
      return get().boards;
    }
  },

  flushPendingSaves: flushPendingBoardSaves,
  async retrySaveNow() {
    commitInlineDrafts();
    const ok = await flushPendingBoardSaves();
    if (ok && !dirty() && leavePending) finishLeave(true);
    return ok;
  },
  discardUnsavedChanges() {
    if (inFlightSavePromise) return;
    const doc = get().lastPersistedDoc;
    set({
      ...cleanBoard(doc),
      historyFuture: [],
      historyPast: [],
      historyPastMeta: [],
      historyFutureMeta: [],
      boards: doc ? upsertBoardSummary(get().boards, doc) : get().boards,
    });
    setInlineDirtyState(false);
    finishLeave(true);
  },
  cancelLeave: () => finishLeave(false),

  async openBoard(id) {
    ensureLifecycleFlushHooks();
    if (get().activeBoard?.id === id && (dirty() || inlineDirty)) return get().activeBoard;
    if (!(await requestBoardLeave())) return null;
    const reqSeq = ++openBoardRequestSeq;
    refinementGeneration += 1;
    if (!(await flushPendingBoardSaves())) return null;
    if (reqSeq !== openBoardRequestSeq) return null;
    latestViewportOverride = null;
    viewportDirty = false;
    set({ openBoardFailedId: null, lastError: null, isRefiningActiveBoard: false, curating: false });
    try {
      const raw = await getTransport().fetchBoard(id);
      if (reqSeq !== openBoardRequestSeq || dirty() || inlineDirty) return null;
      if (!raw) {
        set({
          ...cleanBoard(null),
          openBoardFailedId: id,
          swappingNodeId: null,
          selectedNodeIds: [],
          selectedConnectorId: null,
        });
        return null;
      }
      const doc = normalizeMoodboardDocument(raw);
      set({
        ...cleanBoard(doc),
        historyPast: [],
        historyFuture: [],
        historyPastMeta: [],
        historyFutureMeta: [],
        selectedNodeIds: [],
        selectedConnectorId: null,
        swappingNodeId: null,
        activeBoardAgentTrace: [],
        activeBoardLastSummary: null,
        openBoardFailedId: null,
      });
      useCoordinatorStore.getState().setActiveMoodboardId(id);
      return doc;
    } catch (err) {
      if (reqSeq !== openBoardRequestSeq) return null;
      const msg = err instanceof Error ? err.message : String(err);
      set({ openBoardFailedId: id, lastError: msg });
      reportBoardError('打开情绪板失败', err);
      return null;
    }
  },

  async createBoard(title, subtitle = '', mode = 'freeform') {
    ensureLifecycleFlushHooks();
    if (!(await requestBoardLeave())) throw new DOMException('已取消离开', 'AbortError');
    await flushPendingBoardSaves();
    const requestSeq = ++openBoardRequestSeq;
    refinementGeneration += 1;
    latestViewportOverride = null;
    viewportDirty = false;
    const now = msToCocoaSeconds(Date.now());
    const doc: MoodboardDocument = {
      id: makeUuid(),
      title: title.trim() || '未命名情绪板',
      subtitle: subtitle.trim(),
      mode:
        mode === 'autoEditorial'
          ? {
              autoEditorial: {
                _0: { columns: 4, spacing: 16, style: 'balanced', showPaletteStrip: true },
              },
            }
          : { freeform: {} },
      nodes: [],
      connectors: [],
      inkStrokes: [],
      extractedPalette: [],
      candidateAssetIDs: [],
      pinnedOffline: false,
      viewportCenter: { x: 520, y: 340 },
      viewportZoom: 1,
      createdAt: now,
      updatedAt: now,
      updatedHLC: Date.now(),
    };
    try {
      const saved = normalizeMoodboardDocument(await getTransport().saveBoard(doc));
      await get().fetchBoards();
      if (requestSeq !== openBoardRequestSeq || !(await requestBoardLeave())) {
        throw new DOMException('已取消离开', 'AbortError');
      }
      set({
        ...cleanBoard(saved),
        historyPast: [],
        historyFuture: [],
        historyPastMeta: [],
        historyFutureMeta: [],
        selectedNodeIds: [],
        selectedConnectorId: null,
        swappingNodeId: null,
        activeBoardAgentTrace: [],
        activeBoardLastSummary: null,
        openBoardFailedId: null,
      });
      useCoordinatorStore.getState().setActiveMoodboardId(saved.id);
      useCoordinatorStore.getState().pushToast({
        message: `已创建情绪板「${saved.title}」`,
        tone: 'success',
      });
      return saved;
    } catch (err) {
      if (!(err instanceof DOMException && err.name === 'AbortError')) reportBoardError('创建情绪板失败', err);
      throw err;
    }
  },

  async duplicateBoard(id) {
    ensureLifecycleFlushHooks();
    await flushPendingBoardSaves();
    try {
      const active = get().activeBoard;
      const raw = active?.id === id ? active : await getTransport().fetchBoard(id);
      if (!raw) {
        reportBoardError('复制情绪板失败', new Error('未找到该情绪板'));
        return null;
      }
      const source = normalizeMoodboardDocument(raw);
      const now = msToCocoaSeconds(Date.now());
      const nodeIdMap = new Map<string, string>();
      const clonedNodes = source.nodes.map((node) => {
        const nextId = makeUuid();
        nodeIdMap.set(node.id, nextId);
        return { ...node, id: nextId, updatedAt: now };
      });
      const clonedConnectors: BoardConnector[] = [];
      for (const conn of source.connectors) {
        const fromNodeID = nodeIdMap.get(conn.fromNodeID);
        const toNodeID = nodeIdMap.get(conn.toNodeID);
        if (!fromNodeID || !toNodeID) continue;
        clonedConnectors.push({ ...conn, id: makeUuid(), fromNodeID, toNodeID, updatedAt: now });
      }
      const clonedStrokes = source.inkStrokes.map((s) => ({
        ...s,
        id: makeUuid(),
        createdAt: now,
      }));
      const title = makeDuplicateBoardTitle(
        source.title,
        get().boards.map((b) => b.title),
      );
      const cloneDoc: MoodboardDocument = {
        ...source,
        id: makeUuid(),
        title,
        nodes: clonedNodes,
        connectors: clonedConnectors,
        inkStrokes: clonedStrokes,
        createdAt: now,
        updatedAt: now,
        updatedHLC: Date.now(),
      };
      const saved = normalizeMoodboardDocument(await getTransport().saveBoard(cloneDoc));
      await get().fetchBoards();
      useCoordinatorStore.getState().pushToast({
        message: `已创建副本「${saved.title}」`,
        tone: 'success',
        durationMs: 2600,
      });
      return saved;
    } catch (err) {
      reportBoardError('复制情绪板失败', err);
      return null;
    }
  },

  async renameBoard(id, title, subtitle) {
    ensureLifecycleFlushHooks();
    await flushPendingBoardSaves();
    const trimmedTitle = title.trim();
    const trimmedSubtitle = subtitle !== undefined ? subtitle.trim() : undefined;
    const active = get().activeBoard;
    if (active && active.id === id) {
      const nextTitle = trimmedTitle || active.title || '未命名情绪板';
      const nextSubtitle = trimmedSubtitle !== undefined ? trimmedSubtitle : active.subtitle;
      if (nextTitle === active.title && nextSubtitle === active.subtitle) return;
      get().mutateActiveBoard(
        (doc) => ({ ...doc, title: nextTitle, subtitle: nextSubtitle }),
        { recordUndo: true, immediateSave: true, actionName: '编辑标题', coalescingKey: 'boardHeader' },
      );
      if (!(await inFlightSavePromise)) return;
      useCoordinatorStore.getState().pushToast({
        message: `已重命名情绪板「${nextTitle}」`,
        tone: 'success',
        durationMs: 2200,
      });
      return;
    }
    try {
      const raw = await getTransport().fetchBoard(id);
      if (!raw) {
        reportBoardError('重命名情绪板失败', new Error('未找到该情绪板'));
        return;
      }
      const doc = normalizeMoodboardDocument(raw);
      const nextTitle = trimmedTitle || doc.title || '未命名情绪板';
      const nextSubtitle = trimmedSubtitle !== undefined ? trimmedSubtitle : doc.subtitle;
      if (nextTitle === doc.title && nextSubtitle === doc.subtitle) return;
      const updatedDoc: MoodboardDocument = {
        ...doc,
        title: nextTitle,
        subtitle: nextSubtitle,
        updatedAt: msToCocoaSeconds(Date.now()),
        updatedHLC: Date.now(),
      };
      const saved = normalizeMoodboardDocument(await getTransport().saveBoard(updatedDoc, doc));
      set((s) => ({
        boards: upsertBoardSummary(s.boards, saved),
      }));
      await get().fetchBoards();
      useCoordinatorStore.getState().pushToast({
        message: `已重命名情绪板「${saved.title}」`,
        tone: 'success',
        durationMs: 2200,
      });
    } catch (err) {
      reportBoardError('重命名情绪板失败', err);
    }
  },

  async deleteBoard(id) {
    if (get().activeBoard?.id === id) {
      deletingId = id;
      clearSaveTimers();
    }
    if (latestViewportOverride?.boardId === id) {
      latestViewportOverride = null;
      viewportDirty = false;
      if (viewportSaveTimer !== null && typeof window !== 'undefined') {
        window.clearTimeout(viewportSaveTimer);
        viewportSaveTimer = null;
      }
    }
    if (get().activeBoard?.id === id || get().openBoardFailedId === id) {
      openBoardRequestSeq += 1;
      refinementGeneration += 1;
    }
    // Wait for any already-dispatched save RPC to settle so it cannot resurrect the deleted board
    if (inFlightSavePromise) {
      await inFlightSavePromise;
    }
    try {
      await getTransport().deleteBoard(id);
      const boards = await get().fetchBoards();
      const coord = useCoordinatorStore.getState();
      if (get().activeBoard?.id === id) {
        set({
          ...cleanBoard(null),
          historyPast: [],
          historyFuture: [],
          historyPastMeta: [],
          historyFutureMeta: [],
          selectedNodeIds: [],
          selectedConnectorId: null,
          swappingNodeId: null,
          activeBoardAgentTrace: [],
          activeBoardLastSummary: null,
        });
      }
      if (coord.activeMoodboardId === id) {
        coord.setActiveMoodboardId(boards[0]?.id ?? null);
      }
      if (coord.destination.type === 'moodboard' && coord.destination.id === id) {
        coord.setDestination({ type: 'moodboardsHome' });
      }
      coord.pushToast({ message: '情绪板已删除', tone: 'info' });
    } catch (err) {
      reportBoardError('删除情绪板失败', err);
    } finally {
      if (deletingId === id) {
        deletingId = null;
        setInlineDirtyState(false);
        if (dirty()) void flushPendingBoardSaves();
      }
    }
  },

  async setBoardPinnedOffline(id, pinned) {
    await flushPendingBoardSaves();
    try {
      const updated = normalizeMoodboardDocument(
        await getTransport().setBoardPinnedOffline(id, pinned),
      );
      await get().fetchBoards();
      set((s) => {
        if (s.activeBoard?.id !== id) return {};
        const applyPin = (doc: MoodboardDocument) => ({ ...doc, pinnedOffline: updated.pinnedOffline });
        return {
          activeBoard: applyPin(s.activeBoard),
          historyPast: s.historyPast.map(applyPin),
          historyFuture: s.historyFuture.map(applyPin),
        };
      });
      useCoordinatorStore.getState().pushToast({
        message: pinned ? '整板素材将始终保留在本地' : '已取消整板始终保留在本地',
        tone: 'info',
      });
    } catch (err) {
      reportBoardError('更新离线保留状态失败', err);
    }
  },

  async addAssetsToBoard(boardId, assetIds, opts = {}) {
    if (assetIds.length === 0) return;
    await flushPendingBoardSaves();
    try {
      const active = get().activeBoard;
      const raw = active?.id === boardId ? active : await getTransport().fetchBoard(boardId);
      if (!raw) return;
      const doc = normalizeMoodboardDocument(raw);
      const resolvedAssets = resolveAssetsMap();
      const now = msToCocoaSeconds(Date.now());
      const nextNodes: BoardNode[] = [...doc.nodes];
      const maxOrder = nextNodes.reduce((m, n) => Math.max(m, n.editorialOrder), -1);
      const maxZ = nextNodes.reduce((m, n) => Math.max(m, n.zIndex), 0);
      const baseCenter = resolveBoardCenter(doc);

      const sizes = assetIds.map((assetId) => {
        const asset = resolvedAssets.get(assetId) ?? null;
        const ratio =
          asset && asset.pixelWidth > 0 && asset.pixelHeight > 0
            ? Math.max(0.65, Math.min(1.85, asset.pixelWidth / asset.pixelHeight))
            : 1.25;
        const width = 240;
        const height = Math.round(width / ratio);
        return { width, height };
      });
      const dealt = dealFrames(sizes, baseCenter, occupiedNonGroupRects(nextNodes), 20);

      assetIds.forEach((assetId, idx) => {
        const asset = resolvedAssets.get(assetId) ?? null;
        const frame = dealt[idx] ?? {
          x: Math.round(baseCenter.x - sizes[idx].width * 0.5 + idx * 24),
          y: Math.round(baseCenter.y - sizes[idx].height * 0.5 + idx * 20),
          width: sizes[idx].width,
          height: sizes[idx].height,
        };
        nextNodes.push({
          id: makeUuid(),
          kind: {
            assetRef: {
              assetID: assetId,
              crop: null,
              weight: 1,
              autoplayLoop: asset
                ? asset.mediaKind === 'animatedImage' || asset.mediaKind === 'video'
                : true,
            },
          },
          frame: {
            x: Math.round(frame.x),
            y: Math.round(frame.y),
            width: Math.round(frame.width),
            height: Math.round(frame.height),
          },
          zIndex: maxZ + idx + 1,
          rotationDegrees: 0,
          flipHorizontal: false,
          flipVertical: false,
          isLocked: false,
          editorialOrder: maxOrder + idx + 1,
          updatedAt: now,
        });
      });

      const updatedDoc = applySyncedPaletteToDoc(
        {
          ...doc,
          nodes: nextNodes,
          updatedAt: now,
          updatedHLC: Date.now(),
        },
        resolvedAssets,
      );
      if (raw === active && get().activeBoard === active) {
        get().mutateActiveBoard(() => updatedDoc, { immediateSave: true, actionName: '添加素材' });
        if (!(await inFlightSavePromise)) return;
      } else {
        const saved = normalizeMoodboardDocument(await getTransport().saveBoard(updatedDoc, doc));
        set((s) => ({ boards: upsertBoardSummary(s.boards, saved) }));
        await get().fetchBoards();
      }
      if (!opts.silentToast) {
        useCoordinatorStore.getState().pushToast({
          message: `已添加 ${assetIds.length} 项到情绪板「${updatedDoc.title}」`,
          tone: 'success',
        });
      }
    } catch (err) {
      reportBoardError('添加到情绪板失败', err);
    }
  },

  setSelectedNodeIds(ids) {
    const unique = Array.from(new Set(ids));
    set((s) => ({
      selectedNodeIds: unique,
      selectedConnectorId: unique.length > 0 ? null : s.selectedConnectorId,
    }));
  },

  setSelectedConnectorId(id) {
    set((s) => ({
      selectedConnectorId: id,
      selectedNodeIds: id ? [] : s.selectedNodeIds,
    }));
  },

  setSwappingNodeId(nodeId) {
    set({ swappingNodeId: nodeId });
  },

  setBoardClipboard(assetIds, isCut) {
    set({ clipboardAssetIds: Array.from(new Set(assetIds)), clipboardIsCut: isCut });
  },

  setBoardFragmentClipboard(json) {
    set({ clipboardFragmentJson: json });
  },

  pushAgentStep(step) {
    set((s) => {
      const mergeStep = (list: MoodboardAgentStep[]) => {
        const byId = list.findIndex((x) => x.id === step.id);
        if (byId >= 0) {
          const copy = [...list];
          copy[byId] = step;
          return copy;
        }
        return [...list, step];
      };
      return {
        agentTrace: mergeStep(s.agentTrace),
        activeBoardAgentTrace: s.isRefiningActiveBoard
          ? mergeStep(s.activeBoardAgentTrace)
          : s.activeBoardAgentTrace,
      };
    });
  },

  async curateMoodboard(request) {
    ensureLifecycleFlushHooks();
    if (!(await requestBoardLeave())) throw new DOMException('已取消离开', 'AbortError');
    await flushPendingBoardSaves();
    const requestSeq = ++openBoardRequestSeq;
    refinementGeneration += 1;
    set({ curating: true, agentTrace: [], lastError: null });
    try {
      const proposal = await getTransport().curateMoodboard(request);
      const normalizedDraft = normalizeMoodboardDocument(proposal.draftDocument);
      const saved = normalizeMoodboardDocument(await getTransport().saveBoard(normalizedDraft));
      latestViewportOverride = null;
      viewportDirty = false;
      await get().fetchBoards();
      if (requestSeq !== openBoardRequestSeq || !(await requestBoardLeave())) {
        throw new DOMException('已取消离开', 'AbortError');
      }
      set({
        curating: false,
        lastProposal: { ...proposal, draftDocument: saved },
        ...cleanBoard(saved),
        candidatePool: Array.isArray(proposal.candidatePool) ? proposal.candidatePool : [],
        agentTrace: Array.isArray(proposal.agentTrace) ? proposal.agentTrace : [],
        activeBoardLastSummary: proposal.curatedSummary || null,
        historyPast: [],
        historyFuture: [],
        historyPastMeta: [],
        historyFutureMeta: [],
        selectedNodeIds: [],
        selectedConnectorId: null,
        swappingNodeId: null,
      });
      useCoordinatorStore.getState().setActiveMoodboardId(saved.id);
      useCoordinatorStore.getState().setDestination({ type: 'moodboard', id: saved.id });
      useCoordinatorStore.getState().pushToast({
        message: proposal.curatedSummary || `已创建情绪板「${saved.title}」`,
        tone: 'success',
      });
      return { ...proposal, draftDocument: saved };
    } catch (err) {
      const msg = err instanceof Error ? err.message : String(err);
      set({ curating: false, lastError: msg });
      if (err instanceof DOMException && err.name === 'AbortError') throw err;
      useCoordinatorStore.getState().pushToast({
        message: `智能策展失败：${msg}`,
        tone: 'error',
      });
      throw err;
    }
  },

  cancelRefinement() {
    refinementGeneration += 1;
    set({ isRefiningActiveBoard: false, curating: false });
  },

  async refineActiveBoard(instruction, assetsById) {
    const currentBoard = get().activeBoard;
    const trimmed = instruction.trim();
    if (!currentBoard || !trimmed || get().isRefiningActiveBoard) return null;

    const generation = ++refinementGeneration;
    const startEditRevision = get().editRevision;

    set({
      isRefiningActiveBoard: true,
      curating: true,
      activeBoardAgentTrace: [],
      lastError: null,
    });

    const lockedAssetIDs = currentBoard.nodes
      .filter((n) => n.isLocked && 'assetRef' in n.kind)
      .map((n) => ('assetRef' in n.kind ? n.kind.assetRef.assetID : ''))
      .filter(Boolean);

    const refAssetCount = currentBoard.nodes.filter((n) => 'assetRef' in n.kind).length;
    const layoutStyle = isAutoEditorialMode(currentBoard.mode)
      ? currentBoard.mode.autoEditorial._0.style
      : 'magazine';

    const request: MoodboardCurationRequest = {
      prompt: currentBoard.subtitle
        ? `${currentBoard.title}：${currentBoard.subtitle}`
        : currentBoard.title,
      seedAssetIDs: [],
      scopeFolderIDs: [],
      requiredTags: [],
      targetPalette: currentBoard.extractedPalette,
      colorTolerance: 28,
      preferredCount: Math.max(8, Math.min(20, Math.max(12, refAssetCount + 4))),
      candidateCount: 28,
      layoutStyle,
      useFreeformLayout: !isAutoEditorialMode(currentBoard.mode),
      includeCuratorNotes: true,
      excludedAssetIDs: [],
      lockedAssetIDs,
      existingBoard: currentBoard,
      refinementInstruction: trimmed,
      autoFocusDetailCrop: false,
    };

    try {
      const proposal = await getTransport().curateMoodboard(request);
      if (generation !== refinementGeneration) {
        return null;
      }
      // Guard against the user switching or closing the active board while AI refinement was in flight
      if (get().activeBoard?.id !== currentBoard.id) {
        set({ isRefiningActiveBoard: false, curating: false });
        return null;
      }
      // Guard against concurrent manual edits or unsaved inline drafts made while AI refinement was in flight
      if (get().editRevision !== startEditRevision || get().inlineDirty || inlineDirty) {
        const msg = '精修期间画布已有新改动，已跳过覆盖以保护你的修改';
        set({
          isRefiningActiveBoard: false,
          curating: false,
          lastError: msg,
        });
        useCoordinatorStore.getState().pushToast({
          message: msg,
          tone: 'warning',
          durationMs: 4200,
        });
        return null;
      }

      const nextDraft = normalizeMoodboardDocument({
        ...proposal.draftDocument,
        id: currentBoard.id,
        pinnedOffline: currentBoard.pinnedOffline,
      });

      const trace = Array.isArray(proposal.agentTrace) ? proposal.agentTrace : [];
      const pool = Array.isArray(proposal.candidatePool) ? proposal.candidatePool : [];

      set({
        isRefiningActiveBoard: false,
        curating: false,
        activeBoardAgentTrace: trace,
        activeBoardLastSummary: proposal.curatedSummary || null,
        candidatePool: pool,
        lastProposal: proposal,
      });

      if (nextDraft.nodes.length > 0) {
        get().mutateActiveBoard(() => nextDraft, {
          recordUndo: true,
          immediateSave: true,
          actionName: 'AI 策展微调',
        });
        if (assetsById && nextDraft.extractedPalette.length === 0) {
          get().syncBoardPalette(assetsById);
        }
        useCoordinatorStore.getState().pushToast({
          message: `已完成策展微调（${proposal.primaryMatches.length} 张），可按 Ctrl+Z 撤销`,
          tone: 'success',
        });
      } else {
        useCoordinatorStore.getState().pushToast({
          message: '未找到符合该条件的素材，已保持当前画布',
          tone: 'info',
        });
      }
      return proposal;
    } catch (err) {
      if (generation !== refinementGeneration) {
        return null;
      }
      const msg = err instanceof Error ? err.message : String(err);
      const stillOnBoard = get().activeBoard?.id === currentBoard.id;
      set({
        isRefiningActiveBoard: false,
        curating: false,
        ...(stillOnBoard ? { lastError: msg } : {}),
      });
      if (stillOnBoard) {
        useCoordinatorStore.getState().pushToast({
          message: `策展调整未完成：${msg}`,
          tone: 'error',
        });
      }
      return null;
    }
  },

  mutateActiveBoard(updater, opts = {}) {
    ensureLifecycleFlushHooks();
    const current = get().activeBoard;
    if (!current) return;
    if (viewportSaveTimer !== null && typeof window !== 'undefined') {
      window.clearTimeout(viewportSaveTimer);
      viewportSaveTimer = null;
    }
    const recordUndo = opts.recordUndo ?? true;
    const rawUpdated = updater(current);
    const updated = normalizeMoodboardDocument(rawUpdated);

    let viewportCenter = updated.viewportCenter;
    let viewportZoom = updated.viewportZoom;
    if (
      latestViewportOverride &&
      latestViewportOverride.boardId === updated.id &&
      updated.viewportCenter.x === current.viewportCenter.x &&
      updated.viewportCenter.y === current.viewportCenter.y &&
      updated.viewportZoom === current.viewportZoom
    ) {
      viewportCenter = latestViewportOverride.center;
      viewportZoom = latestViewportOverride.zoom;
    } else {
      latestViewportOverride = {
        boardId: updated.id,
        center: viewportCenter,
        zoom: viewportZoom,
      };
    }

    const nowMs = Date.now();
    const stamped: MoodboardDocument = {
      ...updated,
      viewportCenter,
      viewportZoom,
      updatedAt: msToCocoaSeconds(nowMs),
      updatedHLC: nowMs,
    };

    set((s) => {
      if (!recordUndo) {
        return {
          activeBoard: stamped,
          boards: upsertBoardSummary(s.boards, stamped),
        };
      }
      // Keep parallel meta arrays aligned even if tests reset historyPast directly
      const alignedMeta: MoodboardUndoMeta[] =
        s.historyPastMeta.length === s.historyPast.length
          ? s.historyPastMeta
          : s.historyPast.map(() => ({ timestamp: 0 }));
      const topMeta = alignedMeta[alignedMeta.length - 1];
      const canCoalesce = Boolean(
        opts.coalescingKey &&
          topMeta?.coalescingKey &&
          topMeta.coalescingKey === opts.coalescingKey &&
          nowMs - topMeta.timestamp <= UNDO_COALESCE_WINDOW_MS &&
          s.historyPast.length > 0,
      );
      if (canCoalesce) {
        const nextMeta = [...alignedMeta];
        nextMeta[nextMeta.length - 1] = {
          actionName: opts.actionName ?? topMeta?.actionName,
          coalescingKey: opts.coalescingKey,
          timestamp: nowMs,
        };
        return {
          activeBoard: stamped,
          boards: upsertBoardSummary(s.boards, stamped),
          historyPastMeta: nextMeta,
          historyFuture: [],
          historyFutureMeta: [],
        };
      }
      const nextPast = [...s.historyPast.slice(-(MAX_UNDO_HISTORY - 1)), current];
      const nextPastMeta = [
        ...alignedMeta.slice(-(MAX_UNDO_HISTORY - 1)),
        {
          actionName: opts.actionName,
          coalescingKey: opts.coalescingKey,
          timestamp: nowMs,
        },
      ];
      return {
        activeBoard: stamped,
        boards: upsertBoardSummary(s.boards, stamped),
        historyPast: nextPast,
        historyPastMeta: nextPastMeta,
        historyFuture: [],
        historyFutureMeta: [],
      };
    });

    recordEdit(current, opts.immediateSave);
  },

  persistViewportQuietly(center, zoom) {
    ensureLifecycleFlushHooks();
    const current = get().activeBoard;
    if (!current) return;
    const safeCenter: BoardPoint = {
      x: finiteOr(center.x, current.viewportCenter.x),
      y: finiteOr(center.y, current.viewportCenter.y),
    };
    const safeZoom = clampMoodboardZoom(finiteOr(zoom, current.viewportZoom));
    const boardId = current.id;
    latestViewportOverride = { boardId, center: safeCenter, zoom: safeZoom };
    viewportDirty = true;

    if (typeof window === 'undefined') return;
    if (viewportSaveTimer !== null) window.clearTimeout(viewportSaveTimer);
    viewportSaveTimer = window.setTimeout(() => {
      viewportSaveTimer = null;
      if (!viewportDirty) return;
      if (dirty()) return;
      const latest = get().activeBoard;
      if (!latest || latest.id !== boardId) return;
      void flushPendingBoardSaves();
    }, 480);
  },

  undo() {
    const {
      historyPast,
      historyPastMeta,
      activeBoard,
      historyFuture,
      historyFutureMeta,
      selectedNodeIds,
      selectedConnectorId,
      swappingNodeId,
    } = get();
    if (!activeBoard || historyPast.length === 0) return;
    const prevBase = historyPast[historyPast.length - 1];
    const alignedPastMeta: MoodboardUndoMeta[] =
      historyPastMeta.length === historyPast.length
        ? historyPastMeta
        : historyPast.map(() => ({ timestamp: 0 }));
    const alignedFutureMeta: MoodboardUndoMeta[] =
      historyFutureMeta.length === historyFuture.length
        ? historyFutureMeta
        : historyFuture.map(() => ({ timestamp: 0 }));
    const poppedMeta = alignedPastMeta[alignedPastMeta.length - 1] ?? { timestamp: Date.now() };

    const liveViewport =
      latestViewportOverride && latestViewportOverride.boardId === prevBase.id
        ? {
            viewportCenter: latestViewportOverride.center,
            viewportZoom: latestViewportOverride.zoom,
          }
        : {
            viewportCenter: activeBoard.viewportCenter,
            viewportZoom: activeBoard.viewportZoom,
          };
    const nowMs = Date.now();
    const prev: MoodboardDocument = {
      ...prevBase,
      ...liveViewport,
      pinnedOffline: activeBoard.pinnedOffline,
      candidateAssetIDs: activeBoard.candidateAssetIDs,
      updatedAt: msToCocoaSeconds(nowMs),
      updatedHLC: nowMs,
    };
    const validIds = new Set(prev.nodes.map((n) => n.id));
    const validConnIds = new Set(prev.connectors.map((c) => c.id));
    set((s) => ({
      activeBoard: prev,
      boards: upsertBoardSummary(s.boards, prev),
      historyPast: historyPast.slice(0, -1),
      historyPastMeta: alignedPastMeta.slice(0, -1),
      historyFuture: [activeBoard, ...historyFuture].slice(0, MAX_UNDO_HISTORY),
      historyFutureMeta: [poppedMeta, ...alignedFutureMeta].slice(0, MAX_UNDO_HISTORY),
      selectedNodeIds: selectedNodeIds.filter((id) => validIds.has(id)),
      selectedConnectorId:
        selectedConnectorId && validConnIds.has(selectedConnectorId) ? selectedConnectorId : null,
      swappingNodeId: swappingNodeId && validIds.has(swappingNodeId) ? swappingNodeId : null,
    }));
    recordEdit(activeBoard, true);
  },

  redo() {
    const {
      historyPast,
      historyPastMeta,
      activeBoard,
      historyFuture,
      historyFutureMeta,
      selectedNodeIds,
      selectedConnectorId,
      swappingNodeId,
    } = get();
    if (!activeBoard || historyFuture.length === 0) return;
    const nextBase = historyFuture[0];
    const alignedPastMeta: MoodboardUndoMeta[] =
      historyPastMeta.length === historyPast.length
        ? historyPastMeta
        : historyPast.map(() => ({ timestamp: 0 }));
    const alignedFutureMeta: MoodboardUndoMeta[] =
      historyFutureMeta.length === historyFuture.length
        ? historyFutureMeta
        : historyFuture.map(() => ({ timestamp: 0 }));
    const shiftedMeta = alignedFutureMeta[0] ?? { timestamp: Date.now() };

    const liveViewport =
      latestViewportOverride && latestViewportOverride.boardId === nextBase.id
        ? {
            viewportCenter: latestViewportOverride.center,
            viewportZoom: latestViewportOverride.zoom,
          }
        : {
            viewportCenter: activeBoard.viewportCenter,
            viewportZoom: activeBoard.viewportZoom,
          };
    const nowMs = Date.now();
    const next: MoodboardDocument = {
      ...nextBase,
      ...liveViewport,
      pinnedOffline: activeBoard.pinnedOffline,
      candidateAssetIDs: activeBoard.candidateAssetIDs,
      updatedAt: msToCocoaSeconds(nowMs),
      updatedHLC: nowMs,
    };
    const validIds = new Set(next.nodes.map((n) => n.id));
    const validConnIds = new Set(next.connectors.map((c) => c.id));
    set((s) => ({
      activeBoard: next,
      boards: upsertBoardSummary(s.boards, next),
      historyPast: [...historyPast, activeBoard].slice(-MAX_UNDO_HISTORY),
      historyPastMeta: [...alignedPastMeta, shiftedMeta].slice(-MAX_UNDO_HISTORY),
      historyFuture: historyFuture.slice(1),
      historyFutureMeta: alignedFutureMeta.slice(1),
      selectedNodeIds: selectedNodeIds.filter((id) => validIds.has(id)),
      selectedConnectorId:
        selectedConnectorId && validConnIds.has(selectedConnectorId) ? selectedConnectorId : null,
      swappingNodeId: swappingNodeId && validIds.has(swappingNodeId) ? swappingNodeId : null,
    }));
    recordEdit(activeBoard, true);
  },

  cancelEmptyNodeCreation(nodeId, expectedActionName) {
    const state = get();
    const current = state.activeBoard;
    if (!current || !current.nodes.some((n) => n.id === nodeId)) return;

    // Roll back to the pre-creation snapshot even if style toggles or 450ms auto-saves pushed
    // intermediate edit snapshots for this newly created node, leaving zero ghost undo entries.
    set((s) => {
      const alignedMeta: MoodboardUndoMeta[] =
        s.historyPastMeta.length === s.historyPast.length
          ? s.historyPastMeta
          : s.historyPast.map(() => ({ timestamp: 0 }));

      let creationIdx = -1;
      for (let i = s.historyPast.length - 1; i >= 0; i -= 1) {
        const snap = s.historyPast[i];
        const meta = alignedMeta[i];
        const hasNode = snap.nodes.some((n) => n.id === nodeId);
        if (!hasNode) {
          const matchesAction =
            !expectedActionName || !meta?.actionName || meta.actionName === expectedActionName;
          if (matchesAction) {
            creationIdx = i;
          }
          break;
        }
        const isTransientNoteEdit =
          meta?.coalescingKey === `note-${nodeId}` || meta?.actionName === '编辑便签';
        if (!isTransientNoteEdit) {
          break;
        }
      }

      return {
        selectedNodeIds: s.selectedNodeIds.filter((id) => id !== nodeId),
        ...(creationIdx >= 0
          ? {
              historyPast: s.historyPast.slice(0, creationIdx),
              historyPastMeta: alignedMeta.slice(0, creationIdx),
              historyFuture: [],
              historyFutureMeta: [],
            }
          : {}),
      };
    });

    get().mutateActiveBoard(
      (doc) => ({
        ...doc,
        nodes: doc.nodes.filter((n) => n.id !== nodeId),
        connectors: doc.connectors.filter(
          (c) => c.fromNodeID !== nodeId && c.toNodeID !== nodeId,
        ),
      }),
      { recordUndo: false, immediateSave: true },
    );
  },

  swapNodeAsset(nodeId, replacementAssetId, assetsById) {
    const prevAssetId = (() => {
      const node = get().activeBoard?.nodes.find((n) => n.id === nodeId);
      return node && 'assetRef' in node.kind ? node.kind.assetRef.assetID : null;
    })();
    const resolvedAssets = resolveAssetsMap(assetsById);

    get().mutateActiveBoard(
      (doc) => {
        const nextDoc: MoodboardDocument = {
          ...doc,
          nodes: doc.nodes.map((n) => {
            if (n.id !== nodeId || !('assetRef' in n.kind)) return n;
            return {
              ...n,
              kind: {
                assetRef: {
                  ...n.kind.assetRef,
                  assetID: replacementAssetId,
                  crop: null,
                },
              },
              updatedAt: msToCocoaSeconds(Date.now()),
            };
          }),
          candidateAssetIDs: Array.from(
            new Set([
              ...(prevAssetId ? [prevAssetId] : []),
              ...doc.candidateAssetIDs.filter((id) => id !== replacementAssetId),
            ]),
          ),
        };
        return applySyncedPaletteToDoc(nextDoc, resolvedAssets);
      },
      { recordUndo: true, immediateSave: true, actionName: '替换素材' },
    );

    set({ swappingNodeId: null });

    const replacementTitle = resolvedAssets.get(replacementAssetId)?.title;
    useCoordinatorStore.getState().pushToast({
      message: replacementTitle
        ? `已原地替换为「${replacementTitle}」`
        : '已原地替换素材',
      tone: 'success',
      durationMs: 2200,
    });
  },

  syncBoardPalette(assetsById) {
    const current = get().activeBoard;
    if (!current) return;
    const resolvedAssets = resolveAssetsMap(assetsById);

    get().mutateActiveBoard(
      (doc) => applySyncedPaletteToDoc(doc, resolvedAssets),
      { recordUndo: false, immediateSave: true },
    );
  },

  addAssetNodeAt(assetId, point, asset, assetsById) {
    const now = msToCocoaSeconds(Date.now());
    const resolvedAssets = resolveAssetsMap(assetsById, asset);
    const effectiveAsset = asset ?? resolvedAssets.get(assetId) ?? null;
    const ratio =
      effectiveAsset && effectiveAsset.pixelWidth > 0 && effectiveAsset.pixelHeight > 0
        ? Math.max(0.65, Math.min(1.85, effectiveAsset.pixelWidth / effectiveAsset.pixelHeight))
        : 1.25;
    const width = 240;
    const height = Math.round(width / ratio);

    get().mutateActiveBoard(
      (doc) => {
        const maxOrder = doc.nodes.reduce((m, n) => Math.max(m, n.editorialOrder), -1);
        const maxZ = doc.nodes.reduce((m, n) => Math.max(m, n.zIndex), 0);
        const center = point ?? resolveBoardCenter(doc);
        const origin = findNonOverlappingOrigin(doc.nodes, center, width, height);
        const node: BoardNode = {
          id: makeUuid(),
          kind: {
            assetRef: {
              assetID: assetId,
              crop: null,
              weight: 1,
              autoplayLoop: effectiveAsset
                ? effectiveAsset.mediaKind === 'animatedImage' ||
                  effectiveAsset.mediaKind === 'video'
                : true,
            },
          },
          frame: { x: origin.x, y: origin.y, width, height },
          zIndex: maxZ + 1,
          rotationDegrees: 0,
          flipHorizontal: false,
          flipVertical: false,
          isLocked: false,
          editorialOrder: maxOrder + 1,
          updatedAt: now,
        };
        return applySyncedPaletteToDoc(
          {
            ...doc,
            nodes: [...doc.nodes, node],
          },
          resolvedAssets,
        );
      },
      { recordUndo: true, immediateSave: true, actionName: '添加素材' },
    );
  },

  addNoteNode(style = 'warm', point, opts) {
    const now = msToCocoaSeconds(Date.now());
    const id = makeUuid();
    const isEmpty = Boolean(opts?.empty);
    get().mutateActiveBoard(
      (doc) => {
        const maxOrder = doc.nodes.reduce((m, n) => Math.max(m, n.editorialOrder), -1);
        const maxZ = doc.nodes.reduce((m, n) => Math.max(m, n.zIndex), 0);
        const center = point ?? resolveBoardCenter(doc);
        const origin = findNonOverlappingOrigin(doc.nodes, center, 260, 180);
        const node: BoardNode = {
          id,
          kind: {
            note: {
              title: isEmpty ? null : '灵感便签',
              text: isEmpty ? '' : '记录构图、材质、光影或排版思路…',
              style,
              fontSize: 14,
            },
          },
          frame: { x: origin.x, y: origin.y, width: 260, height: 180 },
          zIndex: maxZ + 1,
          rotationDegrees: 0,
          flipHorizontal: false,
          flipVertical: false,
          isLocked: false,
          editorialOrder: maxOrder + 1,
          updatedAt: now,
        };
        return { ...doc, nodes: [...doc.nodes, node] };
      },
      { recordUndo: true, immediateSave: true, actionName: opts?.actionName ?? '新增便签' },
    );
    set({ selectedNodeIds: [id], selectedConnectorId: null });
    return id;
  },

  addGroupFrameNode(tint = 'sand', point) {
    const now = msToCocoaSeconds(Date.now());
    const id = makeUuid();
    get().mutateActiveBoard(
      (doc) => {
        const maxOrder = doc.nodes.reduce((m, n) => Math.max(m, n.editorialOrder), -1);
        const minZ = doc.nodes.reduce((m, n) => Math.min(m, n.zIndex), 0);
        const center = point ?? resolveBoardCenter(doc);
        const origin = findNonOverlappingOrigin(doc.nodes, center, 440, 320);
        const node: BoardNode = {
          id,
          kind: { groupFrame: { title: '构图参考区', tint } },
          frame: { x: origin.x, y: origin.y, width: 440, height: 320 },
          zIndex: Math.min(-10, minZ - 1),
          rotationDegrees: 0,
          flipHorizontal: false,
          flipVertical: false,
          isLocked: false,
          editorialOrder: maxOrder + 1,
          updatedAt: now,
        };
        return { ...doc, nodes: [node, ...doc.nodes] };
      },
      { recordUndo: true, immediateSave: true, actionName: '添加分组' },
    );
    set({ selectedNodeIds: [id], selectedConnectorId: null });
  },

  addPaletteStripNode(point) {
    const now = msToCocoaSeconds(Date.now());
    const id = makeUuid();
    get().mutateActiveBoard(
      (doc) => {
        const maxOrder = doc.nodes.reduce((m, n) => Math.max(m, n.editorialOrder), -1);
        const maxZ = doc.nodes.reduce((m, n) => Math.max(m, n.zIndex), 0);
        const fallbackPalette = [
          { hex: '#C8B8A6', l: 75, a: 4, b: 12, proportion: 0.25 },
          { hex: '#5C6B73', l: 44, a: -4, b: -6, proportion: 0.25 },
          { hex: '#253237', l: 20, a: -4, b: -5, proportion: 0.25 },
          { hex: '#E0D6CC', l: 86, a: 2, b: 6, proportion: 0.25 },
        ];
        const colors = doc.extractedPalette.length > 0 ? doc.extractedPalette : fallbackPalette;
        const center = point ?? resolveBoardCenter(doc);
        const origin = findNonOverlappingOrigin(doc.nodes, center, 420, 84);
        const node: BoardNode = {
          id,
          kind: {
            paletteStrip: {
              colors,
              autoSyncWithBoard: true,
            },
          },
          frame: { x: origin.x, y: origin.y, width: 420, height: 84 },
          zIndex: maxZ + 1,
          rotationDegrees: 0,
          flipHorizontal: false,
          flipVertical: false,
          isLocked: false,
          editorialOrder: maxOrder + 1,
          updatedAt: now,
        };
        return { ...doc, nodes: [...doc.nodes, node] };
      },
      { recordUndo: true, immediateSave: true, actionName: '添加色卡条' },
    );
    set({ selectedNodeIds: [id], selectedConnectorId: null });
  },

  addConnector(conn) {
    const now = msToCocoaSeconds(Date.now());
    get().mutateActiveBoard(
      (doc) => ({
        ...doc,
        connectors: [...doc.connectors, { ...conn, id: makeUuid(), updatedAt: now }],
      }),
      { recordUndo: true, immediateSave: true, actionName: '添加连线' },
    );
  },

  updateConnectorLabel(connectorId, label) {
    const trimmed = label?.trim() ?? '';
    get().mutateActiveBoard(
      (doc) => ({
        ...doc,
        connectors: doc.connectors.map((c) =>
          c.id === connectorId
            ? { ...c, label: trimmed ? trimmed : null, updatedAt: msToCocoaSeconds(Date.now()) }
            : c,
        ),
      }),
      { recordUndo: true, immediateSave: true, actionName: '编辑连线标签' },
    );
  },

  updateConnector(connectorId, patch) {
    get().mutateActiveBoard(
      (doc) => ({
        ...doc,
        connectors: doc.connectors.map((c) =>
          c.id === connectorId
            ? {
                ...c,
                ...patch,
                label:
                  patch.label !== undefined
                    ? (patch.label?.trim() ? patch.label.trim() : null)
                    : c.label,
                updatedAt: msToCocoaSeconds(Date.now()),
              }
            : c,
        ),
      }),
      { recordUndo: true, immediateSave: true, actionName: '编辑连线' },
    );
  },

  reverseConnector(connectorId) {
    get().mutateActiveBoard(
      (doc) => reverseBoardConnector(doc, connectorId),
      { recordUndo: true, immediateSave: true, actionName: '反转连线方向' },
    );
  },

  removeConnector(connectorId) {
    get().mutateActiveBoard(
      (doc) => ({
        ...doc,
        connectors: doc.connectors.filter((c) => c.id !== connectorId),
      }),
      { recordUndo: true, immediateSave: true, actionName: '删除连线' },
    );
    set((s) => ({
      selectedConnectorId: s.selectedConnectorId === connectorId ? null : s.selectedConnectorId,
    }));
  },

  addInkStroke(stroke) {
    const now = msToCocoaSeconds(Date.now());
    get().mutateActiveBoard(
      (doc) => ({
        ...doc,
        inkStrokes: [
          ...doc.inkStrokes,
          {
            ...stroke,
            id: makeUuid(),
            zIndex: stroke.zIndex ?? 1000 + doc.inkStrokes.length,
            createdAt: now,
          },
        ],
      }),
      { recordUndo: true, immediateSave: true, actionName: '手绘批注' },
    );
  },

  eraseInkAndConnectors(strokeIds, connectorIds) {
    if (strokeIds.length === 0 && connectorIds.length === 0) return;
    const dropStrokes = new Set(strokeIds);
    const dropConns = new Set(connectorIds);
    get().mutateActiveBoard(
      (doc) => ({
        ...doc,
        inkStrokes: doc.inkStrokes.filter((s) => !dropStrokes.has(s.id)),
        connectors: doc.connectors.filter((c) => !dropConns.has(c.id)),
      }),
      { recordUndo: true, immediateSave: true, actionName: '擦除批注' },
    );
  },

  removeNodes(nodeIds, opts = {}) {
    const current = get().activeBoard;
    if (!current || nodeIds.length === 0) return 0;
    const drop = new Set(nodeIds);
    const removableIds = new Set(
      current.nodes
        .filter((n) => drop.has(n.id) && (opts.forceLocked || !n.isLocked))
        .map((n) => n.id),
    );
    const removedCount = removableIds.size;
    if (removedCount === 0) return 0;

    const resolvedAssets = resolveAssetsMap(opts.assetsById);
    get().mutateActiveBoard(
      (doc) => {
        const filteredDoc: MoodboardDocument = {
          ...doc,
          nodes: doc.nodes.filter((n) => !removableIds.has(n.id)),
          connectors: doc.connectors.filter(
            (c) => !removableIds.has(c.fromNodeID) && !removableIds.has(c.toNodeID),
          ),
        };
        return applySyncedPaletteToDoc(filteredDoc, resolvedAssets);
      },
      { recordUndo: true, immediateSave: true, actionName: '删除节点' },
    );
    set((s) => ({
      selectedNodeIds: s.selectedNodeIds.filter((id) => !removableIds.has(id)),
      swappingNodeId:
        s.swappingNodeId && removableIds.has(s.swappingNodeId) ? null : s.swappingNodeId,
    }));

    if (opts.showUndoToast) {
      useCoordinatorStore.getState().pushToast({
        message: `已从情绪板移除 ${removedCount} 项`,
        tone: 'info',
        actionLabel: '撤销',
        durationMs: 4500,
        onAction: () => useMoodboardStore.getState().undo(),
      });
    }
    return removedCount;
  },

  switchBoardMode(nextMode, containerWidth, assetsById, autoConfig) {
    const current = get().activeBoard;
    if (!current) return;
    if (nextMode === 'freeform' && !isAutoEditorialMode(current.mode)) {
      return;
    }
    get().mutateActiveBoard(
      (doc) => {
        if (nextMode === 'freeform') {
          return freezeIntoFreeform(doc, containerWidth, assetsById);
        }
        const prevCfg: AutoLayoutConfig = isAutoEditorialMode(doc.mode)
          ? doc.mode.autoEditorial._0
          : { columns: 4, spacing: 16, style: 'balanced', showPaletteStrip: true };
        return {
          ...doc,
          mode: {
            autoEditorial: {
              _0: { ...prevCfg, ...autoConfig },
            },
          },
        };
      },
      { recordUndo: true, immediateSave: true, actionName: '切换画布模式' },
    );
  },

  tidyActiveBoard(assetsById) {
    const selected = new Set(get().selectedNodeIds);
    get().mutateActiveBoard(
      (doc) => tidyNodesInFreeform(doc, selected, assetsById),
      { recordUndo: true, immediateSave: true, actionName: '整理画布' },
    );
  },

  alignSelectedNodes(edge) {
    const ids = new Set(get().selectedNodeIds);
    if (ids.size < 2) return;
    get().mutateActiveBoard(
      (doc) => alignBoardNodes(doc, ids, edge),
      { recordUndo: true, immediateSave: true, actionName: '对齐节点' },
    );
  },

  distributeSelectedNodes(axis) {
    const ids = new Set(get().selectedNodeIds);
    if (ids.size < 3) return;
    get().mutateActiveBoard(
      (doc) => distributeBoardNodes(doc, ids, axis),
      { recordUndo: true, immediateSave: true, actionName: '分布节点' },
    );
  },

  moveSelectedLayer(action) {
    const ids = new Set(get().selectedNodeIds);
    if (ids.size === 0) return;
    get().mutateActiveBoard(
      (doc) => moveBoardNodeLayer(doc, ids, action),
      { recordUndo: true, immediateSave: true, actionName: '调整图层顺序' },
    );
  },

  scaleSelectedNodes(factor, anchor) {
    const ids = new Set(get().selectedNodeIds);
    if (ids.size === 0) return;
    get().mutateActiveBoard(
      (doc) => scaleBoardNodes(doc, ids, factor, anchor),
      { recordUndo: true, immediateSave: true, actionName: '缩放选区' },
    );
  },

  groupSelectedNodes(title = '新建分组', tint = 'neutral') {
    const current = get().activeBoard;
    const ids = new Set(get().selectedNodeIds);
    if (!current || ids.size === 0) return null;
    const result = groupBoardNodes(current, ids, title, tint);
    if ('error' in result) {
      if (result.error === 'nested-group') {
        useCoordinatorStore.getState().pushToast({
          message: '暂不支持在分组内再嵌套分组',
          tone: 'info',
          durationMs: 2400,
        });
      }
      return null;
    }
    get().mutateActiveBoard(() => result.doc, {
      recordUndo: true,
      immediateSave: true,
      actionName: '编组',
    });
    set({ selectedNodeIds: [result.groupId], selectedConnectorId: null });
    return result.groupId;
  },

  ungroupSelectedNodes() {
    const current = get().activeBoard;
    const ids = new Set(get().selectedNodeIds);
    if (!current || ids.size === 0) return;
    const hasGroup = current.nodes.some((n) => ids.has(n.id) && 'groupFrame' in n.kind);
    if (!hasGroup) return;
    get().mutateActiveBoard(
      (doc) => ungroupBoardNodes(doc, ids),
      { recordUndo: true, immediateSave: true, actionName: '取消编组' },
    );
    set((s) => ({
      selectedNodeIds: s.selectedNodeIds.filter(
        (id) => !current.nodes.some((n) => n.id === id && 'groupFrame' in n.kind),
      ),
    }));
  },

  nudgeSelectedNodes(dx, dy) {
    const ids = new Set(get().selectedNodeIds);
    if (ids.size === 0 || (dx === 0 && dy === 0)) return;
    get().mutateActiveBoard(
      (doc) => nudgeBoardNodes(doc, ids, dx, dy),
      {
        recordUndo: true,
        immediateSave: false,
        actionName: '微调位置',
        coalescingKey: 'canvas-nudge',
      },
    );
  },

  duplicateSelectedNodes(offset = { x: 24, y: 24 }) {
    const current = get().activeBoard;
    const ids = new Set(get().selectedNodeIds);
    if (!current || ids.size === 0) return [];
    const { doc, pastedIds } = duplicateBoardNodes(current, ids, offset);
    if (pastedIds.length === 0) return [];
    const resolvedAssets = resolveAssetsMap();
    get().mutateActiveBoard(() => applySyncedPaletteToDoc(doc, resolvedAssets), {
      recordUndo: true,
      immediateSave: true,
      actionName: '创建副本',
    });
    set({ selectedNodeIds: pastedIds, selectedConnectorId: null });
    return pastedIds;
  },

  pasteBoardFragment(fragment, targetCenter, assetsById) {
    const current = get().activeBoard;
    if (!current || fragment.nodes.length === 0) return [];
    const { doc, pastedIds } = pasteBoardFragment(current, fragment, targetCenter);
    if (pastedIds.length === 0) return [];
    const resolvedAssets = resolveAssetsMap(assetsById);
    get().mutateActiveBoard(() => applySyncedPaletteToDoc(doc, resolvedAssets), {
      recordUndo: true,
      immediateSave: true,
      actionName: '粘贴画布元素',
    });
    set({ selectedNodeIds: pastedIds, selectedConnectorId: null });
    return pastedIds;
  },
}));

let inflightMoodboardNativePaste: {
  startedAt: number;
  promise: Promise<boolean>;
} | null = null;

export function getInflightMoodboardNativePaste(): Promise<boolean> | null {
  if (
    inflightMoodboardNativePaste &&
    Date.now() - inflightMoodboardNativePaste.startedAt < 500
  ) {
    return inflightMoodboardNativePaste.promise;
  }
  return null;
}

/**
 * Single-source-of-truth Moodboard clipboard paste coordinator:
 * - Always queries OS `com.charkle.board-fragment` first (covers cross-restart / cross-window paste).
 * - In Tauri desktop runtime, when OS clipboard no longer holds a board fragment, clears stale
 *   in-memory fragment/asset caches so external copies (files / screenshots / URLs) are never
 *   hijacked, and imports external `CF_HDROP` files directly onto the active board.
 * - Falls back to in-memory `clipboardFragmentJson` / `clipboardAssetIds` only in non-Tauri
 *   browser/Vitest environments where no OS clipboard channel exists.
 */
export async function pasteMoodboardFromClipboard(opts?: {
  dropPt?: BoardPoint | null;
  assetsById?: Map<string, AssetRecord>;
  allowEmptyToast?: boolean;
}): Promise<boolean> {
  const mb = useMoodboardStore.getState();
  const board = mb.activeBoard;
  if (!board) return false;
  const transport = getTransport();
  const coord = useCoordinatorStore.getState();
  const lib = useLibraryStore.getState();
  const origin = opts?.dropPt ?? resolveBoardCenter(board);
  const assetsMap = opts?.assetsById ?? resolveAssetsMap();
  const tauri = isTauriRuntime();

  // 1. OS clipboard rich board fragment (`com.charkle.board-fragment`)
  const systemJson = await transport.readBoardFragmentClipboard().catch(() => null);
  let rawJson: string | null = systemJson;
  if (!systemJson) {
    if (tauri) {
      if (mb.clipboardFragmentJson !== null) {
        mb.setBoardFragmentClipboard(null);
      }
      if (mb.clipboardAssetIds.length > 0 || mb.clipboardIsCut) {
        mb.setBoardClipboard([], false);
      }
      rawJson = null;
    } else {
      rawJson = mb.clipboardFragmentJson;
    }
  }

  const fragment = parseBoardFragmentJson(rawJson);
  if (fragment && fragment.nodes.length > 0) {
    const pastedIds = mb.pasteBoardFragment(fragment, origin, assetsMap);
    if (pastedIds.length > 0) {
      if (mb.clipboardIsCut) {
        mb.setBoardClipboard([], false);
      }
      coord.pushToast({
        message: `已粘贴 ${pastedIds.length} 项画布元素`,
        tone: 'success',
        durationMs: 2200,
      });
      return true;
    }
  }

  // 2. Non-Tauri in-memory asset-ID fallback
  if (!tauri && mb.clipboardAssetIds.length > 0) {
    const ids = [...mb.clipboardAssetIds];
    ids.forEach((aid, idx) => {
      mb.addAssetNodeAt(
        aid,
        { x: origin.x + idx * 24, y: origin.y + idx * 24 },
        assetsMap.get(aid) ?? null,
        assetsMap,
      );
    });
    if (mb.clipboardIsCut) {
      mb.setBoardClipboard([], false);
    }
    mb.syncBoardPalette(assetsMap);
    coord.pushToast({
      message: `已粘贴 ${ids.length} 项素材到情绪板`,
      tone: 'success',
    });
    return true;
  }

  // 3. External OS local files (`CF_HDROP`) -> import and place directly onto the active board
  const nativeFiles = await transport.readClipboardFilePaths().catch(() => [] as string[]);
  if (nativeFiles.length > 0) {
    const boardTitle = board.title || '情绪板';
    const created = await lib.importLocalFilesWithMode(nativeFiles, {
      targetFolderId: null,
      destination: coord.destination,
      surface: 'mainWindow',
      overrideMode: null,
      summaryFormatter: (count) => `已导入并上板 ${count} 项素材到「${boardTitle}」`,
    });
    if (created.length > 0) {
      const latestMb = useMoodboardStore.getState();
      const latestLib = useLibraryStore.getState();
      const freshAssetsMap = new Map<string, AssetRecord>(assetsMap);
      for (const a of latestLib.allAssets) freshAssetsMap.set(a.id, a);
      for (const a of latestLib.assets) freshAssetsMap.set(a.id, a);
      for (const a of created) freshAssetsMap.set(a.id, a);

      if (opts?.dropPt && latestMb.activeBoard?.id === board.id) {
        created.forEach((asset, idx) => {
          latestMb.addAssetNodeAt(
            asset.id,
            { x: origin.x + idx * 28, y: origin.y + idx * 24 },
            asset,
            freshAssetsMap,
          );
        });
      } else {
        await latestMb.addAssetsToBoard(
          board.id,
          created.map((a) => a.id),
          { silentToast: true },
        );
      }
    }
    return true;
  }

  if (opts?.allowEmptyToast) {
    coord.pushToast({
      message: '剪贴板中没有可粘贴的情绪板元素',
      tone: 'info',
      durationMs: 2200,
    });
  }
  return false;
}

export function startMoodboardNativePasteCheck(opts?: {
  dropPt?: BoardPoint | null;
  assetsById?: Map<string, AssetRecord>;
}): Promise<boolean> {
  const promise = pasteMoodboardFromClipboard({
    dropPt: opts?.dropPt,
    assetsById: opts?.assetsById,
    allowEmptyToast: false,
  });
  inflightMoodboardNativePaste = { startedAt: Date.now(), promise };
  return promise;
}

setBoardLeaveGuard((resume) => {
  if (!prepareBoardLeave()) return false;
  void requestBoardLeave().then((allow) => { if (allow) resume(); });
  return true;
});
