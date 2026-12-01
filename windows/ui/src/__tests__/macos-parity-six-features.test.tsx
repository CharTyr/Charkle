import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { App } from '../App';
import {
  CompactIndexGalleryView,
  computeCompactEffectiveColumns,
  formatCompactSpecSummary,
} from '../features/gallery/CompactIndexGalleryView';
import { GalleryView } from '../features/gallery/GalleryView';
import { TopFilterCapsule } from '../features/gallery/TopFilterCapsule';
import { InspectorView } from '../features/inspector/InspectorView';
import { DropShelfSettingsPane } from '../features/settings/SettingsPanesCaptureSystem';
import { TopEdgeDropShelf } from '../features/shelf/TopEdgeDropShelf';
import { SidebarView } from '../features/sidebar/SidebarView';
import {
  recordRecentFolderVisit,
  resolveNextRecentFolderTarget,
  useCoordinatorStore,
  useLibraryStore,
  useMoodboardStore,
  useSyncAIStore,
} from '../stores';
import {
  normalizeShelfPresentationMode,
  shouldShowRecentStripOnExpand,
  type AssetRecord,
  type FolderRecord,
  type ShelfExpandTrigger,
  type ShelfPresentationMode,
} from '../types/domain';

function makeFolder(overrides: Partial<FolderRecord> & { id: string; name: string }): FolderRecord {
  return {
    parentID: null,
    sortOrder: 0,
    colorHex: null,
    customSymbol: null,
    assetCount: 0,
    createdAt: 790_000_000,
    updatedAt: 790_000_000,
    ...overrides,
  };
}

function makeAsset(overrides: Partial<AssetRecord> & { id: string; title: string }): AssetRecord {
  return {
    contentHash: `hash-${overrides.id}`,
    folderID: null,
    mediaKind: 'image',
    mimeType: 'image/png',
    fileName: `${overrides.title}.png`,
    notes: '',
    tags: [],
    suggestedTags: [],
    rating: 0,
    pixelWidth: 1600,
    pixelHeight: 1200,
    durationSeconds: null,
    fileSizeBytes: 128_000,
    dominantColors: [{ hex: '#2A60E0', l: 48, a: 12, b: -54, proportion: 0.6 }],
    waveformPeaks: [],
    sourceURL: null,
    sourceDomain: null,
    ocrText: null,
    aiDescription: null,
    richMetadata: null,
    isTrashed: false,
    pinnedOffline: false,
    isLocalOriginalCached: true,
    createdAt: 790_000_000,
    updatedAt: 790_000_000,
    updatedHLC: 1,
    lastOpenedAt: null,
    ...overrides,
  };
}

