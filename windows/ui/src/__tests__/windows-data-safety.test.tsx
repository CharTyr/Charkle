import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { useCoordinatorStore, useMoodboardStore } from '../stores';
import { requestHostExit } from '../stores/moodboardStore';
import { LibraryRecoveryView } from '../LibraryRecoveryView';
import { MoodboardUnsavedGuardModal, MoodboardUnsavedIndicator } from '../features/moodboard/MoodboardUnsavedGuard';
import { EmptyLibraryGuide } from '../features/onboarding/Quickstart';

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

  it('opens the file picker and offers direct capture, shelf and extension actions', async () => {
    const pick = vi.spyOn(transport, 'pickFilesDialog').mockResolvedValue([]);
    const show = vi.spyOn(transport, 'showShelf');
    const reveal = vi.spyOn(transport, 'revealBundledBrowserExtension');
    const collect = vi.fn(async () => {});
    render(<EmptyLibraryGuide visible top={0} collect={collect} />);
    for (const label of ['选择文件', '采集剪贴板', '悬浮托盘', '浏览器扩展']) fireEvent.click(screen.getByText(label));
    for (const action of [pick, collect, show, reveal]) expect(action).toHaveBeenCalledOnce();
  });
});
