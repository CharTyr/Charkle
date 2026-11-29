import React, { useCallback, useEffect, useMemo, useRef, useState } from 'react';
import {
  AddCircle16Filled,
  ArrowSwap16Regular,
  Checkmark16Regular,
  CheckmarkCircle16Filled,
  ChevronDown12Regular,
  ChevronDown16Regular,
  ChevronUp16Regular,
  Comment16Regular,
  Copy16Regular,
  DocumentTable16Regular,
  Edit16Regular,
  FolderOpen16Regular,
  LockClosed16Regular,
  Pin16Filled,
  SubtractCircle16Filled,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import {
  Button,
  DropdownMenu,
  MenuItem,
  MenuSeparator,
  SegmentedControl,
  Tooltip,
  copyTextToClipboard,
  openSafeExternalUrl,
  sanitizeMarkdownHtml,
} from '../../design-system';
import {
  getVersionStackSiblingsFromPool,
  useCoordinatorStore,
  useLibraryStore,
} from '../../stores';
import {
  cleanVersionTimelineNote,
  documentFormatLabel,
  isPdfDocument,
  previewMergedDocumentText,
  resolvePrimaryVersionAsset,
  type AssetRecord,
  type DocumentComparisonReport,
  type DocumentDiffHunk,
  type DocumentDiffRiskFlag,
  type DocumentInlineDiffToken,
  type DocumentMergeChoice,
  type DocumentMergeDecision,
  type QuickLookPreviewMode,
  type StructuredDocumentPayload,
} from '../../types/domain';
import { PdfDocumentViewer } from './PdfDocumentViewer';

type StudioMode = 'reader' | 'diff' | 'merge';
type DiffLayoutMode = 'inline' | 'split';
type RiskFilter = 'all' | 'number' | 'date' | 'table' | 'comment';

export interface DocumentVersionStudioProps {
  asset: AssetRecord;
  previewMode?: QuickLookPreviewMode;
}

function versionNumberFor(ver: AssetRecord, siblings: readonly AssetRecord[]): number {
  const explicit = ver.richMetadata?.versionStack?.versionNumber;
  if (explicit && explicit >= 1) return explicit;
  const idx = siblings.findIndex((s) => s.id === ver.id);
  return idx >= 0 ? idx + 1 : 1;
}

function versionMenuLabel(
  ver: AssetRecord,
  siblings: readonly AssetRecord[],
  primaryId: string,
): string {
  const vNum = versionNumberFor(ver, siblings);
  const vMeta = ver.richMetadata?.versionStack;
  const desc = cleanVersionTimelineNote(vMeta?.changeNote, vMeta?.versionLabel) ?? vMeta?.editorName?.trim() ?? null;
  const parts = [`v${vNum}`];
  if (desc) parts.push(desc);
  if (ver.id === primaryId) parts.push('主版');
  return parts.join(' · ');
}

function renderSelectiveTokens(
  tokens: readonly DocumentInlineDiffToken[],
  side: 'base' | 'target' | 'inline',
): React.ReactNode {
  return tokens.map((tok) => {
    if (side === 'base' && tok.kind === 'inserted') return null;
    if (side === 'target' && tok.kind === 'deleted') return null;
    if (tok.kind === 'equal') {
      return <React.Fragment key={tok.id}>{tok.text}</React.Fragment>;
    }
    const isRisk = tok.isHighRiskNumber || tok.isHighRiskDate;
    if (tok.kind === 'deleted') {
      return (
        <span
          key={tok.id}
          className={[
            'rounded-[3px] px-0.5 line-through decoration-rose-500/75',
            isRisk
              ? 'bg-rose-500/22 text-rose-700 dark:text-rose-200 font-semibold'
              : 'bg-rose-500/14 text-rose-700 dark:text-rose-300',
          ].join(' ')}
        >
          {tok.text}
        </span>
      );
    }
    return (
      <span
        key={tok.id}
        className={[
          'rounded-[3px] px-0.5',
          isRisk
            ? 'bg-emerald-500/22 text-emerald-800 dark:text-emerald-200 font-semibold'
            : 'bg-emerald-500/14 text-emerald-800 dark:text-emerald-300',
        ].join(' ')}
      >
        {tok.text}
      </span>
    );
  });
}

function matchesRiskFilter(hunk: DocumentDiffHunk, filter: RiskFilter): boolean {
  if (filter === 'all') return true;
  if (filter === 'number') return hunk.riskFlags.includes('numberOrCurrency');
  if (filter === 'date') return hunk.riskFlags.includes('dateOrDeadline');
  if (filter === 'table') {
    return hunk.blockKind === 'table' || hunk.riskFlags.includes('tableMutation');
  }
  if (filter === 'comment') return hunk.riskFlags.includes('nativeRevisionOrComment');
  return true;
}

function riskFlagLabel(flag: DocumentDiffRiskFlag): string {
  switch (flag) {
    case 'numberOrCurrency':
      return '数字';
    case 'dateOrDeadline':
      return '时间';
    case 'tableMutation':
      return '表格';
    case 'nativeRevisionOrComment':
      return '批注';
  }
}

export const DocumentVersionStudio: React.FC<DocumentVersionStudioProps> = ({
  asset,
  previewMode = 'fillLeft',
}) => {
  const transport = getTransport();
  const destination = useCoordinatorStore((s) => s.destination);
  const openQuickLook = useCoordinatorStore((s) => s.openQuickLook);
  const quickLookVersionDiffRequest = useCoordinatorStore((s) => s.quickLookVersionDiffRequest);
  const clearQuickLookVersionDiffRequest = useCoordinatorStore(
    (s) => s.clearQuickLookVersionDiffRequest,
  );
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const allAssets = useLibraryStore((s) => s.allAssets);
  const assets = useLibraryStore((s) => s.assets);
  const setPrimaryVersion = useLibraryStore((s) => s.setPrimaryVersion);
  const readStructuredDocument = useLibraryStore((s) => s.readStructuredDocument);
  const compareDocumentVersions = useLibraryStore((s) => s.compareDocumentVersions);
  const synthesizeDocumentVersion = useLibraryStore((s) => s.synthesizeDocumentVersion);

  const pool = allAssets.length > 0 ? allAssets : assets;
  const siblings = useMemo(() => {
    const resolved = getVersionStackSiblingsFromPool(pool, asset.id);
    return resolved.length > 0 ? resolved : [asset];
  }, [pool, asset]);
  const primary = useMemo(() => resolvePrimaryVersionAsset(siblings) ?? asset, [siblings, asset]);
  const hasMultiVersion = siblings.length >= 2;
  const currentVer = versionNumberFor(asset, siblings);

  const [studioMode, setStudioMode] = useState<StudioMode>('reader');
  const [payload, setPayload] = useState<StructuredDocumentPayload | null>(null);
  const [plainFallbackText, setPlainFallbackText] = useState<string | null | undefined>(undefined);
  const [showRawSource, setShowRawSource] = useState(false);
  const [showPdfExtractedText, setShowPdfExtractedText] = useState(false);
  const [selectedSheetIdx, setSelectedSheetIdx] = useState(0);

  // Diff state
  const [baseAssetId, setBaseAssetId] = useState<string | null>(null);
  const [targetAssetId, setTargetAssetId] = useState<string | null>(null);
  const [report, setReport] = useState<DocumentComparisonReport | null>(null);
  const [comparing, setComparing] = useState(false);
  const [diffError, setDiffError] = useState<string | null>(null);
  const [diffLayout, setDiffLayout] = useState<DiffLayoutMode>('inline');
  const [riskFilter, setRiskFilter] = useState<RiskFilter>('all');
  const [onlyChanged, setOnlyChanged] = useState(true);
  const [focusedHunkId, setFocusedHunkId] = useState<string | null>(null);
  const [selectedDiffSheet, setSelectedDiffSheet] = useState<string | null>(null);
  const [customPkCol, setCustomPkCol] = useState<number | null>(null);

  // Scheme B 2-Way Merge state (empty default note!)
  const [preferTargetAsTemplate, setPreferTargetAsTemplate] = useState(true);
  const [decisionsByHunk, setDecisionsByHunk] = useState<Record<string, DocumentMergeDecision>>({});
  const [mergePreviewExpanded, setMergePreviewExpanded] = useState(false);
  const [mergeEditorDraft, setMergeEditorDraft] = useState('');
  const [mergeNoteDraft, setMergeNoteDraft] = useState('');
  const [synthesizing, setSynthesizing] = useState(false);

  const hunkRefs = useRef<Map<string, HTMLDivElement>>(new Map());
  const consumedNonceRef = useRef<string | null>(null);

  const isPdf = isPdfDocument(asset);
  const format = documentFormatLabel(asset);
  const isMarkdown =
    Boolean(asset.richMetadata?.isMarkdown) ||
    asset.mimeType === 'text/markdown' ||
    /\.(md|markdown|mdx)$/i.test(asset.fileName);

  // Ensure default compare pair is initialized when multi-version stack exists
  useEffect(() => {
    if (siblings.length < 2) {
      setStudioMode('reader');
      setBaseAssetId(null);
      setTargetAssetId(null);
      setReport(null);
      return;
    }
    const siblingIds = new Set(siblings.map((s) => s.id));
    if (!baseAssetId || !targetAssetId || !siblingIds.has(baseAssetId) || !siblingIds.has(targetAssetId)) {
      const prev = siblings[siblings.length - 2]!;
      const latest = siblings[siblings.length - 1]!;
      setBaseAssetId(prev.id);
      setTargetAssetId(latest.id);
    }
  }, [siblings, baseAssetId, targetAssetId]);

  // Consume external "对比差异" / "Δ N" request from the right-side detail panel
  useEffect(() => {
    if (!quickLookVersionDiffRequest) return;
    if (consumedNonceRef.current === quickLookVersionDiffRequest.nonce) return;
    consumedNonceRef.current = quickLookVersionDiffRequest.nonce;

    const reqBase = quickLookVersionDiffRequest.baseAssetId;
    const reqTarget = quickLookVersionDiffRequest.targetAssetId;
    if (reqBase && reqTarget && reqBase !== reqTarget) {
      setBaseAssetId(reqBase);
      setTargetAssetId(reqTarget);
    } else if (siblings.length >= 2) {
      setBaseAssetId(siblings[siblings.length - 2]!.id);
      setTargetAssetId(siblings[siblings.length - 1]!.id);
    }
    setStudioMode(quickLookVersionDiffRequest.mode === 'merge' ? 'merge' : 'diff');
    clearQuickLookVersionDiffRequest();
  }, [quickLookVersionDiffRequest, siblings, clearQuickLookVersionDiffRequest]);

  // Load structured payload + plain text fallback in reader mode
  useEffect(() => {
    let cancelled = false;
    setShowRawSource(false);
    setShowPdfExtractedText(false);
    setSelectedSheetIdx(0);
    setPlainFallbackText(undefined);
    setPayload(null);

    void readStructuredDocument(asset.id)
      .then((res) => {
        if (!cancelled) {
          setPayload(res);
          if (res.plainText?.trim()) {
            setPlainFallbackText(res.plainText);
          }
        }
      })
      .catch(() => {
        // Fallback to plain text reader below
      });

    if (!isPdf) {
      void transport
        .readAssetTextContent(asset.id)
        .then((loaded) => {
          if (!cancelled) {
            setPlainFallbackText((prev) =>
              prev && prev.trim() ? prev : loaded?.trim() ? loaded : null,
            );
          }
        })
        .catch(() => {
          if (!cancelled) {
            setPlainFallbackText((prev) => (prev !== undefined ? prev : null));
          }
        });
    }

    return () => {
      cancelled = true;
    };
  }, [asset.id, asset.contentHash, asset.isLocalOriginalCached, isPdf, readStructuredDocument, transport]);

  // Run comparison whenever in diff/merge mode with valid pair
  useEffect(() => {
    if (studioMode === 'reader' || !baseAssetId || !targetAssetId || baseAssetId === targetAssetId) {
      return;
    }
    let cancelled = false;
    setComparing(true);
    setDiffError(null);
    void compareDocumentVersions({
      baseAssetId,
      targetAssetId,
      sheetName: selectedDiffSheet,
      primaryKeyCol: customPkCol,
    })
      .then((res) => {
        if (cancelled) return;
        setReport(res);
        setDecisionsByHunk({});
        setFocusedHunkId(res.hunks.find((h) => h.changeKind !== 'unchanged')?.id ?? null);
        if (res.sheetDiffs.length > 0 && !selectedDiffSheet) {
          setSelectedDiffSheet(res.sheetDiffs[0]!.sheetName);
        }
      })
      .catch((err) => {
        if (!cancelled) {
          setDiffError(err instanceof Error ? err.message : String(err));
          setReport(null);
        }
      })
      .finally(() => {
        if (!cancelled) setComparing(false);
      });
    return () => {
      cancelled = true;
    };
  }, [
    studioMode,
    baseAssetId,
    targetAssetId,
    selectedDiffSheet,
    customPkCol,
    compareDocumentVersions,
  ]);

  const rawReaderText = useMemo(() => {
    if (payload?.plainText?.trim()) return payload.plainText;
    if (plainFallbackText?.trim()) return plainFallbackText;
    const excerpt = format === 'RTF' ? '' : (asset.richMetadata?.textExcerpt ?? '');
    return excerpt;
  }, [payload?.plainText, plainFallbackText, format, asset.richMetadata?.textExcerpt]);

  const sanitizedMarkdownHtml = useMemo(() => {
    if (!isMarkdown || !rawReaderText) return '';
    return sanitizeMarkdownHtml(rawReaderText, { allowImages: true });
  }, [isMarkdown, rawReaderText]);

  const filteredHunks = useMemo(() => {
    if (!report) return [];
    return report.hunks.filter((h) => {
      if (onlyChanged && h.changeKind === 'unchanged') return false;
      return matchesRiskFilter(h, riskFilter);
    });
  }, [report, onlyChanged, riskFilter]);

  const changedHunks = useMemo(
    () => (report ? report.hunks.filter((h) => h.changeKind !== 'unchanged') : []),
    [report],
  );

  const riskCounts = useMemo(() => {
    if (!report) return { all: 0, number: 0, date: 0, table: 0, comment: 0 };
    const changed = report.hunks.filter((h) => h.changeKind !== 'unchanged');
    return {
      all: changed.length,
      number: changed.filter((h) => h.riskFlags.includes('numberOrCurrency')).length,
      date: changed.filter((h) => h.riskFlags.includes('dateOrDeadline')).length,
      table: changed.filter(
        (h) => h.blockKind === 'table' || h.riskFlags.includes('tableMutation'),
      ).length,
      comment:
        changed.filter((h) => h.riskFlags.includes('nativeRevisionOrComment')).length +
        report.commentDiffs.length,
    };
  }, [report]);

  const stepFocusedHunk = useCallback(
    (delta: number) => {
      const list = filteredHunks.filter((h) => h.changeKind !== 'unchanged');
      if (list.length === 0) return;
      const curIdx = focusedHunkId ? list.findIndex((h) => h.id === focusedHunkId) : -1;
      const nextIdx =
        curIdx < 0 ? 0 : (curIdx + delta + list.length) % list.length;
      const next = list[nextIdx]!;
      setFocusedHunkId(next.id);
      hunkRefs.current.get(next.id)?.scrollIntoView?.({ behavior: 'smooth', block: 'center' });
    },
    [filteredHunks, focusedHunkId],
  );

  // J/K stepping in diff mode (only when not typing in an input)
  useEffect(() => {
    if (studioMode !== 'diff') return;
    const onKeyDown = (e: KeyboardEvent) => {
      const target = e.target as HTMLElement | null;
      if (
        target &&
        (target.tagName === 'INPUT' || target.tagName === 'TEXTAREA' || target.isContentEditable)
      ) {
        return;
      }
      if (e.metaKey || e.ctrlKey || e.altKey) return;
      if (e.key === 'j' || e.key === 'J') {
        e.preventDefault();
        stepFocusedHunk(1);
      } else if (e.key === 'k' || e.key === 'K') {
        e.preventDefault();
        stepFocusedHunk(-1);
      }
    };
    window.addEventListener('keydown', onKeyDown);
    return () => window.removeEventListener('keydown', onKeyDown);
  }, [studioMode, stepFocusedHunk]);

  const setHunkDecision = useCallback(
    (hunkId: string, choice: DocumentMergeChoice, customText?: string | null) => {
      setDecisionsByHunk((prev) => ({
        ...prev,
        [hunkId]: {
          hunkID: hunkId,
          choice,
          customText: choice === 'customText' ? (customText ?? '') : null,
        },
      }));
    },
    [],
  );

  const mergedPreviewText = useMemo(() => {
    if (!report) return '';
    return previewMergedDocumentText(
      report,
      preferTargetAsTemplate,
      Object.values(decisionsByHunk),
    );
  }, [report, preferTargetAsTemplate, decisionsByHunk]);

  const handleSynthesizeNewVersion = useCallback(async () => {
    if (!report || !baseAssetId || !targetAssetId) return;
    setSynthesizing(true);
    try {
      const result = await synthesizeDocumentVersion({
        baseAssetId,
        targetAssetId,
        preferTargetAsTemplate,
        decisions: Object.values(decisionsByHunk),
        editorName: mergeEditorDraft.trim() || null,
        changeNote: mergeNoteDraft.trim() || null,
        destination,
      });
      const newVer = result.createdAsset.richMetadata?.versionStack?.versionNumber ?? siblings.length + 1;
      setMergeNoteDraft('');
      setStudioMode('reader');
      pushToast({
        message: `已保存为新版本 v${newVer} 并设为主版本`,
        tone: 'success',
      });
      openQuickLook(result.createdAsset.id, null);
    } catch (err) {
      pushToast({
        message: `保存新版本失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    } finally {
      setSynthesizing(false);
    }
  }, [
    baseAssetId,
    decisionsByHunk,
    destination,
    mergeEditorDraft,
    mergeNoteDraft,
    openQuickLook,
    preferTargetAsTemplate,
    pushToast,
    report,
    siblings.length,
    synthesizeDocumentVersion,
    targetAssetId,
  ]);

  const baseVerAsset = useMemo(
    () => siblings.find((s) => s.id === baseAssetId) ?? siblings[0] ?? asset,
    [siblings, baseAssetId, asset],
  );
  const targetVerAsset = useMemo(
    () => siblings.find((s) => s.id === targetAssetId) ?? siblings[siblings.length - 1] ?? asset,
    [siblings, targetAssetId, asset],
  );
  const baseBadge = `v${versionNumberFor(baseVerAsset, siblings)}`;
  const targetBadge = `v${versionNumberFor(targetVerAsset, siblings)}`;
  const nextMergedVer =
    Math.max(siblings.length, ...siblings.map((s) => versionNumberFor(s, siblings))) + 1;

  const conciseSpec = useMemo(() => {
    const parts: string[] = [];
    const pages = payload?.pageCount ?? asset.richMetadata?.document?.pageCount ?? 0;
    const words = payload?.wordCount ?? asset.richMetadata?.document?.wordCount ?? 0;
    const sheetsCount = payload?.sheets.length ?? asset.richMetadata?.document?.sheetNames?.length ?? 0;
    if (sheetsCount > 0) parts.push(`${sheetsCount} 表`);
    else if (pages > 0) parts.push(`${pages} 页`);
    if (words > 0) parts.push(`${words.toLocaleString()} 字`);
    return parts.join(' · ');
  }, [payload, asset.richMetadata?.document]);

  const handleLinkClick = (e: React.MouseEvent<HTMLElement>) => {
    const anchor = (e.target as HTMLElement).closest('a[href]') as HTMLAnchorElement | null;
    if (!anchor) return;
    const href = anchor.getAttribute('href')?.trim();
    if (!href) return;
    e.preventDefault();
    if (href.startsWith('#')) return;
    void openSafeExternalUrl(href, {
      allowMailto: true,
      onError: () => pushToast({ message: '无法在默认浏览器中打开链接', tone: 'error' }),
    });
  };

  // Single-version PDF directly uses full-bleed PdfDocumentViewer without extra wrapper chrome
  if (isPdf && !hasMultiVersion && !showPdfExtractedText) {
    return <PdfDocumentViewer asset={asset} />;
  }

  return (
    <div
      data-testid="quicklook-document-viewer"
      data-studio-mode={studioMode}
      onClick={(e) => e.stopPropagation()}
      className={[
        'w-full h-full max-h-full mx-auto rounded-[var(--win-radius-dialog)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-flyout)] shadow-[0_20px_52px_rgba(0,0,0,0.34)] flex flex-col overflow-hidden',
        previewMode === 'cinema' ? 'max-w-[1360px]' : 'max-w-[1120px]',
      ].join(' ')}
    >
      {/* Single Unified 46px Studio Header */}
      <div className="h-[46px] px-4 border-b border-[var(--win-stroke-divider)] flex items-center justify-between gap-3 shrink-0 bg-[var(--bg-elevated)]">
        <div className="flex items-center gap-2 min-w-0">
          {format && (
            <span className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] text-[10.5px] font-bold charkle-mono text-[var(--text-primary)] shrink-0">
              {format}
            </span>
          )}
          <span className="text-[14px] font-semibold text-[var(--text-primary)] truncate">
            {asset.title}
          </span>
          {conciseSpec && (
            <span className="text-[11px] text-[var(--text-tertiary)] charkle-tabular shrink-0 hidden sm:inline">
              {conciseSpec}
            </span>
          )}
        </div>

        <div className="flex items-center gap-2 shrink-0">
          {/* Compact vN ▾ Dropdown in Reader Mode */}
          {hasMultiVersion && studioMode === 'reader' && (
            <DropdownMenu
              align="end"
              side="bottom"
              trigger={
                <button
                  type="button"
                  data-testid="studio-version-menu-btn"
                  className="charkle-pressable h-[28px] px-2.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--win-subtle-hover)] border border-[var(--win-stroke-control)] inline-flex items-center gap-1 text-[11.5px] font-semibold text-[var(--text-primary)] charkle-tabular cursor-pointer"
                >
                  <span>v{currentVer}</span>
                  <ChevronDown12Regular className="w-3 h-3 text-[var(--text-tertiary)]" />
                </button>
              }
            >
              {[...siblings].reverse().map((ver) => {
                const isCur = ver.id === asset.id;
                return (
                  <MenuItem
                    key={ver.id}
                    icon={
                      isCur ? (
                        <Checkmark16Regular className="w-3.5 h-3.5 text-[var(--accent)]" />
                      ) : undefined
                    }
                    onClick={() => openQuickLook(ver.id, null)}
                  >
                    {versionMenuLabel(ver, siblings, primary.id)}
                  </MenuItem>
                );
              })}
              {asset.id !== primary.id && (
                <>
                  <MenuSeparator />
                  <MenuItem
                    icon={<Pin16Filled className="w-3.5 h-3.5" />}
                    onClick={() => {
                      void setPrimaryVersion(asset.id, destination).then(() =>
                        pushToast({
                          message: `已将 v${currentVer} 设为主版本`,
                          tone: 'success',
                        }),
                      );
                    }}
                  >
                    设当前版为主版本
                  </MenuItem>
                </>
              )}
            </DropdownMenu>
          )}

          {/* Quiet Monochromatic Mode Switcher: 阅读 | 对比 | 合并 */}
          {hasMultiVersion && (
            <SegmentedControl<StudioMode>
              ariaLabel="文档版本视图模式"
              size="sm"
              value={studioMode}
              onChange={(next) => setStudioMode(next)}
              options={[
                { value: 'reader', label: '阅读' },
                { value: 'diff', label: '对比' },
                { value: 'merge', label: '合并' },
              ]}
            />
          )}

          {/* Contextual Reader Utilities */}
          {studioMode === 'reader' && isPdf && (
            <Button
              variant="standard"
              size="xs"
              onClick={() => setShowPdfExtractedText((v) => !v)}
            >
              {showPdfExtractedText ? '原版页面' : '提取正文'}
            </Button>
          )}
          {studioMode === 'reader' && isMarkdown && rawReaderText && (
            <Button
              variant="standard"
              size="xs"
              onClick={() => setShowRawSource((v) => !v)}
            >
              {showRawSource ? '渲染视图' : '查看原文'}
            </Button>
          )}
          {studioMode === 'reader' && !isPdf && rawReaderText.trim() && (
            <Button
              variant="standard"
              size="xs"
              onClick={() => {
                void copyTextToClipboard(rawReaderText)
                  .then(() =>
                    pushToast({ message: '已复制预览文本', tone: 'success', durationMs: 2200 }),
                  )
                  .catch((err) =>
                    pushToast({
                      message: err instanceof Error ? err.message : '无法写入系统剪贴板',
                      tone: 'error',
                    }),
                  );
              }}
            >
              <Copy16Regular className="w-3.5 h-3.5" />
              <span>复制预览文本</span>
            </Button>
          )}
          <Tooltip content="在资源管理器中显示原文件" side="bottom">
            <Button
              variant="subtle"
              size="icon"
              aria-label="在资源管理器中显示原文件"
              onClick={() => {
                void transport.revealInExplorer(asset.id).catch(() => {
                  pushToast({ message: '无法在资源管理器中显示原文件', tone: 'error' });
                });
              }}
              className="!w-[28px] !h-[28px]"
            >
              <FolderOpen16Regular className="w-3.5 h-3.5" />
            </Button>
          </Tooltip>
        </div>
      </div>

      {/* ================================================================= */}
      {/* MODE 1: READER                                                    */}
      {/* ================================================================= */}
      {studioMode === 'reader' && (
        <div className="flex-1 min-h-0 flex flex-col overflow-hidden">
          {isPdf && !showPdfExtractedText ? (
            <div className="flex-1 min-h-0">
              <PdfDocumentViewer asset={asset} />
            </div>
          ) : payload && payload.sheets.length > 0 ? (
            <div className="flex-1 min-h-0 flex flex-col overflow-hidden">
              {payload.sheets.length > 1 && (
                <div className="px-4 py-2 border-b border-[var(--win-stroke-divider)] flex items-center gap-1.5 overflow-x-auto shrink-0 bg-[var(--bg-subtle)]/40">
                  {payload.sheets.map((sheet, idx) => (
                    <button
                      key={`${sheet.sheetIndex}-${sheet.name}`}
                      type="button"
                      onClick={() => setSelectedSheetIdx(idx)}
                      className={[
                        'charkle-pressable px-2.5 py-1 rounded-[var(--win-radius-control)] text-[11.5px] font-medium shrink-0 cursor-pointer',
                        selectedSheetIdx === idx
                          ? 'bg-[var(--bg-elevated)] text-[var(--text-primary)] shadow-xs border border-[var(--win-stroke-control)]'
                          : 'text-[var(--text-secondary)] hover:bg-[var(--win-subtle-hover)]',
                      ].join(' ')}
                    >
                      {sheet.name}
                    </button>
                  ))}
                </div>
              )}
              <div className="flex-1 min-h-0 overflow-auto charkle-scroll p-4">
                {(() => {
                  const activeSheet = payload.sheets[selectedSheetIdx] ?? payload.sheets[0];
                  if (!activeSheet) return null;
                  return (
                    <table className="w-full border-collapse text-[12px] text-[var(--text-primary)] charkle-tabular">
                      {activeSheet.headers.length > 0 && (
                        <thead>
                          <tr>
                            {activeSheet.headers.map((h, i) => (
                              <th
                                key={i}
                                className="text-left font-semibold px-2.5 py-1.5 bg-[var(--bg-subtle)] border border-[var(--win-stroke-divider)] whitespace-nowrap"
                              >
                                {h || `列 ${i + 1}`}
                              </th>
                            ))}
                          </tr>
                        </thead>
                      )}
                      <tbody>
                        {activeSheet.rows.slice(0, 300).map((row) => (
                          <tr key={row.id} className="hover:bg-[var(--win-subtle-hover)]/50">
                            {row.values.map((val, cIdx) => (
                              <td
                                key={cIdx}
                                className="px-2.5 py-1.5 border border-[var(--win-stroke-divider)] align-top"
                              >
                                {val}
                              </td>
                            ))}
                          </tr>
                        ))}
                      </tbody>
                    </table>
                  );
                })()}
              </div>
            </div>
          ) : (
            <div className="flex-1 min-h-0 overflow-y-auto charkle-scroll p-6">
              {!rawReaderText.trim() ? (
                <div className="flex flex-col items-center gap-3 py-6 text-[13px] text-[var(--text-secondary)]">
                  <p role="status">
                    {plainFallbackText === undefined ? '正在读取文档…' : '暂无可预览正文'}
                  </p>
                  {plainFallbackText === null && (
                    <Button
                      variant="standard"
                      size="sm"
                      onClick={() => {
                        void transport.revealInExplorer(asset.id).catch(() => {
                          pushToast({ message: '无法在资源管理器中显示原文件', tone: 'error' });
                        });
                      }}
                    >
                      <FolderOpen16Regular className="w-4 h-4" />
                      在资源管理器中显示
                    </Button>
                  )}
                </div>
              ) : isMarkdown && !showRawSource ? (
                <article
                  onClick={handleLinkClick}
                  onAuxClick={handleLinkClick}
                  className="max-w-[780px] mx-auto text-[14px] leading-[1.7] text-[var(--text-primary)] select-text space-y-3 [&_h1]:text-[22px] [&_h1]:font-bold [&_h1]:pb-1.5 [&_h1]:border-b [&_h1]:border-[var(--border-hairline)] [&_h2]:text-[17.5px] [&_h2]:font-bold [&_h2]:pb-1 [&_h2]:border-b [&_h2]:border-[var(--border-hairline)] [&_h3]:text-[15px] [&_h3]:font-semibold [&_ul]:list-disc [&_ul]:pl-5 [&_ol]:list-decimal [&_ol]:pl-5 [&_blockquote]:border-l-[3px] [&_blockquote]:border-[var(--accent)]/60 [&_blockquote]:pl-3 [&_blockquote]:text-[var(--text-secondary)] [&_code]:px-1.5 [&_code]:py-0.5 [&_code]:rounded [&_code]:bg-[var(--bg-subtle)] [&_pre]:p-3.5 [&_pre]:rounded-[10px] [&_pre]:bg-[var(--bg-subtle)] [&_pre]:overflow-x-auto [&_pre_code]:bg-transparent [&_pre_code]:p-0 [&_table]:w-full [&_table]:border-collapse [&_th]:text-left [&_th]:px-2.5 [&_th]:py-1.5 [&_th]:bg-[var(--bg-subtle)] [&_th]:border [&_th]:border-[var(--border-hairline)] [&_td]:px-2.5 [&_td]:py-1.5 [&_td]:border [&_td]:border-[var(--border-hairline)] [&_a]:text-[var(--accent)] [&_a]:underline"
                  dangerouslySetInnerHTML={{ __html: sanitizedMarkdownHtml }}
                />
              ) : (
                <div className="max-w-[780px] mx-auto flex flex-col gap-4">
                  <pre
                    className={[
                      'text-[var(--text-primary)] whitespace-pre-wrap break-words select-text',
                      showRawSource || /^(XLSX|XLSM|CSV|TSV)$/.test(format)
                        ? 'text-[12.5px] leading-[1.6] charkle-mono'
                        : 'text-[14px] leading-[1.65]',
                    ].join(' ')}
                  >
                    {rawReaderText}
                  </pre>

                  {/* Native Word Comments if present */}
                  {payload && payload.comments.length > 0 && (
                    <div className="pt-4 border-t border-[var(--win-stroke-divider)] flex flex-col gap-2">
                      <div className="flex items-center gap-1.5 text-[12px] font-semibold text-[var(--text-secondary)]">
                        <Comment16Regular className="w-3.5 h-3.5" />
                        <span>文档批注 ({payload.comments.length})</span>
                      </div>
                      <div className="flex flex-col gap-1.5">
                        {payload.comments.map((c) => (
                          <div
                            key={c.id}
                            className="p-2.5 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)]/75 border border-[var(--win-stroke-divider)] flex flex-col gap-1"
                          >
                            <div className="flex items-center justify-between gap-2 text-[11px]">
                              <span className="font-semibold text-[var(--text-primary)]">
                                {c.author}
                              </span>
                              {c.dateText && (
                                <span className="text-[var(--text-tertiary)] charkle-tabular">
                                  {c.dateText.slice(0, 10)}
                                </span>
                              )}
                            </div>
                            <p className="text-[12.5px] text-[var(--text-primary)]/90 leading-relaxed">
                              {c.text}
                            </p>
                          </div>
                        ))}
                      </div>
                    </div>
                  )}
                </div>
              )}
            </div>
          )}
        </div>
      )}

      {/* ================================================================= */}
      {/* MODE 2: CONTINUOUS PAPER DIFF & LOCKSTEP 2-COLUMN SPLIT           */}
      {/* ================================================================= */}
      {studioMode === 'diff' && (
        <div
          data-testid="document-studio-diff-view"
          className="flex-1 min-h-0 flex flex-col overflow-hidden bg-[var(--bg-gallery)]"
        >
          {/* Slim 38px Diff Control Bar */}
          <div className="min-h-[38px] px-4 py-1.5 border-b border-[var(--win-stroke-divider)] bg-[var(--bg-elevated)] flex flex-wrap items-center justify-between gap-2 shrink-0">
            <div className="flex items-center gap-1.5 flex-wrap">
              {/* vBase ▾ -> vTarget ▾ pickers */}
              <DropdownMenu
                align="start"
                side="bottom"
                trigger={
                  <button
                    type="button"
                    data-testid="diff-base-picker"
                    className="charkle-pressable h-[24px] px-2 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--win-subtle-hover)] border border-[var(--win-stroke-control)] inline-flex items-center gap-1 text-[11px] font-semibold text-[var(--text-primary)] charkle-tabular cursor-pointer"
                  >
                    <span>{baseBadge}</span>
                    <ChevronDown12Regular className="w-2.5 h-2.5 text-[var(--text-tertiary)]" />
                  </button>
                }
              >
                {siblings.map((ver) => (
                  <MenuItem
                    key={ver.id}
                    disabled={ver.id === targetAssetId}
                    onClick={() => setBaseAssetId(ver.id)}
                  >
                    {versionMenuLabel(ver, siblings, primary.id)}
                  </MenuItem>
                ))}
              </DropdownMenu>

              <ArrowSwap16Regular className="w-3 h-3 text-[var(--text-tertiary)] shrink-0" />

              <DropdownMenu
                align="start"
                side="bottom"
                trigger={
                  <button
                    type="button"
                    data-testid="diff-target-picker"
                    className="charkle-pressable h-[24px] px-2 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--win-subtle-hover)] border border-[var(--win-stroke-control)] inline-flex items-center gap-1 text-[11px] font-semibold text-[var(--text-primary)] charkle-tabular cursor-pointer"
                  >
                    <span>{targetBadge}</span>
                    <ChevronDown12Regular className="w-2.5 h-2.5 text-[var(--text-tertiary)]" />
                  </button>
                }
              >
                {siblings.map((ver) => (
                  <MenuItem
                    key={ver.id}
                    disabled={ver.id === baseAssetId}
                    onClick={() => setTargetAssetId(ver.id)}
                  >
                    {versionMenuLabel(ver, siblings, primary.id)}
                  </MenuItem>
                ))}
              </DropdownMenu>

              {/* High-Risk Radar Monochromatic Filter Chips */}
              <span className="w-px h-3.5 bg-[var(--win-stroke-divider)] mx-0.5" />
              {(
                [
                  { id: 'all', label: `全部 ${riskCounts.all}`, alwaysShow: true },
                  { id: 'number', label: `数字 ${riskCounts.number}`, alwaysShow: false },
                  { id: 'date', label: `时间 ${riskCounts.date}`, alwaysShow: false },
                  { id: 'table', label: `表格 ${riskCounts.table}`, alwaysShow: false },
                  { id: 'comment', label: `批注 ${riskCounts.comment}`, alwaysShow: false },
                ] as const
              )
                .filter((chip) => chip.alwaysShow || riskCounts[chip.id] > 0 || riskFilter === chip.id)
                .map((chip) => {
                  const active = riskFilter === chip.id;
                  return (
                    <button
                      key={chip.id}
                      type="button"
                      data-testid={`diff-filter-${chip.id}`}
                      onClick={() => setRiskFilter(chip.id)}
                      className={[
                        'charkle-pressable h-[24px] px-2 rounded-[var(--win-radius-control)] text-[11px] font-medium charkle-tabular cursor-pointer transition-colors duration-[83ms]',
                        active
                          ? 'bg-[var(--text-primary)] text-[var(--bg-elevated)]'
                          : 'bg-[var(--bg-subtle)] text-[var(--text-secondary)] hover:text-[var(--text-primary)]',
                      ].join(' ')}
                    >
                      {chip.label}
                    </button>
                  );
                })}
            </div>

            <div className="flex items-center gap-1.5">
              {(!report || report.sheetDiffs.length === 0) && (
                <SegmentedControl<DiffLayoutMode>
                  ariaLabel="差异排版模式"
                  size="sm"
                  value={diffLayout}
                  onChange={setDiffLayout}
                  options={[
                    { value: 'inline', label: '审阅' },
                    { value: 'split', label: '双栏' },
                  ]}
                />
              )}
              <button
                type="button"
                data-testid="diff-only-changed-btn"
                aria-pressed={onlyChanged}
                onClick={() => setOnlyChanged((v) => !v)}
                className={[
                  'charkle-pressable h-[24px] px-2 rounded-[var(--win-radius-control)] border text-[11px] font-medium cursor-pointer',
                  onlyChanged
                    ? 'bg-[var(--accent-soft)] border-[var(--accent)]/35 text-[var(--accent)]'
                    : 'bg-[var(--bg-subtle)] border-[var(--win-stroke-control)] text-[var(--text-secondary)]',
                ].join(' ')}
              >
                仅看改动
              </button>
              <div className="inline-flex items-center gap-0.5">
                <Tooltip content="上一处差异 (K)" side="bottom">
                  <button
                    type="button"
                    aria-label="上一处差异"
                    onClick={() => stepFocusedHunk(-1)}
                    className="charkle-pressable w-[24px] h-[24px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--win-subtle-hover)] inline-flex items-center justify-center text-[var(--text-secondary)] cursor-pointer"
                  >
                    <ChevronUp16Regular className="w-3.5 h-3.5" />
                  </button>
                </Tooltip>
                <Tooltip content="下一处差异 (J)" side="bottom">
                  <button
                    type="button"
                    aria-label="下一处差异"
                    onClick={() => stepFocusedHunk(1)}
                    className="charkle-pressable w-[24px] h-[24px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] hover:bg-[var(--win-subtle-hover)] inline-flex items-center justify-center text-[var(--text-secondary)] cursor-pointer"
                  >
                    <ChevronDown16Regular className="w-3.5 h-3.5" />
                  </button>
                </Tooltip>
              </div>
            </div>
          </div>

          {/* Diff Stage Body */}
          <div className="flex-1 min-h-0 overflow-y-auto charkle-scroll p-5">
            {comparing ? (
              <div className="py-12 text-center text-[13px] text-[var(--text-secondary)]">
                正在比对 {baseBadge} 与 {targetBadge}…
              </div>
            ) : diffError ? (
              <div className="max-w-[520px] mx-auto p-5 rounded-[var(--win-radius-card)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] text-center text-[12.5px] text-[var(--danger)]">
                差异比对失败：{diffError}
              </div>
            ) : !report ? null : report.sheetDiffs.length > 0 ? (
              /* Excel Primary-Key Sheet Diff */
              <div className="max-w-[980px] mx-auto rounded-[10px] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] overflow-hidden">
                <div className="px-4 py-2.5 border-b border-[var(--win-stroke-divider)] flex flex-wrap items-center justify-between gap-2 bg-[var(--bg-subtle)]/40">
                  <div className="flex items-center gap-1.5">
                    <DocumentTable16Regular className="w-4 h-4 text-[var(--text-secondary)]" />
                    {report.sheetDiffs.map((sd) => (
                      <button
                        key={sd.sheetName}
                        type="button"
                        onClick={() => {
                          setSelectedDiffSheet(sd.sheetName);
                          setCustomPkCol(null);
                        }}
                        className={[
                          'px-2.5 py-1 rounded-[var(--win-radius-control)] text-[11.5px] font-medium cursor-pointer',
                          (selectedDiffSheet ?? report.sheetDiffs[0]?.sheetName) === sd.sheetName
                            ? 'bg-[var(--bg-elevated)] text-[var(--text-primary)] border border-[var(--win-stroke-control)]'
                            : 'text-[var(--text-secondary)] hover:bg-[var(--win-subtle-hover)]',
                        ].join(' ')}
                      >
                        {sd.sheetName}
                      </button>
                    ))}
                  </div>
                  {(() => {
                    const activeSd =
                      report.sheetDiffs.find((s) => s.sheetName === selectedDiffSheet) ??
                      report.sheetDiffs[0];
                    if (!activeSd || activeSd.candidatePrimaryKeyCols.length === 0) return null;
                    return (
                      <DropdownMenu
                        align="end"
                        side="bottom"
                        trigger={
                          <button
                            type="button"
                            className="h-[24px] px-2 rounded-[var(--win-radius-control)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-control)] inline-flex items-center gap-1 text-[11px] text-[var(--text-secondary)] cursor-pointer"
                          >
                            <span>主键：{activeSd.primaryKeyHeader || `列 ${(activeSd.primaryKeyCol ?? 0) + 1}`}</span>
                            <ChevronDown12Regular className="w-2.5 h-2.5" />
                          </button>
                        }
                      >
                        {activeSd.candidatePrimaryKeyCols.map((col) => (
                          <MenuItem key={col} onClick={() => setCustomPkCol(col)}>
                            {activeSd.headers[col] || `列 ${col + 1}`}
                          </MenuItem>
                        ))}
                      </DropdownMenu>
                    );
                  })()}
                </div>
                {(() => {
                  const activeSd =
                    report.sheetDiffs.find((s) => s.sheetName === selectedDiffSheet) ??
                    report.sheetDiffs[0];
                  if (!activeSd || activeSd.rowDiffs.length === 0) {
                    return (
                      <div className="py-10 text-center text-[13px] text-[var(--text-secondary)]">
                        当前工作表无数据差异
                      </div>
                    );
                  }
                  return (
                    <div className="divide-y divide-[var(--win-stroke-divider)]">
                      {activeSd.rowDiffs.map((rd) => {
                        const barColor =
                          rd.changeKind === 'added'
                            ? 'bg-emerald-500'
                            : rd.changeKind === 'removed'
                              ? 'bg-rose-500'
                              : 'bg-[var(--accent)]';
                        return (
                          <div key={rd.id} className="relative pl-4 pr-4 py-2.5 flex flex-col gap-1.5">
                            <span className={`absolute left-0 top-1.5 bottom-1.5 w-[3px] rounded-r ${barColor}`} />
                            <div className="flex items-center gap-2 text-[12px] font-semibold text-[var(--text-primary)] charkle-tabular">
                              <span>{rd.primaryKeyValue}</span>
                              <span className="text-[10.5px] font-medium text-[var(--text-tertiary)]">
                                {rd.changeKind === 'added'
                                  ? '新增行'
                                  : rd.changeKind === 'removed'
                                    ? '删除行'
                                    : `${rd.cellDiffs.length} 处单元格变动`}
                              </span>
                            </div>
                            {rd.cellDiffs.length > 0 && (
                              <div className="flex flex-wrap gap-1.5">
                                {rd.cellDiffs.map((cd) => (
                                  <div
                                    key={cd.id}
                                    className="px-2 py-1 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] text-[11px] charkle-tabular flex items-center gap-1.5"
                                  >
                                    <span className="text-[var(--text-secondary)]">
                                      {cd.columnHeader || `列 ${cd.colIndex + 1}`}:
                                    </span>
                                    <span className="line-through text-rose-600 dark:text-rose-300">
                                      {cd.oldValue || '空'}
                                    </span>
                                    <span className="text-[var(--text-tertiary)]">→</span>
                                    <span className="font-semibold text-emerald-700 dark:text-emerald-300">
                                      {cd.newValue || '空'}
                                    </span>
                                    {cd.newFormula && cd.newFormula !== cd.oldFormula && (
                                      <span className="text-[10px] charkle-mono text-[var(--accent)]">
                                        fx {cd.newFormula}
                                      </span>
                                    )}
                                  </div>
                                ))}
                              </div>
                            )}
                          </div>
                        );
                      })}
                    </div>
                  );
                })()}
              </div>
            ) : filteredHunks.length === 0 ? (
              <div className="max-w-[780px] mx-auto py-12 rounded-[10px] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] text-center text-[13px] text-[var(--text-secondary)]">
                {changedHunks.length === 0
                  ? `${baseBadge} 与 ${targetBadge} 正文内容完全一致`
                  : '当前筛选条件下无匹配差异'}
              </div>
            ) : diffLayout === 'split' ? (
              /* Lockstep 2-Column Split Paper (max-w-[980px]) */
              <div
                data-testid="diff-split-sheet"
                className="max-w-[980px] mx-auto rounded-[10px] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] overflow-hidden"
              >
                <div className="sticky top-0 z-10 h-[32px] grid grid-cols-2 border-b border-[var(--win-stroke-divider)] bg-[var(--bg-subtle)]/90 text-[11.5px] font-semibold text-[var(--text-secondary)] charkle-tabular">
                  <div className="px-4 flex items-center gap-1.5 border-r border-[var(--win-stroke-divider)]">
                    <SubtractCircle16Filled className="w-3.5 h-3.5 text-rose-500" />
                    <span>{baseBadge}</span>
                  </div>
                  <div className="px-4 flex items-center gap-1.5">
                    <AddCircle16Filled className="w-3.5 h-3.5 text-emerald-500" />
                    <span>{targetBadge}</span>
                  </div>
                </div>
                <div className="divide-y divide-[var(--win-stroke-divider)]">
                  {filteredHunks.map((hunk, idx) => {
                    const hasSkipped =
                      onlyChanged &&
                      idx > 0 &&
                      hunk.hunkIndex > filteredHunks[idx - 1]!.hunkIndex + 1;
                    const focused = focusedHunkId === hunk.id;
                    return (
                      <React.Fragment key={hunk.id}>
                        {hasSkipped && (
                          <div className="py-1.5 text-center text-[11px] text-[var(--text-tertiary)] bg-[var(--bg-subtle)]/35">
                            ⋯ 省略未改动段落
                          </div>
                        )}
                        <div
                          ref={(el) => {
                            if (el) hunkRefs.current.set(hunk.id, el);
                            else hunkRefs.current.delete(hunk.id);
                          }}
                          className={[
                            'grid grid-cols-2 text-[13.5px] leading-[1.65]',
                            focused ? 'ring-1 ring-inset ring-[var(--accent)]/60' : '',
                          ].join(' ')}
                        >
                          <div
                            className={[
                              'px-4 py-2.5 border-r border-[var(--win-stroke-divider)] whitespace-pre-wrap break-words',
                              hunk.changeKind === 'removed' || hunk.changeKind === 'modified'
                                ? 'bg-rose-500/[0.04]'
                                : '',
                            ].join(' ')}
                          >
                            {hunk.inlineTokens.length > 0
                              ? renderSelectiveTokens(hunk.inlineTokens, 'base')
                              : (hunk.baseText ?? '')}
                          </div>
                          <div
                            className={[
                              'px-4 py-2.5 whitespace-pre-wrap break-words',
                              hunk.changeKind === 'added' || hunk.changeKind === 'modified'
                                ? 'bg-emerald-500/[0.04]'
                                : '',
                            ].join(' ')}
                          >
                            {hunk.inlineTokens.length > 0
                              ? renderSelectiveTokens(hunk.inlineTokens, 'target')
                              : (hunk.targetText ?? '')}
                          </div>
                        </div>
                      </React.Fragment>
                    );
                  })}
                </div>
              </div>
            ) : (
              /* Continuous Paper Sheet Review (max-w-[780px]) */
              <div
                data-testid="diff-continuous-paper"
                className="max-w-[780px] mx-auto rounded-[10px] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] shadow-[0_6px_24px_rgba(0,0,0,0.06)] py-4 px-5 flex flex-col"
              >
                {filteredHunks.map((hunk, idx) => {
                  const hasSkipped =
                    onlyChanged &&
                    idx > 0 &&
                    hunk.hunkIndex > filteredHunks[idx - 1]!.hunkIndex + 1;
                  const focused = focusedHunkId === hunk.id;
                  const barColor =
                    hunk.changeKind === 'added'
                      ? 'bg-emerald-500'
                      : hunk.changeKind === 'removed'
                        ? 'bg-rose-500'
                        : hunk.changeKind === 'modified' || hunk.changeKind === 'moved'
                          ? 'bg-[var(--accent)]'
                          : 'bg-transparent';

                  return (
                    <React.Fragment key={hunk.id}>
                      {hasSkipped && (
                        <div className="my-2 py-1 text-center text-[11px] text-[var(--text-tertiary)] border-y border-dashed border-[var(--win-stroke-divider)]">
                          ⋯ 省略未改动段落
                        </div>
                      )}
                      <div
                        ref={(el) => {
                          if (el) hunkRefs.current.set(hunk.id, el);
                          else hunkRefs.current.delete(hunk.id);
                        }}
                        onClick={() => setFocusedHunkId(hunk.id)}
                        className={[
                          'relative pl-3.5 pr-2 py-2 rounded-[6px] transition-colors duration-[83ms]',
                          focused ? 'bg-[var(--accent-soft)]/35' : '',
                        ].join(' ')}
                      >
                        <span
                          aria-hidden="true"
                          className={`absolute left-0 top-2 bottom-2 w-[3px] rounded-full ${barColor}`}
                        />

                        {hunk.changeKind !== 'unchanged' && (
                          <div className="mb-1 flex items-center gap-1.5 flex-wrap text-[10.5px]">
                            <span className="text-[var(--text-tertiary)] charkle-mono">
                              #{hunk.hunkIndex + 1}
                            </span>
                            {hunk.changeKind === 'moved' && (
                              <span className="px-1.5 py-[1px] rounded bg-[var(--accent-soft)] text-[var(--accent)] font-medium">
                                段落移动
                              </span>
                            )}
                            {hunk.riskFlags.map((flag) => (
                              <span
                                key={flag}
                                className="px-1.5 py-[1px] rounded bg-amber-500/15 text-amber-700 dark:text-amber-300 font-semibold"
                              >
                                {riskFlagLabel(flag)}
                              </span>
                            ))}
                          </div>
                        )}

                        {hunk.changeKind === 'unchanged' ? (
                          <p className="text-[14px] leading-[1.7] text-[var(--text-primary)]/85 whitespace-pre-wrap break-words">
                            {hunk.targetText ?? hunk.baseText ?? ''}
                          </p>
                        ) : (
                          <div className="flex flex-col gap-1 text-[14px] leading-[1.68]">
                            {hunk.baseText != null && (
                              <div className="flex items-start gap-2">
                                <SubtractCircle16Filled
                                  aria-hidden="true"
                                  className="w-3.5 h-3.5 mt-[5px] text-rose-500 shrink-0"
                                />
                                <div className="flex-1 min-w-0 text-[var(--text-primary)]/90 whitespace-pre-wrap break-words">
                                  {hunk.inlineTokens.length > 0
                                    ? renderSelectiveTokens(hunk.inlineTokens, 'base')
                                    : hunk.baseText}
                                </div>
                              </div>
                            )}
                            {hunk.targetText != null && (
                              <div className="flex items-start gap-2">
                                <AddCircle16Filled
                                  aria-hidden="true"
                                  className="w-3.5 h-3.5 mt-[5px] text-emerald-500 shrink-0"
                                />
                                <div className="flex-1 min-w-0 text-[var(--text-primary)] whitespace-pre-wrap break-words">
                                  {hunk.inlineTokens.length > 0
                                    ? renderSelectiveTokens(hunk.inlineTokens, 'target')
                                    : hunk.targetText}
                                </div>
                              </div>
                            )}
                          </div>
                        )}
                      </div>
                    </React.Fragment>
                  );
                })}
              </div>
            )}
          </div>
        </div>
      )}

      {/* ================================================================= */}
      {/* MODE 3: SCHEME B INTERACTIVE CONTINUOUS PAPER 2-WAY MERGE         */}
      {/* ================================================================= */}
      {studioMode === 'merge' && (
        <div
          data-testid="document-studio-merge-view"
          className="flex-1 min-h-0 flex flex-col overflow-hidden bg-[var(--bg-gallery)]"
        >
          {/* Slim 38px Template Selection Bar */}
          <div className="min-h-[38px] px-4 py-1.5 border-b border-[var(--win-stroke-divider)] bg-[var(--bg-elevated)] flex items-center justify-between gap-2 shrink-0">
            <div className="flex items-center gap-2">
              <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">底稿：</span>
              <SegmentedControl<'target' | 'base'>
                ariaLabel="合并底稿模板"
                size="sm"
                value={preferTargetAsTemplate ? 'target' : 'base'}
                onChange={(v) => setPreferTargetAsTemplate(v === 'target')}
                options={[
                  { value: 'target', label: `以新版为准 (${targetBadge})` },
                  { value: 'base', label: `以旧版为准 (${baseBadge})` },
                ]}
              />
            </div>
            <span className="text-[11.5px] text-[var(--text-tertiary)] charkle-tabular">
              {changedHunks.length} 处差异
            </span>
          </div>

          <div className="flex-1 min-h-0 overflow-y-auto charkle-scroll p-5">
            {comparing ? (
              <div className="py-12 text-center text-[13px] text-[var(--text-secondary)]">
                正在准备合并视图…
              </div>
            ) : !report ? null : !report.canSynthesizeTwoWay ? (
              <div className="max-w-[540px] mx-auto p-6 rounded-[10px] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] text-center flex flex-col items-center gap-3">
                <LockClosed16Regular className="w-6 h-6 text-[var(--text-tertiary)]" />
                <div className="text-[13.5px] font-semibold text-[var(--text-primary)]">
                  当前格式仅支持只读对比
                </div>
                <p className="text-[12px] text-[var(--text-secondary)]">
                  {report.synthesisUnavailableReason ??
                    '当前格式仅支持只读精细对比，请使用系统默认应用修改原稿。'}
                </p>
                <Button
                  variant="standard"
                  size="sm"
                  onClick={() => void transport.revealInExplorer(targetVerAsset.id)}
                >
                  <FolderOpen16Regular className="w-4 h-4" />
                  在资源管理器中显示
                </Button>
              </div>
            ) : (
              <div className="max-w-[780px] mx-auto rounded-[10px] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] shadow-[0_6px_24px_rgba(0,0,0,0.06)] py-4 px-5 flex flex-col gap-3">
                {changedHunks.length === 0 ? (
                  <div className="py-8 text-center text-[13px] text-[var(--text-secondary)]">
                    两个版本暂无差异，无需合并
                  </div>
                ) : (
                  changedHunks.map((hunk) => {
                    const defaultChoice: DocumentMergeChoice = preferTargetAsTemplate
                      ? 'acceptTarget'
                      : 'keepBase';
                    const decision = decisionsByHunk[hunk.id];
                    const activeChoice = decision?.choice ?? defaultChoice;

                    return (
                      <div
                        key={hunk.id}
                        data-testid={`merge-hunk-${hunk.id}`}
                        className="relative pl-3.5 pr-2 py-2.5 rounded-[8px] border border-[var(--win-stroke-divider)] flex flex-col gap-2"
                      >
                        <span
                          aria-hidden="true"
                          className="absolute left-0 top-2.5 bottom-2.5 w-[3px] rounded-full bg-[var(--accent)]"
                        />
                        <div className="flex items-center justify-between gap-2 flex-wrap">
                          <div className="flex items-center gap-1.5 text-[11px]">
                            <span className="charkle-mono text-[var(--text-tertiary)]">
                              #{hunk.hunkIndex + 1}
                            </span>
                            {hunk.riskFlags.map((flag) => (
                              <span
                                key={flag}
                                className="px-1.5 py-[1px] rounded bg-amber-500/15 text-amber-700 dark:text-amber-300 font-semibold text-[10px]"
                              >
                                {riskFlagLabel(flag)}
                              </span>
                            ))}
                          </div>
                          {hunk.isProtectedComplex ? (
                            <span className="inline-flex items-center gap-1 px-2 py-0.5 rounded bg-[var(--bg-subtle)] text-[10.5px] text-[var(--text-secondary)]">
                              <LockClosed16Regular className="w-3 h-3" />
                              <span>受保护结构</span>
                            </span>
                          ) : (
                            <div className="inline-flex items-center gap-1">
                              <button
                                type="button"
                                onClick={() => setHunkDecision(hunk.id, 'keepBase')}
                                className={[
                                  'charkle-pressable px-2 py-0.5 rounded-[var(--win-radius-control)] text-[11px] font-medium cursor-pointer',
                                  activeChoice === 'keepBase'
                                    ? 'bg-[var(--accent-soft)] text-[var(--accent)] font-semibold'
                                    : 'bg-[var(--bg-subtle)] text-[var(--text-secondary)] hover:text-[var(--text-primary)]',
                                ].join(' ')}
                              >
                                保留 {baseBadge}
                              </button>
                              <button
                                type="button"
                                onClick={() => setHunkDecision(hunk.id, 'acceptTarget')}
                                className={[
                                  'charkle-pressable px-2 py-0.5 rounded-[var(--win-radius-control)] text-[11px] font-medium cursor-pointer',
                                  activeChoice === 'acceptTarget'
                                    ? 'bg-[var(--accent-soft)] text-[var(--accent)] font-semibold'
                                    : 'bg-[var(--bg-subtle)] text-[var(--text-secondary)] hover:text-[var(--text-primary)]',
                                ].join(' ')}
                              >
                                采纳 {targetBadge}
                              </button>
                              <button
                                type="button"
                                onClick={() =>
                                  setHunkDecision(
                                    hunk.id,
                                    'customText',
                                    decision?.customText ?? hunk.targetText ?? hunk.baseText ?? '',
                                  )
                                }
                                className={[
                                  'charkle-pressable inline-flex items-center gap-1 px-2 py-0.5 rounded-[var(--win-radius-control)] text-[11px] font-medium cursor-pointer',
                                  activeChoice === 'customText'
                                    ? 'bg-[var(--accent-soft)] text-[var(--accent)] font-semibold'
                                    : 'bg-[var(--bg-subtle)] text-[var(--text-secondary)] hover:text-[var(--text-primary)]',
                                ].join(' ')}
                              >
                                <Edit16Regular className="w-3 h-3" />
                                <span>微调</span>
                              </button>
                            </div>
                          )}
                        </div>

                        {/* Click-to-pick − / + rows */}
                        <div className="flex flex-col gap-1.5 text-[13.5px] leading-[1.65]">
                          {hunk.baseText != null && (
                            <button
                              type="button"
                              disabled={hunk.isProtectedComplex}
                              onClick={() => setHunkDecision(hunk.id, 'keepBase')}
                              className={[
                                'w-full text-left px-2.5 py-1.5 rounded-[6px] border flex items-start gap-2 transition-colors duration-[83ms]',
                                hunk.isProtectedComplex ? 'cursor-default' : 'cursor-pointer',
                                activeChoice === 'keepBase'
                                  ? 'bg-[var(--accent-soft)]/70 border-[var(--accent)]/45 opacity-100'
                                  : 'bg-transparent border-transparent opacity-50 hover:opacity-85',
                              ].join(' ')}
                            >
                              <SubtractCircle16Filled className="w-3.5 h-3.5 mt-[4px] text-rose-500 shrink-0" />
                              <span className="flex-1 min-w-0 whitespace-pre-wrap break-words text-[var(--text-primary)]">
                                {hunk.inlineTokens.length > 0
                                  ? renderSelectiveTokens(hunk.inlineTokens, 'base')
                                  : hunk.baseText}
                              </span>
                              {activeChoice === 'keepBase' && (
                                <CheckmarkCircle16Filled className="w-4 h-4 mt-[3px] text-[var(--accent)] shrink-0" />
                              )}
                            </button>
                          )}

                          {hunk.targetText != null && (
                            <button
                              type="button"
                              disabled={hunk.isProtectedComplex}
                              onClick={() => setHunkDecision(hunk.id, 'acceptTarget')}
                              className={[
                                'w-full text-left px-2.5 py-1.5 rounded-[6px] border flex items-start gap-2 transition-colors duration-[83ms]',
                                hunk.isProtectedComplex ? 'cursor-default' : 'cursor-pointer',
                                activeChoice === 'acceptTarget'
                                  ? 'bg-[var(--accent-soft)]/70 border-[var(--accent)]/45 opacity-100'
                                  : 'bg-transparent border-transparent opacity-50 hover:opacity-85',
                              ].join(' ')}
                            >
                              <AddCircle16Filled className="w-3.5 h-3.5 mt-[4px] text-emerald-500 shrink-0" />
                              <span className="flex-1 min-w-0 whitespace-pre-wrap break-words text-[var(--text-primary)]">
                                {hunk.inlineTokens.length > 0
                                  ? renderSelectiveTokens(hunk.inlineTokens, 'target')
                                  : hunk.targetText}
                              </span>
                              {activeChoice === 'acceptTarget' && (
                                <CheckmarkCircle16Filled className="w-4 h-4 mt-[3px] text-[var(--accent)] shrink-0" />
                              )}
                            </button>
                          )}

                          {activeChoice === 'customText' && !hunk.isProtectedComplex && (
                            <textarea
                              aria-label={`微调段落 #${hunk.hunkIndex + 1}`}
                              rows={3}
                              value={decision?.customText ?? ''}
                              onChange={(e) =>
                                setHunkDecision(hunk.id, 'customText', e.target.value)
                              }
                              className="w-full p-2.5 rounded-[var(--win-radius-control)] bg-[var(--win-workspace-field)] border border-[var(--accent)] text-[13px] text-[var(--text-primary)] leading-relaxed outline-none resize-y"
                            />
                          )}
                        </div>
                      </div>
                    );
                  })
                )}

                {/* Collapsible "合并预览" */}
                <div className="pt-2 border-t border-[var(--win-stroke-divider)]">
                  <button
                    type="button"
                    data-testid="merge-preview-toggle"
                    onClick={() => setMergePreviewExpanded((v) => !v)}
                    className="w-full flex items-center justify-between py-1.5 text-[12px] font-semibold text-[var(--text-secondary)] hover:text-[var(--text-primary)] cursor-pointer"
                  >
                    <span>合并预览</span>
                    {mergePreviewExpanded ? (
                      <ChevronUp16Regular className="w-3.5 h-3.5" />
                    ) : (
                      <ChevronDown16Regular className="w-3.5 h-3.5" />
                    )}
                  </button>
                  {mergePreviewExpanded && (
                    <pre
                      data-testid="merge-preview-content"
                      className="mt-1.5 p-3 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)]/70 border border-[var(--win-stroke-divider)] text-[12.5px] leading-[1.65] text-[var(--text-primary)] whitespace-pre-wrap break-words max-h-[260px] overflow-y-auto charkle-scroll"
                    >
                      {mergedPreviewText}
                    </pre>
                  )}
                </div>
              </div>
            )}
          </div>

          {/* Clean 46px Merge Commit Footer (empty default note!) */}
          {report?.canSynthesizeTwoWay && (
            <div className="h-[46px] px-4 border-t border-[var(--win-stroke-divider)] bg-[var(--bg-elevated)] flex items-center gap-2 shrink-0">
              <input
                type="text"
                aria-label="合并修改人"
                value={mergeEditorDraft}
                onChange={(e) => setMergeEditorDraft(e.target.value)}
                placeholder="修改人"
                className="w-[104px] h-[28px] px-2.5 rounded-[var(--win-radius-control)] bg-[var(--win-workspace-field)] border border-[var(--win-stroke-control)] focus:border-[var(--accent)] text-[12px] text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none"
              />
              <input
                type="text"
                aria-label="合并备注"
                data-testid="merge-note-input"
                value={mergeNoteDraft}
                onChange={(e) => setMergeNoteDraft(e.target.value)}
                placeholder="备注（可选）"
                className="flex-1 min-w-0 h-[28px] px-2.5 rounded-[var(--win-radius-control)] bg-[var(--win-workspace-field)] border border-[var(--win-stroke-control)] focus:border-[var(--accent)] text-[12px] text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none"
              />
              <Button
                variant="accent"
                size="sm"
                data-testid="merge-save-new-version-btn"
                disabled={synthesizing}
                onClick={() => void handleSynthesizeNewVersion()}
              >
                {synthesizing ? '正在保存…' : `保存为新版本 (v${nextMergedVer})`}
              </Button>
            </div>
          )}
        </div>
      )}
    </div>
  );
};
