import React, { useMemo, useState } from 'react';
import { createPortal } from 'react-dom';
import {
  ChevronRight12Regular,
  PanelLeftExpand20Regular,
} from '@fluentui/react-icons';
import { CharkleFolderIcon, Tooltip } from '../../design-system';
import { getFolderSubtreeAssetCount } from '../../stores';
import {
  buildFolderTree,
  type AssetRecord,
  type FolderRecord,
  type FolderTreeNode,
} from '../../types/domain';

interface VisiblePeekNode {
  folder: FolderRecord;
  depth: number;
  hasChildren: boolean;
  isExpanded: boolean;
  fallbackCount: number;
}

export interface CollapsedFolderPeekFlyoutProps {
  open: boolean;
  anchorRect: { right: number; top: number; bottom: number } | null;
  folders: FolderRecord[];
  allAssets: AssetRecord[];
  activeFolderId: string | null;
  hoveredFolderId: string | null;
  expandedFolderIds: ReadonlySet<string>;
  animationsDisabled?: boolean;
  onHoverFolderChange: (folderId: string | null) => void;
  onMouseEnter: () => void;
  onMouseLeave: () => void;
  onToggleExpand: (folderId: string) => void;
  onSelectFolder: (folderId: string) => void;
  onExpandSidebar: () => void;
}

/**
 * Windows 11 Fluent 2 Acrylic directory flyout anchored beside the collapsed 76px sidebar rail.
 * Includes an invisible 10px leading pointer bridge so diagonal pointer motion from any rail
 * folder icon never prematurely dismisses the flyout.
 */
