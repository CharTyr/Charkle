import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { InspectorView } from '../features/inspector/InspectorView';
import {
  INSPECTOR_LONG_PRESS_MS,
  INSPECTOR_PILL_EXIT_MS,
  INSPECTOR_REORDER_REDUCED_DURATION_MS,
  INSPECTOR_REORDER_SPRING_DURATION_MS,
  INSPECTOR_SETTLE_PULSE_MS,
  buildInspectorFlipKeyframes,
  computeInspectorAutoScrollDelta,
  computeInspectorRippleMetrics,
  resolveInspectorDragTarget,
  type InspectorGroupLayoutSlot,
} from '../features/inspector/inspectorGroupReorderMotion';
import {
  DEFAULT_INSPECTOR_EXPANDED_GROUPS,
  DEFAULT_INSPECTOR_GROUP_ORDER,
  INSPECTOR_EXPANDED_GROUPS_STORAGE_KEY,
  INSPECTOR_GROUP_ORDER_STORAGE_KEY,
  INSPECTOR_OPEN_STORAGE_KEY,
  readStoredInspectorExpandedGroups,
  readStoredInspectorGroupOrder,
  readStoredInspectorOpen,
  useCoordinatorStore,
  useLibraryStore,
  useMoodboardStore,
  useSyncAIStore,
  type InspectorGroupId,
} from '../stores';
import { createDefaultFilterCriteria, type AssetRecord } from '../types/domain';

function makeAsset(overrides: Partial<AssetRecord> = {}): AssetRecord {
  return {
    id: overrides.id ?? '80000000-0000-4000-8000-000000000001',
    contentHash: overrides.contentHash ?? 'hash-cat-1',
    mediaKind: overrides.mediaKind ?? 'image',
    mimeType: overrides.mimeType ?? 'image/png',
    title: overrides.title ?? '光影构成参考',
    fileName: overrides.fileName ?? 'lighting-ref.png',
    notes: overrides.notes ?? '',
    rating: overrides.rating ?? 4,
    folderID: overrides.folderID ?? null,
    tags: overrides.tags ?? ['构图', '光影'],
    suggestedTags: overrides.suggestedTags ?? [],
    dominantColors: overrides.dominantColors ?? [
      { hex: '#2A60E0', l: 46, a: 12, b: -54, proportion: 0.45 },
      { hex: '#D8CFC4', l: 84, a: 2, b: 6, proportion: 0.35 },
    ],
    pixelWidth: overrides.pixelWidth ?? 1600,
    pixelHeight: overrides.pixelHeight ?? 1000,
    fileSizeBytes: overrides.fileSizeBytes ?? 420_000,
    durationSeconds: overrides.durationSeconds ?? null,
    ocrText: overrides.ocrText ?? 'OCR 示例文字',
    aiDescription: overrides.aiDescription ?? null,
    sourceURL: overrides.sourceURL ?? null,
    sourceDomain: overrides.sourceDomain ?? null,
    isTrashed: overrides.isTrashed ?? false,
    pinnedOffline: overrides.pinnedOffline ?? true,
    isLocalOriginalCached: overrides.isLocalOriginalCached ?? true,
    waveformPeaks: overrides.waveformPeaks ?? [],
    richMetadata: overrides.richMetadata ?? null,
    createdAt: 1_700_000_000,
    updatedAt: 1_700_000_000,
    updatedHLC: 1,
  };
}

