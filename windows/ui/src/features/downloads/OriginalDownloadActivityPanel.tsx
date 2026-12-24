import React, { useEffect, useState } from 'react';
import { ArrowDownload16Regular, Dismiss16Regular } from '@fluentui/react-icons';
import {
  AnimatePresence,
  Button,
  CharkleDisclosureGroup,
  m,
  WIN_TRANSITION_EXIT,
  WIN_TRANSITION_FAST,
} from '../../design-system';
import {
  useCoordinatorStore,
  useLibraryStore,
  useOriginalDownloadStore,
} from '../../stores';
import {
  createDefaultFilterCriteria,
  formatChineseDuration,
  formatDownloadBytes,
  middleTruncateFileName,
  type OriginalDownloadBatchSnapshot,
  type OriginalDownloadItemSnapshot,
} from '../../types/domain';

function formatItemStatus(item: OriginalDownloadItemSnapshot): string {
  switch (item.deliveryStatus?.kind) {
    case 'writeFailed':
      return '写入失败（' + item.deliveryStatus.detail + '）';
    case 'savedWithDifferentName':
      return '目标位置已有同名文件，已另存为「' + item.deliveryStatus.detail + '」';
    case 'timedOut':
      return '交付超时';
    case 'cancelled':
      return '已取消';
    case 'delivered':
      return '已交付';
  }
  switch (item.status) {
    case 'waiting':
      return '等待';
    case 'downloading':
      return '下载中';
    case 'completed':
      return '已下载';
    case 'failed':
      return `失败（${item.failureReason?.trim() || '原文件下载失败'}）`;
    case 'cancelled':
      return '已取消';
  }
}

function itemTotalBytes(item: OriginalDownloadItemSnapshot): number {
  const expected = item.expected ?? 0;
  if (expected > 0) return expected;
  return Math.max(0, item.size ?? 0);
}

const DetailRows: React.FC<{ items: OriginalDownloadItemSnapshot[] }> = ({ items }) => (
  <div
    className="overflow-y-auto charkle-scroll flex flex-col gap-1.5 pr-0.5"
    style={{ maxHeight: `${Math.min(items.length, 6) * 23}px` }}
  >
    {items.map((item) => (
      <div
        key={item.id}
        className="flex items-baseline justify-between gap-2 text-[12px] leading-[16px]"
      >
        <span
          className="text-[var(--text-primary)] truncate min-w-0"
          title={item.name}
        >
          {middleTruncateFileName(item.name, 30)}
        </span>
        <span title={formatItemStatus(item)} className="text-[var(--text-secondary)] text-right shrink-0 max-w-[55%] truncate">
          {formatItemStatus(item)}
        </span>
      </div>
    ))}
  </div>
);

interface BatchCardProps {
  batch: OriginalDownloadBatchSnapshot;
  nowMs: number;
  expanded: boolean;
  onExpandedChange: (open: boolean) => void;
  onCancel: (batchId: string) => void;
  onRetry: (batchId: string) => void;
  onDismiss: (batchId: string) => void;
  onSelectFailed: (assetIds: string[]) => void;
}

