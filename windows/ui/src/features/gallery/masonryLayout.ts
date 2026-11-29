import { isPdfDocument, type AssetRecord, type GalleryLayoutMode } from '../../types/domain';
import {
  resolveCardMasonryMetrics,
  resolveJustifiedAspectRatio,
  type AssetCardFrameOverridesMap,
} from './cardFrameOverrides';

export const MIN_COLUMN_WIDTH = 130;
export const MAX_COLUMN_WIDTH = 420;
export const MIN_VERTICAL_COLUMNS = 2;
export const MAX_VERTICAL_COLUMNS = 10;

/**
 * Logarithmic ~18% density stops for Horizontal Justified mode (1:1 macOS `MasonryLayoutEngine.justifiedZoomStops`)
 * so slider drags, Ctrl+Wheel, and +/- clicks step cleanly without thrashing row breaks.
 */
export const JUSTIFIED_ZOOM_STOPS: readonly number[] = [130, 154, 182, 214, 252, 298, 354, 420];

export interface PlacedAssetFrame {
  asset: AssetRecord;
  index: number;
  x: number;
  y: number;
  width: number;
  height: number;
  colSpan?: number;
}

export interface MasonryLayoutResult {
  items: PlacedAssetFrame[];
  /** Monotonically non-decreasing running max of `items[0..i].y + height` for O(log N) culling. */
  prefixMaxY: number[];
  totalHeight: number;
  columnCount: number;
  columnWidth: number;
}

export interface ZoomAnchorState {
  assetId: string;
  normV: number;
  screenY: number;
  oldAnchorY: number;
}

import { isSystemMotionReduced } from '../../design-system';

export function prefersReducedMotion(): boolean {
  return isSystemMotionReduced();
}

export interface StableScrollViewportWidthResult {
  stableClientWidth: number;
  reservedScrollbarWidth: number;
}

/**
 * Computes a scrollbar-toggle-invariant scroll viewport clientWidth.
 * Even when a host WebView or classic scrollbar toggles `clientWidth` by 7-17px as content height
 * straddles `clientHeight`, latching the observed scrollbar width (`offsetWidth - clientWidth`)
 * prevents `clientWidth` from rebounding upward and re-triggering overflow oscillation.
 */
export function resolveStableScrollViewportWidth(params: {
  clientWidth: number;
  offsetWidth: number;
  prevReservedScrollbarWidth: number;
}): StableScrollViewportWidthResult {
  const safeClientW = Math.max(0, Math.floor(params.clientWidth));
  const safeOffsetW = Math.max(0, Math.floor(params.offsetWidth));
  const prevReserved = Math.max(0, Math.min(28, Math.floor(params.prevReservedScrollbarWidth)));
  const outerW = safeOffsetW >= safeClientW ? safeOffsetW : safeClientW;
  const observedScrollbarW = Math.max(0, Math.min(28, outerW - safeClientW));
  const reservedScrollbarWidth = Math.max(prevReserved, observedScrollbarW);
  const stableClientWidth =
    outerW > 0
      ? Math.min(safeClientW, Math.max(0, outerW - reservedScrollbarWidth))
      : safeClientW;
  return { stableClientWidth, reservedScrollbarWidth };
}

export function verticalColumnCount(
  usableWidth: number,
  targetColumnWidth: number,
  spacing = 12,
): number {
  const safeW = Math.max(240, usableWidth);
  const rawCols = Math.floor(
    (safeW + spacing) / Math.max(120, targetColumnWidth + spacing) + 1e-9,
  );
  return Math.max(MIN_VERTICAL_COLUMNS, Math.min(MAX_VERTICAL_COLUMNS, rawCols));
}

export function verticalColumnWidth(
  usableWidth: number,
  columnCount: number,
  spacing = 12,
): number {
  const safeW = Math.max(240, usableWidth);
  const cols = Math.max(MIN_VERTICAL_COLUMNS, Math.min(MAX_VERTICAL_COLUMNS, columnCount));
  return (safeW - spacing * (cols - 1)) / cols;
}