export const CollapsedFolderPeekFlyout: React.FC<CollapsedFolderPeekFlyoutProps> = ({
  open,
  anchorRect,
  folders,
  allAssets,
  activeFolderId,
  hoveredFolderId,
  expandedFolderIds,
  animationsDisabled = false,
  onHoverFolderChange,
  onMouseEnter,
  onMouseLeave,
  onToggleExpand,
  onSelectFolder,
  onExpandSidebar,
}) => {
  const [localHoveredId, setLocalHoveredId] = useState<string | null>(null);

  const tree = useMemo(() => buildFolderTree(folders), [folders]);

  const visibleNodes = useMemo<VisiblePeekNode[]>(() => {
    const out: VisiblePeekNode[] = [];
    const walk = (nodes: FolderTreeNode[]) => {
      for (const node of nodes) {
        const hasChildren = node.children.length > 0;
        const isExpanded = hasChildren && expandedFolderIds.has(node.folder.id);
        out.push({
          folder: node.folder,
          depth: node.depth,
          hasChildren,
          isExpanded,
          fallbackCount: node.totalAssetCount,
        });
        if (isExpanded) {
          walk(node.children);
        }
      }
    };
    walk(tree);
    return out;
  }, [tree, expandedFolderIds]);

  const liveCounts = useMemo(() => {
    const map = new Map<string, number>();
    for (const item of visibleNodes) {
      const count =
        allAssets.length > 0
          ? getFolderSubtreeAssetCount(allAssets, folders, item.folder.id)
          : item.fallbackCount;
      map.set(item.folder.id, count);
    }
    return map;
  }, [visibleNodes, allAssets, folders]);

  if (!open || !anchorRect || visibleNodes.length === 0 || typeof document === 'undefined') {
    return null;
  }

  const viewportH = typeof window !== 'undefined' && window.innerHeight > 0 ? window.innerHeight : 820;
  const maxCardHeight = Math.max(200, Math.min(480, viewportH - 104));
  const estimatedHeight = Math.min(
    maxCardHeight,
    40 + visibleNodes.length * 32 + 16 + (folders.length >= 2 ? 32 : 0),
  );
  const minTop = 46;
  const maxTop = Math.max(minTop, viewportH - estimatedHeight - 48);
  const top = Math.max(minTop, Math.min(anchorRect.top - 8, maxTop));
  const left = Math.max(0, Math.round(anchorRect.right));

  return createPortal(
    <div
      data-testid="collapsed-folder-peek-flyout"
      role="region"
      aria-label="文件夹目录浮层"
      onMouseEnter={onMouseEnter}
      onMouseLeave={() => {
        setLocalHoveredId(null);
        onMouseLeave();
      }}
      style={{
        left,
        top,
      }}
      // Transparent 10px leading pointer bridge prevents flicker while crossing from rail to flyout
      className={[
        'fixed z-[145] pl-[10px] select-none',
        animationsDisabled ? '' : 'charkle-popover-enter',
      ].join(' ')}
    >
      <div
        style={{ maxHeight: maxCardHeight }}
        className="win-acrylic w-[252px] rounded-[var(--win-radius-overlay)] flex flex-col overflow-hidden"
      >
        {/* Compact Fluent Header */}
        <div className="h-[34px] px-3 border-b border-[var(--win-stroke-divider)] flex items-center justify-between gap-2 shrink-0">
          <div className="flex items-center gap-1.5 min-w-0">
            <span className="text-[11.5px] font-semibold text-[var(--text-secondary)]">
              文件夹
            </span>
            <span className="text-[11px] text-[var(--text-tertiary)] charkle-tabular">
              {folders.length}
            </span>
          </div>
          <Tooltip content="展开侧边栏" shortcut="Ctrl+\" side="right">
            <button
              type="button"
              aria-label="展开侧边栏"
              onClick={onExpandSidebar}
              className="charkle-pressable h-6 px-1.5 rounded-[var(--win-radius-control)] inline-flex items-center gap-1 text-[11px] text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] cursor-pointer shrink-0"
            >
              <PanelLeftExpand20Regular className="w-3.5 h-3.5" />
              <span>展开</span>
            </button>
          </Tooltip>
        </div>

        {/* Scrollable Hierarchical Directory List */}
        <div className="flex-1 min-h-0 overflow-y-auto charkle-scroll p-1.5 flex flex-col gap-0.5">
          {visibleNodes.map((node) => {
            const { folder, depth, hasChildren, isExpanded } = node;
            const isSelected = activeFolderId === folder.id;
            const isSpotlighted =
              localHoveredId === folder.id ||
              (localHoveredId === null && hoveredFolderId === folder.id);
            const count = liveCounts.get(folder.id) ?? 0;

            return (
              <div
                key={folder.id}
                data-testid={`collapsed-peek-folder-${folder.id}`}
                data-spotlighted={isSpotlighted ? 'true' : undefined}
                onMouseEnter={() => {
                  setLocalHoveredId(folder.id);
                  onHoverFolderChange(folder.id);
                }}
                onMouseLeave={() => {
                  setLocalHoveredId((prev) => (prev === folder.id ? null : prev));
                }}
                style={{ paddingLeft: 4 + Math.min(depth, 5) * 14 }}
                className={[
                  'relative flex items-center gap-1 pr-2 h-[32px] rounded-[var(--win-radius-control)] transition-colors duration-[83ms]',
                  isSelected
                    ? 'bg-[var(--win-workspace-nav-selected)] text-[var(--text-primary)] font-medium'
                    : isSpotlighted
                      ? 'bg-[var(--win-subtle-hover)] text-[var(--text-primary)]'
                      : 'text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)]',
                ].join(' ')}
              >
                {isSelected && (
                  <span
                    aria-hidden="true"
                    className="pointer-events-none absolute left-0 inset-y-0 my-auto w-[3px] h-3.5 rounded-full bg-[var(--accent)]"
                  />
                )}

                {hasChildren ? (
                  <button
                    type="button"
                    aria-label={isExpanded ? `折叠 ${folder.name}` : `展开 ${folder.name}`}
                    onClick={(e) => {
                      e.stopPropagation();
                      onToggleExpand(folder.id);
                    }}
                    className="w-4 h-5 inline-flex items-center justify-center rounded-[var(--win-radius-control)] text-[var(--text-tertiary)] hover:text-[var(--text-primary)] cursor-pointer shrink-0"
                  >
                    <ChevronRight12Regular
                      className={`w-3 h-3 transition-transform duration-150 ${isExpanded ? 'rotate-90' : ''}`}
                    />
                  </button>
                ) : (
                  <span aria-hidden="true" className="w-4 shrink-0" />
                )}

                <button
                  type="button"
                  onClick={() => onSelectFolder(folder.id)}
                  className="flex-1 min-w-0 h-full flex items-center gap-2 text-left cursor-pointer focus-visible:outline-2 focus-visible:outline-offset-1 focus-visible:outline-[var(--accent)] rounded-[var(--win-radius-control)]"
                >
                  <CharkleFolderIcon
                    colorHex={folder.colorHex}
                    customSymbol={folder.customSymbol}
                    size={15}
                    isActive={isSelected}
                  />
                  <span
                    className={[
                      'truncate flex-1 min-w-0 text-[12.5px] leading-[18px]',
                      isSelected ? 'text-[var(--accent)] font-semibold' : '',
                    ].join(' ')}
                  >
                    {folder.name}
                  </span>
                  {count > 0 && (
                    <span
                      className={[
                        'text-[11px] charkle-tabular shrink-0',
                        isSelected ? 'text-[var(--accent)]/85' : 'text-[var(--text-tertiary)]',
                      ].join(' ')}
                    >
                      {count}
                    </span>
                  )}
                </button>
              </div>
            );
          })}
        </div>

        {/* Subtle Footer Shortcut Tip when >= 2 folders exist */}
        {folders.length >= 2 && (
          <div className="px-3 py-1.5 border-t border-[var(--win-stroke-divider)] flex items-center justify-between gap-2 text-[11px] text-[var(--text-tertiary)] shrink-0">
            <span className="truncate">最近文件夹切换</span>
            <kbd className="px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] border border-[var(--win-stroke-control)] text-[10px] font-medium charkle-mono text-[var(--text-secondary)] shrink-0">
              Ctrl+Tab
            </kbd>
          </div>
        )}
      </div>
    </div>,
    document.body,
  );
};