const DownloadBatchCard: React.FC<BatchCardProps> = ({
  batch,
  nowMs,
  expanded,
  onExpandedChange,
  onCancel,
  onRetry,
  onDismiss,
  onSelectFailed,
}) => {
  const hasBytes = batch.items.some((i) => i.receivedByteProgress);
  const totalBytes = batch.items.reduce((acc, i) => acc + itemTotalBytes(i), 0);
  const transferredBytes = batch.items.reduce((acc, i) => acc + Math.max(0, i.bytes ?? 0), 0);
  const useBytes =
    hasBytes && batch.items.length > 0 && batch.items.every((i) => itemTotalBytes(i) > 0);

  const completedLabel = `${batch.completedCount}/${batch.items.length} 项`;
  const summaryText = useBytes
    ? `${completedLabel} · ${formatDownloadBytes(transferredBytes)} / ${formatDownloadBytes(totalBytes)}`
    : hasBytes
      ? `${completedLabel} · 已下载 ${formatDownloadBytes(transferredBytes)}`
      : completedLabel;

  const progressValue = useBytes
    ? Math.min(transferredBytes, totalBytes)
    : batch.completedCount;
  const progressMax = Math.max(1, useBytes ? totalBytes : batch.items.length);
  const progressPct = Math.max(0, Math.min(100, (progressValue / progressMax) * 100));

  let rateEtaText: string | null = null;
  if (batch.awaitingDelivery && !batch.hasPendingDownloads) {
    rateEtaText = '正在交付原文件…';
  } else if (batch.hasPendingDownloads && hasBytes && transferredBytes > 0) {
    const elapsedSec = Math.max(1, (nowMs - batch.startedAtMs) / 1000);
    const rate = transferredBytes / elapsedSec;
    if (useBytes && totalBytes > transferredBytes && rate > 0) {
      const remainingSeconds = (totalBytes - transferredBytes) / rate;
      rateEtaText = `${formatDownloadBytes(Math.floor(rate))}/s，约 ${formatChineseDuration(remainingSeconds)}`;
    } else if (rate > 0) {
      rateEtaText = `${formatDownloadBytes(Math.floor(rate))}/s`;
    }
  }

  const activeItems = batch.items.filter((i) => i.status === 'downloading');
  const failedItems = batch.items.filter((i) => i.hasIssue);

  return (
    <m.div
      layout="position"
      initial={{ opacity: 0, y: 10, scale: 0.98 }}
      animate={{ opacity: 1, y: 0, scale: 1, transition: WIN_TRANSITION_FAST }}
      exit={{ opacity: 0, y: 6, scale: 0.98, transition: WIN_TRANSITION_EXIT }}
      data-testid={`original-download-batch-${batch.id}`}
      className="pointer-events-auto win-acrylic rounded-[var(--win-radius-overlay)] p-3 flex flex-col gap-2 text-[var(--text-primary)]"
    >
      {/* Header */}
      <div className="flex items-center justify-between gap-2">
        <div className="flex items-center gap-1.5 min-w-0">
          <ArrowDownload16Regular className="w-4 h-4 text-[var(--accent)] shrink-0" />
          <span className="text-[13px] font-semibold leading-[18px] truncate">
            {batch.sourceLabel}
          </span>
        </div>

        {batch.hasPendingDownloads ? (
          <Button
            variant="subtle"
            size="xs"
            onClick={() => onCancel(batch.id)}
          >
            取消
          </Button>
        ) : !batch.isActive && (
          <button
            type="button"
            aria-label="关闭下载活动"
            onClick={() => onDismiss(batch.id)}
            className="charkle-pressable h-6 w-6 inline-flex items-center justify-center rounded-[var(--win-radius-control)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer shrink-0"
          >
            <Dismiss16Regular className="w-3.5 h-3.5" />
          </button>
        )}
      </div>

      {/* Progress track */}
      <div
        role="progressbar"
        aria-label="原文件下载进度"
        aria-valuemin={0}
        aria-valuemax={progressMax}
        aria-valuenow={progressValue}
        className="w-full h-1.5 rounded-full bg-[var(--bg-subtle)] overflow-hidden"
      >
        <div
          className="h-full rounded-full bg-[var(--accent)] transition-[width] duration-[167ms] ease-[var(--win-ease-out)] motion-reduce:transition-none"
          style={{ width: `${progressPct.toFixed(2)}%` }}
        />
      </div>

      {/* Summary + live rate/ETA */}
      <div className="flex items-center justify-between gap-2 text-[12px] leading-[16px] text-[var(--text-secondary)] charkle-tabular">
        <span className="truncate">{summaryText}</span>
        {rateEtaText && (
          <span className="shrink-0 whitespace-nowrap">{rateEtaText}</span>
        )}
      </div>

      {/* Concurrent active files */}
      {activeItems.length > 0 && (
        <div className="flex flex-col gap-1">
          {activeItems.map((item) => {
            const total = itemTotalBytes(item);
            const showBar = item.receivedByteProgress && total > 0;
            const pct = showBar ? Math.max(0, Math.min(100, (item.bytes / total) * 100)) : 0;
            const elapsedSec =
              item.startedAtMs != null ? Math.max(0, (nowMs - item.startedAtMs) / 1000) : null;
            return (
              <div
                key={item.id}
                className="flex items-center justify-between gap-2.5 text-[12px] leading-[16px]"
              >
                <span
                  className="text-[var(--text-primary)] truncate min-w-0"
                  title={item.name}
                >
                  {middleTruncateFileName(item.name, 28)}
                </span>
                <div className="flex items-center gap-1.5 shrink-0">
                  {showBar ? (
                    <div className="w-[82px] h-1 rounded-full bg-[var(--bg-subtle)] overflow-hidden">
                      <div
                        className="h-full rounded-full bg-[var(--accent)]"
                        style={{ width: `${pct.toFixed(1)}%` }}
                      />
                    </div>
                  ) : (
                    <>
                      <span
                        aria-hidden="true"
                        className="inline-block w-3 h-3 rounded-full border-[1.5px] border-[var(--accent)] border-t-transparent animate-spin motion-reduce:animate-none"
                      />
                      {elapsedSec !== null && (
                        <span className="text-[var(--text-secondary)] charkle-tabular whitespace-nowrap">
                          {formatChineseDuration(elapsedSec)}
                        </span>
                      )}
                    </>
                  )}
                </div>
              </div>
            );
          })}
        </div>
      )}

      {/* Failed items + Retry / Select actions */}
      {failedItems.length > 0 && (
        <div className="flex flex-col gap-2 pt-0.5">
          <DetailRows items={failedItems} />
          <div className="flex items-center gap-2">
            {failedItems.some((i) => i.canRetryDownload) && (
              <Button
                variant="accent"
                size="xs"
                disabled={batch.isActive}
                onClick={() => onRetry(batch.id)}
              >
                重试失败项
              </Button>
            )}
            <Button
              variant="standard"
              size="xs"
              onClick={() => onSelectFailed(failedItems.map((i) => i.id))}
            >
              在画廊中选中失败项
            </Button>
          </div>
        </div>
      )}

      {/* Full-row expandable details */}
      <CharkleDisclosureGroup
        label={<span className="text-[12px] text-[var(--text-secondary)]">下载明细</span>}
        expanded={expanded}
        onExpandedChange={onExpandedChange}
        headerClassName="min-h-[26px] py-1"
        contentClassName="pt-1.5"
      >
        <DetailRows items={batch.items} />
      </CharkleDisclosureGroup>
    </m.div>
  );
};

