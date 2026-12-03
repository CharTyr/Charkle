import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  ArrowDownload16Regular,
  ArrowSwap16Regular,
  ArrowUndo16Regular,
  BranchFork16Regular,
  Code16Regular,
  Copy16Regular,
  Cube16Regular,
  Delete16Regular,
  DocumentText16Regular,
  Eye16Regular,
  Grid16Regular,
  History16Regular,
  Open16Regular,
  Pin16Filled,
  Pin16Regular,
  SoundWaveCircle16Regular,
  Star16Filled,
  TextBulletList16Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import {
  Button,
  ModalShell,
  Popover,
  SegmentedControl,
  Tooltip,
  formatBytes,
  formatDuration,
} from '../../design-system';
import {
  getVersionStackSiblingsFromPool,
  isPlainWebBookmark,
  useCoordinatorStore,
  useLibraryStore,
} from '../../stores';
import {
  cleanVersionEditorName,
  cleanVersionTimelineNote,
  formatVersionShortTimestamp,
  mediaKindLabel,
  newerThanPrimaryCount,
  resolvePrimaryVersionAsset,
  wireDateToMs,
  type AssetRecord,
} from '../../types/domain';
import { beginPointerDrag, wasRecentPointerDrag } from '../dnd/PointerDragContext';
import { AssetCardContextMenu } from './AssetCard';
import {
  isAlphaCapableMediaAsset,
  isInlineDocumentCardAsset,
  resolveDocumentFormatVisual,
} from './documentCardPreview';

export const COMPACT_TWO_COLUMN_MIN_WIDTH = 760;

export type CompactQuickScope = 'all' | 'docAndStacks' | 'visualAndMedia';

export function computeCompactEffectiveColumns(
  viewportWidth: number,
  preferredColumns: 1 | 2,
): 1 | 2 {
  if (viewportWidth > 0 && viewportWidth < COMPACT_TWO_COLUMN_MIN_WIDTH) {
    return 1;
  }
  return preferredColumns === 1 ? 1 : 2;
}

function fileExtensionUpper(fileName: string): string {
  const dot = fileName.lastIndexOf('.');
  if (dot < 0 || dot === fileName.length - 1) return '';
  return fileName.slice(dot + 1).toUpperCase().slice(0, 6);
}

/** Concise right-aligned tabular metadata summary for Compact Index rows & tiles. */
export function formatCompactSpecSummary(asset: AssetRecord): string {
  if (asset.fileName.toLowerCase().endsWith('.swatch')) {
    const hex = asset.dominantColors[0]?.hex?.toUpperCase();
    return hex ? `色卡 · ${hex}` : '色卡';
  }

  const ext = fileExtensionUpper(asset.fileName);

  if (asset.mediaKind === 'document') {
    const parts: string[] = [];
    const label = asset.richMetadata?.isMarkdown ? 'MD' : ext || 'DOC';
    parts.push(label);
    const pageCount = asset.richMetadata?.document?.pageCount;
    if (pageCount && pageCount > 0) {
      parts.push(`${pageCount} 页`);
    } else if (asset.fileSizeBytes > 0) {
      parts.push(formatBytes(asset.fileSizeBytes));
    }
    return parts.join(' · ');
  }

  if (asset.mediaKind === 'webBookmark') {
    if (asset.richMetadata?.githubRepo) {
      const lang = asset.richMetadata.githubRepo.language;
      return lang ? `GitHub · ${lang}` : 'GitHub';
    }
    if (asset.richMetadata?.socialPost) {
      const p = asset.richMetadata.socialPost.platform;
      const pName =
        p === 'xiaohongshu'
          ? '小红书'
          : p === 'douyin'
            ? '抖音'
            : p === 'bilibili'
              ? 'B站'
              : p === 'youtube'
                ? 'YouTube'
                : typeof p === 'string' && p.trim()
                  ? p.trim().toUpperCase()
                  : '社交';
      const dur = asset.durationSeconds ?? asset.richMetadata.socialPost.videoDurationSeconds;
      return dur && dur > 0 ? `${pName} · ${formatDuration(dur)}` : pName;
    }
    const domain = asset.sourceDomain?.replace(/^www\./i, '').trim();
    return domain ? domain : '网页书签';
  }

  if (asset.mediaKind === 'video' || asset.mediaKind === 'audio') {
    const parts: string[] = [ext || mediaKindLabel(asset.mediaKind)];
    if (asset.durationSeconds && asset.durationSeconds > 0) {
      parts.push(formatDuration(asset.durationSeconds));
    } else if (asset.fileSizeBytes > 0) {
      parts.push(formatBytes(asset.fileSizeBytes));
    }
    return parts.join(' · ');
  }

  const parts: string[] = [];
  if (ext) parts.push(ext);
  if (asset.pixelWidth && asset.pixelHeight) {
    parts.push(`${asset.pixelWidth}×${asset.pixelHeight}`);
  } else if (asset.fileSizeBytes > 0) {
    parts.push(formatBytes(asset.fileSizeBytes));
  }
  return parts.length > 0 ? parts.join(' · ') : mediaKindLabel(asset.mediaKind);
}

/** Concise relative timestamp aligned to fixed trailing column. */
export function formatCompactRelativeTime(value: AssetRecord['updatedAt']): string {
  const ms = wireDateToMs(value);
  if (!ms) return '—';
  const diffSec = Math.max(0, Math.floor((Date.now() - ms) / 1000));
  if (diffSec < 60) return '刚刚';
  if (diffSec < 3600) return `${Math.floor(diffSec / 60)} 分钟前`;
  if (diffSec < 86400) return `${Math.floor(diffSec / 3600)} 小时前`;
  const days = Math.floor(diffSec / 86400);
  if (days === 1) return '昨天';
  if (days < 7) return `${days} 天前`;
  const d = new Date(ms);
  const now = new Date();
  const pad = (n: number) => String(n).padStart(2, '0');
  if (d.getFullYear() === now.getFullYear()) {
    return `${pad(d.getMonth() + 1)}/${pad(d.getDate())}`;
  }
  return `${d.getFullYear()}/${pad(d.getMonth() + 1)}/${pad(d.getDate())}`;
}

function isTypingElement(target: EventTarget | null): boolean {
  const el = target as HTMLElement | null;
  if (!el) return false;
  const tag = el.tagName;
  return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || el.isContentEditable;
}

interface CompactMicroCoverProps {
  asset: AssetRecord;
  hasStack: boolean;
  mediaRevision: number;
  thumbRevision: number;
}

