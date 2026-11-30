import { wireDateToMs, type AssetRecord, type SortOrder } from '../../types/domain';

export const CUSTOM_ASSET_ORDER_STORAGE_KEY = 'charkle.win.customAssetOrder.v1';
export const GALLERY_SORT_BY_STORAGE_KEY = 'charkle.win.sortBy.v1';

const VALID_SORT_ORDERS: ReadonlySet<SortOrder> = new Set<SortOrder>([
  'newest',
  'custom',
  'oldest',
  'nameAsc',
  'ratingDesc',
  'fileSizeDesc',
  'relevance',
]);

export type AssetReorderZone = 'before' | 'after';
export type AssetReorderAxis = 'masonry' | 'horizontal';

export function normalizeCustomAssetOrder(raw: unknown): string[] {
  if (!Array.isArray(raw)) return [];
  const seen = new Set<string>();
  const out: string[] = [];
  for (const item of raw) {
    if (typeof item !== 'string') continue;
    const trimmed = item.trim();
    if (!trimmed || seen.has(trimmed)) continue;
    seen.add(trimmed);
    out.push(trimmed);
  }
  return out;
}

export function loadStoredCustomAssetOrder(): string[] {
  if (typeof localStorage === 'undefined') return [];
  try {
    const raw = localStorage.getItem(CUSTOM_ASSET_ORDER_STORAGE_KEY);
    if (!raw) return [];
    return normalizeCustomAssetOrder(JSON.parse(raw));
  } catch {
    return [];
  }
}

export function persistCustomAssetOrder(order: readonly string[]): void {
  if (typeof localStorage === 'undefined') return;
  try {
    const normalized = normalizeCustomAssetOrder(order);
    if (normalized.length === 0) {
      localStorage.removeItem(CUSTOM_ASSET_ORDER_STORAGE_KEY);
    } else {
      localStorage.setItem(CUSTOM_ASSET_ORDER_STORAGE_KEY, JSON.stringify(normalized));
    }
  } catch {
    // Ignore localStorage quota errors
  }
}

export function loadStoredSortOrder(): SortOrder {
  if (typeof localStorage === 'undefined') return 'newest';
  try {
    const raw = localStorage.getItem(GALLERY_SORT_BY_STORAGE_KEY);
    if (raw && VALID_SORT_ORDERS.has(raw as SortOrder)) {
      return raw as SortOrder;
    }
  } catch {
    // Ignore malformed localStorage
  }
  return 'newest';
}

export function persistSortOrder(sortBy: SortOrder): void {
  if (typeof localStorage === 'undefined') return;
  try {
    if (!VALID_SORT_ORDERS.has(sortBy)) return;
    if (sortBy === 'newest') {
      localStorage.removeItem(GALLERY_SORT_BY_STORAGE_KEY);
    } else {
      localStorage.setItem(GALLERY_SORT_BY_STORAGE_KEY, sortBy);
    }
  } catch {
    // Ignore localStorage quota errors
  }
}

/**
 * Applies a saved custom asset ID sequence to any fetched asset list:
 * - Newly imported assets not yet present in `customOrder` stay at the top in their
 *   original (newest-first) order so fresh imports remain immediately visible.
 * - Assets present in `customOrder` follow in their exact custom sequence.
 */
export function applyCustomAssetOrder(
  assets: readonly AssetRecord[],
  customOrder: readonly string[],
): AssetRecord[] {
  if (assets.length <= 1 || customOrder.length === 0) {
    return [...assets];
  }
  const rankById = new Map<string, number>();
  for (let i = 0; i < customOrder.length; i++) {
    if (!rankById.has(customOrder[i])) {
      rankById.set(customOrder[i], i);
    }
  }

  const unranked: AssetRecord[] = [];
  const ranked: Array<{ asset: AssetRecord; rank: number }> = [];
  for (const asset of assets) {
    const rank = rankById.get(asset.id);
    if (rank === undefined) {
      unranked.push(asset);
    } else {
      ranked.push({ asset, rank });
    }
  }

  if (ranked.length <= 1 && unranked.length === 0) {
    return [...assets];
  }

  ranked.sort((a, b) => a.rank - b.rank);
  return [...unranked, ...ranked.map((entry) => entry.asset)];
}

/**
 * Sorts an asset list client-side using a non-custom `SortOrder` comparator, used when
 * snapshotting full library order from `allAssets` on first drag-reorder while filtered.
 */
export function sortAssetsByBuiltInOrder(
  assets: readonly AssetRecord[],
  sortBy: SortOrder,
): AssetRecord[] {
  const copy = [...assets];
  switch (sortBy) {
    case 'oldest':
      copy.sort(
        (a, b) => wireDateToMs(a.createdAt) - wireDateToMs(b.createdAt) || a.id.localeCompare(b.id),
      );
      break;
    case 'nameAsc':
      copy.sort((a, b) => a.title.localeCompare(b.title) || a.id.localeCompare(b.id));
      break;
    case 'ratingDesc':
      copy.sort(
        (a, b) =>
          b.rating - a.rating ||
          wireDateToMs(b.createdAt) - wireDateToMs(a.createdAt) ||
          a.id.localeCompare(b.id),
      );
      break;
    case 'fileSizeDesc':
      copy.sort(
        (a, b) =>
          b.fileSizeBytes - a.fileSizeBytes ||
          wireDateToMs(b.createdAt) - wireDateToMs(a.createdAt) ||
          a.id.localeCompare(b.id),
      );
      break;
    case 'newest':
    case 'relevance':
    case 'custom':
    default:
      copy.sort(
        (a, b) => wireDateToMs(b.createdAt) - wireDateToMs(a.createdAt) || a.id.localeCompare(b.id),
      );
      break;
  }
  return copy;
}

