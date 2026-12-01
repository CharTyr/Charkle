import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  Add16Regular,
  ArrowBidirectionalLeftRight16Regular,
  ArrowRepeatAll16Filled,
  ArrowRepeatAll16Regular,
  Bookmark16Regular,
  Camera16Regular,
  Checkmark16Regular,
  Clock16Regular,
  Delete16Regular,
  Dismiss16Regular,
  Edit16Regular,
  Flag16Filled,
  Flag16Regular,
  Pause16Filled,
  Play16Filled,
  VideoClip16Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import {
  AnimatePresence,
  Button,
  Tooltip,
  WIN_TRANSITION_EXIT,
  WIN_TRANSITION_FAST,
  WIN_TRANSITION_NORMAL,
  m,
} from '../../design-system';
import { useCoordinatorStore, useLibraryStore } from '../../stores';
import {
  formatVideoClipRange,
  formatVideoTimestamp,
  getVideoClipAnnotations,
  parseVideoTimestamp,
  sanitizeClipColorHex,
  type AssetRecord,
  type VideoClipAnnotation,
} from '../../types/domain';

/** Curated studio marker colors strictly avoiding violet/magenta hues (DESIGN.md). */
export const CLIP_MARKER_COLORS = [
  { hex: '#2A60E0', label: '钴蓝' },
  { hex: '#D97706', label: '琥珀' },
  { hex: '#16A34A', label: '松绿' },
  { hex: '#DC2626', label: '陶红' },
  { hex: '#64748B', label: '岩灰' },
] as const;

export interface CapturedClipThumb {
  imageBase64: string;
  dataUrl: string;
  timestampSeconds: number;
}

/**
 * Captures a bounded (`<= 480px` longest side) JPEG keyframe thumbnail from an HTML5 `<video>`
 * element for a clip annotation without triggering network requests.
 */
export function captureVideoElementClipThumbJpeg(
  video: HTMLVideoElement | null,
): CapturedClipThumb | null {
  if (!video) return null;
  const vw = video.videoWidth || 0;
  const vh = video.videoHeight || 0;
  if (vw <= 0 || vh <= 0) return null;

  const maxSide = 480;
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
    const dataUrl = canvas.toDataURL('image/jpeg', 0.85);
    if (!dataUrl || !dataUrl.startsWith('data:image/jpeg;base64,')) {
      return null;
    }
    const base64 = dataUrl.slice('data:image/jpeg;base64,'.length);
    if (!base64) return null;
    const ts = Number.isFinite(video.currentTime) ? Math.max(0, video.currentTime) : 0;
    return { imageBase64: base64, dataUrl, timestampSeconds: ts };
  } catch {
    return null;
  } finally {
    canvas.width = 0;
    canvas.height = 0;
  }
}

function withClipThumbCacheBust(url: string, version?: string | number | null): string {
  if (version == null || version === '' || url.startsWith('data:') || url.startsWith('blob:')) {
    return url;
  }
  const sep = url.includes('?') ? '&' : '?';
  return `${url}${sep}v=${encodeURIComponent(String(version))}`;
}

function formatClipSpanSeconds(startSeconds: number, endSeconds: number): string {
  const span = Math.max(0, endSeconds - startSeconds);
  if (span < 60) {
    return `${Math.max(1, Math.round(span))}s`;
  }
  return formatVideoTimestamp(span);
}

function formatTimestampForInput(seconds: number, duration: number): string {
  const safe = Math.max(0, Number.isFinite(seconds) ? seconds : 0);
  if (duration > 0 && duration < 3) {
    const tenths = Math.round(safe * 10) / 10;
    const mins = Math.floor(tenths / 60);
    const rem = tenths - mins * 60;
    const whole = Math.floor(rem);
    const frac = Math.round((rem - whole) * 10);
    return frac > 0
      ? `${String(mins).padStart(2, '0')}:${String(whole).padStart(2, '0')}.${frac}`
      : formatVideoTimestamp(tenths);
  }
  return formatVideoTimestamp(safe);
}

function computeMinClipSpan(duration: number): number {
  if (duration <= 0) return 1;
  if (duration >= 3) return 1;
  return Math.max(0.1, Math.round(duration * 0.1 * 10) / 10);
}

function clampNumber(value: number, min: number, max: number): number {
  return Math.max(min, Math.min(max, value));
}

function isEditableKeyboardTarget(target: EventTarget | null): boolean {
  if (!(target instanceof HTMLElement)) return false;
  const tag = target.tagName;
  if (tag === 'INPUT' || tag === 'TEXTAREA' || tag === 'SELECT') return true;
  if (target.isContentEditable) return true;
  return Boolean(target.closest('[contenteditable="true"]'));
}

const TIMELINE_RULER_TICKS = [10, 20, 30, 40, 50, 60, 70, 80, 90] as const;

interface ActiveClipPlayback {
  clipId: string;
  startSeconds: number;
  endSeconds: number;
  loop: boolean;
}

type TrimDragMode = 'start' | 'end' | 'move' | 'scrub';
type TrimHoverPart = 'start' | 'end' | 'move' | null;
type FlashHandleSide = 'start' | 'end' | null;

interface ActiveDragSession {
  mode: TrimDragMode;
  pointerId: number;
  originClientX: number;
  originSec: number;
  initialStart: number;
  initialEnd: number;
  currentStart: number;
  currentEnd: number;
  hasMoved: boolean;
  captureTarget: HTMLElement | null;
}

export interface VideoClipAnnotationPanelProps {
  asset: AssetRecord;
  /** Live HTML5 `<video>` element attached to this detail page (null before local download). */
  videoElement: HTMLVideoElement | null;
  /** True when the local video is playable and manual clip capture/seeking is enabled. */
  canCaptureClips: boolean;
  /** Fallback duration in seconds before `<video>` metadata loads. */
  fallbackDurationSeconds?: number | null;
  /** Layout variant: embedded inside an elevated detail card or standalone Quick Look video stage. */
  surface?: 'card' | 'stage';
}

/**
 * Non-destructive video clip annotation studio embedded inside video detail pages (Bilibili,
 * YouTube, Douyin, generic web video bookmarks after download, and local `.video` assets):
 * - Clear 2-mode workflow: calm Browse Mode (`+ 标记片段`) -> focused Marking Mode (`设为起点` / `设为终点` + `I`/`O` shortcuts)
 * - Direct-manipulation NLE range trimmer with draggable left/right handles ("拉手"), slideable
 *   selection window, live video frame scrubbing, floating timestamp callouts, and one-shot entry motion cues
 * - Persistent clip list with instant seek, bounded segment playback, and single-clip loop mode
 */
