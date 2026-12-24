import React, { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import { Collapsible as BaseCollapsible } from '@base-ui/react/collapsible';
import {
  Add16Regular,
  AlignBottom16Regular,
  AlignTop16Regular,
  ArrowCircleDown16Regular,
  ArrowDown16Regular,
  ArrowDownload16Regular,
  ArrowReset20Regular,
  ArrowSync16Regular,
  ArrowUp16Regular,
  Bookmark16Regular,
  Camera16Regular,
  Checkmark16Regular,
  ChevronDoubleDown16Regular,
  ChevronDoubleUp16Regular,
  ChevronDown12Regular,
  ChevronRight16Regular,
  ChevronUpDown16Regular,
  Cloud16Regular,
  Code16Regular,
  Color16Regular,
  Copy16Regular,
  Cut16Regular,
  Delete16Regular,
  Dismiss16Regular,
  DocumentAdd16Regular,
  DocumentText16Regular,
  Eye16Regular,
  EyeOff16Regular,
  Filmstrip16Regular,
  Folder16Regular,
  FolderOpen16Regular,
  Grid16Regular,
  History16Regular,
  Image16Regular,
  ImageMultiple16Regular,
  Info16Regular,
  LayerDiagonal16Regular,
  Link16Regular,
  Location16Regular,
  MoreHorizontal16Regular,
  NumberSymbol16Regular,
  Open16Regular,
  Options16Regular,
  ScanText16Regular,
  Sparkle16Regular,
  Star16Filled,
  Star16Regular,
} from '@fluentui/react-icons';
import { getTransport, isTauriRuntime } from '../../api/transport';
import {
  extractDocumentPreviewSummary,
  getCachedDocumentExcerpt,
  isAlphaCapableMediaAsset,
  isInlineDocumentCardAsset,
  loadDocumentExcerpt,
  resolveDocumentFormatVisual,
} from '../gallery/documentCardPreview';
import {
  Button,
  CharkleFolderIcon,
  CharkleIcon,
  DropdownMenu,
  EmptyStateVignette,
  HoverCard,
  InspectorSimilarSkeleton,
  MenuItem,
  MenuSeparator,
  Popover,
  Switch,
  Tooltip,
  computeAmbientTintStyle,
  formatBytes,
  formatDuration,
  hasMeaningfulCameraExif,
  useDelayedFlag,
  useResolvedIsDark,
} from '../../design-system';
import {
  INSPECTOR_GROUP_MAP,
  getEffectiveSocialAttachments,
  getFolderDisplayPath,
  getVersionStackSiblingsFromPool,
  isInspectorExpandedGroupsCustomized,
  isInspectorGroupOrderCustomized,
  isInspectorHiddenGroupsCustomized,
  isPlainWebBookmark,
  resolveEnrichEngineStatus,
  useCoordinatorStore,
  useLibraryStore,
  useMoodboardStore,
  useSyncAIStore,
  type InspectorCardId,
  type InspectorGroupId,
} from '../../stores';
import { TagAutocompleteInput } from '../../components/TagAutocompleteInput';
import { normalizeSearchText } from '../../utils/pinyinSearch';
import { computeBatchTagContext } from '../../utils/tagAutocomplete';
import {
  areMediaKindsStackCompatible,
  computeOriginalFileNameForTitle,
  documentFormatLabel,
  formatActivePlaybackModeLabel,
  formatAudioSpecSummary,
  formatBitrateBps,
  formatFrameRate,
  formatSocialDisplayHandle,
  formatVideoAspectLabel,
  formatVideoClipRange,
  formatVideoCodecSummary,
  formatVideoResolutionTier,
  getVideoClipAnnotations,
  hasAssetPixelDimensions,
  hasAttachedVideoFile,
  hasDetailedVideoSpecs,
  hasLocalVideoOriginal,
  hasPlayableBoundVideo,
  inferVideoContainerFromNameOrUrl,
  isStreamableVideoUrl,
  isVideoAsset,
  isVideoSocialPlatform,
  isZeroDownloadVideoBookmark,
  mediaKindLabel,
  mergeVideoTechnicalMetadata,
  newerThanPrimaryCount,
  resolvePrimaryVersionAsset,
  resolveSocialMediaUrl,
  sanitizeClipColorHex,
  type AIGenerationMetadata,
  type ActiveVideoPlaybackState,
  type AssetRecord,
  type PhotoExifMetadata,
  type ScoredAsset,
  type SocialMediaAttachment,
  type VideoTechnicalMetadata,
} from '../../types/domain';
import { beginPointerDrag, wasRecentPointerDrag } from '../dnd/PointerDragContext';
import { FolderMoveMenu } from '../sidebar/FolderMoveMenu';
import { VideoDownloadModal } from '../video/VideoDownloadModal';
import { ResizableAssetPreview } from './ResizableAssetPreview';
import { VersionHistorySection } from './VersionHistorySection';
import {
  INSPECTOR_DRAG_THRESHOLD_PX,
  INSPECTOR_LONG_PRESS_MS,
  INSPECTOR_PILL_EXIT_MS,
  INSPECTOR_SETTLE_PULSE_MS,
  animateInspectorGroupFlip,
  computeInspectorAutoScrollDelta,
  computeInspectorRippleMetrics,
  isReducedMotionPreferred,
  resolveInspectorDragTarget,
  type InspectorDragSwapRecord,
  type InspectorGroupLayoutSlot,
} from './inspectorGroupReorderMotion';

// ---------------------------------------------------------------------------
// Formatting & Metadata Helpers (1:1 macOS CoreModels.swift parity)
// ---------------------------------------------------------------------------

function withThumbCacheBust(url: string, version?: string | number | null): string {
  if (version == null || version === '' || url.startsWith('data:') || url.startsWith('blob:')) {
    return url;
  }
  const sep = url.includes('?') ? '&' : '?';
  return `${url}${sep}v=${encodeURIComponent(String(version))}`;
}

function formatBookmarkDomain(asset: Pick<AssetRecord, 'sourceDomain' | 'sourceURL'>): string {
  if (asset.sourceDomain?.trim()) {
    return asset.sourceDomain.trim().replace(/^www\./i, '');
  }
  if (asset.sourceURL) {
    try {
      return new URL(asset.sourceURL).host.toLowerCase().replace(/^www\./, '');
    } catch {
      // Fallback below
    }
  }
  return '网页';
}

function aspectShapeLabel(width: number, height: number): string {
  if (width <= 0 || height <= 0) return '方图';
  const ratio = width / height;
  if (ratio >= 2.0) return '超宽图';
  if (ratio > 1.08) return '横图';
  if (ratio < 0.92) return '竖图';
  return '方图';
}

function displayTypeLabel(asset: AssetRecord): string {
  if (asset.richMetadata?.githubRepo) return 'GitHub 仓库';
  if (asset.richMetadata?.socialPost) {
    const p = asset.richMetadata.socialPost.platform;
    if (p === 'x') return 'X 动态';
    if (p === 'threads') return 'Threads 动态';
    if (p === 'bluesky') return 'Bluesky 动态';
    if (p === 'xiaohongshu') return '小红书笔记';
    if (p === 'pixiv') return 'Pixiv 作品';
    if (p === 'instagram') return 'Instagram 贴文';
    if (p === 'youtube') return 'YouTube 视频';
    if (p === 'bilibili') return 'Bilibili 视频';
    if (p === 'douyin') return '抖音作品';
    if (typeof p === 'string' && p.trim()) return `${p.trim()} 动态`;
    return '社交动态';
  }
  if (asset.richMetadata?.webPage?.hasVideo) return '视频网页';
  const lower = asset.fileName.toLowerCase();
  if (lower.endsWith('.swatch')) return '灵感色卡';
  if (asset.mediaKind === 'document') {
    if (asset.richMetadata?.isMarkdown || lower.endsWith('.md') || lower.endsWith('.markdown')) {
      return 'Markdown 文档';
    }
    const format = documentFormatLabel(asset);
    if (format) return `${format} 文档`;
  }
  return mediaKindLabel(asset.mediaKind);
}

function hasMeaningfulAIGeneration(ai: AIGenerationMetadata | null | undefined): boolean {
  if (!ai) return false;
  return Boolean(
    ai.prompt?.trim() ||
      ai.negativePrompt?.trim() ||
      ai.modelName?.trim() ||
      ai.sampler?.trim() ||
      ai.seed?.trim() ||
      ai.steps != null ||
      ai.cfgScale != null ||
      ai.loras.length > 0 ||
      ai.rawParameters?.trim(),
  );
}

function formatCameraName(exif: PhotoExifMetadata): string | null {
  const make = exif.cameraMake?.trim() ?? '';
  const model = exif.cameraModel?.trim() ?? '';
  if (!make && !model) return null;
  if (make && model) {
    if (model.toLowerCase().includes(make.toLowerCase())) return model;
    return `${make} ${model}`;
  }
  return model || make;
}

function formatFocalLength(exif: PhotoExifMetadata): string | null {
  if (exif.focalLengthMM == null || exif.focalLengthMM <= 0) return null;
  const base = Number.isInteger(exif.focalLengthMM)
    ? `${exif.focalLengthMM}mm`
    : `${exif.focalLengthMM.toFixed(1).replace(/\.0$/, '')}mm`;
  if (exif.focalLength35mm && exif.focalLength35mm > 0 && Math.abs(exif.focalLength35mm - exif.focalLengthMM) >= 1) {
    return `${base} (等效 ${Math.round(exif.focalLength35mm)}mm)`;
  }
  return base;
}

function formatAperture(fNumber: number | null | undefined): string | null {
  if (fNumber == null || fNumber <= 0) return null;
  return `f/${fNumber.toFixed(1).replace(/\.0$/, '')}`;
}

function formatExposureSummary(exif: PhotoExifMetadata): string | null {
  const parts: string[] = [];
  if (exif.focalLengthMM != null && exif.focalLengthMM > 0) {
    parts.push(`${Math.round(exif.focalLengthMM)}mm`);
  }
  const ap = formatAperture(exif.fNumber);
  if (ap) parts.push(ap);
  if (exif.exposureTime?.trim()) parts.push(exif.exposureTime.trim());
  if (exif.iso != null && exif.iso > 0) parts.push(`ISO ${exif.iso}`);
  return parts.length > 0 ? parts.join(' · ') : null;
}

// ---------------------------------------------------------------------------
// Visual Primitives (Exact macOS InspectorView.swift proportions & hairlines)
// ---------------------------------------------------------------------------

const InspectorInnerDivider: React.FC = () => (
  <div className="h-px w-full bg-[var(--win-stroke-divider)]" />
);

const InspectorRowDivider: React.FC = () => (
  <div className="h-px w-full bg-[var(--win-stroke-divider)] opacity-65" />
);

const SpecRow: React.FC<{ label: string; value: React.ReactNode }> = ({ label, value }) => (
  <div className="flex items-center justify-between gap-2 py-[5px] text-[11px]">
    <span className="text-[var(--text-secondary)] shrink-0">{label}</span>
    <span className="font-medium text-[var(--text-primary)]/90 text-right charkle-tabular truncate min-w-0">
      {value}
    </span>
  </div>
);

/** 6-dot vertical grip that fades in ONLY when hovering the section header or dragging. */
const InspectorDragGripDots: React.FC<{ highlighted: boolean }> = ({ highlighted }) => (
  <span
    aria-hidden="true"
    className={[
      'inline-grid grid-cols-2 gap-[2.2px] px-[3px] py-[2px] shrink-0 transition-opacity duration-120',
      highlighted ? 'opacity-65' : 'opacity-0 pointer-events-none',
    ].join(' ')}
  >
    {[0, 1, 2, 3, 4, 5].map((i) => (
      <span
        key={i}
        className="w-[2.2px] h-[2.2px] rounded-full bg-current text-[var(--text-primary)]"
      />
    ))}
  </span>
);

interface FloatingGroupDragPillState {
  groupId: InspectorGroupId;
  title: string;
  icon: React.ReactNode;
  leaving: boolean;
}

interface InspectorCategoryGroupProps {
  groupId: InspectorGroupId;
  title: string;
  icon: React.ReactNode;
  expanded: boolean;
  onExpandedChange: (expanded: boolean) => void;
  summary?: React.ReactNode;
  expandedAction?: React.ReactNode;
  slotRef?: (el: HTMLDivElement | null) => void;
  isPressingSelf?: boolean;
  isDraggingSelf?: boolean;
  isAnyDragging?: boolean;
  isJustDropped?: boolean;
  rippleOffsetY?: number;
  rippleDelayMs?: number;
  onHeaderClickCapture?: (e: React.MouseEvent<HTMLDivElement>) => void;
  onStartHeaderDrag?: (
    e: React.PointerEvent<HTMLDivElement>,
    groupId: InspectorGroupId,
    title: string,
    icon: React.ReactNode,
  ) => void;
  onHeaderContextMenu?: (e: React.MouseEvent<HTMLDivElement>, groupId: InspectorGroupId) => void;
  children: React.ReactNode;
}

const InspectorCategoryGroup: React.FC<InspectorCategoryGroupProps> = ({
  groupId,
  title,
  icon,
  expanded,
  onExpandedChange,
  summary,
  expandedAction,
  slotRef,
  isPressingSelf = false,
  isDraggingSelf = false,
  isAnyDragging = false,
  isJustDropped = false,
  rippleOffsetY = 0,
  rippleDelayMs = 0,
  onHeaderClickCapture,
  onStartHeaderDrag,
  onHeaderContextMenu,
  children,
}) => {
  const [hovered, setHovered] = useState(false);
  const reorderable = Boolean(onStartHeaderDrag);
  const rippleStyle =
    !isDraggingSelf && rippleOffsetY !== 0
      ? ({
          transform: `translate3d(0, ${rippleOffsetY}px, 0)`,
          transitionDelay: `${rippleDelayMs}ms`,
        } as React.CSSProperties)
      : undefined;

  return (
    <div ref={slotRef} data-inspector-group-slot={groupId} className="relative">
      {isDraggingSelf && (
        <div
          aria-hidden="true"
          data-inspector-drop-indicator="true"
          className="win-inspector-drop-indicator pointer-events-none absolute -top-[5px] left-2 right-2 z-10 flex items-center"
        >
          <span className="h-[5px] w-[5px] rounded-full bg-[var(--accent)] shrink-0" />
          <span className="h-[2px] flex-1 bg-[var(--accent)] rounded-full" />
          <span className="h-[5px] w-[5px] rounded-full bg-[var(--accent)] shrink-0" />
        </div>
      )}

      <BaseCollapsible.Root
        open={expanded}
        onOpenChange={onExpandedChange}
        render={
          <section
            data-inspector-group={groupId}
            data-expanded={expanded ? 'true' : 'false'}
            data-pressing={isPressingSelf ? 'true' : undefined}
            data-dragging-self={isDraggingSelf ? 'true' : undefined}
            data-just-dropped={isJustDropped ? 'true' : undefined}
            style={rippleStyle}
            onMouseEnter={() => setHovered(true)}
            onMouseLeave={() => setHovered(false)}
            className={[
              'win-inspector-group-card rounded-[var(--win-radius-card)] border overflow-hidden',
              isDraggingSelf
                ? 'border-dashed border-[var(--accent)]/65 bg-[var(--accent-soft)]/30'
                : 'border-[var(--win-stroke-card)] charkle-inspector-card',
            ].join(' ')}
          />
        }
      >
        <Tooltip
          content={
            reorderable
              ? '单击展开或折叠，长按或拖动可调整分类顺序，右键可快速置顶、隐藏或重置'
              : '单击展开或折叠'
          }
          side="top"
        >
          <div
            data-inspector-group-header={groupId}
            onClickCapture={onHeaderClickCapture}
            onPointerDown={
              reorderable && onStartHeaderDrag
                ? (e) => onStartHeaderDrag(e, groupId, title, icon)
                : undefined
            }
            onContextMenu={
              onHeaderContextMenu ? (e) => onHeaderContextMenu(e, groupId) : undefined
            }
            className={[
              'flex items-center min-h-[34px] pr-1.5 select-none transition-colors duration-[83ms] ease-[var(--win-ease-out)]',
              isAnyDragging
                ? 'cursor-grabbing'
                : 'hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)]',
            ].join(' ')}
          >
          <BaseCollapsible.Trigger
            data-testid={`inspector-group-toggle-${groupId}`}
            className={[
              'group flex-1 min-w-0 min-h-[34px] pl-2.5 pr-1.5 py-1.5 flex items-center gap-1.5 text-left focus-visible:outline-2 focus-visible:outline-[var(--accent)] focus-visible:outline-offset-[-2px]',
              isAnyDragging ? 'cursor-grabbing' : 'cursor-pointer',
            ].join(' ')}
          >
            <ChevronRight16Regular
              aria-hidden="true"
              className={[
                'w-3 h-3 shrink-0 text-[var(--text-tertiary)] group-hover:text-[var(--text-secondary)]',
                'transition-transform duration-[167ms] ease-[var(--win-ease-out)] motion-reduce:transition-none',
                expanded ? 'rotate-90 text-[var(--text-secondary)]' : '',
              ].join(' ')}
            />
            <span className="shrink-0 text-[var(--text-secondary)] inline-flex items-center">
              {icon}
            </span>
            <span className="text-[12px] font-semibold text-[var(--text-primary)] truncate">
              {title}
            </span>
            <span className="flex-1 min-w-[4px]" />
            {summary && (
              <span className="shrink-0 flex items-center gap-1 max-w-[138px] min-w-0">
                {summary}
              </span>
            )}
          </BaseCollapsible.Trigger>
          {expanded && expandedAction && (
            <div data-no-card-drag="true" className="shrink-0 flex items-center gap-1 pl-0.5">
              {expandedAction}
            </div>
          )}
          {reorderable && <InspectorDragGripDots highlighted={hovered || isDraggingSelf || isPressingSelf} />}
          </div>
        </Tooltip>

        <BaseCollapsible.Panel className="win-collapsible-panel">
          <div className="px-2.5 pb-2.5 pt-2 border-t border-[var(--win-stroke-divider)] flex flex-col gap-2.5">
            {children}
          </div>
        </BaseCollapsible.Panel>
      </BaseCollapsible.Root>
    </div>
  );
};

const InspectorSubSectionHeader: React.FC<{
  title: string;
  icon?: React.ReactNode;
  trailing?: React.ReactNode;
}> = ({ title, icon, trailing }) => (
  <div className="flex items-center gap-1.5 select-none">
    {icon && (
      <span className="shrink-0 text-[var(--text-secondary)] inline-flex items-center">{icon}</span>
    )}
    <span className="text-[11px] font-semibold text-[var(--text-secondary)] truncate">{title}</span>
    <span className="flex-1 min-w-[4px]" />
    {trailing && <div className="shrink-0 flex items-center gap-1">{trailing}</div>}
  </div>
);

interface CardSectionShellProps {
  cardId?: InspectorCardId;
  title: string;
  icon: React.ReactNode;
  trailing?: React.ReactNode;
  children: React.ReactNode;
}

const InspectorSectionCard: React.FC<CardSectionShellProps> = ({
  cardId,
  title,
  icon,
  trailing,
  children,
}) => (
  <section
    data-inspector-card={cardId}
    className="charkle-inspector-card rounded-[var(--win-radius-card)] border border-[var(--win-stroke-card)] p-2.5 flex flex-col gap-2"
  >
    <div className="flex items-center gap-[5px] select-none">
      <span className="shrink-0 text-[var(--text-secondary)] inline-flex items-center">{icon}</span>
      <span className="text-[11.5px] font-semibold text-[var(--text-primary)]/88 truncate">
        {title}
      </span>
      <span className="flex-1 min-w-[4px]" />
      {trailing && <div className="shrink-0 flex items-center gap-1">{trailing}</div>}
    </div>
    {children}
  </section>
);

// ---------------------------------------------------------------------------
// Main Component
// ---------------------------------------------------------------------------

const InspectorDocumentPreview: React.FC<{ asset: AssetRecord; previewHeight?: number }> = ({
  asset,
  previewHeight = 260,
}) => {
  const transport = getTransport();
  const docStyle = resolveDocumentFormatVisual(asset);
  const directText = asset.richMetadata?.textExcerpt?.trim() || asset.ocrText?.trim() || '';
  const cacheKey = `${asset.id}:${asset.contentHash}:${asset.updatedAt ?? ''}:${asset.isLocalOriginalCached ? '1' : '0'}`;
  const [lazyText, setLazyText] = useState<string | null>(() =>
    directText ? null : (getCachedDocumentExcerpt(cacheKey, transport) ?? null),
  );

  useEffect(() => {
    if (directText) {
      setLazyText(null);
      return;
    }
    const cached = getCachedDocumentExcerpt(cacheKey, transport);
    if (cached !== undefined) {
      setLazyText(cached);
      return;
    }
    let cancelled = false;
    void loadDocumentExcerpt(
      cacheKey,
      () => transport.readAssetTextContent(asset.id),
      transport,
    ).then((loaded) => {
      if (!cancelled) setLazyText(loaded);
    });
    return () => {
      cancelled = true;
    };
  }, [directText, cacheKey, asset.id, transport]);

  const resolvedText = directText || lazyText || '';
  const summary = extractDocumentPreviewSummary(
    resolvedText,
    asset.title,
    Boolean(asset.richMetadata?.isMarkdown),
  );
  const maxParagraphs =
    previewHeight >= 280 ? 5 : previewHeight >= 200 ? 3 : previewHeight >= 125 ? 2 : 1;
  const paragraphs = summary.paragraphs.slice(0, maxParagraphs);
  const showArticleHeading = Boolean(summary.articleHeading) && previewHeight >= 96;
  const fallbackNotes = !resolvedText && asset.notes?.trim() ? asset.notes.trim() : '';

  return (
    <div
      data-testid="inspector-document-preview"
      className="charkle-doc-card w-full h-full flex flex-col overflow-hidden text-left"
    >
      <div
        aria-hidden="true"
        className="h-[3px] w-full shrink-0"
        style={{ backgroundColor: docStyle.accentColor }}
      />
      <div className="px-3 py-2 bg-[var(--win-doc-header-surface)] border-b border-[var(--win-doc-divider)] flex items-center gap-2 min-w-0 shrink-0">
        {docStyle.isWord ? (
          <span
            aria-hidden="true"
            className="h-4 w-4 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[10px] font-bold text-white shrink-0"
            style={{ backgroundColor: docStyle.accentColor }}
          >
            W
          </span>
        ) : (
          <DocumentText16Regular
            aria-hidden="true"
            className="w-3.5 h-3.5 shrink-0"
            style={{ color: docStyle.accentColor }}
          />
        )}
        <span className="text-[11.5px] font-semibold text-[var(--text-primary)] truncate flex-1 min-w-0">
          {asset.title}
        </span>
        <span className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] border border-[var(--win-doc-page-outline)] text-[9.5px] font-bold charkle-mono text-[var(--text-primary)] shrink-0 leading-none">
          {docStyle.ext}
        </span>
      </div>
      <div className="relative flex-1 min-h-0 px-3 py-2 overflow-hidden flex flex-col gap-1.5">
        {showArticleHeading && (
          <div className="text-[11.5px] font-semibold text-[var(--text-primary)] line-clamp-1 leading-snug shrink-0">
            {summary.articleHeading}
          </div>
        )}
        {paragraphs.length > 0 ? (
          <div className="flex flex-col gap-1 min-h-0 overflow-hidden">
            {paragraphs.map((p, idx) => (
              <p
                key={idx}
                className="text-[11px] text-[var(--text-secondary)] line-clamp-2 leading-[1.55] break-words charkle-prose"
              >
                {p}
              </p>
            ))}
          </div>
        ) : fallbackNotes ? (
          <p className="text-[11px] text-[var(--text-secondary)] line-clamp-4 leading-[1.55] break-words charkle-prose">
            {fallbackNotes}
          </p>
        ) : (
          <div className="flex flex-col gap-2 pt-1">
            <div className="h-[4.5px] rounded-full bg-black/[0.10] dark:bg-white/[0.14] w-11/12" />
            <div className="h-[4.5px] rounded-full bg-black/[0.08] dark:bg-white/[0.11] w-full" />
            <div className="h-[4.5px] rounded-full bg-black/[0.06] dark:bg-white/[0.08] w-3/4" />
          </div>
        )}
        <div
          aria-hidden="true"
          className="pointer-events-none absolute inset-x-0 bottom-0 h-4 bg-gradient-to-t from-[var(--win-doc-surface)] via-[var(--win-doc-surface)]/80 to-transparent"
        />
      </div>
    </div>
  );
};

function resolveInspectorVideoSpecs(
  targetAsset: AssetRecord,
  activeVideoPlayback: ActiveVideoPlaybackState | null,
  streamVideoMetadataByUrl: Record<string, VideoTechnicalMetadata>,
  cachedVideoMetadataByAssetId: Record<string, VideoTechnicalMetadata>,
): {
  isVideoMode: boolean;
  matchedPlayback: ActiveVideoPlaybackState | null;
  hasLocalVideo: boolean;
  isOnlineOnlyVideoBookmark: boolean;
  videoMeta: VideoTechnicalMetadata;
} {
  const matchedPlayback =
    activeVideoPlayback?.assetId === targetAsset.id ? activeVideoPlayback : null;
  const hasLocalVideo =
    targetAsset.mediaKind === 'video' ||
    (targetAsset.mediaKind === 'webBookmark' && hasLocalVideoOriginal(targetAsset));
  const isOnlineOnlyVideoBookmark =
    targetAsset.mediaKind === 'webBookmark' &&
    !hasAttachedVideoFile(targetAsset) &&
    (isZeroDownloadVideoBookmark(targetAsset.richMetadata?.socialPost) ||
      Boolean(targetAsset.richMetadata?.webPage?.hasVideo) ||
      isStreamableVideoUrl(targetAsset.sourceURL));

  const isVideoMode = Boolean(matchedPlayback) || isVideoAsset(targetAsset);
  if (!isVideoMode) {
    return {
      isVideoMode: false,
      matchedPlayback: null,
      hasLocalVideo,
      isOnlineOnlyVideoBookmark,
      videoMeta: {},
    };
  }

  const sniffedStreamMeta = matchedPlayback?.streamUrl
    ? (streamVideoMetadataByUrl[matchedPlayback.streamUrl] ?? null)
    : null;
  const cachedSessionMeta =
    matchedPlayback?.playbackMode === 'socialAttachment'
      ? null
      : (cachedVideoMetadataByAssetId[targetAsset.id] ?? null);

  const localFallback: VideoTechnicalMetadata | null = hasLocalVideo
    ? {
        containerFormat: inferVideoContainerFromNameOrUrl(
          targetAsset.fileName,
          targetAsset.mimeType,
        ),
        mimeType: targetAsset.mimeType,
        width:
          targetAsset.mediaKind === 'video' && targetAsset.pixelWidth > 0
            ? targetAsset.pixelWidth
            : null,
        height:
          targetAsset.mediaKind === 'video' && targetAsset.pixelHeight > 0
            ? targetAsset.pixelHeight
            : null,
        durationSeconds: targetAsset.durationSeconds,
        fileSizeBytes: targetAsset.fileSizeBytes > 0 ? targetAsset.fileSizeBytes : null,
      }
    : null;

  let videoMeta: VideoTechnicalMetadata;
  if (matchedPlayback?.playbackMode === 'socialAttachment') {
    videoMeta = mergeVideoTechnicalMetadata(matchedPlayback.metadata, sniffedStreamMeta);
  } else if (
    matchedPlayback?.playbackMode === 'onlineStream' ||
    matchedPlayback?.playbackMode === 'embedPlayer'
  ) {
    videoMeta = mergeVideoTechnicalMetadata(
      matchedPlayback.metadata,
      sniffedStreamMeta,
      cachedSessionMeta,
      targetAsset.richMetadata?.videoMetadata,
      { durationSeconds: targetAsset.durationSeconds },
    );
  } else if (hasLocalVideo) {
    videoMeta = mergeVideoTechnicalMetadata(
      matchedPlayback?.metadata,
      targetAsset.richMetadata?.videoMetadata,
      cachedSessionMeta,
      localFallback,
    );
  } else {
    videoMeta = mergeVideoTechnicalMetadata(
      matchedPlayback?.metadata,
      sniffedStreamMeta,
      cachedSessionMeta,
      targetAsset.richMetadata?.videoMetadata,
      { durationSeconds: targetAsset.durationSeconds },
    );
  }

  return {
    isVideoMode: true,
    matchedPlayback,
    hasLocalVideo,
    isOnlineOnlyVideoBookmark,
    videoMeta,
  };
}