export function minReachableVerticalColumns(usableWidth: number, spacing = 12): number {
  return verticalColumnCount(usableWidth, MAX_COLUMN_WIDTH, spacing);
}

export function maxReachableVerticalColumns(usableWidth: number, spacing = 12): number {
  return verticalColumnCount(usableWidth, MIN_COLUMN_WIDTH, spacing);
}

/**
 * Returns a stable interior `targetColumnWidth` guaranteed to resolve to `columnCount` columns
 * with maximum hysteresis margin on both sides (1:1 macOS `canonicalTargetWidth`).
 */
export function canonicalTargetWidth(
  columnCount: number,
  usableWidth: number,
  spacing = 12,
): number {
  const safeW = Math.max(240, usableWidth);
  const minCols = minReachableVerticalColumns(safeW, spacing);
  const maxCols = maxReachableVerticalColumns(safeW, spacing);
  const cols = Math.max(minCols, Math.min(maxCols, columnCount));
  const upper = verticalColumnWidth(safeW, cols, spacing);
  const lower = (safeW - spacing * cols) / (cols + 1);
  const clampedUpper = Math.min(MAX_COLUMN_WIDTH, upper);
  const clampedLower = Math.max(MIN_COLUMN_WIDTH, lower);
  let ideal: number;
  if (cols <= minCols) {
    ideal = Math.min(MAX_COLUMN_WIDTH, Math.max((clampedUpper + clampedLower) * 0.5, clampedUpper * 0.94));
  } else if (cols >= maxCols) {
    ideal = Math.max(MIN_COLUMN_WIDTH, Math.min((clampedUpper + clampedLower) * 0.5, clampedLower * 1.06));
  } else {
    ideal = (clampedUpper + clampedLower) * 0.5;
  }
  let candidate = Math.round(Math.max(MIN_COLUMN_WIDTH, Math.min(MAX_COLUMN_WIDTH, ideal)));
  if (verticalColumnCount(safeW, candidate, spacing) < cols) {
    const floored = Math.max(MIN_COLUMN_WIDTH, Math.floor(clampedUpper));
    if (verticalColumnCount(safeW, floored, spacing) === cols) {
      candidate = floored;
    }
  } else if (verticalColumnCount(safeW, candidate, spacing) > cols) {
    const ceiled = Math.min(MAX_COLUMN_WIDTH, Math.ceil(clampedLower) + 1);
    if (verticalColumnCount(safeW, ceiled, spacing) === cols) {
      candidate = ceiled;
    }
  }
  return candidate;
}

export function snappedJustifiedTargetWidth(rawWidth: number): number {
  const clamped = Math.max(MIN_COLUMN_WIDTH, Math.min(MAX_COLUMN_WIDTH, rawWidth));
  let best = JUSTIFIED_ZOOM_STOPS[0];
  let bestDist = Math.abs(clamped - best);
  for (let i = 1; i < JUSTIFIED_ZOOM_STOPS.length; i++) {
    const stop = JUSTIFIED_ZOOM_STOPS[i];
    const dist = Math.abs(clamped - stop);
    if (dist < bestDist) {
      bestDist = dist;
      best = stop;
    }
  }
  return best;
}

/**
 * Steps density cleanly by exactly 1 column (Vertical Masonry) or 1 logarithmic stop (Horizontal Justified).
 * `direction > 0` zooms IN (larger cards, fewer columns); `direction < 0` zooms OUT (smaller cards, more columns).
 */
