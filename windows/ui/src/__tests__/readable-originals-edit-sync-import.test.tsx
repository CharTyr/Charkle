import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import App from '../App';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { LocalImportAskModal } from '../features/capture/LocalImportAskModal';
import { InspectorView } from '../features/inspector/InspectorView';
import { OnboardingStudio } from '../features/onboarding/OnboardingStudio';
import { LibrarySettingsPane } from '../features/settings/SettingsPanesFoundation';
import { TopEdgeDropShelf } from '../features/shelf/TopEdgeDropShelf';
import { useCoordinatorStore, useLibraryStore } from '../stores';
import {
  computeOriginalFileNameForTitle,
  createDefaultFilterCriteria,
  formatLocalImportMoveSummary,
  prefersExternalOpenOnDoubleClick,
  resolveLocalImportMode,
  type AssetRecord,
} from '../types/domain';

function makeAsset(overrides: Partial<AssetRecord> = {}): AssetRecord {
  const id = overrides.id ?? 'asset-1';
  return {
    id,
    contentHash: overrides.contentHash ?? `hash-${id}`,
    folderID: overrides.folderID ?? null,
    mediaKind: overrides.mediaKind ?? 'image',
    mimeType: overrides.mimeType ?? 'image/png',
    title: overrides.title ?? 'Original Title',
    fileName: overrides.fileName ?? 'Original Title.png',
    notes: overrides.notes ?? '',
    tags: overrides.tags ?? [],
    suggestedTags: overrides.suggestedTags ?? [],
    rating: overrides.rating ?? 0,
    pixelWidth: overrides.pixelWidth ?? 800,
    pixelHeight: overrides.pixelHeight ?? 600,
    durationSeconds: overrides.durationSeconds ?? null,
    fileSizeBytes: overrides.fileSizeBytes ?? 12_000,
    dominantColors: overrides.dominantColors ?? [],
    waveformPeaks: overrides.waveformPeaks ?? [],
    sourceURL: overrides.sourceURL ?? null,
    sourceDomain: overrides.sourceDomain ?? null,
    richMetadata: overrides.richMetadata ?? null,
    pinnedOffline: overrides.pinnedOffline ?? false,
    isLocalOriginalCached: overrides.isLocalOriginalCached ?? true,
    isTrashed: overrides.isTrashed ?? false,
    createdAt: overrides.createdAt ?? 1000,
    updatedAt: overrides.updatedAt ?? 1000,
    lastOpenedAt: overrides.lastOpenedAt ?? null,
    updatedHLC: overrides.updatedHLC ?? 1,
    ...overrides,
  };
}

