import { fireEvent, render, screen, waitFor, within } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { AssetCard } from '../features/gallery/AssetCard';
import { QuickLookOverlay } from '../features/quicklook/QuickLookOverlay';
import {
  DEFAULT_INSPECTOR_EXPANDED_GROUPS,
  DEFAULT_INSPECTOR_GROUP_ORDER,
  useCoordinatorStore,
  useLibraryStore,
  useMoodboardStore,
  useSyncAIStore,
} from '../stores';
import { createDefaultFilterCriteria, type AssetRecord } from '../types/domain';

function makeDocAsset(overrides: Partial<AssetRecord> = {}): AssetRecord {
  return {
    id: overrides.id ?? '90000000-0000-4000-8000-000000000001',
    contentHash: overrides.contentHash ?? `hash-${overrides.id ?? '1'}`,
    mediaKind: overrides.mediaKind ?? 'document',
    mimeType: overrides.mimeType ?? 'text/markdown',
    title: overrides.title ?? '年度合作协议',
    fileName: overrides.fileName ?? '年度合作协议_v1.md',
    notes: overrides.notes ?? '',
    rating: overrides.rating ?? 0,
    folderID: overrides.folderID ?? null,
    tags: overrides.tags ?? [],
    suggestedTags: overrides.suggestedTags ?? [],
    dominantColors: overrides.dominantColors ?? [],
    pixelWidth: overrides.pixelWidth ?? 0,
    pixelHeight: overrides.pixelHeight ?? 0,
    fileSizeBytes: overrides.fileSizeBytes ?? 12_400,
    durationSeconds: overrides.durationSeconds ?? null,
    ocrText: overrides.ocrText ?? null,
    aiDescription: overrides.aiDescription ?? null,
    sourceURL: overrides.sourceURL ?? null,
    sourceDomain: overrides.sourceDomain ?? null,
    isTrashed: overrides.isTrashed ?? false,
    pinnedOffline: overrides.pinnedOffline ?? true,
    isLocalOriginalCached: overrides.isLocalOriginalCached ?? true,
    waveformPeaks: overrides.waveformPeaks ?? [],
    richMetadata: overrides.richMetadata ?? { isMarkdown: true },
    createdAt: overrides.createdAt ?? 1_700_000_000,
    updatedAt: overrides.updatedAt ?? 1_700_000_000,
    updatedHLC: overrides.updatedHLC ?? 1,
  };
}