export interface ResolveAssetReorderZoneParams {
  clientX: number;
  clientY: number;
  rect: { left: number; top: number; width: number; height: number };
  axis: AssetReorderAxis;
  sourceIndex: number;
  targetIndex: number;
  isSingleDrag?: boolean;
}

/**
 * Resolves `'before' | 'after'` for dropping dragged card(s) onto a target gallery card:
 * - Explicit leading/trailing edge zones allow precise placement before or after non-adjacent cards.
 * - Center drops follow drag direction (forward -> `'after'`, backward -> `'before'`) so dropping
 *   onto any card naturally takes that card's slot.
 * - For adjacent single-card drops where the raw edge would be a no-op (e.g. card 0 dropped on the
 *   left rim of card 1), flips cleanly to the effective side so swapping adjacent cards always works.
 */
export function resolveAssetReorderZone(params: ResolveAssetReorderZoneParams): AssetReorderZone {
  const {
    clientX,
    clientY,
    rect,
    axis,
    sourceIndex,
    targetIndex,
    isSingleDrag = true,
  } = params;

  const safeW = Math.max(1, rect.width);
  const safeH = Math.max(1, rect.height);
  const relX = Math.max(0, Math.min(1, (clientX - rect.left) / safeW));
  const relY = Math.max(0, Math.min(1, (clientY - rect.top) / safeH));

  let zone: AssetReorderZone;
  if (axis === 'horizontal') {
    if (relX < 0.28) {
      zone = 'before';
    } else if (relX > 0.72) {
      zone = 'after';
    } else if (sourceIndex >= 0 && targetIndex >= 0 && sourceIndex !== targetIndex) {
      zone = sourceIndex < targetIndex ? 'after' : 'before';
    } else {
      zone = relX < 0.5 ? 'before' : 'after';
    }
  } else {
    const nearLeading = relX < 0.25 || (relY < 0.2 && relX < 0.75);
    const nearTrailing = relX > 0.75 || (relY > 0.8 && relX > 0.25);
    if (nearLeading && !nearTrailing) {
      zone = 'before';
    } else if (nearTrailing && !nearLeading) {
      zone = 'after';
    } else if (sourceIndex >= 0 && targetIndex >= 0 && sourceIndex !== targetIndex) {
      zone = sourceIndex < targetIndex ? 'after' : 'before';
    } else {
      zone = relX + relY < 1 ? 'before' : 'after';
    }
  }

  // Prevent silent no-op when dragging a single card onto its immediate neighbor
  if (isSingleDrag && sourceIndex >= 0 && targetIndex >= 0) {
    if (sourceIndex === targetIndex - 1 && zone === 'before') {
      return 'after';
    }
    if (sourceIndex === targetIndex + 1 && zone === 'after') {
      return 'before';
    }
  }

  return zone;
}

/**
 * Moves one or more dragged asset IDs (preserving their relative order in `currentOrderedIds`)
 * immediately before or after `targetAssetId`. Returns `{ order, changed }`.
 */
export function computeReorderedAssetIds(
  currentOrderedIds: readonly string[],
  draggedIds: readonly string[],
  targetAssetId: string,
  zone: AssetReorderZone,
): { order: string[]; changed: boolean } {
  const uniqueOrdered = normalizeCustomAssetOrder(currentOrderedIds);
  if (uniqueOrdered.length < 2 || draggedIds.length === 0) {
    return { order: uniqueOrdered, changed: false };
  }

  const draggedSet = new Set(draggedIds);
  if (draggedSet.has(targetAssetId)) {
    return { order: uniqueOrdered, changed: false };
  }
  if (!uniqueOrdered.includes(targetAssetId)) {
    return { order: uniqueOrdered, changed: false };
  }

  // Preserve current visual relative order of multi-selected items
  const moving = uniqueOrdered.filter((id) => draggedSet.has(id));
  if (moving.length === 0) {
    return { order: uniqueOrdered, changed: false };
  }

  const remaining = uniqueOrdered.filter((id) => !draggedSet.has(id));
  const targetIdx = remaining.indexOf(targetAssetId);
  if (targetIdx === -1) {
    return { order: uniqueOrdered, changed: false };
  }

  const buildAt = (insertZone: AssetReorderZone): string[] => {
    const insertIdx = insertZone === 'before' ? targetIdx : targetIdx + 1;
    const next = [...remaining];
    next.splice(insertIdx, 0, ...moving);
    return next;
  };

  let candidate = buildAt(zone);
  const sameAsBefore = (arr: readonly string[]) =>
    arr.length === uniqueOrdered.length && arr.every((id, idx) => id === uniqueOrdered[idx]);

  if (sameAsBefore(candidate)) {
    // Flip side for contiguous selections dropped on their adjacent boundary
    const flipped = buildAt(zone === 'before' ? 'after' : 'before');
    if (!sameAsBefore(flipped)) {
      candidate = flipped;
    } else {
      return { order: uniqueOrdered, changed: false };
    }
  }

  return { order: candidate, changed: true };
}
