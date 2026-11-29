import { render, screen, waitFor, within } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { AssetCard } from '../features/gallery/AssetCard';
import {
  clearDocumentExcerptCache,
  extractDocumentPreviewSummary,
  isAlphaCapableMediaAsset,
  isInlineDocumentCardAsset,
} from '../features/gallery/documentCardPreview';
import { effectiveAspectRatio } from '../features/gallery/masonryLayout';
import { InspectorView } from '../features/inspector/InspectorView';
import { useCoordinatorStore, useLibraryStore } from '../stores';
import { createDefaultFilterCriteria, type AssetRecord } from '../types/domain';

function makeAsset(overrides: Partial<AssetRecord> = {}): AssetRecord {
  return {
    id: overrides.id ?? '30000000-0000-4000-8000-000000000001',
    contentHash: overrides.contentHash ?? 'hash-docx-1',
    mediaKind: overrides.mediaKind ?? 'document',
    mimeType:
      overrides.mimeType ??
      'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
    title: overrides.title ?? '产品方案评审',
    fileName: overrides.fileName ?? '产品方案评审.docx',
    notes: overrides.notes ?? '',
    tags: overrides.tags ?? [],
    suggestedTags: overrides.suggestedTags ?? [],
    rating: overrides.rating ?? 0,
    pixelWidth: overrides.pixelWidth ?? 0,
    pixelHeight: overrides.pixelHeight ?? 0,
    fileSizeBytes: overrides.fileSizeBytes ?? 24_576,
    dominantColors: overrides.dominantColors ?? [],
    waveformPeaks: overrides.waveformPeaks ?? [],
    pinnedOffline: overrides.pinnedOffline ?? false,
    isLocalOriginalCached: overrides.isLocalOriginalCached ?? true,
    isTrashed: overrides.isTrashed ?? false,
    createdAt: overrides.createdAt ?? 0,
    updatedAt: overrides.updatedAt ?? 1,
    updatedHLC: overrides.updatedHLC ?? 1,
    richMetadata: overrides.richMetadata ?? null,
    ocrText: overrides.ocrText ?? null,
    sourceURL: overrides.sourceURL ?? null,
    sourceDomain: overrides.sourceDomain ?? null,
  };
}

