import { isSystemMotionReduced } from './security';

/**
 * Locked cross-platform hover timing matrix matching macOS `HoverIntentClock.swift`
 * & `CharkleTooltip.swift` millisecond-for-millisecond.
 */
export const HOVER_TIMINGS = {
  // Tier 1: Label (Tooltip)
  tooltipOpenMs: 500,
  tooltipCloseMs: 0,
  tooltipWarmWindowMs: 400,
  tooltipEnterFadeMs: 140,
  tooltipExitFadeMs: 60,

  // Tier 2: Card (Hover Card / Cascading Submenu)
  hoverCardOpenMs: 700,
  hoverCardCloseGraceMs: 300,
  hoverCardWarmWindowMs: 400,
  hoverCardEnterMs: 200,
  hoverCardExitMs: 120,
  submenuSlowRestMs: 60,

  // Tier 3B: Gallery Video/GIF Hover Preview
  previewOpenMs: 500,
  previewWarmWindowMs: 300,
  previewSiblingSlowRestMs: 60,
  previewFadeInMs: 250,
  previewFadeOutMs: 140,

  // Shared Pointer Velocity Gate
  velocityWindowMs: 90,
  maxRestSpeedPxPerMs: 0.1, // <= 0.1 px/ms (100 px/s)
} as const;

export interface HoverClock {
  now: () => number;
  setTimeout: (fn: () => void, ms: number) => number;
  clearTimeout: (handle: number) => void;
}

const DEFAULT_CLOCK: HoverClock = {
  now: () => (typeof performance !== 'undefined' ? performance.now() : Date.now()),
  setTimeout: (fn, ms) => window.setTimeout(fn, ms),
  clearTimeout: (handle) => window.clearTimeout(handle),
};

interface VelocitySample {
  x: number;
  y: number;
  t: number;
}

/**
 * Tracks pointer movement over a trailing 90ms rolling window to distinguish
 * deliberate hover rest (`<= 0.1 px/ms`) from fast cursor sweeps across cards or toolbars.
 */
export class PointerVelocityTracker {
  private samples: VelocitySample[] = [];
  private readonly windowMs: number;
  private readonly maxRestSpeedPxPerMs: number;
  private readonly clock: Pick<HoverClock, 'now'>;

  constructor(options?: {
    windowMs?: number;
    maxRestSpeedPxPerMs?: number;
    clock?: Pick<HoverClock, 'now'>;
  }) {
    this.windowMs = options?.windowMs ?? HOVER_TIMINGS.velocityWindowMs;
    this.maxRestSpeedPxPerMs =
      options?.maxRestSpeedPxPerMs ?? HOVER_TIMINGS.maxRestSpeedPxPerMs;
    this.clock = options?.clock ?? DEFAULT_CLOCK;
  }

  record(x: number, y: number, now = this.clock.now()): void {
    this.samples.push({ x, y, t: now });
    this.prune(now);
  }

  private prune(now: number): void {
    const cutoff = now - this.windowMs;
    while (
      this.samples.length > 24 ||
      (this.samples.length > 1 && this.samples[0].t < cutoff)
    ) {
      this.samples.shift();
    }
  }

  speedPxPerMs(now = this.clock.now()): number {
    this.prune(now);
    if (this.samples.length === 0) return 0;
    const latest = this.samples[this.samples.length - 1];
    if (now - latest.t > this.windowMs) return 0;
    if (this.samples.length < 2) return 0;
    const earliest = this.samples[0];
    const dt = Math.max(1, latest.t - earliest.t);
    const dist = Math.hypot(latest.x - earliest.x, latest.y - earliest.y);
    return dist / dt;
  }

  isSlowRest(now = this.clock.now()): boolean {
    return this.speedPxPerMs(now) <= this.maxRestSpeedPxPerMs;
  }

  reset(): void {
    this.samples.length = 0;
  }
}

export type HoverDeactivateReason = 'leave' | 'instant';
export type HoverCancelReason =
  | 'press'
  | 'drag'
  | 'scroll'
  | 'quicklook'
  | 'contextmenu';

interface PreviewEntry {
  id: string;
  onActivate: () => void;
  onDeactivate: (reason: HoverDeactivateReason) => void;
}

/**
 * Single-clock coordinator guaranteeing at most ONE active gallery video/GIF preview
 * decoder across the entire viewport, with 500ms cold dwell, 60ms warm sibling switch
 * inside a 300ms warm window, 90ms velocity gate, and 0ms cancellation on press/scroll/drag.
 */
