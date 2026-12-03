import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  ArrowClockwise16Regular,
  ArrowDownload16Regular,
  Checkmark16Regular,
  FullScreenMaximize16Regular,
  FullScreenMinimize16Regular,
  LockClosed16Regular,
  Next16Regular,
  Pause16Filled,
  Person16Regular,
  PictureInPictureEnter16Regular,
  Play16Filled,
  Play24Filled,
  Previous16Regular,
  Speaker116Regular,
  Speaker216Regular,
  SpeakerMute16Regular,
} from '@fluentui/react-icons';
import { getTransport, isTauriRuntime } from '../../api/transport';
import { Tooltip } from '../../design-system';
import {
  formatVideoTimestamp,
  inferVideoContainerFromNameOrUrl,
  loadPreferredStreamQuality,
  mergeVideoTechnicalMetadata,
  savePreferredStreamQuality,
  type VideoAuthPlatform,
  type VideoClipAnnotation,
  type VideoDashManifest,
  type VideoDashVideoTrack,
  type VideoDirectStream,
  type VideoLockedQualityOption,
  type VideoPlatformAccountStatus,
  type VideoTechnicalMetadata,
} from '../../types/domain';
import {
  buildDashMpdXml,
  extractStreamReferer,
  formatLongQualityLabel,
  formatShortQualityLabel,
  getSelectableProgressiveStreams,
  heightToStreamQualityPreference,
  inferStreamUaPreset,
  pickPreferredTrackIndex,
  supportsMediaSourceExtensions,
} from './dashMpdBuilder';
import { useResilientVideoError } from './videoPlaybackRecovery';

const PLAYBACK_RATES = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 2] as const;
const IDLE_HIDE_DELAY_MS = 2600;
const FRAME_STEP_SECONDS = 1 / 30;
const VOLUME_STORAGE_KEY = 'charkle.video.volume';

let shakaPolyfillInstalled = false;

interface ShakaVariantTrack {
  id: number;
  active: boolean;
  height?: number | null;
  width?: number | null;
  frameRate?: number | null;
  bandwidth?: number;
  videoBandwidth?: number | null;
  audioBandwidth?: number | null;
  videoCodec?: string | null;
  audioCodec?: string | null;
  channelsCount?: number | null;
  originalVideoId?: string | null;
}

interface ShakaPlayerInstance {
  attach(video: HTMLVideoElement): Promise<void>;
  load(uri: string, startTime?: number | null, mimeType?: string): Promise<void>;
  unload(): Promise<void>;
  destroy(): Promise<void>;
  configure(config: Record<string, unknown>): boolean;
  getVariantTracks(): ShakaVariantTrack[];
  selectVariantTrack(track: ShakaVariantTrack, clearBuffer?: boolean): void;
  getNetworkingEngine(): {
    registerRequestFilter(
      filter: (type: number, request: { uris: string[]; headers: Record<string, string> }) => void,
    ): void;
  } | null;
  addEventListener(type: string, listener: (event: unknown) => void): void;
  removeEventListener(type: string, listener: (event: unknown) => void): void;
}

interface AdaptiveQualityChoice {
  key: string;
  track: ShakaVariantTrack;
  label: string;
  shortLabel: string;
  height: number;
  fps?: number | null;
  codec?: string | null;
  badge?: string | null;
  bilibiliQn?: number | null;
}

function loadSavedVolume(): number {
  if (typeof window === 'undefined') return 1;
  try {
    const raw = Number(window.localStorage.getItem(VOLUME_STORAGE_KEY));
    if (Number.isFinite(raw) && raw >= 0 && raw <= 1) return raw;
  } catch {
    // Ignore storage read errors
  }
  return 1;
}

function saveVolumePreference(volume: number): void {
  if (typeof window === 'undefined') return;
  try {
    window.localStorage.setItem(VOLUME_STORAGE_KEY, String(Math.max(0, Math.min(1, volume))));
  } catch {
    // Ignore storage write errors
  }
}

function safeFiniteDuration(value: number | null | undefined): number {
  return typeof value === 'number' && Number.isFinite(value) && value > 0 ? value : 0;
}

function normalizeShakaCodecLabel(raw?: string | null): string | null {
  if (!raw) return null;
  const lower = raw.trim().toLowerCase();
  if (!lower) return null;
  if (lower.startsWith('avc')) return 'H.264';
  if (lower.startsWith('hev') || lower.startsWith('hvc')) return 'HEVC';
  if (lower.startsWith('av01')) return 'AV1';
  if (lower.startsWith('vp09') || lower.startsWith('vp9')) return 'VP9';
  return raw.split('.')[0].toUpperCase();
}

function normalizeShakaAudioCodecLabel(raw?: string | null): string | null {
  if (!raw) return null;
  const lower = raw.trim().toLowerCase();
  if (!lower || lower === 'none') return null;
  if (lower.startsWith('mp4a') || lower.includes('aac')) return 'AAC';
  if (lower.includes('opus')) return 'Opus';
  if (lower.startsWith('ec-3') || lower.includes('eac3')) return 'E-AC-3';
  if (lower.startsWith('ac-3') || lower.includes('ac3')) return 'AC-3';
  if (lower.includes('flac')) return 'FLAC';
  if (lower.includes('vorbis')) return 'Vorbis';
  if (lower.includes('mp3')) return 'MP3';
  return raw.split('.')[0].toUpperCase();
}

function parseFrameRateText(raw?: string | null): number | null {
  if (!raw) return null;
  const trimmed = raw.trim();
  if (!trimmed) return null;
  if (trimmed.includes('/')) {
    const [numStr, denStr] = trimmed.split('/');
    const n = Number(numStr);
    const d = Number(denStr);
    if (Number.isFinite(n) && Number.isFinite(d) && d > 0 && n > 0) {
      return n / d;
    }
    return null;
  }
  const n = Number(trimmed);
  return Number.isFinite(n) && n > 0 ? n : null;
}

function formatRateLabel(rate: number): string {
  return rate === 1 ? '1x' : `${rate}x`;
}

function isDocumentFullscreenTarget(el: HTMLElement | null): boolean {
  if (typeof document === 'undefined' || !el) return false;
  const fsEl =
    document.fullscreenElement ??
    (document as Document & { webkitFullscreenElement?: Element | null }).webkitFullscreenElement;
  return Boolean(fsEl && (fsEl === el || el.contains(fsEl)));
}

function platformDisplayName(platform: VideoAuthPlatform | null | undefined): string {
  if (platform === 'bilibili') return 'Bilibili';
  if (platform === 'youtube') return 'YouTube';
  if (platform === 'douyin') return '抖音';
  return '平台';
}

/**
 * Extracts an expired/rejected HTTP status (`403` / `410`) from a Shaka error payload or thrown
 * `player.load()` error so the caller can refresh short-lived signed CDN URLs in place.
 */
function extractShakaExpiredHttpStatus(err: unknown): number | undefined {
  const detail = err as { data?: unknown[] } | null | undefined;
  if (!detail || !Array.isArray(detail.data)) return undefined;
  const second = detail.data[1];
  if (second === 403 || second === 410) return second;
  const found = detail.data.find((d) => d === 403 || d === 410);
  return typeof found === 'number' ? found : undefined;
}

export interface CharkleVideoPlayerProps {
  /** Direct single video URL (local file, bound bookmark file, progressive MP4, or HLS `.m3u8`). */
  src?: string;
  /** Whether `src` is an HLS `.m3u8` manifest requiring Shaka MSE on Windows WebView2. */
  srcIsHls?: boolean;
  /** Optional HTTP headers (Referer / UA) for adaptive network filter when playing `src` HLS. */
  srcHeaders?: Record<string, string>;
  /** Optional multi-resolution progressive/HLS streams for manual switching. */
  directStreams?: VideoDirectStream[];
  /** Controlled active stream index inside `directStreams`. */
  activeDirectStreamIndex?: number;
  onSelectDirectStreamIndex?: (index: number) => void;
  /** Structured MPEG-DASH manifest played via lazy-loaded `shaka-player` MSE. */
  dashManifest?: VideoDashManifest | null;
  /** Higher quality tiers locked behind platform login or VIP (`大会员`). */
  lockedQualities?: VideoLockedQualityOption[];
  platform?: VideoAuthPlatform | null;
  account?: VideoPlatformAccountStatus | null;
  onRequestPlatformLogin?: (platform: VideoAuthPlatform) => void;
  /** Local/downloaded quality badge label (e.g. `1080P · 本地`) shown when not streaming multi-tier. */
  localQualityLabel?: string | null;
  /** Optional callback to open quality picker / re-download dialog for bound local bookmark videos. */
  onRequestRedownloadQuality?: () => void;
  poster?: string;
  /** `data-testid` placed directly on the `<video>` element to preserve existing test contracts. */
  videoTestId?: string;
  /** `data-testid` placed on the outer player stage container. */
  stageTestId?: string;
  /** Extra classes on the outer stage container. */
  stageClassName?: string;
  /** Extra classes on the inner `<video>` element. */
  videoClassName?: string;
  autoPlay?: boolean;
  /** Enable in-place `MEDIA_ERR_NETWORK` retry via `useResilientVideoError`. */
  enableResilientRetry?: boolean;
  /** Optional saved clip annotations rendered as subtle colored markers on the scrub bar. */
  clipAnnotations?: VideoClipAnnotation[];
  /** Optional top-right floating controls (e.g. cover frame capture, mode switch). */
  topRightActions?: React.ReactNode;
  /** Hides all HUD chrome cleanly (used during WebView2 `CapturePreview` screenshot capture). */
  hideOverlays?: boolean;
  /** Fallback duration in seconds before `<video>` metadata arrives. */
  fallbackDurationSeconds?: number | null;
  /** Optional timestamp (seconds) to seek to once the newly resolved stream loads metadata. */
  initialResumeTime?: number | null;
  /**
   * Optional continuous buffering/stall watchdog timeout (ms) for online streams. When exceeded
   * without decoding/advancing playback, fires `onAdaptiveError('buffering-timeout')` or
   * `onFatalError()` so callers can switch CDN mirrors or fall back to the embedded web player.
   */
  bufferingTimeoutMs?: number;
  /** Callback when underlying `<video>` node mounts/unmounts. */
  onVideoElementChange?: (video: HTMLVideoElement | null) => void;
  /** Callback on native fatal `<video>` error or progressive buffering stall timeout. */
  onFatalError?: (reason?: string) => void;
  /** Callback when Shaka MSE adaptive initialization or streaming fails fatally. */
  onAdaptiveError?: (reason: string) => void;
  /** Callback when signed upstream CDN URL returns 403/410 so caller can refresh signed URLs. */
  onStreamExpired?: (resumeTime: number) => void;
  onPlaying?: () => void;
  onCanPlay?: () => void;
  /** Live video stream/decoded technical metadata snapshot emitted whenever active track, dimensions, or play state change. */
  onPlaybackMetadataChange?: (snapshot: {
    metadata: VideoTechnicalMetadata;
    streamUrl?: string | null;
    isPlaying: boolean;
  }) => void;
  /** Logical playback identity (resets transient scrub/error state on asset switches). */
  mediaKey?: string;
  /** Optional ref to outer stage container (e.g. for WebView2 region capture). */
  stageContainerRef?: React.MutableRefObject<HTMLDivElement | null>;
}

