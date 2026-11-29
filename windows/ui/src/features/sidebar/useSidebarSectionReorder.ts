import type React from 'react';
import { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import {
  DEFAULT_SIDEBAR_SECTION_ORDER,
  useCoordinatorStore,
  type SidebarSectionId,
} from '../../stores';
import { useDndStore } from '../dnd/dndStore';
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
} from '../inspector/inspectorGroupReorderMotion';

/** Stationary press duration (ms) that activates long-press reorder pickup without dragging. */
export const SIDEBAR_SECTION_LONG_PRESS_MS = INSPECTOR_LONG_PRESS_MS;
/** Pointer travel distance (px) that immediately activates drag-to-reorder. */
export const SIDEBAR_SECTION_DRAG_THRESHOLD_PX = INSPECTOR_DRAG_THRESHOLD_PX;
/** Horizontal tolerance (px) outside the sidebar before ignoring target swaps. */
const SIDEBAR_SECTION_HORIZONTAL_TOLERANCE_PX = 120;

export interface SidebarSectionDragMeta {
  sectionId: SidebarSectionId;
  label: string;
  iconName: string;
  itemCount: number;
}

export interface FloatingSidebarSectionPillState extends SidebarSectionDragMeta {
  leaving: boolean;
}

interface InternalDragSession extends SidebarSectionDragMeta {
  pointerId: number;
  captureEl: HTMLElement | null;
  startX: number;
  startY: number;
  currentX: number;
  currentY: number;
  active: boolean;
  initialOrder: SidebarSectionId[];
  lastSwap: InspectorDragSwapRecord<SidebarSectionId> | null;
}

export interface UseSidebarSectionReorderOptions {
  scrollContainerRef: React.RefObject<HTMLDivElement | null>;
  sectionListRef: React.RefObject<HTMLDivElement | null>;
  visibleSectionIds: readonly SidebarSectionId[];
  animationsDisabled?: boolean;
  disabled?: boolean;
  onMoveSection: (dragged: SidebarSectionId, target: SidebarSectionId) => void;
  onRestoreOrder: (order: readonly SidebarSectionId[]) => void;
}

export interface UseSidebarSectionReorderResult {
  pressingSectionId: SidebarSectionId | null;
  activeDragSectionId: SidebarSectionId | null;
  floatingDragPill: FloatingSidebarSectionPillState | null;
  recentlyDroppedSectionId: SidebarSectionId | null;
  dragPillRef: React.RefObject<HTMLDivElement | null>;
  dragPillPosRef: React.RefObject<{ x: number; y: number }>;
  sectionSlotRefCallbacks: Record<SidebarSectionId, (el: HTMLDivElement | null) => void>;
  capturePositionsForFlip: () => void;
  triggerDropSettle: (sectionId: SidebarSectionId) => void;
  getNeighborRipple: (sectionIndex: number) => { offsetY: number; delayMs: number };
  startSectionPointerDown: (
    e: React.PointerEvent<HTMLElement>,
    meta: SidebarSectionDragMeta,
  ) => void;
  handleHeaderClickCapture: (e: React.MouseEvent<HTMLElement>) => void;
  wasRecentSectionDrag: () => boolean;
}