export const VideoClipAnnotationPanel: React.FC<VideoClipAnnotationPanelProps> = ({
  asset,
  videoElement,
  canCaptureClips,
  fallbackDurationSeconds,
  surface = 'card',
}) => {
  const upsertVideoClipAnnotation = useLibraryStore((s) => s.upsertVideoClipAnnotation);
  const deleteVideoClipAnnotation = useLibraryStore((s) => s.deleteVideoClipAnnotation);
  const pendingVideoClipSeek = useCoordinatorStore((s) => s.pendingVideoClipSeek);
  const clearPendingVideoClipSeek = useCoordinatorStore((s) => s.clearPendingVideoClipSeek);
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const clips = useMemo(() => getVideoClipAnnotations(asset), [asset]);

  const [currentTime, setCurrentTime] = useState(0);
  const [videoDuration, setVideoDuration] = useState(0);
  const [isPlaying, setIsPlaying] = useState(false);

  const [editorOpen, setEditorOpen] = useState(false);
  const [trimSessionId, setTrimSessionId] = useState(0);
  const [editingClipId, setEditingClipId] = useState<string | null>(null);
  const [startText, setStartText] = useState('00:00');
  const [endText, setEndText] = useState('00:05');
  const [titleDraft, setTitleDraft] = useState('');
  const [noteDraft, setNoteDraft] = useState('');
  const [colorHex, setColorHex] = useState<string>(CLIP_MARKER_COLORS[0].hex);
  const [draftThumbBase64, setDraftThumbBase64] = useState<string | null>(null);
  const [draftThumbDataUrl, setDraftThumbDataUrl] = useState<string | null>(null);
  const [editingHadThumb, setEditingHadThumb] = useState(false);
  const [composerThumbFailed, setComposerThumbFailed] = useState(false);
  const [validationError, setValidationError] = useState<string | null>(null);
  const [saving, setSaving] = useState(false);
  const [deletingId, setDeletingId] = useState<string | null>(null);

  const [dragMode, setDragMode] = useState<TrimDragMode | null>(null);
  const [dragRange, setDragRange] = useState<{ start: number; end: number } | null>(null);
  const [hoveredPart, setHoveredPart] = useState<TrimHoverPart>(null);
  const [flashHandle, setFlashHandle] = useState<FlashHandleSide>(null);

  const [activePlayback, setActivePlayback] = useState<ActiveClipPlayback | null>(null);
  const [failedThumbIds, setFailedThumbIds] = useState<Record<string, boolean>>({});

  const activeAssetIdRef = useRef(asset.id);
  activeAssetIdRef.current = asset.id;
  const activePlaybackRef = useRef<ActiveClipPlayback | null>(null);
  activePlaybackRef.current = activePlayback;
  const programmaticSeekUntilRef = useRef<number>(0);
  const suppressTimelineClickUntilRef = useRef<number>(0);
  const timelineRef = useRef<HTMLDivElement | null>(null);
  const dragSessionRef = useRef<ActiveDragSession | null>(null);
  const flashRafRef = useRef<number | null>(null);
  const flashTimerRef = useRef<number | null>(null);
  const pendingSeekThumbCleanupRef = useRef<(() => void) | null>(null);
  const manualThumbLockedRef = useRef<boolean>(false);
  const editingHadThumbRef = useRef<boolean>(false);
  editingHadThumbRef.current = editingHadThumb;

  const effectiveDuration = useMemo(() => {
    if (Number.isFinite(videoDuration) && videoDuration > 0) return videoDuration;
    if (
      typeof fallbackDurationSeconds === 'number' &&
      Number.isFinite(fallbackDurationSeconds) &&
      fallbackDurationSeconds > 0
    ) {
      return fallbackDurationSeconds;
    }
    if (
      typeof asset.durationSeconds === 'number' &&
      Number.isFinite(asset.durationSeconds) &&
      asset.durationSeconds > 0
    ) {
      return asset.durationSeconds;
    }
    const maxClipEnd = clips.reduce((acc, c) => Math.max(acc, c.endSeconds), 0);
    return maxClipEnd > 0 ? maxClipEnd : 0;
  }, [videoDuration, fallbackDurationSeconds, asset.durationSeconds, clips]);

  const effectiveDurationRef = useRef(effectiveDuration);
  effectiveDurationRef.current = effectiveDuration;
  const videoElementRef = useRef(videoElement);
  videoElementRef.current = videoElement;

  const clearPendingSeekThumbCapture = useCallback(() => {
    if (pendingSeekThumbCleanupRef.current) {
      pendingSeekThumbCleanupRef.current();
      pendingSeekThumbCleanupRef.current = null;
    }
  }, []);

  const clearFlashHandleTimers = useCallback(() => {
    if (flashRafRef.current != null) {
      window.cancelAnimationFrame(flashRafRef.current);
      flashRafRef.current = null;
    }
    if (flashTimerRef.current != null) {
      window.clearTimeout(flashTimerRef.current);
      flashTimerRef.current = null;
    }
  }, []);

  const triggerHandleFlash = useCallback(
    (side: Exclude<FlashHandleSide, null>) => {
      clearFlashHandleTimers();
      setFlashHandle(null);
      flashRafRef.current = window.requestAnimationFrame(() => {
        flashRafRef.current = null;
        if (flashTimerRef.current != null) {
          window.clearTimeout(flashTimerRef.current);
          flashTimerRef.current = null;
        }
        setFlashHandle(side);
        flashTimerRef.current = window.setTimeout(() => {
          setFlashHandle(null);
          flashTimerRef.current = null;
        }, 480);
      });
    },
    [clearFlashHandleTimers],
  );

  // Reset transient editor/playback state when switching assets
  useEffect(() => {
    clearPendingSeekThumbCapture();
    clearFlashHandleTimers();
    dragSessionRef.current = null;
    manualThumbLockedRef.current = false;
    activePlaybackRef.current = null;
    setEditorOpen(false);
    setEditingClipId(null);
    setValidationError(null);
    setSaving(false);
    setDeletingId(null);
    setDragMode(null);
    setDragRange(null);
    setHoveredPart(null);
    setFlashHandle(null);
    setActivePlayback(null);
    setFailedThumbIds({});
    setDraftThumbBase64(null);
    setDraftThumbDataUrl(null);
    setEditingHadThumb(false);
    setComposerThumbFailed(false);
    setCurrentTime(0);
    setVideoDuration(0);
    setIsPlaying(false);
  }, [asset.id, clearPendingSeekThumbCapture, clearFlashHandleTimers]);

  useEffect(() => {
    return () => {
      clearPendingSeekThumbCapture();
      clearFlashHandleTimers();
    };
  }, [clearPendingSeekThumbCapture, clearFlashHandleTimers]);

  // Event-driven sync with live `<video>` element (zero polling / zero idle CPU)
  useEffect(() => {
    if (!videoElement) {
      setIsPlaying(false);
      return;
    }

    const syncMetrics = (enforceBounds: boolean) => {
      const nextTime = Number.isFinite(videoElement.currentTime)
        ? Math.max(0, videoElement.currentTime)
        : 0;
      const nextDur =
        Number.isFinite(videoElement.duration) && videoElement.duration > 0
          ? videoElement.duration
          : 0;
      setCurrentTime(nextTime);
      if (nextDur > 0) setVideoDuration(nextDur);
      setIsPlaying(!videoElement.paused && !videoElement.ended);

      if (!enforceBounds || videoElement.seeking) return;

      const active = activePlaybackRef.current;
      if (active && active.endSeconds > active.startSeconds + 0.05) {
        if (nextTime >= active.endSeconds - 0.05) {
          if (active.loop) {
            programmaticSeekUntilRef.current = Date.now() + 350;
            videoElement.currentTime = active.startSeconds;
            setCurrentTime(active.startSeconds);
            void videoElement.play?.()?.catch?.(() => {});
          } else if (!videoElement.paused) {
            videoElement.pause();
            programmaticSeekUntilRef.current = Date.now() + 250;
            videoElement.currentTime = active.endSeconds;
            setCurrentTime(active.endSeconds);
            setIsPlaying(false);
            activePlaybackRef.current = null;
            setActivePlayback(null);
          }
        }
      }
    };

    const handleTimeUpdate = () => syncMetrics(true);
    const handlePassiveSync = () => syncMetrics(false);

    const handleSeeked = () => {
      const nextTime = Number.isFinite(videoElement.currentTime)
        ? Math.max(0, videoElement.currentTime)
        : 0;
      setCurrentTime(nextTime);
      const active = activePlaybackRef.current;
      if (active && Date.now() > programmaticSeekUntilRef.current) {
        if (nextTime < active.startSeconds - 0.6 || nextTime > active.endSeconds + 0.6) {
          activePlaybackRef.current = null;
          setActivePlayback(null);
        }
      }
    };

    const handleEnded = () => {
      const active = activePlaybackRef.current;
      if (active && active.loop) {
        programmaticSeekUntilRef.current = Date.now() + 350;
        videoElement.currentTime = active.startSeconds;
        void videoElement.play?.()?.catch?.(() => {});
        return;
      }
      setIsPlaying(false);
      activePlaybackRef.current = null;
      setActivePlayback(null);
    };

    syncMetrics(false);
    videoElement.addEventListener('timeupdate', handleTimeUpdate);
    videoElement.addEventListener('loadedmetadata', handlePassiveSync);
    videoElement.addEventListener('durationchange', handlePassiveSync);
    videoElement.addEventListener('play', handlePassiveSync);
    videoElement.addEventListener('pause', handlePassiveSync);
    videoElement.addEventListener('seeked', handleSeeked);
    videoElement.addEventListener('ended', handleEnded);

    return () => {
      videoElement.removeEventListener('timeupdate', handleTimeUpdate);
      videoElement.removeEventListener('loadedmetadata', handlePassiveSync);
      videoElement.removeEventListener('durationchange', handlePassiveSync);
      videoElement.removeEventListener('play', handlePassiveSync);
      videoElement.removeEventListener('pause', handlePassiveSync);
      videoElement.removeEventListener('seeked', handleSeeked);
      videoElement.removeEventListener('ended', handleEnded);
    };
  }, [videoElement]);

  const seekAndPlayRange = useCallback(
    (clipId: string, startSeconds: number, endSeconds: number, loop: boolean, autoplay = true) => {
      if (!videoElement) {
        pushToast({ message: '请先下载视频到本地，再跳转到该片段播放', tone: 'info' });
        return;
      }
      const clampedStart = Math.max(0, startSeconds);
      const clampedEnd = Math.max(clampedStart, endSeconds);
      const nextPlayback =
        clampedEnd > clampedStart + 0.05
          ? {
              clipId,
              startSeconds: clampedStart,
              endSeconds: clampedEnd,
              loop,
            }
          : null;
      activePlaybackRef.current = nextPlayback;
      setActivePlayback(nextPlayback);
      programmaticSeekUntilRef.current = Date.now() + 450;
      videoElement.currentTime = clampedStart;
      setCurrentTime(clampedStart);
      if (autoplay) {
        setIsPlaying(true);
        void videoElement.play?.()?.catch?.(() => {});
      }
    },
    [videoElement, pushToast],
  );

  // Fulfill cross-panel seek requests (e.g., clicking a clip inside the Inspector panel)
  useEffect(() => {
    if (!pendingVideoClipSeek || pendingVideoClipSeek.assetId !== asset.id) return;
    if (!canCaptureClips) {
      clearPendingVideoClipSeek();
      pushToast({ message: '请先下载视频到本地，再跳转到该片段播放', tone: 'info' });
      return;
    }
    if (!videoElement) return;
    const req = pendingVideoClipSeek;
    clearPendingVideoClipSeek();
    seekAndPlayRange(req.clipId, req.startSeconds, req.endSeconds, false, req.autoplay ?? true);
    if (videoElement.readyState < 1) {
      const onLoadedMetadata = () => {
        if (activeAssetIdRef.current !== req.assetId) return;
        seekAndPlayRange(
          req.clipId,
          req.startSeconds,
          req.endSeconds,
          false,
          req.autoplay ?? true,
        );
      };
      videoElement.addEventListener('loadedmetadata', onLoadedMetadata, { once: true });
      return () => {
        videoElement.removeEventListener('loadedmetadata', onLoadedMetadata);
      };
    }
  }, [
    pendingVideoClipSeek,
    asset.id,
    canCaptureClips,
    videoElement,
    clearPendingVideoClipSeek,
    seekAndPlayRange,
    pushToast,
  ]);

  const readNowSeconds = useCallback((): number => {
    if (videoElement && Number.isFinite(videoElement.currentTime)) {
      return Math.max(0, Math.round(videoElement.currentTime * 10) / 10);
    }
    return Math.max(0, Math.round(currentTime * 10) / 10);
  }, [videoElement, currentTime]);

  const captureCurrentThumb = useCallback(() => {
    const thumb = captureVideoElementClipThumbJpeg(videoElementRef.current);
    if (thumb) {
      setDraftThumbBase64(thumb.imageBase64);
      setDraftThumbDataUrl(thumb.dataUrl);
      setComposerThumbFailed(false);
    }
    return thumb;
  }, []);

  const scheduleAutoThumbCaptureAtCurrentFrame = useCallback(() => {
    if (manualThumbLockedRef.current || editingHadThumbRef.current) return;
    const video = videoElementRef.current;
    if (!video) return;
    clearPendingSeekThumbCapture();

    let settled = false;
    const runCapture = () => {
      if (settled) return;
      settled = true;
      clearPendingSeekThumbCapture();
      if (!manualThumbLockedRef.current && !editingHadThumbRef.current) {
        captureCurrentThumb();
      }
    };

    const onSeeked = () => runCapture();
    video.addEventListener('seeked', onSeeked, { once: true });
    const fallbackTimer = window.setTimeout(runCapture, 160);
    pendingSeekThumbCleanupRef.current = () => {
      video.removeEventListener('seeked', onSeeked);
      window.clearTimeout(fallbackTimer);
    };
  }, [captureCurrentThumb, clearPendingSeekThumbCapture]);

  const defaultEndAfter = useCallback(
    (startSec: number): number => {
      const candidate = startSec + 5;
      if (effectiveDuration > 0 && effectiveDuration > startSec) {
        return Math.min(effectiveDuration, candidate);
      }
      return candidate;
    },
    [effectiveDuration],
  );

  const openNewClipComposer = useCallback(() => {
    clearPendingSeekThumbCapture();
    dragSessionRef.current = null;
    const nowSec = readNowSeconds();
    let startSec = nowSec;
    let endSec = defaultEndAfter(nowSec);
    // Avoid squeezing a 0-width sliver at the very tail of the video
    if (effectiveDuration > 1 && effectiveDuration - nowSec < 1) {
      endSec = effectiveDuration;
      startSec = Math.max(0, effectiveDuration - Math.min(5, effectiveDuration));
    }
    manualThumbLockedRef.current = false;
    setEditingClipId(null);
    setStartText(formatTimestampForInput(startSec, effectiveDuration));
    setEndText(formatTimestampForInput(endSec, effectiveDuration));
    setTitleDraft('');
    setNoteDraft('');
    setColorHex(CLIP_MARKER_COLORS[0].hex);
    setEditingHadThumb(false);
    setComposerThumbFailed(false);
    setDraftThumbBase64(null);
    setDraftThumbDataUrl(null);
    setValidationError(null);
    setDragMode(null);
    setDragRange(null);
    setHoveredPart(null);
    setFlashHandle(null);
    setEditorOpen(true);
    setTrimSessionId((n) => n + 1);
    captureCurrentThumb();
  }, [
    clearPendingSeekThumbCapture,
    readNowSeconds,
    defaultEndAfter,
    effectiveDuration,
    captureCurrentThumb,
  ]);

  const handleMarkInPoint = useCallback(() => {
    if (!editorOpen) return;
    const nowSec = readNowSeconds();
    const minGap = computeMinClipSpan(effectiveDuration);
    const parsedEnd = parseVideoTimestamp(endText);
    const clampedStart =
      effectiveDuration > 0 ? clampNumber(nowSec, 0, Math.max(0, effectiveDuration - minGap)) : nowSec;
    let nextEnd = parsedEnd;
    if (nextEnd == null || nextEnd < clampedStart + minGap) {
      nextEnd = defaultEndAfter(clampedStart);
      if (effectiveDuration > 0 && nextEnd < clampedStart + minGap) {
        nextEnd = Math.min(effectiveDuration, clampedStart + minGap);
      }
    }
    setStartText(formatTimestampForInput(clampedStart, effectiveDuration));
    setEndText(formatTimestampForInput(nextEnd, effectiveDuration));
    setValidationError(null);
    triggerHandleFlash('start');
    if (!manualThumbLockedRef.current && !editingHadThumb) {
      captureCurrentThumb();
    }
  }, [
    editorOpen,
    readNowSeconds,
    effectiveDuration,
    endText,
    defaultEndAfter,
    triggerHandleFlash,
    editingHadThumb,
    captureCurrentThumb,
  ]);

  const handleMarkOutPoint = useCallback(() => {
    if (!editorOpen) return;
    const nowSec = readNowSeconds();
    const minGap = computeMinClipSpan(effectiveDuration);
    const clampedEnd = effectiveDuration > 0 ? clampNumber(nowSec, minGap, effectiveDuration) : nowSec;
    const parsedStart = parseVideoTimestamp(startText);
    let nextStart = parsedStart;
    if (nextStart == null || nextStart > clampedEnd - minGap) {
      nextStart = Math.max(0, clampedEnd - Math.min(5, clampedEnd));
      if (clampedEnd - nextStart < minGap) {
        nextStart = Math.max(0, clampedEnd - minGap);
      }
    }
    setStartText(formatTimestampForInput(nextStart, effectiveDuration));
    setEndText(formatTimestampForInput(clampedEnd, effectiveDuration));
    setValidationError(null);
    triggerHandleFlash('end');
  }, [editorOpen, readNowSeconds, effectiveDuration, startText, triggerHandleFlash]);

  const openEditClipComposer = useCallback(
    (clip: VideoClipAnnotation) => {
      clearPendingSeekThumbCapture();
      dragSessionRef.current = null;
      manualThumbLockedRef.current = Boolean(clip.hasThumbnail);
      setEditingClipId(clip.id);
      setStartText(formatTimestampForInput(clip.startSeconds, effectiveDuration));
      setEndText(formatTimestampForInput(clip.endSeconds, effectiveDuration));
      setTitleDraft(clip.title ?? '');
      setNoteDraft(clip.note ?? '');
      setColorHex(sanitizeClipColorHex(clip.colorHex, CLIP_MARKER_COLORS[0].hex));
      setDraftThumbBase64(null);
      setDraftThumbDataUrl(null);
      setEditingHadThumb(Boolean(clip.hasThumbnail));
      setComposerThumbFailed(false);
      setValidationError(null);
      setDragMode(null);
      setDragRange(null);
      setHoveredPart(null);
      setFlashHandle(null);
      setEditorOpen(true);
      setTrimSessionId((n) => n + 1);
    },
    [clearPendingSeekThumbCapture, effectiveDuration],
  );

  const closeComposer = useCallback(() => {
    clearPendingSeekThumbCapture();
    dragSessionRef.current = null;
    manualThumbLockedRef.current = false;
    setEditorOpen(false);
    setEditingClipId(null);
    setValidationError(null);
    setDragMode(null);
    setDragRange(null);
    setHoveredPart(null);
    setFlashHandle(null);
    setDraftThumbBase64(null);
    setDraftThumbDataUrl(null);
  }, [clearPendingSeekThumbCapture]);

  // Escape closes marking mode without dismissing Quick Look; I / O mark in/out when not typing
  useEffect(() => {
    if (!editorOpen) return;
    const onKeyDown = (e: KeyboardEvent) => {
      if (e.isComposing || e.keyCode === 229) return;
      if (e.ctrlKey || e.metaKey || e.altKey || e.shiftKey) return;

      if (e.key === 'Escape') {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        if (isEditableKeyboardTarget(e.target)) {
          (e.target as HTMLElement).blur();
          return;
        }
        closeComposer();
        return;
      }

      if (!canCaptureClips || isEditableKeyboardTarget(e.target)) return;
      const lower = e.key.toLowerCase();
      if (lower === 'i') {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        handleMarkInPoint();
      } else if (lower === 'o') {
        e.preventDefault();
        e.stopPropagation();
        e.stopImmediatePropagation();
        handleMarkOutPoint();
      }
    };
    window.addEventListener('keydown', onKeyDown, true);
    return () => window.removeEventListener('keydown', onKeyDown, true);
  }, [editorOpen, canCaptureClips, closeComposer, handleMarkInPoint, handleMarkOutPoint]);

  const parsedDraftRange = useMemo(() => {
    const start = parseVideoTimestamp(startText);
    const end = parseVideoTimestamp(endText);
    if (start == null || end == null || end < start) return null;
    return { start, end };
  }, [startText, endText]);

  const activeTrimRange = dragRange ?? parsedDraftRange;

  // Window pointer drag lifecycle for trim handles, range sliding, and playhead scrubbing
  useEffect(() => {
    if (!dragMode) return;

    const getSecFromClientX = (clientX: number): number | null => {
      const trackEl = timelineRef.current;
      const dur = effectiveDurationRef.current;
      if (!trackEl || dur <= 0) return null;
      const rect = trackEl.getBoundingClientRect();
      if (rect.width <= 0) return null;
      const ratio = clampNumber((clientX - rect.left) / rect.width, 0, 1);
      return ratio * dur;
    };

    const scrubVideo = (targetSec: number) => {
      const video = videoElementRef.current;
      if (!video) return;
      programmaticSeekUntilRef.current = Date.now() + 260;
      video.currentTime = targetSec;
      setCurrentTime(targetSec);
    };

    let moveRafId: number | null = null;
    let pendingClientX: number | null = null;

    const applyPointerMove = (clientX: number) => {
      const session = dragSessionRef.current;
      if (!session) return;
      if (Math.abs(clientX - session.originClientX) >= 2) {
        session.hasMoved = true;
      }
      const dur = effectiveDurationRef.current;
      const sec = getSecFromClientX(clientX);
      if (sec == null || dur <= 0) return;

      const minGap = computeMinClipSpan(dur);

      if (session.mode === 'scrub') {
        scrubVideo(sec);
        return;
      }

      if (session.mode === 'start') {
        const maxStart = Math.max(0, session.initialEnd - minGap);
        const nextStart = Math.round(clampNumber(sec, 0, maxStart) * 10) / 10;
        session.currentStart = nextStart;
        session.currentEnd = session.initialEnd;
        setDragRange({ start: nextStart, end: session.initialEnd });
        setStartText(formatTimestampForInput(nextStart, dur));
        setValidationError(null);
        scrubVideo(nextStart);
        return;
      }

      if (session.mode === 'end') {
        const minEnd = Math.min(dur, session.initialStart + minGap);
        const nextEnd = Math.round(clampNumber(sec, minEnd, dur) * 10) / 10;
        session.currentStart = session.initialStart;
        session.currentEnd = nextEnd;
        setDragRange({ start: session.initialStart, end: nextEnd });
        setEndText(formatTimestampForInput(nextEnd, dur));
        setValidationError(null);
        scrubVideo(nextEnd);
        return;
      }

      if (session.mode === 'move') {
        const span = Math.max(0, session.initialEnd - session.initialStart);
        const deltaSec = sec - session.originSec;
        const maxStart = Math.max(0, dur - span);
        const nextStart = Math.round(clampNumber(session.initialStart + deltaSec, 0, maxStart) * 10) / 10;
        const nextEnd = Math.round(Math.min(dur, nextStart + span) * 10) / 10;
        session.currentStart = nextStart;
        session.currentEnd = nextEnd;
        setDragRange({ start: nextStart, end: nextEnd });
        setStartText(formatTimestampForInput(nextStart, dur));
        setEndText(formatTimestampForInput(nextEnd, dur));
        setValidationError(null);
        scrubVideo(nextStart);
      }
    };

    const onPointerMove = (e: PointerEvent) => {
      const session = dragSessionRef.current;
      if (!session || e.pointerId !== session.pointerId) return;
      if (moveRafId === null) {
        applyPointerMove(e.clientX);
        moveRafId = window.requestAnimationFrame(() => {
          moveRafId = null;
          if (pendingClientX !== null) {
            const x = pendingClientX;
            pendingClientX = null;
            applyPointerMove(x);
          }
        });
      } else {
        pendingClientX = e.clientX;
      }
    };

    const finishDrag = (e: PointerEvent) => {
      const activeSession = dragSessionRef.current;
      if (activeSession && e.pointerId !== activeSession.pointerId) return;
      if (moveRafId !== null) {
        window.cancelAnimationFrame(moveRafId);
        moveRafId = null;
      }
      if (pendingClientX !== null) {
        const finalX = pendingClientX;
        pendingClientX = null;
        applyPointerMove(finalX);
      }

      const session = dragSessionRef.current;
      dragSessionRef.current = null;
      if (session?.captureTarget) {
        try {
          if (session.captureTarget.hasPointerCapture?.(session.pointerId)) {
            session.captureTarget.releasePointerCapture(session.pointerId);
          }
        } catch {
          // Ignore in jsdom or detached nodes
        }
      }

      if (session) {
        if (session.hasMoved || session.mode !== 'scrub') {
          suppressTimelineClickUntilRef.current = Date.now() + 140;
        }
        const dur = effectiveDurationRef.current;
        if (session.mode === 'start' || session.mode === 'end' || session.mode === 'move') {
          const minGap = computeMinClipSpan(dur);
          let committedStart = session.currentStart;
          let committedEnd = session.currentEnd;

          if (dur >= 3) {
            committedStart = clampNumber(Math.round(committedStart), 0, dur);
            committedEnd = clampNumber(Math.round(committedEnd), 0, dur);
            if (committedEnd < committedStart + minGap) {
              if (session.mode === 'start') {
                committedStart = Math.max(0, committedEnd - minGap);
              } else {
                committedEnd = Math.min(dur, committedStart + minGap);
                if (committedEnd < committedStart + minGap) {
                  committedStart = Math.max(0, committedEnd - minGap);
                }
              }
            }
          }

          setStartText(formatTimestampForInput(committedStart, dur));
          setEndText(formatTimestampForInput(committedEnd, dur));

          if (session.mode === 'start' || session.mode === 'move') {
            const video = videoElementRef.current;
            if (video && Math.abs((video.currentTime || 0) - committedStart) > 0.05) {
              scrubVideo(committedStart);
            }
            scheduleAutoThumbCaptureAtCurrentFrame();
          }
        }
      }

      setDragRange(null);
      setDragMode(null);
    };

    window.addEventListener('pointermove', onPointerMove);
    window.addEventListener('pointerup', finishDrag);
    window.addEventListener('pointercancel', finishDrag);
    return () => {
      if (moveRafId !== null) {
        window.cancelAnimationFrame(moveRafId);
        moveRafId = null;
      }
      window.removeEventListener('pointermove', onPointerMove);
      window.removeEventListener('pointerup', finishDrag);
      window.removeEventListener('pointercancel', finishDrag);
    };
  }, [dragMode, scheduleAutoThumbCaptureAtCurrentFrame]);

  const startTrimDrag = useCallback(
    (mode: TrimDragMode, e: React.PointerEvent<HTMLElement>) => {
      if (e.button !== 0 && e.pointerType === 'mouse') return;
      if (!canCaptureClips || effectiveDuration <= 0 || !timelineRef.current) return;

      e.stopPropagation();
      if (mode !== 'scrub') {
        e.preventDefault();
      }

      const rect = timelineRef.current.getBoundingClientRect();
      if (rect.width <= 0) return;

      const ratio = clampNumber((e.clientX - rect.left) / rect.width, 0, 1);
      const originSec = ratio * effectiveDuration;

      // Pause active video & clear bounded playback while trimming so scrubbing stays exact
      const video = videoElementRef.current;
      if (mode !== 'scrub' && video && !video.paused) {
        video.pause();
        setIsPlaying(false);
      }
      if (mode !== 'scrub') {
        setActivePlayback(null);
      }

      const baseStart = parsedDraftRange?.start ?? clampNumber(originSec, 0, effectiveDuration);
      const baseEnd = parsedDraftRange?.end ?? Math.min(effectiveDuration, baseStart + 5);

      dragSessionRef.current = {
        mode,
        pointerId: e.pointerId,
        originClientX: e.clientX,
        originSec,
        initialStart: baseStart,
        initialEnd: baseEnd,
        currentStart: baseStart,
        currentEnd: baseEnd,
        hasMoved: false,
        captureTarget: e.currentTarget,
      };

      try {
        e.currentTarget.setPointerCapture?.(e.pointerId);
      } catch {
        // Ignore in jsdom
      }

      if (mode === 'scrub' && video) {
        programmaticSeekUntilRef.current = Date.now() + 260;
        video.currentTime = originSec;
        setCurrentTime(originSec);
      } else if (mode !== 'scrub') {
        setDragRange({ start: baseStart, end: baseEnd });
      }

      setDragMode(mode);
    },
    [canCaptureClips, effectiveDuration, parsedDraftRange],
  );

  const nudgeTrimHandleByKey = useCallback(
    (side: 'start' | 'end', e: React.KeyboardEvent<HTMLButtonElement>) => {
      if (e.key !== 'ArrowLeft' && e.key !== 'ArrowRight') return;
      if (effectiveDuration <= 0 || !activeTrimRange) return;
      e.preventDefault();
      e.stopPropagation();

      const step = e.shiftKey ? 5 : 1;
      const delta = e.key === 'ArrowRight' ? step : -step;
      const minGap = computeMinClipSpan(effectiveDuration);

      if (side === 'start') {
        const nextStart = clampNumber(
          activeTrimRange.start + delta,
          0,
          Math.max(0, activeTrimRange.end - minGap),
        );
        setStartText(formatTimestampForInput(nextStart, effectiveDuration));
        setValidationError(null);
        if (videoElement) {
          programmaticSeekUntilRef.current = Date.now() + 260;
          videoElement.currentTime = nextStart;
          setCurrentTime(nextStart);
          scheduleAutoThumbCaptureAtCurrentFrame();
        }
      } else {
        const nextEnd = clampNumber(
          activeTrimRange.end + delta,
          Math.min(effectiveDuration, activeTrimRange.start + minGap),
          effectiveDuration,
        );
        setEndText(formatTimestampForInput(nextEnd, effectiveDuration));
        setValidationError(null);
        if (videoElement) {
          programmaticSeekUntilRef.current = Date.now() + 260;
          videoElement.currentTime = nextEnd;
          setCurrentTime(nextEnd);
        }
      }
    },
    [effectiveDuration, activeTrimRange, videoElement, scheduleAutoThumbCaptureAtCurrentFrame],
  );

  const handleSaveClip = async () => {
    if (saving) return;
    const startSec = parseVideoTimestamp(startText);
    const endSec = parseVideoTimestamp(endText);
    if (startSec == null) {
      setValidationError('开始时间格式无效，请使用如 00:12 或 1:05:30 的格式。');
      return;
    }
    if (endSec == null) {
      setValidationError('结束时间格式无效，请使用如 00:25 或 1:05:45 的格式。');
      return;
    }
    if (endSec < startSec) {
      setValidationError('结束时间不能早于开始时间。');
      return;
    }
    if (
      effectiveDuration > 0 &&
      (startSec > effectiveDuration + 0.5 || endSec > effectiveDuration + 0.5)
    ) {
      setValidationError('起止时间不能超过视频总时长。');
      return;
    }
    if (endSec > 86_400 * 7) {
      setValidationError('时间戳超出允许范围。');
      return;
    }
    const trimmedTitle = titleDraft.trim();
    const trimmedNote = noteDraft.trim();
    if (!trimmedTitle && !trimmedNote) {
      setValidationError('请填写片段标题或标注说明（至少一项非空）。');
      return;
    }

    const requestAssetId = asset.id;
    const requestEditingClipId = editingClipId;
    setSaving(true);
    setValidationError(null);
    try {
      let thumbToSend = draftThumbBase64;
      if (!thumbToSend && !editingHadThumb && videoElement) {
        const autoThumb = captureVideoElementClipThumbJpeg(videoElement);
        if (autoThumb) thumbToSend = autoThumb.imageBase64;
      }
      const saved = await upsertVideoClipAnnotation(requestAssetId, {
        clipId: requestEditingClipId,
        startSeconds: startSec,
        endSeconds: endSec,
        title: trimmedTitle || null,
        note: trimmedNote,
        colorHex,
        thumbnailBase64: thumbToSend,
        removeThumbnail: false,
      });
      if (activeAssetIdRef.current !== requestAssetId) return;
      if (saved) {
        if (requestEditingClipId) {
          setFailedThumbIds((prev) => {
            if (!prev[requestEditingClipId]) return prev;
            const next = { ...prev };
            delete next[requestEditingClipId];
            return next;
          });
        }
        closeComposer();
      }
    } finally {
      if (activeAssetIdRef.current === requestAssetId) {
        setSaving(false);
      }
    }
  };

  const handleDeleteClip = async (clip: VideoClipAnnotation) => {
    if (deletingId) return;
    const requestAssetId = asset.id;
    setDeletingId(clip.id);
    try {
      const updated = await deleteVideoClipAnnotation(requestAssetId, clip.id);
      if (activeAssetIdRef.current !== requestAssetId) return;
      if (updated) {
        if (activePlaybackRef.current?.clipId === clip.id) {
          activePlaybackRef.current = null;
          setActivePlayback(null);
        }
        if (editingClipId === clip.id) {
          closeComposer();
        }
      }
    } finally {
      if (activeAssetIdRef.current === requestAssetId) {
        setDeletingId(null);
      }
    }
  };

  const handleTogglePlayClip = (clip: VideoClipAnnotation) => {
    if (!canCaptureClips || !videoElement) {
      pushToast({ message: '请先下载视频到本地，再播放此片段', tone: 'info' });
      return;
    }
    const isThisActive = activePlayback?.clipId === clip.id && isPlaying;
    if (isThisActive) {
      videoElement.pause();
      setIsPlaying(false);
      return;
    }
    const keepLoop = activePlayback?.clipId === clip.id ? activePlayback.loop : false;
    seekAndPlayRange(clip.id, clip.startSeconds, clip.endSeconds, keepLoop, true);
  };

  const handleToggleLoopClip = (clip: VideoClipAnnotation) => {
    if (!canCaptureClips || !videoElement) {
      pushToast({ message: '请先下载视频到本地，再开启片段循环播放', tone: 'info' });
      return;
    }
    if (activePlayback?.clipId === clip.id && activePlayback.loop) {
      setActivePlayback({ ...activePlayback, loop: false });
      return;
    }
    seekAndPlayRange(clip.id, clip.startSeconds, clip.endSeconds, true, true);
  };

  const handleTimelineClick = (e: React.MouseEvent<HTMLDivElement>) => {
    if (Date.now() < suppressTimelineClickUntilRef.current) return;
    if (!canCaptureClips || !videoElement || effectiveDuration <= 0 || !timelineRef.current) return;
    const rect = timelineRef.current.getBoundingClientRect();
    if (rect.width <= 0) return;
    const ratio = clampNumber((e.clientX - rect.left) / rect.width, 0, 1);
    const targetSec = ratio * effectiveDuration;
    videoElement.currentTime = targetSec;
    setCurrentTime(targetSec);
  };

  const trimGuideText = useMemo(() => {
    if (!activeTrimRange) {
      return '输入或拖动下方时间轴设置片段起止时间';
    }
    const spanText = formatClipSpanSeconds(activeTrimRange.start, activeTrimRange.end);
    const startFmt = formatVideoTimestamp(activeTrimRange.start);
    const endFmt = formatVideoTimestamp(activeTrimRange.end);
    if (dragMode === 'start') {
      return `正在拖动左拉手调整起点 · ${startFmt} → ${endFmt}（共 ${spanText}）`;
    }
    if (dragMode === 'end') {
      return `正在拖动右拉手调整终点 · ${startFmt} → ${endFmt}（共 ${spanText}）`;
    }
    if (dragMode === 'move') {
      return `正在平移截取区间 · ${startFmt} – ${endFmt}（保持 ${spanText}）`;
    }
    if (hoveredPart === 'start') {
      return `拖动左拉手微调起点 · 当前 ${startFmt}`;
    }
    if (hoveredPart === 'end') {
      return `拖动右拉手微调终点 · 当前 ${endFmt}`;
    }
    if (hoveredPart === 'move') {
      return `拖动选区整体平移片段位置（保持 ${spanText}），双击即可试播`;
    }
    if (flashHandle === 'start') {
      return `已定标起点 ${startFmt}，可拖动左拉手继续微调`;
    }
    if (flashHandle === 'end') {
      return `已定标终点 ${endFmt}，可拖动右拉手继续微调`;
    }
    return '拖动左右拉手截取区间，或播放到目标帧点击上方「设为起点 / 终点」';
  }, [activeTrimRange, dragMode, hoveredPart, flashHandle]);

  if (!canCaptureClips && clips.length === 0) {
    return null;
  }

  const transport = getTransport();
  const editingExistingClip = editingClipId
    ? clips.find((c) => c.id === editingClipId) ?? null
    : null;
  const composerThumbPreviewSrc = draftThumbDataUrl
    ? draftThumbDataUrl
    : editingExistingClip && editingExistingClip.hasThumbnail && !composerThumbFailed
      ? withClipThumbCacheBust(
          transport.clipThumbnailUrl(asset.id, editingExistingClip.id),
          editingExistingClip.updatedAt,
        )
      : null;

  const isCollapsedEmpty = clips.length === 0 && !editorOpen;

  const containerClass = isCollapsedEmpty
    ? surface === 'stage'
      ? 'w-full rounded-[var(--win-radius-card)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-flyout)] px-3 py-1.5 flex flex-col shadow-[0_8px_24px_rgba(0,0,0,0.24)]'
      : 'w-full rounded-[var(--win-radius-card)] bg-[var(--bg-subtle)]/55 border border-[var(--win-stroke-card)] px-3 py-1.5 flex flex-col'
    : surface === 'stage'
      ? 'w-full rounded-[var(--win-radius-card)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-flyout)] p-3.5 flex flex-col gap-2.5 shadow-[0_12px_36px_rgba(0,0,0,0.32)]'
      : 'w-full rounded-[var(--win-radius-card)] bg-[var(--bg-subtle)]/65 border border-[var(--win-stroke-card)] p-3 flex flex-col gap-2.5';

  const startPct =
    activeTrimRange && effectiveDuration > 0
      ? clampNumber((activeTrimRange.start / effectiveDuration) * 100, 0, 100)
      : 0;
  const endPct =
    activeTrimRange && effectiveDuration > 0
      ? clampNumber((activeTrimRange.end / effectiveDuration) * 100, startPct, 100)
      : 0;
  const bandWidthPct = Math.max(0, endPct - startPct);
  const playheadPct =
    effectiveDuration > 0 ? clampNumber((currentTime / effectiveDuration) * 100, 0, 100) : 0;

  const showSeparateBadges = bandWidthPct >= 16;
  const isStartHighlighted =
    dragMode === 'start' || hoveredPart === 'start' || flashHandle === 'start';
  const isEndHighlighted = dragMode === 'end' || hoveredPart === 'end' || flashHandle === 'end';

  return (
    <section
      data-testid="video-clip-annotation-panel"
      data-marking-mode={editorOpen ? 'true' : 'false'}
      data-collapsed-empty={isCollapsedEmpty ? 'true' : 'false'}
      aria-label="视频片段标注"
      className={containerClass}
    >
      {/* Header + Mode-Aware Action Bar */}
      <div className="flex items-center justify-between gap-2 flex-wrap">
        <div className="flex items-center gap-2 min-w-0 flex-wrap">
          <Bookmark16Regular className="w-4 h-4 text-[var(--accent)] shrink-0" />
          <h4 className="text-[12.5px] font-semibold text-[var(--text-primary)]">片段标注</h4>
          {isCollapsedEmpty ? (
            <span className="text-[11.5px] text-[var(--text-tertiary)]">· 暂无标记</span>
          ) : (
            <>
              {clips.length > 0 && (
                <span
                  data-testid="video-clip-count-badge"
                  className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[11px] font-semibold charkle-tabular"
                >
                  {clips.length} 个片段
                </span>
              )}
              {editorOpen && (
                <span
                  data-testid="video-clip-mode-badge"
                  className="inline-flex items-center gap-1.5 px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--accent)]/14 border border-[var(--accent)]/30 text-[var(--accent)] text-[11px] font-semibold"
                >
                  <span className="w-1.5 h-1.5 rounded-full bg-[var(--accent)]" />
                  {editingClipId ? '正在编辑片段' : '正在标记片段'}
                </span>
              )}
              {canCaptureClips && (
                <span
                  data-testid="video-clip-playhead"
                  className="inline-flex items-center gap-1 text-[11.5px] charkle-mono charkle-tabular text-[var(--text-secondary)]"
                >
                  <Clock16Regular className="w-3 h-3 shrink-0 text-[var(--text-tertiary)]" />
                  <span>
                    {formatVideoTimestamp(currentTime)}
                    {effectiveDuration > 0 ? ` / ${formatVideoTimestamp(effectiveDuration)}` : ''}
                  </span>
                </span>
              )}
            </>
          )}
        </div>

        {canCaptureClips ? (
          <div className="flex items-center gap-1.5 flex-wrap">
            <AnimatePresence mode="popLayout" initial={false}>
              {!editorOpen ? (
                <m.div
                  key="browse-actions"
                  initial={{ opacity: 0, x: -6 }}
                  animate={{ opacity: 1, x: 0 }}
                  exit={{ opacity: 0, x: -6, transition: WIN_TRANSITION_EXIT }}
                  transition={WIN_TRANSITION_FAST}
                >
                  <Button
                    variant={isCollapsedEmpty ? 'subtle' : 'accent'}
                    size="xs"
                    data-testid="clip-new-btn"
                    onClick={openNewClipComposer}
                  >
                    <Add16Regular className="w-3.5 h-3.5" />
                    标记片段
                  </Button>
                </m.div>
              ) : (
                <m.div
                  key="marking-actions"
                  data-testid="clip-marking-toolbar"
                  initial={{ opacity: 0, x: 8 }}
                  animate={{ opacity: 1, x: 0 }}
                  exit={{ opacity: 0, x: 8, transition: WIN_TRANSITION_EXIT }}
                  transition={WIN_TRANSITION_FAST}
                  className="flex items-center gap-1.5 flex-wrap"
                >
                  <Tooltip content="将当前播放位置设为片段起点（快捷键 I）">
                    <Button
                      variant="standard"
                      size="xs"
                      active={flashHandle === 'start'}
                      data-testid="clip-mark-in-btn"
                      onClick={handleMarkInPoint}
                    >
                      <Flag16Regular className="w-3.5 h-3.5" />
                      <span>设为起点</span>
                      <kbd className="ml-0.5 px-1 py-[0.5px] rounded-[3px] bg-[var(--bg-subtle)] text-[10px] font-medium text-[var(--text-tertiary)] charkle-mono">
                        I
                      </kbd>
                    </Button>
                  </Tooltip>
                  <Tooltip content="将当前播放位置设为片段终点（快捷键 O）">
                    <Button
                      variant="standard"
                      size="xs"
                      active={flashHandle === 'end'}
                      data-testid="clip-mark-out-btn"
                      onClick={handleMarkOutPoint}
                    >
                      <Flag16Filled className="w-3.5 h-3.5" />
                      <span>设为终点</span>
                      <kbd className="ml-0.5 px-1 py-[0.5px] rounded-[3px] bg-[var(--bg-subtle)] text-[10px] font-medium text-[var(--text-tertiary)] charkle-mono">
                        O
                      </kbd>
                    </Button>
                  </Tooltip>
                  <span
                    aria-hidden="true"
                    className="w-px h-4 bg-[var(--win-stroke-divider)] mx-0.5"
                  />
                  <Tooltip content="退出片段标记模式（Esc）">
                    <Button
                      variant="subtle"
                      size="xs"
                      data-testid="clip-exit-mark-btn"
                      onClick={closeComposer}
                    >
                      <Dismiss16Regular className="w-3.5 h-3.5" />
                      退出
                    </Button>
                  </Tooltip>
                </m.div>
              )}
            </AnimatePresence>
          </div>
        ) : (
          <span className="text-[11.5px] text-[var(--text-secondary)]">
            下载视频到本地后可继续标记片段并直接跳转播放
          </span>
        )}
      </div>

      {/* Interactive Timeline & Guided Range Trimmer (expanded only when clips exist or marking) */}
      {!isCollapsedEmpty && canCaptureClips && effectiveDuration > 0 && (
        <div
          className={[
            'flex flex-col gap-1.5 rounded-[var(--win-radius-card)] transition-colors duration-160',
            editorOpen
              ? 'p-2.5 bg-[var(--bg-elevated)]/85 border border-[var(--accent)]/35'
              : '',
          ].join(' ')}
        >
          {/* Dynamic Guidance Strip (shown in Marking Mode) */}
          <AnimatePresence initial={false}>
            {editorOpen && (
              <m.div
                key="trim-guide-bar"
                initial={{ opacity: 0, y: -4 }}
                animate={{ opacity: 1, y: 0 }}
                exit={{ opacity: 0, y: -4, transition: WIN_TRANSITION_EXIT }}
                transition={WIN_TRANSITION_FAST}
                className="flex items-center justify-between gap-2 flex-wrap"
              >
                <div
                  data-testid="clip-trim-guide"
                  className={[
                    'inline-flex items-center gap-1.5 text-[11.5px] leading-snug min-w-0',
                    dragMode && dragMode !== 'scrub'
                      ? 'text-[var(--accent)] font-semibold'
                      : 'text-[var(--text-secondary)]',
                  ].join(' ')}
                >
                  <ArrowBidirectionalLeftRight16Regular className="w-3.5 h-3.5 text-[var(--accent)] shrink-0" />
                  <span className="truncate">{trimGuideText}</span>
                </div>
                {activeTrimRange && (
                  <span
                    data-testid="clip-trim-span-pill"
                    className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[11px] font-semibold charkle-mono charkle-tabular shrink-0"
                  >
                    {formatVideoClipRange(activeTrimRange.start, activeTrimRange.end)} ·{' '}
                    {formatClipSpanSeconds(activeTrimRange.start, activeTrimRange.end)}
                  </span>
                )}
              </m.div>
            )}
          </AnimatePresence>

          {/* Floating Handle Timestamp Callouts (aligned 1:1 to inner track width) */}
          {editorOpen && activeTrimRange && (
            <div className="px-[16px]">
              <div className="relative h-5 w-full select-none pointer-events-none">
                {showSeparateBadges ? (
                  <>
                    <span
                      data-testid="clip-handle-start-badge"
                      style={{
                        left: `clamp(24px, ${startPct}%, calc(100% - 24px))`,
                        ...(isStartHighlighted
                          ? { backgroundColor: colorHex, borderColor: colorHex, color: '#FFFFFF' }
                          : {}),
                      }}
                      className={[
                        'absolute bottom-0 -translate-x-1/2 px-1.5 py-[1px] rounded-[var(--win-radius-control)] border text-[10.5px] font-semibold charkle-mono charkle-tabular leading-tight transition-colors duration-120',
                        isStartHighlighted
                          ? 'shadow-sm'
                          : 'bg-[var(--bg-elevated)] border-[var(--win-stroke-flyout)] text-[var(--text-primary)]',
                      ].join(' ')}
                    >
                      {formatVideoTimestamp(activeTrimRange.start)}
                    </span>

                    <span
                      data-testid="clip-handle-end-badge"
                      style={{
                        left: `clamp(24px, ${endPct}%, calc(100% - 24px))`,
                        ...(isEndHighlighted
                          ? { backgroundColor: colorHex, borderColor: colorHex, color: '#FFFFFF' }
                          : {}),
                      }}
                      className={[
                        'absolute bottom-0 -translate-x-1/2 px-1.5 py-[1px] rounded-[var(--win-radius-control)] border text-[10.5px] font-semibold charkle-mono charkle-tabular leading-tight transition-colors duration-120',
                        isEndHighlighted
                          ? 'shadow-sm'
                          : 'bg-[var(--bg-elevated)] border-[var(--win-stroke-flyout)] text-[var(--text-primary)]',
                      ].join(' ')}
                    >
                      {formatVideoTimestamp(activeTrimRange.end)}
                    </span>
                  </>
                ) : (
                  <span
                    data-testid="clip-handle-merged-badge"
                    style={{
                      left: `clamp(52px, ${(startPct + endPct) / 2}%, calc(100% - 52px))`,
                      ...(isStartHighlighted || isEndHighlighted || dragMode === 'move'
                        ? { backgroundColor: colorHex, borderColor: colorHex, color: '#FFFFFF' }
                        : {}),
                    }}
                    className={[
                      'absolute bottom-0 -translate-x-1/2 px-1.5 py-[1px] rounded-[var(--win-radius-control)] border text-[10.5px] font-semibold charkle-mono charkle-tabular leading-tight whitespace-nowrap transition-colors duration-120',
                      isStartHighlighted || isEndHighlighted || dragMode === 'move'
                        ? 'shadow-sm'
                        : 'bg-[var(--bg-elevated)] border-[var(--win-stroke-flyout)] text-[var(--text-primary)]',
                    ].join(' ')}
                  >
                    {formatVideoClipRange(activeTrimRange.start, activeTrimRange.end)}
                  </span>
                )}
              </div>
            </div>
          )}

          {/* Safe Gutter Wrapper (px-[16px] in Marking Mode keeps outer left/right handles unclipped at 0% & 100%) */}
          <div className={editorOpen ? 'px-[16px]' : ''}>
            <div
              ref={timelineRef}
              role="group"
              tabIndex={0}
              aria-label="视频片段标注时间轴"
              data-testid="video-clip-timeline"
              data-trimming={editorOpen ? 'true' : 'false'}
              onClick={handleTimelineClick}
              onPointerDown={(e) => startTrimDrag('scrub', e)}
              onKeyDown={(e) => {
                if (!videoElement) return;
                if (e.key === 'ArrowLeft') {
                  e.preventDefault();
                  e.stopPropagation();
                  const t = Math.max(0, currentTime - 2);
                  videoElement.currentTime = t;
                  setCurrentTime(t);
                } else if (e.key === 'ArrowRight') {
                  e.preventDefault();
                  e.stopPropagation();
                  const t = Math.min(effectiveDuration, currentTime + 2);
                  videoElement.currentTime = t;
                  setCurrentTime(t);
                }
              }}
              className={[
                'win-clip-track relative w-full cursor-pointer select-none overflow-visible',
                editorOpen ? 'h-10' : 'h-7',
              ].join(' ')}
            >
              {/* Clipped Track Rail (background, ruler ticks, progress fill, saved clips, dimmed scrims) */}
              <div
                className={[
                  'absolute inset-0 rounded-[var(--win-radius-control)] bg-[var(--bg-elevated)] border overflow-hidden',
                  editorOpen
                    ? 'border-[var(--accent)]/40 shadow-[inset_0_1px_2px_rgba(0,0,0,0.08)]'
                    : 'border-[var(--win-stroke-control)]',
                ].join(' ')}
              >
                {/* Ruler Micro-Ticks (shown in Marking Mode for visual time scale) */}
                {editorOpen &&
                  TIMELINE_RULER_TICKS.map((pct) => (
                    <span
                      key={pct}
                      aria-hidden="true"
                      style={{ left: `${pct}%` }}
                      className="absolute bottom-0 w-px h-2 bg-[var(--win-clip-tick)] pointer-events-none"
                    />
                  ))}

                {/* Current Progress Fill */}
                <div
                  className="absolute inset-y-0 left-0 bg-[var(--accent)]/12 pointer-events-none"
                  style={{ width: `${playheadPct}%` }}
                />

                {/* Saved Clip Segments */}
                {clips.map((clip) => {
                  // Hide static bar of the clip currently loaded into the live trimmer
                  if (editorOpen && editingClipId === clip.id) return null;

                  const clipLeftPct = clampNumber(
                    (clip.startSeconds / effectiveDuration) * 100,
                    0,
                    100,
                  );
                  const rawWidthPct =
                    ((Math.max(clip.endSeconds, clip.startSeconds) - clip.startSeconds) /
                      effectiveDuration) *
                    100;
                  const clipWidthPct = Math.max(1.8, Math.min(100 - clipLeftPct, rawWidthPct));
                  const isActive = activePlayback?.clipId === clip.id;
                  const markerColor = sanitizeClipColorHex(
                    clip.colorHex,
                    CLIP_MARKER_COLORS[0].hex,
                  );
                  const label = `${formatVideoClipRange(clip.startSeconds, clip.endSeconds)}${clip.title ? ` ${clip.title}` : clip.note ? ` ${clip.note.slice(0, 28)}` : ''}`;

                  return (
                    <Tooltip key={clip.id} content={label} side="top">
                      <button
                        type="button"
                        aria-label={`跳转到片段 ${label}`}
                        data-testid={`timeline-marker-${clip.id}`}
                        tabIndex={editorOpen ? -1 : 0}
                        onPointerDown={(e) => {
                          if (!editorOpen) e.stopPropagation();
                        }}
                        onClick={(e) => {
                          if (editorOpen) return;
                          e.stopPropagation();
                          seekAndPlayRange(clip.id, clip.startSeconds, clip.endSeconds, false, true);
                        }}
                        style={{
                          left: `${clipLeftPct}%`,
                          width: `${clipWidthPct}%`,
                          backgroundColor: markerColor,
                        }}
                        className={[
                          'absolute top-1 bottom-1 rounded-[3px] transition-opacity duration-120',
                          editorOpen
                            ? 'opacity-28 pointer-events-none'
                            : isActive
                              ? 'opacity-100 ring-1 ring-white/90 cursor-pointer'
                              : 'opacity-76 hover:opacity-100 cursor-pointer',
                        ].join(' ')}
                      />
                    </Tooltip>
                  );
                })}

                {/* Outside-Range Dimmed Scrims (spotlight effect during Marking Mode) */}
                {editorOpen && activeTrimRange && (
                  <>
                    <div
                      aria-hidden="true"
                      style={{ width: `${startPct}%` }}
                      className="absolute inset-y-0 left-0 bg-[var(--win-clip-scrim)] pointer-events-none"
                    />
                    <div
                      aria-hidden="true"
                      style={{ left: `${endPct}%`, width: `${Math.max(0, 100 - endPct)}%` }}
                      className="absolute inset-y-0 bg-[var(--win-clip-scrim)] pointer-events-none"
                    />
                  </>
                )}
              </div>

              {/* Active Interactive Trimmer Band + Left & Right Draggable Handles ("拉手") */}
              {editorOpen && activeTrimRange && (
                <div
                  data-testid="video-clip-draft-band"
                  style={{
                    left: `${startPct}%`,
                    width: `${bandWidthPct}%`,
                    minWidth: '2px',
                  }}
                  className="absolute inset-y-0 z-10 overflow-visible"
                >
                  {/* Draggable Center Window (slides entire clip preserving duration) */}
                  <Tooltip content="拖动选区平移片段，双击试播" side="top">
                    <div
                      data-testid="clip-range-move-body"
                      onPointerDown={(e) => startTrimDrag('move', e)}
                    onClick={(e) => e.stopPropagation()}
                    onDoubleClick={(e) => {
                      e.stopPropagation();
                      seekAndPlayRange(
                        editingClipId ?? '__draft__',
                        activeTrimRange.start,
                        activeTrimRange.end,
                        false,
                        true,
                      );
                    }}
                    onMouseEnter={() => setHoveredPart('move')}
                    onMouseLeave={() => setHoveredPart((prev) => (prev === 'move' ? null : prev))}
                    style={{
                      borderColor: colorHex,
                      backgroundColor: dragMode === 'move' ? `${colorHex}42` : `${colorHex}26`,
                    }}
                    className={[
                      'absolute inset-0 border-y-2 flex items-center justify-center select-none transition-colors duration-120',
                      dragMode === 'move' ? 'cursor-grabbing' : 'cursor-grab',
                    ].join(' ')}
                  >
                    {bandWidthPct >= 14 && (
                      <span
                        className="px-1.5 py-[1px] rounded-[3px] bg-black/45 text-white text-[10.5px] font-semibold charkle-mono charkle-tabular pointer-events-none select-none shadow-xs"
                      >
                        {formatClipSpanSeconds(activeTrimRange.start, activeTrimRange.end)}
                      </span>
                    )}
                    </div>
                  </Tooltip>

                  {/* Left Trim Handle ("起点拉手") — anchored cleanly to outer left edge of selection */}
                  <div
                    key={`handle-start-wrap-${trimSessionId}`}
                    className="win-clip-handle-intro-left absolute right-full -top-[2px] -bottom-[2px] w-[14px] z-20 rounded-l-[6px]"
                  >
                    <button
                      type="button"
                      role="slider"
                      tabIndex={0}
                      data-testid="clip-handle-start"
                      data-handle-side="start"
                      data-dragging={dragMode === 'start' ? 'true' : 'false'}
                      aria-label="拖动调整片段起点"
                      aria-valuemin={0}
                      aria-valuemax={Math.round(activeTrimRange.end)}
                      aria-valuenow={Math.round(activeTrimRange.start)}
                      aria-valuetext={formatVideoTimestamp(activeTrimRange.start)}
                      onPointerDown={(e) => startTrimDrag('start', e)}
                      onClick={(e) => e.stopPropagation()}
                      onKeyDown={(e) => nudgeTrimHandleByKey('start', e)}
                      onMouseEnter={() => setHoveredPart('start')}
                      onMouseLeave={() => setHoveredPart((prev) => (prev === 'start' ? null : prev))}
                      style={{ backgroundColor: colorHex }}
                      className={[
                        'win-clip-handle relative w-full h-full rounded-l-[6px] rounded-r-[1px] border border-white/35 border-r-0 shadow-[0_2px_8px_rgba(0,0,0,0.28)] cursor-ew-resize flex items-center justify-center outline-none focus-visible:ring-2 focus-visible:ring-white',
                        flashHandle === 'start' ? 'win-clip-handle-flash' : '',
                      ].join(' ')}
                    >
                      {/* Expanded invisible pointer hit pad for effortless grabbing */}
                      <span
                        aria-hidden="true"
                        className="absolute -left-2.5 right-0 -top-1.5 -bottom-1.5"
                      />
                      {/* Tactile grip ridges */}
                      <span
                        aria-hidden="true"
                        className="flex items-center gap-[2px] pointer-events-none"
                      >
                        <span className="w-[1.5px] h-3.5 rounded-full bg-white/92" />
                        <span className="w-[1.5px] h-2.5 rounded-full bg-white/60" />
                      </span>
                    </button>
                  </div>

                  {/* Right Trim Handle ("终点拉手") — anchored cleanly to outer right edge of selection */}
                  <div
                    key={`handle-end-wrap-${trimSessionId}`}
                    className="win-clip-handle-intro-right absolute left-full -top-[2px] -bottom-[2px] w-[14px] z-20 rounded-r-[6px]"
                  >
                    <button
                      type="button"
                      role="slider"
                      tabIndex={0}
                      data-testid="clip-handle-end"
                      data-handle-side="end"
                      data-dragging={dragMode === 'end' ? 'true' : 'false'}
                      aria-label="拖动调整片段终点"
                      aria-valuemin={Math.round(activeTrimRange.start)}
                      aria-valuemax={Math.round(effectiveDuration)}
                      aria-valuenow={Math.round(activeTrimRange.end)}
                      aria-valuetext={formatVideoTimestamp(activeTrimRange.end)}
                      onPointerDown={(e) => startTrimDrag('end', e)}
                      onClick={(e) => e.stopPropagation()}
                      onKeyDown={(e) => nudgeTrimHandleByKey('end', e)}
                      onMouseEnter={() => setHoveredPart('end')}
                      onMouseLeave={() => setHoveredPart((prev) => (prev === 'end' ? null : prev))}
                      style={{ backgroundColor: colorHex }}
                      className={[
                        'win-clip-handle relative w-full h-full rounded-r-[6px] rounded-l-[1px] border border-white/35 border-l-0 shadow-[0_2px_8px_rgba(0,0,0,0.28)] cursor-ew-resize flex items-center justify-center outline-none focus-visible:ring-2 focus-visible:ring-white',
                        flashHandle === 'end' ? 'win-clip-handle-flash' : '',
                      ].join(' ')}
                    >
                      {/* Expanded invisible pointer hit pad */}
                      <span
                        aria-hidden="true"
                        className="absolute left-0 -right-2.5 -top-1.5 -bottom-1.5"
                      />
                      {/* Tactile grip ridges (mirrored symmetry) */}
                      <span
                        aria-hidden="true"
                        className="flex items-center gap-[2px] pointer-events-none"
                      >
                        <span className="w-[1.5px] h-2.5 rounded-full bg-white/60" />
                        <span className="w-[1.5px] h-3.5 rounded-full bg-white/92" />
                      </span>
                    </button>
                  </div>
                </div>
              )}

              {/* Playhead Needle + Subtle Cap */}
              <div
                aria-hidden="true"
                className="absolute inset-y-0 w-[2px] bg-[var(--accent)] pointer-events-none z-30 shadow-[0_0_4px_rgba(0,0,0,0.35)]"
                style={{ left: `calc(${playheadPct}% - 1px)` }}
              >
                <span className="absolute -top-[3px] left-1/2 -translate-x-1/2 w-[7px] h-[5px] rounded-[2px] bg-[var(--accent)] shadow-xs" />
              </div>
            </div>
          </div>

          {/* Subtle Scale Endpoints Footer in Marking Mode */}
          {editorOpen && (
            <div className="px-[16px] flex items-center justify-between gap-2 text-[10.5px] text-[var(--text-tertiary)] charkle-mono charkle-tabular select-none">
              <span>00:00</span>
              <span className="font-sans text-[10.5px] truncate hidden sm:inline">
                点击空白轨道可定位播放点 · 快捷键 I / O 设起终点
              </span>
              <span>{formatVideoTimestamp(effectiveDuration)}</span>
            </div>
          )}
        </div>
      )}

      {/* Inline Clip Composer / Editor (Animated Fluent 2 Reveal) */}
      <AnimatePresence initial={false}>
        {editorOpen && (
          <m.div
            key="clip-editor-card"
            data-clip-editor-open="true"
            data-testid="video-clip-editor"
            initial={{ opacity: 0, y: -6 }}
            animate={{ opacity: 1, y: 0 }}
            exit={{ opacity: 0, y: -4, transition: WIN_TRANSITION_EXIT }}
            transition={WIN_TRANSITION_NORMAL}
            className="rounded-[var(--win-radius-card)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-flyout)] p-3 flex flex-col gap-2.5"
          >
            <div className="flex items-start gap-3 flex-wrap sm:flex-nowrap">
              {/* Keyframe Thumbnail Box */}
              <div className="flex flex-col gap-1.5 shrink-0">
                <div className="relative w-[112px] h-[63px] rounded-[var(--win-radius-control)] overflow-hidden bg-black/85 border border-[var(--win-stroke-card)] flex items-center justify-center">
                  {composerThumbPreviewSrc ? (
                    <img
                      src={composerThumbPreviewSrc}
                      alt="片段关键帧预览"
                      onError={() => setComposerThumbFailed(true)}
                      className="w-full h-full object-cover"
                    />
                  ) : (
                    <VideoClip16Regular className="w-5 h-5 text-white/45" />
                  )}
                </div>
                {canCaptureClips && (
                  <button
                    type="button"
                    data-testid="clip-recapture-frame-btn"
                    onClick={() => {
                      const captured = captureCurrentThumb();
                      if (captured) {
                        manualThumbLockedRef.current = true;
                      } else {
                        pushToast({ message: '视频画面尚未就绪，请稍后重试截帧', tone: 'info' });
                      }
                    }}
                    className="charkle-pressable inline-flex items-center justify-center gap-1 px-2 py-1 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] border border-[var(--win-stroke-control)] text-[11px] font-medium text-[var(--text-primary)] cursor-pointer"
                  >
                    <Camera16Regular className="w-3 h-3" />
                    <span>重截当前帧</span>
                  </button>
                )}
              </div>

              {/* Range Fine-Tune Inputs + Preview + Title */}
              <div className="flex-1 min-w-[200px] flex flex-col gap-2">
                <div className="grid grid-cols-2 gap-2">
                  <label className="flex flex-col gap-1">
                    <span className="text-[11px] font-medium text-[var(--text-secondary)]">
                      起点时间
                    </span>
                    <input
                      type="text"
                      data-testid="clip-start-input"
                      aria-label="片段起点时间"
                      value={startText}
                      onChange={(e) => {
                        setStartText(e.target.value);
                        setValidationError(null);
                      }}
                      placeholder="00:00"
                      className="win-input-elevation w-full min-w-0 h-7 px-2 rounded-[var(--win-radius-control)] bg-[var(--bg-inspector-field)] text-[12px] charkle-mono charkle-tabular text-[var(--text-primary)] outline-none"
                    />
                  </label>

                  <label className="flex flex-col gap-1">
                    <span className="text-[11px] font-medium text-[var(--text-secondary)]">
                      终点时间
                    </span>
                    <input
                      type="text"
                      data-testid="clip-end-input"
                      aria-label="片段终点时间"
                      value={endText}
                      onChange={(e) => {
                        setEndText(e.target.value);
                        setValidationError(null);
                      }}
                      placeholder="00:05"
                      className="win-input-elevation w-full min-w-0 h-7 px-2 rounded-[var(--win-radius-control)] bg-[var(--bg-inspector-field)] text-[12px] charkle-mono charkle-tabular text-[var(--text-primary)] outline-none"
                    />
                  </label>
                </div>

                <div className="flex items-center justify-between gap-2">
                  <input
                    type="text"
                    data-testid="clip-title-input"
                    aria-label="片段标题"
                    value={titleDraft}
                    onChange={(e) => {
                      setTitleDraft(e.target.value);
                      setValidationError(null);
                    }}
                    placeholder="片段标题（与标注说明至少填写一项，例如：运镜转场 / 配色光影）"
                    className="win-input-elevation flex-1 min-w-0 h-7 px-2 rounded-[var(--win-radius-control)] bg-[var(--bg-inspector-field)] text-[12px] text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none"
                  />
                  {canCaptureClips && activeTrimRange && (
                    <Button
                      variant="standard"
                      size="xs"
                      data-testid="clip-preview-btn"
                      onClick={() =>
                        seekAndPlayRange(
                          editingClipId ?? '__draft__',
                          activeTrimRange.start,
                          activeTrimRange.end,
                          false,
                          true,
                        )
                      }
                    >
                      <Play16Filled className="w-3 h-3" />
                      试播 ({formatClipSpanSeconds(activeTrimRange.start, activeTrimRange.end)})
                    </Button>
                  )}
                </div>
              </div>
            </div>

            <textarea
              rows={2}
              data-testid="clip-note-input"
              aria-label="片段标注笔记"
              value={noteDraft}
              onChange={(e) => {
                setNoteDraft(e.target.value);
                setValidationError(null);
              }}
              onKeyDown={(e) => {
                if ((e.ctrlKey || e.metaKey) && e.key === 'Enter') {
                  e.preventDefault();
                  void handleSaveClip();
                }
              }}
              placeholder="记录这段视频的标注说明、构图细节或剪辑参考（Ctrl+Enter 快速保存）…"
              className="win-input-elevation w-full min-h-[54px] max-h-[120px] px-2.5 py-2 rounded-[var(--win-radius-control)] bg-[var(--bg-inspector-field)] text-[12.5px] leading-relaxed text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none resize-y charkle-scroll"
            />

            {validationError && (
              <div
                role="alert"
                data-testid="clip-validation-error"
                className="text-[11.5px] font-medium text-[var(--danger)]"
              >
                {validationError}
              </div>
            )}

            <div className="flex items-center justify-between gap-2 flex-wrap pt-0.5">
              <div className="flex items-center gap-1.5" role="radiogroup" aria-label="片段标记颜色">
                {CLIP_MARKER_COLORS.map((swatch) => {
                  const selected = colorHex.toUpperCase() === swatch.hex.toUpperCase();
                  return (
                    <Tooltip key={swatch.hex} content={swatch.label} side="top">
                      <button
                        type="button"
                        role="radio"
                        aria-checked={selected}
                        aria-label={`标记颜色 ${swatch.label}`}
                        onClick={() => setColorHex(swatch.hex)}
                        style={{ backgroundColor: swatch.hex }}
                        className={[
                          'w-4 h-4 rounded-full cursor-pointer transition-transform duration-120',
                          selected
                            ? 'scale-110 ring-2 ring-offset-2 ring-offset-[var(--bg-elevated)] ring-[var(--text-primary)]'
                            : 'opacity-75 hover:opacity-100',
                        ].join(' ')}
                      />
                    </Tooltip>
                  );
                })}
              </div>

              <div className="flex items-center gap-2">
                <Button variant="standard" size="xs" onClick={closeComposer}>
                  取消
                </Button>
                <Button
                  variant="accent"
                  size="xs"
                  data-testid="clip-save-btn"
                  disabled={saving}
                  onClick={() => void handleSaveClip()}
                >
                  <Checkmark16Regular className="w-3.5 h-3.5" />
                  {saving ? '保存中…' : editingClipId ? '保存修改' : '保存片段标注'}
                </Button>
              </div>
            </div>
          </m.div>
        )}
      </AnimatePresence>

      {/* Saved Clip Annotations List */}
      {clips.length > 0 && (
        <div data-testid="video-clip-list" className="flex flex-col gap-2">
          {clips.map((clip) => {
            const isEditingThis = editorOpen && editingClipId === clip.id;
            const isActiveClip = activePlayback?.clipId === clip.id;
            const isPlayingThis = isActiveClip && isPlaying;
            const isLoopingThis = isActiveClip && activePlayback?.loop;
            const isPlayheadInside =
              canCaptureClips &&
              currentTime >= clip.startSeconds - 0.15 &&
              currentTime <= clip.endSeconds + 0.15;
            const markerColor = sanitizeClipColorHex(clip.colorHex, CLIP_MARKER_COLORS[0].hex);
            const thumbFailed = Boolean(failedThumbIds[clip.id]);
            const thumbSrc =
              clip.hasThumbnail && !thumbFailed
                ? withClipThumbCacheBust(
                    transport.clipThumbnailUrl(asset.id, clip.id),
                    clip.updatedAt,
                  )
                : null;
            const rangeText = formatVideoClipRange(clip.startSeconds, clip.endSeconds);
            const spanText = formatClipSpanSeconds(clip.startSeconds, clip.endSeconds);

            return (
              <div
                key={clip.id}
                data-testid="video-clip-item"
                data-clip-id={clip.id}
                data-clip-active={isActiveClip ? 'true' : 'false'}
                className={[
                  'group rounded-[var(--win-radius-card)] bg-[var(--bg-elevated)] border p-2.5 flex items-start gap-3 transition-colors duration-120',
                  isEditingThis || isActiveClip
                    ? 'border-[var(--accent)] ring-1 ring-[var(--accent)]/30'
                    : isPlayheadInside
                      ? 'border-[var(--accent)]/45'
                      : 'border-[var(--win-stroke-card)] hover:border-[var(--win-stroke-flyout)]',
                ].join(' ')}
              >
                {/* Keyframe Preview Thumbnail (click to seek & play) */}
                <Tooltip content={canCaptureClips ? `跳转到 ${rangeText} 播放` : rangeText} side="top">
                  <button
                    type="button"
                    data-testid={`clip-thumb-btn-${clip.id}`}
                    aria-label={canCaptureClips ? `跳转到片段 ${rangeText} 播放` : `片段 ${rangeText}`}
                    onClick={() => handleTogglePlayClip(clip)}
                    className="relative w-[96px] h-[54px] rounded-[var(--win-radius-control)] overflow-hidden bg-black/85 border border-[var(--win-stroke-control)] shrink-0 flex items-center justify-center cursor-pointer"
                  >
                    {thumbSrc ? (
                      <img
                        src={thumbSrc}
                        alt={clip.title || `片段 ${rangeText}`}
                        onError={() =>
                          setFailedThumbIds((prev) => ({ ...prev, [clip.id]: true }))
                        }
                        className="w-full h-full object-cover"
                      />
                    ) : (
                      <VideoClip16Regular className="w-5 h-5 text-white/45" />
                    )}
                    <span
                      className={[
                        'absolute inset-0 bg-black/35 flex items-center justify-center text-white transition-opacity duration-120',
                        isPlayingThis ? 'opacity-100' : 'opacity-0 group-hover:opacity-100',
                      ].join(' ')}
                    >
                      {isPlayingThis ? (
                        <Pause16Filled className="w-4 h-4" />
                      ) : (
                        <Play16Filled className="w-4 h-4" />
                      )}
                    </span>
                    <span className="absolute bottom-1 right-1 px-1 py-[1px] rounded-[2px] bg-black/78 text-white text-[10px] charkle-mono charkle-tabular leading-tight">
                      {spanText}
                    </span>
                  </button>
                </Tooltip>

                {/* Timestamp + Title + Annotation Body */}
                <div className="flex-1 min-w-0 flex flex-col gap-1">
                  <div className="flex items-center gap-1.5 flex-wrap">
                    <button
                      type="button"
                      data-testid={`clip-range-btn-${clip.id}`}
                      onClick={() => handleTogglePlayClip(clip)}
                      className="inline-flex items-center gap-1.5 px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--win-subtle-hover)] text-[11.5px] font-semibold charkle-mono charkle-tabular text-[var(--text-primary)] cursor-pointer"
                    >
                      <span
                        className="w-2 h-2 rounded-full shrink-0"
                        style={{ backgroundColor: markerColor }}
                      />
                      <span>{rangeText}</span>
                    </button>
                    {clip.title && (
                      <span className="text-[13px] font-semibold text-[var(--text-primary)] truncate">
                        {clip.title}
                      </span>
                    )}
                    {isEditingThis && (
                      <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[10px] font-semibold">
                        编辑中
                      </span>
                    )}
                    {isLoopingThis && (
                      <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[10px] font-semibold">
                        循环中
                      </span>
                    )}
                  </div>

                  {clip.note && (
                    <p className="text-[12.5px] leading-[1.55] text-[var(--text-primary)]/88 whitespace-pre-wrap select-text break-words">
                      {clip.note}
                    </p>
                  )}
                </div>

                {/* Per-Clip Playback, Loop, Edit & Delete Controls */}
                <div className="flex items-center gap-0.5 shrink-0">
                  {canCaptureClips && (
                    <>
                      <Tooltip content={isPlayingThis ? '暂停片段' : '播放此片段'}>
                        <button
                          type="button"
                          aria-label={isPlayingThis ? '暂停片段' : '播放此片段'}
                          data-testid={`clip-play-btn-${clip.id}`}
                          onClick={() => handleTogglePlayClip(clip)}
                          className={[
                            'charkle-pressable w-7 h-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer',
                            isPlayingThis
                              ? 'bg-[var(--accent)] text-[var(--accent-text)]'
                              : 'text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)]',
                          ].join(' ')}
                        >
                          {isPlayingThis ? (
                            <Pause16Filled className="w-3.5 h-3.5" />
                          ) : (
                            <Play16Filled className="w-3.5 h-3.5" />
                          )}
                        </button>
                      </Tooltip>

                      <Tooltip content={isLoopingThis ? '关闭片段循环' : '循环播放此片段'}>
                        <button
                          type="button"
                          aria-label={isLoopingThis ? '关闭片段循环' : '循环播放此片段'}
                          aria-pressed={isLoopingThis}
                          data-testid={`clip-loop-btn-${clip.id}`}
                          onClick={() => handleToggleLoopClip(clip)}
                          className={[
                            'charkle-pressable w-7 h-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer',
                            isLoopingThis
                              ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                              : 'text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)]',
                          ].join(' ')}
                        >
                          {isLoopingThis ? (
                            <ArrowRepeatAll16Filled className="w-3.5 h-3.5" />
                          ) : (
                            <ArrowRepeatAll16Regular className="w-3.5 h-3.5" />
                          )}
                        </button>
                      </Tooltip>
                    </>
                  )}

                  <Tooltip content="编辑片段标注">
                    <button
                      type="button"
                      aria-label="编辑片段标注"
                      data-testid={`clip-edit-btn-${clip.id}`}
                      onClick={() => openEditClipComposer(clip)}
                      className="charkle-pressable w-7 h-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
                    >
                      <Edit16Regular className="w-3.5 h-3.5" />
                    </button>
                  </Tooltip>

                  <Tooltip content="删除片段标注">
                    <button
                      type="button"
                      aria-label="删除片段标注"
                      data-testid={`clip-delete-btn-${clip.id}`}
                      disabled={deletingId === clip.id}
                      onClick={() => void handleDeleteClip(clip)}
                      className="charkle-pressable w-7 h-7 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--danger)] hover:bg-[var(--danger-soft)] disabled:opacity-50 cursor-pointer"
                    >
                      <Delete16Regular className="w-3.5 h-3.5" />
                    </button>
                  </Tooltip>
                </div>
              </div>
            );
          })}
        </div>
      )}
    </section>
  );
};