/**
 * Unified Windows 11 Fluent 2 Video Player shared across all Charkle video surfaces:
 * - Standalone local `.video` assets (`QuickLookOverlay`)
 * - Downloaded bookmark local videos (`QuickLookBoundLocalVideoView`)
 * - Online zero-download streaming bookmarks (`QuickLookStreamingVideoView`: Bilibili DASH 1080P/4K,
 *   YouTube DASH/HLS/progressive, Douyin multi-resolution, X/Xiaohongshu/Web MP4 & HLS)
 * - Inline social post videos (`SocialPostViewer`)
 *
 * Design & Performance Invariants:
 * - Lazy-loads `shaka-player` via dynamic `import()` ONLY for DASH manifests or HLS streams
 *   (0 KB startup overhead, zero jsdom side effects).
 * - Requests fullscreen on the outer player stage (`stageRef`) and keeps all quality/speed flyouts
 *   scoped inside `stageRef` so Fluent 2 controls stay 100% functional in fullscreen.
 * - Zero `transition: all`, zero idle animation loops (`0%` idle CPU when paused/hidden), strict
 *   teardown on unmount.
 */
export const CharkleVideoPlayer: React.FC<CharkleVideoPlayerProps> = ({
  src,
  srcIsHls = false,
  srcHeaders,
  directStreams = [],
  activeDirectStreamIndex = 0,
  onSelectDirectStreamIndex,
  dashManifest = null,
  lockedQualities = [],
  platform = null,
  account = null,
  onRequestPlatformLogin,
  localQualityLabel = null,
  onRequestRedownloadQuality,
  poster,
  videoTestId,
  stageTestId = 'charkle-video-player-stage',
  stageClassName = '',
  videoClassName = 'w-full h-full bg-black object-contain',
  autoPlay = false,
  enableResilientRetry = false,
  clipAnnotations = [],
  topRightActions,
  hideOverlays = false,
  fallbackDurationSeconds = null,
  initialResumeTime = null,
  bufferingTimeoutMs,
  onVideoElementChange,
  onFatalError,
  onAdaptiveError,
  onStreamExpired,
  onPlaying,
  onCanPlay,
  onPlaybackMetadataChange,
  mediaKey = '',
  stageContainerRef,
}) => {
  const stageRef = useRef<HTMLDivElement | null>(null);
  const videoRef = useRef<HTMLVideoElement | null>(null);
  const progressBarRef = useRef<HTMLDivElement | null>(null);
  const shakaPlayerRef = useRef<ShakaPlayerInstance | null>(null);
  const mpdBlobUrlRef = useRef<string | null>(null);
  const idleTimerRef = useRef<number | null>(null);
  const scrubbingPointerIdRef = useRef<number | null>(null);
  const pendingResumeRef = useRef<{ time: number; play: boolean } | null>(null);
  const expiredNotifiedRef = useRef(false);
  const hasDecodedFrameRef = useRef(false);
  const lastProgressTimeRef = useRef(0);

  const onVideoElementChangeRef = useRef(onVideoElementChange);
  onVideoElementChangeRef.current = onVideoElementChange;
  const onFatalErrorRef = useRef(onFatalError);
  onFatalErrorRef.current = onFatalError;
  const onAdaptiveErrorRef = useRef(onAdaptiveError);
  onAdaptiveErrorRef.current = onAdaptiveError;
  const onStreamExpiredRef = useRef(onStreamExpired);
  onStreamExpiredRef.current = onStreamExpired;
  const onPlayingRef = useRef(onPlaying);
  onPlayingRef.current = onPlaying;
  const onCanPlayRef = useRef(onCanPlay);
  onCanPlayRef.current = onCanPlay;
  const onPlaybackMetadataChangeRef = useRef(onPlaybackMetadataChange);
  onPlaybackMetadataChangeRef.current = onPlaybackMetadataChange;

  const [isPlaying, setIsPlaying] = useState(false);
  const [isBuffering, setIsBuffering] = useState(false);
  const [currentTime, setCurrentTime] = useState(0);
  const [duration, setDuration] = useState(() => safeFiniteDuration(fallbackDurationSeconds));
  const [bufferedEnd, setBufferedEnd] = useState(0);
  const [volume, setVolume] = useState<number>(() => loadSavedVolume());
  const [muted, setMuted] = useState(false);
  const [playbackRate, setPlaybackRate] = useState<number>(1);
  const [isFullscreen, setIsFullscreen] = useState(false);
  const [controlsVisible, setControlsVisible] = useState(true);
  const [qualityMenuOpen, setQualityMenuOpen] = useState(false);
  const [speedMenuOpen, setSpeedMenuOpen] = useState(false);
  const [volumeHover, setVolumeHover] = useState(false);
  const [scrubHover, setScrubHover] = useState<{ ratio: number; time: number } | null>(null);
  const [decodedDims, setDecodedDims] = useState<{ width: number; height: number } | null>(null);

  // Adaptive (Shaka DASH / HLS) quality state
  const [adaptiveTracks, setAdaptiveTracks] = useState<AdaptiveQualityChoice[]>([]);
  const [adaptiveAuto, setAdaptiveAuto] = useState<boolean>(
    () => loadPreferredStreamQuality() === 'auto',
  );
  const [activeAdaptiveKey, setActiveAdaptiveKey] = useState<string | null>(null);
  const [switchingQualityLabel, setSwitchingQualityLabel] = useState<string | null>(null);

  const resolveProxyUrl = useCallback(
    (rawUrl: string, headers: Record<string, string>) => {
      if (!isTauriRuntime()) return rawUrl;
      return getTransport().videoStreamProxyUrl(rawUrl, {
        referer: extractStreamReferer(headers),
        uaPreset: inferStreamUaPreset(headers),
      });
    },
    [],
  );

  // Synthesize DASH MPD XML when a structured DASH manifest is provided and MSE is supported.
  const synthesizedDash = useMemo(() => {
    if (!dashManifest || !supportsMediaSourceExtensions()) return null;
    return buildDashMpdXml(dashManifest, resolveProxyUrl);
  }, [dashManifest, resolveProxyUrl]);

  const useShakaDash = Boolean(synthesizedDash);
  const useShakaHls = Boolean(!useShakaDash && src && srcIsHls && supportsMediaSourceExtensions());
  const useAdaptiveEngine = useShakaDash || useShakaHls;

  const progressiveSrc = useAdaptiveEngine ? undefined : src;

  const selectableProgressiveStreams = useMemo(
    () => getSelectableProgressiveStreams(directStreams),
    [directStreams],
  );

  const setStageNode = useCallback(
    (node: HTMLDivElement | null) => {
      stageRef.current = node;
      if (stageContainerRef) {
        stageContainerRef.current = node;
      }
    },
    [stageContainerRef],
  );

  const teardownVideoElement = useCallback((el: HTMLVideoElement | null) => {
    if (!el) return;
    try {
      el.pause();
    } catch {
      // Ignore in jsdom
    }
    el.removeAttribute('src');
    try {
      el.load();
    } catch {
      // Ignore in jsdom
    }
  }, []);

  const destroyShaka = useCallback(async () => {
    const player = shakaPlayerRef.current;
    shakaPlayerRef.current = null;
    if (mpdBlobUrlRef.current) {
      try {
        URL.revokeObjectURL(mpdBlobUrlRef.current);
      } catch {
        // Ignore
      }
      mpdBlobUrlRef.current = null;
    }
    if (player) {
      try {
        await player.destroy();
      } catch {
        // Ignore teardown errors
      }
    }
  }, []);

  const handleVideoRef = useCallback(
    (node: HTMLVideoElement | null) => {
      const prev = videoRef.current;
      if (prev && prev !== node) {
        teardownVideoElement(prev);
      }
      videoRef.current = node;
      if (node) {
        node.volume = volume;
        node.muted = muted;
        node.playbackRate = playbackRate;
      }
      onVideoElementChangeRef.current?.(node);
    },
    [teardownVideoElement],
  );

  // Sync volume/mute/rate imperatively without remounting `<video>`
  useEffect(() => {
    const el = videoRef.current;
    if (!el) return;
    el.volume = volume;
    el.muted = muted;
  }, [volume, muted]);

  useEffect(() => {
    const el = videoRef.current;
    if (!el) return;
    try {
      el.playbackRate = playbackRate;
    } catch {
      // Ignore in jsdom
    }
  }, [playbackRate]);

  // Reset transient UI state when logical media asset changes
  useEffect(() => {
    setIsPlaying(false);
    setIsBuffering(false);
    setCurrentTime(0);
    setBufferedEnd(0);
    setDuration(safeFiniteDuration(fallbackDurationSeconds));
    setQualityMenuOpen(false);
    setSpeedMenuOpen(false);
    setDecodedDims(null);
    setSwitchingQualityLabel(null);
    expiredNotifiedRef.current = false;
    hasDecodedFrameRef.current = false;
    lastProgressTimeRef.current = 0;
    if (initialResumeTime && initialResumeTime > 0) {
      pendingResumeRef.current = { time: initialResumeTime, play: autoPlay };
    } else {
      pendingResumeRef.current = null;
    }
  }, [mediaKey]);

  useEffect(() => {
    if (fallbackDurationSeconds && fallbackDurationSeconds > 0 && duration <= 0) {
      setDuration(fallbackDurationSeconds);
    }
  }, [fallbackDurationSeconds, duration]);

  // Teardown everything strictly on unmount (0% idle CPU)
  useEffect(() => {
    return () => {
      if (idleTimerRef.current !== null && typeof window !== 'undefined') {
        window.clearTimeout(idleTimerRef.current);
      }
      void destroyShaka();
      teardownVideoElement(videoRef.current);
      videoRef.current = null;
      onVideoElementChangeRef.current?.(null);
    };
  }, [destroyShaka, teardownVideoElement]);

  // Resilient in-place recovery for local/progressive `<video>` errors
  const { handleError: handleResilientError, handlePlaying: handleResilientPlaying } =
    useResilientVideoError({
      src: progressiveSrc,
      videoRef,
      onFatalError: () => {
        onFatalErrorRef.current?.();
      },
    });

  const handleNativeVideoError = useCallback(
    (e: React.SyntheticEvent<HTMLVideoElement>) => {
      if (useAdaptiveEngine) {
        // Shaka owns the MediaSource pipeline and reports structured errors on its error event.
        return;
      }
      if (enableResilientRetry) {
        handleResilientError(e);
        return;
      }
      onFatalErrorRef.current?.();
    },
    [useAdaptiveEngine, enableResilientRetry, handleResilientError],
  );

  // Adaptive Shaka Player lifecycle (DASH MPD or HLS `.m3u8`)
  useEffect(() => {
    if (!useAdaptiveEngine) {
      void destroyShaka();
      setAdaptiveTracks([]);
      setActiveAdaptiveKey(null);
      return;
    }

    let cancelled = false;
    expiredNotifiedRef.current = false;
    setIsBuffering(true);
    setAdaptiveTracks([]);
    setActiveAdaptiveKey(null);

    const mountShaka = async () => {
      const videoEl = videoRef.current;
      if (!videoEl) return;

      await destroyShaka();
      if (cancelled) return;

      let shaka: {
        polyfill: { installAll(): void };
        Player: {
          isBrowserSupported(): boolean;
          new (): ShakaPlayerInstance;
        };
      };
      try {
        const mod = (await import('shaka-player')) as unknown as {
          default?: typeof shaka;
          polyfill?: typeof shaka.polyfill;
          Player?: typeof shaka.Player;
        };
        shaka = (mod.default ?? mod) as typeof shaka;
      } catch {
        if (!cancelled) {
          setIsBuffering(false);
          onAdaptiveErrorRef.current?.('shaka-import-failed');
        }
        return;
      }
      if (cancelled) return;

      if (!shakaPolyfillInstalled) {
        try {
          shaka.polyfill.installAll();
        } catch {
          // Ignore polyfill warnings
        }
        shakaPolyfillInstalled = true;
      }

      if (!shaka.Player.isBrowserSupported()) {
        setIsBuffering(false);
        onAdaptiveErrorRef.current?.('shaka-browser-unsupported');
        return;
      }

      const player = new shaka.Player();
      shakaPlayerRef.current = player;

      const pref = loadPreferredStreamQuality();
      const startAuto = pref === 'auto';
      setAdaptiveAuto(startAuto);

      const retryParameters = {
        maxAttempts: 4,
        baseDelay: 350,
        backoffFactor: 1.5,
        fuzzFactor: 0.25,
        connectionTimeout: 18_000,
        stallTimeout: 12_000,
        timeout: 22_000,
      };
      player.configure({
        abr: {
          enabled: startAuto,
          defaultBandwidthEstimate: 8_000_000,
        },
        manifest: {
          retryParameters,
        },
        streaming: {
          bufferingGoal: 12,
          rebufferingGoal: 1.5,
          bufferBehind: 30,
          stallEnabled: true,
          stallThreshold: 1,
          stallSkip: 0.1,
          retryParameters,
        },
      });

      const activeHeaders = useShakaDash
        ? (dashManifest?.httpHeaders ?? {})
        : (srcHeaders ?? {});

      const netEngine = player.getNetworkingEngine();
      if (netEngine && isTauriRuntime()) {
        netEngine.registerRequestFilter((_type, request) => {
          request.uris = request.uris.map((uri) => {
            if (
              (uri.startsWith('https://') || uri.startsWith('http://')) &&
              !uri.startsWith('http://charkle-media.localhost/') &&
              !uri.startsWith('https://charkle-media.localhost/') &&
              !uri.startsWith('http://tauri.localhost/') &&
              !uri.startsWith('http://localhost:') &&
              !uri.startsWith('http://127.0.0.1:')
            ) {
              return resolveProxyUrl(uri, activeHeaders);
            }
            return uri;
          });
        });
      }

      const syncVariantTracks = () => {
        if (cancelled || shakaPlayerRef.current !== player) return;
        const rawTracks = player.getVariantTracks();
        const byBucket = new Map<string, AdaptiveQualityChoice>();
        const trackMap: Record<string, VideoDashVideoTrack> = synthesizedDash?.trackByRepId ?? {};

        for (const t of rawTracks) {
          const dashMeta = t.originalVideoId ? trackMap[t.originalVideoId] : undefined;
          const height = dashMeta?.height ?? t.height ?? 0;
          const fps =
            dashMeta?.fps ??
            (typeof t.frameRate === 'number' && t.frameRate > 0
              ? Math.round(t.frameRate)
              : null);
          const fpsBucket = fps && fps >= 50 ? 60 : 30;
          const key = dashMeta
            ? dashMeta.bilibiliQn != null
              ? `qn:${dashMeta.bilibiliQn}`
              : `rep:${dashMeta.id}`
            : `hls:${height}:${fpsBucket}`;
          const choice: AdaptiveQualityChoice = {
            key,
            track: t,
            label: formatLongQualityLabel(height, fps, dashMeta?.label),
            shortLabel: formatShortQualityLabel(height, fps, dashMeta?.label),
            height,
            fps,
            codec: dashMeta?.codecLabel ?? normalizeShakaCodecLabel(t.videoCodec),
            badge: dashMeta?.badge ?? null,
            bilibiliQn: dashMeta?.bilibiliQn ?? null,
          };
          const prev = byBucket.get(key);
          if (
            !prev ||
            t.active ||
            (!prev.track.active && (t.bandwidth ?? 0) > (prev.track.bandwidth ?? 0))
          ) {
            byBucket.set(key, choice);
          }
        }

        const sorted = Array.from(byBucket.values()).sort((a, b) => {
          const qnDiff = (b.bilibiliQn ?? 0) - (a.bilibiliQn ?? 0);
          if (qnDiff !== 0) return qnDiff;
          const hDiff = b.height - a.height;
          if (hDiff !== 0) return hDiff;
          return (b.fps ?? 0) - (a.fps ?? 0);
        });
        setAdaptiveTracks(sorted);
        const active = sorted.find((c) => c.track.active) ?? sorted[0] ?? null;
        if (active) {
          setActiveAdaptiveKey(active.key);
        }
        return sorted;
      };

      let recoverableNetworkErrors = 0;

      const triggerAdaptiveFallback = (reason: string) => {
        const el = videoRef.current;
        if (el && !el.paused) {
          const resumeAt = Number.isFinite(el.currentTime) ? Math.max(0, el.currentTime) : 0;
          pendingResumeRef.current = { time: resumeAt, play: true };
        }
        setIsBuffering(false);
        onAdaptiveErrorRef.current?.(reason);
      };

      const notifyExpiredIfMatched = (errObj: unknown): boolean => {
        const httpStatus = extractShakaExpiredHttpStatus(errObj);
        if (httpStatus && !expiredNotifiedRef.current && onStreamExpiredRef.current) {
          expiredNotifiedRef.current = true;
          const resumeSec =
            videoRef.current && Number.isFinite(videoRef.current.currentTime)
              ? Math.max(0, videoRef.current.currentTime)
              : 0;
          onStreamExpiredRef.current(resumeSec);
          return true;
        }
        return false;
      };

      const onErrorEvent = (evt: unknown) => {
        if (cancelled || shakaPlayerRef.current !== player) return;
        const detail = (
          evt as {
            detail?: { category?: number; code?: number; severity?: number; data?: unknown[] };
          }
        )?.detail;
        const code = detail?.code;
        const category = detail?.category;
        const severity = detail?.severity ?? 2;

        if (notifyExpiredIfMatched(detail)) {
          return;
        }
        // Shaka disables failed variants one-by-one and downgrades each to RECOVERABLE (1).
        // Bail out early if repeated network errors cascade before any frame has decoded.
        if (severity < 2 && category === 1 && !hasDecodedFrameRef.current) {
          recoverableNetworkErrors += 1;
          if (recoverableNetworkErrors >= 3) {
            triggerAdaptiveFallback(`shaka-network-cascade-${code ?? 'unknown'}`);
          }
          return;
        }
        if (severity >= 2) {
          triggerAdaptiveFallback(`shaka-error-${code ?? 'unknown'}`);
        }
      };

      const onBufferingEvent = (evt: unknown) => {
        if (cancelled || shakaPlayerRef.current !== player) return;
        const buffering = Boolean((evt as { buffering?: boolean })?.buffering);
        if (!buffering) {
          setIsBuffering(false);
          return;
        }
        const el = videoRef.current;
        if (!el || !el.paused || autoPlay || pendingResumeRef.current?.play) {
          setIsBuffering(true);
        }
      };

      const onAdaptation = () => {
        syncVariantTracks();
        setSwitchingQualityLabel(null);
      };

      player.addEventListener('error', onErrorEvent);
      player.addEventListener('buffering', onBufferingEvent);
      player.addEventListener('adaptation', onAdaptation);
      player.addEventListener('variantchanged', onAdaptation);

      try {
        await player.attach(videoEl);
        if (cancelled) return;

        let loadUri = src ?? '';
        let mimeType: string | undefined;
        if (useShakaDash && synthesizedDash) {
          const blob = new Blob([synthesizedDash.xml], { type: 'application/dash+xml' });
          const blobUrl = URL.createObjectURL(blob);
          mpdBlobUrlRef.current = blobUrl;
          loadUri = blobUrl;
          mimeType = 'application/dash+xml';
        } else if (useShakaHls && src) {
          loadUri = src;
          mimeType = 'application/x-mpegurl';
        }

        const startAt =
          pendingResumeRef.current?.time && pendingResumeRef.current.time > 0
            ? pendingResumeRef.current.time
            : undefined;
        await player.load(loadUri, startAt, mimeType);
        if (cancelled) return;

        const choices = syncVariantTracks() ?? [];
        if (!startAuto && choices.length > 0) {
          const preferredIdx = pickPreferredTrackIndex(
            choices.map((c) => c.height),
            pref,
          );
          const target = choices[preferredIdx];
          if (target && !target.track.active) {
            player.configure({ abr: { enabled: false } });
            player.selectVariantTrack(target.track, true);
            setActiveAdaptiveKey(target.key);
          }
        }

        const shouldPlay = pendingResumeRef.current?.play ?? autoPlay;
        pendingResumeRef.current = null;
        setIsBuffering(false);
        if (shouldPlay && videoRef.current) {
          try {
            const p = videoRef.current.play();
            if (p && typeof p.catch === 'function') p.catch(() => {});
          } catch {
            // Ignore autoplay restriction
          }
        }
      } catch (err) {
        if (!cancelled) {
          if (notifyExpiredIfMatched(err)) {
            return;
          }
          const msg = err instanceof Error ? err.message : 'shaka-load-failed';
          triggerAdaptiveFallback(msg);
        }
      }
    };

    void mountShaka();

    return () => {
      cancelled = true;
      void destroyShaka();
    };
  }, [
    mediaKey,
    useAdaptiveEngine,
    useShakaDash,
    useShakaHls,
    synthesizedDash,
    dashManifest,
    src,
    srcHeaders,
    autoPlay,
    resolveProxyUrl,
    destroyShaka,
  ]);

  // Continuous buffering/stall watchdog for online streaming so stalled CDNs or proxies trigger
  // fallback (next mirror -> embedded web player) instead of spinning indefinitely.
  useEffect(() => {
    if (!isBuffering || !bufferingTimeoutMs || bufferingTimeoutMs <= 0) return;
    if (typeof window === 'undefined') return;
    const timer = window.setTimeout(() => {
      const el = videoRef.current;
      if (!useAdaptiveEngine && el && el.paused && !autoPlay && !pendingResumeRef.current?.play) {
        return;
      }
      if (useAdaptiveEngine) {
        if (el && !el.paused) {
          const resumeAt = Number.isFinite(el.currentTime) ? Math.max(0, el.currentTime) : 0;
          pendingResumeRef.current = { time: resumeAt, play: true };
        }
        setIsBuffering(false);
        onAdaptiveErrorRef.current?.('buffering-timeout');
      } else {
        setIsBuffering(false);
        onFatalErrorRef.current?.('buffering-timeout');
      }
    }, bufferingTimeoutMs);
    return () => {
      window.clearTimeout(timer);
    };
  }, [isBuffering, bufferingTimeoutMs, useAdaptiveEngine, autoPlay, progressiveSrc, mediaKey]);

  // Fullscreen state tracking
  useEffect(() => {
    if (typeof document === 'undefined') return;
    const syncFs = () => {
      setIsFullscreen(isDocumentFullscreenTarget(stageRef.current));
    };
    document.addEventListener('fullscreenchange', syncFs);
    document.addEventListener('webkitfullscreenchange', syncFs);
    return () => {
      document.removeEventListener('fullscreenchange', syncFs);
      document.removeEventListener('webkitfullscreenchange', syncFs);
    };
  }, []);

  // Publish live video technical metadata (decoded dimensions/duration + active DASH/HLS/progressive
  // stream specs) so the right-side Inspector automatically reflects the exact currently playing video.
  useEffect(() => {
    const cb = onPlaybackMetadataChangeRef.current;
    if (!cb) return;

    const decodedMeta: VideoTechnicalMetadata = {
      width: decodedDims?.width ?? null,
      height: decodedDims?.height ?? null,
      durationSeconds: duration > 0 ? duration : null,
    };

    let trackMeta: VideoTechnicalMetadata | null = null;
    let streamUrl: string | null = null;

    if (useAdaptiveEngine) {
      const activeChoice =
        adaptiveTracks.find((c) => c.key === activeAdaptiveKey) ??
        adaptiveTracks.find((c) => c.track.active) ??
        adaptiveTracks[0] ??
        null;
      const shakaTrack = activeChoice?.track ?? null;
      const repMap = synthesizedDash?.trackByRepId ?? {};
      const dashVideoTrack =
        (shakaTrack?.originalVideoId ? repMap[shakaTrack.originalVideoId] : undefined) ??
        (useShakaDash ? (dashManifest?.videoTracks[0] ?? undefined) : undefined);
      const dashAudioTrack = useShakaDash ? (dashManifest?.audioTracks[0] ?? undefined) : undefined;

      const dashVideoBps = dashVideoTrack?.bandwidth ?? shakaTrack?.videoBandwidth ?? null;
      const dashAudioBps = dashAudioTrack?.bandwidth ?? shakaTrack?.audioBandwidth ?? null;
      const overallBps =
        shakaTrack?.bandwidth && shakaTrack.bandwidth > 0
          ? shakaTrack.bandwidth
          : dashVideoBps && dashAudioBps
            ? dashVideoBps + dashAudioBps
            : dashVideoBps;

      const frameRate =
        (typeof shakaTrack?.frameRate === 'number' && shakaTrack.frameRate > 0
          ? shakaTrack.frameRate
          : null) ??
        parseFrameRateText(dashVideoTrack?.frameRate) ??
        dashVideoTrack?.fps ??
        activeChoice?.fps ??
        null;

      const containerFormat = useShakaHls
        ? 'HLS'
        : inferVideoContainerFromNameOrUrl(null, dashVideoTrack?.mimeType, dashVideoTrack?.baseUrl) ??
          'MP4';

      trackMeta = {
        containerFormat,
        mimeType: useShakaHls
          ? 'application/vnd.apple.mpegurl'
          : (dashVideoTrack?.mimeType ?? 'video/mp4'),
        width: shakaTrack?.width ?? dashVideoTrack?.width ?? null,
        height: shakaTrack?.height ?? dashVideoTrack?.height ?? activeChoice?.height ?? null,
        durationSeconds:
          dashManifest && dashManifest.durationMs > 0 ? dashManifest.durationMs / 1000 : null,
        overallBitrateBps: overallBps,
        videoCodec:
          activeChoice?.codec ??
          dashVideoTrack?.codecLabel ??
          normalizeShakaCodecLabel(shakaTrack?.videoCodec ?? dashVideoTrack?.codecs),
        videoBitrateBps: dashVideoBps,
        frameRate,
        audioCodec: normalizeShakaAudioCodecLabel(
          shakaTrack?.audioCodec ?? dashAudioTrack?.codecs,
        ),
        audioBitrateBps: dashAudioBps,
        audioChannels:
          typeof shakaTrack?.channelsCount === 'number' && shakaTrack.channelsCount > 0
            ? shakaTrack.channelsCount
            : null,
        qualityLabel: activeChoice?.label ?? dashVideoTrack?.label ?? null,
      };
      streamUrl = dashVideoTrack?.baseUrl ?? directStreams[activeDirectStreamIndex]?.url ?? src ?? null;
    } else if (
      directStreams.length > 0 &&
      activeDirectStreamIndex >= 0 &&
      activeDirectStreamIndex < directStreams.length
    ) {
      const ds = directStreams[activeDirectStreamIndex];
      const streamFallback: VideoTechnicalMetadata = {
        containerFormat: ds.isHls
          ? 'HLS'
          : inferVideoContainerFromNameOrUrl(null, null, ds.url) ?? 'MP4',
        width: ds.width ?? null,
        height: ds.height ?? null,
        videoCodec: ds.codec ?? null,
        overallBitrateBps: ds.bitrate ?? null,
        frameRate: ds.fps ?? null,
        qualityLabel: ds.label ?? null,
      };
      trackMeta = mergeVideoTechnicalMetadata(ds.streamInfo, streamFallback);
      streamUrl = ds.url;
    } else {
      trackMeta = {
        containerFormat: srcIsHls ? 'HLS' : inferVideoContainerFromNameOrUrl(null, null, src),
      };
      streamUrl = src ?? null;
    }

    const merged = mergeVideoTechnicalMetadata(decodedMeta, trackMeta);
    cb({
      metadata: merged,
      streamUrl,
      isPlaying,
    });
  }, [
    decodedDims,
    duration,
    isPlaying,
    useAdaptiveEngine,
    useShakaDash,
    useShakaHls,
    adaptiveTracks,
    activeAdaptiveKey,
    synthesizedDash,
    dashManifest,
    directStreams,
    activeDirectStreamIndex,
    src,
    srcIsHls,
  ]);

  // Auto-hide controls while playing & idle (strictly zero timer when paused or menu open)
  const clearIdleTimer = useCallback(() => {
    if (idleTimerRef.current !== null && typeof window !== 'undefined') {
      window.clearTimeout(idleTimerRef.current);
      idleTimerRef.current = null;
    }
  }, []);

  const bumpControlsActivity = useCallback(() => {
    setControlsVisible(true);
    clearIdleTimer();
    if (
      isPlaying &&
      !qualityMenuOpen &&
      !speedMenuOpen &&
      !volumeHover &&
      scrubbingPointerIdRef.current === null
    ) {
      idleTimerRef.current = window.setTimeout(() => {
        idleTimerRef.current = null;
        setControlsVisible(false);
      }, IDLE_HIDE_DELAY_MS);
    }
  }, [isPlaying, qualityMenuOpen, speedMenuOpen, volumeHover, clearIdleTimer]);

  useEffect(() => {
    if (!isPlaying || qualityMenuOpen || speedMenuOpen || volumeHover) {
      clearIdleTimer();
      setControlsVisible(true);
      return;
    }
    bumpControlsActivity();
    return clearIdleTimer;
  }, [isPlaying, qualityMenuOpen, speedMenuOpen, volumeHover, bumpControlsActivity, clearIdleTimer]);

  // Playback actions
  const togglePlay = useCallback(() => {
    const el = videoRef.current;
    if (!el) return;
    if (el.paused || el.ended) {
      if (bufferingTimeoutMs && bufferingTimeoutMs > 0 && el.readyState < 3) {
        setIsBuffering(true);
      }
      try {
        const p = el.play();
        if (p && typeof p.catch === 'function') {
          p.catch(() => {
            setIsBuffering(false);
          });
        }
      } catch {
        setIsBuffering(false);
      }
    } else {
      try {
        el.pause();
      } catch {
        // Ignore
      }
    }
    bumpControlsActivity();
  }, [bumpControlsActivity, bufferingTimeoutMs]);

  const seekToSeconds = useCallback(
    (target: number) => {
      const el = videoRef.current;
      if (!el) return;
      const effectiveDur = safeFiniteDuration(el.duration) || duration;
      const clamped =
        effectiveDur > 0 ? Math.max(0, Math.min(effectiveDur, target)) : Math.max(0, target);
      try {
        el.currentTime = clamped;
      } catch {
        // Ignore seek before metadata
      }
      setCurrentTime(clamped);
    },
    [duration],
  );

  const stepFrame = useCallback(
    (direction: -1 | 1) => {
      const el = videoRef.current;
      if (!el) return;
      if (!el.paused) {
        try {
          el.pause();
        } catch {
          // Ignore
        }
      }
      const base = Number.isFinite(el.currentTime) ? el.currentTime : currentTime;
      seekToSeconds(base + direction * FRAME_STEP_SECONDS);
      bumpControlsActivity();
    },
    [currentTime, seekToSeconds, bumpControlsActivity],
  );

  const toggleMute = useCallback(() => {
    setMuted((prev) => {
      const next = !prev;
      if (!next && volume === 0) {
        setVolume(0.7);
        saveVolumePreference(0.7);
      }
      return next;
    });
    bumpControlsActivity();
  }, [volume, bumpControlsActivity]);

  const handleVolumeChange = useCallback(
    (nextVol: number) => {
      const clamped = Math.max(0, Math.min(1, nextVol));
      setVolume(clamped);
      saveVolumePreference(clamped);
      if (clamped === 0) {
        setMuted(true);
      } else if (muted) {
        setMuted(false);
      }
      bumpControlsActivity();
    },
    [muted, bumpControlsActivity],
  );

  const toggleFullscreen = useCallback(async () => {
    const stage = stageRef.current;
    if (!stage || typeof document === 'undefined') return;
    try {
      if (isDocumentFullscreenTarget(stage)) {
        await document.exitFullscreen?.();
      } else if (typeof stage.requestFullscreen === 'function') {
        await stage.requestFullscreen();
      }
    } catch {
      // Ignore fullscreen rejection
    }
    bumpControlsActivity();
  }, [bumpControlsActivity]);

  const supportsPiP = useMemo(
    () =>
      typeof document !== 'undefined' &&
      Boolean((document as Document & { pictureInPictureEnabled?: boolean }).pictureInPictureEnabled),
    [],
  );

  const togglePiP = useCallback(async () => {
    const el = videoRef.current as
      | (HTMLVideoElement & {
          requestPictureInPicture?: () => Promise<unknown>;
        })
      | null;
    if (!el || typeof document === 'undefined') return;
    try {
      const doc = document as Document & {
        pictureInPictureElement?: Element | null;
        exitPictureInPicture?: () => Promise<void>;
      };
      if (doc.pictureInPictureElement === el) {
        await doc.exitPictureInPicture?.();
      } else if (typeof el.requestPictureInPicture === 'function') {
        await el.requestPictureInPicture();
      }
    } catch {
      // Ignore PiP rejection
    }
  }, []);

  // Switch quality handlers
  const handleSelectAdaptiveAuto = useCallback(() => {
    const player = shakaPlayerRef.current;
    if (player) {
      player.configure({ abr: { enabled: true } });
    }
    setAdaptiveAuto(true);
    savePreferredStreamQuality('auto');
    setQualityMenuOpen(false);
  }, []);

  const handleSelectAdaptiveTrack = useCallback((choice: AdaptiveQualityChoice) => {
    const player = shakaPlayerRef.current;
    if (!player) return;
    setSwitchingQualityLabel(choice.shortLabel);
    player.configure({ abr: { enabled: false } });
    player.selectVariantTrack(choice.track, true);
    setAdaptiveAuto(false);
    setActiveAdaptiveKey(choice.key);
    savePreferredStreamQuality(heightToStreamQualityPreference(choice.height));
    setQualityMenuOpen(false);
  }, []);

  const handleSelectProgressiveStream = useCallback(
    (targetIndex: number, height?: number | null) => {
      if (!onSelectDirectStreamIndex) return;
      const el = videoRef.current;
      if (el) {
        const resumeAt = Number.isFinite(el.currentTime) ? Math.max(0, el.currentTime) : 0;
        pendingResumeRef.current = { time: resumeAt, play: !el.paused };
      }
      savePreferredStreamQuality(heightToStreamQualityPreference(height));
      onSelectDirectStreamIndex(targetIndex);
      setQualityMenuOpen(false);
    },
    [onSelectDirectStreamIndex],
  );

  // Scrubber pointer interaction
  const computeScrubFromClientX = useCallback(
    (clientX: number) => {
      const bar = progressBarRef.current;
      if (!bar) return null;
      const rect = bar.getBoundingClientRect();
      if (rect.width <= 0) return null;
      const ratio = Math.max(0, Math.min(1, (clientX - rect.left) / rect.width));
      const effectiveDur = safeFiniteDuration(videoRef.current?.duration) || duration;
      return { ratio, time: ratio * effectiveDur };
    },
    [duration],
  );

  const handleScrubPointerDown = (e: React.PointerEvent<HTMLDivElement>) => {
    if (e.button !== 0) return;
    e.preventDefault();
    e.stopPropagation();
    scrubbingPointerIdRef.current = e.pointerId;
    try {
      e.currentTarget.setPointerCapture?.(e.pointerId);
    } catch {
      // Ignore synthetic events
    }
    const pos = computeScrubFromClientX(e.clientX);
    if (pos) {
      setScrubHover(pos);
      seekToSeconds(pos.time);
    }
  };

  const handleScrubPointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    const pos = computeScrubFromClientX(e.clientX);
    if (pos) setScrubHover(pos);
    if (scrubbingPointerIdRef.current === e.pointerId && pos) {
      seekToSeconds(pos.time);
    }
  };

  const handleScrubPointerUp = (e: React.PointerEvent<HTMLDivElement>) => {
    if (scrubbingPointerIdRef.current === e.pointerId) {
      scrubbingPointerIdRef.current = null;
      try {
        e.currentTarget.releasePointerCapture?.(e.pointerId);
      } catch {
        // Ignore
      }
      bumpControlsActivity();
    }
  };

  // Player-local keyboard shortcuts (harmonized with QuickLookOverlay)
  const handleStageKeyDown = (e: React.KeyboardEvent<HTMLDivElement>) => {
    if (e.ctrlKey || e.metaKey || e.altKey) return;
    const key = e.key.toLowerCase();

    if (e.key === 'Escape' && (qualityMenuOpen || speedMenuOpen)) {
      e.preventDefault();
      e.stopPropagation();
      setQualityMenuOpen(false);
      setSpeedMenuOpen(false);
      return;
    }

    if (e.code === 'Space' || key === 'k') {
      e.preventDefault();
      e.stopPropagation();
      togglePlay();
      return;
    }
    if (key === 'j') {
      e.preventDefault();
      e.stopPropagation();
      seekToSeconds(currentTime - 10);
      bumpControlsActivity();
      return;
    }
    if (key === 'l') {
      e.preventDefault();
      e.stopPropagation();
      seekToSeconds(currentTime + 10);
      bumpControlsActivity();
      return;
    }
    if (e.key === ',') {
      e.preventDefault();
      e.stopPropagation();
      stepFrame(-1);
      return;
    }
    if (e.key === '.') {
      e.preventDefault();
      e.stopPropagation();
      stepFrame(1);
      return;
    }
    if (key === 'm') {
      e.preventDefault();
      e.stopPropagation();
      toggleMute();
      return;
    }
    if (key === 'f') {
      e.preventDefault();
      e.stopPropagation();
      void toggleFullscreen();
      return;
    }
    if (e.key === 'ArrowUp') {
      e.preventDefault();
      e.stopPropagation();
      handleVolumeChange((muted ? 0 : volume) + 0.1);
      return;
    }
    if (e.key === 'ArrowDown') {
      e.preventDefault();
      e.stopPropagation();
      handleVolumeChange((muted ? 0 : volume) - 0.1);
    }
  };

  // Derive active quality pill label & whether quality selector should be shown
  const activeAdaptiveChoice = useMemo(
    () => adaptiveTracks.find((t) => t.key === activeAdaptiveKey) ?? adaptiveTracks[0] ?? null,
    [adaptiveTracks, activeAdaptiveKey],
  );

  const activeProgressiveChoice = useMemo(
    () =>
      selectableProgressiveStreams.find((s) => s.index === activeDirectStreamIndex) ??
      selectableProgressiveStreams[0] ??
      null,
    [selectableProgressiveStreams, activeDirectStreamIndex],
  );

  const inferredLocalQualityText = useMemo(() => {
    if (localQualityLabel) return localQualityLabel;
    if (decodedDims && decodedDims.height > 0) {
      return formatShortQualityLabel(Math.min(decodedDims.width, decodedDims.height));
    }
    return null;
  }, [localQualityLabel, decodedDims]);

  const qualityTriggerLabel = useMemo(() => {
    if (switchingQualityLabel) return `${switchingQualityLabel}…`;
    if (useAdaptiveEngine && adaptiveTracks.length > 0) {
      if (adaptiveAuto) {
        return activeAdaptiveChoice ? `自动 · ${activeAdaptiveChoice.shortLabel}` : '自动';
      }
      return activeAdaptiveChoice?.shortLabel ?? '清晰度';
    }
    if (selectableProgressiveStreams.length > 0) {
      const base = activeProgressiveChoice?.shortLabel ?? '标清';
      if (decodedDims && !activeProgressiveChoice?.stream.height) {
        return formatShortQualityLabel(Math.min(decodedDims.width, decodedDims.height));
      }
      return base;
    }
    return inferredLocalQualityText;
  }, [
    switchingQualityLabel,
    useAdaptiveEngine,
    adaptiveTracks.length,
    adaptiveAuto,
    activeAdaptiveChoice,
    selectableProgressiveStreams.length,
    activeProgressiveChoice,
    decodedDims,
    inferredLocalQualityText,
  ]);

  const hasInteractiveQualityMenu = Boolean(
    (useAdaptiveEngine && adaptiveTracks.length > 0) ||
      selectableProgressiveStreams.length > 1 ||
      lockedQualities.length > 0 ||
      onRequestRedownloadQuality,
  );

  const progressRatio = duration > 0 ? Math.max(0, Math.min(1, currentTime / duration)) : 0;
  const bufferedRatio = duration > 0 ? Math.max(0, Math.min(1, bufferedEnd / duration)) : 0;
  const showChrome = !hideOverlays && (controlsVisible || !isPlaying || qualityMenuOpen || speedMenuOpen);

  return (
    <div
      ref={setStageNode}
      tabIndex={0}
      data-testid={stageTestId}
      data-charkle-video-player="true"
      data-playing={isPlaying ? 'true' : 'false'}
      onKeyDown={handleStageKeyDown}
      onClick={(e) => {
        e.stopPropagation();
        if (qualityMenuOpen || speedMenuOpen) {
          setQualityMenuOpen(false);
          setSpeedMenuOpen(false);
        }
      }}
      onPointerMove={bumpControlsActivity}
      onPointerLeave={() => {
        if (isPlaying && !qualityMenuOpen && !speedMenuOpen && !volumeHover) {
          setControlsVisible(false);
        }
      }}
      className={[
        'group/player relative select-none overflow-hidden bg-black outline-none focus-visible:ring-2 focus-visible:ring-[var(--accent)]',
        isFullscreen ? 'w-screen h-screen rounded-none border-0 max-h-none' : stageClassName,
      ]
        .filter(Boolean)
        .join(' ')}
    >
      <video
        ref={handleVideoRef}
        data-testid={videoTestId}
        src={progressiveSrc}
        poster={poster}
        crossOrigin="anonymous"
        preload="metadata"
        autoPlay={autoPlay}
        playsInline
        onClick={(e) => {
          e.stopPropagation();
          if (qualityMenuOpen || speedMenuOpen) {
            setQualityMenuOpen(false);
            setSpeedMenuOpen(false);
            return;
          }
          togglePlay();
        }}
        onDoubleClick={(e) => {
          e.stopPropagation();
          void toggleFullscreen();
        }}
        onLoadedMetadata={(e) => {
          const el = e.currentTarget;
          const dur = safeFiniteDuration(el.duration);
          if (dur > 0) setDuration(dur);
          if (el.videoWidth > 0 && el.videoHeight > 0) {
            setDecodedDims({ width: el.videoWidth, height: el.videoHeight });
          }
          if (pendingResumeRef.current) {
            const { time, play } = pendingResumeRef.current;
            pendingResumeRef.current = null;
            if (time > 0) {
              try {
                el.currentTime = dur > 0 ? Math.min(time, Math.max(0, dur - 0.1)) : time;
              } catch {
                // Ignore
              }
            }
            if (play) {
              try {
                const p = el.play();
                if (p && typeof p.catch === 'function') p.catch(() => {});
              } catch {
                // Ignore
              }
            }
          }
        }}
        onDurationChange={(e) => {
          const dur = safeFiniteDuration(e.currentTarget.duration);
          if (dur > 0) setDuration(dur);
        }}
        onResize={(e) => {
          const el = e.currentTarget;
          if (el.videoWidth > 0 && el.videoHeight > 0) {
            setDecodedDims({ width: el.videoWidth, height: el.videoHeight });
          }
        }}
        onTimeUpdate={(e) => {
          const el = e.currentTarget;
          if (scrubbingPointerIdRef.current === null && Number.isFinite(el.currentTime)) {
            const nextTime = Math.max(0, el.currentTime);
            setCurrentTime(nextTime);
            if (nextTime > lastProgressTimeRef.current + 0.05) {
              lastProgressTimeRef.current = nextTime;
              hasDecodedFrameRef.current = true;
              setIsBuffering(false);
            }
          }
          if (el.buffered && el.buffered.length > 0) {
            try {
              setBufferedEnd(el.buffered.end(el.buffered.length - 1));
            } catch {
              // Ignore
            }
          }
        }}
        onProgress={(e) => {
          const el = e.currentTarget;
          if (el.buffered && el.buffered.length > 0) {
            try {
              setBufferedEnd(el.buffered.end(el.buffered.length - 1));
            } catch {
              // Ignore
            }
          }
        }}
        onLoadedData={() => {
          hasDecodedFrameRef.current = true;
          setIsBuffering(false);
        }}
        onPlay={() => {
          setIsPlaying(true);
        }}
        onPlaying={() => {
          hasDecodedFrameRef.current = true;
          setIsPlaying(true);
          setIsBuffering(false);
          setSwitchingQualityLabel(null);
          if (enableResilientRetry) handleResilientPlaying();
          onPlayingRef.current?.();
        }}
        onCanPlay={() => {
          setIsBuffering(false);
          if (enableResilientRetry) handleResilientPlaying();
          onCanPlayRef.current?.();
        }}
        onWaiting={() => {
          setIsBuffering(true);
        }}
        onStalled={(e) => {
          const el = e.currentTarget;
          if (!el.paused && !el.ended && el.readyState < 3) {
            setIsBuffering(true);
          }
        }}
        onPause={() => {
          setIsPlaying(false);
          setIsBuffering(false);
        }}
        onEnded={() => {
          setIsPlaying(false);
          setIsBuffering(false);
          setControlsVisible(true);
        }}
        onError={handleNativeVideoError}
        className={isFullscreen ? 'w-full h-full bg-black object-contain' : videoClassName}
      />

      {/* Center Buffering Spinner */}
      {!hideOverlays && isBuffering && (
        <div className="pointer-events-none absolute inset-0 flex items-center justify-center z-10">
          <div className="win-acrylic-dark inline-flex items-center gap-2 px-3.5 py-2 rounded-full text-[12px] font-medium text-white">
            <span className="w-3.5 h-3.5 rounded-full border-2 border-white/30 border-t-white animate-spin motion-reduce:animate-none" />
            <span>{switchingQualityLabel ? `切换至 ${switchingQualityLabel}…` : '缓冲中…'}</span>
          </div>
        </div>
      )}

      {/* Center Calm Play Affordance when paused before first play */}
      {!hideOverlays && !isPlaying && !isBuffering && currentTime < 0.05 && !qualityMenuOpen && !speedMenuOpen && (
        <div className="pointer-events-none absolute inset-0 flex items-center justify-center z-10">
          <button
            type="button"
            aria-label="播放视频"
            onClick={(e) => {
              e.stopPropagation();
              togglePlay();
            }}
            className="pointer-events-auto win-acrylic-dark charkle-pressable w-14 h-14 rounded-full inline-flex items-center justify-center text-white shadow-[0_12px_32px_rgba(0,0,0,0.45)] hover:brightness-115 cursor-pointer"
          >
            <Play24Filled className="w-6 h-6 translate-x-[1.5px]" />
          </button>
        </div>
      )}

      {/* Top-Right Floating Actions (e.g. Set Cover Frame / Embed Mode Switch) */}
      {!hideOverlays && topRightActions && (
        <div
          className={[
            'absolute top-2.5 right-2.5 z-20 flex items-center gap-1.5 transition-opacity duration-[167ms] ease-[var(--win-ease-out)]',
            showChrome ? 'opacity-100' : 'opacity-0 pointer-events-none',
          ].join(' ')}
          onClick={(e) => e.stopPropagation()}
        >
          {topRightActions}
        </div>
      )}

      {/* Stage-Scoped Fluent 2 Quality Selector Flyout (works in both Windowed & Fullscreen!) */}
      {!hideOverlays && qualityMenuOpen && (
        <div
          role="menu"
          data-testid="charkle-player-quality-menu"
          data-charkle-popover-open="true"
          onClick={(e) => e.stopPropagation()}
          onMouseDown={(e) => e.stopPropagation()}
          className="win-acrylic-dark absolute bottom-[58px] right-3 z-30 w-[236px] max-h-[min(320px,calc(100%-84px))] overflow-y-auto charkle-scroll rounded-[var(--win-radius-overlay)] p-1.5 shadow-[0_12px_36px_rgba(0,0,0,0.55)]"
        >
          <div className="px-2.5 py-1 flex items-center justify-between text-[11px] font-medium text-white/60">
            <span>画质清晰度</span>
            {account?.signedIn && (
              <span className="truncate max-w-[120px] text-white/75">
                {account.vipLabel || account.displayName || '已登录'}
              </span>
            )}
          </div>

          {/* Adaptive (DASH / HLS) options */}
          {useAdaptiveEngine && adaptiveTracks.length > 0 && (
            <>
              <button
                type="button"
                role="menuitemradio"
                aria-checked={adaptiveAuto}
                data-testid="quality-option-auto"
                onClick={handleSelectAdaptiveAuto}
                className="w-full min-h-[30px] px-2.5 py-1 flex items-center gap-2 rounded-[var(--win-radius-control)] text-left text-[12.5px] text-white hover:bg-white/12 transition-colors duration-[83ms] cursor-pointer"
              >
                <span className="w-3.5 h-3.5 inline-flex items-center justify-center shrink-0">
                  {adaptiveAuto && <Checkmark16Regular className="w-3.5 h-3.5 text-[var(--accent)]" />}
                </span>
                <span className="flex-1 truncate font-medium">自动选择</span>
                <span className="text-[10.5px] text-white/55 charkle-mono shrink-0">ABR</span>
              </button>

              {adaptiveTracks.map((choice) => {
                const selected = !adaptiveAuto && activeAdaptiveKey === choice.key;
                return (
                  <button
                    key={choice.key}
                    type="button"
                    role="menuitemradio"
                    aria-checked={selected}
                    data-testid={`quality-option-${choice.height}${choice.fps && choice.fps >= 50 ? '-60' : ''}`}
                    onClick={() => handleSelectAdaptiveTrack(choice)}
                    className="w-full min-h-[30px] px-2.5 py-1 flex items-center gap-2 rounded-[var(--win-radius-control)] text-left text-[12.5px] text-white hover:bg-white/12 transition-colors duration-[83ms] cursor-pointer"
                  >
                    <span className="w-3.5 h-3.5 inline-flex items-center justify-center shrink-0">
                      {selected && <Checkmark16Regular className="w-3.5 h-3.5 text-[var(--accent)]" />}
                    </span>
                    <span className="flex-1 truncate font-medium">{choice.label}</span>
                    {choice.codec && (
                      <span className="px-1.5 py-0.5 rounded-[4px] bg-white/10 text-[10px] font-semibold text-white/75 charkle-mono shrink-0">
                        {choice.codec}
                      </span>
                    )}
                  </button>
                );
              })}
            </>
          )}

          {/* Progressive Multi-Resolution Stream Options (Douyin / YouTube progressive / Bilibili fallback) */}
          {!useAdaptiveEngine && selectableProgressiveStreams.length > 0 && (
            <>
              {selectableProgressiveStreams.map((item) => {
                const selected = item.index === activeDirectStreamIndex;
                return (
                  <button
                    key={item.stream.id ?? `${item.index}:${item.stream.url}`}
                    type="button"
                    role="menuitemradio"
                    aria-checked={selected}
                    data-testid={`quality-option-prog-${item.index}`}
                    onClick={() => handleSelectProgressiveStream(item.index, item.stream.height)}
                    className="w-full min-h-[30px] px-2.5 py-1 flex items-center gap-2 rounded-[var(--win-radius-control)] text-left text-[12.5px] text-white hover:bg-white/12 transition-colors duration-[83ms] cursor-pointer"
                  >
                    <span className="w-3.5 h-3.5 inline-flex items-center justify-center shrink-0">
                      {selected && <Checkmark16Regular className="w-3.5 h-3.5 text-[var(--accent)]" />}
                    </span>
                    <span className="flex-1 truncate font-medium">{item.label}</span>
                    {item.stream.codec && (
                      <span className="px-1.5 py-0.5 rounded-[4px] bg-white/10 text-[10px] font-semibold text-white/75 charkle-mono shrink-0">
                        {item.stream.codec}
                      </span>
                    )}
                  </button>
                );
              })}
            </>
          )}

          {/* Locked Higher Resolutions (Login / VIP gated) */}
          {lockedQualities.length > 0 && (
            <>
              {(adaptiveTracks.length > 0 || selectableProgressiveStreams.length > 0) && (
                <div className="h-px my-1 mx-2 bg-white/12" />
              )}
              {lockedQualities.map((locked) => (
                <button
                  key={locked.id}
                  type="button"
                  data-testid={`quality-locked-${locked.id}`}
                  onClick={() => {
                    if (platform && onRequestPlatformLogin) {
                      setQualityMenuOpen(false);
                      onRequestPlatformLogin(platform);
                    }
                  }}
                  disabled={!platform || !onRequestPlatformLogin}
                  className="w-full min-h-[30px] px-2.5 py-1 flex items-center gap-2 rounded-[var(--win-radius-control)] text-left text-[12.5px] text-white/70 hover:bg-white/10 hover:text-white disabled:opacity-55 transition-colors duration-[83ms] cursor-pointer"
                >
                  <LockClosed16Regular className="w-3.5 h-3.5 text-amber-300/90 shrink-0" />
                  <span className="flex-1 truncate">{locked.label}</span>
                  <span className="px-1.5 py-0.5 rounded-[4px] bg-amber-400/20 text-[10px] font-semibold text-amber-200 shrink-0">
                    {locked.badge || (locked.requiresLogin ? '需登录' : '需大会员')}
                  </span>
                </button>
              ))}
              {platform && onRequestPlatformLogin && !account?.signedIn && (
                <button
                  type="button"
                  data-testid="quality-menu-login-btn"
                  onClick={() => {
                    setQualityMenuOpen(false);
                    onRequestPlatformLogin(platform);
                  }}
                  className="mt-1 w-full min-h-[30px] px-2.5 py-1.5 flex items-center justify-center gap-1.5 rounded-[var(--win-radius-control)] bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[12px] font-semibold transition-colors duration-[83ms] cursor-pointer"
                >
                  <Person16Regular className="w-3.5 h-3.5" />
                  <span>登录 {platformDisplayName(platform)} 解锁高清</span>
                </button>
              )}
            </>
          )}

          {/* Local Downloaded Bookmark Quality Action */}
          {onRequestRedownloadQuality && (
            <>
              {(adaptiveTracks.length > 0 ||
                selectableProgressiveStreams.length > 0 ||
                lockedQualities.length > 0) && <div className="h-px my-1 mx-2 bg-white/12" />}
              {inferredLocalQualityText && (
                <div className="px-2.5 py-1 flex items-center gap-2 text-[12px] text-white/85">
                  <Checkmark16Regular className="w-3.5 h-3.5 text-[var(--accent)] shrink-0" />
                  <span className="truncate">当前文件 · {inferredLocalQualityText}</span>
                </div>
              )}
              <button
                type="button"
                data-testid="quality-menu-redownload-btn"
                onClick={() => {
                  setQualityMenuOpen(false);
                  onRequestRedownloadQuality();
                }}
                className="w-full min-h-[30px] px-2.5 py-1 flex items-center gap-2 rounded-[var(--win-radius-control)] text-left text-[12.5px] text-white hover:bg-white/12 transition-colors duration-[83ms] cursor-pointer"
              >
                <ArrowDownload16Regular className="w-3.5 h-3.5 text-white/80 shrink-0" />
                <span className="flex-1 truncate">切换清晰度 / 重新下载</span>
              </button>
            </>
          )}
        </div>
      )}

      {/* Stage-Scoped Fluent 2 Playback Speed Flyout */}
      {!hideOverlays && speedMenuOpen && (
        <div
          role="menu"
          data-testid="charkle-player-speed-menu"
          data-charkle-popover-open="true"
          onClick={(e) => e.stopPropagation()}
          onMouseDown={(e) => e.stopPropagation()}
          className="win-acrylic-dark absolute bottom-[58px] right-12 z-30 w-[132px] rounded-[var(--win-radius-overlay)] p-1.5 shadow-[0_12px_36px_rgba(0,0,0,0.55)]"
        >
          <div className="px-2 py-1 text-[11px] font-medium text-white/60">播放倍速</div>
          {PLAYBACK_RATES.map((rate) => {
            const active = Math.abs(playbackRate - rate) < 0.01;
            return (
              <button
                key={rate}
                type="button"
                role="menuitemradio"
                aria-checked={active}
                data-testid={`speed-option-${rate}`}
                onClick={() => {
                  setPlaybackRate(rate);
                  setSpeedMenuOpen(false);
                }}
                className="w-full min-h-[28px] px-2 py-1 flex items-center gap-2 rounded-[var(--win-radius-control)] text-left text-[12.5px] text-white hover:bg-white/12 transition-colors duration-[83ms] cursor-pointer"
              >
                <span className="w-3.5 h-3.5 inline-flex items-center justify-center shrink-0">
                  {active && <Checkmark16Regular className="w-3.5 h-3.5 text-[var(--accent)]" />}
                </span>
                <span className="charkle-mono font-medium">
                  {rate === 1 ? '1.0x 正常' : `${rate}x`}
                </span>
              </button>
            );
          })}
        </div>
      )}

      {/* Bottom Fluent 2 Control Bar */}
      {!hideOverlays && (
        <div
          data-testid="charkle-player-controls"
          onClick={(e) => e.stopPropagation()}
          style={{
            background:
              'linear-gradient(to top, rgba(0, 0, 0, 0.80) 0%, rgba(0, 0, 0, 0.42) 60%, rgba(0, 0, 0, 0) 100%)',
          }}
          className={[
            'absolute inset-x-0 bottom-0 z-20 pt-6 pb-2 px-3 flex flex-col gap-1.5 transition-opacity duration-[167ms] ease-[var(--win-ease-out)]',
            showChrome ? 'opacity-100' : 'opacity-0 pointer-events-none',
          ].join(' ')}
        >
          {/* Scrubber Timeline with Buffered Bar & Saved Clip Markers */}
          <div
            ref={progressBarRef}
            role="slider"
            tabIndex={0}
            data-testid="charkle-player-scrubber"
            aria-label="视频播放进度"
            aria-valuemin={0}
            aria-valuemax={Math.round(duration)}
            aria-valuenow={Math.round(currentTime)}
            onPointerDown={handleScrubPointerDown}
            onPointerMove={handleScrubPointerMove}
            onPointerUp={handleScrubPointerUp}
            onPointerCancel={handleScrubPointerUp}
            onPointerLeave={() => {
              if (scrubbingPointerIdRef.current === null) setScrubHover(null);
            }}
            onKeyDown={(e) => {
              if (e.key === 'ArrowLeft') {
                e.preventDefault();
                e.stopPropagation();
                seekToSeconds(currentTime - 5);
              } else if (e.key === 'ArrowRight') {
                e.preventDefault();
                e.stopPropagation();
                seekToSeconds(currentTime + 5);
              } else if (e.key === 'Home') {
                e.preventDefault();
                e.stopPropagation();
                seekToSeconds(0);
              } else if (e.key === 'End') {
                e.preventDefault();
                e.stopPropagation();
                seekToSeconds(duration);
              }
            }}
            className="group/scrub relative h-4 flex items-center cursor-pointer outline-none"
          >
            {/* Hover Timestamp Pill */}
            {scrubHover && duration > 0 && (
              <div
                style={{ left: `${Math.max(4, Math.min(96, scrubHover.ratio * 100))}%` }}
                className="pointer-events-none absolute -top-7 -translate-x-1/2 px-1.5 py-0.5 rounded-[4px] bg-black/85 border border-white/15 text-[11px] font-semibold text-white charkle-mono charkle-tabular whitespace-nowrap"
              >
                {formatVideoTimestamp(scrubHover.time)}
              </div>
            )}

            {/* Track Background */}
            <div className="relative w-full h-[3px] group-hover/scrub:h-[5px] rounded-full bg-white/25 overflow-hidden transition-[height] duration-[83ms]">
              {/* Buffered Range */}
              <div
                style={{ width: `${bufferedRatio * 100}%` }}
                className="absolute inset-y-0 left-0 bg-white/35 rounded-full"
              />
              {/* Saved Clip Markers */}
              {duration > 0 &&
                clipAnnotations.map((clip) => {
                  const leftPct = Math.max(0, Math.min(100, (clip.startSeconds / duration) * 100));
                  const widthPct = Math.max(
                    0.8,
                    Math.min(100 - leftPct, ((clip.endSeconds - clip.startSeconds) / duration) * 100),
                  );
                  return (
                    <Tooltip key={clip.id} content={clip.title || clip.note || '片段标记'} side="top">
                      <span
                        style={{
                          left: `${leftPct}%`,
                          width: `${widthPct}%`,
                          backgroundColor: clip.colorHex || '#F59E0B',
                        }}
                        className="absolute inset-y-0 opacity-85"
                      />
                    </Tooltip>
                  );
                })}
              {/* Played Fill */}
              <div
                style={{ width: `${progressRatio * 100}%` }}
                className="absolute inset-y-0 left-0 bg-[var(--accent)] rounded-full"
              />
            </div>

            {/* Scrubber Thumb */}
            <span
              style={{ left: `${progressRatio * 100}%` }}
              className={[
                'pointer-events-none absolute top-1/2 -translate-x-1/2 -translate-y-1/2 w-3 h-3 rounded-full bg-white shadow-[0_1px_4px_rgba(0,0,0,0.65)] ring-2 ring-[var(--accent)] transition-opacity duration-[83ms]',
                scrubHover || scrubbingPointerIdRef.current !== null
                  ? 'opacity-100'
                  : 'opacity-0 group-hover/scrub:opacity-100',
              ].join(' ')}
            />
          </div>

          {/* Control Buttons Row */}
          <div className="flex items-center justify-between gap-2 text-white">
            {/* Left Cluster: Play/Pause, Frame Step, Volume, Timecode */}
            <div className="flex items-center gap-1 min-w-0">
              <Tooltip content={isPlaying ? '暂停' : '播放'} shortcut="Space / K" side="top">
                <button
                  type="button"
                  data-testid="charkle-player-play-toggle"
                  aria-label={isPlaying ? '暂停' : '播放'}
                  onClick={togglePlay}
                  className="charkle-pressable h-7 w-7 rounded-[var(--win-radius-control)] hover:bg-white/15 inline-flex items-center justify-center text-white cursor-pointer"
                >
                  {isPlaying ? (
                    <Pause16Filled className="w-4 h-4" />
                  ) : (
                    <Play16Filled className="w-4 h-4 translate-x-[0.5px]" />
                  )}
                </button>
              </Tooltip>

              {/* Frame-by-frame step buttons for design/motion inspection */}
              <Tooltip content="上一帧" shortcut="," side="top">
                <button
                  type="button"
                  aria-label="上一帧"
                  onClick={() => stepFrame(-1)}
                  className="charkle-pressable hidden sm:inline-flex h-7 w-6 rounded-[var(--win-radius-control)] hover:bg-white/15 items-center justify-center text-white/80 hover:text-white cursor-pointer"
                >
                  <Previous16Regular className="w-3.5 h-3.5" />
                </button>
              </Tooltip>
              <Tooltip content="下一帧" shortcut="." side="top">
                <button
                  type="button"
                  aria-label="下一帧"
                  onClick={() => stepFrame(1)}
                  className="charkle-pressable hidden sm:inline-flex h-7 w-6 rounded-[var(--win-radius-control)] hover:bg-white/15 items-center justify-center text-white/80 hover:text-white cursor-pointer"
                >
                  <Next16Regular className="w-3.5 h-3.5" />
                </button>
              </Tooltip>

              {/* Volume Mute + Compact Slider */}
              <div
                className="flex items-center gap-1"
                onMouseEnter={() => setVolumeHover(true)}
                onMouseLeave={() => setVolumeHover(false)}
              >
                <Tooltip content={muted || volume === 0 ? '取消静音' : '静音'} shortcut="M" side="top">
                  <button
                    type="button"
                    data-testid="charkle-player-mute-toggle"
                    aria-label={muted || volume === 0 ? '取消静音' : '静音'}
                    onClick={toggleMute}
                    className="charkle-pressable h-7 w-7 rounded-[var(--win-radius-control)] hover:bg-white/15 inline-flex items-center justify-center text-white/90 hover:text-white cursor-pointer"
                  >
                    {muted || volume === 0 ? (
                      <SpeakerMute16Regular className="w-4 h-4" />
                    ) : volume < 0.5 ? (
                      <Speaker116Regular className="w-4 h-4" />
                    ) : (
                      <Speaker216Regular className="w-4 h-4" />
                    )}
                  </button>
                </Tooltip>
                <div
                  className={[
                    'overflow-hidden flex items-center transition-[width,opacity] duration-[120ms]',
                    volumeHover ? 'w-16 opacity-100 mr-1' : 'w-0 opacity-0',
                  ].join(' ')}
                >
                  <input
                    type="range"
                    aria-label="音量"
                    min={0}
                    max={1}
                    step={0.05}
                    value={muted ? 0 : volume}
                    onChange={(e) => handleVolumeChange(Number(e.target.value))}
                    className="w-16 h-1 accent-[var(--accent)] cursor-pointer"
                  />
                </div>
              </div>

              {/* Monospaced Timecode */}
              <span
                data-testid="charkle-player-timecode"
                className="ml-1 text-[11.5px] font-medium charkle-mono charkle-tabular text-white/90 whitespace-nowrap"
              >
                {formatVideoTimestamp(currentTime)}
                <span className="text-white/45 mx-1">/</span>
                <span className="text-white/75">{formatVideoTimestamp(duration)}</span>
              </span>
            </div>

            {/* Right Cluster: Quality Selector, Speed Selector, PiP, Fullscreen */}
            <div className="flex items-center gap-1 shrink-0">
              {/* Quality Pill / Selector */}
              {qualityTriggerLabel && (
                <Tooltip
                  content={
                    hasInteractiveQualityMenu
                      ? '切换视频清晰度'
                      : `当前清晰度 ${qualityTriggerLabel}`
                  }
                  side="top"
                >
                  <button
                    type="button"
                    data-testid="charkle-player-quality-btn"
                    disabled={!hasInteractiveQualityMenu}
                    onClick={() => {
                      if (!hasInteractiveQualityMenu) return;
                      setSpeedMenuOpen(false);
                      setQualityMenuOpen((v) => !v);
                    }}
                    className={[
                      'charkle-pressable h-7 px-2 rounded-[var(--win-radius-control)] inline-flex items-center gap-1 text-[11.5px] font-semibold whitespace-nowrap transition-colors duration-[83ms]',
                      hasInteractiveQualityMenu
                        ? qualityMenuOpen
                          ? 'bg-white/22 text-white cursor-pointer'
                          : 'bg-white/10 hover:bg-white/18 text-white cursor-pointer'
                        : 'bg-white/8 text-white/80 cursor-default',
                    ].join(' ')}
                  >
                    <span>{qualityTriggerLabel}</span>
                    {lockedQualities.length > 0 && !account?.signedIn && (
                      <LockClosed16Regular className="w-3 h-3 text-amber-300/90" />
                    )}
                  </button>
                </Tooltip>
              )}

              {/* Playback Speed Selector */}
              <Tooltip content="播放倍速" side="top">
                <button
                  type="button"
                  data-testid="charkle-player-speed-btn"
                  onClick={() => {
                    setQualityMenuOpen(false);
                    setSpeedMenuOpen((v) => !v);
                  }}
                  className={[
                    'charkle-pressable h-7 px-2 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[11.5px] font-semibold charkle-mono transition-colors duration-[83ms] cursor-pointer',
                    speedMenuOpen || playbackRate !== 1
                      ? 'bg-white/18 text-white'
                      : 'hover:bg-white/15 text-white/85 hover:text-white',
                  ].join(' ')}
                >
                  {formatRateLabel(playbackRate)}
                </button>
              </Tooltip>

              {/* Picture-in-Picture */}
              {supportsPiP && (
                <Tooltip content="画中画" side="top">
                  <button
                    type="button"
                    aria-label="画中画"
                    onClick={() => void togglePiP()}
                    className="charkle-pressable h-7 w-7 rounded-[var(--win-radius-control)] hover:bg-white/15 inline-flex items-center justify-center text-white/85 hover:text-white cursor-pointer"
                  >
                    <PictureInPictureEnter16Regular className="w-4 h-4" />
                  </button>
                </Tooltip>
              )}

              {/* Fullscreen */}
              <Tooltip content={isFullscreen ? '退出全屏' : '全屏播放'} shortcut="F" side="top">
                <button
                  type="button"
                  data-testid="charkle-player-fullscreen-btn"
                  aria-label={isFullscreen ? '退出全屏' : '全屏播放'}
                  onClick={() => void toggleFullscreen()}
                  className="charkle-pressable h-7 w-7 rounded-[var(--win-radius-control)] hover:bg-white/15 inline-flex items-center justify-center text-white/90 hover:text-white cursor-pointer"
                >
                  {isFullscreen ? (
                    <FullScreenMinimize16Regular className="w-4 h-4" />
                  ) : (
                    <FullScreenMaximize16Regular className="w-4 h-4" />
                  )}
                </button>
              </Tooltip>
            </div>
          </div>
        </div>
      )}
    </div>
  );
};

