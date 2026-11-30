import { describe, it, expect, beforeEach, afterEach, vi } from 'vitest';
import { render, screen, fireEvent, waitFor, act } from '@testing-library/react';
import { App } from '../App';
import {
  InMemoryMockTransport,
  setTransport,
  type CharkleEventHandlers,
} from '../api/transport';
import { FolderTree } from '../features/sidebar/FolderTree';
import { AssetCard } from '../features/gallery/AssetCard';
import { useCoordinatorStore, useLibraryStore, useMoodboardStore, useSyncAIStore } from '../stores';
import {
  createDefaultFilterCriteria,
  type AssetRecord,
  type FolderRecord,
} from '../types/domain';

function makeAsset(id: string, folderID: string | null = null): AssetRecord {
  return {
    id,
    contentHash: `hash-${id}`,
    folderID,
    mediaKind: 'image',
    mimeType: 'image/jpeg',
    title: `Asset ${id}`,
    fileName: `${id}.jpg`,
    notes: '',
    tags: [],
    suggestedTags: [],
    rating: 0,
    pixelWidth: 800,
    pixelHeight: 600,
    fileSizeBytes: 120_000,
    durationSeconds: null,
    dominantColors: [{ hex: '#2A60E0', l: 48, a: 12, b: -54, proportion: 0.7 }],
    waveformPeaks: [],
    sourceURL: null,
    sourceDomain: null,
    ocrText: null,
    aiDescription: null,
    richMetadata: null,
    driveFileID: null,
    isLocalOriginalCached: true,
    pinnedOffline: false,
    isTrashed: false,
    createdAt: 790_000_000,
    updatedAt: 790_000_000,
    updatedHLC: 1,
  };
}

function makeFolder(
  id: string,
  name: string,
  parentID: string | null = null,
  assetCount = 0,
): FolderRecord {
  return {
    id,
    name,
    parentID,
    sortOrder: 0,
    colorHex: null,
    customSymbol: null,
    assetCount,
    createdAt: 790_000_000,
    updatedAt: 790_000_000,
  };
}