/**
 * Fluent 2 Acrylic bottom-center floating download activity overlay (`max-width: 440px`).
 * - Persistent while any batch is downloading; retains failed batches for retry/selection.
 * - Automatically lifts above `BatchActionPill`, Ring View bottom pill, or Moodboard dock.
 * - Runs a 1-second clock tick ONLY while at least one batch is active (0% idle CPU).
 */
export const OriginalDownloadActivityPanel: React.FC = () => {
  const batches = useOriginalDownloadStore((s) => s.batches);
  const cancelBatch = useOriginalDownloadStore((s) => s.cancelBatch);
  const retryBatch = useOriginalDownloadStore((s) => s.retryBatch);
  const dismissBatch = useOriginalDownloadStore((s) => s.dismissBatch);

  const selectedCount = useCoordinatorStore((s) => s.selectedAssetIds.length);
  const destination = useCoordinatorStore((s) => s.destination);
  const layoutMode = useCoordinatorStore((s) => s.layoutMode);
  const isModalOverlayActive = useCoordinatorStore(
    (s) =>
      s.settingsOpen ||
      s.onboardingOpen ||
      s.quickLookAssetId !== null ||
      s.jumpOpen ||
      s.captureOpen ||
      s.moodboardGeneratorOpen,
  );

  const [expandedIds, setExpandedIds] = useState<Set<string>>(() => new Set());
  const [nowMs, setNowMs] = useState<number>(() => Date.now());

  const hasActiveBatch = batches.some((b) => b.hasPendingDownloads);

  useEffect(() => {
    if (!hasActiveBatch) return;
    setNowMs(Date.now());
    const timer = window.setInterval(() => {
      setNowMs(Date.now());
    }, 1000);
    return () => window.clearInterval(timer);
  }, [hasActiveBatch]);

  if (batches.length === 0) return null;

  const isMoodboardView =
    destination.type === 'moodboardsHome' || destination.type === 'moodboard';
  const isPinterestView = destination.type === 'pinterest';
  const batchPillVisible =
    selectedCount >= 2 && !isModalOverlayActive && !isMoodboardView && !isPinterestView;
  const ringBottomVisible =
    layoutMode === 'ringGallery' && !isModalOverlayActive && !isMoodboardView && !isPinterestView;
  const moodboardDockVisible = destination.type === 'moodboard' && !isModalOverlayActive;
  const needsBottomLift = batchPillVisible || ringBottomVisible || moodboardDockVisible;

  const handleSelectFailedInGallery = async (assetIds: string[]) => {
    const uniqueIds = Array.from(new Set(assetIds));
    if (uniqueIds.length === 0) return;
    const coord = useCoordinatorStore.getState();
    const lib = useLibraryStore.getState();

    // Ensure gallery is visible and every failed asset is present in the active gallery list.
    const visibleSet = new Set(lib.assets.map((a) => a.id));
    const missingFromCurrent =
      coord.destination.type === 'moodboardsHome' ||
      coord.destination.type === 'moodboard' ||
      coord.destination.type === 'pinterest' ||
      uniqueIds.some((id) => !visibleSet.has(id));

    if (coord.quickLookAssetId !== null) {
      coord.closeQuickLook();
    }
    if (missingFromCurrent) {
      coord.setDestination({ type: 'allItems' }, { preserveSelection: true });
      await lib.setCriteria(createDefaultFilterCriteria(), { type: 'allItems' });
    }
    coord.setSelection(uniqueIds, uniqueIds[0] ?? null);
    if (uniqueIds[0]) {
      coord.requestGalleryReveal({ assetId: uniqueIds[0] });
    }
  };

  return (
    <div
      data-testid="original-download-activity-panel"
      data-bottom-avoidance={needsBottomLift ? 'lifted' : 'default'}
      className={[
        'pointer-events-none fixed left-1/2 -translate-x-1/2 z-[145]',
        'w-[min(440px,calc(100vw-32px))] flex flex-col gap-2',
        'transition-[bottom] duration-[167ms] ease-[var(--win-ease-out)] motion-reduce:transition-none',
        needsBottomLift ? 'bottom-[116px]' : 'bottom-[56px]',
      ].join(' ')}
    >
      <AnimatePresence initial={false}>
        {batches.map((batch) => (
          <DownloadBatchCard
            key={batch.id}
            batch={batch}
            nowMs={nowMs}
            expanded={expandedIds.has(batch.id)}
            onExpandedChange={(open) => {
              setExpandedIds((prev) => {
                const next = new Set(prev);
                if (open) next.add(batch.id);
                else next.delete(batch.id);
                return next;
              });
            }}
            onCancel={(id) => void cancelBatch(id)}
            onRetry={(id) => {
              setExpandedIds((prev) => {
                if (!prev.has(id)) return prev;
                const next = new Set(prev);
                next.delete(id);
                return next;
              });
              void retryBatch(id);
            }}
            onDismiss={(id) => {
              setExpandedIds((prev) => {
                if (!prev.has(id)) return prev;
                const next = new Set(prev);
                next.delete(id);
                return next;
              });
              void dismissBatch(id);
            }}
            onSelectFailed={(ids) => void handleSelectFailedInGallery(ids)}
          />
        ))}
      </AnimatePresence>
    </div>
  );
};
