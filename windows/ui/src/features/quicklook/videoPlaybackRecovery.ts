import { useCallback, useEffect, useRef } from 'react';
import type React from 'react';

export const MAX_TRANSIENT_VIDEO_RETRIES = 2;

export type VideoErrorKind = 'ignore' | 'retryable' | 'fatal';

/**
 * Classifies an HTML5 `<video>` error event so benign range/seek aborts (`MEDIA_ERR_ABORTED`)
 * never kick the user out of playback and transient local-protocol or network interruptions
 * (`MEDIA_ERR_NETWORK`) can recover in-place without unmounting the `<video>` element or exiting
 * fullscreen.
 */
export function classifyVideoError(video: HTMLVideoElement | null | undefined): VideoErrorKind {
  const code = video?.error?.code;
  if (code === 1) {
    // MediaError.MEDIA_ERR_ABORTED
    return 'ignore';
  }
  if (code === 2) {
    // MediaError.MEDIA_ERR_NETWORK
    return 'retryable';
  }
  return 'fatal';
}

export interface ResilientVideoErrorOptions {
  src: string | undefined;
  videoRef: React.MutableRefObject<HTMLVideoElement | null>;
  onFatalError?: () => void;
  retryDelaysMs?: readonly [number, number];
}

/**
 * Recovers from transient `MEDIA_ERR_NETWORK` interruptions on the existing `<video>` node
 * (preserving playback position, play state, and active fullscreen session) while ignoring
 * benign `MEDIA_ERR_ABORTED` events and immediately forwarding genuine fatal/decode errors.
 */
export function useResilientVideoError({
  src,
  videoRef,
  onFatalError,
  retryDelaysMs = [350, 850],
}: ResilientVideoErrorOptions) {
  const retryCountRef = useRef(0);
  const retryTimerRef = useRef<number | null>(null);
  const cleanupRestoreListenerRef = useRef<(() => void) | null>(null);
  const onFatalRef = useRef(onFatalError);
  onFatalRef.current = onFatalError;

  const clearPendingRetry = useCallback(() => {
    if (retryTimerRef.current !== null && typeof window !== 'undefined') {
      window.clearTimeout(retryTimerRef.current);
    }
    retryTimerRef.current = null;
    cleanupRestoreListenerRef.current?.();
    cleanupRestoreListenerRef.current = null;
  }, []);

  useEffect(() => {
    retryCountRef.current = 0;
    clearPendingRetry();
    return clearPendingRetry;
  }, [src, clearPendingRetry]);

  const handlePlaying = useCallback(() => {
    retryCountRef.current = 0;
  }, []);

  const handleError = useCallback(
    (e?: React.SyntheticEvent<HTMLVideoElement>) => {
      const video = e?.currentTarget ?? videoRef.current;
      const kind = classifyVideoError(video);
      if (kind === 'ignore') {
        return;
      }
      if (
        kind === 'retryable' &&
        video &&
        src &&
        retryCountRef.current < MAX_TRANSIENT_VIDEO_RETRIES
      ) {
        const attempt = retryCountRef.current;
        retryCountRef.current = attempt + 1;
        const resumeTime =
          Number.isFinite(video.currentTime) && video.currentTime > 0 ? video.currentTime : 0;
        const shouldResumePlay = !video.paused || video.autoplay;
        const delayMs = retryDelaysMs[attempt] ?? retryDelaysMs[retryDelaysMs.length - 1] ?? 500;

        clearPendingRetry();
        retryTimerRef.current = window.setTimeout(() => {
          retryTimerRef.current = null;
          const live = videoRef.current;
          if (!live || !src) return;

          const restoreAndPlay = () => {
            cleanupRestoreListenerRef.current = null;
            if (resumeTime > 0) {
              try {
                const target =
                  Number.isFinite(live.duration) && live.duration > 0
                    ? Math.min(resumeTime, Math.max(0, live.duration - 0.1))
                    : resumeTime;
                live.currentTime = target;
              } catch {
                // Ignore if stream metadata is not seekable yet
              }
            }
            if (shouldResumePlay) {
              try {
                const playPromise = live.play();
                if (playPromise && typeof playPromise.catch === 'function') {
                  playPromise.catch(() => {});
                }
              } catch {
                // Ignore autoplay policy rejections
              }
            }
          };

          live.addEventListener('loadedmetadata', restoreAndPlay, { once: true });
          cleanupRestoreListenerRef.current = () => {
            live.removeEventListener('loadedmetadata', restoreAndPlay);
          };

          try {
            // Reload the same `<video>` element in place so active fullscreen is preserved.
            live.load();
          } catch {
            clearPendingRetry();
            onFatalRef.current?.();
          }
        }, delayMs);
        return;
      }

      clearPendingRetry();
      onFatalRef.current?.();
    },
    [src, videoRef, retryDelaysMs, clearPendingRetry],
  );

  return { handleError, handlePlaying, clearPendingRetry };
}
