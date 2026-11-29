import { WIN_SPRING_SNAPPY } from '../../design-system/MotionPrimitives';
import type { InspectorGroupId } from '../../stores';

/** Duration (ms) for the pre-sampled `WIN_SPRING_SNAPPY` FLIP reorder glide. */
export const INSPECTOR_REORDER_SPRING_DURATION_MS = 280;

/** Reduced-motion fallback pure-opacity settle duration (ms, <= 150ms per Fluent 2 §6.3). */
export const INSPECTOR_REORDER_REDUCED_DURATION_MS = 130;

/** Stationary press duration (ms) that activates long-press reorder pickup without dragging. */
export const INSPECTOR_LONG_PRESS_MS = 260;

/** Pointer travel distance (px) that immediately activates drag reorder. */
export const INSPECTOR_DRAG_THRESHOLD_PX = 6;

/** Floating drag pill exit transition duration (ms, matches `WIN_DURATION.exit`). */
export const INSPECTOR_PILL_EXIT_MS = 135;

/** Drop-settle subtle highlight duration (ms) after releasing a reordered group. */
export const INSPECTOR_SETTLE_PULSE_MS = 340;

/** Scroll edge hot zone (px) inside the inspector scroll container during active drag. */
export const INSPECTOR_AUTO_SCROLL_EDGE_PX = 44;

const REVERSE_SWAP_HYSTERESIS_PX = 14;
const REVERSE_SWAP_COOLDOWN_MS = 140;
const HORIZONTAL_DRAG_TOLERANCE_PX = 96;
const MAX_SWAP_THRESHOLD_PX = 56;
const SPRING_SAMPLE_STEPS = 24;

export interface InspectorGroupLayoutSlot<T extends string = InspectorGroupId> {
  id: T;
  top: number;
  height: number;
}

export interface InspectorDragSwapRecord<T extends string = InspectorGroupId> {
  targetId: T;
  direction: 'up' | 'down';
  pointerY: number;
  at: number;
}

export interface InspectorDragTargetResolution<T extends string = InspectorGroupId> {
  targetId: T | null;
  direction: 'up' | 'down' | null;
  resetLastSwap: boolean;
}

/**
 * Analytically samples the remaining displacement ratio `r(t) in [0..1]` for
 * `WIN_SPRING_SNAPPY` (`stiffness: 480, damping: 36, mass: 0.8`) over
 * `INSPECTOR_REORDER_SPRING_DURATION_MS`.
 */
export function sampleSnappySpringRemaining(steps: number = SPRING_SAMPLE_STEPS): number[] {
  const { stiffness: k, damping: c, mass: m } = WIN_SPRING_SNAPPY;
  const omega0 = Math.sqrt(k / m);
  const zeta = c / (2 * Math.sqrt(k * m));
  const durationSec = INSPECTOR_REORDER_SPRING_DURATION_MS / 1000;
  const samples: number[] = [];

  for (let i = 0; i <= steps; i++) {
    if (i === 0) {
      samples.push(1);
      continue;
    }
    if (i === steps) {
      samples.push(0);
      continue;
    }
    const t = (i / steps) * durationSec;
    const decay = Math.exp(-zeta * omega0 * t);
    let r: number;
    if (zeta < 1) {
      const sqrtTerm = Math.sqrt(1 - zeta * zeta);
      const omegaD = omega0 * sqrtTerm;
      r = decay * (Math.cos(omegaD * t) + (zeta / sqrtTerm) * Math.sin(omegaD * t));
    } else if (Math.abs(zeta - 1) < 1e-6) {
      r = decay * (1 + omega0 * t);
    } else {
      const sqrtTerm = Math.sqrt(zeta * zeta - 1);
      const r1 = -omega0 * (zeta - sqrtTerm);
      const r2 = -omega0 * (zeta + sqrtTerm);
      r = (r2 * Math.exp(r1 * t) - r1 * Math.exp(r2 * t)) / (r2 - r1);
    }
    samples.push(r);
  }
  return samples;
}

const SNAPPY_SPRING_REMAINING = sampleSnappySpringRemaining();

/**
 * Generates compositor-only `translate3d` keyframes reproducing the exact
 * `WIN_SPRING_SNAPPY` curve from `deltaY` down to `0px`.
 */
