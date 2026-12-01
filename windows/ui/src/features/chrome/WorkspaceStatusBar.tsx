import React, { useRef, useState } from 'react';
import { Button, Popover, Tooltip } from '../../design-system';
import { useCoordinatorStore, useLibraryStore, useSyncAIStore } from '../../stores';
import { wireDateToMs, type DriveTransportMode, type SyncStatus } from '../../types/domain';

function formatRelativeSyncTime(value: SyncStatus['lastSyncedAt']): string {
  const ms = wireDateToMs(value);
  if (!ms) return '尚未同步';
  const elapsedSec = Math.max(0, Math.floor((Date.now() - ms) / 1000));
  if (elapsedSec < 15) return '刚刚';
  if (elapsedSec < 60) return `${elapsedSec} 秒前`;
  if (elapsedSec < 3600) return `${Math.floor(elapsedSec / 60)} 分钟前`;
  if (elapsedSec < 86400) return `${Math.floor(elapsedSec / 3600)} 小时前`;
  const date = new Date(ms);
  const month = String(date.getMonth() + 1).padStart(2, '0');
  const day = String(date.getDate()).padStart(2, '0');
  const hour = String(date.getHours()).padStart(2, '0');
  const minute = String(date.getMinutes()).padStart(2, '0');
  return `${month}-${day} ${hour}:${minute}`;
}

function syncModeLabel(mode: DriveTransportMode): string {
  switch (mode) {
    case 'directAPIWithGDirect':
      return 'Google Drive';
    case 'iCloudDrive':
      return 'iCloud Drive';
    case 'webDAV':
      return 'WebDAV';
    case 'gdirectMount':
      return 'Drive 挂载';
    default:
      return '本地保存';
  }
}

/**
 * Compact single-line status label designed for the fixed-width status bar slot.
 * Never uses middle-dot separators or variable multi-segment strings that cause jitter.
 */
function compactSyncSlotLabel(
  status: SyncStatus | null,
  syncing: boolean,
  mode: DriveTransportMode,
): string {
  if (!status) {
    if (syncing) return '同步中…';
    return mode === 'localOnly' ? '本地保存' : '尚未同步';
  }
  const percent =
    status.progressFraction != null ? ` ${Math.round(status.progressFraction * 100)}%` : '';
  if (status.phase === 'scanning') return `扫描中${percent}`;
  if (status.phase === 'merging') return `整理中${percent}`;
  if (typeof status.phase === 'object') {
    if ('uploading' in status.phase) {
      const { completed, total } = status.phase.uploading;
      return total > 0 ? `上传 ${completed}/${total}` : `上传中${percent}`;
    }
    if ('downloading' in status.phase) {
      const { completed, total } = status.phase.downloading;
      return total > 0 ? `拉取 ${completed}/${total}` : `拉取中${percent}`;
    }
    if ('error' in status.phase) return '同步异常';
  }
  if (syncing) return '同步中…';
  const backendCount = status.backendStatuses?.filter((backend) => backend.isEnabled).length ?? 0;
  if (backendCount <= 1 && mode === 'localOnly') return '本地保存';
  if (status.pendingOpCount > 0) return `待传 ${status.pendingOpCount} 项`;
  return status.lastSyncedAt ? '已同步' : '尚未同步';
}

function detailedSyncHeadline(
  status: SyncStatus | null,
  syncing: boolean,
  mode: DriveTransportMode,
): string {
  const compact = compactSyncSlotLabel(status, syncing, mode);
  if (mode === 'localOnly') return '本地存储模式';
  const backendCount = status?.backendStatuses?.filter((backend) => backend.isEnabled).length ?? 0;
  const backendName = backendCount > 1 ? `多后端同步（${backendCount}）` : syncModeLabel(mode);
  if (compact === '已同步' || compact === '尚未同步' || compact.startsWith('待传')) {
    return `${backendName} — ${compact}`;
  }
  return compact;
}

