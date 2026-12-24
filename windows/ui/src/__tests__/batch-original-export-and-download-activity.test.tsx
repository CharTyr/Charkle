import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import {
  InMemoryMockTransport,
  setTransport,
  type CharkleEventHandlers,
} from '../api/transport';
import { OriginalDownloadActivityPanel } from '../features/downloads/OriginalDownloadActivityPanel';
import { TopEdgeDropShelf } from '../features/shelf/TopEdgeDropShelf';
import {
  useCoordinatorStore,
  useLibraryStore,
  useOriginalDownloadStore,
} from '../stores';
import {
  createDefaultFilterCriteria,
  formatChineseDuration,
  formatClipboardCopyFeedback,
  formatDownloadBytes,
  middleTruncateFileName,
  normalizeClipboardCopyResult,
  type AssetRecord,
  type OriginalDownloadBatchSnapshot,
} from '../types/domain';

function makeAsset(id: string, title: string): AssetRecord {
  return {
    id,
    contentHash: `hash-${id}`,
    mediaKind: 'image',
    mimeType: 'image/png',
    title,
    fileName: `${title}.png`,
    notes: '',
    rating: 0,
    folderID: null,
    tags: [],
    suggestedTags: [],
    dominantColors: [],
    pixelWidth: 800,
    pixelHeight: 600,
    fileSizeBytes: 2_500_000,
    durationSeconds: null,
    ocrText: null,
    aiDescription: null,
    sourceURL: null,
    sourceDomain: null,
    isTrashed: false,
    pinnedOffline: false,
    isLocalOriginalCached: false,
    waveformPeaks: [],
    richMetadata: null,
    createdAt: 1_700_000_000,
    updatedAt: 1_700_000_000,
    updatedHLC: 1,
    lastOpenedAt: null,
    driveFileID: `drv-${id}`,
  };
}