describe('Windows Inspector Unified Collapsible Major Categories & Persistence', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    localStorage.clear();
    mock = new InMemoryMockTransport(true);
    setTransport(mock);
    useCoordinatorStore.setState({
      inspectorOpen: true,
      inspectorGroupOrder: [...DEFAULT_INSPECTOR_GROUP_ORDER],
      inspectorExpandedGroups: [...DEFAULT_INSPECTOR_EXPANDED_GROUPS],
      destination: { type: 'allItems' },
      selectedAssetIds: [],
      lastSelectedAssetId: null,
      quickLookAssetId: null,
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
    useMoodboardStore.setState({ boards: [], activeBoard: null });
    useSyncAIStore.setState({ syncConfig: null, syncStatus: null });
  });

  it('removes top Info/Similar tab split, keeps core categories expanded by default, folds secondary & merged Similar categories, and hides conditional sourceMedia on regular images', async () => {
    const primary = makeAsset({ id: '80000000-0000-4000-8000-000000000011', title: '普通灵感图' });
    const related = makeAsset({ id: '80000000-0000-4000-8000-000000000012', title: '相似灵感图' });
    vi.spyOn(mock, 'similarAssets').mockResolvedValue([
      { asset: related, score: 0.91, matchReasons: ['色彩相近'] },
    ]);

    render(<InspectorView pinnedAsset={primary} />);

    // Top 2-tab switcher ("信息" | "类似项目") is completely gone
    expect(screen.queryByRole('radiogroup', { name: '检查器标签页' })).toBeNull();

    // Default expanded: 概览与操作 + 色板与标签
    expect(screen.getByTestId('inspector-group-toggle-overview')).toHaveAttribute(
      'aria-expanded',
      'true',
    );
    expect(screen.getByTestId('inspector-group-toggle-colorsAndTags')).toHaveAttribute(
      'aria-expanded',
      'true',
    );
    expect(screen.getByRole('textbox', { name: '素材标题' })).toHaveValue('普通灵感图');
    expect(screen.getByTestId('inspector-color-strip')).toBeInTheDocument();

    // Conditional sourceMedia is hidden for plain local images
    expect(screen.queryByTestId('inspector-group-toggle-sourceMedia')).toBeNull();

    // Secondary categories + merged 类似项目 start collapsed with glanceable summaries
    expect(screen.getByTestId('inspector-group-toggle-notesAndText')).toHaveAttribute(
      'aria-expanded',
      'false',
    );
    expect(screen.getByTestId('inspector-group-toggle-specsAndParams')).toHaveAttribute(
      'aria-expanded',
      'false',
    );
    expect(screen.getByTestId('inspector-group-toggle-similar')).toHaveAttribute(
      'aria-expanded',
      'false',
    );
    expect(screen.queryByRole('textbox', { name: '素材备注' })).toBeNull();

    // Live similar count badge renders on the collapsed 类似项目 header
    await waitFor(() => {
      expect(screen.getByTestId('inspector-group-toggle-similar').textContent).toContain('1');
    });

    // Clicking 类似项目 expands merged similar grid inline
    fireEvent.click(screen.getByTestId('inspector-group-toggle-similar'));
    expect(screen.getByTestId('inspector-group-toggle-similar')).toHaveAttribute(
      'aria-expanded',
      'true',
    );
    expect(await screen.findByAltText('相似灵感图')).toBeInTheDocument();
  });

  it('persists expanded categories, category order, and inspectorOpen across restarts (including explicit all-collapsed state)', () => {
    const biliAsset = makeAsset({
      id: '80000000-0000-4000-8000-000000000021',
      mediaKind: 'webBookmark',
      title: 'B站 MV 参考',
      sourceURL: 'https://www.bilibili.com/video/BV1xx411c7mD',
      sourceDomain: 'bilibili.com',
      richMetadata: {
        socialPost: {
          platform: 'bilibili',
          authorName: 'UP主测试',
          authorHandle: '',
          bodyText: '',
          originalURL: 'https://www.bilibili.com/video/BV1xx411c7mD',
          hasVideo: true,
          mediaURLs: [],
          mediaThumbnailURLs: [],
          attachments: [
            {
              id: 'bili-0',
              kind: 'video',
              url: 'https://www.bilibili.com/video/BV1xx411c7mD',
            },
          ],
        },
      },
    });

    const { unmount } = render(<InspectorView pinnedAsset={biliAsset} />);

    // Conditional sourceMedia appears on video bookmarks, starts collapsed with platform badge
    const sourceToggle = screen.getByTestId('inspector-group-toggle-sourceMedia');
    expect(sourceToggle).toHaveAttribute('aria-expanded', 'false');
    expect(sourceToggle.textContent).toContain('Bilibili');

    // Expand sourceMedia and similar, collapse colorsAndTags
    fireEvent.click(sourceToggle);
    fireEvent.click(screen.getByTestId('inspector-group-toggle-similar'));
    fireEvent.click(screen.getByTestId('inspector-group-toggle-colorsAndTags'));

    // Verify localStorage persistence immediately reflects user choices
    expect(localStorage.getItem(INSPECTOR_EXPANDED_GROUPS_STORAGE_KEY)).toBeTruthy();
    const restoredExpanded = readStoredInspectorExpandedGroups();
    expect(restoredExpanded).toEqual(['overview', 'sourceMedia', 'similar']);

    // Reorder similar to top and verify order persists
    useCoordinatorStore.getState().moveInspectorGroupToTop('similar');
    expect(localStorage.getItem(INSPECTOR_GROUP_ORDER_STORAGE_KEY)).toBeTruthy();
    expect(readStoredInspectorGroupOrder()[0]).toBe('similar');

    // Toggle inspectorOpen and verify persistence
    useCoordinatorStore.getState().setInspectorOpen(false);
    expect(localStorage.getItem(INSPECTOR_OPEN_STORAGE_KEY)).toBe('0');
    expect(readStoredInspectorOpen()).toBe(false);
    useCoordinatorStore.getState().setInspectorOpen(true);
    expect(readStoredInspectorOpen()).toBe(true);

    // Simulate next app launch restoring persisted state from localStorage
    unmount();
    useCoordinatorStore.setState({
      inspectorOpen: readStoredInspectorOpen(),
      inspectorGroupOrder: readStoredInspectorGroupOrder(),
      inspectorExpandedGroups: readStoredInspectorExpandedGroups(),
    });
    render(<InspectorView pinnedAsset={biliAsset} />);

    expect(screen.getByTestId('inspector-group-toggle-sourceMedia')).toHaveAttribute(
      'aria-expanded',
      'true',
    );
    expect(screen.getByTestId('inspector-group-toggle-similar')).toHaveAttribute(
      'aria-expanded',
      'true',
    );
    expect(screen.getByTestId('inspector-group-toggle-colorsAndTags')).toHaveAttribute(
      'aria-expanded',
      'false',
    );

    // Explicit all-collapsed state [] is faithfully preserved rather than resetting to defaults
    useCoordinatorStore.getState().setAllInspectorGroupsExpanded(false);
    expect(readStoredInspectorExpandedGroups()).toEqual([]);
  });

  it('supports header context menu bulk expand/collapse/reset and flushes pending notes when collapsing notesAndText', async () => {
    const asset = makeAsset({
      id: '80000000-0000-4000-8000-000000000031',
      notes: '初始备注',
    });
    const updateSpy = vi.spyOn(mock, 'updateAssets');
    mock.seedAssets([asset]);
    useLibraryStore.setState({ assets: [asset], allAssets: [asset] });
    useCoordinatorStore.setState({ selectedAssetIds: [asset.id], lastSelectedAssetId: asset.id });

    render(<InspectorView />);

    // Expand notesAndText, edit notes, then immediately collapse -> must flush pending notes
    const notesToggle = screen.getByTestId('inspector-group-toggle-notesAndText');
    fireEvent.click(notesToggle);
    const textarea = screen.getByRole('textbox', { name: '素材备注' });
    fireEvent.change(textarea, { target: { value: '折叠前编辑的备注' } });
    fireEvent.click(notesToggle);

    await waitFor(() => {
      expect(updateSpy).toHaveBeenCalledWith(
        expect.objectContaining({
          assetIDs: [asset.id],
          notes: '折叠前编辑的备注',
        }),
      );
    });

    // Right-click a group header -> 展开全部分类 -> 恢复默认分类布局
    const notesHeader = document.querySelector('[data-inspector-group-header="notesAndText"]')!;
    fireEvent.contextMenu(notesHeader, { clientX: 140, clientY: 200 });
    fireEvent.click(await screen.findByRole('button', { name: '展开全部分类' }));
    expect(useCoordinatorStore.getState().inspectorExpandedGroups).toEqual(
      DEFAULT_INSPECTOR_GROUP_ORDER,
    );

    fireEvent.contextMenu(notesHeader, { clientX: 140, clientY: 200 });
    fireEvent.click(await screen.findByRole('button', { name: '恢复默认分类布局' }));
    expect(useCoordinatorStore.getState().inspectorExpandedGroups).toEqual(
      DEFAULT_INSPECTOR_EXPANDED_GROUPS,
    );
    expect(useCoordinatorStore.getState().inspectorGroupOrder).toEqual(
      DEFAULT_INSPECTOR_GROUP_ORDER,
    );
  });

  describe('Category Reorder Motion, Long-Press Pickup & Anti-Oscillation Hit-Testing', () => {
    it('samples WIN_SPRING_SNAPPY FLIP keyframes cleanly, computes symmetric neighbor parting, and prevents tall/short drag oscillation', () => {
      const keyframes = buildInspectorFlipKeyframes(120);
      expect(keyframes.length).toBeGreaterThanOrEqual(20);
      expect(keyframes[0]).toEqual({ transform: 'translate3d(0, 120px, 0)' });
      expect(keyframes[keyframes.length - 1]).toEqual({ transform: 'translate3d(0, 0px, 0)' });

      // Symmetric neighbor parting around index 2, decaying outward with stagger
      const aboveImmediate = computeInspectorRippleMetrics(1, 2, false);
      const aboveFar = computeInspectorRippleMetrics(0, 2, false);
      const self = computeInspectorRippleMetrics(2, 2, false);
      const belowImmediate = computeInspectorRippleMetrics(3, 2, false);
      expect(aboveImmediate.offsetY).toBeLessThan(0);
      expect(belowImmediate.offsetY).toBeCloseTo(-aboveImmediate.offsetY, 4);
      expect(Math.abs(aboveFar.offsetY)).toBeLessThan(Math.abs(aboveImmediate.offsetY));
      expect(aboveFar.delayMs).toBeGreaterThan(aboveImmediate.delayMs);
      expect(self).toEqual({ offsetY: 0, delayMs: 0 });
      expect(computeInspectorRippleMetrics(1, 2, true)).toEqual({ offsetY: 0, delayMs: 0 });

      // Edge auto-scroll velocity
      expect(computeInspectorAutoScrollDelta(10, 0, 500)).toBeLessThan(0);
      expect(computeInspectorAutoScrollDelta(490, 0, 500)).toBeGreaterThan(0);
      expect(computeInspectorAutoScrollDelta(250, 0, 500)).toBe(0);

      // Dragging short collapsed card (36px) downward past tall expanded card (220px):
      const beforeSlots: InspectorGroupLayoutSlot[] = [
        { id: 'notesAndText', top: 0, height: 36 },
        { id: 'colorsAndTags', top: 44, height: 220 },
        { id: 'specsAndParams', top: 272, height: 140 },
      ];
      const downSwap = resolveInspectorDragTarget({
        slots: beforeSlots,
        draggedGroupId: 'notesAndText',
        pointerX: 120,
        pointerYInList: 110,
        listLeft: 0,
        listWidth: 280,
        lastSwap: null,
        now: 1000,
      });
      expect(downSwap).toEqual({
        targetId: 'colorsAndTags',
        direction: 'down',
        resetLastSwap: false,
      });

      // After swapping, colorsAndTags moves to top [0..220] and notesAndText to [228..264].
      // Pointer is still at Y=110 (or moves down slightly to Y=114): MUST NOT ping-pong back up!
      const afterSlots: InspectorGroupLayoutSlot[] = [
        { id: 'colorsAndTags', top: 0, height: 220 },
        { id: 'notesAndText', top: 228, height: 36 },
        { id: 'specsAndParams', top: 272, height: 140 },
      ];
      const noBounce = resolveInspectorDragTarget({
        slots: afterSlots,
        draggedGroupId: 'notesAndText',
        pointerX: 120,
        pointerYInList: 112,
        listLeft: 0,
        listWidth: 280,
        lastSwap: {
          targetId: 'colorsAndTags',
          direction: 'down',
          pointerY: 110,
          at: 1000,
        },
        now: 1200,
      });
      expect(noBounce.targetId).toBeNull();

      // Deliberately pulling pointer back UP past hysteresis swaps cleanly back up
      const deliberateReverse = resolveInspectorDragTarget({
        slots: afterSlots,
        draggedGroupId: 'notesAndText',
        pointerX: 120,
        pointerYInList: 88,
        listLeft: 0,
        listWidth: 280,
        lastSwap: {
          targetId: 'colorsAndTags',
          direction: 'down',
          pointerY: 110,
          at: 1000,
        },
        now: 1200,
      });
      expect(deliberateReverse).toEqual({
        targetId: 'colorsAndTags',
        direction: 'up',
        resetLastSwap: false,
      });
    });

    it('activates long-press pickup, animates FLIP spring swaps, settles on drop, and suppresses stray toggle clicks', () => {
      vi.useFakeTimers();
      const origAnimate = Element.prototype.animate;
      const animateCalls: Array<{
        slotId: string | undefined;
        keyframes: Keyframe[];
        options: KeyframeAnimationOptions | undefined;
      }> = [];

      const mockHeights: Record<InspectorGroupId, number> = {
        overview: 240,
        versionHistory: 100,
        colorsAndTags: 180,
        sourceMedia: 120,
        notesAndText: 36,
        specsAndParams: 140,
        similar: 36,
      };

      const computeMockSlotTop = (slotEl: HTMLElement): number => {
        const listEl = slotEl.parentElement;
        if (!listEl) return 0;
        let y = 0;
        for (const child of Array.from(listEl.children)) {
          const id = (child as HTMLElement).dataset.inspectorGroupSlot as
            | InspectorGroupId
            | undefined;
          if (!id) continue;
          if (child === slotEl) return y;
          y += (mockHeights[id] ?? 40) + 8;
        }
        return y;
      };

      const rectSpy = vi
        .spyOn(HTMLElement.prototype, 'getBoundingClientRect')
        .mockImplementation(function (this: HTMLElement) {
          const slotId = this.dataset?.inspectorGroupSlot as InspectorGroupId | undefined;
          if (slotId) {
            const top = 100 + computeMockSlotTop(this);
            const height = mockHeights[slotId] ?? 40;
            return {
              x: 10,
              y: top,
              top,
              left: 10,
              right: 290,
              bottom: top + height,
              width: 280,
              height,
              toJSON: () => ({}),
            } as DOMRect;
          }
          if (this.querySelector?.('[data-inspector-group-slot]')) {
            return {
              x: 10,
              y: 100,
              top: 100,
              left: 10,
              right: 290,
              bottom: 800,
              width: 280,
              height: 700,
              toJSON: () => ({}),
            } as DOMRect;
          }
          return {
            x: 0,
            y: 0,
            top: 0,
            left: 0,
            right: 0,
            bottom: 0,
            width: 0,
            height: 0,
            toJSON: () => ({}),
          } as DOMRect;
        });

      Element.prototype.animate = vi.fn(function (
        this: Element,
        keyframes: Keyframe[] | PropertyIndexedKeyframes | null,
        options?: number | KeyframeAnimationOptions,
      ) {
        animateCalls.push({
          slotId: (this as HTMLElement).dataset?.inspectorGroupSlot,
          keyframes: Array.isArray(keyframes) ? keyframes : [],
          options: typeof options === 'object' ? options : undefined,
        });
        return {
          cancel: vi.fn(),
          onfinish: null,
          oncancel: null,
        } as unknown as Animation;
      });

      try {
        const asset = makeAsset({ id: '80000000-0000-4000-8000-000000000091' });
        render(<InspectorView pinnedAsset={asset} />);

        const specsHeader = document.querySelector(
          '[data-inspector-group-header="specsAndParams"]',
        ) as HTMLElement;
        const specsCard = document.querySelector(
          '[data-inspector-group="specsAndParams"]',
        ) as HTMLElement;
        const specsToggle = screen.getByTestId('inspector-group-toggle-specsAndParams');
        expect(specsToggle).toHaveAttribute('aria-expanded', 'false');

        // 1. Stationary pointerDown enters pressing feedback; after long-press delay, lifts into drag
        fireEvent.pointerDown(specsHeader, {
          button: 0,
          pointerId: 1,
          clientX: 120,
          clientY: 590,
        });
        expect(specsCard).toHaveAttribute('data-pressing', 'true');
        expect(document.querySelector('[data-inspector-drag-pill="true"]')).toBeNull();

        act(() => {
          vi.advanceTimersByTime(INSPECTOR_LONG_PRESS_MS + 10);
        });

        expect(specsCard).toHaveAttribute('data-dragging-self', 'true');
        expect(document.querySelector('[data-inspector-drop-indicator="true"]')).not.toBeNull();
        const pill = document.querySelector('[data-inspector-drag-pill="true"]') as HTMLElement;
        expect(pill).not.toBeNull();
        expect(pill).toHaveAttribute('data-leaving', 'false');

        // Neighboring cards part gently away from the dragged slot
        const notesCard = document.querySelector(
          '[data-inspector-group="notesAndText"]',
        ) as HTMLElement;
        expect(notesCard.style.transform).toContain('translate3d(0, -');

        // 2. Drag upward over notesAndText (slot top=436 -> viewport top=536, height=36)
        act(() => {
          window.dispatchEvent(
            new PointerEvent('pointermove', {
              pointerId: 1,
              clientX: 124,
              clientY: 545,
            }),
          );
        });

        // Order updated: specsAndParams moved before notesAndText
        const nextOrder = useCoordinatorStore.getState().inspectorGroupOrder;
        expect(nextOrder.indexOf('specsAndParams')).toBeLessThan(
          nextOrder.indexOf('notesAndText'),
        );

        // Floating pill moved via direct GPU transform
        expect(pill.style.transform).toBe('translate3d(136px, 557px, 0)');

        // WAAPI FLIP spring animations ran on both moved slots
        const flipSlots = animateCalls.map((c) => c.slotId);
        expect(flipSlots).toContain('specsAndParams');
        expect(flipSlots).toContain('notesAndText');
        const notesFlip = animateCalls.find((c) => c.slotId === 'notesAndText')!;
        expect(notesFlip.options?.duration).toBe(INSPECTOR_REORDER_SPRING_DURATION_MS);
        expect(String(notesFlip.keyframes[0]?.transform)).toContain('translate3d(0, -');
        expect(notesFlip.keyframes[notesFlip.keyframes.length - 1]).toEqual({
          transform: 'translate3d(0, 0px, 0)',
        });

        // 3. Release pointer: pill plays exit animation, card pulses settle ring, stray click suppressed
        act(() => {
          window.dispatchEvent(
            new PointerEvent('pointerup', {
              pointerId: 1,
              clientX: 124,
              clientY: 545,
            }),
          );
        });

        expect(specsCard).not.toHaveAttribute('data-dragging-self');
        expect(specsCard).toHaveAttribute('data-just-dropped', 'true');
        expect(document.querySelector('[data-inspector-drag-pill="true"]')).toHaveAttribute(
          'data-leaving',
          'true',
        );

        // Stray click right after drop must NOT expand the dragged section
        fireEvent.click(specsToggle);
        expect(specsToggle).toHaveAttribute('aria-expanded', 'false');

        // Pill unmounts cleanly after exit duration and settle ring clears after settle duration
        act(() => {
          vi.advanceTimersByTime(INSPECTOR_PILL_EXIT_MS + 10);
        });
        expect(document.querySelector('[data-inspector-drag-pill="true"]')).toBeNull();

        act(() => {
          vi.advanceTimersByTime(INSPECTOR_SETTLE_PULSE_MS);
        });
        expect(specsCard).not.toHaveAttribute('data-just-dropped');
      } finally {
        Element.prototype.animate = origAnimate;
        rectSpy.mockRestore();
        vi.useRealTimers();
      }
    });

    it('uses zero-displacement opacity settle under reduced motion and runs zero FLIP animations on asset switch', () => {
      const origAnimate = Element.prototype.animate;
      const animateCalls: Array<{
        slotId: string | undefined;
        keyframes: Keyframe[];
        options: KeyframeAnimationOptions | undefined;
      }> = [];

      const mockHeights: Record<InspectorGroupId, number> = {
        overview: 220,
        versionHistory: 100,
        colorsAndTags: 160,
        sourceMedia: 100,
        notesAndText: 36,
        specsAndParams: 120,
        similar: 36,
      };

      const rectSpy = vi
        .spyOn(HTMLElement.prototype, 'getBoundingClientRect')
        .mockImplementation(function (this: HTMLElement) {
          const slotId = this.dataset?.inspectorGroupSlot as InspectorGroupId | undefined;
          if (slotId) {
            const listEl = this.parentElement;
            let y = 0;
            if (listEl) {
              for (const child of Array.from(listEl.children)) {
                const id = (child as HTMLElement).dataset.inspectorGroupSlot as
                  | InspectorGroupId
                  | undefined;
                if (!id) continue;
                if (child === this) break;
                y += (mockHeights[id] ?? 40) + 8;
              }
            }
            const top = 80 + y;
            const height = mockHeights[slotId] ?? 40;
            return {
              x: 0,
              y: top,
              top,
              left: 0,
              right: 280,
              bottom: top + height,
              width: 280,
              height,
              toJSON: () => ({}),
            } as DOMRect;
          }
          if (this.querySelector?.('[data-inspector-group-slot]')) {
            return {
              x: 0,
              y: 80,
              top: 80,
              left: 0,
              right: 280,
              bottom: 780,
              width: 280,
              height: 700,
              toJSON: () => ({}),
            } as DOMRect;
          }
          return {
            x: 0,
            y: 0,
            top: 0,
            left: 0,
            right: 0,
            bottom: 0,
            width: 0,
            height: 0,
            toJSON: () => ({}),
          } as DOMRect;
        });

      Element.prototype.animate = vi.fn(function (
        this: Element,
        keyframes: Keyframe[] | PropertyIndexedKeyframes | null,
        options?: number | KeyframeAnimationOptions,
      ) {
        animateCalls.push({
          slotId: (this as HTMLElement).dataset?.inspectorGroupSlot,
          keyframes: Array.isArray(keyframes) ? keyframes : [],
          options: typeof options === 'object' ? options : undefined,
        });
        return {
          cancel: vi.fn(),
          onfinish: null,
          oncancel: null,
        } as unknown as Animation;
      });

      try {
        document.documentElement.dataset.animations = 'disabled';
        const assetA = makeAsset({ id: '80000000-0000-4000-8000-000000000092', title: '素材 A' });
        const assetB = makeAsset({ id: '80000000-0000-4000-8000-000000000093', title: '素材 B' });

        const { rerender } = render(<InspectorView pinnedAsset={assetA} />);

        // Reorder via store under reduced motion -> pure opacity settle, ZERO translate3d displacement
        act(() => {
          useCoordinatorStore.getState().moveInspectorGroupToTop('colorsAndTags');
        });

        expect(animateCalls.length).toBeGreaterThan(0);
        for (const call of animateCalls) {
          expect(call.options?.duration).toBe(INSPECTOR_REORDER_REDUCED_DURATION_MS);
          expect(call.keyframes.every((kf) => kf.transform === undefined)).toBe(true);
          expect(call.keyframes[0]).toEqual({ opacity: 0.78 });
          expect(call.keyframes[1]).toEqual({ opacity: 1 });
        }

        // Switching to Asset B (even with different conditional groups) triggers ZERO reorder animation
        animateCalls.length = 0;
        delete document.documentElement.dataset.animations;
        rerender(<InspectorView pinnedAsset={assetB} />);
        expect(animateCalls).toHaveLength(0);
      } finally {
        delete document.documentElement.dataset.animations;
        Element.prototype.animate = origAnimate;
        rectSpy.mockRestore();
      }
    });
  });
});