export function useSidebarSectionReorder({
  scrollContainerRef,
  sectionListRef,
  visibleSectionIds,
  animationsDisabled = false,
  disabled = false,
  onMoveSection,
  onRestoreOrder,
}: UseSidebarSectionReorderOptions): UseSidebarSectionReorderResult {
  const [pressingSectionId, setPressingSectionId] = useState<SidebarSectionId | null>(null);
  const [activeDragSectionId, setActiveDragSectionId] = useState<SidebarSectionId | null>(null);
  const [floatingDragPill, setFloatingDragPill] =
    useState<FloatingSidebarSectionPillState | null>(null);
  const [recentlyDroppedSectionId, setRecentlyDroppedSectionId] =
    useState<SidebarSectionId | null>(null);
  const [listening, setListening] = useState(false);

  const sessionRef = useRef<InternalDragSession | null>(null);
  const dragPillRef = useRef<HTMLDivElement | null>(null);
  const dragPillPosRef = useRef<{ x: number; y: number }>({ x: 0, y: 0 });

  const sectionSlotElsRef = useRef<Map<SidebarSectionId, HTMLDivElement>>(new Map());
  const pendingFlipFirstTopsRef = useRef<Map<SidebarSectionId, number> | null>(null);
  const activeFlipAnimsRef = useRef<Map<SidebarSectionId, Animation>>(new Map());
  const committedOrderKeyRef = useRef<string>('');
  const visibleSectionIdsRef = useRef<readonly SidebarSectionId[]>(visibleSectionIds);
  visibleSectionIdsRef.current = visibleSectionIds;

  const longPressTimerRef = useRef<number | null>(null);
  const pillExitTimerRef = useRef<number | null>(null);
  const dropSettleTimerRef = useRef<number | null>(null);
  const autoScrollRafRef = useRef<number | null>(null);
  const bodyCursorPrevRef = useRef<string | null>(null);
  const bodyUserSelectPrevRef = useRef<string | null>(null);
  const lastDragEndedAtRef = useRef<number>(0);

  const onMoveSectionRef = useRef(onMoveSection);
  onMoveSectionRef.current = onMoveSection;
  const onRestoreOrderRef = useRef(onRestoreOrder);
  onRestoreOrderRef.current = onRestoreOrder;

  const sectionSlotRefCallbacks = useMemo(() => {
    const callbacks = {} as Record<SidebarSectionId, (el: HTMLDivElement | null) => void>;
    for (const sectionId of DEFAULT_SIDEBAR_SECTION_ORDER) {
      callbacks[sectionId] = (el: HTMLDivElement | null) => {
        if (el) {
          sectionSlotElsRef.current.set(sectionId, el);
        } else {
          sectionSlotElsRef.current.delete(sectionId);
        }
      };
    }
    return callbacks;
  }, []);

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

  const stopAutoScroll = useCallback(() => {
    if (autoScrollRafRef.current !== null) {
      window.cancelAnimationFrame(autoScrollRafRef.current);
      autoScrollRafRef.current = null;
    }
  }, []);

  const clearLongPressTimer = useCallback(() => {
    if (longPressTimerRef.current !== null) {
      window.clearTimeout(longPressTimerRef.current);
      longPressTimerRef.current = null;
    }
  }, []);

  const restoreBodyDragStyle = useCallback(() => {
    if (typeof document === 'undefined') return;
    if (bodyCursorPrevRef.current !== null) {
      document.body.style.cursor = bodyCursorPrevRef.current;
      bodyCursorPrevRef.current = null;
    }
    if (bodyUserSelectPrevRef.current !== null) {
      document.body.style.userSelect = bodyUserSelectPrevRef.current;
      bodyUserSelectPrevRef.current = null;
    }
  }, []);

  const capturePositionsForFlip = useCallback(() => {
    const listEl = sectionListRef.current;
    if (!listEl) return;
    const listRect = listEl.getBoundingClientRect();
    const snapshot = new Map<SidebarSectionId, number>();
    sectionSlotElsRef.current.forEach((slotEl, sectionId) => {
      if (!slotEl.isConnected) return;
      snapshot.set(sectionId, slotEl.getBoundingClientRect().top - listRect.top);
    });
    if (snapshot.size > 0) {
      pendingFlipFirstTopsRef.current = snapshot;
    }
  }, [sectionListRef]);

  const triggerDropSettle = useCallback(
    (sectionId: SidebarSectionId) => {
      if (isReducedMotionPreferred(animationsDisabled)) return;
      if (dropSettleTimerRef.current !== null) {
        window.clearTimeout(dropSettleTimerRef.current);
        dropSettleTimerRef.current = null;
      }
      setRecentlyDroppedSectionId(sectionId);
      dropSettleTimerRef.current = window.setTimeout(() => {
        dropSettleTimerRef.current = null;
        setRecentlyDroppedSectionId((prev) => (prev === sectionId ? null : prev));
      }, INSPECTOR_SETTLE_PULSE_MS);
    },
    [animationsDisabled],
  );

  const visibleOrderKey = visibleSectionIds.join(',');

  // Capture live visual tops before React commits a reordered DOM so both local
  // drags and external/context-menu reorders animate seamlessly from mid-flight positions.
  if (
    !disabled &&
    committedOrderKeyRef.current !== '' &&
    committedOrderKeyRef.current !== visibleOrderKey &&
    pendingFlipFirstTopsRef.current === null
  ) {
    capturePositionsForFlip();
  }

  useLayoutEffect(() => {
    const prevKey = committedOrderKeyRef.current;
    committedOrderKeyRef.current = disabled ? '' : visibleOrderKey;

    if (disabled) {
      cancelAllFlipAnims();
      pendingFlipFirstTopsRef.current = null;
      return;
    }

    const firstTops = pendingFlipFirstTopsRef.current;
    pendingFlipFirstTopsRef.current = null;
    if (!firstTops || firstTops.size === 0 || prevKey === visibleOrderKey) {
      return;
    }

    cancelAllFlipAnims();
    const listEl = sectionListRef.current;
    if (!listEl) return;

    const listRect = listEl.getBoundingClientRect();
    const reduced = isReducedMotionPreferred(animationsDisabled);
    const activeDragId = sessionRef.current?.active ? sessionRef.current.sectionId : null;

    for (const sectionId of visibleSectionIdsRef.current) {
      const slotEl = sectionSlotElsRef.current.get(sectionId);
      const firstY = firstTops.get(sectionId);
      if (!slotEl || firstY === undefined) continue;
      const lastY = slotEl.getBoundingClientRect().top - listRect.top;
      const deltaY = firstY - lastY;
      if (Math.abs(deltaY) < 0.5) continue;

      const anim = animateInspectorGroupFlip(slotEl, deltaY, {
        isDragged: activeDragId === sectionId,
        reducedMotion: reduced,
        onSettled: () => {
          if (activeFlipAnimsRef.current.get(sectionId) === anim) {
            activeFlipAnimsRef.current.delete(sectionId);
          }
        },
      });
      if (anim) {
        activeFlipAnimsRef.current.set(sectionId, anim);
      }
    }
  }, [visibleOrderKey, disabled, animationsDisabled, cancelAllFlipAnims, sectionListRef]);

  const evaluateReorderAt = useCallback(
    (clientX: number, clientY: number) => {
      const sess = sessionRef.current;
      if (!sess || !sess.active) return;

      const listEl = sectionListRef.current;
      if (!listEl) return;

      const listRect = listEl.getBoundingClientRect();
      const pointerYInList = clientY - listRect.top;
      const orderedIds = visibleSectionIdsRef.current;

      // Prefer untransformed offsetTop/offsetHeight layout geometry so mid-flight FLIP
      // transforms never distort hit-testing; fall back to getBoundingClientRect in jsdom.
      const offsetSlots: InspectorGroupLayoutSlot<SidebarSectionId>[] = [];
      let hasOffsetGeometry = false;
      for (const id of orderedIds) {
        const slotEl = sectionSlotElsRef.current.get(id);
        if (!slotEl || !slotEl.isConnected) continue;
        const height = slotEl.offsetHeight;
        if (height > 0) hasOffsetGeometry = true;
        offsetSlots.push({ id, top: slotEl.offsetTop, height });
      }

      const slots: InspectorGroupLayoutSlot<SidebarSectionId>[] = hasOffsetGeometry
        ? offsetSlots.filter((slot) => slot.height > 0)
        : orderedIds
            .map((id) => {
              const slotEl = sectionSlotElsRef.current.get(id);
              if (!slotEl || !slotEl.isConnected) return null;
              const rect = slotEl.getBoundingClientRect();
              return { id, top: rect.top - listRect.top, height: rect.height };
            })
            .filter(
              (slot): slot is InspectorGroupLayoutSlot<SidebarSectionId> =>
                slot !== null && slot.height > 0,
            );

      const now = Date.now();
      const resolution = resolveInspectorDragTarget<SidebarSectionId>({
        slots,
        draggedGroupId: sess.sectionId,
        pointerX: clientX,
        pointerYInList,
        listLeft: listRect.left,
        listWidth: listRect.width,
        lastSwap: sess.lastSwap,
        now,
        horizontalTolerancePx: SIDEBAR_SECTION_HORIZONTAL_TOLERANCE_PX,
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
      capturePositionsForFlip();
      onMoveSectionRef.current(sess.sectionId, resolution.targetId);
    },
    [capturePositionsForFlip, sectionListRef],
  );

  const activateSectionDrag = useCallback(
    (clientX: number, clientY: number) => {
      const sess = sessionRef.current;
      if (!sess || sess.active) return;
      clearLongPressTimer();
      sess.active = true;
      sess.currentX = clientX;
      sess.currentY = clientY;
      try {
        sess.captureEl?.setPointerCapture?.(sess.pointerId);
      } catch {
        // Synthetic jsdom pointer events may not support pointer capture
      }
      if (typeof document !== 'undefined') {
        if (bodyCursorPrevRef.current === null) {
          bodyCursorPrevRef.current = document.body.style.cursor;
          document.body.style.cursor = 'grabbing';
        }
        if (bodyUserSelectPrevRef.current === null) {
          bodyUserSelectPrevRef.current = document.body.style.userSelect;
          document.body.style.userSelect = 'none';
        }
      }
      if (pillExitTimerRef.current !== null) {
        window.clearTimeout(pillExitTimerRef.current);
        pillExitTimerRef.current = null;
      }
      dragPillPosRef.current = { x: clientX, y: clientY };
      setPressingSectionId(null);
      setActiveDragSectionId(sess.sectionId);
      setFloatingDragPill({
        sectionId: sess.sectionId,
        label: sess.label,
        iconName: sess.iconName,
        itemCount: sess.itemCount,
        leaving: false,
      });
    },
    [clearLongPressTimer],
  );

  const finishSession = useCallback(
    (opts?: { rollback?: boolean; celebrateDrop?: boolean }) => {
      clearLongPressTimer();
      stopAutoScroll();
      restoreBodyDragStyle();

      const sess = sessionRef.current;
      if (!sess) return;
      sessionRef.current = null;

      if (sess.captureEl) {
        try {
          if (sess.captureEl.hasPointerCapture?.(sess.pointerId)) {
            sess.captureEl.releasePointerCapture(sess.pointerId);
          }
        } catch {
          // Ignore if element unmounted or capture unavailable
        }
      }

      const wasActive = sess.active;
      const sectionId = sess.sectionId;
      const initialOrder = sess.initialOrder;

      if (wasActive) {
        lastDragEndedAtRef.current = Date.now();
      }

      setPressingSectionId(null);
      setActiveDragSectionId(null);
      setListening(false);

      if (wasActive) {
        setFloatingDragPill((prev) => (prev ? { ...prev, leaving: true } : null));
        if (pillExitTimerRef.current !== null) {
          window.clearTimeout(pillExitTimerRef.current);
        }
        pillExitTimerRef.current = window.setTimeout(() => {
          pillExitTimerRef.current = null;
          setFloatingDragPill(null);
        }, INSPECTOR_PILL_EXIT_MS);

        if (opts?.rollback) {
          capturePositionsForFlip();
          onRestoreOrderRef.current(initialOrder);
        } else if (opts?.celebrateDrop) {
          triggerDropSettle(sectionId);
        }
      } else {
        setFloatingDragPill(null);
      }
    },
    [
      capturePositionsForFlip,
      clearLongPressTimer,
      restoreBodyDragStyle,
      stopAutoScroll,
      triggerDropSettle,
    ],
  );

  // Cancel any active hold/drag if sidebar collapses or becomes disabled
  useEffect(() => {
    if (disabled && sessionRef.current) {
      finishSession({ rollback: false });
    }
  }, [disabled, finishSession]);

  // Attach global pointer/key listeners ONLY while a press or drag session is live
  useEffect(() => {
    if (!listening) return;

    const tickEdgeAutoScroll = () => {
      autoScrollRafRef.current = null;
      const sess = sessionRef.current;
      const scrollEl = scrollContainerRef.current;
      if (!sess || !sess.active || !scrollEl) return;

      const rect = scrollEl.getBoundingClientRect();
      const scrollDelta = computeInspectorAutoScrollDelta(sess.currentY, rect.top, rect.bottom);
      if (scrollDelta === 0) return;

      const prevScrollTop = scrollEl.scrollTop;
      scrollEl.scrollTop += scrollDelta;
      if (scrollEl.scrollTop !== prevScrollTop) {
        evaluateReorderAt(sess.currentX, sess.currentY);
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
        stopAutoScroll();
      }
    };

    const handlePointerMove = (ev: PointerEvent) => {
      const sess = sessionRef.current;
      if (!sess || ev.pointerId !== sess.pointerId) return;

      sess.currentX = ev.clientX;
      sess.currentY = ev.clientY;

      if (!sess.active) {
        const dist = Math.hypot(ev.clientX - sess.startX, ev.clientY - sess.startY);
        if (dist < SIDEBAR_SECTION_DRAG_THRESHOLD_PX) return;
        activateSectionDrag(ev.clientX, ev.clientY);
      }

      // Direct GPU transform update on the floating pill (zero 60Hz React re-renders)
      dragPillPosRef.current = { x: ev.clientX, y: ev.clientY };
      if (dragPillRef.current) {
        dragPillRef.current.style.transform = `translate3d(${Math.round(
          ev.clientX + 12,
        )}px, ${Math.round(ev.clientY + 12)}px, 0)`;
      }

      ensureEdgeAutoScroll(ev.clientY);
      evaluateReorderAt(ev.clientX, ev.clientY);
    };

    const handlePointerUp = (ev: PointerEvent) => {
      const sess = sessionRef.current;
      if (!sess || ev.pointerId !== sess.pointerId) return;
      finishSession({ celebrateDrop: sess.active });
    };

    const handleKeyDown = (ev: KeyboardEvent) => {
      const sess = sessionRef.current;
      if (!sess) return;
      if (ev.key === 'Escape') {
        if (sess.active) {
          ev.preventDefault();
          ev.stopPropagation();
          ev.stopImmediatePropagation();
        }
        finishSession({ rollback: sess.active });
      }
    };

    const handleWindowBlur = () => {
      const sess = sessionRef.current;
      if (!sess) return;
      finishSession({ celebrateDrop: sess.active });
    };

    const handleContextMenu = (ev: MouseEvent) => {
      const sess = sessionRef.current;
      if (!sess) return;
      if (sess.active) {
        // Suppress touch/pen press-and-hold OS contextmenu while drag is active
        // without aborting or rolling back the live reorder session.
        ev.preventDefault();
        ev.stopPropagation();
      } else {
        // Right-clicking before drag activates cancels pending press so header menu opens cleanly
        finishSession();
      }
    };

    window.addEventListener('pointermove', handlePointerMove, true);
    window.addEventListener('pointerup', handlePointerUp, true);
    window.addEventListener('pointercancel', handlePointerUp, true);
    window.addEventListener('keydown', handleKeyDown, true);
    window.addEventListener('blur', handleWindowBlur);
    window.addEventListener('contextmenu', handleContextMenu, true);

    return () => {
      stopAutoScroll();
      window.removeEventListener('pointermove', handlePointerMove, true);
      window.removeEventListener('pointerup', handlePointerUp, true);
      window.removeEventListener('pointercancel', handlePointerUp, true);
      window.removeEventListener('keydown', handleKeyDown, true);
      window.removeEventListener('blur', handleWindowBlur);
      window.removeEventListener('contextmenu', handleContextMenu, true);
    };
  }, [
    listening,
    activateSectionDrag,
    evaluateReorderAt,
    finishSession,
    scrollContainerRef,
    stopAutoScroll,
  ]);

  // Cleanup any live timers/RAFs/FLIP animations on unmount
  useEffect(() => {
    return () => {
      clearLongPressTimer();
      stopAutoScroll();
      restoreBodyDragStyle();
      cancelAllFlipAnims();
      sessionRef.current = null;
      if (dropSettleTimerRef.current !== null) {
        window.clearTimeout(dropSettleTimerRef.current);
        dropSettleTimerRef.current = null;
      }
      if (pillExitTimerRef.current !== null) {
        window.clearTimeout(pillExitTimerRef.current);
        pillExitTimerRef.current = null;
      }
    };
  }, [cancelAllFlipAnims, clearLongPressTimer, restoreBodyDragStyle, stopAutoScroll]);

  const startSectionPointerDown = useCallback(
    (e: React.PointerEvent<HTMLElement>, meta: SidebarSectionDragMeta) => {
      if (disabled) return;
      if (e.button !== 0) return;
      if (useDndStore.getState().pointerDrag) return;
      if (
        (e.target as HTMLElement).closest('input, textarea, a, [data-section-drag-ignore="true"]')
      ) {
        return;
      }

      if (sessionRef.current) {
        finishSession();
      }

      clearLongPressTimer();
      if (pillExitTimerRef.current !== null) {
        window.clearTimeout(pillExitTimerRef.current);
        pillExitTimerRef.current = null;
        setFloatingDragPill(null);
      }

      const sess: InternalDragSession = {
        ...meta,
        pointerId: e.pointerId,
        captureEl: e.currentTarget,
        startX: e.clientX,
        startY: e.clientY,
        currentX: e.clientX,
        currentY: e.clientY,
        active: false,
        initialOrder: [...useCoordinatorStore.getState().sidebarSectionOrder],
        lastSwap: null,
      };

      sessionRef.current = sess;
      setPressingSectionId(meta.sectionId);
      setListening(true);

      longPressTimerRef.current = window.setTimeout(() => {
        longPressTimerRef.current = null;
        if (sessionRef.current === sess && !sess.active) {
          activateSectionDrag(sess.currentX, sess.currentY);
        }
      }, SIDEBAR_SECTION_LONG_PRESS_MS);
    },
    [activateSectionDrag, clearLongPressTimer, disabled, finishSession],
  );

  const handleHeaderClickCapture = useCallback((e: React.MouseEvent<HTMLElement>) => {
    if (Date.now() - lastDragEndedAtRef.current < 220) {
      e.preventDefault();
      e.stopPropagation();
    }
  }, []);

  const getNeighborRipple = useCallback(
    (sectionIndex: number): { offsetY: number; delayMs: number } => {
      if (!activeDragSectionId) return { offsetY: 0, delayMs: 0 };
      const draggedIndex = visibleSectionIds.indexOf(activeDragSectionId);
      return computeInspectorRippleMetrics(
        sectionIndex,
        draggedIndex,
        isReducedMotionPreferred(animationsDisabled),
      );
    },
    [activeDragSectionId, animationsDisabled, visibleSectionIds],
  );

  const wasRecentSectionDrag = useCallback(() => {
    return Date.now() - lastDragEndedAtRef.current < 220;
  }, []);

  return {
    pressingSectionId,
    activeDragSectionId,
    floatingDragPill,
    recentlyDroppedSectionId,
    dragPillRef,
    dragPillPosRef,
    sectionSlotRefCallbacks,
    capturePositionsForFlip,
    triggerDropSettle,
    getNeighborRipple,
    startSectionPointerDown,
    handleHeaderClickCapture,
    wasRecentSectionDrag,
  };
}