const CompactMicroCover: React.FC<CompactMicroCoverProps> = React.memo(
  ({ asset, hasStack, mediaRevision, thumbRevision }) => {
    const [imgFailed, setImgFailed] = useState(false);
    const transport = getTransport();
    const isSwatch = asset.fileName.toLowerCase().endsWith('.swatch');
    const isDoc = asset.mediaKind === 'document' && !isSwatch;
    const isInlineDoc = isInlineDocumentCardAsset(asset);
    const isAlpha = isAlphaCapableMediaAsset(asset);

    const rawUrl = transport.thumbnailUrl(asset.id, 'grid520');
    const thumbSrc =
      rawUrl.startsWith('data:') || rawUrl.startsWith('blob:')
        ? rawUrl
        : `${rawUrl}?v=${encodeURIComponent(String(asset.updatedAt))}-${mediaRevision}-${thumbRevision}`;

    useEffect(() => {
      setImgFailed(false);
    }, [thumbSrc]);

    if (isSwatch) {
      const hex = (asset.dominantColors[0]?.hex || '#2A60E0').toUpperCase();
      return (
        <div
          aria-hidden="true"
          className="relative w-[40px] h-[40px] shrink-0 flex items-center justify-center"
        >
          <div
            style={{ backgroundColor: hex }}
            className="w-[36px] h-[36px] rounded-[6px] border border-black/14 dark:border-white/18 shadow-[inset_0_0_0_1px_rgba(255,255,255,0.12)]"
          />
        </div>
      );
    }

    if (isDoc) {
      const visual = resolveDocumentFormatVisual(asset);
      return (
        <div
          aria-hidden="true"
          className="relative w-[40px] h-[46px] shrink-0 flex items-center justify-center"
        >
          {hasStack && (
            <div className="absolute right-[1px] top-[1px] w-[32px] h-[40px] rounded-[5px] bg-[var(--bg-subtle)] border border-[var(--win-stroke-card)] translate-x-[2px] -translate-y-[1px]" />
          )}
          <div className="relative w-[34px] h-[42px] rounded-[5px] overflow-hidden bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] flex flex-col">
            {!isInlineDoc && !imgFailed ? (
              <img
                src={thumbSrc}
                alt=""
                loading="lazy"
                decoding="async"
                draggable={false}
                onError={() => setImgFailed(true)}
                className="w-full h-full object-cover"
              />
            ) : (
              <>
                <div
                  style={{ backgroundColor: visual.accentSoft }}
                  className="h-[13px] px-1 flex items-center justify-center border-b border-[var(--win-stroke-divider)]"
                >
                  <span
                    style={{ color: visual.accentColor }}
                    className="text-[7.5px] font-bold tracking-[0.03em] leading-none truncate"
                  >
                    {visual.ext}
                  </span>
                </div>
                <div className="flex-1 p-1.5 flex flex-col justify-center gap-[3px]">
                  <span className="h-[2px] w-full rounded-full bg-[var(--text-tertiary)]/35" />
                  <span className="h-[2px] w-[82%] rounded-full bg-[var(--text-tertiary)]/28" />
                  <span className="h-[2px] w-[64%] rounded-full bg-[var(--text-tertiary)]/24" />
                </div>
              </>
            )}
          </div>
        </div>
      );
    }

    const fallbackIcon = () => {
      if (asset.mediaKind === 'audio') {
        return <SoundWaveCircle16Regular className="w-4 h-4 text-[var(--text-secondary)]" />;
      }
      if (asset.mediaKind === 'model3D') {
        return <Cube16Regular className="w-4 h-4 text-[var(--text-secondary)]" />;
      }
      if (asset.richMetadata?.githubRepo) {
        return <Code16Regular className="w-4 h-4 text-[var(--text-secondary)]" />;
      }
      return <DocumentText16Regular className="w-4 h-4 text-[var(--text-secondary)]" />;
    };

    return (
      <div
        aria-hidden="true"
        className="relative w-[40px] h-[44px] shrink-0 flex items-center justify-center"
      >
        {hasStack && (
          <div className="absolute right-[0px] top-[1px] w-[36px] h-[38px] rounded-[6px] bg-[var(--bg-subtle)] border border-[var(--win-stroke-card)] translate-x-[2px]" />
        )}
        <div
          className={[
            'relative w-[38px] h-[38px] rounded-[6px] overflow-hidden border border-[var(--win-stroke-card)] flex items-center justify-center',
            isAlpha ? 'charkle-alpha-stage' : 'bg-[var(--bg-subtle)]',
          ].join(' ')}
        >
          {!imgFailed && asset.mediaKind !== 'audio' ? (
            <img
              src={thumbSrc}
              alt=""
              loading="lazy"
              decoding="async"
              draggable={false}
              onError={() => setImgFailed(true)}
              className="w-full h-full object-cover"
            />
          ) : (
            fallbackIcon()
          )}
        </div>
      </div>
    );
  },
);

CompactMicroCover.displayName = 'CompactMicroCover';

interface MarqueeBoxState {
  startX: number;
  startY: number;
  curX: number;
  curY: number;
  baseSelection: string[];
}

export interface CompactIndexGalleryViewProps {
  assets: AssetRecord[];
  topInset?: number;
  bottomInset?: number;
  onScrollElementChange?: (el: HTMLDivElement | null) => void;
}

/**
 * 5th Universal Gallery Mode (`compactList`, shortcut `Ctrl+5`):
 * Native Windows 11 Fluent 2 Precision 1-Column Layer Table (`单列列表`) and 2-Column Bento
 * Grid (`双列卡片`), with optical-rimmed miniature covers, anchored Version History popovers,
 * primary-version file drag/copy, rubber-band marquee selection, and 0ms keyboard navigation.
 */
