import { act, fireEvent, render, screen } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { SidebarView } from '../features/sidebar/SidebarView';
import {
  SIDEBAR_SECTION_DRAG_THRESHOLD_PX,
  SIDEBAR_SECTION_LONG_PRESS_MS,
} from '../features/sidebar/useSidebarSectionReorder';
import {
  INSPECTOR_PILL_EXIT_MS,
  INSPECTOR_REORDER_REDUCED_DURATION_MS,
  INSPECTOR_REORDER_SPRING_DURATION_MS,
  INSPECTOR_SETTLE_PULSE_MS,
} from '../features/inspector/inspectorGroupReorderMotion';
import {
  DEFAULT_SIDEBAR_SECTION_ORDER,
  SIDEBAR_SECTION_ORDER_STORAGE_KEY,
  isSidebarSectionOrderCustomized,
  normalizeSidebarSectionOrder,
  readStoredSidebarSectionOrder,
  type SidebarSectionId,
  useCoordinatorStore,
  useLibraryStore,
  useMoodboardStore,
} from '../stores';
import { createDefaultFilterCriteria } from '../types/domain';

function makeRect(top: number, height: number, left = 8, width = 216): DOMRect {
  return {
    left,
    top,
    width,
    height,
    right: left + width,
    bottom: top + height,
    x: left,
    y: top,
    toJSON: () => ({}),
  };
}

function getRenderedExpandedSectionIds(): SidebarSectionId[] {
  return Array.from(document.querySelectorAll<HTMLElement>('[data-sidebar-section-id]')).map(
    (el) => el.dataset.sidebarSectionId as SidebarSectionId,
  );
}

function getRenderedCollapsedSectionIds(): SidebarSectionId[] {
  return Array.from(document.querySelectorAll<HTMLElement>('[data-collapsed-section-id]')).map(
    (el) => el.dataset.collapsedSectionId as SidebarSectionId,
  );
}

function mockSectionRects(heights: Partial<Record<SidebarSectionId, number>> = {}) {
  const defaultHeight = 140;
  let cursorTop = 90;
  const ids = getRenderedExpandedSectionIds();
  const rectMap = new Map<SidebarSectionId, DOMRect>();
  for (const id of ids) {
    const h = heights[id] ?? defaultHeight;
    const rect = makeRect(cursorTop, h);
    rectMap.set(id, rect);
    const slotEl = document.querySelector<HTMLElement>(`[data-sidebar-section-id="${id}"]`);
    if (slotEl) {
      vi.spyOn(slotEl, 'getBoundingClientRect').mockReturnValue(rect);
    }
    const headerEl = document.querySelector<HTMLElement>(`[data-sidebar-section-header="${id}"]`);
    if (headerEl) {
      vi.spyOn(headerEl, 'getBoundingClientRect').mockReturnValue(makeRect(cursorTop, 28));
    }
    cursorTop += h + 12;
  }
  return rectMap;
}