export function buildInspectorFlipKeyframes(deltaY: number): Keyframe[] {
  return SNAPPY_SPRING_REMAINING.map((remaining, idx) => {
    const y =
      idx === SNAPPY_SPRING_REMAINING.length - 1
        ? 0
        : Math.round(deltaY * remaining * 4) / 4;
    return {
      transform: `translate3d(0, ${y}px, 0)`,
    };
  });
}

/**
 * Detects reduced-motion preference from both OS media query and Windows
 * `SPI_GETCLIENTAREAANIMATION` (`data-animations="disabled"` / store flag).
 */
export function isReducedMotionPreferred(animationsDisabled?: boolean): boolean {
  if (animationsDisabled) return true;
  if (
    typeof document !== 'undefined' &&
    document.documentElement.dataset.animations === 'disabled'
  ) {
    return true;
  }
  if (typeof window !== 'undefined' && typeof window.matchMedia === 'function') {
    try {
      return window.matchMedia('(prefers-reduced-motion: reduce)').matches;
    } catch {
      return false;
    }
  }
  return false;
}

/**
 * Subtle outward neighbor parting away from the actively dragged category slot
 * (`DESIGN.md` drag-to-reorder ripple rhythm, scaled to bordered Windows cards).
 * Always returns `{ offsetY: 0, delayMs: 0 }` when reduced motion is active.
 */
export function computeInspectorRippleMetrics(
  index: number,
  draggedIndex: number,
  reducedMotion: boolean,
): { offsetY: number; delayMs: number } {
  if (reducedMotion || draggedIndex < 0 || index === draggedIndex) {
    return { offsetY: 0, delayMs: 0 };
  }
  const dist = Math.abs(index - draggedIndex) - 1;
  const direction = index < draggedIndex ? -1 : 1;
  const offsetY = Math.round(direction * 3.5 * Math.pow(0.65, dist) * 10) / 10;
  const delayMs = Math.min(dist, 6) * 20;
  return { offsetY, delayMs };
}

/**
 * Runs a GPU-composited FLIP reorder animation on a category slot element via WAAPI.
 * Under reduced motion, executes zero displacement and uses a calm opacity settle.
 */
export function animateInspectorGroupFlip(
  el: HTMLElement,
  deltaY: number,
  options: {
    isDragged: boolean;
    reducedMotion: boolean;
    onSettled?: () => void;
  },
): Animation | null {
  if (Math.abs(deltaY) < 0.5 || typeof el.animate !== 'function') {
    return null;
  }

  if (options.reducedMotion) {
    if (options.isDragged) return null;
    el.dataset.reorderAnimating = 'true';
    const anim = el.animate([{ opacity: 0.78 }, { opacity: 1 }], {
      duration: INSPECTOR_REORDER_REDUCED_DURATION_MS,
      easing: 'linear',
    });
    const cleanup = () => {
      delete el.dataset.reorderAnimating;
      options.onSettled?.();
    };
    anim.onfinish = cleanup;
    anim.oncancel = cleanup;
    return anim;
  }

  el.style.zIndex = options.isDragged ? '1' : '2';
  el.dataset.reorderAnimating = 'true';
  const anim = el.animate(buildInspectorFlipKeyframes(deltaY), {
    duration: INSPECTOR_REORDER_SPRING_DURATION_MS,
    easing: 'linear',
  });
  const cleanup = () => {
    el.style.zIndex = '';
    delete el.dataset.reorderAnimating;
    options.onSettled?.();
  };
  anim.onfinish = cleanup;
  anim.oncancel = cleanup;
  return anim;
}

/**
 * Resolves the next reorder target using untransformed layout geometry
 * (`offsetTop` / `offsetHeight`) so mid-flight FLIP animations never cause
 * hit-test distortion, with direction-gated hysteresis preventing tall/short
 * category ping-pong oscillation.
 */