const SyncRingGlyph: React.FC<{
  busy: boolean;
  syncError: boolean;
  pending: number;
  localOnly: boolean;
  hasStatus: boolean;
  fraction: number | null | undefined;
}> = ({ busy, syncError, pending, localOnly, hasStatus, fraction }) => {
  if (busy) {
    const r = 5.5;
    const circumference = 2 * Math.PI * r;
    const determinate = fraction != null && Number.isFinite(fraction);
    const clamped = determinate ? Math.max(0.08, Math.min(1, fraction!)) : 0.3;
    const dashOffset = circumference * (1 - clamped);
    return (
      <svg
        aria-hidden="true"
        viewBox="0 0 16 16"
        className={[
          'w-3.5 h-3.5 shrink-0',
          determinate ? '-rotate-90' : 'animate-spin motion-reduce:animate-none',
        ].join(' ')}
      >
        <circle
          cx="8"
          cy="8"
          r={r}
          fill="none"
          stroke="currentColor"
          strokeWidth="1.75"
          className="text-[var(--win-stroke-control)]"
        />
        <circle
          cx="8"
          cy="8"
          r={r}
          fill="none"
          stroke="currentColor"
          strokeWidth="1.75"
          strokeLinecap="round"
          strokeDasharray={circumference}
          strokeDashoffset={dashOffset}
          className="text-[var(--accent)] transition-[stroke-dashoffset] duration-150"
        />
      </svg>
    );
  }

  const dotColor = syncError
    ? 'bg-[var(--danger)]'
    : pending > 0
      ? 'bg-[var(--warning)]'
      : localOnly || !hasStatus
        ? 'bg-[var(--text-tertiary)]'
        : 'bg-[var(--success)]';

  return (
    <span aria-hidden="true" className="w-3.5 h-3.5 shrink-0 inline-flex items-center justify-center">
      <span className={`w-2 h-2 rounded-full ${dotColor}`} />
    </span>
  );
};

