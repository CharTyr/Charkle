import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { useCoordinatorStore, useLibraryStore, useMoodboardStore } from '../stores';
import { requestHostExit } from '../stores/moodboardStore';
import { LibraryRecoveryView } from '../LibraryRecoveryView';
import { MoodboardUnsavedGuardModal, MoodboardUnsavedIndicator } from '../features/moodboard/MoodboardUnsavedGuard';
import { EmptyLibraryGuide } from '../features/onboarding/Quickstart';
import App from '../App';

const board = useMoodboardStore.getState;
const coord = useCoordinatorStore.getState;
let transport: InMemoryMockTransport;
beforeEach(() => {
  transport = new InMemoryMockTransport(false);
  setTransport(transport);
  useMoodboardStore.setState(useMoodboardStore.getInitialState());
  useCoordinatorStore.setState({ destination: { type: 'allItems' } });
});
afterEach(() => {
  vi.useRealTimers();
  vi.restoreAllMocks();
});

describe('Windows data safety', () => {
  it('holds newer edits while a save is in flight and retries from the last successful base', async () => {
    const first = await board().createBoard('Original');
    let finish!: (doc: typeof first) => void;
    const save = vi.spyOn(transport, 'saveBoard')
      .mockImplementationOnce(() => new Promise((resolve) => { finish = resolve; }))
      .mockRejectedValueOnce(new Error('disk full'));
    board().mutateActiveBoard((d) => ({ ...d, title: 'First edit' }), { immediateSave: true });
    board().mutateActiveBoard((d) => ({ ...d, title: 'Second edit' }));
    finish({ ...first, title: 'Merged' });
    expect(await board().flushPendingSaves()).toBe(false);
    expect(board().activeBoard?.title).toBe('Second edit');
    expect(board().saveStatus).toBe('failed');
    expect(await board().retrySaveNow()).toBe(true);
    expect(save.mock.calls[2][1]?.title).toBe('First edit');
    expect(save.mock.calls[2][0].title).toBe('Second edit');
    expect(board().saveStatus).toBe('saved');
  });

  it('automatically retries failed content but ignores viewport-only errors', async () => {
    await board().createBoard('Original');
    vi.useFakeTimers();
    const save = vi.spyOn(transport, 'saveBoard').mockRejectedValueOnce(new Error('locked'));
    board().mutateActiveBoard((d) => ({ ...d, title: 'Edited' }));
    await vi.advanceTimersByTimeAsync(220);
    expect(board().saveError).toBe('locked');
    await vi.advanceTimersByTimeAsync(3000);
    expect(save).toHaveBeenCalledTimes(2);
    expect(board().saveStatus).toBe('saved');
    save.mockRejectedValueOnce(new Error('locked'));
    board().persistViewportQuietly({ x: 40, y: 100 }, 1.5);
    await vi.advanceTimersByTimeAsync(6000);
    expect(save).toHaveBeenCalledTimes(3);
    expect(board().saveError).toBeNull();
  });

  it('keeps the board on cancel, then resumes the intended destination after retry', async () => {
    const doc = await board().createBoard('Original');
    coord().setDestination({ type: 'moodboard', id: doc.id });
    const save = vi.spyOn(transport, 'saveBoard').mockRejectedValue(new Error('read only'));
    board().mutateActiveBoard((d) => ({ ...d, title: 'Edited' }));
    render(<><MoodboardUnsavedIndicator /><MoodboardUnsavedGuardModal /></>);
    act(() => coord().setDestination({ type: 'allItems' }));
    fireEvent.click(await screen.findByText('留在此处'));
    expect(coord().destination.type).toBe('moodboard');
    expect(board().activeBoard?.title).toBe('Edited');
    expect(screen.getByTestId('moodboard-unsaved-indicator')).toBeInTheDocument();
    act(() => coord().setDestination({ type: 'inbox' }));
    await waitFor(() => expect(board().showUnsavedGuard).toBe(true));
    save.mockRestore();
    fireEvent.click(screen.getByText('重试保存'));
    await waitFor(() => expect(coord().destination.type).toBe('inbox'));
    expect(board().saveError).toBeNull();
  });

  it.each(['windowClose', 'minimalMode', 'appQuit'] as const)('blocks %s until explicit discard', async (kind) => {
    await board().createBoard('Original');
    const exit = vi.spyOn(transport, 'completeGuardedExit');
    vi.spyOn(transport, 'saveBoard').mockRejectedValue(new Error('read only'));
    board().mutateActiveBoard((d) => ({ ...d, title: 'Edited' }));
    const leaving = requestHostExit(kind);
    await waitFor(() => expect(board().showUnsavedGuard).toBe(true));
    expect(exit).not.toHaveBeenCalled();
    board().discardUnsavedChanges();
    await leaving;
    expect(exit).toHaveBeenCalledWith(kind);
    expect(board().activeBoard?.title).toBe('Original');
  });

  it('keeps the workspace unmounted while recovery fails, then resumes after retry', async () => {
    const failure = { title: '无法打开素材库', stage: 'database', reasonCode: 'locked', summary: '正在占用',
      libraryDir: 'library', databasePath: 'Library.sqlite3', technicalDetail: 'locked' };
    vi.spyOn(transport, 'getStartupState').mockResolvedValue({ mode: 'recovery', failure });
    vi.spyOn(transport, 'retryOpenLibrary').mockResolvedValueOnce({ mode: 'recovery', failure: { ...failure, summary: '无法访问文件夹' } });
    render(<LibraryRecoveryView><div>Workspace</div></LibraryRecoveryView>);
    expect(await screen.findByText('正在占用')).toBeInTheDocument();
    expect(screen.queryByText('Workspace')).toBeNull();
    fireEvent.click(screen.getByText('重试'));
    expect(await screen.findByText('无法访问文件夹')).toBeInTheDocument();
    fireEvent.click(screen.getByText('重试'));
    expect(await screen.findByText('Workspace')).toBeInTheDocument();
  });

  it('opens the file picker and offers direct capture, shelf and extension actions without middle-dot punctuation', async () => {
    const pick = vi.spyOn(transport, 'pickFilesDialog').mockResolvedValue([]);
    const show = vi.spyOn(transport, 'showShelf');
    const reveal = vi.spyOn(transport, 'revealBundledBrowserExtension');
    const collect = vi.fn(async () => {});
    const { container } = render(<EmptyLibraryGuide visible top={0} collect={collect} />);
    for (const label of ['选择文件', '采集剪贴板', '悬浮托盘', '浏览器扩展']) fireEvent.click(screen.getByText(label));
    for (const action of [pick, collect, show, reveal]) expect(action).toHaveBeenCalledOnce();
    expect(screen.getByText('空格预览')).toBeInTheDocument();
    expect(screen.getByText('Ctrl+J 快速跳转')).toBeInTheDocument();
    expect(screen.getByText('多选生成情绪板')).toBeInTheDocument();
    expect(container.textContent).not.toContain('·');
  });

  it('prevents Trash race from exposing or permanently deleting non-trashed assets', async () => {
    const active = (await transport.ingestText('Active Ref', 'keep me'))[0];
    const trashedRaw = (await transport.ingestText('Trashed Ref', 'delete me'))[0];
    const trashed = (await transport.updateAssets({ assetIDs: [trashedRaw.id], isTrashed: true }))[0];

    useLibraryStore.setState(useLibraryStore.getInitialState());
    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      selectedAssetIds: [],
      onboardingDone: true,
      onboardingOpen: false,
    });

    await useLibraryStore.getState().refreshAll({ type: 'allItems' });
    expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual([active.id]);
    expect(useLibraryStore.getState().assetsDestination).toEqual({ type: 'allItems' });

    // Hold the initial Trash fetch in flight so we can test the race window right after entering Trash.
    const trashResolvers: Array<(items: (typeof trashed)[]) => void> = [];
    let holdTrashFetch = true;
    const origFetch = transport.fetchAssets.bind(transport);
    vi.spyOn(transport, 'fetchAssets').mockImplementation((criteria) => {
      if (criteria.onlyTrashed && holdTrashFetch) {
        return new Promise((resolve) => {
          trashResolvers.push(resolve);
        });
      }
      return origFetch(criteria);
    });
    const deleteSpy = vi.spyOn(transport, 'permanentlyDeleteAssets');

    render(<App />);
    act(() => {
      useCoordinatorStore.getState().setDestination({ type: 'trash' });
    });
    const pendingRefresh = useLibraryStore.getState().refreshAssets({ type: 'trash' });

    // During the in-flight Trash fetch, stale non-trashed items must NOT remain visible!
    expect(useLibraryStore.getState().assets).toEqual([]);
    expect(useLibraryStore.getState().assetsDestination).toBeNull();

    // Ctrl+A and Delete during the race must NOT select or open permanent delete for active items.
    fireEvent.keyDown(window, { key: 'a', ctrlKey: true });
    expect(useCoordinatorStore.getState().selectedAssetIds).toEqual([]);
    act(() => {
      useCoordinatorStore.getState().setSelection([active.id], active.id);
    });
    fireEvent.keyDown(window, { key: 'Delete' });
    expect(screen.queryByText(/彻底删除 .* 项素材？/)).toBeNull();

    // Even direct `permanentlyDeleteAssets([active.id])` pre-filters `isTrashed === true`.
    await useLibraryStore.getState().permanentlyDeleteAssets([active.id], { type: 'trash' });
    expect(deleteSpy).not.toHaveBeenCalled();

    // Once Trash fetch settles, only `trashed` is present and Ctrl+A targets only `trashed`.
    holdTrashFetch = false;
    for (const resolve of trashResolvers.splice(0)) {
      resolve([trashed]);
    }
    await pendingRefresh;
    expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual([trashed.id]);
    expect(useLibraryStore.getState().assetsDestination).toEqual({ type: 'trash' });

    fireEvent.keyDown(window, { key: 'a', ctrlKey: true });
    expect(useCoordinatorStore.getState().selectedAssetIds).toEqual([trashed.id]);

    // Passing mixed `[active.id, trashed.id]` forwards ONLY `trashed.id` to transport.
    await useLibraryStore
      .getState()
      .permanentlyDeleteAssets([active.id, trashed.id], { type: 'trash' });
    expect(deleteSpy).toHaveBeenCalledWith([trashed.id]);
  });
});
