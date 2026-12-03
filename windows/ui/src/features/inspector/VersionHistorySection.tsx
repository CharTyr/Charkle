import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  Add16Regular,
  ArrowSwap16Regular,
  BranchFork16Regular,
  Checkmark16Regular,
  Copy16Regular,
  Dismiss16Regular,
  DocumentAdd16Regular,
  DocumentArrowRight16Regular,
  Eye16Regular,
  FolderOpen16Regular,
  Link16Regular,
  MoreHorizontal16Regular,
  Open16Regular,
  Pin16Filled,
  Pin16Regular,
  Search16Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import {
  Button,
  DropdownMenu,
  MenuItem,
  MenuSeparator,
  Popover,
  Tooltip,
  formatBytes,
} from '../../design-system';
import {
  getVersionStackSiblingsFromPool,
  useCoordinatorStore,
  useLibraryStore,
} from '../../stores';
import {
  areMediaKindsStackCompatible,
  cleanVersionEditorName,
  cleanVersionTimelineNote,
  formatVersionShortTimestamp,
  resolvePrimaryVersionAsset,
  totalDiffChangedBlocks,
  type AssetRecord,
  type VersionStackCandidate,
} from '../../types/domain';

export interface VersionHistorySectionProps {
  asset: AssetRecord;
  isQuickLookHosted: boolean;
  /** External trigger nonce incremented when the group header's "关联库内文件" menu item is clicked. */
  openLinkPopoverNonce?: number;
  /** External trigger nonce incremented when the group header's "导入新版本" menu item is clicked. */
  importNewVersionNonce?: number;
}

