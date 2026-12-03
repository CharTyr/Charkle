import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  Camera16Regular,
  Globe16Regular,
  Open16Regular,
  Play16Filled,
  VideoOff24Regular,
} from '@fluentui/react-icons';
import { getTransport, isTauriRuntime } from '../../api/transport';
import { Tooltip, isAllowedVideoEmbedUrl } from '../../design-system';
import { useCoordinatorStore } from '../../stores';
import {
  loadPreferredStreamQuality,
  mergeVideoTechnicalMetadata,
  type QuickLookPreviewMode,
  type VideoAuthPlatform,
  type VideoClipAnnotation,
  type VideoDirectStream,
  type VideoStreamPlaybackPlan,
  type VideoTechnicalMetadata,
} from '../../types/domain';
import { CharkleVideoPlayer, VideoPlayerLoginWaitBanner } from './CharkleVideoPlayer';
import {
  buildDashMpdXml,
  extractStreamReferer,
  inferStreamUaPreset,
  pickPreferredTrackIndex,
  supportsMediaSourceExtensions,
} from './dashMpdBuilder';

export interface CapturedVideoFrame {
  imageBase64: string;
  timestampSeconds: number | null;
}

/**
 * Captures the currently decoded frame from an HTML5 `<video>` element onto an offscreen canvas
 * and encodes a bounded JPEG (max 1600px side) without triggering any network download.
 */
export function captureVideoElementFrameJpeg(
  video: HTMLVideoElement | null,
): CapturedVideoFrame | null {
  if (!video) return null;
  const vw = video.videoWidth || 0;
  const vh = video.videoHeight || 0;
  if (vw <= 0 || vh <= 0) return null;

  const maxSide = 1600;
  const scale = Math.max(vw, vh) > maxSide ? maxSide / Math.max(vw, vh) : 1;
  const targetW = Math.max(1, Math.round(vw * scale));
  const targetH = Math.max(1, Math.round(vh * scale));

  const canvas = document.createElement('canvas');
  canvas.width = targetW;
  canvas.height = targetH;
  const ctx = canvas.getContext('2d');
  if (!ctx) return null;

  try {
    ctx.drawImage(video, 0, 0, targetW, targetH);
    const dataUrl = canvas.toDataURL('image/jpeg', 0.9);
    if (!dataUrl || !dataUrl.startsWith('data:image/jpeg;base64,')) {
      return null;
    }
    const base64 = dataUrl.slice('data:image/jpeg;base64,'.length);
    if (!base64) return null;
    const ts = Number.isFinite(video.currentTime) ? Math.max(0, video.currentTime) : 0;
    return { imageBase64: base64, timestampSeconds: ts };
  } catch {
    return null;
  } finally {
    canvas.width = 0;
    canvas.height = 0;
  }
}

function supportsNativeHlsPlayback(): boolean {
  if (typeof document === 'undefined') return false;
  try {
    const probe = document.createElement('video');
    if (typeof probe.canPlayType !== 'function') return false;
    return probe.canPlayType('application/vnd.apple.mpegurl') !== '';
  } catch {
    return false;
  }
}

function isPlayableDirectStream(stream: VideoDirectStream, canPlayHls: boolean): boolean {
  if (stream.isHls && !canPlayHls) return false;
  const mime = stream.streamInfo?.mimeType?.toLowerCase() ?? '';
  const container = stream.streamInfo?.containerFormat?.toUpperCase() ?? '';
  if (mime === 'video/x-flv' || container === 'FLV') {
    return false;
  }
  return true;
}

function applyEmbedAutoplayPreference(rawUrl: string, autoPlay: boolean): string {
  try {
    const parsed = new URL(rawUrl);
    const host = parsed.hostname.toLowerCase();
    const isKnownPlayerHost =
      host === 'www.youtube.com' ||
      host === 'youtube.com' ||
      host === 'www.youtube-nocookie.com' ||
      host === 'player.bilibili.com' ||
      host === 'player.vimeo.com' ||
      host === 'geo.dailymotion.com';
    const hasAutoplayParam = parsed.searchParams.has('autoplay');
    if (!isKnownPlayerHost && !hasAutoplayParam) {
      return rawUrl;
    }
    const targetValue = autoPlay ? '1' : '0';
    const hashIdx = rawUrl.indexOf('#');
    const withoutHash = hashIdx >= 0 ? rawUrl.slice(0, hashIdx) : rawUrl;
    const hash = hashIdx >= 0 ? rawUrl.slice(hashIdx) : '';
    const queryIdx = withoutHash.indexOf('?');
    const pathPart = queryIdx >= 0 ? withoutHash.slice(0, queryIdx) : withoutHash;
    const rawQuery = queryIdx >= 0 ? withoutHash.slice(queryIdx + 1) : '';
    const pairs = rawQuery
      ? rawQuery.split('&').filter((part) => {
          if (!part) return false;
          const eq = part.indexOf('=');
          const key = (eq >= 0 ? part.slice(0, eq) : part).toLowerCase();
          return key !== 'autoplay';
        })
      : [];
    pairs.unshift(`autoplay=${targetValue}`);
    return `${pathPart}?${pairs.join('&')}${hash}`;
  } catch {
    return rawUrl;
  }
}

