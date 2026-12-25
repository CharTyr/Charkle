//! Deterministic 7-tier width-negotiated HUD layout solver mirroring macOS
//! `Sources/CharkleCanvas/MoodboardHUDLayout.swift` (`752041d`, `c7453a1`).
//!
//! Guarantees zero overlap and monotonic degradation across `320..2560px` viewports,
//! top palette swatch negotiation around the unsaved-changes banner, and mutual exclusion
//! between active tool options (Pen / Connector) and the Contextual Selection Bar.

export type MoodboardHUDToolOptionsKind = 'pen' | 'connector';
export type MoodboardHUDSelectionKind =
  | 'singleAsset'
  | 'singleNote'
  | 'singleGroup'
  | 'singlePalette'
  | 'multi'
  | 'connector';

export interface MoodboardHUDInput {
  viewportWidth: number;
  paletteCount: number;
  showsUnsavedBanner: boolean;
  activeTool: 'select' | 'hand' | 'connector' | 'ink' | 'eraser';
  selectedConnectorId: string | null;
  editingNoteId: string | null;
  selectionKind: MoodboardHUDSelectionKind | null;
  isActivelyInteracting: boolean;
  isActivelyPanning: boolean;
}

export interface MoodboardHUDLayoutResult {
  visiblePaletteCount: number;
  activeToolOptions: MoodboardHUDToolOptionsKind | null;
  inlineToolOptions: boolean;
  showsFloatingToolOptionsBar: boolean;
  floatingToolOptionsWidth: number;
  showsSelectionBar: boolean;
  showsCompactConnectorBar: boolean;
  dockCompact: boolean;
  showsExportLabel: boolean;
  dockCentered: boolean;
  zoomCompact: boolean;
  stackZoomAboveDock: boolean;
  dockNeedsHorizontalScroll: boolean;
  hideContextualChrome: boolean;
  tier: 1 | 2 | 3 | 4 | 5 | 6 | 7;
}

export const MOODBOARD_HUD_METRICS = {
  horizontalMargin: 12,
  interSlotGap: 8,
  dockWide: 468,
  dockWideCompactExport: 434,
  dockCompact: 392,
  dockInlinePenExtra: 198,
  dockInlineConnectorExtra: 180,
  zoomFull: 152,
  zoomCompact: 132,
  selectionDefault: 360,
  connectorFull: 508,
  connectorCompact: 316,
  paletteLabelW: 78,
  paletteChipW: 88,
  paletteBasePad: 24,
  topTrailingBaseClearance: 124,
  topTrailingUnsavedClearance: 276,
} as const;

