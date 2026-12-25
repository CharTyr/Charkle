import { pasteLocalFiles } from '../capture/pasteLocalFiles';
import {
  pasteMoodboardFromClipboard,
  registerBoardDrafts,
  startMoodboardNativePasteCheck,
} from '../../stores/moodboardStore';
import { MoodboardUnsavedIndicator } from './MoodboardUnsavedGuard';
import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  Add16Regular,
  AlignBottom16Regular,
  AlignCenterHorizontal16Regular,
  AlignCenterVertical16Regular,
  AlignDistributeLeft16Regular,
  AlignDistributeTop16Regular,
  AlignLeft16Regular,
  AlignRight16Regular,
  AlignTop16Regular,
  ArrowBidirectionalLeftRight16Regular,
  ArrowDownload16Regular,
  ArrowLeft16Regular,
  ArrowRedo16Regular,
  ArrowRotateClockwise16Regular,
  ArrowRotateCounterclockwise16Regular,
  ArrowSwap16Regular,
  ArrowSync16Regular,
  ArrowUndo16Regular,
  ArrowUpload16Regular,
  ArrowUpRight16Regular,
  Checkmark16Regular,
  ChevronDown16Regular,
  Clipboard16Regular,
  Color16Regular,
  CompassNorthwest16Regular,
  Copy16Regular,
  Crop16Regular,
  Cube16Regular,
  Cursor16Regular,
  Cut16Regular,
  Delete16Regular,
  DocumentPdf16Regular,
  DocumentText16Regular,
  Edit16Regular,
  Eraser20Regular,
  ErrorCircle16Regular,
  Eye16Regular,
  Filmstrip16Regular,
  FlipHorizontal16Regular,
  FlipVertical16Regular,
  FolderOpen16Regular,
  FullScreenMaximize16Regular,
  Globe16Regular,
  Grid16Regular,
  HandLeft16Regular,
  Image16Regular,
  LayerDiagonal16Regular,
  LockClosed16Regular,
  LockOpen16Regular,
  MusicNote216Regular,
  Note16Regular,
  Open16Regular,
  PanelRight16Regular,
  Pen16Regular,
  Search16Regular,
  Sparkle16Regular,
  SquareHint16Regular,
  Stack16Regular,
  StackOff16Regular,
  Star16Filled,
  Star16Regular,
  Subtract16Regular,
  Tag16Regular,
  Wand16Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import {
  Button,
  CharkleSlider,
  ContextMenu,
  MenuItem,
  MenuLabel,
  MenuSeparator,
  MenuSub,
  Popover,
  SegmentedControl,
  Tooltip,
  isSystemMotionReduced,
  useResolvedIsDark,
} from '../../design-system';
import {
  isPlainWebBookmark as isPlainWebBookmarkHelper,
  useCoordinatorStore,
  useLibraryStore,
  useMoodboardStore,
} from '../../stores';
import {
  isAutoEditorialMode,
  msToCocoaSeconds,
  type AssetRecord,
  type BoardExportBackground,
  type BoardImageFormat,
  type BoardNode,
  type BoardPoint,
  type BoardRect,
  type ConnectorAnchor,
  type ConnectorStyle,
  type EditorialStyle,
  type GroupTint,
  type InkStrokePoint,
  type MoodboardExportOptions,
  type NormalizedCropRect,
  type NoteStyle,
  type SidebarDestination,
} from '../../types/domain';
import { useDndStore } from '../dnd/dndStore';
import {
  beginPointerDrag,
  registerPointerDragHandlers,
  wasRecentPointerDrag,
} from '../dnd/PointerDragContext';
import {
  clampMoodboardZoom,
  contentBoundingBox,
  extractBoardFragment,
  rotatedPoint,
  scaleBoardNodes,
  unionNodeBoundingBox,
} from './boardCommands';
import { CANDIDATE_DRAG_MIME, CandidatePoolPanel } from './CandidatePoolPanel';
import {
  GROUP_TINT_PALETTE,
  NOTE_STYLE_PALETTE,
  buildConnectorSvgPath,
  buildInkStrokeSvgPath,
  getGroupTintPalette,
  getNoteStylePalette,
  isLightHex,
  normalizeDegrees,
  reflowNodesInsideGroupFrame,
  sanitizeExportFileName,
  solveEditorialLayout,
} from './editorial';
import {
  computeDotGridMetrics,
  resolveZoomLodTier,
  solveMoodboardHUDLayout,
  type ZoomLodTier,
} from './hudLayout';
import { MoodboardGeneratorModal } from './MoodboardGeneratorModal';
import { NoteEditOverlay } from './NoteEditOverlay';

type CanvasTool = 'select' | 'hand' | 'connector' | 'ink' | 'eraser';
type ResizeCorner = 'topLeading' | 'topTrailing' | 'bottomLeading' | 'bottomTrailing';

interface CameraState {
  center: BoardPoint;
  zoom: number;
}

interface AlignmentGuides {
  vertical: number | null;
  horizontal: number | null;
}

interface LiveDragState {
  anchorNodeId: string;
  movingIds: Set<string>;
  startClientX: number;
  startClientY: number;
  dx: number;
  dy: number;
  started: boolean;
  altDuplicate?: boolean;
}

interface LiveResizeState {
  nodeId: string;
  corner: ResizeCorner | null;
  sideEdge: -1 | 0 | 1;
  startClientX: number;
  startClientY: number;
  origRect: BoardRect;
  liveRect: BoardRect;
  rotationDegrees: number;
  kindKey: 'assetRef' | 'note' | 'groupFrame' | 'paletteStrip';
  enclosedChildIds: string[];
  reflowedChildren: Record<string, BoardRect>;
}

interface LiveMultiScaleState {
  nodeIds: string[];
  corner: ResizeCorner;
  origBounds: BoardRect;
  cornerAnchorWorld: BoardPoint;
  activeAnchorWorld: BoardPoint;
  startDist: number;
  factor: number;
  previewFrames: Record<string, BoardRect>;
}

interface LiveRotateState {
  nodeId: string;
  centerScreenX: number;
  centerScreenY: number;
  startDegrees: number;
  dragStartAngle: number;
  liveDegrees: number;
}

interface LivePortConnectorState {
  fromNodeID: string;
  fromAnchor: ConnectorAnchor;
  startWorld: BoardPoint;
  cursorWorld: BoardPoint;
}

interface LivePanState {
  startClientX: number;
  startClientY: number;
  startCenter: BoardPoint;
  fromSpace: boolean;
}

interface LiveMarqueeState {
  startScreen: BoardPoint;
  curScreen: BoardPoint;
  started: boolean;
}

interface LiveEraserState {
  strokeIds: Set<string>;
  connectorIds: Set<string>;
}

const SNAP_THRESHOLD_PX = 6;
const CALM_INK_SWATCHES: ReadonlyArray<{ name: string; hex: string }> = [
  { name: '陶红', hex: '#D95D48' },
  { name: '墨炭', hex: '#2C3038' },
  { name: '钴蓝', hex: '#3D6A99' },
  { name: '青苔', hex: '#4D7C5F' },
  { name: '赭黄', hex: '#C7933B' },
  { name: '粉白', hex: '#EFECE6' },
];

const RESIZE_CORNERS: ReadonlyArray<{
  id: ResizeCorner;
  signX: -1 | 1;
  signY: -1 | 1;
  cursor: string;
}> = [
  { id: 'topLeading', signX: -1, signY: -1, cursor: 'nwse-resize' },
  { id: 'topTrailing', signX: 1, signY: -1, cursor: 'nesw-resize' },
  { id: 'bottomLeading', signX: -1, signY: 1, cursor: 'nesw-resize' },
  { id: 'bottomTrailing', signX: 1, signY: 1, cursor: 'nwse-resize' },
];