export interface QuickLookBoundLocalVideoViewProps {
  assetId?: string;
  src: string;
  poster?: string;
  testId?: string;
  previewMode?: QuickLookPreviewMode;
  autoPlay?: boolean;
  clipAnnotations?: VideoClipAnnotation[];
  localQualityLabel?: string | null;
  fallbackDurationSeconds?: number | null;
  onRequestRedownloadQuality?: () => void;
  onError?: () => void;
  onSetCoverFrame?: (frame: CapturedVideoFrame) => Promise<void> | void;
  onVideoElementChange?: (video: HTMLVideoElement | null) => void;
}

/**
 * Local offline video player mounted inside a website / social bookmark card once its video has
 * been downloaded and merged directly onto the source bookmark asset. Shares the unified Fluent 2
 * `CharkleVideoPlayer` shell and exact 16:9 stage geometry for zero layout jump.
 */
export const QuickLookBoundLocalVideoView: React.FC<QuickLookBoundLocalVideoViewProps> = ({
  assetId,
  src,
  poster,
  testId = 'bound-local-video-player',
  previewMode = 'fillLeft',
  autoPlay,
  clipAnnotations = [],
  localQualityLabel = null,
  fallbackDurationSeconds = null,
  onRequestRedownloadQuality,
  onError,
  onSetCoverFrame,
  onVideoElementChange,
}) => {
  const autoPlayPref = useCoordinatorStore((s) => s.quickLookPreviewPrefs.autoPlayVideo);
  const effectiveAutoPlay = autoPlay ?? autoPlayPref;
  const videoRef = useRef<HTMLVideoElement | null>(null);
  const onVideoElementChangeRef = useRef(onVideoElementChange);
  onVideoElementChangeRef.current = onVideoElementChange;
  const [capturing, setCapturing] = useState(false);

  const handleVideoElementChange = useCallback((el: HTMLVideoElement | null) => {
    videoRef.current = el;
    onVideoElementChangeRef.current?.(el);
  }, []);

  const handlePlaybackMetadataChange = useCallback(
    (snapshot: { metadata: VideoTechnicalMetadata; streamUrl?: string | null; isPlaying: boolean }) => {
      if (!assetId) return;
      useCoordinatorStore.getState().setActiveVideoPlayback({
        assetId,
        playbackMode: 'boundLocal',
        streamUrl: null,
        isPlaying: snapshot.isPlaying,
        metadata: mergeVideoTechnicalMetadata(snapshot.metadata, {
          durationSeconds: fallbackDurationSeconds,
        }),
      });
    },
    [assetId, fallbackDurationSeconds],
  );

  useEffect(() => {
    if (!assetId) return;
    return () => {
      useCoordinatorStore.getState().clearActiveVideoPlayback(assetId);
    };
  }, [assetId]);

  const handleCapture = async () => {
    if (!onSetCoverFrame || capturing) return;
    setCapturing(true);
    try {
      const captured = captureVideoElementFrameJpeg(videoRef.current);
      if (captured) {
        await onSetCoverFrame(captured);
      } else {
        useCoordinatorStore.getState().pushToast({
          message: '视频画面尚未就绪，请稍后再截取封面',
          tone: 'info',
        });
      }
    } finally {
      setCapturing(false);
    }
  };

  const stageClass = [
    'aspect-video w-full rounded-[var(--win-radius-card)]',
    previewMode === 'cinema'
      ? 'max-h-[calc(100vh-176px)] min-h-[260px] border border-white/10 shadow-[0_24px_64px_rgba(0,0,0,0.6)]'
      : 'max-h-[calc(100vh-248px)] min-h-[240px] border border-[var(--win-stroke-card)]',
  ].join(' ');

  return (
    <CharkleVideoPlayer
      src={src}
      poster={poster}
      videoTestId={testId}
      stageTestId="quicklook-bound-local-video-stage"
      stageClassName={stageClass}
      autoPlay={effectiveAutoPlay}
      enableResilientRetry
      clipAnnotations={clipAnnotations}
      localQualityLabel={localQualityLabel}
      fallbackDurationSeconds={fallbackDurationSeconds}
      onRequestRedownloadQuality={onRequestRedownloadQuality}
      onFatalError={onError}
      onVideoElementChange={handleVideoElementChange}
      onPlaybackMetadataChange={handlePlaybackMetadataChange}
      topRightActions={
        onSetCoverFrame ? (
          <Tooltip content="截取当前播放画面设为封面" side="bottom">
            <button
              type="button"
              data-testid="bound-video-set-cover-btn"
              disabled={capturing}
              onClick={() => void handleCapture()}
              className="win-acrylic-dark charkle-pressable inline-flex items-center gap-1.5 px-2.5 py-1 rounded-full text-[11px] font-semibold text-white hover:brightness-110 disabled:opacity-60 cursor-pointer"
            >
              <Camera16Regular className="w-3.5 h-3.5" />
              <span>{capturing ? '截取中…' : '设当前帧为封面'}</span>
            </button>
          </Tooltip>
        ) : undefined
      }
    />
  );
};

