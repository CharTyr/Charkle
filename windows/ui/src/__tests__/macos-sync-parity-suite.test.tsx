import { act, fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import {
  HOVER_TIMINGS,
  HoverCard,
  HoverCardCoordinator,
  HoverPreviewCoordinator,
  PointerVelocityTracker,
  Tooltip,
} from '../design-system';
import { WorkspaceStatusBar } from '../features/chrome/WorkspaceStatusBar';
import { AssetCard } from '../features/gallery/AssetCard';
import { GalleryFilmstripView } from '../features/gallery/GalleryFilmstripView';
import { GalleryView } from '../features/gallery/GalleryView';
import { InspectorView } from '../features/inspector/InspectorView';
import { JumpAnywhereModal } from '../features/jump/JumpAnywhereModal';
import { MoodboardStudioView } from '../features/moodboard/MoodboardStudioView';
import { SidebarView } from '../features/sidebar/SidebarView';
import {
  DEFAULT_INSPECTOR_EXPANDED_GROUPS,
  DEFAULT_INSPECTOR_GROUP_ORDER,
  DEFAULT_INSPECTOR_HIDDEN_GROUPS,
  INSPECTOR_HIDDEN_GROUPS_STORAGE_KEY,
  readStoredInspectorHiddenGroups,
  useCoordinatorStore,
  useLibraryStore,
  useMoodboardStore,
  useSyncAIStore,
} from '../stores';
import { createDefaultFilterCriteria, type AssetRecord, type TagCount } from '../types/domain';
import { findTagMatchHighlight, fuzzyMatchScore } from '../utils/pinyinSearch';
import {
  commitAutocompleteTags,
  computeBatchTagContext,
  parseTagDraftInput,
  suggestTags,
  tabCompleteTagDraft,
} from '../utils/tagAutocomplete';

function makeAsset(overrides: Partial<AssetRecord> = {}): AssetRecord {
  return {
    id: overrides.id ?? '91000000-0000-4000-8000-000000000001',
    contentHash: overrides.contentHash ?? 'hash-sync-1',
    mediaKind: overrides.mediaKind ?? 'image',
    mimeType: overrides.mimeType ?? 'image/png',
    title: overrides.title ?? '极简建筑光影',
    fileName: overrides.fileName ?? 'arch-light.png',
    notes: overrides.notes ?? '',
    rating: overrides.rating ?? 4,
    folderID: overrides.folderID ?? null,
    tags: overrides.tags ?? ['光影'],
    suggestedTags: overrides.suggestedTags ?? [],
    dominantColors: overrides.dominantColors ?? [
      { hex: '#2A60E0', l: 46, a: 12, b: -54, proportion: 0.5 },
    ],
    pixelWidth: overrides.pixelWidth ?? 1600,
    pixelHeight: overrides.pixelHeight ?? 1000,
    fileSizeBytes: overrides.fileSizeBytes ?? 280_000,
    durationSeconds: overrides.durationSeconds ?? null,
    ocrText: overrides.ocrText ?? null,
    aiDescription: overrides.aiDescription ?? null,
    sourceURL: overrides.sourceURL ?? null,
    sourceDomain: overrides.sourceDomain ?? null,
    isTrashed: overrides.isTrashed ?? false,
    pinnedOffline: overrides.pinnedOffline ?? false,
    isLocalOriginalCached: overrides.isLocalOriginalCached ?? true,
    waveformPeaks: overrides.waveformPeaks ?? [],
    richMetadata: overrides.richMetadata ?? null,
    createdAt: overrides.createdAt ?? 1_700_000_000,
    updatedAt: overrides.updatedAt ?? 1_700_000_000,
    updatedHLC: overrides.updatedHLC ?? 1,
  };
}

function resetStores() {
  localStorage.clear();
  useCoordinatorStore.setState({
    destination: { type: 'allItems' },
    layoutMode: 'verticalMasonry',
    inspectorOpen: true,
    inspectorGroupOrder: [...DEFAULT_INSPECTOR_GROUP_ORDER],
    inspectorExpandedGroups: [...DEFAULT_INSPECTOR_EXPANDED_GROUPS],
    inspectorHiddenGroups: [...DEFAULT_INSPECTOR_HIDDEN_GROUPS],
    selectedAssetIds: [],
    lastSelectedAssetId: null,
    quickLookAssetId: null,
    jumpOpen: false,
    toasts: [],
    sidebarCollapsed: false,
  });
  useLibraryStore.setState({
    assets: [],
    allAssets: [],
    folders: [],
    smartFolders: [],
    tagCounts: [],
    recentlyTouchedTags: [],
    tagUsageFrequency: {},
    versionStacksByGroupId: {},
    inboxCount: 0,
    criteria: createDefaultFilterCriteria(),
    customAssetOrder: [],
    loading: false,
    bootstrapped: true,
    error: null,
  });
  useMoodboardStore.setState({ boards: [], activeBoard: null });
  useSyncAIStore.setState({ syncConfig: null, syncStatus: null, syncing: false });
}

describe('Windows macOS Feature Sync Parity Suite', () => {
  let transport: InMemoryMockTransport;

  beforeEach(() => {
    resetStores();
    transport = new InMemoryMockTransport(true);
    setTransport(transport);
  });

  // =========================================================================
  // 1. Hover Standard: Velocity Gate, HoverCard 700/300ms, Single-Clock Preview & Tooltip
  // =========================================================================
  describe('Hover Standard (Velocity Gate, HoverCard 700/300ms, Preview Clock & Tooltip)', () => {
    it('enforces 90ms rolling pointer velocity window and 0.1 px/ms slow-rest threshold', () => {
      const tracker = new PointerVelocityTracker({
        windowMs: HOVER_TIMINGS.velocityWindowMs,
      });
      tracker.record(100, 100, 1000);
      tracker.record(104, 102, 1060); // ~0.074 px/ms -> slow
      expect(tracker.isSlowRest(1060)).toBe(true);

      // Fast sweep across 120px in 40ms -> 3.0 px/ms -> NOT slow rest
      tracker.record(224, 102, 1100);
      expect(tracker.isSlowRest(1100)).toBe(false);

      // Once older fast sample ages out of the 90ms window, resting stationary resumes slow-rest
      tracker.record(224, 102, 1200);
      expect(tracker.isSlowRest(1200)).toBe(true);
    });

    it('gates HoverCard at 700ms cold dwell, ignores fast sweeps, honors 300ms grace & 60ms warm sibling swap', () => {
      vi.useFakeTimers();
      try {
        const coord = new HoverCardCoordinator();
        const states: Record<string, boolean> = { a: false, b: false };
        const cbA = (open: boolean) => {
          states.a = open;
        };
        const cbB = (open: boolean) => {
          states.b = open;
        };

        // Enter card A slowly
        coord.enterTrigger('a', 50, 50, cbA);
        vi.advanceTimersByTime(699);
        expect(states.a).toBe(false);
        vi.advanceTimersByTime(1);
        expect(states.a).toBe(true);

        // Leave A -> stays open during 300ms bridge grace
        coord.leave('a');
        vi.advanceTimersByTime(200);
        expect(states.a).toBe(true);

        // Move into sibling card B while warm -> swaps in 60ms (not 700ms!)
        coord.enterTrigger('b', 80, 50, cbB);
        vi.advanceTimersByTime(60);
        expect(states.a).toBe(false);
        expect(states.b).toBe(true);

        // Instant dismissal on press / Escape
        coord.closeImmediate('b');
        expect(states.b).toBe(false);
      } finally {
        vi.useRealTimers();
      }
    });

    it('enforces single-clock gallery preview (500ms cold / 60ms warm / 0ms scroll cancel)', () => {
      vi.useFakeTimers();
      try {
        const preview = new HoverPreviewCoordinator();
        const active: Record<string, boolean> = { v1: false, v2: false };
        preview.enter(
          'v1',
          100,
          100,
          () => {
            active.v1 = true;
          },
          () => {
            active.v1 = false;
          },
        );
        vi.advanceTimersByTime(499);
        expect(active.v1).toBe(false);
        vi.advanceTimersByTime(1);
        expect(active.v1).toBe(true);

        // Switching to v2 while warm activates in 60ms and deactivates v1 immediately
        preview.leave('v1');
        preview.enter(
          'v2',
          140,
          100,
          () => {
            active.v2 = true;
          },
          () => {
            active.v2 = false;
          },
        );
        expect(active.v1).toBe(false);
        vi.advanceTimersByTime(60);
        expect(active.v2).toBe(true);

        // Scroll cancels active preview immediately (0ms)
        preview.cancelAll('scroll');
        expect(active.v2).toBe(false);
      } finally {
        vi.useRealTimers();
      }
    });

    it('renders Tooltip without native HTML title= and opens HoverCard after slow rest', async () => {
      vi.useFakeTimers();
      try {
        const localCoord = new HoverCardCoordinator();
        render(
          <div>
            <Tooltip content="Fluent 提示" shortcut="Ctrl+K">
              <button type="button" data-testid="tt-btn">
                按钮
              </button>
            </Tooltip>
            <HoverCard coordinator={localCoord} content={<span>卡片详情预览</span>}>
              <button type="button" data-testid="hc-btn">
                卡片触发器
              </button>
            </HoverCard>
          </div>,
        );

        const ttBtn = screen.getByTestId('tt-btn');
        expect(ttBtn.getAttribute('title')).toBeNull();

        const hcBtn = screen.getByTestId('hc-btn');
        fireEvent.pointerEnter(hcBtn, { pointerType: 'mouse', clientX: 100, clientY: 100 });
        act(() => {
          vi.advanceTimersByTime(705);
        });
        expect(screen.getByText('卡片详情预览')).toBeInTheDocument();

        // Escape closes HoverCard immediately
        fireEvent.keyDown(window, { key: 'Escape' });
        expect(screen.queryByText('卡片详情预览')).not.toBeInTheDocument();
      } finally {
        vi.useRealTimers();
      }
    });
  });

  // =========================================================================
  // 2. Concise Fluent 2 Context Menus & Fixed-Width Sync Status Bar
  // =========================================================================
  describe('Concise Context Menus & Fixed-Width Sync Status Bar', () => {
    it('keeps WorkspaceStatusBar sync slot strictly fixed-width with zero middle dots across all phases', () => {
      const { rerender } = render(<WorkspaceStatusBar showGalleryCounts />);
      const syncBtn = screen.getByTestId('workspace-sync-status-btn');
      expect(syncBtn.className).toContain('w-[124px]');
      expect(syncBtn.className).toContain('shrink-0');
      expect(syncBtn.textContent).toBe('本地保存');
      expect(syncBtn.textContent).not.toContain('·');

      // Transition through uploading -> idle synced -> error
      act(() => {
        useSyncAIStore.setState({
          syncConfig: {
            mode: 'directAPIWithGDirect',
            rootFolderName: 'Charkle',
            sharedFolderURLOrID: '',
            mountPath: '',
            useGDirectIPAcceleration: false,
            webDAVServerURL: '',
            webDAVUsername: '',
            webDAVRemotePath: '',
            localLibraryPath: '',
            autoSyncIntervalSeconds: 300,
            syncThumbnails: true,
            syncEmbeddings: true,
          },
          syncStatus: {
            activeMode: 'directAPIWithGDirect',
            phase: { uploading: { completed: 3, total: 12 } },
            pendingOpCount: 9,
            progressFraction: 0.25,
            currentDetail: '正在上传 arch.png',
            lastSyncedAt: null,
            lastError: null,
          },
          syncing: true,
        });
      });
      rerender(<WorkspaceStatusBar showGalleryCounts />);
      expect(syncBtn.className).toContain('w-[124px]');
      expect(syncBtn).toHaveAttribute('data-sync-busy', 'true');
      expect(syncBtn.querySelector('svg')).not.toBeNull();
      expect(syncBtn.textContent).toBe('上传 3/12');
      expect(syncBtn.textContent).not.toContain('·');

      act(() => {
        useSyncAIStore.setState({
          syncStatus: {
            activeMode: 'directAPIWithGDirect',
            phase: 'idle',
            pendingOpCount: 0,
            progressFraction: null,
            currentDetail: null,
            lastSyncedAt: 1_700_000_000,
            lastError: null,
          },
          syncing: false,
        });
      });
      rerender(<WorkspaceStatusBar showGalleryCounts />);
      expect(syncBtn.textContent).toBe('已同步');
      expect(syncBtn.textContent).not.toContain('·');
    });

    it('renders concise top-level GalleryAssetContextMenu and folds secondary tools into 更多操作', async () => {
      const asset = makeAsset({ id: 'ctx-asset-1', title: '海边海报' });
      useLibraryStore.setState({ assets: [asset], allAssets: [asset] });

      const { container } = render(
        <AssetCard
          asset={asset}
          selected={false}
          orderedIds={[asset.id]}
          width={220}
          height={180}
        />,
      );

      const card = container.querySelector('[data-asset-id="ctx-asset-1"]')!;
      fireEvent.contextMenu(card, { clientX: 180, clientY: 160 });

      const menu = await screen.findByTestId('gallery-asset-context-menu');
      const items = within(menu).getAllByRole('menuitem');
      // Concise top-level menu: <= 8 items (快速预览, 拷贝, 移动到文件夹, 快速生成情绪板/加入情绪板, 更多操作, 移至回收站)
      expect(items.length).toBeLessThanOrEqual(8);
      expect(within(menu).getByRole('menuitem', { name: '快速预览' })).toBeInTheDocument();
      expect(within(menu).getByRole('menuitem', { name: '拷贝' })).toBeInTheDocument();
      expect(within(menu).getByRole('menuitem', { name: '更多操作' })).toBeInTheDocument();
      expect(within(menu).getByRole('menuitem', { name: '移至回收站' })).toBeInTheDocument();
      // Low-frequency actions are folded into 更多操作 submenu (not polluting top-level)
      expect(within(menu).queryByRole('menuitem', { name: '在资源管理器中显示' })).toBeNull();
    });

    it('supports right-clicking Sidebar Trash row to open 清空回收站… confirmation', async () => {
      const trashed = makeAsset({ id: 'trash-1', title: '已删草图', isTrashed: true });
      useLibraryStore.setState({ assets: [], allAssets: [trashed] });

      render(<SidebarView />);
      const trashRow = screen.getByRole('button', { name: /回收站/ });
      fireEvent.contextMenu(trashRow, { clientX: 100, clientY: 300 });

      const trashMenu = await screen.findByTestId('sidebar-trash-context-menu');
      const emptyItem = within(trashMenu).getByRole('menuitem', { name: '清空回收站…' });
      expect(emptyItem).not.toHaveAttribute('data-disabled');

      fireEvent.click(emptyItem);
      expect(await screen.findByText('清空回收站（共 1 项）？')).toBeInTheDocument();
    });
  });

  // =========================================================================
  // 3. Manual Tagging Autocomplete (Chinese / English / Pinyin / Initials / Polyphones)
  // =========================================================================
  describe('Manual Tag Autocomplete (Chinese, English, Pinyin, Initials & Polyphones)', () => {
    const libraryTags: TagCount[] = [
      { name: '建筑', count: 24 },
      { name: '极简建筑', count: 8 },
      { name: '光影', count: 30 },
      { name: 'UI设计', count: 16 },
      { name: '重庆风光', count: 5 },
      { name: '绿色系', count: 12 },
      { name: 'Café', count: 4 },
    ];

    it('matches Chinese, English, full Pinyin, Pinyin initials, polyphones, and u/v umlaut aliases', () => {
      expect(fuzzyMatchScore('jz', '建筑')).toBe(0.65);
      expect(fuzzyMatchScore('jianzhu', '建筑')).toBe(0.75);
      expect(fuzzyMatchScore('uisj', 'UI设计')).toBe(0.65);
      expect(fuzzyMatchScore('chongqing', '重庆风光')).toBe(0.75);
      expect(fuzzyMatchScore('zhongqing', '重庆风光')).toBe(0.75);
      expect(fuzzyMatchScore('lvse', '绿色系')).toBe(0.75);
      expect(fuzzyMatchScore('luse', '绿色系')).toBe(0.75);
      expect(fuzzyMatchScore('cafe', 'Café')).toBe(1.0);

      // Highlight span locates the exact matching Han characters even from initials
      expect(findTagMatchHighlight('极简建筑', 'jz')).toEqual({ start: 2, end: 4 });
    });

    it('supports comma-separated drafts, Tab completion, canonical casing, and batch context', () => {
      const parsed = parseTagDraftInput('光影， #jz');
      expect(parsed).toEqual({
        committedPrefixTags: ['光影'],
        activeToken: 'jz',
        hasTrailingSeparator: true,
      });

      const suggested = suggestTags({
        input: '光影, jz',
        libraryTags,
        excludedTags: [],
      });
      expect(suggested.options[0]?.name).toBe('建筑');

      const tabbed = tabCompleteTagDraft(suggested.options[0]!, '光影, jz');
      expect(tabbed).toBe('光影, 建筑');

      // Canonical casing preserves library "UI设计" when user submits "ui设计"
      expect(commitAutocompleteTags(null, 'ui设计, 建筑', libraryTags)).toEqual([
        'UI设计',
        '建筑',
      ]);

      // Batch context excludes only tags shared by ALL selected assets
      const a1 = makeAsset({ id: 'b1', tags: ['光影', '建筑'], suggestedTags: ['AI构图'] });
      const a2 = makeAsset({ id: 'b2', tags: ['光影'], suggestedTags: ['AI构图', '极简'] });
      expect(computeBatchTagContext([a1, a2])).toEqual({
        excludedTags: ['光影'],
        suggestedTags: ['AI构图', '极简'],
      });
    });

    it('provides live Pinyin autocomplete inside InspectorView, guards IME Enter, and auto-dismisses matching AI suggestions', async () => {
      const asset = makeAsset({
        id: 'tag-ui-1',
        tags: ['光影'],
        suggestedTags: ['建筑'],
      });
      const updateSpy = vi.spyOn(transport, 'updateAssets');
      useLibraryStore.setState({
        assets: [asset],
        allAssets: [asset],
        tagCounts: libraryTags,
      });

      render(<InspectorView pinnedAsset={asset} />);
      const input = screen.getByTestId('inspector-single-tag-input') as HTMLInputElement;
      fireEvent.focus(input);
      fireEvent.change(input, { target: { value: 'jz' } });

      // Suggestion tray appears with 建筑 ranked first and AI badge
      const tray = await screen.findByTestId('inspector-single-tag-input-tray');
      expect(within(tray).getByTestId('tag-autocomplete-option-建筑')).toBeInTheDocument();

      // IME composition Enter must NOT commit prematurely
      fireEvent.compositionStart(input);
      fireEvent.keyDown(input, { key: 'Enter' });
      expect(updateSpy).not.toHaveBeenCalled();
      fireEvent.compositionEnd(input);

      // Normal Enter commits 建筑 and dismisses matching AI suggested tag 建筑
      fireEvent.keyDown(input, { key: 'Enter' });
      await waitFor(() => {
        expect(updateSpy).toHaveBeenCalledWith(
          expect.objectContaining({
            assetIDs: ['tag-ui-1'],
            addTags: ['建筑'],
            dismissSuggestedTags: ['建筑'],
          }),
        );
      });
    });
  });

  // =========================================================================
  // 4. Inspector Category Hide / Show Customization & All-Hidden Safe Fallback
  // =========================================================================
  describe('Inspector Category Visibility Customization', () => {
    it('hides categories via right-click and Customize Popover, persists, and renders safe all-hidden fallback', async () => {
      const asset = makeAsset({ id: 'insp-vis-1', title: '检查器测试图' });
      useLibraryStore.setState({ assets: [asset], allAssets: [asset] });

      render(<InspectorView pinnedAsset={asset} />);

      // Right-click 备注与文字 header -> 隐藏此板块
      const notesHeader = document.querySelector<HTMLElement>(
        '[data-inspector-group-header="notesAndText"]',
      )!;
      expect(notesHeader).not.toBeNull();
      fireEvent.contextMenu(notesHeader, { clientX: 160, clientY: 220 });

      fireEvent.click(await screen.findByTestId('inspector-ctx-hide-group'));

      expect(screen.queryByTestId('inspector-group-toggle-notesAndText')).toBeNull();
      expect(readStoredInspectorHiddenGroups()).toEqual(['notesAndText']);
      expect(JSON.parse(localStorage.getItem(INSPECTOR_HIDDEN_GROUPS_STORAGE_KEY)!)).toEqual([
        'notesAndText',
      ]);
      expect(screen.getByTestId('inspector-hidden-count-badge')).toHaveTextContent('已隐藏 1');

      // Open Customize Sections Popover and toggle off all remaining applicable groups
      fireEvent.click(screen.getByTestId('inspector-customize-sections-btn'));
      const popover = await screen.findByTestId('inspector-customize-sections-popover');
      for (const gid of ['overview', 'colorsAndTags', 'specsAndParams', 'similar']) {
        fireEvent.click(within(popover).getByTestId(`inspector-visibility-switch-${gid}`));
      }

      // Safe fallback appears with 1-click 显示全部板块
      expect(await screen.findByTestId('inspector-all-hidden-fallback')).toBeInTheDocument();
      fireEvent.click(screen.getByTestId('inspector-show-all-groups-btn'));

      await waitFor(() => {
        expect(screen.getByTestId('inspector-group-toggle-overview')).toBeInTheDocument();
        expect(screen.getByTestId('inspector-group-toggle-notesAndText')).toBeInTheDocument();
      });
      expect(readStoredInspectorHiddenGroups()).toEqual([]);
    });
  });

  // =========================================================================
  // 5. All-Destination Filmstrip Drag-to-Reorder (Enabled in Folders/Inbox, Disabled in Trash)
  // =========================================================================
  describe('All-Destination Filmstrip & Gallery Drag Reorder', () => {
    it('enables filmstrip drag-to-reorder inside Folders & Inbox, commits reorder, and keeps Trash disabled', () => {
      const a1 = makeAsset({ id: 'fs-1', title: '胶片一', folderID: 'folder-a' });
      const a2 = makeAsset({ id: 'fs-2', title: '胶片二', folderID: 'folder-a' });
      const a3 = makeAsset({ id: 'fs-3', title: '库内其他图', folderID: 'folder-b' });
      useLibraryStore.setState({
        assets: [a1, a2],
        allAssets: [a1, a2, a3],
        criteria: createDefaultFilterCriteria({ sortBy: 'newest' }),
      });

      // Folder destination: Filmstrip advertises reorder targets & commits reorder through GalleryView
      useCoordinatorStore.setState({
        destination: { type: 'folder', id: 'folder-a' },
        layoutMode: 'galleryFilmstrip',
      });
      const { container, rerender } = render(<GalleryView />);

      const thumb1 = container.querySelector<HTMLElement>('[data-strip-id="fs-1"]')!;
      const thumb2 = container.querySelector<HTMLElement>('[data-strip-id="fs-2"]')!;
      expect(thumb1).not.toBeNull();
      expect(thumb1.getAttribute('data-reorder-asset-id')).toBe('fs-1');
      expect(thumb2.getAttribute('data-reorder-asset-id')).toBe('fs-2');

      Object.defineProperty(thumb1, 'getBoundingClientRect', {
        configurable: true,
        value: () => ({
          left: 20,
          top: 500,
          right: 110,
          bottom: 568,
          width: 90,
          height: 68,
          x: 20,
          y: 500,
          toJSON: () => ({}),
        }),
      });
      document.elementsFromPoint = vi.fn(() => [thumb1]);

      fireEvent.pointerDown(thumb2, { button: 0, pointerId: 9, clientX: 160, clientY: 530 });
      fireEvent.pointerMove(window, { pointerId: 9, clientX: 35, clientY: 530, buttons: 1 });
      fireEvent.pointerUp(window, { pointerId: 9, clientX: 35, clientY: 530 });

      expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual(['fs-2', 'fs-1']);
      expect(useLibraryStore.getState().criteria.sortBy).toBe('custom');
      // Non-visible library item from folder-b is preserved in customAssetOrder
      expect(useLibraryStore.getState().customAssetOrder).toContain('fs-3');

      // Trash destination: Filmstrip keeps drag-to-reorder strictly disabled
      act(() => {
        useCoordinatorStore.setState({ destination: { type: 'trash' } });
      });
      rerender(<GalleryFilmstripView assets={[a1, a2]} />);
      const trashThumb = container.querySelector<HTMLElement>('[data-strip-id="fs-1"]')!;
      expect(trashThumb.getAttribute('data-reorder-asset-id')).toBeNull();
    });
  });

  // =========================================================================
  // 6. Ctrl+J -> Ctrl+C Primary Version Copy (with Input Selection Guard)
  // =========================================================================
  describe('JumpAnywhere Ctrl+C Primary Version Copy', () => {
    it('copies active asset primary version via Ctrl+C, preserves input text selection copy, and supports inline copy button', async () => {
      const v1 = makeAsset({
        id: 'stack-v1',
        title: '品牌主视觉',
        richMetadata: {
          versionStack: {
            groupID: 'grp-brand',
            versionNumber: 1,
            isPinnedPrimary: false,
            changeNote: '',
            editorName: null,
          },
        },
      });
      const v2 = makeAsset({
        id: 'stack-v2',
        title: '品牌主视觉',
        richMetadata: {
          versionStack: {
            groupID: 'grp-brand',
            versionNumber: 2,
            isPinnedPrimary: true,
            changeNote: '终稿',
            editorName: null,
          },
        },
      });

      const copySpy = vi
        .spyOn(transport, 'copyAssetsToClipboard')
        .mockResolvedValue({ copied: 1, failed: 0, cancelled: false });
      vi.spyOn(transport, 'quickJump').mockResolvedValue([
        {
          id: 'match-asset-v1',
          kind: 'asset',
          title: '品牌主视觉',
          subtitle: 'v2 主版本',
          targetUUID: v1.id,
          tagName: null,
          score: 1,
        },
      ]);

      useLibraryStore.setState({
        assets: [v2],
        allAssets: [v1, v2],
        versionStacksByGroupId: { 'grp-brand': [v1, v2] },
      });
      useCoordinatorStore.setState({ jumpOpen: true });

      render(<JumpAnywhereModal />);
      const input = screen.getByRole('textbox', { name: '快速跳转搜索框' }) as HTMLInputElement;

      // Filter so the asset row is the active index 0
      fireEvent.change(input, { target: { value: '品牌' } });
      await screen.findByTestId('jump-asset-row-stack-v1');

      // 1. When text inside search input is selected, Ctrl+C must NOT trigger file copy
      input.focus();
      input.setSelectionRange(0, 2);
      fireEvent.keyDown(window, { key: 'c', ctrlKey: true });
      expect(copySpy).not.toHaveBeenCalled();
      expect(useCoordinatorStore.getState().jumpOpen).toBe(true);

      // 2. When caret is collapsed (no text selection), Ctrl+C copies primary version & closes palette
      input.setSelectionRange(2, 2);
      fireEvent.keyDown(window, { key: 'c', ctrlKey: true });

      await waitFor(() => {
        expect(copySpy).toHaveBeenCalledWith(['stack-v1']);
      });
      expect(useCoordinatorStore.getState().jumpOpen).toBe(false);
      expect(
        useCoordinatorStore
          .getState()
          .toasts.some((t) => t.message === '已拷贝 1 项素材到剪贴板'),
      ).toBe(true);

      // 3. Re-open and test inline copy button
      copySpy.mockClear();
      act(() => {
        useCoordinatorStore.setState({ jumpOpen: true });
      });
      const input2 = screen.getByRole('textbox', { name: '快速跳转搜索框' });
      fireEvent.change(input2, { target: { value: '品牌' } });
      const inlineCopyBtn = await screen.findByTestId('jump-copy-primary-stack-v1');
      fireEvent.click(inlineCopyBtn);

      await waitFor(() => {
        expect(copySpy).toHaveBeenCalledWith(['stack-v1']);
      });
    });
  });

  // =========================================================================
  // 7. Multi-Select Hook Stability Regression (React Error #310 Guard)
  // =========================================================================
  describe('Multi-Select Checkbox & Moodboard Hook Stability (React #310 Guard)', () => {
    it('transitions smoothly from 0 -> 1 -> 2 -> 3 -> 1 -> 0 selected assets via card checkboxes without React #310', async () => {
      const a1 = makeAsset({
        id: 'ms-bili-1',
        title: 'Bilibili 视频一',
        mediaKind: 'webBookmark',
        tags: ['参考'],
        suggestedTags: ['剪辑'],
      });
      const a2 = makeAsset({
        id: 'ms-bili-2',
        title: 'Bilibili 视频二',
        mediaKind: 'webBookmark',
        tags: ['参考', '动画'],
        suggestedTags: ['构图'],
      });
      const a3 = makeAsset({
        id: 'ms-bili-3',
        title: 'Bilibili 视频三',
        mediaKind: 'webBookmark',
        tags: ['参考'],
      });

      const updateSpy = vi.spyOn(transport, 'updateAssets');
      vi.spyOn(transport, 'fetchAssets').mockResolvedValue([a1, a2, a3]);
      useLibraryStore.setState({
        assets: [a1, a2, a3],
        allAssets: [a1, a2, a3],
        tagCounts: [
          { name: '参考', count: 10 },
          { name: '剪辑', count: 4 },
          { name: '动画', count: 7 },
        ],
      });

      const { container } = render(
        <>
          <GalleryView />
          <InspectorView />
        </>,
      );

      const getCheckbox = (assetId: string) => {
        const card = container.querySelector<HTMLElement>(`[data-asset-id="${assetId}"]`);
        expect(card).not.toBeNull();
        const btn = card!.querySelector<HTMLButtonElement>(
          'button[aria-label="选中素材"], button[aria-label="取消选中"]',
        );
        expect(btn).not.toBeNull();
        return btn!;
      };

      // 0 -> 1 selected (BatchActionPill returns null)
      fireEvent.click(getCheckbox(a1.id));
      expect(useCoordinatorStore.getState().selectedAssetIds).toEqual([a1.id]);
      expect(screen.queryByText(/已选 \d+ 项/)).toBeNull();

      // 1 -> 2 selected (BatchActionPill transitions from null -> visible; must not throw React #310)
      fireEvent.click(getCheckbox(a2.id));
      expect(useCoordinatorStore.getState().selectedAssetIds).toEqual([a1.id, a2.id]);
      expect(await screen.findByText('已选 2 项')).toBeInTheDocument();
      expect(screen.getByText('已选中 2 项素材')).toBeInTheDocument();

      // 2 -> 3 selected and open batch tag popover
      fireEvent.click(getCheckbox(a3.id));
      expect(screen.getByText('已选 3 项')).toBeInTheDocument();

      fireEvent.click(screen.getByRole('button', { name: '加标签' }));
      const tagInput = await screen.findByTestId('batch-pill-tag-input');
      fireEvent.focus(tagInput);
      fireEvent.change(tagInput, { target: { value: '剪辑' } });
      fireEvent.keyDown(tagInput, { key: 'Enter' });

      await waitFor(() => {
        expect(updateSpy).toHaveBeenCalledWith(
          expect.objectContaining({
            assetIDs: [a1.id, a2.id, a3.id],
            addTags: ['剪辑'],
            dismissSuggestedTags: ['剪辑'],
          }),
        );
      });

      // 3 -> 1 -> 0 -> 2 round-trip
      fireEvent.click(getCheckbox(a3.id));
      fireEvent.click(getCheckbox(a2.id));
      expect(screen.queryByText(/已选 \d+ 项/)).toBeNull();
      fireEvent.click(getCheckbox(a1.id));
      expect(useCoordinatorStore.getState().selectedAssetIds).toEqual([]);
      fireEvent.click(getCheckbox(a1.id));
      fireEvent.click(getCheckbox(a2.id));
      expect(await screen.findByText('已选 2 项')).toBeInTheDocument();
    });

    it('transitions MoodboardStudioView from null activeBoard to loaded board without React #310', () => {
      useMoodboardStore.setState({ boards: [], activeBoard: null });
      const { rerender } = render(<MoodboardStudioView />);

      act(() => {
        useMoodboardStore.setState({
          activeBoard: {
            id: 'mb-hook-guard-1',
            title: 'Hook 稳定性测试板',
            subtitle: '',
            mode: { freeform: {} },
            nodes: [],
            connectors: [],
            inkStrokes: [],
            extractedPalette: [],
            candidateAssetIDs: [],
            pinnedOffline: false,
            viewportCenter: { x: 0, y: 0 },
            viewportZoom: 1,
            createdAt: 1_700_000_000,
            updatedAt: 1_700_000_000,
            updatedHLC: 1,
          },
        });
      });

      rerender(<MoodboardStudioView />);
      expect(screen.getByRole('textbox', { name: '情绪板标题' })).toHaveValue('Hook 稳定性测试板');
    });
  });
});
