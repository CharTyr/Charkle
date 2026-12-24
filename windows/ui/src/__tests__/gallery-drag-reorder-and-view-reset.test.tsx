import { act, cleanup, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { PointerDragGhostLayer, registerPointerDragHandlers } from '../features/dnd/PointerDragContext';
import { useDndStore } from '../features/dnd/dndStore';
import { CARD_FRAME_OVERRIDES_STORAGE_KEY } from '../features/gallery/cardFrameOverrides';
import {
  CUSTOM_ASSET_ORDER_STORAGE_KEY,
  GALLERY_SORT_BY_STORAGE_KEY,
  applyCustomAssetOrder,
  computeReorderedAssetIds,
  loadStoredCustomAssetOrder,
  loadStoredSortOrder,
  persistCustomAssetOrder,
  persistSortOrder,
  resolveAssetReorderZone,
} from '../features/gallery/customAssetOrder';
import { GalleryView } from '../features/gallery/GalleryView';
import { computeGalleryDragScrollDelta } from '../features/gallery/useGalleryDragAutoScroll';
import { DEFAULT_INSPECTOR_WIDTH, useCoordinatorStore, useLibraryStore } from '../stores';
import { createDefaultFilterCriteria, type AssetRecord } from '../types/domain';

function makeAsset(overrides: Partial<AssetRecord> & { id: string; title: string }): AssetRecord {
  return {
    id: overrides.id,
    contentHash: overrides.contentHash ?? `hash-${overrides.id}`,
    mediaKind: overrides.mediaKind ?? 'image',
    mimeType: overrides.mimeType ?? 'image/png',
    title: overrides.title,
    fileName: overrides.fileName ?? `${overrides.title}.png`,
    notes: overrides.notes ?? '',
    tags: overrides.tags ?? [],
    suggestedTags: overrides.suggestedTags ?? [],
    rating: overrides.rating ?? 0,
    pixelWidth: overrides.pixelWidth ?? 1200,
    pixelHeight: overrides.pixelHeight ?? 900,
    fileSizeBytes: overrides.fileSizeBytes ?? 64_000,
    dominantColors: overrides.dominantColors ?? [],
    waveformPeaks: overrides.waveformPeaks ?? [],
    pinnedOffline: overrides.pinnedOffline ?? false,
    isLocalOriginalCached: overrides.isLocalOriginalCached ?? true,
    isTrashed: overrides.isTrashed ?? false,
    folderID: overrides.folderID ?? null,
    createdAt: overrides.createdAt ?? 100,
    updatedAt: overrides.updatedAt ?? 100,
    updatedHLC: overrides.updatedHLC ?? 1,
    richMetadata: overrides.richMetadata ?? null,
    ocrText: overrides.ocrText ?? null,
    sourceURL: overrides.sourceURL ?? null,
    sourceDomain: overrides.sourceDomain ?? null,
  };
}

function makeSampleAssets(): AssetRecord[] {
  return [
    makeAsset({ id: 'asset-1', title: '作品一', createdAt: 400 }),
    makeAsset({ id: 'asset-2', title: '作品二', createdAt: 300 }),
    makeAsset({ id: 'asset-3', title: '作品三', createdAt: 200 }),
    makeAsset({ id: 'asset-4', title: '作品四', createdAt: 100 }),
  ];
}

function mockElementRect(el: Element, rect: { left: number; top: number; width: number; height: number }) {
  Object.defineProperty(el, 'getBoundingClientRect', {
    configurable: true,
    value: () => ({
      left: rect.left,
      top: rect.top,
      right: rect.left + rect.width,
      bottom: rect.top + rect.height,
      width: rect.width,
      height: rect.height,
      x: rect.left,
      y: rect.top,
      toJSON: () => rect,
    }),
  });
}

describe('Gallery drag-to-reorder (全部素材 -> 自定义排序) & View popover reset all card sizes', () => {
  let originalElementsFromPoint: typeof document.elementsFromPoint | undefined;

  beforeEach(() => {
    localStorage.clear();
    originalElementsFromPoint = document.elementsFromPoint;
    const transport = new InMemoryMockTransport(true);
    setTransport(transport);

    useDndStore.setState({
      pointerDrag: null,
      pointerPos: { x: 0, y: 0 },
      pointerTarget: null,
    });
    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      inspectorOpen: false,
      inspectorWidth: DEFAULT_INSPECTOR_WIDTH,
      layoutMode: 'verticalMasonry',
      cardScale: 240,
      assetCardFrameOverrides: {},
      resizingAssetCardId: null,
      selectedAssetIds: [],
      lastSelectedAssetId: null,
      quickLookAssetId: null,
      quickLookOriginRect: null,
      visualFilterBarOpen: false,
      toasts: [],
    });
    useLibraryStore.setState({
      assets: [],
      allAssets: [],
      folders: [],
      smartFolders: [],
      tagCounts: [],
      inboxCount: 0,
      customAssetOrder: [],
      reorderAnimationNonce: 0,
      criteria: createDefaultFilterCriteria({ sortBy: 'newest' }),
      loading: false,
      bootstrapped: true,
      error: null,
    });
  });

  afterEach(() => {
    cleanup();
    vi.restoreAllMocks();
    if (originalElementsFromPoint === undefined) {
      delete (document as unknown as { elementsFromPoint?: unknown }).elementsFromPoint;
    } else {
      document.elementsFromPoint = originalElementsFromPoint;
    }
  });

  it('persists custom order & sortBy safely, keeps newly imported items on top, and handles adjacent/multi-select moves', () => {
    // Persistence + corrupt storage resilience
    persistCustomAssetOrder(['a', 'b', 'a', ' ', 'c']);
    expect(loadStoredCustomAssetOrder()).toEqual(['a', 'b', 'c']);
    localStorage.setItem(CUSTOM_ASSET_ORDER_STORAGE_KEY, '{broken');
    expect(loadStoredCustomAssetOrder()).toEqual([]);

    persistSortOrder('custom');
    expect(loadStoredSortOrder()).toBe('custom');
    persistSortOrder('newest');
    expect(localStorage.getItem(GALLERY_SORT_BY_STORAGE_KEY)).toBeNull();
    expect(loadStoredSortOrder()).toBe('newest');

    // Newly imported asset (not yet in customOrder) stays at top while saved items retain exact custom sequence
    const assets = makeSampleAssets();
    const withNew = [
      makeAsset({ id: 'asset-new', title: '最新导入项', createdAt: 999 }),
      ...assets,
    ];
    const ordered = applyCustomAssetOrder(withNew, ['asset-3', 'asset-1', 'asset-4', 'asset-2']);
    expect(ordered.map((a) => a.id)).toEqual([
      'asset-new',
      'asset-3',
      'asset-1',
      'asset-4',
      'asset-2',
    ]);

    // Single-card non-adjacent reorder
    expect(computeReorderedAssetIds(['a', 'b', 'c', 'd'], ['d'], 'b', 'before')).toEqual({
      order: ['a', 'd', 'b', 'c'],
      changed: true,
    });

    // Adjacent single-card drop flips cleanly instead of silent no-op
    expect(computeReorderedAssetIds(['a', 'b', 'c'], ['a'], 'b', 'before')).toEqual({
      order: ['b', 'a', 'c'],
      changed: true,
    });
    expect(computeReorderedAssetIds(['a', 'b', 'c'], ['b'], 'a', 'after')).toEqual({
      order: ['b', 'a', 'c'],
      changed: true,
    });

    // Multi-select batch preserves current relative order of dragged items regardless of selection click order
    expect(computeReorderedAssetIds(['a', 'b', 'c', 'd', 'e'], ['d', 'b'], 'a', 'before')).toEqual({
      order: ['b', 'd', 'a', 'c', 'e'],
      changed: true,
    });

    // Self-drop is a no-op
    expect(computeReorderedAssetIds(['a', 'b', 'c'], ['a', 'b'], 'b', 'after')).toEqual({
      order: ['a', 'b', 'c'],
      changed: false,
    });

    // Zone resolution: adjacent swap flips automatically; center drop follows drag direction
    const rect = { left: 100, top: 100, width: 200, height: 200 };
    expect(
      resolveAssetReorderZone({
        clientX: 110,
        clientY: 200,
        rect,
        axis: 'masonry',
        sourceIndex: 0,
        targetIndex: 1,
        isSingleDrag: true,
      }),
    ).toBe('after');
    expect(
      resolveAssetReorderZone({
        clientX: 200,
        clientY: 200,
        rect,
        axis: 'masonry',
        sourceIndex: 0,
        targetIndex: 3,
        isSingleDrag: true,
      }),
    ).toBe('after');
    expect(
      resolveAssetReorderZone({
        clientX: 200,
        clientY: 200,
        rect,
        axis: 'masonry',
        sourceIndex: 3,
        targetIndex: 0,
        isSingleDrag: true,
      }),
    ).toBe('before');

    // Edge auto-scroll velocity
    expect(computeGalleryDragScrollDelta(75, 64, 700)).toBeLessThan(0);
    expect(computeGalleryDragScrollDelta(685, 64, 700)).toBeGreaterThan(0);
    expect(computeGalleryDragScrollDelta(360, 64, 700)).toBe(0);
  });

  it('drags a card in 全部素材 to reorder, auto-switches sort from 最新导入 to 自定义, persists, and supports Undo', async () => {
    const assets = makeSampleAssets();
    const transport = new InMemoryMockTransport(true);
    vi.spyOn(transport, 'fetchAssets').mockImplementation(async (criteria) => {
      const list = [...assets];
      if (criteria.sortBy === 'oldest') {
        list.sort((a, b) => Number(a.createdAt) - Number(b.createdAt));
      } else {
        list.sort((a, b) => Number(b.createdAt) - Number(a.createdAt));
      }
      return list;
    });
    setTransport(transport);

    useLibraryStore.setState({
      assets,
      allAssets: assets,
      criteria: createDefaultFilterCriteria({ sortBy: 'newest' }),
    });

    const { container } = render(
      <>
        <GalleryView />
        <PointerDragGhostLayer />
      </>,
    );

    // Initial sort dropdown shows "最新导入"
    const sortTrigger = screen.getByRole('combobox', { name: '排序方式' });
    expect(sortTrigger).toHaveTextContent('最新导入');

    const card1 = container.querySelector('[data-asset-id="asset-1"]') as HTMLDivElement;
    const card3 = container.querySelector('[data-asset-id="asset-3"]') as HTMLDivElement;
    expect(card1).toBeTruthy();
    expect(card3).toBeTruthy();
    expect(card1.getAttribute('data-reorder-asset-id')).toBe('asset-1');
    expect(card3.getAttribute('data-reorder-asset-id')).toBe('asset-3');

    mockElementRect(card1, { left: 20, top: 80, width: 220, height: 180 });
    mockElementRect(card3, { left: 500, top: 80, width: 220, height: 180 });

    // Point elementsFromPoint to card1 when pointer moves over left edge of card1
    document.elementsFromPoint = vi.fn((x: number, y: number) => {
      if (x >= 20 && x <= 240 && y >= 80 && y <= 260) {
        return [card1];
      }
      return [];
    });

    // Drag card3 -> left side of card1
    fireEvent.pointerDown(card3, { button: 0, pointerId: 1, clientX: 600, clientY: 160 });
    fireEvent.pointerMove(window, { pointerId: 1, clientX: 40, clientY: 160, buttons: 1 });

    // Insertion indicator & Fluent ghost hint appear during drag without mutating sort yet
    expect(screen.getByTestId('asset-reorder-indicator')).toHaveAttribute('data-zone', 'before');
    expect(card1.getAttribute('data-reorder-drop-zone')).toBe('before');
    expect(screen.getByText('移至「作品一」之前')).toBeInTheDocument();
    expect(useLibraryStore.getState().criteria.sortBy).toBe('newest');

    // Release on card1 -> commits reorder & auto-switches 最新导入 -> 自定义
    fireEvent.pointerUp(window, { pointerId: 1, clientX: 40, clientY: 160 });

    expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual([
      'asset-3',
      'asset-1',
      'asset-2',
      'asset-4',
    ]);
    expect(useLibraryStore.getState().criteria.sortBy).toBe('custom');
    expect(sortTrigger).toHaveTextContent('自定义');
    expect(loadStoredCustomAssetOrder()).toEqual(['asset-3', 'asset-1', 'asset-2', 'asset-4']);
    expect(loadStoredSortOrder()).toBe('custom');
    expect(useLibraryStore.getState().reorderAnimationNonce).toBe(1);

    // Undo toast switches back to 最新导入 and restores previous order
    const toasts = useCoordinatorStore.getState().toasts;
    expect(toasts).toHaveLength(1);
    expect(toasts[0].message).toContain('自定义');
    expect(toasts[0].actionLabel).toBe('撤销');

    await act(async () => {
      toasts[0].onAction?.();
    });

    await waitFor(() => {
      expect(useLibraryStore.getState().criteria.sortBy).toBe('newest');
      expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual([
        'asset-1',
        'asset-2',
        'asset-3',
        'asset-4',
      ]);
    });
    expect(sortTrigger).toHaveTextContent('最新导入');
  });

  it('supports drag-to-reorder in HorizontalJustifiedView and multi-select batch drag, while preserving hidden filtered items', () => {
    const assets = makeSampleAssets();
    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      layoutMode: 'horizontalJustified',
      selectedAssetIds: ['asset-4', 'asset-2'],
      lastSelectedAssetId: 'asset-2',
    });
    useLibraryStore.setState({
      assets: [assets[0], assets[1], assets[3]], // simulates active filter hiding asset-3
      allAssets: assets,
      criteria: createDefaultFilterCriteria({ sortBy: 'newest', kinds: ['image'] }),
    });

    const { container } = render(<GalleryView />);
    const card1 = container.querySelector('[data-asset-id="asset-1"]') as HTMLDivElement;
    const card2 = container.querySelector('[data-asset-id="asset-2"]') as HTMLDivElement;
    expect(card1.getAttribute('data-reorder-axis')).toBe('horizontal');

    mockElementRect(card1, { left: 20, top: 80, width: 220, height: 180 });
    document.elementsFromPoint = vi.fn((x: number, y: number) =>
      x >= 20 && x <= 240 && y >= 80 && y <= 260 ? [card1] : [],
    );

    // Drag multi-selected [asset-4, asset-2] before asset-1
    fireEvent.pointerDown(card2, { button: 0, pointerId: 2, clientX: 320, clientY: 160 });
    fireEvent.pointerMove(window, { pointerId: 2, clientX: 35, clientY: 160, buttons: 1 });
    fireEvent.pointerUp(window, { pointerId: 2, clientX: 35, clientY: 160 });

    // Visible filtered assets move in relative order [asset-2, asset-4, asset-1]
    expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual([
      'asset-2',
      'asset-4',
      'asset-1',
    ]);
    // Hidden asset-3 is preserved in full custom order after asset-1
    expect(useLibraryStore.getState().customAssetOrder).toEqual([
      'asset-2',
      'asset-4',
      'asset-1',
      'asset-3',
    ]);
    expect(useLibraryStore.getState().criteria.sortBy).toBe('custom');
  });

  it('enables gallery reorder in folders, disables reorder in Trash, and ensures sidebar folder drops never mutate sort order', () => {
    const assets = makeSampleAssets();
    useLibraryStore.setState({
      assets,
      allAssets: assets,
      criteria: createDefaultFilterCriteria({ sortBy: 'newest' }),
    });

    // 1. Inside a folder destination, cards DO advertise reorder drop targets
    useCoordinatorStore.setState({ destination: { type: 'folder', id: 'folder-1' } });
    const { container, rerender } = render(<GalleryView />);
    const folderCard1 = container.querySelector('[data-asset-id="asset-1"]') as HTMLDivElement;
    expect(folderCard1.getAttribute('data-reorder-asset-id')).toBe('asset-1');

    // 2. Inside Trash destination, cards do NOT advertise reorder drop targets
    act(() => {
      useCoordinatorStore.setState({ destination: { type: 'trash' } });
    });
    rerender(<GalleryView />);
    // Prior folder rows must never be actionable during an in-flight Trash query.
    expect(container.querySelector('[data-asset-id="asset-1"]')).toBeNull();
    expect(container.querySelector('[data-testid="trash-action-bar"]')).toBeNull();
    act(() => { useLibraryStore.setState({ assets: assets.map((a) => ({ ...a, isTrashed: true })) }); });
    const trashCard1 = container.querySelector('[data-asset-id="asset-1"]') as HTMLDivElement;
    expect(trashCard1.getAttribute('data-reorder-asset-id')).toBeNull();

    // 3. Back in 全部素材: dropping onto a sidebar folder takes priority over reorder and keeps sortBy = newest
    act(() => {
      useCoordinatorStore.setState({ destination: { type: 'allItems' } });
      useLibraryStore.setState({ assets });
    });
    rerender(<GalleryView />);

    const folderDropSpy = vi.fn();
    const unregisterFolder = registerPointerDragHandlers({
      onDropAssetsToFolder: folderDropSpy,
    });

    try {
      const card1 = container.querySelector('[data-asset-id="asset-1"]') as HTMLDivElement;
      const card3 = container.querySelector('[data-asset-id="asset-3"]') as HTMLDivElement;
      const fakeFolderRow = document.createElement('div');
      fakeFolderRow.dataset.dropFolderId = 'folder-design';
      fakeFolderRow.dataset.dropLabel = '设计灵感';
      const stickyHeader = screen.getByTestId('gallery-sticky-header');

      // Moving over sticky header must NOT match card behind it
      document.elementsFromPoint = vi.fn(() => [stickyHeader, card1]);
      fireEvent.pointerDown(card3, { button: 0, pointerId: 3, clientX: 500, clientY: 200 });
      fireEvent.pointerMove(window, { pointerId: 3, clientX: 120, clientY: 24, buttons: 1 });
      expect(useDndStore.getState().pointerTarget).toBeNull();

      // Dropping onto sidebar folder invokes folder drop and leaves sortBy='newest' intact
      document.elementsFromPoint = vi.fn(() => [fakeFolderRow, card1]);
      fireEvent.pointerMove(window, { pointerId: 3, clientX: 80, clientY: 240, buttons: 1 });
      expect(useDndStore.getState().pointerTarget).toEqual({
        kind: 'folder',
        id: 'folder-design',
        zone: 'inside',
        label: '设计灵感',
      });
      fireEvent.pointerUp(window, { pointerId: 3, clientX: 80, clientY: 240 });

      expect(folderDropSpy).toHaveBeenCalledWith('folder-design', ['asset-3']);
      expect(useLibraryStore.getState().criteria.sortBy).toBe('newest');
      expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual([
        'asset-1',
        'asset-2',
        'asset-3',
        'asset-4',
      ]);
    } finally {
      unregisterFolder();
    }
  });

  it('adds 恢复所有卡片自定义大小 in the 视图 popover with live count, disabled empty state, full reset, and 1-click Undo', async () => {
    const assets = makeSampleAssets();
    useLibraryStore.setState({
      assets,
      allAssets: assets,
      criteria: createDefaultFilterCriteria({ sortBy: 'newest' }),
    });

    const { container } = render(<GalleryView />);

    // 1. Open "视图" popover when no custom card sizes exist -> button disabled, no count badge
    fireEvent.click(screen.getByTestId('gallery-view-menu-btn'));
    const resetBtn = await screen.findByTestId('view-reset-all-card-sizes');
    expect(resetBtn).toHaveTextContent('恢复所有卡片自定义大小');
    expect(resetBtn).toBeDisabled();
    expect(screen.queryByTestId('view-custom-card-size-count')).toBeNull();

    // Capture baseline dimensions of asset-1 and asset-2
    const getCard = (id: string) =>
      container.querySelector(`[data-asset-id="${id}"]`) as HTMLDivElement;
    const baseW1 = Number.parseFloat(getCard('asset-1').style.width);
    const baseH1 = Number.parseFloat(getCard('asset-1').style.height);

    // 2. Customize 2 cards -> count badge displays "2" and button becomes enabled
    act(() => {
      useCoordinatorStore.getState().commitAssetCardFrameOverride('asset-1', {
        colSpan: 2,
        heightUnits: 1.4,
      });
      useCoordinatorStore.getState().commitAssetCardFrameOverride('asset-2', {
        colSpan: 1,
        heightUnits: 0.6,
      });
    });

    expect(resetBtn).not.toBeDisabled();
    expect(screen.getByTestId('view-custom-card-size-count')).toHaveTextContent('2');
    expect(Number.parseFloat(getCard('asset-1').style.width)).toBeGreaterThan(baseW1 * 1.8);
    expect(localStorage.getItem(CARD_FRAME_OVERRIDES_STORAGE_KEY)).not.toBeNull();

    // 3. Click "恢复所有卡片自定义大小" -> resets store, localStorage, card geometry, and pushes Undo toast
    fireEvent.click(resetBtn);

    expect(useCoordinatorStore.getState().assetCardFrameOverrides).toEqual({});
    expect(localStorage.getItem(CARD_FRAME_OVERRIDES_STORAGE_KEY)).toBeNull();
    expect(Number.parseFloat(getCard('asset-1').style.width)).toBe(baseW1);
    expect(Number.parseFloat(getCard('asset-1').style.height)).toBe(baseH1);

    const toasts = useCoordinatorStore.getState().toasts;
    expect(toasts).toHaveLength(1);
    expect(toasts[0].message).toContain('2');
    expect(toasts[0].actionLabel).toBe('撤销');

    // 4. Undo restores both custom card frame overrides cleanly
    act(() => {
      toasts[0].onAction?.();
    });
    expect(Object.keys(useCoordinatorStore.getState().assetCardFrameOverrides)).toEqual([
      'asset-1',
      'asset-2',
    ]);
    expect(Number.parseFloat(getCard('asset-1').style.width)).toBeGreaterThan(baseW1 * 1.8);
  });

  it('preserves custom order when toggling 最新导入 <-> 自定义 and supports drag-to-reorder in GalleryFilmstripView', async () => {
    const assets = makeSampleAssets();
    const transport = new InMemoryMockTransport(true);
    vi.spyOn(transport, 'fetchAssets').mockImplementation(async (criteria) => {
      const list = [...assets];
      if (criteria.sortBy === 'oldest') {
        list.sort((a, b) => Number(a.createdAt) - Number(b.createdAt));
      } else {
        list.sort((a, b) => Number(b.createdAt) - Number(a.createdAt));
      }
      return list;
    });
    setTransport(transport);

    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      layoutMode: 'galleryFilmstrip',
      selectedAssetIds: ['asset-1'],
      lastSelectedAssetId: 'asset-1',
    });
    useLibraryStore.setState({
      assets,
      allAssets: assets,
      criteria: createDefaultFilterCriteria({ sortBy: 'newest' }),
    });

    const { container } = render(<GalleryView />);
    const thumb1 = container.querySelector('[data-strip-id="asset-1"]') as HTMLButtonElement;
    const thumb4 = container.querySelector('[data-strip-id="asset-4"]') as HTMLButtonElement;
    expect(thumb1).toBeTruthy();
    expect(thumb4).toBeTruthy();
    expect(thumb1.getAttribute('data-reorder-asset-id')).toBe('asset-1');

    mockElementRect(thumb1, { left: 10, top: 600, width: 80, height: 68 });
    document.elementsFromPoint = vi.fn((x: number, y: number) =>
      x >= 10 && x <= 90 && y >= 600 && y <= 668 ? [thumb1] : [],
    );

    // Drag thumb4 before thumb1 in filmstrip -> switches newest -> custom
    fireEvent.pointerDown(thumb4, { button: 0, pointerId: 9, clientX: 300, clientY: 630 });
    fireEvent.pointerMove(window, { pointerId: 9, clientX: 20, clientY: 630, buttons: 1 });
    expect(thumb1.getAttribute('data-reorder-drop-zone')).toBe('before');
    fireEvent.pointerUp(window, { pointerId: 9, clientX: 20, clientY: 630 });

    expect(useLibraryStore.getState().criteria.sortBy).toBe('custom');
    expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual([
      'asset-4',
      'asset-1',
      'asset-2',
      'asset-3',
    ]);

    // Switching to 最新导入 restores chronological order without erasing saved customAssetOrder
    await act(async () => {
      await useLibraryStore.getState().setCriteria({ sortBy: 'newest' }, { type: 'allItems' });
    });
    expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual([
      'asset-1',
      'asset-2',
      'asset-3',
      'asset-4',
    ]);

    // Switching back to 自定义 re-applies the saved custom sequence
    await act(async () => {
      await useLibraryStore.getState().setCriteria({ sortBy: 'custom' }, { type: 'allItems' });
    });
    expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual([
      'asset-4',
      'asset-1',
      'asset-2',
      'asset-3',
    ]);
  });
});