export const VersionHistorySection: React.FC<VersionHistorySectionProps> = ({
  asset,
  isQuickLookHosted,
  openLinkPopoverNonce = 0,
  importNewVersionNonce = 0,
}) => {
  const transport = getTransport();
  const destination = useCoordinatorStore((s) => s.destination);
  const openQuickLook = useCoordinatorStore((s) => s.openQuickLook);
  const openQuickLookInDiff = useCoordinatorStore((s) => s.openQuickLookInDiff);
  const setSelection = useCoordinatorStore((s) => s.setSelection);
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const allAssets = useLibraryStore((s) => s.allAssets);
  const assets = useLibraryStore((s) => s.assets);
  const detectVersionStackCandidate = useLibraryStore((s) => s.detectVersionStackCandidate);
  const joinVersionStack = useLibraryStore((s) => s.joinVersionStack);
  const setPrimaryVersion = useLibraryStore((s) => s.setPrimaryVersion);
  const unstackVersion = useLibraryStore((s) => s.unstackVersion);
  const updateVersionMetadata = useLibraryStore((s) => s.updateVersionMetadata);
  const importNewVersionForAsset = useLibraryStore((s) => s.importNewVersionForAsset);

  const pool = allAssets.length > 0 ? allAssets : assets;
  const siblings = useMemo(() => {
    const resolved = getVersionStackSiblingsFromPool(pool, asset.id);
    return resolved.length > 0 ? resolved : [asset];
  }, [pool, asset]);

  const primary = useMemo(
    () => resolvePrimaryVersionAsset(siblings) ?? asset,
    [siblings, asset],
  );
  const hasMultiVersion = siblings.length >= 2;
  const hasStackMeta = Boolean(asset.richMetadata?.versionStack) || hasMultiVersion;
  const newestFirstEntries = useMemo(
    () => siblings.map((ver, ascIdx) => ({ ver, ascIdx })).reverse(),
    [siblings],
  );

  // Inline metadata drafts matching macOS InspectorView.swift
  const [editorDraft, setEditorDraft] = useState('');
  const [noteDraft, setNoteDraft] = useState('');
  const [savingMeta, setSavingMeta] = useState(false);
  const [busyAction, setBusyAction] = useState<string | null>(null);

  // Smart candidate detection for standalone files
  const [candidate, setCandidate] = useState<VersionStackCandidate | null>(null);
  const [dismissedCandidateForId, setDismissedCandidateForId] = useState<string | null>(null);

  // Link existing library asset popover
  const [linkPopoverOpen, setLinkPopoverOpen] = useState(false);
  const [linkQuery, setLinkQuery] = useState('');
  const linkAnchorRef = useRef<HTMLDivElement | null>(null);

  // Keep drafts synced when switching version or asset
  useEffect(() => {
    const vMeta = asset.richMetadata?.versionStack;
    const cleanedNote =
      cleanVersionTimelineNote(vMeta?.changeNote, null) ?? vMeta?.changeNote?.trim() ?? '';
    const cleanedEditor =
      cleanVersionEditorName(vMeta?.editorName, null) ?? vMeta?.editorName?.trim() ?? '';
    setEditorDraft(cleanedEditor);
    setNoteDraft(cleanedNote);
  }, [
    asset.id,
    asset.richMetadata?.versionStack?.editorName,
    asset.richMetadata?.versionStack?.changeNote,
  ]);

  // Detect candidate stack sibling for standalone non-trashed files
  useEffect(() => {
    if (asset.isTrashed || hasMultiVersion) {
      setCandidate(null);
      return;
    }
    let cancelled = false;
    void detectVersionStackCandidate({ assetId: asset.id })
      .then((found) => {
        if (!cancelled) {
          setCandidate(found);
        }
      })
      .catch(() => {
        if (!cancelled) setCandidate(null);
      });
    return () => {
      cancelled = true;
    };
  }, [asset.id, asset.isTrashed, hasMultiVersion, detectVersionStackCandidate]);

  const handleImportNewVersion = useCallback(async () => {
    setBusyAction('import');
    try {
      const paths = await transport.pickFilesDialog();
      if (!paths || paths.length === 0) return;
      const updated = await importNewVersionForAsset({
        targetAssetId: asset.id,
        filePaths: paths,
        pinAsPrimary: true,
        destination,
      });
      const newest = updated[updated.length - 1];
      const vNum = newest?.richMetadata?.versionStack?.versionNumber ?? updated.length;
      pushToast({
        message: `已导入并归入历史版本（v${vNum}）`,
        tone: 'success',
      });
      if (isQuickLookHosted && newest) {
        openQuickLook(newest.id, null);
      }
    } catch (err) {
      pushToast({
        message: `导入新版本失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setBusyAction(null);
    }
  }, [
    asset.id,
    destination,
    importNewVersionForAsset,
    isQuickLookHosted,
    openQuickLook,
    pushToast,
    transport,
  ]);

  // React to header action menu triggers from parent InspectorView
  const prevOpenLinkNonceRef = useRef(openLinkPopoverNonce);
  useEffect(() => {
    if (openLinkPopoverNonce !== prevOpenLinkNonceRef.current) {
      prevOpenLinkNonceRef.current = openLinkPopoverNonce;
      setLinkQuery('');
      setLinkPopoverOpen(true);
    }
  }, [openLinkPopoverNonce]);

  const prevImportNonceRef = useRef(importNewVersionNonce);
  useEffect(() => {
    if (importNewVersionNonce !== prevImportNonceRef.current) {
      prevImportNonceRef.current = importNewVersionNonce;
      void handleImportNewVersion();
    }
  }, [importNewVersionNonce, handleImportNewVersion]);

  const siblingIdSet = useMemo(() => new Set(siblings.map((s) => s.id)), [siblings]);

  const linkableAssets = useMemo(() => {
    const q = linkQuery.trim().toLowerCase();
    const currentGid = asset.richMetadata?.versionStack?.groupID ?? null;
    const seenGroups = new Set<string>();
    const results: AssetRecord[] = [];
    for (const item of pool) {
      if (item.isTrashed || siblingIdSet.has(item.id)) continue;
      if (currentGid && item.richMetadata?.versionStack?.groupID === currentGid) continue;
      if (!areMediaKindsStackCompatible(asset.mediaKind, item.mediaKind)) continue;
      const itemGid = item.richMetadata?.versionStack?.groupID;
      if (itemGid) {
        if (seenGroups.has(itemGid)) continue;
        seenGroups.add(itemGid);
      }
      if (
        q &&
        !item.title.toLowerCase().includes(q) &&
        !item.fileName.toLowerCase().includes(q)
      ) {
        continue;
      }
      results.push(item);
      if (results.length >= 24) break;
    }
    return results;
  }, [asset.mediaKind, asset.richMetadata?.versionStack?.groupID, linkQuery, pool, siblingIdSet]);

  const handleOpenDefaultDiff = useCallback(() => {
    if (siblings.length < 2) return;
    let baseId: string;
    let targetId: string;
    if (asset.id !== primary.id) {
      baseId = primary.id;
      targetId = asset.id;
    } else {
      baseId = siblings[siblings.length - 2]!.id;
      targetId = siblings[siblings.length - 1]!.id;
    }
    openQuickLookInDiff({
      assetId: targetId,
      baseAssetId: baseId,
      targetAssetId: targetId,
      mode: 'diff',
    });
  }, [asset.id, openQuickLookInDiff, primary.id, siblings]);

  const handleOpenDiffPair = useCallback(
    (baseId: string, targetId: string) => {
      openQuickLookInDiff({
        assetId: targetId,
        baseAssetId: baseId,
        targetAssetId: targetId,
        mode: 'diff',
      });
    },
    [openQuickLookInDiff],
  );

  const handleSelectVersion = useCallback(
    (ver: AssetRecord) => {
      if (isQuickLookHosted) {
        openQuickLook(ver.id, null);
      } else {
        setSelection([ver.id], ver.id);
        openQuickLook(ver.id, null);
      }
    },
    [isQuickLookHosted, openQuickLook, setSelection],
  );

  const handlePinPrimary = useCallback(
    async (ver: AssetRecord, vNum: number) => {
      setBusyAction(`pin-${ver.id}`);
      try {
        await setPrimaryVersion(ver.id, destination);
        pushToast({ message: `已将 v${vNum} 设为主版本`, tone: 'success' });
      } catch (err) {
        pushToast({
          message: `设置主版本失败：${err instanceof Error ? err.message : String(err)}`,
          tone: 'error',
        });
      } finally {
        setBusyAction(null);
      }
    },
    [destination, pushToast, setPrimaryVersion],
  );

  const handleUnstack = useCallback(
    async (target: AssetRecord) => {
      setBusyAction(`unstack-${target.id}`);
      try {
        await unstackVersion(target.id, destination);
        pushToast({ message: '已拆分为独立素材', tone: 'info' });
      } catch (err) {
        pushToast({
          message: `拆分失败：${err instanceof Error ? err.message : String(err)}`,
          tone: 'error',
        });
      } finally {
        setBusyAction(null);
      }
    },
    [destination, pushToast, unstackVersion],
  );

  const handleCommitMeta = useCallback(async () => {
    const editor = editorDraft.trim();
    const note = noteDraft.trim();
    const vNum = asset.richMetadata?.versionStack?.versionNumber ?? 1;
    const label = editor ? `v${vNum} (${editor})` : null;
    setSavingMeta(true);
    try {
      await updateVersionMetadata({
        assetId: asset.id,
        versionLabel: label,
        editorName: editor || null,
        changeNote: note || null,
        destination,
      });
      pushToast({ message: '已更新版本修订记录', tone: 'success', durationMs: 2200 });
    } catch (err) {
      pushToast({
        message: `保存版本备注失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setSavingMeta(false);
    }
  }, [
    asset.id,
    asset.richMetadata?.versionStack?.versionNumber,
    destination,
    editorDraft,
    noteDraft,
    pushToast,
    updateVersionMetadata,
  ]);

  const handleLinkExisting = useCallback(
    async (other: AssetRecord) => {
      setLinkPopoverOpen(false);
      setBusyAction(`link-${other.id}`);
      try {
        const targetGroupOrId = asset.richMetadata?.versionStack?.groupID ?? asset.id;
        const updated = await joinVersionStack({
          assetIds: [other.id],
          targetAssetOrGroupId: targetGroupOrId,
          pinAsPrimary: false,
          adoptTargetFolder: true,
          destination,
        });
        pushToast({
          message: `已将「${other.title}」归入历史版本（共 ${updated.length} 版）`,
          tone: 'success',
        });
      } catch (err) {
        pushToast({
          message: `关联版本失败：${err instanceof Error ? err.message : String(err)}`,
          tone: 'error',
        });
      } finally {
        setBusyAction(null);
      }
    },
    [asset.id, asset.richMetadata?.versionStack?.groupID, destination, joinVersionStack, pushToast],
  );

  const handleAcceptCandidate = useCallback(async () => {
    if (!candidate) return;
    setBusyAction('candidate');
    try {
      const updated = await joinVersionStack({
        assetIds: [asset.id],
        targetAssetOrGroupId: candidate.targetGroupID,
        editorName: candidate.suggestedEditorName ?? null,
        pinAsPrimary: true,
        adoptTargetFolder: true,
        destination,
      });
      setCandidate(null);
      pushToast({
        message: `已归入《${candidate.targetTitle}》历史版本（共 ${updated.length} 版）`,
        tone: 'success',
      });
    } catch (err) {
      pushToast({
        message: `归入历史版本失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setBusyAction(null);
    }
  }, [asset.id, candidate, destination, joinVersionStack, pushToast]);

  const showCandidateBanner = Boolean(
    candidate && !hasMultiVersion && dismissedCandidateForId !== asset.id,
  );

  return (
    <div
      ref={linkAnchorRef}
      data-testid="inspector-version-history-section"
      className="flex flex-col gap-2"
    >
      {/* Smart same-stem / content-SimHash candidate suggestion */}
      {showCandidateBanner && candidate && (
        <div
          data-testid="version-candidate-banner"
          className="rounded-[var(--win-radius-control)] bg-[var(--accent-soft)]/65 border border-[var(--accent)]/25 px-2.5 py-2 flex flex-col gap-1.5"
        >
          <div className="flex items-start justify-between gap-1.5">
            <div className="min-w-0">
              <div className="text-[11px] font-semibold text-[var(--text-primary)] truncate">
                归入《{candidate.targetTitle}》历史版本？
              </div>
              <div className="text-[10px] text-[var(--text-secondary)] mt-0.5">
                {candidate.matchReason === 'stemAndSimHash'
                  ? '标题与正文双重匹配'
                  : candidate.matchReason === 'contentSimHash'
                    ? '正文段落同源匹配'
                    : '文件名同源匹配'}
                {` · 将记为 v${candidate.nextVersionNumber}`}
              </div>
            </div>
            <button
              type="button"
              aria-label="忽略版本归入建议"
              onClick={() => setDismissedCandidateForId(asset.id)}
              className="charkle-pressable w-5 h-5 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-tertiary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] shrink-0 cursor-pointer"
            >
              <Dismiss16Regular className="w-3 h-3" />
            </button>
          </div>
          <div className="flex items-center gap-1.5">
            <Button
              variant="accent"
              size="xs"
              disabled={busyAction !== null}
              onClick={() => void handleAcceptCandidate()}
              className="flex-1"
            >
              归入版本 (v{candidate.nextVersionNumber})
            </Button>
            <Button
              variant="standard"
              size="xs"
              onClick={() => setDismissedCandidateForId(asset.id)}
            >
              单独保留
            </Button>
          </div>
        </div>
      )}

      {/* Primary Action Strip for Multi-Version Stack */}
      {hasMultiVersion && (
        <div className="flex items-center gap-1.5">
          <Button
            variant="standard"
            size="xs"
            data-testid="version-compare-btn"
            onClick={handleOpenDefaultDiff}
            className="flex-1"
          >
            <ArrowSwap16Regular className="w-3.5 h-3.5 shrink-0" />
            <span>对比差异</span>
          </Button>
          {asset.id !== primary.id && (
            <Button
              variant="standard"
              size="xs"
              data-testid="version-pin-current-btn"
              disabled={busyAction !== null}
              onClick={() =>
                void handlePinPrimary(
                  asset,
                  asset.richMetadata?.versionStack?.versionNumber ?? 1,
                )
              }
            >
              <Pin16Filled className="w-3 h-3 shrink-0" />
              <span>设为主版</span>
            </Button>
          )}
        </div>
      )}

      {/* Newest-First Vertical Timeline Spine (vN at top -> v1 at bottom) */}
      <div
        data-testid="version-timeline-list"
        className="flex flex-col"
        role="list"
        aria-label="历史版本时间轴"
      >
        {newestFirstEntries.map(({ ver, ascIdx }, timelineIdx) => {
          const vMeta = ver.richMetadata?.versionStack;
          const vNum = vMeta?.versionNumber ?? ascIdx + 1;
          const isPrimary = ver.id === primary.id;
          const isCurrent = ver.id === asset.id;
          const isFirst = timelineIdx === 0;
          const isLast = timelineIdx === siblings.length - 1;
          const cleanNote = cleanVersionTimelineNote(vMeta?.changeNote, vMeta?.versionLabel);
          const cleanEditor = cleanVersionEditorName(vMeta?.editorName, cleanNote);
          const changedBlocks = totalDiffChangedBlocks(ver.richMetadata?.document?.diffSummary);
          const prevSibling = ascIdx > 0 ? siblings[ascIdx - 1] : null;
          const diffBaseId =
            prevSibling?.id ?? ver.richMetadata?.document?.diffSummary?.comparedToAssetID ?? null;

          return (
            <div
              key={ver.id}
              role="listitem"
              data-testid={`version-row-${ver.id}`}
              data-version-number={vNum}
              data-version-primary={isPrimary ? 'true' : 'false'}
              data-version-current={isCurrent ? 'true' : 'false'}
              className="flex items-stretch gap-1.5"
            >
              {/* Left 16px vertical hairline spine + 8px node */}
              <div className="relative w-4 shrink-0 flex flex-col items-center">
                <div
                  aria-hidden="true"
                  className={[
                    'w-px flex-1',
                    isFirst ? 'bg-transparent' : 'bg-[var(--win-stroke-divider)]',
                  ].join(' ')}
                />
                <span
                  aria-hidden="true"
                  className={[
                    'w-2 h-2 rounded-full shrink-0 z-10',
                    isPrimary
                      ? 'bg-[var(--accent)]'
                      : [
                          'border-[1.5px]',
                          isQuickLookHosted
                            ? 'bg-[var(--win-workspace-inspector)]'
                            : 'bg-[var(--bg-elevated)]',
                          isCurrent
                            ? 'border-[var(--accent)]'
                            : 'border-[var(--text-tertiary)]/65',
                        ].join(' '),
                  ].join(' ')}
                />
                <div
                  aria-hidden="true"
                  className={[
                    'w-px flex-1',
                    isLast ? 'bg-transparent' : 'bg-[var(--win-stroke-divider)]',
                  ].join(' ')}
                />
              </div>

              {/* Version Row Body */}
              <div
                className={[
                  'flex-1 min-w-0 my-[2px] px-2 py-1.5 rounded-[var(--win-radius-control)] flex items-center gap-1 transition-colors duration-[83ms] ease-[var(--win-ease-out)]',
                  isCurrent
                    ? 'bg-[var(--accent-soft)]/75'
                    : 'hover:bg-[var(--win-subtle-hover)]',
                ].join(' ')}
              >
                <button
                  type="button"
                  onClick={() => handleSelectVersion(ver)}
                  className="flex-1 min-w-0 text-left flex flex-col gap-0.5 cursor-pointer focus-visible:outline-2 focus-visible:outline-[var(--accent)] rounded-[2px]"
                >
                  <div className="flex items-center gap-1.5 min-w-0">
                    <span
                      className={[
                        'text-[11.5px] font-bold charkle-tabular shrink-0',
                        isCurrent ? 'text-[var(--accent)]' : 'text-[var(--text-primary)]',
                      ].join(' ')}
                    >
                      v{vNum}
                    </span>
                    {cleanNote ? (
                      <span
                        className={[
                          'text-[11px] truncate min-w-0',
                          isCurrent
                            ? 'font-semibold text-[var(--text-primary)]'
                            : 'text-[var(--text-primary)]/90',
                        ].join(' ')}
                      >
                        {cleanNote}
                      </span>
                    ) : !hasMultiVersion ? (
                      <span className="text-[11px] text-[var(--text-secondary)] truncate">
                        当前版本
                      </span>
                    ) : null}
                    {isPrimary && hasMultiVersion && (
                      <span className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-emerald-500/15 text-emerald-600 dark:text-emerald-400 text-[10px] font-semibold shrink-0 leading-tight">
                        主版
                      </span>
                    )}
                  </div>
                  <div className="flex items-center gap-1.5 text-[10.5px] text-[var(--text-tertiary)] charkle-tabular min-w-0">
                    {cleanEditor && <span className="truncate max-w-[92px]">{cleanEditor}</span>}
                    <span className="shrink-0">{formatVersionShortTimestamp(ver.updatedAt)}</span>
                    {ver.fileSizeBytes > 0 && (
                      <span className="shrink-0 opacity-80">· {formatBytes(ver.fileSizeBytes)}</span>
                    )}
                  </div>
                </button>

                {/* Inline Δ N Diff Trigger (only when N > 0, never "Δ 0处") */}
                {changedBlocks > 0 && diffBaseId && (
                  <Tooltip content={`查看 ${changedBlocks} 处差异`} side="top">
                    <button
                      type="button"
                      data-testid={`version-delta-btn-${ver.id}`}
                      onClick={(e) => {
                        e.stopPropagation();
                        handleOpenDiffPair(diffBaseId, ver.id);
                      }}
                      className="charkle-pressable px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] hover:bg-[var(--accent)]/20 text-[10px] font-semibold text-[var(--accent)] charkle-tabular shrink-0 cursor-pointer"
                    >
                      Δ {changedBlocks}
                    </button>
                  </Tooltip>
                )}

                {/* 1-click Pin Primary on non-primary rows */}
                {!isPrimary && hasMultiVersion && (
                  <Tooltip content="设为主版本" side="top">
                    <button
                      type="button"
                      aria-label={`将 v${vNum} 设为主版本`}
                      data-testid={`version-pin-btn-${ver.id}`}
                      disabled={busyAction !== null}
                      onClick={(e) => {
                        e.stopPropagation();
                        void handlePinPrimary(ver, vNum);
                      }}
                      className="charkle-pressable w-[22px] h-[22px] rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--accent)] hover:bg-[var(--win-subtle-hover)] shrink-0 cursor-pointer"
                    >
                      <Pin16Regular className="w-3 h-3" />
                    </button>
                  </Tooltip>
                )}

                {/* Per-version overflow menu */}
                {hasMultiVersion && (
                  <DropdownMenu
                    align="end"
                    side="bottom"
                    trigger={
                      <button
                        type="button"
                        aria-label={`v${vNum} 更多操作`}
                        onClick={(e) => e.stopPropagation()}
                        className="charkle-pressable w-[22px] h-[22px] rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-tertiary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] shrink-0 cursor-pointer"
                      >
                        <MoreHorizontal16Regular className="w-3.5 h-3.5" />
                      </button>
                    }
                  >
                    {!isCurrent && (
                      <MenuItem
                        icon={<Eye16Regular className="w-3.5 h-3.5" />}
                        onClick={() => handleSelectVersion(ver)}
                      >
                        查看 v{vNum}
                      </MenuItem>
                    )}
                    {!isCurrent && (
                      <MenuItem
                        icon={<ArrowSwap16Regular className="w-3.5 h-3.5" />}
                        onClick={() => handleOpenDiffPair(ver.id, asset.id)}
                      >
                        与当前版对比差异
                      </MenuItem>
                    )}
                    {!isPrimary && (
                      <MenuItem
                        icon={<Pin16Regular className="w-3.5 h-3.5" />}
                        onClick={() => void handlePinPrimary(ver, vNum)}
                      >
                        设为主版本
                      </MenuItem>
                    )}
                    {ver.mediaKind !== 'webBookmark' && (
                      <MenuItem
                        data-testid={`version-open-default-app-${ver.id}`}
                        icon={<Open16Regular className="w-3.5 h-3.5" />}
                        onClick={() => {
                          void useLibraryStore
                            .getState()
                            .openAssetsWithDefaultApp([ver.id], { preferStackPrimary: false });
                        }}
                      >
                        用默认应用打开
                      </MenuItem>
                    )}
                    <MenuItem
                      icon={<Copy16Regular className="w-3.5 h-3.5" />}
                      onClick={() => {
                        void useLibraryStore
                          .getState()
                          .copyAssetsWithFeedback([ver.id], { exactVersion: true });
                      }}
                    >
                      拷贝此版文件
                    </MenuItem>
                    <MenuItem
                      icon={<FolderOpen16Regular className="w-3.5 h-3.5" />}
                      onClick={() => {
                        void transport.revealInExplorer(ver.id).catch(() => {
                          pushToast({ message: '无法在资源管理器中显示原文件', tone: 'error' });
                        });
                      }}
                    >
                      在资源管理器中显示
                    </MenuItem>
                    <MenuSeparator />
                    <MenuItem
                      icon={<DocumentArrowRight16Regular className="w-3.5 h-3.5" />}
                      onClick={() => void handleUnstack(ver)}
                    >
                      从此版本栈拆出
                    </MenuItem>
                  </DropdownMenu>
                )}
              </div>
            </div>
          );
        })}
      </div>

      {/* Standalone Quick Add / Link Row */}
      {!hasMultiVersion && (
        <div className="flex items-center gap-1.5">
          <Button
            variant="standard"
            size="xs"
            data-testid="version-import-new-btn"
            disabled={busyAction !== null}
            onClick={() => void handleImportNewVersion()}
            className="flex-1"
          >
            <DocumentAdd16Regular className="w-3.5 h-3.5 shrink-0" />
            <span>导入新版本</span>
          </Button>
          <Button
            variant="standard"
            size="xs"
            data-testid="version-link-existing-btn"
            disabled={busyAction !== null}
            onClick={() => {
              setLinkQuery('');
              setLinkPopoverOpen(true);
            }}
            className="flex-1"
          >
            <Link16Regular className="w-3.5 h-3.5 shrink-0" />
            <span>关联库内文件</span>
          </Button>
        </div>
      )}

      {/* Compact Inline Version Metadata Row (修改人 + 备注 + 保存) */}
      {hasStackMeta && (
        <div className="flex items-center gap-1.5 pt-0.5">
          <input
            type="text"
            aria-label="版本修改人"
            data-testid="version-editor-input"
            value={editorDraft}
            onChange={(e) => setEditorDraft(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter') {
                e.preventDefault();
                void handleCommitMeta();
              }
            }}
            placeholder="修改人"
            className="w-[74px] shrink-0 h-[26px] px-2 rounded-[var(--win-radius-control)] bg-[var(--win-workspace-field)] border border-[var(--win-stroke-control)] focus:border-[var(--accent)] text-[11px] text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none"
          />
          <input
            type="text"
            aria-label="版本备注"
            data-testid="version-note-input"
            value={noteDraft}
            onChange={(e) => setNoteDraft(e.target.value)}
            onKeyDown={(e) => {
              if (e.key === 'Enter') {
                e.preventDefault();
                void handleCommitMeta();
              }
            }}
            placeholder="备注"
            className="flex-1 min-w-0 h-[26px] px-2 rounded-[var(--win-radius-control)] bg-[var(--win-workspace-field)] border border-[var(--win-stroke-control)] focus:border-[var(--accent)] text-[11px] text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none"
          />
          <Tooltip content="保存版本备注" side="top">
            <Button
              variant="standard"
              size="icon"
              aria-label="保存版本备注"
              data-testid="version-meta-save-btn"
              disabled={savingMeta}
              onClick={() => void handleCommitMeta()}
              className="!w-[26px] !h-[26px] shrink-0"
            >
              <Checkmark16Regular className="w-3 h-3" />
            </Button>
          </Tooltip>
        </div>
      )}

      {/* Footer Actions for Multi-Version Stack: Add / Link + Unstack */}
      {hasMultiVersion && (
        <div className="flex items-center justify-between gap-1.5 pt-0.5">
          <Button
            variant="subtle"
            size="xs"
            data-testid="version-unstack-btn"
            disabled={busyAction !== null}
            onClick={() => void handleUnstack(asset)}
          >
            <DocumentArrowRight16Regular className="w-3.5 h-3.5 shrink-0" />
            <span>拆分为独立素材</span>
          </Button>
          <DropdownMenu
            align="end"
            side="top"
            trigger={
              <Button variant="subtle" size="xs" data-testid="version-add-more-btn">
                <Add16Regular className="w-3.5 h-3.5 shrink-0" />
                <span>添加版本</span>
              </Button>
            }
          >
            <MenuItem
              icon={<DocumentAdd16Regular className="w-3.5 h-3.5" />}
              onClick={() => void handleImportNewVersion()}
            >
              导入本地文件作为新版本…
            </MenuItem>
            <MenuItem
              icon={<Link16Regular className="w-3.5 h-3.5" />}
              onClick={() => {
                setLinkQuery('');
                setLinkPopoverOpen(true);
              }}
            >
              关联库内已有文件…
            </MenuItem>
          </DropdownMenu>
        </div>
      )}

      {/* Searchable Popover to Link an Existing Library File into this Version Stack */}
      <Popover
        open={linkPopoverOpen}
        onOpenChange={setLinkPopoverOpen}
        anchorEl={linkAnchorRef.current}
        placement="left-start"
        className="!z-[175] w-[268px] p-2"
      >
        <div data-testid="version-link-popover" className="flex flex-col gap-2">
          <div className="flex items-center justify-between gap-2">
            <div className="flex items-center gap-1.5 text-[12px] font-semibold text-[var(--text-primary)]">
              <BranchFork16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)]" />
              <span>关联库内文件为新版本</span>
            </div>
            <button
              type="button"
              aria-label="关闭关联面板"
              onClick={() => setLinkPopoverOpen(false)}
              className="w-5 h-5 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-tertiary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
            >
              <Dismiss16Regular className="w-3 h-3" />
            </button>
          </div>
          <div className="relative">
            <Search16Regular className="w-3.5 h-3.5 text-[var(--text-tertiary)] absolute left-2 top-1/2 -translate-y-1/2 pointer-events-none" />
            <input
              type="text"
              aria-label="搜索可关联文件"
              value={linkQuery}
              onChange={(e) => setLinkQuery(e.target.value)}
              placeholder="搜索同类文件名或标题…"
              className="w-full h-[28px] pl-7 pr-2 rounded-[var(--win-radius-control)] bg-[var(--win-workspace-field)] border border-[var(--win-stroke-control)] focus:border-[var(--accent)] text-[11.5px] text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none"
            />
          </div>
          <div className="max-h-[210px] overflow-y-auto charkle-scroll flex flex-col gap-0.5">
            {linkableAssets.length === 0 ? (
              <div className="py-5 text-center text-[11.5px] text-[var(--text-tertiary)]">
                暂无可关联的同类素材
              </div>
            ) : (
              linkableAssets.map((cand) => (
                <button
                  key={cand.id}
                  type="button"
                  data-testid={`version-link-candidate-${cand.id}`}
                  onClick={() => void handleLinkExisting(cand)}
                  className="charkle-pressable w-full text-left px-2 py-1.5 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] flex flex-col gap-0.5 cursor-pointer"
                >
                  <span className="text-[11.5px] font-medium text-[var(--text-primary)] truncate">
                    {cand.title}
                  </span>
                  <span className="text-[10px] text-[var(--text-tertiary)] truncate charkle-tabular">
                    {cand.fileName}
                    {cand.fileSizeBytes > 0 ? ` · ${formatBytes(cand.fileSizeBytes)}` : ''}
                  </span>
                </button>
              ))
            )}
          </div>
        </div>
      </Popover>
    </div>
  );
};