export interface QuickLookStreamingVideoViewProps {
  assetId: string;
  playbackKey: string;
  coverSrc?: string;
  fallbackCoverSrc?: string;
  coverAlt: string;
  durationText?: string | null;
  fallbackDurationSeconds?: number | null;
  watchUrl?: string | null;
  openActionLabel: string;
  previewMode?: QuickLookPreviewMode;
  autoPlay?: boolean;
  clipAnnotations?: VideoClipAnnotation[];
  onOpenExternal?: () => void;
  onSetCoverFrame?: (frame: CapturedVideoFrame) => Promise<void> | void;
  onVideoElementChange?: (video: HTMLVideoElement | null) => void;
  debounceMs?: number;
  /** Optional override for the player buffering/stall watchdog timeout (ms). */
  bufferingTimeoutMs?: number;
}

/**
 * Zero-download inline streaming video player for Quick Look (YouTube, Bilibili, Douyin, Vimeo,
 * Dailymotion, and video-bearing rich webpages):
 * - Debounces playback-plan resolution (~120ms) so fast arrow-key scrubbing skips wasted lookups.
 * - Tier 1: Unified Fluent 2 `CharkleVideoPlayer` powered by:
 *   - Multi-resolution adaptive DASH (`shaka-player` MSE, e.g. Bilibili 1080P/1080P60/4K with
 *     DPAPI cookies + in-player 1-click login unlock, YouTube adaptive DASH),
 *   - Multi-variant HLS `.m3u8` (`shaka-player` MSE via proxy-rewritten playlists),
 *   - Multi-resolution progressive HTTP Range MP4 (`charkle-media://localhost/proxy-video-stream`).
 * - Tier 2: Official embedded `<iframe>` player with `strict-origin-when-cross-origin` Referer
 *   policy and YouTube `origin=https://charkle.app` (prevents Error 153).
 * - Automatically refreshes expired signed CDN URLs once on 403/410 while preserving playhead.
 * - Supports "设当前帧为封面" in BOTH unified `<video>` mode (native 1:1 offscreen canvas) and
 *   `<iframe>` embed mode (WebView2 `CapturePreview` cropped to the player bounding rect).
 * - Releases all media handles immediately on unmount or asset switch (`0%` idle CPU).
 */
