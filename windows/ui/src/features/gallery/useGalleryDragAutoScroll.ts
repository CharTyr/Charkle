import { useEffect, useRef, type RefObject } from 'react';
import { useDndStore } from '../dnd/dndStore';

const AUTO_SCROLL_HOT_ZONE_PX = 52;
const AUTO_SCROLL_MIN_STEP_PX = 2.5;
const AUTO_SCROLL_MAX_EXTRA_PX = 10;

export function computeGalleryDragScrollDelta(
  pointerY: number,
  topBoundary: number,
  bottomBoundary: number,
): number {
  if (bottomBoundary <= topBoundary) return 0;

  // Top edge hot zone (includes the sticky header band above topBoundary so dragging upward scrolls smoothly)
  const distFromTop = pointerY - topBoundary;
  if (distFromTop < AUTO_SCROLL_HOT_ZONE_PX && distFromTop > -72) {
    const clampedDist = Math.max(0, distFromTop);
    const ratio = 1 - clampedDist / AUTO_SCROLL_HOT_ZONE_PX;
    return -Math.round((AUTO_SCROLL_MIN_STEP_PX + ratio * AUTO_SCROLL_MAX_EXTRA_PX) * 10) / 10;
  }

  // Bottom edge hot zone
  const distFromBottom = bottomBoundary - pointerY;
  if (distFromBottom >= 0 && distFromBottom < AUTO_SCROLL_HOT_ZONE_PX) {
    const ratio = 1 - distFromBottom / AUTO_SCROLL_HOT_ZONE_PX;
    return Math.round((AUTO_SCROLL_MIN_STEP_PX + ratio * AUTO_SCROLL_MAX_EXTRA_PX) * 10) / 10;
  }

  return 0;
}

/**
 * Demand-driven edge auto-scroll for virtualized gallery views while dragging assets to reorder.
 * Attaches zero listeners and schedules zero animation frames when idle.
 */
export function useGalleryDragAutoScroll(params: {
  scrollRef: RefObject<HTMLDivElement | null>;
  enabled: boolean;
  topInset: number;
}): void {
  const { scrollRef, enabled, topInset } = params;
  const isDraggingAssets = useDndStore((s) => s.pointerDrag?.kind === 'assets');
  const topInsetRef = useRef(topInset);
  topInsetRef.current = topInset;

  useEffect(() => {
    if (!enabled || !isDraggingAssets) return;

    let rafId: number | null = null;
    let pointerX = useDndStore.getState().pointerPos.x;
    let pointerY = useDndStore.getState().pointerPos.y;

    const stop = () => {
      if (rafId !== null) {
        window.cancelAnimationFrame(rafId);
        rafId = null;
      }
    };

    const resolveDelta = (): number => {
      const el = scrollRef.current;
      if (!el) return 0;
      const rect = el.getBoundingClientRect();
      if (rect.width <= 0 || rect.height <= 0) return 0;
      if (pointerX < rect.left || pointerX > rect.right) return 0;
      const effectiveTop = rect.top + Math.min(Math.max(0, topInsetRef.current), 64);
      return computeGalleryDragScrollDelta(pointerY, effectiveTop, rect.bottom);
    };

    const tick = () => {
      rafId = null;
      const el = scrollRef.current;
      if (!el || useDndStore.getState().pointerDrag?.kind !== 'assets') return;
      const delta = resolveDelta();
      if (delta === 0) return;

      const prevTop = el.scrollTop;
      el.scrollTop = Math.max(0, prevTop + delta);
      if (el.scrollTop !== prevTop) {
        rafId = window.requestAnimationFrame(tick);
      }
    };

    const ensureRunning = () => {
      if (resolveDelta() !== 0) {
        if (rafId === null) {
          rafId = window.requestAnimationFrame(tick);
        }
      } else {
        stop();
      }
    };

    const onPointerMove = (ev: PointerEvent) => {
      pointerX = ev.clientX;
      pointerY = ev.clientY;
      ensureRunning();
    };

    window.addEventListener('pointermove', onPointerMove, true);
    ensureRunning();

    return () => {
      stop();
      window.removeEventListener('pointermove', onPointerMove, true);
    };
  }, [enabled, isDraggingAssets, scrollRef]);
}