describe('DOCX article/paragraph cards and dark-mode readable frames', () => {
  beforeEach(() => {
    clearDocumentExcerptCache();
    useCoordinatorStore.setState({
      themeMode: 'dark',
      selectedAssetIds: [],
      lastSelectedAssetId: null,
      destination: { type: 'allItems' },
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
  });

  it('renders DOCX card with Word emblem, extracted article heading, main paragraphs, and readable dark-mode border (no shell icon <img>)', () => {
    const transport = new InMemoryMockTransport(true);
    setTransport(transport);

    const docx = makeAsset({
      title: '季度视觉体系升级方案',
      fileName: '季度视觉体系升级方案.docx',
      richMetadata: {
        textExcerpt:
          '深色模式视觉收敛目标\n第一阶段统一画廊卡片可读边框与透明通道缩略图，避免暗色背景下产生刺眼白边。\n第二阶段在 Word 文档图标卡片上直接呈现文章标题与主要段落摘要。',
      },
    });

    const { container } = render(
      <AssetCard
        asset={docx}
        selected={false}
        orderedIds={[docx.id]}
        width={240}
        height={286}
      />,
    );

    const card = container.querySelector(`[data-asset-id="${docx.id}"]`) as HTMLElement;
    expect(card).toBeTruthy();
    expect(card.className).toContain('ring-[var(--win-doc-border)]');
    expect(card.querySelector('img')).toBeNull();

    const docPreview = within(card).getByTestId('asset-card-document-preview');
    expect(docPreview.getAttribute('data-document-format')).toBe('DOCX');
    expect(docPreview.className).toContain('charkle-doc-card');
    expect(within(docPreview).getByText('DOCX')).toBeInTheDocument();
    expect(within(docPreview).getByText('深色模式视觉收敛目标')).toBeInTheDocument();
    expect(
      within(docPreview).getByText(/第一阶段统一画廊卡片可读边框与透明通道缩略图/),
    ).toBeInTheDocument();
    expect(
      within(docPreview).getByText(/第二阶段在 Word 文档图标卡片上直接呈现文章标题与主要段落摘要/),
    ).toBeInTheDocument();
  });

  it('lazily loads and displays article paragraphs for legacy DOCX assets without textExcerpt in both AssetCard and Inspector', async () => {
    const transport = new InMemoryMockTransport(true);
    const readSpy = vi
      .spyOn(transport, 'readAssetTextContent')
      .mockResolvedValue(
        '风扇控制系统\n根据传感器回传温度曲线自动调节 PWM 占空比。\n当温度超过 75℃ 时触发静音预警并记录日志。',
      );
    setTransport(transport);

    const legacyDocx = makeAsset({
      id: '30000000-0000-4000-8000-000000000002',
      contentHash: 'legacy-docx-hash',
      title: '风扇控制系统',
      fileName: '风扇控制系统.DOCX',
      pixelWidth: 1400,
      pixelHeight: 1400,
      richMetadata: null,
    });

    // Legacy square 1400x1400 DOCX still uses portrait 0.84 document proportions
    expect(effectiveAspectRatio(legacyDocx, 0.55, 2.15)).toBeCloseTo(0.84, 3);
    expect(isInlineDocumentCardAsset(legacyDocx)).toBe(true);

    useCoordinatorStore.setState({
      selectedAssetIds: [legacyDocx.id],
      lastSelectedAssetId: legacyDocx.id,
    });
    useLibraryStore.setState({
      assets: [legacyDocx],
      allAssets: [legacyDocx],
    });

    render(
      <>
        <AssetCard
          asset={legacyDocx}
          selected={false}
          orderedIds={[legacyDocx.id]}
          width={240}
          height={286}
        />
        <InspectorView />
      </>,
    );

    const cardPreview = screen.getByTestId('asset-card-document-preview');
    await waitFor(() => {
      expect(
        within(cardPreview).getByText(/根据传感器回传温度曲线自动调节 PWM 占空比/),
      ).toBeInTheDocument();
    });
    expect(
      within(cardPreview).getByText(/当温度超过 75℃ 时触发静音预警并记录日志/),
    ).toBeInTheDocument();

    const inspectorPreview = screen.getByTestId('inspector-document-preview');
    expect(
      within(inspectorPreview).getByText(/根据传感器回传温度曲线自动调节 PWM 占空比/),
    ).toBeInTheDocument();

    // Shared deduplicated cache means AssetCard + Inspector only perform a single IPC read.
    expect(readSpy).toHaveBeenCalledTimes(1);
  });

  it('uses neutral alpha stage and keeps readable outer + inset frame on transparent PNG/SVG assets', () => {
    const transport = new InMemoryMockTransport(true);
    setTransport(transport);

    const transparentPng = makeAsset({
      id: '30000000-0000-4000-8000-000000000003',
      mediaKind: 'image',
      mimeType: 'image/png',
      title: 'Brand Icon Cutout',
      fileName: 'brand-icon.png',
      pixelWidth: 512,
      pixelHeight: 512,
      dominantColors: [{ hex: '#FFFFFF', l: 100, a: 0, b: 0, proportion: 1 }],
    });

    expect(isAlphaCapableMediaAsset(transparentPng)).toBe(true);

    const { container } = render(
      <AssetCard
        asset={transparentPng}
        selected={false}
        orderedIds={[transparentPng.id]}
        width={220}
        height={220}
      />,
    );

    const card = container.querySelector(`[data-asset-id="${transparentPng.id}"]`) as HTMLElement;
    expect(card.className).toContain('ring-[var(--win-card-frame-stroke)]');
    const stage = card.querySelector('[data-alpha-stage="true"]') as HTMLElement;
    expect(stage).toBeTruthy();
    expect(stage.className).toContain('charkle-alpha-stage');
    expect(stage.style.backgroundColor).toBe('');

    const readableFrame = within(card).getByTestId('asset-card-readable-frame');
    expect(readableFrame.className).toContain('ring-[var(--win-card-inset-stroke)]');
  });

  it('extracts concise heading + paragraphs without echoing the filename title', () => {
    const sameTitle = extractDocumentPreviewSummary(
      '架构说明书\n第一段介绍系统分层。\n第二段描述同步协议。',
      '架构说明书',
    );
    expect(sameTitle.articleHeading).toBeNull();
    expect(sameTitle.paragraphs).toEqual(['第一段介绍系统分层。', '第二段描述同步协议。']);

    const distinctHeading = extractDocumentPreviewSummary(
      '2026 年度设计规范\n所有深色模式素材卡保持清晰边框。\n支持自动抽取段落预览。',
      'v3_final',
    );
    expect(distinctHeading.articleHeading).toBe('2026 年度设计规范');
    expect(distinctHeading.paragraphs).toEqual([
      '所有深色模式素材卡保持清晰边框。',
      '支持自动抽取段落预览。',
    ]);
  });

  it('defines readable dark-mode border, document surface, and alpha stage tokens in tokens.css', async () => {
    const fsSpec = 'node:fs';
    const pathSpec = 'node:path';
    const fs = (await import(/* @vite-ignore */ fsSpec)) as {
      readFileSync: (filePath: string, encoding: string) => string;
    };
    const path = (await import(/* @vite-ignore */ pathSpec)) as {
      resolve: (...segments: string[]) => string;
    };
    const cwd = (globalThis as { process?: { cwd: () => string } }).process?.cwd() ?? '.';
    const css = fs.readFileSync(path.resolve(cwd, 'src/design-system/tokens.css'), 'utf8');
    expect(css).toContain('--win-card-frame-stroke: rgba(255, 255, 255, 0.16);');
    expect(css).toContain('--win-card-inset-stroke: rgba(255, 255, 255, 0.14);');
    expect(css).toContain('--win-doc-surface: #1E2027;');
    expect(css).toContain('--win-doc-border: rgba(255, 255, 255, 0.20);');
    expect(css).toContain('.charkle-alpha-stage {');
    expect(css).toContain('.charkle-doc-card {');
  });
});
