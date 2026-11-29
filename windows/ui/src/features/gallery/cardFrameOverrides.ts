import { isInlineDocumentCardAsset } from './documentCardPreview';
import { isPdfDocument, type AssetRecord } from '../../types/domain';

export type CardColumnSpan = 1 | 2 | 3;

export interface AssetCardFrameOverride {
  /** Column span in Vertical Masonry (`1 | 2 | 3`, clamped at layout time to `[1, columnCount]`). */
  colSpan: CardColumnSpan;
  /**
   * Card height expressed in single masonry column-width units (`cardHeight = colWidth * heightUnits`),
   * ensuring proportional stability across window resizes and density zoom steps.
   */
  heightUnits: number;
}

export type AssetCardFrameOverridesMap = Record<string, AssetCardFrameOverride>;

export interface GalleryLayoutMetrics {
  columnCount: number;
  columnWidth: number;
  gap: number;
}

export const MIN_CARD_COL_SPAN: CardColumnSpan = 1;
export const MAX_CARD_COL_SPAN: CardColumnSpan = 3;
export const MIN_CARD_HEIGHT_UNITS = 0.34;
export const MAX_CARD_HEIGHT_UNITS = 2.6;
export const DEFAULT_PREVIEW_MAX_HEIGHT = 280;
export const CUSTOM_PREVIEW_MAX_HEIGHT = 320;
export const MIN_PREVIEW_HEIGHT = 64;
export const MIN_PREVIEW_WIDTH = 72;
export const DEFAULT_GALLERY_LAYOUT_METRICS: GalleryLayoutMetrics = {
  columnCount: 3,
  columnWidth: 236,
  gap: 12,
};

export const CARD_FRAME_OVERRIDES_STORAGE_KEY = 'charkle.win.cardFrameOverrides.v1';

export function clampCardColSpan(
  raw: number,
  maxSpan: number = MAX_CARD_COL_SPAN,
): CardColumnSpan {
  const safeMax = Math.max(
    MIN_CARD_COL_SPAN,
    Math.min(MAX_CARD_COL_SPAN, Math.floor(Number.isFinite(maxSpan) ? maxSpan : MAX_CARD_COL_SPAN)),
  );
  if (!Number.isFinite(raw)) return MIN_CARD_COL_SPAN;
  const rounded = Math.round(raw);
  const clamped = Math.max(MIN_CARD_COL_SPAN, Math.min(safeMax, rounded));
  return clamped as CardColumnSpan;
}

export function clampCardHeightUnits(raw: number): number {
  if (!Number.isFinite(raw) || raw <= 0) return 1;
  const clamped = Math.max(MIN_CARD_HEIGHT_UNITS, Math.min(MAX_CARD_HEIGHT_UNITS, raw));
  return Math.round(clamped * 1000) / 1000;
}

export function normalizeCardFrameOverride(raw: unknown): AssetCardFrameOverride | null {
  if (!raw || typeof raw !== 'object' || Array.isArray(raw)) return null;
  const record = raw as { colSpan?: unknown; heightUnits?: unknown };
  if (typeof record.colSpan !== 'number' || typeof record.heightUnits !== 'number') {
    return null;
  }
  if (!Number.isFinite(record.colSpan) || !Number.isFinite(record.heightUnits)) {
    return null;
  }
  return {
    colSpan: clampCardColSpan(record.colSpan),
    heightUnits: clampCardHeightUnits(record.heightUnits),
  };
}

export function loadStoredCardFrameOverrides(): AssetCardFrameOverridesMap {
  if (typeof localStorage === 'undefined') return {};
  try {
    const raw = localStorage.getItem(CARD_FRAME_OVERRIDES_STORAGE_KEY);
    if (!raw) return {};
    const parsed = JSON.parse(raw);
    if (!parsed || typeof parsed !== 'object' || Array.isArray(parsed)) return {};
    const out: AssetCardFrameOverridesMap = {};
    for (const [assetId, value] of Object.entries(parsed as Record<string, unknown>)) {
      if (!assetId.trim()) continue;
      const normalized = normalizeCardFrameOverride(value);
      if (normalized) {
        out[assetId] = normalized;
      }
    }
    return out;
  } catch {
    return {};
  }
}

export function persistCardFrameOverrides(map: AssetCardFrameOverridesMap): void {
  if (typeof localStorage === 'undefined') return;
  try {
    const keys = Object.keys(map);
    if (keys.length === 0) {
      localStorage.removeItem(CARD_FRAME_OVERRIDES_STORAGE_KEY);
    } else {
      localStorage.setItem(CARD_FRAME_OVERRIDES_STORAGE_KEY, JSON.stringify(map));
    }
  } catch {
    // Ignore localStorage quota errors
  }
}

/**
 * Computes an asset's natural vertical-masonry aspect ratio (`width / height`), matching
 * `masonryLayout.ts::effectiveAspectRatio` with bounds `[0.55, 2.15]`.
 */
export function defaultVerticalAspectRatio(asset: AssetRecord): number {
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

  return Math.max(0.55, Math.min(2.15, rawRatio));
}

export function defaultCardHeightUnits(asset: AssetRecord): number {
  return clampCardHeightUnits(1 / defaultVerticalAspectRatio(asset));
}

export interface ResolvedCardMasonryMetrics {
  colSpan: CardColumnSpan;
  cardWidth: number;
  cardHeight: number;
  aspectRatio: number;
  heightUnits: number;
  isCustom: boolean;
}