export function steppedColumnWidth(
  currentWidth: number,
  direction: number,
  layoutMode: GalleryLayoutMode,
  usableWidth: number,
  spacing = 12,
): number {
  if (direction === 0) {
    return Math.max(MIN_COLUMN_WIDTH, Math.min(MAX_COLUMN_WIDTH, currentWidth));
  }
  const zoomIn = direction > 0;
  if (layoutMode === 'horizontalJustified') {
    const snapped = snappedJustifiedTargetWidth(currentWidth);
    const idx = Math.max(0, JUSTIFIED_ZOOM_STOPS.indexOf(snapped));
    const nextIdx = Math.max(0, Math.min(JUSTIFIED_ZOOM_STOPS.length - 1, idx + (zoomIn ? 1 : -1)));
    return JUSTIFIED_ZOOM_STOPS[nextIdx];
  }

  const minCols = minReachableVerticalColumns(usableWidth, spacing);
  const maxCols = maxReachableVerticalColumns(usableWidth, spacing);
  const currentCols = verticalColumnCount(usableWidth, currentWidth, spacing);
  const targetCols = Math.max(minCols, Math.min(maxCols, currentCols + (zoomIn ? -1 : 1)));
  return canonicalTargetWidth(targetCols, usableWidth, spacing);
}

/**
 * Exact macOS `MasonryLayoutEngine.effectiveAspectRatio` (width / height).
 */
export function effectiveAspectRatio(
  asset: AssetRecord,
  minRatio: number,
  maxRatio: number,
): number {
  const hasPixels = asset.pixelWidth > 0 && asset.pixelHeight > 0;
  const natural = hasPixels ? asset.pixelWidth / asset.pixelHeight : 1.25;
  let rawRatio: number;

  switch (asset.mediaKind) {
    case 'audio':
      rawRatio = 1.55;
      break;
    case 'webBookmark': {
      const social = asset.richMetadata?.socialPost;
      const lowerDomain = (asset.sourceDomain ?? '').toLowerCase();
      const lowerUrl = (asset.sourceURL ?? '').toLowerCase();
      const isVerticalSocialFeed =
        social?.platform === 'xiaohongshu' ||
        social?.platform === 'douyin' ||
        lowerDomain.includes('xiaohongshu') ||
        lowerDomain.includes('xhslink') ||
        lowerDomain.includes('douyin.com') ||
        lowerDomain.includes('iesdouyin.com') ||
        lowerUrl.includes('xiaohongshu') ||
        lowerUrl.includes('xhslink') ||
        lowerUrl.includes('douyin.com') ||
        lowerUrl.includes('iesdouyin.com');
      if (hasPixels) {
        rawRatio = natural;
      } else if (isVerticalSocialFeed) {
        rawRatio = 0.625;
      } else if (social) {
        rawRatio = 1.12;
      } else if (asset.richMetadata?.githubRepo) {
        rawRatio = 1.32;
      } else {
        rawRatio = 1.6;
      }
      break;
    }
    case 'document':
      rawRatio = asset.fileName.toLowerCase().endsWith('.swatch')
        ? 1.0
        : isPdfDocument(asset) && hasPixels
          ? natural
          : 0.84;
      break;
    case 'model3D':
      rawRatio = hasPixels ? natural : 1.0;
      break;
    default:
      rawRatio = natural;
      break;
  }

  return Math.max(minRatio, Math.min(maxRatio, rawRatio));
}

function buildPrefixMaxY(items: PlacedAssetFrame[]): number[] {
  const prefix = new Array<number>(items.length);
  let runningMax = 0;
  for (let i = 0; i < items.length; i++) {
    const bottom = items[i].y + items[i].height;
    if (bottom > runningMax) runningMax = bottom;
    prefix[i] = runningMax;
  }
  return prefix;
}

/**
 * Exact macOS `MasonryLayoutEngine.computeVertical` with `topInset`, `bottomInset`, `prefixMaxY`,
 * plus Windows per-asset multi-column span & free-height Bento reflow with open-hole backfilling.
 */