export interface WaitingLoginBannerProps {
  platform: VideoAuthPlatform;
  checking: boolean;
  onCheckNow: () => void;
  onDismiss: () => void;
}

/**
 * Compact dark-acrylic in-player banner displayed while waiting for the user to finish
 * signing into Bilibili / YouTube / Douyin to unlock 1080P/4K streaming.
 */
export const VideoPlayerLoginWaitBanner: React.FC<WaitingLoginBannerProps> = ({
  platform,
  checking,
  onCheckNow,
  onDismiss,
}) => (
  <div
    data-testid="streaming-login-wait-banner"
    onClick={(e) => e.stopPropagation()}
    className="win-acrylic-dark absolute top-2.5 left-2.5 z-20 inline-flex items-center gap-2 px-3 py-1.5 rounded-full text-[11.5px] font-medium text-white shadow-[0_6px_20px_rgba(0,0,0,0.45)]"
  >
    <Person16Regular className="w-3.5 h-3.5 text-[var(--accent)] shrink-0" />
    <span>请在弹出的 {platformDisplayName(platform)} 窗口完成登录</span>
    <button
      type="button"
      disabled={checking}
      onClick={onCheckNow}
      className="charkle-pressable inline-flex items-center gap-1 px-2 py-0.5 rounded-full bg-[var(--accent)] hover:bg-[var(--accent-hover)] text-[var(--accent-text)] text-[11px] font-semibold disabled:opacity-60 cursor-pointer"
    >
      <ArrowClockwise16Regular className="w-3 h-3" />
      <span>{checking ? '检测中…' : '刷新画质'}</span>
    </button>
    <button
      type="button"
      onClick={onDismiss}
      className="text-white/60 hover:text-white text-[11px] px-1 cursor-pointer"
    >
      关闭
    </button>
  </div>
);