function escapeCssAttrValue(value: string): string {
  return typeof CSS !== 'undefined' && typeof CSS.escape === 'function'
    ? CSS.escape(value)
    : value.replace(/["\\]/g, '\\$&');
}

function isRectInsideGroup(
  child: BoardRect,
  group: BoardRect,
  groupRotationDegrees = 0,
): boolean {
  const cx = child.x + child.width * 0.5;
  const cy = child.y + child.height * 0.5;
  const center = { x: group.x + group.width * 0.5, y: group.y + group.height * 0.5 };
  const local =
    Number.isFinite(groupRotationDegrees) && Math.abs(groupRotationDegrees) > 0.0001
      ? rotatedPoint({ x: cx, y: cy }, center, -groupRotationDegrees)
      : { x: cx, y: cy };
  return (
    local.x >= group.x &&
    local.x <= group.x + group.width &&
    local.y >= group.y &&
    local.y <= group.y + group.height
  );
}

function isPointInsideHollowGroupInterior(
  worldPt: BoardPoint,
  rect: BoardRect,
  rotationDegrees: number,
): boolean {
  const center = { x: rect.x + rect.width * 0.5, y: rect.y + rect.height * 0.5 };
  const local =
    Number.isFinite(rotationDegrees) && Math.abs(rotationDegrees) > 0.0001
      ? rotatedPoint(worldPt, center, -rotationDegrees)
      : worldPt;
  const relX = local.x - rect.x;
  const relY = local.y - rect.y;
  return relY > 38 && relX > 12 && relX < rect.width - 12 && relY < rect.height - 12;
}

function positiveMod(a: number, m: number): number {
  const r = a % m;
  return r < 0 ? r + m : r;
}

function minSizeForKindKey(
  kindKey: 'assetRef' | 'note' | 'groupFrame' | 'paletteStrip',
): { width: number; height: number } {
  if (kindKey === 'note') return { width: 140, height: 96 };
  if (kindKey === 'groupFrame') return { width: 180, height: 120 };
  if (kindKey === 'paletteStrip') return { width: 160, height: 48 };
  return { width: 84, height: 60 };
}

function nodeKindKey(kind: BoardNode['kind']): 'assetRef' | 'note' | 'groupFrame' | 'paletteStrip' {
  if ('note' in kind) return 'note';
  if ('groupFrame' in kind) return 'groupFrame';
  if ('paletteStrip' in kind) return 'paletteStrip';
  return 'assetRef';
}

function isPlainWebBookmarkAsset(
  asset: AssetRecord | undefined,
): asset is AssetRecord & { sourceURL: string } {
  return Boolean(asset && isPlainWebBookmarkHelper(asset) && typeof asset.sourceURL === 'string');
}

export type MoodboardDockLayoutTier = 'wide' | 'medium' | 'compact';

export interface MoodboardDockLayoutSpec {
  tier: MoodboardDockLayoutTier;
  inlineToolOptions: boolean;
  compactButtons: boolean;
  showInsertLabels: boolean;
  showExportLabel: boolean;
  scrollDockFallback: boolean;
  compactHeader: boolean;
  paletteTrailingClearance: boolean;
}

/**
 * Pure 3-tier responsive breakpoint resolver matching macOS `MoodboardDockLayoutTier`.
 * - `wide` (`>= 820`): centered Tool Dock + bottom-right Zoom pill (inline tool options `>= 960`)
 * - `medium` (`560..819`): single-row flex distributing Tool Dock + Zoom pill side-by-side
 * - `compact` (`< 560`): Zoom pill stacks cleanly above-right of Tool Dock (`< 430` horizontal glide)
 */
export function resolveMoodboardDockTier(stageWidth: number): MoodboardDockLayoutTier {
  const w = Number.isFinite(stageWidth) ? stageWidth : 1060;
  if (w >= 820) return 'wide';
  if (w >= 560) return 'medium';
  return 'compact';
}

export function resolveMoodboardDockLayout(stageWidth: number): MoodboardDockLayoutSpec {
  const w = Number.isFinite(stageWidth) ? stageWidth : 1060;
  const tier = resolveMoodboardDockTier(w);
  return {
    tier,
    inlineToolOptions: tier === 'wide' && w >= 960,
    compactButtons: tier === 'compact' || w < 680,
    showInsertLabels: tier === 'wide' || w >= 680,
    showExportLabel: tier === 'wide' || w >= 700,
    scrollDockFallback: w < 430,
    compactHeader: w < 520,
    paletteTrailingClearance: w < 680,
  };
}

function worldToScreen(pt: BoardPoint, cam: CameraState, size: { width: number; height: number }): BoardPoint {
  return {
    x: (pt.x - cam.center.x) * cam.zoom + size.width * 0.5,
    y: (pt.y - cam.center.y) * cam.zoom + size.height * 0.5,
  };
}

function screenToWorld(pt: BoardPoint, cam: CameraState, size: { width: number; height: number }): BoardPoint {
  return {
    x: (pt.x - size.width * 0.5) / cam.zoom + cam.center.x,
    y: (pt.y - size.height * 0.5) / cam.zoom + cam.center.y,
  };
}

function withCacheBust(url: string, updatedAt: number | string | undefined): string {
  if (!url || url.startsWith('data:') || url.startsWith('blob:') || updatedAt === undefined) {
    return url;
  }
  const sep = url.includes('?') ? '&' : '?';
  return `${url}${sep}v=${encodeURIComponent(String(updatedAt))}`;
}

function renderAssetFallbackIcon(kind: AssetRecord['mediaKind'] | undefined) {
  switch (kind) {
    case 'video':
    case 'animatedImage':
      return <Filmstrip16Regular className="w-5 h-5" />;
    case 'audio':
      return <MusicNote216Regular className="w-5 h-5" />;
    case 'document':
      return <DocumentText16Regular className="w-5 h-5" />;
    case 'webBookmark':
      return <Globe16Regular className="w-5 h-5" />;
    case 'model3D':
      return <Cube16Regular className="w-5 h-5" />;
    default:
      return <Image16Regular className="w-5 h-5" />;
  }
}

interface BoardAssetMediaProps {
  assetId: string;
  asset: AssetRecord | undefined;
  libraryBootstrapped: boolean;
  weight: number;
  preferHighRes?: boolean;
  autoplayLoop: boolean;
  cropStyle: React.CSSProperties;
  onRemoveMissing: () => void;
}

const BoardAssetMedia: React.FC<BoardAssetMediaProps> = ({
  assetId,
  asset,
  libraryBootstrapped,
  weight,
  preferHighRes = false,
  autoplayLoop,
  cropStyle,
  onRemoveMissing,
}) => {
  const transport = getTransport();
  const isMissing = libraryBootstrapped && !asset;
  const isSwatch = Boolean(asset?.fileName.toLowerCase().endsWith('.swatch'));
  const thumbTier = weight >= 2 || preferHighRes ? 'preview1400' : 'grid520';
  const thumbUrl =
    isMissing || isSwatch
      ? ''
      : withCacheBust(transport.thumbnailUrl(assetId, thumbTier), asset?.updatedAt);
  const videoUrl =
    !isMissing && asset?.mediaKind === 'video'
      ? transport.originalUrl(assetId, { cachedOnly: true })
      : '';
  const [imgFailed, setImgFailed] = useState(false);
  const [videoFailed, setVideoFailed] = useState(false);
  const videoRef = useRef<HTMLVideoElement | null>(null);

  useEffect(() => {
    setImgFailed(false);
    setVideoFailed(false);
  }, [assetId, thumbUrl, videoUrl]);

  useEffect(() => {
    const v = videoRef.current;
    return () => {
      if (v) {
        v.pause();
        v.removeAttribute('src');
        try {
          v.load();
        } catch {
          // Ignore in jsdom
        }
      }
    };
  }, [videoUrl, videoFailed]);

  if (isMissing) {
    return (
      <div
        data-testid="missing-asset-placeholder"
        className="w-full h-full flex flex-col items-center justify-center gap-2 p-3 text-center bg-[var(--bg-subtle)] text-[var(--text-secondary)]"
      >
        <ErrorCircle16Regular className="w-5 h-5 text-[var(--text-tertiary)] shrink-0" />
        <div className="text-[11px] font-medium leading-snug text-[var(--text-secondary)]">
          原素材已从素材库移除
        </div>
        <button
          type="button"
          onMouseDown={(e) => e.stopPropagation()}
          onClick={(e) => {
            e.stopPropagation();
            onRemoveMissing();
          }}
          className="charkle-pressable px-2 py-0.5 rounded-[var(--radius-chip)] bg-[var(--bg-elevated)] border border-[var(--border-hairline)] hover:border-[var(--danger)] hover:text-[var(--danger)] text-[10.5px] font-medium text-[var(--text-primary)] cursor-pointer"
        >
          从画布移除
        </button>
      </div>
    );
  }

  const primaryHex = asset?.dominantColors?.[0]?.hex?.trim() || null;
  const secondaryHex = asset?.dominantColors?.[1]?.hex?.trim() || null;
  const swatchHex = (primaryHex || '#64748B').toUpperCase();
  const swatchLight = isLightHex(swatchHex);

  if (isSwatch) {
    return (
      <div
        style={{ backgroundColor: swatchHex }}
        className="w-full h-full flex flex-col items-center justify-center gap-1 p-3 select-none"
      >
        <span
          style={{ color: swatchLight ? 'rgba(0,0,0,0.8)' : 'rgba(255,255,255,0.92)' }}
          className="text-[13px] font-semibold charkle-mono tracking-tight"
        >
          {swatchHex}
        </span>
        {asset?.title && (
          <span
            style={{ color: swatchLight ? 'rgba(0,0,0,0.62)' : 'rgba(255,255,255,0.74)' }}
            className="text-[10.5px] font-medium truncate max-w-full"
          >
            {asset.title}
          </span>
        )}
      </div>
    );
  }

  if (asset?.mediaKind === 'video' && !videoFailed && videoUrl) {
    return (
      <video
        ref={videoRef}
        src={videoUrl}
        poster={withCacheBust(transport.thumbnailUrl(assetId, 'preview1400'), asset.updatedAt)}
        muted
        loop={autoplayLoop}
        autoPlay={autoplayLoop}
        playsInline
        onError={() => setVideoFailed(true)}
        className="w-full h-full object-cover"
      />
    );
  }

  if (!imgFailed && thumbUrl) {
    return (
      <img
        src={thumbUrl}
        alt={asset?.title ?? '素材'}
        draggable={false}
        onError={() => setImgFailed(true)}
        style={cropStyle}
        className="object-cover"
      />
    );
  }

  const fallbackBackdrop: React.CSSProperties =
    primaryHex && secondaryHex
      ? { backgroundImage: `linear-gradient(135deg, ${primaryHex}33 0%, ${secondaryHex}24 100%)` }
      : primaryHex
        ? { backgroundColor: `${primaryHex}28` }
        : {};

  return (
    <div
      style={fallbackBackdrop}
      className="w-full h-full flex flex-col items-center justify-center gap-1.5 p-3 text-center bg-[var(--bg-subtle)] text-[var(--text-secondary)]"
    >
      {renderAssetFallbackIcon(asset?.mediaKind)}
      <span className="text-[11px] font-medium truncate max-w-full">
        {asset?.title || asset?.fileName || '素材预览不可用'}
      </span>
    </div>
  );
};

export const MoodboardStudioView: React.FC = () => {
  const setDestination = useCoordinatorStore((s) => s.setDestination);
  const setSelection = useCoordinatorStore((s) => s.setSelection);
  const openQuickLook = useCoordinatorStore((s) => s.openQuickLook);
  const requestGalleryReveal = useCoordinatorStore((s) => s.requestGalleryReveal);
  const inspectorOpen = useCoordinatorStore((s) => s.inspectorOpen);
  const setInspectorOpen = useCoordinatorStore((s) => s.setInspectorOpen);
  const toggleInspector = useCoordinatorStore((s) => s.toggleInspector);
  const setVisualFilterBarOpen = useCoordinatorStore((s) => s.setVisualFilterBarOpen);
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const allLibraryAssets = useLibraryStore((s) => s.allAssets);
  const filteredLibraryAssets = useLibraryStore((s) => s.assets);
  const libraryBootstrapped = useLibraryStore((s) => s.bootstrapped);
  const libraryAssets = allLibraryAssets.length > 0 ? allLibraryAssets : filteredLibraryAssets;
  const setCriteria = useLibraryStore((s) => s.setCriteria);
  const clearVisualFilters = useLibraryStore((s) => s.clearVisualFilters);
  const ingestImageBase64 = useLibraryStore((s) => s.ingestImageBase64);

  const pointerDrag = useDndStore((s) => s.pointerDrag);
  const pointerTarget = useDndStore((s) => s.pointerTarget);
  const osFileDrop = useDndStore((s) => s.osFileDrop);

  const activeBoard = useMoodboardStore((s) => s.activeBoard);
  const historyPast = useMoodboardStore((s) => s.historyPast);
  const historyFuture = useMoodboardStore((s) => s.historyFuture);
  const selectedNodeIds = useMoodboardStore((s) => s.selectedNodeIds);
  const selectedConnectorId = useMoodboardStore((s) => s.selectedConnectorId);
  const swappingNodeId = useMoodboardStore((s) => s.swappingNodeId);
  const setSelectedNodeIds = useMoodboardStore((s) => s.setSelectedNodeIds);
  const setSelectedConnectorId = useMoodboardStore((s) => s.setSelectedConnectorId);
  const setSwappingNodeId = useMoodboardStore((s) => s.setSwappingNodeId);
  const setBoardClipboard = useMoodboardStore((s) => s.setBoardClipboard);
  const setBoardFragmentClipboard = useMoodboardStore((s) => s.setBoardFragmentClipboard);
  const mutateActiveBoard = useMoodboardStore((s) => s.mutateActiveBoard);
  const persistViewportQuietly = useMoodboardStore((s) => s.persistViewportQuietly);
  const retrySaveNow = useMoodboardStore((s) => s.retrySaveNow);
  const undo = useMoodboardStore((s) => s.undo);
  const redo = useMoodboardStore((s) => s.redo);
  const cancelEmptyNodeCreation = useMoodboardStore((s) => s.cancelEmptyNodeCreation);
  const addAssetNodeAt = useMoodboardStore((s) => s.addAssetNodeAt);
  const addNoteNode = useMoodboardStore((s) => s.addNoteNode);
  const addGroupFrameNode = useMoodboardStore((s) => s.addGroupFrameNode);
  const addPaletteStripNode = useMoodboardStore((s) => s.addPaletteStripNode);
  const addConnector = useMoodboardStore((s) => s.addConnector);
  const updateConnectorLabel = useMoodboardStore((s) => s.updateConnectorLabel);
  const updateConnector = useMoodboardStore((s) => s.updateConnector);
  const reverseConnector = useMoodboardStore((s) => s.reverseConnector);
  const removeConnector = useMoodboardStore((s) => s.removeConnector);
  const addInkStroke = useMoodboardStore((s) => s.addInkStroke);
  const eraseInkAndConnectors = useMoodboardStore((s) => s.eraseInkAndConnectors);
  const removeNodes = useMoodboardStore((s) => s.removeNodes);
  const switchBoardMode = useMoodboardStore((s) => s.switchBoardMode);
  const tidyActiveBoard = useMoodboardStore((s) => s.tidyActiveBoard);
  const alignSelectedNodes = useMoodboardStore((s) => s.alignSelectedNodes);
  const distributeSelectedNodes = useMoodboardStore((s) => s.distributeSelectedNodes);
  const moveSelectedLayer = useMoodboardStore((s) => s.moveSelectedLayer);
  const groupSelectedNodes = useMoodboardStore((s) => s.groupSelectedNodes);
  const ungroupSelectedNodes = useMoodboardStore((s) => s.ungroupSelectedNodes);
  const nudgeSelectedNodes = useMoodboardStore((s) => s.nudgeSelectedNodes);
  const duplicateSelectedNodes = useMoodboardStore((s) => s.duplicateSelectedNodes);

  const isDark = useResolvedIsDark();
  const transport = getTransport();

  const stageRef = useRef<HTMLDivElement | null>(null);
  const exportBtnRef = useRef<HTMLButtonElement | null>(null);
  const cropBtnRef = useRef<HTMLButtonElement | null>(null);
  const alignBtnRef = useRef<HTMLButtonElement | null>(null);
  const layerBtnRef = useRef<HTMLButtonElement | null>(null);
  const zoomBtnRef = useRef<HTMLButtonElement | null>(null);
  const noteOverlayFlushRef = useRef<(() => void) | null>(null);
  const hoverSuspendTimerRef = useRef<number | null>(null);
  const hoverDwellTimerRef = useRef<number | null>(null);
  const lastWheelZoomAtRef = useRef<number>(0);

  const [stageSize, setStageSize] = useState({ width: 1060, height: 720 });
  const [tool, setTool] = useState<CanvasTool>('select');
  const [hoveredNodeId, setHoveredNodeId] = useState<string | null>(null);
  const [hoveredDwellNodeId, setHoveredDwellNodeId] = useState<string | null>(null);
  const [hoverSuspended, setHoverSuspended] = useState(false);
  const [editingNoteId, setEditingNoteId] = useState<string | null>(null);
  const [editingNoteIsNew, setEditingNoteIsNew] = useState(false);
  const [editingGroupId, setEditingGroupId] = useState<string | null>(null);
  const [groupTitleDraft, setGroupTitleDraft] = useState<{ nodeId: string; title: string } | null>(
    null,
  );
  const groupTitleDraftRef = useRef<{ nodeId: string; title: string } | null>(null);
  const [cropDraft, setCropDraft] = useState<{
    nodeId: string;
    crop: NormalizedCropRect | null;
  } | null>(null);
  const cropDraftRef = useRef<{ nodeId: string; crop: NormalizedCropRect | null } | null>(null);
  const [editingConnector, setEditingConnector] = useState<{
    id: string;
    x: number;
    y: number;
    draft: string;
  } | null>(null);

  const [genOpen, setGenOpen] = useState(false);
  const [exportOpen, setExportOpen] = useState(false);
  const [cropOpen, setCropOpen] = useState(false);
  const [alignMenuOpen, setAlignMenuOpen] = useState(false);
  const [layerMenuOpen, setLayerMenuOpen] = useState(false);
  const [zoomMenuOpen, setZoomMenuOpen] = useState(false);
  const [showDotGrid, setShowDotGrid] = useState(true);
  const [titleDraft, setTitleDraft] = useState(activeBoard?.title ?? '');
  const [copiedPaletteHex, setCopiedPaletteHex] = useState<string | null>(null);

  // Camera state (center + zoom [0.05, 8.0] + hysteresis Zoom LOD)
  const [camera, setCamera] = useState<CameraState>({ center: { x: 520, y: 340 }, zoom: 1 });
  const [zoomLod, setZoomLod] = useState<ZoomLodTier>('normal');
  const [cameraAnimated, setCameraAnimated] = useState(false);
  const cameraAnimTimerRef = useRef<number | null>(null);

  useEffect(() => {
    setZoomLod((prev) => resolveZoomLodTier(prev, camera.zoom));
  }, [camera.zoom]);

  const suspendHoverBriefly = useCallback(() => {
    setHoverSuspended(true);
    if (hoverSuspendTimerRef.current !== null) {
      window.clearTimeout(hoverSuspendTimerRef.current);
    }
    hoverSuspendTimerRef.current = window.setTimeout(() => {
      hoverSuspendTimerRef.current = null;
      setHoverSuspended(false);
    }, 150);
  }, []);

  useEffect(() => {
    if (hoverDwellTimerRef.current !== null) {
      window.clearTimeout(hoverDwellTimerRef.current);
      hoverDwellTimerRef.current = null;
    }
    if (!hoveredNodeId || hoverSuspended) {
      setHoveredDwellNodeId(null);
      return;
    }
    hoverDwellTimerRef.current = window.setTimeout(() => {
      hoverDwellTimerRef.current = null;
      setHoveredDwellNodeId(hoveredNodeId);
    }, 130);
    return () => {
      if (hoverDwellTimerRef.current !== null) {
        window.clearTimeout(hoverDwellTimerRef.current);
        hoverDwellTimerRef.current = null;
      }
    };
  }, [hoveredNodeId, hoverSuspended]);

  // Spacebar tap-for-QuickLook vs hold-and-drag-for-pan
  const [spacePressed, setSpacePressed] = useState(false);
  const spaceHeldRef = useRef(false);
  const didDragDuringSpaceRef = useRef(false);

  // Local 120fps gesture states (ZERO store/IPC mutations mid-drag!)
  const [guides, setGuides] = useState<AlignmentGuides>({ vertical: null, horizontal: null });
  const [liveDrag, setLiveDrag] = useState<LiveDragState | null>(null);
  const [liveResize, setLiveResize] = useState<LiveResizeState | null>(null);
  const [liveMultiScale, setLiveMultiScale] = useState<LiveMultiScaleState | null>(null);
  const [liveRotate, setLiveRotate] = useState<LiveRotateState | null>(null);
  const [livePortConn, setLivePortConn] = useState<LivePortConnectorState | null>(null);
  const [livePan, setLivePan] = useState<LivePanState | null>(null);
  const [liveMarquee, setLiveMarquee] = useState<LiveMarqueeState | null>(null);
  const [liveStroke, setLiveStroke] = useState<InkStrokePoint[] | null>(null);
  const [liveEraser, setLiveEraser] = useState<LiveEraserState | null>(null);

  // Refs synced to latest gesture state so window listeners NEVER tear down/reattach mid-drag
  const liveDragRef = useRef<LiveDragState | null>(null);
  const liveResizeRef = useRef<LiveResizeState | null>(null);
  const liveMultiScaleRef = useRef<LiveMultiScaleState | null>(null);
  const liveRotateRef = useRef<LiveRotateState | null>(null);
  const livePortConnRef = useRef<LivePortConnectorState | null>(null);
  const livePanRef = useRef<LivePanState | null>(null);
  const liveMarqueeRef = useRef<LiveMarqueeState | null>(null);
  const liveStrokeRef = useRef<InkStrokePoint[] | null>(null);
  const liveEraserRef = useRef<LiveEraserState | null>(null);
  const lastNodeDragEndedAtRef = useRef<number>(0);

  const [contextMenu, setContextMenu] = useState<
    | {
        kind: 'node';
        nodeId: string;
        targetIds: string[];
        swatchHex?: string | null;
        x: number;
        y: number;
      }
    | { kind: 'canvas'; worldPt: BoardPoint; x: number; y: number }
    | null
  >(null);

  // Click-to-connect state (connector tool mode)
  const [pendingConnector, setPendingConnector] = useState<{
    fromNodeID: string;
    fromNormalizedPoint: BoardPoint;
  } | null>(null);
  const [connectorStyle, setConnectorStyle] = useState<ConnectorStyle>('curved');
  const [connectorDashed, setConnectorDashed] = useState(false);
  const [inkColor, setInkColor] = useState(CALM_INK_SWATCHES[0].hex);
  const [inkWidth, setInkWidth] = useState(3.5);

  // Export popover options (Moodboard v2: PNG / JPG / PDF + 1x/2x/3x + 4 backgrounds + selection-only)
  const [exportScale, setExportScale] = useState<'1' | '2' | '3'>('2');
  const [exportFormat, setExportFormat] = useState<BoardImageFormat>('png');
  const [exportBackground, setExportBackground] = useState<BoardExportBackground>('matchAppearance');
  const [exportSelectionOnly, setExportSelectionOnly] = useState(false);
  const [exportAnnotations, setExportAnnotations] = useState(true);
  const [exportPalette, setExportPalette] = useState(true);
  const [exporting, setExporting] = useState(false);

  const safeNodes = useMemo(
    () => (Array.isArray(activeBoard?.nodes) ? activeBoard.nodes : []),
    [activeBoard?.nodes],
  );
  const safeConnectors = useMemo(
    () => (Array.isArray(activeBoard?.connectors) ? activeBoard.connectors : []),
    [activeBoard?.connectors],
  );
  const safeInkStrokes = useMemo(
    () => (Array.isArray(activeBoard?.inkStrokes) ? activeBoard.inkStrokes : []),
    [activeBoard?.inkStrokes],
  );
  const safePalette = useMemo(
    () => (Array.isArray(activeBoard?.extractedPalette) ? activeBoard.extractedPalette : []),
    [activeBoard?.extractedPalette],
  );

  const assetsById = useMemo(
    () => new Map<string, AssetRecord>(libraryAssets.map((a) => [a.id, a])),
    [libraryAssets],
  );

  const isEditorial = activeBoard ? isAutoEditorialMode(activeBoard.mode) : false;
  const editorialCfg = useMemo(
    () =>
      activeBoard && isAutoEditorialMode(activeBoard.mode)
        ? activeBoard.mode.autoEditorial._0
        : { columns: 4, spacing: 16, style: 'balanced' as EditorialStyle, showPaletteStrip: true },
    [activeBoard],
  );
  const showTopPaletteStrip = isEditorial ? editorialCfg.showPaletteStrip : true;
  const editorialTopPadding = showTopPaletteStrip && safePalette.length > 0 ? 64 : 28;

  const editorialSolved = useMemo(() => {
    if (!activeBoard || !isEditorial) return null;
    return solveEditorialLayout(
      safeNodes,
      editorialCfg,
      stageSize.width,
      assetsById,
      editorialTopPadding,
    );
  }, [activeBoard, isEditorial, safeNodes, editorialCfg, stageSize.width, assetsById, editorialTopPadding]);

  const baseFrames = useMemo(() => {
    const map = new Map<string, BoardRect>();
    for (const n of safeNodes) {
      map.set(n.id, (isEditorial ? editorialSolved?.frames[n.id] : n.frame) ?? n.frame);
    }
    return map;
  }, [safeNodes, isEditorial, editorialSolved]);

  const effectiveFrame = useCallback(
    (node: BoardNode): BoardRect => {
      if (liveMultiScale && liveMultiScale.previewFrames[node.id]) {
        return liveMultiScale.previewFrames[node.id];
      }
      if (liveResize && liveResize.nodeId === node.id) {
        return liveResize.liveRect;
      }
      if (liveResize && liveResize.reflowedChildren[node.id]) {
        return liveResize.reflowedChildren[node.id];
      }
      const base = baseFrames.get(node.id) ?? node.frame;
      if (
        liveDrag &&
        liveDrag.started &&
        !liveDrag.altDuplicate &&
        liveDrag.movingIds.has(node.id) &&
        !node.isLocked
      ) {
        return {
          x: base.x + liveDrag.dx,
          y: base.y + liveDrag.dy,
          width: base.width,
          height: base.height,
        };
      }
      return base;
    },
    [baseFrames, liveDrag, liveMultiScale, liveResize],
  );

  const effectiveRotation = useCallback(
    (node: BoardNode): number => {
      if (liveRotate && liveRotate.nodeId === node.id) {
        return liveRotate.liveDegrees;
      }
      return node.rotationDegrees ?? 0;
    },
    [liveRotate],
  );

  const effectiveFramesMap = useMemo(() => {
    const map = new Map<string, BoardRect>();
    for (const n of safeNodes) {
      map.set(n.id, effectiveFrame(n));
    }
    return map;
  }, [safeNodes, effectiveFrame]);

  // Keep latest state in a ref for non-passive wheel & active drag window listeners
  const cameraRef = useRef(camera);
  cameraRef.current = camera;
  const stageSizeRef = useRef(stageSize);
  stageSizeRef.current = stageSize;
  const isEditorialRef = useRef(isEditorial);
  isEditorialRef.current = isEditorial;
  const safeNodesRef = useRef(safeNodes);
  safeNodesRef.current = safeNodes;
  const safeConnectorsRef = useRef(safeConnectors);
  safeConnectorsRef.current = safeConnectors;
  const safeInkStrokesRef = useRef(safeInkStrokes);
  safeInkStrokesRef.current = safeInkStrokes;
  const assetsByIdRef = useRef(assetsById);
  assetsByIdRef.current = assetsById;
  const effectiveFramesRef = useRef(effectiveFramesMap);
  effectiveFramesRef.current = effectiveFramesMap;
  const connectorStyleRef = useRef(connectorStyle);
  connectorStyleRef.current = connectorStyle;
  const connectorDashedRef = useRef(connectorDashed);
  connectorDashedRef.current = connectorDashed;
  const inkColorRef = useRef(inkColor);
  inkColorRef.current = inkColor;
  const inkWidthRef = useRef(inkWidth);
  inkWidthRef.current = inkWidth;

  const isAnyGestureActive = Boolean(
    liveDrag ||
      liveResize ||
      liveMultiScale ||
      liveRotate ||
      livePortConn ||
      livePan ||
      liveMarquee ||
      liveStroke ||
      liveEraser,
  );

  const isActiveCanvasManipulation = Boolean(
    liveDrag?.started ||
      liveResize ||
      liveMultiScale ||
      liveRotate ||
      livePortConn ||
      livePan ||
      liveMarquee?.started ||
      liveStroke ||
      liveEraser,
  );

  const triggerSmoothCameraUpdate = useCallback(
    (updater: (prev: CameraState) => CameraState, persist = true) => {
      const reduced = isSystemMotionReduced();
      if (!reduced) {
        setCameraAnimated(true);
        if (cameraAnimTimerRef.current !== null) {
          window.clearTimeout(cameraAnimTimerRef.current);
        }
        cameraAnimTimerRef.current = window.setTimeout(() => {
          setCameraAnimated(false);
          cameraAnimTimerRef.current = null;
        }, 240);
      }
      setCamera((prev) => {
        const next = updater(prev);
        cameraRef.current = next;
        if (persist) persistViewportQuietly(next.center, next.zoom);
        return next;
      });
    },
    [persistViewportQuietly],
  );

  // Sync camera whenever switching to a different board
  useEffect(() => {
    setTitleDraft(activeBoard?.title ?? '');
  }, [activeBoard?.id, activeBoard?.title]);

  useEffect(() => {
    if (!activeBoard) return;
    const nodes = Array.isArray(activeBoard.nodes) ? activeBoard.nodes : [];
    const initialZoom = clampMoodboardZoom(activeBoard.viewportZoom > 0 ? activeBoard.viewportZoom : 1);
    let initialCenter = activeBoard.viewportCenter ?? { x: 520, y: 340 };
    if (initialCenter.x === 0 && initialCenter.y === 0 && nodes.length > 0) {
      const minX = Math.min(...nodes.map((n) => n.frame.x));
      const maxX = Math.max(...nodes.map((n) => n.frame.x + n.frame.width));
      const minY = Math.min(...nodes.map((n) => n.frame.y));
      const maxY = Math.max(...nodes.map((n) => n.frame.y + n.frame.height));
      initialCenter = { x: (minX + maxX) * 0.5, y: Math.min((minY + maxY) * 0.5, 420) };
    }
    const next = { center: initialCenter, zoom: initialZoom };
    setCameraAnimated(false);
    setCamera(next);
    cameraRef.current = next;
    liveDragRef.current = null;
    liveResizeRef.current = null;
    liveMultiScaleRef.current = null;
    liveRotateRef.current = null;
    livePortConnRef.current = null;
    livePanRef.current = null;
    liveMarqueeRef.current = null;
    liveStrokeRef.current = null;
    liveEraserRef.current = null;
    setLiveDrag(null);
    setLiveResize(null);
    setLiveMultiScale(null);
    setLiveRotate(null);
    setLivePortConn(null);
    setLivePan(null);
    setLiveMarquee(null);
    setLiveStroke(null);
    setLiveEraser(null);
    setGuides({ vertical: null, horizontal: null });
    setContextMenu(null);
    setCropOpen(false);
    setAlignMenuOpen(false);
    setLayerMenuOpen(false);
    setZoomMenuOpen(false);
    setSelectedConnectorId(null);
    setEditingConnector(null);
    setEditingNoteId(null);
    setEditingNoteIsNew(false);
    setEditingGroupId(null);
    setPendingConnector(null);
    setTool('select');
    // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [activeBoard?.id]);

  // Reset Freeform-only tools (hand/ink/eraser) when entering Auto Editorial so cards stay interactive
  useEffect(() => {
    if (!isEditorial) return;
    setTool((prev) => (prev === 'hand' || prev === 'ink' || prev === 'eraser' ? 'select' : prev));
    setPendingConnector(null);
  }, [isEditorial]);

  // Reset transparent background when switching to JPEG (PNG & PDF both support transparent!)
  useEffect(() => {
    if (exportFormat === 'jpeg' && exportBackground === 'transparent') {
      setExportBackground('matchAppearance');
    }
  }, [exportFormat, exportBackground]);

  // Reset selection-only export when selection clears
  useEffect(() => {
    if (selectedNodeIds.length === 0 && exportSelectionOnly) {
      setExportSelectionOnly(false);
    }
  }, [selectedNodeIds.length, exportSelectionOnly]);

  const commitGroupTitleDraft = useCallback(() => {
    const pending = groupTitleDraftRef.current;
    if (!pending) return;
    groupTitleDraftRef.current = null;
    setGroupTitleDraft(null);
    const existing = safeNodesRef.current.find((n) => n.id === pending.nodeId);
    if (!existing || !('groupFrame' in existing.kind)) return;
    if (existing.kind.groupFrame.title === pending.title) return;
    mutateActiveBoard(
      (doc) => ({
        ...doc,
        nodes: doc.nodes.map((n) =>
          n.id === pending.nodeId && 'groupFrame' in n.kind
            ? { ...n, kind: { groupFrame: { ...n.kind.groupFrame, title: pending.title } } }
            : n,
        ),
      }),
      { actionName: '重命名分组', coalescingKey: `group-${pending.nodeId}` },
    );
  }, [mutateActiveBoard]);

  const commitNoteDraft = useCallback(() => {
    noteOverlayFlushRef.current?.();
  }, []);

  const commitCropDraft = useCallback(() => {
    const pending = cropDraftRef.current;
    if (!pending) return;
    cropDraftRef.current = null;
    setCropDraft(null);
    const existing = safeNodesRef.current.find((n) => n.id === pending.nodeId);
    if (!existing || !('assetRef' in existing.kind)) return;
    const cur = existing.kind.assetRef.crop ?? null;
    const nxt = pending.crop;
    const unchanged =
      cur === nxt ||
      (cur !== null &&
        nxt !== null &&
        Math.abs(cur.x - nxt.x) < 1e-4 &&
        Math.abs(cur.y - nxt.y) < 1e-4 &&
        Math.abs(cur.width - nxt.width) < 1e-4 &&
        Math.abs(cur.height - nxt.height) < 1e-4);
    if (unchanged) return;
    mutateActiveBoard(
      (doc) => ({
        ...doc,
        nodes: doc.nodes.map((n) =>
          n.id === pending.nodeId && 'assetRef' in n.kind
            ? { ...n, kind: { assetRef: { ...n.kind.assetRef, crop: nxt } } }
            : n,
        ),
      }),
      { actionName: '调整裁切' },
    );
  }, [mutateActiveBoard]);

  useEffect(() => {
    if (!editingGroupId) {
      commitGroupTitleDraft();
      return;
    }
    if (groupTitleDraftRef.current && groupTitleDraftRef.current.nodeId !== editingGroupId) {
      commitGroupTitleDraft();
    }
    const target = safeNodesRef.current.find((n) => n.id === editingGroupId);
    if (target && 'groupFrame' in target.kind) {
      const seed = { nodeId: editingGroupId, title: target.kind.groupFrame.title };
      groupTitleDraftRef.current = seed;
      setGroupTitleDraft(seed);
    }
  }, [editingGroupId, commitGroupTitleDraft]);

  const commitTitleDraft = useCallback(() => {
    const trimmed = titleDraft.trim();
    const live = useMoodboardStore.getState().activeBoard;
    if (live && live.id === activeBoard?.id && trimmed && trimmed !== live.title && titleDraft !== activeBoard.title) {
      mutateActiveBoard((doc) => ({ ...doc, title: trimmed }), {
        immediateSave: true,
        actionName: '编辑标题',
        coalescingKey: 'boardHeader',
      });
    }
  }, [titleDraft, activeBoard?.id, activeBoard?.title, mutateActiveBoard]);

  React.useLayoutEffect(
    () =>
      registerBoardDrafts(
        () => {
          commitTitleDraft();
          commitGroupTitleDraft();
          commitNoteDraft();
          commitCropDraft();
        },
        !!(groupTitleDraft || editingNoteId || cropDraft || titleDraft !== activeBoard?.title),
      ),
    [
      commitTitleDraft,
      commitGroupTitleDraft,
      commitNoteDraft,
      commitCropDraft,
      groupTitleDraft,
      editingNoteId,
      cropDraft,
      titleDraft,
      activeBoard?.title,
    ],
  );

  // Clean up timers, active gesture refs, and flush pending debounced saves on unmount
  useEffect(() => {
    return () => {
      if (cameraAnimTimerRef.current !== null) {
        window.clearTimeout(cameraAnimTimerRef.current);
      }
      if (hoverSuspendTimerRef.current !== null) {
        window.clearTimeout(hoverSuspendTimerRef.current);
      }
      if (hoverDwellTimerRef.current !== null) {
        window.clearTimeout(hoverDwellTimerRef.current);
      }
      commitGroupTitleDraft();
      commitNoteDraft();
      commitCropDraft();
      liveDragRef.current = null;
      liveResizeRef.current = null;
      liveMultiScaleRef.current = null;
      liveRotateRef.current = null;
      livePortConnRef.current = null;
      livePanRef.current = null;
      liveMarqueeRef.current = null;
      liveStrokeRef.current = null;
      liveEraserRef.current = null;
      void useMoodboardStore.getState().flushPendingSaves();
    };
  }, [commitCropDraft, commitGroupTitleDraft, commitNoteDraft]);

  // Measure canvas stage viewport via ResizeObserver
  useEffect(() => {
    const el = stageRef.current;
    if (!el) return;
    const measure = () => {
      const w = Math.floor(el.clientWidth);
      const h = Math.floor(el.clientHeight);
      if (w > 40 && h > 40) {
        setStageSize((prev) =>
          Math.abs(prev.width - w) >= 1 || Math.abs(prev.height - h) >= 1
            ? { width: w, height: h }
            : prev,
        );
      }
    };
    measure();
    if (typeof ResizeObserver === 'undefined') return;
    const obs = new ResizeObserver(measure);
    obs.observe(el);
    return () => obs.disconnect();
  }, [activeBoard?.id]);

  const clientToStage = useCallback((clientX: number, clientY: number): BoardPoint => {
    const el = stageRef.current;
    if (!el) return { x: clientX, y: clientY };
    const rect = el.getBoundingClientRect();
    return { x: clientX - rect.left, y: clientY - rect.top };
  }, []);

  const clientToWorld = useCallback(
    (clientX: number, clientY: number): BoardPoint => {
      const el = stageRef.current;
      if (!el) return { x: 0, y: 0 };
      const rect = el.getBoundingClientRect();
      if (isEditorialRef.current) {
        return {
          x: clientX - rect.left + el.scrollLeft,
          y: clientY - rect.top + el.scrollTop,
        };
      }
      return screenToWorld(
        { x: clientX - rect.left, y: clientY - rect.top },
        cameraRef.current,
        stageSizeRef.current,
      );
    },
    [],
  );

  const applyZoomAtScreenPoint = useCallback(
    (factor: number, sx: number, sy: number, animate = false) => {
      suspendHoverBriefly();
      const update = (prev: CameraState): CameraState => {
        const size = stageSizeRef.current;
        const worldBefore = screenToWorld({ x: sx, y: sy }, prev, size);
        const nextZoom = clampMoodboardZoom(prev.zoom * factor);
        const nextCam: CameraState = { center: prev.center, zoom: nextZoom };
        const worldAfter = screenToWorld({ x: sx, y: sy }, nextCam, size);
        return {
          zoom: nextZoom,
          center: {
            x: prev.center.x + (worldBefore.x - worldAfter.x),
            y: prev.center.y + (worldBefore.y - worldAfter.y),
          },
        };
      };
      if (animate) {
        triggerSmoothCameraUpdate(update, true);
      } else {
        setCameraAnimated(false);
        setCamera((prev) => {
          const next = update(prev);
          cameraRef.current = next;
          persistViewportQuietly(next.center, next.zoom);
          return next;
        });
      }
    },
    [persistViewportQuietly, suspendHoverBriefly, triggerSmoothCameraUpdate],
  );

  const fitRectToScreen = useCallback(
    (bounds: BoardRect | null) => {
      const size = stageSizeRef.current;
      if (!bounds) {
        triggerSmoothCameraUpdate(() => ({
          center: { x: size.width * 0.5, y: size.height * 0.5 },
          zoom: 1,
        }));
        return;
      }
      const w = Math.max(160, bounds.width);
      const h = Math.max(160, bounds.height);
      const fitZoom = Math.min((size.width - 120) / w, (size.height - 160) / h);
      triggerSmoothCameraUpdate(() => ({
        center: { x: bounds.x + bounds.width * 0.5, y: bounds.y + bounds.height * 0.5 },
        zoom: Math.max(0.08, Math.min(2.0, fitZoom)),
      }));
    },
    [triggerSmoothCameraUpdate],
  );

  const fitBoardToScreen = useCallback(() => {
    const doc = useMoodboardStore.getState().activeBoard;
    fitRectToScreen(doc ? contentBoundingBox(doc) : null);
  }, [fitRectToScreen]);

  const fitSelectionToScreen = useCallback(() => {
    const selected = safeNodesRef.current.filter((n) =>
      useMoodboardStore.getState().selectedNodeIds.includes(n.id),
    );
    if (selected.length === 0) {
      fitBoardToScreen();
      return;
    }
    fitRectToScreen(unionNodeBoundingBox(selected));
  }, [fitBoardToScreen, fitRectToScreen]);

  // Non-passive native wheel listener on stageRef (zoom-around-cursor + smooth pan + floating scroll yielding + momentum guard)
  useEffect(() => {
    const el = stageRef.current;
    if (!el) return;
    const isScrollableFloatingDescendant = (target: EventTarget | null): boolean => {
      let cur = target as HTMLElement | null;
      while (cur && cur !== el) {
        if (cur.dataset?.testid === 'note-edit-overlay') {
          return true;
        }
        if (cur.tagName === 'TEXTAREA') {
          if (cur.scrollHeight > cur.clientHeight + 1) return true;
        }
        if (cur.dataset?.stageFloatingUi === 'true') {
          const style = window.getComputedStyle(cur);
          if (
            (style.overflowY === 'auto' || style.overflowY === 'scroll') &&
            cur.scrollHeight > cur.clientHeight + 1
          ) {
            return true;
          }
          if (
            (style.overflowX === 'auto' || style.overflowX === 'scroll') &&
            cur.scrollWidth > cur.clientWidth + 1
          ) {
            return true;
          }
        }
        cur = cur.parentElement;
      }
      return false;
    };

    const onWheel = (e: WheelEvent) => {
      if (isEditorialRef.current) return;
      if (isScrollableFloatingDescendant(e.target)) return;
      e.preventDefault();
      const rect = el.getBoundingClientRect();
      const sx = e.clientX - rect.left;
      const sy = e.clientY - rect.top;

      if (e.ctrlKey || e.metaKey || e.altKey) {
        lastWheelZoomAtRef.current = Date.now();
        const clamped = Math.max(-120, Math.min(120, e.deltaY));
        const factor = Math.exp(-clamped * 0.0045);
        applyZoomAtScreenPoint(factor, sx, sy, false);
        return;
      }

      // Momentum guard: ignore brief residual trackpad inertia immediately after releasing Ctrl/Alt zoom
      if (Date.now() - lastWheelZoomAtRef.current < 220) {
        return;
      }

      const dx = e.shiftKey && Math.abs(e.deltaX) < 0.5 ? e.deltaY : e.deltaX;
      const dy = e.shiftKey && Math.abs(e.deltaX) < 0.5 ? 0 : e.deltaY;
      if (dx === 0 && dy === 0) return;

      suspendHoverBriefly();
      setCameraAnimated(false);
      setCamera((prev) => {
        const next: CameraState = {
          zoom: prev.zoom,
          center: {
            x: prev.center.x + dx / prev.zoom,
            y: prev.center.y + dy / prev.zoom,
          },
        };
        cameraRef.current = next;
        persistViewportQuietly(next.center, next.zoom);
        return next;
      });
    };

    el.addEventListener('wheel', onWheel, { passive: false });
    return () => el.removeEventListener('wheel', onWheel);
  }, [activeBoard?.id, applyZoomAtScreenPoint, persistViewportQuietly, suspendHoverBriefly]);

  // Selection & Transform helpers matching macOS MoodboardCanvasView
  const selectedNodeIdSet = useMemo(() => new Set(selectedNodeIds), [selectedNodeIds]);

  const groupEnclosedCounts = useMemo(() => {
    const counts = new Map<string, number>();
    const groups = safeNodes.filter((n) => 'groupFrame' in n.kind);
    if (groups.length === 0) return counts;
    for (const g of groups) counts.set(g.id, 0);
    for (const other of safeNodes) {
      if ('groupFrame' in other.kind) continue;
      for (const g of groups) {
        if (isRectInsideGroup(other.frame, g.frame, g.rotationDegrees)) {
          counts.set(g.id, (counts.get(g.id) ?? 0) + 1);
        }
      }
    }
    return counts;
  }, [safeNodes]);

  const selectedUnlockedNodes = useMemo(
    () => safeNodes.filter((n) => selectedNodeIdSet.has(n.id) && !n.isLocked),
    [safeNodes, selectedNodeIdSet],
  );

  const selectedSingleNode = useMemo<BoardNode | null>(() => {
    if (selectedNodeIds.length !== 1) return null;
    return safeNodes.find((n) => n.id === selectedNodeIds[0]) ?? null;
  }, [safeNodes, selectedNodeIds]);

  useEffect(() => {
    commitCropDraft();
    setCropOpen(false);
  }, [selectedSingleNode?.id, commitCropDraft]);

  const rotateNodes = useCallback(
    (ids: string[], delta: number) => {
      if (ids.length === 0) return;
      const idSet = new Set(ids);
      mutateActiveBoard(
        (doc) => ({
          ...doc,
          nodes: doc.nodes.map((n) =>
            idSet.has(n.id) && !n.isLocked
              ? { ...n, rotationDegrees: normalizeDegrees(n.rotationDegrees + delta) }
              : n,
          ),
        }),
        { actionName: '旋转节点' },
      );
    },
    [mutateActiveBoard],
  );

  const resetNodesRotation = useCallback(
    (ids: string[]) => {
      if (ids.length === 0) return;
      const idSet = new Set(ids);
      mutateActiveBoard(
        (doc) => ({
          ...doc,
          nodes: doc.nodes.map((n) =>
            idSet.has(n.id) && !n.isLocked ? { ...n, rotationDegrees: 0 } : n,
          ),
        }),
        { actionName: '重置角度' },
      );
    },
    [mutateActiveBoard],
  );

  const flipNodes = useCallback(
    (ids: string[], horizontal: boolean) => {
      if (ids.length === 0) return;
      const idSet = new Set(ids);
      mutateActiveBoard(
        (doc) => ({
          ...doc,
          nodes: doc.nodes.map((n) =>
            idSet.has(n.id) && !n.isLocked
              ? horizontal
                ? { ...n, flipHorizontal: !n.flipHorizontal }
                : { ...n, flipVertical: !n.flipVertical }
              : n,
          ),
        }),
        { actionName: horizontal ? '水平翻转' : '上下翻转' },
      );
    },
    [mutateActiveBoard],
  );

  const enclosedChildIdsFor = useCallback(
    (groupNode: BoardNode): string[] =>
      safeNodesRef.current
        .filter(
          (other) =>
            other.id !== groupNode.id &&
            !other.isLocked &&
            !('groupFrame' in other.kind) &&
            isRectInsideGroup(other.frame, groupNode.frame, groupNode.rotationDegrees),
        )
        .map((o) => o.id),
    [],
  );

  const reflowGroupFrameNow = useCallback(
    (groupNodeId: string) => {
      const group = safeNodesRef.current.find((n) => n.id === groupNodeId);
      if (!group) return;
      const childIds = enclosedChildIdsFor(group);
      if (childIds.length === 0) return;
      const idSet = new Set(childIds);
      const children = safeNodesRef.current.filter((n) => idSet.has(n.id));
      const reflowed = reflowNodesInsideGroupFrame(group.frame, children, assetsByIdRef.current);
      mutateActiveBoard(
        (doc) => ({
          ...doc,
          nodes: doc.nodes.map((n) => (reflowed[n.id] ? { ...n, frame: reflowed[n.id] } : n)),
        }),
        { actionName: '重排分组内容' },
      );
    },
    [enclosedChildIdsFor, mutateActiveBoard],
  );

  const getSpawnWorldCenter = useCallback((): BoardPoint => {
    if (!isEditorialRef.current) return { ...cameraRef.current.center };
    return { x: 260, y: 200 };
  }, []);

  const handleCopyNodes = useCallback(
    async (nodeIds: string[]) => {
      const doc = useMoodboardStore.getState().activeBoard;
      if (!doc || nodeIds.length === 0) return;
      const fragment = extractBoardFragment(doc, new Set(nodeIds));
      if (fragment.nodes.length === 0) return;
      const json = JSON.stringify(fragment);
      const assetIds = Array.from(
        new Set(
          fragment.nodes
            .filter((n) => 'assetRef' in n.kind)
            .map((n) => ('assetRef' in n.kind ? n.kind.assetRef.assetID : ''))
            .filter(Boolean),
        ),
      );
      setBoardFragmentClipboard(json);
      if (assetIds.length > 0) {
        setBoardClipboard(assetIds, false);
      }
      try {
        const res = await transport.writeBoardFragmentClipboard(json, assetIds);
        if (res.totalAssets > 0 && res.copiedFiles === 0) {
          pushToast({
            message: '已拷贝画布元素（原文件暂未下载）',
            tone: 'info',
            durationMs: 2600,
          });
        } else {
          pushToast({
            message: `已拷贝 ${fragment.nodes.length} 项画布元素`,
            tone: 'success',
            durationMs: 2200,
          });
        }
      } catch {
        if (assetIds.length > 0) {
          await useLibraryStore.getState().copyAssetsWithFeedback(assetIds);
        } else {
          pushToast({
            message: `已拷贝 ${fragment.nodes.length} 项画布元素`,
            tone: 'success',
            durationMs: 2200,
          });
        }
      }
    },
    [pushToast, setBoardClipboard, setBoardFragmentClipboard, transport],
  );

  const removeBoardNodesWithFeedback = useCallback(
    (nodeIds: string[], opts?: { forceLocked?: boolean }) => {
      if (nodeIds.length === 0) return;
      const removable = safeNodesRef.current
        .filter((n) => nodeIds.includes(n.id) && (opts?.forceLocked || !n.isLocked))
        .map((n) => n.id);
      if (removable.length === 0) return;
      setEditingNoteId((cur) => (cur && removable.includes(cur) ? null : cur));
      setEditingGroupId((cur) => (cur && removable.includes(cur) ? null : cur));
      removeNodes(removable, {
        assetsById: assetsByIdRef.current,
        showUndoToast: true,
        forceLocked: opts?.forceLocked,
      });
    },
    [removeNodes],
  );

  const handleCutNodes = useCallback(
    async (nodeIds: string[]) => {
      const doc = useMoodboardStore.getState().activeBoard;
      if (!doc || nodeIds.length === 0) return;
      const idSet = new Set(nodeIds);
      const fragment = extractBoardFragment(doc, idSet);
      const assetIds = Array.from(
        new Set(
          fragment.nodes
            .filter((n) => 'assetRef' in n.kind)
            .map((n) => ('assetRef' in n.kind ? n.kind.assetRef.assetID : ''))
            .filter(Boolean),
        ),
      );
      if (fragment.nodes.length > 0) {
        const json = JSON.stringify(fragment);
        setBoardFragmentClipboard(json);
        if (assetIds.length > 0) {
          setBoardClipboard(assetIds, true);
        }
        void transport.writeBoardFragmentClipboard(json, assetIds).catch(() => {});
      }
      // Include all extracted group-member nodes so cutting a group removes its unlocked members atomically
      const cutCandidateIds =
        fragment.nodes.length > 0 ? new Set(fragment.nodes.map((n) => n.id)) : idSet;
      const existingUnlockedIds = safeNodesRef.current
        .filter((n) => cutCandidateIds.has(n.id) && !n.isLocked)
        .map((n) => n.id);
      if (existingUnlockedIds.length > 0) {
        setEditingNoteId((cur) => (cur && existingUnlockedIds.includes(cur) ? null : cur));
        setEditingGroupId((cur) => (cur && existingUnlockedIds.includes(cur) ? null : cur));
        removeNodes(existingUnlockedIds, { assetsById: assetsByIdRef.current, showUndoToast: false });
        pushToast({
          message: `已剪切 ${existingUnlockedIds.length} 项画布元素，可按 Ctrl+V 粘贴`,
          tone: 'info',
          actionLabel: '撤销',
          durationMs: 4200,
          onAction: () => useMoodboardStore.getState().undo(),
        });
      }
    },
    [pushToast, removeNodes, setBoardClipboard, setBoardFragmentClipboard, transport],
  );

  const handlePasteIntoBoard = useCallback(
    async (dropPt?: BoardPoint) => {
      const origin = dropPt ?? getSpawnWorldCenter();
      const handled = await pasteMoodboardFromClipboard({
        dropPt: origin,
        assetsById: assetsByIdRef.current,
        allowEmptyToast: false,
      });
      if (handled) return;

      // Context-menu fallback for clipboard URLs when DOM `paste` event did not fire
      const text = (await navigator.clipboard?.readText?.().catch(() => ''))?.trim() ?? '';
      if (/^https?:\/\/\S+$/i.test(text)) {
        const coord = useCoordinatorStore.getState();
        const lib = useLibraryStore.getState();
        const created = await lib.ingestUrl(text, null, null, null, coord.destination, {
          silentToast: true,
        });
        if (created.length > 0) {
          created.forEach((asset, idx) => {
            addAssetNodeAt(
              asset.id,
              { x: origin.x + idx * 28, y: origin.y + idx * 24 },
              asset,
              assetsByIdRef.current,
            );
          });
          const boardTitle = useMoodboardStore.getState().activeBoard?.title || '情绪板';
          pushToast({
            message: `已粘贴链接并上板到「${boardTitle}」`,
            tone: 'success',
          });
          return;
        }
      }

      pushToast({ message: '剪贴板中没有可粘贴的情绪板元素', tone: 'info', durationMs: 2200 });
    },
    [addAssetNodeAt, getSpawnWorldCenter, pushToast],
  );

  const openBoardAsset = useCallback(
    (
      assetId: string,
      anchorRect: { left: number; top: number; width: number; height: number } | null,
    ) => {
      const asset = assetsByIdRef.current.get(assetId);
      if (!asset && useLibraryStore.getState().bootstrapped) {
        pushToast({ message: '原素材已从素材库移除，无法预览', tone: 'info', durationMs: 2400 });
        return;
      }
      if (isPlainWebBookmarkAsset(asset)) {
        const url = asset.sourceURL.trim();
        let domain = asset.sourceDomain?.trim() || '';
        if (!domain) {
          try {
            domain = new URL(url).hostname.replace(/^www\./i, '');
          } catch {
            domain = url;
          }
        }
        void transport
          .openExternalUrl(url)
          .then(() => {
            pushToast({
              message: `已在默认浏览器中打开 ${domain}`,
              tone: 'info',
              durationMs: 2200,
            });
          })
          .catch((err) => {
            pushToast({
              message: `打开网页失败：${err instanceof Error ? err.message : String(err)}`,
              tone: 'error',
            });
          });
        void transport.markAssetOpened(asset.id).catch(() => {});
        return;
      }
      (document.activeElement as HTMLElement | null)?.blur?.();
      openQuickLook(assetId, anchorRect);
    },
    [openQuickLook, pushToast, transport],
  );

  const openQuickLookForSelectedNode = useCallback((): boolean => {
    const first = safeNodesRef.current.find(
      (n) => selectedNodeIdSet.has(n.id) && 'assetRef' in n.kind,
    );
    if (!first || !('assetRef' in first.kind)) return false;
    const nodeEl = document.querySelector(
      `[data-board-node-id="${escapeCssAttrValue(first.id)}"]`,
    ) as HTMLElement | null;
    const rect = nodeEl?.getBoundingClientRect();
    openBoardAsset(
      first.kind.assetRef.assetID,
      rect ? { left: rect.left, top: rect.top, width: rect.width, height: rect.height } : null,
    );
    return true;
  }, [openBoardAsset, selectedNodeIdSet]);

  // Complete macOS Moodboard v2 keyboard shortcut parity
  useEffect(() => {
    const isOverlaySuspended = () => {
      const coord = useCoordinatorStore.getState();
      return Boolean(
        coord.quickLookAssetId ||
          coord.settingsOpen ||
          coord.jumpOpen ||
          coord.captureOpen ||
          coord.onboardingOpen ||
          coord.moodboardGeneratorOpen ||
          genOpen ||
          editingNoteId,
      );
    };

    const resetSpace = () => {
      spaceHeldRef.current = false;
      didDragDuringSpaceRef.current = false;
      setSpacePressed(false);
    };

    const onKeyDown = (e: KeyboardEvent) => {
      if (isOverlaySuspended() || Boolean(document.querySelector('[role="dialog"][aria-modal="true"]'))) {
        resetSpace();
        return;
      }
      if (e.defaultPrevented || e.isComposing || e.keyCode === 229) return;
      const target = e.target as HTMLElement | null;
      const typing =
        target?.tagName === 'INPUT' ||
        target?.tagName === 'TEXTAREA' ||
        target?.tagName === 'SELECT' ||
        target?.isContentEditable;
      if (typing) return;

      const mod = e.ctrlKey || e.metaKey;
      const lower = e.key.toLowerCase();
      const noMod = !e.ctrlKey && !e.metaKey && !e.altKey && !e.shiftKey;

      if (mod && lower === 'z' && !e.shiftKey) {
        e.preventDefault();
        undo();
        return;
      }
      if ((mod && lower === 'y') || (mod && e.shiftKey && lower === 'z')) {
        e.preventDefault();
        redo();
        return;
      }
      if (mod && e.shiftKey && lower === 'g' && !e.altKey) {
        if (selectedNodeIds.length > 0) {
          e.preventDefault();
          ungroupSelectedNodes();
        }
        return;
      }

      // Layer order shortcuts: Ctrl+]/[ (forward/backward) & Ctrl+Shift+]/[ (front/back)
      if (mod && !e.altKey && !isEditorialRef.current && selectedNodeIds.length > 0) {
        const isRightBracket = e.code === 'BracketRight' || e.key === ']' || e.key === '}';
        const isLeftBracket = e.code === 'BracketLeft' || e.key === '[' || e.key === '{';
        if (isRightBracket) {
          e.preventDefault();
          moveSelectedLayer(e.shiftKey ? 'front' : 'forward');
          return;
        }
        if (isLeftBracket) {
          e.preventDefault();
          moveSelectedLayer(e.shiftKey ? 'back' : 'backward');
          return;
        }
      }

      if (mod && !e.shiftKey && !e.altKey) {
        if (lower === 's') {
          e.preventDefault();
          commitTitleDraft();
          commitGroupTitleDraft();
          commitNoteDraft();
          commitCropDraft();
          void retrySaveNow();
          return;
        }
        if (lower === 'a') {
          e.preventDefault();
          setSelectedNodeIds(safeNodesRef.current.map((n) => n.id));
          setSelectedConnectorId(null);
          return;
        }
        if (lower === 'c') {
          if (selectedNodeIds.length > 0) {
            e.preventDefault();
            void handleCopyNodes(selectedNodeIds);
          }
          return;
        }
        if (lower === 'x') {
          if (selectedNodeIds.length > 0) {
            e.preventDefault();
            void handleCutNodes(selectedNodeIds);
          }
          return;
        }
        if (lower === 'v') {
          if (!e.repeat) {
            void startMoodboardNativePasteCheck({
              dropPt: getSpawnWorldCenter(),
              assetsById: assetsByIdRef.current,
            });
          }
          return;
        }
        if (lower === 'd') {
          if (selectedNodeIds.length > 0) {
            e.preventDefault();
            const pasted = duplicateSelectedNodes({ x: 24, y: 24 });
            if (pasted.length > 0) {
              pushToast({ message: `已创建 ${pasted.length} 项副本`, tone: 'info', durationMs: 1800 });
            }
          }
          return;
        }
        if (lower === 'g') {
          if (selectedNodeIds.length > 0) {
            e.preventDefault();
            groupSelectedNodes();
          }
          return;
        }
        if (lower === 'l') {
          if (selectedNodeIds.length > 0) {
            e.preventDefault();
            const idSet = new Set(selectedNodeIds);
            const allLocked = safeNodesRef.current
              .filter((n) => idSet.has(n.id))
              .every((n) => n.isLocked);
            mutateActiveBoard(
              (doc) => ({
                ...doc,
                nodes: doc.nodes.map((n) =>
                  idSet.has(n.id) ? { ...n, isLocked: !allLocked } : n,
                ),
              }),
              { recordUndo: true, immediateSave: true, actionName: allLocked ? '解锁节点' : '锁定节点' },
            );
          }
          return;
        }
      }

      // Shift+1: Fit All; Shift+2: Fit Selection
      if (!mod && !e.altKey && e.shiftKey && !isEditorialRef.current) {
        if (e.code === 'Digit1' || e.key === '!') {
          e.preventDefault();
          fitBoardToScreen();
          return;
        }
        if (e.code === 'Digit2' || e.key === '@') {
          e.preventDefault();
          fitSelectionToScreen();
          return;
        }
      }

      // Arrow keys: 1px / 10px (with Shift) nudge for selected unlocked nodes
      if (
        !mod &&
        !e.altKey &&
        !isEditorialRef.current &&
        selectedNodeIds.length > 0 &&
        (e.key === 'ArrowLeft' ||
          e.key === 'ArrowRight' ||
          e.key === 'ArrowUp' ||
          e.key === 'ArrowDown')
      ) {
        e.preventDefault();
        const step = e.shiftKey ? 10 : 1;
        const dx = e.key === 'ArrowLeft' ? -step : e.key === 'ArrowRight' ? step : 0;
        const dy = e.key === 'ArrowUp' ? -step : e.key === 'ArrowDown' ? step : 0;
        nudgeSelectedNodes(dx, dy);
        return;
      }

      if (e.key === 'Delete' || e.key === 'Backspace') {
        if (selectedNodeIds.length > 0 || selectedConnectorId) {
          e.preventDefault();
          if (selectedNodeIds.length > 0) {
            removeBoardNodesWithFeedback(selectedNodeIds);
          }
          if (selectedConnectorId) {
            removeConnector(selectedConnectorId);
            setSelectedConnectorId(null);
          }
        }
        return;
      }

      if (e.key === 'Enter' && noMod && selectedNodeIds.length === 1) {
        const onlyNode = safeNodesRef.current.find((n) => n.id === selectedNodeIds[0]);
        if (onlyNode && !onlyNode.isLocked && 'note' in onlyNode.kind) {
          e.preventDefault();
          setEditingGroupId(null);
          setEditingNoteIsNew(false);
          setEditingNoteId(onlyNode.id);
          return;
        }
      }

      if (e.key === 'Escape') {
        if (pendingConnector) {
          setPendingConnector(null);
          return;
        }
        if (contextMenu || editingConnector || alignMenuOpen || layerMenuOpen || zoomMenuOpen) {
          setContextMenu(null);
          setEditingConnector(null);
          setAlignMenuOpen(false);
          setLayerMenuOpen(false);
          setZoomMenuOpen(false);
          return;
        }
        if (tool !== 'select') {
          setTool('select');
          return;
        }
        setSelectedNodeIds([]);
        setSelectedConnectorId(null);
        setSwappingNodeId(null);
        return;
      }

      // Spacebar: hold + drag pans; quick tap opens Quick Look
      if (e.code === 'Space' && noMod) {
        e.preventDefault();
        if (!e.repeat && !spaceHeldRef.current) {
          spaceHeldRef.current = true;
          didDragDuringSpaceRef.current = false;
          setSpacePressed(true);
        }
        return;
      }

      // Transform shortcuts when unlocked nodes are selected
      const unlockedIds = safeNodesRef.current
        .filter((n) => selectedNodeIdSet.has(n.id) && !n.isLocked)
        .map((n) => n.id);
      if (unlockedIds.length > 0) {
        if (lower === 'r' && noMod) {
          e.preventDefault();
          rotateNodes(unlockedIds, 90);
          return;
        }
        if (lower === 'r' && e.shiftKey && !mod && !e.altKey) {
          e.preventDefault();
          rotateNodes(unlockedIds, -90);
          return;
        }
        if (lower === 'h' && e.shiftKey && !mod && !e.altKey) {
          e.preventDefault();
          flipNodes(unlockedIds, true);
          return;
        }
        if (lower === 'v' && e.shiftKey && !mod && !e.altKey) {
          e.preventDefault();
          flipNodes(unlockedIds, false);
          return;
        }
      }

      if (noMod) {
        if (lower === 'v') {
          setTool('select');
        } else if (lower === 'h') {
          if (isEditorialRef.current) {
            switchBoardMode('freeform', stageSizeRef.current.width, assetsByIdRef.current);
          }
          setTool('hand');
        } else if (lower === 'c') {
          setTool('connector');
        } else if (lower === 'p') {
          if (isEditorialRef.current) {
            switchBoardMode('freeform', stageSizeRef.current.width, assetsByIdRef.current);
          }
          setTool('ink');
        } else if (lower === 'e') {
          if (isEditorialRef.current) {
            switchBoardMode('freeform', stageSizeRef.current.width, assetsByIdRef.current);
          }
          setTool('eraser');
        }
      }
    };

    const onKeyUp = (e: KeyboardEvent) => {
      if (e.code === 'Space' && spaceHeldRef.current) {
        const shouldQuickTap = !didDragDuringSpaceRef.current;
        resetSpace();
        if (shouldQuickTap && !isOverlaySuspended()) {
          openQuickLookForSelectedNode();
        }
      }
    };

    window.addEventListener('keydown', onKeyDown);
    window.addEventListener('keyup', onKeyUp);
    window.addEventListener('blur', resetSpace);
    return () => {
      window.removeEventListener('keydown', onKeyDown);
      window.removeEventListener('keyup', onKeyUp);
      window.removeEventListener('blur', resetSpace);
    };
  }, [
    undo,
    redo,
    retrySaveNow,
    commitTitleDraft,
    commitGroupTitleDraft,
    commitNoteDraft,
    commitCropDraft,
    removeBoardNodesWithFeedback,
    removeConnector,
    selectedNodeIds,
    selectedNodeIdSet,
    selectedConnectorId,
    setSelectedConnectorId,
    pendingConnector,
    contextMenu,
    editingConnector,
    editingNoteId,
    alignMenuOpen,
    layerMenuOpen,
    zoomMenuOpen,
    tool,
    genOpen,
    getSpawnWorldCenter,
    moveSelectedLayer,
    setSelectedNodeIds,
    setSwappingNodeId,
    rotateNodes,
    flipNodes,
    switchBoardMode,
    handleCopyNodes,
    handleCutNodes,
    duplicateSelectedNodes,
    groupSelectedNodes,
    ungroupSelectedNodes,
    nudgeSelectedNodes,
    fitBoardToScreen,
    fitSelectionToScreen,
    mutateActiveBoard,
    pushToast,
    openQuickLookForSelectedNode,
  ]);

  // Reorder helper for Auto Editorial drag-to-reorder
  const reorderEditorialNode = useCallback(
    (fromId: string, toId: string) => {
      if (fromId === toId) return;
      mutateActiveBoard((doc) => {
        const sorted = [...doc.nodes].sort((a, b) => a.editorialOrder - b.editorialOrder);
        const fromIdx = sorted.findIndex((n) => n.id === fromId);
        const toIdx = sorted.findIndex((n) => n.id === toId);
        if (fromIdx < 0 || toIdx < 0) return doc;
        const [moved] = sorted.splice(fromIdx, 1);
        sorted.splice(toIdx, 0, moved);
        const orderMap = new Map(sorted.map((n, idx) => [n.id, idx]));
        return {
          ...doc,
          nodes: doc.nodes.map((n) => ({
            ...n,
            editorialOrder: orderMap.get(n.id) ?? n.editorialOrder,
          })),
        };
      });
    },
    [mutateActiveBoard],
  );

  // Register PointerDrag handlers for Candidate -> Canvas & Auto-Editorial reorder
  useEffect(() => {
    return registerPointerDragHandlers({
      onDropCandidateToCanvas: (assetId, clientX, clientY) => {
        const pt = clientToWorld(clientX, clientY);
        addAssetNodeAt(assetId, pt, assetsByIdRef.current.get(assetId) ?? null);
      },
      onReorderEditorialNode: (sourceNodeId, targetNodeId) => {
        reorderEditorialNode(sourceNodeId, targetNodeId);
      },
    });
  }, [addAssetNodeAt, clientToWorld, reorderEditorialNode]);

  // Listen for native Tauri v2 OS file drops routed onto the canvas stage
  useEffect(() => {
    const onCanvasFileDrop = (ev: Event) => {
      const detail = (
        ev as CustomEvent<{ assetIds: string[]; clientX: number; clientY: number }>
      ).detail;
      if (!detail?.assetIds?.length) return;
      const basePt = clientToWorld(detail.clientX, detail.clientY);
      detail.assetIds.forEach((assetId, idx) => {
        addAssetNodeAt(
          assetId,
          { x: basePt.x + idx * 28, y: basePt.y + idx * 24 },
          assetsByIdRef.current.get(assetId) ?? null,
        );
      });
    };
    window.addEventListener('charkle:canvas-file-drop', onCanvasFileDrop);
    return () => window.removeEventListener('charkle:canvas-file-drop', onCanvasFileDrop);
  }, [addAssetNodeAt, clientToWorld]);

  const sweepEraseAtWorldPoint = useCallback((worldPt: BoardPoint) => {
    const eraser = liveEraserRef.current;
    if (!eraser) return;
    const hitRadius = 18 / Math.max(0.05, cameraRef.current.zoom);
    let changed = false;

    for (const stroke of safeInkStrokesRef.current) {
      if (eraser.strokeIds.has(stroke.id)) continue;
      if (stroke.points.some((pt) => Math.hypot(pt.x - worldPt.x, pt.y - worldPt.y) <= hitRadius)) {
        eraser.strokeIds.add(stroke.id);
        changed = true;
      }
    }

    const frames = effectiveFramesRef.current;
    for (const conn of safeConnectorsRef.current) {
      if (eraser.connectorIds.has(conn.id)) continue;
      const fr = frames.get(conn.fromNodeID);
      const tr = frames.get(conn.toNodeID);
      if (!fr || !tr) continue;
      const geom = buildConnectorSvgPath(conn, fr, tr);
      const distMid = Math.hypot(geom.mid.x - worldPt.x, geom.mid.y - worldPt.y);
      const distStart = Math.hypot(geom.start.x - worldPt.x, geom.start.y - worldPt.y);
      const distEnd = Math.hypot(geom.end.x - worldPt.x, geom.end.y - worldPt.y);
      if (Math.min(distMid, distStart, distEnd) <= hitRadius * 1.45) {
        eraser.connectorIds.add(conn.id);
        changed = true;
      }
    }

    if (changed) {
      setLiveEraser({
        strokeIds: new Set(eraser.strokeIds),
        connectorIds: new Set(eraser.connectorIds),
      });
    }
  }, []);

  // Single unified gesture listener attached ONCE for the lifetime of an active gesture!
  // Zero store mutations during move, zero listener teardown/reattach thrash!
  useEffect(() => {
    if (!isAnyGestureActive) return;

    const handleMove = (clientX: number, clientY: number, shiftKey: boolean, altKey: boolean) => {
      // 1. Camera pan
      const pan = livePanRef.current;
      if (pan) {
        suspendHoverBriefly();
        const dx = clientX - pan.startClientX;
        const dy = clientY - pan.startClientY;
        if (pan.fromSpace && Math.hypot(dx, dy) >= 2) {
          didDragDuringSpaceRef.current = true;
        }
        const z = cameraRef.current.zoom;
        const next: CameraState = {
          zoom: z,
          center: {
            x: pan.startCenter.x - dx / z,
            y: pan.startCenter.y - dy / z,
          },
        };
        cameraRef.current = next;
        setCamera(next);
        return;
      }

      // 2. Ink Pen stroke
      const stroke = liveStrokeRef.current;
      if (stroke) {
        const pt = clientToWorld(clientX, clientY);
        const last = stroke[stroke.length - 1];
        const minDist = 2 / Math.max(0.05, cameraRef.current.zoom);
        if (!last || Math.hypot(pt.x - last.x, pt.y - last.y) >= minDist) {
          const next = [...stroke, { x: pt.x, y: pt.y, pressure: 0.6 }];
          liveStrokeRef.current = next;
          setLiveStroke(next);
        }
        return;
      }

      // 3. Eraser sweep
      if (liveEraserRef.current) {
        sweepEraseAtWorldPoint(clientToWorld(clientX, clientY));
        return;
      }

      // 4. Connector edge-port drag
      const portConn = livePortConnRef.current;
      if (portConn) {
        const cursorWorld = clientToWorld(clientX, clientY);
        const next = { ...portConn, cursorWorld };
        livePortConnRef.current = next;
        setLivePortConn(next);
        return;
      }

      // 5. Marquee rubber-band selection (groupFrame requires full enclosure; other nodes intersect)
      const mq = liveMarqueeRef.current;
      if (mq) {
        const screenPt = clientToStage(clientX, clientY);
        const dist = Math.hypot(screenPt.x - mq.startScreen.x, screenPt.y - mq.startScreen.y);
        const started = mq.started || dist >= 4;
        const next: LiveMarqueeState = { ...mq, curScreen: screenPt, started };
        liveMarqueeRef.current = next;
        setLiveMarquee(next);
        if (started) {
          const w1 = screenToWorld(mq.startScreen, cameraRef.current, stageSizeRef.current);
          const w2 = screenToWorld(screenPt, cameraRef.current, stageSizeRef.current);
          const left = Math.min(w1.x, w2.x);
          const right = Math.max(w1.x, w2.x);
          const top = Math.min(w1.y, w2.y);
          const bottom = Math.max(w1.y, w2.y);
          const hit = safeNodesRef.current
            .filter((n) => {
              const r = n.frame;
              if ('groupFrame' in n.kind) {
                return r.x >= left && r.x + r.width <= right && r.y >= top && r.y + r.height <= bottom;
              }
              return r.x < right && r.x + r.width > left && r.y < bottom && r.y + r.height > top;
            })
            .map((n) => n.id);
          setSelectedNodeIds(hit);
        }
        return;
      }

      // 6. Rotation knob drag
      const rot = liveRotateRef.current;
      if (rot) {
        const angleNow =
          (Math.atan2(clientY - rot.centerScreenY, clientX - rot.centerScreenX) * 180) / Math.PI;
        let raw = normalizeDegrees(rot.startDegrees + (angleNow - rot.dragStartAngle));
        if (shiftKey) {
          raw = normalizeDegrees(Math.round(raw / 15) * 15);
        } else {
          for (const target of [0, 90, -90, 180, -180]) {
            if (Math.abs(raw - target) <= 3) {
              raw = target === -180 ? 180 : target;
              break;
            }
          }
        }
        const next = { ...rot, liveDegrees: raw };
        liveRotateRef.current = next;
        setLiveRotate(next);
        return;
      }

      // 6b. Multi-select similarity corner scale (Alt toggles center vs original opposite corner without jumping)
      const ms = liveMultiScaleRef.current;
      if (ms) {
        const doc = useMoodboardStore.getState().activeBoard;
        if (!doc) return;
        const curWorld = clientToWorld(clientX, clientY);
        const anchor = altKey
          ? {
              x: ms.origBounds.x + ms.origBounds.width * 0.5,
              y: ms.origBounds.y + ms.origBounds.height * 0.5,
            }
          : ms.cornerAnchorWorld;
        const refStartDist = altKey ? ms.startDist * 0.5 : ms.startDist;
        const curDist = Math.hypot(curWorld.x - anchor.x, curWorld.y - anchor.y);
        const factor = Math.max(0.1, Math.min(8, curDist / Math.max(12, refStartDist)));
        const scaledDoc = scaleBoardNodes(doc, new Set(ms.nodeIds), factor, anchor);
        const origById = new Map(doc.nodes.map((n) => [n.id, n.frame]));
        const selectedSet = new Set(ms.nodeIds);
        const previewFrames: Record<string, BoardRect> = {};
        for (const n of scaledDoc.nodes) {
          const prevFrame = origById.get(n.id);
          const changed =
            !prevFrame ||
            Math.abs(n.frame.x - prevFrame.x) > 1e-4 ||
            Math.abs(n.frame.y - prevFrame.y) > 1e-4 ||
            Math.abs(n.frame.width - prevFrame.width) > 1e-4 ||
            Math.abs(n.frame.height - prevFrame.height) > 1e-4;
          if (selectedSet.has(n.id) || changed) {
            previewFrames[n.id] = n.frame;
          }
        }
        const next: LiveMultiScaleState = {
          ...ms,
          activeAnchorWorld: anchor,
          factor,
          previewFrames,
        };
        liveMultiScaleRef.current = next;
        setLiveMultiScale(next);
        return;
      }

      // 7. Resize drag (4 corners + GroupFrame left/right side edges)
      const res = liveResizeRef.current;
      if (res) {
        const z = cameraRef.current.zoom;
        const stageDX = (clientX - res.startClientX) / z;
        const stageDY = (clientY - res.startClientY) / z;
        const start = res.origRect;
        const minS = minSizeForKindKey(res.kindKey);

        let updatedRect: BoardRect;
        if (res.sideEdge !== 0) {
          const newW = Math.max(minS.width, start.width + res.sideEdge * stageDX);
          const newX = res.sideEdge < 0 ? start.x + start.width - newW : start.x;
          updatedRect = { x: newX, y: start.y, width: newW, height: start.height };
        } else {
          const cornerMeta =
            RESIZE_CORNERS.find((c) => c.id === res.corner) ?? RESIZE_CORNERS[3];
          const rad = (res.rotationDegrees * Math.PI) / 180;
          const cosR = Math.cos(rad);
          const sinR = Math.sin(rad);
          const localDX = stageDX * cosR + stageDY * sinR;
          const localDY = -stageDX * sinR + stageDY * cosR;

          const rawW = Math.max(minS.width, start.width + cornerMeta.signX * localDX);
          const rawH = Math.max(minS.height, start.height + cornerMeta.signY * localDY);

          const preserveAspect =
            res.kindKey === 'assetRef' ? !shiftKey : shiftKey;

          let newW = rawW;
          let newH = rawH;
          if (preserveAspect) {
            const aspect = start.width / Math.max(1, start.height);
            const scaleW = rawW / Math.max(1, start.width);
            const scaleH = rawH / Math.max(1, start.height);
            const chosenScale =
              Math.abs(scaleW - 1) >= Math.abs(scaleH - 1) ? scaleW : scaleH;
            newW = Math.max(minS.width, start.width * chosenScale);
            newH = Math.max(minS.height, newW / aspect);
            if (newH < minS.height) {
              newH = minS.height;
              newW = Math.max(minS.width, newH * aspect);
            }
          }

          const deltaW = newW - start.width;
          const deltaH = newH - start.height;
          const localShiftX = cornerMeta.signX * deltaW * 0.5;
          const localShiftY = cornerMeta.signY * deltaH * 0.5;
          const worldShiftX = localShiftX * cosR - localShiftY * sinR;
          const worldShiftY = localShiftX * sinR + localShiftY * cosR;
          const newCenterX = start.x + start.width * 0.5 + worldShiftX;
          const newCenterY = start.y + start.height * 0.5 + worldShiftY;
          updatedRect = {
            x: newCenterX - newW * 0.5,
            y: newCenterY - newH * 0.5,
            width: newW,
            height: newH,
          };
        }

        let reflowedChildren: Record<string, BoardRect> = {};
        if (res.kindKey === 'groupFrame' && res.enclosedChildIds.length > 0) {
          const childSet = new Set(res.enclosedChildIds);
          const children = safeNodesRef.current.filter((n) => childSet.has(n.id));
          reflowedChildren = reflowNodesInsideGroupFrame(
            updatedRect,
            children,
            assetsByIdRef.current,
          );
        }

        const next: LiveResizeState = {
          ...res,
          liveRect: updatedRect,
          reflowedChildren,
        };
        liveResizeRef.current = next;
        setLiveResize(next);
        return;
      }

      // 8. Node drag with 6px alignment snap guides (purely local state until mouseup!)
      const drag = liveDragRef.current;
      if (drag) {
        const rawDist = Math.hypot(clientX - drag.startClientX, clientY - drag.startClientY);
        if (!drag.started && rawDist < 3) return;
        const z = cameraRef.current.zoom;
        let dx = (clientX - drag.startClientX) / z;
        let dy = (clientY - drag.startClientY) / z;
        const anchorNode = safeNodesRef.current.find((n) => n.id === drag.anchorNodeId);
        let snapV: number | null = null;
        let snapH: number | null = null;

        if (anchorNode) {
          const threshold = SNAP_THRESHOLD_PX / Math.max(0.05, z);
          const orig = anchorNode.frame;
          const candMinX = orig.x + dx;
          const candMidX = orig.x + orig.width * 0.5 + dx;
          const candMaxX = orig.x + orig.width + dx;
          const candMinY = orig.y + dy;
          const candMidY = orig.y + orig.height * 0.5 + dy;
          const candMaxY = orig.y + orig.height + dy;

          for (const other of safeNodesRef.current) {
            if (drag.movingIds.has(other.id)) continue;
            const f = other.frame;
            if (snapV === null) {
              if (Math.abs(candMinX - f.x) < threshold) {
                dx = f.x - orig.x;
                snapV = f.x;
              } else if (Math.abs(candMidX - (f.x + f.width * 0.5)) < threshold) {
                dx = f.x + f.width * 0.5 - (orig.x + orig.width * 0.5);
                snapV = f.x + f.width * 0.5;
              } else if (Math.abs(candMaxX - (f.x + f.width)) < threshold) {
                dx = f.x + f.width - (orig.x + orig.width);
                snapV = f.x + f.width;
              }
            }
            if (snapH === null) {
              if (Math.abs(candMinY - f.y) < threshold) {
                dy = f.y - orig.y;
                snapH = f.y;
              } else if (Math.abs(candMidY - (f.y + f.height * 0.5)) < threshold) {
                dy = f.y + f.height * 0.5 - (orig.y + orig.height * 0.5);
                snapH = f.y + f.height * 0.5;
              } else if (Math.abs(candMaxY - (f.y + f.height)) < threshold) {
                dy = f.y + f.height - (orig.y + orig.height);
                snapH = f.y + f.height;
              }
            }
            if (snapV !== null && snapH !== null) break;
          }
        }

        const next: LiveDragState = { ...drag, started: true, dx, dy };
        liveDragRef.current = next;
        setLiveDrag(next);
        setGuides({ vertical: snapV, horizontal: snapH });
      }
    };

    const commitAndClearGesture = () => {
      const pan = livePanRef.current;
      const stroke = liveStrokeRef.current;
      const eraser = liveEraserRef.current;
      const portConn = livePortConnRef.current;
      const mq = liveMarqueeRef.current;
      const rot = liveRotateRef.current;
      const ms = liveMultiScaleRef.current;
      const res = liveResizeRef.current;
      const drag = liveDragRef.current;

      // Clear refs IMMEDIATELY so duplicate pointerup+mouseup never double-commits
      livePanRef.current = null;
      liveStrokeRef.current = null;
      liveEraserRef.current = null;
      livePortConnRef.current = null;
      liveMarqueeRef.current = null;
      liveRotateRef.current = null;
      liveMultiScaleRef.current = null;
      liveResizeRef.current = null;
      liveDragRef.current = null;

      setLivePan(null);
      setLiveStroke(null);
      setLiveEraser(null);
      setLivePortConn(null);
      setLiveMarquee(null);
      setLiveRotate(null);
      setLiveMultiScale(null);
      setLiveResize(null);
      setLiveDrag(null);
      setGuides({ vertical: null, horizontal: null });

      if (pan) {
        persistViewportQuietly(cameraRef.current.center, cameraRef.current.zoom);
      }

      if (stroke && stroke.length >= 2) {
        addInkStroke({
          points: stroke,
          colorHex: inkColorRef.current,
          lineWidth: inkWidthRef.current,
          opacity: 0.92,
          zIndex: 1000 + safeInkStrokesRef.current.length,
        });
      }

      if (eraser && (eraser.strokeIds.size > 0 || eraser.connectorIds.size > 0)) {
        eraseInkAndConnectors(
          Array.from(eraser.strokeIds),
          Array.from(eraser.connectorIds),
        );
      }

      if (portConn) {
        const dropPt = portConn.cursorWorld;
        const targetNode = safeNodesRef.current.find(
          (other) =>
            other.id !== portConn.fromNodeID &&
            dropPt.x >= other.frame.x &&
            dropPt.x <= other.frame.x + other.frame.width &&
            dropPt.y >= other.frame.y &&
            dropPt.y <= other.frame.y + other.frame.height,
        );
        if (targetNode) {
          addConnector({
            fromNodeID: portConn.fromNodeID,
            fromAnchor: portConn.fromAnchor,
            toNodeID: targetNode.id,
            toAnchor: 'auto',
            colorHex: '#5C6672',
            style: connectorStyleRef.current,
            dashed: connectorDashedRef.current,
          });
        }
      }

      if (mq && !mq.started) {
        setSelectedNodeIds([]);
        setSelectedConnectorId(null);
        setSwappingNodeId(null);
        setEditingNoteId(null);
        setEditingNoteIsNew(false);
        setEditingGroupId(null);
      }

      if (rot && Math.abs(rot.liveDegrees - rot.startDegrees) > 0.05) {
        const finalAngle = normalizeDegrees(rot.liveDegrees);
        mutateActiveBoard(
          (doc) => ({
            ...doc,
            nodes: doc.nodes.map((n) =>
              n.id === rot.nodeId
                ? { ...n, rotationDegrees: finalAngle, updatedAt: msToCocoaSeconds(Date.now()) }
                : n,
            ),
          }),
          { actionName: '旋转节点' },
        );
      }

      if (ms && Math.abs(ms.factor - 1) > 0.005) {
        mutateActiveBoard(
          (doc) => scaleBoardNodes(doc, new Set(ms.nodeIds), ms.factor, ms.activeAnchorWorld),
          { actionName: '等比缩放选区' },
        );
      }

      if (res) {
        const finalRect = res.liveRect;
        const finalChildren = res.reflowedChildren;
        mutateActiveBoard(
          (doc) => ({
            ...doc,
            nodes: doc.nodes.map((n) => {
              if (n.id === res.nodeId) {
                return { ...n, frame: finalRect, updatedAt: msToCocoaSeconds(Date.now()) };
              }
              if (finalChildren[n.id]) {
                return { ...n, frame: finalChildren[n.id], updatedAt: msToCocoaSeconds(Date.now()) };
              }
              return n;
            }),
          }),
          { actionName: '调整尺寸' },
        );
      }

      if (drag && drag.started) {
        lastNodeDragEndedAtRef.current = Date.now();
        if (Math.hypot(drag.dx, drag.dy) > 0.5) {
          if (drag.altDuplicate) {
            duplicateSelectedNodes({ x: drag.dx, y: drag.dy });
          } else {
            mutateActiveBoard(
              (doc) => ({
                ...doc,
                nodes: doc.nodes.map((n) =>
                  drag.movingIds.has(n.id) && !n.isLocked
                    ? {
                        ...n,
                        frame: { ...n.frame, x: n.frame.x + drag.dx, y: n.frame.y + drag.dy },
                        updatedAt: msToCocoaSeconds(Date.now()),
                      }
                    : n,
                ),
              }),
              { actionName: '移动节点' },
            );
          }
        }
      }
    };

    let sawPointerMove = false;
    let gestureCommitted = false;
    const onPointerMove = (e: PointerEvent) => {
      sawPointerMove = true;
      handleMove(e.clientX, e.clientY, e.shiftKey, e.altKey);
    };
    const onMouseMove = (e: MouseEvent) => {
      if (sawPointerMove) return;
      handleMove(e.clientX, e.clientY, e.shiftKey, e.altKey);
    };
    const onUp = () => {
      if (gestureCommitted) return;
      gestureCommitted = true;
      commitAndClearGesture();
    };

    window.addEventListener('pointermove', onPointerMove);
    window.addEventListener('pointerup', onUp);
    window.addEventListener('pointercancel', onUp);
    window.addEventListener('mousemove', onMouseMove);
    window.addEventListener('mouseup', onUp);
    window.addEventListener('blur', onUp);
    return () => {
      window.removeEventListener('pointermove', onPointerMove);
      window.removeEventListener('pointerup', onUp);
      window.removeEventListener('pointercancel', onUp);
      window.removeEventListener('mousemove', onMouseMove);
      window.removeEventListener('mouseup', onUp);
      window.removeEventListener('blur', onUp);
    };
  }, [
    isAnyGestureActive,
    clientToWorld,
    clientToStage,
    sweepEraseAtWorldPoint,
    suspendHoverBriefly,
    persistViewportQuietly,
    addInkStroke,
    eraseInkAndConnectors,
    addConnector,
    mutateActiveBoard,
    duplicateSelectedNodes,
    setSelectedNodeIds,
    setSelectedConnectorId,
    setSwappingNodeId,
  ]);

  const orderedRenderNodes = useMemo(
    () =>
      [...safeNodes].sort((a, b) => {
        const ag = 'groupFrame' in a.kind ? 0 : 1;
        const bg = 'groupFrame' in b.kind ? 0 : 1;
        if (ag !== bg) return ag - bg;
        if (a.zIndex !== b.zIndex) return a.zIndex - b.zIndex;
        return a.editorialOrder - b.editorialOrder;
      }),
    [safeNodes],
  );

  const editorialOrderIndexMap = useMemo(
    () => new Map<string, number>((editorialSolved?.orderedNodeIds ?? []).map((id, idx) => [id, idx])),
    [editorialSolved],
  );

  // Freeform world camera CSS transform & smooth-fade architectural dot grid math
  const worldTx = stageSize.width * 0.5 - camera.center.x * camera.zoom;
  const worldTy = stageSize.height * 0.5 - camera.center.y * camera.zoom;

  const dotGridStyle = useMemo<React.CSSProperties>(() => {
    if (!showDotGrid) return { opacity: 0 };
    const metrics = computeDotGridMetrics(camera.zoom, isDark);
    if (!metrics.visible) return { opacity: 0 };
    const step = metrics.screenStep;
    const dotRadius = metrics.dotRadius;
    const dotColor = isDark
      ? `rgba(255,255,255,${metrics.alpha})`
      : `rgba(0,0,0,${metrics.alpha})`;
    const phaseX = positiveMod(worldTx, step);
    const phaseY = positiveMod(worldTy, step);
    return {
      backgroundImage: `radial-gradient(circle, ${dotColor} ${dotRadius}px, transparent ${dotRadius + 0.35}px)`,
      backgroundSize: `${step}px ${step}px`,
      backgroundPosition: `${phaseX - step * 0.5}px ${phaseY - step * 0.5}px`,
    };
  }, [camera.zoom, isDark, showDotGrid, worldTx, worldTy]);

  const visibleConnectors = useMemo(
    () =>
      safeConnectors.filter((c) => !liveEraser || !liveEraser.connectorIds.has(c.id)),
    [safeConnectors, liveEraser],
  );

  const visibleInkStrokes = useMemo(
    () =>
      safeInkStrokes.filter((s) => !liveEraser || !liveEraser.strokeIds.has(s.id)),
    [safeInkStrokes, liveEraser],
  );

  const screenHandleNodes = useMemo(() => {
    if (
      isEditorial ||
      tool === 'ink' ||
      tool === 'eraser' ||
      tool === 'hand' ||
      spacePressed ||
      livePan ||
      cameraAnimated
    ) {
      return [];
    }
    if (tool === 'connector') return orderedRenderNodes;
    const activeHover = zoomLod === 'far' || hoverSuspended ? null : hoveredNodeId;
    if (selectedNodeIds.length === 0 && !activeHover) return [];
    const selSet = new Set(selectedNodeIds);
    return orderedRenderNodes.filter((n) => selSet.has(n.id) || n.id === activeHover);
  }, [
    isEditorial,
    tool,
    spacePressed,
    livePan,
    cameraAnimated,
    orderedRenderNodes,
    selectedNodeIds,
    hoveredNodeId,
    hoverSuspended,
    zoomLod,
  ]);

  if (!activeBoard) return null;

  const currentExportOptions = (overrideFormat?: BoardImageFormat): MoodboardExportOptions => {
    const fmt = overrideFormat ?? exportFormat;
    const effectiveBg: BoardExportBackground =
      fmt === 'jpeg' && exportBackground === 'transparent' ? 'matchAppearance' : exportBackground;
    const resolvedDark =
      effectiveBg === 'dark' ? true : effectiveBg === 'light' ? false : isDark;
    const useSelection = exportSelectionOnly && selectedNodeIds.length > 0;
    return {
      scale: fmt === 'pdf' ? 1 : Number(exportScale),
      format: fmt,
      includeAnnotations: exportAnnotations,
      includePaletteStrip: exportPalette,
      darkAppearance: resolvedDark,
      background: effectiveBg,
      exportSelectionOnly: useSelection,
      selectedNodeIds: useSelection ? selectedNodeIds : undefined,
      containerWidth: stageSize.width,
    };
  };

  const hasExportableContent = safeNodes.length > 0 || safeInkStrokes.length > 0;

  const flushAllDraftsBeforeExport = async () => {
    commitTitleDraft();
    commitGroupTitleDraft();
    commitNoteDraft();
    commitCropDraft();
    await useMoodboardStore.getState().flushPendingSaves();
  };

  const handleExportImage = async (overrideFormat?: BoardImageFormat) => {
    if (exporting) return;
    if (!hasExportableContent) {
      pushToast({ message: '当前画布暂无可导出的素材或批注', tone: 'info', durationMs: 2400 });
      return;
    }
    const fmt = overrideFormat ?? exportFormat;
    const ext = fmt === 'png' ? 'png' : fmt === 'pdf' ? 'pdf' : 'jpg';
    const stem = sanitizeExportFileName(activeBoard.title);
    setExporting(true);
    try {
      await flushAllDraftsBeforeExport();
      const dest = await transport.saveFileDialog(`${stem}.${ext}`, [
        { name: fmt === 'pdf' ? 'PDF 矢量文档' : fmt.toUpperCase(), extensions: [ext] },
      ]);
      if (!dest) return;
      const latestBoard = useMoodboardStore.getState().activeBoard ?? activeBoard;
      const report = await transport.exportBoardFile(
        latestBoard,
        currentExportOptions(fmt),
        dest,
      );
      setExportOpen(false);
      const kb = Math.max(1, Math.round(report.byteLength / 1024));
      if (fmt === 'pdf') {
        pushToast({
          message: report.transparentBackground
            ? `已导出透明底 PDF（${kb} KB）`
            : `已导出矢量 PDF（${kb} KB）`,
          tone: 'success',
          durationMs: 3600,
        });
      } else {
        const downscaleSuffix = report.wasDownscaled
          ? `，大图已自动适配至 ${report.effectiveScale.toFixed(1)}×`
          : '';
        const bgPrefix = report.transparentBackground ? '透明底 ' : '';
        pushToast({
          message: `已导出 ${bgPrefix}${report.effectiveScale.toFixed(report.wasDownscaled ? 1 : 0)}× ${fmt.toUpperCase()}（${report.width}×${report.height}，${kb} KB${downscaleSuffix}）`,
          tone: 'success',
          durationMs: 3800,
        });
      }
    } catch (err) {
      pushToast({
        message: `导出失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setExporting(false);
    }
  };

  const handleCopyClipboard = async () => {
    if (exporting) return;
    if (!hasExportableContent) {
      pushToast({ message: '当前画布暂无可导出的素材或批注', tone: 'info', durationMs: 2400 });
      return;
    }
    setExporting(true);
    try {
      await flushAllDraftsBeforeExport();
      const latestBoard = useMoodboardStore.getState().activeBoard ?? activeBoard;
      await transport.copyBoardImageToClipboard(latestBoard, {
        ...currentExportOptions('png'),
        format: 'png',
      });
      setExportOpen(false);
      pushToast({
        message: '已复制高清情绪板到剪贴板，可直接 Ctrl+V 粘贴',
        tone: 'success',
      });
    } catch (err) {
      pushToast({
        message: `复制图片失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setExporting(false);
    }
  };

  const handleExportFigmaBridge = async () => {
    if (exporting) return;
    if (!hasExportableContent) {
      pushToast({ message: '当前画布暂无可导出的素材或批注', tone: 'info', durationMs: 2400 });
      return;
    }
    const stem = sanitizeExportFileName(activeBoard.title);
    setExporting(true);
    try {
      await flushAllDraftsBeforeExport();
      const dest = await transport.saveFileDialog(`${stem}.charkleboard`, [
        { name: 'Charkle Figma Bridge', extensions: ['charkleboard'] },
      ]);
      if (!dest) return;
      const latestBoard = useMoodboardStore.getState().activeBoard ?? activeBoard;
      const report = await transport.exportBoardFigmaBridge(
        latestBoard,
        currentExportOptions('png'),
        dest,
      );
      setExportOpen(false);
      pushToast({
        message: `已导出 .charkleboard（${report.objectCount} 对象 / ${report.imageCount} 图片 / ${report.connectorCount} 连线）`,
        tone: 'success',
        durationMs: 4800,
      });
    } catch (err) {
      pushToast({
        message: `导出 .charkleboard 失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setExporting(false);
    }
  };

  const handleExportPureRef = async () => {
    if (exporting) return;
    if (!hasExportableContent) {
      pushToast({ message: '当前画布暂无可导出的素材或便签', tone: 'info', durationMs: 2400 });
      return;
    }
    const stem = sanitizeExportFileName(activeBoard.title);
    setExporting(true);
    try {
      await flushAllDraftsBeforeExport();
      const dest = await transport.saveFileDialog(`${stem}.pur`, [
        { name: 'PureRef 场景 (.pur)', extensions: ['pur'] },
      ]);
      if (!dest) return;
      const latestBoard = useMoodboardStore.getState().activeBoard ?? activeBoard;
      const report = await transport.exportMoodboardToPureRef(
        latestBoard,
        dest,
        exportSelectionOnly && selectedNodeIds.length > 0 ? selectedNodeIds : null,
      );
      setExportOpen(false);
      pushToast({
        message: `已导出 PureRef 场景（${report.imageCount} 张图 / ${report.noteCount} 条便签）`,
        tone: 'success',
        durationMs: 4800,
      });
    } catch (err) {
      pushToast({
        message: `导出 PureRef (.pur) 失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setExporting(false);
    }
  };

  const handleCopyColorHex = (hex: string) => {
    const upper = hex.toUpperCase();
    void navigator.clipboard?.writeText(upper).catch(() => {});
    setCopiedPaletteHex(upper);
    window.setTimeout(() => {
      setCopiedPaletteHex((prev) => (prev === upper ? null : prev));
    }, 1200);
    pushToast({ message: `已复制色值 ${upper}`, tone: 'info', durationMs: 1800 });
  };

  const handleSearchColorHex = (hex: string) => {
    const upper = hex.toUpperCase();
    const boardId = activeBoard.id;
    setDestination({ type: 'allItems' });
    setVisualFilterBarOpen(true);
    void setCriteria({ selectedColorHex: upper }, { type: 'allItems' }).catch(() => {});
    pushToast({
      message: `已按色值 ${upper} 筛选素材库`,
      tone: 'info',
      actionLabel: '返回情绪板',
      durationMs: 5500,
      onAction: () => setDestination({ type: 'moodboard', id: boardId }),
    });
  };

  const handleCanvasDrop = async (e: React.DragEvent) => {
    e.preventDefault();
    try {
      const dropPt = clientToWorld(e.clientX, e.clientY);
      const candId = e.dataTransfer.getData(CANDIDATE_DRAG_MIME);
      if (candId) {
        addAssetNodeAt(candId, dropPt, assetsById.get(candId) ?? null);
        return;
      }
      const files = Array.from(e.dataTransfer.files);
      if (files.length > 0) {
        let offset = 0;
        for (const file of files) {
          const dataUrl = await new Promise<string>((resolve, reject) => {
            const reader = new FileReader();
            reader.onload = () => resolve(String(reader.result ?? ''));
            reader.onerror = () => reject(reader.error ?? new Error('读取文件失败'));
            reader.onabort = () => reject(new Error('文件读取已取消'));
            reader.readAsDataURL(file);
          });
          const base64 = dataUrl.includes(',') ? dataUrl.split(',')[1] : dataUrl;
          if (base64) {
            const created = await ingestImageBase64(base64, file.name, null, null);
            if (created[0]) {
              addAssetNodeAt(
                created[0].id,
                { x: dropPt.x + offset * 28, y: dropPt.y + offset * 24 },
                created[0],
              );
              offset += 1;
            }
          }
        }
      }
    } catch (err) {
      pushToast({
        message: `拖入素材失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    }
  };

  const revealAssetInLibrary = async (assetId: string) => {
    try {
      let asset = assetsById.get(assetId) ?? null;
      if (!asset) {
        asset = await transport.fetchAsset(assetId).catch(() => null);
      }
      if (!asset) {
        pushToast({ message: '素材库中未找到此素材', tone: 'error' });
        return;
      }

      const targetDest: SidebarDestination = asset.isTrashed
        ? { type: 'trash' }
        : asset.folderID
          ? { type: 'folder', id: asset.folderID }
          : { type: 'inbox' };

      const boardId = activeBoard.id;
      const boardTitle = activeBoard.title;
      setDestination(targetDest, { preserveSelection: true });
      await clearVisualFilters(targetDest);
      setSelection([asset.id], asset.id);
      requestGalleryReveal({
        assetId: asset.id,
        sourceBoardId: boardId,
        sourceBoardTitle: boardTitle,
      });
      pushToast({
        message: `已在素材库中定位「${asset.title}」`,
        tone: 'info',
        actionLabel: '返回情绪板',
        durationMs: 6500,
        onAction: () => {
          setDestination({ type: 'moodboard', id: boardId });
        },
      });
    } catch (err) {
      pushToast({
        message: `定位失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    }
  };

  const showCanvasDropOverlay =
    (osFileDrop.active && osFileDrop.target?.kind === 'moodboardCanvas') ||
    (pointerDrag?.kind === 'candidate' && pointerTarget?.kind === 'moodboardCanvas');

  const activeDraggingEditorialId =
    pointerDrag?.kind === 'editorialNode' ? pointerDrag.nodeId : null;
  const activeHoverEditorialIdx =
    pointerDrag?.kind === 'editorialNode' && pointerTarget?.kind === 'editorialNode'
      ? pointerTarget.orderIndex
      : null;

  const allowNodeHitTesting =
    isEditorial || (tool !== 'ink' && tool !== 'eraser' && tool !== 'hand' && !spacePressed);

  const startResizeHandle = (
    e: React.PointerEvent,
    node: BoardNode,
    corner: ResizeCorner | null,
    sideEdge: -1 | 0 | 1,
  ) => {
    if (e.button !== 0 || node.isLocked) return;
    e.preventDefault();
    e.stopPropagation();
    try {
      (e.currentTarget as HTMLElement).setPointerCapture?.(e.pointerId);
    } catch {
      // ignore synthetic events
    }
    const enclosedChildIds = 'groupFrame' in node.kind ? enclosedChildIdsFor(node) : [];
    const next: LiveResizeState = {
      nodeId: node.id,
      corner,
      sideEdge,
      startClientX: e.clientX,
      startClientY: e.clientY,
      origRect: { ...node.frame },
      liveRect: { ...node.frame },
      rotationDegrees: node.rotationDegrees ?? 0,
      kindKey: nodeKindKey(node.kind),
      enclosedChildIds,
      reflowedChildren: {},
    };
    liveResizeRef.current = next;
    setLiveResize(next);
  };

  const startRotationHandle = (
    e: React.PointerEvent,
    node: BoardNode,
    screenCenter: BoardPoint,
  ) => {
    if (e.button !== 0 || node.isLocked) return;
    e.preventDefault();
    e.stopPropagation();
    try {
      (e.currentTarget as HTMLElement).setPointerCapture?.(e.pointerId);
    } catch {
      // ignore synthetic events
    }
    const el = stageRef.current;
    const rect = el?.getBoundingClientRect();
    const centerClientX = (rect?.left ?? 0) + screenCenter.x;
    const centerClientY = (rect?.top ?? 0) + screenCenter.y;
    const dragStartAngle =
      (Math.atan2(e.clientY - centerClientY, e.clientX - centerClientX) * 180) / Math.PI;
    const startDegrees = node.rotationDegrees ?? 0;
    const next: LiveRotateState = {
      nodeId: node.id,
      centerScreenX: centerClientX,
      centerScreenY: centerClientY,
      startDegrees,
      dragStartAngle,
      liveDegrees: startDegrees,
    };
    liveRotateRef.current = next;
    setLiveRotate(next);
  };

  const startPortDrag = (
    e: React.PointerEvent,
    node: BoardNode,
    anchor: ConnectorAnchor,
    startWorld: BoardPoint,
  ) => {
    if (e.button !== 0) return;
    e.preventDefault();
    e.stopPropagation();
    try {
      (e.currentTarget as HTMLElement).setPointerCapture?.(e.pointerId);
    } catch {
      // ignore
    }
    const next: LivePortConnectorState = {
      fromNodeID: node.id,
      fromAnchor: anchor,
      startWorld,
      cursorWorld: startWorld,
    };
    livePortConnRef.current = next;
    setLivePortConn(next);
  };

  const startMultiScaleHandle = (
    e: React.PointerEvent,
    corner: ResizeCorner,
    origBounds: BoardRect,
  ) => {
    if (e.button !== 0 || selectedUnlockedNodes.length < 2) return;
    e.preventDefault();
    e.stopPropagation();
    try {
      (e.currentTarget as HTMLElement).setPointerCapture?.(e.pointerId);
    } catch {
      // ignore synthetic events
    }
    const cornerMeta = RESIZE_CORNERS.find((c) => c.id === corner) ?? RESIZE_CORNERS[3];
    const anchorWorld: BoardPoint = {
      x: cornerMeta.signX < 0 ? origBounds.x + origBounds.width : origBounds.x,
      y: cornerMeta.signY < 0 ? origBounds.y + origBounds.height : origBounds.y,
    };
    const handleWorld: BoardPoint = {
      x: cornerMeta.signX < 0 ? origBounds.x : origBounds.x + origBounds.width,
      y: cornerMeta.signY < 0 ? origBounds.y : origBounds.y + origBounds.height,
    };
    const startDist = Math.max(16, Math.hypot(handleWorld.x - anchorWorld.x, handleWorld.y - anchorWorld.y));
    const next: LiveMultiScaleState = {
      nodeIds: selectedUnlockedNodes.map((n) => n.id),
      corner,
      origBounds,
      cornerAnchorWorld: anchorWorld,
      activeAnchorWorld: anchorWorld,
      startDist,
      factor: 1,
      previewFrames: {},
    };
    liveMultiScaleRef.current = next;
    setLiveMultiScale(next);
  };

  const showTransformPill = tool === 'select' && selectedNodeIds.length > 0;
  const hudSelectionKind =
    selectedConnectorId
      ? 'connector'
      : selectedNodeIds.length > 1
        ? 'multi'
        : selectedSingleNode
          ? 'assetRef' in selectedSingleNode.kind
            ? 'singleAsset'
            : 'note' in selectedSingleNode.kind
              ? 'singleNote'
              : 'groupFrame' in selectedSingleNode.kind
                ? 'singleGroup'
                : 'singlePalette'
          : null;
  const hudLayout = solveMoodboardHUDLayout({
    viewportWidth: stageSize.width,
    paletteCount: showTopPaletteStrip ? safePalette.length : 0,
    showsUnsavedBanner: false,
    activeTool: tool,
    selectedConnectorId,
    editingNoteId,
    selectionKind: hudSelectionKind,
    isActivelyInteracting: isActiveCanvasManipulation,
    isActivelyPanning: Boolean(livePan),
  });
  const headerCompact = hudLayout.tier >= 7 || stageSize.width < 520;
  const hudDockMode = hudLayout.stackZoomAboveDock
    ? hudLayout.dockNeedsHorizontalScroll
      ? 'stacked-scroll'
      : 'stacked'
    : hudLayout.dockCentered
      ? 'centered'
      : 'inline-flex';
  const hudDockTierLabel: MoodboardDockLayoutTier = hudLayout.stackZoomAboveDock
    ? 'compact'
    : hudLayout.dockCentered
      ? 'wide'
      : 'medium';
  const showEditorialStyleInHeader = stageSize.width + (inspectorOpen ? 300 : 0) >= 580;

  return (
    <div
      data-testid="moodboard-studio-view"
      className="flex-1 min-w-0 min-h-0 h-full flex flex-col bg-transparent overflow-hidden"
    >
      {/* Top Studio Header Bar */}
      <header className="charkle-mica-chrome shrink-0 h-[48px] px-3.5 border-b border-[var(--win-stroke-divider)] flex items-center justify-between gap-2 select-none overflow-hidden">
        <div className="flex items-center gap-1.5 min-w-0 flex-1">
          <Tooltip content="返回情绪板列表" side="bottom">
            <Button
              variant="subtle"
              size="xs"
              aria-label="返回情绪板列表"
              className="shrink-0 whitespace-nowrap"
              onClick={() => setDestination({ type: 'moodboardsHome' })}
            >
              <ArrowLeft16Regular className="w-3.5 h-3.5" />
              {!headerCompact && <span>情绪板</span>}
            </Button>
          </Tooltip>
          <input
            type="text"
            value={titleDraft}
            aria-label="情绪板标题"
            onChange={(e) => setTitleDraft(e.target.value)}
            onBlur={commitTitleDraft}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && !e.nativeEvent.isComposing) e.currentTarget.blur();
            }}
            className="h-7 px-2 rounded-[var(--win-radius-control)] bg-transparent hover:bg-[var(--win-subtle-hover)] focus:bg-[var(--bg-inspector-field)] border border-transparent focus:border-[var(--accent)] text-[14px] font-semibold text-[var(--text-primary)] outline-none min-w-[72px] flex-1 max-w-[220px] truncate"
          />

          <SegmentedControl<'autoEditorial' | 'freeform'>
            value={isEditorial ? 'autoEditorial' : 'freeform'}
            onChange={(mode) => switchBoardMode(mode, stageSize.width, assetsById)}
            ariaLabel="情绪板画布模式"
            size="xs"
            className="shrink-0"
            options={[
              { value: 'autoEditorial', label: '自动编排', icon: <Grid16Regular className="w-3.5 h-3.5" /> },
              { value: 'freeform', label: '自由画布', icon: <LayerDiagonal16Regular className="w-3.5 h-3.5" /> },
            ]}
          />

          {isEditorial && showEditorialStyleInHeader && (
            <SegmentedControl<EditorialStyle>
              value={editorialCfg.style}
              onChange={(style) =>
                switchBoardMode('autoEditorial', stageSize.width, assetsById, { style })
              }
              ariaLabel="自动编排风格"
              size="xs"
              className="shrink-0"
              options={[
                { value: 'balanced', label: '均衡' },
                { value: 'magazine', label: '杂志' },
                { value: 'compact', label: '紧凑' },
              ]}
            />
          )}
        </div>

        <div className="flex items-center gap-1 shrink-0">
          <MoodboardUnsavedIndicator />
          <Tooltip content="撤销" shortcut="Ctrl+Z" side="bottom">
            <Button
              variant="subtle"
              size="icon"
              disabled={historyPast.length === 0}
              onClick={undo}
              aria-label="撤销"
              className="shrink-0"
            >
              <ArrowUndo16Regular className="w-3.5 h-3.5" />
            </Button>
          </Tooltip>
          <Tooltip content="重做" shortcut="Ctrl+Shift+Z" side="bottom">
            <Button
              variant="subtle"
              size="icon"
              disabled={historyFuture.length === 0}
              onClick={redo}
              aria-label="重做"
              className="shrink-0"
            >
              <ArrowRedo16Regular className="w-3.5 h-3.5" />
            </Button>
          </Tooltip>

          <Tooltip content="打开 AI 情绪板策展工作台" side="bottom">
            <Button
              variant="standard"
              size="xs"
              aria-label="智能策展"
              onClick={() => setGenOpen(true)}
              className="shrink-0 whitespace-nowrap"
            >
              <Sparkle16Regular className="w-3.5 h-3.5" />
              {!headerCompact && <span>智能策展</span>}
            </Button>
          </Tooltip>

          <Tooltip content="导出情绪板" side="bottom">
            <Button
              ref={exportBtnRef}
              variant="accent"
              size="xs"
              aria-label="导出"
              data-export-icon-only={hudLayout.showsExportLabel ? 'false' : 'true'}
              onClick={() => setExportOpen((v) => !v)}
              className="shrink-0 whitespace-nowrap"
            >
              <ArrowDownload16Regular className="w-3.5 h-3.5" />
              {hudLayout.showsExportLabel && <span>导出</span>}
            </Button>
          </Tooltip>

          <Tooltip content="显示 / 隐藏右侧检查器" shortcut="Ctrl+I" side="bottom">
            <Button
              variant="subtle"
              size="icon"
              active={inspectorOpen}
              onClick={toggleInspector}
              aria-label="切换右侧检查器"
              className="shrink-0"
            >
              <PanelRight16Regular className="w-4 h-4" />
            </Button>
          </Tooltip>
        </div>
      </header>

      {/* Main Workspace: Stage + Collapsible 300px Right Rail */}
      <div className="flex-1 min-w-0 min-h-0 flex overflow-hidden relative">
        <div
          ref={stageRef}
          data-testid="moodboard-canvas-stage"
          data-board-mode={isEditorial ? 'autoEditorial' : 'freeform'}
          data-zoom-lod={zoomLod}
          style={isEditorial ? undefined : { contain: 'layout paint' }}
          onDragOver={(e) => e.preventDefault()}
          onDrop={(e) => void handleCanvasDrop(e)}
          onDoubleClick={(e) => {
            if (isEditorial || tool !== 'select') return;
            if (!e.currentTarget.contains(e.target as Node)) return;
            if ((e.target as HTMLElement).closest('[data-board-node-id]')) return;
            if ((e.target as HTMLElement).closest('[data-stage-floating-ui="true"]')) return;
            if ((e.target as HTMLElement).closest('[data-testid="note-edit-overlay"]')) return;
            const worldPt = clientToWorld(e.clientX, e.clientY);
            const newId = addNoteNode('warm', worldPt, { empty: true, actionName: '新增便签' });
            setEditingGroupId(null);
            setEditingNoteIsNew(true);
            setEditingNoteId(newId);
          }}
          onContextMenu={(e) => {
            if (!e.currentTarget.contains(e.target as Node)) return;
            if ((e.target as HTMLElement).closest('[data-board-node-id]')) return;
            e.preventDefault();
            setContextMenu({
              kind: 'canvas',
              worldPt: clientToWorld(e.clientX, e.clientY),
              x: e.clientX,
              y: e.clientY,
            });
          }}
          onMouseDown={(e) => {
            // Isolate portaled UI (<Popover> menus, modals) from bubbling into canvas stage
            if (!e.currentTarget.contains(e.target as Node)) return;
            if ((e.target as HTMLElement).closest('[data-testid="note-edit-overlay"]')) return;
            // Middle-mouse button pans from anywhere in Freeform
            if (!isEditorial && e.button === 1) {
              e.preventDefault();
              const pan: LivePanState = {
                startClientX: e.clientX,
                startClientY: e.clientY,
                startCenter: { ...cameraRef.current.center },
                fromSpace: false,
              };
              livePanRef.current = pan;
              setLivePan(pan);
              return;
            }

            const overNode = Boolean((e.target as HTMLElement).closest('[data-board-node-id]'));
            // Space+drag or Hand tool pans even over a node; Alt+drag over blank canvas pans (Alt+drag over a node duplicates)
            if (
              !isEditorial &&
              e.button === 0 &&
              (tool === 'hand' || spaceHeldRef.current || (e.altKey && !overNode))
            ) {
              e.preventDefault();
              const pan: LivePanState = {
                startClientX: e.clientX,
                startClientY: e.clientY,
                startCenter: { ...cameraRef.current.center },
                fromSpace: spaceHeldRef.current,
              };
              livePanRef.current = pan;
              setLivePan(pan);
              return;
            }

            if (!isEditorial && tool === 'ink' && e.button === 0) {
              const pt = clientToWorld(e.clientX, e.clientY);
              const init: InkStrokePoint[] = [{ x: pt.x, y: pt.y, pressure: 0.6 }];
              liveStrokeRef.current = init;
              setLiveStroke(init);
              return;
            }

            if (!isEditorial && tool === 'eraser' && e.button === 0) {
              const init: LiveEraserState = { strokeIds: new Set(), connectorIds: new Set() };
              liveEraserRef.current = init;
              setLiveEraser(init);
              sweepEraseAtWorldPoint(clientToWorld(e.clientX, e.clientY));
              return;
            }

            if ((e.target as HTMLElement).closest('[data-stage-floating-ui="true"]')) return;

            // Allow hollow groupFrame interior clicks (handled by bubble-through) to start marquee
            const nodeEl = (e.target as HTMLElement).closest<HTMLElement>('[data-board-node-id]');
            if (nodeEl) {
              const hitId = nodeEl.dataset.boardNodeId;
              const hitNode = safeNodesRef.current.find((n) => n.id === hitId);
              if (!hitNode || !('groupFrame' in hitNode.kind)) {
                return;
              }
              const worldPt = clientToWorld(e.clientX, e.clientY);
              const r = effectiveFramesRef.current.get(hitNode.id) ?? hitNode.frame;
              const isInsideHollowInterior =
                !selectedNodeIdSet.has(hitNode.id) &&
                isPointInsideHollowGroupInterior(worldPt, r, effectiveRotation(hitNode));
              if (!isInsideHollowInterior) {
                return;
              }
            }

            if (e.button === 0) {
              setContextMenu(null);
              setEditingConnector(null);
              setEditingNoteId(null);
              setEditingNoteIsNew(false);
              setEditingGroupId(null);
              setPendingConnector(null);
              setSelectedConnectorId(null);
              if (!isEditorial) {
                const startScreen = clientToStage(e.clientX, e.clientY);
                const mq: LiveMarqueeState = {
                  startScreen,
                  curScreen: startScreen,
                  started: false,
                };
                liveMarqueeRef.current = mq;
                setLiveMarquee(mq);
              } else {
                setSelectedNodeIds([]);
                setSwappingNodeId(null);
              }
            }
          }}
          className={[
            'charkle-canvas-surface relative flex-1 min-w-0 min-h-0 select-none',
            isEditorial ? 'overflow-y-auto charkle-scroll' : 'overflow-hidden',
            !isEditorial && (tool === 'hand' || spacePressed || livePan)
              ? livePan
                ? 'cursor-grabbing'
                : 'cursor-grab'
              : !isEditorial && (tool === 'ink' || tool === 'eraser')
                ? 'cursor-crosshair'
                : 'cursor-default',
          ].join(' ')}
        >
          {/* 1. Architectural Dot Grid Layer (Freeform only) */}
          {!isEditorial && (
            <div
              data-testid="freeform-dot-grid"
              aria-hidden="true"
              style={dotGridStyle}
              className="pointer-events-none absolute inset-0 z-0"
            />
          )}

          {/* 2. Empty Board Placeholder */}
          {safeNodes.length === 0 && visibleInkStrokes.length === 0 && (
            <div className="pointer-events-none absolute inset-0 z-10 flex flex-col items-center justify-center gap-2.5 text-center px-8">
              <LayerDiagonal16Regular className="w-8 h-8 text-[var(--text-tertiary)]/70" />
              <div className="text-[14px] font-medium text-[var(--text-secondary)]">
                把素材拖进来，或从右侧候选池点击加入
              </div>
              <p className="text-[12px] text-[var(--text-tertiary)] max-w-[400px]">
                支持直接从资源管理器拖入图片文件，双击空白画布可快速新建便签
              </p>
            </div>
          )}

          {/* 3. World Container (Single GPU-composited translate3d + scale layer) */}
          <div
            style={
              isEditorial
                ? {
                    position: 'relative',
                    width: '100%',
                    height: Math.max((editorialSolved?.contentSize.height ?? 560) + 104, 560),
                  }
                : {
                    position: 'absolute',
                    inset: 0,
                    transformOrigin: '0 0',
                    transform: `translate3d(${worldTx}px, ${worldTy}px, 0) scale(${camera.zoom})`,
                    transition: cameraAnimated
                      ? 'transform 220ms var(--ease-out-strong)'
                      : 'none',
                  }
            }
          >
            {/* Smart 6px Alignment Guides */}
            {!isEditorial && guides.vertical !== null && (
              <div
                aria-hidden="true"
                className="pointer-events-none absolute top-[-4000px] bottom-[-4000px] w-px border-l border-dashed border-[var(--accent)]/75 z-[900]"
                style={{ left: guides.vertical }}
              />
            )}
            {!isEditorial && guides.horizontal !== null && (
              <div
                aria-hidden="true"
                className="pointer-events-none absolute left-[-4000px] right-[-4000px] h-px border-t border-dashed border-[var(--accent)]/75 z-[900]"
                style={{ top: guides.horizontal }}
              />
            )}

            {/* Render All 4 Node Types */}
            {orderedRenderNodes.map((node) => {
              const rect = effectiveFramesMap.get(node.id) ?? node.frame;
              const rot = effectiveRotation(node);
              const selected = selectedNodeIdSet.has(node.id);
              const isSwapTarget = swappingNodeId === node.id;
              const edIdx = editorialOrderIndexMap.get(node.id) ?? 0;

              let rippleOffsetY = 0;
              let rippleDelayMs = 0;
              if (
                isEditorial &&
                activeDraggingEditorialId &&
                activeHoverEditorialIdx !== null &&
                node.id !== activeDraggingEditorialId
              ) {
                const dist = Math.abs(edIdx - activeHoverEditorialIdx);
                if (dist > 0 && dist <= 4) {
                  rippleOffsetY = Math.round(6 * Math.pow(0.7, dist));
                  rippleDelayMs = 24 * dist;
                }
              }

              const nodeDragLabel =
                'assetRef' in node.kind
                  ? (assetsById.get(node.kind.assetRef.assetID)?.title ?? '素材')
                  : 'note' in node.kind
                    ? (node.kind.note.title || '便签')
                    : 'groupFrame' in node.kind
                      ? (node.kind.groupFrame.title || '分组')
                      : '色卡条';

              const enclosedCount =
                'groupFrame' in node.kind ? (groupEnclosedCounts.get(node.id) ?? 0) : 0;

              const handleNodeMouseDown = (e: React.MouseEvent) => {
                if (!allowNodeHitTesting && tool !== 'connector') return;
                if (e.button !== 0) return;
                if ((e.target as HTMLElement).closest('input, textarea, button')) return;

                // Hollow groupFrame hit zone: interior passes through for canvas marquee when not already selected
                if (!isEditorial && tool === 'select' && 'groupFrame' in node.kind && !selected) {
                  const worldPt = clientToWorld(e.clientX, e.clientY);
                  if (isPointInsideHollowGroupInterior(worldPt, rect, rot)) {
                    return;
                  }
                }

                e.stopPropagation();
                setContextMenu(null);
                setEditingNoteId((cur) => (cur && cur !== node.id ? null : cur));
                setEditingGroupId((cur) => (cur && cur !== node.id ? null : cur));

                // Connector tool mode (supports pinpoint normalized internal anchor callouts)
                if (tool === 'connector') {
                  const pt = clientToWorld(e.clientX, e.clientY);
                  const norm: BoardPoint = {
                    x: Math.max(0.02, Math.min(0.98, (pt.x - rect.x) / Math.max(1, rect.width))),
                    y: Math.max(0.02, Math.min(0.98, (pt.y - rect.y) / Math.max(1, rect.height))),
                  };
                  if (!pendingConnector) {
                    setPendingConnector({ fromNodeID: node.id, fromNormalizedPoint: norm });
                  } else if (pendingConnector.fromNodeID !== node.id) {
                    addConnector({
                      fromNodeID: pendingConnector.fromNodeID,
                      fromAnchor: 'auto',
                      fromNormalizedPoint: pendingConnector.fromNormalizedPoint,
                      toNodeID: node.id,
                      toAnchor: 'auto',
                      toNormalizedPoint: norm,
                      label: null,
                      colorHex: '#5C6672',
                      style: connectorStyle,
                      dashed: connectorDashed,
                    });
                    setPendingConnector(null);
                  }
                  return;
                }

                const nextSelected =
                  e.ctrlKey || e.metaKey || e.shiftKey
                    ? selected
                      ? selectedNodeIds.filter((id) => id !== node.id)
                      : [...selectedNodeIds, node.id]
                    : selected
                      ? selectedNodeIds
                      : [node.id];
                setSelectedNodeIds(nextSelected);
                setSelectedConnectorId(null);

                // Auto Editorial uses beginPointerDrag exclusively (no dual-drag collision)
                if (isEditorial || node.isLocked) return;

                const movingIds = new Set(nextSelected);
                if ('groupFrame' in node.kind) {
                  for (const cid of enclosedChildIdsFor(node)) {
                    movingIds.add(cid);
                  }
                }
                const dragState: LiveDragState = {
                  anchorNodeId: node.id,
                  movingIds,
                  startClientX: e.clientX,
                  startClientY: e.clientY,
                  dx: 0,
                  dy: 0,
                  started: false,
                  altDuplicate: Boolean(e.altKey),
                };
                liveDragRef.current = dragState;
                setLiveDrag(dragState);
              };

              const isBeingDirectlyManipulated =
                Boolean(liveDrag?.started && liveDrag.movingIds.has(node.id)) ||
                Boolean(liveResize && (liveResize.nodeId === node.id || liveResize.reflowedChildren[node.id])) ||
                Boolean(liveMultiScale && liveMultiScale.previewFrames[node.id]) ||
                Boolean(liveRotate && liveRotate.nodeId === node.id);

              const isHiddenForScreenNoteEdit = editingNoteId === node.id && 'note' in node.kind;

              return (
                <div
                  key={node.id}
                  data-board-node-id={node.id}
                  data-editorial-order-index={edIdx}
                  onMouseEnter={() => setHoveredNodeId(node.id)}
                  onMouseLeave={() =>
                    setHoveredNodeId((prev) => (prev === node.id ? null : prev))
                  }
                  onPointerDown={(e) => {
                    if (!isEditorial || node.isLocked || e.button !== 0 || tool !== 'select') {
                      return;
                    }
                    if ((e.target as HTMLElement).closest('input, textarea, button')) return;
                    beginPointerDrag(e, {
                      kind: 'editorialNode',
                      nodeId: node.id,
                      title: nodeDragLabel,
                    });
                  }}
                  onContextMenu={(e) => {
                    e.preventDefault();
                    e.stopPropagation();
                    const targetIds =
                      selected && selectedNodeIds.length > 1 ? [...selectedNodeIds] : [node.id];
                    if (!selected) setSelectedNodeIds([node.id]);
                    const swatchHex =
                      (e.target as HTMLElement).closest<HTMLElement>('[data-swatch-hex]')?.dataset
                        .swatchHex ?? null;
                    setContextMenu({
                      kind: 'node',
                      nodeId: node.id,
                      targetIds,
                      swatchHex,
                      x: e.clientX,
                      y: e.clientY,
                    });
                  }}
                  onDoubleClick={(e) => {
                    if ((e.target as HTMLElement).closest('input, textarea, button')) return;
                    if ('note' in node.kind && !node.isLocked && !wasRecentPointerDrag()) {
                      e.stopPropagation();
                      setSelectedNodeIds([node.id]);
                      setEditingGroupId(null);
                      setEditingNoteIsNew(false);
                      setEditingNoteId(node.id);
                      return;
                    }
                    if ('assetRef' in node.kind && !wasRecentPointerDrag()) {
                      e.stopPropagation();
                      const box = (e.currentTarget as HTMLElement).getBoundingClientRect();
                      const lib = useLibraryStore.getState();
                      const targetId = node.kind.assetRef.assetID;
                      const found =
                        lib.allAssets.find((a) => a.id === targetId) ??
                        lib.assets.find((a) => a.id === targetId);
                      if (found) {
                        void lib.activateAssetFromDoubleClick(found, {
                          preferStackPrimary: true,
                          originRect: {
                            left: box.left,
                            top: box.top,
                            width: box.width,
                            height: box.height,
                          },
                        });
                      } else {
                        openBoardAsset(targetId, {
                          left: box.left,
                          top: box.top,
                          width: box.width,
                          height: box.height,
                        });
                      }
                    }
                  }}
                  onMouseDown={handleNodeMouseDown}
                  style={{
                    position: 'absolute',
                    left: 0,
                    top: 0,
                    width: rect.width,
                    height: rect.height,
                    zIndex: 'groupFrame' in node.kind ? 1 : 10 + Math.max(0, node.zIndex),
                    opacity: isHiddenForScreenNoteEdit
                      ? 0
                      : activeDraggingEditorialId === node.id
                        ? 0.52
                        : 1,
                    pointerEvents:
                      isHiddenForScreenNoteEdit
                        ? 'none'
                        : allowNodeHitTesting || tool === 'connector'
                          ? 'auto'
                          : 'none',
                    transform: `translate3d(${rect.x}px, ${rect.y + rippleOffsetY}px, 0) rotate(${rot}deg)`,
                    transition: isBeingDirectlyManipulated || isHiddenForScreenNoteEdit
                      ? 'none'
                      : `transform var(--duration-move) var(--ease-out-strong) ${rippleDelayMs}ms, opacity 140ms var(--ease-out)`,
                  }}
                  className={[
                    'group rounded-[var(--radius-card-outer)]',
                    isEditorial && !node.isLocked ? 'cursor-grab active:cursor-grabbing' : '',
                    pointerDrag?.kind === 'editorialNode' &&
                    pointerTarget?.kind === 'editorialNode' &&
                    pointerTarget.nodeId === node.id
                      ? 'ring-2 ring-[var(--accent)]/80'
                      : '',
                  ].join(' ')}
                >
                  {/* 1. GroupFrame (Safe palette lookup + click-to-drag title / double-click rename) */}
                  {'groupFrame' in node.kind && (() => {
                    const gData = node.kind.groupFrame;
                    const theme = getGroupTintPalette(gData.tint);
                    const isEditingGroup = editingGroupId === node.id;
                    return (
                      <div
                        style={{
                          backgroundColor: isDark ? theme.bgDark : theme.bgLight,
                          borderColor: selected ? 'var(--accent)' : theme.accent,
                          borderWidth: selected ? 1.8 : 1.15,
                        }}
                        className="w-full h-full rounded-[var(--radius-card-outer)] border border-solid flex flex-col overflow-hidden"
                      >
                        <div
                          style={{
                            backgroundColor: isDark ? theme.headerDark : theme.headerLight,
                          }}
                          className="px-3 py-2 flex items-center gap-1.5"
                        >
                          <Grid16Regular style={{ color: theme.accent }} className="w-3 h-3 shrink-0" />
                          {enclosedCount > 0 && (
                            <span
                              style={{ color: theme.accent }}
                              className="text-[11px] font-bold charkle-tabular shrink-0 select-none"
                            >
                              {enclosedCount}
                            </span>
                          )}
                          {isEditingGroup ? (
                            <input
                              type="text"
                              autoFocus
                              value={
                                groupTitleDraft?.nodeId === node.id
                                  ? groupTitleDraft.title
                                  : gData.title
                              }
                              placeholder="分组名称"
                              onMouseDown={(e) => e.stopPropagation()}
                              onBlur={() => {
                                commitGroupTitleDraft();
                                setEditingGroupId((cur) => (cur === node.id ? null : cur));
                              }}
                              onKeyDown={(e) => {
                                if ((e.key === 'Enter' && !e.nativeEvent.isComposing) || e.key === 'Escape') {
                                  e.preventDefault();
                                  e.stopPropagation();
                                  commitGroupTitleDraft();
                                  e.currentTarget.blur();
                                  setEditingGroupId(null);
                                }
                              }}
                              onChange={(e) => {
                                const next = { nodeId: node.id, title: e.target.value };
                                groupTitleDraftRef.current = next;
                                setGroupTitleDraft(next);
                              }}
                              style={{ color: theme.accent }}
                              className="bg-transparent text-[12px] font-semibold outline-none flex-1 min-w-0"
                            />
                          ) : (
                            <Tooltip content="双击重命名分组" side="top">
                              <span
                                data-testid="group-frame-title"
                                onDoubleClick={(e) => {
                                  if (node.isLocked) return;
                                  e.stopPropagation();
                                  setSelectedNodeIds([node.id]);
                                  setEditingNoteId(null);
                                  setEditingGroupId(node.id);
                                }}
                                style={{ color: theme.accent }}
                                className="text-[12px] font-semibold truncate flex-1 min-w-0 select-none"
                              >
                                {gData.title || '分组名称'}
                              </span>
                            </Tooltip>
                          )}
                          <div
                            className={[
                              'flex items-center gap-1.5 shrink-0 transition-opacity duration-150',
                              selected ? 'opacity-100' : 'opacity-0 group-hover:opacity-100',
                            ].join(' ')}
                          >
                            {enclosedCount > 0 && (
                              <Tooltip content="按当前框尺寸实时缩放并重排框内所有素材" side="top">
                                <button
                                  type="button"
                                  onMouseDown={(e) => e.stopPropagation()}
                                  onClick={(e) => {
                                    e.stopPropagation();
                                    reflowGroupFrameNow(node.id);
                                  }}
                                  style={{ color: theme.accent }}
                                  className="charkle-pressable px-1.5 py-0.5 rounded-full bg-current/12 text-[10px] font-semibold cursor-pointer"
                                >
                                  自适应排布
                                </button>
                              </Tooltip>
                            )}
                            <div className="flex items-center gap-1">
                              {(Object.keys(GROUP_TINT_PALETTE) as GroupTint[]).map((tKey) => (
                                <Tooltip key={tKey} content={GROUP_TINT_PALETTE[tKey].label} side="top">
                                  <button
                                    type="button"
                                    aria-label={GROUP_TINT_PALETTE[tKey].label}
                                    onMouseDown={(e) => e.stopPropagation()}
                                    onClick={(e) => {
                                      e.stopPropagation();
                                      mutateActiveBoard((doc) => ({
                                        ...doc,
                                        nodes: doc.nodes.map((n) =>
                                          n.id === node.id && 'groupFrame' in n.kind
                                            ? { ...n, kind: { groupFrame: { ...n.kind.groupFrame, tint: tKey } } }
                                            : n,
                                        ),
                                      }));
                                    }}
                                    style={{ backgroundColor: GROUP_TINT_PALETTE[tKey].accent }}
                                    className={[
                                      'h-2.5 w-2.5 rounded-full cursor-pointer',
                                      gData.tint === tKey ? 'ring-1 ring-white' : '',
                                    ].join(' ')}
                                  />
                                </Tooltip>
                              ))}
                            </div>
                          </div>
                        </div>
                      </div>
                    );
                  })()}

                  {/* 2. AssetRef (macOS BoardAssetNodeView parity + Zoom LOD + deleted/swatch/error resilience) */}
                  {'assetRef' in node.kind && (() => {
                    const refKind = node.kind.assetRef;
                    const asset = assetsById.get(refKind.assetID);
                    const isMissingAsset = libraryBootstrapped && !asset;
                    const crop =
                      cropDraft?.nodeId === node.id ? cropDraft.crop : refKind.crop;
                    const hasCrop = Boolean(
                      !isMissingAsset &&
                        crop &&
                        crop.width > 0.05 &&
                        crop.height > 0.05 &&
                        crop.width * crop.height < 0.99,
                    );
                    const cropStyle: React.CSSProperties =
                      hasCrop && crop
                        ? {
                            width: `${100 / crop.width}%`,
                            height: `${100 / crop.height}%`,
                            transform: `translate(-${crop.x * 100}%, -${crop.y * 100}%)`,
                            maxWidth: 'none',
                          }
                        : { width: '100%', height: '100%' };
                    const mediaFlipTransform = isMissingAsset
                      ? undefined
                      : `scaleX(${node.flipHorizontal ? -1 : 1}) scaleY(${node.flipVertical ? -1 : 1})`;
                    const showHoverControls =
                      zoomLod !== 'far' &&
                      !isActiveCanvasManipulation &&
                      (isSwapTarget || (!hoverSuspended && hoveredDwellNodeId === node.id));

                    return (
                      <div
                        style={{
                          boxShadow:
                            zoomLod === 'far' && !selected
                              ? 'none'
                              : selected
                                ? isDark
                                  ? '0 4px 18px rgba(0,0,0,0.45)'
                                  : '0 4px 16px rgba(0,0,0,0.12)'
                                : isDark
                                  ? '0 2px 8px rgba(0,0,0,0.28)'
                                  : '0 2px 8px rgba(0,0,0,0.075)',
                        }}
                        className={[
                          'w-full h-full rounded-[var(--radius-card-outer)] overflow-hidden bg-[var(--bg-subtle)] relative',
                          isSwapTarget
                            ? 'ring-2 ring-dashed ring-[var(--accent)]'
                            : selected
                              ? 'ring-2 ring-[var(--accent)]'
                              : 'ring-1 ring-[var(--border-hairline)]',
                        ].join(' ')}
                      >
                        <div className="w-full h-full overflow-hidden" style={{ transform: mediaFlipTransform }}>
                          <BoardAssetMedia
                            assetId={refKind.assetID}
                            asset={asset}
                            libraryBootstrapped={libraryBootstrapped}
                            weight={refKind.weight}
                            preferHighRes={zoomLod === 'near'}
                            autoplayLoop={refKind.autoplayLoop}
                            cropStyle={cropStyle}
                            onRemoveMissing={() =>
                              removeBoardNodesWithFeedback([node.id], { forceLocked: true })
                            }
                          />
                        </div>

                        {asset?.isTrashed && zoomLod !== 'far' && (
                          <div className="pointer-events-none absolute left-1.5 bottom-1.5 px-1.5 py-0.5 rounded-[var(--radius-card-inner)] bg-black/62 text-white text-[9.5px] font-medium">
                            已移入回收站
                          </div>
                        )}

                        {/* Restrained Hover Quick Controls (130ms dwell, suppressed in far LOD and during pan/zoom) */}
                        {zoomLod !== 'far' && (
                          <div
                            className={[
                              'absolute inset-0 pointer-events-none flex flex-col justify-between p-1.5 transition-opacity duration-150',
                              showHoverControls ? 'opacity-100' : 'opacity-0',
                            ].join(' ')}
                          >
                            <div className="flex items-center justify-between gap-1">
                              {!isMissingAsset && (refKind.weight >= 2 || isEditorial) && (
                                <Tooltip content="切换 2× 跨列主图权重" side="top">
                                  <button
                                    type="button"
                                    onMouseDown={(e) => e.stopPropagation()}
                                    onClick={(e) => {
                                      e.stopPropagation();
                                      mutateActiveBoard((doc) => ({
                                        ...doc,
                                        nodes: doc.nodes.map((n) =>
                                          n.id === node.id && 'assetRef' in n.kind
                                            ? {
                                                ...n,
                                                kind: {
                                                  assetRef: {
                                                    ...n.kind.assetRef,
                                                    weight: n.kind.assetRef.weight >= 2 ? 1 : 2,
                                                  },
                                                },
                                              }
                                            : n,
                                        ),
                                      }));
                                    }}
                                    className={[
                                      'pointer-events-auto charkle-pressable px-1.5 py-0.5 rounded-[var(--win-radius-control)] text-[10px] font-semibold inline-flex items-center gap-1 cursor-pointer',
                                      refKind.weight >= 2
                                        ? 'bg-[var(--accent)] text-[var(--accent-text)]'
                                        : 'bg-black/60 text-white',
                                    ].join(' ')}
                                  >
                                    {refKind.weight >= 2 ? (
                                      <Star16Filled className="w-2.5 h-2.5" />
                                    ) : (
                                      <Star16Regular className="w-2.5 h-2.5" />
                                    )}
                                    <span>{refKind.weight >= 2 ? '主图 2×' : '设为主图'}</span>
                                  </button>
                                </Tooltip>
                              )}
                              <span className="flex-1" />
                              <Tooltip content="打开右侧候选池原地替换这张图" side="top">
                                <button
                                  type="button"
                                  onMouseDown={(e) => e.stopPropagation()}
                                  onClick={(e) => {
                                    e.stopPropagation();
                                    const next = swappingNodeId === node.id ? null : node.id;
                                    setSwappingNodeId(next);
                                    if (next) setInspectorOpen(true);
                                  }}
                                  className={[
                                    'pointer-events-auto charkle-pressable px-1.5 py-0.5 rounded-[var(--win-radius-control)] text-[10px] font-semibold inline-flex items-center gap-1 cursor-pointer',
                                    isSwapTarget
                                      ? 'bg-[var(--accent)] text-[var(--accent-text)]'
                                      : 'bg-black/60 text-white',
                                  ].join(' ')}
                                >
                                  <ArrowSwap16Regular className="w-2.5 h-2.5" />
                                  <span>换一张</span>
                                </button>
                              </Tooltip>
                            </div>

                            <div className="flex items-center justify-between gap-1">
                              <div className="flex items-center gap-1">
                                {node.isLocked && (
                                  <span className="h-5 w-5 rounded-[var(--win-radius-control)] bg-black/55 text-white inline-flex items-center justify-center">
                                    <LockClosed16Regular className="w-2.5 h-2.5" />
                                  </span>
                                )}
                                {hasCrop && (
                                  <Tooltip content="点击还原完整画面" side="top">
                                    <button
                                      type="button"
                                      onMouseDown={(e) => e.stopPropagation()}
                                      onClick={(e) => {
                                        e.stopPropagation();
                                        mutateActiveBoard((doc) => ({
                                          ...doc,
                                          nodes: doc.nodes.map((n) =>
                                            n.id === node.id && 'assetRef' in n.kind
                                              ? { ...n, kind: { assetRef: { ...n.kind.assetRef, crop: null } } }
                                              : n,
                                          ),
                                        }));
                                      }}
                                      className="pointer-events-auto charkle-pressable px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-black/60 text-white text-[9.5px] font-semibold cursor-pointer"
                                    >
                                      局部取景，还原
                                    </button>
                                  </Tooltip>
                                )}
                                {isPlainWebBookmarkAsset(asset) && asset.sourceDomain && !hasCrop && (
                                  <span className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-black/55 text-white text-[9.5px] font-medium truncate max-w-[140px]">
                                    {asset.sourceDomain}
                                  </span>
                                )}
                              </div>

                              {!isMissingAsset && (
                                <Tooltip
                                  content={isPlainWebBookmarkAsset(asset) ? '在默认浏览器中打开' : '快速预览'}
                                  shortcut="Space"
                                  side="top"
                                >
                                  <button
                                    type="button"
                                    aria-label={isPlainWebBookmarkAsset(asset) ? '在默认浏览器中打开' : '快速预览'}
                                    onMouseDown={(e) => e.stopPropagation()}
                                    onClick={(e) => {
                                      e.stopPropagation();
                                      openBoardAsset(refKind.assetID, null);
                                    }}
                                    className="pointer-events-auto charkle-pressable h-5.5 w-5.5 rounded-[var(--win-radius-control)] bg-black/55 text-white inline-flex items-center justify-center cursor-pointer"
                                  >
                                    {isPlainWebBookmarkAsset(asset) ? (
                                      <Open16Regular className="w-3 h-3" />
                                    ) : (
                                      <Eye16Regular className="w-3 h-3" />
                                    )}
                                  </button>
                                </Tooltip>
                              )}
                            </div>
                          </div>
                        )}
                      </div>
                    );
                  })()}

                  {/* 3. Note (Read-only world-space card; double-click / Enter lifts into screen-space NoteEditOverlay) */}
                  {'note' in node.kind && (() => {
                    const noteData = node.kind.note;
                    const st = getNoteStylePalette(noteData.style);
                    return (
                      <div
                        style={{
                          backgroundColor: st.bg,
                          color: st.fg,
                          borderColor: selected ? 'var(--accent)' : st.border,
                          borderWidth: selected ? 2 : 1,
                          boxShadow:
                            zoomLod === 'far' && !selected
                              ? 'none'
                              : '0 3px 12px rgba(0,0,0,0.08)',
                        }}
                        className="w-full h-full rounded-[var(--radius-card-outer)] border p-3 flex flex-col gap-1.5"
                      >
                        <div className="flex items-center gap-1.5">
                          <div
                            style={{ fontSize: Math.max(13, noteData.fontSize) }}
                            className="font-semibold flex-1 min-w-0 truncate select-none"
                          >
                            {noteData.title ? (
                              noteData.title
                            ) : (
                              <span className="opacity-45">标题 / 氛围词</span>
                            )}
                          </div>
                          {zoomLod !== 'far' && (
                            <div
                              className={[
                                'flex items-center gap-1 shrink-0 transition-opacity duration-150',
                                selected ? 'opacity-100' : 'opacity-0 group-hover:opacity-100',
                              ].join(' ')}
                            >
                              {(Object.keys(NOTE_STYLE_PALETTE) as NoteStyle[]).map((sKey) => (
                                <Tooltip key={sKey} content={NOTE_STYLE_PALETTE[sKey].label} side="top">
                                  <button
                                    type="button"
                                    aria-label={NOTE_STYLE_PALETTE[sKey].label}
                                    onMouseDown={(e) => e.stopPropagation()}
                                    onClick={(e) => {
                                      e.stopPropagation();
                                      mutateActiveBoard((doc) => ({
                                        ...doc,
                                        nodes: doc.nodes.map((n) =>
                                          n.id === node.id && 'note' in n.kind
                                            ? { ...n, kind: { note: { ...n.kind.note, style: sKey } } }
                                            : n,
                                        ),
                                      }));
                                    }}
                                    style={{ backgroundColor: NOTE_STYLE_PALETTE[sKey].bg }}
                                    className={[
                                      'h-2.5 w-2.5 rounded-full border border-black/25 cursor-pointer',
                                      noteData.style === sKey ? 'ring-1.5 ring-[var(--accent)]' : '',
                                    ].join(' ')}
                                  />
                                </Tooltip>
                              ))}
                            </div>
                          )}
                        </div>
                        <div
                          className="h-px w-full opacity-10"
                          style={{ backgroundColor: st.fg }}
                        />
                        <div
                          style={{ fontSize: Math.max(11, noteData.fontSize - 1) }}
                          className="flex-1 min-h-0 overflow-hidden leading-relaxed opacity-90 whitespace-pre-wrap break-words select-none"
                        >
                          {noteData.text ? (
                            noteData.text
                          ) : (
                            <span className="opacity-45">双击编辑便签…</span>
                          )}
                        </div>
                      </div>
                    );
                  })()}

                  {/* 4. PaletteStrip (Full-bleed color bands matching macOS BoardPaletteStripNodeView + far LOD suppression) */}
                  {'paletteStrip' in node.kind && (() => {
                    const pal = node.kind.paletteStrip;
                    const palColors = Array.isArray(pal.colors) ? pal.colors : [];
                    const swatches =
                      pal.autoSyncWithBoard && safePalette.length > 0
                        ? safePalette
                        : palColors.length > 0
                          ? palColors
                          : [
                              { hex: '#8B95A1', l: 61, a: -2, b: -7, proportion: 0.34 },
                              { hex: '#C8B8A6', l: 75, a: 4, b: 12, proportion: 0.33 },
                              { hex: '#4F5D6B', l: 38, a: -3, b: -8, proportion: 0.33 },
                            ];
                    return (
                      <div
                        style={{
                          boxShadow:
                            zoomLod === 'far' && !selected
                              ? 'none'
                              : '0 3px 12px rgba(0,0,0,0.08)',
                        }}
                        className={[
                          'w-full h-full rounded-[var(--radius-card-outer)] overflow-hidden flex items-stretch',
                          selected
                            ? 'ring-2 ring-[var(--accent)]'
                            : 'ring-1 ring-[var(--border-hairline)]',
                        ].join(' ')}
                      >
                        {swatches.slice(0, 7).map((sw) => {
                          const hex = sw.hex.toUpperCase();
                          const light = isLightHex(hex);
                          return (
                            <Tooltip
                              key={hex}
                              content={`单击复制 ${hex}，拖拽可移动色卡条，右键更多操作`}
                              side="top"
                            >
                              <div
                                role="button"
                                tabIndex={-1}
                                data-swatch-hex={hex}
                                onClick={() => {
                                  if (
                                    tool !== 'select' ||
                                    Date.now() - lastNodeDragEndedAtRef.current <= 220 ||
                                    wasRecentPointerDrag()
                                  ) {
                                    return;
                                  }
                                  handleCopyColorHex(hex);
                                }}
                                style={{ backgroundColor: hex }}
                                className="flex-1 flex items-end justify-start p-2 cursor-pointer select-none"
                              >
                                {zoomLod !== 'far' && (
                                  <span
                                    style={{
                                      color: light ? 'rgba(0,0,0,0.76)' : 'rgba(255,255,255,0.88)',
                                    }}
                                    className="text-[10px] font-semibold charkle-mono select-none"
                                  >
                                    {hex}
                                  </span>
                                )}
                              </div>
                            </Tooltip>
                          );
                        })}
                      </div>
                    );
                  })()}
                </div>
              );
            })}

            {/* 5. World SVG Annotation Layer: Connectors, Pending Port Preview & Ink Strokes */}
            <svg
              aria-hidden="true"
              className="pointer-events-none absolute inset-0 overflow-visible z-[850]"
              width="1"
              height="1"
            >
              {visibleConnectors.map((conn) => {
                const fr = effectiveFramesMap.get(conn.fromNodeID);
                const tr = effectiveFramesMap.get(conn.toNodeID);
                if (!fr || !tr) return null;
                const geom = buildConnectorSvgPath(conn, fr, tr);
                const isSel = selectedConnectorId === conn.id;
                const strokeColor = isSel ? 'var(--accent)' : conn.colorHex || '#5C6672';
                return (
                  <g key={conn.id}>
                    <path
                      d={geom.path}
                      fill="none"
                      stroke={strokeColor}
                      strokeWidth={isSel ? 2.6 : 2.0}
                      strokeLinecap="round"
                      strokeLinejoin="round"
                      strokeDasharray={conn.dashed ? '7 5' : undefined}
                    />
                    <path
                      d={geom.arrowHeadPath}
                      fill="none"
                      stroke={strokeColor}
                      strokeWidth={2.0}
                      strokeLinecap="round"
                      strokeLinejoin="round"
                    />
                    {conn.toNormalizedPoint && (
                      <>
                        <circle
                          cx={geom.end.x}
                          cy={geom.end.y}
                          r={8.5}
                          fill={strokeColor}
                          fillOpacity={0.22}
                        />
                        <circle
                          cx={geom.end.x}
                          cy={geom.end.y}
                          r={3.5}
                          fill={strokeColor}
                          stroke="#ffffff"
                          strokeWidth={1.3}
                        />
                      </>
                    )}
                  </g>
                );
              })}

              {/* Pending port drag dashed Bezier preview (anchor-oriented normal) */}
              {livePortConn && (() => {
                const s = livePortConn.startWorld;
                const e = livePortConn.cursorWorld;
                const dist = Math.max(36, Math.min(180, Math.hypot(e.x - s.x, e.y - s.y) * 0.4));
                let c1x = s.x;
                let c1y = s.y;
                if (livePortConn.fromAnchor === 'top') c1y -= dist;
                else if (livePortConn.fromAnchor === 'bottom') c1y += dist;
                else if (livePortConn.fromAnchor === 'leading') c1x -= dist;
                else if (livePortConn.fromAnchor === 'trailing') c1x += dist;
                else c1x += (e.x >= s.x ? 1 : -1) * dist * 0.5;
                const c2x = e.x - (e.x - s.x) * 0.25;
                const c2y = e.y - (e.y - s.y) * 0.25;
                const d = `M ${s.x} ${s.y} C ${c1x} ${c1y}, ${c2x} ${c2y}, ${e.x} ${e.y}`;
                return (
                  <path
                    d={d}
                    fill="none"
                    stroke="var(--accent)"
                    strokeWidth={2}
                    strokeLinecap="round"
                    strokeDasharray="5 4"
                  />
                );
              })()}

              {/* Smooth Quadratic Ink Strokes */}
              {visibleInkStrokes.map((stroke) => {
                if (!Array.isArray(stroke.points) || stroke.points.length < 2) return null;
                return (
                  <path
                    key={stroke.id}
                    d={buildInkStrokeSvgPath(stroke.points)}
                    fill="none"
                    stroke={stroke.colorHex}
                    strokeWidth={stroke.lineWidth}
                    strokeOpacity={stroke.opacity}
                    strokeLinecap="round"
                    strokeLinejoin="round"
                  />
                );
              })}

              {liveStroke && liveStroke.length >= 2 && (
                <path
                  d={buildInkStrokeSvgPath(liveStroke)}
                  fill="none"
                  stroke={inkColor}
                  strokeWidth={inkWidth}
                  strokeOpacity={0.92}
                  strokeLinecap="round"
                  strokeLinejoin="round"
                />
              )}
            </svg>
          </div>

          {/* 4. Screen-Space Constant-Size Selection Handles, Side-Edge Pills, Rotation Knob & Connector Ports */}
          {!isEditorial && screenHandleNodes.length > 0 && (
            <div className="pointer-events-none absolute inset-0 z-20 overflow-hidden">
              {screenHandleNodes.map((node) => {
                const worldRect = effectiveFramesMap.get(node.id) ?? node.frame;
                const screenCenter = worldToScreen(
                  { x: worldRect.x + worldRect.width * 0.5, y: worldRect.y + worldRect.height * 0.5 },
                  camera,
                  stageSize,
                );
                const screenW = Math.max(24, worldRect.width * camera.zoom);
                const screenH = Math.max(24, worldRect.height * camera.zoom);
                const rot = effectiveRotation(node);
                const isSelected = selectedNodeIdSet.has(node.id);
                const isGroup = 'groupFrame' in node.kind;
                const isResizingThis = liveResize?.nodeId === node.id;
                const isRotatingThis = liveRotate?.nodeId === node.id;

                const ports: Array<{
                  anchor: ConnectorAnchor;
                  offsetX: number;
                  offsetY: number;
                  worldPt: BoardPoint;
                }> = [
                  {
                    anchor: 'top',
                    offsetX: 0,
                    offsetY: -screenH * 0.5,
                    worldPt: { x: worldRect.x + worldRect.width * 0.5, y: worldRect.y },
                  },
                  {
                    anchor: 'bottom',
                    offsetX: 0,
                    offsetY: screenH * 0.5,
                    worldPt: { x: worldRect.x + worldRect.width * 0.5, y: worldRect.y + worldRect.height },
                  },
                  {
                    anchor: 'leading',
                    offsetX: -screenW * 0.5,
                    offsetY: 0,
                    worldPt: { x: worldRect.x, y: worldRect.y + worldRect.height * 0.5 },
                  },
                  {
                    anchor: 'trailing',
                    offsetX: screenW * 0.5,
                    offsetY: 0,
                    worldPt: { x: worldRect.x + worldRect.width, y: worldRect.y + worldRect.height * 0.5 },
                  },
                ];

                return (
                  <div
                    key={node.id}
                    style={{
                      position: 'absolute',
                      left: screenCenter.x,
                      top: screenCenter.y,
                      width: 0,
                      height: 0,
                      transform: `rotate(${rot}deg)`,
                    }}
                  >
                    {/* Connector Edge Ports (shown on hover, selection, or connector tool) */}
                    {ports.map((port) => (
                      <Tooltip key={port.anchor} content="拖拽连线至其他卡片" side="top">
                        <div
                          role="button"
                          aria-label={`连线端口 ${port.anchor}`}
                          onPointerDown={(e) => startPortDrag(e, node, port.anchor, port.worldPt)}
                          style={{
                            position: 'absolute',
                            left: port.offsetX - 9,
                            top: port.offsetY - 9,
                            width: 18,
                            height: 18,
                          }}
                          className="pointer-events-auto flex items-center justify-center cursor-crosshair"
                        >
                          <span className="h-2.5 w-2.5 rounded-full bg-[var(--accent)] border-[1.5px] border-white shadow-xs" />
                        </div>
                      </Tooltip>
                    ))}

                    {/* 4-Corner Resize Handles + GroupFrame Side-Edge Pills + Rotation Handle */}
                    {isSelected && !node.isLocked && tool === 'select' && (
                      <>
                        {/* GroupFrame Left & Right Side Edge Resize Pills */}
                        {isGroup &&
                          ([-1, 1] as const).map((side) => {
                            const isActiveEdge = isResizingThis && liveResize?.sideEdge === side;
                            return (
                              <Tooltip
                                key={side}
                                content="左右拖拽实时缩放并自动重排框内素材"
                                side="top"
                              >
                                <div
                                  role="presentation"
                                  data-testid={`group-side-handle-${side < 0 ? 'left' : 'right'}`}
                                  onPointerDown={(e) => startResizeHandle(e, node, null, side)}
                                  style={{
                                    position: 'absolute',
                                    left: side * screenW * 0.5 - 12,
                                    top: -26,
                                    width: 24,
                                    height: 52,
                                  }}
                                  className="pointer-events-auto flex items-center justify-center cursor-ew-resize"
                                >
                                  <span
                                    className={[
                                      'w-[5px] h-[34px] rounded-full border-[1.5px] border-[var(--accent)] shadow-sm',
                                      isActiveEdge ? 'bg-[var(--accent)]' : 'bg-white',
                                    ].join(' ')}
                                  />
                                </div>
                              </Tooltip>
                            );
                          })}

                        {/* 4 Corner Resize Handles */}
                        {RESIZE_CORNERS.map((corner) => {
                          const isActiveCorner =
                            isResizingThis &&
                            liveResize?.sideEdge === 0 &&
                            liveResize?.corner === corner.id;
                          return (
                            <Tooltip
                              key={corner.id}
                              content={
                                'assetRef' in node.kind
                                  ? '拖拽调整尺寸（按住 Shift 自由拉伸）'
                                  : '拖拽自由调整尺寸（按住 Shift 锁定比例）'
                              }
                              side="top"
                            >
                              <div
                                role="presentation"
                                data-testid={`resize-handle-${corner.id}`}
                                onPointerDown={(e) => startResizeHandle(e, node, corner.id, 0)}
                                style={{
                                  position: 'absolute',
                                  left: corner.signX * screenW * 0.5 - 12,
                                  top: corner.signY * screenH * 0.5 - 12,
                                  width: 24,
                                  height: 24,
                                  cursor: corner.cursor,
                                }}
                                className="pointer-events-auto flex items-center justify-center"
                              >
                                <span
                                  className={[
                                    'rounded-full border-2 border-[var(--accent)] shadow-xs',
                                    isActiveCorner
                                      ? 'h-3 w-3 bg-[var(--accent)]'
                                      : 'h-2.5 w-2.5 bg-white',
                                  ].join(' ')}
                                />
                                {isActiveCorner && liveResize && (
                                  <span
                                    style={{ transform: `rotate(${-rot}deg)` }}
                                    className="pointer-events-none absolute top-6 whitespace-nowrap px-1.5 py-0.5 rounded-full bg-black/78 text-white text-[10px] font-semibold charkle-mono charkle-tabular"
                                  >
                                    {Math.round(liveResize.liveRect.width)} ×{' '}
                                    {Math.round(liveResize.liveRect.height)}
                                  </span>
                                )}
                              </div>
                            </Tooltip>
                          );
                        })}

                        {/* Top-Center Interactive Rotation Handle */}
                        <div
                          style={{
                            position: 'absolute',
                            left: -12,
                            top: -(screenH * 0.5 + 36),
                            width: 24,
                            height: 36,
                          }}
                          className="flex flex-col items-center"
                        >
                          <Tooltip
                            content="拖拽自由旋转（按住 Shift 以 15° 吸附，双击归零）"
                            side="top"
                          >
                            <div
                              role="button"
                              data-testid="rotation-handle"
                              aria-label="自由旋转节点"
                              onPointerDown={(e) => startRotationHandle(e, node, screenCenter)}
                              onDoubleClick={(e) => {
                                e.stopPropagation();
                                resetNodesRotation([node.id]);
                              }}
                              className={[
                                'pointer-events-auto charkle-pressable relative h-[22px] w-[22px] rounded-full border-[1.5px] border-[var(--accent)] shadow-sm flex items-center justify-center cursor-grab active:cursor-grabbing',
                                isRotatingThis
                                  ? 'bg-[var(--accent)] text-[var(--accent-text)]'
                                  : 'bg-[var(--bg-elevated)] text-[var(--accent)]',
                              ].join(' ')}
                            >
                              <ArrowRotateClockwise16Regular className="w-3 h-3" />
                              {isRotatingThis && (
                                <span
                                  style={{ transform: `rotate(${-rot}deg)` }}
                                  className="pointer-events-none absolute -top-7 whitespace-nowrap px-2 py-0.5 rounded-full bg-black/78 text-white text-[10.5px] font-semibold charkle-mono charkle-tabular"
                                >
                                  {Math.round(rot)}°
                                </span>
                              )}
                            </div>
                          </Tooltip>
                          <div className="w-[1.5px] h-[14px] bg-[var(--accent)]/75 pointer-events-none" />
                        </div>
                      </>
                    )}
                  </div>
                );
              })}
            </div>
          )}

          {/* 4b. Multi-Select Unified Bounding Box with 4 Similarity Corner Scale Handles */}
          {!isEditorial &&
            !cameraAnimated &&
            tool === 'select' &&
            selectedUnlockedNodes.length >= 2 &&
            (() => {
              const effectiveSelected = selectedUnlockedNodes.map((n) => ({
                ...n,
                frame: effectiveFramesMap.get(n.id) ?? n.frame,
              }));
              const worldBounds = unionNodeBoundingBox(effectiveSelected);
              if (!worldBounds) return null;
              const tl = worldToScreen({ x: worldBounds.x, y: worldBounds.y }, camera, stageSize);
              const br = worldToScreen(
                { x: worldBounds.x + worldBounds.width, y: worldBounds.y + worldBounds.height },
                camera,
                stageSize,
              );
              const boxW = Math.max(24, br.x - tl.x);
              const boxH = Math.max(24, br.y - tl.y);
              return (
                <div
                  data-testid="multi-select-bounds"
                  style={{
                    position: 'absolute',
                    left: tl.x,
                    top: tl.y,
                    width: boxW,
                    height: boxH,
                  }}
                  className="pointer-events-none z-22 rounded-[var(--win-radius-control)] border border-dashed border-[var(--accent)]"
                >
                  {RESIZE_CORNERS.map((corner) => (
                    <Tooltip
                      key={corner.id}
                      content="拖拽等比缩放多选对象（按住 Alt 以中心缩放）"
                      side="top"
                    >
                      <div
                        role="presentation"
                        data-testid={`multi-scale-handle-${corner.id}`}
                        onPointerDown={(e) => startMultiScaleHandle(e, corner.id, worldBounds)}
                        style={{
                          position: 'absolute',
                          left: corner.signX < 0 ? -10 : boxW - 10,
                          top: corner.signY < 0 ? -10 : boxH - 10,
                          width: 20,
                          height: 20,
                          cursor: corner.cursor,
                        }}
                        className="pointer-events-auto flex items-center justify-center"
                      >
                        <span className="h-2.5 w-2.5 rounded-[3px] border-2 border-[var(--accent)] bg-white shadow-xs" />
                      </div>
                    </Tooltip>
                  ))}
                </div>
              );
            })()}

          {/* 5. Interactive Connector Midpoint Labels (suppressed for unselected in far LOD) */}
          {!isEditorial && !cameraAnimated && visibleConnectors.length > 0 && (
            <div className="pointer-events-none absolute inset-0 z-20 overflow-hidden">
              {visibleConnectors.map((conn) => {
                const fr = effectiveFramesMap.get(conn.fromNodeID);
                const tr = effectiveFramesMap.get(conn.toNodeID);
                if (!fr || !tr) return null;
                const geom = buildConnectorSvgPath(conn, fr, tr);
                const midScreen = worldToScreen(geom.mid, camera, stageSize);
                const isSel = selectedConnectorId === conn.id;
                const hasLabel = Boolean(conn.label && conn.label.trim());
                if (zoomLod === 'far' && !isSel) return null;
                if (!hasLabel && !isSel && tool !== 'connector') return null;

                return (
                  <Tooltip key={conn.id} content="点击编辑连线标签" side="top">
                    <button
                      type="button"
                      data-stage-floating-ui="true"
                      onClick={(e) => {
                        e.stopPropagation();
                        setSelectedConnectorId(conn.id);
                        const rect = stageRef.current?.getBoundingClientRect();
                        setEditingConnector({
                          id: conn.id,
                          x: (rect?.left ?? 0) + midScreen.x,
                          y: (rect?.top ?? 0) + midScreen.y,
                          draft: conn.label ?? '',
                        });
                      }}
                      style={{
                        position: 'absolute',
                        left: midScreen.x,
                        top: midScreen.y,
                        transform: 'translate(-50%, -50%)',
                      }}
                      className={
                        hasLabel
                          ? [
                              'pointer-events-auto px-2 py-0.5 rounded-full bg-[var(--bg-elevated)] text-[11px] font-medium text-[var(--text-primary)] border shadow-xs cursor-pointer',
                              isSel ? 'border-[var(--accent)]' : 'border-[var(--border-hairline)]',
                            ].join(' ')
                          : 'pointer-events-auto h-4 w-4 rounded-full bg-[var(--bg-elevated)] border border-[var(--accent)]/60 text-[var(--text-secondary)] inline-flex items-center justify-center cursor-pointer'
                      }
                    >
                      {hasLabel ? conn.label : <Tag16Regular className="w-2.5 h-2.5" />}
                    </button>
                  </Tooltip>
                );
              })}
            </div>
          )}

          {/* 5b. Screen-Space Note Editor Overlay (140ms lift-and-straighten / 110ms return) */}
          {editingNoteId &&
            (() => {
              const editingNoteNode = safeNodes.find(
                (n) => n.id === editingNoteId && 'note' in n.kind,
              );
              if (!editingNoteNode || !('note' in editingNoteNode.kind)) return null;
              const worldRect = effectiveFramesMap.get(editingNoteNode.id) ?? editingNoteNode.frame;
              const worldCenter = {
                x: worldRect.x + worldRect.width * 0.5,
                y: worldRect.y + worldRect.height * 0.5,
              };
              const screenCenter = isEditorial
                ? { x: worldCenter.x, y: worldCenter.y - (stageRef.current?.scrollTop ?? 0) }
                : worldToScreen(worldCenter, camera, stageSize);
              const noteId = editingNoteNode.id;
              return (
                <NoteEditOverlay
                  key={noteId}
                  node={editingNoteNode}
                  screenCenter={screenCenter}
                  viewportWidth={stageSize.width}
                  viewportHeight={stageSize.height}
                  zoom={isEditorial ? 1 : camera.zoom}
                  isDark={isDark}
                  isNewlyCreated={editingNoteIsNew}
                  registerFlush={(fn) => {
                    noteOverlayFlushRef.current = fn;
                  }}
                  onCommit={(draft, finalCommit) => {
                    mutateActiveBoard(
                      (doc) => ({
                        ...doc,
                        nodes: doc.nodes.map((n) =>
                          n.id === noteId && 'note' in n.kind
                            ? {
                                ...n,
                                kind: {
                                  note: {
                                    ...n.kind.note,
                                    title: draft.title,
                                    text: draft.text,
                                    style: draft.style,
                                  },
                                },
                              }
                            : n,
                        ),
                      }),
                      {
                        actionName: '编辑便签',
                        coalescingKey: `note-${noteId}`,
                        immediateSave: finalCommit,
                      },
                    );
                  }}
                  onCancelEmptyCreation={() => {
                    cancelEmptyNodeCreation(noteId, '新增便签');
                  }}
                  onCloseComplete={() => {
                    setEditingNoteId(null);
                    setEditingNoteIsNew(false);
                  }}
                />
              );
            })()}

          {/* 6. Screen-Space Marquee Box-Select Overlay */}
          {liveMarquee && liveMarquee.started && (
            <div
              aria-hidden="true"
              className="pointer-events-none absolute rounded-[var(--win-radius-control)] border border-[var(--accent)]/70 bg-[var(--accent-soft)] z-25"
              style={{
                left: Math.min(liveMarquee.startScreen.x, liveMarquee.curScreen.x),
                top: Math.min(liveMarquee.startScreen.y, liveMarquee.curScreen.y),
                width: Math.abs(liveMarquee.curScreen.x - liveMarquee.startScreen.x),
                height: Math.abs(liveMarquee.curScreen.y - liveMarquee.startScreen.y),
              }}
            />
          )}

          {/* 7. Top Floating Fluent Acrylic Board Palette Header Strip (HUD-negotiated swatch count + 0ms interaction hider) */}
          {showTopPaletteStrip &&
            safePalette.length > 0 &&
            hudLayout.visiblePaletteCount > 0 && (
              <div
                style={{
                  paddingLeft: 14,
                  paddingRight: hudLayout.tier >= 6 ? 96 : 14,
                  opacity: hudLayout.hideContextualChrome ? 0 : 1,
                }}
                className="pointer-events-none absolute top-3.5 inset-x-0 z-30 flex justify-center"
              >
                <div
                  data-testid="board-palette-header-strip"
                  data-stage-floating-ui="true"
                  className={[
                    'win-acrylic charkle-reveal-top rounded-[var(--win-radius-overlay)] px-2.5 py-1.5 flex items-center gap-1.5 w-fit max-w-full overflow-x-auto charkle-scroll-hidden',
                    hudLayout.hideContextualChrome ? 'pointer-events-none' : 'pointer-events-auto',
                  ].join(' ')}
                >
                  <span className="text-[11px] font-medium text-[var(--text-secondary)] pr-0.5 shrink-0 whitespace-nowrap">
                    板内色卡
                  </span>
                  {safePalette.slice(0, hudLayout.visiblePaletteCount).map((swatch) => {
                    const hex = swatch.hex.toUpperCase();
                    const light = isLightHex(hex);
                    const isCopied = copiedPaletteHex === hex;
                    return (
                      <Tooltip
                        key={hex}
                        content={`点击复制 ${hex}，右键以此色检索素材库`}
                        side="bottom"
                      >
                        <button
                          type="button"
                          onClick={() => handleCopyColorHex(hex)}
                          onContextMenu={(e) => {
                            e.preventDefault();
                            handleSearchColorHex(hex);
                          }}
                          className="charkle-pressable win-control-elevation inline-flex items-center gap-1.5 px-2 py-1 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] shrink-0 cursor-pointer"
                        >
                          <span
                            style={{
                              backgroundColor: hex,
                              borderColor: light ? 'rgba(0,0,0,0.14)' : 'rgba(255,255,255,0.22)',
                            }}
                            className="h-3.5 w-3.5 rounded-[3px] border shrink-0"
                          />
                          <span className="text-[10.5px] font-medium charkle-mono text-[var(--text-primary)]/85">
                            {isCopied ? '已复制' : hex}
                          </span>
                        </button>
                      </Tooltip>
                    );
                  })}
                </div>
              </div>
            )}

          {/* 8. Unified Deterministic 7-Tier Responsive Bottom HUD */}
          {(() => {
            const penOptionsContent = (
              <div className="flex items-center gap-1 shrink-0">
                {CALM_INK_SWATCHES.map((sw) => (
                  <Tooltip key={sw.hex} content={sw.name} side="top">
                    <button
                      type="button"
                      aria-label={sw.name}
                      onClick={() => setInkColor(sw.hex)}
                      style={{ backgroundColor: sw.hex }}
                      className={[
                        'h-3.5 w-3.5 rounded-full border border-white/45 cursor-pointer shrink-0',
                        inkColor === sw.hex ? 'ring-2 ring-[var(--accent)]' : '',
                      ].join(' ')}
                    />
                  </Tooltip>
                ))}
                <div className="ml-1 flex items-center gap-0.5 bg-[var(--bg-subtle)] rounded-[var(--win-radius-control)] p-0.5 shrink-0">
                  {[
                    { label: '细', val: 2.0 },
                    { label: '中', val: 3.5 },
                    { label: '粗', val: 6.5 },
                  ].map((w) => (
                    <button
                      key={w.label}
                      type="button"
                      onClick={() => setInkWidth(w.val)}
                      className={[
                        'px-1.5 h-5 rounded-[var(--win-radius-control)] text-[10.5px] font-medium cursor-pointer shrink-0 whitespace-nowrap',
                        inkWidth === w.val
                          ? 'bg-[var(--bg-elevated)] text-[var(--text-primary)] shadow-2xs'
                          : 'text-[var(--text-secondary)]',
                      ].join(' ')}
                    >
                      {w.label}
                    </button>
                  ))}
                </div>
              </div>
            );

            const connectorOptionsContent = (
              <div className="flex items-center gap-0.5 shrink-0">
                {(['curved', 'elbow', 'straight'] as ConnectorStyle[]).map((st) => (
                  <button
                    key={st}
                    type="button"
                    onClick={() => setConnectorStyle(st)}
                    className={[
                      'px-1.5 h-6 rounded-[var(--win-radius-control)] text-[11px] font-medium cursor-pointer shrink-0 whitespace-nowrap',
                      connectorStyle === st
                        ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                        : 'text-[var(--text-secondary)] hover:bg-[var(--win-subtle-hover)]',
                    ].join(' ')}
                  >
                    {st === 'curved' ? '曲线' : st === 'elbow' ? '折线' : '直线'}
                  </button>
                ))}
                <button
                  type="button"
                  onClick={() => setConnectorDashed((v) => !v)}
                  className={[
                    'px-1.5 h-6 rounded-[var(--win-radius-control)] text-[11px] font-medium cursor-pointer shrink-0 whitespace-nowrap',
                    connectorDashed
                      ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                      : 'text-[var(--text-secondary)] hover:bg-[var(--win-subtle-hover)]',
                  ].join(' ')}
                >
                  虚线
                </button>
              </div>
            );

            const toolBtnSize = hudLayout.dockCompact ? 'h-7 w-7' : 'h-8 w-8';
            const toolIconSize = hudLayout.dockCompact ? 14 : 16;
            const insertBtnSize = hudLayout.dockCompact ? 'h-7 px-1.5' : 'h-8 px-2';
            const insertIconSize = hudLayout.dockCompact ? 14 : 15;
            const toolIconStyle = { width: toolIconSize, height: toolIconSize };
            const insertIconStyle = { width: insertIconSize, height: insertIconSize };

            const toolDockElement = (
              <div
                data-testid="moodboard-tool-dock"
                data-dock-compact={hudLayout.dockCompact ? 'true' : 'false'}
                className={[
                  'pointer-events-auto win-acrylic flex items-center text-[12px] shrink-0 rounded-[var(--win-radius-overlay)]',
                  hudLayout.dockCompact ? 'px-1.5 py-1 gap-0.5' : 'px-2 py-1.5 gap-1',
                ].join(' ')}
              >
                <Tooltip content="选择" shortcut="V" side="top">
                  <button
                    type="button"
                    onClick={() => setTool('select')}
                    aria-label="选择工具"
                    className={[
                      'charkle-pressable rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer shrink-0',
                      toolBtnSize,
                      tool === 'select'
                        ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                        : 'text-[var(--text-primary)]/85 hover:bg-[var(--win-subtle-hover)]',
                    ].join(' ')}
                  >
                    <Cursor16Regular style={toolIconStyle} />
                  </button>
                </Tooltip>

                <Tooltip content="抓手（空格+拖拽）" shortcut="H" side="top">
                  <button
                    type="button"
                    onClick={() => {
                      if (isEditorial) switchBoardMode('freeform', stageSize.width, assetsById);
                      setTool('hand');
                    }}
                    aria-label="平移工具"
                    className={[
                      'charkle-pressable rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer shrink-0',
                      toolBtnSize,
                      tool === 'hand'
                        ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                        : 'text-[var(--text-primary)]/85 hover:bg-[var(--win-subtle-hover)]',
                    ].join(' ')}
                  >
                    <HandLeft16Regular style={toolIconStyle} />
                  </button>
                </Tooltip>

                <Tooltip content="连线" shortcut="C" side="top">
                  <button
                    type="button"
                    onClick={() => setTool(tool === 'connector' ? 'select' : 'connector')}
                    aria-label="连线工具"
                    className={[
                      'charkle-pressable rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer shrink-0',
                      toolBtnSize,
                      tool === 'connector'
                        ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                        : 'text-[var(--text-primary)]/85 hover:bg-[var(--win-subtle-hover)]',
                    ].join(' ')}
                  >
                    <ArrowUpRight16Regular style={toolIconStyle} />
                  </button>
                </Tooltip>

                <Tooltip content="手绘" shortcut="P" side="top">
                  <button
                    type="button"
                    onClick={() => {
                      if (isEditorial) switchBoardMode('freeform', stageSize.width, assetsById);
                      setTool(tool === 'ink' ? 'select' : 'ink');
                    }}
                    aria-label="画笔工具"
                    className={[
                      'charkle-pressable rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer shrink-0',
                      toolBtnSize,
                      tool === 'ink'
                        ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                        : 'text-[var(--text-primary)]/85 hover:bg-[var(--win-subtle-hover)]',
                    ].join(' ')}
                  >
                    <Pen16Regular style={toolIconStyle} />
                  </button>
                </Tooltip>

                <Tooltip content="橡皮（擦除连线与手绘）" shortcut="E" side="top">
                  <button
                    type="button"
                    onClick={() => {
                      if (isEditorial) switchBoardMode('freeform', stageSize.width, assetsById);
                      setTool(tool === 'eraser' ? 'select' : 'eraser');
                    }}
                    aria-label="橡皮工具"
                    className={[
                      'charkle-pressable rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer shrink-0',
                      toolBtnSize,
                      tool === 'eraser'
                        ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                        : 'text-[var(--text-primary)]/85 hover:bg-[var(--win-subtle-hover)]',
                    ].join(' ')}
                  >
                    <Eraser20Regular style={toolIconStyle} />
                  </button>
                </Tooltip>

                {/* Inline contextual options negotiated by 7-tier HUD solver (Tiers 1–2) */}
                {hudLayout.inlineToolOptions && hudLayout.activeToolOptions === 'pen' && (
                  <>
                    <div className="h-4.5 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />
                    {penOptionsContent}
                  </>
                )}
                {hudLayout.inlineToolOptions && hudLayout.activeToolOptions === 'connector' && (
                  <>
                    <div className="h-4.5 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />
                    {connectorOptionsContent}
                  </>
                )}

                <div className="h-4.5 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />

                {/* Insert Nodes + Tidy */}
                <Tooltip content="添加便签卡片" side="top">
                  <button
                    type="button"
                    onClick={() => addNoteNode('warm', getSpawnWorldCenter())}
                    aria-label="添加便签"
                    className={[
                      'charkle-pressable rounded-[var(--win-radius-control)] inline-flex items-center justify-center gap-1 text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer shrink-0 whitespace-nowrap',
                      insertBtnSize,
                    ].join(' ')}
                  >
                    <Note16Regular style={insertIconStyle} />
                    {!hudLayout.dockCompact && <span>便签</span>}
                  </button>
                </Tooltip>

                <Tooltip content="添加区域分组框" side="top">
                  <button
                    type="button"
                    onClick={() => addGroupFrameNode('sand', getSpawnWorldCenter())}
                    aria-label="添加分组框"
                    className={[
                      'charkle-pressable rounded-[var(--win-radius-control)] inline-flex items-center justify-center gap-1 text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer shrink-0 whitespace-nowrap',
                      insertBtnSize,
                    ].join(' ')}
                  >
                    <SquareHint16Regular style={insertIconStyle} />
                    {!hudLayout.dockCompact && <span>分组</span>}
                  </button>
                </Tooltip>

                <Tooltip content="添加全板色卡条" side="top">
                  <button
                    type="button"
                    onClick={() => addPaletteStripNode(getSpawnWorldCenter())}
                    aria-label="添加色卡条"
                    className={[
                      'charkle-pressable rounded-[var(--win-radius-control)] inline-flex items-center justify-center gap-1 text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer shrink-0 whitespace-nowrap',
                      insertBtnSize,
                    ].join(' ')}
                  >
                    <Color16Regular style={insertIconStyle} />
                    {!hudLayout.dockCompact && <span>色卡</span>}
                  </button>
                </Tooltip>

                {!isEditorial && (
                  <Tooltip content="整理画布（自动保护锁定元素与分组）" side="top">
                    <button
                      type="button"
                      onClick={() => tidyActiveBoard(assetsById)}
                      aria-label="整理对齐"
                      className={[
                        'charkle-pressable rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-primary)]/85 hover:bg-[var(--win-subtle-hover)] cursor-pointer shrink-0',
                        toolBtnSize,
                      ].join(' ')}
                    >
                      <Wand16Regular style={insertIconStyle} />
                    </button>
                  </Tooltip>
                )}
              </div>
            );

            const zoomCompact = hudLayout.zoomCompact;
            const zoomBtnSize = zoomCompact ? 'h-5.5 w-5.5' : 'h-6 w-6';
            const zoomIconClass = zoomCompact ? 'w-3 h-3' : 'w-3.5 h-3.5';
            const zoomPillElement = !isEditorial ? (
              <div
                data-testid="freeform-zoom-controls"
                data-zoom-compact={zoomCompact ? 'true' : 'false'}
                data-stage-floating-ui="true"
                className={[
                  'pointer-events-auto win-acrylic rounded-[var(--win-radius-overlay)] flex items-center select-none shrink-0',
                  zoomCompact ? 'px-1.5 py-0.5 gap-0' : 'px-2 py-1 gap-0.5',
                ].join(' ')}
              >
                <Tooltip content="缩小画布" side="top">
                  <button
                    type="button"
                    aria-label="缩小画布"
                    onClick={() =>
                      applyZoomAtScreenPoint(0.82, stageSize.width * 0.5, stageSize.height * 0.5, true)
                    }
                    className={[
                      'charkle-pressable rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer',
                      zoomBtnSize,
                    ].join(' ')}
                  >
                    <Subtract16Regular className={zoomIconClass} />
                  </button>
                </Tooltip>
                <Tooltip content="缩放预设与网格选项" side="top">
                  <button
                    ref={zoomBtnRef}
                    type="button"
                    data-testid="zoom-preset-trigger"
                    onClick={() => setZoomMenuOpen((v) => !v)}
                    className={[
                      'charkle-pressable px-1 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] font-semibold charkle-mono charkle-tabular text-[var(--text-primary)] inline-flex items-center justify-center gap-0.5 cursor-pointer',
                      zoomCompact ? 'min-w-[40px] h-5.5 text-[10.5px]' : 'min-w-[48px] h-6 text-[11px]',
                    ].join(' ')}
                  >
                    <span>{Math.round(camera.zoom * 100)}%</span>
                    <ChevronDown16Regular className="w-2.5 h-2.5 opacity-65" />
                  </button>
                </Tooltip>
                <Tooltip content="放大画布" side="top">
                  <button
                    type="button"
                    aria-label="放大画布"
                    onClick={() =>
                      applyZoomAtScreenPoint(1.22, stageSize.width * 0.5, stageSize.height * 0.5, true)
                    }
                    className={[
                      'charkle-pressable rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer',
                      zoomBtnSize,
                    ].join(' ')}
                  >
                    <Add16Regular className={zoomIconClass} />
                  </button>
                </Tooltip>
                <div className="h-3.5 w-px bg-[var(--win-stroke-divider)] mx-1" />
                <Tooltip content="适应画布" shortcut="Shift+1" side="top">
                  <button
                    type="button"
                    aria-label="适应画布"
                    onClick={fitBoardToScreen}
                    className={[
                      'charkle-pressable rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer',
                      zoomBtnSize,
                    ].join(' ')}
                  >
                    <FullScreenMaximize16Regular className={zoomIconClass} />
                  </button>
                </Tooltip>
              </div>
            ) : null;

            const selectedConnector = selectedConnectorId
              ? safeConnectors.find((c) => c.id === selectedConnectorId) ?? null
              : null;

            return (
              <div
                data-testid="moodboard-bottom-hud"
                data-dock-tier={hudDockTierLabel}
                data-dock-mode={hudDockMode}
                data-hud-tier={hudLayout.tier}
                data-stage-floating-ui="true"
                className="pointer-events-none absolute inset-x-0 bottom-0 z-30 px-3.5 pb-4 flex flex-col items-center gap-2"
              >
                {/* Connector Inline Selection Bar (when a connector is selected) */}
                {selectedConnector &&
                  hudLayout.showsSelectionBar &&
                  !showTransformPill &&
                  !hudLayout.hideContextualChrome && (
                    <div
                      data-testid="connector-inline-bar"
                      className="pointer-events-auto win-acrylic charkle-reveal-bottom rounded-[var(--win-radius-overlay)] px-2 py-1 flex items-center gap-1 text-[11.5px] max-w-full overflow-x-auto charkle-scroll-hidden"
                    >
                      <Tooltip content="反转连线箭头方向" side="top">
                        <button
                          type="button"
                          aria-label="反转连线方向"
                          onClick={() => reverseConnector(selectedConnector.id)}
                          className="charkle-pressable h-6.5 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center gap-1 cursor-pointer shrink-0"
                        >
                          <ArrowBidirectionalLeftRight16Regular className="w-3.5 h-3.5" />
                          {!hudLayout.showsCompactConnectorBar && <span>反向</span>}
                        </button>
                      </Tooltip>
                      <button
                        type="button"
                        onClick={() =>
                          updateConnector(selectedConnector.id, { dashed: !selectedConnector.dashed })
                        }
                        className={[
                          'charkle-pressable h-6.5 px-2 rounded-[var(--win-radius-control)] text-[11px] font-medium cursor-pointer shrink-0',
                          selectedConnector.dashed
                            ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                            : 'hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)]',
                        ].join(' ')}
                      >
                        虚线
                      </button>
                      <div className="h-4 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />
                      <div className="flex items-center gap-1 shrink-0">
                        {CALM_INK_SWATCHES.map((sw) => (
                          <button
                            key={sw.hex}
                            type="button"
                            aria-label={`连线颜色 ${sw.name}`}
                            onClick={() => updateConnector(selectedConnector.id, { colorHex: sw.hex })}
                            style={{ backgroundColor: sw.hex }}
                            className={[
                              'h-3.5 w-3.5 rounded-full border border-white/50 cursor-pointer shrink-0',
                              selectedConnector.colorHex.toUpperCase() === sw.hex.toUpperCase()
                                ? 'ring-2 ring-[var(--accent)]'
                                : '',
                            ].join(' ')}
                          />
                        ))}
                      </div>
                      <div className="h-4 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />
                      <button
                        type="button"
                        onClick={() => {
                          const rect = stageRef.current?.getBoundingClientRect();
                          setEditingConnector({
                            id: selectedConnector.id,
                            x: (rect?.left ?? 0) + stageSize.width * 0.5,
                            y: (rect?.top ?? 0) + stageSize.height - 140,
                            draft: selectedConnector.label ?? '',
                          });
                        }}
                        className="charkle-pressable h-6.5 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center gap-1 cursor-pointer shrink-0"
                      >
                        <Tag16Regular className="w-3.5 h-3.5" />
                        <span>{selectedConnector.label || '标签'}</span>
                      </button>
                      <button
                        type="button"
                        aria-label="删除选中连线"
                        onClick={() => {
                          removeConnector(selectedConnector.id);
                          setSelectedConnectorId(null);
                        }}
                        className="charkle-pressable h-6.5 w-6.5 rounded-[var(--win-radius-control)] hover:bg-[var(--danger-soft)] text-[var(--danger)] inline-flex items-center justify-center cursor-pointer shrink-0"
                      >
                        <Delete16Regular className="w-3.5 h-3.5" />
                      </button>
                    </div>
                  )}

                {/* Floating Selected Transform & Layout Bar (stacked cleanly above Tool Dock; 0ms hidden during manipulation) */}
                {showTransformPill &&
                  hudLayout.showsSelectionBar &&
                  !hudLayout.hideContextualChrome &&
                  (() => {
                    const selectedNodesList = safeNodes.filter((n) =>
                      selectedNodeIdSet.has(n.id),
                    );
                    const allSelectedIds = selectedNodesList.map((n) => n.id);
                    if (allSelectedIds.length === 0) return null;
                    const targetIds = selectedUnlockedNodes.map((n) => n.id);
                    const allSelectedLocked = selectedNodesList.every((n) => n.isLocked);
                    const singleAngle =
                      selectedUnlockedNodes.length === 1
                        ? effectiveRotation(selectedUnlockedNodes[0])
                        : 0;
                    const anyRotated =
                      Math.abs(singleAngle) > 0.1 ||
                      selectedUnlockedNodes.some((n) => Math.abs(n.rotationDegrees) > 0.1);
                    const anyFlippedH = selectedUnlockedNodes.some((n) => n.flipHorizontal);
                    const anyFlippedV = selectedUnlockedNodes.some((n) => n.flipVertical);
                    const canGroup =
                      !isEditorial &&
                      allSelectedIds.length >= 2 &&
                      !selectedNodesList.some((n) => 'groupFrame' in n.kind);
                    const canUngroup =
                      !isEditorial && selectedNodesList.some((n) => 'groupFrame' in n.kind);

                    return (
                      <div
                        data-testid="selected-transform-pill"
                        className="pointer-events-auto win-acrylic charkle-reveal-bottom rounded-[var(--win-radius-overlay)] px-2 py-1 flex items-center gap-1 text-[11.5px] max-w-full overflow-x-auto charkle-scroll-hidden"
                      >
                        {allSelectedIds.length > 1 && (
                          <>
                            <span className="px-1.5 text-[11px] font-semibold charkle-tabular text-[var(--text-secondary)] shrink-0 whitespace-nowrap">
                              已选 {allSelectedIds.length} 项
                            </span>
                            <div className="h-4 w-px bg-[var(--win-stroke-divider)] shrink-0" />
                          </>
                        )}

                        {/* Multi-Select Align / Distribute & Group */}
                        {!isEditorial && allSelectedIds.length >= 2 && targetIds.length >= 2 && (
                          <>
                            <Tooltip content="对齐与等距分布" side="top">
                              <button
                                ref={alignBtnRef}
                                type="button"
                                data-testid="selection-align-menu-btn"
                                onClick={() => {
                                  setLayerMenuOpen(false);
                                  setAlignMenuOpen((v) => !v);
                                }}
                                className="charkle-pressable h-6.5 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center gap-1 cursor-pointer shrink-0 whitespace-nowrap"
                              >
                                <AlignLeft16Regular className="w-3.5 h-3.5" />
                                <span>对齐</span>
                                <ChevronDown16Regular className="w-2.5 h-2.5 opacity-65" />
                              </button>
                            </Tooltip>
                            {canGroup && (
                              <Tooltip content="将所选节点编入新分组" shortcut="Ctrl+G" side="top">
                                <button
                                  type="button"
                                  data-testid="selection-group-btn"
                                  onClick={() => groupSelectedNodes()}
                                  className="charkle-pressable h-6.5 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center gap-1 cursor-pointer shrink-0 whitespace-nowrap"
                                >
                                  <SquareHint16Regular className="w-3.5 h-3.5" />
                                  <span>编组</span>
                                </button>
                              </Tooltip>
                            )}
                            <div className="h-4 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />
                          </>
                        )}

                        {canUngroup && (
                          <>
                            <Tooltip content="取消分组框（保留框内元素）" shortcut="Ctrl+Shift+G" side="top">
                              <button
                                type="button"
                                data-testid="selection-ungroup-btn"
                                onClick={() => ungroupSelectedNodes()}
                                className="charkle-pressable h-6.5 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center gap-1 cursor-pointer shrink-0 whitespace-nowrap"
                              >
                                <StackOff16Regular className="w-3.5 h-3.5" />
                                <span>解组</span>
                              </button>
                            </Tooltip>
                            <div className="h-4 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />
                          </>
                        )}

                        {targetIds.length > 0 && (
                          <>
                            <Tooltip content="逆时针 90°" shortcut="Shift+R" side="top">
                              <button
                                type="button"
                                aria-label="逆时针旋转 90°"
                                onClick={() => rotateNodes(targetIds, -90)}
                                className="charkle-pressable h-6.5 w-7 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer shrink-0"
                              >
                                <ArrowRotateCounterclockwise16Regular className="w-3.5 h-3.5" />
                              </button>
                            </Tooltip>
                            <Tooltip content="顺时针 90°" shortcut="R" side="top">
                              <button
                                type="button"
                                aria-label="顺时针旋转 90°"
                                onClick={() => rotateNodes(targetIds, 90)}
                                className="charkle-pressable h-6.5 w-7 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer shrink-0"
                              >
                                <ArrowRotateClockwise16Regular className="w-3.5 h-3.5" />
                              </button>
                            </Tooltip>
                            {anyRotated && (
                              <Tooltip content="点击重置旋转角度至 0°" side="top">
                                <button
                                  type="button"
                                  onClick={() => resetNodesRotation(targetIds)}
                                  className="charkle-pressable h-6.5 px-2 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] inline-flex items-center gap-1 text-[11px] font-semibold charkle-mono charkle-tabular cursor-pointer shrink-0"
                                >
                                  <span>
                                    {selectedUnlockedNodes.length === 1
                                      ? `${Math.round(singleAngle)}°`
                                      : '重置角度'}
                                  </span>
                                  <ArrowUndo16Regular className="w-3 h-3" />
                                </button>
                              </Tooltip>
                            )}

                            <div className="h-4 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />

                            <Tooltip content="水平翻转" shortcut="Shift+H" side="top">
                              <button
                                type="button"
                                aria-label="水平翻转"
                                onClick={() => flipNodes(targetIds, true)}
                                className={[
                                  'charkle-pressable h-6.5 w-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer shrink-0',
                                  anyFlippedH
                                    ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                                    : 'hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)]',
                                ].join(' ')}
                              >
                                <FlipHorizontal16Regular className="w-3.5 h-3.5" />
                              </button>
                            </Tooltip>
                            <Tooltip content="上下翻转" shortcut="Shift+V" side="top">
                              <button
                                type="button"
                                aria-label="上下翻转"
                                onClick={() => flipNodes(targetIds, false)}
                                className={[
                                  'charkle-pressable h-6.5 w-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer shrink-0',
                                  anyFlippedV
                                    ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                                    : 'hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)]',
                                ].join(' ')}
                              >
                                <FlipVertical16Regular className="w-3.5 h-3.5" />
                              </button>
                            </Tooltip>

                            {!isEditorial && (
                              <>
                                <div className="h-4 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />
                                <Tooltip content="调整图层顺序" side="top">
                                  <button
                                    ref={layerBtnRef}
                                    type="button"
                                    aria-label="图层顺序"
                                    onClick={() => {
                                      setAlignMenuOpen(false);
                                      setLayerMenuOpen((v) => !v);
                                    }}
                                    className="charkle-pressable h-6.5 w-7 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer shrink-0"
                                  >
                                    <Stack16Regular className="w-3.5 h-3.5" />
                                  </button>
                                </Tooltip>
                                <Tooltip content="创建副本" shortcut="Ctrl+D" side="top">
                                  <button
                                    type="button"
                                    aria-label="创建副本"
                                    onClick={() => duplicateSelectedNodes({ x: 24, y: 24 })}
                                    className="charkle-pressable h-6.5 w-7 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer shrink-0"
                                  >
                                    <Copy16Regular className="w-3.5 h-3.5" />
                                  </button>
                                </Tooltip>
                              </>
                            )}
                          </>
                        )}

                        {/* Single Note quick style swatches + edit trigger */}
                        {selectedSingleNode && 'note' in selectedSingleNode.kind && !selectedSingleNode.isLocked && (
                          <>
                            <div className="h-4 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />
                            <div className="flex items-center gap-1 shrink-0">
                              {(Object.keys(NOTE_STYLE_PALETTE) as NoteStyle[]).map((sKey) => (
                                <button
                                  key={sKey}
                                  type="button"
                                  aria-label={`便签风格 ${NOTE_STYLE_PALETTE[sKey].label}`}
                                  onClick={() => {
                                    mutateActiveBoard((doc) => ({
                                      ...doc,
                                      nodes: doc.nodes.map((n) =>
                                        n.id === selectedSingleNode.id && 'note' in n.kind
                                          ? { ...n, kind: { note: { ...n.kind.note, style: sKey } } }
                                          : n,
                                      ),
                                    }));
                                  }}
                                  style={{ backgroundColor: NOTE_STYLE_PALETTE[sKey].bg }}
                                  className={[
                                    'h-3.5 w-3.5 rounded-full border border-black/25 cursor-pointer shrink-0',
                                    'note' in selectedSingleNode.kind &&
                                    selectedSingleNode.kind.note.style === sKey
                                      ? 'ring-2 ring-[var(--accent)]'
                                      : '',
                                  ].join(' ')}
                                />
                              ))}
                            </div>
                          </>
                        )}

                        {/* Single Group quick tint swatches */}
                        {selectedSingleNode && 'groupFrame' in selectedSingleNode.kind && !selectedSingleNode.isLocked && (
                          <>
                            <div className="h-4 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />
                            <div className="flex items-center gap-1 shrink-0">
                              {(Object.keys(GROUP_TINT_PALETTE) as GroupTint[]).map((tKey) => (
                                <button
                                  key={tKey}
                                  type="button"
                                  aria-label={`分组色 ${GROUP_TINT_PALETTE[tKey].label}`}
                                  onClick={() => {
                                    mutateActiveBoard((doc) => ({
                                      ...doc,
                                      nodes: doc.nodes.map((n) =>
                                        n.id === selectedSingleNode.id && 'groupFrame' in n.kind
                                          ? { ...n, kind: { groupFrame: { ...n.kind.groupFrame, tint: tKey } } }
                                          : n,
                                      ),
                                    }));
                                  }}
                                  style={{ backgroundColor: GROUP_TINT_PALETTE[tKey].accent }}
                                  className={[
                                    'h-3.5 w-3.5 rounded-full border border-white/40 cursor-pointer shrink-0',
                                    'groupFrame' in selectedSingleNode.kind &&
                                    selectedSingleNode.kind.groupFrame.tint === tKey
                                      ? 'ring-2 ring-[var(--accent)]'
                                      : '',
                                  ].join(' ')}
                                />
                              ))}
                            </div>
                          </>
                        )}

                        {selectedSingleNode && 'assetRef' in selectedSingleNode.kind && (
                          <>
                            {targetIds.length > 0 && (
                              <div className="h-4 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />
                            )}
                            <Tooltip content="非破坏性局部裁切" side="top">
                              <button
                                ref={cropBtnRef}
                                type="button"
                                onClick={() => setCropOpen((v) => !v)}
                                className="charkle-pressable h-6.5 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center gap-1 cursor-pointer shrink-0 whitespace-nowrap"
                              >
                                <Crop16Regular className="w-3.5 h-3.5" />
                                <span>裁切</span>
                              </button>
                            </Tooltip>
                            <Tooltip content="在素材库中定位此素材" side="top">
                              <button
                                type="button"
                                onClick={() =>
                                  void revealAssetInLibrary(
                                    'assetRef' in selectedSingleNode.kind
                                      ? selectedSingleNode.kind.assetRef.assetID
                                      : '',
                                  )
                                }
                                className="charkle-pressable h-6.5 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center gap-1 cursor-pointer shrink-0 whitespace-nowrap"
                              >
                                <CompassNorthwest16Regular className="w-3.5 h-3.5" />
                                <span>定位</span>
                              </button>
                            </Tooltip>
                          </>
                        )}

                        {(targetIds.length > 0 ||
                          (selectedSingleNode && 'assetRef' in selectedSingleNode.kind)) && (
                          <div className="h-4 w-px bg-[var(--win-stroke-divider)] mx-0.5 shrink-0" />
                        )}
                        <Tooltip
                          content={
                            allSelectedLocked
                              ? allSelectedIds.length > 1
                                ? `解锁已选 ${allSelectedIds.length} 项位置`
                                : '解锁位置'
                              : allSelectedIds.length > 1
                                ? `锁定已选 ${allSelectedIds.length} 项位置`
                                : '锁定位置'
                          }
                          shortcut="Ctrl+L"
                          side="top"
                        >
                          <button
                            type="button"
                            aria-label={allSelectedLocked ? '解锁位置' : '锁定位置'}
                            onClick={() => {
                              const idSet = new Set(allSelectedIds);
                              mutateActiveBoard(
                                (doc) => ({
                                  ...doc,
                                  nodes: doc.nodes.map((n) =>
                                    idSet.has(n.id) ? { ...n, isLocked: !allSelectedLocked } : n,
                                  ),
                                }),
                                { recordUndo: true, immediateSave: true },
                              );
                            }}
                            className="charkle-pressable h-6.5 w-6.5 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer shrink-0"
                          >
                            {allSelectedLocked ? (
                              <LockOpen16Regular className="w-3.5 h-3.5" />
                            ) : (
                              <LockClosed16Regular className="w-3.5 h-3.5" />
                            )}
                          </button>
                        </Tooltip>
                        <Tooltip
                          content={
                            allSelectedIds.length > 1
                              ? `从画布移除已选 ${allSelectedIds.length} 项`
                              : '从画布移除'
                          }
                          shortcut="Delete"
                          side="top"
                        >
                          <button
                            type="button"
                            aria-label="删除选中节点"
                            onClick={() => removeBoardNodesWithFeedback(allSelectedIds)}
                            className={[
                              'charkle-pressable h-6.5 rounded-[var(--win-radius-control)] hover:bg-[var(--danger-soft)] text-[var(--danger)] inline-flex items-center justify-center gap-1 cursor-pointer shrink-0 whitespace-nowrap',
                              allSelectedIds.length > 1 ? 'px-2 text-[11px] font-medium' : 'w-6.5',
                            ].join(' ')}
                          >
                            <Delete16Regular className="w-3.5 h-3.5" />
                            {allSelectedIds.length > 1 && <span>移除 ({allSelectedIds.length})</span>}
                          </button>
                        </Tooltip>
                      </div>
                    );
                  })()}

                {/* Floating Contextual Tool Options Sub-Capsule when 7-tier HUD detaches options */}
                {hudLayout.showsFloatingToolOptionsBar &&
                  !hudLayout.hideContextualChrome && (
                    <div
                      data-testid="floating-tool-options-pill"
                      data-stage-floating-ui="true"
                      style={{ maxWidth: hudLayout.floatingToolOptionsWidth }}
                      className="pointer-events-auto win-acrylic charkle-reveal-bottom rounded-[var(--win-radius-overlay)] px-2.5 py-1.5 flex items-center gap-1.5 overflow-x-auto charkle-scroll-hidden"
                    >
                      {hudLayout.activeToolOptions === 'pen'
                        ? penOptionsContent
                        : connectorOptionsContent}
                    </div>
                  )}

                {/* Adaptive 7-Tier Bottom Tool Dock + Zoom Controls Row */}
                {hudLayout.stackZoomAboveDock ? (
                  <div className="w-full flex flex-col items-center gap-2">
                    {zoomPillElement && (
                      <div className="w-full flex justify-end">{zoomPillElement}</div>
                    )}
                    {hudLayout.dockNeedsHorizontalScroll ? (
                      <div
                        data-testid="moodboard-dock-scroll-wrap"
                        data-stage-floating-ui="true"
                        className="pointer-events-auto max-w-full overflow-x-auto charkle-scroll-hidden px-0.5"
                      >
                        {toolDockElement}
                      </div>
                    ) : (
                      toolDockElement
                    )}
                  </div>
                ) : hudLayout.dockCentered ? (
                  <div className="relative w-full flex items-center justify-center">
                    {toolDockElement}
                    {zoomPillElement && (
                      <div className="absolute right-0 top-1/2 -translate-y-1/2">
                        {zoomPillElement}
                      </div>
                    )}
                  </div>
                ) : (
                  <div className="w-full flex items-center justify-between gap-2.5">
                    <div className="flex-1 flex justify-center min-w-0">
                      {toolDockElement}
                    </div>
                    {zoomPillElement && <div className="shrink-0">{zoomPillElement}</div>}
                  </div>
                )}
              </div>
            );
          })()}

          {/* 10. Drop-Ring Overlay */}
          {showCanvasDropOverlay && (
            <div className="pointer-events-none absolute inset-4 z-40 rounded-[var(--win-radius-overlay)] border-2 border-dashed border-[var(--accent)] bg-[var(--accent-soft)]/50 flex flex-col items-center justify-center gap-2 text-[var(--accent)]">
              <div className="h-11 w-11 rounded-[var(--win-radius-card)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] shadow-sm flex items-center justify-center">
                <ArrowUpload16Regular className="w-5 h-5" />
              </div>
              <div className="text-[13px] font-semibold">
                {pointerDrag?.kind === 'candidate'
                  ? `松开即可将「${pointerDrag.title}」放入画布`
                  : '松开鼠标即可导入素材并直接上板'}
              </div>
            </div>
          )}
        </div>

        {/* Collapsible 300px Moodboard Right Rail (zero-reflow slot + GPU inner slide) */}
        <div
          aria-hidden={!inspectorOpen}
          style={{
            width: inspectorOpen ? 300 : 0,
          }}
          className={[
            'charkle-drawer-slot shrink-0 min-h-0 h-full overflow-hidden flex justify-start',
            inspectorOpen ? '' : 'pointer-events-none',
          ].join(' ')}
        >
          <div
            style={{
              opacity: inspectorOpen ? 1 : 0,
              transform: inspectorOpen ? 'translate3d(0,0,0)' : 'translate3d(12px,0,0)',
            }}
            className="win-drawer-content h-full shrink-0"
          >
            <CandidatePoolPanel
              onAddAsset={(asset) =>
                addAssetNodeAt(asset.id, getSpawnWorldCenter(), asset, assetsById)
              }
              onExportFigmaBundle={() => void handleExportFigmaBridge()}
              onExportPureRef={() => void handleExportPureRef()}
              onCopyBoardImage={() => void handleCopyClipboard()}
              onSaveBoardImage={(fmt) => void handleExportImage(fmt)}
              onCopyHex={handleCopyColorHex}
              onSearchByColorHex={handleSearchColorHex}
              onRevealAsset={(assetId) => void revealAssetInLibrary(assetId)}
              exporting={exporting}
            />
          </div>
        </div>
      </div>

      {/* Node Right-Click Context Menu (Concise Fluent 2 ContextMenu + MenuSub) */}
      <ContextMenu
        open={contextMenu !== null && contextMenu.kind === 'node'}
        onOpenChange={(open) => {
          if (!open) setContextMenu(null);
        }}
        anchorPoint={
          contextMenu && contextMenu.kind === 'node'
            ? { x: contextMenu.x, y: contextMenu.y }
            : null
        }
        className="w-[228px]"
      >
        {contextMenu && contextMenu.kind === 'node' && (() => {
          const targetNode = safeNodes.find((n) => n.id === contextMenu.nodeId);
          if (!targetNode) return null;
          const validTargetIds = contextMenu.targetIds.filter((id) =>
            safeNodes.some((n) => n.id === id),
          );
          const ctxTargetIds = validTargetIds.length > 0 ? validTargetIds : [targetNode.id];
          const isMulti = ctxTargetIds.length > 1;
          const countSuffix = isMulti ? ` (${ctxTargetIds.length} 项)` : '';
          const ctxTargetNodes = safeNodes.filter((n) => ctxTargetIds.includes(n.id));
          const ctxUnlockedIds = ctxTargetNodes.filter((n) => !n.isLocked).map((n) => n.id);
          const allLocked = ctxTargetNodes.length > 0 && ctxTargetNodes.every((n) => n.isLocked);
          const anyRotated = ctxTargetNodes.some(
            (n) => !n.isLocked && Math.abs(n.rotationDegrees) > 0.1,
          );
          const ctxCanGroup =
            !isEditorial &&
            ctxTargetIds.length >= 2 &&
            !ctxTargetNodes.some((n) => 'groupFrame' in n.kind);
          const ctxCanUngroup =
            !isEditorial && ctxTargetNodes.some((n) => 'groupFrame' in n.kind);
          const assetRef =
            !isMulti && 'assetRef' in targetNode.kind ? targetNode.kind.assetRef : null;
          const noteNode = !isMulti && 'note' in targetNode.kind ? targetNode.kind.note : null;
          const paletteStripNode =
            !isMulti && 'paletteStrip' in targetNode.kind ? targetNode.kind.paletteStrip : null;
          const ctxSwatchHex = paletteStripNode
            ? (
                contextMenu.swatchHex ??
                (paletteStripNode.autoSyncWithBoard && safePalette[0]?.hex
                  ? safePalette[0].hex
                  : paletteStripNode.colors[0]?.hex) ??
                null
              )?.toUpperCase() ?? null
            : null;
          const ctxAssetRecord = assetRef ? assetsById.get(assetRef.assetID) : undefined;
          const ctxAssetMissing = Boolean(assetRef && libraryBootstrapped && !ctxAssetRecord);
          const ctxPlainBookmark = Boolean(
            assetRef && isPlainWebBookmarkAsset(ctxAssetRecord),
          );
          const isGroup = !isMulti && 'groupFrame' in targetNode.kind;
          const hasCrop = Boolean(
            assetRef?.crop && assetRef.crop.width * assetRef.crop.height < 0.99,
          );
          const closeMenu = () => setContextMenu(null);
          const hasMoreAssetOps = Boolean(assetRef);

          return (
            <div data-board-context-menu="true" data-testid="moodboard-node-context-menu">
              {isMulti && (
                <>
                  <MenuLabel className="charkle-tabular">
                    已选 {ctxTargetIds.length} 项画布元素
                  </MenuLabel>
                  <MenuSeparator />
                </>
              )}

              {paletteStripNode && (
                <>
                  {ctxSwatchHex && (
                    <>
                      <MenuItem
                        icon={
                          <span
                            style={{ backgroundColor: ctxSwatchHex }}
                            className="h-3 w-3 rounded-[3px] border border-black/15 shrink-0"
                          />
                        }
                        onSelect={() => {
                          closeMenu();
                          handleCopyColorHex(ctxSwatchHex);
                        }}
                      >
                        复制色值 {ctxSwatchHex}
                      </MenuItem>
                      <MenuItem
                        icon={<Search16Regular className="w-4 h-4" />}
                        onSelect={() => {
                          closeMenu();
                          handleSearchColorHex(ctxSwatchHex);
                        }}
                      >
                        以此色筛选素材库
                      </MenuItem>
                      <MenuSeparator />
                    </>
                  )}
                  <MenuItem
                    icon={<ArrowSync16Regular className="w-4 h-4" />}
                    onSelect={() => {
                      closeMenu();
                      const nextSync = !paletteStripNode.autoSyncWithBoard;
                      mutateActiveBoard(
                        (doc) => ({
                          ...doc,
                          nodes: doc.nodes.map((n) =>
                            n.id === targetNode.id && 'paletteStrip' in n.kind
                              ? {
                                  ...n,
                                  kind: {
                                    paletteStrip: {
                                      ...n.kind.paletteStrip,
                                      autoSyncWithBoard: nextSync,
                                      colors:
                                        nextSync && safePalette.length > 0
                                          ? safePalette
                                          : n.kind.paletteStrip.colors,
                                    },
                                  },
                                }
                              : n,
                          ),
                        }),
                        { recordUndo: true, immediateSave: true },
                      );
                    }}
                  >
                    {paletteStripNode.autoSyncWithBoard
                      ? '关闭自动同步板内色板'
                      : '开启自动同步板内色板'}
                  </MenuItem>
                  <MenuSeparator />
                </>
              )}

              {noteNode && !targetNode.isLocked && (
                <>
                  <MenuItem
                    icon={<Edit16Regular className="w-4 h-4" />}
                    onSelect={() => {
                      closeMenu();
                      setSelectedNodeIds([targetNode.id]);
                      setEditingGroupId(null);
                      setEditingNoteIsNew(false);
                      setEditingNoteId(targetNode.id);
                    }}
                  >
                    编辑便签
                  </MenuItem>
                  <MenuSeparator />
                </>
              )}

              {assetRef && (
                <>
                  {!ctxAssetMissing && (
                    <>
                      <MenuItem
                        icon={
                          ctxPlainBookmark ? (
                            <Open16Regular className="w-4 h-4" />
                          ) : (
                            <Eye16Regular className="w-4 h-4" />
                          )
                        }
                        shortcut="Space"
                        onSelect={() => {
                          closeMenu();
                          openBoardAsset(assetRef.assetID, null);
                        }}
                      >
                        {ctxPlainBookmark ? '在默认浏览器中打开' : '快速预览'}
                      </MenuItem>
                      <MenuItem
                        icon={<CompassNorthwest16Regular className="w-4 h-4" />}
                        onSelect={() => {
                          closeMenu();
                          void revealAssetInLibrary(assetRef.assetID);
                        }}
                      >
                        在素材库中定位
                      </MenuItem>
                    </>
                  )}
                  <MenuItem
                    icon={<ArrowSwap16Regular className="w-4 h-4" />}
                    onSelect={() => {
                      closeMenu();
                      setSwappingNodeId(targetNode.id);
                      setInspectorOpen(true);
                    }}
                  >
                    从候选池换一张…
                  </MenuItem>
                  <MenuSeparator />
                </>
              )}

              <MenuItem
                icon={<Copy16Regular className="w-4 h-4" />}
                shortcut="Ctrl+C"
                onSelect={() => {
                  closeMenu();
                  void handleCopyNodes(ctxTargetIds);
                }}
              >
                拷贝{countSuffix}
              </MenuItem>
              {!isEditorial && (
                <MenuItem
                  icon={<Copy16Regular className="w-4 h-4" />}
                  shortcut="Ctrl+D"
                  onSelect={() => {
                    closeMenu();
                    setSelectedNodeIds(ctxTargetIds);
                    duplicateSelectedNodes({ x: 24, y: 24 });
                  }}
                >
                  创建副本{countSuffix}
                </MenuItem>
              )}
              {ctxUnlockedIds.length > 0 && (
                <MenuItem
                  icon={<Cut16Regular className="w-4 h-4" />}
                  shortcut="Ctrl+X"
                  onSelect={() => {
                    closeMenu();
                    void handleCutNodes(ctxTargetIds);
                  }}
                >
                  剪切{countSuffix}
                </MenuItem>
              )}
              <MenuSeparator />

              {(ctxCanGroup || ctxCanUngroup) && (
                <>
                  {ctxCanGroup && (
                    <MenuItem
                      icon={<SquareHint16Regular className="w-4 h-4" />}
                      shortcut="Ctrl+G"
                      onSelect={() => {
                        closeMenu();
                        setSelectedNodeIds(ctxTargetIds);
                        groupSelectedNodes();
                      }}
                    >
                      编组{countSuffix}
                    </MenuItem>
                  )}
                  {ctxCanUngroup && (
                    <MenuItem
                      icon={<StackOff16Regular className="w-4 h-4" />}
                      shortcut="Ctrl+Shift+G"
                      onSelect={() => {
                        closeMenu();
                        setSelectedNodeIds(ctxTargetIds);
                        ungroupSelectedNodes();
                      }}
                    >
                      取消分组
                    </MenuItem>
                  )}
                  <MenuSeparator />
                </>
              )}

              {!isEditorial && ctxUnlockedIds.length > 0 && (
                <MenuSub
                  icon={<Stack16Regular className="w-4 h-4" />}
                  label={`图层顺序${countSuffix}`}
                  popupClassName="min-w-[184px]"
                >
                  <MenuItem
                    icon={<LayerDiagonal16Regular className="w-4 h-4" />}
                    shortcut="Ctrl+Shift+]"
                    onSelect={() => {
                      closeMenu();
                      setSelectedNodeIds(ctxTargetIds);
                      moveSelectedLayer('front');
                    }}
                  >
                    移到最前
                  </MenuItem>
                  <MenuItem
                    icon={<Stack16Regular className="w-4 h-4" />}
                    shortcut="Ctrl+]"
                    onSelect={() => {
                      closeMenu();
                      setSelectedNodeIds(ctxTargetIds);
                      moveSelectedLayer('forward');
                    }}
                  >
                    上移一层
                  </MenuItem>
                  <MenuItem
                    icon={<Stack16Regular className="w-4 h-4" />}
                    shortcut="Ctrl+["
                    onSelect={() => {
                      closeMenu();
                      setSelectedNodeIds(ctxTargetIds);
                      moveSelectedLayer('backward');
                    }}
                  >
                    下移一层
                  </MenuItem>
                  <MenuItem
                    icon={<LayerDiagonal16Regular className="w-4 h-4" />}
                    shortcut="Ctrl+Shift+["
                    onSelect={() => {
                      closeMenu();
                      setSelectedNodeIds(ctxTargetIds);
                      moveSelectedLayer('back');
                    }}
                  >
                    移到最后
                  </MenuItem>
                </MenuSub>
              )}

              {isGroup && (
                <>
                  {!targetNode.isLocked && (
                    <MenuItem
                      icon={<Edit16Regular className="w-4 h-4" />}
                      onSelect={() => {
                        closeMenu();
                        setSelectedNodeIds([targetNode.id]);
                        setEditingNoteId(null);
                        setEditingGroupId(targetNode.id);
                      }}
                    >
                      重命名分组
                    </MenuItem>
                  )}
                  <MenuItem
                    icon={<Grid16Regular className="w-4 h-4" />}
                    onSelect={() => {
                      closeMenu();
                      reflowGroupFrameNow(targetNode.id);
                    }}
                  >
                    自适应缩放排布框内素材
                  </MenuItem>
                  <MenuSeparator />
                </>
              )}

              {ctxUnlockedIds.length > 0 && (
                <MenuSub
                  icon={<ArrowRotateClockwise16Regular className="w-4 h-4" />}
                  label={`变换${countSuffix}`}
                  popupClassName="min-w-[200px]"
                >
                  <MenuItem
                    icon={<ArrowRotateClockwise16Regular className="w-4 h-4" />}
                    shortcut="R"
                    onSelect={() => {
                      closeMenu();
                      rotateNodes(ctxUnlockedIds, 90);
                    }}
                  >
                    顺时针旋转 90°
                  </MenuItem>
                  <MenuItem
                    icon={<ArrowRotateCounterclockwise16Regular className="w-4 h-4" />}
                    shortcut="Shift+R"
                    onSelect={() => {
                      closeMenu();
                      rotateNodes(ctxUnlockedIds, -90);
                    }}
                  >
                    逆时针旋转 90°
                  </MenuItem>
                  {anyRotated && (
                    <MenuItem
                      icon={<ArrowUndo16Regular className="w-4 h-4" />}
                      onSelect={() => {
                        closeMenu();
                        resetNodesRotation(ctxUnlockedIds);
                      }}
                    >
                      重置旋转角度 (0°)
                    </MenuItem>
                  )}
                  <MenuSeparator />
                  <MenuItem
                    icon={<FlipHorizontal16Regular className="w-4 h-4" />}
                    shortcut="Shift+H"
                    onSelect={() => {
                      closeMenu();
                      flipNodes(ctxUnlockedIds, true);
                    }}
                  >
                    {!isMulti && targetNode.flipHorizontal ? '取消水平翻转' : '水平翻转'}
                  </MenuItem>
                  <MenuItem
                    icon={<FlipVertical16Regular className="w-4 h-4" />}
                    shortcut="Shift+V"
                    onSelect={() => {
                      closeMenu();
                      flipNodes(ctxUnlockedIds, false);
                    }}
                  >
                    {!isMulti && targetNode.flipVertical ? '取消上下翻转' : '上下翻转'}
                  </MenuItem>
                </MenuSub>
              )}

              {hasMoreAssetOps && assetRef && (
                <MenuSub
                  icon={<Star16Regular className="w-4 h-4" />}
                  label="更多画布操作"
                  popupClassName="min-w-[208px]"
                >
                  <MenuItem
                    icon={
                      assetRef.weight >= 2 ? (
                        <Star16Filled className="w-4 h-4 text-[#E5B243]" />
                      ) : (
                        <Star16Regular className="w-4 h-4" />
                      )
                    }
                    onSelect={() => {
                      closeMenu();
                      mutateActiveBoard(
                        (doc) => ({
                          ...doc,
                          nodes: doc.nodes.map((n) =>
                            n.id === targetNode.id && 'assetRef' in n.kind
                              ? {
                                  ...n,
                                  kind: {
                                    assetRef: {
                                      ...n.kind.assetRef,
                                      weight: n.kind.assetRef.weight >= 2 ? 1 : 2,
                                    },
                                  },
                                }
                              : n,
                          ),
                        }),
                        { recordUndo: true, immediateSave: true },
                      );
                    }}
                  >
                    {assetRef.weight >= 2 ? '取消主图 2× 权重' : '设为主图 2× 权重'}
                  </MenuItem>
                  {hasCrop && (
                    <MenuItem
                      icon={<Crop16Regular className="w-4 h-4" />}
                      onSelect={() => {
                        closeMenu();
                        mutateActiveBoard(
                          (doc) => ({
                            ...doc,
                            nodes: doc.nodes.map((n) =>
                              n.id === targetNode.id && 'assetRef' in n.kind
                                ? { ...n, kind: { assetRef: { ...n.kind.assetRef, crop: null } } }
                                : n,
                            ),
                          }),
                          { recordUndo: true, immediateSave: true },
                        );
                      }}
                    >
                      还原完整画面
                    </MenuItem>
                  )}
                  {!ctxAssetMissing && (
                    <>
                      <MenuSeparator />
                      <MenuItem
                        icon={<Open16Regular className="w-4 h-4" />}
                        onSelect={() => {
                          closeMenu();
                          void useLibraryStore
                            .getState()
                            .openAssetsWithDefaultApp([assetRef.assetID], {
                              preferStackPrimary: true,
                            });
                        }}
                      >
                        用默认应用打开
                      </MenuItem>
                      <MenuItem
                        icon={<FolderOpen16Regular className="w-4 h-4" />}
                        onSelect={() => {
                          closeMenu();
                          void transport.revealInExplorer(assetRef.assetID).catch((err) => {
                            pushToast({
                              message: err instanceof Error ? err.message : '无法定位本地文件',
                              tone: 'error',
                            });
                          });
                        }}
                      >
                        在资源管理器中显示
                      </MenuItem>
                    </>
                  )}
                </MenuSub>
              )}

              <MenuItem
                icon={
                  allLocked ? (
                    <LockOpen16Regular className="w-4 h-4" />
                  ) : (
                    <LockClosed16Regular className="w-4 h-4" />
                  )
                }
                onSelect={() => {
                  closeMenu();
                  const idSet = new Set(ctxTargetIds);
                  mutateActiveBoard(
                    (doc) => ({
                      ...doc,
                      nodes: doc.nodes.map((n) =>
                        idSet.has(n.id) ? { ...n, isLocked: !allLocked } : n,
                      ),
                    }),
                    { recordUndo: true, immediateSave: true },
                  );
                }}
              >
                {allLocked ? `解锁位置${countSuffix}` : `锁定位置${countSuffix}`}
              </MenuItem>
              <MenuSeparator />
              <MenuItem
                tone="danger"
                disabled={allLocked}
                icon={<Delete16Regular className="w-4 h-4" />}
                shortcut="Delete"
                onSelect={() => {
                  closeMenu();
                  removeBoardNodesWithFeedback(ctxTargetIds);
                }}
              >
                从情绪板移除{countSuffix}
              </MenuItem>
            </div>
          );
        })()}
      </ContextMenu>

      {/* Canvas Right-Click Context Menu (Fluent 2 ContextMenu) */}
      <ContextMenu
        open={contextMenu !== null && contextMenu.kind === 'canvas'}
        onOpenChange={(open) => {
          if (!open) setContextMenu(null);
        }}
        anchorPoint={
          contextMenu && contextMenu.kind === 'canvas'
            ? { x: contextMenu.x, y: contextMenu.y }
            : null
        }
        className="w-[204px]"
      >
        {contextMenu && contextMenu.kind === 'canvas' && (
          <div data-board-context-menu="true" data-testid="moodboard-canvas-context-menu">
            <MenuItem
              icon={<Clipboard16Regular className="w-4 h-4" />}
              shortcut="Ctrl+V"
              onSelect={() => {
                const pt = contextMenu.worldPt;
                setContextMenu(null);
                void handlePasteIntoBoard(pt);
              }}
            >
              粘贴到情绪板
            </MenuItem>
            <MenuItem
              icon={<Clipboard16Regular className="w-4 h-4" />}
              shortcut="Ctrl+Shift+Alt+V"
              onSelect={() => {
                setContextMenu(null);
                void pasteLocalFiles('link');
              }}
            >
              粘贴并连接
            </MenuItem>
            <MenuSeparator />
            <MenuItem
              icon={<Note16Regular className="w-4 h-4" />}
              onSelect={() => {
                const pt = contextMenu.worldPt;
                setContextMenu(null);
                addNoteNode('warm', pt);
              }}
            >
              添加灵感便签
            </MenuItem>
            <MenuItem
              icon={<SquareHint16Regular className="w-4 h-4" />}
              onSelect={() => {
                const pt = contextMenu.worldPt;
                setContextMenu(null);
                addGroupFrameNode('sand', pt);
              }}
            >
              添加区域分组框
            </MenuItem>
            <MenuItem
              icon={<Color16Regular className="w-4 h-4" />}
              onSelect={() => {
                const pt = contextMenu.worldPt;
                setContextMenu(null);
                addPaletteStripNode(pt);
              }}
            >
              添加全板色卡条
            </MenuItem>
          </div>
        )}
      </ContextMenu>

      {/* Connector Label Editor Popover */}
      <Popover
        open={editingConnector !== null}
        onOpenChange={(open) => {
          if (!open) setEditingConnector(null);
        }}
        anchorPoint={editingConnector ? { x: editingConnector.x, y: editingConnector.y } : null}
        className="w-[248px] p-3"
      >
        {editingConnector && (
          <div className="flex flex-col gap-2.5 text-[12px]">
            <div className="font-semibold text-[var(--text-primary)]">连线标签</div>
            <input
              type="text"
              autoFocus
              value={editingConnector.draft}
              placeholder="输入说明文字（如：色彩呼应、材质参考）"
              onChange={(e) =>
                setEditingConnector((prev) => (prev ? { ...prev, draft: e.target.value } : null))
              }
              onKeyDown={(e) => {
                if (e.key === 'Enter' && !e.nativeEvent.isComposing) {
                  updateConnectorLabel(editingConnector.id, editingConnector.draft);
                  setEditingConnector(null);
                }
              }}
              className="win-input-elevation h-8 px-2.5 rounded-[var(--win-radius-control)] bg-[var(--bg-inspector-field)] text-[12px] text-[var(--text-primary)] outline-none"
            />
            <div className="flex items-center justify-between">
              <Button
                variant="danger"
                size="xs"
                onClick={() => {
                  removeConnector(editingConnector.id);
                  setSelectedConnectorId(null);
                  setEditingConnector(null);
                }}
              >
                删除连线
              </Button>
              <Button
                variant="accent"
                size="xs"
                onClick={() => {
                  updateConnectorLabel(editingConnector.id, editingConnector.draft);
                  setEditingConnector(null);
                }}
              >
                保存
              </Button>
            </div>
          </div>
        )}
      </Popover>

      {/* Non-Destructive Crop Popover for Selected AssetRef */}
      {selectedSingleNode && 'assetRef' in selectedSingleNode.kind && (
        <Popover
          open={cropOpen}
          onOpenChange={(open) => {
            if (!open) commitCropDraft();
            setCropOpen(open);
          }}
          anchorEl={cropBtnRef.current}
          placement="top-center"
          className="w-[248px] p-3"
        >
          {(() => {
            const activeCropValue =
              cropDraft?.nodeId === selectedSingleNode.id
                ? cropDraft.crop
                : selectedSingleNode.kind.assetRef.crop;
            const crop: NormalizedCropRect = activeCropValue ?? {
              x: 0,
              y: 0,
              width: 1,
              height: 1,
            };
            const previewCrop = (next: NormalizedCropRect) => {
              const draft = { nodeId: selectedSingleNode.id, crop: next };
              cropDraftRef.current = draft;
              setCropDraft(draft);
            };
            const resetCropImmediately = () => {
              cropDraftRef.current = null;
              setCropDraft(null);
              mutateActiveBoard((doc) => ({
                ...doc,
                nodes: doc.nodes.map((n) =>
                  n.id === selectedSingleNode.id && 'assetRef' in n.kind
                    ? { ...n, kind: { assetRef: { ...n.kind.assetRef, crop: null } } }
                    : n,
                ),
              }));
            };
            return (
              <div
                onPointerUp={commitCropDraft}
                onKeyUp={commitCropDraft}
                className="flex flex-col gap-2 text-[11.5px]"
              >
                <div className="flex items-center justify-between font-semibold text-[var(--text-primary)]">
                  <span>非破坏性局部裁切</span>
                  <button
                    type="button"
                    onClick={resetCropImmediately}
                    className="text-[var(--accent)] hover:underline cursor-pointer"
                  >
                    重置原图
                  </button>
                </div>
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[var(--text-secondary)]">缩放倍率</span>
                  <CharkleSlider
                    min={0.35}
                    max={1}
                    step={0.05}
                    value={crop.width}
                    onChange={(w) => {
                      previewCrop({
                        x: Math.min(1 - w, crop.x),
                        y: Math.min(1 - w, crop.y),
                        width: w,
                        height: w,
                      });
                    }}
                    ariaLabel="缩放倍率"
                    valueText={`${Math.round(crop.width * 100)}%`}
                    variant="standard"
                    size="sm"
                    className="w-28"
                  />
                </div>
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[var(--text-secondary)]">水平偏移</span>
                  <CharkleSlider
                    min={0}
                    max={Math.max(0, 1 - crop.width)}
                    step={0.02}
                    value={crop.x}
                    disabled={1 - crop.width <= 0.001}
                    onChange={(x) => previewCrop({ ...crop, x })}
                    ariaLabel="水平偏移"
                    valueText={`${Math.round(crop.x * 100)}%`}
                    variant="standard"
                    size="sm"
                    className="w-28"
                  />
                </div>
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[var(--text-secondary)]">垂直偏移</span>
                  <CharkleSlider
                    min={0}
                    max={Math.max(0, 1 - crop.height)}
                    step={0.02}
                    value={crop.y}
                    disabled={1 - crop.height <= 0.001}
                    onChange={(y) => previewCrop({ ...crop, y })}
                    ariaLabel="垂直偏移"
                    valueText={`${Math.round(crop.y * 100)}%`}
                    variant="standard"
                    size="sm"
                    className="w-28"
                  />
                </div>
              </div>
            );
          })()}
        </Popover>
      )}

      {/* Multi-Select Align & Distribute Popover */}
      <Popover
        open={alignMenuOpen}
        onOpenChange={setAlignMenuOpen}
        anchorEl={alignBtnRef.current}
        placement="top-center"
        className="w-[214px] p-1.5"
      >
        <div data-testid="selection-align-popover" className="flex flex-col gap-0.5 text-[12px]">
          <div className="px-2 py-1 text-[10.5px] font-semibold text-[var(--text-tertiary)]">
            边缘与居中对齐
          </div>
          <div className="grid grid-cols-3 gap-1 px-1 pb-1">
            {(
              [
                { edge: 'left', label: '左对齐', icon: <AlignLeft16Regular className="w-4 h-4" /> },
                {
                  edge: 'centerX',
                  label: '水平居中',
                  icon: <AlignCenterHorizontal16Regular className="w-4 h-4" />,
                },
                { edge: 'right', label: '右对齐', icon: <AlignRight16Regular className="w-4 h-4" /> },
                { edge: 'top', label: '顶对齐', icon: <AlignTop16Regular className="w-4 h-4" /> },
                {
                  edge: 'centerY',
                  label: '垂直居中',
                  icon: <AlignCenterVertical16Regular className="w-4 h-4" />,
                },
                { edge: 'bottom', label: '底对齐', icon: <AlignBottom16Regular className="w-4 h-4" /> },
              ] as const
            ).map((item) => (
              <button
                key={item.edge}
                type="button"
                aria-label={item.label}
                title={item.label}
                onClick={() => {
                  alignSelectedNodes(item.edge);
                  setAlignMenuOpen(false);
                }}
                className="charkle-pressable h-8 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer"
              >
                {item.icon}
              </button>
            ))}
          </div>
          <div className="h-px bg-[var(--win-stroke-divider)] my-0.5" />
          <div className="px-2 py-1 text-[10.5px] font-semibold text-[var(--text-tertiary)]">
            等距分布（需选 3 项及以上）
          </div>
          <button
            type="button"
            disabled={selectedUnlockedNodes.length < 3}
            onClick={() => {
              distributeSelectedNodes('horizontal');
              setAlignMenuOpen(false);
            }}
            className="h-7 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] disabled:opacity-45 disabled:cursor-not-allowed text-[var(--text-primary)] flex items-center gap-2 cursor-pointer text-left"
          >
            <AlignDistributeLeft16Regular className="w-4 h-4 shrink-0" />
            <span>水平等距分布</span>
          </button>
          <button
            type="button"
            disabled={selectedUnlockedNodes.length < 3}
            onClick={() => {
              distributeSelectedNodes('vertical');
              setAlignMenuOpen(false);
            }}
            className="h-7 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] disabled:opacity-45 disabled:cursor-not-allowed text-[var(--text-primary)] flex items-center gap-2 cursor-pointer text-left"
          >
            <AlignDistributeTop16Regular className="w-4 h-4 shrink-0" />
            <span>垂直等距分布</span>
          </button>
        </div>
      </Popover>

      {/* Layer Order Popover */}
      <Popover
        open={layerMenuOpen}
        onOpenChange={setLayerMenuOpen}
        anchorEl={layerBtnRef.current}
        placement="top-center"
        className="w-[196px] p-1.5"
      >
        <div data-testid="selection-layer-popover" className="flex flex-col gap-0.5 text-[12px]">
          {(
            [
              { action: 'front', label: '移到最前', shortcut: 'Ctrl+Shift+]' },
              { action: 'forward', label: '上移一层', shortcut: 'Ctrl+]' },
              { action: 'backward', label: '下移一层', shortcut: 'Ctrl+[' },
              { action: 'back', label: '移到最后', shortcut: 'Ctrl+Shift+[' },
            ] as const
          ).map((item) => (
            <button
              key={item.action}
              type="button"
              onClick={() => {
                moveSelectedLayer(item.action);
                setLayerMenuOpen(false);
              }}
              className="h-7 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] flex items-center justify-between gap-2 cursor-pointer"
            >
              <span className="inline-flex items-center gap-1.5">
                <LayerDiagonal16Regular className="w-3.5 h-3.5 opacity-80" />
                <span>{item.label}</span>
              </span>
              <span className="text-[10px] charkle-mono text-[var(--text-tertiary)]">
                {item.shortcut}
              </span>
            </button>
          ))}
        </div>
      </Popover>

      {/* Zoom Preset & Grid Popover */}
      <Popover
        open={zoomMenuOpen}
        onOpenChange={setZoomMenuOpen}
        anchorEl={zoomBtnRef.current}
        placement="top-end"
        className="w-[198px] p-1.5"
      >
        <div data-testid="zoom-preset-popover" className="flex flex-col gap-0.5 text-[12px]">
          {[0.25, 0.5, 1, 2].map((preset) => {
            const active = Math.abs(camera.zoom - preset) < 0.02;
            return (
              <button
                key={preset}
                type="button"
                onClick={() => {
                  triggerSmoothCameraUpdate((prev) => ({
                    ...prev,
                    zoom: clampMoodboardZoom(preset),
                  }));
                  setZoomMenuOpen(false);
                }}
                className="h-7 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] flex items-center justify-between cursor-pointer"
              >
                <span className="charkle-tabular">{Math.round(preset * 100)}%</span>
                {active && <Checkmark16Regular className="w-3.5 h-3.5 text-[var(--accent)]" />}
              </button>
            );
          })}
          <div className="h-px bg-[var(--win-stroke-divider)] my-0.5" />
          <button
            type="button"
            onClick={() => {
              fitBoardToScreen();
              setZoomMenuOpen(false);
            }}
            className="h-7 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] flex items-center justify-between cursor-pointer"
          >
            <span>适应全部</span>
            <span className="text-[10px] charkle-mono text-[var(--text-tertiary)]">Shift+1</span>
          </button>
          <button
            type="button"
            disabled={selectedNodeIds.length === 0}
            onClick={() => {
              fitSelectionToScreen();
              setZoomMenuOpen(false);
            }}
            className="h-7 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] disabled:opacity-45 disabled:cursor-not-allowed text-[var(--text-primary)] flex items-center justify-between cursor-pointer"
          >
            <span>适应选区</span>
            <span className="text-[10px] charkle-mono text-[var(--text-tertiary)]">Shift+2</span>
          </button>
          <div className="h-px bg-[var(--win-stroke-divider)] my-0.5" />
          <button
            type="button"
            onClick={() => {
              setShowDotGrid((v) => !v);
              setZoomMenuOpen(false);
            }}
            className="h-7 px-2 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[var(--text-primary)] flex items-center justify-between cursor-pointer"
          >
            <span>显示点阵网格</span>
            {showDotGrid && <Checkmark16Regular className="w-3.5 h-3.5 text-[var(--accent)]" />}
          </button>
        </div>
      </Popover>

      {/* Export Popover */}
      <Popover
        open={exportOpen}
        onOpenChange={setExportOpen}
        anchorEl={exportBtnRef.current}
        placement="bottom-end"
        className="w-[332px] p-3.5"
      >
        <div data-testid="moodboard-export-popover" className="flex flex-col gap-3 text-[12px]">
          <div className="text-[13px] font-semibold text-[var(--text-primary)]">
            导出与交付
          </div>

          <div className="flex items-center justify-between gap-2">
            <span className="text-[var(--text-secondary)] shrink-0">导出格式</span>
            <SegmentedControl<BoardImageFormat>
              value={exportFormat}
              onChange={setExportFormat}
              options={[
                { value: 'png', label: 'PNG' },
                { value: 'jpeg', label: 'JPG' },
                { value: 'pdf', label: 'PDF' },
              ]}
            />
          </div>

          {exportFormat !== 'pdf' && (
            <div className="flex items-center justify-between gap-2">
              <span className="text-[var(--text-secondary)] shrink-0">分辨率</span>
              <SegmentedControl<'1' | '2' | '3'>
                value={exportScale}
                onChange={setExportScale}
                options={[
                  { value: '1', label: '1×' },
                  { value: '2', label: '2×' },
                  { value: '3', label: '3×' },
                ]}
              />
            </div>
          )}

          <div className="flex flex-col gap-1.5">
            <span className="text-[var(--text-secondary)]">画布背景</span>
            <SegmentedControl<BoardExportBackground>
              value={exportBackground}
              onChange={setExportBackground}
              options={
                exportFormat === 'jpeg'
                  ? [
                      { value: 'matchAppearance', label: '跟随外观' },
                      { value: 'light', label: '浅色' },
                      { value: 'dark', label: '深色' },
                    ]
                  : [
                      { value: 'matchAppearance', label: '跟随外观' },
                      { value: 'light', label: '浅色' },
                      { value: 'dark', label: '深色' },
                      { value: 'transparent', label: '透明' },
                    ]
              }
            />
          </div>

          <div className="flex flex-col gap-1.5 text-[var(--text-primary)]">
            <label className="flex items-center justify-between cursor-pointer">
              <span>包含连线与手绘批注</span>
              <input
                type="checkbox"
                checked={exportAnnotations}
                onChange={(e) => setExportAnnotations(e.target.checked)}
                className="accent-[var(--accent)]"
              />
            </label>
            <label className="flex items-center justify-between cursor-pointer">
              <span>包含顶部板内色卡</span>
              <input
                type="checkbox"
                checked={exportPalette}
                onChange={(e) => setExportPalette(e.target.checked)}
                className="accent-[var(--accent)]"
              />
            </label>
            {selectedNodeIds.length > 0 && (
              <label className="flex items-center justify-between cursor-pointer">
                <span>仅导出当前选区（{selectedNodeIds.length} 项）</span>
                <input
                  type="checkbox"
                  data-testid="export-selection-only-checkbox"
                  checked={exportSelectionOnly}
                  onChange={(e) => setExportSelectionOnly(e.target.checked)}
                  className="accent-[var(--accent)]"
                />
              </label>
            )}
          </div>

          <div className="pt-2 border-t border-[var(--win-stroke-divider)] flex flex-col gap-1.5">
            <Button
              variant="standard"
              size="sm"
              loading={exporting}
              data-testid="moodboard-export-primary-btn"
              onClick={() => void handleExportImage()}
              className="w-full justify-center"
            >
              {exportFormat === 'pdf' ? (
                <DocumentPdf16Regular className="w-3.5 h-3.5" />
              ) : (
                <Image16Regular className="w-3.5 h-3.5" />
              )}
              {exportFormat === 'pdf'
                ? exportBackground === 'transparent'
                  ? '导出透明底 PDF'
                  : '导出矢量 PDF'
                : `导出 ${exportScale}× ${exportFormat.toUpperCase()} 图片`}
            </Button>
            <Button
              variant="standard"
              size="sm"
              loading={exporting}
              onClick={() => void handleCopyClipboard()}
              className="w-full justify-center"
            >
              <Clipboard16Regular className="w-3.5 h-3.5" />
              复制高清图到剪贴板
            </Button>
            <Button
              variant="accent"
              size="sm"
              loading={exporting}
              onClick={() => void handleExportFigmaBridge()}
              className="w-full justify-center"
            >
              <ArrowDownload16Regular className="w-3.5 h-3.5" />
              导出 .charkleboard（Figma / FigJam）
            </Button>
            <Button
              variant="standard"
              size="sm"
              loading={exporting}
              data-testid="studio-export-pureref-popover"
              onClick={() => void handleExportPureRef()}
              className="w-full justify-center"
            >
              <ArrowDownload16Regular className="w-3.5 h-3.5" />
              导出 PureRef (.pur)
            </Button>
          </div>
        </div>
      </Popover>

      <MoodboardGeneratorModal
        open={genOpen}
        onClose={() => setGenOpen(false)}
        existingBoard={activeBoard}
      />
    </div>
  );
};