export class HoverPreviewCoordinator {
  private active: PreviewEntry | null = null;
  private pending: PreviewEntry | null = null;
  private pendingTimer: number | null = null;
  private lastActiveEndedAt = 0;
  private readonly clock: HoverClock;
  private readonly tracker: PointerVelocityTracker;
  private readonly isReducedMotion: () => boolean;

  constructor(options?: {
    clock?: HoverClock;
    isReducedMotion?: () => boolean;
  }) {
    this.clock = options?.clock ?? DEFAULT_CLOCK;
    this.tracker = new PointerVelocityTracker({ clock: this.clock });
    this.isReducedMotion = options?.isReducedMotion ?? isSystemMotionReduced;
  }

  private clearPendingTimer(): void {
    if (this.pendingTimer !== null) {
      this.clock.clearTimeout(this.pendingTimer);
      this.pendingTimer = null;
    }
  }

  private isWarm(now: number): boolean {
    return (
      this.active !== null ||
      (this.lastActiveEndedAt > 0 &&
        now - this.lastActiveEndedAt <= HOVER_TIMINGS.previewWarmWindowMs)
    );
  }

  private schedulePending(entry: PreviewEntry, now: number): void {
    this.clearPendingTimer();
    this.pending = entry;
    const dwellMs = this.isWarm(now)
      ? HOVER_TIMINGS.previewSiblingSlowRestMs
      : HOVER_TIMINGS.previewOpenMs;

    this.pendingTimer = this.clock.setTimeout(() => {
      this.pendingTimer = null;
      if (!this.pending || this.pending.id !== entry.id) return;
      if (this.isReducedMotion()) {
        this.pending = null;
        return;
      }
      const fireNow = this.clock.now();
      if (!this.tracker.isSlowRest(fireNow)) {
        // Still sweeping fast: wait for slow-rest movement to re-arm.
        return;
      }
      const next = this.pending;
      this.pending = null;
      if (this.active && this.active.id !== next.id) {
        const prev = this.active;
        this.active = null;
        this.lastActiveEndedAt = fireNow;
        prev.onDeactivate('leave');
      }
      this.active = next;
      next.onActivate();
    }, dwellMs);
  }

  enter(
    id: string,
    x: number,
    y: number,
    onActivate: () => void,
    onDeactivate: (reason: HoverDeactivateReason) => void,
  ): void {
    if (this.isReducedMotion()) return;
    const now = this.clock.now();
    this.tracker.record(x, y, now);

    if (this.active?.id === id) {
      // Re-entered currently active card (keep active cleanly)
      this.active = { id, onActivate, onDeactivate };
      this.clearPendingTimer();
      this.pending = null;
      return;
    }

    this.schedulePending({ id, onActivate, onDeactivate }, now);
  }

  move(id: string, x: number, y: number): void {
    if (this.isReducedMotion()) return;
    const now = this.clock.now();
    this.tracker.record(x, y, now);

    if (this.pending && this.pending.id === id) {
      if (!this.tracker.isSlowRest(now)) {
        // Fast sweep: push out activation so quick sweeps spawn zero decoders.
        this.schedulePending(this.pending, now);
      } else if (this.pendingTimer === null) {
        // Pointer slowed down after an earlier fast sweep skipped activation: re-arm.
        this.schedulePending(this.pending, now);
      }
    }
  }

  leave(id: string): void {
    if (this.pending?.id === id) {
      this.clearPendingTimer();
      this.pending = null;
    }
    if (this.active?.id === id) {
      const prev = this.active;
      this.active = null;
      this.lastActiveEndedAt = this.clock.now();
      prev.onDeactivate('leave');
    }
  }

  cancelAll(_reason: HoverCancelReason): void {
    this.clearPendingTimer();
    this.pending = null;
    this.lastActiveEndedAt = 0;
    this.tracker.reset();
    if (this.active) {
      const prev = this.active;
      this.active = null;
      prev.onDeactivate('instant');
    }
  }

  getActiveId(): string | null {
    return this.active?.id ?? null;
  }

  getPendingId(): string | null {
    return this.pending?.id ?? null;
  }
}

export function createHoverPreviewCoordinator(options?: {
  clock?: HoverClock;
  isReducedMotion?: () => boolean;
}): HoverPreviewCoordinator {
  return new HoverPreviewCoordinator(options);
}

export const galleryHoverPreviewCoordinator = new HoverPreviewCoordinator();

interface HoverCardEntry {
  id: string;
  setOpen: (open: boolean) => void;
}

/**
 * Shared Tier-2 Hover Card coordinator:
 * - 700ms cold open dwell (velocity-gated: > 0.1 px/ms fast sweeps are ignored)
 * - 300ms close grace when leaving trigger/popup (cancelled on pointer re-enter)
 * - 60ms slow-rest swap between sibling hover cards within a 400ms warm window
 * - Instant 0ms close on Escape or outside press
 */
