import React, { useEffect, useRef, useState } from 'react';
import {
  ArrowDownload16Regular,
  ArrowUpRight16Regular,
  Chat16Regular,
  Checkmark16Regular,
  Code16Regular,
  Cube16Regular,
  DocumentText16Regular,
  History16Regular,
  Image20Regular,
  Play16Filled,
  SoundWaveCircle16Regular,
  SpeakerOff16Regular,
  Star16Filled,
} from '@fluentui/react-icons';
import { getTransport, isTauriRuntime } from '../../api/transport';
import {
  Button,
  HOVER_TIMINGS,
  ModalShell,
  Tooltip,
  formatDuration,
  galleryHoverPreviewCoordinator,
  getGitHubLanguageColor,
  isLightHex,
  isSystemMotionReduced,
  type HoverDeactivateReason,
} from '../../design-system';
import {
  getEffectiveSocialAttachments,
  isPlainWebBookmark as isPlainWebBookmarkAsset,
  useCoordinatorStore,
  useLibraryStore,
} from '../../stores';
import {
  formatSocialDisplayHandle,
  hasLocalVideoOriginal,
  newerThanPrimaryCount,
  resolveSocialMediaUrl,
  type AssetRecord,
} from '../../types/domain';
import { useDndStore } from '../dnd/dndStore';
import { beginPointerDrag, wasRecentPointerDrag } from '../dnd/PointerDragContext';
import {
  GalleryAssetContextMenu as AssetCardContextMenu,
  type AssetCardContextMenuProps,
} from './GalleryAssetContextMenu';
import {
  extractDocumentPreviewSummary,
  getCachedDocumentExcerpt,
  isAlphaCapableMediaAsset,
  isInlineDocumentCardAsset,
  loadDocumentExcerpt,
  resolveDocumentFormatVisual,
} from './documentCardPreview';

export { AssetCardContextMenu, type AssetCardContextMenuProps };

export interface AssetCardProps {
  asset: AssetRecord;
  selected: boolean;
  spotlighted?: boolean;
  orderedIds: string[];
  width: number;
  height: number;
  colSpan?: number;
  isBeingResized?: boolean;
  canReorder?: boolean;
  reorderAxis?: 'masonry' | 'horizontal';
  reorderIndex?: number;
  x?: number;
  y?: number;
  zIndex?: number;
  style?: React.CSSProperties;
  onHoverChange?: (assetId: string, hovering: boolean) => void;
  cardRefCallback?: (assetId: string, el: HTMLDivElement | null) => void;
}

function fileExtensionBadge(fileName: string): string {
  const idx = fileName.lastIndexOf('.');
  if (idx < 0 || idx === fileName.length - 1) return 'FILE';
  return fileName.slice(idx + 1).toUpperCase().slice(0, 6);
}

function resolveMediaBadgeText(asset: AssetRecord): string | null {
  switch (asset.mediaKind) {
    case 'image':
      return null;
    case 'animatedImage':
      return 'GIF';
    case 'video':
      return asset.durationSeconds ? formatDuration(asset.durationSeconds) : 'VIDEO';
    case 'audio':
      return 'AUDIO';
    case 'webBookmark':
      if (asset.richMetadata?.githubRepo) return 'GITHUB';
      if (asset.richMetadata?.socialPost) {
        const platform = asset.richMetadata.socialPost.platform;
        if (platform === 'xiaohongshu') return '小红书';
        if (platform === 'douyin') return '抖音';
        return typeof platform === 'string' && platform.trim()
          ? platform.trim().toUpperCase()
          : 'SOCIAL';
      }
      if (asset.richMetadata?.webPage?.hasVideo) {
        const dur = asset.durationSeconds ?? asset.richMetadata.webPage.durationSeconds;
        return dur && dur > 0 ? formatDuration(dur) : 'VIDEO';
      }
      return 'WEB';
    case 'document':
      return asset.fileName.toLowerCase().endsWith('.swatch')
        ? null
        : fileExtensionBadge(asset.fileName);
    case 'designFile':
      return fileExtensionBadge(asset.fileName);
    case 'model3D':
      return asset.richMetadata?.model3DFormat?.toUpperCase() || '3D';
  }
}

function fallbackWaveformPeaks(seedStr: string): number[] {
  const out: number[] = [];
  for (let i = 0; i < 24; i++) {
    const code = seedStr.charCodeAt(i % Math.max(1, seedStr.length)) || 64;
    const envelope = Math.sin((i / 23) * Math.PI);
    out.push(0.2 + 0.72 * envelope * (0.45 + 0.55 * ((code % 37) / 37)));
  }
  return out;
}

const HoverVideoPreview: React.FC<{
  src: string;
  show: boolean;
  exiting: boolean;
  onReady: () => void;
  onError: () => void;
}> = ({ src, show, exiting, onReady, onError }) => {
  const videoRef = useRef<HTMLVideoElement | null>(null);
  useEffect(() => {
    if (exiting && videoRef.current) {
      try {
        videoRef.current.pause();
      } catch {
        // Ignore jsdom unimplemented pause
      }
    }
  }, [exiting]);

  useEffect(() => {
    return () => {
      const v = videoRef.current;
      if (v) {
        try {
          v.pause();
          v.removeAttribute('src');
          v.load();
        } catch {
          // Ignore jsdom unimplemented media teardown
        }
      }
    };
  }, []);

  return (
    <video
      ref={videoRef}
      src={src}
      muted
      loop
      autoPlay
      playsInline
      onLoadedData={onReady}
      onCanPlay={onReady}
      onError={onError}
      className={[
        'absolute inset-0 w-full h-full object-cover transition-opacity ease-[var(--win-ease-out)]',
        show ? 'opacity-100 duration-[250ms]' : 'opacity-0 duration-[140ms]',
      ].join(' ')}
    />
  );
};

