import React, { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { ClipboardPaste16Regular } from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import { ContextMenu, MenuItem, galleryHoverPreviewCoordinator } from '../../design-system';
import { useCoordinatorStore, useLibraryStore } from '../../stores';
import type { AssetRecord } from '../../types/domain';
import { AssetCard } from './AssetCard';
import {
  anchoredScrollY,
  cancelCardAnimations,
  computeVerticalMasonry,
  resolveStableScrollViewportWidth,
  revealScrollY,
  runCardResizeReflowAnimations,
  runFlipZoomAnimations,
  steppedColumnWidth,
  verticalColumnCount,
  verticalColumnWidth,
  visibleItemsInRange,
  type PlacedAssetFrame,
  type ZoomAnchorState,
} from './masonryLayout';
import type { AssetCardFrameOverridesMap } from './cardFrameOverrides';
import { useGalleryDragAutoScroll } from './useGalleryDragAutoScroll';

export interface MasonryPlacedItem {
  asset: AssetRecord;
  x: number;
  y: number;
  width: number;
  height: number;
  colSpan?: number;
}

export function computeMasonryLayout(
  assets: AssetRecord[],
  containerWidth: number,
  targetCardWidth: number,
  gap = 12,
  topInset = 0,
  bottomInset = 0,
  cardFrameOverrides?: AssetCardFrameOverridesMap,
): { items: MasonryPlacedItem[]; totalHeight: number } {
  const result = computeVerticalMasonry(
    assets,
    containerWidth,
    targetCardWidth,
    gap,
    topInset,
    bottomInset,
    cardFrameOverrides,
  );
  return { items: result.items, totalHeight: result.totalHeight };
}

export interface VerticalMasonryViewProps {
  assets: AssetRecord[];
  cardScale: number;
  topInset?: number;
  bottomInset?: number;
  /** Exposes the live vertical scroll container for scroll-linked sticky header collapse. */
  onScrollElementChange?: (el: HTMLDivElement | null) => void;
}

interface MarqueeRect {
  startX: number;
  startY: number;
  currentX: number;
  currentY: number;
  baseSelection: string[];
}

/**
 * High-FPS O(log N) virtualized Vertical Masonry matching macOS `VirtualizedMasonryView.swift`:
 * - Non-passive `Ctrl+Wheel` zoom stepping cleanly by 1 column with cooldown hysteresis
 * - Persistent exact-asset zoom anchor (`cursor card > visible selected > viewport center`),
 *   keeping Row-1 flush beneath `topInset` at top while Row-2+ stays pinned under the eye
 * - Pure GPU WAAPI FLIP glide (zero `width`/`height` CSS transitions) + far-wrapping crossfade
 * - Live-scrolling animation kill-switch + Moodboard Reveal centering + empty-space Paste menu
 */
export const VerticalMasonryView: React.FC<VerticalMasonryViewProps> = ({
  assets,
  cardScale,
  topInset = 0,
  bottomInset = 44,
  onScrollElementChange,
}) => {
  const scrollRef = useRef<HTMLDivElement | null>(null);
  const setScrollContainerRef = useCallback(
    (el: HTMLDivElement | null) => {
      scrollRef.current = el;
      onScrollElementChange?.(el);
    },
    [onScrollElementChange],
  );
  const contentRef = useRef<HTMLDivElement | null>(null);
  const cardElementsRef = useRef<Map<string, HTMLDivElement>>(new Map());
  const hoveredAssetIdRef = useRef<string | null>(null);
  const sessionZoomAnchorRef = useRef<ZoomAnchorState | null>(null);
  const prevColumnCountRef = useRef<number>(0);
  const prevViewportWidthRef = useRef<number>(0);
  const reservedScrollbarWidthRef = useRef<number>(0);
  const prevLayoutRef = useRef<Map<string, PlacedAssetFrame>>(new Map());
  const prevScrollTopRef = useRef<number>(0);
  const committedScrollTopRef = useRef<number>(0);
  const pendingFlipRef = useRef<{
    prevLayout: Map<string, PlacedAssetFrame>;
    oldScrollY: number;
    newScrollY: number;
    anchorAssetId: string | null;
    columnWidth: number;
  } | null>(null);
  const programmaticScrollRef = useRef<boolean>(false);
  const programmaticTargetScrollRef = useRef<number | null>(null);
  const wheelAccumRef = useRef<number>(0);
  const lastWheelStepAtRef = useRef<number>(0);
  const cardScaleRef = useRef<number>(cardScale);
  cardScaleRef.current = cardScale;

  const marqueeRef = useRef<{
    startX: number;
    startY: number;
    baseSelection: string[];
  } | null>(null);
  const layoutRef = useRef<ReturnType<typeof computeVerticalMasonry> | null>(null);
  const [viewport, setViewport] = useState({ width: 1080, height: 760 });
  const viewportRef = useRef(viewport);
  viewportRef.current = viewport;
  const [scrollTop, setScrollTop] = useState(0);
  const [marquee, setMarquee] = useState<MarqueeRect | null>(null);
  const [zoomAnchorId, setZoomAnchorId] = useState<string | null>(null);
  const [spotlightId, setSpotlightId] = useState<string | null>(null);
  const [emptyMenuPoint, setEmptyMenuPoint] = useState<{ x: number; y: number } | null>(null);

  const destination = useCoordinatorStore((s) => s.destination);
  const selectedAssetIds = useCoordinatorStore((s) => s.selectedAssetIds);
  const setSelection = useCoordinatorStore((s) => s.setSelection);
  const clearSelection = useCoordinatorStore((s) => s.clearSelection);
  const setCardScale = useCoordinatorStore((s) => s.setCardScale);
  const assetCardFrameOverrides = useCoordinatorStore((s) => s.assetCardFrameOverrides);
  const resizingAssetCardId = useCoordinatorStore((s) => s.resizingAssetCardId);
  const setGalleryLayoutMetrics = useCoordinatorStore((s) => s.setGalleryLayoutMetrics);
  const pendingGalleryReveal = useCoordinatorStore((s) => s.pendingGalleryReveal);
  const clearPendingGalleryReveal = useCoordinatorStore((s) => s.clearPendingGalleryReveal);
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const prevOverridesRef = useRef<AssetCardFrameOverridesMap>(assetCardFrameOverrides);

  const refreshAll = useLibraryStore((s) => s.refreshAll);
  const reorderAnimationNonce = useLibraryStore((s) => s.reorderAnimationNonce);
  const prevReorderNonceRef = useRef<number>(reorderAnimationNonce);
  const canReorder = destination.type !== 'trash';

  useGalleryDragAutoScroll({ scrollRef, enabled: canReorder, topInset });

  const selectedSet = useMemo(() => new Set(selectedAssetIds), [selectedAssetIds]);
  const orderedIds = useMemo(() => assets.map((a) => a.id), [assets]);
  const destinationKey =
    destination.type === 'folder' ||
    destination.type === 'smartFolder' ||
    destination.type === 'moodboard'
      ? `${destination.type}:${destination.id}`
      : destination.type === 'tag'
        ? `tag:${destination.name}`
        : destination.type;
  const prevDestKeyRef = useRef<string>(destinationKey);

  // Quantize to discrete column count so continuous slider ticks never thrash reflows
  const discreteColumns = useMemo(
    () => verticalColumnCount(viewport.width, cardScale, 12),
    [viewport.width, cardScale],
  );

  // Selection or asset changes unlock the persistent zoom session anchor (macOS 590b5a1)
  useEffect(() => {
    sessionZoomAnchorRef.current = null;
  }, [selectedAssetIds, assets]);

  useEffect(() => {
    const el = scrollRef.current;
    if (!el) return;
    const measure = () => {
      const rawW = el.clientWidth;
      const h = el.clientHeight;
      if (rawW > 0 && h > 0) {
        const { stableClientWidth, reservedScrollbarWidth } = resolveStableScrollViewportWidth({
          clientWidth: rawW,
          offsetWidth: el.offsetWidth,
          prevReservedScrollbarWidth: reservedScrollbarWidthRef.current,
        });
        reservedScrollbarWidthRef.current = reservedScrollbarWidth;
        const usableW = Math.max(240, stableClientWidth - 32);
        setViewport((prev) =>
          Math.abs(prev.width - usableW) >= 1 || Math.abs(prev.height - h) >= 1
            ? { width: usableW, height: h }
            : prev,
        );
      }
    };
    measure();
    if (typeof ResizeObserver === 'undefined') return;
    const obs = new ResizeObserver(measure);
    obs.observe(el);
    return () => obs.disconnect();
  }, []);

  // Non-passive Ctrl+Wheel / Meta+Wheel zoom listener (blocks browser page zoom in WebView2)
  useEffect(() => {
    const el = scrollRef.current;
    if (!el) return;
    const handleWheel = (e: WheelEvent) => {
      if (!e.ctrlKey && !e.metaKey) return;
      e.preventDefault();
      e.stopPropagation();

      const now = performance.now();
      const isDiscreteWheel = e.deltaMode !== 0 || Math.abs(e.deltaY) >= 40;
      const rawDelta = isDiscreteWheel ? -Math.sign(e.deltaY) : -e.deltaY / 28;
      if (Math.abs(rawDelta) < 0.005) return;

      if (isDiscreteWheel) {
        if (now - lastWheelStepAtRef.current < 120) return;
        const dir = rawDelta > 0 ? 1 : -1;
        const nextWidth = steppedColumnWidth(
          cardScaleRef.current,
          dir,
          'verticalMasonry',
          viewportRef.current.width,
          12,
        );
        lastWheelStepAtRef.current = now;
        wheelAccumRef.current = 0;
        if (Math.abs(nextWidth - cardScaleRef.current) >= 0.5) {
          setCardScale(nextWidth);
        }
        return;
      }

      if (
        (wheelAccumRef.current > 0 && rawDelta < 0) ||
        (wheelAccumRef.current < 0 && rawDelta > 0)
      ) {
        wheelAccumRef.current = 0;
      }
      wheelAccumRef.current += rawDelta;
      if (Math.abs(wheelAccumRef.current) < 0.85 || now - lastWheelStepAtRef.current < 150) {
        return;
      }
      const dir = wheelAccumRef.current > 0 ? 1 : -1;
      wheelAccumRef.current = 0;
      lastWheelStepAtRef.current = now;
      const nextWidth = steppedColumnWidth(
        cardScaleRef.current,
        dir,
        'verticalMasonry',
        viewportRef.current.width,
        12,
      );
      if (Math.abs(nextWidth - cardScaleRef.current) >= 0.5) {
        setCardScale(nextWidth);
      }
    };

    el.addEventListener('wheel', handleWheel, { passive: false });
    return () => el.removeEventListener('wheel', handleWheel);
  }, [setCardScale]);

  const layout = useMemo(
    () =>
      computeVerticalMasonry(
        assets,
        viewport.width,
        // Pass exact `discreteColumns` directly so IEEE-754 rounding never drops a column
        verticalColumnWidth(viewport.width, discreteColumns, 12),
        12,
        topInset,
        bottomInset,
        assetCardFrameOverrides,
        discreteColumns,
      ),
    [assets, viewport.width, discreteColumns, topInset, bottomInset, assetCardFrameOverrides],
  );
  layoutRef.current = layout;

  useEffect(() => {
    setGalleryLayoutMetrics({
      columnCount: layout.columnCount,
      columnWidth: layout.columnWidth,
      gap: 12,
    });
  }, [layout.columnCount, layout.columnWidth, setGalleryLayoutMetrics]);

  const layoutMap = useMemo(() => {
    const map = new Map<string, PlacedAssetFrame>();
    for (const item of layout.items) map.set(item.asset.id, item);
    return map;
  }, [layout.items]);

  // O(log N + K) visible windowing with generous overscan so zoom FLIP sees neighboring tiles
  // Clamp effective scrollTop against totalHeight so shrunk datasets never render a blank Frame 0
  const visibleItems = useMemo(() => {
    const maxScroll = Math.max(0, layout.totalHeight - viewport.height);
    const effectiveScrollTop = Math.min(scrollTop, maxScroll);
    const overscan = Math.max(520, viewport.height * 0.9);
    const minY = Math.max(0, effectiveScrollTop - overscan);
    const maxY = effectiveScrollTop + viewport.height + overscan;
    return visibleItemsInRange(layout, minY, maxY);
  }, [layout, scrollTop, viewport.height]);

  // Reset scroll position to top when switching destinations (unless revealing a specific asset)
  useLayoutEffect(() => {
    if (prevDestKeyRef.current === destinationKey) return;
    prevDestKeyRef.current = destinationKey;
    sessionZoomAnchorRef.current = null;
    programmaticTargetScrollRef.current = null;
    if (useCoordinatorStore.getState().pendingGalleryReveal) return;
    const el = scrollRef.current;
    if (el && el.scrollTop !== 0) {
      programmaticScrollRef.current = true;
      el.scrollTop = 0;
      requestAnimationFrame(() => {
        programmaticScrollRef.current = false;
      });
    }
    prevScrollTopRef.current = 0;
    committedScrollTopRef.current = 0;
    setScrollTop(0);
  }, [destinationKey]);

  // Exact-asset anchor-locked zoom scroll pinning + pure GPU WAAPI FLIP glide
  useLayoutEffect(() => {
    const el = scrollRef.current;
    const prevCols = prevColumnCountRef.current;
    const prevViewportW = prevViewportWidthRef.current;
    prevColumnCountRef.current = discreteColumns;
    prevViewportWidthRef.current = viewport.width;
    const viewportWidthChanged = prevViewportW > 0 && prevViewportW !== viewport.width;

    if (viewportWidthChanged) {
      sessionZoomAnchorRef.current = null;
      pendingFlipRef.current = null;
      cancelCardAnimations(cardElementsRef.current);
    } else if (
      el &&
      prevCols > 0 &&
      prevCols !== discreteColumns &&
      prevLayoutRef.current.size > 0
    ) {
      const oldScrollY = prevScrollTopRef.current;
      const vh = el.clientHeight || viewport.height;

      // Resolve or reuse persistent zoom anchor (cursor card > visible selected card > viewport center)
      let anchor = sessionZoomAnchorRef.current;
      if (!anchor || !layoutMap.has(anchor.assetId)) {
        let pick: PlacedAssetFrame | undefined;
        const hoveredId = hoveredAssetIdRef.current;
        if (hoveredId) pick = prevLayoutRef.current.get(hoveredId);

        if (!pick) {
          const visMidX = viewport.width * 0.5;
          const visMidY = oldScrollY + vh * 0.5;
          let bestDist = Infinity;
          for (const selId of selectedAssetIds) {
            const c = prevLayoutRef.current.get(selId);
            if (c && c.y + c.height > oldScrollY && c.y < oldScrollY + vh) {
              const d = Math.hypot(c.x + c.width * 0.5 - visMidX, c.y + c.height * 0.5 - visMidY);
              if (d < bestDist) {
                bestDist = d;
                pick = c;
              }
            }
          }
        }

        if (!pick) {
          const visMidX = viewport.width * 0.5;
          const visMidY = oldScrollY + topInset + Math.max(80, vh - topInset) * 0.45;
          let bestDist = Infinity;
          for (const item of prevLayoutRef.current.values()) {
            if (item.y + item.height < oldScrollY || item.y > oldScrollY + vh) continue;
            const d = Math.hypot(
              item.x + item.width * 0.5 - visMidX,
              item.y + item.height * 0.5 - visMidY,
            );
            if (d < bestDist) {
              bestDist = d;
              pick = item;
            }
          }
        }

        if (pick) {
          anchor = {
            assetId: pick.asset.id,
            normV: 0.5,
            screenY: pick.y + pick.height * 0.5 - oldScrollY,
            oldAnchorY: pick.y,
          };
          sessionZoomAnchorRef.current = anchor;
        }
      }

      let nextScrollY = oldScrollY;
      let scrollMutated = false;
      if (anchor) {
        setZoomAnchorId(anchor.assetId);
        const nextItem = layoutMap.get(anchor.assetId);
        if (nextItem) {
          nextScrollY = anchoredScrollY({
            oldScrollY,
            oldAnchorY: anchor.oldAnchorY,
            newAnchorY: nextItem.y,
            newAnchorHeight: nextItem.height,
            anchorNormV: anchor.normV,
            anchorScreenY: anchor.screenY,
            topInset,
            totalHeight: layout.totalHeight,
            viewportHeight: vh,
          });
          if (Math.abs(nextScrollY - el.scrollTop) >= 0.5) {
            scrollMutated = true;
            programmaticScrollRef.current = true;
            programmaticTargetScrollRef.current = nextScrollY;
            el.scrollTop = nextScrollY;
            committedScrollTopRef.current = nextScrollY;
            setScrollTop(nextScrollY);
            prevScrollTopRef.current = nextScrollY;
            requestAnimationFrame(() => {
              programmaticScrollRef.current = false;
            });
          }
        }
      }

      const flipPayload = {
        prevLayout: prevLayoutRef.current,
        oldScrollY,
        newScrollY: nextScrollY,
        anchorAssetId: anchor?.assetId ?? null,
        columnWidth: layout.columnWidth,
      };
      if (scrollMutated) {
        // Wait for React's synchronous pre-paint flush to mount visible tiles around nextScrollY
        pendingFlipRef.current = flipPayload;
      } else {
        runFlipZoomAnimations({
          visibleItems,
          cardElements: cardElementsRef.current,
          ...flipPayload,
        });
      }
    } else if (pendingFlipRef.current) {
      const pending = pendingFlipRef.current;
      pendingFlipRef.current = null;
      runFlipZoomAnimations({
        visibleItems,
        cardElements: cardElementsRef.current,
        ...pending,
      });
    } else if (
      (prevOverridesRef.current !== assetCardFrameOverrides ||
        prevReorderNonceRef.current !== reorderAnimationNonce) &&
      prevLayoutRef.current.size > 0
    ) {
      runCardResizeReflowAnimations({
        visibleItems,
        prevLayout: prevLayoutRef.current,
        cardElements: cardElementsRef.current,
        activeResizingAssetId:
          prevOverridesRef.current !== assetCardFrameOverrides ? resizingAssetCardId : null,
      });
    }

    prevOverridesRef.current = assetCardFrameOverrides;
    prevReorderNonceRef.current = reorderAnimationNonce;
    prevLayoutRef.current = layoutMap;
  }, [
    assetCardFrameOverrides,
    discreteColumns,
    layout.totalHeight,
    layout.columnWidth,
    layoutMap,
    reorderAnimationNonce,
    resizingAssetCardId,
    selectedAssetIds,
    topInset,
    viewport.height,
    viewport.width,
    visibleItems,
  ]);

  // Clamp DOM & state scrollTop when filtering/deleting shrinks totalHeight below current offset
  // (placed AFTER zoom-anchor pinning so zooming out near the bottom preserves exact `oldScrollY`)
  useLayoutEffect(() => {
    if (pendingFlipRef.current) return;
    const el = scrollRef.current;
    const vh = el?.clientHeight || viewport.height;
    const maxScroll = Math.max(0, layout.totalHeight - vh);
    if (scrollTop > maxScroll + 1 || (el && el.scrollTop > maxScroll + 1)) {
      programmaticScrollRef.current = true;
      programmaticTargetScrollRef.current = maxScroll;
      if (el) el.scrollTop = maxScroll;
      prevScrollTopRef.current = maxScroll;
      committedScrollTopRef.current = maxScroll;
      setScrollTop(maxScroll);
      requestAnimationFrame(() => {
        programmaticScrollRef.current = false;
      });
    }
  }, [layout.totalHeight, viewport.height, scrollTop]);

  // Moodboard Reveal-in-Library auto-scroll centering + Cobalt Spotlight Pulse
  useEffect(() => {
    if (!pendingGalleryReveal) return;
    const item = layoutMap.get(pendingGalleryReveal.assetId);
    const el = scrollRef.current;
    if (!item || !el) return;

    sessionZoomAnchorRef.current = null;
    programmaticTargetScrollRef.current = null;
    const targetTop = revealScrollY({
      itemY: item.y,
      itemHeight: item.height,
      topInset,
      bottomInset,
      totalHeight: layout.totalHeight,
      viewportHeight: el.clientHeight || viewport.height,
    });
    programmaticScrollRef.current = true;
    if (typeof el.scrollTo === 'function') {
      el.scrollTo({ top: targetTop, behavior: 'smooth' });
    } else {
      el.scrollTop = targetTop;
    }
    committedScrollTopRef.current = targetTop;
    setScrollTop(targetTop);
    prevScrollTopRef.current = targetTop;
    requestAnimationFrame(() => {
      programmaticScrollRef.current = false;
    });

    setSpotlightId(pendingGalleryReveal.assetId);
    clearPendingGalleryReveal();

    const timer = window.setTimeout(() => {
      setSpotlightId((prev) => (prev === pendingGalleryReveal.assetId ? null : prev));
    }, 1600);
    return () => window.clearTimeout(timer);
  }, [
    pendingGalleryReveal,
    layoutMap,
    layout.totalHeight,
    topInset,
    bottomInset,
    viewport.height,
    clearPendingGalleryReveal,
  ]);

  const handleHoverChange = useCallback((assetId: string, hovering: boolean) => {
    if (hovering) hoveredAssetIdRef.current = assetId;
    else if (hoveredAssetIdRef.current === assetId) hoveredAssetIdRef.current = null;
  }, []);

  const handleCardRef = useCallback((assetId: string, el: HTMLDivElement | null) => {
    if (el) cardElementsRef.current.set(assetId, el);
    else cardElementsRef.current.delete(assetId);
  }, []);

  const handlePointerDown = (e: React.MouseEvent<HTMLDivElement>) => {
    if (e.button !== 0) return;
    if (!e.currentTarget.contains(e.target as Node)) return;
    if ((e.target as HTMLElement).closest('[data-asset-id]')) return;
    const content = contentRef.current;
    if (!content) return;
    const rect = content.getBoundingClientRect();
    const x = e.clientX - rect.left;
    const y = e.clientY - rect.top;
    const additive = e.ctrlKey || e.metaKey || e.shiftKey;
    const baseSelection = additive ? [...selectedAssetIds] : [];
    if (!additive) {
      clearSelection();
    }
    marqueeRef.current = { startX: x, startY: y, baseSelection };
    setMarquee({ startX: x, startY: y, currentX: x, currentY: y, baseSelection });
  };

  const marqueeActive = marquee !== null;
  useEffect(() => {
    if (!marqueeActive) return;
    const handleMove = (e: MouseEvent) => {
      const origin = marqueeRef.current;
      const content = contentRef.current;
      const currentLayout = layoutRef.current;
      if (!origin || !content || !currentLayout) return;
      const rect = content.getBoundingClientRect();
      const cx = e.clientX - rect.left;
      const cy = e.clientY - rect.top;
      setMarquee((prev) => (prev ? { ...prev, currentX: cx, currentY: cy } : null));

      const left = Math.min(origin.startX, cx);
      const right = Math.max(origin.startX, cx);
      const top = Math.min(origin.startY, cy);
      const bottom = Math.max(origin.startY, cy);
      if (right - left > 4 || bottom - top > 4) {
        const hit = new Set<string>(origin.baseSelection);
        const candidates = visibleItemsInRange(currentLayout, top, bottom);
        for (const item of candidates) {
          if (
            item.x < right &&
            item.x + item.width > left &&
            item.y < bottom &&
            item.y + item.height > top
          ) {
            hit.add(item.asset.id);
          }
        }
        setSelection(Array.from(hit));
      }
    };
    const handleUp = () => {
      marqueeRef.current = null;
      setMarquee(null);
    };
    const handleKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        e.preventDefault();
        e.stopImmediatePropagation();
        handleUp();
      }
    };
    window.addEventListener('mousemove', handleMove);
    window.addEventListener('mouseup', handleUp);
    window.addEventListener('blur', handleUp);
    window.addEventListener('keydown', handleKeyDown, true);
    return () => {
      window.removeEventListener('mousemove', handleMove);
      window.removeEventListener('mouseup', handleUp);
      window.removeEventListener('blur', handleUp);
      window.removeEventListener('keydown', handleKeyDown, true);
    };
  }, [marqueeActive, setSelection]);

  const marqueeBox = marquee
    ? {
        left: Math.min(marquee.startX, marquee.currentX),
        top: Math.min(marquee.startY, marquee.currentY),
        width: Math.abs(marquee.currentX - marquee.startX),
        height: Math.abs(marquee.currentY - marquee.startY),
      }
    : null;

  return (
    <>
      <div
        ref={setScrollContainerRef}
        data-testid="gallery-masonry-scroll"
        onScroll={(e) => {
          galleryHoverPreviewCoordinator.cancelAll('scroll');
          const nextTop = e.currentTarget.scrollTop;
          prevScrollTopRef.current = nextTop;
          const targetProg = programmaticTargetScrollRef.current;
          const isProgrammaticEcho =
            programmaticScrollRef.current ||
            (targetProg !== null && Math.abs(nextTop - targetProg) <= 1.5);
          if (isProgrammaticEcho) {
            if (targetProg !== null && Math.abs(nextTop - targetProg) <= 1.5) {
              programmaticTargetScrollRef.current = null;
            }
          } else {
            programmaticTargetScrollRef.current = null;
            sessionZoomAnchorRef.current = null;
          }
          const maxScroll = Math.max(
            0,
            (layoutRef.current?.totalHeight ?? 0) - (e.currentTarget.clientHeight || viewport.height),
          );
          if (
            Math.abs(nextTop - committedScrollTopRef.current) >= 96 ||
            nextTop <= 1 ||
            nextTop >= maxScroll - 1
          ) {
            committedScrollTopRef.current = nextTop;
            setScrollTop(nextTop);
          }
        }}
        onMouseDown={handlePointerDown}
        onContextMenu={(e) => {
          if (!e.currentTarget.contains(e.target as Node)) return;
          if ((e.target as HTMLElement).closest('[data-asset-id]')) return;
          e.preventDefault();
          setEmptyMenuPoint({ x: e.clientX, y: e.clientY });
        }}
        className="flex-1 min-h-0 overflow-y-auto overflow-x-hidden charkle-scroll charkle-scroll-stable px-4 relative"
      >
        <div
          ref={contentRef}
          data-gallery-reorder-surface={canReorder ? 'true' : undefined}
          className="relative w-full"
          style={{ height: Math.max(layout.totalHeight, 120) }}
        >
          {visibleItems.map((item) => {
            const isAnchor = zoomAnchorId === item.asset.id;
            const isBeingResized = resizingAssetCardId === item.asset.id;
            return (
              <AssetCard
                key={item.asset.id}
                asset={item.asset}
                selected={selectedSet.has(item.asset.id)}
                spotlighted={spotlightId === item.asset.id}
                orderedIds={orderedIds}
                width={item.width}
                height={item.height}
                colSpan={item.colSpan}
                isBeingResized={isBeingResized}
                canReorder={canReorder}
                reorderAxis="masonry"
                reorderIndex={item.index}
                x={Math.round(item.x)}
                y={Math.round(item.y)}
                zIndex={isBeingResized ? 25 : isAnchor ? 20 : 1}
                onHoverChange={handleHoverChange}
                cardRefCallback={handleCardRef}
              />
            );
          })}

          {marqueeBox && (marqueeBox.width > 4 || marqueeBox.height > 4) && (
            <div
              aria-hidden="true"
              className="pointer-events-none absolute z-30 rounded-[4px] border border-[var(--accent)] bg-[var(--accent-soft)]"
              style={marqueeBox}
            />
          )}
        </div>
      </div>

      {/* Empty-space Fluent 2 Acrylic Paste context menu */}
      <ContextMenu
        open={emptyMenuPoint !== null}
        onOpenChange={(open) => {
          if (!open) setEmptyMenuPoint(null);
        }}
        anchorPoint={emptyMenuPoint}
      >
        <MenuItem
          icon={<ClipboardPaste16Regular className="w-4 h-4" />}
          shortcut="Ctrl+V"
          onSelect={() => {
            setEmptyMenuPoint(null);
            const targetFolderId = destination.type === 'folder' ? destination.id : null;
            void (async () => {
              try {
                const transport = getTransport();
                const filePaths = await transport.readClipboardFilePaths().catch(() => []);
                if (filePaths.length > 0) {
                  await useLibraryStore.getState().importLocalFilesWithMode(filePaths, {
                    targetFolderId,
                    destination,
                    surface: 'mainWindow',
                    overrideMode: null,
                  });
                  return;
                }
                const count = await transport.collectClipboardNow(targetFolderId, null);
                if (count > 0) {
                  await refreshAll(destination);
                  pushToast({ message: `已粘贴导入 ${count} 项素材`, tone: 'success' });
                } else {
                  pushToast({ message: '剪贴板中没有可粘贴的素材', tone: 'info' });
                }
              } catch {
                pushToast({ message: '无法读取系统剪贴板', tone: 'error' });
              }
            })();
          }}
        >
          粘贴素材
        </MenuItem>
        <MenuItem
          icon={<ClipboardPaste16Regular className="w-4 h-4" />}
          shortcut="Ctrl+Alt+V"
          onSelect={() => {
            setEmptyMenuPoint(null);
            const targetFolderId = destination.type === 'folder' ? destination.id : null;
            void (async () => {
              try {
                const filePaths = await getTransport()
                  .readClipboardFilePaths()
                  .catch(() => []);
                if (filePaths.length > 0) {
                  await useLibraryStore.getState().importLocalFilesWithMode(filePaths, {
                    targetFolderId,
                    destination,
                    surface: 'mainWindow',
                    overrideMode: 'move',
                  });
                } else {
                  pushToast({ message: '剪贴板中没有可移动的本地文件', tone: 'info' });
                }
              } catch {
                pushToast({ message: '无法读取系统剪贴板', tone: 'error' });
              }
            })();
          }}
        >
          粘贴并移动
        </MenuItem>
      </ContextMenu>
    </>
  );
};