describe('Readable Originals, Default App Open, Rename & Local Import Mode (§7.2)', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    mock = new InMemoryMockTransport(true);
    setTransport(mock);
    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      selectedAssetIds: [],
      lastSelectedAssetId: null,
      quickLookAssetId: null,
      quickLookOriginRect: null,
      jumpOpen: false,
      captureOpen: false,
      settingsOpen: false,
      dedupOpen: false,
      onboardingOpen: false,
      onboardingStep: 0,
      moodboardGeneratorOpen: false,
      inspectorOpen: true,
      localImportMode: 'ask',
      renameFileWithTitle: 'ask',
      appPreferencesLoaded: true,
      localImportPrompt: null,
      toasts: [],
    });
    useLibraryStore.setState({
      assets: [],
      allAssets: [],
      folders: [],
      smartFolders: [],
      tagCounts: [],
      inboxCount: 0,
      cutAssetIds: [],
      criteria: createDefaultFilterCriteria(),
      bootstrapped: true,
      loading: false,
    });
  });

  it('matches cross-platform domain rules for external open, title filename, mode resolution & summary', () => {
    expect(
      prefersExternalOpenOnDoubleClick({
        mediaKind: 'designFile',
        fileName: 'hero.psd',
        mimeType: 'image/vnd.adobe.photoshop',
      }),
    ).toBe(true);
    expect(
      prefersExternalOpenOnDoubleClick({
        mediaKind: 'document',
        fileName: 'brief.docx',
        mimeType: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
      }),
    ).toBe(true);
    expect(
      prefersExternalOpenOnDoubleClick({
        mediaKind: 'document',
        fileName: 'manual.pdf',
        mimeType: 'application/pdf',
      }),
    ).toBe(false);
    expect(
      prefersExternalOpenOnDoubleClick({
        mediaKind: 'image',
        fileName: 'photo.png',
        mimeType: 'image/png',
      }),
    ).toBe(false);

    expect(computeOriginalFileNameForTitle('Old.psd', 'Hero / Draft: 2026')).toBe(
      'Hero - Draft- 2026.psd',
    );
    expect(computeOriginalFileNameForTitle('Old.md', '   ...   ')).toBe('Old.md');
    expect(computeOriginalFileNameForTitle('Old.png', 'a'.repeat(100))).toBe(
      `${'a'.repeat(80)}.png`,
    );

    expect(resolveLocalImportMode('ask', 'mainWindow', null, true)).toBe('ask');
    expect(resolveLocalImportMode('ask', 'background', null, true)).toBe('copy');
    expect(resolveLocalImportMode('ask', 'mainWindow', null, false)).toBe('copy');
    expect(resolveLocalImportMode('move', 'mainWindow', 'copy', true)).toBe('copy');
    expect(resolveLocalImportMode('copy', 'background', 'move', true)).toBe('move');

    expect(formatLocalImportMoveSummary({ moved: 2, unverified: 0, failed: 0 })).toBe(
      '已导入素材，2 项原文件已移至系统回收站',
    );
    expect(
      formatLocalImportMoveSummary(
        { moved: 2, unverified: 0, failed: 0 },
        '已导入「场景参考」(2 项)',
      ),
    ).toBe('已导入「场景参考」(2 项)，原文件已移至系统回收站');
    expect(formatLocalImportMoveSummary({ moved: 1, unverified: 2, failed: 3 })).toBe(
      '已导入素材；1 项原文件已移至系统回收站；2 项与导入内容不一致，已保留原文件；3 项无法移至系统回收站，已保留原文件',
    );
  });

  it('routes double-click for design files & non-PDF docs to default app with Quick Look fallback, keeping PDF/images in Quick Look', async () => {
    const psd = makeAsset({
      id: 'psd-1',
      mediaKind: 'designFile',
      fileName: 'Hero.psd',
      mimeType: 'image/vnd.adobe.photoshop',
    });
    const docx = makeAsset({
      id: 'doc-1',
      mediaKind: 'document',
      fileName: 'Spec.docx',
      mimeType: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    });
    const pdf = makeAsset({
      id: 'pdf-1',
      mediaKind: 'document',
      fileName: 'Deck.pdf',
      mimeType: 'application/pdf',
    });
    const img = makeAsset({ id: 'img-1', mediaKind: 'image', fileName: 'Shot.png' });
    mock.seedAssetsForTest([psd, docx, pdf, img]);
    useLibraryStore.setState({ assets: [psd, docx, pdf, img], allAssets: [psd, docx, pdf, img] });

    // Design file opens externally and does NOT open Quick Look
    await useLibraryStore.getState().activateAssetFromDoubleClick(psd);
    expect(mock.mockOpenedWithDefaultAppIds).toEqual([['psd-1']]);
    expect(useCoordinatorStore.getState().quickLookAssetId).toBeNull();

    // Non-PDF document falls back to Quick Look when external open fails
    mock.mockOpenWithDefaultAppHandler = () => ({ opened: 0, failed: 1, error: 'no app' });
    await useLibraryStore.getState().activateAssetFromDoubleClick(docx);
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe('doc-1');

    // PDF stays in Quick Look without calling external open
    useCoordinatorStore.setState({ quickLookAssetId: null });
    mock.mockOpenedWithDefaultAppIds = [];
    mock.mockOpenWithDefaultAppHandler = null;
    await useLibraryStore.getState().activateAssetFromDoubleClick(pdf);
    expect(mock.mockOpenedWithDefaultAppIds).toEqual([]);
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe('pdf-1');

    // Explicit default-app open shows canonical error toast on failure
    mock.mockOpenWithDefaultAppHandler = () => ({ opened: 0, failed: 1, error: 'missing' });
    await useLibraryStore.getState().openAssetsWithDefaultApp(['img-1']);
    expect(useCoordinatorStore.getState().toasts.at(-1)?.message).toBe('无法打开：原文件不可用');
  });

  it('handles Inspector title edit rename prompt (ask, keep, remember always, always mode, bookmark skip, and error toast)', async () => {
    const doc = makeAsset({
      id: 'ren-1',
      mediaKind: 'document',
      title: 'Draft',
      fileName: 'Draft.docx',
      mimeType: 'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    });
    const bookmark = makeAsset({
      id: 'bm-1',
      mediaKind: 'webBookmark',
      title: 'Link',
      fileName: 'Link.webloc',
      sourceURL: 'https://example.com',
    });
    mock.seedAssetsForTest([doc, bookmark]);
    useLibraryStore.setState({ assets: [doc, bookmark], allAssets: [doc, bookmark] });
    useCoordinatorStore.setState({ selectedAssetIds: [doc.id], lastSelectedAssetId: doc.id });

    const { rerender } = render(<InspectorView active />);
    const input = screen.getByLabelText('素材标题') as HTMLInputElement;

    // 1. Ask mode -> prompt appears -> click 保持原文件名 (no rename, pref stays ask)
    fireEvent.change(input, { target: { value: 'Final Brief' } });
    fireEvent.blur(input);
    expect(await screen.findByText('把文件也改名为「Final Brief.docx」？')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: '保持原文件名' }));
    await waitFor(() => {
      expect(screen.queryByTestId('inspector-rename-file-prompt')).not.toBeInTheDocument();
    });
    expect(useLibraryStore.getState().allAssets.find((a) => a.id === doc.id)?.fileName).toBe(
      'Draft.docx',
    );
    expect(useCoordinatorStore.getState().renameFileWithTitle).toBe('ask');

    // 2. Ask mode -> check 以后都这样 + click 重命名文件 -> persists always & renames file
    fireEvent.change(input, { target: { value: 'Release Spec' } });
    fireEvent.blur(input);
    expect(await screen.findByText('把文件也改名为「Release Spec.docx」？')).toBeInTheDocument();
    fireEvent.click(screen.getByLabelText('以后都这样'));
    fireEvent.click(screen.getByRole('button', { name: '重命名文件' }));
    await waitFor(() => {
      expect(useLibraryStore.getState().allAssets.find((a) => a.id === doc.id)?.fileName).toBe(
        'Release Spec.docx',
      );
    });
    expect(useCoordinatorStore.getState().renameFileWithTitle).toBe('always');
    expect(mock.mockAppPreferences.renameFileWithTitle).toBe('always');

    // 3. Always mode -> subsequent edit renames automatically without prompt
    fireEvent.change(input, { target: { value: 'Final v2' } });
    fireEvent.blur(input);
    await waitFor(() => {
      expect(useLibraryStore.getState().allAssets.find((a) => a.id === doc.id)?.fileName).toBe(
        'Final v2.docx',
      );
    });
    expect(screen.queryByTestId('inspector-rename-file-prompt')).not.toBeInTheDocument();

    // 4. Rename error shows exact toast format
    mock.mockRenameOriginalFileError = '目标文件已存在';
    fireEvent.change(input, { target: { value: 'Collision Name' } });
    fireEvent.blur(input);
    await waitFor(() => {
      expect(useCoordinatorStore.getState().toasts.at(-1)?.message).toBe(
        '无法重命名文件：目标文件已存在',
      );
    });

    // 5. Web bookmark never triggers rename prompt
    mock.mockRenameOriginalFileError = null;
    useCoordinatorStore.setState({
      renameFileWithTitle: 'ask',
      selectedAssetIds: [bookmark.id],
      lastSelectedAssetId: bookmark.id,
    });
    rerender(<InspectorView active />);
    const bmInput = screen.getByLabelText('素材标题') as HTMLInputElement;
    fireEvent.change(bmInput, { target: { value: 'Updated Bookmark' } });
    fireEvent.blur(bmInput);
    expect(screen.queryByTestId('inspector-rename-file-prompt')).not.toBeInTheDocument();
  });

  it('lets read-only files link, remembers the choice and reports copied packages', async () => {
    mock.mockMovableSourceFilter = () => [];
    render(<LocalImportAskModal />);
    const pending = useLibraryStore.getState().importLocalFilesWithMode(['readonly.png', 'pack.eaglepack']);
    expect(await screen.findByRole('button', { name: '移动' })).toBeDisabled();
    fireEvent.click(screen.getByLabelText('记住我的选择'));
    fireEvent.click(screen.getByRole('button', { name: '连接' }));
    const created = await pending;
    expect(mock.mockAppPreferences.localImportMode).toBe('link');
    expect(created.map((a) => a.linkedOriginalPath)).toEqual(['readonly.png', null]);
    expect(mock.mockTrashedBatches).toHaveLength(0);
    expect(useCoordinatorStore.getState().toasts.at(-1)?.message).toBe(
      '已导入「收件箱」(2 项)（1 项已连接，1 项已复制）',
    );
  });

  it('keeps the linked source name on title edits', async () => {
    const linked = makeAsset({ linkedOriginalPath: 'linked.png', fileName: 'linked.png' });
    mock.seedAssetsForTest([linked]);
    useLibraryStore.setState({ assets: [linked], allAssets: [linked] });
    useCoordinatorStore.setState({ selectedAssetIds: [linked.id], lastSelectedAssetId: linked.id });
    render(<InspectorView active />);
    const specs = screen.getByTestId('inspector-group-toggle-specsAndParams');
    if (specs.getAttribute('aria-expanded') !== 'true') fireEvent.click(specs);
    expect(await screen.findByText('已连接')).toBeInTheDocument();
    vi.spyOn(mock, 'linkedOriginalAvailable').mockResolvedValueOnce(false);
    fireEvent.focus(window);
    expect(await screen.findByText('原文件未找到')).toBeInTheDocument();
    const input = screen.getByLabelText('素材标题');
    fireEvent.change(input, { target: { value: 'Updated title' } });
    fireEvent.blur(input);
    await waitFor(() => expect(useLibraryStore.getState().allAssets[0].title).toBe('Updated title'));
    expect(screen.queryByTestId('inspector-rename-file-prompt')).toBeNull();
    expect(useLibraryStore.getState().allAssets[0].fileName).toBe('linked.png');
  });

  it('shows LocalImportAskModal on ask mode, aborts on cancel, remembers choice, and reports move warnings', async () => {
    render(<LocalImportAskModal />);

    // 1. Cancel aborts with zero ingest & zero trash
    const cancelPromise = useLibraryStore
      .getState()
      .importLocalFilesWithMode(['C:\\Temp\\a.png', 'C:\\Temp\\b.png'], {
        surface: 'mainWindow',
      });
    expect(await screen.findByText('要如何导入这 2 项本地素材？')).toBeInTheDocument();
    expect(
      screen.getByText('移动会在导入并核对一致后把原文件移到系统回收站；连接会将原文件保留在原目录，仅在云同步时上传原件。'),
    ).toBeInTheDocument();
    fireEvent.click(screen.getByRole('button', { name: '取消' }));
    const cancelResult = await cancelPromise;
    expect(cancelResult).toEqual([]);
    expect(mock.mockTrashedBatches).toHaveLength(0);
    expect(useCoordinatorStore.getState().localImportMode).toBe('ask');

    // 2. Remember + Move persists preference, ingests, trashes, and shows warning toast on partial failure
    mock.mockTrashVerifiedHandler = () => ({ moved: 1, unverified: 1, failed: 0 });
    const movePromise = useLibraryStore
      .getState()
      .importLocalFilesWithMode(['C:\\Temp\\c.png', 'C:\\Temp\\d.png'], {
        surface: 'mainWindow',
      });
    expect(await screen.findByText('要如何导入这 2 项本地素材？')).toBeInTheDocument();
    fireEvent.click(screen.getByLabelText('记住我的选择'));
    fireEvent.click(screen.getByRole('button', { name: '移动' }));
    const movedAssets = await movePromise;
    expect(movedAssets).toHaveLength(2);
    expect(useCoordinatorStore.getState().localImportMode).toBe('move');
    expect(mock.mockAppPreferences.localImportMode).toBe('move');
    expect(mock.mockTrashedBatches).toHaveLength(1);
    const lastToast = useCoordinatorStore.getState().toasts.at(-1);
    expect(lastToast?.message).toBe(
      '已导入「收件箱」(2 项)；1 项原文件已移至系统回收站；1 项与导入内容不一致，已保留原文件',
    );
    expect(lastToast?.tone).toBe('warning');
  });

  it('wires Main Window Ctrl+O, Ctrl+V cut priority, Ctrl+Alt+V paste-and-move (with AltGr guard) & sync conflict toast', async () => {
    const asset = makeAsset({ id: 'main-1', fileName: 'Card.psd', mediaKind: 'designFile' });
    mock.seedAssetsForTest([asset]);
    useCoordinatorStore.setState({
      onboardingDone: true,
      selectedAssetIds: [asset.id],
      lastSelectedAssetId: asset.id,
      localImportMode: 'copy',
    });

    render(<App />);
    await waitFor(() => {
      expect(useLibraryStore.getState().bootstrapped).toBe(true);
    });

    // 1. Ctrl+O opens selected assets in default app
    fireEvent.keyDown(window, { key: 'o', ctrlKey: true });
    await waitFor(() => {
      expect(mock.mockOpenedWithDefaultAppIds).toEqual([[asset.id]]);
    });

    // 2. Ctrl+Alt+V pastes local clipboard files with forced move override
    mock.mockClipboardFilePaths = ['C:\\Temp\\pasted.png'];
    fireEvent.keyDown(window, { key: 'v', ctrlKey: true, altKey: true });
    await waitFor(() => {
      expect(mock.mockTrashedBatches).toHaveLength(1);
      expect(mock.mockTrashedBatches[0].sources).toEqual(['C:\\Temp\\pasted.png']);
    });

    mock.mockClipboardFilePaths = ['link.png'];
    fireEvent.keyDown(window, { key: 'V', ctrlKey: true, shiftKey: true, altKey: true });
    await waitFor(() => expect(useLibraryStore.getState().allAssets.some((asset) => asset.linkedOriginalPath === 'link.png')).toBe(true));
    expect(mock.mockTrashedBatches).toHaveLength(1);

    // 3. AltGraph does NOT trigger Ctrl+Alt+V paste-and-move
    const altGrEvent = new KeyboardEvent('keydown', {
      key: 'v',
      ctrlKey: true,
      altKey: true,
      bubbles: true,
      cancelable: true,
    });
    vi.spyOn(altGrEvent, 'getModifierState').mockImplementation((mod) => mod === 'AltGraph');
    act(() => {
      window.dispatchEvent(altGrEvent);
    });
    expect(mock.mockTrashedBatches).toHaveLength(1);

    // 4. Plain Ctrl+V prioritizes internal cut assets over clipboard file paths
    useCoordinatorStore.setState({ destination: { type: 'inbox' } });
    useLibraryStore.setState({ cutAssetIds: [asset.id] });
    fireEvent.keyDown(window, { key: 'v', ctrlKey: true });
    await waitFor(() => {
      expect(useLibraryStore.getState().cutAssetIds).toEqual([]);
    });
    expect(mock.mockTrashedBatches).toHaveLength(1);

    // 5. Sync content conflict event surfaces canonical warning toast
    act(() => {
      mock.emitSyncContentConflictsResolved(1);
    });
    await waitFor(() => {
      expect(useCoordinatorStore.getState().toasts.at(-1)?.message).toBe(
        '发现同步冲突，已把两个版本都保留在「历史版本」里',
      );
    });
  });

  it('distinguishes Ctrl+V vs Ctrl+Alt+V in TopEdgeDropShelf without AltGr misfire', async () => {
    mock.mockClipboardFilePaths = ['C:\\Temp\\shelf.png'];
    render(<TopEdgeDropShelf />);

    fireEvent.keyDown(window, { key: 'v', ctrlKey: true });
    await waitFor(() => {
      expect(mock.mockCollectClipboardWithModeCalls).toHaveLength(1);
      expect(mock.mockCollectClipboardWithModeCalls[0].overrideMode).toBeNull();
    });

    fireEvent.keyDown(window, { key: 'v', ctrlKey: true, altKey: true });
    await waitFor(() => {
      expect(mock.mockCollectClipboardWithModeCalls).toHaveLength(2);
      expect(mock.mockCollectClipboardWithModeCalls[1].overrideMode).toBe('move');
    });

    const altGrEv = new KeyboardEvent('keydown', {
      key: 'v',
      ctrlKey: true,
      altKey: true,
      bubbles: true,
      cancelable: true,
    });
    vi.spyOn(altGrEv, 'getModifierState').mockImplementation((m) => m === 'AltGraph');
    act(() => {
      window.dispatchEvent(altGrEv);
    });
    expect(mock.mockCollectClipboardWithModeCalls).toHaveLength(2);
  });

  it('persists localImportMode & renameFileWithTitle across LibrarySettingsPane and OnboardingStudio', async () => {
    const { unmount } = render(<LibrarySettingsPane />);
    expect(screen.getByText('本地文件导入方式')).toBeInTheDocument();
    expect(screen.getByText('移动：核对一致后把原文件移到系统回收站；连接：原文件保留在原处，仅云同步时上传')).toBeInTheDocument();
    expect(screen.getByText('改标题时同时重命名文件')).toBeInTheDocument();

    fireEvent.click(screen.getByRole('radio', { name: '连接' }));
    await waitFor(() => expect(mock.mockAppPreferences.localImportMode).toBe('link'));
    fireEvent.click(screen.getByRole('radio', { name: '移动' }));
    fireEvent.click(screen.getByRole('radio', { name: '总是' }));
    await waitFor(() => {
      expect(mock.mockAppPreferences).toEqual({
        localImportMode: 'move',
        renameFileWithTitle: 'always',
        autostartSilent: true,
      });
    });
    unmount();

    useCoordinatorStore.setState({ onboardingOpen: true, onboardingStep: 0 });
    render(<OnboardingStudio />);
    expect(screen.getByText('拖入本地文件时')).toBeInTheDocument();
    fireEvent.click(screen.getByRole('radio', { name: '连接' }));
    await waitFor(() => expect(mock.mockAppPreferences.localImportMode).toBe('link'));
    fireEvent.click(screen.getByRole('radio', { name: '复制' }));
    await waitFor(() => {
      expect(mock.mockAppPreferences.localImportMode).toBe('copy');
    });
  });
});
