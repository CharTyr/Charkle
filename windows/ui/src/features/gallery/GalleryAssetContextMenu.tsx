import React from 'react';
import {
  ArrowDownload16Regular,
  ArrowSwap16Regular,
  ArrowUndo16Regular,
  Board16Regular,
  BranchFork16Regular,
  Cloud16Regular,
  Color16Regular,
  Copy16Regular,
  Delete16Regular,
  Eye16Regular,
  FolderArrowRight16Regular,
  FolderOpen16Regular,
  History16Regular,
  MoreHorizontal16Regular,
  Open16Regular,
  Sparkle16Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import {
  cutoutModelStatus,
  downloadCutoutModel,
  extractSubjectCutout,
  type SubjectCutoutMode,
} from '../../api/cutout';
import {
  ContextMenu,
  MenuItem,
  MenuSeparator,
  MenuSub,
  copyTextToClipboard,
} from '../../design-system';
import {
  moveAssetsToFolderWithUndo,
  useCoordinatorStore,
  useLibraryStore,
  useMoodboardStore,
} from '../../stores';
import {
  areMediaKindsStackCompatible,
  hasLocalVideoOriginal,
  resolvePrimaryVersionAsset,
  type AssetRecord,
} from '../../types/domain';
import { FolderMoveMenu } from '../sidebar/FolderMoveMenu';

export interface AssetCardContextMenuProps {
  asset: AssetRecord;
  menuState: { x: number; y: number; targetIds: string[] };
  isPlainWebBookmark: boolean;
  primaryHex: string | null;
  onClose: () => void;
  onOpenQuickLook: () => void;
  onRequestPermDelete: (ids: string[]) => void;
  /** Optional custom label for the primary preview action (defaults to 快速预览). */
  previewLabel?: string;
}

/**
 * Unified, concise Fluent 2 gallery asset context menu shared across Masonry, Justified,
 * Compact/List, Filmstrip, and 3D Ring views.
 * Keeps top-level actions crisp (6-8 items) and folds secondary utilities into `MenuSub` flyouts.
 */
export const GalleryAssetContextMenu: React.FC<AssetCardContextMenuProps> = ({
  asset,
  menuState,
  isPlainWebBookmark,
  primaryHex,
  onClose,
  onOpenQuickLook,
  onRequestPermDelete,
  previewLabel = '快速预览',
}) => {
  const destination = useCoordinatorStore((s) => s.destination);
  const setSelection = useCoordinatorStore((s) => s.setSelection);
  const clearSelection = useCoordinatorStore((s) => s.clearSelection);
  const openQuickLookInDiff = useCoordinatorStore((s) => s.openQuickLookInDiff);
  const activeMoodboardId = useCoordinatorStore((s) => s.activeMoodboardId);
  const setMoodboardGeneratorOpen = useCoordinatorStore((s) => s.setMoodboardGeneratorOpen);
  const assetCardFrameOverrides = useCoordinatorStore((s) => s.assetCardFrameOverrides);
  const resetAssetCardFrameOverride = useCoordinatorStore((s) => s.resetAssetCardFrameOverride);
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const folders = useLibraryStore((s) => s.folders);
  const updateAssets = useLibraryStore((s) => s.updateAssets);
  const releaseBookmarkLocalVideos = useLibraryStore((s) => s.releaseBookmarkLocalVideos);
  const createVersionStack = useLibraryStore((s) => s.createVersionStack);
  const unstackVersion = useLibraryStore((s) => s.unstackVersion);
  const boards = useMoodboardStore((s) => s.boards);
  const addAssetsToBoard = useMoodboardStore((s) => s.addAssetsToBoard);

  const transport = getTransport();
  const menuTargetIds = menuState.targetIds;
  const menuCountSuffix = menuTargetIds.length > 1 ? ` (${menuTargetIds.length} 项)` : '';
  const customFramedTargetIds = menuTargetIds.filter((id) => Boolean(assetCardFrameOverrides[id]));

  const versionMenuContext = (() => {
    const lib = useLibraryStore.getState();
    const byId = new Map<string, AssetRecord>();
    for (const item of lib.assets) byId.set(item.id, item);
    for (const item of lib.allAssets) {
      if (!byId.has(item.id)) byId.set(item.id, item);
    }
    byId.set(asset.id, asset);

    const targets = menuTargetIds
      .map((id) => byId.get(id))
      .filter((item): item is AssetRecord => Boolean(item));
    const canMergeStack =
      targets.length >= 2 &&
      targets.every(
        (item) =>
          !item.isTrashed && areMediaKindsStackCompatible(targets[0]!.mediaKind, item.mediaKind),
      );

    const gid = asset.richMetadata?.versionStack?.groupID;
    const stackSiblings = gid ? (lib.versionStacksByGroupId[gid] ?? []) : [];
    const hasSingleCardStack = menuTargetIds.length === 1 && stackSiblings.length >= 2;
    return { canMergeStack, hasSingleCardStack, stackSiblings };
  })();

  const cutoutEligibleIds = (() => {
    const lib = useLibraryStore.getState();
    const byId = new Map<string, AssetRecord>();
    for (const item of lib.assets) byId.set(item.id, item);
    for (const item of lib.allAssets) {
      if (!byId.has(item.id)) byId.set(item.id, item);
    }
    byId.set(asset.id, asset);
    return menuTargetIds.filter((id) => {
      const item = byId.get(id);
      if (!item || item.isTrashed || item.mediaKind !== 'image') return false;
      const lower = (item.fileName ?? '').toLowerCase();
      return !lower.endsWith('.svg') && !lower.endsWith('.ico');
    });
  })();

  const runSubjectCutout = (mode: SubjectCutoutMode) => {
    const ids = [...cutoutEligibleIds];
    onClose();
    if (ids.length === 0) return;
    void (async () => {
      try {
        const status = await cutoutModelStatus();
        if (!status.installed) {
          pushToast({
            message: '首次提取主体，正在按需下载本地 Apache-2.0 模型 (isnet-general-use)…',
            tone: 'info',
          });
          await downloadCutoutModel();
        }
        let succeeded = 0;
        for (const id of ids) {
          await extractSubjectCutout(id, mode);
          succeeded += 1;
        }
        if (mode === 'copyToPasteboard') {
          pushToast({ message: '已拷贝透明主体到剪贴板', tone: 'success' });
        } else {
          await useLibraryStore.getState().refreshAssets(destination);
          const modeLabel =
            mode === 'newVersion'
              ? '已存为历史新版本'
              : mode === 'standaloneFullCanvas'
                ? '已存为保留原画幅新素材'
                : '已提取主体并存为新素材';
          pushToast({
            message: succeeded > 1 ? `${modeLabel}（${succeeded} 张图片）` : modeLabel,
            tone: 'success',
          });
        }
      } catch (err) {
        pushToast({
          message: err instanceof Error ? err.message : '主体提取失败',
          tone: 'error',
        });
      }
    })();
  };

  const releasableVideoIds = (() => {
    if (menuTargetIds.length === 1 && menuTargetIds[0] === asset.id) {
      return !asset.isTrashed && asset.mediaKind === 'webBookmark' && hasLocalVideoOriginal(asset)
        ? [asset.id]
        : [];
    }
    const lib = useLibraryStore.getState();
    const byId = new Map<string, AssetRecord>();
    for (const item of lib.assets) byId.set(item.id, item);
    for (const item of lib.allAssets) {
      if (!byId.has(item.id)) byId.set(item.id, item);
    }
    byId.set(asset.id, asset);
    return menuTargetIds.filter((id) => {
      const item = byId.get(id);
      return Boolean(
        item && !item.isTrashed && item.mediaKind === 'webBookmark' && hasLocalVideoOriginal(item),
      );
    });
  })();

  const pruneSelectionIds = (removedIds: readonly string[]) => {
    const removedSet = new Set(removedIds);
    const remaining = useCoordinatorStore
      .getState()
      .selectedAssetIds.filter((id) => !removedSet.has(id));
    if (remaining.length === 0) {
      clearSelection();
    } else {
      setSelection(remaining, remaining[0]);
    }
  };

  const isTrashContext = asset.isTrashed || destination.type === 'trash';

  return (
    <ContextMenu
      open
      onOpenChange={(open) => {
        if (!open) onClose();
      }}
      anchorPoint={{ x: menuState.x, y: menuState.y }}
      className="w-[236px]"
    >
      <div data-testid="gallery-asset-context-menu">
        <MenuItem
          icon={
            isPlainWebBookmark && asset.sourceURL ? (
              <Open16Regular className="w-4 h-4" />
            ) : (
              <Eye16Regular className="w-4 h-4" />
            )
          }
          shortcut="Space"
          onSelect={() => {
            onClose();
            onOpenQuickLook();
          }}
        >
          {isPlainWebBookmark && asset.sourceURL ? '在默认浏览器中打开' : previewLabel}
        </MenuItem>

        {!isTrashContext && (asset.mediaKind !== 'webBookmark' || menuTargetIds.length > 1) && (
          <MenuItem
            data-testid="asset-context-open-default-app"
            icon={<Open16Regular className="w-4 h-4" />}
            shortcut="Ctrl+O"
            onSelect={() => {
              const ids = [...menuTargetIds];
              onClose();
              void useLibraryStore
                .getState()
                .openAssetsWithDefaultApp(ids, { preferStackPrimary: true });
            }}
          >
            用默认应用打开{menuCountSuffix}
          </MenuItem>
        )}

        {isTrashContext ? (
          <>
            <MenuSeparator />
            <MenuItem
              icon={<ArrowUndo16Regular className="w-4 h-4" />}
              onSelect={() => {
                const ids = [...menuTargetIds];
                onClose();
                pruneSelectionIds(ids);
                void updateAssets({ assetIDs: ids, isTrashed: false }, destination).then(() =>
                  pushToast({
                    message: ids.length > 1 ? `已将 ${ids.length} 项放回原处` : '已放回原处',
                    tone: 'success',
                  }),
                );
              }}
            >
              放回原处{menuCountSuffix}
            </MenuItem>
            <MenuItem
              tone="danger"
              icon={<Delete16Regular className="w-4 h-4" />}
              onSelect={() => {
                const ids = [...menuTargetIds];
                onClose();
                onRequestPermDelete(ids);
              }}
            >
              彻底删除…{menuCountSuffix}
            </MenuItem>
          </>
        ) : (
          <>
            <MenuItem
              icon={<Copy16Regular className="w-4 h-4" />}
              shortcut="Ctrl+C"
              onSelect={() => {
                const ids = [...menuTargetIds];
                onClose();
                void useLibraryStore.getState().copyAssetsWithFeedback(ids);
              }}
            >
              拷贝{menuCountSuffix}
            </MenuItem>

            <MenuSeparator />

            <MenuSub
              icon={<FolderArrowRight16Regular className="w-4 h-4" />}
              label={`移动到文件夹${menuCountSuffix}`}
              popupClassName="min-w-[196px] max-w-[260px]"
            >
              <FolderMoveMenu
                inMenu
                folders={folders}
                currentFolderId={menuTargetIds.length === 1 ? (asset.folderID ?? null) : undefined}
                onSelectFolder={(folderId) => {
                  const ids = [...menuTargetIds];
                  onClose();
                  const folderName = folderId
                    ? folders.find((f) => f.id === folderId)?.name ?? '文件夹'
                    : '收件箱';
                  void moveAssetsToFolderWithUndo(ids, folderId, folderName, destination);
                }}
              />
            </MenuSub>

            {boards.length > 0 ? (
              <MenuSub
                icon={<Board16Regular className="w-4 h-4" />}
                label={`加入情绪板${menuCountSuffix}`}
                popupClassName="min-w-[196px] max-w-[260px]"
              >
                {boards.map((board) => (
                  <MenuItem
                    key={board.id}
                    icon={<Board16Regular className="w-4 h-4" />}
                    onSelect={() => {
                      const ids = [...menuTargetIds];
                      onClose();
                      void addAssetsToBoard(board.id, ids);
                    }}
                  >
                    <span className="flex items-center justify-between gap-2 min-w-0">
                      <span className="truncate">{board.title}</span>
                      {board.id === activeMoodboardId && (
                        <span className="text-[10.5px] text-[var(--accent)] shrink-0">活跃</span>
                      )}
                    </span>
                  </MenuItem>
                ))}
                <MenuSeparator />
                <MenuItem
                  icon={<Sparkle16Regular className="w-4 h-4 text-[var(--accent)]" />}
                  onSelect={() => {
                    onClose();
                    setMoodboardGeneratorOpen(true);
                  }}
                >
                  快速生成新情绪板…
                </MenuItem>
              </MenuSub>
            ) : (
              <MenuItem
                icon={<Sparkle16Regular className="w-4 h-4 text-[var(--accent)]" />}
                onSelect={() => {
                  onClose();
                  setMoodboardGeneratorOpen(true);
                }}
              >
                快速生成情绪板…
              </MenuItem>
            )}

            {versionMenuContext.canMergeStack && (
              <MenuItem
                data-testid="asset-card-merge-version-stack"
                icon={<History16Regular className="w-4 h-4 text-[var(--accent)]" />}
                onSelect={() => {
                  const ids = [...menuTargetIds];
                  onClose();
                  void createVersionStack({ assetIds: ids, destination })
                    .then((stack) => {
                      const primary = resolvePrimaryVersionAsset(stack) ?? stack[stack.length - 1];
                      if (primary) {
                        setSelection([primary.id], primary.id);
                      }
                      pushToast({
                        message: `已合并为历史版本组（共 ${stack.length} 版）`,
                        tone: 'success',
                      });
                    })
                    .catch((err) =>
                      pushToast({
                        message: err instanceof Error ? err.message : '合并历史版本失败',
                        tone: 'error',
                      }),
                    );
                }}
              >
                合并为历史版本{menuCountSuffix}
              </MenuItem>
            )}

            {versionMenuContext.hasSingleCardStack && (
              <MenuSub
                icon={<History16Regular className="w-4 h-4 text-[var(--accent)]" />}
                label={`历史版本 (${versionMenuContext.stackSiblings.length} 版)`}
                popupClassName="min-w-[196px]"
              >
                <MenuItem
                  data-testid="asset-card-compare-versions"
                  icon={<ArrowSwap16Regular className="w-4 h-4 text-[var(--accent)]" />}
                  onSelect={() => {
                    const sibs = versionMenuContext.stackSiblings;
                    const base = sibs[sibs.length - 2] ?? sibs[0];
                    const target = sibs[sibs.length - 1] ?? asset;
                    onClose();
                    openQuickLookInDiff({
                      assetId: target.id,
                      baseAssetId: base?.id ?? null,
                      targetAssetId: target.id,
                      mode: 'diff',
                    });
                  }}
                >
                  对比历史版本 ({versionMenuContext.stackSiblings.length} 版)
                </MenuItem>
                <MenuItem
                  data-testid="asset-card-unstack-version"
                  icon={<BranchFork16Regular className="w-4 h-4" />}
                  onSelect={() => {
                    const id = asset.id;
                    onClose();
                    void unstackVersion(id, destination)
                      .then(() => pushToast({ message: '已拆分为独立素材', tone: 'info' }))
                      .catch((err) =>
                        pushToast({
                          message: err instanceof Error ? err.message : '拆分版本失败',
                          tone: 'error',
                        }),
                      );
                  }}
                >
                  拆分为独立素材
                </MenuItem>
              </MenuSub>
            )}

            {cutoutEligibleIds.length > 0 && (
              <MenuSub
                icon={<Sparkle16Regular className="w-4 h-4 text-[var(--accent)]" />}
                label={
                  cutoutEligibleIds.length > 1
                    ? `提取主体 (${cutoutEligibleIds.length} 张图片)`
                    : '提取主体'
                }
                popupClassName="min-w-[216px]"
              >
                <MenuItem
                  data-testid="asset-card-cutout-standalone"
                  icon={<Sparkle16Regular className="w-4 h-4 text-[var(--accent)]" />}
                  onSelect={() => runSubjectCutout('standaloneTrimmed')}
                >
                  {cutoutEligibleIds.length > 1
                    ? `存为新素材 (${cutoutEligibleIds.length} 张图片)`
                    : '存为新素材'}
                </MenuItem>
                {menuTargetIds.length === 1 && (
                  <MenuItem
                    data-testid="asset-card-cutout-copy"
                    icon={<Copy16Regular className="w-4 h-4" />}
                    onSelect={() => runSubjectCutout('copyToPasteboard')}
                  >
                    拷贝透明主体
                  </MenuItem>
                )}
                <MenuSeparator />
                <MenuItem
                  data-testid="asset-card-cutout-new-version"
                  icon={<History16Regular className="w-4 h-4" />}
                  onSelect={() => runSubjectCutout('newVersion')}
                >
                  存为新版本
                </MenuItem>
                <MenuItem
                  data-testid="asset-card-cutout-full-canvas"
                  icon={<Board16Regular className="w-4 h-4" />}
                  onSelect={() => runSubjectCutout('standaloneFullCanvas')}
                >
                  存为新素材（保留原画幅）
                </MenuItem>
              </MenuSub>
            )}

            <MenuSub
              icon={<MoreHorizontal16Regular className="w-4 h-4" />}
              label="更多操作"
              popupClassName="min-w-[208px]"
            >
              <MenuItem
                icon={<FolderOpen16Regular className="w-4 h-4" />}
                onSelect={() => {
                  onClose();
                  void transport.revealInExplorer(asset.id);
                }}
              >
                在资源管理器中显示
              </MenuItem>

              {asset.sourceURL && !isPlainWebBookmark && (
                <MenuItem
                  icon={<Open16Regular className="w-4 h-4" />}
                  onSelect={() => {
                    onClose();
                    if (asset.sourceURL) void transport.openExternalUrl(asset.sourceURL);
                  }}
                >
                  打开来源网页
                </MenuItem>
              )}

              <MenuSeparator />

              <MenuItem
                icon={
                  asset.pinnedOffline ? (
                    <Cloud16Regular className="w-4 h-4" />
                  ) : (
                    <ArrowDownload16Regular className="w-4 h-4" />
                  )
                }
                onSelect={() => {
                  const ids = [...menuTargetIds];
                  onClose();
                  const nextPinned = !asset.pinnedOffline;
                  void updateAssets({ assetIDs: ids, pinnedOffline: nextPinned }, destination).then(
                    () =>
                      pushToast({
                        message: nextPinned
                          ? ids.length > 1
                            ? `已将 ${ids.length} 项设为始终保留在本地`
                            : '已设为始终保留在本地'
                          : ids.length > 1
                            ? `已取消 ${ids.length} 项的始终保留`
                            : '已取消始终保留，将按需管理空间',
                        tone: 'info',
                      }),
                  );
                }}
              >
                {asset.pinnedOffline
                  ? `取消始终保留在本地${menuCountSuffix}`
                  : `始终保留在本地${menuCountSuffix}`}
              </MenuItem>

              {releasableVideoIds.length > 0 && (
                <MenuItem
                  data-testid="asset-card-release-local-video"
                  icon={<Cloud16Regular className="w-4 h-4" />}
                  onSelect={() => {
                    const ids = [...releasableVideoIds];
                    onClose();
                    void releaseBookmarkLocalVideos(ids, destination, { allowPinned: true });
                  }}
                >
                  释放本地视频空间
                  {releasableVideoIds.length > 1 ? ` (${releasableVideoIds.length} 项)` : ''}
                </MenuItem>
              )}

              {customFramedTargetIds.length > 0 && (
                <MenuItem
                  data-testid="asset-card-reset-frame-size"
                  icon={<ArrowUndo16Regular className="w-4 h-4" />}
                  onSelect={() => {
                    const ids = [...customFramedTargetIds];
                    onClose();
                    for (const id of ids) {
                      resetAssetCardFrameOverride(id);
                    }
                    pushToast({
                      message:
                        ids.length > 1
                          ? `已恢复 ${ids.length} 项的默认卡片大小`
                          : '已恢复默认卡片大小',
                      tone: 'info',
                    });
                  }}
                >
                  恢复默认卡片大小
                  {customFramedTargetIds.length > 1
                    ? ` (${customFramedTargetIds.length} 项)`
                    : ''}
                </MenuItem>
              )}

              {primaryHex && (
                <MenuItem
                  icon={<Color16Regular className="w-4 h-4" />}
                  onSelect={() => {
                    const hexUpper = primaryHex.toUpperCase();
                    onClose();
                    void copyTextToClipboard(hexUpper)
                      .then(() => {
                        pushToast({
                          message: `已复制色值 ${hexUpper}`,
                          tone: 'info',
                        });
                      })
                      .catch(() => {
                        pushToast({
                          message: '复制色值失败',
                          tone: 'error',
                        });
                      });
                  }}
                >
                  复制主色 {primaryHex.toUpperCase()}
                </MenuItem>
              )}
            </MenuSub>

            <MenuSeparator />

            <MenuItem
              tone="danger"
              icon={<Delete16Regular className="w-4 h-4" />}
              shortcut="Delete"
              onSelect={() => {
                const ids = [...menuTargetIds];
                onClose();
                pruneSelectionIds(ids);
                void updateAssets({ assetIDs: ids, isTrashed: true }, destination, {
                  undoMessage: `已移至回收站 (${ids.length} 项)`,
                  undoPatch: { assetIDs: ids, isTrashed: false },
                });
              }}
            >
              移至回收站{menuCountSuffix}
            </MenuItem>
          </>
        )}
      </div>
    </ContextMenu>
  );
};