export function solveMoodboardHUDLayout(input: MoodboardHUDInput): MoodboardHUDLayoutResult {
  const M = MOODBOARD_HUD_METRICS;
  const rawW = Number.isFinite(input.viewportWidth) ? input.viewportWidth : 1080;
  const width = Math.max(320, rawW);
  const usable = Math.max(0, width - M.horizontalMargin * 2);
  const halfUsable = usable * 0.5;

  // Mutual exclusion: active pen or connector tool options beat contextual selection bar.
  const activeToolOptions: MoodboardHUDToolOptionsKind | null =
    input.activeTool === 'ink'
      ? 'pen'
      : input.activeTool === 'connector' && !input.selectedConnectorId
        ? 'connector'
        : null;

  const effectiveSelection: MoodboardHUDSelectionKind | null =
    activeToolOptions === null && !input.editingNoteId ? input.selectionKind : null;

  // Top palette chip budget around trailing unsaved banner / action buttons
  const topTrailing = input.showsUnsavedBanner
    ? M.topTrailingUnsavedClearance
    : M.topTrailingBaseClearance;
  const paletteAvail = Math.max(0, width - M.horizontalMargin - topTrailing - 16);
  const maxPaletteSlots = Math.floor(
    Math.max(0, paletteAvail - (M.paletteBasePad + M.paletteLabelW)) / M.paletteChipW,
  );
  const visiblePaletteCount = Math.max(0, Math.min(Math.min(input.paletteCount, 7), maxPaletteSlots));

  const inlineExtra =
    activeToolOptions === 'pen'
      ? M.dockInlinePenExtra
      : activeToolOptions === 'connector'
        ? M.dockInlineConnectorExtra
        : 0;
  const wideInlineDockW = M.dockWide + inlineExtra;

  let tier: 1 | 2 | 3 | 4 | 5 | 6 | 7 = 7;
  let inlineToolOptions = false;
  let dockCompact = false;
  let showsExportLabel = true;
  let dockCentered = false;
  let zoomCompact = false;
  let stackZoomAboveDock = false;
  let dockNeedsHorizontalScroll = false;

  if (
    activeToolOptions !== null &&
    wideInlineDockW * 0.5 + M.interSlotGap + M.zoomFull <= halfUsable
  ) {
    tier = 1;
    inlineToolOptions = true;
    dockCentered = true;
  } else if (
    activeToolOptions !== null &&
    wideInlineDockW + M.interSlotGap + M.zoomFull <= usable
  ) {
    tier = 2;
    inlineToolOptions = true;
    dockCentered = false;
  } else if (M.dockWide * 0.5 + M.interSlotGap + M.zoomFull <= halfUsable) {
    tier = 3;
    dockCentered = true;
  } else if (M.dockWide + M.interSlotGap + M.zoomFull <= usable) {
    tier = 4;
    dockCentered = false;
  } else if (M.dockWideCompactExport + M.interSlotGap + M.zoomCompact <= usable) {
    tier = 5;
    showsExportLabel = false;
    zoomCompact = true;
  } else if (M.dockCompact + M.interSlotGap + M.zoomCompact <= usable) {
    tier = 6;
    dockCompact = true;
    showsExportLabel = false;
    zoomCompact = true;
  } else {
    tier = 7;
    dockCompact = true;
    showsExportLabel = false;
    dockCentered = true;
    zoomCompact = true;
    stackZoomAboveDock = true;
    dockNeedsHorizontalScroll = M.dockCompact > usable;
  }

  const showsFloatingToolOptionsBar = activeToolOptions !== null && !inlineToolOptions;
  const floatingToolOptionsWidth = Math.min(
    usable,
    activeToolOptions === 'pen' ? 280 : 210,
  );
  const showsSelectionBar = !showsFloatingToolOptionsBar && effectiveSelection !== null;
  const showsCompactConnectorBar =
    effectiveSelection === 'connector' && usable < M.connectorFull;

  return {
    visiblePaletteCount,
    activeToolOptions,
    inlineToolOptions,
    showsFloatingToolOptionsBar,
    floatingToolOptionsWidth,
    showsSelectionBar,
    showsCompactConnectorBar,
    dockCompact,
    showsExportLabel,
    dockCentered,
    zoomCompact,
    stackZoomAboveDock,
    dockNeedsHorizontalScroll,
    hideContextualChrome: input.isActivelyInteracting || input.isActivelyPanning,
    tier,
  };
}

/**
 * Hysteresis Zoom LOD tier resolver (`FreeformStage.swift` `752041d`):
 * prevents oscillation at boundary thresholds (`0.35 / 0.40` and `1.60 / 1.80`).
 */
export type ZoomLodTier = 'far' | 'normal' | 'near';

export function resolveZoomLodTier(current: ZoomLodTier, zoom: number): ZoomLodTier {
  const z = Number.isFinite(zoom) ? zoom : 1;
  if (current === 'far') {
    if (z >= 1.8) return 'near';
    if (z >= 0.4) return 'normal';
    return 'far';
  }
  if (current === 'near') {
    if (z < 0.35) return 'far';
    if (z <= 1.6) return 'normal';
    return 'near';
  }
  if (z < 0.35) return 'far';
  if (z >= 1.8) return 'near';
  return 'normal';
}

/**
 * Computes dot-grid opacity fade factor (`FreeformDotGridLayer`, hidden `< 0.28`, smooth over
 * `[0.28, 0.44]`) and world-phase-locked grid step / dot radius.
 */
export function computeDotGridMetrics(zoom: number, isDark: boolean) {
  const z = Number.isFinite(zoom) && zoom > 0 ? zoom : 1;
  if (z < 0.28) {
    return { visible: false, alpha: 0, screenStep: 28, dotRadius: 0.9 };
  }
  const fade = Math.max(0, Math.min(1, (z - 0.28) / 0.16));
  const baseAlpha = isDark ? 0.085 : 0.095;
  let worldStep = 28;
  while (worldStep * z < 20) worldStep *= 2;
  while (worldStep * z > 56 && worldStep > 7) worldStep *= 0.5;
  const screenStep = worldStep * z;
  const dotRadius = z < 0.75 ? 0.9 : z < 1.5 ? 1.1 : 1.35;
  return {
    visible: screenStep >= 12,
    alpha: baseAlpha * fade,
    screenStep,
    dotRadius,
  };
}