describe('Batch Original Export, Unified Clipboard Receipts & Download Activity Panel', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    mock = new InMemoryMockTransport();
    setTransport(mock);
    useOriginalDownloadStore.setState({ batches: [] });
    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      selectedAssetIds: [],
      lastSelectedAssetId: null,
      quickLookAssetId: null,
      toasts: [],
    });
    useLibraryStore.setState({
      assets: [],
      allAssets: [],
      cutAssetIds: [],
      criteria: createDefaultFilterCriteria(),
      bootstrapped: true,
    });
  });

  it('formats pure Chinese durations, bytes, middle-truncated filenames, and exact §2.2 copy receipts', () => {
    expect(formatChineseDuration(0)).toBe('0 秒');
    expect(formatChineseDuration(45)).toBe('45 秒');
    expect(formatChineseDuration(65)).toBe('1 分 5 秒');
    expect(formatChineseDuration(120)).toBe('2 分');
    expect(formatChineseDuration(3660)).toBe('1 小时 1 分');
    expect(formatChineseDuration(7200)).toBe('2 小时');
    expect(formatChineseDuration(65)).not.toMatch(/[hms]/i);

    expect(formatDownloadBytes(512)).toBe('512 B');
    expect(formatDownloadBytes(2000)).toBe('2.0 KB');
    expect(formatDownloadBytes(5_000_000)).toBe('5.0 MB');
    expect(formatDownloadBytes(1_500_000_000)).toBe('1.5 GB');

    const longName = '2026_冬季视觉规范主海报最终终稿导出原件_超大文件名称测试.png';
    const truncated = middleTruncateFileName(longName, 20);
    expect(truncated).toContain('…');
    expect(truncated.endsWith('.png')).toBe(true);
    expect(truncated.length).toBeLessThanOrEqual(20);

    expect(normalizeClipboardCopyResult(3)).toEqual({
      copied: 3,
      failed: 0,
      cancelled: false,
    });

    expect(formatClipboardCopyFeedback({ copied: 5, failed: 0, cancelled: false })).toEqual({
      message: '已拷贝 5 项素材到剪贴板',
      tone: 'success',
    });
    expect(formatClipboardCopyFeedback({ copied: 3, failed: 2, cancelled: false })).toEqual({
      message: '已拷贝 3 项素材到剪贴板；2 项原文件下载失败，未拷贝',
      tone: 'warning',
    });
    expect(formatClipboardCopyFeedback({ copied: 0, failed: 4, cancelled: false })).toEqual({
      message: '原文件下载失败，没有拷贝任何素材',
      tone: 'warning',
    });
    expect(formatClipboardCopyFeedback({ copied: 0, failed: 0, cancelled: true })).toBeNull();
  });

  it('pushes exact §2.2 clipboard receipts from copyAssetsWithFeedback and stays silent on cancel', async () => {
    const spy = vi.spyOn(mock, 'copyAssetsToClipboard');

    // 1. All succeeded
    spy.mockResolvedValueOnce({ copied: 4, failed: 0, cancelled: false });
    await useLibraryStore.getState().copyAssetsWithFeedback(['a1', 'a2', 'a3', 'a4']);
    expect(useCoordinatorStore.getState().toasts.at(-1)?.message).toBe(
      '已拷贝 4 项素材到剪贴板',
    );
    expect(useCoordinatorStore.getState().toasts.at(-1)?.tone).toBe('success');

    // 2. Partial failure (warning)
    spy.mockResolvedValueOnce({ copied: 2, failed: 3, cancelled: false });
    await useLibraryStore.getState().copyAssetsWithFeedback(['a1', 'a2', 'a3', 'a4', 'a5']);
    expect(useCoordinatorStore.getState().toasts.at(-1)?.message).toBe(
      '已拷贝 2 项素材到剪贴板；3 项原文件下载失败，未拷贝',
    );
    expect(useCoordinatorStore.getState().toasts.at(-1)?.tone).toBe('warning');

    // 3. All failed (warning)
    spy.mockResolvedValueOnce({ copied: 0, failed: 2, cancelled: false });
    await useLibraryStore.getState().copyAssetsWithFeedback(['a1', 'a2']);
    expect(useCoordinatorStore.getState().toasts.at(-1)?.message).toBe(
      '原文件下载失败，没有拷贝任何素材',
    );
    expect(useCoordinatorStore.getState().toasts.at(-1)?.tone).toBe('warning');

    // 4. Cancelled / superseded -> completely silent (no new toast!)
    const toastCountBefore = useCoordinatorStore.getState().toasts.length;
    spy.mockResolvedValueOnce({ copied: 0, failed: 0, cancelled: true });
    await useLibraryStore.getState().copyAssetsWithFeedback(['a1']);
    expect(useCoordinatorStore.getState().toasts.length).toBe(toastCountBefore);
  });

  it('renders OriginalDownloadActivityPanel with byte progress, Chinese ETA, expandable details, cancel, and bottom avoidance', async () => {
    const cancelSpy = vi.spyOn(mock, 'cancelOriginalDownloadBatch').mockResolvedValue(undefined);
    const now = Date.now();
    const activeBatch: OriginalDownloadBatchSnapshot = {
      id: 'batch-active-1',
      source: 'drag',
      sourceLabel: '拖出到其他应用',
      startedAtMs: now - 5_000,
      isActive: true,
      awaitingDelivery: true,
      hasPendingDownloads: true,
      completedCount: 1,
      failedCount: 0,
      items: [
        {
          id: 'item-1',
          name: 'completed-hero.png',
          size: 5_000_000,
          status: 'completed',
          deliveryStatus: null,
          canRetryDownload: false,
          hasIssue: false,
          bytes: 5_000_000,
          expected: 5_000_000,
          receivedByteProgress: true,
          failureReason: null,
          startedAtMs: now - 5_000,
        },
        {
          id: 'item-2',
          name: 'downloading-keyvisual.psd',
          size: 5_000_000,
          status: 'downloading',
          deliveryStatus: null,
          canRetryDownload: false,
          hasIssue: false,
          bytes: 2_000_000,
          expected: 5_000_000,
          receivedByteProgress: true,
          failureReason: null,
          startedAtMs: now - 3_000,
        },
        {
          id: 'item-3',
          name: 'queued-poster.png',
          size: 5_000_000,
          status: 'waiting',
          deliveryStatus: null,
          canRetryDownload: false,
          hasIssue: false,
          bytes: 0,
          expected: 5_000_000,
          receivedByteProgress: false,
          failureReason: null,
          startedAtMs: null,
        },
        {
          id: 'item-4',
          name: 'cancelled-draft.png',
          size: 5_000_000,
          status: 'cancelled',
          deliveryStatus: null,
          canRetryDownload: false,
          hasIssue: false,
          bytes: 0,
          expected: 5_000_000,
          receivedByteProgress: false,
          failureReason: null,
          startedAtMs: null,
        },
      ],
    };

    useOriginalDownloadStore.setState({ batches: [activeBatch] });
    render(<OriginalDownloadActivityPanel />);

    const panel = screen.getByTestId('original-download-activity-panel');
    expect(panel).toHaveAttribute('data-bottom-avoidance', 'default');
    expect(screen.getByText('拖出到其他应用')).toBeInTheDocument();
    expect(screen.getByText('1/4 项 · 7.0 MB / 20.0 MB')).toBeInTheDocument();
    // Rate + pure Chinese ETA
    expect(screen.getByText(/\/s，约 .*秒/)).toBeInTheDocument();
    expect(screen.getByText('downloading-keyvisual.psd')).toBeInTheDocument();

    // Bottom avoidance lifts automatically when BatchActionPill (>= 2 selected) is visible
    act(() => {
      useCoordinatorStore.setState({ selectedAssetIds: ['item-1', 'item-2'] });
    });
    expect(screen.getByTestId('original-download-activity-panel')).toHaveAttribute(
      'data-bottom-avoidance',
      'lifted',
    );

    // Full-row expandable 下载明细 reveals fixed Chinese status labels
    const disclosureBtn = screen.getByRole('button', { name: /下载明细/ });
    fireEvent.click(disclosureBtn);
    expect(screen.getByText('已下载')).toBeInTheDocument();
    expect(screen.getByText('下载中')).toBeInTheDocument();
    expect(screen.getByText('等待')).toBeInTheDocument();
    expect(screen.getByText('已取消')).toBeInTheDocument();

    // Cancel active batch
    fireEvent.click(screen.getByRole('button', { name: '取消' }));
    await waitFor(() => {
      expect(cancelSpy).toHaveBeenCalledWith('batch-active-1');
    });
  });

  it('keeps delivery visible, enables retry only for timeouts and preserves write errors', () => {
    const item = {
      id: 'drag-a', name: 'a.png', status: 'completed' as const, size: 12, bytes: 12,
      startedAtMs: null, expected: 12, failureReason: null, receivedByteProgress: true,
      canRetryDownload: false, hasIssue: false, deliveryStatus: null,
    };
    const batch: OriginalDownloadBatchSnapshot = {
      id: 'delivery', source: 'drag', sourceLabel: '拖出到其他应用', startedAtMs: Date.now(),
      isActive: true, hasPendingDownloads: false, awaitingDelivery: true, completedCount: 1,
      failedCount: 0, items: [item],
    };
    useOriginalDownloadStore.setState({ batches: [batch] });
    render(<OriginalDownloadActivityPanel />);
    expect(screen.getByText('正在交付原文件…')).toBeInTheDocument();
    expect(screen.queryByRole('button', { name: /取消|关闭下载活动/ })).toBeNull();
    const failed = { ...item, hasIssue: true };
    const showFailure = (items: OriginalDownloadBatchSnapshot['items']) => {
      act(() => {
        useOriginalDownloadStore.setState({ batches: [{ ...batch, items, isActive: false, awaitingDelivery: false }] });
      });
    };
    showFailure([{ ...failed, deliveryStatus: { kind: 'writeFailed', detail: '磁盘已满' } }]);
    expect(screen.getByText('写入失败（磁盘已满）')).toBeInTheDocument();
    expect(screen.queryByText('重试失败项')).toBeNull();
    expect(screen.getByText('在画廊中选中失败项')).toBeInTheDocument();
    showFailure([{ ...failed, canRetryDownload: true, deliveryStatus: { kind: 'timedOut' } }]);
    expect(screen.getByText('交付超时')).toBeInTheDocument();
    expect(screen.getByRole('button', { name: '重试失败项' })).toBeEnabled();
  });

  it('retains failed batch with 重试失败项, 在画廊中选中失败项, and 关闭下载活动', async () => {
    const failedA = makeAsset('fail-asset-1', '云端海报A');
    const failedB = makeAsset('fail-asset-2', '云端海报B');
    mock.seedAssets([failedA, failedB]);
    useLibraryStore.setState({ assets: [], allAssets: [failedA, failedB] });
    useCoordinatorStore.setState({
      destination: { type: 'moodboardsHome' },
      quickLookAssetId: failedA.id,
      selectedAssetIds: [],
    });

    const retrySpy = vi.spyOn(mock, 'retryOriginalDownloadBatch').mockResolvedValue(undefined);
    const dismissSpy = vi.spyOn(mock, 'dismissOriginalDownloadBatch').mockResolvedValue(undefined);

    const failedBatch: OriginalDownloadBatchSnapshot = {
      id: 'batch-failed-1',
      source: 'copy',
      sourceLabel: '拷贝到剪贴板',
      startedAtMs: Date.now() - 8_000,
      isActive: false,
      awaitingDelivery: false,
      hasPendingDownloads: false,
      completedCount: 1,
      failedCount: 2,
      items: [
        {
          id: 'ok-asset-1',
          name: 'ok.png',
          size: 2_000_000,
          status: 'completed',
          deliveryStatus: null,
          canRetryDownload: false,
          hasIssue: false,
          bytes: 2_000_000,
          expected: 2_000_000,
          receivedByteProgress: true,
          failureReason: null,
          startedAtMs: Date.now() - 8_000,
        },
        {
          id: failedA.id,
          name: '云端海报A.png',
          size: 0,
          status: 'failed',
          deliveryStatus: null,
          canRetryDownload: true,
          hasIssue: true,
          bytes: 0,
          expected: null,
          receivedByteProgress: false,
          failureReason: '网络连接超时',
          startedAtMs: Date.now() - 6_000,
        },
        {
          id: failedB.id,
          name: '云端海报B.png',
          size: 0,
          status: 'failed',
          deliveryStatus: null,
          canRetryDownload: true,
          hasIssue: true,
          bytes: 0,
          expected: null,
          receivedByteProgress: false,
          failureReason: '云端文件不存在',
          startedAtMs: Date.now() - 5_000,
        },
      ],
    };

    useOriginalDownloadStore.setState({ batches: [failedBatch] });
    render(<OriginalDownloadActivityPanel />);

    expect(screen.getByText('拷贝到剪贴板')).toBeInTheDocument();
    expect(screen.getByText('1/3 项 · 已下载 2.0 MB')).toBeInTheDocument();
    expect(screen.getByText('失败（网络连接超时）')).toBeInTheDocument();
    expect(screen.getByText('失败（云端文件不存在）')).toBeInTheDocument();

    // Retry failed items
    fireEvent.click(screen.getByRole('button', { name: '重试失败项' }));
    await waitFor(() => {
      expect(retrySpy).toHaveBeenCalledWith('batch-failed-1');
    });

    // Select failed items in gallery -> switches to allItems, closes Quick Look, selects both IDs
    fireEvent.click(screen.getByRole('button', { name: '在画廊中选中失败项' }));
    await waitFor(() => {
      const coord = useCoordinatorStore.getState();
      expect(coord.destination).toEqual({ type: 'allItems' });
      expect(coord.quickLookAssetId).toBeNull();
      expect(coord.selectedAssetIds).toEqual([failedA.id, failedB.id]);
    });

    // Dismiss card via accessible label 关闭下载活动
    fireEvent.click(screen.getByRole('button', { name: '关闭下载活动' }));
    await waitFor(() => {
      expect(dismissSpy).toHaveBeenCalledWith('batch-failed-1');
    });
  });

  it('displays live background original download progress and completion banner in TopEdgeDropShelf', async () => {
    let capturedHandlers: CharkleEventHandlers | null = null;
    const origSubscribe = mock.subscribeEvents.bind(mock);
    vi.spyOn(mock, 'subscribeEvents').mockImplementation((handlers?: CharkleEventHandlers) => {
      capturedHandlers = handlers ?? null;
      return origSubscribe(handlers);
    });

    render(<TopEdgeDropShelf initialExpanded={true} />);

    await waitFor(() => {
      expect(capturedHandlers?.onOriginalDownloadBackgroundStatus).toBeDefined();
    });

    // Active background download progress while main window is hidden
    act(() => {
      capturedHandlers?.onOriginalDownloadBackgroundStatus?.({
        message: '正在准备原文件 2/5…',
        isActive: true,
      });
    });
    expect(screen.getByTestId('shelf-download-bg-status')).toHaveTextContent(
      '正在准备原文件 2/5…',
    );

    // Completed summary clears active spinner and displays completion banner
    act(() => {
      capturedHandlers?.onOriginalDownloadBackgroundStatus?.({
        message: '已下载 5 项原文件',
        isActive: false,
      });
    });
    expect(screen.queryByTestId('shelf-download-bg-status')).toBeNull();
    expect(screen.getByTestId('shelf-status-banner')).toHaveTextContent('已下载 5 项原文件');

    // Failure summary displays failure count cleanly
    act(() => {
      capturedHandlers?.onOriginalDownloadBackgroundStatus?.({
        message: '2 项原文件下载失败',
        isActive: false,
      });
    });
    expect(screen.getByTestId('shelf-status-banner')).toHaveTextContent('2 项原文件下载失败');
  });
});