describe('Folder deletion zero-flash regressions', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    window.localStorage.clear();
    mock = new InMemoryMockTransport(false);
    vi.spyOn(mock, 'thumbnailUrl').mockImplementation(
      (id: string) => `http://charkle-media.localhost/thumb/${id}/grid520`,
    );
    setTransport(mock);

    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      selectedAssetIds: [],
      lastSelectedAssetId: null,
      quickLookAssetId: null,
      quickLookOriginRect: null,
      onboardingDone: true,
      onboardingOpen: false,
      settingsOpen: false,
      captureOpen: false,
      jumpOpen: false,
      dedupOpen: false,
      moodboardGeneratorOpen: false,
      sidebarOpen: true,
      sidebarCollapsed: false,
      toasts: [],
    });
    useLibraryStore.setState({
      assets: [],
      allAssets: [],
      folders: [],
      smartFolders: [],
      tagCounts: [],
      inboxCount: 0,
      loading: false,
      bootstrapped: true,
      error: null,
      mediaRevision: 0,
      thumbnailRevisions: {},
      videoRevisions: {},
      criteria: createDefaultFilterCriteria(),
    });
    useMoodboardStore.setState({ boards: [] });
    useSyncAIStore.setState({ syncStatus: null, syncConfig: null });
  });

  afterEach(() => {
    vi.restoreAllMocks();
  });

  it('does NOT bump mediaRevision or rewrite AssetCard thumbnail URLs when library:changed fires during folder deletion', async () => {
    const folder = await mock.createFolder('UI Inspiration', null);
    const asset = makeAsset('ASSET-KEEP-1', null);
    mock.seedAssets([asset]);

    let capturedHandlers: CharkleEventHandlers | null = null;
    vi.spyOn(mock, 'subscribeEvents').mockImplementation(async (handlers) => {
      capturedHandlers = handlers ?? null;
      return () => {
        capturedHandlers = null;
      };
    });

    const origDeleteFolder = mock.deleteFolder.bind(mock);
    vi.spyOn(mock, 'deleteFolder').mockImplementation(async (id, trashContents) => {
      await origDeleteFolder(id, trashContents);
      // Mirror Rust `LiveCharkleEngine::delete_folder` emitting `EngineEvent::LibraryChanged`
      capturedHandlers?.onLibraryChanged?.();
    });

    useLibraryStore.setState({
      assets: [asset],
      allAssets: [asset],
      folders: [folder],
      bootstrapped: true,
    });

    render(
      <>
        <App />
        <AssetCard
          asset={asset}
          selected={false}
          orderedIds={[asset.id]}
          width={240}
          height={180}
          x={0}
          y={0}
        />
      </>,
    );

    await waitFor(() => {
      expect(capturedHandlers).not.toBeNull();
    });

    const imgsBefore = Array.from(document.querySelectorAll('img')).filter((img) =>
      (img.getAttribute('src') ?? '').includes(`/thumb/${asset.id}/grid520`),
    );
    expect(imgsBefore.length).toBeGreaterThan(0);
    const srcBefore = imgsBefore[0].getAttribute('src');
    const revBefore = useLibraryStore.getState().mediaRevision;

    const loadingSamples: boolean[] = [];
    const unsubscribe = useLibraryStore.subscribe((state) => {
      loadingSamples.push(state.loading);
    });

    await act(async () => {
      await useLibraryStore.getState().deleteFolder(folder.id, false, { type: 'allItems' });
    });

    unsubscribe();

    expect(useLibraryStore.getState().mediaRevision).toBe(revBefore);
    expect(loadingSamples.every((l) => l === false)).toBe(true);
    const imgsAfter = Array.from(document.querySelectorAll('img')).filter((img) =>
      (img.getAttribute('src') ?? '').includes(`/thumb/${asset.id}/grid520`),
    );
    expect(imgsAfter.length).toBeGreaterThan(0);
    expect(imgsAfter[0].getAttribute('src')).toBe(srcBefore);
  });

  it('prevents early library:changed from querying a just-deleted active folder and flashing empty assets', async () => {
    const folder = await mock.createFolder('Active Folder', null);
    const otherAsset = makeAsset('ASSET-OTHER-1', null);
    const folderAsset = makeAsset('ASSET-IN-FOLDER-1', folder.id);
    mock.seedAssets([otherAsset, folderAsset]);

    useCoordinatorStore.setState({ destination: { type: 'folder', id: folder.id } });
    useLibraryStore.setState({
      assets: [folderAsset],
      allAssets: [otherAsset, folderAsset],
      folders: [folder],
      bootstrapped: true,
    });

    const fetchAssetsSpy = vi.spyOn(mock, 'fetchAssets');
    const origDeleteFolder = mock.deleteFolder.bind(mock);
    let resolveBackendDelete!: () => void;
    vi.spyOn(mock, 'deleteFolder').mockImplementation(async (id, trashContents) => {
      await origDeleteFolder(id, trashContents);
      // Simulate Rust emitting `library:changed` BEFORE the IPC response resolves
      void useLibraryStore.getState().refreshAll(useCoordinatorStore.getState().destination);
      await new Promise<void>((resolve) => {
        resolveBackendDelete = resolve;
      });
    });

    const observedAssetCounts: number[] = [];
    const unsubscribe = useLibraryStore.subscribe((state) => {
      observedAssetCounts.push(state.assets.length);
    });

    const deletePromise = useLibraryStore
      .getState()
      .deleteFolder(folder.id, true, { type: 'folder', id: folder.id });

    // Wait a tick for the simulated early `library:changed` refresh attempt to settle
    await new Promise((r) => setTimeout(r, 20));
    // Must NEVER have queried the deleted folder or flashed empty `assets: []`
    expect(
      fetchAssetsSpy.mock.calls.some(([criteria]) => criteria.folderID === folder.id),
    ).toBe(false);
    expect(observedAssetCounts).not.toContain(0);

    resolveBackendDelete();
    await deletePromise;
    unsubscribe();

    expect(useCoordinatorStore.getState().destination).toEqual({ type: 'allItems' });
    expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual([otherAsset.id]);
    expect(observedAssetCounts).not.toContain(0);
  });

  it('keeps user in reparented child folder when deleting parent with trashContents=false', async () => {
    const parent = await mock.createFolder('Parent', null);
    const child = await mock.createFolder('Child', parent.id);
    const childAsset = makeAsset('ASSET-CHILD-1', child.id);
    mock.seedAssets([childAsset]);

    useCoordinatorStore.setState({ destination: { type: 'folder', id: child.id } });
    useLibraryStore.setState({
      assets: [childAsset],
      allAssets: [childAsset],
      folders: [parent, child],
      bootstrapped: true,
    });

    await useLibraryStore
      .getState()
      .deleteFolder(parent.id, false, { type: 'folder', id: child.id });

    expect(useCoordinatorStore.getState().destination).toEqual({ type: 'folder', id: child.id });
    expect(useLibraryStore.getState().folders.map((f) => f.id)).toEqual([child.id]);
  });

  it('renders FolderTree delete-with-contents modal above fading menu, resists backdrop dismissal, and keeps title intact when deleting the last folder', async () => {
    const folder = makeFolder('folder-ui', 'UI Inspiration', null, 1);
    const onDeleteFolder = vi.fn().mockResolvedValue(undefined);

    const { rerender } = render(
      <FolderTree
        folders={[folder]}
        activeFolderId={null}
        onSelectFolder={vi.fn()}
        onCreateSubfolder={vi.fn().mockResolvedValue(undefined)}
        onRenameFolder={vi.fn().mockResolvedValue(undefined)}
        onMoveFolder={vi.fn().mockResolvedValue(undefined)}
        onUpdateAppearance={vi.fn().mockResolvedValue(undefined)}
        onDeleteFolder={onDeleteFolder}
        onDropAssets={vi.fn().mockResolvedValue(undefined)}
      />,
    );

    const moreBtn = screen.getByRole('button', { name: '更多操作：UI Inspiration' });
    fireEvent.click(moreBtn);

    const deleteWithContentsItem = await screen.findByText(/删除文件夹及其中素材/);
    fireEvent.click(deleteWithContentsItem);

    // Modal opens above fading menu (zIndexBase=180 > DropdownMenu z-[170])
    const dialog = await screen.findByRole('dialog');
    expect(dialog).toBeInTheDocument();
    expect(screen.getByText('删除「UI Inspiration」及其中素材？')).toBeInTheDocument();

    const scrim = document.querySelector('.win-smoke-scrim') as HTMLElement | null;
    expect(scrim).not.toBeNull();
    expect(Number(scrim!.style.zIndex)).toBe(180);

    // Clicking the backdrop scrim must NOT dismiss this destructive confirmation modal
    fireEvent.pointerDown(scrim!, { button: 0, bubbles: true });
    fireEvent.mouseDown(scrim!, { button: 0, bubbles: true });
    fireEvent.click(scrim!, { button: 0, bubbles: true });
    expect(screen.getByText('删除「UI Inspiration」及其中素材？')).toBeInTheDocument();

    // Confirm deletion and simulate the last folder disappearing from `folders`
    const confirmBtn = screen.getByRole('button', { name: '连同素材一起删除' });
    fireEvent.click(confirmBtn);

    await waitFor(() => {
      expect(onDeleteFolder).toHaveBeenCalledWith('folder-ui', true);
    });

    // Empty-state rerender must not throw or flash an empty-name heading
    rerender(
      <FolderTree
        folders={[]}
        activeFolderId={null}
        onSelectFolder={vi.fn()}
        onCreateSubfolder={vi.fn().mockResolvedValue(undefined)}
        onRenameFolder={vi.fn().mockResolvedValue(undefined)}
        onMoveFolder={vi.fn().mockResolvedValue(undefined)}
        onUpdateAppearance={vi.fn().mockResolvedValue(undefined)}
        onDeleteFolder={onDeleteFolder}
        onDropAssets={vi.fn().mockResolvedValue(undefined)}
      />,
    );
    expect(screen.queryByText('删除「」及其中素材？')).toBeNull();
    expect(screen.getByText(/暂无文件夹/)).toBeInTheDocument();
  });
});