export const CompactIndexGalleryView: React.FC<CompactIndexGalleryViewProps> = ({
  assets,
  topInset = 0,
  bottomInset = 44,
  onScrollElementChange,
}) => {
  const scrollRef = useRef<HTMLDivElement | null>(null);
  const contentRef = useRef<HTMLDivElement | null>(null);
  const rowRefs = useRef<Map<string, HTMLDivElement>>(new Map());
  const versionBadgeRefs = useRef<Map<string, HTMLButtonElement>>(new Map());

  const setScrollContainerRef = useCallback(
    (el: HTMLDivElement | null) => {
      scrollRef.current = el;
      onScrollElementChange?.(el);
    },
    [onScrollElementChange],
  );

  const destination = useCoordinatorStore((s) => s.destination);
  const compactListColumns = useCoordinatorStore((s) => s.compactListColumns);
  const setCompactListColumns = useCoordinatorStore((s) => s.setCompactListColumns);
  const selectedAssetIds = useCoordinatorStore((s) => s.selectedAssetIds);
  const selectAsset = useCoordinatorStore((s) => s.selectAsset);
  const setSelection = useCoordinatorStore((s) => s.setSelection);
  const clearSelection = useCoordinatorStore((s) => s.clearSelection);
  const openQuickLook = useCoordinatorStore((s) => s.openQuickLook);
  const openQuickLookInDiff = useCoordinatorStore((s) => s.openQuickLookInDiff);
  const pendingGalleryReveal = useCoordinatorStore((s) => s.pendingGalleryReveal);
  const clearPendingGalleryReveal = useCoordinatorStore((s) => s.clearPendingGalleryReveal);
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const allAssets = useLibraryStore((s) => s.allAssets);
  const cutAssetIds = useLibraryStore((s) => s.cutAssetIds);
  const mediaRevision = useLibraryStore((s) => s.mediaRevision);
  const thumbnailRevisions = useLibraryStore((s) => s.thumbnailRevisions);
  const versionStacksByGroupId = useLibraryStore((s) => s.versionStacksByGroupId);
  const updateAssets = useLibraryStore((s) => s.updateAssets);
  const setPrimaryVersion = useLibraryStore((s) => s.setPrimaryVersion);
  const permanentlyDeleteAssets = useLibraryStore((s) => s.permanentlyDeleteAssets);
  const markAssetOpened = useLibraryStore((s) => s.markAssetOpened);

  const [viewportWidth, setViewportWidth] = useState(960);
  const [quickScope, setQuickScope] = useState<CompactQuickScope>('all');
  const [hoveredAssetId, setHoveredAssetId] = useState<string | null>(null);
  const [spotlightId, setSpotlightId] = useState<string | null>(null);
  const [activeVersionPopover, setActiveVersionPopover] = useState<{
    assetId: string;
    groupId: string;
  } | null>(null);
  const [contextMenu, setContextMenu] = useState<{
    asset: AssetRecord;
    x: number;
    y: number;
    targetIds: string[];
  } | null>(null);
  const [pendingPermDeleteIds, setPendingPermDeleteIds] = useState<string[]>([]);
  const [marquee, setMarquee] = useState<MarqueeBoxState | null>(null);
  const marqueeRef = useRef<MarqueeBoxState | null>(null);
  marqueeRef.current = marquee;

  const selectedSet = useMemo(() => new Set(selectedAssetIds), [selectedAssetIds]);
  const cutSet = useMemo(() => new Set(cutAssetIds), [cutAssetIds]);

  // Measure viewport width for responsive 1-column / 2-column switching
  useEffect(() => {
    const el = scrollRef.current;
    if (!el) return;
    const measure = () => {
      const w = Math.floor(el.clientWidth);
      if (w > 120) {
        setViewportWidth((prev) => (Math.abs(prev - w) >= 2 ? w : prev));
      }
    };
    measure();
    if (typeof ResizeObserver === 'undefined') return;
    const obs = new ResizeObserver(measure);
    obs.observe(el);
    return () => obs.disconnect();
  }, []);

  // Resolve siblings per displayed asset
  const siblingsByAssetId = useMemo(() => {
    const map = new Map<string, AssetRecord[]>();
    const pool = allAssets.length > 0 ? allAssets : assets;
    for (const item of assets) {
      const gid = item.richMetadata?.versionStack?.groupID;
      if (gid && versionStacksByGroupId[gid]?.length) {
        map.set(item.id, versionStacksByGroupId[gid]);
      } else {
        map.set(item.id, getVersionStackSiblingsFromPool(pool, item.id));
      }
    }
    return map;
  }, [assets, allAssets, versionStacksByGroupId]);

  const isDocOrStack = useCallback(
    (item: AssetRecord): boolean => {
      if (item.mediaKind === 'document') return true;
      return (siblingsByAssetId.get(item.id)?.length ?? 0) > 1;
    },
    [siblingsByAssetId],
  );

  const { docAndStackCount, visualMediaCount } = useMemo(() => {
    let docs = 0;
    let media = 0;
    for (const item of assets) {
      if (isDocOrStack(item)) docs += 1;
      else media += 1;
    }
    return { docAndStackCount: docs, visualMediaCount: media };
  }, [assets, isDocOrStack]);

  const scopedAssets = useMemo(() => {
    if (quickScope === 'docAndStacks') return assets.filter(isDocOrStack);
    if (quickScope === 'visualAndMedia') return assets.filter((item) => !isDocOrStack(item));
    return assets;
  }, [assets, quickScope, isDocOrStack]);

  const orderedIds = useMemo(() => scopedAssets.map((a) => a.id), [scopedAssets]);
  const effectiveColumns = computeCompactEffectiveColumns(viewportWidth, compactListColumns);
  const showScopeFilter =
    (docAndStackCount > 0 && visualMediaCount > 0) || quickScope !== 'all';

  // Reset quickScope when navigating to a new destination
  const destinationKey =
    destination.type === 'folder' ||
    destination.type === 'smartFolder' ||
    destination.type === 'moodboard'
      ? `${destination.type}:${destination.id}`
      : destination.type === 'tag'
        ? `tag:${destination.name}`
        : destination.type;
  useEffect(() => {
    setQuickScope('all');
    setActiveVersionPopover(null);
    setContextMenu(null);
  }, [destinationKey]);

  // Support pendingGalleryReveal (e.g., jumping from Moodboard or Deep Link)
  useEffect(() => {
    if (!pendingGalleryReveal) return;
    const targetId = pendingGalleryReveal.assetId;
    const el = rowRefs.current.get(targetId);
    if (el) {
      el.scrollIntoView?.({ block: 'center', behavior: 'smooth' });
      setSpotlightId(targetId);
      clearPendingGalleryReveal();
      const timer = window.setTimeout(() => {
        setSpotlightId((prev) => (prev === targetId ? null : prev));
      }, 1500);
      return () => window.clearTimeout(timer);
    }
    clearPendingGalleryReveal();
  }, [pendingGalleryReveal, clearPendingGalleryReveal]);

  const openAssetPreview = useCallback(
    (asset: AssetRecord) => {
      if (isPlainWebBookmark(asset) && asset.sourceURL) {
        void getTransport()
          .openExternalUrl(asset.sourceURL)
          .then(() => {
            const domain = asset.sourceDomain?.replace(/^www\./i, '') || '网页';
            pushToast({ message: `已在默认浏览器中打开 ${domain}`, tone: 'info' });
          })
          .catch(() => {
            pushToast({ message: '无法在默认浏览器中打开链接', tone: 'error' });
          });
        void markAssetOpened(asset.id);
        return;
      }
      const el = rowRefs.current.get(asset.id);
      const rect = el?.getBoundingClientRect();
      openQuickLook(
        asset.id,
        rect && rect.width > 0 && rect.height > 0
          ? { left: rect.left, top: rect.top, width: rect.width, height: rect.height }
          : null,
      );
    },
    [markAssetOpened, openQuickLook, pushToast],
  );

  // Keyboard navigation (Arrow keys + Enter) while no modal or Quick Look is open
  useEffect(() => {
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.defaultPrevented || e.isComposing || e.keyCode === 229) return;
      if (e.ctrlKey || e.metaKey || e.altKey) return;
      if (isTypingElement(e.target) || isTypingElement(document.activeElement)) return;
      const coord = useCoordinatorStore.getState();
      if (
        coord.quickLookAssetId ||
        coord.jumpOpen ||
        coord.settingsOpen ||
        coord.captureOpen ||
        coord.onboardingOpen ||
        coord.moodboardGeneratorOpen ||
        coord.dedupOpen ||
        document.querySelector('[role="dialog"][aria-modal="true"]')
      ) {
        return;
      }
      if (scopedAssets.length === 0) return;

      if (e.key === 'Escape' && activeVersionPopover) {
        e.preventDefault();
        setActiveVersionPopover(null);
        return;
      }

      if (e.key === 'Enter' && selectedAssetIds.length === 1) {
        const current = scopedAssets.find((a) => a.id === selectedAssetIds[0]);
        if (current) {
          e.preventDefault();
          openAssetPreview(current);
        }
        return;
      }

      let delta = 0;
      if (e.key === 'ArrowDown') delta = effectiveColumns;
      else if (e.key === 'ArrowUp') delta = -effectiveColumns;
      else if (e.key === 'ArrowRight') delta = 1;
      else if (e.key === 'ArrowLeft') delta = -1;
      else return;

      e.preventDefault();
      const currentId = coord.lastSelectedAssetId ?? coord.selectedAssetIds[0] ?? null;
      const curIdx = currentId ? orderedIds.indexOf(currentId) : -1;
      const nextIdx =
        curIdx === -1
          ? delta > 0
            ? 0
            : orderedIds.length - 1
          : Math.max(0, Math.min(orderedIds.length - 1, curIdx + delta));
      const nextId = orderedIds[nextIdx];
      if (!nextId) return;
      if (e.shiftKey) {
        selectAsset(nextId, orderedIds, { range: true });
      } else {
        setSelection([nextId], nextId);
      }
      rowRefs.current.get(nextId)?.scrollIntoView?.({ block: 'nearest' });
    };

    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [
    scopedAssets,
    orderedIds,
    effectiveColumns,
    selectedAssetIds,
    activeVersionPopover,
    openAssetPreview,
    selectAsset,
    setSelection,
  ]);

  // Rubber-band marquee box multi-select on open whitespace
  const marqueeActive = marquee !== null;
  useEffect(() => {
    if (!marqueeActive) return;
    const container = scrollRef.current;
    if (!container) return;

    const cachedRows: Array<{ id: string; x: number; y: number; w: number; h: number }> = [];
    const baseRect = container.getBoundingClientRect();
    rowRefs.current.forEach((el, id) => {
      const r = el.getBoundingClientRect();
      cachedRows.push({
        id,
        x: r.left - baseRect.left + container.scrollLeft,
        y: r.top - baseRect.top + container.scrollTop,
        w: r.width,
        h: r.height,
      });
    });

    const onMove = (ev: MouseEvent) => {
      const cur = marqueeRef.current;
      if (!cur) return;
      const rect = container.getBoundingClientRect();
      const curX = ev.clientX - rect.left + container.scrollLeft;
      const curY = ev.clientY - rect.top + container.scrollTop;
      setMarquee((prev) => (prev ? { ...prev, curX, curY } : null));

      const left = Math.min(cur.startX, curX);
      const right = Math.max(cur.startX, curX);
      const top = Math.min(cur.startY, curY);
      const bottom = Math.max(cur.startY, curY);
      if (right - left > 4 || bottom - top > 4) {
        const hit: string[] = [...cur.baseSelection];
        const hitSet = new Set(hit);
        for (const item of cachedRows) {
          if (
            item.x < right &&
            item.x + item.w > left &&
            item.y < bottom &&
            item.y + item.h > top
          ) {
            if (!hitSet.has(item.id)) {
              hitSet.add(item.id);
              hit.push(item.id);
            }
          }
        }
        setSelection(hit, hit[hit.length - 1] ?? null);
      }
    };

    const onUp = () => setMarquee(null);
    window.addEventListener('mousemove', onMove);
    window.addEventListener('mouseup', onUp);
    window.addEventListener('blur', onUp);
    return () => {
      window.removeEventListener('mousemove', onMove);
      window.removeEventListener('mouseup', onUp);
      window.removeEventListener('blur', onUp);
    };
  }, [marqueeActive, setSelection]);

  const handleCopyPrimaryFile = useCallback(
    (asset: AssetRecord, _siblings: AssetRecord[]) => {
      void useLibraryStore.getState().copyAssetsWithFeedback([asset.id]);
    },
    [],
  );

  const handleTrashAsset = useCallback(
    (asset: AssetRecord) => {
      const targets = selectedSet.has(asset.id) ? selectedAssetIds : [asset.id];
      if (asset.isTrashed || destination.type === 'trash') {
        setPendingPermDeleteIds(targets);
        return;
      }
      clearSelection();
      void updateAssets({ assetIDs: targets, isTrashed: true }, destination, {
        undoMessage: `已将 ${targets.length} 项移入回收站`,
        undoPatch: { assetIDs: targets, isTrashed: false },
      });
    },
    [selectedSet, selectedAssetIds, destination, clearSelection, updateAssets],
  );

  const handleRestoreAsset = useCallback(
    (asset: AssetRecord) => {
      const targets = selectedSet.has(asset.id) ? selectedAssetIds : [asset.id];
      clearSelection();
      void updateAssets({ assetIDs: targets, isTrashed: false }, destination).then(() => {
        pushToast({ message: `已将 ${targets.length} 项放回原处`, tone: 'success' });
      });
    },
    [selectedSet, selectedAssetIds, destination, clearSelection, updateAssets, pushToast],
  );

  const activePopoverSiblings = useMemo(() => {
    if (!activeVersionPopover) return [];
    const byGroup = versionStacksByGroupId[activeVersionPopover.groupId];
    if (byGroup && byGroup.length > 0) return byGroup;
    return siblingsByAssetId.get(activeVersionPopover.assetId) ?? [];
  }, [activeVersionPopover, versionStacksByGroupId, siblingsByAssetId]);

  const activePopoverAnchorEl = activeVersionPopover
    ? (versionBadgeRefs.current.get(activeVersionPopover.assetId) ?? null)
    : null;

  const marqueeBox = marquee
    ? {
        left: Math.min(marquee.startX, marquee.curX),
        top: Math.min(marquee.startY, marquee.curY),
        width: Math.abs(marquee.curX - marquee.startX),
        height: Math.abs(marquee.curY - marquee.startY),
      }
    : null;

  const renderCell = (asset: AssetRecord, index: number, isTwoCol: boolean) => {
    const siblings = siblingsByAssetId.get(asset.id) ?? [asset];
    const hasStack = siblings.length > 1;
    const groupId = asset.richMetadata?.versionStack?.groupID ?? null;
    const primaryVer =
      asset.richMetadata?.versionStack?.versionNumber ??
      siblings[siblings.length - 1]?.richMetadata?.versionStack?.versionNumber ??
      1;
    const newerCount = hasStack ? newerThanPrimaryCount(siblings) : 0;
    const isSelected = selectedSet.has(asset.id);
    const isHovered = hoveredAssetId === asset.id;
    const isCut = cutSet.has(asset.id);
    const isSpotlighted = spotlightId === asset.id;
    const specSummary = formatCompactSpecSummary(asset);
    const relTime = formatCompactRelativeTime(asset.updatedAt);
    const nextAsset = scopedAssets[index + 1];
    const suppressDivider =
      isTwoCol ||
      index >= scopedAssets.length - 1 ||
      isSelected ||
      isHovered ||
      (nextAsset != null && (selectedSet.has(nextAsset.id) || hoveredAssetId === nextAsset.id));

    const handleRowClick = (e: React.MouseEvent) => {
      if (wasRecentPointerDrag()) return;
      e.stopPropagation();
      selectAsset(asset.id, orderedIds, {
        multi: e.ctrlKey || e.metaKey,
        range: e.shiftKey,
      });
    };

    const handleRowContextMenu = (e: React.MouseEvent) => {
      e.preventDefault();
      e.stopPropagation();
      const targetIds = selectedSet.has(asset.id) ? [...selectedAssetIds] : [asset.id];
      if (!selectedSet.has(asset.id)) {
        setSelection([asset.id], asset.id);
      }
      setContextMenu({ asset, x: e.clientX, y: e.clientY, targetIds });
    };

    const handleDragStart = (e: React.PointerEvent) => {
      if (e.button !== 0) return;
      if ((e.target as HTMLElement).closest('button')) return;
      const dragIds = selectedSet.has(asset.id) ? [...selectedAssetIds] : [asset.id];
      beginPointerDrag(
        e,
        {
          kind: 'assets',
          assetIds: dragIds,
          previewAssetId: asset.id,
          title: dragIds.length > 1 ? `${dragIds.length} 项素材` : asset.title,
        },
        { allowOutboundOle: true },
      );
    };

    const actionCluster = (
      <div className="flex items-center gap-1 shrink-0">
        <div
          className={[
            'flex items-center gap-0.5 transition-opacity duration-[83ms]',
            isHovered || isSelected ? 'opacity-100' : 'opacity-0 pointer-events-none',
          ].join(' ')}
        >
          {!asset.isTrashed && destination.type !== 'trash' ? (
            <>
              <Tooltip content="拷贝原文件 (Ctrl+C)">
                <button
                  type="button"
                  aria-label={`拷贝 ${asset.title}`}
                  onClick={(e) => {
                    e.stopPropagation();
                    handleCopyPrimaryFile(asset, siblings);
                  }}
                  className="charkle-pressable w-6 h-6 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] cursor-pointer"
                >
                  <Copy16Regular className="w-3.5 h-3.5" />
                </button>
              </Tooltip>
              <Tooltip content={isPlainWebBookmark(asset) ? '在浏览器中打开' : '快速预览 (Space)'}>
                <button
                  type="button"
                  aria-label={`预览 ${asset.title}`}
                  onClick={(e) => {
                    e.stopPropagation();
                    openAssetPreview(asset);
                  }}
                  className="charkle-pressable w-6 h-6 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] cursor-pointer"
                >
                  {isPlainWebBookmark(asset) ? (
                    <Open16Regular className="w-3.5 h-3.5" />
                  ) : (
                    <Eye16Regular className="w-3.5 h-3.5" />
                  )}
                </button>
              </Tooltip>
              <Tooltip content="移入回收站">
                <button
                  type="button"
                  aria-label={`移入回收站 ${asset.title}`}
                  onClick={(e) => {
                    e.stopPropagation();
                    handleTrashAsset(asset);
                  }}
                  className="charkle-pressable w-6 h-6 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--danger)] hover:bg-[var(--danger-soft)] cursor-pointer"
                >
                  <Delete16Regular className="w-3.5 h-3.5" />
                </button>
              </Tooltip>
            </>
          ) : (
            <Tooltip content="放回原处">
              <button
                type="button"
                aria-label={`放回原处 ${asset.title}`}
                onClick={(e) => {
                  e.stopPropagation();
                  handleRestoreAsset(asset);
                }}
                className="charkle-pressable w-6 h-6 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
              >
                <ArrowUndo16Regular className="w-3.5 h-3.5" />
              </button>
            </Tooltip>
          )}
        </div>

        {hasStack && groupId && (
          <Tooltip content={`共 ${siblings.length} 个版本 · 单击查看历史版本`}>
            <button
              ref={(el) => {
                if (el) versionBadgeRefs.current.set(asset.id, el);
                else versionBadgeRefs.current.delete(asset.id);
              }}
              type="button"
              data-testid={`compact-version-badge-${asset.id}`}
              aria-label={`查看 ${asset.title} 的 ${siblings.length} 个历史版本`}
              onClick={(e) => {
                e.stopPropagation();
                if (!selectedSet.has(asset.id)) {
                  setSelection([asset.id], asset.id);
                }
                setActiveVersionPopover((prev) =>
                  prev?.assetId === asset.id ? null : { assetId: asset.id, groupId },
                );
              }}
              className={[
                'charkle-pressable inline-flex items-center gap-1 h-[22px] px-1.5 rounded-[var(--win-radius-control)] border text-[10.5px] font-semibold charkle-tabular cursor-pointer shrink-0',
                activeVersionPopover?.assetId === asset.id
                  ? 'bg-[var(--accent)] text-[var(--accent-text)] border-[var(--accent)]'
                  : 'bg-[var(--accent-soft)] text-[var(--accent)] border-[var(--accent)]/25 hover:bg-[var(--accent)]/20',
              ].join(' ')}
            >
              <BranchFork16Regular className="w-3 h-3 shrink-0" />
              <span>v{primaryVer}</span>
              <span className="opacity-75">·{siblings.length}</span>
              {newerCount > 0 && <span className="text-[9.5px] opacity-90">+{newerCount}</span>}
            </button>
          </Tooltip>
        )}
      </div>
    );

    if (isTwoCol) {
      return (
        <div
          key={asset.id}
          ref={(el) => {
            if (el) rowRefs.current.set(asset.id, el);
            else rowRefs.current.delete(asset.id);
          }}
          data-testid={`compact-row-${asset.id}`}
          data-asset-card-id={asset.id}
          data-asset-id={asset.id}
          data-selected={isSelected ? 'true' : undefined}
          onMouseEnter={() => setHoveredAssetId(asset.id)}
          onMouseLeave={() => setHoveredAssetId((prev) => (prev === asset.id ? null : prev))}
          onClick={handleRowClick}
          onDoubleClick={(e) => {
            e.stopPropagation();
            setSelection([asset.id], asset.id);
            const el = rowRefs.current.get(asset.id);
            const rect = el?.getBoundingClientRect();
            void useLibraryStore.getState().activateAssetFromDoubleClick(asset, {
              preferStackPrimary: true,
              originRect:
                rect && rect.width > 0 && rect.height > 0
                  ? { left: rect.left, top: rect.top, width: rect.width, height: rect.height }
                  : null,
            });
          }}
          onContextMenu={handleRowContextMenu}
          className={[
            'group relative h-[64px] px-2.5 py-1.5 rounded-[var(--win-radius-card)] border flex items-center gap-2.5 select-none transition-colors duration-[83ms]',
            isCut ? 'opacity-55' : '',
            isSelected
              ? 'bg-[var(--accent-soft)] border-[var(--accent)]'
              : isSpotlighted
                ? 'bg-[var(--accent-soft)]/70 border-[var(--accent)]/60'
                : 'bg-[var(--win-layer-default)] border-[var(--win-stroke-card)] hover:bg-[var(--win-subtle-hover)]',
          ].join(' ')}
        >
          <div
            data-compact-drag-handle="true"
            onPointerDown={handleDragStart}
            className="flex items-center gap-2.5 flex-1 min-w-0 cursor-pointer"
          >
            <CompactMicroCover
              asset={asset}
              hasStack={hasStack}
              mediaRevision={mediaRevision}
              thumbRevision={thumbnailRevisions[asset.id] ?? 0}
            />
            <div className="flex-1 min-w-0 flex flex-col gap-0.5">
              <div className="flex items-center gap-1.5 min-w-0">
                <span className="text-[13px] leading-[18px] font-medium text-[var(--text-primary)] truncate">
                  {asset.title}
                </span>
                {asset.rating > 0 && (
                  <span className="inline-flex items-center gap-0.5 text-[11px] font-medium text-amber-500 charkle-tabular shrink-0">
                    <Star16Filled className="w-2.5 h-2.5" />
                    {asset.rating}
                  </span>
                )}
                {asset.pinnedOffline && (
                  <ArrowDownload16Regular
                    aria-label="已保留在本地"
                    className="w-3 h-3 text-[var(--text-tertiary)] shrink-0"
                  />
                )}
              </div>
              <div className="flex items-center gap-2 text-[11.5px] leading-[15px] text-[var(--text-secondary)] min-w-0">
                <span className="truncate charkle-tabular">{specSummary}</span>
                <span className="text-[var(--text-tertiary)] charkle-tabular shrink-0">
                  {relTime}
                </span>
              </div>
            </div>
          </div>

          {actionCluster}
        </div>
      );
    }

    return (
      <div
        key={asset.id}
        ref={(el) => {
          if (el) rowRefs.current.set(asset.id, el);
          else rowRefs.current.delete(asset.id);
        }}
        data-testid={`compact-row-${asset.id}`}
        data-asset-card-id={asset.id}
        data-asset-id={asset.id}
        data-selected={isSelected ? 'true' : undefined}
        onMouseEnter={() => setHoveredAssetId(asset.id)}
        onMouseLeave={() => setHoveredAssetId((prev) => (prev === asset.id ? null : prev))}
        onClick={handleRowClick}
        onDoubleClick={(e) => {
          e.stopPropagation();
          setSelection([asset.id], asset.id);
          const el = rowRefs.current.get(asset.id);
          const rect = el?.getBoundingClientRect();
          void useLibraryStore.getState().activateAssetFromDoubleClick(asset, {
            preferStackPrimary: true,
            originRect:
              rect && rect.width > 0 && rect.height > 0
                ? { left: rect.left, top: rect.top, width: rect.width, height: rect.height }
                : null,
          });
        }}
        onContextMenu={handleRowContextMenu}
        className={[
          'group relative min-h-[54px] px-2.5 py-1 flex items-center gap-2.5 select-none',
          isCut ? 'opacity-55' : '',
        ].join(' ')}
      >
        {/* Row highlight pill inset cleanly inside Fluent table card */}
        <div
          aria-hidden="true"
          className={[
            'pointer-events-none absolute inset-x-1 inset-y-[1px] rounded-[var(--win-radius-control)] transition-colors duration-[83ms]',
            isSelected
              ? 'bg-[var(--accent-soft)]'
              : isSpotlighted
                ? 'bg-[var(--accent-soft)]/70'
                : isHovered
                  ? 'bg-[var(--win-subtle-hover)]'
                  : 'bg-transparent',
          ].join(' ')}
        />

        {isSelected && (
          <span
            aria-hidden="true"
            className="pointer-events-none absolute left-1 inset-y-0 my-auto w-[3px] h-[22px] rounded-full bg-[var(--accent)]"
          />
        )}

        {/* Col 1 + Col 2: Cover & Title drag/click handle */}
        <div
          data-compact-drag-handle="true"
          onPointerDown={handleDragStart}
          className="relative z-10 flex items-center gap-2.5 min-w-0 max-w-[65%] cursor-pointer"
        >
          <CompactMicroCover
            asset={asset}
            hasStack={hasStack}
            mediaRevision={mediaRevision}
            thumbRevision={thumbnailRevisions[asset.id] ?? 0}
          />
          <div className="flex items-center gap-1.5 min-w-0">
            <span className="text-[13px] leading-[18px] font-medium text-[var(--text-primary)] truncate">
              {asset.title}
            </span>
            {asset.rating > 0 && (
              <span className="inline-flex items-center gap-0.5 text-[11px] font-medium text-amber-500 charkle-tabular shrink-0">
                <Star16Filled className="w-2.5 h-2.5" />
                {asset.rating}
              </span>
            )}
            {asset.pinnedOffline && (
              <Tooltip content="已保留在本地">
                <span className="inline-flex items-center text-[var(--text-tertiary)] shrink-0">
                  <ArrowDownload16Regular className="w-3 h-3" />
                </span>
              </Tooltip>
            )}
            {asset.tags.slice(0, 2).map((tag) => (
              <span
                key={tag}
                className="px-1.5 py-[1.5px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] text-[11px] text-[var(--text-secondary)] truncate max-w-[96px] shrink-0"
              >
                #{tag}
              </span>
            ))}
          </div>
        </div>

        {/* Open flex gutter for effortless marquee box multi-select */}
        <div className="relative z-10 flex-1 min-w-[12px] h-9" />

        {/* Col 3: Right-aligned quiet hover actions + version badge + tabular metadata */}
        <div className="relative z-10 flex items-center gap-2.5 shrink-0">
          {actionCluster}

          <span className="text-[11.5px] text-[var(--text-secondary)] charkle-tabular whitespace-nowrap">
            {specSummary}
          </span>

          <span className="w-[64px] text-right text-[11.5px] text-[var(--text-tertiary)] charkle-tabular whitespace-nowrap">
            {relTime}
          </span>
        </div>

        {!suppressDivider && (
          <div
            aria-hidden="true"
            className="pointer-events-none absolute bottom-0 left-[60px] right-3 h-px bg-[var(--win-stroke-divider)]"
          />
        )}
      </div>
    );
  };

  return (
    <div
      ref={setScrollContainerRef}
      data-testid="compact-index-gallery"
      data-columns={effectiveColumns}
      onClick={(e) => {
        if (wasRecentPointerDrag()) return;
        if (e.target === scrollRef.current || e.target === contentRef.current) {
          clearSelection();
          setActiveVersionPopover(null);
        }
      }}
      onMouseDown={(e) => {
        if (e.button !== 0) return;
        const target = e.target as HTMLElement;
        if (target.closest('button, input, [data-compact-drag-handle="true"]')) return;
        const container = scrollRef.current;
        if (!container) return;
        const rect = container.getBoundingClientRect();
        const x = e.clientX - rect.left + container.scrollLeft;
        const y = e.clientY - rect.top + container.scrollTop;
        const baseSelection = e.ctrlKey || e.metaKey || e.shiftKey ? [...selectedAssetIds] : [];
        setMarquee({ startX: x, startY: y, curX: x, curY: y, baseSelection });
      }}
      className="relative flex-1 min-w-0 min-h-0 overflow-y-auto charkle-scroll select-none"
    >
      <div
        ref={contentRef}
        style={{
          paddingTop: topInset + 4,
          paddingBottom: bottomInset,
        }}
        className="px-4 flex flex-col gap-2.5 min-h-full"
      >
        {/* Compact Fluent Sub-Toolbar: Quick Scope Filter + 1/2-Column Toggle */}
        <div className="flex items-center justify-between gap-2 min-h-[28px]">
          {showScopeFilter ? (
            <SegmentedControl<CompactQuickScope>
              value={quickScope}
              onChange={setQuickScope}
              size="xs"
              ariaLabel="紧凑索引内容筛选"
              layoutId="win-compact-index-scope"
              options={[
                { value: 'all', label: `全部 ${assets.length}` },
                { value: 'docAndStacks', label: `文档与版本 ${docAndStackCount}` },
                { value: 'visualAndMedia', label: `媒体 ${visualMediaCount}` },
              ]}
            />
          ) : (
            <span className="text-[12px] text-[var(--text-tertiary)] charkle-tabular px-1">
              共 {assets.length} 项
            </span>
          )}

          {viewportWidth >= COMPACT_TWO_COLUMN_MIN_WIDTH && (
            <SegmentedControl<'1' | '2'>
              value={String(compactListColumns) as '1' | '2'}
              onChange={(val) => setCompactListColumns(val === '1' ? 1 : 2)}
              size="xs"
              ariaLabel="紧凑索引列数切换"
              layoutId="win-compact-index-columns"
              options={[
                {
                  value: '1',
                  label: '单列',
                  tooltip: '单列精简列表',
                  icon: <TextBulletList16Regular className="w-3.5 h-3.5" />,
                },
                {
                  value: '2',
                  label: '双列',
                  tooltip: '双列网格卡片',
                  icon: <Grid16Regular className="w-3.5 h-3.5" />,
                },
              ]}
            />
          )}
        </div>

        {/* Content Surface */}
        {scopedAssets.length === 0 ? (
          <div className="py-12 flex flex-col items-center justify-center gap-2.5 text-center">
            <span className="text-[13px] font-medium text-[var(--text-secondary)]">
              {quickScope === 'docAndStacks' ? '当前视图暂无文档或版本栈' : '当前视图暂无媒体素材'}
            </span>
            <Button variant="standard" size="xs" onClick={() => setQuickScope('all')}>
              查看全部 ({assets.length})
            </Button>
          </div>
        ) : effectiveColumns === 1 ? (
          <div
            data-testid="compact-single-column-table"
            className="rounded-[var(--win-radius-card)] bg-[var(--win-layer-default)] border border-[var(--win-stroke-card)] py-1 flex flex-col"
          >
            {scopedAssets.map((asset, idx) => renderCell(asset, idx, false))}
          </div>
        ) : (
          <div
            data-testid="compact-two-column-grid"
            className="grid grid-cols-2 gap-2"
          >
            {scopedAssets.map((asset, idx) => renderCell(asset, idx, true))}
          </div>
        )}
      </div>

      {/* Rubber-band marquee box */}
      {marqueeBox && (marqueeBox.width > 4 || marqueeBox.height > 4) && (
        <div
          aria-hidden="true"
          style={marqueeBox}
          className="pointer-events-none absolute z-20 rounded-[var(--win-radius-control)] border border-[var(--accent)] bg-[var(--accent)]/14"
        />
      )}

      {/* Anchored Fluent Acrylic Version History Popover */}
      <Popover
        open={activeVersionPopover !== null && activePopoverSiblings.length > 1}
        onOpenChange={(open) => {
          if (!open) setActiveVersionPopover(null);
        }}
        anchorEl={activePopoverAnchorEl}
        placement="bottom-end"
        className="w-[300px] p-2"
      >
        {activeVersionPopover && activePopoverSiblings.length > 1 && (() => {
          const primary = resolvePrimaryVersionAsset(activePopoverSiblings);
          const newestFirst = [...activePopoverSiblings].reverse();
          const defaultBase =
            activePopoverSiblings[activePopoverSiblings.length - 2]?.id ??
            activePopoverSiblings[0]?.id;
          const defaultTarget = activePopoverSiblings[activePopoverSiblings.length - 1]?.id;

          return (
            <div data-testid="compact-version-popover" className="flex flex-col gap-2">
              <div className="flex items-center justify-between gap-2 px-1">
                <div className="inline-flex items-center gap-1.5 text-[12px] font-semibold text-[var(--text-primary)]">
                  <History16Regular className="w-3.5 h-3.5 text-[var(--accent)]" />
                  <span>历史版本 ({activePopoverSiblings.length})</span>
                </div>
                {defaultBase && defaultTarget && defaultBase !== defaultTarget && (
                  <button
                    type="button"
                    onClick={() => {
                      setActiveVersionPopover(null);
                      openQuickLookInDiff({
                        assetId: defaultTarget,
                        baseAssetId: defaultBase,
                        targetAssetId: defaultTarget,
                        mode: 'diff',
                      });
                    }}
                    className="charkle-pressable inline-flex items-center gap-1 px-2 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:bg-[var(--accent)]/20 text-[11px] font-medium text-[var(--accent)] cursor-pointer"
                  >
                    <ArrowSwap16Regular className="w-3 h-3" />
                    <span>对比最新</span>
                  </button>
                )}
              </div>

              <div className="max-h-[260px] overflow-y-auto charkle-scroll flex flex-col gap-1">
                {newestFirst.map((ver) => {
                  const vMeta = ver.richMetadata?.versionStack;
                  const vNum = vMeta?.versionNumber ?? 1;
                  const isPrimary = primary?.id === ver.id;
                  const note = cleanVersionTimelineNote(vMeta?.changeNote, vMeta?.versionLabel);
                  const editor = cleanVersionEditorName(vMeta?.editorName, null);
                  const stamp = formatVersionShortTimestamp(ver.updatedAt);

                  return (
                    <div
                      key={ver.id}
                      className={[
                        'group/ver flex items-center gap-2 px-2 py-1.5 rounded-[var(--win-radius-control)] border transition-colors duration-[83ms]',
                        isPrimary
                          ? 'bg-[var(--accent-soft)]/60 border-[var(--accent)]/30'
                          : 'bg-transparent border-transparent hover:bg-[var(--win-subtle-hover)]',
                      ].join(' ')}
                    >
                      <button
                        type="button"
                        onClick={() => {
                          setActiveVersionPopover(null);
                          openAssetPreview(ver);
                        }}
                        className="flex-1 min-w-0 flex flex-col gap-0.5 text-left cursor-pointer"
                      >
                        <div className="flex items-center gap-1.5 min-w-0">
                          <span className="text-[11.5px] font-semibold text-[var(--text-primary)] charkle-tabular">
                            v{vNum}
                          </span>
                          {isPrimary && (
                            <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--accent)]/15 text-[10px] font-semibold text-[var(--accent)]">
                              主版本
                            </span>
                          )}
                          {note && (
                            <span className="text-[11px] text-[var(--text-secondary)] truncate">
                              {note}
                            </span>
                          )}
                        </div>
                        <div className="flex items-center gap-1.5 text-[10.5px] text-[var(--text-tertiary)] charkle-tabular">
                          {editor && <span className="truncate max-w-[90px]">{editor}</span>}
                          {stamp && <span>{stamp}</span>}
                          {ver.fileSizeBytes > 0 && <span>{formatBytes(ver.fileSizeBytes)}</span>}
                        </div>
                      </button>

                      <div className="flex items-center gap-0.5 shrink-0">
                        {!isPrimary && (
                          <Tooltip content="设为主版本">
                            <button
                              type="button"
                              aria-label={`将 v${vNum} 设为主版本`}
                              onClick={() => {
                                void setPrimaryVersion(ver.id, destination).then(() => {
                                  pushToast({ message: `已将 v${vNum} 设为主版本`, tone: 'success' });
                                });
                              }}
                              className="charkle-pressable w-6 h-6 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--accent)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
                            >
                              <Pin16Regular className="w-3.5 h-3.5" />
                            </button>
                          </Tooltip>
                        )}
                        {isPrimary && (
                          <Tooltip content="当前主版本" side="top">
                            <span className="w-6 h-6 inline-flex items-center justify-center text-[var(--accent)]">
                              <Pin16Filled className="w-3.5 h-3.5" />
                            </span>
                          </Tooltip>
                        )}
                        {primary && ver.id !== primary.id && (
                          <Tooltip content="与主版本对比差异">
                            <button
                              type="button"
                              aria-label={`对比 v${vNum} 与主版本`}
                              onClick={() => {
                                setActiveVersionPopover(null);
                                openQuickLookInDiff({
                                  assetId: primary.id,
                                  baseAssetId: ver.id,
                                  targetAssetId: primary.id,
                                  mode: 'diff',
                                });
                              }}
                              className="charkle-pressable w-6 h-6 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--accent)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
                            >
                              <ArrowSwap16Regular className="w-3.5 h-3.5" />
                            </button>
                          </Tooltip>
                        )}
                      </div>
                    </div>
                  );
                })}
              </div>
            </div>
          );
        })()}
      </Popover>

      {/* Shared Windows Asset Context Menu */}
      {contextMenu && (
        <AssetCardContextMenu
          asset={contextMenu.asset}
          menuState={{
            x: contextMenu.x,
            y: contextMenu.y,
            targetIds: contextMenu.targetIds,
          }}
          isPlainWebBookmark={isPlainWebBookmark(contextMenu.asset)}
          primaryHex={contextMenu.asset.dominantColors[0]?.hex ?? null}
          onClose={() => setContextMenu(null)}
          onOpenQuickLook={() => openAssetPreview(contextMenu.asset)}
          onRequestPermDelete={(ids) => setPendingPermDeleteIds(ids)}
        />
      )}

      {/* Permanent Delete Confirm Modal */}
      <ModalShell
        open={pendingPermDeleteIds.length > 0}
        onClose={() => setPendingPermDeleteIds([])}
        title={`彻底删除 ${pendingPermDeleteIds.length} 项素材？`}
        width="sm"
        footer={
          <>
            <Button variant="standard" onClick={() => setPendingPermDeleteIds([])}>
              取消
            </Button>
            <Button
              variant="danger"
              onClick={async () => {
                const ids = [...pendingPermDeleteIds];
                setPendingPermDeleteIds([]);
                await permanentlyDeleteAssets(ids, destination);
              }}
            >
              彻底删除
            </Button>
          </>
        }
      >
        <p className="text-[13px] text-[var(--text-secondary)] leading-relaxed charkle-prose">
          彻底删除后将无法从回收站恢复。
        </p>
      </ModalShell>
    </div>
  );
};