export function computeVerticalMasonry(
  assets: AssetRecord[],
  containerWidth: number,
  targetCardWidth: number,
  gap = 12,
  topInset = 0,
  bottomInset = 0,
  cardFrameOverrides?: AssetCardFrameOverridesMap,
  forcedColumnCount?: number,
): MasonryLayoutResult {
  const usableWidth = Math.max(240, containerWidth);
  const cols =
    forcedColumnCount !== undefined && Number.isFinite(forcedColumnCount)
      ? Math.max(MIN_VERTICAL_COLUMNS, Math.min(MAX_VERTICAL_COLUMNS, Math.round(forcedColumnCount)))
      : verticalColumnCount(usableWidth, targetCardWidth, gap);
  const colWidth = (usableWidth - gap * (cols - 1)) / cols;
  const colHeights = new Array<number>(cols).fill(topInset);
  const items: PlacedAssetFrame[] = new Array(assets.length);
  const hasAnyOverride = Boolean(
    cardFrameOverrides && Object.keys(cardFrameOverrides).length > 0,
  );
  const openHoles: Array<{ col: number; top: number; bottom: number }> = [];
  let usedMultiSpan = false;

  for (let i = 0; i < assets.length; i++) {
    const asset = assets[i];
    const override = hasAnyOverride ? cardFrameOverrides?.[asset.id] : undefined;

    if (!override) {
      const ratio = effectiveAspectRatio(asset, 0.55, 2.15);
      const cardHeight = Math.round(colWidth / ratio);
      const placed = placeSingleColumnCard(
        colHeights,
        openHoles,
        colWidth,
        gap,
        cardHeight,
      );
      items[i] = {
        asset,
        index: i,
        x: placed.x,
        y: placed.y,
        width: colWidth,
        height: cardHeight,
        colSpan: 1,
      };
      continue;
    }

    const metrics = resolveCardMasonryMetrics(asset, override, colWidth, cols, gap);
    const span = metrics.colSpan;
    const cardWidth = metrics.cardWidth;
    const cardHeight = metrics.cardHeight;

    if (span <= 1) {
      const placed = placeSingleColumnCard(
        colHeights,
        openHoles,
        colWidth,
        gap,
        cardHeight,
      );
      items[i] = {
        asset,
        index: i,
        x: placed.x,
        y: placed.y,
        width: colWidth,
        height: cardHeight,
        colSpan: 1,
      };
      continue;
    }

    usedMultiSpan = true;
    let bestStartCol = 0;
    let bestTop = Number.POSITIVE_INFINITY;
    let bestWaste = Number.POSITIVE_INFINITY;

    for (let startCol = 0; startCol <= cols - span; startCol++) {
      let windowTop = colHeights[startCol];
      for (let c = startCol + 1; c < startCol + span; c++) {
        if (colHeights[c] > windowTop) windowTop = colHeights[c];
      }
      let waste = 0;
      for (let c = startCol; c < startCol + span; c++) {
        waste += windowTop - colHeights[c];
      }
      if (
        windowTop < bestTop - 0.5 ||
        (Math.abs(windowTop - bestTop) <= 0.5 && waste < bestWaste - 0.5)
      ) {
        bestTop = windowTop;
        bestWaste = waste;
        bestStartCol = startCol;
      }
    }

    const x = bestStartCol * (colWidth + gap);
    const y = bestTop;
    const nextBottom = y + cardHeight + gap;

    for (let c = bestStartCol; c < bestStartCol + span; c++) {
      const holeBottom = y - gap;
      if (holeBottom - colHeights[c] >= 48) {
        openHoles.push({ col: c, top: colHeights[c], bottom: holeBottom });
      }
      colHeights[c] = nextBottom;
    }

    items[i] = {
      asset,
      index: i,
      x,
      y,
      width: cardWidth,
      height: cardHeight,
      colSpan: span,
    };
  }

  // Keep `items` monotonically non-decreasing in `y` when multi-span cards or hole backfills
  // reorder vertical coordinates so `visibleItemsInRange` binary search stays 100% exact.
  if (usedMultiSpan) {
    items.sort((a, b) => a.y - b.y || a.x - b.x || a.index - b.index);
  }

  const maxColHeight = colHeights.length > 0 ? Math.max(...colHeights) : topInset;
  const totalHeight = Math.max(360, maxColHeight + bottomInset);
  return {
    items,
    prefixMaxY: buildPrefixMaxY(items),
    totalHeight,
    columnCount: cols,
    columnWidth: colWidth,
  };
}