export function resolveInspectorDragTarget<T extends string = InspectorGroupId>(params: {
  slots: readonly InspectorGroupLayoutSlot<T>[];
  draggedGroupId: T;
  pointerX: number;
  pointerYInList: number;
  listLeft: number;
  listWidth: number;
  lastSwap: InspectorDragSwapRecord<T> | null;
  now: number;
  horizontalTolerancePx?: number;
}): InspectorDragTargetResolution<T> {
  const {
    slots,
    draggedGroupId,
    pointerX,
    pointerYInList,
    listLeft,
    listWidth,
    lastSwap,
    now,
    horizontalTolerancePx = HORIZONTAL_DRAG_TOLERANCE_PX,
  } = params;

  if (slots.length < 2) {
    return { targetId: null, direction: null, resetLastSwap: false };
  }

  if (
    listWidth > 0 &&
    (pointerX < listLeft - horizontalTolerancePx ||
      pointerX > listLeft + listWidth + horizontalTolerancePx)
  ) {
    return { targetId: null, direction: null, resetLastSwap: false };
  }

  const fromIdx = slots.findIndex((s) => s.id === draggedGroupId);
  if (fromIdx === -1) {
    return { targetId: null, direction: null, resetLastSwap: false };
  }

  let hoveredIdx = -1;
  const firstSlot = slots[0];
  const lastSlot = slots[slots.length - 1];

  if (pointerYInList < firstSlot.top) {
    hoveredIdx = 0;
  } else if (pointerYInList > lastSlot.top + lastSlot.height) {
    hoveredIdx = slots.length - 1;
  } else {
    for (let i = 0; i < slots.length; i++) {
      const slot = slots[i];
      const nextTop = i + 1 < slots.length ? slots[i + 1].top : slot.top + slot.height;
      const lowerBound = i === 0 ? slot.top : (slots[i - 1].top + slots[i - 1].height + slot.top) / 2;
      const upperBound = i + 1 < slots.length ? (slot.top + slot.height + nextTop) / 2 : slot.top + slot.height;
      if (pointerYInList >= lowerBound && pointerYInList <= upperBound) {
        hoveredIdx = i;
        break;
      }
    }
  }

  if (hoveredIdx === -1) {
    return { targetId: null, direction: null, resetLastSwap: false };
  }

  const targetSlot = slots[hoveredIdx];
  if (targetSlot.id === draggedGroupId) {
    return { targetId: null, direction: null, resetLastSwap: true };
  }

  const direction: 'up' | 'down' = fromIdx < hoveredIdx ? 'down' : 'up';

  // Anti-oscillation gate: after swapping a short & tall card, require genuine
  // reverse pointer travel before allowing an immediate swap back with the same card.
  if (lastSwap && lastSwap.targetId === targetSlot.id && lastSwap.direction !== direction) {
    const movedBackEnough =
      direction === 'up'
        ? pointerYInList <= lastSwap.pointerY - REVERSE_SWAP_HYSTERESIS_PX
        : pointerYInList >= lastSwap.pointerY + REVERSE_SWAP_HYSTERESIS_PX;
    if (!movedBackEnough || now - lastSwap.at < REVERSE_SWAP_COOLDOWN_MS) {
      return { targetId: null, direction: null, resetLastSwap: false };
    }
  }

  const penetration = Math.min(targetSlot.height * 0.45, MAX_SWAP_THRESHOLD_PX);
  const crossed =
    direction === 'down'
      ? pointerYInList >= targetSlot.top + penetration
      : pointerYInList <= targetSlot.top + targetSlot.height - penetration;

  if (!crossed) {
    return { targetId: null, direction: null, resetLastSwap: false };
  }

  return {
    targetId: targetSlot.id,
    direction,
    resetLastSwap: false,
  };
}

/**
 * Computes edge auto-scroll velocity (px/frame) when dragging near the top or
 * bottom edge of the inspector scroll viewport.
 */
export function computeInspectorAutoScrollDelta(
  pointerY: number,
  containerTop: number,
  containerBottom: number,
): number {
  if (containerBottom <= containerTop) return 0;
  const distTop = pointerY - containerTop;
  if (distTop >= 0 && distTop < INSPECTOR_AUTO_SCROLL_EDGE_PX) {
    const ratio = 1 - distTop / INSPECTOR_AUTO_SCROLL_EDGE_PX;
    return -Math.round((2 + ratio * 8) * 10) / 10;
  }
  const distBottom = containerBottom - pointerY;
  if (distBottom >= 0 && distBottom < INSPECTOR_AUTO_SCROLL_EDGE_PX) {
    const ratio = 1 - distBottom / INSPECTOR_AUTO_SCROLL_EDGE_PX;
    return Math.round((2 + ratio * 8) * 10) / 10;
  }
  return 0;
}