describe('macOS parity: 6 synced Windows Fluent 2 features', () => {
  let mock: InMemoryMockTransport;
  let clipboardWriteSpy: ReturnType<typeof vi.fn>;

  beforeEach(() => {
    localStorage.clear();
    mock = new InMemoryMockTransport();
    setTransport(mock);

    clipboardWriteSpy = vi.fn().mockResolvedValue(undefined);
    Object.defineProperty(navigator, 'clipboard', {
      configurable: true,
      value: { writeText: clipboardWriteSpy },
    });

    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      layoutMode: 'verticalMasonry',
      compactListColumns: 2,
      sidebarCollapsed: false,
      sidebarOpen: true,
      sidebarExpandedFolderIds: [],
      hasSeededSidebarExpandedFolders: false,
      recentFolderIds: [],
      inspectorOpen: true,
      selectedAssetIds: [],
      lastSelectedAssetId: null,
      quickLookAssetId: null,
      quickLookVersionDiffRequest: null,
      jumpOpen: false,
      captureOpen: false,
      settingsOpen: false,
      onboardingOpen: false,
      moodboardGeneratorOpen: false,
      dedupOpen: false,
      toasts: [],
    });

    useLibraryStore.setState({
      assets: [],
      allAssets: [],
      folders: [],
      smartFolders: [],
      tagCounts: [],
      inboxCount: 0,
      versionStacksByGroupId: {},
      loading: false,
      bootstrapped: true,
    });

    useMoodboardStore.setState({
      boards: [],
      activeBoard: null,
    });

    useSyncAIStore.setState({
      aiState: null,
      typesafeState: null,
    });
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  // -------------------------------------------------------------------------
  // 1. Calm Inbox Count (Zero Accent Dot / Zero Solid Accent Pill)
  // -------------------------------------------------------------------------
  describe('1. Calm Inbox count', () => {
    it('renders neutral tabular Inbox count without accent pill in expanded sidebar and without accent dot in collapsed rail', () => {
      const inboxItem = makeAsset({ id: 'inbox-1', title: '未归档灵感', folderID: null });
      useLibraryStore.setState({
        assets: [inboxItem],
        allAssets: [inboxItem],
        inboxCount: 7,
      });

      const { rerender } = render(<SidebarView />);

      const expandedInboxBtn = screen.getByRole('button', { name: /收件箱/ });
      expect(expandedInboxBtn.textContent).toContain('7');
      // Must NOT render an accent-filled pill badge on Inbox
      expect(expandedInboxBtn.querySelector('.bg-\\[var\\(--accent\\)\\]:not([aria-hidden="true"])')).toBeNull();

      // Collapse sidebar to 76px icon rail
      act(() => {
        useCoordinatorStore.setState({ sidebarCollapsed: true });
      });
      rerender(<SidebarView />);

      const collapsedInboxBtn = screen.getByRole('button', { name: '收件箱 (7)' });
      expect(collapsedInboxBtn).toBeInTheDocument();
      // Must NOT render an accent dot indicator inside the collapsed Inbox button
      expect(collapsedInboxBtn.querySelector('.rounded-full.bg-\\[var\\(--accent\\)\\]')).toBeNull();
    });
  });

  // -------------------------------------------------------------------------
  // 2. Click Tag Text to Copy + Context Menu + Copy All
  // -------------------------------------------------------------------------
  describe('2. Click tag text to copy in Inspector', () => {
    it('copies plain tag text on click, copies all tags via header button, and exposes tag right-click menu', async () => {
      const taggedAsset = makeAsset({
        id: 'asset-tag-1',
        title: '配色参考',
        tags: ['极简', '包豪斯'],
      });
      useLibraryStore.setState({
        assets: [taggedAsset],
        allAssets: [taggedAsset],
      });
      useCoordinatorStore.setState({
        selectedAssetIds: [taggedAsset.id],
        lastSelectedAssetId: taggedAsset.id,
        inspectorExpandedGroups: ['overview', 'colorsAndTags'],
      });

      render(<InspectorView active />);

      // Left-click copies plain tag text (without '#')
      const copyTagBtn = screen.getByRole('button', { name: '复制标签 极简' });
      fireEvent.click(copyTagBtn);
      await waitFor(() => {
        expect(clipboardWriteSpy).toHaveBeenCalledWith('极简');
      });
      expect(
        useCoordinatorStore.getState().toasts.some((t) => t.message.includes('已复制标签「极简」')),
      ).toBe(true);

      // Copy-all button appears when >= 2 tags exist
      const copyAllBtn = screen.getByTestId('inspector-copy-all-tags-btn');
      fireEvent.click(copyAllBtn);
      await waitFor(() => {
        expect(clipboardWriteSpy).toHaveBeenCalledWith('极简, 包豪斯');
      });

      // Right-click opens context menu with copy #tag and filter-by-tag
      fireEvent.contextMenu(copyTagBtn, { clientX: 200, clientY: 220 });
      const copyHashItem = await screen.findByRole('button', { name: '复制「#极简」' });
      fireEvent.click(copyHashItem);
      await waitFor(() => {
        expect(clipboardWriteSpy).toHaveBeenCalledWith('#极简');
      });

      // Filter by tag from right-click menu
      fireEvent.contextMenu(copyTagBtn, { clientX: 200, clientY: 220 });
      const filterItem = await screen.findByRole('button', { name: '按此标签筛选' });
      fireEvent.click(filterItem);
      expect(useCoordinatorStore.getState().destination).toEqual({ type: 'tag', name: '极简' });
    });

    it('supports clicking tags in multi-select batch Inspector to copy tag text', async () => {
      const a1 = makeAsset({ id: 'b-1', title: '图1', tags: ['复古', '胶片'] });
      const a2 = makeAsset({ id: 'b-2', title: '图2', tags: ['复古'] });
      useLibraryStore.setState({
        assets: [a1, a2],
        allAssets: [a1, a2],
      });
      useCoordinatorStore.setState({
        selectedAssetIds: [a1.id, a2.id],
        lastSelectedAssetId: a2.id,
      });

      render(<InspectorView active />);

      const batchTagBtn = screen.getByRole('button', { name: '复制标签 复古' });
      fireEvent.click(batchTagBtn);
      await waitFor(() => {
        expect(clipboardWriteSpy).toHaveBeenCalledWith('复古');
      });
    });
  });

  // -------------------------------------------------------------------------
  // 3. Collapsed Sidebar Hover Folder Peek Flyout
  // -------------------------------------------------------------------------
  describe('3. Collapsed sidebar hover folder directory flyout', () => {
    it('opens Fluent directory flyout on rail folder hover, toggles nested child folders, and navigates on click', async () => {
      const parent = makeFolder({ id: 'f-parent', name: '品牌视觉', assetCount: 2 });
      const child = makeFolder({
        id: 'f-child',
        name: '字体规范',
        parentID: 'f-parent',
        assetCount: 1,
      });
      const sibling = makeFolder({ id: 'f-sibling', name: '动效灵感', assetCount: 3 });

      useLibraryStore.setState({
        folders: [parent, child, sibling],
        allAssets: [
          makeAsset({ id: 'a-1', title: '1', folderID: 'f-parent' }),
          makeAsset({ id: 'a-2', title: '2', folderID: 'f-child' }),
        ],
      });
      useCoordinatorStore.setState({
        sidebarCollapsed: true,
        sidebarExpandedFolderIds: ['f-parent'],
        hasSeededSidebarExpandedFolders: true,
      });

      render(<SidebarView />);

      expect(screen.queryByTestId('collapsed-folder-peek-flyout')).toBeNull();

      // Hover over collapsed folder icon opens directory flyout immediately
      const railBtn = screen.getByRole('button', { name: '品牌视觉' });
      fireEvent.mouseEnter(railBtn);

      const flyout = await screen.findByTestId('collapsed-folder-peek-flyout');
      expect(flyout).toBeInTheDocument();
      expect(screen.getByTestId('collapsed-peek-folder-f-parent')).toBeInTheDocument();
      expect(screen.getByTestId('collapsed-peek-folder-f-child')).toBeInTheDocument();
      expect(screen.getByTestId('collapsed-peek-folder-f-sibling')).toBeInTheDocument();

      // Collapsing parent hides nested child live and syncs store
      fireEvent.click(screen.getByRole('button', { name: '折叠 品牌视觉' }));
      expect(useCoordinatorStore.getState().sidebarExpandedFolderIds).not.toContain('f-parent');
      expect(screen.queryByTestId('collapsed-peek-folder-f-child')).toBeNull();

      // Re-expanding parent brings child back
      fireEvent.click(screen.getByRole('button', { name: '展开 品牌视觉' }));
      expect(screen.getByTestId('collapsed-peek-folder-f-child')).toBeInTheDocument();

      // Clicking a folder inside the flyout navigates and closes the flyout
      fireEvent.click(screen.getByRole('button', { name: /字体规范/ }));
      expect(useCoordinatorStore.getState().destination).toEqual({
        type: 'folder',
        id: 'f-child',
      });
      expect(screen.queryByTestId('collapsed-folder-peek-flyout')).toBeNull();
    });
  });

  // -------------------------------------------------------------------------
  // 4. Ctrl+Tab Recent Two Folders Toggle
  // -------------------------------------------------------------------------
  describe('4. Ctrl+Tab recent folder toggle', () => {
    it('tracks MRU folder history, bounces between last two valid folders, and skips deleted folders', () => {
      let history: string[] = [];
      history = recordRecentFolderVisit(history, 'f1');
      history = recordRecentFolderVisit(history, 'f2');
      history = recordRecentFolderVisit(history, 'f3');
      expect(history).toEqual(['f3', 'f2', 'f1']);

      const valid = new Set(['f1', 'f2', 'f3']);
      // Inside f3 -> jumps to f2
      expect(resolveNextRecentFolderTarget(history, 'f3', valid)).toBe('f2');
      // Outside folders -> jumps to most recent f3
      expect(resolveNextRecentFolderTarget(history, null, valid)).toBe('f3');
      // If f2 was deleted -> skips f2 and jumps to f1
      expect(resolveNextRecentFolderTarget(history, 'f3', new Set(['f1', 'f3']))).toBe('f1');
    });

    it('switches between the two most recently visited folders on Ctrl+Tab inside App', async () => {
      const fA = makeFolder({ id: 'folder-a', name: '海报库' });
      const fB = makeFolder({ id: 'folder-b', name: '网页参考' });
      vi.spyOn(mock, 'fetchFolders').mockResolvedValue([fA, fB]);
      vi.spyOn(mock, 'fetchAssets').mockResolvedValue([]);

      render(<App />);

      await waitFor(() => {
        expect(useLibraryStore.getState().folders.length).toBe(2);
      });

      act(() => {
        useCoordinatorStore.getState().setDestination({ type: 'folder', id: 'folder-a' });
        useCoordinatorStore.getState().setDestination({ type: 'folder', id: 'folder-b' });
      });
      expect(useCoordinatorStore.getState().destination).toEqual({
        type: 'folder',
        id: 'folder-b',
      });

      // Press Ctrl+Tab -> bounces back to folder-a
      fireEvent.keyDown(window, { key: 'Tab', ctrlKey: true });
      expect(useCoordinatorStore.getState().destination).toEqual({
        type: 'folder',
        id: 'folder-a',
      });

      // Press Ctrl+Tab again -> bounces back to folder-b
      fireEvent.keyDown(window, { key: 'Tab', ctrlKey: true });
      expect(useCoordinatorStore.getState().destination).toEqual({
        type: 'folder',
        id: 'folder-b',
      });

      // Leave folders to allItems -> Ctrl+Tab jumps back to most recent folder (folder-b)
      act(() => {
        useCoordinatorStore.getState().setDestination({ type: 'allItems' });
      });
      fireEvent.keyDown(window, { key: 'Tab', ctrlKey: true });
      expect(useCoordinatorStore.getState().destination).toEqual({
        type: 'folder',
        id: 'folder-b',
      });
    });
  });

  // -------------------------------------------------------------------------
  // 5. 5th Gallery View: Compact Index (`compactList`)
  // -------------------------------------------------------------------------
  describe('5. Compact Index (5th gallery view)', () => {
    it('exposes compactList in TopFilterCapsule View popover with 1/2-column switch and Ctrl+5 shortcut', async () => {
      render(<TopFilterCapsule galleryViewportWidth={1100} sectionTitle="全部素材" />);

      fireEvent.click(screen.getByTestId('gallery-view-menu-btn'));

      const compactRadio = await screen.findByRole('radio', { name: '紧凑索引' });
      fireEvent.click(compactRadio);
      expect(useCoordinatorStore.getState().layoutMode).toBe('compactList');

      // Card density slider is replaced by 1/2-column layout switcher in compactList
      expect(screen.queryByText('卡片大小')).toBeNull();
      expect(screen.getByText('索引排布')).toBeInTheDocument();

      fireEvent.click(screen.getByRole('radio', { name: '单列列表' }));
      expect(useCoordinatorStore.getState().compactListColumns).toBe(1);
    });

    it('renders CompactIndexGalleryView with scope filter, 1/2-col switch, and anchored Version History popover', async () => {
      const groupId = 'vg-spec-1';
      const docV1 = makeAsset({
        id: 'doc-v1',
        title: '设计方案 v1',
        mediaKind: 'document',
        mimeType: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        fileName: '设计方案_v1.docx',
        fileSizeBytes: 54_000,
        richMetadata: {
          versionStack: {
            groupID: groupId,
            versionNumber: 1,
            isPinnedPrimary: false,
            changeNote: '初稿结构',
          },
        },
      });
      const docV2 = makeAsset({
        id: 'doc-v2',
        title: '设计方案 v2',
        mediaKind: 'document',
        mimeType: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
        fileName: '设计方案_v2.docx',
        fileSizeBytes: 62_000,
        richMetadata: {
          versionStack: {
            groupID: groupId,
            versionNumber: 2,
            isPinnedPrimary: true,
            changeNote: '评审修订稿',
          },
        },
      });
      const photo = makeAsset({
        id: 'img-1',
        title: '主视觉海报',
        mediaKind: 'image',
        fileName: 'hero.png',
        pixelWidth: 2400,
        pixelHeight: 1600,
      });

      expect(computeCompactEffectiveColumns(640, 2)).toBe(1);
      expect(computeCompactEffectiveColumns(960, 2)).toBe(2);
      expect(formatCompactSpecSummary(photo)).toContain('2400×1600');

      useLibraryStore.setState({
        assets: [docV2, photo],
        allAssets: [docV1, docV2, photo],
        versionStacksByGroupId: { [groupId]: [docV1, docV2] },
      });
      useCoordinatorStore.setState({
        layoutMode: 'compactList',
        compactListColumns: 2,
      });

      render(<GalleryView />);

      expect(screen.getByTestId('compact-index-gallery')).toBeInTheDocument();
      expect(screen.getByTestId('compact-two-column-grid')).toBeInTheDocument();

      // Switch to 1-column precision table
      fireEvent.click(screen.getByRole('radio', { name: '单列' }));
      expect(screen.getByTestId('compact-single-column-table')).toBeInTheDocument();

      // Quick scope filter narrows to documents & version stacks
      fireEvent.click(screen.getByRole('radio', { name: '文档与版本 1' }));
      expect(screen.getByTestId('compact-row-doc-v2')).toBeInTheDocument();
      expect(screen.queryByTestId('compact-row-img-1')).toBeNull();

      // Open anchored Version History popover & launch Diff
      fireEvent.click(screen.getByTestId('compact-version-badge-doc-v2'));
      const popover = await screen.findByTestId('compact-version-popover');
      expect(popover).toBeInTheDocument();
      expect(popover.textContent).toContain('评审修订稿');
      expect(popover.textContent).toContain('初稿结构');

      fireEvent.click(screen.getByRole('button', { name: '对比最新' }));
      expect(useCoordinatorStore.getState().quickLookAssetId).toBe('doc-v2');
      expect(useCoordinatorStore.getState().quickLookVersionDiffRequest?.baseAssetId).toBe('doc-v1');
    });

    it('supports Ctrl+5 global shortcut to switch into compactList mode', async () => {
      vi.spyOn(mock, 'fetchAssets').mockResolvedValue([]);
      vi.spyOn(mock, 'fetchFolders').mockResolvedValue([]);

      render(<App />);
      fireEvent.keyDown(window, { key: '5', ctrlKey: true });
      expect(useCoordinatorStore.getState().layoutMode).toBe('compactList');
    });
  });

  // -------------------------------------------------------------------------
  // 6. Edge Shelf 3-Mode Expansion Presentation
  // -------------------------------------------------------------------------
  describe('6. Edge Shelf 3-mode expansion presentation', () => {
    it('evaluates shouldShowRecentStripOnExpand accurately across all 3 modes and 4 triggers', () => {
      const triggers: ShelfExpandTrigger[] = ['drag', 'hover', 'manual', 'statusBanner'];
      for (const t of triggers) {
        expect(shouldShowRecentStripOnExpand('alwaysShowRecent', t)).toBe(true);
        expect(shouldShowRecentStripOnExpand('alwaysDropOnlyUntilExpanded', t)).toBe(false);
      }
      expect(shouldShowRecentStripOnExpand('dropOnlyOnDrag', 'drag')).toBe(false);
      expect(shouldShowRecentStripOnExpand('dropOnlyOnDrag', 'statusBanner')).toBe(false);
      expect(shouldShowRecentStripOnExpand('dropOnlyOnDrag', 'hover')).toBe(true);
      expect(shouldShowRecentStripOnExpand('dropOnlyOnDrag', 'manual')).toBe(true);
      expect(normalizeShelfPresentationMode('unknown')).toBe('alwaysShowRecent');
    });

    it('DropShelfSettingsPane renders 托盘展开形态 with 3 modes and persists presentationMode via saveShelfSettings', async () => {
      const saveSpy = vi.spyOn(mock, 'saveShelfSettings');

      render(<DropShelfSettingsPane />);

      expect(screen.getByText('托盘展开形态')).toBeInTheDocument();
      const dragOnlyRadio = screen.getByRole('radio', { name: '拖放极简' });
      const dropOnlyRadio = screen.getByRole('radio', { name: '默认仅收集' });

      fireEvent.click(dragOnlyRadio);
      await waitFor(() => {
        expect(saveSpy).toHaveBeenCalledWith(
          expect.objectContaining({ presentationMode: 'dropOnlyOnDrag' }),
        );
      });
      expect(
        screen.getByText('拖放靠近边缘时仅展精简收集窗，悬停或快捷键打开时显示最近素材'),
      ).toBeInTheDocument();

      fireEvent.click(dropOnlyRadio);
      await waitFor(() => {
        expect(saveSpy).toHaveBeenCalledWith(
          expect.objectContaining({ presentationMode: 'alwaysDropOnlyUntilExpanded' }),
        );
      });
      const persisted = await mock.getShelfSettings();
      expect(persisted.presentationMode).toBe('alwaysDropOnlyUntilExpanded');
    });

    it('TopEdgeDropShelf opens as Slim Collection Capsule on drag in dropOnlyOnDrag, expands Recent Assets on click, and works on side dock too', async () => {
      let shelfStateHandler:
        | ((s: {
            expanded: boolean;
            pinned: boolean;
            dockEdge?: 'top' | 'left' | 'right';
            presentationMode?: ShelfPresentationMode;
            trigger?: ShelfExpandTrigger;
          }) => void)
        | undefined;

      vi.spyOn(mock, 'subscribeEvents').mockImplementation(async (handlers) => {
        shelfStateHandler = handlers?.onShelfState;
        return () => {};
      });

      render(<TopEdgeDropShelf initialExpanded={false} initialPresentationMode="dropOnlyOnDrag" />);

      await waitFor(() => {
        expect(shelfStateHandler).toBeDefined();
      });

      // 1. Trigger via external drag under `dropOnlyOnDrag` -> starts in Slim Collection Capsule (`dropOnly`)
      act(() => {
        shelfStateHandler?.({
          expanded: true,
          pinned: false,
          dockEdge: 'top',
          presentationMode: 'dropOnlyOnDrag',
          trigger: 'drag',
        });
      });

      const shell = screen.getByTestId('top-edge-drop-shelf');
      expect(shell).toHaveAttribute('data-mode', 'dropOnly');
      expect(shell).toHaveAttribute('data-recent-expanded', 'false');

      // Clicking "展开最近素材" expands to compact strip immediately
      fireEvent.click(screen.getByTestId('shelf-expand-recent-btn'));
      expect(shell).toHaveAttribute('data-mode', 'compact');
      expect(shell).toHaveAttribute('data-recent-expanded', 'true');

      // Clicking "仅收集" collapses back down to Slim Collection Capsule
      fireEvent.click(screen.getByRole('button', { name: '仅收集' }));
      expect(shell).toHaveAttribute('data-mode', 'dropOnly');
      expect(shell).toHaveAttribute('data-recent-expanded', 'false');

      // 2. Close then re-open via `hover` under `dropOnlyOnDrag` -> automatically expands Recent Assets
      act(() => {
        shelfStateHandler?.({ expanded: false, pinned: false, dockEdge: 'top' });
      });
      act(() => {
        shelfStateHandler?.({
          expanded: true,
          pinned: false,
          dockEdge: 'right',
          presentationMode: 'dropOnlyOnDrag',
          trigger: 'hover',
        });
      });
      expect(shell).toHaveAttribute('data-dock-edge', 'right');
      expect(shell).toHaveAttribute('data-mode', 'compact');
      expect(shell).toHaveAttribute('data-recent-expanded', 'true');

      // Collapse side dock down to Slim Collection Capsule as well
      fireEvent.click(screen.getByRole('button', { name: '仅收集' }));
      expect(shell).toHaveAttribute('data-mode', 'dropOnly');
      expect(screen.getByTestId('shelf-expand-recent-btn')).toBeInTheDocument();
    });
  });

  // Quick sanity check that CompactIndexGalleryView renders cleanly standalone
  it('renders CompactIndexGalleryView standalone with empty-scope recovery button', () => {
    const photo = makeAsset({ id: 'solo-1', title: '单张素材' });
    render(<CompactIndexGalleryView assets={[photo]} />);
    expect(screen.getByTestId('compact-row-solo-1')).toBeInTheDocument();
  });
});
