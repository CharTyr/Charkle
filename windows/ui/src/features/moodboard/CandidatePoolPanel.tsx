import React, { useEffect, useMemo, useState } from 'react';
import {
  Add16Regular,
  AddSquare16Regular,
  ArrowCircleDown16Regular,
  ArrowSwap16Regular,
  ArrowSync16Regular,
  ArrowUp16Regular,
  CheckmarkCircle16Filled,
  ChevronRight16Regular,
  Clipboard16Regular,
  Color16Regular,
  CompassNorthwest16Regular,
  Cube16Regular,
  Dismiss16Regular,
  DocumentPdf16Regular,
  DocumentText16Regular,
  Filmstrip16Regular,
  Globe16Regular,
  Image16Regular,
  ImageMultiple16Regular,
  LayerDiagonal16Regular,
  LockClosed16Regular,
  LockOpen16Regular,
  MusicNote216Regular,
  Note16Regular,
  Open16Regular,
  PuzzlePiece16Regular,
  Search16Regular,
  Share16Regular,
  Sparkle16Regular,
  SquareHint16Regular,
  Stop16Regular,
  Warning16Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import {
  isAlphaCapableMediaAsset,
  isInlineDocumentCardAsset,
  resolveDocumentFormatVisual,
} from '../gallery/documentCardPreview';
import { isLightHex, Tooltip, useResolvedIsDark } from '../../design-system';
import {
  useCoordinatorStore,
  useLibraryStore,
  useMoodboardStore,
} from '../../stores';
import type {
  AssetRecord,
  BoardImageFormat,
  MoodboardExportOptions,
  ScoredAsset,
} from '../../types/domain';
import { beginPointerDrag, wasRecentPointerDrag } from '../dnd/PointerDragContext';
import { groupMembers } from './boardCommands';
import { sanitizeExportFileName } from './editorial';

export const CANDIDATE_DRAG_MIME = 'application/x-charkle-candidate-asset-id';

function withCacheBust(url: string, updatedAt: number | string | undefined): string {
  if (!url || url.startsWith('data:') || url.startsWith('blob:') || updatedAt === undefined) {
    return url;
  }
  const sep = url.includes('?') ? '&' : '?';
  return `${url}${sep}v=${encodeURIComponent(String(updatedAt))}`;
}

function renderTileFallbackIcon(kind: AssetRecord['mediaKind'], size = 16) {
  const style = { width: size, height: size };
  switch (kind) {
    case 'video':
    case 'animatedImage':
      return <Filmstrip16Regular style={style} />;
    case 'audio':
      return <MusicNote216Regular style={style} />;
    case 'document':
      return <DocumentText16Regular style={style} />;
    case 'webBookmark':
      return <Globe16Regular style={style} />;
    case 'model3D':
      return <Cube16Regular style={style} />;
    default:
      return <Image16Regular style={style} />;
  }
}

const CandidateTileMedia: React.FC<{ asset: AssetRecord; compact?: boolean }> = ({
  asset,
  compact = false,
}) => {
  const transport = getTransport();
  const isSwatch = asset.fileName.toLowerCase().endsWith('.swatch');
  const isInlineDoc = isInlineDocumentCardAsset(asset);
  const isAlphaCapable = isAlphaCapableMediaAsset(asset);
  const thumbUrl =
    isSwatch || isInlineDoc
      ? ''
      : withCacheBust(transport.thumbnailUrl(asset.id, 'grid520'), asset.updatedAt);
  const [imgFailed, setImgFailed] = useState(false);

  useEffect(() => {
    setImgFailed(false);
  }, [thumbUrl]);

  const primaryHex = asset.dominantColors?.[0]?.hex?.trim() || null;
  const secondaryHex = asset.dominantColors?.[1]?.hex?.trim() || null;
  const swatchHex = (primaryHex || '#64748B').toUpperCase();
  const swatchLight = isLightHex(swatchHex);
  const displayTitle = asset.title || asset.fileName || '未命名素材';

  const backdropStyle: React.CSSProperties = isSwatch
    ? { backgroundColor: swatchHex }
    : isAlphaCapable || isInlineDoc
      ? {}
      : primaryHex && secondaryHex
        ? { backgroundImage: `linear-gradient(135deg, ${primaryHex}3D 0%, ${secondaryHex}2B 100%)` }
        : primaryHex
          ? { backgroundColor: `${primaryHex}30` }
          : {};

  return (
    <div
      style={backdropStyle}
      className={[
        'relative w-full h-full',
        isAlphaCapable ? 'charkle-alpha-stage' : 'bg-[var(--bg-elevated)]',
      ].join(' ')}
    >
      {isSwatch ? (
        <div className="w-full h-full flex items-center justify-center px-1">
          <span
            style={{ color: swatchLight ? 'rgba(0,0,0,0.78)' : 'rgba(255,255,255,0.92)' }}
            className={compact ? 'text-[9.5px] font-semibold charkle-mono' : 'text-[10.5px] font-semibold charkle-mono'}
          >
            {swatchHex}
          </span>
        </div>
      ) : isInlineDoc ? (
        (() => {
          const docStyle = resolveDocumentFormatVisual(asset);
          return (
            <div className="charkle-doc-card w-full h-full flex flex-col overflow-hidden text-left">
              <div
                aria-hidden="true"
                className="h-[2.5px] w-full shrink-0"
                style={{ backgroundColor: docStyle.accentColor }}
              />
              <div className="flex-1 min-h-0 px-2 py-1.5 flex flex-col justify-between gap-1">
                <span
                  className="text-[9px] font-bold charkle-mono leading-none truncate"
                  style={{ color: docStyle.accentColor }}
                >
                  {docStyle.ext}
                </span>
                <span className="text-[10px] font-medium text-[var(--text-primary)] line-clamp-2 leading-tight">
                  {displayTitle}
                </span>
              </div>
            </div>
          );
        })()
      ) : !imgFailed && thumbUrl ? (
        <img
          src={thumbUrl}
          alt={displayTitle}
          loading="lazy"
          draggable={false}
          onError={() => setImgFailed(true)}
          className="w-full h-full object-cover charkle-media-zoom"
        />
      ) : (
        <div
          className={[
            'w-full h-full flex items-center justify-center px-1.5 text-[var(--text-secondary)]',
            compact ? 'pb-2.5' : 'pb-3',
          ].join(' ')}
        >
          {renderTileFallbackIcon(asset.mediaKind, compact ? 15 : 18)}
        </div>
      )}
    </div>
  );
};

export interface CandidatePoolPanelProps {
  onAddAsset?: (asset: AssetRecord) => void;
  onExportFigmaBundle?: () => void;
  onExportPureRef?: () => void;
  onCopyBoardImage?: () => void;
  onSaveBoardImage?: (format: BoardImageFormat) => void;
  onCopyHex?: (hex: string) => void;
  onSearchByColorHex?: (hex: string) => void;
  onRevealAsset?: (assetId: string) => void;
  exporting?: boolean;
}

const SectionCard: React.FC<{
  title: string;
  icon: React.ReactNode;
  trailing?: React.ReactNode;
  children: React.ReactNode;
}> = ({ title, icon, trailing, children }) => (
  <section className="charkle-inspector-card rounded-[var(--win-radius-card)] border border-[var(--win-stroke-card)] p-3 flex flex-col gap-2.5">
    <div className="flex items-center justify-between gap-2">
      <div className="flex items-center gap-1.5 min-w-0">
        <span className="shrink-0 text-[var(--text-secondary)]">{icon}</span>
        <h3 className="text-[11.5px] font-semibold text-[var(--text-primary)] truncate">
          {title}
        </h3>
      </div>
      {trailing && <div className="shrink-0">{trailing}</div>}
    </div>
    {children}
  </section>
);

/**
 * Moodboard Inspector Right Rail matching macOS `InspectorView.moodboardRightRail` 1:1:
 * 0. Selection-Aware Compact Card (<= 140px, 0ms toggle)
 * 1. Board Identity + Active Board & Offline Pin controls
 * 2. In-Canvas AI Curator Assistant (with 3 quick chips, stop button, & Undo support)
 * 3. Candidate Swap Pool (click-to-swap & drag-to-canvas)
 * 4. Harmonious Board Palette + Re-extract
 * 5. Quick Add from Library Search
 * 6. Export & Delivery (.charkleboard / .pur / Copy 2x / Save PNG / Save JPG / Save PDF)
 */
export const CandidatePoolPanel: React.FC<CandidatePoolPanelProps> = ({
  onAddAsset,
  onExportFigmaBundle,
  onExportPureRef,
  onCopyBoardImage,
  onSaveBoardImage,
  onCopyHex,
  onSearchByColorHex,
  onRevealAsset,
  exporting: externalExporting = false,
}) => {
  const activeMoodboardId = useCoordinatorStore((s) => s.activeMoodboardId);
  const setActiveMoodboardId = useCoordinatorStore((s) => s.setActiveMoodboardId);
  const openSettings = useCoordinatorStore((s) => s.openSettings);
  const openQuickLook = useCoordinatorStore((s) => s.openQuickLook);
  const setDestination = useCoordinatorStore((s) => s.setDestination);
  const setVisualFilterBarOpen = useCoordinatorStore((s) => s.setVisualFilterBarOpen);
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const allLibraryAssets = useLibraryStore((s) => s.allAssets);
  const filteredLibraryAssets = useLibraryStore((s) => s.assets);
  const libraryBootstrapped = useLibraryStore((s) => s.bootstrapped);
  const libraryAssets = allLibraryAssets.length > 0 ? allLibraryAssets : filteredLibraryAssets;
  const setCriteria = useLibraryStore((s) => s.setCriteria);
  const openAssetsWithDefaultApp = useLibraryStore((s) => s.openAssetsWithDefaultApp);

  const activeBoard = useMoodboardStore((s) => s.activeBoard);
  const selectedNodeIds = useMoodboardStore((s) => s.selectedNodeIds);
  const swappingNodeId = useMoodboardStore((s) => s.swappingNodeId);
  const setSwappingNodeId = useMoodboardStore((s) => s.setSwappingNodeId);
  const candidatePool = useMoodboardStore((s) => s.candidatePool);
  const isRefiningActiveBoard = useMoodboardStore((s) => s.isRefiningActiveBoard);
  const activeBoardAgentTrace = useMoodboardStore((s) => s.activeBoardAgentTrace);
  const activeBoardLastSummary = useMoodboardStore((s) => s.activeBoardLastSummary);
  const lastError = useMoodboardStore((s) => s.lastError);
  const historyPast = useMoodboardStore((s) => s.historyPast);
  const undo = useMoodboardStore((s) => s.undo);
  const mutateActiveBoard = useMoodboardStore((s) => s.mutateActiveBoard);
  const setBoardPinnedOffline = useMoodboardStore((s) => s.setBoardPinnedOffline);
  const swapNodeAsset = useMoodboardStore((s) => s.swapNodeAsset);
  const syncBoardPalette = useMoodboardStore((s) => s.syncBoardPalette);
  const addAssetNodeAt = useMoodboardStore((s) => s.addAssetNodeAt);
  const refineActiveBoard = useMoodboardStore((s) => s.refineActiveBoard);
  const cancelRefinement = useMoodboardStore((s) => s.cancelRefinement);

  const isDark = useResolvedIsDark();
  const transport = getTransport();

  const [titleDraft, setTitleDraft] = useState(activeBoard?.title ?? '');
  const [subtitleDraft, setSubtitleDraft] = useState(activeBoard?.subtitle ?? '');
  const [refineText, setRefineText] = useState('');
  const [showTrace, setShowTrace] = useState(false);
  const [quickAddQuery, setQuickAddQuery] = useState('');
  const [localExporting, setLocalExporting] = useState(false);

  const isExporting = externalExporting || localExporting;

  useEffect(() => {
    setTitleDraft(activeBoard?.title ?? '');
    setSubtitleDraft(activeBoard?.subtitle ?? '');
  }, [activeBoard?.id, activeBoard?.title, activeBoard?.subtitle]);

  useEffect(() => {
    setRefineText('');
    setShowTrace(false);
  }, [activeBoard?.id]);

  const assetsById = useMemo(
    () => new Map<string, AssetRecord>(libraryAssets.map((a) => [a.id, a])),
    [libraryAssets],
  );

  const safeNodes = useMemo(
    () => (Array.isArray(activeBoard?.nodes) ? activeBoard.nodes : []),
    [activeBoard?.nodes],
  );

  const onBoardAssetIds = useMemo(() => {
    const set = new Set<string>();
    for (const n of safeNodes) {
      if ('assetRef' in n.kind && n.kind.assetRef.assetID) {
        set.add(n.kind.assetRef.assetID);
      }
    }
    return set;
  }, [safeNodes]);

  const selectedNodes = useMemo(() => {
    if (selectedNodeIds.length === 0) return [];
    const idSet = new Set(selectedNodeIds);
    return safeNodes.filter((n) => idSet.has(n.id));
  }, [safeNodes, selectedNodeIds]);

  const selectedAssetNodeId = useMemo(() => {
    if (selectedNodeIds.length !== 1) return null;
    const node = safeNodes.find((n) => n.id === selectedNodeIds[0]);
    return node && 'assetRef' in node.kind ? node.id : null;
  }, [safeNodes, selectedNodeIds]);

  const effectiveSwapNodeId = swappingNodeId ?? selectedAssetNodeId;

  const displayedCandidates = useMemo<ScoredAsset[]>(() => {
    if (!activeBoard) return [];
    if (Array.isArray(candidatePool) && candidatePool.length > 0) {
      const fresh = candidatePool
        .filter((c) => {
          if (!c?.asset || onBoardAssetIds.has(c.asset.id)) return false;
          if (assetsById.size > 0) {
            const live = assetsById.get(c.asset.id);
            if (!live || live.isTrashed) return false;
          }
          return !c.asset.isTrashed;
        })
        .map((c) => {
          const live = assetsById.get(c.asset.id);
          return live ? { ...c, asset: live } : c;
        });
      if (fresh.length > 0) return fresh.slice(0, 24);
    }

    const candIds = Array.isArray(activeBoard.candidateAssetIDs)
      ? activeBoard.candidateAssetIDs
      : [];
    const fromIds = candIds
      .filter((id) => !onBoardAssetIds.has(id))
      .map((id) => assetsById.get(id))
      .filter((a): a is AssetRecord => Boolean(a && !a.isTrashed))
      .map((asset) => ({ asset, score: 0.78, matchReasons: ['策展备选'] }));

    if (fromIds.length > 0) return fromIds.slice(0, 24);

    return libraryAssets
      .filter((a) => !a.isTrashed && !onBoardAssetIds.has(a.id))
      .slice(0, 24)
      .map((asset) => ({ asset, score: 0.65, matchReasons: ['素材库推荐'] }));
  }, [activeBoard, candidatePool, libraryAssets, assetsById, onBoardAssetIds]);

  const quickAddResults = useMemo(() => {
    const q = quickAddQuery.trim().toLowerCase();
    return libraryAssets
      .filter((a) => {
        if (a.isTrashed || onBoardAssetIds.has(a.id)) return false;
        if (!q) return true;
        if (a.title.toLowerCase().includes(q)) return true;
        if (a.fileName.toLowerCase().includes(q)) return true;
        if (a.sourceDomain?.toLowerCase().includes(q)) return true;
        if (a.tags.some((t) => t.toLowerCase().includes(q))) return true;
        return false;
      })
      .slice(0, 9);
  }, [libraryAssets, onBoardAssetIds, quickAddQuery]);

  if (!activeBoard) return null;

  const extractedPalette = Array.isArray(activeBoard.extractedPalette)
    ? activeBoard.extractedPalette
    : [];
  const isActiveBoard = activeMoodboardId === activeBoard.id;

  const commitIdentity = () => {
    const nextTitle = titleDraft.trim() || activeBoard.title;
    const nextSubtitle = subtitleDraft.trim();
    if (nextTitle !== activeBoard.title || nextSubtitle !== activeBoard.subtitle) {
      mutateActiveBoard(
        (doc) => ({ ...doc, title: nextTitle, subtitle: nextSubtitle }),
        { immediateSave: true, actionName: '编辑标题', coalescingKey: 'boardHeader' },
      );
    }
  };

  const runRefinement = async (instruction: string) => {
    const trimmed = instruction.trim();
    if (!trimmed || isRefiningActiveBoard) return;
    setRefineText('');
    try {
      await refineActiveBoard(trimmed, assetsById);
    } catch {
      // handled with toast in store
    }
  };

  const handleCopyHex = (hex: string) => {
    const upper = hex.toUpperCase();
    if (onCopyHex) {
      onCopyHex(upper);
      return;
    }
    void navigator.clipboard?.writeText(upper).catch(() => {});
    pushToast({ message: `已复制色值 ${upper}`, tone: 'info', durationMs: 2000 });
  };

  const handleSearchColor = (hex: string) => {
    const upper = hex.toUpperCase();
    if (onSearchByColorHex) {
      onSearchByColorHex(upper);
      return;
    }
    const boardId = activeBoard.id;
    setDestination({ type: 'allItems' });
    setVisualFilterBarOpen(true);
    void setCriteria({ selectedColorHex: upper }, { type: 'allItems' });
    pushToast({
      message: `已按色值 ${upper} 筛选素材库`,
      tone: 'info',
      actionLabel: '返回情绪板',
      durationMs: 5500,
      onAction: () => setDestination({ type: 'moodboard', id: boardId }),
    });
  };

  const handleAddAssetToCanvas = (asset: AssetRecord) => {
    if (onAddAsset) {
      onAddAsset(asset);
    } else {
      addAssetNodeAt(asset.id, undefined, asset, assetsById);
    }
  };

  const hasExportableContent =
    safeNodes.length > 0 ||
    (Array.isArray(activeBoard.inkStrokes) && activeBoard.inkStrokes.length > 0);

  const fallbackOptions = (format: BoardImageFormat): MoodboardExportOptions => ({
    scale: format === 'pdf' ? 1 : 2,
    format,
    includeAnnotations: true,
    includePaletteStrip: true,
    darkAppearance: isDark,
    background: 'matchAppearance',
    containerWidth: 1120,
  });

  const triggerExportFigma = async () => {
    if (isExporting) return;
    if (onExportFigmaBundle) {
      onExportFigmaBundle();
      return;
    }
    if (!hasExportableContent) {
      pushToast({ message: '当前画布暂无可导出的素材或批注', tone: 'info', durationMs: 2400 });
      return;
    }
    setLocalExporting(true);
    try {
      const stem = sanitizeExportFileName(activeBoard.title);
      const dest = await transport.saveFileDialog(`${stem}.charkleboard`, [
        { name: 'Charkle Figma Bridge', extensions: ['charkleboard'] },
      ]);
      if (!dest) return;
      const report = await transport.exportBoardFigmaBridge(
        activeBoard,
        fallbackOptions('png'),
        dest,
      );
      pushToast({
        message: `已导出 .charkleboard（${report.objectCount} 个图层）`,
        tone: 'success',
        durationMs: 4200,
      });
    } catch (err) {
      pushToast({
        message: `导出失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setLocalExporting(false);
    }
  };

  const triggerExportPureRef = async () => {
    if (isExporting) return;
    if (onExportPureRef) {
      onExportPureRef();
      return;
    }
    if (!hasExportableContent) {
      pushToast({ message: '当前画布暂无可导出的素材或便签', tone: 'info', durationMs: 2400 });
      return;
    }
    setLocalExporting(true);
    try {
      const stem = sanitizeExportFileName(activeBoard.title);
      const dest = await transport.saveFileDialog(`${stem}.pur`, [
        { name: 'PureRef 场景 (.pur)', extensions: ['pur'] },
      ]);
      if (!dest) return;
      const report = await transport.exportMoodboardToPureRef(activeBoard, dest);
      pushToast({
        message: `已导出 PureRef 场景（${report.imageCount} 张图 / ${report.noteCount} 条便签）`,
        tone: 'success',
        durationMs: 4200,
      });
    } catch (err) {
      pushToast({
        message: `导出 PureRef (.pur) 失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setLocalExporting(false);
    }
  };

  const triggerCopyImage = async () => {
    if (isExporting) return;
    if (onCopyBoardImage) {
      onCopyBoardImage();
      return;
    }
    if (!hasExportableContent) {
      pushToast({ message: '当前画布暂无可导出的素材或批注', tone: 'info', durationMs: 2400 });
      return;
    }
    setLocalExporting(true);
    try {
      await transport.copyBoardImageToClipboard(activeBoard, fallbackOptions('png'));
      pushToast({
        message: '已复制高清情绪板到剪贴板，可直接 Ctrl+V 粘贴',
        tone: 'success',
      });
    } catch (err) {
      pushToast({
        message: `复制失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setLocalExporting(false);
    }
  };

  const triggerSaveImage = async (format: BoardImageFormat) => {
    if (isExporting) return;
    if (onSaveBoardImage) {
      onSaveBoardImage(format);
      return;
    }
    if (!hasExportableContent) {
      pushToast({ message: '当前画布暂无可导出的素材或批注', tone: 'info', durationMs: 2400 });
      return;
    }
    setLocalExporting(true);
    try {
      const ext = format === 'png' ? 'png' : format === 'pdf' ? 'pdf' : 'jpg';
      const stem = sanitizeExportFileName(activeBoard.title);
      const dest = await transport.saveFileDialog(`${stem}.${ext}`, [
        { name: format.toUpperCase(), extensions: [ext] },
      ]);
      if (!dest) return;
      const report = await transport.exportBoardFile(activeBoard, fallbackOptions(format), dest);
      const kb = Math.max(1, Math.round(report.byteLength / 1024));
      pushToast({
        message:
          format === 'pdf'
            ? `已保存矢量 PDF（${kb} KB）`
            : `已保存 ${report.effectiveScale.toFixed(report.wasDownscaled ? 1 : 0)}× ${format.toUpperCase()}（${kb} KB）`,
        tone: 'success',
      });
    } catch (err) {
      pushToast({
        message: `保存失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setLocalExporting(false);
    }
  };

  const toggleNodeLocked = (nodeId: string, currentlyLocked: boolean) => {
    mutateActiveBoard(
      (doc) => ({
        ...doc,
        nodes: doc.nodes.map((n) => (n.id === nodeId ? { ...n, isLocked: !currentlyLocked } : n)),
      }),
      { recordUndo: true, immediateSave: true, actionName: currentlyLocked ? '解锁节点' : '锁定节点' },
    );
  };

  const latestStep =
    activeBoardAgentTrace.length > 0
      ? activeBoardAgentTrace[activeBoardAgentTrace.length - 1]
      : null;

  return (
    <aside
      data-testid="candidate-pool-panel"
      aria-label="情绪板检查器"
      className="charkle-inspector-surface w-[300px] shrink-0 h-full border-l border-[var(--win-stroke-divider)] flex flex-col overflow-hidden select-none"
    >
      <div className="flex-1 min-h-0 overflow-y-auto charkle-scroll p-3 flex flex-col gap-2.5">
        {/* Card 0: Selection-Aware Compact Inspector Card (<= 140px, 0ms toggle) */}
        {selectedNodes.length > 0 && (() => {
          if (selectedNodes.length === 1) {
            const node = selectedNodes[0];
            if ('assetRef' in node.kind) {
              const assetId = node.kind.assetRef.assetID;
              const asset = assetsById.get(assetId);
              const isMissing = libraryBootstrapped && !asset;
              const ext = asset?.fileName?.includes('.')
                ? asset.fileName.split('.').pop()?.toUpperCase() ?? ''
                : '';
              const dimText =
                asset && asset.pixelWidth > 0 && asset.pixelHeight > 0
                  ? `${asset.pixelWidth} × ${asset.pixelHeight}${ext ? ` ${ext}` : ''}`
                  : ext || '素材';
              return (
                <section
                  data-testid="moodboard-selection-inspector"
                  className="charkle-inspector-card max-h-[140px] rounded-[var(--win-radius-card)] border border-[var(--accent-ring)] bg-[var(--accent-soft)]/25 p-2.5 flex flex-col gap-2 overflow-hidden"
                >
                  {isMissing ? (
                    <div className="text-[11.5px] text-[var(--text-secondary)] leading-snug">
                      原素材已从素材库移除，可按 Delete 从画布移除此占位卡片。
                    </div>
                  ) : (
                    <>
                      <div className="flex items-start gap-2 min-w-0">
                        <button
                          type="button"
                          aria-label="快速预览当前素材"
                          onClick={() => openQuickLook(assetId, null)}
                          className="h-[52px] w-[52px] shrink-0 rounded-[var(--win-radius-control)] overflow-hidden border border-[var(--win-stroke-card)] bg-[var(--bg-elevated)] cursor-pointer"
                        >
                          {asset ? (
                            <CandidateTileMedia asset={asset} compact />
                          ) : (
                            <div className="w-full h-full flex items-center justify-center text-[var(--text-tertiary)]">
                              <Image16Regular className="w-4 h-4" />
                            </div>
                          )}
                        </button>
                        <div className="flex-1 min-w-0 flex flex-col gap-0.5">
                          <div className="text-[12px] font-semibold text-[var(--text-primary)] truncate">
                            {asset?.title || asset?.fileName || '素材'}
                          </div>
                          <div className="text-[10.5px] charkle-mono text-[var(--text-secondary)] truncate">
                            {dimText}
                          </div>
                          {asset && asset.tags.length > 0 && (
                            <div className="flex items-center gap-1 pt-0.5 overflow-hidden">
                              {asset.tags.slice(0, 3).map((tag) => (
                                <button
                                  key={tag}
                                  type="button"
                                  onClick={() => {
                                    void navigator.clipboard?.writeText(tag).catch(() => {});
                                    pushToast({
                                      message: `已复制标签「${tag}」`,
                                      tone: 'info',
                                      durationMs: 1600,
                                    });
                                  }}
                                  className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] text-[9.5px] text-[var(--text-secondary)] hover:text-[var(--text-primary)] truncate max-w-[76px] cursor-pointer"
                                >
                                  #{tag}
                                </button>
                              ))}
                            </div>
                          )}
                        </div>
                      </div>
                      <div className="flex items-center gap-1.5">
                        {onRevealAsset && (
                          <button
                            type="button"
                            onClick={() => onRevealAsset(assetId)}
                            className="charkle-pressable win-control-elevation flex-1 h-6.5 px-2 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[10.5px] font-medium text-[var(--text-primary)] inline-flex items-center justify-center gap-1 cursor-pointer"
                          >
                            <CompassNorthwest16Regular className="w-3 h-3 shrink-0" />
                            <span className="truncate">在素材库定位</span>
                          </button>
                        )}
                        <button
                          type="button"
                          onClick={() =>
                            void openAssetsWithDefaultApp([assetId], { preferStackPrimary: true })
                          }
                          className="charkle-pressable win-control-elevation flex-1 h-6.5 px-2 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[10.5px] font-medium text-[var(--text-primary)] inline-flex items-center justify-center gap-1 cursor-pointer"
                        >
                          <Open16Regular className="w-3 h-3 shrink-0" />
                          <span className="truncate">默认应用打开</span>
                        </button>
                      </div>
                    </>
                  )}
                </section>
              );
            }

            if ('note' in node.kind) {
              const note = node.kind.note;
              const snippet = note.text.replace(/\s+/g, ' ').trim();
              return (
                <section
                  data-testid="moodboard-selection-inspector"
                  className="charkle-inspector-card max-h-[140px] rounded-[var(--win-radius-card)] border border-[var(--accent-ring)] bg-[var(--accent-soft)]/25 p-2.5 flex flex-col gap-1.5 overflow-hidden"
                >
                  <div className="flex items-center justify-between gap-2">
                    <div className="flex items-center gap-1.5 min-w-0">
                      <Note16Regular className="w-3.5 h-3.5 text-[var(--accent)] shrink-0" />
                      <span className="text-[12px] font-semibold text-[var(--text-primary)] truncate">
                        {note.title?.trim() || '画布便签'}
                      </span>
                    </div>
                    <button
                      type="button"
                      onClick={() => toggleNodeLocked(node.id, node.isLocked)}
                      className="charkle-pressable win-control-elevation h-6 px-2 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[10.5px] font-medium text-[var(--text-primary)] inline-flex items-center gap-1 shrink-0 cursor-pointer"
                    >
                      {node.isLocked ? (
                        <LockOpen16Regular className="w-3 h-3" />
                      ) : (
                        <LockClosed16Regular className="w-3 h-3" />
                      )}
                      <span>{node.isLocked ? '解锁' : '锁定'}</span>
                    </button>
                  </div>
                  <div className="text-[11px] text-[var(--text-secondary)] truncate">
                    {snippet || '双击画布便签即可进入屏幕空间编辑'}
                  </div>
                </section>
              );
            }

            if ('groupFrame' in node.kind) {
              const group = node.kind.groupFrame;
              const memberCount = groupMembers(node, activeBoard.nodes, true).length;
              return (
                <section
                  data-testid="moodboard-selection-inspector"
                  className="charkle-inspector-card max-h-[140px] rounded-[var(--win-radius-card)] border border-[var(--accent-ring)] bg-[var(--accent-soft)]/25 p-2.5 flex flex-col gap-1.5 overflow-hidden"
                >
                  <div className="flex items-center justify-between gap-2">
                    <div className="flex items-center gap-1.5 min-w-0">
                      <SquareHint16Regular className="w-3.5 h-3.5 text-[var(--accent)] shrink-0" />
                      <span className="text-[12px] font-semibold text-[var(--text-primary)] truncate">
                        {group.title.trim() || '分组框'}
                      </span>
                    </div>
                    <button
                      type="button"
                      onClick={() => toggleNodeLocked(node.id, node.isLocked)}
                      className="charkle-pressable win-control-elevation h-6 px-2 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[10.5px] font-medium text-[var(--text-primary)] inline-flex items-center gap-1 shrink-0 cursor-pointer"
                    >
                      {node.isLocked ? (
                        <LockOpen16Regular className="w-3 h-3" />
                      ) : (
                        <LockClosed16Regular className="w-3 h-3" />
                      )}
                      <span>{node.isLocked ? '解锁' : '锁定'}</span>
                    </button>
                  </div>
                  <div className="text-[11px] text-[var(--text-secondary)]">
                    包含 {memberCount} 项内容
                  </div>
                </section>
              );
            }

            const pal = node.kind.paletteStrip;
            const colorCount =
              pal.autoSyncWithBoard && extractedPalette.length > 0
                ? extractedPalette.length
                : pal.colors.length;
            return (
              <section
                data-testid="moodboard-selection-inspector"
                className="charkle-inspector-card max-h-[140px] rounded-[var(--win-radius-card)] border border-[var(--accent-ring)] bg-[var(--accent-soft)]/25 p-2.5 flex flex-col gap-1.5 overflow-hidden"
              >
                <div className="flex items-center justify-between gap-2">
                  <div className="flex items-center gap-1.5 min-w-0">
                    <Color16Regular className="w-3.5 h-3.5 text-[var(--accent)] shrink-0" />
                    <span className="text-[12px] font-semibold text-[var(--text-primary)] truncate">
                      色卡条
                    </span>
                  </div>
                  <button
                    type="button"
                    onClick={() => toggleNodeLocked(node.id, node.isLocked)}
                    className="charkle-pressable win-control-elevation h-6 px-2 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[10.5px] font-medium text-[var(--text-primary)] inline-flex items-center gap-1 shrink-0 cursor-pointer"
                  >
                    {node.isLocked ? (
                      <LockOpen16Regular className="w-3 h-3" />
                    ) : (
                      <LockClosed16Regular className="w-3 h-3" />
                    )}
                    <span>{node.isLocked ? '解锁' : '锁定'}</span>
                  </button>
                </div>
                <div className="text-[11px] text-[var(--text-secondary)]">
                  {colorCount} 组色彩（{pal.autoSyncWithBoard ? '同步全板' : '固定色值'}）
                </div>
              </section>
            );
          }

          let assetCount = 0;
          let noteCount = 0;
          let groupCount = 0;
          let paletteCount = 0;
          for (const n of selectedNodes) {
            if ('assetRef' in n.kind) assetCount += 1;
            else if ('note' in n.kind) noteCount += 1;
            else if ('groupFrame' in n.kind) groupCount += 1;
            else paletteCount += 1;
          }
          const parts: string[] = [];
          if (assetCount > 0) parts.push(`${assetCount} 张图片`);
          if (noteCount > 0) parts.push(`${noteCount} 张便签`);
          if (groupCount > 0) parts.push(`${groupCount} 个分组`);
          if (paletteCount > 0) parts.push(`${paletteCount} 条色卡`);
          return (
            <section
              data-testid="moodboard-selection-inspector"
              className="charkle-inspector-card max-h-[140px] rounded-[var(--win-radius-card)] border border-[var(--accent-ring)] bg-[var(--accent-soft)]/25 p-2.5 flex flex-col gap-1 overflow-hidden"
            >
              <div className="text-[12px] font-semibold text-[var(--text-primary)] leading-snug">
                已选 {selectedNodes.length} 项{parts.length > 0 ? `（${parts.join('、')}）` : ''}
              </div>
              <div className="text-[10.5px] text-[var(--text-secondary)] leading-relaxed">
                可在画布底部栏对齐分布，或按 Ctrl+G 编组、Ctrl+L 锁定
              </div>
            </section>
          );
        })()}

        {/* Card 1: Board Identity & Status Controls */}
        <section className="charkle-inspector-card rounded-[var(--win-radius-card)] border border-[var(--win-stroke-card)] p-3 flex flex-col gap-2">
          <input
            type="text"
            value={titleDraft}
            aria-label="情绪板名称"
            placeholder="情绪板名称"
            onChange={(e) => setTitleDraft(e.target.value)}
            onBlur={commitIdentity}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && !e.nativeEvent.isComposing) {
                e.currentTarget.blur();
              }
            }}
            className="w-full bg-transparent text-[14.5px] font-semibold text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none"
          />
          <input
            type="text"
            value={subtitleDraft}
            aria-label="氛围备注"
            placeholder="补充创作 Brief 或氛围备注…"
            onChange={(e) => setSubtitleDraft(e.target.value)}
            onBlur={commitIdentity}
            onKeyDown={(e) => {
              if (e.key === 'Enter' && !e.nativeEvent.isComposing) {
                e.currentTarget.blur();
              }
            }}
            className="w-full bg-transparent text-[11.5px] text-[var(--text-secondary)] placeholder:text-[var(--text-tertiary)] outline-none"
          />

          <div className="h-px bg-[var(--win-stroke-divider)] my-0.5" />

          <div className="flex items-center gap-1.5 flex-wrap">
            <button
              type="button"
              onClick={() => {
                setActiveMoodboardId(activeBoard.id);
                pushToast({ message: '已设为当前活跃情绪板', tone: 'success', durationMs: 2200 });
              }}
              className="charkle-pressable win-control-elevation h-6.5 px-2.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] inline-flex items-center gap-1.5 text-[10.5px] font-medium text-[var(--text-primary)] cursor-pointer"
            >
              <span
                className={[
                  'h-1.5 w-1.5 rounded-full',
                  isActiveBoard ? 'bg-[var(--success)]' : 'bg-[var(--text-tertiary)]/50',
                ].join(' ')}
              />
              <span>{isActiveBoard ? '当前活跃板' : '设为活跃板'}</span>
            </button>

            <Tooltip
              content={
                activeBoard.pinnedOffline
                  ? '整板素材已始终保留在本机，离线可用'
                  : '始终将此情绪板引用的素材保留在本机'
              }
              side="top"
            >
              <button
                type="button"
                onClick={() => void setBoardPinnedOffline(activeBoard.id, !activeBoard.pinnedOffline)}
                className={[
                  'charkle-pressable h-6.5 px-2.5 rounded-[var(--win-radius-control)] border inline-flex items-center gap-1 text-[10.5px] font-medium cursor-pointer',
                  activeBoard.pinnedOffline
                    ? 'bg-[var(--accent-soft)] border-[var(--accent-ring)] text-[var(--accent)]'
                    : 'win-control-elevation bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] border-[var(--win-stroke-control)] text-[var(--text-primary)]',
                ].join(' ')}
              >
                <ArrowCircleDown16Regular className="w-3 h-3" />
                <span>{activeBoard.pinnedOffline ? '已保留本地' : '始终保留本地'}</span>
              </button>
            </Tooltip>
          </div>
        </section>

        {/* Card 2: In-Canvas AI Curator Assistant */}
        <SectionCard
          title="AI 策展助手"
          icon={<Sparkle16Regular className="w-3.5 h-3.5 text-[var(--accent)]" />}
          trailing={
            isRefiningActiveBoard ? (
              <Tooltip content="停止当前精修任务" side="top">
                <button
                  type="button"
                  onClick={() => cancelRefinement()}
                  className="inline-flex items-center gap-1 text-[10.5px] font-medium text-[var(--danger)] hover:underline cursor-pointer"
                >
                  <Stop16Regular className="w-3 h-3" />
                  <span>停止</span>
                </button>
              </Tooltip>
            ) : historyPast.length > 0 ? (
              <Tooltip content="撤销上一步" shortcut="Ctrl+Z" side="top">
                <button
                  type="button"
                  onClick={() => {
                    undo();
                    pushToast({ message: '已撤销上一步画布调整', tone: 'info', durationMs: 2200 });
                  }}
                  className="text-[10.5px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] cursor-pointer"
                >
                  撤销
                </button>
              </Tooltip>
            ) : null
          }
        >
          <form
            onSubmit={(e) => {
              e.preventDefault();
              void runRefinement(refineText);
            }}
            className="flex items-center gap-1.5"
          >
            <input
              type="text"
              value={refineText}
              disabled={isRefiningActiveBoard}
              onChange={(e) => setRefineText(e.target.value)}
              placeholder="输入指令微调当前情绪板…"
              className="win-input-elevation flex-1 min-w-0 h-7 px-2.5 rounded-[var(--win-radius-control)] bg-[var(--bg-inspector-field)] text-[11.5px] text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none disabled:opacity-60"
            />
            <Tooltip content="执行 AI 策展微调" side="top">
              <button
                type="submit"
                disabled={!refineText.trim() || isRefiningActiveBoard}
                aria-label="执行 AI 策展微调"
                className="charkle-pressable h-7 w-7 shrink-0 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] inline-flex items-center justify-center cursor-pointer disabled:opacity-45 disabled:cursor-not-allowed"
              >
                {isRefiningActiveBoard ? (
                  <ArrowSync16Regular className="w-3.5 h-3.5 animate-spin motion-reduce:animate-none" />
                ) : (
                  <ArrowUp16Regular className="w-3.5 h-3.5" />
                )}
              </button>
            </Tooltip>
          </form>

          <div className="grid grid-cols-3 gap-1.5">
            {[
              {
                label: '重新分区编排',
                prompt: '按视觉层次重新划分为清晰分区，突出主视觉并补充简短美术指导批注',
              },
              {
                label: '补充同氛围图',
                prompt: '保留当前核心素材，从素材库补充 4 到 6 张色调与气质一致的高质量参考图',
              },
              {
                label: '精简不协调',
                prompt: '严格审视当前画布，剔除风格、构图或色温不协调的素材，宁缺毋滥',
              },
            ].map((chip) => (
              <button
                key={chip.label}
                type="button"
                disabled={isRefiningActiveBoard}
                onClick={() => void runRefinement(chip.prompt)}
                className="charkle-pressable win-control-elevation h-6.5 px-1.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[10px] font-medium text-[var(--text-primary)] truncate cursor-pointer disabled:opacity-45"
              >
                {chip.label}
              </button>
            ))}
          </div>

          {!isRefiningActiveBoard && lastError && lastError.includes('精修期间') && (
            <div className="px-2 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--warning-soft)] text-[10.5px] text-[var(--text-primary)] leading-snug">
              {lastError}
            </div>
          )}

          {isRefiningActiveBoard && latestStep && (
            <div className="flex items-start gap-2 pt-0.5 text-[10.5px]">
              <ArrowSync16Regular className="w-3 h-3 text-[var(--accent)] animate-spin motion-reduce:animate-none shrink-0 mt-0.5" />
              <div className="min-w-0">
                <div className="font-semibold text-[var(--text-primary)]">{latestStep.title}</div>
                {latestStep.detail && (
                  <div className="text-[var(--text-secondary)] line-clamp-2">{latestStep.detail}</div>
                )}
              </div>
            </div>
          )}

          {!isRefiningActiveBoard && activeBoardLastSummary && (
            <div className="flex flex-col gap-1.5 pt-0.5">
              <p className="text-[10.5px] text-[var(--text-secondary)] leading-relaxed line-clamp-3">
                {activeBoardLastSummary}
              </p>
              {activeBoardAgentTrace.length > 0 && (
                <div className="flex flex-col gap-1">
                  <button
                    type="button"
                    onClick={() => setShowTrace((v) => !v)}
                    className="w-full min-h-[26px] px-2 py-1 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)]/70 hover:bg-[var(--bg-subtle)] flex items-center justify-between text-[10.5px] font-medium text-[var(--text-secondary)] cursor-pointer"
                  >
                    <span>
                      {showTrace
                        ? '收起策展步骤'
                        : `查看策展步骤（${activeBoardAgentTrace.length} 步）`}
                    </span>
                    <ChevronRight16Regular
                      className="w-3 h-3"
                      style={{
                        transform: showTrace ? 'rotate(90deg)' : 'rotate(0deg)',
                        transition: 'transform 160ms var(--ease-out)',
                      }}
                    />
                  </button>
                  {showTrace && (
                    <div className="flex flex-col gap-1 pt-0.5 pl-1">
                      {activeBoardAgentTrace.map((step) => (
                        <div key={step.id} className="flex items-start gap-1.5 text-[10px]">
                          {step.status === 'done' ? (
                            <CheckmarkCircle16Filled className="w-3 h-3 text-[var(--success)] shrink-0 mt-0.5" />
                          ) : step.status === 'warning' ? (
                            <Warning16Regular className="w-3 h-3 text-[var(--warning)] shrink-0 mt-0.5" />
                          ) : (
                            <ArrowSync16Regular className="w-3 h-3 text-[var(--accent)] shrink-0 mt-0.5 animate-spin motion-reduce:animate-none" />
                          )}
                          <div className="min-w-0">
                            <div className="font-medium text-[var(--text-primary)]">{step.title}</div>
                            {step.detail && (
                              <div className="text-[var(--text-tertiary)]">{step.detail}</div>
                            )}
                          </div>
                        </div>
                      ))}
                    </div>
                  )}
                </div>
              )}
            </div>
          )}

          <div className="flex items-center justify-between text-[10px] text-[var(--text-tertiary)]">
            <span>已锁定卡片会自动保留，支持 Ctrl+Z 撤销</span>
            <span className="charkle-tabular shrink-0">{onBoardAssetIds.size} 张素材</span>
          </div>
        </SectionCard>

        {/* Card 3: Candidate Swap Pool */}
        <SectionCard
          title={swappingNodeId ? '候选替换池' : '同方向候选池'}
          icon={
            swappingNodeId ? (
              <ArrowSwap16Regular className="w-3.5 h-3.5 text-[var(--accent)]" />
            ) : (
              <ImageMultiple16Regular className="w-3.5 h-3.5" />
            )
          }
          trailing={
            swappingNodeId ? (
              <button
                type="button"
                onClick={() => setSwappingNodeId(null)}
                className="text-[10.5px] font-medium text-[var(--accent)] hover:underline cursor-pointer"
              >
                取消替换
              </button>
            ) : displayedCandidates.length > 0 ? (
              <span className="text-[10px] text-[var(--text-tertiary)] charkle-tabular">
                点击或拖入（{displayedCandidates.length} 项）
              </span>
            ) : null
          }
        >
          {swappingNodeId && (
            <div className="px-2 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] border border-[var(--accent-ring)] flex items-center gap-1.5 text-[10.5px] font-medium text-[var(--text-primary)]">
              <ArrowSwap16Regular className="w-3 h-3 text-[var(--accent)] shrink-0" />
              <span>点击下方任意候选图即可原地替换选中卡片</span>
            </div>
          )}

          {displayedCandidates.length === 0 ? (
            <p className="text-[11px] text-[var(--text-tertiary)]">
              暂无更多候选图，可从下方直接检索素材库添加。
            </p>
          ) : (
            <div className="grid grid-cols-2 gap-2">
              {displayedCandidates.map((item) => (
                <Tooltip
                  key={item.asset.id}
                  content={
                    item.matchReasons[0]
                      ? `${item.asset.title}（${item.matchReasons.join(' / ')}）`
                      : item.asset.title
                  }
                  side="top"
                >
                  <div
                    onPointerDown={(e) => {
                      if ((e.target as HTMLElement).closest('button')) return;
                      beginPointerDrag(e, {
                        kind: 'candidate',
                        assetId: item.asset.id,
                        title: item.asset.title,
                      });
                    }}
                    onClick={() => {
                      if (wasRecentPointerDrag()) return;
                      if (swappingNodeId) {
                        swapNodeAsset(swappingNodeId, item.asset.id, assetsById);
                      } else {
                        handleAddAssetToCanvas(item.asset);
                        pushToast({ message: `已追加「${item.asset.title}」到情绪板`, tone: 'success', durationMs: 2000 });
                      }
                    }}
                    className="group relative w-full h-[84px] rounded-[var(--win-radius-control)] overflow-hidden bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] hover:border-[var(--accent)] cursor-grab active:cursor-grabbing transition-colors duration-150"
                  >
                    <CandidateTileMedia asset={item.asset} />
                    <div className="pointer-events-none absolute inset-x-0 bottom-0 px-1.5 py-0.5 bg-gradient-to-t from-black/68 via-black/32 to-transparent group-hover:opacity-0 transition-opacity duration-150">
                      <div className="text-[9.5px] font-medium text-white truncate leading-tight">
                        {item.asset.title || item.asset.fileName}
                      </div>
                    </div>
                    <div className="absolute inset-x-1 bottom-1 flex items-center gap-1 opacity-0 group-hover:opacity-100 transition-opacity duration-150">
                      {effectiveSwapNodeId && (
                        <button
                          type="button"
                          onClick={(e) => {
                            e.stopPropagation();
                            if (wasRecentPointerDrag()) return;
                            swapNodeAsset(effectiveSwapNodeId, item.asset.id, assetsById);
                          }}
                          className="charkle-pressable flex-1 h-5.5 px-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent)] text-[var(--accent-text)] text-[10px] font-medium inline-flex items-center justify-center gap-0.5 cursor-pointer"
                        >
                          <ArrowSwap16Regular className="w-2.5 h-2.5" />
                          替换
                        </button>
                      )}
                      <button
                        type="button"
                        aria-label={`添加 ${item.asset.title} 到画布`}
                        onClick={(e) => {
                          e.stopPropagation();
                          if (wasRecentPointerDrag()) return;
                          handleAddAssetToCanvas(item.asset);
                          pushToast({ message: `已追加「${item.asset.title}」到情绪板`, tone: 'success', durationMs: 2000 });
                        }}
                        className="charkle-pressable h-5.5 px-1.5 rounded-[var(--win-radius-control)] bg-black/72 text-white text-[10px] inline-flex items-center justify-center gap-0.5 cursor-pointer"
                      >
                        <Add16Regular className="w-2.5 h-2.5" />
                        添加
                      </button>
                    </div>
                  </div>
                </Tooltip>
              ))}
            </div>
          )}
        </SectionCard>

        {/* Card 4: Board Harmonious Palette Strip */}
        <SectionCard
          title="全板和谐色板"
          icon={<Color16Regular className="w-3.5 h-3.5" />}
          trailing={
            <Tooltip content="重新分析板内素材并更新和谐色板" side="top">
              <button
                type="button"
                onClick={() => {
                  syncBoardPalette(assetsById);
                  pushToast({ message: '已重新提取全板和谐色卡', tone: 'info', durationMs: 2200 });
                }}
                className="inline-flex items-center gap-1 text-[10.5px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] cursor-pointer"
              >
                <ArrowSync16Regular className="w-2.5 h-2.5" />
                <span>重新提取</span>
              </button>
            </Tooltip>
          }
        >
          {extractedPalette.length === 0 ? (
            <p className="text-[11px] text-[var(--text-tertiary)]">
              加入素材后将自动提取全板和谐色卡。
            </p>
          ) : (
            <div className="flex items-center gap-1.5">
              {extractedPalette.slice(0, 7).map((swatch) => {
                const hex = swatch.hex.toUpperCase();
                return (
                  <Tooltip key={hex} content={`点击复制 ${hex}，右键以此色筛选素材库`} side="top">
                    <button
                      type="button"
                      onClick={() => handleCopyHex(hex)}
                      onContextMenu={(e) => {
                        e.preventDefault();
                        handleSearchColor(hex);
                      }}
                      aria-label={`色卡 ${hex}`}
                      style={{ backgroundColor: hex }}
                      className="charkle-pressable flex-1 h-[30px] rounded-[var(--win-radius-control)] border border-black/12 dark:border-white/15 cursor-pointer"
                    />
                  </Tooltip>
                );
              })}
            </div>
          )}
        </SectionCard>

        {/* Card 5: Quick Add from Library Search */}
        <SectionCard title="从素材库快速拉图" icon={<AddSquare16Regular className="w-3.5 h-3.5" />}>
          <div className="relative flex items-center">
            <Search16Regular className="w-3 h-3 absolute left-2.5 text-[var(--text-tertiary)] pointer-events-none" />
            <input
              type="text"
              value={quickAddQuery}
              onChange={(e) => setQuickAddQuery(e.target.value)}
              placeholder="搜索标题、标签或域名…"
              className="win-input-elevation w-full h-7 pl-7 pr-6 rounded-[var(--win-radius-control)] bg-[var(--bg-inspector-field)] text-[11.5px] text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none"
            />
            {quickAddQuery && (
              <button
                type="button"
                aria-label="清空搜索"
                onClick={() => setQuickAddQuery('')}
                className="absolute right-1.5 h-4 w-4 rounded-full hover:bg-[var(--win-subtle-hover)] text-[var(--text-tertiary)] hover:text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer"
              >
                <Dismiss16Regular className="w-2.5 h-2.5" />
              </button>
            )}
          </div>

          {quickAddResults.length > 0 ? (
            <div className="grid grid-cols-3 gap-1.5">
              {quickAddResults.map((asset) => (
                <Tooltip key={asset.id} content={`点击加入或拖入画布：${asset.title}`} side="top">
                  <button
                    type="button"
                    onPointerDown={(e) => {
                      beginPointerDrag(e, {
                        kind: 'candidate',
                        assetId: asset.id,
                        title: asset.title,
                      });
                    }}
                    onClick={() => {
                      if (wasRecentPointerDrag()) return;
                      handleAddAssetToCanvas(asset);
                      pushToast({
                        message: `已将「${asset.title}」加入情绪板`,
                        tone: 'success',
                        durationMs: 2000,
                      });
                    }}
                    className="group relative w-full h-[60px] rounded-[var(--win-radius-control)] overflow-hidden bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] hover:border-[var(--accent)] cursor-grab active:cursor-grabbing text-left"
                  >
                    <CandidateTileMedia asset={asset} compact />
                    <div className="pointer-events-none absolute inset-x-0 bottom-0 px-1 py-0.5 bg-gradient-to-t from-black/68 via-black/32 to-transparent">
                      <div className="text-[9px] font-medium text-white truncate leading-tight">
                        {asset.title || asset.fileName}
                      </div>
                    </div>
                  </button>
                </Tooltip>
              ))}
            </div>
          ) : quickAddQuery.trim() ? (
            <p className="text-[11px] text-[var(--text-tertiary)]">未找到匹配的素材</p>
          ) : null}
        </SectionCard>

        {/* Card 6: Export & Delivery */}
        <SectionCard
          title="导出与交付"
          icon={<Share16Regular className="w-3.5 h-3.5" />}
          trailing={
            <Tooltip content="查看 Figma / FigJam 本地插件安装说明" side="top">
              <button
                type="button"
                onClick={() => openSettings('extensions')}
                className="inline-flex items-center gap-1 text-[10.5px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] cursor-pointer"
              >
                <PuzzlePiece16Regular className="w-3 h-3" />
                <span>插件指南</span>
              </button>
            </Tooltip>
          }
        >
          <div className="flex flex-col gap-1.5">
            <Tooltip
              content="导出 .charkleboard 文件，在 Figma / FigJam 中导入为独立可编辑图层"
              side="top"
            >
              <button
                type="button"
                disabled={isExporting}
                onClick={() => void triggerExportFigma()}
                className="charkle-pressable w-full px-2.5 py-2 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[11.5px] font-semibold inline-flex items-center gap-1.5 cursor-pointer disabled:opacity-50"
              >
                <LayerDiagonal16Regular className="w-3.5 h-3.5 shrink-0" />
                <span className="truncate">导出到 Figma / FigJam（可编辑图层）</span>
              </button>
            </Tooltip>

            <Tooltip
              content="导出为 PureRef (.pur) 场景，完整保留位置、缩放、旋转、裁切与便签"
              side="top"
            >
              <button
                type="button"
                disabled={isExporting}
                data-testid="studio-export-pureref-rail"
                onClick={() => void triggerExportPureRef()}
                className="charkle-pressable w-full px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:bg-[var(--accent)]/18 text-[var(--accent)] text-[11.5px] font-medium inline-flex items-center gap-1.5 cursor-pointer disabled:opacity-50"
              >
                <ArrowCircleDown16Regular className="w-3.5 h-3.5 shrink-0" />
                <span className="truncate">导出 PureRef (.pur) 场景</span>
              </button>
            </Tooltip>

            <button
              type="button"
              disabled={isExporting}
              onClick={() => void triggerCopyImage()}
              className="charkle-pressable w-full px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:bg-[var(--accent)]/18 text-[var(--accent)] text-[11.5px] font-medium inline-flex items-center gap-1.5 cursor-pointer disabled:opacity-50"
            >
              <Clipboard16Regular className="w-3.5 h-3.5 shrink-0" />
              <span className="truncate">复制 2× 高清图（直接 Ctrl+V 粘贴）</span>
            </button>

            <div className="grid grid-cols-3 gap-1.5">
              <button
                type="button"
                disabled={isExporting}
                onClick={() => void triggerSaveImage('png')}
                className="charkle-pressable win-control-elevation h-7.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[11px] font-medium text-[var(--text-primary)] cursor-pointer disabled:opacity-50"
              >
                保存 PNG
              </button>
              <button
                type="button"
                disabled={isExporting}
                onClick={() => void triggerSaveImage('jpeg')}
                className="charkle-pressable win-control-elevation h-7.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[11px] font-medium text-[var(--text-primary)] cursor-pointer disabled:opacity-50"
              >
                保存 JPG
              </button>
              <button
                type="button"
                disabled={isExporting}
                data-testid="studio-export-pdf-rail"
                onClick={() => void triggerSaveImage('pdf')}
                className="charkle-pressable win-control-elevation h-7.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[11px] font-medium text-[var(--text-primary)] inline-flex items-center justify-center gap-1 cursor-pointer disabled:opacity-50"
              >
                <DocumentPdf16Regular className="w-3 h-3 shrink-0" />
                <span>PDF</span>
              </button>
            </div>
          </div>
        </SectionCard>
      </div>
    </aside>
  );
};
