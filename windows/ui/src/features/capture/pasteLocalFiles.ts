import { getTransport } from '../../api/transport';
import { useCoordinatorStore, useLibraryStore, useMoodboardStore } from '../../stores';

export async function pasteLocalFiles(mode: 'move' | 'link'): Promise<void> {
  const { destination, pushToast } = useCoordinatorStore.getState();
  const boardId = destination.type === 'moodboard' ? destination.id : null;
  const mb = useMoodboardStore.getState();
  const active = boardId !== null && mb.activeBoard?.id === boardId;
  const boardTitle = active ? mb.activeBoard?.title || '情绪板' : '情绪板';
  try {
    const paths = await getTransport().readClipboardFilePaths();
    if (paths.length === 0) {
      pushToast({ message: mode === 'move' ? '剪贴板中没有可移动的本地文件' : '剪贴板中没有可连接的本地文件', tone: 'info' });
      return;
    }
    const assets = await useLibraryStore.getState().importLocalFilesWithMode(paths, {
      targetFolderId: destination.type === 'folder' ? destination.id : null,
      targetBoardId: active ? null : boardId,
      destination,
      overrideMode: mode,
      summaryFormatter: boardId
        ? (count) => `已导入并上板 ${count} 项素材到「${boardTitle}」`
        : undefined,
    });
    if (boardId && active && assets.length) {
      await useMoodboardStore
        .getState()
        .addAssetsToBoard(
          boardId,
          assets.map((asset) => asset.id),
          { silentToast: true },
        );
    }
  } catch (err) {
    pushToast({ message: err instanceof Error ? err.message : '无法从剪贴板导入本地文件', tone: 'error' });
  }
}
