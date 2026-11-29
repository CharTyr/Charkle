import { cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { HorizontalJustifiedView } from '../features/gallery/HorizontalJustifiedView';
import { VerticalMasonryView } from '../features/gallery/VerticalMasonryView';
import {
  CARD_FRAME_OVERRIDES_STORAGE_KEY,
  clampCardColSpan,
  clampCardHeightUnits,
  defaultCardHeightUnits,
  loadStoredCardFrameOverrides,
  persistCardFrameOverrides,
  resolveInspectorPreviewFrame,
  type AssetCardFrameOverridesMap,
} from '../features/gallery/cardFrameOverrides';
import {
  computeHorizontalJustified,
  computeVerticalMasonry,
  visibleItemsInRange,
  type PlacedAssetFrame,
} from '../features/gallery/masonryLayout';
import { InspectorView } from '../features/inspector/InspectorView';
import { computeDragResizeOverride } from '../features/inspector/ResizableAssetPreview';
import {
  DEFAULT_INSPECTOR_WIDTH,
  useCoordinatorStore,
  useLibraryStore,
} from '../stores';
import { createDefaultFilterCriteria, type AssetRecord } from '../types/domain';

function makeAsset(overrides: Partial<AssetRecord> = {}): AssetRecord {
  return {
    id: overrides.id ?? '40000000-0000-4000-8000-000000000001',
    contentHash: overrides.contentHash ?? 'hash-resize-1',
    mediaKind: overrides.mediaKind ?? 'image',
    mimeType: overrides.mimeType ?? 'image/png',
    title: overrides.title ?? '测试卡片',
    fileName: overrides.fileName ?? 'card.png',
    notes: overrides.notes ?? '',
    tags: overrides.tags ?? [],
    suggestedTags: overrides.suggestedTags ?? [],
    rating: overrides.rating ?? 0,
    pixelWidth: overrides.pixelWidth ?? 1600,
    pixelHeight: overrides.pixelHeight ?? 900,
    fileSizeBytes: overrides.fileSizeBytes ?? 128_000,
    dominantColors: overrides.dominantColors ?? [],
    waveformPeaks: overrides.waveformPeaks ?? [],
    pinnedOffline: overrides.pinnedOffline ?? false,
    isLocalOriginalCached: overrides.isLocalOriginalCached ?? true,
    isTrashed: overrides.isTrashed ?? false,
    createdAt: overrides.createdAt ?? 0,
    updatedAt: overrides.updatedAt ?? 1,
    updatedHLC: overrides.updatedHLC ?? 1,
    richMetadata: overrides.richMetadata ?? null,
    ocrText: overrides.ocrText ?? null,
    sourceURL: overrides.sourceURL ?? null,
    sourceDomain: overrides.sourceDomain ?? null,
  };
}

function assertZeroOverlap(items: PlacedAssetFrame[], tolerance = 0.5): void {
  for (let i = 0; i < items.length; i++) {
    const a = items[i];
    for (let j = i + 1; j < items.length; j++) {
      const b = items[j];
      const separatedX =
        a.x + a.width <= b.x + tolerance || b.x + b.width <= a.x + tolerance;
      const separatedY =
        a.y + a.height <= b.y + tolerance || b.y + b.height <= a.y + tolerance;
      expect(
        separatedX || separatedY,
        `Overlap detected between ${a.asset.id} (${a.x},${a.y},${a.width}x${a.height}) and ${b.asset.id} (${b.x},${b.y},${b.width}x${b.height})`,
      ).toBe(true);
    }
  }
}

function makeSampleLibrary(): AssetRecord[] {
  return [
    makeAsset({
      id: '40000000-0000-4000-8000-000000000001',
      mediaKind: 'document',
      mimeType: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      title: '风扇控制系统',
      fileName: '风扇控制系统.docx',
      pixelWidth: 0,
      pixelHeight: 0,
      richMetadata: {
        textExcerpt:
          'DIY 飞牛 PVE NAS PWM 风扇控制系统\n根据温度曲线自动调节风扇转速。\n支持静音阈值报警与曲线自定义。',
      },
    }),
    makeAsset({
      id: '40000000-0000-4000-8000-000000000002',
      title: 'YouTube Video 1',
      fileName: 'yt1.jpg',
      pixelWidth: 1600,
      pixelHeight: 900,
    }),
    makeAsset({
      id: '40000000-0000-4000-8000-000000000003',
      title: 'Bilibili Video 1',
      fileName: 'bili1.jpg',
      pixelWidth: 1600,
      pixelHeight: 900,
    }),
    makeAsset({
      id: '40000000-0000-4000-8000-000000000004',
      title: 'Bilibili Video 2',
      fileName: 'bili2.jpg',
      pixelWidth: 1600,
      pixelHeight: 900,
    }),
    makeAsset({
      id: '40000000-0000-4000-8000-000000000005',
      title: 'Square Artwork',
      fileName: 'art.png',
      pixelWidth: 1000,
      pixelHeight: 1000,
    }),
  ];
}

describe('Inspector resizable preview frame & adaptive center gallery reflow', () => {
  beforeEach(() => {
    localStorage.clear();
    setTransport(new InMemoryMockTransport(true));
    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      inspectorOpen: true,
      inspectorWidth: DEFAULT_INSPECTOR_WIDTH,
      inspectorTab: 'info',
      layoutMode: 'verticalMasonry',
      cardScale: 240,
      assetCardFrameOverrides: {},
      galleryLayoutMetrics: { columnCount: 3, columnWidth: 240, gap: 12 },
      resizingAssetCardId: null,
      selectedAssetIds: [],
      lastSelectedAssetId: null,
      quickLookAssetId: null,
      quickLookOriginRect: null,
      toasts: [],
    });
    useLibraryStore.setState({
      assets: [],
      allAssets: [],
      folders: [],
      smartFolders: [],
      tagCounts: [],
      inboxCount: 0,
      criteria: createDefaultFilterCriteria(),
      loading: false,
      bootstrapped: true,
      error: null,
    });
  });

  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
  });

  it('clamps, persists, and resolves card frame overrides deterministically while preserving default preview math', () => {
    expect(clampCardColSpan(0)).toBe(1);
    expect(clampCardColSpan(5)).toBe(3);
    expect(clampCardColSpan(3, 2)).toBe(2);
    expect(clampCardColSpan(Number.NaN)).toBe(1);

    expect(clampCardHeightUnits(0.05)).toBe(0.34);
    expect(clampCardHeightUnits(10)).toBe(2.6);
    expect(clampCardHeightUnits(Number.NaN)).toBe(1);

    const overrides: AssetCardFrameOverridesMap = {
      'asset-a': { colSpan: 2, heightUnits: 0.95 },
    };
    persistCardFrameOverrides(overrides);
    expect(loadStoredCardFrameOverrides()).toEqual(overrides);

    localStorage.setItem(CARD_FRAME_OVERRIDES_STORAGE_KEY, '{bad json');
    expect(loadStoredCardFrameOverrides()).toEqual({});

    // Unmodified portrait & landscape preserve exact macOS parity preview dimensions
    const portrait = makeAsset({ id: 'p1', pixelWidth: 800, pixelHeight: 2000 });
    const portraitDefault = resolveInspectorPreviewFrame(portrait, null, 252);
    expect(portraitDefault.width).toBe(112);
    expect(portraitDefault.height).toBe(280);
    expect(portraitDefault.isCustom).toBe(false);

    const landscape = makeAsset({ id: 'l1', pixelWidth: 1600, pixelHeight: 900 });
    const landscapeDefault = resolveInspectorPreviewFrame(landscape, null, 252);
    expect(landscapeDefault.width).toBe(252);
    expect(landscapeDefault.height).toBe(142);
    expect(landscapeDefault.isCustom).toBe(false);

    // Custom 2-col frame reflects widened card aspect & live estimated card pixel dimensions
    const custom2Col = resolveInspectorPreviewFrame(
      landscape,
      { colSpan: 2, heightUnits: 1.0 },
      252,
      { columnCount: 3, columnWidth: 240, gap: 12 },
    );
    expect(custom2Col.isCustom).toBe(true);
    expect(custom2Col.effectiveColSpan).toBe(2);
    expect(custom2Col.estimatedCardWidth).toBe(492);
    expect(custom2Col.estimatedCardHeight).toBe(240);
    expect(custom2Col.width).toBe(252);
    expect(custom2Col.height).toBeCloseTo(123, 0);
  });

  it('computes jump-free drag overrides across vertical, horizontal, multi-column, and corner handles', () => {
    // 1. Vertical bottom edge drag (0px jump at dy=0, smooth shrink/grow)
    const zeroDelta = computeDragResizeOverride({
      direction: 's',
      dx: 0,
      dy: 0,
      startWidth: 252,
      startHeight: 274,
      startColSpan: 1,
      startHeightUnits: 1.19,
      stageMaxWidth: 252,
      maxReachableSpan: 3,
    });
    expect(zeroDelta).toEqual({ colSpan: 1, heightUnits: 1.19 });

    const shortened = computeDragResizeOverride({
      direction: 's',
      dx: 0,
      dy: -137,
      startWidth: 252,
      startHeight: 274,
      startColSpan: 1,
      startHeightUnits: 1.19,
      stageMaxWidth: 252,
      maxReachableSpan: 3,
    });
    expect(shortened.colSpan).toBe(1);
    expect(shortened.heightUnits).toBeCloseTo(0.595, 2);

    // 2. Outward right edge drag promotes 1 -> 2 -> 3 columns while keeping heightUnits steady
    const widened2 = computeDragResizeOverride({
      direction: 'e',
      dx: 24,
      dy: 0,
      startWidth: 252,
      startHeight: 274,
      startColSpan: 1,
      startHeightUnits: 1.19,
      stageMaxWidth: 252,
      maxReachableSpan: 3,
    });
    expect(widened2).toEqual({ colSpan: 2, heightUnits: 1.19 });

    // Left edge outward (negative dx) promotes to 3 columns
    const widened3 = computeDragResizeOverride({
      direction: 'w',
      dx: -44,
      dy: 0,
      startWidth: 252,
      startHeight: 274,
      startColSpan: 1,
      startHeightUnits: 1.19,
      stageMaxWidth: 252,
      maxReachableSpan: 3,
    });
    expect(widened3).toEqual({ colSpan: 3, heightUnits: 1.19 });

    // Inward drag from 2 cols steps back down to 1 col
    const narrowedBack = computeDragResizeOverride({
      direction: 'w',
      dx: 24,
      dy: 0,
      startWidth: 252,
      startHeight: 146,
      startColSpan: 2,
      startHeightUnits: 1.19,
      stageMaxWidth: 252,
      maxReachableSpan: 3,
    });
    expect(narrowedBack).toEqual({ colSpan: 1, heightUnits: 1.19 });

    // Portrait card widened within stageMaxWidth reduces heightUnits smoothly before promoting to 2 cols
    const portraitWidened = computeDragResizeOverride({
      direction: 'e',
      dx: 40,
      dy: 0,
      startWidth: 112,
      startHeight: 280,
      startColSpan: 1,
      startHeightUnits: 1.818,
      stageMaxWidth: 252,
      maxReachableSpan: 3,
    });
    expect(portraitWidened.colSpan).toBe(1);
    expect(portraitWidened.heightUnits).toBeLessThan(1.2);

    // Corner SE drag simultaneously promotes span and increases height
    const cornerExpanded = computeDragResizeOverride({
      direction: 'se',
      dx: 25,
      dy: 71,
      startWidth: 252,
      startHeight: 142,
      startColSpan: 1,
      startHeightUnits: 0.5625,
      stageMaxWidth: 252,
      maxReachableSpan: 3,
    });
    expect(cornerExpanded.colSpan).toBe(2);
    expect(cornerExpanded.heightUnits).toBeCloseTo(0.844, 2);
  });

  it('packs multi-column spans with zero overlap, open-hole backfilling, monotonic Y order, and Justified reflow', () => {
    const assets = makeSampleLibrary();
    // 3 columns: usableWidth = 744 -> colWidth = (744 - 24) / 3 = 240
    const baseline = computeVerticalMasonry(assets, 744, 240, 12, 0, 0);
    expect(baseline.columnCount).toBe(3);
    expect(baseline.columnWidth).toBe(240);
    const baseDocx = baseline.items.find((i) => i.asset.id === assets[0].id)!;
    expect(baseDocx.width).toBe(240);
    expect(baseDocx.height).toBe(Math.round(240 / 0.84));
    assertZeroOverlap(baseline.items);

    // 1. Shortening DOCX to 16:9 height moves later cards up & rebalances columns
    const shortenedLayout = computeVerticalMasonry(assets, 744, 240, 12, 0, 0, {
      [assets[0].id]: { colSpan: 1, heightUnits: 0.56 },
    });
    const shortDocx = shortenedLayout.items.find((i) => i.asset.id === assets[0].id)!;
    const fourthCard = shortenedLayout.items.find((i) => i.asset.id === assets[3].id)!;
    expect(shortDocx.height).toBe(Math.round(240 * 0.56));
    expect(fourthCard.x).toBe(0); // moved into Col 0 directly underneath shortened DOCX!
    expect(fourthCard.y).toBe(shortDocx.height + 12);
    assertZeroOverlap(shortenedLayout.items);

    // 2. Widening DOCX to 2 columns spans 2*240 + 12 = 492px, reflowing YT & Bili1 into Col 3!
    const twoColLayout = computeVerticalMasonry(assets, 744, 240, 12, 0, 0, {
      [assets[0].id]: { colSpan: 2, heightUnits: 1.15 },
    });
    const wideDocx = twoColLayout.items.find((i) => i.asset.id === assets[0].id)!;
    const yt1 = twoColLayout.items.find((i) => i.asset.id === assets[1].id)!;
    const bili1 = twoColLayout.items.find((i) => i.asset.id === assets[2].id)!;
    expect(wideDocx.width).toBe(492);
    expect(wideDocx.colSpan).toBe(2);
    expect(yt1.x).toBe(2 * (240 + 12)); // Column 3 beside the 2-column DOCX card
    expect(yt1.y).toBe(0);
    expect(bili1.x).toBe(2 * (240 + 12)); // Stacked neatly below YT1 in Column 3
    expect(bili1.y).toBe(yt1.height + 12);
    assertZeroOverlap(twoColLayout.items);

    // 3. Interior 2-column card after uneven column heights leaves a hole that a subsequent 1-col card backfills cleanly
    const unevenAssets = [
      makeAsset({ id: 'u1', pixelWidth: 800, pixelHeight: 1400 }), // tall col 0
      makeAsset({ id: 'u2', pixelWidth: 1600, pixelHeight: 900 }), // short col 1
      makeAsset({ id: 'u3', pixelWidth: 800, pixelHeight: 1400 }), // tall col 2
      makeAsset({ id: 'u4', pixelWidth: 1600, pixelHeight: 900 }), // 2-col card -> sits below tall col, creating hole in col 1
      makeAsset({ id: 'u5', pixelWidth: 1600, pixelHeight: 900 }), // short 1-col card -> backfills hole in col 1!
    ];
    const backfillLayout = computeVerticalMasonry(unevenAssets, 744, 240, 12, 0, 0, {
      u4: { colSpan: 2, heightUnits: 0.7 },
    });
    assertZeroOverlap(backfillLayout.items);
    // Verify monotonic `y` ordering so `visibleItemsInRange` binary search never skips backfilled cards
    for (let i = 1; i < backfillLayout.items.length; i++) {
      expect(backfillLayout.items[i].y).toBeGreaterThanOrEqual(backfillLayout.items[i - 1].y);
    }
    const u4Frame = backfillLayout.items.find((i) => i.asset.id === 'u4')!;
    const u5Frame = backfillLayout.items.find((i) => i.asset.id === 'u5')!;
    expect(u5Frame.y).toBeLessThan(u4Frame.y);
    const topVisible = visibleItemsInRange(backfillLayout, 0, u4Frame.y - 1);
    expect(topVisible.some((i) => i.asset.id === 'u5')).toBe(true);

    // 4. Narrow 2-column viewport clamps colSpan=3 gracefully to 2 columns without horizontal overflow
    const narrowLayout = computeVerticalMasonry(assets, 500, 240, 12, 0, 0, {
      [assets[0].id]: { colSpan: 3, heightUnits: 0.9 },
    });
    expect(narrowLayout.columnCount).toBe(2);
    const narrowDocx = narrowLayout.items.find((i) => i.asset.id === assets[0].id)!;
    expect(narrowDocx.colSpan).toBe(2);
    expect(narrowDocx.x + narrowDocx.width).toBeLessThanOrEqual(500.5);
    assertZeroOverlap(narrowLayout.items);

    // 5. Horizontal Justified mode widens overridden card and recalculates row layout
    const justBase = computeHorizontalJustified(assets, 744, 180, 12, 0, 0);
    const justWide = computeHorizontalJustified(assets, 744, 180, 12, 0, 0, {
      [assets[0].id]: { colSpan: 2, heightUnits: 0.75 },
    });
    const baseJustDocx = justBase.items.find((i) => i.asset.id === assets[0].id)!;
    const wideJustDocx = justWide.items.find((i) => i.asset.id === assets[0].id)!;
    expect(wideJustDocx.width).toBeGreaterThan(baseJustDocx.width * 1.4);
    assertZeroOverlap(justWide.items);
  });

  it('resizes the center VerticalMasonry card live when dragging Inspector preview borders and resets cleanly', async () => {
    const setItemSpy = vi.spyOn(Storage.prototype, 'setItem');
    const assets = makeSampleLibrary();
    const docx = assets[0];

    useLibraryStore.setState({ assets, allAssets: assets });
    useCoordinatorStore.setState({
      selectedAssetIds: [docx.id],
      lastSelectedAssetId: docx.id,
      cardScale: 240,
      galleryLayoutMetrics: { columnCount: 3, columnWidth: 240, gap: 12 },
    });

    const { container } = render(
      <div className="flex">
        <VerticalMasonryView assets={assets} cardScale={240} topInset={0} bottomInset={0} />
        <InspectorView />
      </div>,
    );

    const getDocxCard = () =>
      container.querySelector(`[data-asset-id="${docx.id}"]`) as HTMLDivElement;
    const getSecondCard = () =>
      container.querySelector(`[data-asset-id="${assets[1].id}"]`) as HTMLDivElement;

    await waitFor(() => {
      expect(getDocxCard()).toBeTruthy();
      expect(screen.getByTestId('preview-resize-handle-s')).toBeInTheDocument();
    });

    const initialHeight = Number.parseFloat(getDocxCard().style.height);
    const initialWidth = Number.parseFloat(getDocxCard().style.width);
    const initialSecondTransform = getSecondCard().style.transform;

    // 1. Drag bottom preview border upward by -120px -> shrinks preview & center DOCX card live without spamming localStorage
    const southHandle = screen.getByTestId('preview-resize-handle-s');
    fireEvent.pointerDown(southHandle, { button: 0, pointerId: 11, clientX: 120, clientY: 300 });
    fireEvent.pointerMove(southHandle, { pointerId: 11, clientX: 120, clientY: 180 });

    expect(screen.getByTestId('preview-resize-hud')).toBeInTheDocument();
    expect(getDocxCard().getAttribute('data-card-resizing')).toBe('true');
    const shorterHeight = Number.parseFloat(getDocxCard().style.height);
    expect(shorterHeight).toBeLessThan(initialHeight * 0.7);
    expect(
      setItemSpy.mock.calls.filter(([k]) => k === CARD_FRAME_OVERRIDES_STORAGE_KEY),
    ).toHaveLength(0);

    fireEvent.pointerUp(southHandle, { pointerId: 11, clientX: 120, clientY: 180 });
    expect(
      setItemSpy.mock.calls.filter(([k]) => k === CARD_FRAME_OVERRIDES_STORAGE_KEY),
    ).toHaveLength(1);
    expect(screen.queryByTestId('preview-resize-hud')).toBeNull();
    expect(screen.getByTestId('preview-resize-reset')).toBeInTheDocument();

    // 2. Drag left preview border outward (-30px) -> promotes card to 2 columns and shifts neighboring card!
    const westHandle = screen.getByTestId('preview-resize-handle-w');
    fireEvent.pointerDown(westHandle, { button: 0, pointerId: 12, clientX: 200, clientY: 150 });
    fireEvent.pointerMove(westHandle, { pointerId: 12, clientX: 170, clientY: 150 });
    fireEvent.pointerUp(westHandle, { pointerId: 12, clientX: 170, clientY: 150 });

    const widenedWidth = Number.parseFloat(getDocxCard().style.width);
    expect(getDocxCard().getAttribute('data-card-col-span')).toBe('2');
    expect(widenedWidth).toBeGreaterThan(initialWidth * 1.9);
    expect(getSecondCard().style.transform).not.toBe(initialSecondTransform);

    // 3. Double-clicking any resize border resets back to exact default dimensions and clears storage
    fireEvent.doubleClick(southHandle);
    expect(Number.parseFloat(getDocxCard().style.width)).toBe(initialWidth);
    expect(Number.parseFloat(getDocxCard().style.height)).toBe(initialHeight);
    expect(getDocxCard().getAttribute('data-card-col-span')).toBe('1');
    expect(useCoordinatorStore.getState().assetCardFrameOverrides).toEqual({});
    expect(localStorage.getItem(CARD_FRAME_OVERRIDES_STORAGE_KEY)).toBeNull();
  });

  it('supports 1-click column-span buttons, HorizontalJustifiedView reflow, and keeps preview click opening Quick Look', async () => {
    const assets = makeSampleLibrary();
    const target = assets[1];

    useLibraryStore.setState({ assets, allAssets: assets });
    useCoordinatorStore.setState({
      selectedAssetIds: [target.id],
      lastSelectedAssetId: target.id,
      layoutMode: 'horizontalJustified',
      cardScale: 240,
      galleryLayoutMetrics: { columnCount: 3, columnWidth: 240, gap: 12 },
    });

    const { container } = render(
      <div className="flex">
        <HorizontalJustifiedView assets={assets} cardScale={240} topInset={0} bottomInset={0} />
        <InspectorView />
      </div>,
    );

    const getCard = () =>
      container.querySelector(`[data-asset-id="${target.id}"]`) as HTMLDivElement;

    await waitFor(() => {
      expect(getCard()).toBeTruthy();
      expect(screen.getByTestId('preview-span-2')).toBeInTheDocument();
    });

    const initialW = Number.parseFloat(getCard().style.width);
    fireEvent.click(screen.getByTestId('preview-span-2'));

    expect(useCoordinatorStore.getState().assetCardFrameOverrides[target.id]).toEqual({
      colSpan: 2,
      heightUnits: defaultCardHeightUnits(target),
    });
    expect(Number.parseFloat(getCard().style.width)).toBeGreaterThan(initialW * 1.3);

    // Clicking reset button restores default width
    fireEvent.click(screen.getByTestId('preview-resize-reset'));
    expect(Number.parseFloat(getCard().style.width)).toBe(initialW);

    // Clicking preview button interior still opens Quick Look without creating a frame override
    fireEvent.click(screen.getByTestId('inspector-preview-button'));
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe(target.id);
    expect(useCoordinatorStore.getState().assetCardFrameOverrides).toEqual({});
  });
});