function placeSingleColumnCard(
  colHeights: number[],
  openHoles: Array<{ col: number; top: number; bottom: number }>,
  colWidth: number,
  gap: number,
  cardHeight: number,
): { x: number; y: number } {
  let bestCol = 0;
  let minH = colHeights[0];
  for (let c = 1; c < colHeights.length; c++) {
    if (colHeights[c] < minH - 0.5) {
      minH = colHeights[c];
      bestCol = c;
    }
  }

  if (openHoles.length > 0) {
    let bestHoleIdx = -1;
    let bestHoleTop = Number.POSITIVE_INFINITY;
    let bestHoleCol = Number.POSITIVE_INFINITY;
    for (let h = 0; h < openHoles.length; h++) {
      const hole = openHoles[h];
      if (hole.bottom - hole.top < cardHeight) continue;
      if (
        hole.top < bestHoleTop - 0.5 ||
        (Math.abs(hole.top - bestHoleTop) <= 0.5 && hole.col < bestHoleCol)
      ) {
        bestHoleTop = hole.top;
        bestHoleCol = hole.col;
        bestHoleIdx = h;
      }
    }

    if (bestHoleIdx >= 0 && bestHoleTop < minH - 0.5) {
      const hole = openHoles[bestHoleIdx];
      const y = hole.top;
      const x = hole.col * (colWidth + gap);
      hole.top = y + cardHeight + gap;
      if (hole.bottom - hole.top < 48) {
        openHoles.splice(bestHoleIdx, 1);
      }
      return { x, y };
    }
  }

  const x = bestCol * (colWidth + gap);
  const y = colHeights[bestCol];
  colHeights[bestCol] = y + cardHeight + gap;
  return { x, y };
}

/**
 * Exact macOS `MasonryLayoutEngine.computeJustified`:
 * Packs portrait, square, and landscape assets into equal-height rows flush left-to-right,
 * choosing optimal break-before vs break-after line breaks to stay closest to `idealRowH`.
 */