export const WorkspaceStatusBar: React.FC<{ showGalleryCounts: boolean }> = ({ showGalleryCounts }) => {
  const openSettings = useCoordinatorStore((state) => state.openSettings);
  const selectionCount = useCoordinatorStore((state) => state.selectedAssetIds.length);
  const assetCount = useLibraryStore((state) => state.assets.length);
  const loading = useLibraryStore((state) => state.loading);
  const syncConfig = useSyncAIStore((state) => state.syncConfig);
  const syncStatus = useSyncAIStore((state) => state.syncStatus);
  const syncing = useSyncAIStore((state) => state.syncing);
  const syncNow = useSyncAIStore((state) => state.syncNow);
  const refreshSyncAndCache = useSyncAIStore((state) => state.refreshSyncAndCache);
  const [open, setOpen] = useState(false);
  const anchorRef = useRef<HTMLButtonElement>(null);

  const mode = syncConfig?.mode ?? syncStatus?.activeMode ?? 'localOnly';
  const localOnly = mode === 'localOnly';
  const phase = syncStatus?.phase;
  const syncError = typeof phase === 'object' && 'error' in phase;
  const busy = syncing || (phase != null && phase !== 'idle' && !syncError);
  const pending = syncStatus?.pendingOpCount ?? 0;
  const fraction = syncStatus?.progressFraction;
  const compactLabel = compactSyncSlotLabel(syncStatus, syncing, mode);
  const headline = detailedSyncHeadline(syncStatus, syncing, mode);
  const backendCount = syncStatus?.backendStatuses?.filter((b) => b.isEnabled).length ?? 0;
  const modeSummary = backendCount > 1 ? `多后端同步（${backendCount}）` : syncModeLabel(mode);
  const tooltipSummary = (() => {
    if (localOnly) return '本地存储模式（点击配置云端同步）';
    if (syncError) return `${modeSummary}：${syncStatus?.lastError || '同步异常，点击查看详情'}`;
    if (busy) {
      const detail = syncStatus?.currentDetail ? `（${syncStatus.currentDetail}）` : '';
      return `${modeSummary}：${compactLabel}${detail}`;
    }
    const lastTime = formatRelativeSyncTime(syncStatus?.lastSyncedAt);
    if (pending > 0) return `${modeSummary}：待传 ${pending} 项，上次同步 ${lastTime}`;
    return `${modeSummary}：${compactLabel}，上次同步 ${lastTime}`;
  })();

  const count =
    selectionCount > 0
      ? `已选 ${selectionCount.toLocaleString()} 项`
      : `${assetCount.toLocaleString()} 项素材`;

  return (
    <footer
      aria-label="工作区状态栏"
      className="charkle-workspace-status col-span-full row-start-2 flex h-10 min-w-0 items-center justify-between gap-3 border-t border-[var(--win-stroke-divider)] px-4 text-[12px] text-[var(--text-secondary)]"
    >
      <span className="min-w-0 truncate charkle-tabular">
        {showGalleryCounts && !loading ? count : null}
      </span>

      <Tooltip content={tooltipSummary} side="top" disabled={open}>
        <button
          ref={anchorRef}
          type="button"
          data-testid="workspace-sync-status-btn"
          data-sync-busy={busy ? 'true' : 'false'}
          aria-label="同步状态"
          aria-expanded={open}
          onClick={() => {
            setOpen(!open);
            if (!open) void refreshSyncAndCache();
          }}
          className={[
            'charkle-pressable inline-flex h-7 w-[124px] shrink-0 items-center justify-start gap-2 rounded-[var(--win-radius-control)] px-2.5 cursor-pointer',
            'focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]',
            open ? 'bg-[var(--win-subtle-active)]' : 'hover:bg-[var(--win-subtle-hover)]',
            syncError ? 'text-[var(--danger)]' : 'hover:text-[var(--text-primary)]',
          ].join(' ')}
        >
          <SyncRingGlyph
            busy={busy}
            syncError={syncError}
            pending={pending}
            localOnly={localOnly}
            hasStatus={syncStatus != null}
            fraction={fraction}
          />
          <span className="min-w-0 flex-1 truncate text-left charkle-tabular">{compactLabel}</span>
        </button>
      </Tooltip>

      <Popover open={open} onOpenChange={setOpen} anchorEl={anchorRef.current} placement="top-end" className="w-[296px] p-3.5">
        <div className="flex flex-col gap-3 text-[12px]">
          <div>
            <div className="flex items-center justify-between gap-2">
              <span className="text-[13px] font-semibold text-[var(--text-primary)] truncate">
                {headline}
              </span>
              {busy && fraction != null && (
                <span className="text-[11px] font-semibold charkle-tabular text-[var(--accent)]">
                  {Math.round(fraction * 100)}%
                </span>
              )}
            </div>
            <div className="text-[11px] text-[var(--text-secondary)]">{modeSummary}</div>
          </div>

          {busy && (
            <div className="flex flex-col gap-1.5">
              <div className="h-1.5 w-full rounded-full bg-[var(--bg-subtle)] overflow-hidden">
                <div
                  className="h-full bg-[var(--accent)] rounded-full transition-transform duration-150 origin-left"
                  style={{ transform: `scaleX(${Math.max(0.08, Math.min(1, fraction ?? 0.35))})` }}
                />
              </div>
              {syncStatus?.currentDetail && (
                <div className="text-[11px] text-[var(--text-secondary)] truncate">
                  {syncStatus.currentDetail}
                </div>
              )}
            </div>
          )}

          {!busy && syncStatus?.lastError && (
            <div className="p-2.5 rounded-[var(--win-radius-control)] bg-[var(--danger-soft)] text-[11.5px] text-[var(--danger)] leading-relaxed charkle-wrap-safe">
              {syncStatus.lastError}
            </div>
          )}

          <div className="p-2.5 rounded-[var(--win-radius-card)] bg-[var(--win-layer-default)] border border-[var(--win-stroke-card)] flex flex-col gap-1.5">
            <div className="flex items-center justify-between gap-2">
              <span className="text-[var(--text-secondary)]">上次同步</span>
              <span className="font-medium text-[var(--text-primary)] charkle-tabular">
                {localOnly ? '仅本地保存' : formatRelativeSyncTime(syncStatus?.lastSyncedAt)}
              </span>
            </div>
            <div className="flex items-center justify-between gap-2">
              <span className="text-[var(--text-secondary)]">本地待传队列</span>
              <span className={pending > 0 ? 'font-medium charkle-tabular text-[var(--warning)]' : 'text-[var(--text-secondary)]'}>
                {pending > 0 ? `${pending} 项` : '已清空'}
              </span>
            </div>
          </div>

          <div className="flex items-center gap-2">
            {!localOnly && (
              <Button variant="accent" size="xs" disabled={busy} onClick={() => void syncNow()} className="flex-1 justify-center">
                {busy ? '同步中…' : '立即同步'}
              </Button>
            )}
            <Button
              variant={localOnly ? 'accent' : 'standard'}
              size="xs"
              onClick={() => {
                setOpen(false);
                openSettings('sync');
              }}
              className={localOnly ? 'flex-1 justify-center' : ''}
            >
              {localOnly ? '配置云端同步…' : '存储设置…'}
            </Button>
          </div>
        </div>
      </Popover>
    </footer>
  );
};