describe('Windows File & Document Version Management (Right Detail Panel + Quick Look Studio)', () => {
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
      quickLookOriginRect: null,
      quickLookVersionDiffRequest: null,
      toasts: [],
    });
    useLibraryStore.setState({
      assets: [],
      allAssets: [],
      versionStacksByGroupId: {},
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

  it('auto-expands 历史版本 in opened file right detail page, supports timeline switch, pin primary, inline metadata edit, exact-version copy, and unstack', async () => {
    const groupId = '91000000-0000-4000-8000-0000000000AA';
    const v1 = makeDocAsset({
      id: '90000000-0000-4000-8000-000000000011',
      title: '合作方案_v1',
      fileName: '合作方案_v1.md',
      createdAt: 1_700_000_100,
      richMetadata: {
        isMarkdown: true,
        versionStack: {
          groupID: groupId,
          versionNumber: 1,
          editorName: '张三',
          changeNote: '初稿',
          isPinnedPrimary: false,
        },
      },
    });
    const v2 = makeDocAsset({
      id: '90000000-0000-4000-8000-000000000012',
      title: '合作方案_v2',
      fileName: '合作方案_v2.md',
      createdAt: 1_700_000_200,
      richMetadata: {
        isMarkdown: true,
        versionStack: {
          groupID: groupId,
          versionNumber: 2,
          parentAssetID: v1.id,
          editorName: '李四',
          changeNote: '更新报价金额',
          isPinnedPrimary: false,
        },
        document: {
          formatFamily: 'markdown',
          pageCount: 2,
          wordCount: 120,
          sheetNames: [],
          hasNativeRevisions: false,
          hasTextLayer: true,
          diffSummary: {
            comparedToAssetID: v1.id,
            addedBlocks: 1,
            removedBlocks: 0,
            modifiedBlocks: 1,
            movedBlocks: 0,
            highRiskNumberChanges: 1,
            highRiskDateChanges: 1,
            minimapBuckets: [0, 1, 0, 2, 0, 0, 0, 0, 0, 0, 0, 0],
          },
        },
      },
    });

    mock.seedAssets([v1, v2]);
    mock.seedDocumentText(v1.id, '交付日期：2026年12月31日\n合同总价：¥50,000');
    mock.seedDocumentText(v2.id, '交付日期：2027年01月15日\n合同总价：¥58,000');
    await useLibraryStore.getState().refreshAll({ type: 'allItems' });

    // Gallery view folds the 2-version stack down to Primary (v2)
    expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual([v2.id]);
    expect(useLibraryStore.getState().versionStacksByGroupId[groupId]?.map((a) => a.id)).toEqual([
      v1.id,
      v2.id,
    ]);

    const copySpy = vi.spyOn(mock, 'copyAssetsToClipboard');

    useCoordinatorStore.getState().openQuickLook(v2.id, null);
    render(<QuickLookOverlay />);

    // Right detail page hosts 历史版本 card expanded by default
    const versionToggle = await screen.findByTestId('inspector-group-toggle-versionHistory');
    expect(versionToggle).toHaveAttribute('aria-expanded', 'true');
    expect(screen.getByTestId('inspector-version-history-section')).toBeInTheDocument();
    expect(screen.getByTestId('quicklook-titlebar-version-badge')).toHaveTextContent('v2/2');

    // Timeline lists both v2 (newest first) and v1
    const rowV2 = screen.getByTestId(`version-row-${v2.id}`);
    const rowV1 = screen.getByTestId(`version-row-${v1.id}`);
    expect(rowV2).toBeInTheDocument();
    expect(rowV1).toBeInTheDocument();
    expect(within(rowV2).getByText('主版')).toBeInTheDocument();

    // Pin v1 as Primary Version directly from timeline
    fireEvent.click(screen.getByTestId(`version-pin-btn-${v1.id}`));
    await waitFor(() => {
      expect(within(screen.getByTestId(`version-row-${v1.id}`)).getByText('主版')).toBeInTheDocument();
    });
    // Gallery folds now to pinned v1!
    expect(useLibraryStore.getState().assets.map((a) => a.id)).toEqual([v1.id]);

    // Click v1 row button to switch active version in Quick Look
    fireEvent.click(within(screen.getByTestId(`version-row-${v1.id}`)).getByText('v1'));
    await waitFor(() => {
      expect(useCoordinatorStore.getState().quickLookAssetId).toBe(v1.id);
    });

    // Inline metadata editing (修改人 + 备注)
    const editorInput = screen.getByTestId('version-editor-input');
    const noteInput = screen.getByTestId('version-note-input');
    fireEvent.change(editorInput, { target: { value: '王五' } });
    fireEvent.change(noteInput, { target: { value: '定稿归档版本' } });
    fireEvent.click(screen.getByTestId('version-meta-save-btn'));

    await waitFor(() => {
      const updatedV1 = useLibraryStore.getState().allAssets.find((a) => a.id === v1.id);
      expect(updatedV1?.richMetadata?.versionStack?.editorName).toBe('王五');
      expect(updatedV1?.richMetadata?.versionStack?.changeNote).toBe('定稿归档版本');
    });

    // Exact-version clipboard copy passes exactVersion = true
    const moreBtn = within(screen.getByTestId(`version-row-${v2.id}`)).getByRole('button', {
      name: /更多操作/,
    });
    fireEvent.click(moreBtn);
    fireEvent.click(await screen.findByText('拷贝此版文件'));
    await waitFor(() => {
      expect(copySpy).toHaveBeenCalledWith([v2.id], { exactVersion: true });
    });

    // Unstack active version (v1) -> leaves v2 standalone
    fireEvent.click(screen.getByTestId('version-unstack-btn'));
    await waitFor(() => {
      const freshV1 = useLibraryStore.getState().allAssets.find((a) => a.id === v1.id);
      expect(freshV1?.richMetadata?.versionStack ?? null).toBeNull();
    });
  });

  it('detects smart version candidate on standalone file and links existing library files via searchable popover', async () => {
    const existing = makeDocAsset({
      id: '90000000-0000-4000-8000-000000000021',
      title: '季度预算表_v1',
      fileName: '季度预算表_v1.md',
      createdAt: 1_700_000_100,
    });
    const incoming = makeDocAsset({
      id: '90000000-0000-4000-8000-000000000022',
      title: '季度预算表_v2_财务修订',
      fileName: '季度预算表_v2_财务修订.md',
      createdAt: 1_700_000_200,
    });
    const otherDoc = makeDocAsset({
      id: '90000000-0000-4000-8000-000000000023',
      title: '设计规范手册',
      fileName: '设计规范手册.md',
      createdAt: 1_700_000_300,
    });

    mock.seedAssets([existing, incoming, otherDoc]);
    await useLibraryStore.getState().refreshAll({ type: 'allItems' });

    useCoordinatorStore.getState().openQuickLook(incoming.id, null);
    render(<QuickLookOverlay />);

    // Smart candidate banner detects stem match with existing v1 (clean stripped title)
    const banner = await screen.findByTestId('version-candidate-banner');
    expect(banner.textContent).toContain('季度预算表');

    // Accept candidate -> merges into 2-version stack
    fireEvent.click(within(banner).getByRole('button', { name: /归入版本/ }));
    await waitFor(() => {
      const freshIncoming = useLibraryStore.getState().allAssets.find((a) => a.id === incoming.id);
      expect(freshIncoming?.richMetadata?.versionStack?.groupID).toBeTruthy();
      expect(freshIncoming?.richMetadata?.versionStack?.versionNumber).toBe(2);
    });

    // Also test linking another library document via searchable popover from header "+ 添加"
    fireEvent.click(screen.getByTestId('inspector-version-header-add-btn'));
    fireEvent.click(await screen.findByText('关联库内文件…'));
    const searchInput = await screen.findByRole('textbox', { name: '搜索可关联文件' });
    fireEvent.change(searchInput, { target: { value: '设计规范' } });
    fireEvent.click(await screen.findByTestId(`version-link-candidate-${otherDoc.id}`));

    await waitFor(() => {
      const freshOther = useLibraryStore.getState().allAssets.find((a) => a.id === otherDoc.id);
      const freshIncoming = useLibraryStore.getState().allAssets.find((a) => a.id === incoming.id);
      expect(freshOther?.richMetadata?.versionStack?.groupID).toBe(
        freshIncoming?.richMetadata?.versionStack?.groupID,
      );
    });
  });

  it('launches DocumentVersionStudio Diff & Scheme B 2-Way Merge directly from the right detail page and synthesizes v3', async () => {
    const groupId = '92000000-0000-4000-8000-0000000000BB';
    const v1 = makeDocAsset({
      id: '90000000-0000-4000-8000-000000000031',
      title: '产品规格书_v1',
      fileName: '产品规格书_v1.md',
      createdAt: 1_700_000_100,
      richMetadata: {
        isMarkdown: true,
        versionStack: {
          groupID: groupId,
          versionNumber: 1,
          editorName: '研发A',
          isPinnedPrimary: false,
        },
      },
    });
    const v2 = makeDocAsset({
      id: '90000000-0000-4000-8000-000000000032',
      title: '产品规格书_v2',
      fileName: '产品规格书_v2.md',
      createdAt: 1_700_000_200,
      richMetadata: {
        isMarkdown: true,
        versionStack: {
          groupID: groupId,
          versionNumber: 2,
          parentAssetID: v1.id,
          editorName: '产品B',
          isPinnedPrimary: false,
        },
      },
    });

    mock.seedAssets([v1, v2]);
    mock.seedDocumentText(
      v1.id,
      '上线日期：2026年12月01日\n\n目标预算：¥80,000\n\n公共条款：严格遵守质量门禁。',
    );
    mock.seedDocumentText(
      v2.id,
      '上线日期：2026年12月20日\n\n目标预算：¥95,000\n\n公共条款：严格遵守质量门禁。',
    );
    await useLibraryStore.getState().refreshAll({ type: 'allItems' });

    useCoordinatorStore.getState().openQuickLook(v2.id, null);
    render(<QuickLookOverlay />);

    // Click "对比差异" button in the right detail page
    fireEvent.click(await screen.findByTestId('version-compare-btn'));

    // Studio enters Diff mode (Continuous Paper Diff by default)
    const diffView = await screen.findByTestId('document-studio-diff-view');
    expect(diffView).toBeInTheDocument();
    expect(await screen.findByTestId('diff-continuous-paper')).toBeInTheDocument();

    // Switch to Lockstep 2-Column Split diff view
    fireEvent.click(screen.getByRole('radio', { name: '双栏' }));
    expect(await screen.findByTestId('diff-split-sheet')).toBeInTheDocument();

    // High-Risk Radar number filter works
    const numberChip = screen.getByTestId('diff-filter-number');
    fireEvent.click(numberChip);
    expect(screen.getByTestId('diff-split-sheet').textContent).toContain('95,000');

    // Switch to Scheme B 2-Way Merge mode
    fireEvent.click(screen.getByRole('radio', { name: '合并' }));
    const mergeView = await screen.findByTestId('document-studio-merge-view');
    expect(mergeView).toBeInTheDocument();

    // Default change note input MUST start completely empty
    const mergeNoteInput = screen.getByTestId('merge-note-input') as HTMLInputElement;
    expect(mergeNoteInput.value).toBe('');

    // Collapsible live merge preview expands on click
    fireEvent.click(screen.getByTestId('merge-preview-toggle'));
    expect(await screen.findByTestId('merge-preview-content')).toBeInTheDocument();

    // Save synthesized v3
    fireEvent.click(screen.getByTestId('merge-save-new-version-btn'));
    await waitFor(() => {
      expect(useLibraryStore.getState().versionStacksByGroupId[groupId]?.length).toBe(3);
    });

    // Studio switches cleanly to the newly synthesized v3!
    const v3 = useLibraryStore.getState().versionStacksByGroupId[groupId]![2]!;
    expect(v3.richMetadata?.versionStack?.versionNumber).toBe(3);
    expect(v3.richMetadata?.versionStack?.changeNote ?? null).toBeNull();
    expect(useCoordinatorStore.getState().quickLookAssetId).toBe(v3.id);
  });

  it('opens VisualVersionCompare (Side-by-Side & Curtain Wipe) for stacked images and shows AssetCard badge', async () => {
    const groupId = '93000000-0000-4000-8000-0000000000CC';
    const img1 = makeDocAsset({
      id: '90000000-0000-4000-8000-000000000041',
      mediaKind: 'image',
      mimeType: 'image/png',
      title: '海报设计_v1',
      fileName: '海报设计_v1.png',
      pixelWidth: 1200,
      pixelHeight: 800,
      richMetadata: {
        versionStack: { groupID: groupId, versionNumber: 1, isPinnedPrimary: false },
      },
    });
    const img2 = makeDocAsset({
      id: '90000000-0000-4000-8000-000000000042',
      mediaKind: 'image',
      mimeType: 'image/png',
      title: '海报设计_v2',
      fileName: '海报设计_v2.png',
      pixelWidth: 1200,
      pixelHeight: 800,
      richMetadata: {
        versionStack: {
          groupID: groupId,
          versionNumber: 2,
          parentAssetID: img1.id,
          isPinnedPrimary: false,
        },
      },
    });

    mock.seedAssets([img1, img2]);
    await useLibraryStore.getState().refreshAll({ type: 'allItems' });

    // 1. AssetCard displays compact version badge v2
    const { unmount } = render(
      <AssetCard
        asset={img2}
        selected={false}
        orderedIds={[img2.id]}
        width={220}
        height={160}
      />,
    );
    expect(screen.getByTestId('asset-card-version-badge')).toHaveTextContent('v2');
    unmount();

    // 2. Quick Look + right detail panel "对比差异" opens VisualVersionCompare
    useCoordinatorStore.getState().openQuickLook(img2.id, null);
    render(<QuickLookOverlay />);

    fireEvent.click(await screen.findByTestId('version-compare-btn'));
    const visualCompare = await screen.findByTestId('quicklook-visual-version-compare');
    expect(visualCompare).toBeInTheDocument();

    // Switch to Curtain Wipe mode
    fireEvent.click(screen.getByRole('radio', { name: '卷帘' }));
    expect(screen.getByTestId('visual-compare-curtain')).toBeInTheDocument();

    // Exit back to single image view
    fireEvent.click(screen.getByRole('button', { name: '返回单图' }));
    await waitFor(() => {
      expect(screen.queryByTestId('quicklook-visual-version-compare')).toBeNull();
    });
  });
});