export function computeHorizontalJustified(
  assets: AssetRecord[],
  containerWidth: number,
  targetRowHeight: number,
  gap = 12,
  topInset = 0,
  bottomInset = 0,
  cardFrameOverrides?: AssetCardFrameOverridesMap,
): MasonryLayoutResult {
  const usableWidth = Math.max(240, containerWidth);
  const idealRowH = Math.max(104, Math.min(380, targetRowHeight));
  const hasAnyOverride = Boolean(
    cardFrameOverrides && Object.keys(cardFrameOverrides).length > 0,
  );

  const items: PlacedAssetFrame[] = [];
  let row: Array<{ index: number; asset: AssetRecord; ratio: number }> = [];
  let ratioSum = 0;
  let cursorY = topInset;

  const flushRow = (justify: boolean) => {
    if (row.length === 0) return;
    const gaps = gap * (row.length - 1);
    const availableForItems = Math.max(60, usableWidth - gaps);
    const rawHeight = justify ? availableForItems / Math.max(0.1, ratioSum) : idealRowH;
    const rowHeight = Math.round(Math.max(84, Math.min(idealRowH * 1.48, rawHeight)));

    let cursorX = 0;
    for (let pos = 0; pos < row.length; pos++) {
      const entry = row[pos];
      const isLast = pos === row.length - 1;
      const itemW =
        justify && isLast
          ? Math.max(44, usableWidth - cursorX)
          : Math.max(44, Math.round(entry.ratio * rowHeight));
      items.push({
        asset: entry.asset,
        index: entry.index,
        x: cursorX,
        y: cursorY,
        width: itemW,
        height: rowHeight,
      });
      cursorX += itemW + gap;
    }

    cursorY += rowHeight + gap;
    row = [];
    ratioSum = 0;
  };

  for (let index = 0; index < assets.length; index++) {
    const asset = assets[index];
    const override = hasAnyOverride ? cardFrameOverrides?.[asset.id] : undefined;
    const ratio = override
      ? resolveJustifiedAspectRatio(override)
      : effectiveAspectRatio(asset, 0.48, 2.35);
    const projectedCount = row.length + 1;
    const projectedSum = ratioSum + ratio;
    const projectedWidth = projectedSum * idealRowH + gap * (projectedCount - 1);

    if (row.length > 0 && projectedWidth > usableWidth) {
      const hBefore = (usableWidth - gap * (row.length - 1)) / Math.max(0.1, ratioSum);
      const hAfter = (usableWidth - gap * (projectedCount - 1)) / Math.max(0.1, projectedSum);
      const errBefore = Math.abs(hBefore - idealRowH);
      const errAfter = Math.abs(hAfter - idealRowH);
      if (errAfter < errBefore && hAfter >= idealRowH * 0.68) {
        row.push({ index, asset, ratio });
        ratioSum = projectedSum;
        flushRow(true);
      } else {
        flushRow(true);
        row.push({ index, asset, ratio });
        ratioSum = ratio;
      }
    } else {
      row.push({ index, asset, ratio });
      ratioSum = projectedSum;
    }
  }

  if (row.length > 0) {
    const naturalW = ratioSum * idealRowH + gap * (row.length - 1);
    const shouldJustifyLast = naturalW >= usableWidth * 0.68;
    flushRow(shouldJustifyLast);
  }

  const totalHeight = Math.max(360, cursorY + bottomInset);
  const approxCols = Math.max(1, Math.round(usableWidth / Math.max(110, idealRowH)));
  return {
    items,
    prefixMaxY: buildPrefixMaxY(items),
    totalHeight,
    columnCount: approxCols,
    columnWidth: idealRowH,
  };
}

/**
 * O(log N + K) visible window query using `prefixMaxY` binary search
 * (exact port of macOS `MasonryLayoutSnapshot.visibleItems`).
 */
export function visibleItemsInRange(
  layout: MasonryLayoutResult,
  minY: number,
  maxY: number,
): PlacedAssetFrame[] {
  const { items, prefixMaxY } = layout;
  if (items.length === 0 || maxY < minY) return [];

  let lo = 0;
  let hi = items.length;
  while (lo < hi) {
    const mid = lo + ((hi - lo) >> 1);
    if (prefixMaxY[mid] < minY) {
      lo = mid + 1;
    } else {
      hi = mid;
    }
  }
  if (lo >= items.length) return [];

  const result: PlacedAssetFrame[] = [];
  for (let idx = lo; idx < items.length; idx++) {
    const item = items[idx];
    if (item.y > maxY) break;
    if (item.y + item.height >= minY) {
      result.push(item);
    }
  }
  return result;
}

/**
 * Computes exact post-zoom scroll origin Y pinning an anchor asset's normalized vertical point
 * (`anchorNormV`) to `anchorScreenY` on screen. Row-1 cards at the top (`oldScrollY <= 2 && oldAnchorY <= topInset + 4`)
 * remain cleanly flush at `scrollY = 0` so they never clip beneath the floating top pills, while Row-2+ cards
 * automatically scroll to remain stationary under the user's eye even when zooming from the top.
 */