export class HoverCardCoordinator {
  private active: HoverCardEntry | null = null;
  private pendingOpen: HoverCardEntry | null = null;
  private openTimer: number | null = null;
  private closeTimer: number | null = null;
  private lastClosedAt = 0;
  private readonly clock: HoverClock;
  private readonly tracker: PointerVelocityTracker;

  constructor(options?: { clock?: HoverClock }) {
    this.clock = options?.clock ?? DEFAULT_CLOCK;
    this.tracker = new PointerVelocityTracker({ clock: this.clock });
  }

  private clearOpenTimer(): void {
    if (this.openTimer !== null) {
      this.clock.clearTimeout(this.openTimer);
      this.openTimer = null;
    }
  }

  private clearCloseTimer(): void {
    if (this.closeTimer !== null) {
      this.clock.clearTimeout(this.closeTimer);
      this.closeTimer = null;
    }
  }

  private isWarm(now: number): boolean {
    return (
      this.active !== null ||
      (this.lastClosedAt > 0 &&
        now - this.lastClosedAt <= HOVER_TIMINGS.hoverCardWarmWindowMs)
    );
  }

  private scheduleOpen(entry: HoverCardEntry, now: number, customOpenMs?: number): void {
    this.clearOpenTimer();
    this.pendingOpen = entry;
    const warm = this.isWarm(now);
    const delayMs = warm
      ? HOVER_TIMINGS.submenuSlowRestMs
      : (customOpenMs ?? HOVER_TIMINGS.hoverCardOpenMs);

    this.openTimer = this.clock.setTimeout(() => {
      this.openTimer = null;
      if (!this.pendingOpen || this.pendingOpen.id !== entry.id) return;
      const fireNow = this.clock.now();
      if (!this.tracker.isSlowRest(fireNow)) {
        return;
      }
      const next = this.pendingOpen;
      this.pendingOpen = null;
      this.clearCloseTimer();
      if (this.active && this.active.id !== next.id) {
        const prev = this.active;
        this.active = null;
        prev.setOpen(false);
      }
      this.active = next;
      next.setOpen(true);
    }, delayMs);
  }

  enterTrigger(
    id: string,
    x: number,
    y: number,
    setOpen: (open: boolean) => void,
    customOpenMs?: number,
  ): void {
    const now = this.clock.now();
    this.tracker.record(x, y, now);

    if (this.active?.id === id) {
      this.clearCloseTimer();
      this.active = { id, setOpen };
      return;
    }

    this.scheduleOpen({ id, setOpen }, now, customOpenMs);
  }

  moveTrigger(id: string, x: number, y: number, customOpenMs?: number): void {
    const now = this.clock.now();
    this.tracker.record(x, y, now);
    if (this.pendingOpen && this.pendingOpen.id === id) {
      if (!this.tracker.isSlowRest(now)) {
        this.scheduleOpen(this.pendingOpen, now, customOpenMs);
      } else if (this.openTimer === null) {
        this.scheduleOpen(this.pendingOpen, now, customOpenMs);
      }
    }
  }

  enterPopup(id: string): void {
    if (this.active?.id === id) {
      this.clearCloseTimer();
    }
  }

  leave(id: string, customCloseMs?: number): void {
    if (this.pendingOpen?.id === id) {
      this.clearOpenTimer();
      this.pendingOpen = null;
    }
    if (this.active?.id === id) {
      this.clearCloseTimer();
      const target = this.active;
      const graceMs = customCloseMs ?? HOVER_TIMINGS.hoverCardCloseGraceMs;
      this.closeTimer = this.clock.setTimeout(() => {
        this.closeTimer = null;
        if (this.active?.id === target.id) {
          this.active = null;
          this.lastClosedAt = this.clock.now();
          target.setOpen(false);
        }
      }, graceMs);
    }
  }

  closeImmediate(id?: string): void {
    if (!id || this.pendingOpen?.id === id) {
      this.clearOpenTimer();
      this.pendingOpen = null;
    }
    if (!id || this.active?.id === id) {
      this.clearCloseTimer();
      if (this.active) {
        const prev = this.active;
        this.active = null;
        this.lastClosedAt = 0;
        prev.setOpen(false);
      }
    }
    if (!id) {
      this.tracker.reset();
    }
  }

  getActiveId(): string | null {
    return this.active?.id ?? null;
  }
}

export function createHoverCardCoordinator(options?: {
  clock?: HoverClock;
}): HoverCardCoordinator {
  return new HoverCardCoordinator(options);
}

export const sharedHoverCardCoordinator = new HoverCardCoordinator();
