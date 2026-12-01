import React, { useEffect, useState } from 'react';
import {
  ArrowDownload16Regular,
  ArrowReset20Regular,
  ArrowSync16Regular,
  Camera16Regular,
  Clipboard16Regular,
  Copy16Regular,
  Eye16Regular,
  EyeOff16Regular,
  FolderOpen16Regular,
  HardDrive16Regular,
  Open16Regular,
  Pin16Filled,
  Pin16Regular,
  WindowHeaderHorizontal20Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import {
  CharkleBrandMark,
  CustomSelect,
  SegmentedControl,
  copyTextToClipboard,
} from '../../design-system';
import {
  formatByteCount,
  formatRelativeCheckTime,
  useAppUpdateStore,
  useCoordinatorStore,
  useLibraryStore,
  useSyncAIStore,
} from '../../stores';
import {
  normalizeShelfPresentationMode,
  shelfPresentationModeSubtitle,
  type DriveSyncConfig,
  type DriveTransportMode,
  type ExtensionBridgeStateDto,
  type HotkeyConfig,
  type ShelfDockEdge,
  type ShelfPresentationMode,
  type ShelfSettings,
} from '../../types/domain';
import {
  InlineGuideDisclosure,
  SettingsButton,
  SettingsCardDivider,
  SettingsGuideStep,
  SettingsInput,
  SettingsRow,
  SettingsSection,
  SettingsStatusBadge,
  SettingsSubModal,
  SettingsSwitch,
} from './SettingsChrome';
import { GoogleOAuthSetupModal } from './SettingsPanesFoundation';
import { VideoDownloadSettingsSection } from '../video/VideoDownloadSettingsSection';

const DEFAULT_HOTKEYS: HotkeyConfig = {
  enabled: true,
  captureArea: 'Alt+Shift+A',
  toggleShelf: 'Alt+Shift+S',
  collectClipboard: 'Alt+Shift+V',
};

const DEFAULT_SYNC_CONFIG: DriveSyncConfig = {
  mode: 'localOnly',
  rootFolderName: 'Charkle',
  sharedFolderURLOrID: '',
  mountPath: 'G:\\',
  selectedGDirectAccount: null,
  useGDirectIPAcceleration: true,
  webDAVServerURL: '',
  webDAVUsername: '',
  webDAVRemotePath: '/Charkle',
  localLibraryPath: '',
  autoSyncIntervalSeconds: 120,
  syncThumbnails: true,
  syncEmbeddings: true,
};

// =========================================================================
// Pane 4: 悬浮窗 (DropShelfSettingsPane) — mirrors NotchShelfSettingsPane.swift 1:1
// =========================================================================

function edgeZoneLabel(edge: ShelfDockEdge): string {
  if (edge === 'left') return '左侧中央';
  if (edge === 'right') return '右侧中央';
  return '顶部中央';
}

function edgeNameLabel(edge: ShelfDockEdge): string {
  if (edge === 'left') return '屏幕左侧';
  if (edge === 'right') return '屏幕右侧';
  return '屏幕顶部';
}

export const DropShelfSettingsPane: React.FC = () => {
  const pushToast = useCoordinatorStore((s) => s.pushToast);
  const folders = useLibraryStore((s) => s.folders);
  const [settings, setSettings] = useState<ShelfSettings>({
    enabled: true,
    hoverTriggerEnabled: true,
    defaultTargetMode: 'inbox',
    defaultFolderId: null,
    minimalMode: false,
    dockEdge: 'top',
    presentationMode: 'alwaysShowRecent',
  });
  const [pinned, setPinned] = useState(false);
  const [toggleShortcut, setToggleShortcut] = useState('Alt+Shift+S');
  const [enteringMinimal, setEnteringMinimal] = useState(false);

  useEffect(() => {
    void getTransport()
      .getShelfSettings()
      .then((cfg) =>
        setSettings({
          ...cfg,
          dockEdge: cfg.dockEdge ?? 'top',
          presentationMode: normalizeShelfPresentationMode(cfg.presentationMode),
        }),
      )
      .catch(() => {});
    void getTransport()
      .getDesktopIntegrationStatus()
      .then((st) => {
        setPinned(st.shelfPinned);
        if (st.hotkeys.toggleShelf) setToggleShortcut(st.hotkeys.toggleShelf);
      })
      .catch(() => {});
  }, []);

  const persistSettings = async (patch: Partial<ShelfSettings>) => {
    const prev = settings;
    const next: ShelfSettings = { ...settings, ...patch };
    setSettings(next);
    try {
      const saved = await getTransport().saveShelfSettings(next);
      setSettings({
        ...saved,
        dockEdge: saved.dockEdge ?? next.dockEdge ?? 'top',
        presentationMode: normalizeShelfPresentationMode(
          saved.presentationMode ?? next.presentationMode,
        ),
      });
    } catch (err) {
      setSettings(prev);
      pushToast({
        message: err instanceof Error ? err.message : '保存悬浮窗配置失败',
        tone: 'error',
      });
    }
  };

  const dockEdge: ShelfDockEdge = settings.dockEdge ?? 'top';
  const presentationMode: ShelfPresentationMode = normalizeShelfPresentationMode(
    settings.presentationMode,
  );
  const activeEdgeZone = edgeZoneLabel(dockEdge);
  const activeEdgeName = edgeNameLabel(dockEdge);

  return (
    <div data-testid="settings-pane-dropShelf" className="flex flex-col gap-5">
      <SettingsSection title="悬浮窗">
        <SettingsRow
          title="启用悬浮窗"
          subtitle={`在其他应用中拖起图片、链接或文件靠近${activeEdgeName}时，自动滑出收纳区`}
        >
          <SettingsSwitch
            checked={settings.enabled}
            ariaLabel="启用悬浮窗"
            onChange={(enabled) => void persistSettings({ enabled })}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="悬浮窗停靠位置"
          subtitle="选择悬浮窗贴合的屏幕边缘：顶部横条样式，或贴合左/右侧边的竖向收纳抽屉"
          disabled={!settings.enabled}
        >
          <SegmentedControl<ShelfDockEdge>
            value={dockEdge}
            onChange={(nextEdge) => {
              if (!settings.enabled) return;
              void persistSettings({ dockEdge: nextEdge });
            }}
            ariaLabel="悬浮窗停靠位置"
            options={[
              { value: 'top', label: '屏幕顶部' },
              { value: 'left', label: '屏幕左侧' },
              { value: 'right', label: '屏幕右侧' },
            ]}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title={`悬停${activeEdgeZone}自动展开`}
          subtitle={`鼠标移至屏幕${activeEdgeZone}时轻滑唤出悬浮窗，快速查看最近素材或拖出使用`}
          disabled={!settings.enabled}
        >
          <SettingsSwitch
            checked={settings.hoverTriggerEnabled}
            disabled={!settings.enabled}
            ariaLabel={`鼠标悬停屏幕${activeEdgeZone}自动唤出`}
            onChange={(hoverTriggerEnabled) => void persistSettings({ hoverTriggerEnabled })}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="托盘展开形态"
          subtitle={shelfPresentationModeSubtitle(presentationMode)}
          disabled={!settings.enabled}
        >
          <SegmentedControl<ShelfPresentationMode>
            value={presentationMode}
            onChange={(nextMode) => {
              if (!settings.enabled) return;
              void persistSettings({ presentationMode: nextMode });
            }}
            ariaLabel="托盘展开形态"
            options={[
              { value: 'alwaysShowRecent', label: '始终完整' },
              { value: 'dropOnlyOnDrag', label: '拖放极简' },
              { value: 'alwaysDropOnlyUntilExpanded', label: '默认仅收集' },
            ]}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="默认收纳目标"
          subtitle="拖入悬浮窗或通过快捷键采集的新灵感默认落入此位置（也可在悬浮窗内随时切换）"
          disabled={!settings.enabled}
        >
          <SegmentedControl<'inbox' | 'folder' | 'activeMoodboard'>
            value={settings.defaultTargetMode}
            onChange={(mode) =>
              void persistSettings({
                defaultTargetMode: mode,
                defaultFolderId:
                  mode === 'folder'
                    ? (settings.defaultFolderId ?? folders[0]?.id ?? null)
                    : settings.defaultFolderId,
              })
            }
            ariaLabel="悬浮窗默认投递目标"
            options={[
              { value: 'inbox', label: '收件箱' },
              { value: 'folder', label: '指定文件夹' },
              { value: 'activeMoodboard', label: '活跃情绪板' },
            ]}
          />
        </SettingsRow>

        {settings.defaultTargetMode === 'folder' && (
          <>
            <SettingsCardDivider />
            <SettingsRow
              title="指定默认文件夹"
              subtitle="新采集的素材将直接归入此目录"
              disabled={!settings.enabled}
            >
              <div className="w-[200px]">
                <CustomSelect
                  value={settings.defaultFolderId ?? ''}
                  onChange={(val) => void persistSettings({ defaultFolderId: val || null })}
                  ariaLabel="指定默认投递文件夹"
                  options={[
                    { value: '', label: '未选择（回落至收件箱）' },
                    ...folders.map((f) => ({ value: f.id, label: f.name })),
                  ]}
                />
              </div>
            </SettingsRow>
          </>
        )}

        <SettingsCardDivider />

        <SettingsRow
          title="预览悬浮窗效果"
          subtitle={`立即在${activeEdgeName}展开悬浮窗，体验收纳与快速拖出交互（快捷键 ${toggleShortcut}）`}
          disabled={!settings.enabled}
        >
          <SettingsButton
            variant="standard"
            disabled={!settings.enabled}
            onClick={async () => {
              try {
                const next = await getTransport().setShelfPinned(!pinned);
                setPinned(next);
                pushToast({
                  message: next ? '已固定悬浮窗' : '已取消固定悬浮窗',
                  tone: 'info',
                });
              } catch (err) {
                pushToast({
                  message: err instanceof Error ? err.message : '切换固定状态失败',
                  tone: 'error',
                });
              }
            }}
          >
            {pinned ? (
              <Pin16Filled className="w-3.5 h-3.5 shrink-0" />
            ) : (
              <Pin16Regular className="w-3.5 h-3.5 shrink-0" />
            )}
            {pinned ? '取消固定' : '固定展开'}
          </SettingsButton>
          <SettingsButton
            variant="accent"
            disabled={!settings.enabled}
            onClick={() =>
              void getTransport()
                .toggleShelf()
                .catch((err) => {
                  pushToast({
                    message: err instanceof Error ? err.message : '展开悬浮窗失败',
                    tone: 'error',
                  });
                })
            }
          >
            <WindowHeaderHorizontal20Regular className="w-3.5 h-3.5 shrink-0" />
            预览悬浮窗
          </SettingsButton>
        </SettingsRow>

        <InlineGuideDisclosure title="跨应用拖图与「活跃情绪板」连采技巧">
          <SettingsGuideStep
            number="1"
            title="浏览器 / Figma / 文件资源管理器直接往屏幕顶部或侧边边缘甩"
            detail="无需切换回 Charkle 窗口，拖起图片靠近已设定的屏幕边缘时，悬浮窗会自动滑出接住素材。"
          />
          <SettingsGuideStep
            number="2"
            title="锁定「当前活跃情绪板」，边逛网页边长出一块板"
            detail="在悬浮窗中切换目标为「活跃情绪板」，之后所有截图、剪贴板收藏和拖图都会自动同步追加进画布。"
          />
          <SettingsGuideStep
            number="3"
            title="反向拖出素材同样顺手"
            detail="悬停屏幕边缘唤出悬浮窗后，可将最近收藏或完整瀑布流中的参考图直接拖进 Figma、Photoshop 或设计软件。"
          />
        </InlineGuideDisclosure>
      </SettingsSection>

      <div data-testid="settings-minimal-mode-section">
        <SettingsSection title="极简低占用后台模式">
          <SettingsRow
            title="立即进入极简后台模式"
            subtitle="关闭主窗口并释放画廊与缓存内存，仅保留系统托盘、悬浮窗采集与最近素材横条，随时可从托盘恢复主窗口"
          >
            <SettingsButton
              variant="secondary"
              loading={enteringMinimal}
              data-testid="settings-enter-minimal-mode-btn"
              onClick={async () => {
                setEnteringMinimal(true);
                try {
                  const saved = await getTransport().setMinimalMode(true);
                  setSettings(saved);
                  pushToast({
                    message: '已进入极简后台模式，点击系统托盘图标可随时恢复主窗口',
                    tone: 'info',
                  });
                } catch (err) {
                  pushToast({
                    message: err instanceof Error ? err.message : '进入极简后台模式失败',
                    tone: 'error',
                  });
                } finally {
                  setEnteringMinimal(false);
                }
              }}
            >
              进入极简后台模式
            </SettingsButton>
          </SettingsRow>

          <SettingsCardDivider />

          <SettingsRow
            title="关闭主窗口时自动进入极简后台模式"
            subtitle="开启后关闭主窗口将释放画廊内存并驻留系统托盘，悬浮窗与最近素材快捷取用保持随时待命"
          >
            <SettingsSwitch
              checked={Boolean(settings.minimalMode)}
              ariaLabel="启用极简低占用后台模式"
              onChange={(minimalMode) => void persistSettings({ minimalMode })}
            />
          </SettingsRow>
        </SettingsSection>
      </div>
    </div>
  );
};

// =========================================================================
// Pane 5: 采集与快捷键 (CaptureShortcutsSettingsPane) — mirrors CaptureShortcutsSettingsPane.swift 1:1
// =========================================================================

const ShortcutRow: React.FC<{ description: string; keys: string }> = ({ description, keys }) => (
  <div className="px-4 py-[10px] flex items-center justify-between gap-3">
    <span className="text-[13px] leading-[18px] text-[var(--text-primary)] truncate">
      {description}
    </span>
    <kbd className="px-2 py-[3px] rounded-[var(--win-radius-control)] bg-[var(--settings-subtle)] border border-[var(--win-stroke-divider)] text-[11px] font-semibold charkle-mono text-[var(--text-secondary)] shrink-0">
      {keys}
    </kbd>
  </div>
);

function normalizeHotkeyToken(raw: string): string {
  return raw
    .trim()
    .split('+')
    .map((part) => part.trim().toLowerCase())
    .filter(Boolean)
    .join('+');
}

function validateHotkeys(cfg: HotkeyConfig): string | null {
  const keys = [cfg.captureArea.trim(), cfg.toggleShelf.trim(), cfg.collectClipboard.trim()];
  if (keys.some((k) => k.length === 0)) {
    return '全局快捷键不能为空，请填写或点击「恢复默认」';
  }
  const normalized = keys.map(normalizeHotkeyToken);
  if (new Set(normalized).size < normalized.length) {
    return '三个全局快捷键不能重复，请修改后再保存';
  }
  return null;
}

export const CaptureShortcutsSettingsPane: React.FC = () => {
  const pushToast = useCoordinatorStore((s) => s.pushToast);
  const setStatusFeedback = useSyncAIStore((s) => s.setStatusFeedback);
  const [hotkeys, setHotkeys] = useState<HotkeyConfig>(DEFAULT_HOTKEYS);
  const [saving, setSaving] = useState(false);

  useEffect(() => {
    void getTransport()
      .getDesktopIntegrationStatus()
      .then((st) => setHotkeys(st.hotkeys))
      .catch(() => {});
  }, []);

  const validationError = validateHotkeys(hotkeys);

  const persistHotkeys = async (next: HotkeyConfig, quiet = false, fallbackPrev?: HotkeyConfig) => {
    const trimmed: HotkeyConfig = {
      enabled: next.enabled,
      captureArea: next.captureArea.trim(),
      toggleShelf: next.toggleShelf.trim(),
      collectClipboard: next.collectClipboard.trim(),
    };
    const errText = validateHotkeys(trimmed);
    if (errText) {
      if (fallbackPrev) setHotkeys(fallbackPrev);
      setStatusFeedback(null, errText);
      pushToast({ message: errText, tone: 'error' });
      return;
    }
    setSaving(true);
    try {
      const saved = await getTransport().updateHotkeys(trimmed);
      setHotkeys(saved);
      if (!quiet) {
        setStatusFeedback('全局快捷键已保存并立即生效', null);
        pushToast({ message: '全局快捷键已保存并立即生效', tone: 'success' });
      }
    } catch (err) {
      if (fallbackPrev) setHotkeys(fallbackPrev);
      const msg = err instanceof Error ? err.message : '保存快捷键失败';
      setStatusFeedback(null, msg);
      pushToast({ message: msg, tone: 'error' });
    } finally {
      setSaving(false);
    }
  };

  return (
    <div data-testid="settings-pane-captureShortcuts" className="flex flex-col gap-5">
      <SettingsSection title="系统权限与全局采集">
        <SettingsRow
          title="区域截图与剪贴板采集"
          subtitle="已就绪 · 无需额外系统权限，可随时在其他应用中使用全局快捷键截图或收藏剪贴板"
          subtitleTone="positive"
        >
          <SettingsStatusBadge text="已就绪" tone="positive" />
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="启用系统全局快捷键"
          subtitle={`在任意应用中通过 ${hotkeys.captureArea} 区域截图、${hotkeys.collectClipboard} 收藏剪贴板、${hotkeys.toggleShelf} 展开悬浮窗`}
        >
          <SettingsSwitch
            checked={hotkeys.enabled}
            disabled={saving}
            ariaLabel="启用系统全局快捷键"
            onChange={(enabled) => {
              const prev = hotkeys;
              const next = { ...hotkeys, enabled };
              setHotkeys(next);
              void persistHotkeys(next, true, prev);
            }}
          />
        </SettingsRow>

        <SettingsCardDivider />

        <div className="px-4 py-3.5 flex flex-col gap-3">
          <div className="grid grid-cols-1 sm:grid-cols-3 gap-2.5">
            <label className="flex flex-col gap-1 text-[11.5px]">
              <span className="text-[var(--text-secondary)] inline-flex items-center gap-1">
                <Camera16Regular className="w-3.5 h-3.5 shrink-0" />
                区域截图
              </span>
              <SettingsInput
                type="text"
                value={hotkeys.captureArea}
                onChange={(e) => setHotkeys({ ...hotkeys, captureArea: e.target.value })}
                className="charkle-mono"
              />
            </label>
            <label className="flex flex-col gap-1 text-[11.5px]">
              <span className="text-[var(--text-secondary)] inline-flex items-center gap-1">
                <WindowHeaderHorizontal20Regular className="w-3.5 h-3.5 shrink-0" />
                呼出悬浮窗
              </span>
              <SettingsInput
                type="text"
                value={hotkeys.toggleShelf}
                onChange={(e) => setHotkeys({ ...hotkeys, toggleShelf: e.target.value })}
                className="charkle-mono"
              />
            </label>
            <label className="flex flex-col gap-1 text-[11.5px]">
              <span className="text-[var(--text-secondary)] inline-flex items-center gap-1">
                <Clipboard16Regular className="w-3.5 h-3.5 shrink-0" />
                收藏剪贴板
              </span>
              <SettingsInput
                type="text"
                value={hotkeys.collectClipboard}
                onChange={(e) => setHotkeys({ ...hotkeys, collectClipboard: e.target.value })}
                className="charkle-mono"
              />
            </label>
          </div>

          {validationError && (
            <div className="text-[11.5px] text-[var(--settings-warning)]">{validationError}</div>
          )}

          <div className="flex items-center justify-end gap-2">
            <SettingsButton
              variant="standard"
              disabled={saving}
              onClick={() => void persistHotkeys({ ...DEFAULT_HOTKEYS, enabled: hotkeys.enabled })}
            >
              恢复默认
            </SettingsButton>
            <SettingsButton
              variant="accent"
              loading={saving}
              disabled={Boolean(validationError)}
              onClick={() => void persistHotkeys(hotkeys)}
            >
              保存快捷键
            </SettingsButton>
          </div>
        </div>
      </SettingsSection>

      <SettingsSection title="全局采集快捷键">
        <ShortcutRow description="区域截图并收入目标" keys={hotkeys.captureArea} />
        <SettingsCardDivider />
        <ShortcutRow description="一键收藏当前剪贴板（含 X 推文与媒体）" keys={hotkeys.collectClipboard} />
        <SettingsCardDivider />
        <ShortcutRow description="展开 / 收起悬浮窗" keys={hotkeys.toggleShelf} />
      </SettingsSection>

      <SettingsSection title="画廊与整理">
        <ShortcutRow description="快速预览素材 / 再按一次退出" keys="Space" />
        <SettingsCardDivider />
        <ShortcutRow description="快速跳转情绪板、文件夹或素材" keys="Ctrl + J" />
        <SettingsCardDivider />
        <ShortcutRow description="快速采集网址、文字或色卡" keys="Ctrl + N" />
        <SettingsCardDivider />
        <ShortcutRow description="展开 / 收起视觉与配色筛选条" keys="Ctrl + Shift + S" />
        <SettingsCardDivider />
        <ShortcutRow description="收起 / 展开侧边栏为仅图标" keys="Ctrl + \" />
        <SettingsCardDivider />
        <ShortcutRow description="在最近两个文件夹间来回切换" keys="Ctrl + Tab" />
        <SettingsCardDivider />
        <ShortcutRow description="切换瀑布流 / 等高行 / 画廊 / 环形 / 紧凑索引" keys="Ctrl + 1 – 5" />
        <SettingsCardDivider />
        <ShortcutRow description="收件箱快速归档到对应文件夹" keys="1 – 9" />
        <SettingsCardDivider />
        <ShortcutRow description="拷贝所选素材原文件到剪贴板" keys="Ctrl + C" />
      </SettingsSection>

      <SettingsSection title="情绪板画布">
        <ShortcutRow description="顺时针 / 逆时针旋转 90°" keys="R / Shift + R" />
        <SettingsCardDivider />
        <ShortcutRow description="水平 / 上下翻转素材" keys="Shift + H / Shift + V" />
        <SettingsCardDivider />
        <ShortcutRow description="画布自由平移查看" keys="空格拖拽 / 鼠标中键拖拽" />
        <SettingsCardDivider />
        <ShortcutRow description="画布撤销 / 重做" keys="Ctrl + Z / Ctrl + Shift + Z" />
      </SettingsSection>
    </div>
  );
};

// =========================================================================
// Pane 8: 插件与扩展 (ExtensionsSettingsPane) — mirrors ExtensionsSettingsPane.swift 1:1
// =========================================================================

function maskBridgeToken(raw: string): string {
  const trimmed = raw.trim();
  if (!trimmed) return '••••••••••••';
  if (trimmed.length <= 6) return '••••••••••••';
  return `••••••••••••${trimmed.slice(-6)}`;
}

export const ExtensionsSettingsPane: React.FC = () => {
  const pushToast = useCoordinatorStore((s) => s.pushToast);
  const setStatusFeedback = useSyncAIStore((s) => s.setStatusFeedback);
  const openDirectoryInExplorer = useSyncAIStore((s) => s.openDirectoryInExplorer);
  const [exportedPath, setExportedPath] = useState<string | null>(null);
  const [bridge, setBridge] = useState<ExtensionBridgeStateDto | null>(null);
  const [bridgeBusy, setBridgeBusy] = useState(false);
  const [revealingExt, setRevealingExt] = useState(false);
  const [regeneratingToken, setRegeneratingToken] = useState(false);
  const [revealToken, setRevealToken] = useState(false);

  useEffect(() => {
    let active = true;
    void getTransport()
      .getExtensionBridgeState()
      .then((state) => {
        if (active) setBridge(state);
      })
      .catch(() => {});
    return () => {
      active = false;
    };
  }, []);

  const copyToClipboard = async (text: string, message: string) => {
    try {
      await copyTextToClipboard(text);
      setStatusFeedback(message, null);
      pushToast({ message, tone: 'success' });
    } catch {
      const msg = '复制到剪贴板失败';
      setStatusFeedback(null, msg);
      pushToast({ message: msg, tone: 'error' });
    }
  };

  const handleToggleBridge = async (enabled: boolean) => {
    setBridgeBusy(true);
    try {
      const next = await getTransport().setExtensionBridgeEnabled(enabled);
      setBridge(next);
      const msg = next.running
        ? '已开启浏览器扩展本地连接桥接'
        : enabled
          ? next.lastError || '浏览器扩展桥接启动受阻'
          : '已暂停浏览器扩展本地连接桥接';
      setStatusFeedback(enabled && !next.running ? null : msg, enabled && !next.running ? msg : null);
      pushToast({ message: msg, tone: enabled && !next.running ? 'error' : 'info' });
    } catch (err) {
      const msg = err instanceof Error ? err.message : '切换本地连接桥接失败';
      setStatusFeedback(null, msg);
      pushToast({ message: msg, tone: 'error' });
    } finally {
      setBridgeBusy(false);
    }
  };

  const handleToggleAutoPair = async (allowLocalAutoPair: boolean) => {
    setBridgeBusy(true);
    try {
      const next = await getTransport().setExtensionAutoPair(allowLocalAutoPair);
      setBridge(next);
      const msg = allowLocalAutoPair
        ? '已开启同机扩展自动免密配对'
        : '已关闭自动免密配对，扩展连接将校验手动令牌';
      setStatusFeedback(msg, null);
      pushToast({ message: msg, tone: 'info' });
    } catch (err) {
      const msg = err instanceof Error ? err.message : '切换自动配对设置失败';
      setStatusFeedback(null, msg);
      pushToast({ message: msg, tone: 'error' });
    } finally {
      setBridgeBusy(false);
    }
  };

  const handleRevealExtension = async () => {
    setRevealingExt(true);
    try {
      const revealedPath = await getTransport().revealBundledBrowserExtension();
      const msg = revealedPath
        ? '已在文件资源管理器中定位浏览器扩展目录'
        : '已打开浏览器扩展目录';
      setStatusFeedback(msg, null);
      pushToast({ message: msg, tone: 'success' });
    } catch (err) {
      const msg = err instanceof Error ? err.message : '无法定位内置浏览器扩展目录';
      setStatusFeedback(null, msg);
      pushToast({ message: msg, tone: 'error' });
    } finally {
      setRevealingExt(false);
    }
  };

  const handleRegenerateToken = async () => {
    setRegeneratingToken(true);
    try {
      const next = await getTransport().regenerateExtensionBridgeToken();
      setBridge(next);
      const msg = next.allowLocalAutoPair
        ? '已重新生成访问令牌，已配对的本机扩展将在下次使用时自动更新'
        : '已重新生成访问令牌，请在浏览器扩展中手动更新令牌';
      setStatusFeedback(msg, null);
      pushToast({ message: msg, tone: 'success' });
    } catch (err) {
      const msg = err instanceof Error ? err.message : '重新生成访问令牌失败';
      setStatusFeedback(null, msg);
      pushToast({ message: msg, tone: 'error' });
    } finally {
      setRegeneratingToken(false);
    }
  };

  const handleExportPlugin = async () => {
    const dir = await getTransport().pickDirectoryDialog('选择导出 Figma 插件文件夹的位置');
    if (!dir) return;
    try {
      const dest = await getTransport().exportFigmaPluginBundle(dir);
      setExportedPath(dest);
      setStatusFeedback(`已导出 Figma 插件目录至 ${dest}`, null);
      pushToast({ message: `已导出 Figma 插件目录至 ${dest}`, tone: 'success' });
    } catch (err) {
      const msg = `导出插件失败：${err instanceof Error ? err.message : String(err)}`;
      setStatusFeedback(null, msg);
      pushToast({ message: msg, tone: 'error' });
    }
  };

  const manifestPath = exportedPath ? `${exportedPath}\\manifest.json` : null;
  const bridgeEnabled = bridge?.enabled ?? false;
  const bridgeRunning = bridge?.running ?? false;
  const bridgePort = bridge?.port ?? 41937;
  const bridgeBaseUrl = bridge?.baseUrl || `http://127.0.0.1:${bridgePort}`;
  const bridgeBadgeText = bridgeRunning
    ? '已就绪'
    : !bridgeEnabled
      ? '已暂停'
      : '启动受阻';
  const bridgeBadgeTone: 'positive' | 'neutral' | 'warning' = bridgeRunning
    ? 'positive'
    : !bridgeEnabled
      ? 'neutral'
      : 'warning';
  const bridgeSubtitleTone: 'default' | 'positive' | 'warning' = bridgeRunning
    ? 'positive'
    : bridgeEnabled && !bridgeRunning
      ? 'warning'
      : 'default';
  const bundledExtDir = bridge?.bundledExtensionDir?.trim() || null;

  return (
    <div data-testid="settings-pane-extensions" className="flex flex-col gap-5">
      <div data-testid="settings-browser-extension-section">
        <SettingsSection title="浏览器扩展（Chrome / Edge / Arc / Brave）">
          <SettingsRow
            title="桌面端本地连接桥接"
            subtitle={
              <span className="flex flex-col gap-0.5">
                <span>
                  {bridgeRunning
                    ? `监听本机 http://127.0.0.1:${bridgePort} · 仅限本机回环访问，开启后浏览器扩展可一键收藏网页、小红书、抖音、X 推文与图片`
                    : '开启后浏览器扩展即可自动连接 Charkle 桌面端'}
                </span>
                {bridge?.lastError && (
                  <span className="text-[var(--settings-warning)]">{bridge.lastError}</span>
                )}
              </span>
            }
            subtitleTone={bridgeSubtitleTone}
          >
            <SettingsStatusBadge text={bridgeBadgeText} tone={bridgeBadgeTone} />
            <SettingsSwitch
              checked={bridgeEnabled}
              disabled={bridgeBusy || !bridge}
              ariaLabel="启用桌面端本地连接桥接"
              onChange={(checked) => void handleToggleBridge(checked)}
            />
          </SettingsRow>

          <SettingsCardDivider />

          <SettingsRow
            title="同机扩展自动免密配对"
            subtitle="允许本机已安装的浏览器扩展自动完成配对，无需手动复制服务地址与令牌（严格拒绝普通网页与 localhost 页面）"
            disabled={!bridgeEnabled}
          >
            <SettingsSwitch
              checked={Boolean(bridge?.allowLocalAutoPair)}
              disabled={bridgeBusy || !bridge || !bridgeEnabled}
              ariaLabel="允许同机扩展自动免密配对"
              onChange={(checked) => void handleToggleAutoPair(checked)}
            />
          </SettingsRow>

          <SettingsCardDivider />

          <SettingsRow
            title="安装 Charkle 浏览器扩展"
            subtitle={
              bundledExtDir ? (
                <span className="flex flex-col gap-0.5">
                  <span>
                    已内置扩展程序目录 · 加载后自动连接本机素材库，支持网页抓图与 X / 小红书 / 抖音批量导入
                  </span>
                  <span className="font-mono text-[11px] text-[var(--text-tertiary)] break-all">
                    {bundledExtDir}
                  </span>
                </span>
              ) : (
                '未在当前路径找到内置浏览器扩展目录，请使用正式安装的 Charkle 桌面端'
              )
            }
          >
            {bundledExtDir && (
              <SettingsButton
                variant="standard"
                onClick={() => void copyToClipboard(bundledExtDir, '已复制浏览器扩展目录路径')}
              >
                <Copy16Regular className="w-3.5 h-3.5 shrink-0" />
                复制扩展目录
              </SettingsButton>
            )}
            <SettingsButton
              variant="accent"
              loading={revealingExt}
              disabled={!bridge}
              data-testid="reveal-browser-extension-btn"
              onClick={() => void handleRevealExtension()}
            >
              <FolderOpen16Regular className="w-3.5 h-3.5 shrink-0" />
              在资源管理器中定位扩展
            </SettingsButton>
          </SettingsRow>

          <InlineGuideDisclosure title="如何安装浏览器扩展（仅首次需要，3 步）">
            <SettingsGuideStep
              number="1"
              title="点击上方「在资源管理器中定位扩展」，自动定位内置的 BrowserExtension 目录"
            />
            <SettingsGuideStep
              number="2"
              title="在 Chrome / Edge / Arc / Brave 地址栏打开扩展管理页（如 edge://extensions 或 chrome://extensions），开启右上角「开发人员模式」"
            />
            <SettingsGuideStep
              number="3"
              title="点击「加载解压缩的扩展程序」并选择 BrowserExtension 目录即可完成；随后点开扩展图标将自动连接本机 Charkle"
            />
          </InlineGuideDisclosure>

          <SettingsCardDivider />

          <InlineGuideDisclosure
            title="高级：手动连接地址与访问令牌"
            defaultExpanded={false}
          >
            <div className="flex flex-col gap-3 py-0.5">
              <div className="flex items-center justify-between gap-3">
                <div className="min-w-0 flex-1 flex flex-col gap-0.5">
                  <span className="text-[12px] font-semibold text-[var(--text-primary)]">
                    本机桥接地址
                  </span>
                  <span className="charkle-mono text-[11.5px] text-[var(--text-secondary)] select-all break-all">
                    {bridgeBaseUrl}
                  </span>
                </div>
                <SettingsButton
                  variant="standard"
                  size="xs"
                  onClick={() => void copyToClipboard(bridgeBaseUrl, '已复制本机桥接地址')}
                >
                  <Copy16Regular className="w-3.5 h-3.5 shrink-0" />
                  复制地址
                </SettingsButton>
              </div>

              <div className="h-px bg-[var(--win-stroke-divider)]" />

              <div className="flex items-center justify-between gap-3">
                <div className="min-w-0 flex-1 flex flex-col gap-0.5">
                  <span className="text-[12px] font-semibold text-[var(--text-primary)]">
                    访问令牌
                  </span>
                  <span
                    data-testid="extension-bridge-token-value"
                    className="charkle-mono text-[11.5px] text-[var(--text-secondary)] select-all break-all"
                  >
                    {revealToken
                      ? bridge?.accessToken || ''
                      : maskBridgeToken(bridge?.accessToken ?? '')}
                  </span>
                </div>
                <div className="shrink-0 flex items-center gap-1.5">
                  <SettingsButton
                    variant="standard"
                    size="xs"
                    onClick={() => setRevealToken((prev) => !prev)}
                  >
                    {revealToken ? (
                      <EyeOff16Regular className="w-3.5 h-3.5 shrink-0" />
                    ) : (
                      <Eye16Regular className="w-3.5 h-3.5 shrink-0" />
                    )}
                    {revealToken ? '隐藏' : '显示'}
                  </SettingsButton>
                  <SettingsButton
                    variant="standard"
                    size="xs"
                    disabled={!bridge?.accessToken}
                    onClick={() =>
                      bridge?.accessToken &&
                      void copyToClipboard(bridge.accessToken, '已复制访问令牌')
                    }
                  >
                    <Copy16Regular className="w-3.5 h-3.5 shrink-0" />
                    复制令牌
                  </SettingsButton>
                  <SettingsButton
                    variant="standard"
                    size="xs"
                    loading={regeneratingToken}
                    disabled={!bridge}
                    data-testid="regenerate-extension-token-btn"
                    onClick={() => void handleRegenerateToken()}
                  >
                    <ArrowSync16Regular
                      className={`w-3.5 h-3.5 shrink-0 ${regeneratingToken ? 'animate-spin motion-reduce:animate-none' : ''}`}
                    />
                    重新生成令牌
                  </SettingsButton>
                </div>
              </div>
            </div>
          </InlineGuideDisclosure>
        </SettingsSection>
      </div>

      <SettingsSection title="Figma 与 FigJam">
        <SettingsRow
          title="Charkle → Figma / FigJam Bridge"
          subtitle="已内置于 Charkle · 纯本地离线导入，无需 API 密钥，无损保留独立图层、原图像素与 GIF"
          subtitleTone="positive"
        >
          <SettingsButton variant="accent" onClick={() => void handleExportPlugin()}>
            <ArrowDownload16Regular className="w-3.5 h-3.5 shrink-0" />
            导出插件包…
          </SettingsButton>
        </SettingsRow>

        <InlineGuideDisclosure title="如何在 Figma 桌面端导入（仅首次需要，3 步）">
          <SettingsGuideStep number="1" title="打开 Figma 桌面端的任意 Design 或 FigJam 文件" />
          <SettingsGuideStep
            number="2"
            title="点击左上角 Figma 主菜单，选择：Plugins → Development → Import plugin from manifest…"
          />
          <SettingsGuideStep
            number="3"
            title="选择导出的 Charkle-Figma-Plugin 目录中的 manifest.json 即可完成安装"
            detail="提示：导出后点击下方「复制路径」可直接粘贴到文件选择框定位。"
          />
        </InlineGuideDisclosure>

        {exportedPath && manifestPath && (
          <>
            <SettingsCardDivider />
            <SettingsRow
              title="插件清单路径（manifest.json）"
              subtitle={<span className="charkle-mono text-[11px] break-all">{manifestPath}</span>}
            >
              <SettingsButton
                variant="standard"
                onClick={() => void openDirectoryInExplorer(exportedPath)}
              >
                <FolderOpen16Regular className="w-3.5 h-3.5 shrink-0" />
                打开目录
              </SettingsButton>
              <SettingsButton
                variant="standard"
                onClick={() =>
                  void copyToClipboard(manifestPath, '已复制 Figma 插件 manifest.json 路径')
                }
              >
                复制路径
              </SettingsButton>
            </SettingsRow>
          </>
        )}

        <SettingsCardDivider />

        <SettingsRow
          title="如何使用 .charkleboard 导出与导入"
          subtitle="保留图片、便签、区域分组、矢量色卡、连线箭头与手绘批注"
        />

        <InlineGuideDisclosure title="查看情绪板导入 Figma / FigJam 完整流程">
          <SettingsGuideStep
            number="1"
            title="在 Charkle 打开任意情绪板，点击右侧面板的「导出至 Figma / FigJam」"
            detail="Charkle 会生成一份无损 .charkleboard 打包文件（超大图片自动无损切块，GIF 保留原字节）。"
          />
          <SettingsGuideStep
            number="2"
            title="在 Figma / FigJam 中运行「Charkle → Figma Bridge」插件，拖入该文件"
            detail="所有对象都会以原生可编辑图层落地画布，方便继续二次创作。"
          />
        </InlineGuideDisclosure>
      </SettingsSection>

      <VideoDownloadSettingsSection />
    </div>
  );
};

// =========================================================================
// Pane 9: 高级与关于 (AdvancedAboutSettingsPane) — mirrors AdvancedAboutSettingsPane.swift 1:1
// =========================================================================

export const AdvancedAboutSettingsPane: React.FC = () => {
  const openOnboarding = useCoordinatorStore((s) => s.openOnboarding);
  const surfaceState = useCoordinatorStore((s) => s.surfaceState);
  const destination = useCoordinatorStore((s) => s.destination);
  const pushToast = useCoordinatorStore((s) => s.pushToast);

  const assets = useLibraryStore((s) => s.assets);
  const allAssets = useLibraryStore((s) => s.allAssets);
  const refreshAll = useLibraryStore((s) => s.refreshAll);
  const activeLibraryAssets = (allAssets.length > 0 ? allAssets : assets).filter(
    (a) => !a.isTrashed,
  );

  const syncConfig = useSyncAIStore((s) => s.syncConfig);
  const diagnostics = useSyncAIStore((s) => s.diagnostics);
  const hasGoogleOAuthClient = useSyncAIStore((s) => s.hasGoogleOAuthClient);
  const syncing = useSyncAIStore((s) => s.syncing);
  const rebuildingVisualIndex = useSyncAIStore((s) => s.rebuildingVisualIndex);
  const rebuildProgress = useSyncAIStore((s) => s.rebuildVisualIndexProgress);
  const installingGDirect = useSyncAIStore((s) => s.installingGDirect);
  const gdirectInstallProgress = useSyncAIStore((s) => s.gdirectInstallProgress);
  const saveSyncConfig = useSyncAIStore((s) => s.saveSyncConfig);
  const syncNow = useSyncAIStore((s) => s.syncNow);
  const rebuildLocalVisualIndex = useSyncAIStore((s) => s.rebuildLocalVisualIndex);
  const installGDirectCli = useSyncAIStore((s) => s.installGDirectCli);
  const openDirectoryInExplorer = useSyncAIStore((s) => s.openDirectoryInExplorer);
  const refreshSettingsData = useSyncAIStore((s) => s.refreshSettingsData);

  const updateState = useAppUpdateStore((s) => s.state);
  const updateCurrentVersion = useAppUpdateStore((s) => s.currentVersion);
  const autoCheckUpdates = useAppUpdateStore((s) => s.autoCheckUpdates);
  const lastUpdateCheckAtMs = useAppUpdateStore((s) => s.lastUpdateCheckAtMs);
  const skippedVersion = useAppUpdateStore((s) => s.skippedVersion);
  const loadUpdatePreferences = useAppUpdateStore((s) => s.loadPreferences);
  const setAutoCheckUpdates = useAppUpdateStore((s) => s.setAutoCheckUpdates);
  const clearSkippedVersion = useAppUpdateStore((s) => s.clearSkippedVersion);
  const checkForUpdatesManually = useAppUpdateStore((s) => s.checkForUpdatesManually);
  const openUpdateSheet = useAppUpdateStore((s) => s.openSheet);
  const installAndRelaunch = useAppUpdateStore((s) => s.installAndRelaunch);
  const openReleasePage = useAppUpdateStore((s) => s.openReleasePage);

  const [draftSync, setDraftSync] = useState<DriveSyncConfig>(syncConfig ?? DEFAULT_SYNC_CONFIG);
  const [showOAuthModal, setShowOAuthModal] = useState(false);
  const [showMountModal, setShowMountModal] = useState(false);

  useEffect(() => {
    void loadUpdatePreferences();
  }, [loadUpdatePreferences]);

  useEffect(() => {
    if (syncConfig) setDraftSync(syncConfig);
  }, [syncConfig]);

  const gdirect = diagnostics?.gdirect;
  const healthyNodeCount = (gdirect?.endpoints ?? []).filter((e) => e.healthy).length;
  const hasGDirectCli = Boolean(gdirect?.cliPath);
  const isMountActive = Boolean(gdirect?.isMountActive);

  const persistSyncQuiet = (next: DriveSyncConfig) => {
    setDraftSync(next);
    void saveSyncConfig(next, undefined, { quiet: true });
  };

  const copyDiagnostics = async () => {
    const payload = JSON.stringify(
      {
        appVersion: diagnostics?.appVersion ?? '1.6.0',
        schemaVersion: diagnostics?.schemaVersion ?? 2,
        dataDir: diagnostics?.dataDir,
        databasePath: diagnostics?.databasePath,
        surface: surfaceState,
        ocr: diagnostics?.ocr,
        gdirect: diagnostics?.gdirect,
      },
      null,
      2,
    );
    try {
      await copyTextToClipboard(payload);
      pushToast({ message: '已复制系统诊断快照到剪贴板', tone: 'success' });
    } catch {
      pushToast({ message: '复制系统诊断快照失败', tone: 'error' });
    }
  };

  return (
    <div data-testid="settings-pane-advancedAbout" className="flex flex-col gap-5">
      {/* 1. Google Drive Advanced Channel (gdirect & Mounted Volume) */}
      <SettingsSection title="Google Drive 高级通道（gdirect）">
        <SettingsRow
          title="Google 登录凭据（OAuth Client）"
          subtitle={
            hasGoogleOAuthClient
              ? '已配置桌面端凭据，可直接用于 Google Drive 直连登录'
              : '尚未配置，可导入 client_secret.json 或粘贴桌面端凭据'
          }
          subtitleTone={hasGoogleOAuthClient ? 'positive' : 'default'}
        >
          <SettingsButton variant="secondary" onClick={() => setShowOAuthModal(true)}>
            {hasGoogleOAuthClient ? '管理凭据…' : '配置凭据…'}
          </SettingsButton>
        </SettingsRow>

        <SettingsCardDivider />

        <div>
          <SettingsRow
            title="网络受限时使用本机 gdirect 兜底"
            subtitle={
              installingGDirect && gdirectInstallProgress
                ? `${gdirectInstallProgress.message}${gdirectInstallProgress.totalBytes > 0 ? `（${Math.round(Math.max(0, Math.min(1, gdirectInstallProgress.fraction)) * 100)}%）` : ''}`
                : !hasGDirectCli
                  ? '未检测到本机 gdirect CLI；可直接在应用内一键下载并校验安装，安装后可在网络受限时自动回退优选节点'
                  : draftSync.useGDirectIPAcceleration
                    ? `${gdirect?.cliVersion ? `已安装 v${gdirect.cliVersion}` : '已安装'} · ${healthyNodeCount > 0 ? `检测到 ${healthyNodeCount} 个健康节点（仅当标准 HTTPS 直连受阻时自动启用）` : '当无法直连 googleapis.com 时自动尝试本机 gdirect'}`
                    : `${gdirect?.cliVersion ? `已安装 v${gdirect.cliVersion}` : '已安装'} · 已关闭（仅使用标准 Google Drive HTTPS 直连）`
            }
            subtitleTone={hasGDirectCli && draftSync.useGDirectIPAcceleration ? 'positive' : 'default'}
          >
            {!hasGDirectCli ? (
              <SettingsButton
                variant="accent"
                loading={installingGDirect}
                onClick={async () => {
                  const res = await installGDirectCli();
                  if (res && !draftSync.useGDirectIPAcceleration) {
                    persistSyncQuiet({ ...draftSync, useGDirectIPAcceleration: true });
                  }
                }}
              >
                <ArrowDownload16Regular className="w-3.5 h-3.5 shrink-0" />
                {installingGDirect ? '安装中…' : '一键安装 gdirect'}
              </SettingsButton>
            ) : (
              <div className="flex items-center gap-2.5">
                <SettingsButton
                  variant="secondary"
                  loading={installingGDirect}
                  onClick={() => void installGDirectCli()}
                >
                  {installingGDirect ? '更新中…' : '更新 / 重装'}
                </SettingsButton>
                <SettingsSwitch
                  checked={draftSync.useGDirectIPAcceleration}
                  ariaLabel="网络受限时使用本机 gdirect 兜底"
                  onChange={(useGDirectIPAcceleration) =>
                    persistSyncQuiet({ ...draftSync, useGDirectIPAcceleration })
                  }
                />
              </div>
            )}
          </SettingsRow>

          {installingGDirect && gdirectInstallProgress && (
            <div className="px-4 pb-3">
              <div className="h-1.5 w-full rounded-full bg-[var(--settings-subtle)] overflow-hidden">
                <div
                  style={{
                    transform: `scaleX(${Math.max(0.06, Math.min(1, gdirectInstallProgress.fraction))})`,
                  }}
                  className="h-full w-full origin-left rounded-full bg-[var(--accent)] transition-transform duration-150 motion-reduce:transition-none"
                />
              </div>
            </div>
          )}
        </div>

        <SettingsCardDivider />

        <SettingsRow
          title="本地挂载盘模式（Windows 盘符 / gdirect）"
          subtitle={
            draftSync.mode === 'gdirectMount'
              ? isMountActive
                ? `当前已启用 · 挂载目录：${draftSync.mountPath}`
                : `当前已选择挂载模式，但尚未检测到 ${draftSync.mountPath} 就绪`
              : '默认推荐使用免挂载直连 API；仅限习惯在资源管理器中直接访问挂载盘的用户'
          }
          subtitleTone={draftSync.mode === 'gdirectMount' && isMountActive ? 'positive' : 'default'}
        >
          <SettingsButton variant="secondary" onClick={() => setShowMountModal(true)}>
            挂载与切换…
          </SettingsButton>
        </SettingsRow>
      </SettingsSection>

      {/* 2. Index & Data Maintenance */}
      <SettingsSection title="索引与数据维护">
        <div>
          <SettingsRow
            title="重建本机视觉与文字索引"
            subtitle={
              rebuildProgress
                ? `正在离线重建配色、OCR 与视觉相似特征（${rebuildProgress.completed} / ${rebuildProgress.total}）…`
                : `当发现部分素材缺少配色、文字识别或相似推荐时，可离线重新扫描全库（共 ${activeLibraryAssets.length} 项活跃素材）`
            }
          >
            <SettingsButton
              variant="standard"
              loading={rebuildingVisualIndex}
              onClick={async () => {
                await rebuildLocalVisualIndex(activeLibraryAssets.map((a) => a.id));
                await refreshAll(destination);
              }}
            >
              <ArrowSync16Regular
                className={`w-3.5 h-3.5 shrink-0 ${rebuildingVisualIndex ? 'animate-spin motion-reduce:animate-none' : ''}`}
              />
              {rebuildingVisualIndex ? '扫描中…' : '开始扫描'}
            </SettingsButton>
          </SettingsRow>

          {rebuildProgress && rebuildProgress.total > 0 && (
            <div className="px-4 pb-3">
              <div className="h-1.5 w-full rounded-full bg-[var(--settings-subtle)] overflow-hidden">
                <div
                  style={{
                    transform: `scaleX(${Math.max(0.08, Math.min(1, rebuildProgress.completed / rebuildProgress.total))})`,
                  }}
                  className="h-full w-full origin-left rounded-full bg-[var(--accent)] transition-transform duration-200 motion-reduce:transition-none"
                />
              </div>
            </div>
          )}
        </div>

        <SettingsCardDivider />

        <SettingsRow
          title="打开应用数据目录"
          subtitle={
            <span className="charkle-mono text-[11px] break-all">
              {diagnostics?.dataDir ?? '%APPDATA%\\app.charkle.windows'}
            </span>
          }
        >
          <SettingsButton
            variant="standard"
            onClick={() => void openDirectoryInExplorer(diagnostics?.dataDir ?? '')}
          >
            <FolderOpen16Regular className="w-3.5 h-3.5 shrink-0" />
            打开目录
          </SettingsButton>
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="快速上手引导"
          subtitle="重新打开 6 步交互式引导，逐项核对素材库存储、悬浮窗、AI 与外观设置"
        >
          <SettingsButton variant="standard" onClick={openOnboarding}>
            <ArrowReset20Regular className="w-3.5 h-3.5 shrink-0" />
            重新运行新手引导
          </SettingsButton>
        </SettingsRow>

        <SettingsCardDivider />

        <SettingsRow
          title="系统诊断快照"
          subtitle={`离线文字识别语言：${(diagnostics?.ocr.availableLanguages ?? []).join('、') || '默认系统语言'}`}
        >
          <SettingsButton variant="standard" onClick={() => void copyDiagnostics()}>
            <Copy16Regular className="w-3.5 h-3.5 shrink-0" />
            复制诊断快照
          </SettingsButton>
        </SettingsRow>
      </SettingsSection>

      {/* 3. Software Updates (GitHub Releases) */}
      <SettingsSection title="软件更新">
        <div>
          <SettingsRow
            title="检查软件更新"
            subtitle={(() => {
              const displayVer = diagnostics?.appVersion ?? updateCurrentVersion ?? '1.6.0';
              switch (updateState.status) {
                case 'checking':
                  return '正在连接 GitHub Releases 检查最新版本…';
                case 'upToDate':
                  return `当前已是最新正式版本 v${displayVer} · 上次检查：${formatRelativeCheckTime(updateState.checkedAtMs)}`;
                case 'available':
                  return `发现新版本 v${updateState.update.version}（${formatByteCount(updateState.update.assetSizeBytes)}）· 点击右侧查看更新说明并下载`;
                case 'downloading':
                  return `正在下载 v${updateState.update.version}（${Math.round(Math.max(0, Math.min(1, updateState.progress.fraction)) * 100)}%）…`;
                case 'verifying':
                  return `正在校验 v${updateState.update.version} 安装包 SHA-256 完整性…`;
                case 'readyToInstall':
                  return `v${updateState.update.version} 安装包已通过校验，可随时安装并重启`;
                case 'installing':
                  return '正在退出并启动增量安装程序…';
                case 'manualInstallRequired':
                  return `已下载 v${updateState.update.version}，需要手动运行安装程序`;
                case 'failed':
                  return `检查或下载失败：${updateState.message}`;
                default:
                  return `当前版本 v${displayVer} · 上次检查：${formatRelativeCheckTime(lastUpdateCheckAtMs)}`;
              }
            })()}
            subtitleTone={
              updateState.status === 'available' || updateState.status === 'readyToInstall'
                ? 'positive'
                : updateState.status === 'failed'
                  ? 'destructive'
                  : 'default'
            }
          >
            <div className="flex items-center gap-2">
              {updateState.status === 'readyToInstall' ? (
                <>
                  <SettingsButton variant="secondary" onClick={openUpdateSheet}>
                    查看详情
                  </SettingsButton>
                  <SettingsButton variant="primary" onClick={() => void installAndRelaunch()}>
                    安装并重启
                  </SettingsButton>
                </>
              ) : updateState.status === 'available' ||
                updateState.status === 'downloading' ||
                updateState.status === 'verifying' ||
                updateState.status === 'manualInstallRequired' ? (
                <SettingsButton variant="primary" onClick={openUpdateSheet}>
                  <ArrowDownload16Regular className="w-3.5 h-3.5 shrink-0" />
                  {updateState.status === 'downloading' ? '查看下载进度' : '查看更新'}
                </SettingsButton>
              ) : (
                <SettingsButton
                  variant="standard"
                  loading={updateState.status === 'checking'}
                  onClick={() => void checkForUpdatesManually({ presentSheet: false })}
                >
                  <ArrowSync16Regular
                    className={`w-3.5 h-3.5 shrink-0 ${updateState.status === 'checking' ? 'animate-spin motion-reduce:animate-none' : ''}`}
                  />
                  {updateState.status === 'checking' ? '检查中…' : '立即检查更新'}
                </SettingsButton>
              )}
            </div>
          </SettingsRow>

          {updateState.status === 'downloading' && (
            <div className="px-4 pb-3">
              <div className="h-1.5 w-full rounded-full bg-[var(--settings-subtle)] overflow-hidden">
                <div
                  style={{
                    transform: `scaleX(${Math.max(0.04, Math.min(1, updateState.progress.fraction))})`,
                  }}
                  className="h-full w-full origin-left rounded-full bg-[var(--accent)] transition-transform duration-150 motion-reduce:transition-none"
                />
              </div>
            </div>
          )}
        </div>

        <SettingsCardDivider />

        <SettingsRow
          title="启动时自动检查更新"
          subtitle="仅在启动 4 秒后延迟检查一次（6 小时节流），无后台常驻定时器"
        >
          <SettingsSwitch
            checked={autoCheckUpdates}
            ariaLabel="启动时自动检查更新"
            onChange={(checked) => void setAutoCheckUpdates(checked)}
          />
        </SettingsRow>

        {skippedVersion && (
          <>
            <SettingsCardDivider />
            <SettingsRow
              title={`已跳过版本 v${skippedVersion.replace(/^v/i, '')}`}
              subtitle="自动检查时将不再提醒此版本；手动点击「立即检查更新」仍可随时获取"
            >
              <SettingsButton variant="secondary" onClick={() => void clearSkippedVersion()}>
                取消跳过
              </SettingsButton>
            </SettingsRow>
          </>
        )}
      </SettingsSection>

      {/* 4. About Charkle */}
      <SettingsSection title="关于 Charkle">
        <div className="px-4 py-3.5 flex items-center gap-3.5">
          <CharkleBrandMark size={44} />
          <div className="min-w-0 flex-1 flex flex-col gap-0.5">
            <div className="flex items-center gap-2">
              <span className="text-[14px] font-semibold text-[var(--text-primary)]">Charkle</span>
              <span className="text-[11px] font-medium charkle-mono text-[var(--text-secondary)] charkle-tabular">
                v{diagnostics?.appVersion ?? updateCurrentVersion ?? '1.6.0'}
              </span>
            </div>
            <span className="text-[12px] text-[var(--text-secondary)]">
              面向设计师的视觉素材库与 10 秒情绪板创作台 · 本机离线视觉引擎 + 可读云端存储
            </span>
          </div>
          <SettingsButton variant="standard" onClick={() => void openReleasePage()}>
            <Open16Regular className="w-3.5 h-3.5 shrink-0" />
            Release 页面
          </SettingsButton>
        </div>
      </SettingsSection>

      {/* Sub-Modal 1: Google OAuth Setup (Save only, no auto sign-in) */}
      <GoogleOAuthSetupModal
        open={showOAuthModal}
        onClose={() => setShowOAuthModal(false)}
        autoSignInAfterSave={false}
      />

      {/* Sub-Modal 2: Local Mount Management Sheet */}
      <SettingsSubModal
        open={showMountModal}
        onClose={() => {
          if (
            !syncConfig ||
            draftSync.mode !== syncConfig.mode ||
            draftSync.mountPath !== syncConfig.mountPath
          ) {
            persistSyncQuiet(draftSync);
          }
          setShowMountModal(false);
        }}
        title={
          <span className="inline-flex items-center gap-2">
            <HardDrive16Regular className="w-4 h-4 shrink-0" />
            <span>本地挂载盘管理</span>
          </span>
        }
        subtitle="将 Google Drive Desktop / OneDrive / SMB / gdirect 映射盘作为本地目录接入。"
        width="md"
        footer={
          <>
            <SettingsButton
              variant="standard"
              onClick={() => void refreshSettingsData()}
            >
              刷新挂载状态
            </SettingsButton>
            {draftSync.mode === 'gdirectMount' && isMountActive && (
              <SettingsButton
                variant="standard"
                loading={syncing}
                onClick={() => void syncNow()}
              >
                立即同步
              </SettingsButton>
            )}
            <SettingsButton
              variant="accent"
              onClick={() => {
                persistSyncQuiet(draftSync);
                setShowMountModal(false);
              }}
            >
              完成
            </SettingsButton>
          </>
        }
      >
        <div className="rounded-[var(--win-radius-card)] bg-[var(--settings-subtle)] border border-[var(--win-stroke-divider)] p-3 flex items-center justify-between gap-3">
          <div className="min-w-0">
            <div className="text-[12.5px] font-medium text-[var(--text-primary)]">
              Google Drive 接入模式
            </div>
            <div className="text-[11.5px] text-[var(--text-secondary)] mt-0.5">
              若映射盘离线或断连，可随时切回「正常直连（推荐）」
            </div>
          </div>
          <SegmentedControl<DriveTransportMode>
            value={draftSync.mode === 'gdirectMount' ? 'gdirectMount' : 'directAPIWithGDirect'}
            onChange={(mode) => persistSyncQuiet({ ...draftSync, mode })}
            ariaLabel="Google Drive 接入模式"
            options={[
              { value: 'directAPIWithGDirect', label: '正常直连（推荐）' },
              { value: 'gdirectMount', label: '本地挂载盘' },
            ]}
          />
        </div>

        <label className="flex flex-col gap-1">
          <span className="text-[11.5px] font-medium text-[var(--text-secondary)]">
            本地挂载目录或盘符
          </span>
          <div className="flex gap-2">
            <SettingsInput
              type="text"
              value={draftSync.mountPath}
              onChange={(e) => setDraftSync({ ...draftSync, mountPath: e.target.value })}
              onBlur={() => persistSyncQuiet(draftSync)}
              placeholder="G:\"
              className="flex-1"
            />
            <SettingsButton
              variant="standard"
              onClick={async () => {
                const picked = await getTransport().pickDirectoryDialog('选择挂载根目录');
                if (picked) persistSyncQuiet({ ...draftSync, mountPath: picked });
              }}
            >
              浏览…
            </SettingsButton>
          </div>
        </label>

        <div className="rounded-[var(--win-radius-control)] bg-[var(--settings-subtle)] border border-[var(--win-stroke-divider)] px-3 py-2 flex items-center justify-between gap-2 text-[12px]">
          <span className="text-[var(--text-secondary)]">
            当前卷状态：{isMountActive ? '卷已就绪' : '未检测到活跃挂载路径'}
          </span>
          <div className="flex items-center gap-2 shrink-0">
            <SettingsStatusBadge
              text={
                hasGDirectCli
                  ? `gdirect ${gdirect?.cliVersion ? `v${gdirect.cliVersion}` : '已安装'}`
                  : 'gdirect 未安装'
              }
              tone={hasGDirectCli ? 'positive' : 'neutral'}
            />
            {!hasGDirectCli && (
              <SettingsButton
                variant="accent"
                loading={installingGDirect}
                onClick={() => void installGDirectCli()}
              >
                <ArrowDownload16Regular className="w-3.5 h-3.5 shrink-0" />
                {installingGDirect ? '安装中…' : '一键安装'}
              </SettingsButton>
            )}
          </div>
        </div>
      </SettingsSubModal>
    </div>
  );
};