export interface InspectorViewProps {
  /** When hosted inside Quick Look, pin directly to the active previewed asset. */
  pinnedAsset?: AssetRecord | null;
  isQuickLookHosted?: boolean;
  /** False when hosted in a hidden drawer slot so background IPC/hydration pauses cleanly. */
  active?: boolean;
  onRequestCloseQuickLook?: () => void;
}

export const InspectorView: React.FC<InspectorViewProps> = ({
  pinnedAsset = null,
  isQuickLookHosted = false,
  active = true,
  onRequestCloseQuickLook,
}) => {
  const destination = useCoordinatorStore((s) => s.destination);
  const selectedAssetIds = useCoordinatorStore((s) => s.selectedAssetIds);
  const inspectorWidth = useCoordinatorStore((s) => s.inspectorWidth);
  const animationsDisabled = useCoordinatorStore(
    (s) => s.surfaceState?.animationsEnabled === false,
  );
  const inspectorGroupOrder = useCoordinatorStore((s) => s.inspectorGroupOrder);
  const inspectorExpandedGroups = useCoordinatorStore((s) => s.inspectorExpandedGroups);
  const inspectorHiddenGroups = useCoordinatorStore((s) => s.inspectorHiddenGroups);
  const setInspectorGroupExpanded = useCoordinatorStore((s) => s.setInspectorGroupExpanded);
  const setAllInspectorGroupsExpanded = useCoordinatorStore((s) => s.setAllInspectorGroupsExpanded);
  const resetInspectorExpandedGroups = useCoordinatorStore((s) => s.resetInspectorExpandedGroups);
  const setInspectorGroupHidden = useCoordinatorStore((s) => s.setInspectorGroupHidden);
  const showAllInspectorGroups = useCoordinatorStore((s) => s.showAllInspectorGroups);
  const moveInspectorGroup = useCoordinatorStore((s) => s.moveInspectorGroup);
  const moveInspectorGroupToTop = useCoordinatorStore((s) => s.moveInspectorGroupToTop);
  const moveInspectorGroupToBottom = useCoordinatorStore((s) => s.moveInspectorGroupToBottom);
  const stepInspectorGroup = useCoordinatorStore((s) => s.stepInspectorGroup);
  const resetInspectorGroupOrder = useCoordinatorStore((s) => s.resetInspectorGroupOrder);
  const resetInspectorGroupLayout = useCoordinatorStore((s) => s.resetInspectorGroupLayout);
  const setSelection = useCoordinatorStore((s) => s.setSelection);
  const openQuickLook = useCoordinatorStore((s) => s.openQuickLook);
  const requestVideoClipSeek = useCoordinatorStore((s) => s.requestVideoClipSeek);
  const setDestination = useCoordinatorStore((s) => s.setDestination);
  const setVisualFilterBarOpen = useCoordinatorStore((s) => s.setVisualFilterBarOpen);
  const openMoodboardGenerator = useCoordinatorStore((s) => s.openMoodboardGenerator);
  const activeVideoPlayback = useCoordinatorStore((s) => s.activeVideoPlayback);
  const streamVideoMetadataByUrl = useCoordinatorStore((s) => s.streamVideoMetadataByUrl);
  const cachedVideoMetadataByAssetId = useCoordinatorStore((s) => s.cachedVideoMetadataByAssetId);
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const assets = useLibraryStore((s) => s.assets);
  const allAssets = useLibraryStore((s) => s.allAssets);
  const versionStacksByGroupId = useLibraryStore((s) => s.versionStacksByGroupId);
  const thumbnailRevisions = useLibraryStore((s) => s.thumbnailRevisions);
  const folders = useLibraryStore((s) => s.folders);
  const updateAssets = useLibraryStore((s) => s.updateAssets);
  const permanentlyDeleteAssets = useLibraryStore((s) => s.permanentlyDeleteAssets);
  const cutAssets = useLibraryStore((s) => s.cutAssets);
  const setCriteria = useLibraryStore((s) => s.setCriteria);
  const refreshRichAsset = useLibraryStore((s) => s.refreshRichAsset);
  const enrichAssets = useLibraryStore((s) => s.enrichAssets);
  const enrichingAssetIds = useLibraryStore((s) => s.enrichingAssetIds);
  const enrichProgress = useLibraryStore((s) => s.enrichProgress);
  const enrichEngineLabel = useLibraryStore((s) => s.enrichEngineLabel);
  const markAssetOpened = useLibraryStore((s) => s.markAssetOpened);
  const hydrateImageMetadata = useLibraryStore((s) => s.hydrateImageMetadata);
  const hydrateVideoMetadata = useLibraryStore((s) => s.hydrateVideoMetadata);
  const patchSingleAssetInMemory = useLibraryStore((s) => s.patchSingleAssetInMemory);
  const extractSocialAttachment = useLibraryStore((s) => s.extractSocialAttachment);
  const extractAllSocialAttachments = useLibraryStore((s) => s.extractAllSocialAttachments);
  const releaseBookmarkLocalVideos = useLibraryStore((s) => s.releaseBookmarkLocalVideos);
  const createVersionStack = useLibraryStore((s) => s.createVersionStack);

  const aiState = useSyncAIStore((s) => s.aiState);
  const typesafeState = useSyncAIStore((s) => s.typesafeState);

  const boards = useMoodboardStore((s) => s.boards);
  const createBoard = useMoodboardStore((s) => s.createBoard);
  const addAssetsToBoard = useMoodboardStore((s) => s.addAssetsToBoard);

  const isDark = useResolvedIsDark();

  const selectedAssets = useMemo(() => {
    if (pinnedAsset) return [pinnedAsset];
    const idSet = new Set(selectedAssetIds);
    const inView = assets.filter((a) => idSet.has(a.id));
    if (inView.length === idSet.size || allAssets.length === 0) return inView;
    const foundIds = new Set(inView.map((a) => a.id));
    const extras = allAssets.filter((a) => idSet.has(a.id) && !foundIds.has(a.id));
    return [...inView, ...extras];
  }, [pinnedAsset, assets, allAssets, selectedAssetIds]);

  const asset: AssetRecord | null = selectedAssets.length === 1 ? selectedAssets[0] : null;
  const linkedId = asset?.linkedOriginalPath ? asset.id : undefined;
  const [linkStatus, setLinkStatus] = useState<{ id: string; available: boolean }>();
  useEffect(() => {
    if (!linkedId) return;
    let generation = 0;
    const refresh = () => {
      const request = ++generation;
      void getTransport().linkedOriginalAvailable(linkedId).then((available) => {
        if (request === generation) setLinkStatus({ id: linkedId, available });
      }).catch(() => {});
    };
    refresh();
    window.addEventListener('focus', refresh);
    return () => {
      generation++;
      window.removeEventListener('focus', refresh);
    };
  }, [linkedId, asset?.linkedOriginalPath]);

  // Frame-0 zero-flicker draft binding
  const [boundAssetId, setBoundAssetId] = useState<string | null>(asset?.id ?? null);
  const [titleDraft, setTitleDraft] = useState(asset?.title ?? '');
  const [pendingFileRename, setPendingFileRename] = useState<{
    assetId: string;
    title: string;
    proposedFileName: string;
    rememberAlways: boolean;
  } | null>(null);
  const [renamingOriginalFile, setRenamingOriginalFile] = useState(false);
  const [notesDraft, setNotesDraft] = useState(asset?.notes ?? '');
  const [newTagDraft, setNewTagDraft] = useState('');
  const [batchTagDraft, setBatchTagDraft] = useState('');
  const [refreshingRichAssetId, setRefreshingRichAssetId] = useState<string | null>(null);
  const [runningOcrAssetId, setRunningOcrAssetId] = useState<string | null>(null);
  const [extractingKey, setExtractingKey] = useState<string | null>(null);
  const [releasingLocalVideoId, setReleasingLocalVideoId] = useState<string | null>(null);
  const [videoDownloadTarget, setVideoDownloadTarget] = useState<{
    asset: AssetRecord;
    attachment: SocialMediaAttachment;
    index: number;
    mode: 'social' | 'web';
    postNoun: string;
  } | null>(null);
  const [creatingBatchBoard, setCreatingBatchBoard] = useState(false);
  const [previewFallbackThumb, setPreviewFallbackThumb] = useState(false);
  const [previewLoadFailed, setPreviewLoadFailed] = useState(false);
  const [socialAvatarFailed, setSocialAvatarFailed] = useState(false);
  const [failedSocialThumbKeys, setFailedSocialThumbKeys] = useState<Record<string, boolean>>({});
  const [thumbBustNonce, setThumbBustNonce] = useState(0);
  const [customizeSectionsOpen, setCustomizeSectionsOpen] = useState(false);
  const customizeBtnRef = useRef<HTMLButtonElement | null>(null);

  if ((asset?.id ?? null) !== boundAssetId) {
    setBoundAssetId(asset?.id ?? null);
    setTitleDraft(asset?.title ?? '');
    setPendingFileRename(null);
    setNotesDraft(asset?.notes ?? '');
    setNewTagDraft('');
    setPreviewFallbackThumb(false);
    setPreviewLoadFailed(false);
    setSocialAvatarFailed(false);
    setFailedSocialThumbKeys({});
  }

  useEffect(() => {
    setPreviewFallbackThumb(false);
    setPreviewLoadFailed(false);
  }, [asset?.id, asset?.updatedAt, thumbBustNonce]);

  // Reset multi-select draft when leaving multi-select mode
  useEffect(() => {
    if (selectedAssets.length <= 1) {
      setBatchTagDraft('');
    }
  }, [selectedAssets.length]);

  // Flush pending title & debounced notes deterministically on asset switch AND unmount
  // so rapid Asset A -> Asset B switches NEVER drop Asset A's edits or leak into Asset B.
  const titleInputRef = useRef<HTMLInputElement | null>(null);
  const pendingTitleRef = useRef<{ assetId: string; value: string; original: string } | null>(null);
  const notesTimerRef = useRef<number | null>(null);
  const pendingNotesRef = useRef<{ assetId: string; value: string } | null>(null);
  const lastSavedNotesRef = useRef<{ assetId: string | null; value: string }>({
    assetId: asset?.id ?? null,
    value: asset?.notes ?? '',
  });

  const flushPendingTitle = useCallback(() => {
    const pending = pendingTitleRef.current;
    if (!pending) return;
    pendingTitleRef.current = null;
    const trimmed = pending.value.trim();
    if (!trimmed || trimmed === pending.original) return;
    const liveDest = useCoordinatorStore.getState().destination;
    void updateAssets({ assetIDs: [pending.assetId], title: trimmed }, liveDest).catch(() => {});
  }, [updateAssets]);

  const flushPendingNotes = useCallback(() => {
    if (notesTimerRef.current !== null) {
      window.clearTimeout(notesTimerRef.current);
      notesTimerRef.current = null;
    }
    const pending = pendingNotesRef.current;
    if (!pending) return;
    pendingNotesRef.current = null;
    const liveDest = useCoordinatorStore.getState().destination;
    void updateAssets({ assetIDs: [pending.assetId], notes: pending.value }, liveDest).catch(
      () => {},
    );
  }, [updateAssets]);

  // Synchronize external title / notes updates (e.g., Undo, sync, enrichment) when input is clean & unfocused
  useEffect(() => {
    if (!asset) return;
    const isFocused = typeof document !== 'undefined' && document.activeElement === titleInputRef.current;
    if (!isFocused && (!pendingTitleRef.current || pendingTitleRef.current.assetId !== asset.id)) {
      setTitleDraft(asset.title);
    }
  }, [asset?.id, asset?.title]);

  useEffect(() => {
    // Sync lastSaved snapshot for current asset once any prior pending flush finishes
    if (!pendingNotesRef.current || pendingNotesRef.current.assetId !== (asset?.id ?? null)) {
      lastSavedNotesRef.current = {
        assetId: asset?.id ?? null,
        value: asset?.notes ?? '',
      };
      const isEditingNotes =
        typeof document !== 'undefined' &&
        document.activeElement instanceof HTMLTextAreaElement &&
        document.activeElement.getAttribute('aria-label') === '素材备注';
      if (asset && !isEditingNotes) {
        setNotesDraft(asset.notes);
      }
    }
  }, [asset?.id, asset?.notes]);

  useEffect(() => {
    return () => {
      flushPendingTitle();
      flushPendingNotes();
    };
  }, [asset?.id, flushPendingTitle, flushPendingNotes]);

  // Menus & confirmations
  const [boardMenuOpen, setBoardMenuOpen] = useState(false);
  const [folderMenuOpen, setFolderMenuOpen] = useState(false);
  const [batchFolderMenuOpen, setBatchFolderMenuOpen] = useState(false);
  const [pendingDeleteIds, setPendingDeleteIds] = useState<string[]>([]);
  const [swatchMenu, setSwatchMenu] = useState<{
    hex: string;
    point: { x: number; y: number };
  } | null>(null);
  const [tagMenu, setTagMenu] = useState<{
    tag: string;
    targetIds: string[];
    point: { x: number; y: number };
  } | null>(null);
  const [copiedTagKey, setCopiedTagKey] = useState<string | null>(null);
  const copiedTagTimerRef = useRef<number | null>(null);
  const [suggestedTagMenu, setSuggestedTagMenu] = useState<{
    tag: string;
    point: { x: number; y: number };
  } | null>(null);
  const [groupContextMenu, setGroupContextMenu] = useState<{
    groupId: InspectorGroupId;
    point: { x: number; y: number };
  } | null>(null);

  const boardBtnRef = useRef<HTMLButtonElement | null>(null);
  const folderBtnRef = useRef<HTMLButtonElement | null>(null);
  const batchFolderBtnRef = useRef<HTMLButtonElement | null>(null);

  // Self-contained live drag-to-reorder & FLIP spring animations for major category groups
  // (attaches window listeners & edge auto-scroll rAF ONLY while an active drag is running)
  const [pressingGroupId, setPressingGroupId] = useState<InspectorGroupId | null>(null);
  const [activeGroupDragId, setActiveGroupDragId] = useState<InspectorGroupId | null>(null);
  const [floatingDragPill, setFloatingDragPill] = useState<FloatingGroupDragPillState | null>(null);
  const [justDroppedGroupId, setJustDroppedGroupId] = useState<InspectorGroupId | null>(null);
  const [groupDragListening, setGroupDragListening] = useState(false);

  const scrollContainerRef = useRef<HTMLDivElement | null>(null);
  const groupListRef = useRef<HTMLDivElement | null>(null);
  const groupSlotElsRef = useRef<Map<InspectorGroupId, HTMLDivElement>>(new Map());
  const activeFlipAnimsRef = useRef<Map<InspectorGroupId, Animation>>(new Map());
  const pendingFlipFirstTopsRef = useRef<Map<InspectorGroupId, number> | null>(null);
  const committedOrderKeyRef = useRef<string>('');
  const committedAssetIdRef = useRef<string | null>(null);

  const dragPillRef = useRef<HTMLDivElement | null>(null);
  const dragPillPosRef = useRef<{ x: number; y: number }>({ x: 0, y: 0 });
  const longPressTimerRef = useRef<number | null>(null);
  const pillExitTimerRef = useRef<number | null>(null);
  const settleTimerRef = useRef<number | null>(null);
  const autoScrollRafRef = useRef<number | null>(null);
  const bodyCursorPrevRef = useRef<string | null>(null);
  const lastGroupDragEndedAtRef = useRef<number>(0);

  const dragSessionRef = useRef<{
    groupId: InspectorGroupId;
    title: string;
    icon: React.ReactNode;
    pointerId: number;
    captureEl: HTMLElement | null;
    startX: number;
    startY: number;
    currentX: number;
    currentY: number;
    active: boolean;
    lastSwap: InspectorDragSwapRecord | null;
  } | null>(null);

  const [versionImportNonce, setVersionImportNonce] = useState(0);
  const [versionLinkNonce, setVersionLinkNonce] = useState(0);
  const [quickLookVersionExpanded, setQuickLookVersionExpanded] = useState<boolean | null>(null);

  const expandedGroupSet = useMemo(
    () => new Set<InspectorGroupId>(inspectorExpandedGroups),
    [inspectorExpandedGroups],
  );

  const isGroupExpanded = useCallback(
    (groupId: InspectorGroupId): boolean => {
      if (groupId === 'versionHistory' && isQuickLookHosted) {
        return quickLookVersionExpanded ?? true;
      }
      return expandedGroupSet.has(groupId);
    },
    [expandedGroupSet, isQuickLookHosted, quickLookVersionExpanded],
  );

  const assetVersionSiblings = useMemo(() => {
    if (!asset) return [];
    const gid = asset.richMetadata?.versionStack?.groupID;
    if (gid && versionStacksByGroupId[gid]?.length) {
      return versionStacksByGroupId[gid];
    }
    const pool = allAssets.length > 0 ? allAssets : assets;
    const resolved = getVersionStackSiblingsFromPool(pool, asset.id);
    return resolved.length > 0 ? resolved : [asset];
  }, [asset, versionStacksByGroupId, allAssets, assets]);

  const availableCardSet = useMemo<Set<InspectorCardId>>(() => {
    const set = new Set<InspectorCardId>();
    if (!asset) return set;
    set.add('previewIdentity');
    set.add('quickActions');
    set.add('colorsAndTags');
    set.add('notesAndOCR');
    set.add('mediaSpecs');

    const showVersionHistory =
      !asset.isTrashed &&
      ((isQuickLookHosted && asset.mediaKind !== 'webBookmark') ||
        asset.mediaKind === 'document' ||
        assetVersionSiblings.length > 1 ||
        Boolean(asset.richMetadata?.versionStack));
    if (showVersionHistory) {
      set.add('versionHistory');
    }

    const exif = asset.richMetadata?.photoExif;
    const aiGen = asset.richMetadata?.aiGeneration;
    const socialPost = asset.richMetadata?.socialPost;
    const webPage = !socialPost ? asset.richMetadata?.webPage : null;
    const hasSocialOrWebMedia =
      getEffectiveSocialAttachments(socialPost).length > 0 ||
      isZeroDownloadVideoBookmark(socialPost) ||
      Boolean(
        webPage &&
          ((webPage.attachments?.length ?? 0) > 0 ||
            webPage.summary?.trim() ||
            webPage.hasVideo),
      ) ||
      (asset.mediaKind === 'webBookmark' &&
        !socialPost &&
        !asset.richMetadata?.githubRepo &&
        (hasPlayableBoundVideo(asset) ||
          isStreamableVideoUrl(asset.sourceURL) ||
          (asset.richMetadata?.videoClipAnnotations?.length ?? 0) > 0));

    if (hasMeaningfulAIGeneration(aiGen)) set.add('aiGeneration');
    if (hasMeaningfulCameraExif(exif)) set.add('photoExif');
    if (asset.richMetadata?.githubRepo) set.add('githubRepo');
    if (hasSocialOrWebMedia) set.add('socialMediaExtract');
    return set;
  }, [asset, isQuickLookHosted, assetVersionSiblings.length]);

  const hiddenGroupSet = useMemo(
    () => new Set<InspectorGroupId>(inspectorHiddenGroups),
    [inspectorHiddenGroups],
  );

  const applicableGroups = useMemo<InspectorGroupId[]>(() => {
    if (!asset) return [];
    return inspectorGroupOrder.filter((groupId) => {
      const def = INSPECTOR_GROUP_MAP[groupId];
      if (!def) return false;
      if (def.isSimilarGroup) return true;
      return def.cards.some((cardId) => availableCardSet.has(cardId));
    });
  }, [asset, inspectorGroupOrder, availableCardSet]);

  const visibleGroups = useMemo<InspectorGroupId[]>(() => {
    return applicableGroups.filter((groupId) => !hiddenGroupSet.has(groupId));
  }, [applicableGroups, hiddenGroupSet]);

  const hiddenApplicableCount = Math.max(0, applicableGroups.length - visibleGroups.length);

  const visibleGroupsRef = useRef<InspectorGroupId[]>(visibleGroups);
  visibleGroupsRef.current = visibleGroups;

  const cancelAllFlipAnims = useCallback(() => {
    activeFlipAnimsRef.current.forEach((anim) => {
      try {
        anim.cancel();
      } catch {
        // Ignore already finished animations
      }
    });
    activeFlipAnimsRef.current.clear();
  }, []);

  const captureGroupPositionsForFlip = useCallback(() => {
    const listEl = groupListRef.current;
    if (!listEl) return;
    const listRect = listEl.getBoundingClientRect();
    const snapshot = new Map<InspectorGroupId, number>();
    groupSlotElsRef.current.forEach((slotEl, groupId) => {
      if (!slotEl.isConnected) return;
      snapshot.set(groupId, slotEl.getBoundingClientRect().top - listRect.top);
    });
    if (snapshot.size > 0) {
      pendingFlipFirstTopsRef.current = snapshot;
    }
  }, []);

  const triggerGroupSettlePulse = useCallback(
    (groupId: InspectorGroupId) => {
      if (isReducedMotionPreferred(animationsDisabled)) return;
      if (settleTimerRef.current !== null) {
        window.clearTimeout(settleTimerRef.current);
      }
      setJustDroppedGroupId(groupId);
      settleTimerRef.current = window.setTimeout(() => {
        settleTimerRef.current = null;
        setJustDroppedGroupId((cur) => (cur === groupId ? null : cur));
      }, INSPECTOR_SETTLE_PULSE_MS);
    },
    [animationsDisabled],
  );

  const visibleGroupOrderKey = visibleGroups.join(',');
  const currentAssetId = asset?.id ?? null;

  // Capture live visual tops right before React commits a reordered DOM so both
  // local actions and external/synced store reorders animate seamlessly from mid-flight positions.
  if (
    currentAssetId !== null &&
    committedAssetIdRef.current === currentAssetId &&
    committedOrderKeyRef.current !== '' &&
    committedOrderKeyRef.current !== visibleGroupOrderKey &&
    pendingFlipFirstTopsRef.current === null
  ) {
    captureGroupPositionsForFlip();
  }

  useLayoutEffect(() => {
    const prevAssetId = committedAssetIdRef.current;
    const prevOrderKey = committedOrderKeyRef.current;
    committedAssetIdRef.current = currentAssetId;
    committedOrderKeyRef.current = visibleGroupOrderKey;

    if (currentAssetId === null || prevAssetId !== currentAssetId) {
      cancelAllFlipAnims();
      pendingFlipFirstTopsRef.current = null;
      return;
    }

    const firstTops = pendingFlipFirstTopsRef.current;
    pendingFlipFirstTopsRef.current = null;
    if (!firstTops || firstTops.size === 0 || prevOrderKey === visibleGroupOrderKey) {
      return;
    }

    cancelAllFlipAnims();
    const listEl = groupListRef.current;
    if (!listEl) return;

    const listRect = listEl.getBoundingClientRect();
    const reduced = isReducedMotionPreferred(animationsDisabled);
    const activeDragId = dragSessionRef.current?.active ? dragSessionRef.current.groupId : null;

    for (const groupId of visibleGroupsRef.current) {
      const slotEl = groupSlotElsRef.current.get(groupId);
      const firstY = firstTops.get(groupId);
      if (!slotEl || firstY === undefined) continue;
      const lastY = slotEl.getBoundingClientRect().top - listRect.top;
      const deltaY = firstY - lastY;
      if (Math.abs(deltaY) < 0.5) continue;

      const anim = animateInspectorGroupFlip(slotEl, deltaY, {
        isDragged: activeDragId === groupId,
        reducedMotion: reduced,
        onSettled: () => {
          if (activeFlipAnimsRef.current.get(groupId) === anim) {
            activeFlipAnimsRef.current.delete(groupId);
          }
        },
      });
      if (anim) {
        activeFlipAnimsRef.current.set(groupId, anim);
      }
    }
  }, [visibleGroupOrderKey, currentAssetId, animationsDisabled, cancelAllFlipAnims]);

  const stopAutoScrollLoop = useCallback(() => {
    if (autoScrollRafRef.current !== null) {
      window.cancelAnimationFrame(autoScrollRafRef.current);
      autoScrollRafRef.current = null;
    }
  }, []);

  const restoreBodyDragCursor = useCallback(() => {
    if (typeof document === 'undefined' || bodyCursorPrevRef.current === null) return;
    document.body.style.cursor = bodyCursorPrevRef.current;
    bodyCursorPrevRef.current = null;
  }, []);

  const clearLongPressTimer = useCallback(() => {
    if (longPressTimerRef.current !== null) {
      window.clearTimeout(longPressTimerRef.current);
      longPressTimerRef.current = null;
    }
  }, []);

  const activateGroupDrag = useCallback(
    (clientX: number, clientY: number) => {
      const sess = dragSessionRef.current;
      if (!sess || sess.active) return;
      clearLongPressTimer();
      sess.active = true;
      sess.currentX = clientX;
      sess.currentY = clientY;
      try {
        sess.captureEl?.setPointerCapture?.(sess.pointerId);
      } catch {
        // Ignore in synthetic jsdom pointer events
      }
      if (typeof document !== 'undefined' && bodyCursorPrevRef.current === null) {
        bodyCursorPrevRef.current = document.body.style.cursor;
        document.body.style.cursor = 'grabbing';
      }
      if (pillExitTimerRef.current !== null) {
        window.clearTimeout(pillExitTimerRef.current);
        pillExitTimerRef.current = null;
      }
      dragPillPosRef.current = { x: clientX, y: clientY };
      setPressingGroupId(null);
      setActiveGroupDragId(sess.groupId);
      setFloatingDragPill({
        groupId: sess.groupId,
        title: sess.title,
        icon: sess.icon,
        leaving: false,
      });
    },
    [clearLongPressTimer],
  );

  const finishGroupDrag = useCallback(() => {
    clearLongPressTimer();
    stopAutoScrollLoop();
    restoreBodyDragCursor();
    const sess = dragSessionRef.current;
    const wasActive = Boolean(sess?.active);
    const droppedGroupId = sess?.groupId ?? null;
    if (wasActive) {
      lastGroupDragEndedAtRef.current = Date.now();
    }
    if (sess?.captureEl) {
      try {
        if (sess.captureEl.hasPointerCapture?.(sess.pointerId)) {
          sess.captureEl.releasePointerCapture(sess.pointerId);
        }
      } catch {
        // Ignore if element unmounted
      }
    }
    dragSessionRef.current = null;
    setPressingGroupId(null);
    setActiveGroupDragId(null);
    setGroupDragListening(false);

    if (wasActive && droppedGroupId) {
      triggerGroupSettlePulse(droppedGroupId);
      setFloatingDragPill((prev) => (prev ? { ...prev, leaving: true } : null));
      if (pillExitTimerRef.current !== null) {
        window.clearTimeout(pillExitTimerRef.current);
      }
      pillExitTimerRef.current = window.setTimeout(() => {
        pillExitTimerRef.current = null;
        setFloatingDragPill(null);
      }, INSPECTOR_PILL_EXIT_MS);
    } else {
      setFloatingDragPill(null);
    }
  }, [clearLongPressTimer, stopAutoScrollLoop, restoreBodyDragCursor, triggerGroupSettlePulse]);

  useEffect(() => {
    return () => {
      clearLongPressTimer();
      stopAutoScrollLoop();
      restoreBodyDragCursor();
      cancelAllFlipAnims();
      if (pillExitTimerRef.current !== null) {
        window.clearTimeout(pillExitTimerRef.current);
        pillExitTimerRef.current = null;
      }
      if (settleTimerRef.current !== null) {
        window.clearTimeout(settleTimerRef.current);
        settleTimerRef.current = null;
      }
    };
  }, [clearLongPressTimer, stopAutoScrollLoop, restoreBodyDragCursor, cancelAllFlipAnims]);

  useEffect(() => {
    if (pendingDeleteIds.length === 0) return;
    const onKey = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        setPendingDeleteIds([]);
      }
    };
    window.addEventListener('keydown', onKey, true);
    return () => window.removeEventListener('keydown', onKey, true);
  }, [pendingDeleteIds.length]);

  const evaluateDragReorderAt = useCallback(
    (clientX: number, clientY: number) => {
      const sess = dragSessionRef.current;
      if (!sess || !sess.active) return;

      const listEl = groupListRef.current;
      if (!listEl) return;

      const listRect = listEl.getBoundingClientRect();
      const pointerYInList = clientY - listRect.top;
      const orderedIds = visibleGroupsRef.current;

      // Prefer untransformed offsetTop/offsetHeight layout geometry so mid-flight FLIP
      // transforms never distort hit-testing; fall back to getBoundingClientRect in jsdom.
      const offsetSlots: InspectorGroupLayoutSlot[] = [];
      let hasOffsetGeometry = false;
      for (const id of orderedIds) {
        const slotEl = groupSlotElsRef.current.get(id);
        if (!slotEl || !slotEl.isConnected) continue;
        const height = slotEl.offsetHeight;
        if (height > 0) hasOffsetGeometry = true;
        offsetSlots.push({ id, top: slotEl.offsetTop, height });
      }

      const slots: InspectorGroupLayoutSlot[] = hasOffsetGeometry
        ? offsetSlots
        : orderedIds
            .map((id) => {
              const slotEl = groupSlotElsRef.current.get(id);
              if (!slotEl || !slotEl.isConnected) return null;
              const rect = slotEl.getBoundingClientRect();
              return { id, top: rect.top - listRect.top, height: rect.height };
            })
            .filter((slot): slot is InspectorGroupLayoutSlot => slot !== null && slot.height > 0);

      const now = Date.now();
      const resolution = resolveInspectorDragTarget({
        slots,
        draggedGroupId: sess.groupId,
        pointerX: clientX,
        pointerYInList,
        listLeft: listRect.left,
        listWidth: listRect.width,
        lastSwap: sess.lastSwap,
        now,
      });

      if (resolution.resetLastSwap) {
        sess.lastSwap = null;
        return;
      }

      if (!resolution.targetId || !resolution.direction) return;

      sess.lastSwap = {
        targetId: resolution.targetId,
        direction: resolution.direction,
        pointerY: pointerYInList,
        at: now,
      };
      captureGroupPositionsForFlip();
      moveInspectorGroup(sess.groupId, resolution.targetId);
    },
    [captureGroupPositionsForFlip, moveInspectorGroup],
  );

  useEffect(() => {
    if (!groupDragListening) return;

    const tickEdgeAutoScroll = () => {
      autoScrollRafRef.current = null;
      const sess = dragSessionRef.current;
      const scrollEl = scrollContainerRef.current;
      if (!sess || !sess.active || !scrollEl) return;

      const rect = scrollEl.getBoundingClientRect();
      const scrollDelta = computeInspectorAutoScrollDelta(sess.currentY, rect.top, rect.bottom);
      if (scrollDelta === 0) return;

      const prevScrollTop = scrollEl.scrollTop;
      scrollEl.scrollTop += scrollDelta;
      if (scrollEl.scrollTop !== prevScrollTop) {
        evaluateDragReorderAt(sess.currentX, sess.currentY);
      }
      autoScrollRafRef.current = window.requestAnimationFrame(tickEdgeAutoScroll);
    };

    const ensureEdgeAutoScroll = (clientY: number) => {
      const scrollEl = scrollContainerRef.current;
      if (!scrollEl) return;
      const rect = scrollEl.getBoundingClientRect();
      const delta = computeInspectorAutoScrollDelta(clientY, rect.top, rect.bottom);
      if (delta !== 0) {
        if (autoScrollRafRef.current === null) {
          autoScrollRafRef.current = window.requestAnimationFrame(tickEdgeAutoScroll);
        }
      } else {
        stopAutoScrollLoop();
      }
    };

    const handlePointerMove = (e: PointerEvent) => {
      const sess = dragSessionRef.current;
      if (!sess || e.pointerId !== sess.pointerId) return;

      sess.currentX = e.clientX;
      sess.currentY = e.clientY;

      const dist = Math.hypot(e.clientX - sess.startX, e.clientY - sess.startY);
      if (!sess.active) {
        if (dist < INSPECTOR_DRAG_THRESHOLD_PX) return;
        activateGroupDrag(e.clientX, e.clientY);
      }

      // Direct GPU transform update on the floating pill (zero 60Hz React re-renders)
      dragPillPosRef.current = { x: e.clientX, y: e.clientY };
      if (dragPillRef.current) {
        dragPillRef.current.style.transform = `translate3d(${Math.round(
          e.clientX + 12,
        )}px, ${Math.round(e.clientY + 12)}px, 0)`;
      }

      ensureEdgeAutoScroll(e.clientY);
      evaluateDragReorderAt(e.clientX, e.clientY);
    };

    const handlePointerUp = (e: PointerEvent) => {
      const sess = dragSessionRef.current;
      if (!sess || e.pointerId !== sess.pointerId) return;
      finishGroupDrag();
    };

    const handleKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape' && dragSessionRef.current) {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        finishGroupDrag();
      }
    };

    const handleWindowBlur = () => {
      if (dragSessionRef.current) {
        finishGroupDrag();
      }
    };

    window.addEventListener('pointermove', handlePointerMove, true);
    window.addEventListener('pointerup', handlePointerUp, true);
    window.addEventListener('pointercancel', handlePointerUp, true);
    window.addEventListener('keydown', handleKeyDown, true);
    window.addEventListener('blur', handleWindowBlur);
    return () => {
      stopAutoScrollLoop();
      window.removeEventListener('pointermove', handlePointerMove, true);
      window.removeEventListener('pointerup', handlePointerUp, true);
      window.removeEventListener('pointercancel', handlePointerUp, true);
      window.removeEventListener('keydown', handleKeyDown, true);
      window.removeEventListener('blur', handleWindowBlur);
    };
  }, [
    groupDragListening,
    activateGroupDrag,
    evaluateDragReorderAt,
    finishGroupDrag,
    stopAutoScrollLoop,
  ]);

  const handleStartHeaderDrag = useCallback(
    (
      e: React.PointerEvent<HTMLDivElement>,
      groupId: InspectorGroupId,
      title: string,
      icon: React.ReactNode,
    ) => {
      if (e.button !== 0) return;
      if ((e.target as HTMLElement).closest('input, a, [data-no-card-drag="true"]')) {
        return;
      }
      clearLongPressTimer();
      dragSessionRef.current = {
        groupId,
        title,
        icon,
        pointerId: e.pointerId,
        captureEl: e.currentTarget,
        startX: e.clientX,
        startY: e.clientY,
        currentX: e.clientX,
        currentY: e.clientY,
        active: false,
        lastSwap: null,
      };
      setPressingGroupId(groupId);
      setGroupDragListening(true);
      longPressTimerRef.current = window.setTimeout(() => {
        longPressTimerRef.current = null;
        const sess = dragSessionRef.current;
        if (sess && !sess.active) {
          activateGroupDrag(sess.currentX, sess.currentY);
        }
      }, INSPECTOR_LONG_PRESS_MS);
    },
    [activateGroupDrag, clearLongPressTimer],
  );

  const handleHeaderClickCapture = useCallback((e: React.MouseEvent<HTMLDivElement>) => {
    if (Date.now() - lastGroupDragEndedAtRef.current < 180) {
      e.preventDefault();
      e.stopPropagation();
    }
  }, []);

  const handleHeaderContextMenu = useCallback(
    (e: React.MouseEvent<HTMLDivElement>, groupId: InspectorGroupId) => {
      e.preventDefault();
      e.stopPropagation();
      setGroupContextMenu({ groupId, point: { x: e.clientX, y: e.clientY } });
    },
    [],
  );

  const handleGroupExpandedChange = useCallback(
    (groupId: InspectorGroupId, nextExpanded: boolean) => {
      if (Date.now() - lastGroupDragEndedAtRef.current < 180) {
        return;
      }
      if (!nextExpanded) {
        if (groupId === 'overview') {
          flushPendingTitle();
          setBoardMenuOpen(false);
          setFolderMenuOpen(false);
        } else if (groupId === 'notesAndText') {
          flushPendingNotes();
        }
      }
      if (groupId === 'versionHistory' && isQuickLookHosted) {
        setQuickLookVersionExpanded(nextExpanded);
      }
      setInspectorGroupExpanded(groupId, nextExpanded);
    },
    [flushPendingNotes, flushPendingTitle, isQuickLookHosted, setInspectorGroupExpanded],
  );

  // Lazy similar assets, EXIF & local video technical metadata hydration
  const [similar, setSimilar] = useState<ScoredAsset[]>([]);
  const [loadingSimilar, setLoadingSimilar] = useState(false);
  const hydratedIdsRef = useRef<Set<string>>(new Set());
  const hydratedVideoIdsRef = useRef<Set<string>>(new Set());

  const hasExifOrAiMeta = Boolean(
    asset?.richMetadata?.photoExif || asset?.richMetadata?.aiGeneration,
  );
  const hasLocalVideoFile = Boolean(
    asset &&
      (asset.mediaKind === 'video' ||
        (asset.mediaKind === 'webBookmark' && hasLocalVideoOriginal(asset))),
  );
  const hasDetailedVideoMeta = hasDetailedVideoSpecs(asset?.richMetadata?.videoMetadata);
  const videoHydrationKey = asset
    ? `${asset.id}:${asset.contentHash || asset.fileName}`
    : '';

  useEffect(() => {
    let cancelled = false;
    if (!active || !asset) {
      if (!asset) {
        setSimilar([]);
        setLoadingSimilar(false);
      }
      return;
    }

    setSimilar([]);
    setLoadingSimilar(true);
    void getTransport()
      .similarAssets(asset.id, 12)
      .then((res) => {
        if (!cancelled) {
          setSimilar(res);
          setLoadingSimilar(false);
        }
      })
      .catch(() => {
        if (!cancelled) {
          setSimilar([]);
          setLoadingSimilar(false);
        }
      });

    if (
      (asset.mediaKind === 'image' ||
        asset.mediaKind === 'animatedImage' ||
        asset.mediaKind === 'designFile') &&
      !hasExifOrAiMeta &&
      !hydratedIdsRef.current.has(asset.id)
    ) {
      hydratedIdsRef.current.add(asset.id);
      void hydrateImageMetadata(asset.id);
    }

    if (
      hasLocalVideoFile &&
      !hasDetailedVideoMeta &&
      videoHydrationKey &&
      !hydratedVideoIdsRef.current.has(videoHydrationKey)
    ) {
      hydratedVideoIdsRef.current.add(videoHydrationKey);
      void hydrateVideoMetadata(asset.id);
    }

    return () => {
      cancelled = true;
    };
  }, [
    active,
    asset?.id,
    asset?.mediaKind,
    hasExifOrAiMeta,
    hasLocalVideoFile,
    hasDetailedVideoMeta,
    videoHydrationKey,
    hydrateImageMetadata,
    hydrateVideoMetadata,
  ]);

  const showSimilarSkeleton = useDelayedFlag(loadingSimilar && similar.length === 0, 300, 500);

  const copyText = async (text: string, toastMessage: string) => {
    if (!navigator.clipboard?.writeText) {
      pushToast({ message: '当前环境不支持直接写入剪贴板', tone: 'error', durationMs: 2400 });
      return;
    }
    try {
      await navigator.clipboard.writeText(text);
      pushToast({ message: toastMessage, tone: 'success', durationMs: 2200 });
    } catch {
      pushToast({ message: '无法写入系统剪贴板', tone: 'error', durationMs: 2400 });
    }
  };

  useEffect(() => {
    return () => {
      if (copiedTagTimerRef.current !== null) {
        window.clearTimeout(copiedTagTimerRef.current);
        copiedTagTimerRef.current = null;
      }
    };
  }, []);

  const handleCopyTagText = (tag: string, withHash = false, keyPrefix = 'single') => {
    const payload = withHash ? `#${tag}` : tag;
    const toastMessage = withHash ? `已复制标签「#${tag}」` : `已复制标签「${tag}」`;
    void copyText(payload, toastMessage);
    const key = `${keyPrefix}:${tag}`;
    setCopiedTagKey(key);
    if (copiedTagTimerRef.current !== null) {
      window.clearTimeout(copiedTagTimerRef.current);
    }
    copiedTagTimerRef.current = window.setTimeout(() => {
      copiedTagTimerRef.current = null;
      setCopiedTagKey((prev) => (prev === key ? null : prev));
    }, 900);
  };

  const handleFilterByTag = (tag: string) => {
    if (isQuickLookHosted) {
      onRequestCloseQuickLook?.();
      useCoordinatorStore.getState().closeQuickLook();
    }
    useLibraryStore.getState().recordTouchedTags([tag]);
    setDestination({ type: 'tag', name: tag });
  };

  const handleFilterByColor = (hex: string) => {
    if (isQuickLookHosted) {
      onRequestCloseQuickLook?.();
    }
    setDestination({ type: 'allItems' });
    setVisualFilterBarOpen(true);
    void setCriteria({ selectedColorHex: hex.toUpperCase() }, { type: 'allItems' });
  };

  const commitTitle = (targetAsset: AssetRecord) => {
    pendingTitleRef.current = null;
    const trimmed = titleDraft.trim();
    if (!trimmed) {
      setTitleDraft(targetAsset.title);
      return;
    }
    if (trimmed !== targetAsset.title) {
      void updateAssets({ assetIDs: [targetAsset.id], title: trimmed }, destination);
      if (!targetAsset.linkedOriginalPath && targetAsset.mediaKind !== 'webBookmark') {
        const proposedFileName = computeOriginalFileNameForTitle(targetAsset.fileName, trimmed);
        if (proposedFileName && proposedFileName !== targetAsset.fileName) {
          const pref = useCoordinatorStore.getState().renameFileWithTitle;
          if (pref === 'always') {
            setPendingFileRename(null);
            void useLibraryStore.getState().renameOriginalFile(targetAsset.id, trimmed);
          } else {
            setPendingFileRename({
              assetId: targetAsset.id,
              title: trimmed,
              proposedFileName,
              rememberAlways: false,
            });
          }
        } else {
          setPendingFileRename(null);
        }
      } else {
        setPendingFileRename(null);
      }
    }
  };

  const handleConfirmFileRename = async (targetAsset: AssetRecord) => {
    const prompt = pendingFileRename;
    if (!prompt || prompt.assetId !== targetAsset.id) return;
    if (titleDraft.trim() !== prompt.title) {
      setPendingFileRename(null);
      return;
    }
    setRenamingOriginalFile(true);
    try {
      if (prompt.rememberAlways) {
        await useCoordinatorStore.getState().setRenameFileWithTitle('always');
      }
      await useLibraryStore.getState().renameOriginalFile(prompt.assetId, prompt.title);
    } finally {
      setRenamingOriginalFile(false);
      setPendingFileRename(null);
    }
  };

  const handleNotesChange = (targetAsset: AssetRecord, value: string) => {
    setNotesDraft(value);
    const savedValue =
      lastSavedNotesRef.current.assetId === targetAsset.id
        ? lastSavedNotesRef.current.value
        : targetAsset.notes;
    if (value !== savedValue) {
      pendingNotesRef.current = { assetId: targetAsset.id, value };
    } else if (pendingNotesRef.current?.assetId === targetAsset.id) {
      pendingNotesRef.current = null;
    }
    if (notesTimerRef.current !== null) {
      window.clearTimeout(notesTimerRef.current);
    }
    notesTimerRef.current = window.setTimeout(() => {
      notesTimerRef.current = null;
      const pending = pendingNotesRef.current;
      if (pending && pending.assetId === targetAsset.id) {
        pendingNotesRef.current = null;
        lastSavedNotesRef.current = { assetId: targetAsset.id, value: pending.value };
        const liveDest = useCoordinatorStore.getState().destination;
        void updateAssets({ assetIDs: [targetAsset.id], notes: pending.value }, liveDest).catch(
          () => {},
        );
      }
    }, 450);
  };

  const flushNotesNow = (targetAsset: AssetRecord) => {
    if (notesTimerRef.current !== null) {
      window.clearTimeout(notesTimerRef.current);
      notesTimerRef.current = null;
    }
    const savedValue =
      lastSavedNotesRef.current.assetId === targetAsset.id
        ? lastSavedNotesRef.current.value
        : targetAsset.notes;
    if (
      pendingNotesRef.current?.assetId === targetAsset.id ||
      notesDraft !== savedValue
    ) {
      const valueToSave =
        pendingNotesRef.current?.assetId === targetAsset.id
          ? pendingNotesRef.current.value
          : notesDraft;
      pendingNotesRef.current = null;
      lastSavedNotesRef.current = { assetId: targetAsset.id, value: valueToSave };
      const liveDest = useCoordinatorStore.getState().destination;
      void updateAssets({ assetIDs: [targetAsset.id], notes: valueToSave }, liveDest).catch(
        () => {},
      );
    }
  };

  const folderLabelFor = (folderId: string | null | undefined): string => {
    if (!folderId) return '收件箱';
    return folders.find((f) => f.id === folderId)?.name ?? '文件夹';
  };

  const ambientStyle = computeAmbientTintStyle(
    asset?.dominantColors[0]?.hex,
    isDark,
    'inspector',
  );
  const transport = getTransport();
  const isGroupOrderCustomized = isInspectorGroupOrderCustomized(inspectorGroupOrder);
  const isGroupExpandedCustomized = isInspectorExpandedGroupsCustomized(inspectorExpandedGroups);
  const isGroupHiddenCustomized = isInspectorHiddenGroupsCustomized(inspectorHiddenGroups);
  const isGroupLayoutCustomized =
    isGroupOrderCustomized || isGroupExpandedCustomized || isGroupHiddenCustomized;

  // -------------------------------------------------------------------------
  // Single Asset Card Body Renderers (hosted inside Major Collapsible Categories)
  // -------------------------------------------------------------------------

  const renderClipAnnotationsSummary = (targetAsset: AssetRecord) => {
    const clips = getVideoClipAnnotations(targetAsset);
    if (clips.length === 0) return null;
    return (
      <div
        data-testid="inspector-video-clips-summary"
        className="flex flex-col gap-1.5 pt-1.5 border-t border-[var(--win-stroke-divider)]"
      >
        <div className="flex items-center justify-between gap-2">
          <span className="inline-flex items-center gap-1 text-[10.5px] font-semibold text-[var(--text-secondary)]">
            <Bookmark16Regular className="w-3 h-3 text-[var(--accent)]" />
            <span>片段标注</span>
          </span>
          <span className="text-[10px] font-medium text-[var(--text-tertiary)] charkle-tabular">
            {clips.length} 个片段
          </span>
        </div>
        <div className="flex flex-col gap-1">
          {clips.slice(0, 5).map((clip) => (
            <button
              key={clip.id}
              type="button"
              data-testid={`inspector-clip-item-${clip.id}`}
              onClick={() => {
                requestVideoClipSeek({
                  assetId: targetAsset.id,
                  clipId: clip.id,
                  startSeconds: clip.startSeconds,
                  endSeconds: clip.endSeconds,
                  autoplay: true,
                });
                if (!isQuickLookHosted) {
                  openQuickLook(targetAsset.id, null);
                }
              }}
              className="charkle-pressable w-full px-2 py-1 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)]/75 hover:bg-[var(--win-subtle-hover)] text-left flex items-center gap-1.5 min-w-0 cursor-pointer"
            >
              <span
                className="w-1.5 h-1.5 rounded-full shrink-0"
                style={{ backgroundColor: sanitizeClipColorHex(clip.colorHex, '#2A60E0') }}
              />
              <span className="text-[10.5px] font-semibold charkle-mono charkle-tabular text-[var(--accent)] shrink-0">
                {formatVideoClipRange(clip.startSeconds, clip.endSeconds)}
              </span>
              <span className="text-[11px] text-[var(--text-primary)]/90 truncate flex-1 min-w-0">
                {clip.title || clip.note || '未命名片段'}
              </span>
            </button>
          ))}
        </div>
        {clips.length > 5 && !isQuickLookHosted && (
          <button
            type="button"
            onClick={() => openQuickLook(targetAsset.id, null)}
            className="text-[10.5px] font-medium text-[var(--accent)] hover:underline text-left cursor-pointer"
          >
            在详情页查看全部 {clips.length} 个片段
          </button>
        )}
      </div>
    );
  };

  const renderSingleAssetCard = (section: InspectorCardId, targetAsset: AssetRecord) => {
    if (section === 'previewIdentity') {
      const isInlineDocPreview = isInlineDocumentCardAsset(targetAsset);
      const isAlphaPreview = isAlphaCapableMediaAsset(targetAsset);
      const previewContentWidth = Math.max(200, Math.min(420, inspectorWidth - 48));
      const storeThumbRev = thumbnailRevisions[targetAsset.id] ?? 0;
      const thumbVersion =
        thumbBustNonce > 0 || storeThumbRev > 0
          ? `${String(targetAsset.updatedAt ?? 0)}-${thumbBustNonce}-${storeThumbRev}`
          : targetAsset.updatedAt;
      const previewSrc = withThumbCacheBust(
        previewFallbackThumb
          ? transport.thumbnailUrl(targetAsset.id, 'grid520')
          : transport.thumbnailUrl(targetAsset.id, 'preview1400'),
        thumbVersion,
      );
      const plainBookmark = isPlainWebBookmark(targetAsset);

      return (
        <div
          key="previewIdentity"
          data-inspector-card="previewIdentity"
          className="flex flex-col gap-2"
        >
            {/* Resizable proportional preview: dragging borders resizes the gallery card & reflows surrounding layout live */}
            {!isQuickLookHosted && (
              <>
                <ResizableAssetPreview
                  asset={targetAsset}
                  stageMaxWidth={previewContentWidth}
                  isInlineDocPreview={isInlineDocPreview}
                  isAlphaPreview={isAlphaPreview}
                  plainBookmark={plainBookmark}
                  previewSrc={previewSrc}
                  previewLoadFailed={previewLoadFailed}
                  onPreviewImageError={() => {
                    if (!previewFallbackThumb) setPreviewFallbackThumb(true);
                    else setPreviewLoadFailed(true);
                  }}
                  onPointerDownPreview={(e) => {
                    beginPointerDrag(
                      e,
                      {
                        kind: 'assets',
                        assetIds: [targetAsset.id],
                        previewAssetId: targetAsset.id,
                        title: targetAsset.title,
                      },
                      { forceOutboundOleOnDrag: true },
                    );
                  }}
                  onClickPreview={() => {
                    if (wasRecentPointerDrag()) return;
                    if (plainBookmark && targetAsset.sourceURL) {
                      const domain = formatBookmarkDomain(targetAsset);
                      void transport
                        .openExternalUrl(targetAsset.sourceURL)
                        .then(() => {
                          pushToast({
                            message: `已在默认浏览器中打开 ${domain}`,
                            tone: 'info',
                          });
                        })
                        .catch(() => {
                          pushToast({ message: '无法在默认浏览器中打开链接', tone: 'error' });
                        });
                      void markAssetOpened(targetAsset.id);
                      return;
                    }
                    openQuickLook(targetAsset.id, null);
                  }}
                  renderDocumentPreview={(previewHeight) => (
                    <InspectorDocumentPreview asset={targetAsset} previewHeight={previewHeight} />
                  )}
                />

                <InspectorInnerDivider />
              </>
            )}

            <div className="flex flex-col gap-1.5">
              <input
                ref={titleInputRef}
                type="text"
                value={titleDraft}
                aria-label="素材标题"
                placeholder="素材标题"
                onChange={(e) => {
                  const val = e.target.value;
                  setTitleDraft(val);
                  pendingTitleRef.current =
                    val.trim() && val.trim() !== targetAsset.title
                      ? { assetId: targetAsset.id, value: val, original: targetAsset.title }
                      : null;
                }}
                onBlur={() => commitTitle(targetAsset)}
                onKeyDown={(e) => {
                  if (e.nativeEvent.isComposing || e.keyCode === 229) return;
                  if (e.key === 'Enter') {
                    e.currentTarget.blur();
                  }
                }}
                className="w-full px-1.5 -mx-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-transparent hover:bg-[var(--win-subtle-hover)] focus:bg-[var(--win-workspace-field)] border border-transparent focus:border-[var(--accent)] text-[13.5px] font-semibold text-[var(--text-primary)] outline-none"
              />

              {pendingFileRename && pendingFileRename.assetId === targetAsset.id && (
                <div
                  data-testid="inspector-rename-file-prompt"
                  className="mt-1 p-2.5 rounded-[var(--win-radius-card)] bg-[var(--win-layer-default)] border border-[var(--win-stroke-card)] flex flex-col gap-2"
                >
                  <div className="text-[12px] font-medium text-[var(--text-primary)] leading-snug break-all">
                    把文件也改名为「{pendingFileRename.proposedFileName}」？
                  </div>
                  <label className="inline-flex items-center gap-1.5 text-[11.5px] text-[var(--text-secondary)] select-none cursor-pointer w-fit">
                    <input
                      type="checkbox"
                      checked={pendingFileRename.rememberAlways}
                      onChange={(e) =>
                        setPendingFileRename((prev) =>
                          prev ? { ...prev, rememberAlways: e.target.checked } : null,
                        )
                      }
                      className="w-3.5 h-3.5 rounded-[3px] accent-[var(--accent)] cursor-pointer"
                    />
                    <span>以后都这样</span>
                  </label>
                  <div className="flex items-center gap-1.5">
                    <button
                      type="button"
                      disabled={renamingOriginalFile}
                      onClick={() => void handleConfirmFileRename(targetAsset)}
                      className="charkle-pressable px-2.5 py-1 rounded-[var(--win-radius-control)] bg-[var(--accent)] text-[var(--accent-text)] text-[11.5px] font-medium hover:brightness-95 cursor-pointer disabled:opacity-50"
                    >
                      重命名文件
                    </button>
                    <button
                      type="button"
                      disabled={renamingOriginalFile}
                      onClick={() => setPendingFileRename(null)}
                      className="charkle-pressable px-2.5 py-1 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] text-[11.5px] font-medium cursor-pointer"
                    >
                      保持原文件名
                    </button>
                  </div>
                </div>
              )}

              <div className="flex items-center gap-[3px]">
                {[1, 2, 3, 4, 5].map((star) => {
                  const filled = star <= targetAsset.rating;
                  const isPeakStar = star === targetAsset.rating;
                  return (
                    <button
                      key={star}
                      type="button"
                      aria-label={`评为 ${star} 星`}
                      onClick={() => {
                        const nextRating = targetAsset.rating === star ? 0 : star;
                        void updateAssets(
                          { assetIDs: [targetAsset.id], rating: nextRating },
                          destination,
                        );
                      }}
                      className={[
                        'charkle-pressable h-5 w-5 inline-flex items-center justify-center rounded-[var(--win-radius-control)] cursor-pointer',
                        filled
                          ? 'text-[#E5B243]'
                          : 'text-[var(--text-tertiary)]/55 hover:text-[var(--text-secondary)]',
                        isPeakStar ? 'charkle-micro-pop' : '',
                      ].join(' ')}
                    >
                      {filled ? (
                        <Star16Filled className="w-3.5 h-3.5" />
                      ) : (
                        <Star16Regular className="w-3.5 h-3.5" />
                      )}
                    </button>
                  );
                })}
              </div>
            </div>
        </div>
      );
    }

    if (section === 'quickActions') {
      const folderPath = targetAsset.folderID
        ? `当前所在：${getFolderDisplayPath(folders, targetAsset.folderID)}`
        : '当前所在：收件箱';
      const currentFolderObj = targetAsset.folderID
        ? folders.find((f) => f.id === targetAsset.folderID) ?? null
        : null;
      const plainBookmark = isPlainWebBookmark(targetAsset);
      const canRefreshRich = Boolean(
        targetAsset.sourceURL &&
          (targetAsset.richMetadata?.githubRepo ||
            targetAsset.richMetadata?.socialPost ||
            targetAsset.mediaKind === 'webBookmark'),
      );
      const hasBoundLocalVideo =
        targetAsset.mediaKind === 'webBookmark' && hasPlayableBoundVideo(targetAsset);

      return (
        <div key="quickActions" data-inspector-card="quickActions">
          {targetAsset.isTrashed ? (
            <div className="grid grid-cols-2 gap-2">
              <button
                type="button"
                onClick={() => {
                  const id = targetAsset.id;
                  void updateAssets(
                    { assetIDs: [id], isTrashed: false },
                    destination,
                  ).then(() => pushToast({ message: '已放回原处', tone: 'success' }));
                }}
                className="charkle-pressable h-8 px-2.5 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[11.5px] font-semibold inline-flex items-center justify-center gap-1.5 cursor-pointer"
              >
                <ArrowReset20Regular className="w-3.5 h-3.5" />
                <span>放回原处</span>
              </button>
              <button
                type="button"
                onClick={() => setPendingDeleteIds([targetAsset.id])}
                className="charkle-pressable h-8 px-2.5 rounded-[var(--win-radius-control)] bg-[var(--danger-soft)] hover:bg-[var(--danger)]/20 text-[var(--danger)] text-[11.5px] font-medium inline-flex items-center justify-center gap-1.5 cursor-pointer"
              >
                <Delete16Regular className="w-3.5 h-3.5" />
                <span>彻底删除</span>
              </button>
            </div>
          ) : (
            <div className="flex flex-col gap-2">
              {/* Row 1: Explicit Folder Property Row */}
              <div className="flex items-center justify-between gap-2">
                <span className="text-[11px] font-medium text-[var(--text-secondary)] shrink-0">
                  文件夹
                </span>
                <Tooltip content={folderPath} side="top">
                  <button
                    ref={folderBtnRef}
                    type="button"
                    data-testid="inspector-folder-select-btn"
                    onClick={() => setFolderMenuOpen((v) => !v)}
                    className="charkle-pressable win-control-elevation max-w-[196px] h-[28px] px-2.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[11.5px] font-medium text-[var(--text-primary)] inline-flex items-center gap-1.5 cursor-pointer min-w-0"
                  >
                    {currentFolderObj ? (
                      <CharkleFolderIcon
                        colorHex={currentFolderObj.colorHex}
                        customSymbol={currentFolderObj.customSymbol}
                        size={14}
                        isActive
                      />
                    ) : (
                      <Folder16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)] shrink-0" />
                    )}
                    <span className="truncate">{folderLabelFor(targetAsset.folderID)}</span>
                    <ChevronDown12Regular className="w-3 h-3 text-[var(--text-tertiary)] shrink-0" />
                  </button>
                </Tooltip>
              </div>

              {/* Row 2: Single-Row Core Action Strip ([加入情绪板] + [拷贝] [定位] [打开来源] + [···]) */}
              <div className="flex items-center gap-1.5">
                <button
                  ref={boardBtnRef}
                  type="button"
                  onClick={() => setBoardMenuOpen((v) => !v)}
                  className="charkle-pressable win-control-elevation flex-1 min-w-0 h-[28px] px-2 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[11.5px] font-medium text-[var(--text-primary)] inline-flex items-center justify-center gap-1.5 cursor-pointer"
                >
                  <CharkleIcon name="moodboard" style="duotone" size={14} />
                  <span className="truncate">加入情绪板</span>
                </button>

                <Tooltip content="拷贝文件" shortcut="Ctrl+C">
                  <button
                    type="button"
                    aria-label="拷贝"
                    onClick={() =>
                      void useLibraryStore.getState().copyAssetsWithFeedback([targetAsset.id])
                    }
                    className="charkle-pressable win-control-elevation w-[28px] h-[28px] rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer shrink-0"
                  >
                    <Copy16Regular className="w-3.5 h-3.5" />
                  </button>
                </Tooltip>

                {targetAsset.mediaKind !== 'webBookmark' && (
                  <Tooltip content="用默认应用打开 (Ctrl+O)">
                    <button
                      type="button"
                      aria-label="用默认应用打开"
                      data-testid="inspector-open-default-app"
                      onClick={() =>
                        void useLibraryStore
                          .getState()
                          .openAssetsWithDefaultApp([targetAsset.id], { preferStackPrimary: false })
                      }
                      className="charkle-pressable win-control-elevation w-[28px] h-[28px] rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer shrink-0"
                    >
                      <Open16Regular className="w-3.5 h-3.5" />
                    </button>
                  </Tooltip>
                )}

                <Tooltip content="在文件资源管理器中显示">
                  <button
                    type="button"
                    aria-label="定位文件"
                    onClick={() =>
                      void transport.revealInExplorer(targetAsset.id).catch(() => {
                        pushToast({ message: '无法定位本地文件', tone: 'error' });
                      })
                    }
                    className="charkle-pressable win-control-elevation w-[28px] h-[28px] rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer shrink-0"
                  >
                    <FolderOpen16Regular className="w-3.5 h-3.5" />
                  </button>
                </Tooltip>

                {targetAsset.sourceURL && (
                  <Tooltip content={plainBookmark ? '在默认浏览器中打开' : '打开来源网页'}>
                    <button
                      type="button"
                      aria-label={plainBookmark ? '在默认浏览器中打开' : '打开来源网页'}
                      onClick={() => {
                        if (!targetAsset.sourceURL) return;
                        const domain = formatBookmarkDomain(targetAsset);
                        void transport
                          .openExternalUrl(targetAsset.sourceURL)
                          .then(() => {
                            if (plainBookmark) {
                              pushToast({
                                message: `已在默认浏览器中打开 ${domain}`,
                                tone: 'info',
                              });
                            }
                          })
                          .catch(() => {
                            pushToast({ message: '无法在默认浏览器中打开链接', tone: 'error' });
                          });
                        if (plainBookmark) {
                          void markAssetOpened(targetAsset.id);
                        }
                      }}
                      className="charkle-pressable win-control-elevation w-[28px] h-[28px] rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer shrink-0"
                    >
                      <Open16Regular className="w-3.5 h-3.5" />
                    </button>
                  </Tooltip>
                )}

                <Tooltip content="更多操作" side="top">
                  <span className="inline-flex shrink-0">
                    <DropdownMenu
                      side="bottom"
                      align="end"
                      trigger={
                        <button
                          type="button"
                          data-testid="inspector-quick-actions-more-btn"
                          aria-label="更多快捷操作"
                          className="charkle-pressable win-control-elevation w-[28px] h-[28px] rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] inline-flex items-center justify-center cursor-pointer shrink-0"
                        >
                          <MoreHorizontal16Regular className="w-3.5 h-3.5" />
                        </button>
                      }
                    >
                  <MenuItem
                    icon={<Cut16Regular className="w-4 h-4" />}
                    shortcut="Ctrl+X"
                    onSelect={() =>
                      void cutAssets([targetAsset.id]).then(() =>
                        pushToast({
                          message: '已剪切，前往目标文件夹按 Ctrl+V 移动',
                          tone: 'info',
                        }),
                      )
                    }
                  >
                    剪切
                  </MenuItem>

                  {canRefreshRich && (
                    <MenuItem
                      disabled={refreshingRichAssetId === targetAsset.id}
                      icon={<ArrowSync16Regular className="w-4 h-4" />}
                      onSelect={async () => {
                        const reqAssetId = targetAsset.id;
                        setRefreshingRichAssetId(reqAssetId);
                        try {
                          await refreshRichAsset(reqAssetId);
                          setPreviewFallbackThumb(false);
                          setPreviewLoadFailed(false);
                          setThumbBustNonce((n) => n + 1);
                        } catch (err) {
                          pushToast({
                            message: `刷新元数据失败：${err instanceof Error ? err.message : String(err)}`,
                            tone: 'error',
                          });
                        } finally {
                          setRefreshingRichAssetId((cur) => (cur === reqAssetId ? null : cur));
                        }
                      }}
                    >
                      {refreshingRichAssetId === targetAsset.id ? '刷新中…' : '刷新元数据'}
                    </MenuItem>
                  )}

                  {hasBoundLocalVideo && (
                    <MenuItem
                      disabled={releasingLocalVideoId === targetAsset.id}
                      icon={<Cloud16Regular className="w-4 h-4" />}
                      onSelect={async () => {
                        const reqId = targetAsset.id;
                        setReleasingLocalVideoId(reqId);
                        try {
                          await releaseBookmarkLocalVideos([reqId], destination, {
                            allowPinned: true,
                          });
                        } finally {
                          setReleasingLocalVideoId((cur) => (cur === reqId ? null : cur));
                        }
                      }}
                    >
                      释放本地空间
                    </MenuItem>
                  )}

                  <MenuSeparator />

                  <MenuItem
                    tone="danger"
                    icon={<Delete16Regular className="w-4 h-4" />}
                    shortcut="Del"
                    data-testid="inspector-move-to-trash-item"
                    onSelect={() => {
                      const id = targetAsset.id;
                      void updateAssets({ assetIDs: [id], isTrashed: true }, destination, {
                        undoMessage: '已移至回收站',
                        undoPatch: { assetIDs: [id], isTrashed: false },
                      });
                    }}
                  >
                    移至回收站
                  </MenuItem>
                    </DropdownMenu>
                  </span>
                </Tooltip>
              </div>
            </div>
          )}
        </div>
      );
    }

    if (section === 'colorsAndTags') {
      const swatches =
        targetAsset.mediaKind === 'document' && !targetAsset.fileName.toLowerCase().endsWith('.swatch')
          ? []
          : targetAsset.dominantColors.slice(0, 6);
      return (
        <div
          key="colorsAndTags"
          data-inspector-card="colorsAndTags"
          className="flex flex-col gap-2.5"
        >
            {swatches.length > 0 && (
              <>
                <div
                  data-testid="inspector-color-strip"
                  className="flex items-center gap-1.5 w-full"
                >
                  {swatches.map((swatch) => {
                    const hex = swatch.hex.toUpperCase();
                    return (
                      <Tooltip key={hex} content={`${hex} · 单击复制 / 右键按此色筛选`}>
                        <button
                          type="button"
                          aria-label={`复制色值 ${hex}`}
                          onClick={() => void copyText(hex, `已复制色值 ${hex}`)}
                          onContextMenu={(e) => {
                            e.preventDefault();
                            e.stopPropagation();
                            setSwatchMenu({ hex, point: { x: e.clientX, y: e.clientY } });
                          }}
                          style={{ backgroundColor: hex }}
                          className="charkle-pressable flex-1 min-w-0 h-[22px] rounded-[var(--win-radius-control)] border border-black/14 dark:border-white/16 hover:ring-1 hover:ring-[var(--accent)] cursor-pointer"
                        />
                      </Tooltip>
                    );
                  })}
                </div>
                <InspectorInnerDivider />
              </>
            )}

            <div className="flex flex-col gap-[7px]">
              {(() => {
                const enrichStatus = resolveEnrichEngineStatus(aiState, typesafeState, [
                  targetAsset,
                ]);
                const isEnrichingThis = enrichingAssetIds.includes(targetAsset.id);
                const hasExistingTagging =
                  targetAsset.suggestedTags.length > 0 || Boolean(targetAsset.aiDescription);
                return (
                  <div className="flex items-center justify-between gap-2">
                    <span className="text-[10.5px] font-medium text-[var(--text-secondary)]">
                      标签
                    </span>
                    <div className="flex items-center gap-2 shrink-0">
                      {targetAsset.tags.length >= 2 && (
                        <Tooltip content="复制全部标签">
                          <button
                            type="button"
                            data-testid="inspector-copy-all-tags-btn"
                            aria-label="复制全部标签"
                            onClick={() =>
                              void copyText(
                                targetAsset.tags.join(', '),
                                `已复制全部 ${targetAsset.tags.length} 个标签`,
                              )
                            }
                            className="charkle-pressable inline-flex items-center gap-1 px-1.5 py-0.5 rounded-[var(--win-radius-control)] text-[10.5px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
                          >
                            <Copy16Regular className="w-3 h-3" />
                            <span>复制全部</span>
                          </button>
                        </Tooltip>
                      )}
                      {enrichStatus.canEnrich && (
                        <Tooltip
                          content={
                            enrichStatus.label
                              ? `当前引擎：${enrichStatus.label}`
                              : '运行 AI 自动打标'
                          }
                          side="top"
                        >
                          <button
                            type="button"
                            data-testid="inspector-ai-tag-btn"
                            disabled={enrichingAssetIds.length > 0}
                            onClick={() => void enrichAssets([targetAsset.id], destination)}
                            className="charkle-pressable inline-flex items-center gap-1 text-[10.5px] font-medium text-[var(--accent)] hover:underline disabled:opacity-50 cursor-pointer"
                          >
                            <Sparkle16Regular className="w-3 h-3" />
                            <span>
                              {isEnrichingThis
                                ? `${enrichEngineLabel ?? 'AI 打标'}中${
                                    enrichProgress && enrichProgress.total > 1
                                      ? ` (${enrichProgress.completed}/${enrichProgress.total})`
                                      : '…'
                                  }`
                                : hasExistingTagging
                                  ? '重新打标'
                                  : 'AI 打标'}
                            </span>
                          </button>
                        </Tooltip>
                      )}
                    </div>
                  </div>
                );
              })()}

              {targetAsset.tags.length > 0 && (
                <div className="flex flex-wrap gap-1.5">
                  {targetAsset.tags.map((tag) => {
                    const isCopied = copiedTagKey === `single:${tag}`;
                    return (
                      <span
                        key={tag}
                        data-testid={`inspector-tag-chip-${tag}`}
                        className={[
                          'inline-flex items-center rounded-[var(--win-radius-control)] border text-[11px] font-medium transition-colors duration-[83ms]',
                          isCopied
                            ? 'bg-[var(--accent-soft)] border-[var(--accent)]/40 text-[var(--accent)]'
                            : 'bg-[var(--bg-subtle)]/75 border-[var(--win-stroke-control)] hover:border-[var(--win-stroke-control-bevel)] text-[var(--text-primary)]',
                        ].join(' ')}
                      >
                        <Tooltip content="单击复制标签文字，右键更多操作">
                          <button
                            type="button"
                            aria-label={`复制标签 ${tag}`}
                            onClick={() => handleCopyTagText(tag, false, 'single')}
                            onContextMenu={(e) => {
                              e.preventDefault();
                              e.stopPropagation();
                              setTagMenu({
                                tag,
                                targetIds: [targetAsset.id],
                                point: { x: e.clientX, y: e.clientY },
                              });
                            }}
                            className="charkle-pressable inline-flex items-center gap-1 pl-2 pr-1 py-[3.5px] rounded-l-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] cursor-pointer focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]"
                          >
                            <span>#{tag}</span>
                            {isCopied && (
                              <Checkmark16Regular
                                aria-hidden="true"
                                className="w-2.5 h-2.5 text-[var(--accent)] shrink-0"
                              />
                            )}
                          </button>
                        </Tooltip>
                        <button
                          type="button"
                          aria-label={`移除标签 ${tag}`}
                          onClick={(e) => {
                            e.stopPropagation();
                            void updateAssets(
                              { assetIDs: [targetAsset.id], removeTags: [tag] },
                              destination,
                            );
                          }}
                          className="pl-0.5 pr-1.5 py-[3.5px] rounded-r-[var(--win-radius-control)] text-[var(--text-tertiary)] hover:text-[var(--danger)] hover:bg-[var(--danger-soft)]/70 cursor-pointer inline-flex items-center"
                        >
                          <Dismiss16Regular className="w-2.5 h-2.5" />
                        </button>
                      </span>
                    );
                  })}
                </div>
              )}

              <TagAutocompleteInput
                value={newTagDraft}
                onChange={setNewTagDraft}
                onCommitTags={(tags) => {
                  const committedNorms = new Set(tags.map((t) => normalizeSearchText(t)));
                  const matchingSuggested = targetAsset.suggestedTags.filter((s) =>
                    committedNorms.has(normalizeSearchText(s)),
                  );
                  void updateAssets(
                    {
                      assetIDs: [targetAsset.id],
                      addTags: tags,
                      ...(matchingSuggested.length > 0
                        ? { dismissSuggestedTags: matchingSuggested }
                        : {}),
                    },
                    destination,
                  );
                }}
                suggestedAssetTags={targetAsset.suggestedTags}
                excludedTags={targetAsset.tags}
                placeholder="添加标签，支持拼音与首字母联想…"
                ariaLabel="添加标签"
                data-testid="inspector-single-tag-input"
              />

              {targetAsset.suggestedTags.length > 0 && (
                <div className="pt-0.5 flex flex-col gap-1.5">
                  <div className="flex items-center gap-2">
                    <span className="text-[10.5px] font-semibold text-[var(--text-secondary)]">
                      AI 建议标签
                    </span>
                    <span className="flex-1" />
                    <Tooltip content="忽略并清空当前未采纳的建议标签" side="top">
                      <button
                        type="button"
                        onClick={() => {
                          void updateAssets(
                            {
                              assetIDs: [targetAsset.id],
                              dismissSuggestedTags: [...targetAsset.suggestedTags],
                            },
                            destination,
                          ).then(() =>
                            pushToast({ message: '已清空未采纳的建议标签', tone: 'info' }),
                          );
                        }}
                        className="text-[10.5px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] cursor-pointer"
                      >
                        清空
                      </button>
                    </Tooltip>
                    <button
                      type="button"
                      onClick={() =>
                        void updateAssets(
                          { assetIDs: [targetAsset.id], acceptSuggestedTags: true },
                          destination,
                        )
                      }
                      className="text-[10.5px] font-medium text-[var(--accent)] hover:underline cursor-pointer"
                    >
                      全部采纳
                    </button>
                  </div>
                  <div className="flex flex-wrap gap-[5px]">
                    {targetAsset.suggestedTags.map((tag) => (
                      <Tooltip key={tag} content="点击采纳标签，右键可忽略此建议" side="top">
                        <button
                          type="button"
                          onClick={() =>
                            void updateAssets(
                              {
                                assetIDs: [targetAsset.id],
                                addTags: [tag],
                                dismissSuggestedTags: [tag],
                              },
                              destination,
                            )
                          }
                          onContextMenu={(e) => {
                            e.preventDefault();
                            e.stopPropagation();
                            setSuggestedTagMenu({ tag, point: { x: e.clientX, y: e.clientY } });
                          }}
                          className="charkle-pressable inline-flex items-center gap-[3px] px-2 py-[3.5px] rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:bg-[var(--accent)]/20 text-[11px] font-medium text-[var(--accent)] cursor-pointer"
                        >
                          <span>+</span>
                          <span>{tag}</span>
                        </button>
                      </Tooltip>
                    ))}
                  </div>
                </div>
              )}
            </div>
        </div>
      );
    }

    if (section === 'notesAndOCR') {
      return (
        <div key="notesAndOCR" data-inspector-card="notesAndOCR" className="flex flex-col gap-2">
            <textarea
              rows={3}
              value={notesDraft}
              aria-label="素材备注"
              placeholder="添加灵感备注、构图笔记或来源说明…"
              onChange={(e) => handleNotesChange(targetAsset, e.target.value)}
              onBlur={() => flushNotesNow(targetAsset)}
              className="win-input-elevation w-full min-h-[64px] max-h-[120px] px-2.5 py-2 rounded-[var(--win-radius-control)] bg-[var(--win-workspace-field)] text-[11.5px] leading-relaxed text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none resize-y charkle-scroll"
            />

            {targetAsset.ocrText && (
              <div className="p-2 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)]/55 flex flex-col gap-1">
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[10.5px] font-semibold text-[var(--text-secondary)]">
                    {targetAsset.mediaKind === 'document' ? '文档文本' : 'OCR 识别文字'}
                  </span>
                  <button
                    type="button"
                    onClick={() => void copyText(targetAsset.ocrText!, '已复制识别文字')}
                    className="text-[10px] font-medium text-[var(--accent)] hover:underline cursor-pointer"
                  >
                    复制
                  </button>
                </div>
                <p className="text-[11px] leading-relaxed text-[var(--text-secondary)] select-text whitespace-pre-wrap charkle-wrap-safe max-h-[112px] overflow-y-auto charkle-scroll">
                  {targetAsset.ocrText}
                </p>
              </div>
            )}

            {targetAsset.aiDescription && (
              <p className="p-2 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)]/55 text-[11px] leading-relaxed text-[var(--text-secondary)] select-text charkle-wrap-safe">
                {targetAsset.aiDescription}
              </p>
            )}
        </div>
      );
    }

    if (section === 'aiGeneration') {
      const aiGen = targetAsset.richMetadata?.aiGeneration;
      if (!aiGen || !hasMeaningfulAIGeneration(aiGen)) return null;

      const specItems: Array<{ key: string; label: string; node: React.ReactNode }> = [];
      if (aiGen.modelName) {
        specItems.push({
          key: 'model',
          label: '模型',
          node: aiGen.modelHash ? `${aiGen.modelName} (${aiGen.modelHash})` : aiGen.modelName,
        });
      }
      if (aiGen.sampler) {
        specItems.push({
          key: 'sampler',
          label: '采样器',
          node: aiGen.scheduler ? `${aiGen.sampler} / ${aiGen.scheduler}` : aiGen.sampler,
        });
      }
      if (aiGen.steps != null || aiGen.cfgScale != null) {
        const parts = [
          aiGen.steps != null ? `${aiGen.steps} 步` : null,
          aiGen.cfgScale != null
            ? `CFG ${aiGen.cfgScale.toFixed(1).replace(/\.0$/, '')}`
            : null,
        ].filter(Boolean);
        specItems.push({ key: 'stepsCfg', label: '步数 / CFG', node: parts.join(' · ') });
      }
      if (aiGen.seed) {
        specItems.push({
          key: 'seed',
          label: '随机种子',
          node: (
            <Tooltip content="点击复制 Seed" side="top">
              <button
                type="button"
                onClick={() => void copyText(aiGen.seed!, `已复制 Seed：${aiGen.seed}`)}
                className="inline-flex items-center gap-1 charkle-mono hover:text-[var(--accent)] cursor-pointer"
              >
                <span>{aiGen.seed}</span>
                <Copy16Regular className="w-2.5 h-2.5 text-[var(--text-tertiary)]" />
              </button>
            </Tooltip>
          ),
        });
      }
      if (aiGen.sizeText) {
        specItems.push({ key: 'size', label: '生成尺寸', node: aiGen.sizeText });
      }
      if (aiGen.clipSkip != null) {
        specItems.push({ key: 'clipSkip', label: 'Clip Skip', node: String(aiGen.clipSkip) });
      }

      return (
        <div key="aiGeneration" data-inspector-card="aiGeneration" className="flex flex-col gap-2">
          <InspectorSubSectionHeader
            title="AI 生图信息"
            icon={<Sparkle16Regular className="w-3.5 h-3.5" />}
            trailing={
              aiGen.generator ? (
                <span className="px-2 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[9.5px] font-semibold max-w-[110px] truncate">
                  {aiGen.generator}
                </span>
              ) : undefined
            }
          />
          <div className="flex flex-col gap-2">
            {aiGen.prompt && (
              <div className="flex flex-col gap-1">
                <div className="flex items-center justify-between">
                  <span className="text-[10.5px] font-semibold text-[var(--text-secondary)]">
                    正向提示词 (Prompt)
                  </span>
                  <button
                    type="button"
                    onClick={() => void copyText(aiGen.prompt!, '已复制正向 Prompt')}
                    className="inline-flex items-center gap-1 text-[10px] font-medium text-[var(--accent)] hover:underline cursor-pointer"
                  >
                    <Copy16Regular className="w-2.5 h-2.5" />
                    <span>复制</span>
                  </button>
                </div>
                <p className="p-2 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)]/55 text-[11px] leading-[1.55] text-[var(--text-primary)]/90 select-text charkle-wrap-safe max-h-[128px] overflow-y-auto charkle-scroll">
                  {aiGen.prompt}
                </p>
              </div>
            )}

            {aiGen.negativePrompt && (
              <div className="flex flex-col gap-1">
                <div className="flex items-center justify-between">
                  <span className="text-[10.5px] font-semibold text-[var(--text-secondary)]">
                    负向提示词 (Negative)
                  </span>
                  <button
                    type="button"
                    onClick={() => void copyText(aiGen.negativePrompt!, '已复制负向 Prompt')}
                    className="inline-flex items-center gap-1 text-[10px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] cursor-pointer"
                  >
                    <Copy16Regular className="w-2.5 h-2.5" />
                    <span>复制</span>
                  </button>
                </div>
                <p className="p-2 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)]/55 text-[10.5px] leading-[1.5] text-[var(--text-secondary)] select-text charkle-wrap-safe max-h-[92px] overflow-y-auto charkle-scroll">
                  {aiGen.negativePrompt}
                </p>
              </div>
            )}

            {specItems.length > 0 && (
              <div className="flex flex-col">
                {specItems.map((item, idx) => (
                  <React.Fragment key={item.key}>
                    {idx > 0 && <InspectorRowDivider />}
                    <SpecRow label={item.label} value={item.node} />
                  </React.Fragment>
                ))}
              </div>
            )}

            {aiGen.loras.length > 0 && (
              <div className="flex flex-col gap-1">
                <span className="text-[10.5px] font-medium text-[var(--text-secondary)]">
                  LoRA
                </span>
                <div className="flex flex-wrap gap-1">
                  {aiGen.loras.map((lora) => (
                    <span
                      key={lora}
                      className="px-2 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] text-[10.5px] font-medium charkle-mono text-[var(--text-primary)]/85"
                    >
                      {lora}
                    </span>
                  ))}
                </div>
              </div>
            )}

            {aiGen.rawParameters && (
              <button
                type="button"
                onClick={() => void copyText(aiGen.rawParameters!, '已复制完整生图参数')}
                className="charkle-pressable win-control-elevation w-full py-1.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[11px] font-medium text-[var(--text-primary)] inline-flex items-center justify-center gap-1.5 cursor-pointer"
              >
                <LayerDiagonal16Regular className="w-3 h-3 text-[var(--text-secondary)]" />
                <span>复制完整生图参数</span>
              </button>
            )}
          </div>
        </div>
      );
    }

    if (section === 'photoExif') {
      const exif = targetAsset.richMetadata?.photoExif;
      if (!exif || !hasMeaningfulCameraExif(exif)) return null;
      const summary = formatExposureSummary(exif);

      const rows: Array<[string, string]> = [];
      const cam = formatCameraName(exif);
      if (cam) rows.push(['相机', cam]);
      if (exif.lensModel) rows.push(['镜头', exif.lensModel]);
      if (exif.capturedAt) rows.push(['拍摄时间', exif.capturedAt]);
      const focal = formatFocalLength(exif);
      if (focal) rows.push(['焦距', focal]);
      const ap = formatAperture(exif.fNumber);
      if (ap) rows.push(['光圈', ap]);
      if (exif.exposureTime) rows.push(['快门', exif.exposureTime]);
      if (exif.iso != null && exif.iso > 0) rows.push(['ISO', String(exif.iso)]);
      if (exif.exposureBiasEV != null && Math.abs(exif.exposureBiasEV) > 0.01) {
        const sign = exif.exposureBiasEV > 0 ? '+' : '';
        rows.push(['曝光补偿', `${sign}${exif.exposureBiasEV.toFixed(1)} EV`]);
      }
      if (exif.meteringMode) rows.push(['测光模式', exif.meteringMode]);
      if (exif.whiteBalance) rows.push(['白平衡', exif.whiteBalance]);
      if (exif.flashFired != null) rows.push(['闪光灯', exif.flashFired ? '已闪光' : '未闪光']);
      if (exif.colorProfile) rows.push(['色彩空间', exif.colorProfile]);
      if (exif.bitDepth != null || exif.dpiWidth != null) {
        const parts = [
          exif.bitDepth != null ? `${exif.bitDepth}-bit` : null,
          exif.dpiWidth != null ? `${Math.round(exif.dpiWidth)} DPI` : null,
        ].filter(Boolean);
        if (parts.length > 0) rows.push(['色深 / 分辨率', parts.join(' · ')]);
      }
      if (exif.software) rows.push(['软件', exif.software]);
      if (exif.artist) rows.push(['作者', exif.artist]);
      if (exif.copyright) rows.push(['版权', exif.copyright]);

      const hasCoords = exif.latitude != null && exif.longitude != null;
      const coordText = hasCoords
        ? `${exif.latitude!.toFixed(5)}, ${exif.longitude!.toFixed(5)}`
        : null;

      return (
        <div key="photoExif" data-inspector-card="photoExif" className="flex flex-col gap-2">
          <InspectorSubSectionHeader
            title="拍摄参数 (EXIF)"
            icon={<Camera16Regular className="w-3.5 h-3.5" />}
          />
          <div className="flex flex-col gap-2">
            {summary && (
              <div className="w-full py-[6.5px] px-2 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)]/55 text-center text-[11.5px] font-semibold charkle-mono charkle-tabular text-[var(--text-primary)]">
                {summary}
              </div>
            )}

            <div className="flex flex-col">
              {rows.map(([label, val], idx) => (
                <React.Fragment key={label}>
                  {idx > 0 && <InspectorRowDivider />}
                  <SpecRow label={label} value={val} />
                </React.Fragment>
              ))}

              {hasCoords && coordText && (
                <>
                  {rows.length > 0 && <InspectorRowDivider />}
                  <div className="flex items-center justify-between gap-2 py-[5px] text-[11px]">
                    <span className="text-[var(--text-secondary)] shrink-0">拍摄位置</span>
                    <Tooltip content="在地图中查看拍摄位置" side="top">
                      <button
                        type="button"
                        onClick={() =>
                          void transport
                            .openExternalUrl(
                              `https://www.openstreetmap.org/?mlat=${exif.latitude}&mlon=${exif.longitude}#map=15/${exif.latitude}/${exif.longitude}`,
                            )
                            .catch(() => {
                              pushToast({ message: '无法在默认浏览器中打开地图链接', tone: 'error' });
                            })
                        }
                        className="inline-flex items-center gap-1 text-[10.5px] font-medium charkle-mono text-[var(--accent)] hover:underline cursor-pointer"
                      >
                        <Location16Regular className="w-3 h-3" />
                        <span>{coordText}</span>
                      </button>
                    </Tooltip>
                  </div>
                </>
              )}
            </div>
          </div>
        </div>
      );
    }

    if (section === 'mediaSpecs') {
      const exif = targetAsset.richMetadata?.photoExif;
      const showBasicColorSpecs = Boolean(exif && !hasMeaningfulCameraExif(exif));
      const depthDpi =
        showBasicColorSpecs && (exif?.bitDepth != null || exif?.dpiWidth != null)
          ? [
              exif?.bitDepth != null ? `${exif.bitDepth}-bit` : null,
              exif?.dpiWidth != null ? `${Math.round(exif.dpiWidth)} DPI` : null,
            ]
              .filter(Boolean)
              .join(' / ')
          : '';
      const hasExtraSpecSiblings =
        availableCardSet.has('photoExif') || availableCardSet.has('aiGeneration');

      let sourceHost = targetAsset.sourceDomain ?? '';
      if (!sourceHost && targetAsset.sourceURL) {
        try {
          sourceHost = new URL(targetAsset.sourceURL).host;
        } catch {
          sourceHost = '打开链接';
        }
      }

      const resolvedVideo = resolveInspectorVideoSpecs(
        targetAsset,
        activeVideoPlayback,
        streamVideoMetadataByUrl,
        cachedVideoMetadataByAssetId,
      );
      const {
        isVideoMode,
        matchedPlayback,
        hasLocalVideo: hasBoundOrLocalVideo,
        isOnlineOnlyVideoBookmark,
        videoMeta,
      } = resolvedVideo;

      const videoDims =
        videoMeta.width && videoMeta.height && videoMeta.width > 0 && videoMeta.height > 0
          ? { width: videoMeta.width, height: videoMeta.height }
          : null;
      const videoResText = videoDims
        ? (() => {
            const tier = formatVideoResolutionTier(videoDims.width, videoDims.height);
            const aspect = formatVideoAspectLabel(videoDims.width, videoDims.height);
            const detail = [tier, aspect].filter(Boolean).join(' · ');
            return detail
              ? `${videoDims.width} × ${videoDims.height} (${detail})`
              : `${videoDims.width} × ${videoDims.height}`;
          })()
        : videoMeta.height && videoMeta.height > 0
          ? `${videoMeta.height}P`
          : null;
      const videoCodecSummary = formatVideoCodecSummary(videoMeta);
      const videoBitrateLabel = formatBitrateBps(videoMeta.videoBitrateBps);
      const overallBitrateLabel = formatBitrateBps(videoMeta.overallBitrateBps);
      const primaryBitrateLabel = videoBitrateLabel ?? overallBitrateLabel;
      const showSeparateOverallBitrate = Boolean(
        videoBitrateLabel &&
          overallBitrateLabel &&
          videoMeta.videoBitrateBps &&
          videoMeta.overallBitrateBps &&
          videoMeta.overallBitrateBps > videoMeta.videoBitrateBps * 1.05,
      );
      const frameRateLabel = formatFrameRate(videoMeta.frameRate);
      const audioSummaryLabel = formatAudioSpecSummary(videoMeta);
      const effectiveDuration =
        (videoMeta.durationSeconds && videoMeta.durationSeconds > 0
          ? videoMeta.durationSeconds
          : null) ??
        (targetAsset.durationSeconds != null && targetAsset.durationSeconds > 0
          ? targetAsset.durationSeconds
          : null);
      const effectiveSizeValue = (() => {
        if (!isVideoMode) {
          return formatBytes(targetAsset.fileSizeBytes);
        }
        if (hasBoundOrLocalVideo && matchedPlayback?.playbackMode !== 'socialAttachment') {
          return formatBytes(targetAsset.fileSizeBytes);
        }
        if (videoMeta.fileSizeBytes && videoMeta.fileSizeBytes > 0) {
          return `${formatBytes(videoMeta.fileSizeBytes)} (在线流)`;
        }
        if (
          isOnlineOnlyVideoBookmark ||
          matchedPlayback?.playbackMode === 'onlineStream' ||
          matchedPlayback?.playbackMode === 'embedPlayer' ||
          matchedPlayback?.playbackMode === 'socialAttachment'
        ) {
          return '在线流（未下载）';
        }
        return formatBytes(targetAsset.fileSizeBytes);
      })();

      return (
        <div key="mediaSpecs" data-inspector-card="mediaSpecs" className="flex flex-col gap-1.5">
          {hasExtraSpecSiblings && (
            <InspectorSubSectionHeader
              title={
                targetAsset.mediaKind === 'document'
                  ? '文件信息'
                  : isVideoMode
                    ? '视频参数'
                    : '媒体信息'
              }
              icon={<Info16Regular className="w-3.5 h-3.5" />}
            />
          )}
          {isVideoMode && matchedPlayback && (
            <div
              data-testid="inspector-video-live-match-badge"
              className="flex items-center justify-between gap-2 px-2 py-1 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)]/70 border border-[var(--win-stroke-control)] text-[10.5px]"
            >
              <span className="inline-flex items-center gap-1.5 font-semibold text-[var(--accent)] min-w-0 truncate">
                <span className="w-1.5 h-1.5 rounded-full bg-[var(--accent)] shrink-0" />
                <span className="truncate">
                  当前视频 · {formatActivePlaybackModeLabel(matchedPlayback)}
                </span>
              </span>
              {videoMeta.containerFormat && (
                <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--bg-elevated)]/80 text-[var(--text-primary)] text-[9.5px] font-semibold charkle-mono shrink-0">
                  {videoMeta.containerFormat}
                </span>
              )}
            </div>
          )}
          <div className="flex flex-col">
            <SpecRow label="类型" value={displayTypeLabel(targetAsset)} />

            {isVideoMode ? (
              <>
                {videoMeta.qualityLabel && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="画质" value={videoMeta.qualityLabel} />
                  </>
                )}

                {videoResText ? (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="视频分辨率" value={videoResText} />
                  </>
                ) : (
                  hasAssetPixelDimensions(targetAsset) && (
                    <>
                      <InspectorRowDivider />
                      <SpecRow
                        label={targetAsset.mediaKind === 'video' ? '视频分辨率' : '封面尺寸'}
                        value={`${targetAsset.pixelWidth} × ${targetAsset.pixelHeight}`}
                      />
                    </>
                  )
                )}

                {videoMeta.containerFormat && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="视频格式" value={videoMeta.containerFormat} />
                  </>
                )}

                {videoCodecSummary && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="视频编码" value={videoCodecSummary} />
                  </>
                )}

                {primaryBitrateLabel && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="视频码率" value={primaryBitrateLabel} />
                  </>
                )}

                {showSeparateOverallBitrate && overallBitrateLabel && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="总码率" value={overallBitrateLabel} />
                  </>
                )}

                {frameRateLabel && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="帧率" value={frameRateLabel} />
                  </>
                )}

                {audioSummaryLabel && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="音频" value={audioSummaryLabel} />
                  </>
                )}

                {videoMeta.colorSpace && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="色彩空间" value={videoMeta.colorSpace} />
                  </>
                )}

                <InspectorRowDivider />
                <SpecRow label="大小" value={effectiveSizeValue} />

                {effectiveDuration != null && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="时长" value={formatDuration(effectiveDuration)} />
                  </>
                )}
              </>
            ) : (
              <>
                {hasAssetPixelDimensions(targetAsset) && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow
                      label="尺寸"
                      value={`${targetAsset.pixelWidth} × ${targetAsset.pixelHeight} (${aspectShapeLabel(
                        targetAsset.pixelWidth,
                        targetAsset.pixelHeight,
                      )})`}
                    />
                  </>
                )}

                <InspectorRowDivider />
                <SpecRow label="大小" value={effectiveSizeValue} />

                {effectiveDuration != null && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="时长" value={formatDuration(effectiveDuration)} />
                  </>
                )}

                {showBasicColorSpecs && exif?.colorProfile && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="色彩空间" value={exif.colorProfile} />
                  </>
                )}

                {depthDpi && (
                  <>
                    <InspectorRowDivider />
                    <SpecRow label="色深 / 分辨率" value={depthDpi} />
                  </>
                )}
              </>
            )}

            <InspectorRowDivider />
            {(() => {
              const hasBoundVideo =
                targetAsset.mediaKind === 'webBookmark' && hasLocalVideoOriginal(targetAsset);
              const isOnlineOnlyVideoBookmark =
                targetAsset.mediaKind === 'webBookmark' &&
                !hasAttachedVideoFile(targetAsset) &&
                (isZeroDownloadVideoBookmark(targetAsset.richMetadata?.socialPost) ||
                  Boolean(targetAsset.richMetadata?.webPage?.hasVideo) ||
                  isStreamableVideoUrl(targetAsset.sourceURL));
              if (targetAsset.linkedOriginalPath) {
                const available = linkStatus?.id === targetAsset.id
                  ? linkStatus.available
                  : targetAsset.isLocalOriginalCached;
                const status = available
                  ? '已连接'
                  : targetAsset.driveFileID ? '云端（原路径未就绪）' : '原文件未找到';
                return <SpecRow label="本地存储" value={status} />;
              }
              const storageLabel = isOnlineOnlyVideoBookmark
                ? '仅在线书签'
                : targetAsset.pinnedOffline
                  ? '始终保留离线'
                  : targetAsset.isLocalOriginalCached || hasBoundVideo
                    ? '按需缓存'
                    : '云端按需拉取';

              if (targetAsset.isTrashed || isOnlineOnlyVideoBookmark) {
                return <SpecRow label="本地存储" value={storageLabel} />;
              }

              return (
                <div className="flex items-center justify-between gap-2 py-[4px] text-[11px]">
                  <span className="text-[var(--text-secondary)] shrink-0">本地存储</span>
                  <DropdownMenu
                    side="bottom"
                    align="end"
                    trigger={
                      <button
                        type="button"
                        data-testid="inspector-local-storage-btn"
                        className={[
                          'charkle-pressable inline-flex items-center gap-1 px-1.5 py-0.5 -mr-1 rounded-[var(--win-radius-control)] font-medium cursor-pointer',
                          targetAsset.pinnedOffline
                            ? 'text-[var(--accent)] bg-[var(--accent-soft)]/70'
                            : 'text-[var(--text-primary)]/90 hover:bg-[var(--win-subtle-hover)]',
                        ].join(' ')}
                      >
                        <span>{storageLabel}</span>
                        <ChevronDown12Regular className="w-2.5 h-2.5 text-[var(--text-tertiary)]" />
                      </button>
                    }
                  >
                    <MenuItem
                      checked={targetAsset.pinnedOffline}
                      onSelect={() => {
                        if (targetAsset.pinnedOffline) return;
                        void updateAssets(
                          { assetIDs: [targetAsset.id], pinnedOffline: true },
                          destination,
                        ).then(() =>
                          pushToast({
                            message: '已设为始终保留离线',
                            tone: 'info',
                          }),
                        );
                      }}
                    >
                      始终保留离线
                    </MenuItem>
                    <MenuItem
                      checked={!targetAsset.pinnedOffline}
                      onSelect={() => {
                        if (!targetAsset.pinnedOffline) return;
                        void updateAssets(
                          { assetIDs: [targetAsset.id], pinnedOffline: false },
                          destination,
                        ).then(() =>
                          pushToast({
                            message: '已切换为按需缓存',
                            tone: 'info',
                          }),
                        );
                      }}
                    >
                      按需缓存
                    </MenuItem>
                    {hasBoundVideo && (
                      <>
                        <MenuSeparator />
                        <MenuItem
                          tone="danger"
                          disabled={releasingLocalVideoId === targetAsset.id}
                          icon={<Cloud16Regular className="w-4 h-4" />}
                          onSelect={async () => {
                            const reqId = targetAsset.id;
                            setReleasingLocalVideoId(reqId);
                            try {
                              await releaseBookmarkLocalVideos([reqId], destination, {
                                allowPinned: true,
                              });
                            } finally {
                              setReleasingLocalVideoId((cur) => (cur === reqId ? null : cur));
                            }
                          }}
                        >
                          {releasingLocalVideoId === targetAsset.id
                            ? '正在释放空间…'
                            : '释放本地空间'}
                        </MenuItem>
                      </>
                    )}
                  </DropdownMenu>
                </div>
              );
            })()}

            {targetAsset.sourceURL && (
              <>
                <InspectorRowDivider />
                <div className="flex items-center justify-between gap-2 py-[5px] text-[11px]">
                  <span className="text-[var(--text-secondary)] shrink-0">来源</span>
                  <button
                    type="button"
                    onClick={() =>
                      void transport.openExternalUrl(targetAsset.sourceURL!).catch(() => {
                        pushToast({ message: '无法在默认浏览器中打开链接', tone: 'error' });
                      })
                    }
                    className="inline-flex items-center gap-1 font-medium text-[var(--accent)] hover:underline truncate min-w-0 cursor-pointer"
                  >
                    <span className="truncate">{sourceHost || '打开链接'}</span>
                    <Open16Regular className="w-2.5 h-2.5 shrink-0" />
                  </button>
                </div>
              </>
            )}

            {targetAsset.mediaKind === 'video' &&
              !targetAsset.richMetadata?.socialPost &&
              !targetAsset.richMetadata?.webPage &&
              renderClipAnnotationsSummary(targetAsset)}
          </div>
        </div>
      );
    }

    if (section === 'githubRepo') {
      const repo = targetAsset.richMetadata?.githubRepo;
      if (!repo) return null;

      return (
        <div key="githubRepo" data-inspector-card="githubRepo" className="flex flex-col gap-2">
          <InspectorSubSectionHeader
            title="GitHub 仓库信息"
            icon={<Code16Regular className="w-3.5 h-3.5" />}
          />
          <div className="flex flex-col gap-2">
            <div className="flex items-center gap-2.5 text-[11.5px] charkle-tabular">
              <span className="font-semibold text-[var(--text-primary)]">
                ★ {repo.stars.toLocaleString()}
              </span>
              <span className="font-medium text-[var(--text-secondary)]">
                ⑂ {repo.forks.toLocaleString()}
              </span>
              {repo.language && (
                <span className="text-[11px] font-medium text-[var(--text-secondary)] truncate">
                  {repo.language}
                </span>
              )}
            </div>

            <button
              type="button"
              onClick={() => openQuickLook(targetAsset.id, null)}
              className="charkle-pressable w-full py-1.5 px-2.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:bg-[var(--accent)]/20 text-[var(--accent)] text-[11.5px] font-semibold inline-flex items-center justify-center gap-1.5 cursor-pointer"
            >
              <DocumentText16Regular className="w-3.5 h-3.5" />
              <span>在应用内阅读完整 README</span>
            </button>
          </div>
        </div>
      );
    }

    if (section === 'socialMediaExtract') {
      const post = targetAsset.richMetadata?.socialPost;
      const webPage = !post ? targetAsset.richMetadata?.webPage : null;
      const hasBoundLocalVideo = hasPlayableBoundVideo(targetAsset);
      const isGenericVideoWebBookmark =
        !post &&
        !targetAsset.richMetadata?.githubRepo &&
        targetAsset.mediaKind === 'webBookmark' &&
        (Boolean(webPage?.hasVideo) ||
          Boolean(webPage?.attachments?.some((a) => a.kind === 'video')) ||
          hasBoundLocalVideo ||
          isStreamableVideoUrl(targetAsset.sourceURL) ||
          (targetAsset.richMetadata?.videoClipAnnotations?.length ?? 0) > 0);

      if (
        !post &&
        (isGenericVideoWebBookmark ||
          (webPage && (webPage.attachments?.length > 0 || webPage.summary?.trim())))
      ) {
        const webAttachments = webPage?.attachments ?? [];
        const firstVideoIdx = webAttachments.findIndex((a) => a.kind === 'video');
        const primaryWebVideoAtt: SocialMediaAttachment | null =
          firstVideoIdx >= 0
            ? webAttachments[firstVideoIdx]
            : isGenericVideoWebBookmark &&
                (webPage?.canonicalURL?.trim() || targetAsset.sourceURL?.trim())
              ? {
                  id: 'web-video-0',
                  kind: 'video',
                  url: webPage?.canonicalURL?.trim() || targetAsset.sourceURL!.trim(),
                  thumbnailURL: null,
                }
              : null;

        const handleExtractWebOne = async (att: SocialMediaAttachment, idx: number) => {
          const key = `web-${att.id}-${idx}`;
          setExtractingKey(key);
          try {
            const result = await useLibraryStore
              .getState()
              .extractWebAttachment(targetAsset, att, idx, destination);
            if (result) {
              if (result.id === targetAsset.id) {
                pushToast({
                  message: '已下载视频并与当前来源网页合并保存',
                  tone: 'success',
                });
              } else {
                pushToast({
                  message: `已单独提取「${result.title}」并保留网页来源`,
                  tone: 'success',
                });
              }
            }
          } catch (err) {
            pushToast({
              message: `下载网页媒体失败：${err instanceof Error ? err.message : String(err)}`,
              tone: 'error',
            });
          } finally {
            setExtractingKey(null);
          }
        };

        return (
          <div
            key="socialMediaExtract"
            data-inspector-card="socialMediaExtract"
            className="flex flex-col gap-2"
          >
            <InspectorSubSectionHeader
              title={isGenericVideoWebBookmark ? '网页视频与摘要' : '网页摘要与媒体提取'}
              icon={<ImageMultiple16Regular className="w-3.5 h-3.5" />}
              trailing={
                hasBoundLocalVideo ? (
                  <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[9.5px] font-semibold">
                    本地视频
                  </span>
                ) : webAttachments.length > 0 ? (
                  <span className="text-[10px] font-medium text-[var(--text-tertiary)] charkle-tabular">
                    {webAttachments.length} 项
                  </span>
                ) : undefined
              }
            />
            <div className="flex flex-col gap-2">
              {(webPage?.siteName || webPage?.authorName || webPage?.publishedAtText) && (
                <div className="text-[11px] text-[var(--text-secondary)] truncate">
                  {[webPage.siteName, webPage.authorName, webPage.publishedAtText]
                    .filter((v): v is string => Boolean(v?.trim()))
                    .join(' · ')}
                </div>
              )}
              {webPage?.summary?.trim() && (
                <p className="text-[11.5px] leading-relaxed text-[var(--text-primary)]/90 whitespace-pre-wrap select-text">
                  {webPage.summary.trim()}
                </p>
              )}

              {hasBoundLocalVideo ? (
                <DropdownMenu
                  side="bottom"
                  align="start"
                  trigger={
                    <button
                      type="button"
                      data-testid="inspector-web-local-video-status"
                      className="charkle-pressable w-full px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)]/70 hover:bg-[var(--accent-soft)] text-[var(--accent)] text-[11px] font-medium inline-flex items-center justify-between gap-1.5 cursor-pointer"
                    >
                      <span className="inline-flex items-center gap-1.5 min-w-0 truncate">
                        <Checkmark16Regular className="w-3.5 h-3.5 shrink-0" />
                        <span className="truncate">
                          {targetAsset.pinnedOffline ? '始终保留离线' : '按需缓存'}
                          {targetAsset.fileSizeBytes > 0
                            ? ` · ${formatBytes(targetAsset.fileSizeBytes)}`
                            : ''}
                        </span>
                      </span>
                      <ChevronDown12Regular className="w-3 h-3 shrink-0 opacity-80" />
                    </button>
                  }
                >
                  <MenuItem
                    checked={targetAsset.pinnedOffline}
                    onSelect={() => {
                      if (targetAsset.pinnedOffline) return;
                      void updateAssets(
                        { assetIDs: [targetAsset.id], pinnedOffline: true },
                        destination,
                      ).then(() =>
                        pushToast({ message: '已设为始终保留离线', tone: 'info' }),
                      );
                    }}
                  >
                    始终保留离线
                  </MenuItem>
                  <MenuItem
                    checked={!targetAsset.pinnedOffline}
                    onSelect={() => {
                      if (!targetAsset.pinnedOffline) return;
                      void updateAssets(
                        { assetIDs: [targetAsset.id], pinnedOffline: false },
                        destination,
                      ).then(() =>
                        pushToast({ message: '已切换为按需缓存', tone: 'info' }),
                      );
                    }}
                  >
                    按需缓存
                  </MenuItem>
                  {primaryWebVideoAtt && (
                    <MenuItem
                      icon={<ArrowDownload16Regular className="w-4 h-4" />}
                      data-testid="inspector-redownload-video-quality-btn"
                      onSelect={() =>
                        setVideoDownloadTarget({
                          asset: targetAsset,
                          attachment: primaryWebVideoAtt,
                          index: firstVideoIdx >= 0 ? firstVideoIdx : 0,
                          mode: 'web',
                          postNoun: '网页',
                        })
                      }
                    >
                      切换清晰度 / 重新下载
                    </MenuItem>
                  )}
                  <MenuSeparator />
                  <MenuItem
                    tone="danger"
                    disabled={releasingLocalVideoId === targetAsset.id}
                    icon={<Cloud16Regular className="w-4 h-4" />}
                    data-testid="inspector-release-local-video-btn"
                    onSelect={async () => {
                      const reqId = targetAsset.id;
                      setReleasingLocalVideoId(reqId);
                      try {
                        await releaseBookmarkLocalVideos([reqId], destination, {
                          allowPinned: true,
                        });
                      } finally {
                        setReleasingLocalVideoId((cur) => (cur === reqId ? null : cur));
                      }
                    }}
                  >
                    {releasingLocalVideoId === targetAsset.id ? '正在释放空间…' : '释放本地空间'}
                  </MenuItem>
                </DropdownMenu>
              ) : primaryWebVideoAtt && firstVideoIdx < 0 ? (
                <button
                  type="button"
                  data-testid="inspector-web-download-video-btn"
                  disabled={extractingKey !== null}
                  onClick={() =>
                    setVideoDownloadTarget({
                      asset: targetAsset,
                      attachment: primaryWebVideoAtt,
                      index: 0,
                      mode: 'web',
                      postNoun: '网页',
                    })
                  }
                  className="charkle-pressable w-full px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[11.5px] font-semibold inline-flex items-center justify-center gap-1.5 disabled:opacity-60 cursor-pointer"
                >
                  <ArrowDownload16Regular className="w-3.5 h-3.5 shrink-0" />
                  <span>下载视频到本地</span>
                </button>
              ) : null}

              {webAttachments.map((att, idx) => {
                if (hasBoundLocalVideo && att.kind === 'video' && idx === firstVideoIdx) {
                  return null;
                }
                const kindText =
                  att.kind === 'video' ? '视频' : att.kind === 'gif' ? '动图' : '图片';
                const key = `web-${att.id}-${idx}`;
                const isVideo = att.kind === 'video';
                return (
                  <button
                    key={key}
                    type="button"
                    disabled={extractingKey !== null}
                    onClick={() => {
                      if (isVideo) {
                        setVideoDownloadTarget({
                          asset: targetAsset,
                          attachment: att,
                          index: idx,
                          mode: 'web',
                          postNoun: '网页',
                        });
                      } else {
                        void handleExtractWebOne(att, idx);
                      }
                    }}
                    className={
                      isVideo && idx === firstVideoIdx
                        ? 'charkle-pressable w-full px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[11.5px] font-semibold inline-flex items-center gap-2 disabled:opacity-60 cursor-pointer'
                        : 'charkle-pressable w-full px-2 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:bg-[var(--accent)]/20 text-[var(--accent)] text-[11.5px] font-medium inline-flex items-center gap-2 disabled:opacity-60 cursor-pointer'
                    }
                  >
                    {isVideo ? (
                      <ArrowDownload16Regular className="w-3.5 h-3.5 shrink-0" />
                    ) : (
                      <Image16Regular className="w-3.5 h-3.5 shrink-0" />
                    )}
                    <span className="truncate">
                      {isVideo
                        ? extractingKey === key
                          ? '正在下载视频…'
                          : idx === firstVideoIdx
                            ? '下载视频到本地'
                            : `下载第 ${idx + 1} 个视频`
                        : extractingKey === key
                          ? `正在提取第 ${idx + 1} 个${kindText}…`
                          : `提取第 ${idx + 1} 个${kindText}为独立素材`}
                    </span>
                  </button>
                );
              })}

              {renderClipAnnotationsSummary(targetAsset)}
            </div>
          </div>
        );
      }

      const attachments = getEffectiveSocialAttachments(post);
      const isVideoPlatform = isVideoSocialPlatform(post?.platform);
      const isStreamingVideoBookmark = isZeroDownloadVideoBookmark(post);
      if (!post || (!isStreamingVideoBookmark && attachments.length === 0)) return null;

      const inTauri = isTauriRuntime();
      const isXhs = post.platform === 'xiaohongshu';
      const isDouyin = post.platform === 'douyin';
      const postNoun =
        post.platform === 'xiaohongshu'
          ? '笔记'
          : isVideoPlatform
            ? '视频'
            : post.platform === 'douyin' || post.platform === 'pixiv'
              ? '作品'
              : post.platform === 'x'
                ? '推文'
                : post.platform === 'threads' ||
                    post.platform === 'bluesky' ||
                    post.platform === 'instagram'
                  ? '贴文'
                  : '动态';
      const platformLabel =
        post.platform === 'xiaohongshu'
          ? '小红书'
          : post.platform === 'douyin'
            ? '抖音'
            : post.platform === 'youtube'
              ? 'YouTube'
              : post.platform === 'bilibili'
                ? 'Bilibili'
                : post.platform === 'pixiv'
                  ? 'Pixiv'
                  : post.platform === 'instagram'
                    ? 'Instagram'
                    : post.platform === 'threads'
                      ? 'Threads'
                      : post.platform === 'bluesky'
                        ? 'Bluesky'
                        : post.platform === 'x'
                          ? 'X'
                          : typeof post.platform === 'string' && post.platform.trim()
                            ? post.platform.trim()
                            : '社交动态';
      const platformBg =
        post.platform === 'xiaohongshu'
          ? '#FF2442'
          : post.platform === 'douyin'
            ? '#161823'
            : post.platform === 'youtube'
              ? '#FF0033'
              : post.platform === 'bilibili'
                ? '#FB7299'
                : post.platform === 'pixiv'
                  ? '#0096FA'
                  : post.platform === 'instagram'
                    ? '#D93B58'
                    : post.platform === 'bluesky'
                      ? '#0284C7'
                      : post.platform === 'threads'
                        ? '#27272A'
                        : post.platform === 'x'
                          ? '#18181B'
                          : '#52525B';
      const avatarSrc = resolveSocialMediaUrl(post.authorAvatarURL, inTauri);
      const displayHandle = formatSocialDisplayHandle(post);
      const effectiveExtractItems: SocialMediaAttachment[] =
        isStreamingVideoBookmark && attachments.length === 0
          ? [
              {
                id: 'video-bookmark-0',
                kind: 'video',
                url: post.videoURL?.trim() || post.originalURL,
                thumbnailURL: post.mediaThumbnailURLs?.[0] ?? post.mediaURLs?.[0] ?? null,
              },
            ]
          : attachments;

      const handleExtractOne = async (att: SocialMediaAttachment, idx: number) => {
        const key = `${att.id}-${idx}`;
        setExtractingKey(key);
        try {
          const result = await extractSocialAttachment(targetAsset, att, idx, destination);
          if (result) {
            if (result.id === targetAsset.id) {
              pushToast({
                message: `已下载视频并与当前${postNoun}合并保存`,
                tone: 'success',
              });
            } else {
              pushToast({
                message: `已单独提取「${result.title}」并保留${postNoun}来源`,
                tone: 'success',
              });
            }
          }
        } catch (err) {
          pushToast({
            message: `下载${postNoun}媒体失败：${err instanceof Error ? err.message : String(err)}`,
            tone: 'error',
          });
        } finally {
          setExtractingKey(null);
        }
      };

      const handleExtractAll = async () => {
        setExtractingKey('__all__');
        try {
          const created = await extractAllSocialAttachments(targetAsset, destination);
          if (created.length > 0) {
            pushToast({
              message: `已全部提取 ${created.length} 项${postNoun}媒体`,
              tone: 'success',
            });
          }
        } catch (err) {
          pushToast({
            message: `批量提取失败：${err instanceof Error ? err.message : String(err)}`,
            tone: 'error',
          });
        } finally {
          setExtractingKey(null);
        }
      };

      return (
        <div
          key="socialMediaExtract"
          data-inspector-card="socialMediaExtract"
          className="flex flex-col gap-2"
        >
          <InspectorSubSectionHeader
            title={
              isVideoPlatform
                ? '视频书签与摘要'
                : isStreamingVideoBookmark
                  ? '视频作品保存'
                  : isXhs
                    ? '笔记媒体提取'
                    : isDouyin
                      ? '作品媒体提取'
                      : '推文媒体提取'
            }
            icon={<ImageMultiple16Regular className="w-3.5 h-3.5" />}
            trailing={
              <div className="inline-flex items-center gap-1.5">
                <span
                  style={{ backgroundColor: platformBg }}
                  className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] text-[9.5px] font-semibold text-white"
                >
                  {platformLabel}
                </span>
                {!isStreamingVideoBookmark && (
                  <span className="text-[10px] font-medium text-[var(--text-tertiary)] charkle-tabular">
                    {effectiveExtractItems.length} 项
                  </span>
                )}
              </div>
            }
          />
          <div className="flex flex-col gap-2">
            <div className="flex items-center gap-2 min-w-0">
              {avatarSrc && !socialAvatarFailed ? (
                <img
                  src={avatarSrc}
                  alt={post.authorName}
                  referrerPolicy="no-referrer"
                  onError={() => setSocialAvatarFailed(true)}
                  className="h-5 w-5 rounded-full object-cover bg-[var(--bg-subtle)] shrink-0"
                />
              ) : (
                <span
                  style={{ backgroundColor: platformBg }}
                  className="h-5 w-5 rounded-full text-white text-[10px] font-bold inline-flex items-center justify-center shrink-0"
                >
                  {(post.authorName || platformLabel).slice(0, 1).toUpperCase()}
                </span>
              )}
              <span className="text-[11.5px] font-medium text-[var(--text-primary)] truncate">
                {post.authorName}
              </span>
              {displayHandle && (
                <span className="text-[10.5px] text-[var(--text-tertiary)] truncate">
                  {displayHandle}
                </span>
              )}
            </div>

            {isVideoPlatform && post.videoSummary?.trim() && (
              <div className="p-2 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)]/75 text-[11px] leading-relaxed text-[var(--text-primary)]/90 whitespace-pre-wrap select-text">
                {post.videoSummary.trim()}
              </div>
            )}

            {isVideoPlatform && post.videoOutline && post.videoOutline.length > 0 && (
              <ul className="flex flex-col gap-0.5 pl-1 text-[11px] text-[var(--text-secondary)] select-text">
                {post.videoOutline.slice(0, 8).map((line, i) => (
                  <li key={i} className="truncate">
                    {line}
                  </li>
                ))}
              </ul>
            )}

            {!isStreamingVideoBookmark && (
              <p className="text-[11px] leading-relaxed text-[var(--text-secondary)]">
                {`可将${postNoun}里的图片提取为独立素材，视频下载后将直接与当前${postNoun}合并保存。`}
              </p>
            )}

            {!isStreamingVideoBookmark && effectiveExtractItems.length > 1 && (
              <button
                type="button"
                disabled={extractingKey !== null}
                onClick={() => void handleExtractAll()}
                className="charkle-pressable w-full px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[11.5px] font-semibold inline-flex items-center gap-1.5 disabled:opacity-60 cursor-pointer"
              >
                <ImageMultiple16Regular className="w-3.5 h-3.5" />
                <span>
                  {extractingKey === '__all__'
                    ? '正在提取全部媒体…'
                    : `全部提取为独立素材（${effectiveExtractItems.length} 项）`}
                </span>
              </button>
            )}

            {isStreamingVideoBookmark && hasBoundLocalVideo ? (
              <DropdownMenu
                side="bottom"
                align="start"
                trigger={
                  <button
                    type="button"
                    data-testid="inspector-social-local-video-status"
                    className="charkle-pressable w-full px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)]/70 hover:bg-[var(--accent-soft)] text-[var(--accent)] text-[11px] font-medium inline-flex items-center justify-between gap-1.5 cursor-pointer"
                  >
                    <span className="inline-flex items-center gap-1.5 min-w-0 truncate">
                      <Checkmark16Regular className="w-3.5 h-3.5 shrink-0" />
                      <span className="truncate">
                        {targetAsset.pinnedOffline ? '始终保留离线' : '按需缓存'}
                        {targetAsset.fileSizeBytes > 0
                          ? ` · ${formatBytes(targetAsset.fileSizeBytes)}`
                          : ''}
                      </span>
                    </span>
                    <ChevronDown12Regular className="w-3 h-3 shrink-0 opacity-80" />
                  </button>
                }
              >
                <MenuItem
                  checked={targetAsset.pinnedOffline}
                  onSelect={() => {
                    if (targetAsset.pinnedOffline) return;
                    void updateAssets(
                      { assetIDs: [targetAsset.id], pinnedOffline: true },
                      destination,
                    ).then(() =>
                      pushToast({ message: '已设为始终保留离线', tone: 'info' }),
                    );
                  }}
                >
                  始终保留离线
                </MenuItem>
                <MenuItem
                  checked={!targetAsset.pinnedOffline}
                  onSelect={() => {
                    if (!targetAsset.pinnedOffline) return;
                    void updateAssets(
                      { assetIDs: [targetAsset.id], pinnedOffline: false },
                      destination,
                    ).then(() =>
                      pushToast({ message: '已切换为按需缓存', tone: 'info' }),
                    );
                  }}
                >
                  按需缓存
                </MenuItem>
                {effectiveExtractItems[0] && (
                  <MenuItem
                    icon={<ArrowDownload16Regular className="w-4 h-4" />}
                    data-testid="inspector-redownload-video-quality-btn"
                    onSelect={() =>
                      setVideoDownloadTarget({
                        asset: targetAsset,
                        attachment: effectiveExtractItems[0],
                        index: 0,
                        mode: 'social',
                        postNoun,
                      })
                    }
                  >
                    切换清晰度 / 重新下载
                  </MenuItem>
                )}
                <MenuSeparator />
                <MenuItem
                  tone="danger"
                  disabled={releasingLocalVideoId === targetAsset.id}
                  icon={<Cloud16Regular className="w-4 h-4" />}
                  data-testid="inspector-release-local-video-btn"
                  onSelect={async () => {
                    const reqId = targetAsset.id;
                    setReleasingLocalVideoId(reqId);
                    try {
                      await releaseBookmarkLocalVideos([reqId], destination, {
                        allowPinned: true,
                      });
                    } finally {
                      setReleasingLocalVideoId((cur) => (cur === reqId ? null : cur));
                    }
                  }}
                >
                  {releasingLocalVideoId === targetAsset.id ? '正在释放空间…' : '释放本地空间'}
                </MenuItem>
              </DropdownMenu>
            ) : (
              (() => {
                const firstSocialVideoIdx = effectiveExtractItems.findIndex(
                  (item) => item.kind === 'video',
                );
                return effectiveExtractItems.map((att, idx) => {
                const isVideoLike = att.kind === 'video' || att.kind === 'gif';
                const isPrimaryBoundVideo =
                  hasBoundLocalVideo &&
                  att.kind === 'video' &&
                  (firstSocialVideoIdx >= 0 ? idx === firstSocialVideoIdx : idx === 0);
                const kindText =
                  att.kind === 'video' ? '视频' : att.kind === 'gif' ? '动图' : '图片';
                const key = `${att.id}-${idx}`;
                const thumbPreview = resolveSocialMediaUrl(att.thumbnailURL || att.url, inTauri);

                if (isPrimaryBoundVideo) {
                  return (
                    <DropdownMenu
                      key={key}
                      side="bottom"
                      align="start"
                      trigger={
                        <button
                          type="button"
                          data-testid="inspector-social-local-video-status"
                          className="charkle-pressable w-full px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)]/70 hover:bg-[var(--accent-soft)] text-[var(--accent)] text-[11px] font-medium inline-flex items-center justify-between gap-1.5 cursor-pointer"
                        >
                          <span className="inline-flex items-center gap-1.5 min-w-0 truncate">
                            <Checkmark16Regular className="w-3.5 h-3.5 shrink-0" />
                            <span className="truncate">
                              {targetAsset.pinnedOffline ? '始终保留离线' : '按需缓存'}
                              {targetAsset.fileSizeBytes > 0
                                ? ` · ${formatBytes(targetAsset.fileSizeBytes)}`
                                : ''}
                            </span>
                          </span>
                          <ChevronDown12Regular className="w-3 h-3 shrink-0 opacity-80" />
                        </button>
                      }
                    >
                      <MenuItem
                        checked={targetAsset.pinnedOffline}
                        onSelect={() => {
                          if (targetAsset.pinnedOffline) return;
                          void updateAssets(
                            { assetIDs: [targetAsset.id], pinnedOffline: true },
                            destination,
                          ).then(() =>
                            pushToast({ message: '已设为始终保留离线', tone: 'info' }),
                          );
                        }}
                      >
                        始终保留离线
                      </MenuItem>
                      <MenuItem
                        checked={!targetAsset.pinnedOffline}
                        onSelect={() => {
                          if (!targetAsset.pinnedOffline) return;
                          void updateAssets(
                            { assetIDs: [targetAsset.id], pinnedOffline: false },
                            destination,
                          ).then(() =>
                            pushToast({ message: '已切换为按需缓存', tone: 'info' }),
                          );
                        }}
                      >
                        按需缓存
                      </MenuItem>
                      <MenuItem
                        icon={<ArrowDownload16Regular className="w-4 h-4" />}
                        data-testid="inspector-redownload-video-quality-btn"
                        onSelect={() =>
                          setVideoDownloadTarget({
                            asset: targetAsset,
                            attachment: att,
                            index: idx,
                            mode: 'social',
                            postNoun,
                          })
                        }
                      >
                        切换清晰度 / 重新下载
                      </MenuItem>
                      <MenuSeparator />
                      <MenuItem
                        tone="danger"
                        disabled={releasingLocalVideoId === targetAsset.id}
                        icon={<Cloud16Regular className="w-4 h-4" />}
                        data-testid="inspector-release-local-video-btn"
                        onSelect={async () => {
                          const reqId = targetAsset.id;
                          setReleasingLocalVideoId(reqId);
                          try {
                            await releaseBookmarkLocalVideos([reqId], destination, {
                              allowPinned: true,
                            });
                          } finally {
                            setReleasingLocalVideoId((cur) => (cur === reqId ? null : cur));
                          }
                        }}
                      >
                        {releasingLocalVideoId === targetAsset.id ? '正在释放空间…' : '释放本地空间'}
                      </MenuItem>
                    </DropdownMenu>
                  );
                }

                return (
                  <button
                    key={key}
                    type="button"
                    disabled={extractingKey !== null}
                    onClick={() => {
                      if (att.kind === 'video') {
                        setVideoDownloadTarget({
                          asset: targetAsset,
                          attachment: att,
                          index: idx,
                          mode: 'social',
                          postNoun,
                        });
                      } else {
                        void handleExtractOne(att, idx);
                      }
                    }}
                    className={
                      isStreamingVideoBookmark
                        ? 'charkle-pressable w-full px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[11.5px] font-semibold inline-flex items-center justify-center gap-1.5 disabled:opacity-60 cursor-pointer'
                        : 'charkle-pressable w-full px-2 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:bg-[var(--accent)]/20 text-[var(--accent)] text-[11.5px] font-medium inline-flex items-center gap-2 disabled:opacity-60 cursor-pointer'
                    }
                  >
                    {thumbPreview && !isVideoLike && !failedSocialThumbKeys[key] ? (
                      <img
                        src={thumbPreview}
                        alt=""
                        referrerPolicy="no-referrer"
                        onError={() =>
                          setFailedSocialThumbKeys((prev) => ({ ...prev, [key]: true }))
                        }
                        className="h-5 w-5 rounded-[var(--win-radius-control)] object-cover bg-[var(--bg-subtle)] shrink-0"
                      />
                    ) : att.kind === 'video' ? (
                      <ArrowDownload16Regular className="w-3.5 h-3.5 shrink-0" />
                    ) : isVideoLike ? (
                      <Filmstrip16Regular className="w-3.5 h-3.5 shrink-0" />
                    ) : (
                      <Image16Regular className="w-3.5 h-3.5 shrink-0" />
                    )}
                    <span className="truncate">
                      {isStreamingVideoBookmark
                        ? extractingKey === key
                          ? '正在下载视频…'
                          : '下载视频到本地'
                        : att.kind === 'video'
                          ? extractingKey === key
                            ? '正在下载视频…'
                            : '下载视频并合并到此动态'
                          : extractingKey === key
                            ? `正在提取第 ${idx + 1} 个${kindText}…`
                            : `提取第 ${idx + 1} 个${kindText}为独立素材`}
                    </span>
                  </button>
                );
              });
              })()
            )}

            {renderClipAnnotationsSummary(targetAsset)}
          </div>
        </div>
      );
    }

    return null;
  };

  // -------------------------------------------------------------------------
  // Merged Similar Assets Section & Major Collapsible Category Renderer
  // -------------------------------------------------------------------------

  const renderSimilarAssetsContent = () => (
    <div data-inspector-card="similarAssets" className="flex flex-col gap-2">
      {showSimilarSkeleton ? (
        <InspectorSimilarSkeleton />
      ) : similar.length === 0 ? (
        <div className="flex flex-col items-center text-center gap-2 py-4 px-2">
          <EmptyStateVignette kind="noResults" compact />
          <div className="text-[11.5px] font-medium text-[var(--text-secondary)]">
            暂无视觉或色彩相近的素材
          </div>
          <p className="text-[10.5px] text-[var(--text-tertiary)] leading-relaxed">
            导入更多素材或等待本地视觉特征索引完成后，这里会自动呈现同风格相似项目。
          </p>
        </div>
      ) : (
        <div className="grid grid-cols-2 gap-2">
          {similar.map((scored) => {
            const ratio = Math.max(
              0.68,
              Math.min(
                1.5,
                scored.asset.pixelHeight > 0
                  ? scored.asset.pixelWidth / scored.asset.pixelHeight
                  : 1,
              ),
            );
            return (
              <HoverCard
                key={scored.asset.id}
                side="left"
                align="center"
                content={
                  <div className="flex flex-col gap-1.5 min-w-[180px] max-w-[236px]">
                    <div className="text-[12px] font-semibold text-[var(--text-primary)] leading-snug line-clamp-2">
                      {scored.asset.title || scored.asset.fileName}
                    </div>
                    {scored.matchReasons.length > 0 && (
                      <div className="flex flex-wrap gap-1">
                        {scored.matchReasons.map((reason) => (
                          <span
                            key={reason}
                            className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[10px] font-medium"
                          >
                            {reason}
                          </span>
                        ))}
                      </div>
                    )}
                    <div className="flex items-center gap-2 text-[10.5px] text-[var(--text-secondary)] charkle-tabular">
                      {scored.asset.pixelWidth > 0 && scored.asset.pixelHeight > 0 && (
                        <span>
                          {scored.asset.pixelWidth}×{scored.asset.pixelHeight}
                        </span>
                      )}
                      {scored.asset.tags.length > 0 && (
                        <span className="truncate">
                          {scored.asset.tags.slice(0, 3).map((t) => `#${t}`).join(' ')}
                        </span>
                      )}
                    </div>
                  </div>
                }
              >
                <button
                  type="button"
                  onPointerDown={(e) => {
                    beginPointerDrag(e, {
                      kind: 'assets',
                      assetIds: [scored.asset.id],
                      previewAssetId: scored.asset.id,
                      title: scored.asset.title,
                    });
                  }}
                  onClick={() => {
                    if (wasRecentPointerDrag()) return;
                    setSelection([scored.asset.id], scored.asset.id);
                    if (isQuickLookHosted && !isPlainWebBookmark(scored.asset)) {
                      openQuickLook(scored.asset.id, null);
                    }
                  }}
                  onDoubleClick={() => {
                    setSelection([scored.asset.id], scored.asset.id);
                    if (isPlainWebBookmark(scored.asset) && scored.asset.sourceURL) {
                      const domain = formatBookmarkDomain(scored.asset);
                      void transport
                        .openExternalUrl(scored.asset.sourceURL)
                        .then(() => {
                          pushToast({
                            message: `已在默认浏览器中打开 ${domain}`,
                            tone: 'info',
                          });
                        })
                        .catch(() => {
                          pushToast({ message: '无法在默认浏览器中打开链接', tone: 'error' });
                        });
                      void markAssetOpened(scored.asset.id);
                    } else {
                      openQuickLook(scored.asset.id, null);
                    }
                  }}
                  style={{ aspectRatio: String(ratio) }}
                  className={[
                    'group relative rounded-[var(--win-radius-card)] overflow-hidden border border-[var(--win-card-frame-stroke)] hover:border-[var(--accent)] cursor-pointer',
                    isAlphaCapableMediaAsset(scored.asset)
                      ? 'charkle-alpha-stage'
                      : 'bg-[var(--bg-elevated)]',
                  ].join(' ')}
                >
                  <img
                    src={withThumbCacheBust(
                      transport.thumbnailUrl(scored.asset.id, 'grid520'),
                      scored.asset.updatedAt,
                    )}
                    alt={scored.asset.title}
                    loading="lazy"
                    draggable={false}
                    className="w-full h-full object-cover charkle-media-zoom"
                  />
                </button>
              </HoverCard>
            );
          })}
        </div>
      )}
    </div>
  );

  const groupSlotRefCallbacks = useMemo<
    Record<InspectorGroupId, (el: HTMLDivElement | null) => void>
  >(() => {
    const makeRef = (id: InspectorGroupId) => (el: HTMLDivElement | null) => {
      if (el) {
        groupSlotElsRef.current.set(id, el);
      } else {
        groupSlotElsRef.current.delete(id);
      }
    };
    return {
      overview: makeRef('overview'),
      versionHistory: makeRef('versionHistory'),
      colorsAndTags: makeRef('colorsAndTags'),
      sourceMedia: makeRef('sourceMedia'),
      notesAndText: makeRef('notesAndText'),
      specsAndParams: makeRef('specsAndParams'),
      similar: makeRef('similar'),
    };
  }, []);

  const activeDraggedGroupIndex = activeGroupDragId
    ? visibleGroups.indexOf(activeGroupDragId)
    : -1;
  const reducedMotionActive = isReducedMotionPreferred(animationsDisabled);

  const renderSingleAssetGroup = (
    groupId: InspectorGroupId,
    index: number,
    targetAsset: AssetRecord,
  ) => {
    const def = INSPECTOR_GROUP_MAP[groupId];
    if (!def) return null;

    const expanded = isGroupExpanded(groupId);
    const isPressingSelf = pressingGroupId === groupId && activeGroupDragId === null;
    const isDraggingSelf = activeGroupDragId === groupId;
    const isAnyDragging = activeGroupDragId !== null;
    const isJustDropped = justDroppedGroupId === groupId;
    const ripple = computeInspectorRippleMetrics(
      index,
      activeDraggedGroupIndex,
      reducedMotionActive,
    );

    let icon: React.ReactNode = <Info16Regular className="w-3.5 h-3.5" />;
    let title = def.title;
    let summary: React.ReactNode = null;
    let expandedAction: React.ReactNode = null;
    let body: React.ReactNode = null;

    if (groupId === 'overview') {
      icon = <Image16Regular className="w-3.5 h-3.5" />;
      if (!expanded) {
        summary = (
          <>
            {targetAsset.isTrashed ? (
              <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--danger-soft)] text-[var(--danger)] text-[10px] font-medium">
                回收站
              </span>
            ) : (
              <span className="text-[10.5px] text-[var(--text-tertiary)] truncate max-w-[92px]">
                {folderLabelFor(targetAsset.folderID)}
              </span>
            )}
            {targetAsset.rating > 0 && (
              <span className="inline-flex items-center gap-0.5 text-[10px] font-semibold text-[#E5B243] charkle-tabular shrink-0">
                <Star16Filled className="w-2.5 h-2.5" />
                <span>{targetAsset.rating}</span>
              </span>
            )}
          </>
        );
      }
      body = (
        <>
          {renderSingleAssetCard('previewIdentity', targetAsset)}
          <InspectorInnerDivider />
          {renderSingleAssetCard('quickActions', targetAsset)}
        </>
      );
    } else if (groupId === 'versionHistory') {
      icon = <History16Regular className="w-3.5 h-3.5" />;
      const siblings = assetVersionSiblings.length > 0 ? assetVersionSiblings : [targetAsset];
      const primaryVer = resolvePrimaryVersionAsset(siblings) ?? targetAsset;
      const primaryVerIdx = siblings.findIndex((s) => s.id === primaryVer.id);
      const primaryNum =
        primaryVer.richMetadata?.versionStack?.versionNumber ??
        (primaryVerIdx >= 0 ? primaryVerIdx + 1 : 1);
      const newerCount = newerThanPrimaryCount(siblings);

      if (siblings.length >= 2) {
        summary = (
          <>
            <span className="text-[10.5px] text-[var(--text-tertiary)] charkle-tabular truncate">
              {expanded ? `${siblings.length} 版` : `${siblings.length} 版 · 主版 v${primaryNum}`}
            </span>
            {newerCount > 0 && (
              <Tooltip content={`主版本之后还有 ${newerCount} 个更新版本`} side="top">
                <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-amber-500/15 text-amber-700 dark:text-amber-300 text-[9.5px] font-semibold charkle-tabular shrink-0">
                  +{newerCount}
                </span>
              </Tooltip>
            )}
          </>
        );
      } else {
        summary = (
          <span className="text-[10.5px] text-[var(--text-tertiary)] charkle-tabular shrink-0">
            v1
          </span>
        );
      }

      expandedAction = (
        <DropdownMenu
          align="end"
          side="bottom"
          trigger={
            <button
              type="button"
              data-testid="inspector-version-header-add-btn"
              aria-label="添加版本"
              className="charkle-pressable inline-flex items-center gap-0.5 px-1.5 py-0.5 rounded-[var(--win-radius-control)] text-[10.5px] font-medium text-[var(--accent)] hover:bg-[var(--accent-soft)] cursor-pointer"
            >
              <Add16Regular className="w-3 h-3" />
              <span>添加</span>
            </button>
          }
        >
          <MenuItem
            icon={<DocumentAdd16Regular className="w-3.5 h-3.5" />}
            onSelect={() => setVersionImportNonce((n) => n + 1)}
          >
            导入新版本…
          </MenuItem>
          <MenuItem
            icon={<Link16Regular className="w-3.5 h-3.5" />}
            onSelect={() => setVersionLinkNonce((n) => n + 1)}
          >
            关联库内文件…
          </MenuItem>
        </DropdownMenu>
      );

      body = (
        <VersionHistorySection
          asset={targetAsset}
          isQuickLookHosted={isQuickLookHosted}
          importNewVersionNonce={versionImportNonce}
          openLinkPopoverNonce={versionLinkNonce}
        />
      );
    } else if (groupId === 'colorsAndTags') {
      icon = <Color16Regular className="w-3.5 h-3.5" />;
      const previewSwatches =
        targetAsset.mediaKind === 'document' &&
        !targetAsset.fileName.toLowerCase().endsWith('.swatch')
          ? []
          : targetAsset.dominantColors.slice(0, 3);
      if (!expanded) {
        summary = (
          <>
            {previewSwatches.length > 0 && (
              <span className="inline-flex items-center gap-0.5 shrink-0">
                {previewSwatches.map((swatch) => (
                  <span
                    key={swatch.hex}
                    style={{ backgroundColor: swatch.hex }}
                    className="w-2 h-2 rounded-full border border-black/15 dark:border-white/20"
                  />
                ))}
              </span>
            )}
            {targetAsset.tags.length > 0 ? (
              <span className="text-[10.5px] text-[var(--text-tertiary)] charkle-tabular shrink-0">
                {targetAsset.tags.length} 标签
              </span>
            ) : targetAsset.suggestedTags.length > 0 ? (
              <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[10px] font-medium charkle-tabular shrink-0">
                {targetAsset.suggestedTags.length} 建议
              </span>
            ) : null}
          </>
        );
      } else if (targetAsset.tags.length > 0) {
        summary = (
          <span className="text-[10px] text-[var(--text-tertiary)] charkle-tabular shrink-0">
            {targetAsset.tags.length}
          </span>
        );
      }
      body = renderSingleAssetCard('colorsAndTags', targetAsset);
    } else if (groupId === 'sourceMedia') {
      const hasSocial = availableCardSet.has('socialMediaExtract');
      const hasGithub = availableCardSet.has('githubRepo');
      if (!hasSocial && !hasGithub) return null;

      icon =
        hasGithub && !hasSocial ? (
          <Code16Regular className="w-3.5 h-3.5" />
        ) : (
          <ImageMultiple16Regular className="w-3.5 h-3.5" />
        );

      const post = targetAsset.richMetadata?.socialPost;
      const webPage = !post ? targetAsset.richMetadata?.webPage : null;
      const clipsCount = getVideoClipAnnotations(targetAsset).length;
      const hasBoundVideo = hasPlayableBoundVideo(targetAsset);

      if (!expanded) {
        if (hasGithub && !hasSocial && targetAsset.richMetadata?.githubRepo) {
          summary = (
            <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] text-[var(--text-secondary)] text-[10px] font-medium charkle-tabular">
              GitHub ★{targetAsset.richMetadata.githubRepo.stars.toLocaleString()}
            </span>
          );
        } else if (post) {
          const badgeText =
            post.platform === 'xiaohongshu'
              ? '小红书'
              : post.platform === 'douyin'
                ? '抖音'
                : post.platform === 'youtube'
                  ? 'YouTube'
                  : post.platform === 'bilibili'
                    ? 'Bilibili'
                    : post.platform === 'pixiv'
                      ? 'Pixiv'
                      : post.platform === 'instagram'
                        ? 'Instagram'
                        : post.platform === 'threads'
                          ? 'Threads'
                          : post.platform === 'bluesky'
                            ? 'Bluesky'
                            : post.platform === 'x'
                              ? 'X'
                              : typeof post.platform === 'string' && post.platform.trim()
                                ? post.platform.trim()
                                : '社交';
          summary = (
            <>
              <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] text-[var(--text-secondary)] text-[10px] font-medium truncate">
                {badgeText}
              </span>
              {clipsCount > 0 ? (
                <span className="text-[10px] text-[var(--accent)] font-medium charkle-tabular shrink-0">
                  {clipsCount} 片段
                </span>
              ) : hasBoundVideo ? (
                <span className="text-[10px] text-[var(--accent)] font-medium shrink-0">
                  本地视频
                </span>
              ) : null}
            </>
          );
        } else {
          const webAttCount = webPage?.attachments?.length ?? 0;
          summary = (
            <>
              <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] text-[var(--text-secondary)] text-[10px] font-medium truncate">
                {hasBoundVideo ? '本地视频' : webPage?.hasVideo ? '网页视频' : '网页'}
              </span>
              {clipsCount > 0 ? (
                <span className="text-[10px] text-[var(--accent)] font-medium charkle-tabular shrink-0">
                  {clipsCount} 片段
                </span>
              ) : webAttCount > 0 ? (
                <span className="text-[10px] text-[var(--text-tertiary)] charkle-tabular shrink-0">
                  {webAttCount} 项
                </span>
              ) : null}
            </>
          );
        }
      }

      const cardsInGroup = def.cards.filter((cid) => availableCardSet.has(cid));
      body = (
        <>
          {cardsInGroup.map((cid, idx) => (
            <React.Fragment key={cid}>
              {idx > 0 && <InspectorInnerDivider />}
              {renderSingleAssetCard(cid, targetAsset)}
            </React.Fragment>
          ))}
        </>
      );
    } else if (groupId === 'notesAndText') {
      icon = <DocumentText16Regular className="w-3.5 h-3.5" />;
      const canRunOcr =
        targetAsset.mediaKind === 'image' ||
        targetAsset.mediaKind === 'animatedImage' ||
        targetAsset.mediaKind === 'designFile';
      const hasNotes = Boolean(targetAsset.notes?.trim());
      const hasOcr = Boolean(targetAsset.ocrText?.trim());
      const hasAiDesc = Boolean(targetAsset.aiDescription?.trim());

      if (!expanded) {
        const badges: string[] = [];
        if (hasNotes) badges.push('已备注');
        if (hasOcr) badges.push(targetAsset.mediaKind === 'document' ? '文档' : 'OCR');
        if (hasAiDesc && badges.length < 2) badges.push('AI 摘要');
        if (badges.length > 0) {
          summary = (
            <>
              {badges.map((badge) => (
                <span
                  key={badge}
                  className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] text-[var(--text-secondary)] text-[10px] font-medium shrink-0"
                >
                  {badge}
                </span>
              ))}
            </>
          );
        }
      }

      if (canRunOcr) {
        expandedAction = (
          <button
            type="button"
            disabled={runningOcrAssetId === targetAsset.id}
            aria-label="提取文字"
            onClick={async () => {
              const reqAssetId = targetAsset.id;
              setRunningOcrAssetId(reqAssetId);
              try {
                const updated = await transport.runAssetOcr(reqAssetId);
                if (updated) {
                  patchSingleAssetInMemory(updated);
                  pushToast({
                    message: updated.ocrText
                      ? '已提取画面文字并建立索引'
                      : '未在画面中检测到文字',
                    tone: 'info',
                  });
                }
              } catch (err) {
                pushToast({
                  message: `文字识别失败：${err instanceof Error ? err.message : String(err)}`,
                  tone: 'error',
                });
              } finally {
                setRunningOcrAssetId((cur) => (cur === reqAssetId ? null : cur));
              }
            }}
            className="charkle-pressable inline-flex items-center gap-1 px-1.5 py-0.5 rounded-[var(--win-radius-control)] text-[10.5px] font-medium text-[var(--accent)] hover:bg-[var(--accent-soft)] disabled:opacity-50 cursor-pointer"
          >
            <ScanText16Regular className="w-3 h-3" />
            <span>
              {runningOcrAssetId === targetAsset.id
                ? '识别中…'
                : targetAsset.ocrText
                  ? '重新识别'
                  : '提取文字'}
            </span>
          </button>
        );
      }

      body = renderSingleAssetCard('notesAndOCR', targetAsset);
    } else if (groupId === 'specsAndParams') {
      icon = <Info16Regular className="w-3.5 h-3.5" />;
      const hasExif = availableCardSet.has('photoExif');
      const hasAi = availableCardSet.has('aiGeneration');
      const canRefreshRich = Boolean(
        targetAsset.sourceURL &&
          (targetAsset.richMetadata?.githubRepo ||
            targetAsset.richMetadata?.socialPost ||
            targetAsset.mediaKind === 'webBookmark'),
      );

      if (!expanded) {
        const collapsedVideo = resolveInspectorVideoSpecs(
          targetAsset,
          activeVideoPlayback,
          streamVideoMetadataByUrl,
          cachedVideoMetadataByAssetId,
        );
        const collapsedVideoDims =
          collapsedVideo.isVideoMode &&
          collapsedVideo.videoMeta.width &&
          collapsedVideo.videoMeta.height &&
          collapsedVideo.videoMeta.width > 0 &&
          collapsedVideo.videoMeta.height > 0
            ? `${collapsedVideo.videoMeta.width}×${collapsedVideo.videoMeta.height}`
            : null;
        const primarySpec =
          collapsedVideoDims ??
          (hasAssetPixelDimensions(targetAsset)
            ? `${targetAsset.pixelWidth}×${targetAsset.pixelHeight}`
            : displayTypeLabel(targetAsset));
        const videoFormatPill = collapsedVideo.isVideoMode
          ? collapsedVideo.videoMeta.containerFormat
          : null;
        const videoCodecPill = collapsedVideo.isVideoMode
          ? collapsedVideo.videoMeta.videoCodec
          : null;
        summary = (
          <>
            <span className="text-[10.5px] text-[var(--text-tertiary)] charkle-tabular truncate max-w-[84px]">
              {primarySpec}
            </span>
            {videoFormatPill && (
              <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] text-[var(--text-secondary)] text-[9.5px] font-semibold shrink-0">
                {videoFormatPill}
              </span>
            )}
            {videoCodecPill && (
              <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[9.5px] font-semibold shrink-0">
                {videoCodecPill}
              </span>
            )}
            {hasExif && (
              <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] text-[var(--text-secondary)] text-[9.5px] font-semibold shrink-0">
                EXIF
              </span>
            )}
            {hasAi && (
              <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[9.5px] font-semibold shrink-0">
                AI
              </span>
            )}
          </>
        );
      }

      if (canRefreshRich) {
        expandedAction = (
          <Tooltip content="刷新富媒体元数据" side="top">
            <button
              type="button"
              disabled={refreshingRichAssetId === targetAsset.id}
              onClick={async () => {
                const reqAssetId = targetAsset.id;
                setRefreshingRichAssetId(reqAssetId);
                try {
                  await refreshRichAsset(reqAssetId);
                  setPreviewFallbackThumb(false);
                  setPreviewLoadFailed(false);
                  setThumbBustNonce((n) => n + 1);
                } catch (err) {
                  pushToast({
                    message: `刷新元数据失败：${err instanceof Error ? err.message : String(err)}`,
                    tone: 'error',
                  });
                } finally {
                  setRefreshingRichAssetId((cur) => (cur === reqAssetId ? null : cur));
                }
              }}
              className="charkle-pressable inline-flex items-center gap-1 px-1.5 py-0.5 rounded-[var(--win-radius-control)] text-[10.5px] font-medium text-[var(--text-secondary)] hover:text-[var(--accent)] hover:bg-[var(--win-subtle-hover)] disabled:opacity-50 cursor-pointer"
            >
              <ArrowSync16Regular
                className={`w-3 h-3 ${
                  refreshingRichAssetId === targetAsset.id
                    ? 'animate-spin motion-reduce:animate-none'
                    : ''
                }`}
              />
              <span>刷新</span>
            </button>
          </Tooltip>
        );
      }

      const cardsInGroup = def.cards.filter((cid) => availableCardSet.has(cid));
      body = (
        <>
          {cardsInGroup.map((cid, idx) => (
            <React.Fragment key={cid}>
              {idx > 0 && <InspectorInnerDivider />}
              {renderSingleAssetCard(cid, targetAsset)}
            </React.Fragment>
          ))}
        </>
      );
    } else if (groupId === 'similar') {
      icon = <Grid16Regular className="w-3.5 h-3.5" />;
      title = '类似项目';
      summary = showSimilarSkeleton ? (
        <span className="text-[10px] text-[var(--text-tertiary)] shrink-0">匹配中…</span>
      ) : similar.length > 0 ? (
        <span
          className={[
            'px-1.5 py-[1px] rounded-full text-[10px] font-semibold charkle-tabular shrink-0',
            expanded
              ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
              : 'bg-[var(--bg-subtle)] text-[var(--text-secondary)]',
          ].join(' ')}
        >
          {similar.length}
        </span>
      ) : (
        <span className="text-[10px] text-[var(--text-tertiary)] charkle-tabular shrink-0">0</span>
      );
      body = renderSimilarAssetsContent();
    }

    return (
      <InspectorCategoryGroup
        key={groupId}
        groupId={groupId}
        title={title}
        icon={icon}
        expanded={expanded}
        onExpandedChange={(next) => handleGroupExpandedChange(groupId, next)}
        summary={summary}
        expandedAction={expandedAction}
        slotRef={groupSlotRefCallbacks[groupId]}
        isPressingSelf={isPressingSelf}
        isDraggingSelf={isDraggingSelf}
        isAnyDragging={isAnyDragging}
        isJustDropped={isJustDropped}
        rippleOffsetY={ripple.offsetY}
        rippleDelayMs={ripple.delayMs}
        onHeaderClickCapture={handleHeaderClickCapture}
        onStartHeaderDrag={handleStartHeaderDrag}
        onHeaderContextMenu={handleHeaderContextMenu}
      >
        {body}
      </InspectorCategoryGroup>
    );
  };

  // -------------------------------------------------------------------------
  // Multi-Select Batch Inspector (1:1 macOS 3-card layout)
  // -------------------------------------------------------------------------

  const renderMultiSelectBatchInspector = () => {
    const ids = selectedAssets.map((a) => a.id);
    const isTrashSelection =
      destination.type === 'trash' ||
      (selectedAssets.length > 0 && selectedAssets.every((a) => a.isTrashed));
    const allKeptLocally =
      selectedAssets.length > 0 && selectedAssets.every((a) => a.pinnedOffline);
    const assetsWithSuggestions = selectedAssets.filter((a) => a.suggestedTags.length > 0);
    const allSuggestionTags = Array.from(
      new Set(assetsWithSuggestions.flatMap((a) => a.suggestedTags)),
    );
    const batchTagCounts = new Map<string, number>();
    for (const item of selectedAssets) {
      for (const tag of item.tags) {
        batchTagCounts.set(tag, (batchTagCounts.get(tag) ?? 0) + 1);
      }
    }
    const batchExistingTags = Array.from(batchTagCounts.entries()).sort(
      (a, b) => b[1] - a[1] || a[0].localeCompare(b[0], 'zh-CN'),
    );

    return (
      <div className="flex flex-col gap-2.5 charkle-pane-fade">
        {/* Card 1: Selection Overview + Primary Action */}
        <section className="rounded-[var(--win-radius-card)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] p-3 flex flex-col gap-2.5 shadow-[0_1px_2px_rgba(0,0,0,0.03)] dark:shadow-[0_1px_2px_rgba(0,0,0,0.2)]">
          <div className="flex flex-col gap-1">
            <div className="text-[14.5px] font-semibold text-[var(--text-primary)] charkle-tabular">
              已选中 {ids.length} 项素材
            </div>
            <p className="text-[11px] leading-relaxed text-[var(--text-secondary)]">
              {isTrashSelection
                ? '这些素材当前位于回收站，可恢复到原位置或彻底删除'
                : '批量归档、打标签或一键进入情绪板排版'}
            </p>
          </div>

          {isTrashSelection ? (
            <div className="flex flex-col gap-2">
              <button
                type="button"
                onClick={() => {
                  const restoreIds = [...ids];
                  useCoordinatorStore.getState().clearSelection();
                  void updateAssets({ assetIDs: restoreIds, isTrashed: false }, destination).then(
                    () =>
                      pushToast({
                        message: `已将 ${restoreIds.length} 项放回原处`,
                        tone: 'success',
                      }),
                  );
                }}
                className="charkle-pressable w-full px-2.5 py-2 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[12px] font-semibold inline-flex items-center gap-2 cursor-pointer"
              >
                <ArrowReset20Regular className="w-3.5 h-3.5" />
                <span>全部放回原处</span>
              </button>
              <button
                type="button"
                onClick={() => setPendingDeleteIds([...ids])}
                className="charkle-pressable w-full px-2.5 py-2 rounded-[var(--win-radius-control)] bg-[var(--danger-soft)] hover:bg-[var(--danger)]/20 text-[var(--danger)] text-[12px] font-medium inline-flex items-center gap-2 cursor-pointer"
              >
                <Delete16Regular className="w-3.5 h-3.5" />
                <span>彻底删除所选 {ids.length} 项</span>
              </button>
            </div>
          ) : (
            <button
              type="button"
              disabled={creatingBatchBoard}
              onClick={async () => {
                if (creatingBatchBoard) return;
                setCreatingBatchBoard(true);
                try {
                  const board = await createBoard(`灵感合集 (${ids.length})`, '', 'autoEditorial');
                  await addAssetsToBoard(board.id, ids);
                  setDestination({ type: 'moodboard', id: board.id });
                } catch (err) {
                  pushToast({
                    message: `生成情绪板失败：${err instanceof Error ? err.message : String(err)}`,
                    tone: 'error',
                  });
                } finally {
                  setCreatingBatchBoard(false);
                }
              }}
              className="charkle-pressable w-full py-2 px-3 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[12px] font-semibold inline-flex items-center justify-center gap-1.5 disabled:opacity-60 cursor-pointer"
            >
              <Sparkle16Regular className="w-3.5 h-3.5" />
              <span>{creatingBatchBoard ? '正在生成情绪板…' : '从所选生成情绪板'}</span>
            </button>
          )}
        </section>

        {!isTrashSelection && (
          <>
            {/* Card 2: Bulk Organize */}
            <InspectorSectionCard
              title="批量整理"
              icon={<LayerDiagonal16Regular className="w-3.5 h-3.5" />}
            >
              <div className="flex flex-col gap-2.5">
                <div className="flex flex-col gap-1">
                  <span className="text-[10.5px] font-medium text-[var(--text-secondary)]">
                    移动到文件夹
                  </span>
                  <button
                    ref={batchFolderBtnRef}
                    type="button"
                    onClick={() => setBatchFolderMenuOpen((v) => !v)}
                    className="charkle-pressable win-control-elevation w-full h-[30px] px-2.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[11.5px] font-medium text-[var(--text-primary)] inline-flex items-center gap-1.5 cursor-pointer"
                  >
                    <Folder16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)] shrink-0" />
                    <span className="flex-1 text-left truncate">选择目标文件夹…</span>
                    <ChevronUpDown16Regular className="w-3 h-3 text-[var(--text-tertiary)] shrink-0" />
                  </button>
                </div>

                <InspectorInnerDivider />

                <div className="flex flex-col gap-1.5">
                  <div className="flex items-center justify-between gap-2">
                    <span className="text-[10.5px] font-medium text-[var(--text-secondary)]">
                      批量标签
                    </span>
                    {batchExistingTags.length >= 2 && (
                      <Tooltip content="复制全部标签">
                        <button
                          type="button"
                          aria-label="复制全部批量标签"
                          onClick={() =>
                            void copyText(
                              batchExistingTags.map(([t]) => t).join(', '),
                              `已复制全部 ${batchExistingTags.length} 个标签`,
                            )
                          }
                          className="charkle-pressable inline-flex items-center gap-1 px-1.5 py-0.5 rounded-[var(--win-radius-control)] text-[10.5px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
                        >
                          <Copy16Regular className="w-3 h-3" />
                          <span>复制全部</span>
                        </button>
                      </Tooltip>
                    )}
                  </div>
                  {batchExistingTags.length > 0 && (
                    <div className="flex flex-wrap gap-1.5">
                      {batchExistingTags.map(([tag, count]) => {
                        const isCopied = copiedTagKey === `batch:${tag}`;
                        return (
                          <span
                            key={tag}
                            className={[
                              'inline-flex items-center rounded-[var(--win-radius-control)] border text-[11px] font-medium transition-colors duration-[83ms]',
                              isCopied
                                ? 'bg-[var(--accent-soft)] border-[var(--accent)]/40 text-[var(--accent)]'
                                : 'bg-[var(--bg-subtle)]/75 border-[var(--win-stroke-control)] hover:border-[var(--win-stroke-control-bevel)] text-[var(--text-primary)]',
                            ].join(' ')}
                          >
                            <Tooltip content="单击复制标签文字，右键更多操作">
                              <button
                                type="button"
                                aria-label={`复制标签 ${tag}`}
                                onClick={() => handleCopyTagText(tag, false, 'batch')}
                                onContextMenu={(e) => {
                                  e.preventDefault();
                                  e.stopPropagation();
                                  setTagMenu({
                                    tag,
                                    targetIds: ids,
                                    point: { x: e.clientX, y: e.clientY },
                                  });
                                }}
                                className="charkle-pressable inline-flex items-center gap-1 pl-2 pr-1 py-[3.5px] rounded-l-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] cursor-pointer"
                              >
                                <span>#{tag}</span>
                                {count < ids.length && (
                                  <span className="text-[9.5px] text-[var(--text-tertiary)] charkle-tabular">
                                    {count}/{ids.length}
                                  </span>
                                )}
                                {isCopied && (
                                  <Checkmark16Regular
                                    aria-hidden="true"
                                    className="w-2.5 h-2.5 text-[var(--accent)] shrink-0"
                                  />
                                )}
                              </button>
                            </Tooltip>
                            <Tooltip content={`从全部 ${ids.length} 项所选素材移除 #${tag}`} side="top">
                              <button
                                type="button"
                                aria-label={`从所选移除标签 ${tag}`}
                                onClick={(e) => {
                                  e.stopPropagation();
                                  void updateAssets(
                                    { assetIDs: ids, removeTags: [tag] },
                                    destination,
                                  ).then(() =>
                                    pushToast({
                                      message: `已从所选素材移除标签 #${tag}`,
                                      tone: 'info',
                                    }),
                                  );
                                }}
                                className="pl-0.5 pr-1.5 py-[3.5px] rounded-r-[var(--win-radius-control)] text-[var(--text-tertiary)] hover:text-[var(--danger)] hover:bg-[var(--danger-soft)]/70 cursor-pointer inline-flex items-center"
                              >
                                <Dismiss16Regular className="w-2.5 h-2.5" />
                              </button>
                            </Tooltip>
                          </span>
                        );
                      })}
                    </div>
                  )}
                  {(() => {
                    const batchContext = computeBatchTagContext(selectedAssets);
                    return (
                      <TagAutocompleteInput
                        value={batchTagDraft}
                        onChange={setBatchTagDraft}
                        onCommitTags={(tags) => {
                          const committedNorms = new Set(tags.map((t) => normalizeSearchText(t)));
                          const matchingSuggested = batchContext.suggestedTags.filter((s) =>
                            committedNorms.has(normalizeSearchText(s)),
                          );
                          void updateAssets(
                            {
                              assetIDs: ids,
                              addTags: tags,
                              ...(matchingSuggested.length > 0
                                ? { dismissSuggestedTags: matchingSuggested }
                                : {}),
                            },
                            destination,
                          ).then(() =>
                            pushToast({
                              message: `已为 ${ids.length} 项添加标签 #${tags.join(' #')}`,
                              tone: 'success',
                            }),
                          );
                        }}
                        suggestedAssetTags={batchContext.suggestedTags}
                        excludedTags={batchContext.excludedTags}
                        placeholder="输入标签批量添加，支持拼音联想…"
                        ariaLabel="批量添加标签"
                        data-testid="inspector-batch-tag-input"
                      />
                    );
                  })()}

                  {assetsWithSuggestions.length > 0 && (
                    <div className="flex items-center justify-between gap-2 pt-0.5">
                      <button
                        type="button"
                        onClick={() => {
                          void updateAssets(
                            { assetIDs: ids, acceptSuggestedTags: true },
                            destination,
                          ).then(() =>
                            pushToast({ message: '已批量采纳 AI 建议标签', tone: 'success' }),
                          );
                        }}
                        className="text-[10.5px] font-medium text-[var(--accent)] hover:underline cursor-pointer"
                      >
                        采纳全部建议（{assetsWithSuggestions.length} 项）
                      </button>
                      <button
                        type="button"
                        onClick={() => {
                          void updateAssets(
                            { assetIDs: ids, dismissSuggestedTags: allSuggestionTags },
                            destination,
                          ).then(() =>
                            pushToast({
                              message: '已清空所选素材的未采纳建议标签',
                              tone: 'info',
                            }),
                          );
                        }}
                        className="text-[10.5px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] cursor-pointer"
                      >
                        清空建议
                      </button>
                    </div>
                  )}
                </div>

                <InspectorInnerDivider />

                <div className="flex flex-col gap-1.5">
                  <div className="flex items-center justify-between">
                    <span className="text-[10.5px] font-medium text-[var(--text-secondary)]">
                      批量评分
                    </span>
                    <button
                      type="button"
                      onClick={() =>
                        void updateAssets({ assetIDs: ids, rating: 0 }, destination)
                      }
                      className="text-[10.5px] text-[var(--text-secondary)] hover:text-[var(--text-primary)] cursor-pointer"
                    >
                      清除评分
                    </button>
                  </div>
                  <div className="flex items-center gap-1.5">
                    {[1, 2, 3, 4, 5].map((star) => (
                      <button
                        key={star}
                        type="button"
                        aria-label={`批量评为 ${star} 星`}
                        onClick={() =>
                          void updateAssets({ assetIDs: ids, rating: star }, destination)
                        }
                        className="charkle-pressable h-6 w-6 inline-flex items-center justify-center rounded-[var(--win-radius-control)] text-[#E5B243] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
                      >
                        <Star16Filled className="w-3.5 h-3.5" />
                      </button>
                    ))}
                  </div>
                </div>
              </div>
            </InspectorSectionCard>

            {/* Card 3: Offline & Actions */}
            <InspectorSectionCard
              title="本地与操作"
              icon={<Options16Regular className="w-3.5 h-3.5" />}
            >
              <div className="flex flex-col gap-2">
                {(() => {
                  const firstKind = selectedAssets[0]?.mediaKind;
                  const canStackSelection =
                    selectedAssets.length >= 2 &&
                    Boolean(firstKind) &&
                    selectedAssets.every(
                      (item) =>
                        !item.isTrashed &&
                        areMediaKindsStackCompatible(firstKind!, item.mediaKind),
                    );
                  if (!canStackSelection) return null;
                  return (
                    <button
                      type="button"
                      data-testid="inspector-batch-merge-versions-btn"
                      onClick={() => {
                        void createVersionStack({ assetIds: ids, destination })
                          .then((stack) => {
                            const primaryItem = resolvePrimaryVersionAsset(stack) ?? stack[stack.length - 1];
                            if (primaryItem) {
                              setSelection([primaryItem.id], primaryItem.id);
                            }
                            pushToast({
                              message: `已将 ${ids.length} 项合并为历史版本组（共 ${stack.length} 版）`,
                              tone: 'success',
                            });
                          })
                          .catch((err) =>
                            pushToast({
                              message: err instanceof Error ? err.message : '合并历史版本失败',
                              tone: 'error',
                            }),
                          );
                      }}
                      className="charkle-pressable win-control-elevation w-full px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[11.5px] font-medium text-[var(--text-primary)] inline-flex items-center gap-2 cursor-pointer"
                    >
                      <History16Regular className="w-3.5 h-3.5 text-[var(--accent)]" />
                      <span>合并为历史版本 ({ids.length} 项)</span>
                    </button>
                  );
                })()}

                <button
                  type="button"
                  onClick={() => {
                    const nextPinned = !allKeptLocally;
                    void updateAssets(
                      { assetIDs: ids, pinnedOffline: nextPinned },
                      destination,
                    ).then(() =>
                      pushToast({
                        message: nextPinned
                          ? `已将 ${ids.length} 项设为始终保留在本地`
                          : `已取消 ${ids.length} 项的始终保留`,
                        tone: 'info',
                      }),
                    );
                  }}
                  className="charkle-pressable win-control-elevation w-full px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[11.5px] font-medium text-[var(--text-primary)] inline-flex items-center gap-2 cursor-pointer"
                >
                  <ArrowCircleDown16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
                  <span>{allKeptLocally ? '取消全部保留在本地' : '全部始终保留在本地'}</span>
                </button>

                <div className="grid grid-cols-2 gap-1.5">
                  <button
                    type="button"
                    onClick={() =>
                      void useLibraryStore.getState().copyAssetsWithFeedback(ids)
                    }
                    className="charkle-pressable win-control-elevation px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[11.5px] font-medium text-[var(--text-primary)] inline-flex items-center justify-center gap-1.5 cursor-pointer"
                  >
                    <Copy16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
                    <span>拷贝文件</span>
                  </button>

                  <button
                    type="button"
                    onClick={() =>
                      void cutAssets(ids).then(() =>
                        pushToast({
                          message: `已剪切 ${ids.length} 项，前往目标文件夹按 Ctrl+V 移动`,
                          tone: 'info',
                        }),
                      )
                    }
                    className="charkle-pressable win-control-elevation px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[11.5px] font-medium text-[var(--text-primary)] inline-flex items-center justify-center gap-1.5 cursor-pointer"
                  >
                    <Cut16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
                    <span>剪切</span>
                  </button>
                </div>

                <button
                  type="button"
                  onClick={() => {
                    useCoordinatorStore.getState().clearSelection();
                    void updateAssets({ assetIDs: ids, isTrashed: true }, destination, {
                      undoMessage: `已将 ${ids.length} 项移至回收站`,
                      undoPatch: { assetIDs: ids, isTrashed: false },
                    });
                  }}
                  className="charkle-pressable w-full px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--danger-soft)] hover:bg-[var(--danger)]/20 text-[var(--danger)] text-[11.5px] font-medium inline-flex items-center gap-2 cursor-pointer"
                >
                  <Delete16Regular className="w-3.5 h-3.5" />
                  <span>移至回收站</span>
                </button>
              </div>
            </InspectorSectionCard>
          </>
        )}
      </div>
    );
  };

  // Context menu position helpers for major category header menu
  const contextGroupIdx = groupContextMenu
    ? visibleGroups.indexOf(groupContextMenu.groupId)
    : -1;
  const contextGroupIsFirst = contextGroupIdx === 0;
  const contextGroupIsLast =
    contextGroupIdx !== -1 && contextGroupIdx === visibleGroups.length - 1;
  const contextGroupExpanded = groupContextMenu
    ? isGroupExpanded(groupContextMenu.groupId)
    : false;

  return (
    <aside
      aria-label="属性检查器"
      data-testid={isQuickLookHosted ? 'quicklook-inspector-view' : 'inspector-view'}
      className={[
        'relative w-full min-w-0 shrink-0 h-full border-l border-[var(--win-stroke-divider)] flex flex-col overflow-hidden',
        isQuickLookHosted ? 'bg-[var(--win-workspace-inspector)]' : 'charkle-inspector-surface',
      ].join(' ')}
    >
      {/* Subtle top ambient tint ONLY for single asset */}
      {asset && (
        <div
          aria-hidden="true"
          style={ambientStyle}
          className="pointer-events-none absolute top-0 left-0 right-0 h-[200px] z-0"
        />
      )}

      <div
        ref={scrollContainerRef}
        className="relative z-10 flex-1 min-h-0 overflow-y-auto [scrollbar-width:none] [&::-webkit-scrollbar]:hidden px-2.5 py-2.5 flex flex-col gap-2"
      >
        {selectedAssets.length === 0 ? (
          <div className="flex-1 flex flex-col items-center justify-center text-center gap-3 px-4 py-10">
            <EmptyStateVignette kind="emptyInspector" compact />
            <div>
              <div className="text-[13px] font-semibold text-[var(--text-secondary)]">
                选择素材查看详情
              </div>
              <p className="mt-1 text-[11.5px] leading-relaxed text-[var(--text-tertiary)] whitespace-pre-line">
                {'单击卡片检视色板与元数据\n框选多张可一键生成情绪板'}
              </p>
            </div>
          </div>
        ) : selectedAssets.length > 1 ? (
          renderMultiSelectBatchInspector()
        ) : (
          /* Unified Single-Asset Collapsible Major Categories (including merged Similar Assets) */
          asset && (
            <div ref={groupListRef} className="relative flex flex-col gap-2 pb-2 charkle-pane-fade">
              {/* Slim Fluent 2 Inspector Header Strip with Section Visibility Customization */}
              <div className="flex items-center justify-between gap-2 px-1 pt-0.5">
                <div className="flex items-center gap-1.5 min-w-0">
                  <span className="text-[11px] font-semibold tracking-[0.02em] text-[var(--text-tertiary)] select-none">
                    检查器板块
                  </span>
                  {hiddenApplicableCount > 0 && (
                    <span
                      data-testid="inspector-hidden-count-badge"
                      className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[10px] font-medium charkle-tabular shrink-0"
                    >
                      已隐藏 {hiddenApplicableCount}
                    </span>
                  )}
                </div>
                <Tooltip content="自定义检查器板块（显示 / 隐藏）" side="left">
                  <button
                    ref={customizeBtnRef}
                    type="button"
                    data-testid="inspector-customize-sections-btn"
                    aria-label="自定义检查器板块"
                    aria-expanded={customizeSectionsOpen}
                    onClick={() => setCustomizeSectionsOpen((v) => !v)}
                    className={[
                      'charkle-pressable h-6 px-1.5 rounded-[var(--win-radius-control)] inline-flex items-center gap-1 text-[11px] font-medium cursor-pointer transition-colors duration-[83ms]',
                      customizeSectionsOpen || isGroupHiddenCustomized
                        ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                        : 'text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)]',
                    ].join(' ')}
                  >
                    <Options16Regular className="w-3.5 h-3.5" />
                    <span>板块</span>
                  </button>
                </Tooltip>
              </div>

              {visibleGroups.length === 0 ? (
                <div
                  data-testid="inspector-all-hidden-fallback"
                  className="mt-4 rounded-[var(--win-radius-card)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] p-4 flex flex-col items-center text-center gap-2.5"
                >
                  <div className="h-9 w-9 rounded-full bg-[var(--bg-subtle)] text-[var(--text-tertiary)] inline-flex items-center justify-center">
                    <EyeOff16Regular className="w-4 h-4" />
                  </div>
                  <div className="flex flex-col gap-0.5">
                    <div className="text-[12.5px] font-semibold text-[var(--text-primary)]">
                      检查器板块已全部隐藏
                    </div>
                    <p className="text-[11px] text-[var(--text-secondary)] leading-relaxed">
                      可一键恢复全部板块，或按需勾选要展示的内容
                    </p>
                  </div>
                  <div className="flex items-center gap-2 pt-0.5">
                    <Button
                      variant="accent"
                      size="xs"
                      data-testid="inspector-show-all-groups-btn"
                      onClick={() => {
                        showAllInspectorGroups();
                        pushToast({ message: '已显示全部检查器板块', tone: 'info', durationMs: 2200 });
                      }}
                    >
                      <Eye16Regular className="w-3.5 h-3.5" />
                      <span>显示全部板块</span>
                    </Button>
                    <Button
                      variant="standard"
                      size="xs"
                      onClick={() => setCustomizeSectionsOpen(true)}
                    >
                      自定义板块…
                    </Button>
                  </div>
                </div>
              ) : (
                visibleGroups.map((groupId, index) =>
                  renderSingleAssetGroup(groupId, index, asset),
                )
              )}

              {visibleGroups.length > 0 && (isGroupOrderCustomized || hiddenApplicableCount > 0) && (
                <div className="flex flex-wrap items-center justify-center gap-1.5 mt-1">
                  {hiddenApplicableCount > 0 && (
                    <button
                      type="button"
                      data-testid="inspector-manage-hidden-pill"
                      onClick={() => setCustomizeSectionsOpen(true)}
                      className="charkle-pressable inline-flex items-center gap-1 px-2.5 py-[5px] rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:bg-[var(--accent)]/18 text-[10.5px] font-medium text-[var(--accent)] cursor-pointer"
                    >
                      <Eye16Regular className="w-3 h-3" />
                      <span>管理已隐藏板块 ({hiddenApplicableCount})</span>
                    </button>
                  )}
                  {isGroupOrderCustomized && (
                    <button
                      type="button"
                      onClick={() => {
                        captureGroupPositionsForFlip();
                        resetInspectorGroupOrder();
                        pushToast({ message: '已恢复分类默认排序', tone: 'info', durationMs: 2200 });
                      }}
                      className="charkle-pressable inline-flex items-center gap-1 px-2.5 py-[5px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)]/80 hover:bg-[var(--bg-subtle)] text-[10.5px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] cursor-pointer"
                    >
                      <ArrowReset20Regular className="w-3 h-3" />
                      <span>恢复分类默认排序</span>
                    </button>
                  )}
                </div>
              )}
            </div>
          )
        )}
      </div>

      {/* Add to Moodboard Popover (z-[170] so it renders cleanly above QuickLook z-[130]) */}
      <Popover
        open={boardMenuOpen && Boolean(asset)}
        onOpenChange={setBoardMenuOpen}
        anchorEl={boardBtnRef.current}
        placement="bottom-start"
        className="!z-[170] w-[206px] p-1"
      >
        {asset && (
          <div className="flex flex-col gap-0.5 text-[12px]">
            {boards.length === 0 ? (
              <div className="px-2.5 py-1.5 text-[11.5px] text-[var(--text-tertiary)]">
                暂无情绪板
              </div>
            ) : (
              boards.map((board) => (
                <button
                  key={board.id}
                  type="button"
                  onClick={() => {
                    setBoardMenuOpen(false);
                    void addAssetsToBoard(board.id, [asset.id]);
                  }}
                  className="charkle-pressable w-full text-left px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--bg-subtle)] truncate cursor-pointer"
                >
                  {board.title}
                </button>
              ))
            )}
            <div className="my-1 h-px bg-[var(--border-hairline)]" />
            <button
              type="button"
              onClick={() => {
                setBoardMenuOpen(false);
                setSelection([asset.id], asset.id);
                if (isQuickLookHosted) {
                  onRequestCloseQuickLook?.();
                }
                openMoodboardGenerator('seedAssets');
              }}
              className="charkle-pressable w-full text-left px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--accent)] font-medium hover:bg-[var(--accent-soft)] cursor-pointer"
            >
              以此图快速生成新情绪板…
            </button>
          </div>
        )}
      </Popover>

      {/* Single-Asset Hierarchical Folder Move Popover */}
      <Popover
        open={folderMenuOpen && Boolean(asset)}
        onOpenChange={setFolderMenuOpen}
        anchorEl={folderBtnRef.current}
        placement="bottom-end"
        className="!z-[170] p-1"
      >
        {asset && (
          <FolderMoveMenu
            folders={folders}
            currentFolderId={asset.folderID ?? null}
            highlightSelection
            parentSelfPrefix="放入"
            onSelectFolder={(folderId) => {
              setFolderMenuOpen(false);
              void updateAssets(
                {
                  assetIDs: [asset.id],
                  folderAssignment: folderId ? { folder: folderId } : 'inbox',
                },
                destination,
              );
            }}
          />
        )}
      </Popover>

      {/* Multi-Select Hierarchical Folder Move Popover */}
      <Popover
        open={batchFolderMenuOpen && selectedAssets.length > 1}
        onOpenChange={setBatchFolderMenuOpen}
        anchorEl={batchFolderBtnRef.current}
        placement="bottom-start"
        className="!z-[170] p-1"
      >
        <FolderMoveMenu
          folders={folders}
          highlightSelection={false}
          parentSelfPrefix="放入"
          onSelectFolder={(folderId) => {
            setBatchFolderMenuOpen(false);
            const ids = selectedAssets.map((a) => a.id);
            const targetName = folderId ? folderLabelFor(folderId) : '收件箱';
            void updateAssets(
              {
                assetIDs: ids,
                folderAssignment: folderId ? { folder: folderId } : 'inbox',
              },
              destination,
            ).then(() =>
              pushToast({
                message: `已将 ${ids.length} 项移至「${targetName}」`,
                tone: 'success',
              }),
            );
          }}
        />
      </Popover>

      {/* Swatch Right-Click Context Menu */}
      <Popover
        open={swatchMenu !== null}
        onOpenChange={(open) => {
          if (!open) setSwatchMenu(null);
        }}
        anchorPoint={swatchMenu?.point ?? null}
        className="!z-[170] w-[166px] p-1"
      >
        {swatchMenu && (
          <div className="flex flex-col gap-0.5 text-[12px]">
            <button
              type="button"
              onClick={() => {
                const hex = swatchMenu.hex;
                setSwatchMenu(null);
                void copyText(hex, `已复制色值 ${hex}`);
              }}
              className="charkle-pressable w-full text-left px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--bg-subtle)] cursor-pointer"
            >
              复制 {swatchMenu.hex}
            </button>
            <button
              type="button"
              onClick={() => {
                const hex = swatchMenu.hex;
                setSwatchMenu(null);
                handleFilterByColor(hex);
              }}
              className="charkle-pressable w-full text-left px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--bg-subtle)] cursor-pointer"
            >
              以此色筛选素材库
            </button>
          </div>
        )}
      </Popover>

      {/* Tag Chip Right-Click Context Menu */}
      <Popover
        open={tagMenu !== null}
        onOpenChange={(open) => {
          if (!open) setTagMenu(null);
        }}
        anchorPoint={tagMenu?.point ?? null}
        className="!z-[170] w-[184px] p-1"
      >
        {tagMenu && (
          <div className="flex flex-col gap-0.5 text-[12px]">
            <button
              type="button"
              onClick={() => {
                const { tag } = tagMenu;
                setTagMenu(null);
                handleCopyTagText(tag, false);
              }}
              className="charkle-pressable w-full flex items-center gap-2 text-left px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] truncate cursor-pointer"
            >
              <Copy16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)] shrink-0" />
              <span className="truncate">复制「{tagMenu.tag}」</span>
            </button>
            <button
              type="button"
              onClick={() => {
                const { tag } = tagMenu;
                setTagMenu(null);
                handleCopyTagText(tag, true);
              }}
              className="charkle-pressable w-full flex items-center gap-2 text-left px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] truncate cursor-pointer"
            >
              <NumberSymbol16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)] shrink-0" />
              <span className="truncate">复制「#{tagMenu.tag}」</span>
            </button>
            <button
              type="button"
              onClick={() => {
                const { tag } = tagMenu;
                setTagMenu(null);
                handleFilterByTag(tag);
              }}
              className="charkle-pressable w-full flex items-center gap-2 text-left px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
            >
              <CharkleIcon name="tag" style="duotone" size={14} />
              <span className="truncate">按此标签筛选</span>
            </button>
            <div className="my-1 h-px bg-[var(--win-stroke-divider)]" />
            <button
              type="button"
              onClick={() => {
                const { tag, targetIds } = tagMenu;
                setTagMenu(null);
                void updateAssets({ assetIDs: targetIds, removeTags: [tag] }, destination);
              }}
              className="charkle-pressable w-full flex items-center gap-2 text-left px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--danger)] hover:bg-[var(--danger-soft)] cursor-pointer"
            >
              <Delete16Regular className="w-3.5 h-3.5 shrink-0" />
              <span className="truncate">移除标签</span>
            </button>
          </div>
        )}
      </Popover>

      {/* AI Suggested Tag Right-Click Context Menu */}
      <Popover
        open={suggestedTagMenu !== null && Boolean(asset)}
        onOpenChange={(open) => {
          if (!open) setSuggestedTagMenu(null);
        }}
        anchorPoint={suggestedTagMenu?.point ?? null}
        className="!z-[170] w-[176px] p-1"
      >
        {suggestedTagMenu && asset && (
          <div className="flex flex-col gap-0.5 text-[12px]">
            <button
              type="button"
              onClick={() => {
                const tag = suggestedTagMenu.tag;
                setSuggestedTagMenu(null);
                void updateAssets(
                  {
                    assetIDs: [asset.id],
                    addTags: [tag],
                    dismissSuggestedTags: [tag],
                  },
                  destination,
                );
              }}
              className="charkle-pressable w-full text-left px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] truncate cursor-pointer"
            >
              采纳「{suggestedTagMenu.tag}」
            </button>
            <button
              type="button"
              onClick={() => {
                const tag = suggestedTagMenu.tag;
                setSuggestedTagMenu(null);
                void copyText(tag, `已复制标签「${tag}」`);
              }}
              className="charkle-pressable w-full text-left px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] truncate cursor-pointer"
            >
              复制「{suggestedTagMenu.tag}」
            </button>
            <button
              type="button"
              onClick={() => {
                const tag = suggestedTagMenu.tag;
                setSuggestedTagMenu(null);
                void updateAssets(
                  { assetIDs: [asset.id], dismissSuggestedTags: [tag] },
                  destination,
                );
              }}
              className="charkle-pressable w-full text-left px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--danger)] hover:bg-[var(--danger-soft)] cursor-pointer"
            >
              忽略此建议
            </button>
          </div>
        )}
      </Popover>

      {/* Customize Inspector Sections Acrylic Popover (Show / Hide / Expand / Reset) */}
      <Popover
        open={customizeSectionsOpen && Boolean(asset)}
        onOpenChange={setCustomizeSectionsOpen}
        anchorEl={customizeBtnRef.current}
        placement="bottom-end"
        className="!z-[170] w-[276px] p-3"
      >
        <div
          data-testid="inspector-customize-sections-popover"
          className="flex flex-col gap-2.5 text-[12px]"
        >
          <div className="flex flex-col gap-0.5">
            <div className="text-[13px] font-semibold text-[var(--text-primary)]">
              自定义检查器板块
            </div>
            <p className="text-[11px] text-[var(--text-secondary)] leading-snug">
              按需隐藏不常用的板块，右键板块标题也可快速隐藏或调整顺序
            </p>
          </div>

          <div className="h-px bg-[var(--win-stroke-divider)]" />

          <div className="flex flex-col gap-1 max-h-[280px] overflow-y-auto charkle-scroll">
            {inspectorGroupOrder.map((groupId) => {
              const def = INSPECTOR_GROUP_MAP[groupId];
              if (!def) return null;
              const isVisible = !hiddenGroupSet.has(groupId);
              const isApplicable = applicableGroups.includes(groupId);
              return (
                <div
                  key={groupId}
                  data-testid={`inspector-customize-row-${groupId}`}
                  className="flex items-center justify-between gap-2.5 px-2 py-1.5 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] transition-colors duration-[83ms]"
                >
                  <div className="min-w-0 flex-1 flex flex-col gap-0.5">
                    <div className="flex items-center gap-1.5 min-w-0">
                      <span className="text-[12px] font-medium text-[var(--text-primary)] truncate">
                        {def.title}
                      </span>
                      {def.conditional && !isApplicable && (
                        <span className="px-1 py-[0.5px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] text-[var(--text-tertiary)] text-[9.5px] shrink-0">
                          按需显示
                        </span>
                      )}
                    </div>
                    <span className="text-[10.5px] text-[var(--text-tertiary)] truncate">
                      {def.description}
                    </span>
                  </div>
                  <Switch
                    size="sm"
                    checked={isVisible}
                    ariaLabel={`显示${def.title}板块`}
                    data-testid={`inspector-visibility-switch-${groupId}`}
                    onCheckedChange={(nextVisible) => {
                      setInspectorGroupHidden(groupId, !nextVisible);
                    }}
                  />
                </div>
              );
            })}
          </div>

          <div className="h-px bg-[var(--win-stroke-divider)]" />

          <div className="flex items-center justify-between gap-1.5">
            <div className="flex items-center gap-1.5">
              {inspectorHiddenGroups.length > 0 && (
                <Button
                  variant="standard"
                  size="xs"
                  onClick={() => {
                    showAllInspectorGroups();
                    pushToast({ message: '已显示全部检查器板块', tone: 'info', durationMs: 2200 });
                  }}
                >
                  全部显示
                </Button>
              )}
              <Button
                variant="subtle"
                size="xs"
                onClick={() => {
                  if (isQuickLookHosted) setQuickLookVersionExpanded(true);
                  setAllInspectorGroupsExpanded(true);
                }}
              >
                全部展开
              </Button>
            </div>
            {isGroupLayoutCustomized && (
              <Button
                variant="subtle"
                size="xs"
                data-testid="inspector-customize-reset-btn"
                onClick={() => {
                  if (isGroupOrderCustomized) captureGroupPositionsForFlip();
                  resetInspectorGroupLayout();
                  pushToast({ message: '已恢复默认板块显示与排序', tone: 'info', durationMs: 2200 });
                }}
              >
                恢复默认
              </Button>
            )}
          </div>
        </div>
      </Popover>

      {/* Major Category Header Context Menu (Expand / Collapse / Hide / Reorder / Reset) */}
      <Popover
        open={groupContextMenu !== null}
        onOpenChange={(open) => {
          if (!open) setGroupContextMenu(null);
        }}
        anchorPoint={groupContextMenu?.point ?? null}
        className="!z-[170] w-[184px] p-1"
      >
        {groupContextMenu && (
          <div className="flex flex-col gap-0.5 text-[12px]">
            <button
              type="button"
              onClick={() => {
                handleGroupExpandedChange(groupContextMenu.groupId, !contextGroupExpanded);
                setGroupContextMenu(null);
              }}
              className="charkle-pressable w-full flex items-center gap-2 px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
            >
              {contextGroupExpanded ? (
                <ChevronDoubleUp16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
              ) : (
                <ChevronDoubleDown16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
              )}
              <span>{contextGroupExpanded ? '折叠此分类' : '展开此分类'}</span>
            </button>
            <button
              type="button"
              data-testid="inspector-ctx-hide-group"
              onClick={() => {
                const targetId = groupContextMenu.groupId;
                const title = INSPECTOR_GROUP_MAP[targetId]?.title ?? '此板块';
                setInspectorGroupHidden(targetId, true);
                setGroupContextMenu(null);
                pushToast({
                  message: `已隐藏「${title}」板块`,
                  tone: 'info',
                  durationMs: 4200,
                  actionLabel: '撤销',
                  onAction: () => {
                    setInspectorGroupHidden(targetId, false);
                  },
                });
              }}
              className="charkle-pressable w-full flex items-center gap-2 px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
            >
              <EyeOff16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
              <span>隐藏此板块</span>
            </button>
            <button
              type="button"
              onClick={() => {
                setGroupContextMenu(null);
                setCustomizeSectionsOpen(true);
              }}
              className="charkle-pressable w-full flex items-center gap-2 px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
            >
              <Options16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
              <span>自定义板块…</span>
            </button>

            <div className="my-1 h-px bg-[var(--win-stroke-divider)]" />
            <button
              type="button"
              onClick={() => {
                if (isQuickLookHosted) setQuickLookVersionExpanded(true);
                setAllInspectorGroupsExpanded(true);
                setGroupContextMenu(null);
              }}
              className="charkle-pressable w-full flex items-center gap-2 px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
            >
              <ChevronDoubleDown16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
              <span>展开全部分类</span>
            </button>
            <button
              type="button"
              onClick={() => {
                if (isQuickLookHosted) setQuickLookVersionExpanded(null);
                resetInspectorExpandedGroups();
                setGroupContextMenu(null);
              }}
              className="charkle-pressable w-full flex items-center gap-2 px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
            >
              <ChevronDoubleUp16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
              <span>仅展开核心分类</span>
            </button>

            <div className="my-1 h-px bg-[var(--win-stroke-divider)]" />

            <button
              type="button"
              disabled={contextGroupIsFirst}
              onClick={() => {
                const targetId = groupContextMenu.groupId;
                captureGroupPositionsForFlip();
                moveInspectorGroupToTop(targetId);
                triggerGroupSettlePulse(targetId);
                setGroupContextMenu(null);
              }}
              className="charkle-pressable w-full flex items-center gap-2 px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] disabled:opacity-40 disabled:pointer-events-none cursor-pointer"
            >
              <AlignTop16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
              <span>移到最顶部</span>
            </button>
            <button
              type="button"
              disabled={contextGroupIsFirst}
              onClick={() => {
                const targetId = groupContextMenu.groupId;
                captureGroupPositionsForFlip();
                stepInspectorGroup(targetId, -1, visibleGroups);
                triggerGroupSettlePulse(targetId);
                setGroupContextMenu(null);
              }}
              className="charkle-pressable w-full flex items-center gap-2 px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] disabled:opacity-40 disabled:pointer-events-none cursor-pointer"
            >
              <ArrowUp16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
              <span>上移一项</span>
            </button>
            <button
              type="button"
              disabled={contextGroupIsLast}
              onClick={() => {
                const targetId = groupContextMenu.groupId;
                captureGroupPositionsForFlip();
                stepInspectorGroup(targetId, 1, visibleGroups);
                triggerGroupSettlePulse(targetId);
                setGroupContextMenu(null);
              }}
              className="charkle-pressable w-full flex items-center gap-2 px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] disabled:opacity-40 disabled:pointer-events-none cursor-pointer"
            >
              <ArrowDown16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
              <span>下移一项</span>
            </button>
            <button
              type="button"
              disabled={contextGroupIsLast}
              onClick={() => {
                const targetId = groupContextMenu.groupId;
                captureGroupPositionsForFlip();
                moveInspectorGroupToBottom(targetId);
                triggerGroupSettlePulse(targetId);
                setGroupContextMenu(null);
              }}
              className="charkle-pressable w-full flex items-center gap-2 px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] disabled:opacity-40 disabled:pointer-events-none cursor-pointer"
            >
              <AlignBottom16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
              <span>移到最底部</span>
            </button>

            {isGroupLayoutCustomized && (
              <>
                <div className="my-1 h-px bg-[var(--win-stroke-divider)]" />
                <button
                  type="button"
                  onClick={() => {
                    if (isGroupOrderCustomized) {
                      captureGroupPositionsForFlip();
                    }
                    resetInspectorGroupLayout();
                    setGroupContextMenu(null);
                    pushToast({ message: '已恢复默认分类与展开状态', tone: 'info' });
                  }}
                  className="charkle-pressable w-full flex items-center gap-2 px-2.5 py-1.5 rounded-[var(--radius-popover-inner)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
                >
                  <ArrowReset20Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
                  <span>恢复默认分类布局</span>
                </button>
              </>
            )}
          </div>
        )}
      </Popover>

      {/* Permanent Delete Confirmation Modal (portal at z-[180] so it sits cleanly above Quick Look) */}
      {pendingDeleteIds.length > 0 &&
        typeof document !== 'undefined' &&
        createPortal(
          <div
            role="dialog"
            aria-modal="true"
            aria-label="彻底删除确认"
            data-inspector-delete-open="true"
            onMouseDown={(e) => e.stopPropagation()}
            onPointerDown={(e) => e.stopPropagation()}
            onClick={(e) => e.stopPropagation()}
            className="fixed inset-0 z-[180] flex items-center justify-center p-4"
          >
            <div
              className="win-smoke-scrim fixed inset-0"
              onClick={() => setPendingDeleteIds([])}
            />
            <div className="relative z-10 w-full max-w-[380px] rounded-[var(--win-radius-dialog)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-flyout)] shadow-[var(--shadow-modal)] p-5 flex flex-col gap-3">
              <div className="text-[15px] font-semibold text-[var(--text-primary)]">
                彻底删除 {pendingDeleteIds.length} 项素材？
              </div>
              <p className="text-[13px] text-[var(--text-secondary)] leading-relaxed">
                彻底删除后将无法从回收站恢复。
              </p>
              <div className="flex items-center justify-end gap-2 pt-1">
                <Button variant="standard" size="sm" onClick={() => setPendingDeleteIds([])}>
                  取消
                </Button>
                <Button
                  variant="danger"
                  size="sm"
                  onClick={async () => {
                    const ids = [...pendingDeleteIds];
                    setPendingDeleteIds([]);
                    await permanentlyDeleteAssets(ids, destination);
                  }}
                >
                  彻底删除
                </Button>
              </div>
            </div>
          </div>,
          document.body,
        )}

      {/* Floating Pill Drag Ghost (Fluent acrylic category preview with enter/exit motion) */}
      {floatingDragPill &&
        typeof document !== 'undefined' &&
        createPortal(
          <div
            ref={dragPillRef}
            aria-hidden="true"
            data-inspector-drag-pill="true"
            data-group-id={floatingDragPill.groupId}
            data-leaving={floatingDragPill.leaving ? 'true' : 'false'}
            style={{
              transform: `translate3d(${Math.round(dragPillPosRef.current.x + 12)}px, ${Math.round(
                dragPillPosRef.current.y + 12,
              )}px, 0)`,
            }}
            className="pointer-events-none fixed top-0 left-0 z-[260] will-change-transform"
          >
            <div
              data-leaving={floatingDragPill.leaving ? 'true' : 'false'}
              className="win-inspector-drag-pill win-acrylic inline-flex items-center gap-1.5 px-3 py-[7px] rounded-[var(--win-radius-card)] border border-[var(--accent)]/45 text-[12px] font-semibold text-[var(--text-primary)]"
            >
              <InspectorDragGripDots highlighted />
              <span className="text-[var(--accent)] inline-flex items-center">
                {floatingDragPill.icon}
              </span>
              <span>{floatingDragPill.title}</span>
            </div>
          </div>,
          document.body,
        )}
      <VideoDownloadModal
        open={videoDownloadTarget !== null}
        asset={videoDownloadTarget?.asset ?? null}
        attachment={videoDownloadTarget?.attachment ?? null}
        attachmentIndex={videoDownloadTarget?.index ?? 0}
        mode={videoDownloadTarget?.mode ?? 'social'}
        onClose={() => setVideoDownloadTarget(null)}
        onDownloaded={(result, chosenOption) => {
          const qualityNote = chosenOption ? `（${chosenOption.label}）` : '';
          const target = videoDownloadTarget;
          if (!target) return;
          if (result.id === target.asset.id) {
            pushToast({
              message:
                target.mode === 'web'
                  ? `已下载视频并与当前来源网页合并保存${qualityNote}`
                  : `已下载视频并与当前${target.postNoun}合并保存${qualityNote}`,
              tone: 'success',
            });
          } else {
            pushToast({
              message: `已单独提取「${result.title}」并保留${target.postNoun}来源${qualityNote}`,
              tone: 'success',
            });
          }
        }}
      />
    </aside>
  );
};