const AssetCardPermDeleteModal: React.FC<{
  ids: string[];
  onClose: () => void;
}> = ({ ids, onClose }) => {
  const destination = useCoordinatorStore((s) => s.destination);
  const setSelection = useCoordinatorStore((s) => s.setSelection);
  const clearSelection = useCoordinatorStore((s) => s.clearSelection);
  const permanentlyDeleteAssets = useLibraryStore((s) => s.permanentlyDeleteAssets);

  return (
    <ModalShell
      open
      onClose={onClose}
      title={`彻底删除 ${ids.length} 项素材？`}
      width="sm"
      footer={
        <>
          <Button variant="standard" onClick={onClose}>
            取消
          </Button>
          <Button
            variant="danger"
            onClick={async () => {
              const targetIds = [...ids];
              onClose();
              if (targetIds.length > 0) {
                const removedSet = new Set(targetIds);
                const remaining = useCoordinatorStore
                  .getState()
                  .selectedAssetIds.filter((id) => !removedSet.has(id));
                if (remaining.length === 0) {
                  clearSelection();
                } else {
                  setSelection(remaining, remaining[0]);
                }
                await permanentlyDeleteAssets(targetIds, destination);
              }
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
  );
};

/**
 * Borderless gallery-first AssetCard matching macOS `VirtualizedMasonryView.swift` & `HoverMediaPreview.swift`:
 * - Pure artwork first; zero permanent chrome below cards
 * - 140ms hover dwell debounce + cached-only muted video/GIF preview with zero black-frame flash
 * - Procedural 7-kind cards (Swatch, GitHub, Social Post, Audio waveform, Markdown/Doc, Web Bookmark, Design/3D)
 * - Pointer-Event drag to Sidebar/Moodboards + Win32 OLE outbound drag
 * - Full macOS right-click context menu with Color HEX copy & irreversible delete confirmation
 */
export const AssetCard: React.FC<AssetCardProps> = React.memo(({
  asset,
  selected,
  spotlighted = false,
  orderedIds,
  width,
  height,
  colSpan,
  isBeingResized = false,
  canReorder = false,
  reorderAxis = 'masonry',
  reorderIndex,
  x,
  y,
  zIndex,
  style,
  onHoverChange,
  cardRefCallback,
}) => {
  const cardRef = useRef<HTMLDivElement | null>(null);
  const previewExitTimerRef = useRef<number | null>(null);
  const pointerEnteredRef = useRef(false);

  const [previewPhase, setPreviewPhase] = useState<'idle' | 'active' | 'exiting'>('idle');
  const [hoverMediaReady, setHoverMediaReady] = useState(false);
  const [hoverPreviewFailed, setHoverPreviewFailed] = useState(false);
  const [imgFailed, setImgFailed] = useState(false);
  const [socialFallbackMediaFailed, setSocialFallbackMediaFailed] = useState(false);
  const [menuState, setMenuState] = useState<{
    x: number;
    y: number;
    targetIds: string[];
  } | null>(null);
  const [permDeleteIds, setPermDeleteIds] = useState<string[] | null>(null);

  const selectAsset = useCoordinatorStore((s) => s.selectAsset);
  const openQuickLook = useCoordinatorStore((s) => s.openQuickLook);
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const mediaRevision = useLibraryStore((s) => s.mediaRevision);
  const cardThumbRevision = useLibraryStore((s) => s.thumbnailRevisions[asset.id] ?? 0);
  const stackGroupId = asset.richMetadata?.versionStack?.groupID ?? null;
  const versionStackCount = useLibraryStore((s) =>
    stackGroupId ? (s.versionStacksByGroupId[stackGroupId]?.length ?? 1) : 1,
  );
  const versionStackNewerCount = useLibraryStore((s) => {
    if (!stackGroupId) return 0;
    const sibs = s.versionStacksByGroupId[stackGroupId];
    return sibs && sibs.length >= 2 ? newerThanPrimaryCount(sibs) : 0;
  });
  const effectiveThumbRev = mediaRevision + cardThumbRevision;

  const isBeingDragged = useDndStore(
    (s) => s.pointerDrag?.kind === 'assets' && s.pointerDrag.assetIds.includes(asset.id),
  );
  const reorderDropZone = useDndStore((s) =>
    s.pointerTarget?.kind === 'assetReorder' && s.pointerTarget.assetId === asset.id
      ? s.pointerTarget.zone
      : null,
  );

  useEffect(() => {
    setImgFailed(false);
    setSocialFallbackMediaFailed(false);
    setHoverPreviewFailed(false);
    setHoverMediaReady(false);
  }, [asset.id, asset.updatedAt, effectiveThumbRev]);

  const clearExitTimer = () => {
    if (previewExitTimerRef.current !== null) {
      window.clearTimeout(previewExitTimerRef.current);
      previewExitTimerRef.current = null;
    }
  };

  useEffect(() => {
    return () => {
      clearExitTimer();
      galleryHoverPreviewCoordinator.leave(asset.id);
    };
  }, [asset.id]);

  const activateHoverPreview = () => {
    clearExitTimer();
    setPreviewPhase('active');
  };

  const deactivateHoverPreview = (reason: HoverDeactivateReason) => {
    clearExitTimer();
    if (reason === 'instant') {
      setPreviewPhase('idle');
      setHoverMediaReady(false);
      return;
    }
    setPreviewPhase('exiting');
    previewExitTimerRef.current = window.setTimeout(() => {
      previewExitTimerRef.current = null;
      setPreviewPhase('idle');
      setHoverMediaReady(false);
    }, HOVER_TIMINGS.previewFadeOutMs);
  };

  const cancelHoverPreviewNow = (
    reason: 'press' | 'drag' | 'scroll' | 'quicklook' | 'contextmenu',
  ) => {
    clearExitTimer();
    setPreviewPhase('idle');
    setHoverMediaReady(false);
    galleryHoverPreviewCoordinator.cancelAll(reason);
  };

  const setMergedRef = (el: HTMLDivElement | null) => {
    cardRef.current = el;
    cardRefCallback?.(asset.id, el);
  };

  const transport = getTransport();
  const rawThumbUrl = transport.thumbnailUrl(asset.id, 'grid520');
  const thumbVersion =
    effectiveThumbRev > 0
      ? `${asset.updatedAt ?? ''}-${effectiveThumbRev}`
      : asset.updatedAt
        ? String(asset.updatedAt)
        : '';
  const thumbUrl =
    thumbVersion &&
    !rawThumbUrl.startsWith('data:') &&
    !rawThumbUrl.startsWith('blob:')
      ? `${rawThumbUrl}${rawThumbUrl.includes('?') ? '&' : '?'}v=${encodeURIComponent(thumbVersion)}`
      : rawThumbUrl;

  const gh = asset.richMetadata?.githubRepo;
  const social = asset.richMetadata?.socialPost;
  const isXiaohongshu = social?.platform === 'xiaohongshu';
  const isDouyin = social?.platform === 'douyin';
  const isVerticalSocialFeed = isXiaohongshu || isDouyin;
  const isSwatch = asset.fileName.toLowerCase().endsWith('.swatch');
  const isAudio = asset.mediaKind === 'audio';
  const isInlineDoc = isInlineDocumentCardAsset(asset);
  const isAlphaCapable = isAlphaCapableMediaAsset(asset);
  const directDocText = isInlineDoc
    ? (asset.richMetadata?.textExcerpt?.trim() || asset.ocrText?.trim() || '')
    : '';
  const docExcerptCacheKey = `${asset.id}:${asset.contentHash}:${asset.updatedAt ?? ''}:${asset.isLocalOriginalCached ? '1' : '0'}`;
  const [lazyDocText, setLazyDocText] = useState<string | null>(() =>
    isInlineDoc && !directDocText
      ? (getCachedDocumentExcerpt(docExcerptCacheKey, transport) ?? null)
      : null,
  );

  useEffect(() => {
    if (!isInlineDoc || directDocText) {
      setLazyDocText(null);
      return;
    }
    const cached = getCachedDocumentExcerpt(docExcerptCacheKey, transport);
    if (cached !== undefined) {
      setLazyDocText(cached);
      return;
    }
    let cancelled = false;
    void loadDocumentExcerpt(
      docExcerptCacheKey,
      () => transport.readAssetTextContent(asset.id),
      transport,
    ).then((loaded) => {
      if (!cancelled) setLazyDocText(loaded);
    });
    return () => {
      cancelled = true;
    };
  }, [isInlineDoc, directDocText, docExcerptCacheKey, asset.id, transport]);

  const hasBoundLocalVideo = asset.mediaKind === 'webBookmark' && hasLocalVideoOriginal(asset);
  const isPlainWebBookmark = isPlainWebBookmarkAsset(asset);

  const supportsHoverPlayback =
    !gh &&
    !social &&
    asset.isLocalOriginalCached &&
    (asset.mediaKind === 'video' || asset.mediaKind === 'animatedImage' || hasBoundLocalVideo);

  const canHoverLivePreview =
    previewPhase !== 'idle' && !hoverPreviewFailed && supportsHoverPlayback;
  const showHoverOverlay = previewPhase === 'active' && hoverMediaReady;

  const cachedOriginalUrl = canHoverLivePreview
    ? transport.originalUrl(asset.id, { cachedOnly: true })
    : null;

  const resolveTargetIds = () => {
    const latestSel = useCoordinatorStore.getState().selectedAssetIds;
    return selected && latestSel.length > 1 ? latestSel : [asset.id];
  };

  const primaryHex = asset.dominantColors[0]?.hex ?? null;
  const secondaryHex = asset.dominantColors[1]?.hex ?? null;
  const cardBackdropHex = primaryHex ?? (isAudio ? '#17191D' : '');
  const paletteHexes = asset.dominantColors
    .slice(0, 3)
    .map((swatch) => swatch.hex)
    .join(',');
  const rendersProceduralHeader =
    isSwatch ||
    Boolean(gh) ||
    (Boolean(social) && imgFailed) ||
    isAudio ||
    isInlineDoc ||
    (imgFailed && (asset.mediaKind === 'document' || isPlainWebBookmark));
  const mediaBadge = rendersProceduralHeader ? null : resolveMediaBadgeText(asset);
  const showHoverCaption =
    !isSwatch &&
    !gh &&
    !social &&
    !isAudio &&
    !isInlineDoc &&
    (asset.mediaKind === 'image' ||
      asset.mediaKind === 'animatedImage' ||
      asset.mediaKind === 'video');

  const bookmarkDomain = isPlainWebBookmark
    ? (asset.sourceDomain ??
      (() => {
        try {
          return asset.sourceURL
            ? new URL(asset.sourceURL).host.replace(/^www\./i, '')
            : 'web.link';
        } catch {
          return 'web.link';
        }
      })())
    : null;

  const handleOpenQuickLook = () => {
    cancelHoverPreviewNow('quicklook');
    if (isPlainWebBookmark && asset.sourceURL) {
      void transport
        .openExternalUrl(asset.sourceURL)
        .then(() => {
          pushToast({
            message: `已在默认浏览器中打开 ${bookmarkDomain ?? '网页书签'}`,
            tone: 'info',
          });
        })
        .catch((err) => {
          pushToast({
            message: err instanceof Error ? err.message : '无法打开网页链接',
            tone: 'error',
          });
        });
      void transport.markAssetOpened(asset.id);
      return;
    }
    const rect = cardRef.current?.getBoundingClientRect();
    openQuickLook(
      asset.id,
      rect
        ? { left: rect.left, top: rect.top, width: rect.width, height: rect.height }
        : null,
    );
  };

  const renderProceduralFallback = () => {
    if (asset.mediaKind === 'video') {
      return (
        <div
          className="w-full h-full flex flex-col items-center justify-center gap-2"
          style={{
            background: `linear-gradient(180deg, ${primaryHex ?? '#2B2F36'}99 0%, #17191D 100%)`,
          }}
        >
          <div className="h-9 w-9 rounded-full bg-black/45 border border-white/25 flex items-center justify-center text-white">
            <Play16Filled className="w-4 h-4 translate-x-[1px]" />
          </div>
          {asset.durationSeconds ? (
            <span className="text-[11px] font-medium charkle-mono charkle-tabular text-white/80">
              {formatDuration(asset.durationSeconds)}
            </span>
          ) : null}
        </div>
      );
    }

    if (asset.mediaKind === 'designFile' || asset.mediaKind === 'model3D') {
      const ext =
        asset.mediaKind === 'model3D'
          ? asset.richMetadata?.model3DFormat?.toUpperCase() || '3D'
          : fileExtensionBadge(asset.fileName);
      const accentHex = primaryHex ?? '#5C6B73';
      return (
        <div className="w-full h-full relative flex flex-col items-center justify-center gap-2 p-3 bg-[var(--bg-elevated)]">
          <div
            aria-hidden="true"
            className="pointer-events-none absolute inset-3 border border-dashed border-black/[0.06] dark:border-white/[0.06] rounded-[var(--radius-card-inner)]"
          />
          <span
            className="px-2.5 py-1 rounded-[var(--radius-card-inner)] text-[12px] font-bold charkle-mono"
            style={{
              backgroundColor: accentHex,
              color: isLightHex(accentHex) ? 'rgba(0,0,0,0.86)' : '#ffffff',
            }}
          >
            {ext}
          </span>
          <span className="text-[11px] font-medium text-[var(--text-secondary)] truncate max-w-full">
            {asset.title}
          </span>
        </div>
      );
    }

    if (asset.mediaKind === 'document') {
      const docStyle = resolveDocumentFormatVisual(asset);
      return (
        <div
          data-testid="asset-card-document-preview"
          data-document-format={docStyle.ext}
          className="charkle-doc-card w-full h-full flex flex-col overflow-hidden"
        >
          <div
            aria-hidden="true"
            className="h-[3px] w-full shrink-0"
            style={{ backgroundColor: docStyle.accentColor }}
          />
          <div className="px-3 pt-2.5 pb-2 bg-[var(--win-doc-header-surface)] border-b border-[var(--win-doc-divider)] flex items-center gap-2 min-w-0 shrink-0">
            <span
              aria-hidden="true"
              className="h-5 w-5 rounded-[var(--win-radius-control)] inline-flex items-center justify-center shrink-0"
              style={{
                backgroundColor: docStyle.accentSoft,
                color: docStyle.accentColor,
              }}
            >
              <DocumentText16Regular className="w-3.5 h-3.5" />
            </span>
            <span className="text-[12px] font-semibold text-[var(--text-primary)] truncate flex-1 min-w-0 leading-tight">
              {asset.title}
            </span>
            <span className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] border border-[var(--win-doc-page-outline)] text-[9.5px] font-bold charkle-mono text-[var(--text-primary)] shrink-0 leading-none">
              {docStyle.ext}
            </span>
          </div>
          <div className="px-3 pt-2 pb-2.5 flex-1 min-h-0 flex flex-col gap-1.5 overflow-hidden">
            {asset.notes ? (
              <p className="text-[11px] text-[var(--text-secondary)] line-clamp-5 leading-[1.55] break-words charkle-prose">
                {asset.notes}
              </p>
            ) : (
              <div className="flex flex-col gap-2 pt-1">
                <div className="h-[5px] rounded-full bg-black/[0.10] dark:bg-white/[0.14] w-11/12" />
                <div className="h-[5px] rounded-full bg-black/[0.08] dark:bg-white/[0.11] w-full" />
                <div className="h-[5px] rounded-full bg-black/[0.07] dark:bg-white/[0.09] w-4/5" />
                <div className="h-[5px] rounded-full bg-black/[0.05] dark:bg-white/[0.07] w-3/5" />
              </div>
            )}
          </div>
        </div>
      );
    }

    if (isPlainWebBookmark) {
      const domain =
        asset.sourceDomain ??
        (() => {
          try {
            return asset.sourceURL ? new URL(asset.sourceURL).host : 'web.link';
          } catch {
            return 'web.link';
          }
        })();
      const accentHex = primaryHex ?? '#5C6B73';
      return (
        <div className="w-full h-full relative flex flex-col justify-between p-3.5 bg-[var(--bg-elevated)]">
          <div
            className="absolute inset-x-0 top-0 h-[3px]"
            style={{ backgroundColor: accentHex }}
          />
          <div className="flex items-center gap-1.5 min-w-0">
            <span
              className="h-2 w-2 rounded-full shrink-0"
              style={{ backgroundColor: accentHex }}
            />
            <span className="text-[11px] font-medium charkle-mono text-[var(--text-secondary)] truncate flex-1">
              {domain}
            </span>
            <ArrowUpRight16Regular className="w-3 h-3 text-[var(--text-tertiary)] shrink-0" />
          </div>
          <div className="my-auto py-1">
            <div className="text-[13px] font-semibold text-[var(--text-primary)] line-clamp-3 leading-snug">
              {asset.title}
            </div>
            {asset.notes && (
              <p className="mt-1 text-[11px] text-[var(--text-secondary)] line-clamp-2 leading-relaxed">
                {asset.notes}
              </p>
            )}
          </div>
        </div>
      );
    }

    // Editorial dominant-color placeholder for images/GIFs without raster
    const lightBg = isLightHex(primaryHex ?? '#DCDAD4');
    return (
      <div
        className="w-full h-full flex flex-col items-center justify-center gap-2 p-3 text-center"
        style={{
          background: `linear-gradient(135deg, ${primaryHex ?? '#DCDAD4'}E0 0%, ${secondaryHex ?? '#EAE8E2'}F0 100%)`,
          color: lightBg ? 'rgba(0,0,0,0.62)' : 'rgba(255,255,255,0.82)',
        }}
      >
        <Image20Regular className="w-5 h-5 opacity-70 shrink-0" />
        <span className="text-[11px] font-medium line-clamp-2 max-w-full break-words leading-snug">
          {asset.title}
        </span>
        {asset.dominantColors.length >= 2 && (
          <div className="flex items-center gap-1">
            {asset.dominantColors.slice(0, 4).map((swatch) => (
              <span
                key={swatch.hex}
                className="h-2 w-2 rounded-full border border-white/45"
                style={{ backgroundColor: swatch.hex }}
              />
            ))}
          </div>
        )}
      </div>
    );
  };

  return (
    <>
      <div
        ref={setMergedRef}
        role="button"
        tabIndex={0}
        aria-selected={selected}
        data-asset-id={asset.id}
        data-asset-card-id={asset.id}
        data-card-col-span={colSpan ?? 1}
        data-card-resizing={isBeingResized ? 'true' : undefined}
        data-reorder-asset-id={canReorder ? asset.id : undefined}
        data-reorder-axis={canReorder ? reorderAxis : undefined}
        data-reorder-index={canReorder && reorderIndex !== undefined ? reorderIndex : undefined}
        data-reorder-label={canReorder ? asset.title : undefined}
        data-reorder-drop-zone={reorderDropZone ?? undefined}
        data-asset-hex={cardBackdropHex}
        data-asset-colors={paletteHexes || undefined}
        onPointerDown={(e) => {
          cancelHoverPreviewNow('press');
          if ((e.target as HTMLElement).closest('button')) return;
          beginPointerDrag(e, {
            kind: 'assets',
            assetIds: resolveTargetIds(),
            previewAssetId: asset.id,
            title: asset.title,
            sourceIndex: reorderIndex,
          });
        }}
        onPointerEnter={(e) => {
          pointerEnteredRef.current = true;
          if (e.pointerType === 'touch') return;
          setHoverPreviewFailed(false);
          if (supportsHoverPlayback && !isSystemMotionReduced()) {
            galleryHoverPreviewCoordinator.enter(
              asset.id,
              e.clientX,
              e.clientY,
              activateHoverPreview,
              deactivateHoverPreview,
            );
          }
        }}
        onPointerMove={(e) => {
          if (e.pointerType === 'touch') return;
          if (supportsHoverPlayback && !isSystemMotionReduced()) {
            galleryHoverPreviewCoordinator.move(asset.id, e.clientX, e.clientY);
          }
        }}
        onPointerLeave={(e) => {
          pointerEnteredRef.current = false;
          if (e.pointerType === 'touch') return;
          galleryHoverPreviewCoordinator.leave(asset.id);
        }}
        onMouseEnter={(e) => {
          setHoverPreviewFailed(false);
          onHoverChange?.(asset.id, true);
          if (!pointerEnteredRef.current && supportsHoverPlayback && !isSystemMotionReduced()) {
            galleryHoverPreviewCoordinator.enter(
              asset.id,
              e.clientX,
              e.clientY,
              activateHoverPreview,
              deactivateHoverPreview,
            );
          }
        }}
        onMouseLeave={() => {
          pointerEnteredRef.current = false;
          galleryHoverPreviewCoordinator.leave(asset.id);
          onHoverChange?.(asset.id, false);
        }}
        onClick={(e) => {
          e.stopPropagation();
          if (wasRecentPointerDrag()) return;
          selectAsset(asset.id, orderedIds, {
            multi: e.ctrlKey || e.metaKey,
            range: e.shiftKey,
          });
        }}
        onDoubleClick={(e) => {
          e.stopPropagation();
          cancelHoverPreviewNow('quicklook');
          selectAsset(asset.id, orderedIds);
          const rect = cardRef.current?.getBoundingClientRect();
          void useLibraryStore.getState().activateAssetFromDoubleClick(asset, {
            preferStackPrimary: true,
            originRect: rect
              ? { left: rect.left, top: rect.top, width: rect.width, height: rect.height }
              : null,
          });
        }}
        onContextMenu={(e) => {
          e.preventDefault();
          e.stopPropagation();
          cancelHoverPreviewNow('contextmenu');
          const latestSel = useCoordinatorStore.getState().selectedAssetIds;
          let snapshotIds: string[];
          if (latestSel.includes(asset.id) && latestSel.length > 1) {
            snapshotIds = [...latestSel];
          } else {
            if (!latestSel.includes(asset.id) || latestSel.length !== 1) {
              selectAsset(asset.id, orderedIds);
            }
            snapshotIds = [asset.id];
          }
          setMenuState({ x: e.clientX, y: e.clientY, targetIds: snapshotIds });
        }}
        onKeyDown={(e) => {
          if (e.key === 'Enter') {
            e.preventDefault();
            handleOpenQuickLook();
          }
        }}
        style={{
          width,
          height,
          ...(x !== undefined && y !== undefined
            ? {
                position: 'absolute' as const,
                transform: `translate3d(${x}px, ${y}px, 0)`,
                top: 0,
                left: 0,
                zIndex: zIndex ?? 1,
              }
            : null),
          ...style,
        }}
        className={[
          'group relative overflow-hidden rounded-[var(--win-radius-card)] bg-[var(--bg-elevated)] select-none cursor-pointer outline-none',
          'transition-[box-shadow] duration-[167ms] ease-[var(--win-ease-out)]',
          'focus-visible:ring-2 focus-visible:ring-[var(--accent)]',
          isBeingDragged ? 'opacity-45' : '',
          spotlighted ? 'charkle-spotlight-pulse' : '',
          isBeingResized
            ? 'ring-2 ring-[var(--accent)] shadow-[0_8px_22px_rgba(0,0,0,0.22)]'
            : reorderDropZone
              ? 'ring-2 ring-[var(--accent)]/80 shadow-[0_6px_18px_rgba(0,0,0,0.16)]'
            : selected
              ? 'ring-2 ring-[var(--accent)] shadow-[0_4px_14px_rgba(0,0,0,0.16)]'
            : isInlineDoc
              ? 'ring-1 ring-[var(--win-doc-border)] shadow-[0_1px_4px_rgba(0,0,0,0.08)] dark:shadow-[0_2px_10px_rgba(0,0,0,0.34)] hover:ring-[var(--win-doc-border-hover)] hover:shadow-[0_6px_16px_rgba(0,0,0,0.14)]'
              : 'ring-1 ring-[var(--win-card-frame-stroke)] shadow-[0_1px_3px_rgba(0,0,0,0.06)] dark:shadow-[0_2px_8px_rgba(0,0,0,0.28)] hover:ring-[var(--win-card-frame-stroke-hover)] hover:shadow-[0_6px_16px_rgba(0,0,0,0.12)]',
        ].join(' ')}
      >
        {/* Primary media stage */}
        {isSwatch ? (
          (() => {
            const hex = (primaryHex ?? '#5C6B73').toUpperCase();
            const light = isLightHex(hex);
            return (
              <div
                className="w-full h-full flex flex-col justify-end p-3"
                style={{ backgroundColor: hex }}
              >
                <div
                  className="text-[13px] font-semibold charkle-mono leading-tight"
                  style={{ color: light ? 'rgba(0,0,0,0.84)' : 'rgba(255,255,255,0.92)' }}
                >
                  {hex}
                </div>
                {asset.title.toUpperCase() !== hex && (
                  <div
                    className="text-[11px] font-medium truncate mt-0.5"
                    style={{ color: light ? 'rgba(0,0,0,0.60)' : 'rgba(255,255,255,0.72)' }}
                  >
                    {asset.title}
                  </div>
                )}
              </div>
            );
          })()
        ) : gh ? (
          <div className="w-full h-full relative p-3.5 flex flex-col justify-between bg-[var(--bg-elevated)]">
            <div
              className="absolute inset-x-0 top-0 h-[3px]"
              style={{ backgroundColor: getGitHubLanguageColor(gh.language) }}
            />
            <div className="flex items-start justify-between gap-2">
              <div className="flex items-center gap-1.5 text-[11px] font-medium text-[var(--text-secondary)] min-w-0">
                <Code16Regular className="w-3.5 h-3.5 shrink-0" />
                <span className="truncate">{gh.owner}</span>
              </div>
              {gh.language && (
                <span className="inline-flex items-center gap-1 text-[11px] text-[var(--text-secondary)] shrink-0">
                  <span
                    className="h-2 w-2 rounded-full"
                    style={{ backgroundColor: getGitHubLanguageColor(gh.language) }}
                  />
                  {gh.language}
                </span>
              )}
            </div>
            <div className="my-auto py-1">
              <div className="text-[13.5px] font-semibold text-[var(--text-primary)] truncate">
                {gh.repo}
              </div>
              {gh.description && (
                <p className="mt-1 text-[11.5px] text-[var(--text-secondary)] line-clamp-3 leading-relaxed charkle-prose">
                  {gh.description}
                </p>
              )}
            </div>
            <div className="flex items-center justify-between text-[11px] text-[var(--text-tertiary)] charkle-tabular">
              <span>★ {gh.stars.toLocaleString()}</span>
              {gh.license && <span className="truncate max-w-[110px]">{gh.license}</span>}
            </div>
          </div>
        ) : social ? (
          !imgFailed ? (
            <div
              className="w-full h-full relative"
              style={{
                backgroundColor: primaryHex ? `${primaryHex}40` : 'var(--bg-subtle)',
              }}
            >
              <img
                src={thumbUrl}
                alt={asset.title}
                loading="lazy"
                decoding="async"
                draggable={false}
                onError={() => setImgFailed(true)}
                className="w-full h-full object-cover charkle-media-zoom"
              />
            </div>
          ) : isVerticalSocialFeed ? (
            (() => {
              const avatarSrc = resolveSocialMediaUrl(social.authorAvatarURL, isTauriRuntime());
              const displayHandle = formatSocialDisplayHandle(social);
              const accentBarBg = isDouyin ? '#161823' : '#FF2442';
              const monogramFallback = isDouyin ? '抖' : '小';
              return (
                <div className="w-full h-full relative p-3.5 flex flex-col justify-between bg-[var(--bg-elevated)]">
                  <div
                    className="absolute inset-x-0 top-0 h-[3px]"
                    style={{ backgroundColor: accentBarBg }}
                  />
                  <div className="flex items-center justify-between gap-2 pt-0.5">
                    <div className="flex items-center gap-1.5 min-w-0">
                      {avatarSrc ? (
                        <img
                          src={avatarSrc}
                          alt=""
                          referrerPolicy="no-referrer"
                          draggable={false}
                          className="h-5 w-5 rounded-full object-cover shrink-0 bg-[var(--bg-subtle)]"
                        />
                      ) : (
                        <span
                          style={{ backgroundColor: accentBarBg }}
                          className="h-5 w-5 rounded-full text-white text-[10px] font-bold inline-flex items-center justify-center shrink-0"
                        >
                          {(social.authorName || monogramFallback).slice(0, 1).toUpperCase()}
                        </span>
                      )}
                      <span className="text-[12px] font-semibold text-[var(--text-primary)] truncate">
                        {social.authorName}
                      </span>
                    </div>
                  </div>
                  <div className="my-auto py-1.5 flex flex-col gap-1">
                    <div className="text-[13px] font-semibold text-[var(--text-primary)] line-clamp-3 leading-snug">
                      {social.articleTitle || social.bodyText || asset.title}
                    </div>
                    {social.articleTitle && social.bodyText.trim() && (
                      <p className="text-[11px] text-[var(--text-secondary)] line-clamp-3 leading-relaxed charkle-prose">
                        {social.bodyText}
                      </p>
                    )}
                  </div>
                  <div className="flex items-center justify-between gap-2 text-[11px] text-[var(--text-tertiary)] charkle-tabular">
                    <span className="truncate">{displayHandle ?? social.authorName}</span>
                    {social.likeCount != null && (
                      <span
                        className={[
                          'shrink-0 font-medium',
                          isDouyin ? 'text-[#FE2C55]/90' : 'text-[#FF2442]/90',
                        ].join(' ')}
                      >
                        ♥ {social.likeCount.toLocaleString()}
                      </span>
                    )}
                  </div>
                </div>
              );
            })()
          ) : (
            (() => {
              const inTauri = isTauriRuntime();
              const avatarSrc = resolveSocialMediaUrl(social.authorAvatarURL, inTauri);
              const displayHandle = formatSocialDisplayHandle(social);
              const firstAtt = getEffectiveSocialAttachments(social)[0];
              const fallbackPreviewRaw = firstAtt
                ? firstAtt.kind === 'photo'
                  ? firstAtt.thumbnailURL || firstAtt.url
                  : firstAtt.thumbnailURL
                : undefined;
              const fallbackPreviewSrc = resolveSocialMediaUrl(fallbackPreviewRaw, inTauri);
              const showFallbackPreview = Boolean(fallbackPreviewSrc && !socialFallbackMediaFailed);
              return (
                <div className="w-full h-full relative p-3.5 flex flex-col justify-between gap-2 bg-[var(--bg-elevated)]">
                  <div
                    className="absolute inset-x-0 top-0 h-[3px]"
                    style={{ backgroundColor: primaryHex ?? 'var(--accent)' }}
                  />
                  <div className="flex items-center justify-between gap-2 shrink-0">
                    <div className="flex items-center gap-2 min-w-0">
                      {avatarSrc ? (
                        <img
                          src={avatarSrc}
                          alt=""
                          referrerPolicy="no-referrer"
                          draggable={false}
                          className="h-5 w-5 rounded-full object-cover shrink-0 bg-[var(--bg-subtle)]"
                        />
                      ) : null}
                      <span className="text-[12px] font-semibold text-[var(--text-primary)] truncate">
                        {social.authorName}
                      </span>
                    </div>
                    <Chat16Regular className="w-3.5 h-3.5 text-[var(--text-tertiary)] shrink-0" />
                  </div>
                  <p
                    className={[
                      'text-[12px] text-[var(--text-secondary)] leading-relaxed charkle-prose',
                      showFallbackPreview ? 'line-clamp-2 shrink-0' : 'line-clamp-4 my-auto',
                    ].join(' ')}
                  >
                    {social.bodyText}
                  </p>
                  {showFallbackPreview && fallbackPreviewSrc && (
                    <div className="relative flex-1 min-h-[72px] w-full rounded-[var(--radius-card-inner)] overflow-hidden bg-[var(--bg-subtle)]">
                      <img
                        src={fallbackPreviewSrc}
                        alt=""
                        referrerPolicy="no-referrer"
                        draggable={false}
                        onError={() => setSocialFallbackMediaFailed(true)}
                        className="w-full h-full object-cover"
                      />
                    </div>
                  )}
                  {displayHandle && (
                    <div className="text-[11px] text-[var(--text-tertiary)] truncate shrink-0">
                      {displayHandle}
                    </div>
                  )}
                </div>
              );
            })()
          )
        ) : isAudio ? (
          <div className="w-full h-full p-3.5 flex flex-col justify-between bg-[var(--bg-elevated)]">
            <div className="flex items-center justify-between text-[11px] text-[var(--text-secondary)]">
              <SoundWaveCircle16Regular
                className="w-4 h-4 shrink-0"
                style={{ color: primaryHex ?? 'var(--accent)' }}
              />
              {asset.durationSeconds ? (
                <span className="charkle-mono charkle-tabular">
                  {formatDuration(asset.durationSeconds)}
                </span>
              ) : null}
            </div>
            <div className="flex items-center gap-[2.5px] h-11 px-0.5">
              {(asset.waveformPeaks.length > 0
                ? asset.waveformPeaks.slice(0, 28)
                : fallbackWaveformPeaks(asset.id)
              ).map((peak, i) => {
                const amp = Math.max(0.16, Math.min(1, peak));
                return (
                  <span
                    key={i}
                    className="flex-1 rounded-full"
                    style={{
                      height: `${Math.round(amp * 100)}%`,
                      backgroundColor: primaryHex ?? 'var(--accent)',
                      opacity: 0.55 + amp * 0.45,
                    }}
                  />
                );
              })}
            </div>
            <div className="text-[12px] font-medium text-[var(--text-primary)] truncate">
              {asset.title}
            </div>
          </div>
        ) : isInlineDoc ? (
          (() => {
            const docStyle = resolveDocumentFormatVisual(asset);
            const resolvedText = directDocText || lazyDocText || '';
            const summary = extractDocumentPreviewSummary(
              resolvedText,
              asset.title,
              Boolean(asset.richMetadata?.isMarkdown),
            );
            const maxParagraphs =
              height >= 360 ? 6 : height >= 280 ? 4 : height >= 200 ? 3 : height >= 135 ? 2 : 1;
            const visibleParagraphs = summary.paragraphs.slice(0, maxParagraphs);
            const showArticleHeading = Boolean(summary.articleHeading) && height >= 104;
            const fallbackNotes = !resolvedText && asset.notes?.trim() ? asset.notes.trim() : '';
            return (
              <div
                data-testid="asset-card-document-preview"
                data-document-format={docStyle.ext}
                className="charkle-doc-card w-full h-full relative flex flex-col overflow-hidden"
              >
                <div
                  aria-hidden="true"
                  className="h-[3px] w-full shrink-0"
                  style={{ backgroundColor: docStyle.accentColor }}
                />
                <div className="px-3 pt-2.5 pb-2 bg-[var(--win-doc-header-surface)] border-b border-[var(--win-doc-divider)] flex items-center gap-2 min-w-0 shrink-0">
                  {docStyle.isWord ? (
                    <span
                      aria-hidden="true"
                      className="h-5 w-5 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[11px] font-bold text-white shrink-0 shadow-[inset_0_0_0_1px_rgba(255,255,255,0.22)]"
                      style={{ backgroundColor: docStyle.accentColor }}
                    >
                      W
                    </span>
                  ) : (
                    <span
                      aria-hidden="true"
                      className="h-5 w-5 rounded-[var(--win-radius-control)] inline-flex items-center justify-center shrink-0"
                      style={{
                        backgroundColor: docStyle.accentSoft,
                        color: docStyle.accentColor,
                      }}
                    >
                      <DocumentText16Regular className="w-3.5 h-3.5" />
                    </span>
                  )}
                  <span className="text-[12px] font-semibold text-[var(--text-primary)] truncate flex-1 min-w-0 leading-tight">
                    {asset.title}
                  </span>
                  <span className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] border border-[var(--win-doc-page-outline)] text-[9.5px] font-bold charkle-mono text-[var(--text-primary)] shrink-0 leading-none">
                    {docStyle.ext}
                  </span>
                </div>
                <div className="relative flex-1 min-h-0 px-3 pt-2 pb-2.5 overflow-hidden flex flex-col gap-1.5">
                  {showArticleHeading && (
                    <div className="text-[11.5px] font-semibold text-[var(--text-primary)] line-clamp-2 leading-snug shrink-0">
                      {summary.articleHeading}
                    </div>
                  )}
                  {visibleParagraphs.length > 0 ? (
                    <div className="flex flex-col gap-1.5 min-h-0 overflow-hidden">
                      {visibleParagraphs.map((paragraph, idx) => (
                        <p
                          key={idx}
                          className={[
                            'text-[11px] text-[var(--text-secondary)] leading-[1.55] break-words charkle-prose',
                            visibleParagraphs.length === 1
                              ? height >= 260
                                ? 'line-clamp-7'
                                : 'line-clamp-5'
                              : idx === 0
                                ? 'line-clamp-3'
                                : 'line-clamp-2',
                          ].join(' ')}
                        >
                          {paragraph}
                        </p>
                      ))}
                    </div>
                  ) : fallbackNotes ? (
                    <p className="text-[11px] text-[var(--text-secondary)] line-clamp-5 leading-[1.55] break-words charkle-prose">
                      {fallbackNotes}
                    </p>
                  ) : (
                    <div className="flex flex-col gap-2 pt-1">
                      <div className="h-[5px] rounded-full bg-black/[0.10] dark:bg-white/[0.14] w-11/12" />
                      <div className="h-[5px] rounded-full bg-black/[0.08] dark:bg-white/[0.11] w-full" />
                      <div className="h-[5px] rounded-full bg-black/[0.07] dark:bg-white/[0.09] w-4/5" />
                      <div className="h-[5px] rounded-full bg-black/[0.05] dark:bg-white/[0.07] w-3/5" />
                    </div>
                  )}
                  <div
                    aria-hidden="true"
                    className="pointer-events-none absolute inset-x-0 bottom-0 h-5 bg-gradient-to-t from-[var(--win-doc-surface)] via-[var(--win-doc-surface)]/80 to-transparent"
                  />
                </div>
              </div>
            );
          })()
        ) : imgFailed ? (
          renderProceduralFallback()
        ) : (
          <div
            data-alpha-stage={isAlphaCapable ? 'true' : undefined}
            className={[
              'w-full h-full relative',
              isAlphaCapable ? 'charkle-alpha-stage' : '',
            ].join(' ')}
            style={
              isAlphaCapable
                ? undefined
                : {
                    backgroundColor:
                      primaryHex && !isLightHex(primaryHex)
                        ? `${primaryHex}38`
                        : 'var(--bg-subtle)',
                  }
            }
          >
            <img
              src={thumbUrl}
              alt={asset.title}
              loading="lazy"
              decoding="async"
              draggable={false}
              onError={() => setImgFailed(true)}
              className="block w-full h-full object-cover charkle-media-zoom"
            />

            {/* Strictly cached-only muted hover live preview (500ms cold / 60ms warm + velocity gate) */}
            {canHoverLivePreview &&
              cachedOriginalUrl &&
              (asset.mediaKind === 'video' || hasBoundLocalVideo) && (
              <>
                <HoverVideoPreview
                  src={cachedOriginalUrl}
                  show={showHoverOverlay}
                  exiting={previewPhase === 'exiting'}
                  onReady={() => setHoverMediaReady(true)}
                  onError={() => setHoverPreviewFailed(true)}
                />
                {showHoverOverlay && width >= 92 && height >= 64 && (
                  <span
                    aria-hidden="true"
                    className="pointer-events-none absolute top-1.5 right-1.5 z-10 h-5 w-5 rounded-full bg-black/55 text-white/90 inline-flex items-center justify-center"
                  >
                    <SpeakerOff16Regular className="w-3 h-3" />
                  </span>
                )}
              </>
            )}
            {canHoverLivePreview && cachedOriginalUrl && asset.mediaKind === 'animatedImage' && (
              <img
                src={cachedOriginalUrl}
                alt={asset.title}
                draggable={false}
                onLoad={() => setHoverMediaReady(true)}
                onError={() => setHoverPreviewFailed(true)}
                className={[
                  'absolute inset-0 w-full h-full object-cover transition-opacity ease-[var(--win-ease-out)]',
                  showHoverOverlay ? 'opacity-100 duration-[250ms]' : 'opacity-0 duration-[140ms]',
                ].join(' ')}
              />
            )}

            {/* Plain web bookmark domain pill + external-link indicator on hover */}
            {isPlainWebBookmark && bookmarkDomain && (
              <div className="pointer-events-none absolute inset-x-2 bottom-2 flex items-center justify-between gap-1.5">
                <span className="max-w-[calc(100%-26px)] h-[20px] px-2 rounded-[var(--win-radius-control)] bg-black/78 border border-white/15 text-white/95 text-[10px] font-medium charkle-mono inline-flex items-center gap-1.5 truncate">
                  <span
                    className="h-1.5 w-1.5 rounded-full shrink-0"
                    style={{ backgroundColor: primaryHex ?? '#74A9FF' }}
                  />
                  <span className="truncate">{bookmarkDomain}</span>
                </span>
                <span
                  aria-hidden="true"
                  className="h-[20px] w-[20px] rounded-[var(--win-radius-control)] bg-black/78 border border-white/15 text-white/95 inline-flex items-center justify-center shrink-0 opacity-0 group-hover:opacity-100 transition-opacity duration-150"
                >
                  <ArrowUpRight16Regular className="w-3 h-3" />
                </span>
              </div>
            )}
          </div>
        )}

        {/* Crisp inset hairline border keeping dark/transparent/bright edges readable in both themes */}
        {!selected && !isInlineDoc && !isSwatch && (
          <div
            aria-hidden="true"
            data-testid="asset-card-readable-frame"
            className="pointer-events-none absolute inset-0 rounded-[inherit] ring-1 ring-inset ring-[var(--win-card-inset-stroke)]"
          />
        )}

        {/* Top-left selection checkbox (22x22) */}
        <button
          type="button"
          aria-label={selected ? '取消选中' : '选中素材'}
          onClick={(e) => {
            e.stopPropagation();
            selectAsset(asset.id, orderedIds, { multi: true });
          }}
          className={[
            'charkle-pressable absolute top-1.5 left-1.5 h-[22px] w-[22px] rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer border',
            selected
              ? 'bg-[var(--accent)] border-white/45 text-[var(--accent-text)] opacity-100 charkle-micro-pop'
              : 'bg-black/42 border-white/65 text-white opacity-0 group-hover:opacity-100',
          ].join(' ')}
        >
          {selected && <Checkmark16Regular className="w-3.5 h-3.5" />}
        </button>

        {/* Top-right unified single badge (at most 1 compact pill; dot color differentiates cached vs online-only, detailed status in Tooltip) */}
        {!(
          canHoverLivePreview &&
          hoverMediaReady &&
          (asset.mediaKind === 'video' || hasBoundLocalVideo)
        ) &&
          (() => {
            const isOnlineBookmarkVideo =
              !hasBoundLocalVideo &&
              asset.mediaKind === 'webBookmark' &&
              Boolean(social?.hasVideo || asset.richMetadata?.webPage?.hasVideo);
            const badgeTooltip = hasBoundLocalVideo
              ? `${mediaBadge ?? '视频'}，已缓存本地视频（${asset.pinnedOffline ? '始终保留离线' : '按需缓存'}）`
              : isOnlineBookmarkVideo
                ? `${mediaBadge ?? '视频'}，仅在线书签`
                : asset.pinnedOffline
                  ? `${mediaBadge ? `${mediaBadge}，` : ''}已始终保留在本地`
                  : undefined;

            if (mediaBadge) {
              const badgeEl = (
                <span
                  data-testid={
                    hasBoundLocalVideo
                      ? 'asset-card-local-video-badge'
                      : 'asset-card-media-badge'
                  }
                  aria-label={badgeTooltip}
                  className={[
                    'pointer-events-auto h-5 px-1.5 rounded-[var(--win-radius-control)] text-[10px] font-semibold charkle-tabular inline-flex items-center gap-1',
                    isXiaohongshu
                      ? 'bg-[#FF2442] text-white shadow-[0_1px_4px_rgba(255,36,66,0.35)]'
                      : isDouyin
                        ? 'bg-[#161823]/92 text-white border border-white/15 shadow-[0_1px_4px_rgba(0,0,0,0.32)]'
                        : 'bg-black/58 text-white/95 charkle-mono',
                  ].join(' ')}
                >
                  {hasBoundLocalVideo ? (
                    <span
                      aria-hidden="true"
                      className={[
                        'w-1.5 h-1.5 rounded-full shrink-0',
                        asset.pinnedOffline ? 'bg-[#34D399]' : 'bg-[#60A5FA]',
                      ].join(' ')}
                    />
                  ) : isOnlineBookmarkVideo ? (
                    <span
                      aria-hidden="true"
                      className="w-1.5 h-1.5 rounded-full border border-white/60 shrink-0"
                    />
                  ) : asset.pinnedOffline ? (
                    <span
                      aria-hidden="true"
                      className="w-1.5 h-1.5 rounded-full bg-[#34D399] shrink-0"
                    />
                  ) : null}
                  {asset.mediaKind === 'model3D' && <Cube16Regular className="w-2.5 h-2.5" />}
                  <span>{mediaBadge}</span>
                </span>
              );
              return (
                <div className="pointer-events-none absolute top-1.5 right-1.5 flex items-center">
                  {badgeTooltip ? (
                    <Tooltip content={badgeTooltip} side="top">
                      {badgeEl}
                    </Tooltip>
                  ) : (
                    badgeEl
                  )}
                </div>
              );
            }

            if (asset.pinnedOffline) {
              return (
                <div className="pointer-events-none absolute top-1.5 right-1.5 flex items-center">
                  <Tooltip content="已始终保留在本地" side="top">
                    <span
                      aria-label="已始终保留在本地"
                      className="pointer-events-auto h-[18px] w-[18px] rounded-[var(--win-radius-control)] bg-black/52 border border-white/20 text-white/92 inline-flex items-center justify-center"
                    >
                      <ArrowDownload16Regular className="w-3 h-3" />
                    </span>
                  </Tooltip>
                </div>
              );
            }

            return null;
          })()}

        {/* Compact version stack badge (shown only when 2+ versions exist in this stack) */}
        {versionStackCount >= 2 && (
          <div className="pointer-events-none absolute bottom-1.5 left-1.5 z-10 flex items-center">
            <Tooltip
              content={`共 ${versionStackCount} 个历史版本${
                versionStackNewerCount > 0
                  ? `，主版本之后另有 ${versionStackNewerCount} 个更新版本`
                  : ''
              }`}
              side="top"
            >
              <span
                data-testid="asset-card-version-badge"
                className="pointer-events-auto h-5 px-1.5 rounded-[var(--win-radius-control)] bg-black/62 border border-white/15 text-white/95 text-[10px] font-semibold charkle-mono charkle-tabular inline-flex items-center gap-1"
              >
                <History16Regular className="w-2.5 h-2.5 shrink-0" />
                <span>v{asset.richMetadata?.versionStack?.versionNumber ?? versionStackCount}</span>
                {versionStackNewerCount > 0 && (
                  <span className="text-amber-300">+{versionStackNewerCount}</span>
                )}
              </span>
            </Tooltip>
          </div>
        )}

        {/* Bottom calm gradient title & star caption on hover (images, GIFs, videos) */}
        {showHoverCaption && (
          <div className="pointer-events-none absolute inset-x-0 bottom-0 px-2.5 pt-5 pb-1.5 bg-gradient-to-t from-black/65 via-black/22 to-transparent opacity-0 group-hover:opacity-100 transition-opacity duration-150 flex items-end justify-between gap-2">
            <span className="text-[11px] font-medium text-white truncate">{asset.title}</span>
            {asset.rating > 0 && (
              <span className="inline-flex items-center gap-0.5 text-[10px] font-semibold text-[#F2C14E] shrink-0 charkle-tabular">
                <Star16Filled className="w-2.5 h-2.5" />
                {asset.rating}
              </span>
            )}
          </div>
        )}

        {/* Fluent 2 drag-to-reorder insertion indicator bar (leading = before, trailing = after) */}
        {reorderDropZone && (
          <div
            aria-hidden="true"
            data-testid="asset-reorder-indicator"
            data-zone={reorderDropZone}
            className={[
              'pointer-events-none absolute top-2 bottom-2 z-30 w-[3px] rounded-full bg-[var(--accent)] shadow-[0_0_0_1px_rgba(255,255,255,0.8)] dark:shadow-[0_0_0_1px_rgba(0,0,0,0.65)]',
              reorderDropZone === 'before' ? 'left-[3px]' : 'right-[3px]',
            ].join(' ')}
          >
            <span className="absolute -top-[3px] left-1/2 -translate-x-1/2 h-[7px] w-[7px] rounded-full bg-[var(--accent)] shadow-[0_0_0_1px_rgba(255,255,255,0.85)] dark:shadow-[0_0_0_1px_rgba(0,0,0,0.7)]" />
          </div>
        )}
      </div>

      {/* Lazily mounted Fluent 2 Acrylic context menu (zero idle store subscriptions) */}
      {menuState && (
        <AssetCardContextMenu
          asset={asset}
          menuState={menuState}
          isPlainWebBookmark={isPlainWebBookmark}
          primaryHex={primaryHex}
          onClose={() => setMenuState(null)}
          onOpenQuickLook={handleOpenQuickLook}
          onRequestPermDelete={(ids) => setPermDeleteIds(ids)}
        />
      )}

      {/* Lazily mounted Permanent Delete Confirmation Modal */}
      {permDeleteIds && (
        <AssetCardPermDeleteModal ids={permDeleteIds} onClose={() => setPermDeleteIds(null)} />
      )}
    </>
  );
});
AssetCard.displayName = 'AssetCard';