export function resolveCardMasonryMetrics(
  asset: AssetRecord,
  override: AssetCardFrameOverride | null | undefined,
  colWidth: number,
  columnCount: number,
  gap = 12,
): ResolvedCardMasonryMetrics {
  const safeColWidth = Math.max(80, Number.isFinite(colWidth) ? colWidth : 236);
  const safeCols = Math.max(1, Math.floor(Number.isFinite(columnCount) ? columnCount : 3));

  if (!override) {
    const ratio = defaultVerticalAspectRatio(asset);
    const cardHeight = Math.round(safeColWidth / ratio);
    return {
      colSpan: 1,
      cardWidth: safeColWidth,
      cardHeight,
      aspectRatio: safeColWidth / Math.max(1, cardHeight),
      heightUnits: clampCardHeightUnits(1 / ratio),
      isCustom: false,
    };
  }

  const colSpan = clampCardColSpan(override.colSpan, safeCols);
  const heightUnits = clampCardHeightUnits(override.heightUnits);
  const cardWidth = colSpan * safeColWidth + (colSpan - 1) * gap;
  const cardHeight = Math.max(48, Math.round(safeColWidth * heightUnits));

  return {
    colSpan,
    cardWidth,
    cardHeight,
    aspectRatio: cardWidth / Math.max(1, cardHeight),
    heightUnits,
    isCustom: true,
  };
}

/**
 * Converts a per-asset frame override into an effective aspect ratio for Horizontal Justified mode,
 * widening cards with larger `colSpan` or shorter `heightUnits` so justified rows reflow cleanly.
 */
export function resolveJustifiedAspectRatio(
  override: AssetCardFrameOverride,
  gapRatio = 0.05,
): number {
  const span = clampCardColSpan(override.colSpan);
  const heightUnits = clampCardHeightUnits(override.heightUnits);
  const widthUnits = span + (span - 1) * gapRatio;
  return Math.max(0.42, Math.min(3.6, widthUnits / heightUnits));
}

export interface ResolvedInspectorPreviewFrame {
  width: number;
  height: number;
  isCustom: boolean;
  colSpan: CardColumnSpan;
  effectiveColSpan: CardColumnSpan;
  heightUnits: number;
  estimatedCardWidth: number;
  estimatedCardHeight: number;
}

/**
 * Computes the Inspector preview box geometry.
 * - Unmodified assets keep 100% exact default macOS-parity proportional preview sizing.
 * - Customized assets match the exact visual aspect ratio (`cardWidth / cardHeight`) of their
 *   center gallery card so border resizing gives true 1:1 WYSIWYG feedback.
 */
export function resolveInspectorPreviewFrame(
  asset: AssetRecord,
  override: AssetCardFrameOverride | null | undefined,
  stageMaxWidth: number,
  metrics: GalleryLayoutMetrics = DEFAULT_GALLERY_LAYOUT_METRICS,
): ResolvedInspectorPreviewFrame {
  const safeStageWidth = Math.max(180, Math.min(420, Math.round(stageMaxWidth)));
  const cardMetrics = resolveCardMasonryMetrics(
    asset,
    override,
    metrics.columnWidth,
    metrics.columnCount,
    metrics.gap,
  );

  if (!override) {
    const isInlineDocPreview = isInlineDocumentCardAsset(asset);
    const rawRatio = isInlineDocPreview
      ? 0.92
      : asset.pixelWidth > 0 && asset.pixelHeight > 0
        ? asset.pixelWidth / asset.pixelHeight
        : 4 / 3;
    const naturalRatio = Math.max(0.35, Math.min(3.2, rawRatio));
    const fittedHeight = Math.min(
      DEFAULT_PREVIEW_MAX_HEIGHT,
      Math.max(108, Math.round(safeStageWidth / naturalRatio)),
    );
    const fittedWidth = Math.min(
      safeStageWidth,
      Math.round(fittedHeight * naturalRatio),
    );
    return {
      width: fittedWidth,
      height: fittedHeight,
      isCustom: false,
      colSpan: 1,
      effectiveColSpan: 1,
      heightUnits: cardMetrics.heightUnits,
      estimatedCardWidth: Math.round(cardMetrics.cardWidth),
      estimatedCardHeight: Math.round(cardMetrics.cardHeight),
    };
  }

  const aspect = Math.max(0.35, Math.min(4.2, cardMetrics.aspectRatio));
  const rawHeight = Math.round(safeStageWidth / aspect);
  let width: number;
  let height: number;
  if (rawHeight <= CUSTOM_PREVIEW_MAX_HEIGHT) {
    height = Math.max(MIN_PREVIEW_HEIGHT, rawHeight);
    width = Math.min(safeStageWidth, Math.max(MIN_PREVIEW_WIDTH, Math.round(height * aspect)));
  } else {
    height = CUSTOM_PREVIEW_MAX_HEIGHT;
    width = Math.min(
      safeStageWidth,
      Math.max(MIN_PREVIEW_WIDTH, Math.round(CUSTOM_PREVIEW_MAX_HEIGHT * aspect)),
    );
  }

  return {
    width,
    height,
    isCustom: true,
    colSpan: clampCardColSpan(override.colSpan),
    effectiveColSpan: cardMetrics.colSpan,
    heightUnits: cardMetrics.heightUnits,
    estimatedCardWidth: Math.round(cardMetrics.cardWidth),
    estimatedCardHeight: Math.round(cardMetrics.cardHeight),
  };
}