export function anchoredScrollY(params: {
  oldScrollY: number;
  oldAnchorY: number;
  newAnchorY: number;
  newAnchorHeight: number;
  anchorNormV: number;
  anchorScreenY: number;
  topInset: number;
  totalHeight: number;
  viewportHeight: number;
}): number {
  const {
    oldScrollY,
    oldAnchorY,
    newAnchorY,
    newAnchorHeight,
    anchorNormV,
    anchorScreenY,
    topInset,
    totalHeight,
    viewportHeight,
  } = params;
  const maxScrollY = Math.max(0, totalHeight - viewportHeight);
  if (oldScrollY <= 2 && oldAnchorY <= topInset + 4) {
    return 0;
  }
  const newAnchorPointY = newAnchorY + anchorNormV * newAnchorHeight;
  return Math.max(0, Math.min(maxScrollY, newAnchorPointY - anchorScreenY));
}

/**
 * Computes clamped scroll origin centering an asset card inside the usable viewport
 * beneath `topInset` and above `bottomInset` (exact port of macOS `revealScrollY`).
 */
export function revealScrollY(params: {
  itemY: number;
  itemHeight: number;
  topInset: number;
  bottomInset: number;
  totalHeight: number;
  viewportHeight: number;
}): number {
  const { itemY, itemHeight, topInset, bottomInset, totalHeight, viewportHeight } = params;
  const maxScrollY = Math.max(0, totalHeight - viewportHeight);
  if (maxScrollY <= 0) return 0;
  const usableHeight = Math.max(
    80,
    viewportHeight - topInset - Math.min(bottomInset, viewportHeight * 0.25),
  );
  const targetCenterY = topInset + usableHeight * 0.5;
  return Math.max(0, Math.min(maxScrollY, itemY + itemHeight * 0.5 - targetCenterY));
}

/**
 * Pure GPU-composited FLIP reflow animation for Photos-style gallery zoom:
 * - Zero `width`/`height` CSS transitions (pure `transform` + `opacity` WAAPI).
 * - Compensates every card's start position by `ΔscrollY` for 0px Frame-0 jump.
 * - Exact anchor asset glides continuously on top; far-wrapping non-anchor cards softly crossfade
 *   in place (`scale(0.96 -> 1) + opacity(0 -> 1)`) instead of shooting across the viewport.
 */
export function cancelCardAnimations(cardElements: Map<string, HTMLDivElement>): void {
  for (const el of cardElements.values()) {
    if (typeof el.getAnimations === 'function') {
      for (const anim of el.getAnimations()) {
        anim.cancel();
      }
    }
  }
}

export function runFlipZoomAnimations(params: {
  visibleItems: PlacedAssetFrame[];
  prevLayout: Map<string, PlacedAssetFrame>;
  cardElements: Map<string, HTMLDivElement>;
  oldScrollY: number;
  newScrollY: number;
  anchorAssetId: string | null;
  columnWidth: number;
}): void {
  if (prefersReducedMotion()) return;
  const {
    visibleItems,
    prevLayout,
    cardElements,
    oldScrollY,
    newScrollY,
    anchorAssetId,
    columnWidth,
  } = params;

  const maxGlideDistance = Math.max(columnWidth * 1.55, 290);
  const glideEasing = 'cubic-bezier(0.19, 1, 0.22, 1)';

  for (const item of visibleItems) {
    const el = cardElements.get(item.asset.id);
    if (!el || typeof el.animate !== 'function') continue;

    // Cancel any in-flight zoom animation so rapid zoom steps remain 100% interruptible
    if (typeof el.getAnimations === 'function') {
      for (const anim of el.getAnimations()) {
        anim.cancel();
      }
    }

    const oldItem = prevLayout.get(item.asset.id);
    const toX = Math.round(item.x);
    const toY = Math.round(item.y);
    const isAnchor = anchorAssetId !== null && item.asset.id === anchorAssetId;

    if (oldItem) {
      const fromX = oldItem.x;
      const fromY = oldItem.y - oldScrollY + newScrollY;
      const dx = fromX - toX;
      const dy = fromY - toY;
      const sx = oldItem.width / Math.max(1, item.width);
      const sy = oldItem.height / Math.max(1, item.height);
      const dist = Math.hypot(dx, dy);

      if (Math.abs(dx) < 0.5 && Math.abs(dy) < 0.5 && Math.abs(sx - 1) < 0.005 && Math.abs(sy - 1) < 0.005) {
        continue;
      }

      if (isAnchor || dist <= maxGlideDistance) {
        el.style.transformOrigin = 'top left';
        el.animate(
          [
            {
              transform: `translate3d(${Math.round(fromX)}px, ${Math.round(fromY)}px, 0) scale(${sx.toFixed(4)}, ${sy.toFixed(4)})`,
            },
            {
              transform: `translate3d(${toX}px, ${toY}px, 0) scale(1, 1)`,
            },
          ],
          {
            duration: 280,
            easing: glideEasing,
          },
        );
      } else {
        el.style.transformOrigin = 'center center';
        el.animate(
          [
            {
              opacity: 0,
              transform: `translate3d(${toX}px, ${toY}px, 0) scale(0.96)`,
            },
            {
              opacity: 1,
              transform: `translate3d(${toX}px, ${toY}px, 0) scale(1)`,
            },
          ],
          {
            duration: 220,
            easing: glideEasing,
          },
        );
      }
    } else {
      el.style.transformOrigin = 'center center';
      el.animate(
        [
          {
            opacity: 0,
            transform: `translate3d(${toX}px, ${toY}px, 0) scale(0.96)`,
          },
          {
            opacity: 1,
            transform: `translate3d(${toX}px, ${toY}px, 0) scale(1)`,
          },
        ],
        {
          duration: 220,
          easing: glideEasing,
        },
      );
    }
  }
}