describe('Windows Sidebar Major Sections Drag & Long-Press Reorder Animations', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    localStorage.clear();
    document.body.style.cursor = '';
    document.body.style.userSelect = '';
    document.documentElement.removeAttribute('data-animations');

    mock = new InMemoryMockTransport(true);
    setTransport(mock);

    useCoordinatorStore.setState({
      sidebarCollapsed: false,
      sidebarSectionOrder: [...DEFAULT_SIDEBAR_SECTION_ORDER],
      surfaceState: {
        buildNumber: 26200,
        backdrop: 'mica',
        isDark: false,
        transparencyEnabled: true,
        animationsEnabled: true,
        snapLayoutsSupported: true,
        systemAccentHex: null,
      },
      destination: { type: 'allItems' },
      activeMoodboardId: null,
      toasts: [],
    });

    useLibraryStore.setState({
      assets: [],
      allAssets: [],
      folders: [
        {
          id: 'F-1',
          name: '平面海报',
          parentID: null,
          colorHex: '#2A60E0',
          customSymbol: null,
          sortOrder: 0,
          assetCount: 4,
          createdAt: 1_700_000_000,
          updatedAt: 1_700_000_000,
        },
        {
          id: 'F-2',
          name: '三维参考',
          parentID: null,
          colorHex: null,
          customSymbol: null,
          sortOrder: 1,
          assetCount: 2,
          createdAt: 1_700_000_000,
          updatedAt: 1_700_000_000,
        },
      ],
      smartFolders: [
        {
          id: 'SF-1',
          name: '高分精选',
          colorHex: '#2A60E0',
          sortOrder: 0,
          createdAt: 1_700_000_000,
          updatedAt: 1_700_000_000,
          rule: {
            matchMode: 'all',
            tags: [],
            descriptionQuery: '',
            colorHexes: [],
            colorTolerance: 18,
            mediaKinds: [],
            minRating: 4,
          },
        },
      ],
      tagCounts: [
        { name: '光影', count: 8 },
        { name: '构图', count: 5 },
      ],
      inboxCount: 2,
      criteria: createDefaultFilterCriteria(),
      loading: false,
      bootstrapped: true,
      error: null,
    });

    useMoodboardStore.setState({
      boards: [
        {
          id: 'B-1',
          title: '秋季情绪板',
          subtitle: '',
          itemCount: 3,
          previewAssetIDs: [],
          paletteHexes: [],
          pinnedOffline: false,
          updatedAt: 1_700_000_000,
        },
      ],
      activeBoard: null,
    });
  });

  afterEach(() => {
    vi.useRealTimers();
    vi.restoreAllMocks();
  });

  it('normalizes, reorders, resets, and persists sidebar section order across restarts', () => {
    expect(
      normalizeSidebarSectionOrder(['folders', 'invalid', 'folders', 'tags']),
    ).toEqual(['folders', 'tags', 'library', 'exploration', 'smartFolders']);

    expect(isSidebarSectionOrderCustomized(DEFAULT_SIDEBAR_SECTION_ORDER)).toBe(false);

    useCoordinatorStore.getState().moveSidebarSection('folders', 'library');
    expect(useCoordinatorStore.getState().sidebarSectionOrder).toEqual([
      'folders',
      'library',
      'exploration',
      'smartFolders',
      'tags',
    ]);
    expect(isSidebarSectionOrderCustomized(useCoordinatorStore.getState().sidebarSectionOrder)).toBe(
      true,
    );
    expect(localStorage.getItem(SIDEBAR_SECTION_ORDER_STORAGE_KEY)).toBeTruthy();
    expect(readStoredSidebarSectionOrder()).toEqual([
      'folders',
      'library',
      'exploration',
      'smartFolders',
      'tags',
    ]);

    useCoordinatorStore.getState().moveSidebarSectionToBottom('folders');
    expect(useCoordinatorStore.getState().sidebarSectionOrder[4]).toBe('folders');

    useCoordinatorStore.getState().moveSidebarSectionToTop('tags');
    expect(useCoordinatorStore.getState().sidebarSectionOrder[0]).toBe('tags');

    useCoordinatorStore.getState().resetSidebarSectionOrder();
    expect(useCoordinatorStore.getState().sidebarSectionOrder).toEqual(
      DEFAULT_SIDEBAR_SECTION_ORDER,
    );
    expect(readStoredSidebarSectionOrder()).toEqual(DEFAULT_SIDEBAR_SECTION_ORDER);
  });

  it('activates immediately when dragged past 6px threshold (matching Inspector), while quick clicks still toggle Tags and header action buttons never start drag', () => {
    vi.useFakeTimers();
    render(<SidebarView />);

    const initialOrder = getRenderedExpandedSectionIds();
    expect(initialOrder).toEqual(['library', 'exploration', 'smartFolders', 'folders', 'tags']);

    const rects = mockSectionRects();
    const libraryHeader = document.querySelector<HTMLElement>(
      '[data-sidebar-section-header="library"]',
    )!;
    const librarySlot = document.querySelector<HTMLElement>('[data-sidebar-section-id="library"]')!;
    const libraryRect = rects.get('library')!;
    const explorationRect = rects.get('exploration')!;

    // 1. Pressing enters tactile pressing state; dragging >= 6px immediately lifts & reorders (never cancels!)
    fireEvent.pointerDown(libraryHeader, {
      button: 0,
      buttons: 1,
      pointerId: 1,
      clientX: 60,
      clientY: libraryRect.top + 12,
    });
    expect(librarySlot).toHaveAttribute('data-section-pressing', 'true');
    expect(screen.queryByTestId('sidebar-section-drag-ghost')).toBeNull();

    // Small jitter < 6px stays in pressing state
    fireEvent.pointerMove(window, {
      pointerId: 1,
      buttons: 1,
      clientX: 60,
      clientY: libraryRect.top + 12 + SIDEBAR_SECTION_DRAG_THRESHOLD_PX - 2,
    });
    expect(screen.queryByTestId('sidebar-section-drag-ghost')).toBeNull();

    // Dragging past 6px into Exploration activates drag immediately and reorders live
    fireEvent.pointerMove(window, {
      pointerId: 1,
      buttons: 1,
      clientX: 64,
      clientY: explorationRect.top + 70,
    });
    expect(librarySlot).toHaveAttribute('data-section-pressing', 'false');
    expect(librarySlot).toHaveAttribute('data-section-dragging', 'true');
    expect(screen.getByTestId('sidebar-section-drag-ghost')).toBeInTheDocument();
    expect(document.querySelector('[data-sidebar-drop-indicator="true"]')).not.toBeNull();
    expect(getRenderedExpandedSectionIds().slice(0, 2)).toEqual(['exploration', 'library']);

    fireEvent.pointerUp(window, { pointerId: 1, clientX: 64, clientY: explorationRect.top + 70 });

    // Restore order for remaining checks
    act(() => {
      useCoordinatorStore.getState().resetSidebarSectionOrder();
      vi.advanceTimersByTime(INSPECTOR_SETTLE_PULSE_MS + 20);
    });

    // 2. Quick click on Tags header toggles tagsExpanded without activating reorder
    const tagsToggleBtn = screen.getByRole('button', { name: /^标签/ });
    expect(tagsToggleBtn).toHaveAttribute('aria-expanded', 'true');
    fireEvent.pointerDown(tagsToggleBtn, {
      button: 0,
      buttons: 1,
      pointerId: 2,
      clientX: 40,
      clientY: 700,
    });
    act(() => {
      vi.advanceTimersByTime(80);
    });
    fireEvent.pointerUp(window, { pointerId: 2, clientX: 40, clientY: 700 });
    fireEvent.click(tagsToggleBtn);
    expect(tagsToggleBtn).toHaveAttribute('aria-expanded', 'false');
    expect(getRenderedExpandedSectionIds()).toEqual(initialOrder);

    // 3. Pressing a header action button (data-section-drag-ignore) never arms press or drag
    const foldersRect = rects.get('folders')!;
    const foldersSlot = document.querySelector<HTMLElement>('[data-sidebar-section-id="folders"]')!;
    const createFolderBtn = screen.getByRole('button', { name: '新建文件夹' });
    fireEvent.pointerDown(createFolderBtn, {
      button: 0,
      buttons: 1,
      pointerId: 3,
      clientX: 200,
      clientY: foldersRect.top + 12,
    });
    expect(foldersSlot).toHaveAttribute('data-section-pressing', 'false');
    act(() => {
      vi.advanceTimersByTime(SIDEBAR_SECTION_LONG_PRESS_MS + 60);
    });
    expect(screen.queryByTestId('sidebar-section-drag-ghost')).toBeNull();
    fireEvent.pointerUp(window, { pointerId: 3, clientX: 200, clientY: foldersRect.top + 12 });
  });

  it('activates after 260ms long press, renders Inspector-style drop indicator, neighbor ripple, direct-GPU Acrylic pill, WAAPI FLIP spring, survives buttons:0/contextmenu, and settles cleanly', () => {
    vi.useFakeTimers();
    render(<SidebarView />);

    const animateCalls: Array<{
      sectionId: string | undefined;
      keyframes: Keyframe[];
      options: KeyframeAnimationOptions | undefined;
    }> = [];

    const mockHeights: Record<SidebarSectionId, number> = {
      library: 180,
      exploration: 140,
      smartFolders: 90,
      folders: 160,
      tags: 110,
    };

    const computeDynamicSlotTop = (slotEl: HTMLElement): number => {
      const listEl = slotEl.parentElement;
      if (!listEl) return 0;
      let y = 0;
      for (const child of Array.from(listEl.children)) {
        const id = (child as HTMLElement).dataset.sidebarSectionId as SidebarSectionId | undefined;
        if (!id) continue;
        if (child === slotEl) return y;
        y += (mockHeights[id] ?? 120) + 12;
      }
      return y;
    };

    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (
      this: HTMLElement,
    ) {
      const id = this.dataset?.sidebarSectionId as SidebarSectionId | undefined;
      if (id) {
        const top = 90 + computeDynamicSlotTop(this);
        return makeRect(top, mockHeights[id] ?? 120);
      }
      if (this.querySelector?.('[data-sidebar-section-id]')) {
        return makeRect(90, 740);
      }
      return makeRect(0, 0, 0, 0);
    });

    for (const el of document.querySelectorAll<HTMLElement>('[data-sidebar-section-id]')) {
      el.animate = vi.fn(function (
        this: Element,
        keyframes: Keyframe[] | PropertyIndexedKeyframes | null,
        options?: number | KeyframeAnimationOptions,
      ) {
        animateCalls.push({
          sectionId: (this as HTMLElement).dataset?.sidebarSectionId,
          keyframes: Array.isArray(keyframes) ? keyframes : [],
          options: typeof options === 'object' ? options : undefined,
        });
        return {
          cancel: vi.fn(),
          onfinish: null,
          oncancel: null,
        } as unknown as Animation;
      });
    }

    const foldersHeader = document.querySelector<HTMLElement>(
      '[data-sidebar-section-header="folders"]',
    )!;
    const foldersSlot = document.querySelector<HTMLElement>('[data-sidebar-section-id="folders"]')!;
    const foldersCard = foldersSlot.querySelector<HTMLElement>('section')!;
    const smartFoldersCard = document.querySelector<HTMLElement>(
      '[data-sidebar-section-id="smartFolders"] section',
    )!;
    const tagsCard = document.querySelector<HTMLElement>(
      '[data-sidebar-section-id="tags"] section',
    )!;

    // Initial folders top: 90 + (180+12) + (140+12) + (90+12) = 536
    // Initial exploration top: 90 + (180+12) = 282
    fireEvent.pointerDown(foldersHeader, {
      button: 0,
      buttons: 1,
      pointerId: 10,
      clientX: 80,
      clientY: 550,
    });

    expect(foldersSlot).toHaveAttribute('data-section-pressing', 'true');
    expect(foldersCard).toHaveAttribute('data-pressing', 'true');
    expect(foldersSlot).toHaveAttribute('data-section-dragging', 'false');
    expect(screen.queryByTestId('sidebar-section-drag-ghost')).toBeNull();

    // Advance full long-press delay -> lifts section!
    act(() => {
      vi.advanceTimersByTime(SIDEBAR_SECTION_LONG_PRESS_MS);
    });

    expect(foldersSlot).toHaveAttribute('data-section-pressing', 'false');
    expect(foldersSlot).toHaveAttribute('data-section-dragging', 'true');
    expect(foldersCard).toHaveAttribute('data-dragging-self', 'true');
    // Must NEVER apply pointer-events-none on dragged section while child holds pointer capture
    expect(foldersCard.className).not.toContain('pointer-events-none');
    expect(document.body.style.cursor).toBe('grabbing');
    expect(document.querySelector('[data-sidebar-drop-indicator="true"]')).not.toBeNull();

    // Neighbor sections part outward symmetrically around dragged slot
    expect(smartFoldersCard.style.transform).toContain('translate3d(0, -');
    expect(tagsCard.style.transform).toContain('translate3d(0, 3.5px, 0)');

    const pill = screen.getByTestId('sidebar-section-drag-ghost');
    expect(pill).toBeInTheDocument();
    expect(pill).toHaveAttribute('data-sidebar-drag-pill', 'true');
    expect(pill).toHaveAttribute('data-leaving', 'false');
    expect(pill.textContent).toContain('文件夹');
    expect(pill.textContent).toContain('2 项');
    expect(pill.querySelector('.win-inspector-drag-pill.win-acrylic')).not.toBeNull();

    // Touch/pen press-and-hold OS contextmenu during active drag must be suppressed, NOT cancel drag
    const ctxEvent = new MouseEvent('contextmenu', { bubbles: true, cancelable: true });
    window.dispatchEvent(ctxEvent);
    expect(ctxEvent.defaultPrevented).toBe(true);
    expect(foldersSlot).toHaveAttribute('data-section-dragging', 'true');

    // Drag upward into Exploration section (even if WebView2/touch reports buttons: 0) -> live reorder!
    fireEvent.pointerMove(window, {
      pointerId: 10,
      buttons: 0,
      clientX: 84,
      clientY: 320,
    });

    // Floating pill moved via direct GPU transform (x+12, y+12)
    expect(pill.style.transform).toBe('translate3d(96px, 332px, 0)');

    expect(getRenderedExpandedSectionIds()).toEqual([
      'library',
      'folders',
      'exploration',
      'smartFolders',
      'tags',
    ]);
    expect(readStoredSidebarSectionOrder()).toEqual([
      'library',
      'folders',
      'exploration',
      'smartFolders',
      'tags',
    ]);

    // WAAPI WIN_SPRING_SNAPPY FLIP animations ran on the shifted slots
    const flipIds = animateCalls.map((c) => c.sectionId);
    expect(flipIds).toContain('folders');
    expect(flipIds).toContain('exploration');
    const explorationFlip = animateCalls.find((c) => c.sectionId === 'exploration')!;
    expect(explorationFlip.options?.duration).toBe(INSPECTOR_REORDER_SPRING_DURATION_MS);
    expect(String(explorationFlip.keyframes[0]?.transform)).toContain('translate3d(0, -');
    expect(explorationFlip.keyframes[explorationFlip.keyframes.length - 1]).toEqual({
      transform: 'translate3d(0, 0px, 0)',
    });

    // Release pointer -> pill plays exit animation, drop-settle pulse triggers, neighbors glide back, cursor restores
    fireEvent.pointerUp(window, {
      pointerId: 10,
      clientX: 84,
      clientY: 320,
    });

    expect(document.body.style.cursor).toBe('');
    expect(foldersSlot).toHaveAttribute('data-section-dragging', 'false');
    expect(foldersSlot).toHaveAttribute('data-section-dropped', 'true');
    expect(foldersCard).toHaveAttribute('data-just-dropped', 'true');
    expect(document.querySelector('[data-sidebar-drop-indicator="true"]')).toBeNull();
    expect(smartFoldersCard.style.transform).toBe('');
    expect(screen.getByTestId('sidebar-section-drag-ghost')).toHaveAttribute(
      'data-leaving',
      'true',
    );

    // Pill exits cleanly after exit duration; drop-settle clears after settle duration
    act(() => {
      vi.advanceTimersByTime(INSPECTOR_PILL_EXIT_MS + 10);
    });
    expect(screen.queryByTestId('sidebar-section-drag-ghost')).toBeNull();

    act(() => {
      vi.advanceTimersByTime(INSPECTOR_SETTLE_PULSE_MS);
    });
    expect(foldersSlot).toHaveAttribute('data-section-dropped', 'false');
    expect(foldersCard).not.toHaveAttribute('data-just-dropped');
  });

  it('triggers WAAPI FLIP animation on moved sections when layout tops shift via context menu', () => {
    render(<SidebarView />);

    const animateSpy = vi.fn(() => ({
      cancel: vi.fn(),
      onfinish: null,
      oncancel: null,
    })) as unknown as HTMLElement['animate'];

    const libraryEl = document.querySelector<HTMLElement>('[data-sidebar-section-id="library"]')!;
    const foldersEl = document.querySelector<HTMLElement>('[data-sidebar-section-id="folders"]')!;
    libraryEl.animate = animateSpy;
    foldersEl.animate = animateSpy;

    let foldersCalls = 0;
    vi.spyOn(foldersEl, 'getBoundingClientRect').mockImplementation(() => {
      foldersCalls += 1;
      return foldersCalls === 1 ? makeRect(360, 160) : makeRect(0, 160);
    });
    let libraryCalls = 0;
    vi.spyOn(libraryEl, 'getBoundingClientRect').mockImplementation(() => {
      libraryCalls += 1;
      return libraryCalls === 1 ? makeRect(0, 160) : makeRect(180, 160);
    });

    const foldersHeader = document.querySelector<HTMLElement>(
      '[data-sidebar-section-header="folders"]',
    )!;
    fireEvent.contextMenu(foldersHeader, { clientX: 80, clientY: 400 });
    fireEvent.click(screen.getByRole('menuitem', { name: '移到最顶部' }));

    expect(getRenderedExpandedSectionIds()[0]).toBe('folders');
    expect(animateSpy).toHaveBeenCalled();
  });

  it('prevents tall-vs-short ping-pong oscillation immediately after swap and allows deliberate reversal', () => {
    vi.useFakeTimers();
    render(<SidebarView />);

    // Short library (80px) above tall exploration (320px)
    const initialRects = mockSectionRects({
      library: 80,
      exploration: 320,
      smartFolders: 80,
      folders: 120,
      tags: 100,
    });
    const libraryHeader = document.querySelector<HTMLElement>(
      '[data-sidebar-section-header="library"]',
    )!;
    const libRect = initialRects.get('library')!;
    const expRect = initialRects.get('exploration')!;

    fireEvent.pointerDown(libraryHeader, {
      button: 0,
      buttons: 1,
      pointerId: 55,
      clientX: 70,
      clientY: libRect.top + 12,
    });
    act(() => {
      vi.advanceTimersByTime(SIDEBAR_SECTION_LONG_PRESS_MS);
    });

    // Cross into top of tall exploration -> swaps library below exploration
    const swapY = expRect.top + 58;
    fireEvent.pointerMove(window, {
      pointerId: 55,
      buttons: 1,
      clientX: 70,
      clientY: swapY,
    });
    expect(getRenderedExpandedSectionIds().slice(0, 2)).toEqual(['exploration', 'library']);

    // Re-mock post-swap DOM rects: exploration is now top (90..410), library is below (422..502)
    mockSectionRects({
      exploration: 320,
      library: 80,
      smartFolders: 80,
      folders: 120,
      tags: 100,
    });

    // Pointer stays near swapY (inside tall exploration) 40ms later -> MUST NOT ping-pong back!
    act(() => {
      vi.advanceTimersByTime(40);
    });
    fireEvent.pointerMove(window, {
      pointerId: 55,
      buttons: 1,
      clientX: 70,
      clientY: swapY - 4,
    });
    expect(getRenderedExpandedSectionIds().slice(0, 2)).toEqual(['exploration', 'library']);

    // Deliberate upward drag past cooldown + reverse hysteresis -> swaps cleanly back above exploration
    act(() => {
      vi.advanceTimersByTime(220);
    });
    fireEvent.pointerMove(window, {
      pointerId: 55,
      buttons: 1,
      clientX: 70,
      clientY: swapY - 30,
    });
    expect(getRenderedExpandedSectionIds().slice(0, 2)).toEqual(['library', 'exploration']);

    fireEvent.pointerUp(window, { pointerId: 55, clientX: 70, clientY: swapY - 30 });
  });

  it('cancels active drag on Escape and restores the exact pre-drag order', () => {
    vi.useFakeTimers();
    render(<SidebarView />);

    const rects = mockSectionRects();
    const tagsHeader = document.querySelector<HTMLElement>('[data-sidebar-section-header="tags"]')!;
    const tagsRect = rects.get('tags')!;
    const libraryRect = rects.get('library')!;

    fireEvent.pointerDown(tagsHeader, {
      button: 0,
      buttons: 1,
      pointerId: 21,
      clientX: 70,
      clientY: tagsRect.top + 12,
    });
    act(() => {
      vi.advanceTimersByTime(SIDEBAR_SECTION_LONG_PRESS_MS);
    });

    // Live swap Tags to top
    fireEvent.pointerMove(window, {
      pointerId: 21,
      buttons: 1,
      clientX: 70,
      clientY: libraryRect.top + 20,
    });
    expect(getRenderedExpandedSectionIds()[0]).toBe('tags');

    // Press Escape -> rolls back to exact default order and closes pill
    fireEvent.keyDown(window, { key: 'Escape' });
    expect(getRenderedExpandedSectionIds()).toEqual(DEFAULT_SIDEBAR_SECTION_ORDER);
    expect(readStoredSidebarSectionOrder()).toEqual(DEFAULT_SIDEBAR_SECTION_ORDER);
    expect(document.body.style.cursor).toBe('');
  });

  it('suppresses trailing toggle click on Tags header immediately after a drag', () => {
    vi.useFakeTimers();
    render(<SidebarView />);

    const rects = mockSectionRects();
    const tagsToggleBtn = screen.getByRole('button', { name: /^标签/ });
    const tagsRect = rects.get('tags')!;
    expect(tagsToggleBtn).toHaveAttribute('aria-expanded', 'true');

    fireEvent.pointerDown(tagsToggleBtn, {
      button: 0,
      buttons: 1,
      pointerId: 33,
      clientX: 50,
      clientY: tagsRect.top + 12,
    });
    act(() => {
      vi.advanceTimersByTime(SIDEBAR_SECTION_LONG_PRESS_MS);
    });
    fireEvent.pointerUp(window, { pointerId: 33, clientX: 50, clientY: tagsRect.top + 12 });
    // Trailing browser click after mouseup must NOT collapse Tags
    fireEvent.click(tagsToggleBtn);
    expect(tagsToggleBtn).toHaveAttribute('aria-expanded', 'true');
  });

  it('synchronizes custom section order to the collapsed 76px icon rail and supports context-menu reset', () => {
    useCoordinatorStore
      .getState()
      .setSidebarSectionOrder(['folders', 'tags', 'library', 'smartFolders', 'exploration']);

    const { rerender } = render(<SidebarView />);
    expect(getRenderedExpandedSectionIds()).toEqual([
      'folders',
      'tags',
      'library',
      'smartFolders',
      'exploration',
    ]);

    // Collapse sidebar -> icon rail follows exact custom section order
    act(() => {
      useCoordinatorStore.getState().setSidebarCollapsed(true);
    });
    rerender(<SidebarView />);
    expect(getRenderedCollapsedSectionIds()).toEqual([
      'folders',
      'tags',
      'library',
      'smartFolders',
      'exploration',
    ]);

    // Expand again and reset via header context menu
    act(() => {
      useCoordinatorStore.getState().setSidebarCollapsed(false);
    });
    rerender(<SidebarView />);

    const foldersHeader = document.querySelector<HTMLElement>(
      '[data-sidebar-section-header="folders"]',
    )!;
    fireEvent.contextMenu(foldersHeader, { clientX: 80, clientY: 120 });

    const resetItem = screen.getByRole('menuitem', { name: '恢复默认顺序' });
    fireEvent.click(resetItem);

    expect(getRenderedExpandedSectionIds()).toEqual(DEFAULT_SIDEBAR_SECTION_ORDER);
    expect(
      useCoordinatorStore
        .getState()
        .toasts.some((t) => t.message === '侧边栏分类已恢复默认顺序'),
    ).toBe(true);
  });

  it('respects Windows animationsDisabled (reduced motion): zero neighbor ripple, zero settle pulse, and pure opacity FLIP settle', () => {
    vi.useFakeTimers();
    useCoordinatorStore.setState({
      surfaceState: {
        buildNumber: 26200,
        backdrop: 'solidFallback',
        isDark: false,
        transparencyEnabled: false,
        animationsEnabled: false,
        snapLayoutsSupported: true,
        systemAccentHex: null,
      },
    });
    render(<SidebarView />);

    const animateCalls: Array<{
      keyframes: Keyframe[];
      options: KeyframeAnimationOptions | undefined;
    }> = [];
    const mockHeights: Record<SidebarSectionId, number> = {
      library: 140,
      exploration: 140,
      smartFolders: 140,
      folders: 140,
      tags: 140,
    };

    vi.spyOn(HTMLElement.prototype, 'getBoundingClientRect').mockImplementation(function (
      this: HTMLElement,
    ) {
      const id = this.dataset?.sidebarSectionId as SidebarSectionId | undefined;
      if (id) {
        const listEl = this.parentElement;
        let y = 0;
        if (listEl) {
          for (const child of Array.from(listEl.children)) {
            const cid = (child as HTMLElement).dataset.sidebarSectionId as
              | SidebarSectionId
              | undefined;
            if (!cid) continue;
            if (child === this) break;
            y += (mockHeights[cid] ?? 140) + 12;
          }
        }
        return makeRect(90 + y, mockHeights[id] ?? 140);
      }
      if (this.querySelector?.('[data-sidebar-section-id]')) {
        return makeRect(90, 760);
      }
      return makeRect(0, 0, 0, 0);
    });

    for (const el of document.querySelectorAll<HTMLElement>('[data-sidebar-section-id]')) {
      el.animate = vi.fn((keyframes, options) => {
        animateCalls.push({
          keyframes: Array.isArray(keyframes) ? keyframes : [],
          options: typeof options === 'object' ? options : undefined,
        });
        return { cancel: vi.fn(), onfinish: null, oncancel: null } as unknown as Animation;
      });
    }

    const explorationHeader = document.querySelector<HTMLElement>(
      '[data-sidebar-section-header="exploration"]',
    )!;
    const libraryCard = document.querySelector<HTMLElement>(
      '[data-sidebar-section-id="library"] section',
    )!;

    // exploration starts at y = 90 + 140 + 12 = 242; library is 90..230
    fireEvent.pointerDown(explorationHeader, {
      button: 0,
      buttons: 1,
      pointerId: 44,
      clientX: 80,
      clientY: 254,
    });
    act(() => {
      vi.advanceTimersByTime(SIDEBAR_SECTION_LONG_PRESS_MS);
    });

    // Under reduced motion, neighbors have zero outward ripple displacement
    expect(libraryCard.style.transform).toBe('');

    fireEvent.pointerMove(window, {
      pointerId: 44,
      buttons: 1,
      clientX: 110,
      clientY: 110,
    });

    expect(getRenderedExpandedSectionIds()[0]).toBe('exploration');
    expect(animateCalls.length).toBeGreaterThan(0);
    for (const call of animateCalls) {
      expect(call.options?.duration).toBe(INSPECTOR_REORDER_REDUCED_DURATION_MS);
      expect(call.keyframes.every((kf) => kf.transform === undefined)).toBe(true);
      expect(call.keyframes[0]).toEqual({ opacity: 0.78 });
      expect(call.keyframes[1]).toEqual({ opacity: 1 });
    }

    fireEvent.pointerUp(window, { pointerId: 44, clientX: 110, clientY: 110 });
    const explorationSlot = document.querySelector<HTMLElement>(
      '[data-sidebar-section-id="exploration"]',
    )!;
    expect(explorationSlot).toHaveAttribute('data-section-dropped', 'false');
  });
});