export const QuickLookStreamingVideoView: React.FC<QuickLookStreamingVideoViewProps> = ({
  assetId,
  playbackKey,
  coverSrc,
  fallbackCoverSrc,
  coverAlt,
  durationText,
  fallbackDurationSeconds = null,
  watchUrl,
  openActionLabel,
  previewMode = 'fillLeft',
  autoPlay,
  clipAnnotations = [],
  onOpenExternal,
  onSetCoverFrame,
  onVideoElementChange,
  debounceMs = 120,
  bufferingTimeoutMs,
}) => {
  const autoPlayPref = useCoordinatorStore((s) => s.quickLookPreviewPrefs.autoPlayVideo);
  const pushToast = useCoordinatorStore((s) => s.pushToast);
  const effectiveAutoPlay = autoPlay ?? autoPlayPref;

  const [plan, setPlan] = useState<VideoStreamPlaybackPlan | null>(null);
  const [isResolving, setIsResolving] = useState(true);
  const [directStreamIndex, setDirectStreamIndex] = useState(0);
  const [dashFailed, setDashFailed] = useState(false);
  const [useEmbedMode, setUseEmbedMode] = useState(false);
  const [allDirectStreamsFailed, setAllDirectStreamsFailed] = useState(false);
  const [isCapturingCover, setIsCapturingCover] = useState(false);
  const [hideControlsForCapture, setHideControlsForCapture] = useState(false);
  const [coverFailed, setCoverFailed] = useState(false);
  const [useFallbackCover, setUseFallbackCover] = useState(false);
  const [resolveNonce, setResolveNonce] = useState(0);
  const [resumeTimeAfterRefresh, setResumeTimeAfterRefresh] = useState<number | null>(null);
  const [waitingLoginPlatform, setWaitingLoginPlatform] = useState<VideoAuthPlatform | null>(null);
  const [checkingLogin, setCheckingLogin] = useState(false);

  const stageRef = useRef<HTMLDivElement | null>(null);
  const videoRef = useRef<HTMLVideoElement | null>(null);
  const iframeRef = useRef<HTMLIFrameElement | null>(null);
  const onVideoElementChangeRef = useRef(onVideoElementChange);
  onVideoElementChangeRef.current = onVideoElementChange;
  const expiredRefreshCountRef = useRef(0);
  const latestPlaybackKeyRef = useRef<string>(`${assetId}:${playbackKey}`);
  latestPlaybackKeyRef.current = `${assetId}:${playbackKey}`;

  const nativeHlsSupported = useMemo(() => supportsNativeHlsPlayback(), []);
  const mseSupported = useMemo(() => supportsMediaSourceExtensions(), []);
  const canPlayHls = nativeHlsSupported || mseSupported;

  const resolveProxyUrl = useCallback((rawUrl: string, headers: Record<string, string>) => {
    if (!isTauriRuntime()) return rawUrl;
    return getTransport().videoStreamProxyUrl(rawUrl, {
      referer: extractStreamReferer(headers),
      uaPreset: inferStreamUaPreset(headers),
    });
  }, []);

  const canUseDash = useMemo(() => {
    if (dashFailed || !plan?.dashManifest || !mseSupported) return false;
    return Boolean(buildDashMpdXml(plan.dashManifest, resolveProxyUrl));
  }, [dashFailed, plan?.dashManifest, mseSupported, resolveProxyUrl]);

  const playableDirectStreams: VideoDirectStream[] = useMemo(() => {
    if (!plan) return [];
    return plan.directStreams.filter((s) => isPlayableDirectStream(s, canPlayHls));
  }, [plan, canPlayHls]);

  // Reset per-asset state when switching to a different video asset
  useEffect(() => {
    expiredRefreshCountRef.current = 0;
    setResolveNonce(0);
    setResumeTimeAfterRefresh(null);
    setWaitingLoginPlatform(null);
    setCheckingLogin(false);
    setCoverFailed(false);
    setUseFallbackCover(false);
  }, [assetId, playbackKey]);

  // Debounced playback plan resolution (immediate when refreshing after login / URL expiry)
  useEffect(() => {
    let cancelled = false;
    const isRefresh = resolveNonce > 0;
    if (!isRefresh) {
      setPlan(null);
      setIsResolving(true);
    }
    setDirectStreamIndex(0);
    setDashFailed(false);
    setUseEmbedMode(false);
    setAllDirectStreamsFailed(false);
    setIsCapturingCover(false);
    setHideControlsForCapture(false);

    const delay = isRefresh ? 0 : debounceMs;
    const timer = window.setTimeout(() => {
      void getTransport()
        .resolveVideoPlaybackPlan(assetId)
        .then((resolved) => {
          if (cancelled) return;
          setPlan(resolved);

          const hasDash = Boolean(
            resolved.dashManifest &&
              mseSupported &&
              buildDashMpdXml(resolved.dashManifest, resolveProxyUrl),
          );
          const playable = resolved.directStreams.filter((s) =>
            isPlayableDirectStream(s, canPlayHls),
          );

          if (!hasDash && playable.length > 0) {
            const pref = loadPreferredStreamQuality();
            const bestIdx = pickPreferredTrackIndex(
              playable.map((s) => s.height),
              pref,
            );
            setDirectStreamIndex(bestIdx);
          }

          if (!hasDash && playable.length === 0 && resolved.embedPlayer) {
            setUseEmbedMode(true);
          }
          setIsResolving(false);
        })
        .catch(() => {
          if (cancelled) return;
          setPlan({ directStreams: [], embedPlayer: null, watchUrl: watchUrl ?? null });
          setIsResolving(false);
        });
    }, delay);

    return () => {
      cancelled = true;
      window.clearTimeout(timer);
    };
  }, [
    assetId,
    playbackKey,
    resolveNonce,
    debounceMs,
    canPlayHls,
    mseSupported,
    resolveProxyUrl,
    watchUrl,
  ]);

  // Subscribe to platform login changes so logging in inside the player immediately unlocks 1080P/4K
  useEffect(() => {
    let active = true;
    let unsub: (() => void) | null = null;
    void getTransport()
      .subscribeEvents({
        onVideoAuthChanged: (evt) => {
          if (!active) return;
          const relevantPlatform = waitingLoginPlatform ?? plan?.platform ?? null;
          if (!relevantPlatform || evt.platform !== relevantPlatform) return;
          setWaitingLoginPlatform(null);
          setCheckingLogin(false);
          if (evt.status.signedIn) {
            const cur =
              videoRef.current && Number.isFinite(videoRef.current.currentTime)
                ? Math.max(0, videoRef.current.currentTime)
                : 0;
            setResumeTimeAfterRefresh(cur);
            expiredRefreshCountRef.current = 0;
            setResolveNonce((n) => n + 1);
            pushToast({
              message: '登录成功，正在切换至高清播放源…',
              tone: 'success',
            });
          }
        },
      })
      .then((fn) => {
        if (!active) {
          fn();
        } else {
          unsub = fn;
        }
      })
      .catch(() => {});

    return () => {
      active = false;
      unsub?.();
    };
  }, [waitingLoginPlatform, plan?.platform, pushToast]);

  const activeDashManifest = !useEmbedMode && canUseDash ? (plan?.dashManifest ?? null) : null;

  const activeDirectStream: VideoDirectStream | null =
    !useEmbedMode &&
    !activeDashManifest &&
    !allDirectStreamsFailed &&
    directStreamIndex >= 0 &&
    directStreamIndex < playableDirectStreams.length
      ? playableDirectStreams[directStreamIndex]
      : null;

  const isTier1Active = Boolean(activeDashManifest || activeDirectStream);

  const safeEmbedPlayer =
    plan?.embedPlayer && isAllowedVideoEmbedUrl(plan.embedPlayer.url) ? plan.embedPlayer : null;

  const activeEmbed =
    !isTier1Active &&
    safeEmbedPlayer &&
    (useEmbedMode ||
      allDirectStreamsFailed ||
      (!canUseDash && playableDirectStreams.length === 0))
      ? safeEmbedPlayer
      : null;

  const activeEmbedSrc = useMemo(
    () => (activeEmbed ? applyEmbedAutoplayPreference(activeEmbed.url, effectiveAutoPlay) : null),
    [activeEmbed, effectiveAutoPlay],
  );

  const directVideoSrc = useMemo(() => {
    if (!activeDirectStream) return undefined;
    return resolveProxyUrl(activeDirectStream.url, activeDirectStream.httpHeaders);
  }, [activeDirectStream, resolveProxyUrl]);

  // Strict teardown for <iframe> when leaving embed mode or switching assets
  useEffect(() => {
    const frame = iframeRef.current;
    return () => {
      if (frame) {
        try {
          frame.src = 'about:blank';
        } catch {
          // Ignore teardown errors
        }
      }
    };
  }, [activeEmbedSrc, playbackKey]);

  const handleVideoElementChange = useCallback((el: HTMLVideoElement | null) => {
    videoRef.current = el;
    onVideoElementChangeRef.current?.(el);
  }, []);

  const handleStreamingPlaybackMetadataChange = useCallback(
    (snapshot: { metadata: VideoTechnicalMetadata; streamUrl?: string | null; isPlaying: boolean }) => {
      // Only fall back to `plan.videoMetadata` when playing DASH (whose specs come from the DASH
      // manifest); for progressive `activeDirectStream`, keep specs strictly scoped to that stream
      // so 1080P/4K DASH metadata never bleeds into a 720P/480P progressive fallback stream.
      const merged = activeDashManifest
        ? mergeVideoTechnicalMetadata(snapshot.metadata, plan?.videoMetadata, {
            durationSeconds: fallbackDurationSeconds,
          })
        : mergeVideoTechnicalMetadata(snapshot.metadata, activeDirectStream?.streamInfo, {
            durationSeconds: fallbackDurationSeconds,
          });
      useCoordinatorStore.getState().setActiveVideoPlayback({
        assetId,
        playbackMode: 'onlineStream',
        streamUrl: snapshot.streamUrl ?? activeDirectStream?.url ?? null,
        isPlaying: snapshot.isPlaying,
        metadata: merged,
      });
    },
    [assetId, activeDashManifest, activeDirectStream, plan?.videoMetadata, fallbackDurationSeconds],
  );

  // Publish live video metadata as soon as playback plan resolves or when toggling to Tier 2 embed
  useEffect(() => {
    if (isResolving || !plan) return;
    if (activeEmbed) {
      const merged = mergeVideoTechnicalMetadata(
        plan.videoMetadata,
        plan.directStreams[0]?.streamInfo,
        { durationSeconds: fallbackDurationSeconds },
      );
      useCoordinatorStore.getState().setActiveVideoPlayback({
        assetId,
        playbackMode: 'embedPlayer',
        streamUrl: null,
        isPlaying: false,
        metadata: merged,
      });
    } else if (isTier1Active) {
      const merged = activeDashManifest
        ? mergeVideoTechnicalMetadata(plan.videoMetadata, {
            durationSeconds: fallbackDurationSeconds,
          })
        : mergeVideoTechnicalMetadata(activeDirectStream?.streamInfo, {
            durationSeconds: fallbackDurationSeconds,
          });
      useCoordinatorStore.getState().setActiveVideoPlayback({
        assetId,
        playbackMode: 'onlineStream',
        streamUrl:
          activeDashManifest?.videoTracks[0]?.baseUrl ?? activeDirectStream?.url ?? null,
        isPlaying: false,
        metadata: merged,
      });
    }
  }, [
    isResolving,
    plan,
    assetId,
    activeEmbed,
    isTier1Active,
    activeDashManifest,
    activeDirectStream,
    fallbackDurationSeconds,
  ]);

  useEffect(() => {
    return () => {
      useCoordinatorStore.getState().clearActiveVideoPlayback(assetId);
    };
  }, [assetId]);

  const hasAnyTier1 = Boolean(
    canUseDash || (playableDirectStreams.length > 0 && !allDirectStreamsFailed),
  );
  const canToggleModes = Boolean(hasAnyTier1 && safeEmbedPlayer);
  const isPlayerMounted = Boolean(isTier1Active || activeEmbed);
  const hasPlayableSource = Boolean(canUseDash || playableDirectStreams.length > 0 || safeEmbedPlayer);

  const handleDashError = useCallback(
    (reason?: string) => {
      setDashFailed(true);
      if (playableDirectStreams.length === 0 && safeEmbedPlayer) {
        setUseEmbedMode(true);
        if (reason === 'buffering-timeout' || reason?.startsWith('shaka-network-cascade')) {
          pushToast({
            message: '原生流式播放缓冲超时，已自动切换至网页播放器',
            tone: 'info',
          });
        }
      }
    },
    [playableDirectStreams.length, safeEmbedPlayer, pushToast],
  );

  const handleDirectStreamError = useCallback(
    (reason?: string) => {
      if (directStreamIndex + 1 < playableDirectStreams.length) {
        setDirectStreamIndex((i) => i + 1);
      } else {
        setAllDirectStreamsFailed(true);
        if (safeEmbedPlayer) {
          setUseEmbedMode(true);
          if (reason === 'buffering-timeout') {
            pushToast({
              message: '原生流式播放缓冲超时，已自动切换至网页播放器',
              tone: 'info',
            });
          }
        }
      }
    },
    [directStreamIndex, playableDirectStreams.length, safeEmbedPlayer, pushToast],
  );

  const handleStreamExpired = useCallback((resumeSec: number) => {
    if (expiredRefreshCountRef.current >= 1) {
      setDashFailed(true);
      return;
    }
    expiredRefreshCountRef.current += 1;
    setResumeTimeAfterRefresh(resumeSec);
    setResolveNonce((n) => n + 1);
  }, []);

  const handleRequestPlatformLogin = useCallback(
    async (platform: VideoAuthPlatform) => {
      setWaitingLoginPlatform(platform);
      try {
        await getTransport().videoAuthOpenLogin(platform, false);
      } catch (err) {
        setWaitingLoginPlatform(null);
        pushToast({
          message: err instanceof Error ? err.message : '无法打开平台登录窗口',
          tone: 'error',
        });
      }
    },
    [pushToast],
  );

  const handleCheckLoginNow = useCallback(async () => {
    if (!waitingLoginPlatform || checkingLogin) return;
    setCheckingLogin(true);
    try {
      const status = await getTransport().videoAuthCheckSession(waitingLoginPlatform);
      if (status.signedIn) {
        const cur =
          videoRef.current && Number.isFinite(videoRef.current.currentTime)
            ? Math.max(0, videoRef.current.currentTime)
            : 0;
        setWaitingLoginPlatform(null);
        setResumeTimeAfterRefresh(cur);
        expiredRefreshCountRef.current = 0;
        setResolveNonce((n) => n + 1);
        pushToast({
          message: '已检测到登录状态，正在刷新高清清晰度…',
          tone: 'success',
        });
      } else {
        pushToast({
          message: '尚未检测到登录完成，请在登录窗口完成后重试',
          tone: 'info',
        });
      }
    } catch {
      pushToast({ message: '检测登录状态失败，请稍后重试', tone: 'error' });
    } finally {
      setCheckingLogin(false);
    }
  }, [waitingLoginPlatform, checkingLogin, pushToast]);

  const handleCaptureCover = async () => {
    if (!onSetCoverFrame || isCapturingCover) return;
    const captureKey = latestPlaybackKeyRef.current;
    setIsCapturingCover(true);
    try {
      // 1. Direct / DASH / HLS `<video>` frame capture via offscreen canvas (exact MM:SS + 1:1 resolution)
      if (isTier1Active && videoRef.current) {
        const directFrame = captureVideoElementFrameJpeg(videoRef.current);
        if (directFrame) {
          if (latestPlaybackKeyRef.current !== captureKey) return;
          await onSetCoverFrame(directFrame);
          return;
        }
      }

      // 2. Fallback / Embed iframe capture via native WebView2 CapturePreview cropped to stage rect
      const stageEl = stageRef.current;
      if (!stageEl) return;
      const rect = stageEl.getBoundingClientRect();
      if (rect.width < 8 || rect.height < 8) return;

      // Hide floating overlays cleanly before capturing the composited frame
      setHideControlsForCapture(true);
      await new Promise<void>((resolve) => {
        if (typeof window !== 'undefined' && typeof window.requestAnimationFrame === 'function') {
          window.requestAnimationFrame(() => window.requestAnimationFrame(() => resolve()));
        } else {
          setTimeout(resolve, 16);
        }
      });

      if (latestPlaybackKeyRef.current !== captureKey) return;
      const dpr =
        typeof window !== 'undefined' && window.devicePixelRatio > 0 ? window.devicePixelRatio : 1;
      const jpegBase64 = await getTransport().captureWebviewRegionJpeg(
        rect.left,
        rect.top,
        rect.width,
        rect.height,
        dpr,
      );
      setHideControlsForCapture(false);
      if (latestPlaybackKeyRef.current !== captureKey) return;
      if (jpegBase64) {
        const ts =
          isTier1Active && videoRef.current && Number.isFinite(videoRef.current.currentTime)
            ? Math.max(0, videoRef.current.currentTime)
            : null;
        await onSetCoverFrame({ imageBase64: jpegBase64, timestampSeconds: ts });
      }
    } finally {
      setHideControlsForCapture(false);
      setIsCapturingCover(false);
    }
  };

  const activeCoverSrc =
    useFallbackCover && fallbackCoverSrc && fallbackCoverSrc !== coverSrc
      ? fallbackCoverSrc
      : coverSrc || fallbackCoverSrc;

  const renderCoverSurface = () => (
    <div className="relative w-full h-full bg-black">
      {activeCoverSrc && !coverFailed ? (
        <img
          src={activeCoverSrc}
          alt={coverAlt}
          referrerPolicy="no-referrer"
          onError={() => {
            if (!useFallbackCover && fallbackCoverSrc && fallbackCoverSrc !== coverSrc) {
              setUseFallbackCover(true);
            } else {
              setCoverFailed(true);
            }
          }}
          className="w-full h-full object-cover"
        />
      ) : (
        <div className="w-full h-full bg-black/90" />
      )}
      {durationText && (
        <span className="absolute bottom-2.5 right-2.5 px-2 py-0.5 rounded-[var(--win-radius-control)] bg-black/80 text-white text-[11.5px] font-semibold charkle-mono">
          {durationText}
        </span>
      )}
    </div>
  );

  const floatingTopRightActions =
    !isResolving &&
    isPlayerMounted &&
    !hideControlsForCapture &&
    (canToggleModes || Boolean(onSetCoverFrame)) ? (
      <>
        {onSetCoverFrame && (
          <Tooltip content="截取当前播放画面设为封面" side="bottom">
            <button
              type="button"
              data-testid="streaming-set-cover-btn"
              disabled={isCapturingCover}
              onClick={() => void handleCaptureCover()}
              className="win-acrylic-dark charkle-pressable inline-flex items-center gap-1.5 px-2.5 py-1 rounded-full text-[11px] font-semibold text-white hover:brightness-110 disabled:opacity-60 cursor-pointer"
            >
              <Camera16Regular className="w-3.5 h-3.5" />
              <span>{isCapturingCover ? '截取中…' : '设当前帧为封面'}</span>
            </button>
          </Tooltip>
        )}
        {canToggleModes && (
          <button
            type="button"
            data-testid="streaming-toggle-mode-btn"
            onClick={() => setUseEmbedMode((v) => !v)}
            className="win-acrylic-dark charkle-pressable inline-flex items-center gap-1.5 px-2.5 py-1 rounded-full text-[11px] font-semibold text-white hover:brightness-110 cursor-pointer"
          >
            {useEmbedMode ? (
              <Play16Filled className="w-3 h-3" />
            ) : (
              <Globe16Regular className="w-3.5 h-3.5" />
            )}
            <span>{useEmbedMode ? '切换原生流式' : '切换网页播放器'}</span>
          </button>
        )}
      </>
    ) : null;

  return (
    <div
      ref={stageRef}
      data-testid="quicklook-streaming-video-player"
      className={[
        'relative aspect-video w-full rounded-[var(--win-radius-card)] overflow-hidden bg-black',
        previewMode === 'cinema'
          ? 'max-h-[calc(100vh-176px)] min-h-[260px] border border-white/10 shadow-[0_24px_64px_rgba(0,0,0,0.6)]'
          : 'max-h-[calc(100vh-248px)] min-h-[240px] border border-[var(--win-stroke-card)]',
      ].join(' ')}
    >
      {/* Tier 1: Unified Charkle Fluent 2 Player (DASH MSE / HLS MSE / Multi-Resolution Progressive MP4) */}
      {!isResolving && isTier1Active ? (
        <CharkleVideoPlayer
          mediaKey={`${playbackKey}:${resolveNonce}`}
          src={directVideoSrc}
          srcIsHls={Boolean(activeDirectStream?.isHls)}
          srcHeaders={activeDirectStream?.httpHeaders}
          directStreams={playableDirectStreams}
          activeDirectStreamIndex={directStreamIndex}
          onSelectDirectStreamIndex={setDirectStreamIndex}
          dashManifest={activeDashManifest}
          lockedQualities={plan?.lockedQualities ?? []}
          platform={plan?.platform ?? null}
          account={plan?.account ?? null}
          onRequestPlatformLogin={(plat) => void handleRequestPlatformLogin(plat)}
          poster={coverSrc}
          videoTestId="streaming-native-video"
          stageTestId="streaming-charkle-player-stage"
          stageClassName="w-full h-full"
          autoPlay={effectiveAutoPlay}
          clipAnnotations={clipAnnotations}
          fallbackDurationSeconds={fallbackDurationSeconds}
          initialResumeTime={resumeTimeAfterRefresh}
          bufferingTimeoutMs={bufferingTimeoutMs ?? (activeDashManifest ? 14_000 : 10_000)}
          hideOverlays={hideControlsForCapture}
          topRightActions={floatingTopRightActions}
          onVideoElementChange={handleVideoElementChange}
          onPlaybackMetadataChange={handleStreamingPlaybackMetadataChange}
          onFatalError={handleDirectStreamError}
          onAdaptiveError={activeDashManifest ? handleDashError : handleDirectStreamError}
          onStreamExpired={handleStreamExpired}
        />
      ) : !isResolving && activeEmbed && activeEmbedSrc ? (
        <>
          <iframe
            ref={iframeRef}
            key={`${playbackKey}:embed:${activeEmbedSrc}`}
            data-testid="streaming-embed-iframe"
            title={coverAlt}
            src={activeEmbedSrc}
            referrerPolicy="strict-origin-when-cross-origin"
            sandbox="allow-scripts allow-same-origin allow-presentation allow-popups"
            allow={
              effectiveAutoPlay
                ? 'accelerometer; autoplay; encrypted-media; gyroscope; picture-in-picture; web-share; fullscreen'
                : 'accelerometer; encrypted-media; gyroscope; picture-in-picture; web-share; fullscreen'
            }
            allowFullScreen
            className="w-full h-full border-0 bg-black"
          />
          {floatingTopRightActions && (
            <div className="absolute top-2.5 right-2.5 z-10 flex items-center gap-1.5">
              {floatingTopRightActions}
            </div>
          )}
        </>
      ) : (
        renderCoverSurface()
      )}

      {/* In-Player Waiting-for-Login Banner */}
      {waitingLoginPlatform && !hideControlsForCapture && (
        <VideoPlayerLoginWaitBanner
          platform={waitingLoginPlatform}
          checking={checkingLogin}
          onCheckNow={() => void handleCheckLoginNow()}
          onDismiss={() => setWaitingLoginPlatform(null)}
        />
      )}

      {/* Resolving Overlay */}
      {isResolving && (
        <div className="absolute inset-0 flex items-center justify-center pointer-events-none">
          <div className="win-acrylic-dark inline-flex items-center gap-2 px-3.5 py-2 rounded-full text-[12.5px] font-semibold text-white">
            <span className="w-3.5 h-3.5 rounded-full border-2 border-white/30 border-t-white animate-spin motion-reduce:animate-none" />
            <span>正在连接流式播放…</span>
          </div>
        </div>
      )}

      {/* Unplayable Fallback Overlay */}
      {!isResolving && !hasPlayableSource && (
        <div className="absolute inset-0 flex items-center justify-center">
          <div className="win-acrylic-dark flex flex-col items-center gap-2.5 px-5 py-4 rounded-[14px] text-center">
            <VideoOff24Regular className="w-6 h-6 text-white/85" />
            <span className="text-[12.5px] font-medium text-white/92">
              暂无法直接流式播放此视频
            </span>
            {watchUrl && onOpenExternal && (
              <button
                type="button"
                onClick={onOpenExternal}
                className="charkle-pressable inline-flex items-center gap-1.5 px-3 py-1.5 rounded-full bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[12px] font-semibold cursor-pointer"
              >
                <Open16Regular className="w-3.5 h-3.5" />
                <span>{openActionLabel}</span>
              </button>
            )}
          </div>
        </div>
      )}
    </div>
  );
};