/**
 * Pure GPU-composited FLIP glide when a single asset's custom card frame changes size/span:
 * - Only animates cards whose position or size jumped noticeably (never introduces CSS width/height transitions).
 * - Excludes an actively dragged card so pointer-driven height changes remain 0ms responsive while
 *   neighboring cards glide smoothly into their new slots.
 */
export function runCardResizeReflowAnimations(params: {
  visibleItems: PlacedAssetFrame[];
  prevLayout: Map<string, PlacedAssetFrame>;
  cardElements: Map<string, HTMLDivElement>;
  activeResizingAssetId: string | null;
}): void {
  if (prefersReducedMotion()) return;
  const { visibleItems, prevLayout, cardElements, activeResizingAssetId } = params;
  const glideEasing = 'cubic-bezier(0.19, 1, 0.22, 1)';

  for (const item of visibleItems) {
    if (activeResizingAssetId && item.asset.id === activeResizingAssetId) continue;
    const oldItem = prevLayout.get(item.asset.id);
    if (!oldItem) continue;
    const el = cardElements.get(item.asset.id);
    if (!el || typeof el.animate !== 'function') continue;

    const toX = Math.round(item.x);
    const toY = Math.round(item.y);
    const dx = oldItem.x - toX;
    const dy = oldItem.y - toY;
    const sx = oldItem.width / Math.max(1, item.width);
    const sy = oldItem.height / Math.max(1, item.height);

    // During continuous dragging, only animate cards that actually hopped column or shifted significantly
    const minShift = activeResizingAssetId ? 24 : 2;
    if (
      Math.abs(dx) < minShift &&
      Math.abs(dy) < minShift &&
      Math.abs(sx - 1) < 0.02 &&
      Math.abs(sy - 1) < 0.02
    ) {
      continue;
    }

    if (typeof el.getAnimations === 'function') {
      for (const anim of el.getAnimations()) {
        anim.cancel();
      }
    }

    el.style.transformOrigin = 'top left';
    el.animate(
      [
        {
          transform: `translate3d(${Math.round(oldItem.x)}px, ${Math.round(oldItem.y)}px, 0) scale(${sx.toFixed(4)}, ${sy.toFixed(4)})`,
        },
        {
          transform: `translate3d(${toX}px, ${toY}px, 0) scale(1, 1)`,
        },
      ],
      {
        duration: 210,
        easing: glideEasing,
      },
    );
  }
}
