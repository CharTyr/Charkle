import React, { useEffect, useMemo, useRef, useState } from 'react';
import { createPortal } from 'react-dom';
import {
  Add16Regular,
  Add20Regular,
  AlignBottom16Regular,
  AlignTop16Regular,
  ArrowDown16Regular,
  ArrowSort16Regular,
  ArrowUndo16Regular,
  ArrowUp16Regular,
  ChevronDown12Regular,
  ClipboardPaste16Regular,
  Delete16Regular,
  Dismiss12Regular,
  DocumentCopy16Regular,
  Edit16Regular,
  FolderAdd16Regular,
  FolderArrowUp16Regular,
  FolderOpen16Regular,
  MoreHorizontal16Regular,
  Options16Regular,
  PanelLeftContract20Regular,
  PanelLeftExpand20Regular,
  Pin12Regular,
  Screenshot16Regular,
  Search16Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import {
  Button,
  CharkleBrandMark,
  CharkleFolderIcon,
  CharkleIcon,
  ContextMenu,
  DropdownMenu,
  LayoutGroup,
  MenuItem,
  MenuSeparator,
  ModalShell,
  Popconfirm,
  Popover,
  Tooltip,
  WIN_SPRING_SNAPPY,
  m,
} from '../../design-system';
import {
  SIDEBAR_SECTION_MAP,
  getRecentFrequentSidebarTags,
  getSmartFolderMatchCount,
  getTopTenSidebarTags,
  isSidebarSectionOrderCustomized,
  moveAssetsToFolderWithUndo,
  type SidebarSectionId,
  useCoordinatorStore,
  useLibraryStore,
  useMoodboardStore,
} from '../../stores';
import type { SidebarDestination, SmartFolderRecord } from '../../types/domain';
import { useDndStore } from '../dnd/dndStore';
import { registerPointerDragHandlers } from '../dnd/PointerDragContext';
import { runMaterialPackageImport } from '../import/materialPackageImport';
import { CollapsedFolderPeekFlyout } from './CollapsedFolderPeekFlyout';
import { FolderTree } from './FolderTree';
import { SmartFolderEditorModal } from './SmartFolderEditorModal';
import { useSidebarSectionReorder } from './useSidebarSectionReorder';

function isDestEqual(a: SidebarDestination, b: SidebarDestination): boolean {
  if (a.type !== b.type) return false;
  if ('id' in a && 'id' in b) return a.id === b.id;
  if ('name' in a && 'name' in b) return a.name === b.name;
  return true;
}

const SidebarSelectionIndicator: React.FC<{ instant?: boolean }> = ({ instant = false }) => (
  <m.span
    layoutId="win-sidebar-indicator"
    transition={instant ? { duration: 0 } : WIN_SPRING_SNAPPY}
    aria-hidden="true"
    className="pointer-events-none absolute left-0 inset-y-0 my-auto w-[3px] h-4 rounded-full bg-[var(--accent)]"
  />
);

const SidebarSectionGripDots: React.FC<{ active: boolean }> = ({ active }) => (
  <span
    aria-hidden="true"
    className={[
      'inline-grid grid-cols-2 gap-[2.2px] px-[3px] py-[2px] shrink-0 transition-opacity duration-[120ms] ease-[var(--win-ease-out)]',
      active
        ? 'opacity-75 text-[var(--accent)]'
        : 'opacity-0 group-hover/sec-hdr:opacity-65 text-[var(--text-tertiary)]',
    ].join(' ')}
  >
    {[0, 1, 2, 3, 4, 5].map((i) => (
      <span key={i} className="w-[2.2px] h-[2.2px] rounded-full bg-current" />
    ))}
  </span>
);

const NavRow: React.FC<{
  iconName: string;
  label: string;
  active: boolean;
  instantIndicator?: boolean;
  badge?: number | string | null;
  isActiveMoodboard?: boolean;
  isPinnedOffline?: boolean;
  dotColorHex?: string | null;
  dropHighlight?: boolean;
  dataAttrs?: Record<string, string>;
  onClick: () => void;
  onContextMenu?: (e: React.MouseEvent) => void;
}> = ({
  iconName,
  label,
  active,
  instantIndicator = false,
  badge,
  isActiveMoodboard = false,
  isPinnedOffline = false,
  dotColorHex = null,
  dropHighlight = false,
  dataAttrs,
  onClick,
  onContextMenu,
}) => (
  <button
    type="button"
    onClick={onClick}
    onContextMenu={onContextMenu}
    {...dataAttrs}
    className={[
      'charkle-pressable relative w-full flex items-center gap-2.5 px-2.5 h-[34px] rounded-[var(--win-radius-control)] text-[13px] leading-[18px] cursor-pointer text-left',
      'focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]',
      active
        ? 'bg-[var(--win-workspace-nav-selected)] text-[var(--text-primary)] font-medium'
        : 'text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)]',
      dropHighlight ? 'ring-2 ring-[var(--accent)] bg-[var(--accent-soft)]' : '',
    ].join(' ')}
  >
    {active && <SidebarSelectionIndicator instant={instantIndicator} />}
    <CharkleIcon name={iconName} style="duotone" size={16} isActive={active} />
    <span className="truncate flex-1 min-w-0">{label}</span>
    {dotColorHex && (
      <span
        className="w-[7px] h-[7px] rounded-full shrink-0"
        style={{ backgroundColor: dotColorHex }}
      />
    )}
    {isActiveMoodboard && (
      <Tooltip content="当前活跃情绪板" side="right">
        <span
          aria-label="当前活跃情绪板"
          className="w-1.5 h-1.5 rounded-full bg-[var(--success)] shrink-0"
        />
      </Tooltip>
    )}
    {isPinnedOffline && (
      <Pin12Regular className="w-3 h-3 text-[var(--text-tertiary)] shrink-0" />
    )}
    {badge != null && badge !== 0 && (
      <span className="text-[11px] px-1.5 py-0.5 leading-none charkle-tabular shrink-0 text-[var(--text-tertiary)]">
        {badge}
      </span>
    )}
  </button>
);

export const SidebarView: React.FC = () => {
  const destination = useCoordinatorStore((s) => s.destination);
  const setDestination = useCoordinatorStore((s) => s.setDestination);
  const sidebarCollapsed = useCoordinatorStore((s) => s.sidebarCollapsed);
  const toggleSidebarCollapsed = useCoordinatorStore((s) => s.toggleSidebarCollapsed);
  const sidebarSectionOrder = useCoordinatorStore((s) => s.sidebarSectionOrder);
  const sidebarExpandedFolderIds = useCoordinatorStore((s) => s.sidebarExpandedFolderIds);
  const hasSeededSidebarExpandedFolders = useCoordinatorStore(
    (s) => s.hasSeededSidebarExpandedFolders,
  );
  const toggleSidebarExpandedFolder = useCoordinatorStore(
    (s) => s.toggleSidebarExpandedFolder,
  );
  const seedSidebarExpandedFolders = useCoordinatorStore(
    (s) => s.seedSidebarExpandedFolders,
  );
  const hasWorkspaceOverlayOpen = useCoordinatorStore(
    (s) =>
      Boolean(s.quickLookAssetId) ||
      s.jumpOpen ||
      s.captureOpen ||
      s.settingsOpen ||
      s.onboardingOpen ||
      s.moodboardGeneratorOpen ||
      s.dedupOpen,
  );
  const setSidebarSectionOrder = useCoordinatorStore((s) => s.setSidebarSectionOrder);
  const moveSidebarSection = useCoordinatorStore((s) => s.moveSidebarSection);
  const moveSidebarSectionToTop = useCoordinatorStore((s) => s.moveSidebarSectionToTop);
  const moveSidebarSectionToBottom = useCoordinatorStore((s) => s.moveSidebarSectionToBottom);
  const stepSidebarSection = useCoordinatorStore((s) => s.stepSidebarSection);
  const resetSidebarSectionOrder = useCoordinatorStore((s) => s.resetSidebarSectionOrder);
  const surfaceState = useCoordinatorStore((s) => s.surfaceState);
  const setCaptureOpen = useCoordinatorStore((s) => s.setCaptureOpen);
  const openMoodboardGenerator = useCoordinatorStore((s) => s.openMoodboardGenerator);
  const openDeduplication = useCoordinatorStore((s) => s.openDeduplication);
  const activeMoodboardId = useCoordinatorStore((s) => s.activeMoodboardId);
  const setActiveMoodboardId = useCoordinatorStore((s) => s.setActiveMoodboardId);
  const clearSelection = useCoordinatorStore((s) => s.clearSelection);
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const allAssets = useLibraryStore((s) => s.allAssets);
  const folders = useLibraryStore((s) => s.folders);
  const smartFolders = useLibraryStore((s) => s.smartFolders);
  const tagCounts = useLibraryStore((s) => s.tagCounts);
  const inboxCount = useLibraryStore((s) => s.inboxCount);
  const cutAssetIds = useLibraryStore((s) => s.cutAssetIds);
  const ingestFiles = useLibraryStore((s) => s.ingestFiles);
  const recentlyTouchedTags = useLibraryStore((s) => s.recentlyTouchedTags);
  const tagUsageFrequency = useLibraryStore((s) => s.tagUsageFrequency);
  const recordTouchedTags = useLibraryStore((s) => s.recordTouchedTags);
  const pasteCutAssets = useLibraryStore((s) => s.pasteCutAssets);
  const createFolder = useLibraryStore((s) => s.createFolder);
  const renameFolder = useLibraryStore((s) => s.renameFolder);
  const moveFolder = useLibraryStore((s) => s.moveFolder);
  const updateFolderAppearance = useLibraryStore((s) => s.updateFolderAppearance);
  const deleteFolder = useLibraryStore((s) => s.deleteFolder);
  const permanentlyDeleteAssets = useLibraryStore((s) => s.permanentlyDeleteAssets);
  const saveSmartFolder = useLibraryStore((s) => s.saveSmartFolder);
  const deleteSmartFolder = useLibraryStore((s) => s.deleteSmartFolder);

  const boards = useMoodboardStore((s) => s.boards);
  const openBoard = useMoodboardStore((s) => s.openBoard);
  const setBoardPinnedOffline = useMoodboardStore((s) => s.setBoardPinnedOffline);
  const deleteBoard = useMoodboardStore((s) => s.deleteBoard);

  const pointerDrag = useDndStore((s) => s.pointerDrag);
  const pointerTarget = useDndStore((s) => s.pointerTarget);
  const osFileDrop = useDndStore((s) => s.osFileDrop);

  const [creatingRootFolder, setCreatingRootFolder] = useState(false);
  const [rootFolderName, setRootFolderName] = useState('');
  const [folderSortMenuOpen, setFolderSortMenuOpen] = useState(false);
  const [smartModalOpen, setSmartModalOpen] = useState(false);
  const [editingSmartFolder, setEditingSmartFolder] = useState<SmartFolderRecord | null>(null);
  const [deletingSmartId, setDeletingSmartId] = useState<string | null>(null);
  const [smartContextMenu, setSmartContextMenu] = useState<{
    folder: SmartFolderRecord;
    point: { x: number; y: number };
  } | null>(null);
  const [inboxContextPoint, setInboxContextPoint] = useState<{ x: number; y: number } | null>(null);
  const [trashContextPoint, setTrashContextPoint] = useState<{ x: number; y: number } | null>(null);
  const [emptyTrashIds, setEmptyTrashIds] = useState<string[] | null>(null);
  const [tagsExpanded, setTagsExpanded] = useState(true);
  const [allTagsOpen, setAllTagsOpen] = useState(false);
  const [allTagsQuery, setAllTagsQuery] = useState('');
  const [allTagsSortByCount, setAllTagsSortByCount] = useState(true);
  const [boardMenu, setBoardMenu] = useState<{
    id: string;
    title: string;
    pinnedOffline: boolean;
    point: { x: number; y: number };
  } | null>(null);
  const [sectionContextMenu, setSectionContextMenu] = useState<{
    sectionId: SidebarSectionId;
    point: { x: number; y: number };
  } | null>(null);

  const sectionScrollRef = useRef<HTMLDivElement | null>(null);
  const sectionListRef = useRef<HTMLDivElement | null>(null);
  const collapsedAsideRef = useRef<HTMLElement | null>(null);
  const collapsedFoldersRef = useRef<HTMLDivElement | null>(null);
  const folderSortBtnRef = useRef<HTMLButtonElement | null>(null);
  const smartDeleteAnchorRef = useRef<HTMLButtonElement | null>(null);
  const allTagsBtnRef = useRef<HTMLButtonElement | null>(null);
  const collapsedTagsBtnRef = useRef<HTMLButtonElement | null>(null);
  const rootCreateSettledRef = useRef(false);

  const [folderPeekOpen, setFolderPeekOpen] = useState(false);
  const [hoveredPeekFolderId, setHoveredPeekFolderId] = useState<string | null>(null);
  const [folderPeekAnchorRect, setFolderPeekAnchorRect] = useState<{
    right: number;
    top: number;
    bottom: number;
  } | null>(null);
  const hoveringCollapsedFolderRailRef = useRef(false);
  const hoveringCollapsedFolderPeekRef = useRef(false);
  const folderPeekDismissTimerRef = useRef<number | null>(null);

  const expandedFolderIdSet = useMemo(
    () => new Set(sidebarExpandedFolderIds),
    [sidebarExpandedFolderIds],
  );

  // Seed initial folder expansion even when launching directly into collapsed rail mode
  useEffect(() => {
    if (hasSeededSidebarExpandedFolders || folders.length === 0) return;
    const parents = folders
      .map((f) => f.parentID)
      .filter((id): id is string => Boolean(id));
    seedSidebarExpandedFolders(parents);
  }, [folders, hasSeededSidebarExpandedFolders, seedSidebarExpandedFolders]);

  const cancelFolderPeekDismiss = () => {
    if (folderPeekDismissTimerRef.current !== null) {
      window.clearTimeout(folderPeekDismissTimerRef.current);
      folderPeekDismissTimerRef.current = null;
    }
  };

  const dismissFolderPeekImmediately = () => {
    cancelFolderPeekDismiss();
    hoveringCollapsedFolderRailRef.current = false;
    hoveringCollapsedFolderPeekRef.current = false;
    setFolderPeekOpen(false);
    setHoveredPeekFolderId(null);
  };

  const scheduleFolderPeekDismissIfNeeded = () => {
    cancelFolderPeekDismiss();
    folderPeekDismissTimerRef.current = window.setTimeout(() => {
      folderPeekDismissTimerRef.current = null;
      if (!hoveringCollapsedFolderRailRef.current && !hoveringCollapsedFolderPeekRef.current) {
        setFolderPeekOpen(false);
        setHoveredPeekFolderId(null);
      }
    }, 140);
  };

  const openCollapsedFolderPeek = (folderId: string | null) => {
    if (
      !sidebarCollapsed ||
      folders.length === 0 ||
      hasWorkspaceOverlayOpen ||
      pointerDrag !== null ||
      osFileDrop.active ||
      allTagsOpen
    ) {
      return;
    }
    cancelFolderPeekDismiss();
    hoveringCollapsedFolderRailRef.current = true;
    if (folderId) {
      setHoveredPeekFolderId(folderId);
    }
    const asideRect = collapsedAsideRef.current?.getBoundingClientRect();
    const sectionRect = collapsedFoldersRef.current?.getBoundingClientRect();
    if (asideRect || sectionRect) {
      setFolderPeekAnchorRect({
        right: asideRect ? asideRect.right : (sectionRect?.right ?? 76),
        top: sectionRect ? sectionRect.top : 220,
        bottom: sectionRect ? sectionRect.bottom : 420,
      });
    } else {
      setFolderPeekAnchorRect({ right: 76, top: 220, bottom: 420 });
    }
    setFolderPeekOpen(true);
  };

  useEffect(() => {
    if (
      !sidebarCollapsed ||
      hasWorkspaceOverlayOpen ||
      pointerDrag !== null ||
      osFileDrop.active ||
      allTagsOpen ||
      folders.length === 0
    ) {
      dismissFolderPeekImmediately();
    }
  }, [
    sidebarCollapsed,
    hasWorkspaceOverlayOpen,
    pointerDrag,
    osFileDrop.active,
    allTagsOpen,
    folders.length,
  ]);

  useEffect(() => {
    return () => {
      if (folderPeekDismissTimerRef.current !== null) {
        window.clearTimeout(folderPeekDismissTimerRef.current);
        folderPeekDismissTimerRef.current = null;
      }
    };
  }, []);

  const animationsDisabled = surfaceState?.animationsEnabled === false;

  const visibleExpandedSections = useMemo<SidebarSectionId[]>(
    () =>
      sidebarSectionOrder.filter((id) => {
        if (id === 'smartFolders') return smartFolders.length > 0;
        if (id === 'tags') return tagCounts.length > 0;
        return true;
      }),
    [sidebarSectionOrder, smartFolders.length, tagCounts.length],
  );

  const topFolders = useMemo(
    () => folders.filter((f) => !f.parentID).slice(0, 8),
    [folders],
  );

  const visibleCollapsedSections = useMemo<SidebarSectionId[]>(
    () =>
      sidebarSectionOrder.filter((id) => {
        if (id === 'smartFolders') return smartFolders.length > 0;
        if (id === 'folders') return topFolders.length > 0;
        if (id === 'tags') return tagCounts.length > 0;
        return true;
      }),
    [sidebarSectionOrder, smartFolders.length, topFolders.length, tagCounts.length],
  );

  const isSectionOrderCustomized = useMemo(
    () => isSidebarSectionOrderCustomized(sidebarSectionOrder),
    [sidebarSectionOrder],
  );

  const {
    pressingSectionId,
    activeDragSectionId,
    floatingDragPill,
    recentlyDroppedSectionId,
    dragPillRef,
    dragPillPosRef,
    sectionSlotRefCallbacks,
    capturePositionsForFlip,
    triggerDropSettle,
    getNeighborRipple,
    startSectionPointerDown,
    handleHeaderClickCapture,
    wasRecentSectionDrag,
  } = useSidebarSectionReorder({
    scrollContainerRef: sectionScrollRef,
    sectionListRef,
    visibleSectionIds: visibleExpandedSections,
    animationsDisabled,
    disabled: sidebarCollapsed,
    onMoveSection: moveSidebarSection,
    onRestoreOrder: setSidebarSectionOrder,
  });

  // Register folder asset drop handler at SidebarView level so it stays active even when
  // the sidebar is collapsed to the 64px icon rail (where FolderTree is not mounted).
  useEffect(() => {
    return registerPointerDragHandlers({
      onDropAssetsToFolder: (folderId, assetIds) => {
        const lib = useLibraryStore.getState();
        const targetName = lib.folders.find((f) => f.id === folderId)?.name ?? '文件夹';
        void moveAssetsToFolderWithUndo(
          assetIds,
          folderId,
          targetName,
          useCoordinatorStore.getState().destination,
        );
      },
    });
  }, []);

  const totalNonTrashedCount = useMemo(
    () => allAssets.filter((a) => !a.isTrashed).length,
    [allAssets],
  );
  const untaggedCount = useMemo(
    () => allAssets.filter((a) => !a.isTrashed && a.tags.length === 0).length,
    [allAssets],
  );
  const trashCount = useMemo(
    () => allAssets.filter((a) => a.isTrashed).length,
    [allAssets],
  );

  // Smart Capped Tags (recent 5 + top 10 non-duplicates + active overflow tag)
  const { recentFive, topNonDuplicate, extraSelectedTag, hiddenTagCount } = useMemo(() => {
    const recent = getRecentFrequentSidebarTags(
      tagCounts,
      recentlyTouchedTags,
      tagUsageFrequency,
    );
    const recentLower = new Set(recent.map((t) => t.name.toLowerCase()));
    const topTen = getTopTenSidebarTags(tagCounts);
    const topNonDup = topTen.filter((t) => !recentLower.has(t.name.toLowerCase()));
    const displayedLower = new Set([
      ...recent.map((t) => t.name.toLowerCase()),
      ...topNonDup.map((t) => t.name.toLowerCase()),
    ]);
    let extra = null;
    if (destination.type === 'tag' && !displayedLower.has(destination.name.toLowerCase())) {
      extra =
        tagCounts.find((t) => t.name.toLowerCase() === destination.name.toLowerCase()) ?? null;
    }
    const hidden = Math.max(
      0,
      tagCounts.length - (recent.length + topNonDup.length + (extra ? 1 : 0)),
    );
    return {
      recentFive: recent,
      topNonDuplicate: topNonDup,
      extraSelectedTag: extra,
      hiddenTagCount: hidden,
    };
  }, [tagCounts, recentlyTouchedTags, tagUsageFrequency, destination]);

  const filteredAllTags = useMemo(() => {
    const q = allTagsQuery.trim().toLowerCase();
    const list = q
      ? tagCounts.filter((t) => t.name.toLowerCase().includes(q))
      : [...tagCounts];
    list.sort((a, b) => {
      if (allTagsSortByCount && a.count !== b.count) return b.count - a.count;
      return a.name.localeCompare(b.name, 'zh-CN');
    });
    return list;
  }, [tagCounts, allTagsQuery, allTagsSortByCount]);

  const isDropOverInbox =
    pointerTarget?.kind === 'inbox' ||
    (osFileDrop.active && osFileDrop.target?.kind === 'inbox');
  const isDropOverTrash = pointerTarget?.kind === 'trash';
  const isDropOverFolderRoot =
    pointerTarget?.kind === 'folderRoot' ||
    (osFileDrop.active && osFileDrop.target?.kind === 'folderRoot');
  const dropBoardId =
    pointerTarget?.kind === 'board'
      ? pointerTarget.id
      : osFileDrop.active && osFileDrop.target?.kind === 'board'
        ? osFileDrop.target.id
        : null;

  const handleHeaderDoubleClick = (e: React.MouseEvent) => {
    if ((e.target as HTMLElement).closest('button, input, [data-tauri-drag-region="false"]')) {
      return;
    }
    void getTransport().windowToggleMaximize().catch(() => {});
  };

  const startCreateRootFolder = () => {
    rootCreateSettledRef.current = false;
    setRootFolderName('');
    setCreatingRootFolder(true);
  };

  const cancelCreateRootFolder = () => {
    rootCreateSettledRef.current = true;
    setCreatingRootFolder(false);
    setRootFolderName('');
  };

  const commitRootFolder = async () => {
    if (rootCreateSettledRef.current) return;
    rootCreateSettledRef.current = true;
    const trimmed = rootFolderName.trim();
    setCreatingRootFolder(false);
    setRootFolderName('');
    if (trimmed) {
      try {
        const created = await createFolder(trimmed, null);
        pushToast({ message: `已创建文件夹「${created.name}」`, tone: 'success' });
      } catch (err) {
        pushToast({
          message: `创建文件夹失败：${err instanceof Error ? err.message : String(err)}`,
          tone: 'error',
        });
      }
    }
  };

  const sortRootFolders = async (mode: 'name' | 'count') => {
    setFolderSortMenuOpen(false);
    const roots = folders.filter((f) => !f.parentID);
    const sorted = [...roots].sort((a, b) => {
      if (mode === 'count' && a.assetCount !== b.assetCount) {
        return b.assetCount - a.assetCount;
      }
      return a.name.localeCompare(b.name, 'zh-CN', { numeric: true });
    });
    try {
      for (let i = 0; i < sorted.length; i += 1) {
        await moveFolder(sorted[i].id, null, i);
      }
      pushToast({
        message: mode === 'name' ? '文件夹已按名称排好序' : '文件夹已按素材数量排好序',
        tone: 'info',
      });
    } catch (err) {
      pushToast({
        message: `排序失败：${err instanceof Error ? err.message : String(err)}`,
        tone: 'error',
      });
    }
  };

  const selectBoard = (boardId: string) => {
    setActiveMoodboardId(boardId);
    setDestination({ type: 'moodboard', id: boardId });
    void openBoard(boardId);
  };

  const selectTag = (tagName: string) => {
    recordTouchedTags([tagName]);
    setDestination({ type: 'tag', name: tagName });
  };

  const renderAllTagsPopoverContent = () => (
    <div className="flex flex-col gap-2">
      <div className="win-input-elevation flex items-center gap-1.5 h-8 px-2 rounded-[var(--win-radius-control)]">
        <Search16Regular className="w-3.5 h-3.5 text-[var(--text-tertiary)] shrink-0" />
        <input
          type="text"
          value={allTagsQuery}
          onChange={(e) => setAllTagsQuery(e.target.value)}
          placeholder={`搜索全部 ${tagCounts.length} 个标签…`}
          aria-label="搜索全部标签"
          className="flex-1 min-w-0 bg-transparent text-[12px] text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none"
        />
        {allTagsQuery && (
          <button
            type="button"
            aria-label="清空标签搜索"
            onClick={() => setAllTagsQuery('')}
            className="text-[var(--text-tertiary)] hover:text-[var(--text-primary)] cursor-pointer inline-flex items-center justify-center"
          >
            <Dismiss12Regular className="w-3 h-3" />
          </button>
        )}
        <button
          type="button"
          onClick={() => setAllTagsSortByCount((v) => !v)}
          className="win-control-elevation px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] hover:bg-[var(--win-control-fill-hover)] text-[10.5px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] shrink-0 cursor-pointer"
        >
          {allTagsSortByCount ? '按数量' : '按名称'}
        </button>
      </div>
      <div className="max-h-[300px] overflow-y-auto charkle-scroll flex flex-col gap-0.5">
        {filteredAllTags.length === 0 ? (
          <div className="py-6 text-center text-[12px] text-[var(--text-tertiary)]">
            未找到匹配的标签
          </div>
        ) : (
          filteredAllTags.map((tag) => {
            const selected = destination.type === 'tag' && destination.name === tag.name;
            return (
              <button
                key={tag.name}
                type="button"
                onClick={() => {
                  setAllTagsOpen(false);
                  selectTag(tag.name);
                }}
                className={[
                  'charkle-pressable w-full flex items-center gap-2 px-2.5 h-8 rounded-[var(--win-radius-control)] text-[13px] cursor-pointer text-left',
                  selected
                    ? 'bg-[var(--win-subtle-active)] text-[var(--accent)] font-medium'
                    : 'text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)]',
                ].join(' ')}
              >
                <CharkleIcon name="tag" style="duotone" size={15} isActive={selected} />
                <span className="truncate flex-1 min-w-0">#{tag.name}</span>
                <span className="text-[11px] text-[var(--text-tertiary)] charkle-tabular shrink-0">
                  {tag.count}
                </span>
              </button>
            );
          })
        )}
      </div>
    </div>
  );

  // Collapsed 76px Icon-Only Mica Rail (fluent2-design-system.md §3.2)
  if (sidebarCollapsed) {
    const railBtnClass = (active: boolean, highlighted = false) =>
      [
        'charkle-pressable relative w-[44px] h-[36px] rounded-[var(--win-radius-control)] inline-flex items-center justify-center cursor-pointer shrink-0',
        'focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]',
        active
          ? 'bg-[var(--win-workspace-nav-selected)] text-[var(--accent)]'
          : 'text-[var(--text-secondary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] hover:text-[var(--text-primary)]',
        highlighted ? 'ring-2 ring-[var(--accent)] bg-[var(--accent-soft)]' : '',
      ].join(' ');

    const isAllItemsActive = isDestEqual(destination, { type: 'allItems' });
    const isInboxActive = isDestEqual(destination, { type: 'inbox' });
    const isUntaggedActive = isDestEqual(destination, { type: 'untagged' });
    const isRecentActive = isDestEqual(destination, { type: 'recent' });
    const isMoodboardActive =
      destination.type === 'moodboardsHome' || destination.type === 'moodboard';
    const isPinterestActive = destination.type === 'pinterest';
    const isTrashActive = isDestEqual(destination, { type: 'trash' });
    const isTagActive = destination.type === 'tag';

    const renderCollapsedSection = (sectionId: SidebarSectionId) => {
      switch (sectionId) {
        case 'library':
          return (
            <div
              data-collapsed-section-id="library"
              className="flex flex-col items-center gap-1 w-full"
            >
              <Tooltip content="全部素材" side="right">
                <button
                  type="button"
                  aria-label="全部素材"
                  onClick={() => setDestination({ type: 'allItems' })}
                  className={railBtnClass(isAllItemsActive)}
                >
                  {isAllItemsActive && <SidebarSelectionIndicator />}
                  <CharkleIcon name="library" style="duotone" size={18} isActive={isAllItemsActive} />
                </button>
              </Tooltip>

              <Tooltip content={inboxCount > 0 ? `收件箱 (${inboxCount})` : '收件箱'} side="right">
                <button
                  type="button"
                  aria-label={inboxCount > 0 ? `收件箱 (${inboxCount})` : '收件箱'}
                  data-drop-inbox="true"
                  onClick={() => setDestination({ type: 'inbox' })}
                  className={railBtnClass(isInboxActive, isDropOverInbox)}
                >
                  {isInboxActive && <SidebarSelectionIndicator />}
                  <CharkleIcon name="inbox" style="duotone" size={18} isActive={isInboxActive} />
                </button>
              </Tooltip>

              <Tooltip content="未打标签" side="right">
                <button
                  type="button"
                  aria-label="未打标签"
                  onClick={() => setDestination({ type: 'untagged' })}
                  className={railBtnClass(isUntaggedActive)}
                >
                  {isUntaggedActive && <SidebarSelectionIndicator />}
                  <CharkleIcon
                    name="untagged"
                    style="duotone"
                    size={18}
                    isActive={isUntaggedActive}
                  />
                </button>
              </Tooltip>

              <Tooltip content="最近浏览" side="right">
                <button
                  type="button"
                  aria-label="最近浏览"
                  onClick={() => setDestination({ type: 'recent' })}
                  className={railBtnClass(isRecentActive)}
                >
                  {isRecentActive && <SidebarSelectionIndicator />}
                  <CharkleIcon name="recent" style="duotone" size={18} isActive={isRecentActive} />
                </button>
              </Tooltip>

              <Tooltip content={trashCount > 0 ? `回收站 (${trashCount})` : '回收站'} side="right">
                <button
                  type="button"
                  aria-label={trashCount > 0 ? `回收站 (${trashCount})` : '回收站'}
                  data-drop-trash="true"
                  onClick={() => setDestination({ type: 'trash' })}
                  onContextMenu={(e) => {
                    e.preventDefault();
                    e.stopPropagation();
                    setTrashContextPoint({ x: e.clientX, y: e.clientY });
                  }}
                  className={railBtnClass(isTrashActive, isDropOverTrash)}
                >
                  {isTrashActive && <SidebarSelectionIndicator />}
                  <CharkleIcon name="trash" style="duotone" size={18} isActive={isTrashActive} />
                  {trashCount > 0 && (
                    <span className="absolute top-1.5 right-1.5 w-[6px] h-[6px] rounded-full bg-[var(--danger)]/85" />
                  )}
                </button>
              </Tooltip>
            </div>
          );

        case 'exploration':
          return (
            <div
              data-collapsed-section-id="exploration"
              className="flex flex-col items-center gap-1 w-full"
            >
              <Tooltip content="所有情绪板" side="right">
                <button
                  type="button"
                  aria-label="所有情绪板"
                  onClick={() => setDestination({ type: 'moodboardsHome' })}
                  className={railBtnClass(isMoodboardActive)}
                >
                  {isMoodboardActive && <SidebarSelectionIndicator />}
                  <CharkleIcon
                    name="moodboard"
                    style="duotone"
                    size={18}
                    isActive={isMoodboardActive}
                  />
                </button>
              </Tooltip>

              <Tooltip content="Pinterest 无限空间" side="right">
                <button
                  type="button"
                  aria-label="Pinterest 无限空间"
                  data-testid="sidebar-pinterest-rail-btn"
                  onClick={() => setDestination({ type: 'pinterest' })}
                  className={railBtnClass(isPinterestActive)}
                >
                  {isPinterestActive && <SidebarSelectionIndicator />}
                  <CharkleIcon
                    name="compass"
                    style="duotone"
                    size={18}
                    isActive={isPinterestActive}
                  />
                </button>
              </Tooltip>
            </div>
          );

        case 'smartFolders':
          return (
            <div
              data-collapsed-section-id="smartFolders"
              className="flex flex-col items-center gap-1 w-full"
            >
              {smartFolders.slice(0, 6).map((sf) => {
                const active = destination.type === 'smartFolder' && destination.id === sf.id;
                const count = getSmartFolderMatchCount(allAssets, sf.rule);
                return (
                  <Tooltip key={sf.id} content={`智能文件夹：${sf.name} (${count})`} side="right">
                    <button
                      type="button"
                      aria-label={`智能文件夹 ${sf.name}`}
                      onClick={() => setDestination({ type: 'smartFolder', id: sf.id })}
                      className={railBtnClass(active)}
                    >
                      {active && <SidebarSelectionIndicator />}
                      <CharkleIcon
                        name="smart-folder"
                        style="duotone"
                        size={18}
                        isActive={active}
                        tintHex={sf.colorHex}
                      />
                    </button>
                  </Tooltip>
                );
              })}
            </div>
          );

        case 'folders':
          return (
            <div
              ref={collapsedFoldersRef}
              data-collapsed-section-id="folders"
              onMouseEnter={() => openCollapsedFolderPeek(null)}
              onMouseLeave={() => {
                hoveringCollapsedFolderRailRef.current = false;
                scheduleFolderPeekDismissIfNeeded();
              }}
              className="flex flex-col items-center gap-1 w-full"
            >
              {topFolders.map((folder) => {
                const active = destination.type === 'folder' && destination.id === folder.id;
                const dropHi =
                  (pointerTarget?.kind === 'folder' && pointerTarget.id === folder.id) ||
                  (osFileDrop.active &&
                    osFileDrop.target?.kind === 'folder' &&
                    osFileDrop.target.id === folder.id);
                return (
                  <button
                    key={folder.id}
                    type="button"
                    aria-label={folder.name}
                    data-drop-folder-id={folder.id}
                    data-drop-label={folder.name}
                    onMouseEnter={() => openCollapsedFolderPeek(folder.id)}
                    onClick={() => {
                      dismissFolderPeekImmediately();
                      setDestination({ type: 'folder', id: folder.id });
                    }}
                    className={railBtnClass(active, dropHi)}
                  >
                    {active && <SidebarSelectionIndicator />}
                    <CharkleFolderIcon
                      colorHex={folder.colorHex}
                      customSymbol={folder.customSymbol}
                      size={18}
                      isActive={active}
                    />
                  </button>
                );
              })}
            </div>
          );

        case 'tags':
          return (
            <div
              data-collapsed-section-id="tags"
              className="flex flex-col items-center gap-1 w-full"
            >
              <Tooltip content={`查看全部标签 (${tagCounts.length})`} side="right">
                <button
                  ref={collapsedTagsBtnRef}
                  type="button"
                  aria-label="查看全部标签"
                  onClick={() => setAllTagsOpen((v) => !v)}
                  className={railBtnClass(allTagsOpen || isTagActive)}
                >
                  {isTagActive && <SidebarSelectionIndicator />}
                  <CharkleIcon
                    name="tag"
                    style="duotone"
                    size={18}
                    isActive={allTagsOpen || isTagActive}
                  />
                </button>
              </Tooltip>
            </div>
          );
      }
    };

    return (
      <LayoutGroup id="win-sidebar">
        <aside
          ref={collapsedAsideRef}
          aria-label="主导航侧边栏"
          data-collapsed="true"
          data-backdrop={surfaceState?.backdrop ?? 'solidFallback'}
          className="charkle-sidebar-surface w-full min-w-0 shrink-0 h-full flex flex-col items-center select-none"
        >
          {/* Top 40px Drag Header — centered BrandMark */}
          <div
            data-tauri-drag-region
            onDoubleClick={handleHeaderDoubleClick}
            className="h-[40px] shrink-0 w-full flex items-center justify-center"
          >
            <CharkleBrandMark size={20} />
          </div>

          {/* Compact Rail Utility Actions */}
          <div className="pb-2 flex flex-col items-center gap-1">
            <Tooltip content="展开侧边栏" shortcut="Ctrl+\" side="right">
              <button
                type="button"
                onClick={toggleSidebarCollapsed}
                aria-label="展开侧边栏"
                className={railBtnClass(false)}
              >
                <PanelLeftExpand20Regular className="w-[18px] h-[18px]" />
              </button>
            </Tooltip>

            <Tooltip content="导入或采集素材" shortcut="Ctrl+N" side="right">
              <button
                type="button"
                onClick={() => setCaptureOpen(true)}
                aria-label="导入或采集素材"
                className={railBtnClass(false)}
              >
                <Add20Regular className="w-[18px] h-[18px]" />
              </button>
            </Tooltip>
          </div>

          <div className="w-8 h-px bg-[var(--win-stroke-divider)] my-0.5 shrink-0" />

          {/* Main Navigation Icons (synchronized with custom section order) */}
          <div className="flex-1 min-h-0 overflow-y-auto charkle-scroll-hidden py-1.5 flex flex-col items-center gap-1 w-full">
            {visibleCollapsedSections.map((sectionId, idx) => (
              <React.Fragment key={sectionId}>
                {idx > 0 && (
                  <div className="w-6 h-px bg-[var(--win-stroke-divider)] my-0.5 shrink-0" />
                )}
                {renderCollapsedSection(sectionId)}
              </React.Fragment>
            ))}
          </div>

          <Popover
            open={allTagsOpen}
            onOpenChange={setAllTagsOpen}
            anchorEl={collapsedTagsBtnRef.current}
            placement="right-start"
            className="w-[272px] p-2.5"
          >
            {renderAllTagsPopoverContent()}
          </Popover>

          <CollapsedFolderPeekFlyout
            open={folderPeekOpen}
            anchorRect={folderPeekAnchorRect}
            folders={folders}
            allAssets={allAssets}
            activeFolderId={destination.type === 'folder' ? destination.id : null}
            hoveredFolderId={hoveredPeekFolderId}
            expandedFolderIds={expandedFolderIdSet}
            animationsDisabled={animationsDisabled}
            onHoverFolderChange={setHoveredPeekFolderId}
            onMouseEnter={() => {
              cancelFolderPeekDismiss();
              hoveringCollapsedFolderPeekRef.current = true;
            }}
            onMouseLeave={() => {
              hoveringCollapsedFolderPeekRef.current = false;
              scheduleFolderPeekDismissIfNeeded();
            }}
            onToggleExpand={toggleSidebarExpandedFolder}
            onSelectFolder={(folderId) => {
              dismissFolderPeekImmediately();
              setDestination({ type: 'folder', id: folderId });
            }}
            onExpandSidebar={() => {
              dismissFolderPeekImmediately();
              toggleSidebarCollapsed();
            }}
          />

          <ContextMenu
            open={trashContextPoint !== null}
            onOpenChange={(open) => {
              if (!open) setTrashContextPoint(null);
            }}
            anchorPoint={trashContextPoint}
            className="w-[184px]"
          >
            <div data-testid="sidebar-trash-context-menu">
              <MenuItem
                icon={<CharkleIcon name="trash" style="duotone" size={15} />}
                onSelect={() => {
                  setTrashContextPoint(null);
                  setDestination({ type: 'trash' });
                }}
              >
                打开回收站
              </MenuItem>
              <MenuSeparator />
              <MenuItem
                tone="danger"
                disabled={trashCount === 0}
                icon={<Delete16Regular className="w-4 h-4" />}
                onSelect={() => {
                  setTrashContextPoint(null);
                  const trashedIds = allAssets.filter((a) => a.isTrashed).map((a) => a.id);
                  if (trashedIds.length > 0) setEmptyTrashIds(trashedIds);
                }}
              >
                清空回收站…
              </MenuItem>
            </div>
          </ContextMenu>

          <ModalShell
            open={emptyTrashIds !== null}
            onClose={() => setEmptyTrashIds(null)}
            closeOnBackdrop={false}
            zIndexBase={180}
            title={`清空回收站（共 ${emptyTrashIds?.length ?? 0} 项）？`}
            width="sm"
            footer={
              <>
                <Button variant="standard" onClick={() => setEmptyTrashIds(null)}>
                  取消
                </Button>
                <Button
                  variant="danger"
                  onClick={async () => {
                    const ids = emptyTrashIds ?? [];
                    clearSelection();
                    setEmptyTrashIds(null);
                    if (ids.length > 0) {
                      await permanentlyDeleteAssets(ids, destination);
                    }
                  }}
                >
                  彻底删除
                </Button>
              </>
            }
          >
            <p className="text-[13px] text-[var(--text-secondary)] leading-relaxed charkle-prose">
              彻底删除后将无法从回收站恢复。
            </p>
          </ModalShell>

        </aside>
      </LayoutGroup>
    );
  }

  const getSectionItemCount = (sectionId: SidebarSectionId): number => {
    switch (sectionId) {
      case 'library':
        return 5;
      case 'exploration':
        return 2 + boards.length;
      case 'smartFolders':
        return smartFolders.length;
      case 'folders':
        return folders.length;
      case 'tags':
        return tagCounts.length;
    }
  };

  const openSectionHeaderContextMenu = (
    e: React.MouseEvent<HTMLElement>,
    sectionId: SidebarSectionId,
  ) => {
    e.preventDefault();
    e.stopPropagation();
    if (activeDragSectionId !== null) return;
    setSectionContextMenu({ sectionId, point: { x: e.clientX, y: e.clientY } });
  };

  const renderSectionHeader = (
    sectionId: SidebarSectionId,
    opts: {
      isPressing: boolean;
      isDraggingSelf: boolean;
      isAnyDragging: boolean;
      actions?: React.ReactNode;
      extraDataAttrs?: Record<string, string>;
      highlightRing?: boolean;
      customLeft?: React.ReactNode;
    },
  ) => {
    const def = SIDEBAR_SECTION_MAP[sectionId];
    const {
      isPressing,
      isDraggingSelf,
      isAnyDragging,
      actions,
      extraDataAttrs,
      highlightRing,
      customLeft,
    } = opts;
    return (
      <div
        {...extraDataAttrs}
        data-sidebar-section-header={sectionId}
        data-pressing={isPressing ? 'true' : undefined}
        data-dragging-self={isDraggingSelf ? 'true' : undefined}
        onClickCapture={handleHeaderClickCapture}
        onPointerDown={(e) =>
          startSectionPointerDown(e, {
            sectionId,
            label: def.label,
            iconName: def.iconName,
            itemCount: getSectionItemCount(sectionId),
          })
        }
        onContextMenu={(e) => openSectionHeaderContextMenu(e, sectionId)}
        className={[
          'group/sec-hdr win-sidebar-section-header relative flex items-center justify-between gap-1 min-h-[28px] px-2 py-0.5 rounded-[var(--win-radius-control)] select-none touch-none',
          isAnyDragging
            ? 'cursor-grabbing'
            : 'cursor-grab hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)]',
          highlightRing ? 'bg-[var(--accent-soft)] ring-1 ring-[var(--accent)]' : '',
        ].join(' ')}
      >
        {customLeft ?? (
          <div className="flex items-center gap-1.5 min-w-0 py-0.5">
            <span className="text-[11px] font-semibold tracking-[0.02em] text-[var(--text-tertiary)] group-hover/sec-hdr:text-[var(--text-secondary)] truncate">
              {def.label}
            </span>
            <SidebarSectionGripDots active={isPressing || isDraggingSelf} />
          </div>
        )}

        {actions && (
          <div data-section-drag-ignore="true" className="flex items-center gap-0.5 shrink-0">
            {actions}
          </div>
        )}
      </div>
    );
  };

  const renderExpandedSectionBody = (
    sectionId: SidebarSectionId,
    isPressing: boolean,
    isDraggingSelf: boolean,
    isAnyDragging: boolean,
  ): React.ReactNode => {
    switch (sectionId) {
      case 'library':
        return (
          <>
            {renderSectionHeader('library', {
              isPressing,
              isDraggingSelf,
              isAnyDragging,
              actions: (
                <Tooltip content="素材库工具" side="right">
                  <span className="inline-flex shrink-0">
                    <DropdownMenu
                      side="bottom"
                      align="end"
                      trigger={
                        <button
                          type="button"
                          aria-label="素材库工具"
                          data-testid="sidebar-library-more-btn"
                          className="charkle-pressable h-6 w-6 inline-flex items-center justify-center rounded-[var(--win-radius-control)] text-[var(--text-tertiary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]"
                        >
                          <MoreHorizontal16Regular className="w-3.5 h-3.5" />
                        </button>
                      }
                    >
                      <MenuItem
                        icon={<DocumentCopy16Regular className="w-4 h-4" />}
                        shortcut="Ctrl+Shift+D"
                        data-testid="sidebar-smart-dedup-btn"
                        onSelect={() => openDeduplication({ type: 'allActive' })}
                      >
                        智能去重
                      </MenuItem>
                      <MenuItem
                        icon={<FolderOpen16Regular className="w-4 h-4" />}
                        shortcut="Ctrl+Shift+I"
                        onSelect={() => void runMaterialPackageImport('files')}
                      >
                        导入外部素材包…
                      </MenuItem>
                      <MenuItem
                        icon={<CharkleIcon name="smart-folder" style="duotone" size={16} />}
                        onSelect={() => {
                          setEditingSmartFolder(null);
                          setSmartModalOpen(true);
                        }}
                      >
                        新建智能文件夹…
                      </MenuItem>
                    </DropdownMenu>
                  </span>
                </Tooltip>
              ),
            })}
            <nav aria-label="素材库导航" className="flex flex-col gap-0.5">
              <NavRow
                iconName="library"
                label="全部素材"
                badge={totalNonTrashedCount || null}
                active={isDestEqual(destination, { type: 'allItems' })}
                instantIndicator={isAnyDragging}
                onClick={() => setDestination({ type: 'allItems' })}
              />
              <NavRow
                iconName="inbox"
                label="收件箱"
                badge={inboxCount || null}
                dropHighlight={isDropOverInbox}
                dataAttrs={{ 'data-drop-inbox': 'true' }}
                active={isDestEqual(destination, { type: 'inbox' })}
                instantIndicator={isAnyDragging}
                onClick={() => setDestination({ type: 'inbox' })}
                onContextMenu={(e) => {
                  if (cutAssetIds.length === 0) return;
                  e.preventDefault();
                  e.stopPropagation();
                  setInboxContextPoint({ x: e.clientX, y: e.clientY });
                }}
              />
              <NavRow
                iconName="untagged"
                label="未打标签"
                badge={untaggedCount || null}
                active={isDestEqual(destination, { type: 'untagged' })}
                instantIndicator={isAnyDragging}
                onClick={() => setDestination({ type: 'untagged' })}
              />
              <NavRow
                iconName="recent"
                label="最近浏览"
                active={isDestEqual(destination, { type: 'recent' })}
                instantIndicator={isAnyDragging}
                onClick={() => setDestination({ type: 'recent' })}
              />
              <NavRow
                iconName="trash"
                label="回收站"
                badge={trashCount || null}
                dropHighlight={isDropOverTrash}
                dataAttrs={{ 'data-drop-trash': 'true' }}
                active={isDestEqual(destination, { type: 'trash' })}
                instantIndicator={isAnyDragging}
                onClick={() => setDestination({ type: 'trash' })}
                onContextMenu={(e) => {
                  e.preventDefault();
                  e.stopPropagation();
                  setTrashContextPoint({ x: e.clientX, y: e.clientY });
                }}
              />
            </nav>
          </>
        );

      case 'exploration':
        return (
          <>
            {renderSectionHeader('exploration', {
              isPressing,
              isDraggingSelf,
              isAnyDragging,
              actions: (
                <Tooltip content="快速生成情绪板" side="right">
                  <button
                    type="button"
                    onClick={() => openMoodboardGenerator('prompt')}
                    aria-label="快速生成情绪板"
                    className="charkle-pressable h-6 w-6 inline-flex items-center justify-center rounded-[var(--win-radius-control)] text-[var(--text-tertiary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]"
                  >
                    <Add16Regular className="w-3.5 h-3.5" />
                  </button>
                </Tooltip>
              ),
            })}

            <NavRow
              iconName="moodboard"
              label="所有情绪板"
              badge={boards.length || null}
              active={destination.type === 'moodboardsHome'}
              instantIndicator={isAnyDragging}
              onClick={() => setDestination({ type: 'moodboardsHome' })}
            />

            <NavRow
              iconName="compass"
              label="Pinterest 空间"
              dataAttrs={{ 'data-testid': 'sidebar-pinterest-nav-btn' }}
              active={destination.type === 'pinterest'}
              instantIndicator={isAnyDragging}
              onClick={() => setDestination({ type: 'pinterest' })}
            />

            {boards.map((board) => (
              <NavRow
                key={board.id}
                iconName="moodboard"
                label={board.title}
                badge={board.itemCount || null}
                isActiveMoodboard={activeMoodboardId === board.id}
                isPinnedOffline={board.pinnedOffline}
                dropHighlight={dropBoardId === board.id}
                dataAttrs={{ 'data-drop-board-id': board.id, 'data-drop-label': board.title }}
                active={destination.type === 'moodboard' && destination.id === board.id}
                instantIndicator={isAnyDragging}
                onClick={() => selectBoard(board.id)}
                onContextMenu={(e) => {
                  e.preventDefault();
                  e.stopPropagation();
                  setBoardMenu({
                    id: board.id,
                    title: board.title,
                    pinnedOffline: board.pinnedOffline,
                    point: { x: e.clientX, y: e.clientY },
                  });
                }}
              />
            ))}
          </>
        );

      case 'smartFolders':
        return (
          <>
            {renderSectionHeader('smartFolders', {
              isPressing,
              isDraggingSelf,
              isAnyDragging,
              actions: (
                <Tooltip content="新建智能文件夹（按标签、描述、颜色或类型自动归集）" side="right">
                  <button
                    type="button"
                    aria-label="新建智能文件夹"
                    onClick={() => {
                      setEditingSmartFolder(null);
                      setSmartModalOpen(true);
                    }}
                    className="charkle-pressable h-6 w-6 inline-flex items-center justify-center rounded-[var(--win-radius-control)] text-[var(--text-tertiary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]"
                  >
                    <Add16Regular className="w-3.5 h-3.5" />
                  </button>
                </Tooltip>
              ),
            })}

            <div className="flex flex-col gap-0.5">
              {smartFolders.map((sf) => {
                const active = destination.type === 'smartFolder' && destination.id === sf.id;
                const matchCount = getSmartFolderMatchCount(allAssets, sf.rule);
                return (
                  <div
                    key={sf.id}
                    role="button"
                    tabIndex={0}
                    onClick={() => setDestination({ type: 'smartFolder', id: sf.id })}
                    onKeyDown={(e) => {
                      if (e.key === 'Enter' || e.key === ' ') {
                        e.preventDefault();
                        setDestination({ type: 'smartFolder', id: sf.id });
                      }
                    }}
                    onContextMenu={(e) => {
                      e.preventDefault();
                      e.stopPropagation();
                      setSmartContextMenu({
                        folder: sf,
                        point: { x: e.clientX, y: e.clientY },
                      });
                    }}
                    className={[
                      'group relative flex items-center gap-2.5 px-2.5 h-[34px] rounded-[var(--win-radius-control)] text-[13px] leading-[18px] cursor-pointer',
                      'focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]',
                      active
                        ? 'bg-[var(--win-workspace-nav-selected)] text-[var(--text-primary)] font-medium'
                        : 'text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)]',
                    ].join(' ')}
                  >
                    {active && <SidebarSelectionIndicator instant={isAnyDragging} />}
                    <CharkleIcon
                      name="smart-folder"
                      style="duotone"
                      size={16}
                      isActive={active}
                      tintHex={sf.colorHex}
                    />
                    <span className="truncate flex-1 min-w-0">{sf.name}</span>
                    {matchCount > 0 && (
                      <span
                        className={[
                          'text-[11px] text-[var(--text-tertiary)] charkle-tabular',
                          deletingSmartId === sf.id ? 'hidden' : 'group-hover:hidden',
                        ].join(' ')}
                      >
                        {matchCount}
                      </span>
                    )}
                    <div
                      className={[
                        'items-center gap-0.5 shrink-0',
                        deletingSmartId === sf.id ? 'flex' : 'hidden group-hover:flex',
                      ].join(' ')}
                    >
                      <button
                        type="button"
                        aria-label={`编辑智能文件夹 ${sf.name}`}
                        onClick={(e) => {
                          e.stopPropagation();
                          setEditingSmartFolder(sf);
                          setSmartModalOpen(true);
                        }}
                        className="h-6 w-6 inline-flex items-center justify-center rounded-[var(--win-radius-control)] text-[var(--text-secondary)] hover:bg-[var(--win-subtle-hover)] hover:text-[var(--text-primary)] cursor-pointer"
                      >
                        <Edit16Regular className="w-3.5 h-3.5" />
                      </button>
                      <button
                        type="button"
                        aria-label={`删除智能文件夹 ${sf.name}`}
                        onClick={(e) => {
                          e.stopPropagation();
                          smartDeleteAnchorRef.current = e.currentTarget;
                          setDeletingSmartId(sf.id);
                        }}
                        className="h-6 w-6 inline-flex items-center justify-center rounded-[var(--win-radius-control)] text-[var(--danger)] hover:bg-[var(--danger-soft)] cursor-pointer"
                      >
                        <Delete16Regular className="w-3.5 h-3.5" />
                      </button>
                    </div>
                  </div>
                );
              })}
            </div>
          </>
        );

      case 'folders':
        return (
          <>
            {renderSectionHeader('folders', {
              isPressing,
              isDraggingSelf,
              isAnyDragging,
              extraDataAttrs: { 'data-drop-folder-root': 'true' },
              highlightRing: isDropOverFolderRoot,
              actions: (
                <>
                  {folders.length > 1 && (
                    <Tooltip content="排序文件夹" side="right">
                      <button
                        ref={folderSortBtnRef}
                        type="button"
                        aria-label="排序文件夹"
                        onClick={() => setFolderSortMenuOpen((v) => !v)}
                        className="charkle-pressable h-6 w-6 inline-flex items-center justify-center rounded-[var(--win-radius-control)] text-[var(--text-tertiary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]"
                      >
                        <ArrowSort16Regular className="w-3.5 h-3.5" />
                      </button>
                    </Tooltip>
                  )}
                  <Tooltip content="新建文件夹（也可拖入外部文件夹）" side="right">
                    <button
                      type="button"
                      aria-label="新建文件夹"
                      onClick={startCreateRootFolder}
                      className="charkle-pressable h-6 w-6 inline-flex items-center justify-center rounded-[var(--win-radius-control)] text-[var(--text-tertiary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]"
                    >
                      <Add16Regular className="w-3.5 h-3.5" />
                    </button>
                  </Tooltip>
                </>
              ),
            })}

            {creatingRootFolder && (
              <div className="px-1 py-0.5">
                <input
                  type="text"
                  value={rootFolderName}
                  autoFocus
                  placeholder="新文件夹名称…"
                  aria-label="新文件夹名称"
                  onChange={(e) => setRootFolderName(e.target.value)}
                  onBlur={() => void commitRootFolder()}
                  onKeyDown={(e) => {
                    if (e.nativeEvent.isComposing || e.keyCode === 229) return;
                    if (e.key === 'Enter') {
                      e.preventDefault();
                      e.stopPropagation();
                      void commitRootFolder();
                    } else if (e.key === 'Escape') {
                      e.preventDefault();
                      e.stopPropagation();
                      cancelCreateRootFolder();
                    }
                  }}
                  className="win-input-elevation w-full h-8 px-2 rounded-[var(--win-radius-control)] text-[13px] text-[var(--text-primary)] outline-none"
                />
              </div>
            )}

            <FolderTree
              folders={folders}
              activeFolderId={destination.type === 'folder' ? destination.id : null}
              suppressSelectionMotion={isAnyDragging}
              onSelectFolder={(id) => setDestination({ type: 'folder', id })}
              onCreateSubfolder={async (parentId, name) => {
                const created = await createFolder(name, parentId);
                pushToast({ message: `已创建文件夹「${created.name}」`, tone: 'success' });
              }}
              onRenameFolder={async (id, name) => {
                await renameFolder(id, name);
              }}
              onMoveFolder={async (id, newParentId, idx) => {
                await moveFolder(id, newParentId, idx);
              }}
              onUpdateAppearance={async (id, hex, sym) => {
                await updateFolderAppearance(id, hex, sym);
              }}
              onDeleteFolder={async (id, trashContents) => {
                await deleteFolder(id, trashContents, destination);
              }}
              onDropAssets={async (folderId, assetIds) => {
                const targetName = folders.find((f) => f.id === folderId)?.name ?? '文件夹';
                await moveAssetsToFolderWithUndo(assetIds, folderId, targetName, destination);
              }}
            />
          </>
        );

      case 'tags':
        return (
          <>
            {renderSectionHeader('tags', {
              isPressing,
              isDraggingSelf,
              isAnyDragging,
              customLeft: (
                <button
                  type="button"
                  onClick={() => {
                    if (wasRecentSectionDrag()) return;
                    setTagsExpanded((v) => !v);
                  }}
                  aria-expanded={tagsExpanded}
                  className={[
                    'flex-1 min-w-0 flex items-center gap-1 py-0.5 rounded-[var(--win-radius-control)] text-[11px] font-semibold tracking-[0.02em] text-[var(--text-tertiary)] group-hover/sec-hdr:text-[var(--text-secondary)] text-left focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]',
                    isAnyDragging ? 'cursor-grabbing' : 'cursor-pointer',
                  ].join(' ')}
                >
                  <ChevronDown12Regular
                    className={`w-3 h-3 shrink-0 transition-transform duration-150 ${tagsExpanded ? '' : '-rotate-90'}`}
                  />
                  <span className="truncate">标签</span>
                  <span className="font-normal charkle-tabular shrink-0">{tagCounts.length}</span>
                  <SidebarSectionGripDots active={isPressing || isDraggingSelf} />
                </button>
              ),
              actions: (
                <button
                  ref={allTagsBtnRef}
                  type="button"
                  aria-label={`查看全部 ${tagCounts.length} 个标签`}
                  onClick={() => setAllTagsOpen((v) => !v)}
                  className="charkle-pressable px-2 py-0.5 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[11px] font-medium text-[var(--text-secondary)] hover:text-[var(--accent)] cursor-pointer focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]"
                >
                  全部
                </button>
              ),
            })}

            {tagsExpanded && (
              <div className="flex flex-col gap-0.5">
                {tagCounts.length <= 10 ? (
                  [...tagCounts]
                    .sort(
                      (a, b) => b.count - a.count || a.name.localeCompare(b.name, 'zh-CN'),
                    )
                    .map((tag) => (
                      <NavRow
                        key={`flat-${tag.name}`}
                        iconName="tag"
                        label={`#${tag.name}`}
                        badge={tag.count}
                        active={destination.type === 'tag' && destination.name === tag.name}
                        instantIndicator={isAnyDragging}
                        onClick={() => selectTag(tag.name)}
                      />
                    ))
                ) : (
                  <>
                    {extraSelectedTag && (
                      <NavRow
                        iconName="tag"
                        label={`#${extraSelectedTag.name}`}
                        badge={extraSelectedTag.count}
                        active
                        instantIndicator={isAnyDragging}
                        onClick={() => selectTag(extraSelectedTag.name)}
                      />
                    )}

                    {recentFive.length > 0 && (
                      <>
                        <div className="px-2.5 pt-1 pb-0.5 text-[10px] font-semibold text-[var(--text-tertiary)]">
                          最近常用
                        </div>
                        {recentFive.map((tag) => (
                          <NavRow
                            key={`recent-${tag.name}`}
                            iconName="tag"
                            label={`#${tag.name}`}
                            badge={tag.count}
                            active={destination.type === 'tag' && destination.name === tag.name}
                            instantIndicator={isAnyDragging}
                            onClick={() => selectTag(tag.name)}
                          />
                        ))}
                      </>
                    )}

                    {topNonDuplicate.length > 0 && (
                      <>
                        {recentFive.length > 0 && (
                          <div className="px-2.5 pt-1.5 pb-0.5 text-[10px] font-semibold text-[var(--text-tertiary)]">
                            高频标签
                          </div>
                        )}
                        {topNonDuplicate.map((tag) => (
                          <NavRow
                            key={`top-${tag.name}`}
                            iconName="tag"
                            label={`#${tag.name}`}
                            badge={tag.count}
                            active={destination.type === 'tag' && destination.name === tag.name}
                            instantIndicator={isAnyDragging}
                            onClick={() => selectTag(tag.name)}
                          />
                        ))}
                      </>
                    )}

                    {hiddenTagCount > 0 && (
                      <button
                        type="button"
                        onClick={() => setAllTagsOpen(true)}
                        className="charkle-pressable mt-1 mx-0.5 h-7 px-2.5 rounded-[var(--win-radius-control)] hover:bg-[var(--win-subtle-hover)] text-[11.5px] font-medium text-[var(--text-secondary)] flex items-center gap-1.5 cursor-pointer"
                      >
                        <MoreHorizontal16Regular className="w-3.5 h-3.5 shrink-0" />
                        <span className="truncate">
                          查看全部 {tagCounts.length} 个标签（已隐藏 {hiddenTagCount} 个）
                        </span>
                      </button>
                    )}
                  </>
                )}
              </div>
            )}
          </>
        );
    }
  };

  const contextSectionIndex = sectionContextMenu
    ? visibleExpandedSections.indexOf(sectionContextMenu.sectionId)
    : -1;
  const contextSectionIsFirst = contextSectionIndex <= 0;
  const contextSectionIsLast =
    contextSectionIndex === -1 || contextSectionIndex >= visibleExpandedSections.length - 1;

  // Expanded 248px Full-Height Mica Alt NavigationView
  return (
    <LayoutGroup id="win-sidebar">
      <aside
        aria-label="主导航侧边栏"
        data-collapsed="false"
        data-backdrop={surfaceState?.backdrop ?? 'solidFallback'}
        className="charkle-sidebar-surface w-full min-w-0 shrink-0 h-full flex flex-col select-none"
      >
        {/* Top 40px Drag Header: BrandMark + Wordmark + Collapse (Ctrl+\) */}
        <div
          data-tauri-drag-region
          onDoubleClick={handleHeaderDoubleClick}
          className="h-[40px] shrink-0 flex items-center justify-between px-3"
        >
          <div
            data-tauri-drag-region
            className="flex items-center gap-2 min-w-0 cursor-default whitespace-nowrap"
          >
            <CharkleBrandMark size={18} />
            <span className="text-[13px] font-semibold tracking-[-0.01em] text-[var(--text-primary)] truncate">
              Charkle
            </span>
          </div>

          <div data-tauri-drag-region="false" className="flex items-center gap-0.5 shrink-0">
            <Tooltip content="收起侧边栏" shortcut="Ctrl+\" side="bottom">
              <button
                type="button"
                data-tauri-drag-region="false"
                onClick={toggleSidebarCollapsed}
                aria-label="收起侧边栏"
                className="charkle-pressable h-7 w-7 inline-flex items-center justify-center rounded-[var(--win-radius-control)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] cursor-pointer focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)]"
              >
                <PanelLeftContract20Regular className="w-4 h-4" />
              </button>
            </Tooltip>
          </div>
        </div>

        {/* Explicit "+ 采集 / 导入" Split Button (primary click opens Quick Capture; chevron opens full Add/Import menu) */}
        <div className="px-3 pb-1.5 shrink-0">
          <div className="win-control-elevation h-8 rounded-[var(--win-radius-control)] bg-[var(--win-control-fill)] flex items-stretch overflow-hidden">
            <Tooltip content="快速采集链接、文件、笔记或色卡" shortcut="Ctrl+N" side="bottom">
              <button
                type="button"
                data-testid="sidebar-capture-split-btn"
                aria-label="导入或采集素材"
                onClick={() => setCaptureOpen(true)}
                className="charkle-pressable flex-1 min-w-0 px-2.5 inline-flex items-center justify-center gap-1.5 text-[12.5px] font-medium text-[var(--text-primary)] hover:bg-[var(--win-control-fill-hover)] cursor-pointer focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-[var(--accent)]"
              >
                <Add16Regular className="w-3.5 h-3.5 text-[var(--accent)] shrink-0" />
                <span className="truncate">采集 / 导入</span>
              </button>
            </Tooltip>

            <Tooltip content="更多导入与新建选项" side="bottom">
              <span className="inline-flex shrink-0">
                <DropdownMenu
                  side="bottom"
                  align="end"
                  trigger={
                    <button
                      type="button"
                      data-testid="sidebar-capture-menu-trigger"
                      aria-label="更多导入与新建选项"
                      className="charkle-pressable w-7 border-l border-[var(--win-stroke-divider)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-control-fill-hover)] cursor-pointer shrink-0 focus-visible:outline-2 focus-visible:-outline-offset-2 focus-visible:outline-[var(--accent)]"
                    >
                      <ChevronDown12Regular className="w-3 h-3" />
                    </button>
                  }
                >
                  <MenuItem
                    icon={<FolderArrowUp16Regular className="w-4 h-4" />}
                    onSelect={() => {
                      const targetFolderId =
                        destination.type === 'folder' ? destination.id : null;
                      void getTransport()
                        .pickFilesDialog()
                        .then((paths) => {
                          if (paths.length > 0) {
                            void ingestFiles(paths, targetFolderId, destination);
                          }
                        })
                        .catch((err) => {
                          pushToast({
                            message: `导入本地文件失败：${err instanceof Error ? err.message : String(err)}`,
                            tone: 'error',
                          });
                        });
                    }}
                  >
                    导入本地文件…
                  </MenuItem>
                  <MenuItem
                    icon={<FolderOpen16Regular className="w-4 h-4" />}
                    shortcut="Ctrl+Shift+I"
                    data-testid="sidebar-import-package-btn"
                    onSelect={() => void runMaterialPackageImport('files')}
                  >
                    导入外部素材包…
                  </MenuItem>
                  <MenuItem
                    icon={<Screenshot16Regular className="w-4 h-4" />}
                    shortcut="Alt+Shift+A"
                    onSelect={() => {
                      const targetFolderId =
                        destination.type === 'folder' ? destination.id : null;
                      const targetBoardId =
                        destination.type === 'moodboard' ? destination.id : null;
                      void getTransport()
                        .startRegionCapture(targetFolderId, targetBoardId)
                        .catch((err) => {
                          pushToast({
                            message:
                              err instanceof Error && err.message ? err.message : '无法启动区域截图',
                            tone: 'error',
                          });
                        });
                    }}
                  >
                    区域截图采集
                  </MenuItem>
                  <MenuSeparator />
                  <MenuItem
                    icon={<FolderAdd16Regular className="w-4 h-4" />}
                    onSelect={startCreateRootFolder}
                  >
                    新建文件夹
                  </MenuItem>
                  <MenuItem
                    icon={<CharkleIcon name="smart-folder" style="duotone" size={16} />}
                    onSelect={() => {
                      setEditingSmartFolder(null);
                      setSmartModalOpen(true);
                    }}
                  >
                    新建智能文件夹…
                  </MenuItem>
                  <MenuItem
                    icon={<CharkleIcon name="moodboard" style="duotone" size={16} />}
                    onSelect={() => openMoodboardGenerator('prompt')}
                  >
                    快速生成情绪板…
                  </MenuItem>
                </DropdownMenu>
              </span>
            </Tooltip>
          </div>
        </div>

        {/* Scrollable Reorderable Navigation Sections (drag or long-press header to reorder) */}
        <div
          ref={sectionScrollRef}
          className="flex-1 min-h-0 overflow-y-auto charkle-scroll-hidden px-2 pt-1.5 pb-2.5"
        >
          <div ref={sectionListRef} className="relative flex flex-col gap-3">
            {visibleExpandedSections.map((sectionId, visibleIndex) => {
              const isPressing = pressingSectionId === sectionId && activeDragSectionId === null;
              const isDraggingSelf = activeDragSectionId === sectionId;
              const isAnyDragging = activeDragSectionId !== null;
              const isJustDropped = recentlyDroppedSectionId === sectionId;
              const ripple = getNeighborRipple(visibleIndex);
              const rippleStyle =
                !isDraggingSelf && ripple.offsetY !== 0
                  ? ({
                      transform: `translate3d(0, ${ripple.offsetY}px, 0)`,
                      transitionDelay: `${ripple.delayMs}ms`,
                    } as React.CSSProperties)
                  : undefined;

              return (
                <div
                  key={sectionId}
                  ref={sectionSlotRefCallbacks[sectionId]}
                  data-sidebar-section-id={sectionId}
                  data-section-pressing={isPressing ? 'true' : 'false'}
                  data-section-dragging={isDraggingSelf ? 'true' : 'false'}
                  data-section-dropped={isJustDropped ? 'true' : 'false'}
                  className="relative"
                >
                  {visibleIndex > 0 && !isDraggingSelf && (
                    <div
                      aria-hidden="true"
                      className="pointer-events-none absolute -top-[6.5px] left-1.5 right-1.5 h-px bg-[var(--win-stroke-divider)]"
                    />
                  )}

                  {isDraggingSelf && (
                    <div
                      aria-hidden="true"
                      data-sidebar-drop-indicator="true"
                      className="win-inspector-drop-indicator pointer-events-none absolute -top-[7px] left-1.5 right-1.5 z-10 flex items-center"
                    >
                      <span className="h-[5px] w-[5px] rounded-full bg-[var(--accent)] shrink-0" />
                      <span className="h-[2px] flex-1 bg-[var(--accent)] rounded-full" />
                      <span className="h-[5px] w-[5px] rounded-full bg-[var(--accent)] shrink-0" />
                    </div>
                  )}

                  <section
                    data-pressing={isPressing ? 'true' : undefined}
                    data-dragging-self={isDraggingSelf ? 'true' : undefined}
                    data-just-dropped={isJustDropped ? 'true' : undefined}
                    style={rippleStyle}
                    className={[
                      'win-sidebar-section-card flex flex-col gap-0.5 rounded-[var(--win-radius-card)] border',
                      isDraggingSelf
                        ? 'border-dashed border-[var(--accent)]/65 bg-[var(--accent-soft)]/30'
                        : 'border-transparent',
                    ].join(' ')}
                  >
                    {renderExpandedSectionBody(sectionId, isPressing, isDraggingSelf, isAnyDragging)}
                  </section>
                </div>
              );
            })}
          </div>
        </div>

        {/* Folder Sort Dropdown Menu */}
        <DropdownMenu
          open={folderSortMenuOpen}
          onOpenChange={setFolderSortMenuOpen}
          anchorEl={folderSortBtnRef.current}
          side="bottom"
          align="end"
          className="w-[176px]"
        >
          <MenuItem onSelect={() => void sortRootFolders('name')}>按名称 A→Z 排序</MenuItem>
          <MenuItem onSelect={() => void sortRootFolders('count')}>按素材数量降序</MenuItem>
        </DropdownMenu>

        {/* Inbox Context Menu (Paste Cut Assets) */}
        <ContextMenu
          open={inboxContextPoint !== null}
          onOpenChange={(open) => {
            if (!open) setInboxContextPoint(null);
          }}
          anchorPoint={inboxContextPoint}
          className="w-[216px]"
        >
          <MenuItem
            icon={<ClipboardPaste16Regular className="w-4 h-4 text-[var(--accent)]" />}
            onSelect={() => {
              setInboxContextPoint(null);
              void pasteCutAssets(null, destination)
                .then((count) =>
                  pushToast({ message: `已将 ${count} 项素材移至收件箱`, tone: 'success' }),
                )
                .catch((err) =>
                  pushToast({
                    message: `移动失败：${err instanceof Error ? err.message : String(err)}`,
                    tone: 'error',
                  }),
                );
            }}
          >
            粘贴移动至此（{cutAssetIds.length} 项）
          </MenuItem>
        </ContextMenu>

        {/* Moodboard Context Menu */}
        <ContextMenu
          open={boardMenu !== null}
          onOpenChange={(open) => {
            if (!open) setBoardMenu(null);
          }}
          anchorPoint={boardMenu?.point ?? null}
          className="w-[220px]"
        >
          {boardMenu && (
            <>
              <MenuItem
                onSelect={() => {
                  setActiveMoodboardId(boardMenu.id);
                  pushToast({
                    message: `已锁定「${boardMenu.title}」为悬浮窗活跃情绪板`,
                    tone: 'success',
                  });
                  setBoardMenu(null);
                }}
              >
                {activeMoodboardId === boardMenu.id
                  ? '已是当前活跃情绪板'
                  : '设为当前活跃情绪板'}
              </MenuItem>
              <MenuItem
                onSelect={() => {
                  const next = !boardMenu.pinnedOffline;
                  void setBoardPinnedOffline(boardMenu.id, next);
                  pushToast({
                    message: next ? '整板素材将始终保留在本地' : '已取消整板始终保留在本地',
                    tone: 'info',
                  });
                  setBoardMenu(null);
                }}
              >
                {boardMenu.pinnedOffline ? '取消始终保留在本地' : '始终保留整板在本地'}
              </MenuItem>
              <MenuSeparator />
              <MenuItem
                tone="danger"
                icon={<Delete16Regular className="w-4 h-4" />}
                onSelect={() => {
                  const id = boardMenu.id;
                  setBoardMenu(null);
                  if (destination.type === 'moodboard' && destination.id === id) {
                    setDestination({ type: 'moodboardsHome' });
                  }
                  void deleteBoard(id);
                }}
              >
                删除情绪板
              </MenuItem>
            </>
          )}
        </ContextMenu>

        {/* Smart Folder Right-Click Context Menu */}
        <ContextMenu
          open={smartContextMenu !== null}
          onOpenChange={(open) => {
            if (!open) setSmartContextMenu(null);
          }}
          anchorPoint={smartContextMenu?.point ?? null}
          className="w-[184px]"
        >
          {smartContextMenu && (
            <>
              <MenuItem
                icon={<Options16Regular className="w-4 h-4" />}
                onSelect={() => {
                  const sf = smartContextMenu.folder;
                  setSmartContextMenu(null);
                  setEditingSmartFolder(sf);
                  setSmartModalOpen(true);
                }}
              >
                编辑筛选规则…
              </MenuItem>
              <MenuSeparator />
              <MenuItem
                tone="danger"
                icon={<Delete16Regular className="w-4 h-4" />}
                onSelect={() => {
                  const sf = smartContextMenu.folder;
                  setSmartContextMenu(null);
                  void deleteSmartFolder(sf.id, destination)
                    .then(() =>
                      pushToast({ message: `已删除智能文件夹「${sf.name}」`, tone: 'info' }),
                    )
                    .catch((err) =>
                      pushToast({
                        message: `删除智能文件夹失败：${err instanceof Error ? err.message : String(err)}`,
                        tone: 'error',
                      }),
                    );
                }}
              >
                删除智能文件夹
              </MenuItem>
            </>
          )}
        </ContextMenu>

        {/* Sidebar Section Header Context Menu (quick reorder + reset to default) */}
        <ContextMenu
          open={sectionContextMenu !== null}
          onOpenChange={(open) => {
            if (!open) setSectionContextMenu(null);
          }}
          anchorPoint={sectionContextMenu?.point ?? null}
          className="w-[184px]"
        >
          {sectionContextMenu && (
            <>
              <MenuItem
                icon={<AlignTop16Regular className="w-4 h-4" />}
                disabled={contextSectionIsFirst}
                onSelect={() => {
                  const id = sectionContextMenu.sectionId;
                  capturePositionsForFlip();
                  moveSidebarSectionToTop(id);
                  triggerDropSettle(id);
                  setSectionContextMenu(null);
                }}
              >
                移到最顶部
              </MenuItem>
              <MenuItem
                icon={<ArrowUp16Regular className="w-4 h-4" />}
                disabled={contextSectionIsFirst}
                onSelect={() => {
                  const id = sectionContextMenu.sectionId;
                  capturePositionsForFlip();
                  stepSidebarSection(id, -1, visibleExpandedSections);
                  triggerDropSettle(id);
                  setSectionContextMenu(null);
                }}
              >
                上移一项
              </MenuItem>
              <MenuItem
                icon={<ArrowDown16Regular className="w-4 h-4" />}
                disabled={contextSectionIsLast}
                onSelect={() => {
                  const id = sectionContextMenu.sectionId;
                  capturePositionsForFlip();
                  stepSidebarSection(id, 1, visibleExpandedSections);
                  triggerDropSettle(id);
                  setSectionContextMenu(null);
                }}
              >
                下移一项
              </MenuItem>
              <MenuItem
                icon={<AlignBottom16Regular className="w-4 h-4" />}
                disabled={contextSectionIsLast}
                onSelect={() => {
                  const id = sectionContextMenu.sectionId;
                  capturePositionsForFlip();
                  moveSidebarSectionToBottom(id);
                  triggerDropSettle(id);
                  setSectionContextMenu(null);
                }}
              >
                移到最底部
              </MenuItem>
              {isSectionOrderCustomized && (
                <>
                  <MenuSeparator />
                  <MenuItem
                    icon={<ArrowUndo16Regular className="w-4 h-4" />}
                    onSelect={() => {
                      capturePositionsForFlip();
                      resetSidebarSectionOrder();
                      setSectionContextMenu(null);
                      pushToast({ message: '侧边栏分类已恢复默认顺序', tone: 'info' });
                    }}
                  >
                    恢复默认顺序
                  </MenuItem>
                </>
              )}
            </>
          )}
        </ContextMenu>

        {/* Floating Pill Drag Ghost (Fluent acrylic section preview with enter/exit motion) */}
        {floatingDragPill &&
          typeof document !== 'undefined' &&
          createPortal(
            <div
              ref={dragPillRef}
              aria-hidden="true"
              data-testid="sidebar-section-drag-ghost"
              data-sidebar-drag-pill="true"
              data-section-id={floatingDragPill.sectionId}
              data-leaving={floatingDragPill.leaving ? 'true' : 'false'}
              style={{
                transform: `translate3d(${Math.round(dragPillPosRef.current.x + 12)}px, ${Math.round(
                  dragPillPosRef.current.y + 12,
                )}px, 0)`,
              }}
              className="pointer-events-none fixed top-0 left-0 z-[270] will-change-transform"
            >
              <div
                data-leaving={floatingDragPill.leaving ? 'true' : 'false'}
                className="win-inspector-drag-pill win-acrylic inline-flex items-center gap-1.5 px-3 py-[7px] rounded-[var(--win-radius-card)] border border-[var(--accent)]/45 text-[12px] font-semibold text-[var(--text-primary)]"
              >
                <SidebarSectionGripDots active />
                <CharkleIcon name={floatingDragPill.iconName} style="duotone" size={15} isActive />
                <span>{floatingDragPill.label}</span>
                <span className="text-[10.5px] px-1.5 py-0.5 rounded-full bg-[var(--accent-soft)] text-[var(--accent)] font-medium charkle-tabular shrink-0">
                  {floatingDragPill.itemCount} 项
                </span>
              </div>
            </div>,
            document.body,
          )}

        {/* Searchable All Tags Popover */}
        <Popover
          open={allTagsOpen}
          onOpenChange={setAllTagsOpen}
          anchorEl={allTagsBtnRef.current}
          placement="right-start"
          className="w-[272px] p-2.5"
        >
          {renderAllTagsPopoverContent()}
        </Popover>


        <SmartFolderEditorModal
          open={smartModalOpen}
          onClose={() => setSmartModalOpen(false)}
          initial={editingSmartFolder}
          availableTags={tagCounts}
          onSave={(folder) => saveSmartFolder(folder, destination)}
        />

        {/* Sidebar Trash Row Context Menu */}
        <ContextMenu
          open={trashContextPoint !== null}
          onOpenChange={(open) => {
            if (!open) setTrashContextPoint(null);
          }}
          anchorPoint={trashContextPoint}
          className="w-[184px]"
        >
          <div data-testid="sidebar-trash-context-menu">
            <MenuItem
              icon={<CharkleIcon name="trash" style="duotone" size={15} />}
              onSelect={() => {
                setTrashContextPoint(null);
                setDestination({ type: 'trash' });
              }}
            >
              打开回收站
            </MenuItem>
            <MenuSeparator />
            <MenuItem
              tone="danger"
              disabled={trashCount === 0}
              icon={<Delete16Regular className="w-4 h-4" />}
              onSelect={() => {
                setTrashContextPoint(null);
                const trashedIds = allAssets.filter((a) => a.isTrashed).map((a) => a.id);
                if (trashedIds.length > 0) setEmptyTrashIds(trashedIds);
              }}
            >
              清空回收站…
            </MenuItem>
          </div>
        </ContextMenu>

        <ModalShell
          open={emptyTrashIds !== null}
          onClose={() => setEmptyTrashIds(null)}
          closeOnBackdrop={false}
          zIndexBase={180}
          title={`清空回收站（共 ${emptyTrashIds?.length ?? 0} 项）？`}
          width="sm"
          footer={
            <>
              <Button variant="standard" onClick={() => setEmptyTrashIds(null)}>
                取消
              </Button>
              <Button
                variant="danger"
                onClick={async () => {
                  const ids = emptyTrashIds ?? [];
                  clearSelection();
                  setEmptyTrashIds(null);
                  if (ids.length > 0) {
                    await permanentlyDeleteAssets(ids, destination);
                  }
                }}
              >
                彻底删除
              </Button>
            </>
          }
        >
          <p className="text-[13px] text-[var(--text-secondary)] leading-relaxed charkle-prose">
            彻底删除后将无法从回收站恢复。
          </p>
        </ModalShell>

        <Popconfirm
          open={deletingSmartId !== null}
          onOpenChange={(open) => {
            if (!open) setDeletingSmartId(null);
          }}
          anchorEl={smartDeleteAnchorRef.current}
          title="删除此智能文件夹？"
          description="仅删除动态规则，不会删除任何素材文件。"
          confirmLabel="删除"
          onConfirm={() => {
            if (deletingSmartId) {
              const name = smartFolders.find((s) => s.id === deletingSmartId)?.name;
              void deleteSmartFolder(deletingSmartId, destination)
                .then(() =>
                  pushToast({
                    message: name ? `已删除智能文件夹「${name}」` : '已删除智能文件夹',
                    tone: 'info',
                  }),
                )
                .catch((err) =>
                  pushToast({
                    message: `删除智能文件夹失败：${err instanceof Error ? err.message : String(err)}`,
                    tone: 'error',
                  }),
                );
            }
          }}
        />
      </aside>
    </LayoutGroup>
  );
};
