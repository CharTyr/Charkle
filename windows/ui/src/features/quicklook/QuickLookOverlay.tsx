import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import {
  ArrowClockwise16Regular,
  ArrowCounterclockwise16Regular,
  ArrowDownload16Regular,
  ArrowLeft16Regular,
  ArrowUndo16Regular,
  Board16Regular,
  Camera16Regular,
  Checkmark16Regular,
  ChevronDown12Regular,
  ChevronLeft20Regular,
  ChevronRight20Regular,
  Cloud16Regular,
  Copy16Regular,
  Delete16Regular,
  DocumentBulletList16Regular,
  FlipHorizontal16Regular,
  FlipVertical16Regular,
  FolderOpen16Regular,
  MoreHorizontal16Regular,
  Open16Regular,
  PanelRight20Filled,
  PanelRight20Regular,
  Pause16Regular,
  Play16Filled,
  ScaleFit16Regular,
  Star16Filled,
  Star16Regular,
  VideoClip24Regular,
  ZoomIn16Regular,
  ZoomOut16Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import {
  AnimatePresence,
  Button,
  DropdownMenu,
  MenuItem,
  MenuSeparator,
  Popover,
  Tooltip,
  WIN_EASE_OUT,
  WIN_SPRING_SNAPPY,
  WIN_TRANSITION_EXIT,
  WIN_TRANSITION_FAST,
  WIN_TRANSITION_NORMAL,
  computeAmbientTintStyle,
  formatBytes,
  isLongStripImage,
  isSystemMotionReduced,
  m,
  useResolvedIsDark,
} from '../../design-system';
import {
  DEFAULT_INSPECTOR_WIDTH,
  MAX_INSPECTOR_WIDTH,
  MIN_INSPECTOR_WIDTH,
  clampInspectorWidth,
  getVersionStackSiblingsFromPool,
  useCoordinatorStore,
  useLibraryStore,
  useMoodboardStore,
  type QuickLookOriginRect,
} from '../../stores';
import {
  classifyQuickLookAssetFormat,
  formatVideoDurationText,
  getVideoClipAnnotations,
  documentFormatLabel,
  hasAssetPixelDimensions,
  hasExplicitQuickLookModePreference,
  hasPlayableBoundVideo,
  inferVideoContainerFromNameOrUrl,
  isStreamableVideoUrl,
  mediaKindLabel,
  mergeVideoTechnicalMetadata,
  resolveQuickLookPreviewMode,
  type AssetRecord,
  type QuickLookPreviewMode,
  type SocialMediaAttachment,
  type VideoTechnicalMetadata,
} from '../../types/domain';
import { PaneResizeDivider } from '../chrome/PaneResizeDivider';
import {
  WindowCaptionControls,
  toggleWindowMaximizeWithSync,
} from '../chrome/WindowCaptionControls';
import { InspectorView } from '../inspector/InspectorView';
import { AudioStudioViewer } from './AudioStudioViewer';
import { CharkleVideoPlayer } from './CharkleVideoPlayer';
import { formatShortQualityLabel } from './dashMpdBuilder';
import { DocumentVersionStudio } from './DocumentVersionStudio';
import { GitHubRepoViewer } from './GitHubRepoViewer';
import { ImageStageViewer } from './ImageStageViewer';
import { Model3DViewer } from './Model3DViewer';
import {
  QuickLookBoundLocalVideoView,
  QuickLookStreamingVideoView,
  captureVideoElementFrameJpeg,
  type CapturedVideoFrame,
} from './QuickLookStreamingVideoView';
import { SocialPostViewer } from './SocialPostViewer';
import { VideoClipAnnotationPanel } from './VideoClipAnnotationPanel';
import { VideoDownloadModal } from '../video/VideoDownloadModal';
import { VisualVersionCompare } from './VisualVersionCompare';

function isTypingInsideQuickLook(target: EventTarget | null): boolean {
  const el = target as HTMLElement | null;
  if (!el) return false;
  const tag = el.tagName;
  return tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT' || el.isContentEditable;
}

function withQuickLookThumbCacheBust(url: string, version?: string | number | null): string {
  if (version == null || version === '' || url.startsWith('data:') || url.startsWith('blob:')) {
    return url;
  }
  const sep = url.includes('?') ? '&' : '?';
  return `${url}${sep}v=${encodeURIComponent(String(version))}`;
}

function formatQuickLookBookmarkDomain(
  asset: Pick<AssetRecord, 'sourceDomain' | 'sourceURL'>,
): string {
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

function isMediaOrSliderControl(target: EventTarget | null): boolean {
  const el = target instanceof HTMLElement ? target : null;
  if (!el) return false;
  if (el.tagName === 'VIDEO' || el.tagName === 'AUDIO') return true;
  if (el.tagName === 'INPUT' && (el as HTMLInputElement).type === 'range') return true;
  if (el.getAttribute('role') === 'slider' || Boolean(el.closest('[role="slider"]'))) return true;
  return false;
}

function isMediaPlaybackElement(target: EventTarget | null): boolean {
  const el = target as HTMLElement | null;
  if (!el) return false;
  if (el.tagName === 'VIDEO' || el.tagName === 'AUDIO') return true;
  return Boolean(el.closest?.('[data-charkle-video-player="true"]'));
}

function isMotionReducedNow(): boolean {
  return isSystemMotionReduced();
}

function isValidRect(rect: QuickLookOriginRect | null | undefined): rect is QuickLookOriginRect {
  return Boolean(
    rect &&
      Number.isFinite(rect.left) &&
      Number.isFinite(rect.top) &&
      Number.isFinite(rect.width) &&
      Number.isFinite(rect.height) &&
      rect.width > 4 &&
      rect.height > 4,
  );
}

function queryVisibleCardRect(assetId: string): QuickLookOriginRect | null {
  if (typeof document === 'undefined' || typeof window === 'undefined') return null;
  const escaped =
    typeof CSS !== 'undefined' && typeof CSS.escape === 'function'
      ? CSS.escape(assetId)
      : assetId.replace(/["\\]/g, '\\$&');
  const el = document.querySelector<HTMLElement>(`[data-asset-card-id="${escaped}"]`);
  if (!el) return null;
  const rect = el.getBoundingClientRect();
  if (!isValidRect(rect)) return null;
  const vw = window.innerWidth || 1280;
  const vh = window.innerHeight || 800;
  const isVisible = rect.right > 0 && rect.left < vw && rect.bottom > 0 && rect.top < vh;
  if (!isVisible) return null;
  return {
    left: rect.left,
    top: rect.top,
    width: rect.width,
    height: rect.height,
  };
}

interface FlipDelta {
  x: number;
  y: number;
  scaleX: number;
  scaleY: number;
}

function computeConnectedFlipDelta(
  cardRect: QuickLookOriginRect | null | undefined,
  asset: Pick<AssetRecord, 'pixelWidth' | 'pixelHeight'>,
  inspectorOpen: boolean,
  inspectorWidth = DEFAULT_INSPECTOR_WIDTH,
): FlipDelta | null {
  if (!isValidRect(cardRect) || typeof window === 'undefined') return null;
  const vw = window.innerWidth || 1280;
  const vh = window.innerHeight || 800;
  const stageW = inspectorOpen ? Math.max(320, vw - inspectorWidth) : vw;
  const padX = inspectorOpen ? 56 : 96;
  const headerH = 40;
  const hudH = 72;
  const availW = Math.max(160, stageW - padX);
  const availH = Math.max(160, vh - headerH - hudH - 24);

  const stageCenterX = stageW * 0.5;
  const stageCenterY = headerH + (vh - headerH - hudH) * 0.5;

  let targetW = Math.min(680, availW);
  let targetH = Math.min(480, availH);
  if (asset.pixelWidth > 0 && asset.pixelHeight > 0) {
    const ratio = asset.pixelWidth / asset.pixelHeight;
    if (availW / availH > ratio) {
      targetH = Math.min(availH, vh * 0.76);
      targetW = targetH * ratio;
    } else {
      targetW = availW;
      targetH = targetW / ratio;
    }
  } else if (cardRect.width > 0 && cardRect.height > 0) {
    const ratio = cardRect.width / cardRect.height;
    if (availW / availH > ratio) {
      targetH = availH * 0.72;
      targetW = targetH * ratio;
    } else {
      targetW = availW * 0.72;
      targetH = targetW / ratio;
    }
  }

  const srcCenterX = cardRect.left + cardRect.width * 0.5;
  const srcCenterY = cardRect.top + cardRect.height * 0.5;

  return {
    x: Math.round(srcCenterX - stageCenterX),
    y: Math.round(srcCenterY - stageCenterY),
    scaleX: Number(Math.max(0.12, Math.min(1.4, cardRect.width / Math.max(60, targetW))).toFixed(4)),
    scaleY: Number(Math.max(0.12, Math.min(1.4, cardRect.height / Math.max(60, targetH))).toFixed(4)),
  };
}

const QuickLookVideoStage: React.FC<{
  asset: AssetRecord;
  src: string;
  poster: string;
  previewMode?: QuickLookPreviewMode;
  videoElRef?: React.MutableRefObject<HTMLVideoElement | null>;
}> = ({ asset, src, poster, previewMode = 'fillLeft', videoElRef }) => {
  const autoPlayVideo = useCoordinatorStore((s) => s.quickLookPreviewPrefs.autoPlayVideo);
  const videoElRefHolder = useRef(videoElRef);
  videoElRefHolder.current = videoElRef;
  const [videoEl, setVideoEl] = useState<HTMLVideoElement | null>(null);
  const [failed, setFailed] = useState(false);
  const [reloadNonce, setReloadNonce] = useState(0);

  const effectiveSrc =
    reloadNonce > 0 ? withQuickLookThumbCacheBust(src, `retry-${reloadNonce}`) : src;

  const handleVideoElementChange = useCallback((node: HTMLVideoElement | null) => {
    if (videoElRefHolder.current) {
      videoElRefHolder.current.current = node;
    }
    setVideoEl(node);
  }, []);

  const handlePlaybackMetadataChange = useCallback(
    (snapshot: { metadata: VideoTechnicalMetadata; streamUrl?: string | null; isPlaying: boolean }) => {
      const merged = mergeVideoTechnicalMetadata(
        snapshot.metadata,
        asset.richMetadata?.videoMetadata,
        {
          containerFormat: inferVideoContainerFromNameOrUrl(asset.fileName, asset.mimeType),
          mimeType: asset.mimeType,
          fileSizeBytes: asset.fileSizeBytes > 0 ? asset.fileSizeBytes : null,
          durationSeconds: asset.durationSeconds,
        },
      );
      useCoordinatorStore.getState().setActiveVideoPlayback({
        assetId: asset.id,
        playbackMode: 'localFile',
        streamUrl: null,
        isPlaying: snapshot.isPlaying,
        metadata: merged,
      });
    },
    [asset.id, asset.richMetadata?.videoMetadata, asset.fileName, asset.mimeType, asset.fileSizeBytes, asset.durationSeconds],
  );

  useEffect(() => {
    return () => {
      useCoordinatorStore.getState().clearActiveVideoPlayback(asset.id);
    };
  }, [asset.id]);

  useEffect(() => {
    setFailed(false);
    setReloadNonce(0);
  }, [asset.id, src]);

  const localQualityLabel = useMemo(() => {
    if (asset.pixelWidth > 0 && asset.pixelHeight > 0) {
      return `${formatShortQualityLabel(Math.min(asset.pixelWidth, asset.pixelHeight))} · 本地`;
    }
    return '本地原片';
  }, [asset.pixelWidth, asset.pixelHeight]);

  const clipAnnotations = useMemo(() => getVideoClipAnnotations(asset), [asset]);

  if (failed) {
    return (
      <div
        onClick={(e) => e.stopPropagation()}
        className="max-w-[440px] mx-auto p-6 rounded-[var(--win-radius-dialog)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-flyout)] text-center flex flex-col items-center gap-3 shadow-2xl"
      >
        <VideoClip24Regular className="w-7 h-7 text-[var(--text-tertiary)]" />
        <div className="text-[14px] font-semibold text-[var(--text-primary)]">{asset.title}</div>
        <p className="text-[12.5px] text-[var(--text-secondary)]">
          当前视频编码或文件暂无法内嵌播放，可尝试重新加载或在资源管理器中使用系统播放器打开。
        </p>
        <div className="flex items-center justify-center gap-2">
          <Button
            variant="secondary"
            size="sm"
            data-testid="quicklook-video-retry-btn"
            onClick={() => {
              setFailed(false);
              setReloadNonce((n) => n + 1);
            }}
          >
            <ArrowClockwise16Regular className="w-4 h-4" />
            重新加载播放
          </Button>
          <Button
            variant="accent"
            size="sm"
            onClick={() => void getTransport().revealInExplorer(asset.id)}
          >
            <FolderOpen16Regular className="w-4 h-4" />
            在资源管理器中显示
          </Button>
        </div>
      </div>
    );
  }

  return (
    <div
      data-testid="quicklook-local-video-stage"
      data-preview-mode={previewMode}
      onClick={(e) => e.stopPropagation()}
      className={[
        'w-full max-h-full mx-auto overflow-y-auto charkle-scroll flex flex-col items-center gap-3 px-1',
        previewMode === 'cinema' ? 'max-w-none' : 'max-w-[1440px]',
      ].join(' ')}
    >
      <CharkleVideoPlayer
        mediaKey={asset.id}
        src={effectiveSrc}
        poster={poster}
        videoTestId="quicklook-local-video"
        stageTestId="quicklook-local-video-player-stage"
        autoPlay={autoPlayVideo}
        enableResilientRetry
        localQualityLabel={localQualityLabel}
        clipAnnotations={clipAnnotations}
        fallbackDurationSeconds={asset.durationSeconds}
        onFatalError={() => setFailed(true)}
        onVideoElementChange={handleVideoElementChange}
        onPlaybackMetadataChange={handlePlaybackMetadataChange}
        stageClassName={[
          'w-full rounded-[var(--win-radius-card)] shadow-[0_24px_60px_rgba(0,0,0,0.48)] border border-white/10',
          previewMode === 'cinema' ? 'max-h-[calc(100vh-156px)]' : 'max-h-[calc(100vh-220px)]',
        ].join(' ')}
        videoClassName={[
          'w-full h-full bg-black object-contain',
          previewMode === 'cinema' ? 'max-h-[calc(100vh-156px)]' : 'max-h-[calc(100vh-220px)]',
        ].join(' ')}
      />
      <VideoClipAnnotationPanel
        asset={asset}
        videoElement={videoEl}
        canCaptureClips
        fallbackDurationSeconds={asset.durationSeconds}
        surface="stage"
      />
    </div>
  );
};

/**
 * Full-Media Spacebar Quick Look Overlay with Fluent 2 Connected Animation (FLIP):
 * - Opens smoothly from `quickLookOriginRect` via `WIN_SPRING_SNAPPY` (`m.div`) while fading in
 *   `.win-smoke-scrim` + subtle radial ambient tint (`computeAmbientTintStyle`)
 * - Closes back toward live `[data-asset-card-id]` when visible in viewport, or soft scale-down (0.96) + fade out
 * - Instant 0ms keyboard stepping (Space / Esc / Arrows / R / Shift+H/V / 0 / +/-)
 * - Full-width 40px native Windows Titlebar (draggable, double-click maximize, Win11 caption controls)
 *   above the synchronized draggable Right Inspector (`InspectorView`) & `.win-acrylic-dark` HUD
 */
export const QuickLookOverlay: React.FC = () => {
  const quickLookAssetId = useCoordinatorStore((s) => s.quickLookAssetId);
  const quickLookOriginRect = useCoordinatorStore((s) => s.quickLookOriginRect);
  const openQuickLook = useCoordinatorStore((s) => s.openQuickLook);
  const closeQuickLook = useCoordinatorStore((s) => s.closeQuickLook);
  const setSelection = useCoordinatorStore((s) => s.setSelection);
  const destination = useCoordinatorStore((s) => s.destination);
  const inspectorOpen = useCoordinatorStore((s) => s.inspectorOpen);
  const inspectorWidth = useCoordinatorStore((s) => s.inspectorWidth);
  const setInspectorWidth = useCoordinatorStore((s) => s.setInspectorWidth);
  const commitInspectorWidth = useCoordinatorStore((s) => s.commitInspectorWidth);
  const resetInspectorWidth = useCoordinatorStore((s) => s.resetInspectorWidth);
  const isResizingPane = useCoordinatorStore((s) => s.isResizingPane);
  const setResizingPane = useCoordinatorStore((s) => s.setResizingPane);
  const toggleInspector = useCoordinatorStore((s) => s.toggleInspector);
  const quickLookPreviewPrefs = useCoordinatorStore((s) => s.quickLookPreviewPrefs);
  const quickLookVersionDiffRequest = useCoordinatorStore((s) => s.quickLookVersionDiffRequest);
  const clearQuickLookVersionDiffRequest = useCoordinatorStore(
    (s) => s.clearQuickLookVersionDiffRequest,
  );
  const openMoodboardGenerator = useCoordinatorStore((s) => s.openMoodboardGenerator);
  const activeVideoPlayback = useCoordinatorStore((s) => s.activeVideoPlayback);
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const [windowWidth, setWindowWidth] = useState<number>(() =>
    typeof window !== 'undefined' && window.innerWidth > 0 ? window.innerWidth : 1360,
  );
  useEffect(() => {
    if (typeof window === 'undefined') return;
    const onResize = () => {
      if (window.innerWidth > 0) setWindowWidth(window.innerWidth);
    };
    window.addEventListener('resize', onResize);
    return () => window.removeEventListener('resize', onResize);
  }, []);

  const effectiveInspectorWidth = clampInspectorWidth(inspectorWidth, windowWidth, 0);

  const assets = useLibraryStore((s) => s.assets);
  const allAssets = useLibraryStore((s) => s.allAssets);
  const versionStacksByGroupId = useLibraryStore((s) => s.versionStacksByGroupId);
  const videoRevisions = useLibraryStore((s) => s.videoRevisions);
  const thumbnailRevisions = useLibraryStore((s) => s.thumbnailRevisions);
  const bootstrapped = useLibraryStore((s) => s.bootstrapped);
  const updateAssets = useLibraryStore((s) => s.updateAssets);
  const updateAssetCoverImage = useLibraryStore((s) => s.updateAssetCoverImage);
  const releaseBookmarkLocalVideos = useLibraryStore((s) => s.releaseBookmarkLocalVideos);
  const permanentlyDeleteAssets = useLibraryStore((s) => s.permanentlyDeleteAssets);
  const markAssetOpened = useLibraryStore((s) => s.markAssetOpened);

  const boards = useMoodboardStore((s) => s.boards);
  const addAssetsToBoard = useMoodboardStore((s) => s.addAssetsToBoard);

  const isDark = useResolvedIsDark();

  const [zoom, setZoom] = useState(1);
  const [rotationDegrees, setRotationDegrees] = useState(0);
  const [flipHorizontal, setFlipHorizontal] = useState(false);
  const [flipVertical, setFlipVertical] = useState(false);
  const [longStripMode, setLongStripMode] = useState(false);
  const [pausedAnim, setPausedAnim] = useState(false);
  const [boardMenuOpen, setBoardMenuOpen] = useState(false);
  const [confirmDeleteOpen, setConfirmDeleteOpen] = useState(false);
  const [isCapturingCoverFrame, setIsCapturingCoverFrame] = useState(false);
  const [webLocalVideoFailed, setWebLocalVideoFailed] = useState(false);
  const [webBoundVideoEl, setWebBoundVideoEl] = useState<HTMLVideoElement | null>(null);
  const [webStreamingVideoEl, setWebStreamingVideoEl] = useState<HTMLVideoElement | null>(null);
  const [webPlayerRemountNonce, setWebPlayerRemountNonce] = useState(0);
  const [downloadingWebVideo, setDownloadingWebVideo] = useState(false);
  const [releasingWebLocalVideo, setReleasingWebLocalVideo] = useState(false);
  const [sidebarOverrideState, setSidebarOverrideState] = useState<{
    scopeKey: string;
    open: boolean | null;
  }>({ scopeKey: '', open: null });
  const [webVideoDownloadTarget, setWebVideoDownloadTarget] = useState<{
    asset: AssetRecord;
    attachment: SocialMediaAttachment;
    index: number;
  } | null>(null);
  const [visualComparePair, setVisualComparePair] = useState<{
    groupKey: string;
    baseId: string;
    targetId: string;
  } | null>(null);

  const titlebarRef = useRef<HTMLElement | null>(null);
  const boardBtnRef = useRef<HTMLButtonElement | null>(null);
  const freezeAnimRef = useRef<(() => void) | null>(null);
  const localVideoRef = useRef<HTMLVideoElement | null>(null);
  const lastActiveAssetRef = useRef<AssetRecord | null>(null);
  const previousFocusRef = useRef<HTMLElement | null>(null);
  const wasQuickLookOpenRef = useRef<boolean>(false);

  const activeIndex = useMemo(() => {
    if (!quickLookAssetId) return -1;
    return assets.findIndex((a) => a.id === quickLookAssetId);
  }, [assets, quickLookAssetId]);

  const asset: AssetRecord | null = useMemo(() => {
    if (!quickLookAssetId) return null;
    if (activeIndex >= 0) return assets[activeIndex];
    return allAssets.find((a) => a.id === quickLookAssetId) ?? null;
  }, [quickLookAssetId, activeIndex, assets, allAssets]);

  const activeVersionSiblings = useMemo(() => {
    if (!asset) return [];
    const gid = asset.richMetadata?.versionStack?.groupID;
    if (gid && versionStacksByGroupId[gid]?.length) {
      return versionStacksByGroupId[gid];
    }
    const pool = allAssets.length > 0 ? allAssets : assets;
    const resolved = getVersionStackSiblingsFromPool(pool, asset.id);
    return resolved.length > 0 ? resolved : [asset];
  }, [asset, versionStacksByGroupId, allAssets, assets]);

  const activeVersionGroupKey = asset?.richMetadata?.versionStack?.groupID ?? asset?.id ?? '';

  if (asset) {
    lastActiveAssetRef.current = asset;
  }

  const activeFormatKey = asset ? classifyQuickLookAssetFormat(asset) : null;
  const configuredMode: QuickLookPreviewMode = asset
    ? resolveQuickLookPreviewMode(asset, quickLookPreviewPrefs)
    : 'fillLeft';
  const hasExplicitFormatPref = asset
    ? hasExplicitQuickLookModePreference(asset, quickLookPreviewPrefs)
    : false;
  const currentModeScopeKey =
    asset && activeFormatKey
      ? `${activeFormatKey}:${quickLookPreviewPrefs.globalMode}:${quickLookPreviewPrefs.formatModes[activeFormatKey]}`
      : '';

  const activeSidebarOverride =
    sidebarOverrideState.scopeKey === currentModeScopeKey
      ? sidebarOverrideState.open
      : asset && hasExplicitFormatPref
        ? configuredMode === 'fillLeft'
        : null;

  const effectiveInspectorOpen =
    activeSidebarOverride !== null ? activeSidebarOverride : inspectorOpen;
  const previewMode: QuickLookPreviewMode = effectiveInspectorOpen ? 'fillLeft' : 'cinema';

  const handleToggleQuickLookHideBar = () => {
    if (hasExplicitFormatPref) {
      setSidebarOverrideState({
        scopeKey: currentModeScopeKey,
        open: !effectiveInspectorOpen,
      });
    } else {
      setSidebarOverrideState({ scopeKey: currentModeScopeKey, open: null });
      toggleInspector();
    }
  };

  const isSwatchAsset = Boolean(asset && asset.fileName.toLowerCase().endsWith('.swatch'));
  const isTallStrip = asset ? isLongStripImage(asset) : false;
  const isVisualComparing = Boolean(
    visualComparePair &&
      asset &&
      asset.mediaKind !== 'document' &&
      activeVersionSiblings.length >= 2 &&
      visualComparePair.groupKey === activeVersionGroupKey,
  );
  const supportsVisualTransform = Boolean(
    asset &&
      !isVisualComparing &&
      !isSwatchAsset &&
      !asset.richMetadata?.githubRepo &&
      !asset.richMetadata?.socialPost &&
      (asset.mediaKind === 'image' ||
        asset.mediaKind === 'designFile' ||
        asset.mediaKind === 'animatedImage'),
  );
  const maxZoomLimit = asset
    ? Math.max(6, Math.min(16, Math.max(asset.pixelWidth, asset.pixelHeight) / 550))
    : 8;

  const normalizedRot = ((Math.round(rotationDegrees) % 360) + 360) % 360;
  const hasActiveTransform = normalizedRot !== 0 || flipHorizontal || flipVertical;

  // Auto-close ghost Quick Look if the referenced asset no longer exists after bootstrap/sync/delete
  useEffect(() => {
    if (quickLookAssetId && bootstrapped && !asset) {
      closeQuickLook();
    }
  }, [quickLookAssetId, bootstrapped, asset, closeQuickLook]);

  // Save underlying focus on open, resign it for Quick Look, and restore cleanly on close
  useEffect(() => {
    const isOpen = Boolean(quickLookAssetId);
    const wasOpen = wasQuickLookOpenRef.current;
    wasQuickLookOpenRef.current = isOpen;

    if (isOpen && !wasOpen) {
      const activeEl = document.activeElement as HTMLElement | null;
      previousFocusRef.current =
        activeEl && activeEl !== document.body && activeEl !== document.documentElement
          ? activeEl
          : null;
      activeEl?.blur?.();
    } else if (!isOpen && wasOpen) {
      setSidebarOverrideState({ scopeKey: '', open: null });
      setWebVideoDownloadTarget(null);
      setWebBoundVideoEl(null);
      setIsCapturingCoverFrame(false);
      setWebPlayerRemountNonce(0);
      setVisualComparePair(null);
      const prev = previousFocusRef.current;
      previousFocusRef.current = null;
      if (prev && prev.isConnected) {
        try {
          prev.focus({ preventScroll: true });
        } catch {
          prev.focus?.();
        }
      }
    }
  }, [quickLookAssetId]);

  useEffect(() => {
    if (!asset) return;
    setZoom(1);
    setRotationDegrees(0);
    setFlipHorizontal(false);
    setFlipVertical(false);
    setLongStripMode(isLongStripImage(asset));
    setPausedAnim(false);
    setBoardMenuOpen(false);
    setConfirmDeleteOpen(false);
    setIsCapturingCoverFrame(false);
    setWebLocalVideoFailed(false);
    setWebBoundVideoEl(null);
    setWebPlayerRemountNonce(0);
    setWebVideoDownloadTarget(null);
    setDownloadingWebVideo(false);
    setReleasingWebLocalVideo(false);
    setVisualComparePair((prev) =>
      prev && prev.groupKey === activeVersionGroupKey ? prev : null,
    );
    void markAssetOpened(asset.id);
  }, [asset?.id, activeVersionGroupKey, markAssetOpened]);

  // Consume "对比差异" requests for non-document visual stacks (Side-by-Side & Split Curtain Wipe)
  useEffect(() => {
    if (!quickLookVersionDiffRequest || !asset) return;
    if (asset.mediaKind === 'document') return;
    if (activeVersionSiblings.length < 2) {
      clearQuickLookVersionDiffRequest();
      return;
    }
    const baseId =
      quickLookVersionDiffRequest.baseAssetId ??
      activeVersionSiblings[activeVersionSiblings.length - 2]!.id;
    const targetId =
      quickLookVersionDiffRequest.targetAssetId ??
      activeVersionSiblings[activeVersionSiblings.length - 1]!.id;
    setVisualComparePair({
      groupKey: activeVersionGroupKey,
      baseId,
      targetId,
    });
    clearQuickLookVersionDiffRequest();
  }, [
    quickLookVersionDiffRequest,
    asset,
    activeVersionSiblings,
    activeVersionGroupKey,
    clearQuickLookVersionDiffRequest,
  ]);

  const rotateBy = (screenDelta: number) => {
    if (!supportsVisualTransform) return;
    setLongStripMode(false);
    const parity = flipHorizontal !== flipVertical ? -1 : 1;
    setRotationDegrees((r) => r + screenDelta * parity);
  };

  const resetTransforms = (resetZoomToo = true) => {
    if (resetZoomToo) setZoom(1);
    setRotationDegrees(0);
    setFlipHorizontal(false);
    setFlipVertical(false);
  };

  const stepPlaylist = (delta: number) => {
    if (assets.length <= 1 || activeIndex < 0) return;
    const nextIdx = (activeIndex + delta + assets.length) % assets.length;
    const target = assets[nextIdx];
    if (target) {
      openQuickLook(target.id, null);
      setSelection([target.id], target.id);
    }
  };

  const fullscreenExitGuardUntilRef = useRef<number>(0);
  const pointerDownInMediaRef = useRef<boolean>(false);

  useEffect(() => {
    if (!quickLookAssetId || typeof document === 'undefined') return;
    const isFullscreenActive = () =>
      Boolean(
        document.fullscreenElement ??
          (document as Document & { webkitFullscreenElement?: Element | null })
            .webkitFullscreenElement,
      );
    let wasFullscreen = isFullscreenActive();
    const handleFsChange = () => {
      const nowFullscreen = isFullscreenActive();
      if (wasFullscreen && !nowFullscreen) {
        fullscreenExitGuardUntilRef.current = Date.now() + 280;
      }
      wasFullscreen = nowFullscreen;
    };
    document.addEventListener('fullscreenchange', handleFsChange);
    document.addEventListener('webkitfullscreenchange', handleFsChange);
    return () => {
      document.removeEventListener('fullscreenchange', handleFsChange);
      document.removeEventListener('webkitfullscreenchange', handleFsChange);
    };
  }, [quickLookAssetId]);

  useEffect(() => {
    if (!quickLookAssetId) return;
    const handleKey = (e: KeyboardEvent) => {
      if (e.defaultPrevented) return;
      const coordState = useCoordinatorStore.getState();
      if (
        coordState.jumpOpen ||
        coordState.captureOpen ||
        coordState.settingsOpen ||
        coordState.onboardingOpen ||
        coordState.moodboardGeneratorOpen
      ) {
        return;
      }

      if (confirmDeleteOpen) {
        if (e.key === 'Escape') {
          e.preventDefault();
          e.stopPropagation();
          e.stopImmediatePropagation();
          setConfirmDeleteOpen(false);
        }
        return;
      }

      // Let open Video Download Modal own all keyboard events cleanly
      if (document.querySelector('[data-testid="video-download-modal"]')) {
        return;
      }

      // Let open Popovers, Inspector confirmation modals, or inline video clip editors handle Escape first
      if (
        e.key === 'Escape' &&
        document.querySelector(
          '[data-charkle-popover-open="true"], [data-inspector-delete-open="true"], [data-clip-editor-open="true"]',
        )
      ) {
        return;
      }

      const mod = e.ctrlKey || e.metaKey;
      const hasPrimaryModifiers = mod || e.altKey || e.shiftKey;

      // Respect active text editing inside docked Inspector or clip editor; Escape blurs field first
      if (isTypingInsideQuickLook(e.target)) {
        if (e.key === 'Escape' && !hasPrimaryModifiers && !e.isComposing && e.keyCode !== 229) {
          e.preventDefault();
          e.stopPropagation();
          e.stopImmediatePropagation();
          (e.target as HTMLElement).blur();
        }
        return;
      }

      // Ctrl+I toggles Quick Look's collapsible hide bar (Fill-Left <-> Cinema Mode)
      if (mod && !e.altKey && !e.shiftKey && e.key.toLowerCase() === 'i') {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        handleToggleQuickLookHideBar();
        return;
      }

      if (
        e.code === 'Space' &&
        !hasPrimaryModifiers &&
        (isMediaPlaybackElement(e.target) ||
          isMediaPlaybackElement(document.activeElement) ||
          Boolean(document.querySelector('[data-clip-editor-open="true"]')))
      ) {
        return;
      }

      const inFullscreen = Boolean(
        document.fullscreenElement ??
          (document as Document & { webkitFullscreenElement?: Element | null })
            .webkitFullscreenElement,
      );

      if (
        (e.key === 'Escape' && !hasPrimaryModifiers) ||
        (e.code === 'Space' && !hasPrimaryModifiers)
      ) {
        // While HTML5 fullscreen is active, let the browser/video player own Escape (exit
        // fullscreen) and Space (toggle playback) without dismissing Quick Look.
        if (inFullscreen) {
          return;
        }
        if (e.key === 'Escape' && Date.now() < fullscreenExitGuardUntilRef.current) {
          e.preventDefault();
          e.stopPropagation();
          e.stopImmediatePropagation();
          return;
        }
        if (e.repeat) {
          e.preventDefault();
          e.stopPropagation();
          e.stopImmediatePropagation();
          return;
        }
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        if (e.key === 'Escape' && isVisualComparing) {
          setVisualComparePair(null);
          return;
        }
        closeQuickLook();
        return;
      }

      if (!hasPrimaryModifiers && e.key === 'ArrowLeft') {
        if (isMediaOrSliderControl(e.target)) return;
        if (assets.length > 1 && activeIndex >= 0) {
          e.preventDefault();
          e.stopPropagation();
          e.stopImmediatePropagation();
          stepPlaylist(-1);
        }
        return;
      }

      if (!hasPrimaryModifiers && e.key === 'ArrowRight') {
        if (isMediaOrSliderControl(e.target)) return;
        if (assets.length > 1 && activeIndex >= 0) {
          e.preventDefault();
          e.stopPropagation();
          e.stopImmediatePropagation();
          stepPlaylist(1);
        }
        return;
      }

      if (!hasPrimaryModifiers && (e.key === 'Delete' || e.key === 'Backspace') && asset) {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        if (asset.isTrashed) {
          setConfirmDeleteOpen(true);
        } else {
          const id = asset.id;
          void updateAssets({ assetIDs: [id], isTrashed: true }, destination, {
            undoMessage: '已移至回收站',
            undoPatch: { assetIDs: [id], isTrashed: false },
          });
        }
        return;
      }

      if (!mod && !e.altKey && supportsVisualTransform) {
        const lower = e.key.toLowerCase();
        if (lower === 'r' && !e.shiftKey) {
          e.preventDefault();
          e.stopImmediatePropagation();
          rotateBy(90);
        } else if (lower === 'r' && e.shiftKey) {
          e.preventDefault();
          e.stopImmediatePropagation();
          rotateBy(-90);
        } else if (lower === 'h' && e.shiftKey) {
          e.preventDefault();
          e.stopImmediatePropagation();
          setLongStripMode(false);
          setFlipHorizontal((v) => !v);
        } else if (lower === 'v' && e.shiftKey) {
          e.preventDefault();
          e.stopImmediatePropagation();
          setLongStripMode(false);
          setFlipVertical((v) => !v);
        } else if (e.key === '0' && !e.shiftKey) {
          e.preventDefault();
          e.stopImmediatePropagation();
          resetTransforms(true);
        } else if (e.key === '+' || e.key === '=') {
          e.preventDefault();
          e.stopImmediatePropagation();
          setLongStripMode(false);
          setZoom((z) => Math.min(maxZoomLimit, Number((z * 1.25).toFixed(2))));
        } else if (e.key === '-' && !e.shiftKey) {
          e.preventDefault();
          e.stopImmediatePropagation();
          setLongStripMode(false);
          setZoom((z) => Math.max(0.5, Number((z * 0.8).toFixed(2))));
        }
      }
    };
    window.addEventListener('keydown', handleKey, true);
    return () => window.removeEventListener('keydown', handleKey, true);
  }, [
    quickLookAssetId,
    confirmDeleteOpen,
    isVisualComparing,
    activeIndex,
    assets,
    supportsVisualTransform,
    maxZoomLimit,
    flipHorizontal,
    flipVertical,
    closeQuickLook,
    openQuickLook,
    setSelection,
    asset,
    destination,
    updateAssets,
    hasExplicitFormatPref,
    currentModeScopeKey,
    effectiveInspectorOpen,
    toggleInspector,
  ]);

  const openFlipDelta = useMemo(() => {
    if (!asset || isMotionReducedNow()) return null;
    return computeConnectedFlipDelta(
      quickLookOriginRect,
      asset,
      effectiveInspectorOpen,
      effectiveInspectorWidth,
    );
  }, [asset?.id, quickLookOriginRect, effectiveInspectorOpen, effectiveInspectorWidth]);

  if (typeof document === 'undefined') return null;

  const transport = getTransport();
  const canStep = assets.length > 1 && activeIndex >= 0;

  const stageVariants = {
    enter: () => {
      if (isMotionReducedNow()) {
        return { opacity: 0, x: 0, y: 0, scaleX: 1, scaleY: 1 };
      }
      if (openFlipDelta) {
        return {
          x: openFlipDelta.x,
          y: openFlipDelta.y,
          scaleX: openFlipDelta.scaleX,
          scaleY: openFlipDelta.scaleY,
          opacity: 0.72,
        };
      }
      return { x: 0, y: 0, scaleX: 0.96, scaleY: 0.96, opacity: 0 };
    },
    center: {
      x: 0,
      y: 0,
      scaleX: 1,
      scaleY: 1,
      opacity: 1,
      transition: isMotionReducedNow()
        ? { duration: 0.14, ease: WIN_EASE_OUT }
        : openFlipDelta
          ? WIN_SPRING_SNAPPY
          : WIN_TRANSITION_NORMAL,
    },
    exit: () => {
      if (isMotionReducedNow()) {
        return { opacity: 0, transition: WIN_TRANSITION_EXIT };
      }
      const closingAsset = lastActiveAssetRef.current;
      if (closingAsset) {
        const liveCardRect = queryVisibleCardRect(closingAsset.id);
        const exitDelta = computeConnectedFlipDelta(
          liveCardRect,
          closingAsset,
          effectiveInspectorOpen,
          effectiveInspectorWidth,
        );
        if (exitDelta) {
          return {
            x: exitDelta.x,
            y: exitDelta.y,
            scaleX: exitDelta.scaleX,
            scaleY: exitDelta.scaleY,
            opacity: 0,
            transition: { duration: 0.167, ease: WIN_EASE_OUT },
          };
        }
      }
      return {
        x: 0,
        y: 0,
        scaleX: 0.96,
        scaleY: 0.96,
        opacity: 0,
        transition: WIN_TRANSITION_EXIT,
      };
    },
  };

  const renderWebBookmarkCard = (active: AssetRecord) => {
    const dotHex = active.dominantColors[0]?.hex ?? '#5C6B73';
    const domain = formatQuickLookBookmarkDomain(active);
    const web = active.richMetadata?.webPage;
    const webAttachments = web?.attachments ?? [];
    const thumbRev = thumbnailRevisions[active.id] ?? 0;
    const thumbVersion = thumbRev > 0 ? `${String(active.updatedAt ?? 0)}-${thumbRev}` : active.updatedAt;
    const previewUrl = withQuickLookThumbCacheBust(
      transport.thumbnailUrl(active.id, 'preview1400'),
      thumbVersion,
    );
    const summaryText = web?.summary?.trim() || active.notes.trim();
    const hasBoundLocalVideo = hasPlayableBoundVideo(active);
    const hasStreamableVideo = Boolean(
      web?.hasVideo ||
        webAttachments.some((att) => att.kind === 'video') ||
        isStreamableVideoUrl(active.sourceURL),
    );
    const firstVideoAttIdx = webAttachments.findIndex((att) => att.kind === 'video');
    const primaryWebVideoAttachment: SocialMediaAttachment | null =
      firstVideoAttIdx >= 0
        ? webAttachments[firstVideoAttIdx]
        : hasStreamableVideo && (web?.canonicalURL?.trim() || active.sourceURL?.trim())
          ? {
              id: 'web-video-0',
              kind: 'video',
              url: web?.canonicalURL?.trim() || active.sourceURL!.trim(),
              thumbnailURL: null,
            }
          : null;
    const durationText = formatVideoDurationText(web?.durationSeconds ?? active.durationSeconds);

    const openWebExternal = () => {
      if (!active.sourceURL) return;
      void transport
        .openExternalUrl(active.sourceURL)
        .then(() => {
          pushToast({
            message: `已在默认浏览器中打开 ${domain}`,
            tone: 'info',
          });
        })
        .catch(() => {
          pushToast({ message: '无法在默认浏览器中打开链接', tone: 'error' });
        });
    };

    const handleDownloadWebVideo = async (att: SocialMediaAttachment, idx: number) => {
      if (downloadingWebVideo) return;
      setDownloadingWebVideo(true);
      try {
        const result = await useLibraryStore
          .getState()
          .extractWebAttachment(active, att, idx, useCoordinatorStore.getState().destination);
        if (result) {
          if (result.id === active.id) {
            setWebLocalVideoFailed(false);
            pushToast({
              message: '已下载视频并与当前来源网页合并保存',
              tone: 'success',
            });
          } else {
            pushToast({
              message: `已提取「${result.title}」为独立素材`,
              tone: 'success',
            });
          }
        }
      } finally {
        setDownloadingWebVideo(false);
      }
    };

    const handleReleaseWebLocalVideo = async () => {
      if (releasingWebLocalVideo) return;
      setReleasingWebLocalVideo(true);
      try {
        if (webBoundVideoEl) {
          webBoundVideoEl.pause();
          webBoundVideoEl.removeAttribute('src');
          try {
            webBoundVideoEl.load();
          } catch {
            // Ignore in jsdom
          }
        }
        setWebBoundVideoEl(null);
        const report = await releaseBookmarkLocalVideos([active.id], destination, {
          allowPinned: true,
        });
        if (!report || report.releasedAssetIds.length === 0) {
          setWebPlayerRemountNonce((n) => n + 1);
        }
      } finally {
        setReleasingWebLocalVideo(false);
      }
    };

    const isCinemaWeb = previewMode === 'cinema';
    const isVideoWebCard = hasStreamableVideo || hasBoundLocalVideo;

    return (
      <div
        data-testid="quicklook-web-bookmark-card"
        data-preview-mode={previewMode}
        onClick={(e) => e.stopPropagation()}
        className={[
          'w-full max-h-full overflow-y-auto charkle-scroll rounded-[var(--win-radius-dialog)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-flyout)] shadow-[0_24px_60px_rgba(0,0,0,0.42)] flex flex-col',
          isVideoWebCard
            ? isCinemaWeb
              ? 'max-w-none p-3.5 gap-3'
              : 'max-w-[1440px] p-4 gap-3'
            : isCinemaWeb
              ? 'max-w-[1200px] p-5 gap-3.5'
              : 'max-w-[960px] p-5 gap-3.5',
        ].join(' ')}
      >
        <div className="flex items-center justify-between gap-3">
          <div className="flex items-center gap-2.5 min-w-0">
            <span
              className="w-3 h-3 rounded-full shrink-0"
              style={{ backgroundColor: dotHex }}
            />
            <span className="text-[13px] font-semibold charkle-mono text-[var(--text-secondary)] truncate">
              {web?.siteName?.trim() || active.sourceDomain || domain}
            </span>
            {web?.authorName?.trim() && (
              <span className="text-[12px] text-[var(--text-tertiary)] truncate">
                · {web.authorName.trim()}
              </span>
            )}
            {web?.publishedAtText?.trim() && (
              <span className="text-[11.5px] text-[var(--text-tertiary)] shrink-0">
                · {web.publishedAtText.trim()}
              </span>
            )}
          </div>
          <div className="flex items-center gap-2 shrink-0 flex-wrap justify-end">
            {hasBoundLocalVideo ? (
              <>
                <DropdownMenu
                  side="bottom"
                  align="end"
                  trigger={
                    <button
                      type="button"
                      data-testid="web-bookmark-local-video-badge"
                      className="charkle-pressable inline-flex items-center gap-1.5 h-[26px] px-2.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:brightness-95 text-[var(--accent)] text-[11.5px] font-semibold cursor-pointer"
                    >
                      <Checkmark16Regular className="w-3.5 h-3.5 shrink-0" />
                      <span>
                        {active.pinnedOffline ? '常驻离线' : '本地缓存'}
                        {active.fileSizeBytes > 0 ? ` ${formatBytes(active.fileSizeBytes)}` : ''}
                      </span>
                      <ChevronDown12Regular className="w-3 h-3 shrink-0 opacity-80" />
                    </button>
                  }
                >
                  <MenuItem
                    checked={active.pinnedOffline}
                    onSelect={() => {
                      const nextPinned = !active.pinnedOffline;
                      void updateAssets(
                        { assetIDs: [active.id], pinnedOffline: nextPinned },
                        destination,
                      ).then(() =>
                        pushToast({
                          message: nextPinned
                            ? '已设为始终保留离线'
                            : '已切换为按需本地缓存',
                          tone: 'info',
                        }),
                      );
                    }}
                  >
                    始终保留离线
                  </MenuItem>
                  {primaryWebVideoAttachment && (
                    <MenuItem
                      icon={<ArrowDownload16Regular className="w-4 h-4" />}
                      data-testid="web-bookmark-redownload-quality"
                      onSelect={() =>
                        setWebVideoDownloadTarget({
                          asset: active,
                          attachment: primaryWebVideoAttachment,
                          index: firstVideoAttIdx >= 0 ? firstVideoAttIdx : 0,
                        })
                      }
                    >
                      切换清晰度 / 重新下载
                    </MenuItem>
                  )}
                  <MenuItem
                    icon={<FolderOpen16Regular className="w-4 h-4" />}
                    onSelect={() =>
                      void transport.revealInExplorer(active.id).catch(() => {
                        pushToast({ message: '无法定位本地视频文件', tone: 'error' });
                      })
                    }
                  >
                    在资源管理器中显示
                  </MenuItem>
                  <MenuSeparator />
                  <MenuItem
                    tone="danger"
                    disabled={releasingWebLocalVideo}
                    icon={<Cloud16Regular className="w-4 h-4" />}
                    data-testid="web-bookmark-release-local"
                    onSelect={() => void handleReleaseWebLocalVideo()}
                  >
                    {releasingWebLocalVideo ? '释放中…' : '释放本地空间'}
                  </MenuItem>
                </DropdownMenu>

                {active.sourceURL && (
                  <Button variant="standard" size="xs" onClick={openWebExternal}>
                    <Open16Regular className="w-3.5 h-3.5" />
                    在默认浏览器中打开
                  </Button>
                )}
              </>
            ) : primaryWebVideoAttachment ? (
              <Button
                variant="accent"
                size="xs"
                data-testid="web-bookmark-download-video-btn"
                disabled={downloadingWebVideo}
                onClick={() =>
                  setWebVideoDownloadTarget({
                    asset: active,
                    attachment: primaryWebVideoAttachment,
                    index: firstVideoAttIdx >= 0 ? firstVideoAttIdx : 0,
                  })
                }
              >
                <ArrowDownload16Regular className="w-3.5 h-3.5" />
                {downloadingWebVideo ? '正在下载视频…' : '下载到本地'}
              </Button>
            ) : active.sourceURL ? (
              <Button variant="accent" size="xs" onClick={openWebExternal}>
                <Open16Regular className="w-3.5 h-3.5" />
                在默认浏览器中打开
              </Button>
            ) : null}
          </div>
        </div>

        {hasBoundLocalVideo && !webLocalVideoFailed ? (
          <QuickLookBoundLocalVideoView
            assetId={active.id}
            src={withQuickLookThumbCacheBust(
              transport.originalUrl(active.id),
              `${active.contentHash || active.fileName || active.id}-${videoRevisions[active.id] ?? 0}-${webPlayerRemountNonce}`,
            )}
            poster={previewUrl}
            testId="web-bound-local-video"
            previewMode={previewMode}
            clipAnnotations={getVideoClipAnnotations(active)}
            localQualityLabel={
              active.pixelWidth > 0 && active.pixelHeight > 0
                ? `${formatShortQualityLabel(Math.min(active.pixelWidth, active.pixelHeight))} · 本地`
                : '本地缓存'
            }
            fallbackDurationSeconds={web?.durationSeconds ?? active.durationSeconds}
            onRequestRedownloadQuality={
              primaryWebVideoAttachment
                ? () =>
                    setWebVideoDownloadTarget({
                      asset: active,
                      attachment: primaryWebVideoAttachment,
                      index: firstVideoAttIdx >= 0 ? firstVideoAttIdx : 0,
                    })
                : undefined
            }
            onError={() => setWebLocalVideoFailed(true)}
            onSetCoverFrame={async (frame: CapturedVideoFrame) => {
              await updateAssetCoverImage(active.id, frame.imageBase64, frame.timestampSeconds);
            }}
            onVideoElementChange={setWebBoundVideoEl}
          />
        ) : hasStreamableVideo ? (
          <QuickLookStreamingVideoView
            assetId={active.id}
            playbackKey={`web:${active.id}:${active.sourceURL ?? ''}`}
            coverSrc={previewUrl}
            coverAlt={active.title}
            durationText={durationText}
            fallbackDurationSeconds={web?.durationSeconds ?? active.durationSeconds}
            watchUrl={active.sourceURL ?? null}
            openActionLabel="在默认浏览器中打开"
            previewMode={previewMode}
            clipAnnotations={getVideoClipAnnotations(active)}
            onOpenExternal={openWebExternal}
            onSetCoverFrame={async (frame: CapturedVideoFrame) => {
              await updateAssetCoverImage(active.id, frame.imageBase64, frame.timestampSeconds);
            }}
            onVideoElementChange={setWebStreamingVideoEl}
          />
        ) : (
          <div className="w-full max-h-[340px] rounded-[var(--win-radius-card)] overflow-hidden border border-[var(--win-stroke-card)] bg-[var(--bg-subtle)]/40 flex items-center justify-center">
            <img
              src={previewUrl}
              alt={active.title}
              draggable={false}
              className="w-full max-h-[340px] object-contain"
            />
          </div>
        )}

        {(hasBoundLocalVideo || Boolean(active.richMetadata?.videoClipAnnotations?.length)) && (
          <VideoClipAnnotationPanel
            asset={active}
            videoElement={
              hasBoundLocalVideo && !webLocalVideoFailed ? webBoundVideoEl : webStreamingVideoEl
            }
            canCaptureClips={hasBoundLocalVideo && !webLocalVideoFailed}
            fallbackDurationSeconds={web?.durationSeconds ?? active.durationSeconds}
          />
        )}

        {!isVideoWebCard && (
          <h3 className="text-[18px] font-semibold text-[var(--text-primary)] charkle-heading">
            {active.title}
          </h3>
        )}

        {active.sourceURL && (
          <p className="text-[12px] charkle-mono text-[var(--text-secondary)] select-text break-all">
            {active.sourceURL}
          </p>
        )}

        {summaryText && (
          <>
            <div className="h-px bg-[var(--win-stroke-divider)]" />
            <p className="text-[13px] leading-relaxed text-[var(--text-primary)] whitespace-pre-wrap select-text">
              {summaryText}
            </p>
          </>
        )}

        {webAttachments.length > 0 && (
          <div className="flex flex-col gap-2 pt-1 border-t border-[var(--win-stroke-divider)]">
            <div className="flex items-center justify-between gap-2">
              <span className="text-[12px] font-semibold text-[var(--text-secondary)]">
                网页内发现 {webAttachments.length} 个媒体资源
              </span>
              {webAttachments.length > 1 && (
                <Button
                  variant="subtle"
                  size="xs"
                  onClick={() =>
                    void useLibraryStore
                      .getState()
                      .batchExtractLinkMedia([active.id], useCoordinatorStore.getState().destination)
                      .then((report) => {
                        const merged = report.extractedAssets.filter((a) => a.id === active.id).length;
                        const standalone = report.extractedAssets.length - merged;
                        const msg =
                          merged > 0 && standalone > 0
                            ? `已合并本地视频，并提取 ${standalone} 项独立素材`
                            : merged > 0
                              ? '已下载视频并与当前来源网页合并保存'
                              : `已提取 ${standalone} 项网页媒体为独立素材`;
                        pushToast({ message: msg, tone: 'success' });
                      })
                  }
                >
                  全部下载 / 提取
                </Button>
              )}
            </div>
            <div className="flex flex-col gap-1.5">
              {webAttachments.map((att, idx) => {
                const isPrimaryBoundVideo =
                  hasBoundLocalVideo && att.kind === 'video' && idx === firstVideoAttIdx;
                return (
                  <div
                    key={`${att.id}-${idx}`}
                    className="flex items-center justify-between gap-2 px-2.5 py-1.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)]/70 border border-[var(--win-stroke-card)]"
                  >
                    <span className="text-[12px] text-[var(--text-primary)] truncate">
                      {att.kind === 'video' ? '视频' : att.kind === 'gif' ? '动图' : '图片'} #{idx + 1} · {att.url}
                    </span>
                    {isPrimaryBoundVideo ? (
                      <span className="inline-flex items-center gap-1 px-2 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[11px] font-semibold shrink-0">
                        <Checkmark16Regular className="w-3 h-3" />
                        已合并到本地
                      </span>
                    ) : (
                      <Button
                        variant="subtle"
                        size="xs"
                        data-testid={`web-extract-att-${idx}`}
                        disabled={att.kind === 'video' && downloadingWebVideo}
                        onClick={() => {
                          if (att.kind === 'video') {
                            setWebVideoDownloadTarget({ asset: active, attachment: att, index: idx });
                          } else {
                            void handleDownloadWebVideo(att, idx);
                          }
                        }}
                      >
                        {att.kind === 'video' ? '下载并合并到此网页' : '提取为独立素材'}
                      </Button>
                    )}
                  </div>
                );
              })}
            </div>
          </div>
        )}
      </div>
    );
  };

  const renderSwatchCard = (active: AssetRecord) => {
    const hex = (active.dominantColors[0]?.hex ?? '#2A60E0').toUpperCase();
    return (
      <div
        onClick={(e) => e.stopPropagation()}
        className="w-[380px] rounded-[var(--win-radius-dialog)] overflow-hidden bg-[var(--bg-elevated)] border border-[var(--win-stroke-flyout)] shadow-[0_24px_60px_rgba(0,0,0,0.45)] flex flex-col"
      >
        <div className="h-[260px] w-full" style={{ backgroundColor: hex }} />
        <div className="p-5 flex items-center justify-between gap-3">
          <div className="min-w-0">
            <div className="text-[16px] font-semibold text-[var(--text-primary)] truncate">
              {active.title}
            </div>
            <div className="text-[13px] charkle-mono text-[var(--text-secondary)] mt-0.5">
              {hex}
            </div>
          </div>
          <Button
            variant="standard"
            size="xs"
            onClick={() => {
              if (!navigator.clipboard?.writeText) {
                pushToast({ message: '无法写入系统剪贴板', tone: 'error' });
                return;
              }
              void navigator.clipboard
                .writeText(hex)
                .then(() => {
                  pushToast({ message: `已复制色值 ${hex}`, tone: 'success' });
                })
                .catch(() => {
                  pushToast({ message: '无法写入系统剪贴板', tone: 'error' });
                });
            }}
          >
            <Copy16Regular className="w-3.5 h-3.5" />
            复制 HEX
          </Button>
        </div>
      </div>
    );
  };

  const renderMediaStage = (active: AssetRecord) => {
    if (active.richMetadata?.githubRepo) {
      return (
        <div
          onClick={(e) => e.stopPropagation()}
          className="w-full h-full flex items-center justify-center"
        >
          <GitHubRepoViewer asset={active} previewMode={previewMode} />
        </div>
      );
    }
    if (active.richMetadata?.socialPost) {
      return (
        <div
          onClick={(e) => e.stopPropagation()}
          className="w-full h-full flex items-center justify-center"
        >
          <SocialPostViewer asset={active} previewMode={previewMode} />
        </div>
      );
    }
    if (isSwatchAsset) {
      return renderSwatchCard(active);
    }
    if (active.mediaKind === 'webBookmark') {
      return renderWebBookmarkCard(active);
    }
    if (active.mediaKind === 'video') {
      const thumbRev = thumbnailRevisions[active.id] ?? 0;
      const posterVersion =
        thumbRev > 0 ? `${String(active.updatedAt ?? 0)}-${thumbRev}` : active.updatedAt;
      return (
        <QuickLookVideoStage
          key={active.id}
          asset={active}
          src={transport.originalUrl(active.id)}
          poster={withQuickLookThumbCacheBust(
            transport.thumbnailUrl(active.id, 'preview1400'),
            posterVersion,
          )}
          previewMode={previewMode}
          videoElRef={localVideoRef}
        />
      );
    }
    if (active.mediaKind === 'audio') {
      return (
        <div onClick={(e) => e.stopPropagation()} className="w-full flex justify-center">
          <AudioStudioViewer asset={active} previewMode={previewMode} />
        </div>
      );
    }
    if (active.mediaKind === 'model3D') {
      return (
        <div
          onClick={(e) => e.stopPropagation()}
          className="w-full h-full flex items-center justify-center"
        >
          <Model3DViewer asset={active} previewMode={previewMode} />
        </div>
      );
    }
    if (active.mediaKind === 'document') {
      return (
        <div
          onClick={(e) => e.stopPropagation()}
          className="w-full h-full flex items-center justify-center"
        >
          <DocumentVersionStudio
            key={active.richMetadata?.versionStack?.groupID ?? active.id}
            asset={active}
            previewMode={previewMode}
          />
        </div>
      );
    }
    if (isVisualComparing && visualComparePair) {
      return (
        <div
          onClick={(e) => e.stopPropagation()}
          className="w-full h-full flex items-center justify-center"
        >
          <VisualVersionCompare
            siblings={activeVersionSiblings}
            initialBaseId={visualComparePair.baseId}
            initialTargetId={visualComparePair.targetId}
            onExitCompare={() => setVisualComparePair(null)}
          />
        </div>
      );
    }
    return (
      <ImageStageViewer
        asset={active}
        previewMode={previewMode}
        zoom={zoom}
        onZoomChange={(next) => {
          setLongStripMode(false);
          setZoom(next);
        }}
        maxZoomLimit={maxZoomLimit}
        rotationDegrees={rotationDegrees}
        flipHorizontal={flipHorizontal}
        flipVertical={flipVertical}
        longStripMode={longStripMode}
        pausedAnim={pausedAnim}
        onToggleAnimPauseReady={(fn) => {
          freezeAnimRef.current = fn;
        }}
      />
    );
  };

  const hasBottomHud = Boolean(
    asset &&
      (supportsVisualTransform ||
        (asset.mediaKind === 'video' && !asset.richMetadata?.socialPost) ||
        !effectiveInspectorOpen),
  );

  const assetKindLabel = asset
    ? asset.richMetadata?.socialPost?.platform === 'xiaohongshu'
      ? '小红书笔记'
      : asset.richMetadata?.socialPost?.platform === 'douyin'
        ? '抖音作品'
        : asset.richMetadata?.socialPost?.platform === 'bilibili'
          ? 'Bilibili'
          : asset.richMetadata?.socialPost?.platform === 'youtube'
            ? 'YouTube'
            : asset.richMetadata?.socialPost?.platform === 'pixiv'
              ? 'Pixiv'
              : asset.richMetadata?.socialPost?.platform === 'x'
                ? 'X'
                : asset.richMetadata?.socialPost?.platform === 'threads'
                  ? 'Threads'
                  : asset.richMetadata?.socialPost?.platform === 'bluesky'
                    ? 'Bluesky'
                    : asset.richMetadata?.socialPost?.platform === 'instagram'
                      ? 'Instagram'
                      : asset.richMetadata?.githubRepo
                        ? 'GitHub 仓库'
                        : asset.mediaKind === 'document'
                          ? documentFormatLabel(asset) || mediaKindLabel(asset.mediaKind)
                          : mediaKindLabel(asset.mediaKind)
    : '';

  return createPortal(
    <AnimatePresence>
      {asset && (
        <m.div
          key="quicklook-session"
          role="dialog"
          aria-modal="true"
          aria-label={`快速预览：${asset.title}`}
          data-testid="quicklook-overlay"
          data-preview-mode={previewMode}
          initial={{ opacity: 0 }}
          animate={{ opacity: 1, transition: WIN_TRANSITION_FAST }}
          exit={{ opacity: 0, transition: WIN_TRANSITION_EXIT }}
          className="fixed inset-0 z-[130] flex flex-col overflow-hidden"
        >
          {/* Full-Width 40px Native Windows Titlebar (draggable, double-click maximize, Win11 caption controls) */}
          <header
            ref={titlebarRef}
            data-testid="quicklook-titlebar"
            data-tauri-drag-region
            onClick={(e) => e.stopPropagation()}
            onDoubleClick={(e) => {
              if (
                (e.target as HTMLElement).closest(
                  'button, input, [data-tauri-drag-region="false"]',
                )
              ) {
                return;
              }
              void toggleWindowMaximizeWithSync();
            }}
            className="h-[40px] shrink-0 flex items-center justify-between gap-2 pl-2 pr-0 bg-[var(--win-workspace-top)] border-b border-[var(--win-stroke-divider)] text-[var(--text-primary)] select-none z-20"
          >
            {/* Left: Back to Gallery + Draggable Asset Context */}
            <div
              data-tauri-drag-region
              className="flex-1 min-w-0 h-full flex items-center gap-2 pr-2"
            >
              <Tooltip content="返回画廊" shortcut="Space / Esc" side="bottom">
                <button
                  type="button"
                  data-testid="quicklook-close-btn"
                  data-tauri-drag-region="false"
                  aria-label="关闭快速预览"
                  onClick={closeQuickLook}
                  className="charkle-pressable h-[28px] px-2 rounded-[var(--win-radius-control)] inline-flex items-center gap-1.5 text-[12.5px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] shrink-0 cursor-pointer focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]"
                >
                  <ArrowLeft16Regular className="w-3.5 h-3.5 shrink-0" />
                  <span>返回</span>
                </button>
              </Tooltip>

              <span
                aria-hidden="true"
                data-tauri-drag-region
                className="w-px h-3.5 bg-[var(--win-stroke-divider)] shrink-0"
              />

              <div
                data-tauri-drag-region
                className="flex items-center gap-2 min-w-0 flex-1 h-full"
              >
                {asset.richMetadata?.socialPost?.platform === 'xiaohongshu' && (
                  <span
                    data-tauri-drag-region
                    className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[#FF2442] text-white text-[10.5px] font-semibold shrink-0 leading-none"
                  >
                    小红书
                  </span>
                )}
                {asset.richMetadata?.socialPost?.platform === 'douyin' && (
                  <span
                    data-tauri-drag-region
                    className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[#161823] border border-white/18 text-white text-[10.5px] font-semibold shrink-0 leading-none"
                  >
                    抖音
                  </span>
                )}
                <Tooltip content={asset.title} side="bottom">
                  <h2
                    data-tauri-drag-region
                    className="text-[13px] font-semibold text-[var(--text-primary)] truncate min-w-0"
                  >
                    {asset.title}
                  </h2>
                </Tooltip>
                {activeVersionSiblings.length >= 2 && (
                  <span
                    data-testid="quicklook-titlebar-version-badge"
                    data-tauri-drag-region
                    className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[10.5px] font-semibold charkle-tabular shrink-0 leading-none"
                  >
                    v
                    {asset.richMetadata?.versionStack?.versionNumber ??
                      (activeVersionSiblings.findIndex((s) => s.id === asset.id) + 1 || 1)}
                    /{activeVersionSiblings.length}
                  </span>
                )}
                <span
                  data-tauri-drag-region
                  className="text-[11.5px] charkle-mono text-[var(--text-tertiary)] charkle-tabular shrink-0 max-w-[320px] truncate"
                >
                  {(() => {
                    const matchedPlayback =
                      activeVideoPlayback?.assetId === asset.id ? activeVideoPlayback : null;
                    const liveW = matchedPlayback?.metadata.width;
                    const liveH = matchedPlayback?.metadata.height;
                    const storedW = asset.richMetadata?.videoMetadata?.width;
                    const storedH = asset.richMetadata?.videoMetadata?.height;
                    const dimText =
                      liveW && liveH && liveW > 0 && liveH > 0
                        ? `${liveW} × ${liveH}`
                        : storedW && storedH && storedW > 0 && storedH > 0
                          ? `${storedW} × ${storedH}`
                          : hasAssetPixelDimensions(asset)
                            ? `${asset.pixelWidth} × ${asset.pixelHeight}`
                            : null;
                    const formatTag =
                      matchedPlayback?.metadata.containerFormat ??
                      asset.richMetadata?.videoMetadata?.containerFormat ??
                      null;
                    return [
                      dimText,
                      formatTag,
                      assetKindLabel,
                      canStep ? `${activeIndex + 1} / ${assets.length}` : null,
                    ]
                      .filter(Boolean)
                      .join(' · ');
                  })()}
                </span>
                <div data-tauri-drag-region className="flex-1 min-w-[24px] h-full" />
              </div>
            </div>

            {/* Right: Cinema Indicator + Inspector Toggle + Native Win11 Caption Controls */}
            <div data-tauri-drag-region="false" className="flex items-center h-full shrink-0">
              <div
                data-tauri-drag-region="false"
                className="flex items-center gap-1 pr-1.5 shrink-0"
              >
                {previewMode === 'cinema' && (
                  <span
                    data-testid="quicklook-cinema-badge"
                    className="h-[24px] px-2 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] border border-[var(--win-stroke-control)] inline-flex items-center gap-1.5 text-[11.5px] font-semibold text-[var(--accent)] select-none"
                  >
                    <span className="w-1.5 h-1.5 rounded-full bg-[var(--accent)]" />
                    <span>影院模式</span>
                  </span>
                )}

                <Tooltip
                  content={
                    effectiveInspectorOpen
                      ? '隐藏右侧详情栏并进入影院模式'
                      : '展开右侧详情栏，占满左侧预览'
                  }
                  shortcut="Ctrl+I"
                  side="bottom"
                >
                  <button
                    type="button"
                    data-testid="quicklook-toggle-inspector-btn"
                    data-tauri-drag-region="false"
                    aria-pressed={effectiveInspectorOpen}
                    onClick={handleToggleQuickLookHideBar}
                    aria-label={effectiveInspectorOpen ? '隐藏右侧详情栏' : '显示右侧详情栏'}
                    className={[
                      'charkle-pressable h-[30px] w-[30px] shrink-0 inline-flex items-center justify-center rounded-[var(--win-radius-control)] cursor-pointer',
                      'focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]',
                      effectiveInspectorOpen
                        ? 'text-[var(--accent)] bg-[var(--win-subtle-active)]'
                        : 'text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)]',
                    ].join(' ')}
                  >
                    {effectiveInspectorOpen ? (
                      <PanelRight20Filled className="w-4 h-4" />
                    ) : (
                      <PanelRight20Regular className="w-4 h-4" />
                    )}
                  </button>
                </Tooltip>
              </div>

              <span
                aria-hidden="true"
                className="w-px h-3.5 bg-[var(--win-stroke-divider)] mr-0.5 shrink-0"
              />

              <WindowCaptionControls
                observeRef={titlebarRef}
                syncKey={`${effectiveInspectorOpen}:${effectiveInspectorWidth}`}
                testIdPrefix="quicklook-window"
              />
            </div>
          </header>

          {/* Body Split Below 40px Windows Titlebar: Hero Ambient Media Stage + Synchronized Right Inspector */}
          <div className="flex-1 min-h-0 flex overflow-hidden">
            {/* Left Hero Ambient Stage (Smoke scrim + subtle radial ambient tint, pure composited layer) */}
            <div
              onPointerDown={(e) => {
                const insideMedia =
                  e.target instanceof Element &&
                  Boolean(
                    e.target.closest(
                      'video, audio, iframe, button, input, textarea, select, [role="slider"], [data-charkle-video-player="true"], [data-testid="quicklook-local-video-stage"], [data-testid="quicklook-bound-local-video-stage"], [data-testid="video-bookmark-stage"], [data-testid="social-post-viewer"]',
                    ),
                  );
                pointerDownInMediaRef.current = insideMedia;
                if (insideMedia && typeof window !== 'undefined') {
                  window.addEventListener(
                    'pointerup',
                    () => {
                      window.setTimeout(() => {
                        pointerDownInMediaRef.current = false;
                      }, 0);
                    },
                    { once: true },
                  );
                }
              }}
              onMouseDown={(e) => {
                const insideMedia =
                  e.target instanceof Element &&
                  Boolean(
                    e.target.closest(
                      'video, audio, iframe, button, input, textarea, select, [role="slider"], [data-charkle-video-player="true"], [data-testid="quicklook-local-video-stage"], [data-testid="quicklook-bound-local-video-stage"], [data-testid="video-bookmark-stage"], [data-testid="social-post-viewer"]',
                    ),
                  );
                pointerDownInMediaRef.current = insideMedia;
                if (insideMedia && typeof window !== 'undefined') {
                  window.addEventListener(
                    'mouseup',
                    () => {
                      window.setTimeout(() => {
                        pointerDownInMediaRef.current = false;
                      }, 0);
                    },
                    { once: true },
                  );
                }
              }}
              onClick={() => {
                if (pointerDownInMediaRef.current) {
                  pointerDownInMediaRef.current = false;
                  return;
                }
                const inFullscreen = Boolean(
                  document.fullscreenElement ??
                    (document as Document & { webkitFullscreenElement?: Element | null })
                      .webkitFullscreenElement,
                );
                if (inFullscreen) {
                  return;
                }
                closeQuickLook();
              }}
              style={{
                backgroundColor:
                  previewMode === 'cinema'
                    ? 'rgba(6, 7, 10, 0.94)'
                    : isDark
                      ? 'rgba(10, 11, 14, 0.86)'
                      : 'rgba(18, 20, 24, 0.78)',
                ...computeAmbientTintStyle(asset.dominantColors[0]?.hex, true, 'quicklook'),
              }}
              className="win-smoke-scrim relative flex-1 min-w-0 h-full flex flex-col"
            >
              {/* Center Media Stage with Shared-Element FLIP Connected Animation */}
              <div
                className={[
                  'relative flex-1 min-h-0 flex items-center justify-center overflow-hidden',
                  previewMode === 'cinema'
                    ? canStep
                      ? hasBottomHud
                        ? 'px-12 pt-2.5 pb-1'
                        : 'px-12 py-3'
                      : hasBottomHud
                        ? 'px-4 pt-2.5 pb-1'
                        : 'px-4 py-3'
                    : canStep
                      ? hasBottomHud
                        ? 'px-12 pt-3 pb-1'
                        : 'px-12 py-3.5'
                      : hasBottomHud
                        ? 'px-5 pt-3 pb-1'
                        : 'px-5 py-3.5',
                ].join(' ')}
              >
              <m.div
                data-testid="quicklook-flip-stage"
                variants={stageVariants}
                initial="enter"
                animate="center"
                exit="exit"
                className="w-full h-full flex items-center justify-center will-change-transform"
              >
                {renderMediaStage(asset)}
              </m.div>

              {canStep && (
                <>
                  <Tooltip content="上一项素材" shortcut="←">
                    <button
                      type="button"
                      aria-label="上一项素材"
                      onClick={(e) => {
                        e.stopPropagation();
                        stepPlaylist(-1);
                      }}
                      className="charkle-pressable win-acrylic-dark absolute left-2.5 top-1/2 -translate-y-1/2 z-20 h-9 w-9 rounded-[var(--win-radius-overlay)] inline-flex items-center justify-center text-white/88 hover:text-white cursor-pointer"
                    >
                      <ChevronLeft20Regular className="w-5 h-5" />
                    </button>
                  </Tooltip>

                  <Tooltip content="下一项素材" shortcut="→">
                    <button
                      type="button"
                      aria-label="下一项素材"
                      onClick={(e) => {
                        e.stopPropagation();
                        stepPlaylist(1);
                      }}
                      className="charkle-pressable win-acrylic-dark absolute right-2.5 top-1/2 -translate-y-1/2 z-20 h-9 w-9 rounded-[var(--win-radius-overlay)] inline-flex items-center justify-center text-white/88 hover:text-white cursor-pointer"
                    >
                      <ChevronRight20Regular className="w-5 h-5" />
                    </button>
                  </Tooltip>
                </>
              )}
            </div>

            {/* Floating Fluent 2 Dark Acrylic Bottom HUD:
                - When Right Inspector is open: ONLY stage media viewing controls (hidden completely if none apply)
                - In Cinema Mode (!effectiveInspectorOpen): supplements minimal high-frequency actions (Stars + Moodboard + ···) */}
            {hasBottomHud && (
              <div
                onClick={(e) => e.stopPropagation()}
                data-testid="quicklook-bottom-hud"
                className={[
                  'shrink-0 flex justify-center z-20 px-4',
                  previewMode === 'cinema' ? 'pb-3 pt-1' : 'pb-3.5 pt-1.5',
                ].join(' ')}
              >
                <div className="win-acrylic-dark rounded-[var(--win-radius-overlay)] px-2.5 py-1.5 flex items-center gap-1.5 flex-wrap justify-center">
                  {supportsVisualTransform && (
                    <>
                      {isTallStrip && (
                        <>
                          <Tooltip content="切换长图滚动 / 适应窗口" side="top">
                            <button
                              type="button"
                              onClick={() => {
                                setLongStripMode((v) => !v);
                                setZoom(1);
                              }}
                              className={[
                                'charkle-pressable h-7 px-2.5 rounded-[var(--win-radius-control)] inline-flex items-center gap-1.5 text-[11.5px] font-medium cursor-pointer',
                                longStripMode
                                  ? 'bg-[var(--accent)] text-[var(--accent-text)]'
                                  : 'bg-white/10 text-white/90 hover:bg-white/16',
                              ].join(' ')}
                            >
                              {longStripMode ? (
                                <DocumentBulletList16Regular className="w-3.5 h-3.5" />
                              ) : (
                                <ScaleFit16Regular className="w-3.5 h-3.5" />
                              )}
                              <span>{longStripMode ? '长图滚动' : '适应窗口'}</span>
                            </button>
                          </Tooltip>
                          <span className="w-px h-4 bg-white/15" />
                        </>
                      )}

                      <div className="flex items-center gap-0.5">
                        <Tooltip content="缩小" shortcut="-" side="top">
                          <button
                            type="button"
                            aria-label="缩小"
                            onClick={() => {
                              setLongStripMode(false);
                              setZoom((z) => Math.max(0.5, Number((z * 0.8).toFixed(2))));
                            }}
                            className="charkle-pressable w-7 h-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-white/88 hover:bg-white/12 cursor-pointer"
                          >
                            <ZoomOut16Regular className="w-4 h-4" />
                          </button>
                        </Tooltip>
                        <span className="min-w-[42px] text-center text-[11.5px] charkle-mono font-semibold text-white/90 charkle-tabular">
                          {Math.round(zoom * 100)}%
                        </span>
                        <Tooltip content="放大" shortcut="+" side="top">
                          <button
                            type="button"
                            aria-label="放大"
                            onClick={() => {
                              setLongStripMode(false);
                              setZoom((z) => Math.min(maxZoomLimit, Number((z * 1.25).toFixed(2))));
                            }}
                            className="charkle-pressable w-7 h-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-white/88 hover:bg-white/12 cursor-pointer"
                          >
                            <ZoomIn16Regular className="w-4 h-4" />
                          </button>
                        </Tooltip>
                        <Tooltip content="重置缩放与变换" shortcut="0" side="top">
                          <button
                            type="button"
                            aria-label="重置缩放与变换"
                            onClick={() => resetTransforms(true)}
                            className="charkle-pressable h-7 px-1.5 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[11px] charkle-mono text-white/80 hover:bg-white/12 cursor-pointer"
                          >
                            1:1
                          </button>
                        </Tooltip>
                      </div>

                      <span className="w-px h-4 bg-white/15" />

                      <div className="flex items-center gap-0.5">
                        <Tooltip content="逆时针旋转 90°" shortcut="Shift+R" side="top">
                          <button
                            type="button"
                            aria-label="逆时针旋转"
                            onClick={() => rotateBy(-90)}
                            className="charkle-pressable w-7 h-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-white/88 hover:bg-white/12 cursor-pointer"
                          >
                            <ArrowCounterclockwise16Regular className="w-4 h-4" />
                          </button>
                        </Tooltip>
                        <Tooltip content="顺时针旋转 90°" shortcut="R" side="top">
                          <button
                            type="button"
                            aria-label="顺时针旋转"
                            onClick={() => rotateBy(90)}
                            className="charkle-pressable w-7 h-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-white/88 hover:bg-white/12 cursor-pointer"
                          >
                            <ArrowClockwise16Regular className="w-4 h-4" />
                          </button>
                        </Tooltip>
                        <Tooltip content="水平翻转" shortcut="Shift+H" side="top">
                          <button
                            type="button"
                            aria-label="水平翻转"
                            onClick={() => {
                              setLongStripMode(false);
                              setFlipHorizontal((v) => !v);
                            }}
                            className={[
                              'charkle-pressable w-7 h-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer',
                              flipHorizontal
                                ? 'bg-[var(--accent)] text-[var(--accent-text)]'
                                : 'text-white/88 hover:bg-white/12',
                            ].join(' ')}
                          >
                            <FlipHorizontal16Regular className="w-4 h-4" />
                          </button>
                        </Tooltip>
                        <Tooltip content="上下翻转" shortcut="Shift+V" side="top">
                          <button
                            type="button"
                            aria-label="上下翻转"
                            onClick={() => {
                              setLongStripMode(false);
                              setFlipVertical((v) => !v);
                            }}
                            className={[
                              'charkle-pressable w-7 h-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer',
                              flipVertical
                                ? 'bg-[var(--accent)] text-[var(--accent-text)]'
                                : 'text-white/88 hover:bg-white/12',
                            ].join(' ')}
                          >
                            <FlipVertical16Regular className="w-4 h-4" />
                          </button>
                        </Tooltip>
                        {hasActiveTransform && (
                          <Tooltip content="还原旋转与翻转" side="top">
                            <button
                              type="button"
                              onClick={() => resetTransforms(false)}
                              className="charkle-pressable ml-0.5 h-6 px-2 rounded-[var(--win-radius-control)] bg-[var(--accent)] text-[var(--accent-text)] text-[11px] charkle-mono inline-flex items-center gap-1 cursor-pointer"
                            >
                              {normalizedRot !== 0 && <span>{normalizedRot}°</span>}
                              <ArrowCounterclockwise16Regular className="w-3 h-3" />
                            </button>
                          </Tooltip>
                        )}
                      </div>

                      {asset.mediaKind === 'animatedImage' && (
                        <>
                          <span className="w-px h-4 bg-white/15" />
                          <button
                            type="button"
                            onClick={() => {
                              if (!pausedAnim) freezeAnimRef.current?.();
                              setPausedAnim((v) => !v);
                            }}
                            className="charkle-pressable h-7 px-2.5 rounded-[var(--win-radius-control)] bg-white/10 hover:bg-white/18 text-white text-[11.5px] inline-flex items-center gap-1 cursor-pointer"
                          >
                            {pausedAnim ? (
                              <Play16Filled className="w-3.5 h-3.5" />
                            ) : (
                              <Pause16Regular className="w-3.5 h-3.5" />
                            )}
                            <span>{pausedAnim ? '播放' : '暂停'}</span>
                          </button>
                        </>
                      )}
                    </>
                  )}

                  {asset.mediaKind === 'video' && !asset.richMetadata?.socialPost && (
                    <Tooltip content="将当前播放画面设为素材封面" side="top">
                      <button
                        type="button"
                        data-testid="quicklook-set-cover-frame-btn"
                        disabled={isCapturingCoverFrame}
                        onClick={() => {
                        if (isCapturingCoverFrame) return;
                        setIsCapturingCoverFrame(true);
                        void (async () => {
                          try {
                            const captured = captureVideoElementFrameJpeg(localVideoRef.current);
                            if (captured) {
                              await updateAssetCoverImage(
                                asset.id,
                                captured.imageBase64,
                                captured.timestampSeconds,
                              );
                            } else {
                              pushToast({
                                message: '视频尚未就绪，请稍后再截取封面',
                                tone: 'info',
                              });
                            }
                          } finally {
                            setIsCapturingCoverFrame(false);
                          }
                        })();
                      }}
                      className="charkle-pressable h-7 px-2.5 rounded-full bg-white/14 hover:bg-white/22 text-white text-[11.5px] font-semibold inline-flex items-center gap-1.5 disabled:opacity-55 cursor-pointer"
                    >
                      <Camera16Regular className="w-3.5 h-3.5" />
                      <span>{isCapturingCoverFrame ? '截取中…' : '设当前帧为封面'}</span>
                    </button>
                    </Tooltip>
                  )}

                  {!effectiveInspectorOpen && (
                    <>
                      {(supportsVisualTransform ||
                        (asset.mediaKind === 'video' && !asset.richMetadata?.socialPost)) && (
                        <span className="w-px h-4 bg-white/15" />
                      )}

                      {/* Cinema Mode High-Frequency Actions: 5-Star Rating + Moodboard + ··· */}
                      <div className="flex items-center gap-0.5">
                        {[1, 2, 3, 4, 5].map((star) => {
                          const filled = asset.rating >= star;
                          const isPeak = asset.rating === star;
                          return (
                            <button
                              key={star}
                              type="button"
                              aria-label={`评为 ${star} 星`}
                              onClick={() =>
                                void updateAssets(
                                  { assetIDs: [asset.id], rating: asset.rating === star ? 0 : star },
                                  destination,
                                )
                              }
                              className={[
                                'charkle-pressable w-6 h-6 rounded-[var(--win-radius-control)] inline-flex items-center justify-center hover:bg-white/10 cursor-pointer',
                                filled ? 'text-[#F2C14E]' : 'text-white/45 hover:text-white/85',
                                isPeak ? 'charkle-micro-pop' : '',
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

                      <span className="w-px h-4 bg-white/15" />

                      {asset.isTrashed ? (
                        <>
                          <button
                            type="button"
                            onClick={() => {
                              const id = asset.id;
                              void updateAssets({ assetIDs: [id], isTrashed: false }, destination).then(
                                () => pushToast({ message: '已放回原处', tone: 'success' }),
                              );
                            }}
                            className="charkle-pressable h-7 px-2.5 rounded-[var(--win-radius-control)] hover:bg-white/12 text-white text-[12px] font-medium inline-flex items-center gap-1.5 cursor-pointer"
                          >
                            <ArrowUndo16Regular className="w-3.5 h-3.5" />
                            放回原处
                          </button>
                          <button
                            type="button"
                            onClick={() => setConfirmDeleteOpen(true)}
                            className="charkle-pressable h-7 px-2.5 rounded-[var(--win-radius-control)] hover:bg-red-500/20 text-[#FF6B6B] text-[12px] font-medium inline-flex items-center gap-1.5 cursor-pointer"
                          >
                            <Delete16Regular className="w-3.5 h-3.5" />
                            彻底删除
                          </button>
                        </>
                      ) : (
                        <>
                          <button
                            ref={boardBtnRef}
                            type="button"
                            aria-label="加入情绪板"
                            onClick={() => setBoardMenuOpen((v) => !v)}
                            className="charkle-pressable h-7 px-2 rounded-[var(--win-radius-control)] inline-flex items-center gap-1 text-[11.5px] font-medium text-white/88 hover:bg-white/12 cursor-pointer"
                          >
                            <Board16Regular className="w-3.5 h-3.5" />
                            <span>加入情绪板</span>
                          </button>

                          <Tooltip content="更多操作" side="top">
                            <span className="inline-flex shrink-0">
                              <DropdownMenu
                                side="top"
                                align="end"
                                trigger={
                                  <button
                                    type="button"
                                    data-testid="quicklook-cinema-more-btn"
                                    aria-label="更多文件操作"
                                    className="charkle-pressable w-7 h-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-white/85 hover:bg-white/12 cursor-pointer"
                                  >
                                    <MoreHorizontal16Regular className="w-4 h-4" />
                                  </button>
                                }
                              >
                            <MenuItem
                              checked={asset.pinnedOffline}
                              onSelect={() => {
                                const nextPinned = !asset.pinnedOffline;
                                void updateAssets(
                                  { assetIDs: [asset.id], pinnedOffline: nextPinned },
                                  destination,
                                ).then(() =>
                                  pushToast({
                                    message: nextPinned
                                      ? '已设为始终保留在本地'
                                      : '已切换为按需管理空间',
                                    tone: 'info',
                                  }),
                                );
                              }}
                            >
                              始终保留离线
                            </MenuItem>
                            <MenuItem
                              icon={<Copy16Regular className="w-4 h-4" />}
                              shortcut="Ctrl+C"
                              onSelect={() =>
                                void transport
                                  .copyAssetsToClipboard([asset.id])
                                  .then(() => pushToast({ message: '已拷贝到剪贴板', tone: 'success' }))
                                  .catch((err) =>
                                    pushToast({
                                      message: err instanceof Error ? err.message : '无法拷贝文件',
                                      tone: 'error',
                                    }),
                                  )
                              }
                            >
                              拷贝文件
                            </MenuItem>
                            <MenuItem
                              icon={<FolderOpen16Regular className="w-4 h-4" />}
                              onSelect={() =>
                                void transport.revealInExplorer(asset.id).catch(() => {
                                  pushToast({ message: '无法定位本地文件', tone: 'error' });
                                })
                              }
                            >
                              在资源管理器中显示
                            </MenuItem>
                            {asset.sourceURL && (
                              <MenuItem
                                icon={<Open16Regular className="w-4 h-4" />}
                                onSelect={() =>
                                  void transport.openExternalUrl(asset.sourceURL!).catch(() => {
                                    pushToast({
                                      message: '无法在默认浏览器中打开链接',
                                      tone: 'error',
                                    });
                                  })
                                }
                              >
                                打开来源网页
                              </MenuItem>
                            )}
                            <MenuSeparator />
                            <MenuItem
                              tone="danger"
                              icon={<Delete16Regular className="w-4 h-4" />}
                              shortcut="Del"
                              onSelect={() => {
                                const id = asset.id;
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
                        </>
                      )}
                    </>
                  )}
                </div>
              </div>
            )}

            {/* Add to Moodboard Popover (z-[170] above Quick Look z-[130]) */}
            <Popover
              open={boardMenuOpen}
              onOpenChange={setBoardMenuOpen}
              anchorEl={boardBtnRef.current}
              placement="top-center"
              className="!z-[170] w-[220px] p-1"
            >
              <div className="flex flex-col gap-0.5 text-[13px] leading-[18px]">
                {boards.length === 0 ? (
                  <div className="px-2.5 py-1.5 text-[12px] text-[var(--text-tertiary)]">
                    暂无情绪板
                  </div>
                ) : (
                  boards.map((b) => (
                    <button
                      key={b.id}
                      type="button"
                      onClick={() => {
                        setBoardMenuOpen(false);
                        void addAssetsToBoard(b.id, [asset.id]);
                      }}
                      className="charkle-pressable w-full min-h-[32px] text-left px-2.5 py-1.5 rounded-[var(--win-radius-control)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] truncate cursor-pointer"
                    >
                      {b.title}
                    </button>
                  ))
                )}
                <div className="my-1 mx-2 h-px bg-[var(--win-stroke-divider)]" />
                <button
                  type="button"
                  onClick={() => {
                    setBoardMenuOpen(false);
                    setSelection([asset.id], asset.id);
                    closeQuickLook();
                    openMoodboardGenerator('seedAssets');
                  }}
                  className="charkle-pressable w-full min-h-[32px] text-left px-2.5 py-1.5 rounded-[var(--win-radius-control)] text-[var(--accent)] font-medium hover:bg-[var(--accent-soft)] cursor-pointer"
                >
                  以此图快速生成新情绪板…
                </button>
              </div>
            </Popover>
          </div>

          {/* Synchronized Full-Height Draggable Right Inspector (hidden in Cinema Mode) */}
          {effectiveInspectorOpen && (
            <PaneResizeDivider
              mode="inspector"
              currentWidth={effectiveInspectorWidth}
              minWidth={MIN_INSPECTOR_WIDTH}
              maxWidth={MAX_INSPECTOR_WIDTH}
              defaultWidth={DEFAULT_INSPECTOR_WIDTH}
              label="调整预览检查器宽度"
              testId="quicklook-inspector-resize-divider"
              onResizeStart={() => setResizingPane('inspector')}
              onResize={(next) => {
                setInspectorWidth(clampInspectorWidth(next, windowWidth, 0));
              }}
              onResizeEnd={(finalWidth) => {
                setResizingPane(null);
                commitInspectorWidth(clampInspectorWidth(finalWidth, windowWidth, 0));
              }}
              onReset={resetInspectorWidth}
            />
          )}

          <div
            aria-hidden={!effectiveInspectorOpen}
            data-testid="quicklook-inspector-slot"
            style={{ width: effectiveInspectorOpen ? effectiveInspectorWidth : 0 }}
            className={[
              'charkle-drawer-slot shrink-0 min-h-0 h-full overflow-hidden flex justify-start',
              effectiveInspectorOpen ? '' : 'pointer-events-none',
            ].join(' ')}
          >
            <div
              className="win-drawer-content h-full shrink-0"
              style={{
                width: effectiveInspectorWidth,
                opacity: effectiveInspectorOpen ? 1 : 0,
                transform: effectiveInspectorOpen ? 'translateX(0)' : 'translateX(16px)',
                transition: isResizingPane === 'inspector' ? 'none' : undefined,
              }}
            >
              <InspectorView
                pinnedAsset={asset}
                active={effectiveInspectorOpen}
                isQuickLookHosted
                onRequestCloseQuickLook={closeQuickLook}
              />
            </div>
          </div>
          </div>

          {/* Permanent Delete Confirm Dialog at z-[180] (above Quick Look z-[130]) */}
          {confirmDeleteOpen && (
            <div
              role="dialog"
              aria-modal="true"
              aria-label="彻底删除此素材"
              data-quicklook-delete-open="true"
              onMouseDown={(e) => e.stopPropagation()}
              onPointerDown={(e) => e.stopPropagation()}
              onClick={(e) => e.stopPropagation()}
              className="fixed inset-0 z-[180] flex items-center justify-center p-4"
            >
              <div
                className="win-smoke-scrim fixed inset-0"
                onClick={() => setConfirmDeleteOpen(false)}
              />
              <div className="win-dialog-popup relative z-10 w-full max-w-[380px] rounded-[var(--win-radius-dialog)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-flyout)] shadow-[var(--shadow-modal)] overflow-hidden flex flex-col">
                <div className="p-5 flex flex-col gap-2">
                  <div className="text-[16px] font-semibold text-[var(--text-primary)]">
                    彻底删除此素材？
                  </div>
                  <p className="text-[13px] text-[var(--text-secondary)]">彻底删除后将无法恢复。</p>
                </div>
                <div className="px-5 py-3.5 bg-[var(--bg-subtle)]/55 border-t border-[var(--win-stroke-divider)] flex items-center justify-end gap-2">
                  <Button
                    variant="standard"
                    size="sm"
                    onClick={() => setConfirmDeleteOpen(false)}
                  >
                    取消
                  </Button>
                  <Button
                    variant="danger"
                    size="sm"
                    onClick={async () => {
                      const id = asset.id;
                      setConfirmDeleteOpen(false);
                      await permanentlyDeleteAssets([id], destination);
                    }}
                  >
                    彻底删除
                  </Button>
                </div>
              </div>
            </div>
          )}

          <VideoDownloadModal
            open={webVideoDownloadTarget !== null}
            asset={webVideoDownloadTarget?.asset ?? null}
            attachment={webVideoDownloadTarget?.attachment ?? null}
            attachmentIndex={webVideoDownloadTarget?.index ?? 0}
            mode="web"
            onClose={() => setWebVideoDownloadTarget(null)}
            onDownloaded={(result, chosenOption) => {
              const qualityNote = chosenOption ? `（${chosenOption.label}）` : '';
              if (webVideoDownloadTarget && result.id === webVideoDownloadTarget.asset.id) {
                setWebLocalVideoFailed(false);
                setWebPlayerRemountNonce((n) => n + 1);
                pushToast({
                  message: `已下载视频并与当前来源网页合并保存${qualityNote}`,
                  tone: 'success',
                });
              } else {
                pushToast({
                  message: `已提取「${result.title}」为独立素材${qualityNote}`,
                  tone: 'success',
                });
              }
            }}
          />
        </m.div>
      )}
    </AnimatePresence>,
    document.body,
  );
};
