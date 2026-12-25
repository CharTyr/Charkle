import { useEffect, useState } from 'react';
import { AnimatePresence } from 'motion/react';
import { getTransport } from '../../api/transport';
import { Button, ModalShell, SegmentedControl, m, WIN_EASE_OUT, isSystemMotionReduced } from '../../design-system';
import { useCoordinatorStore } from '../../stores';
import type { HotkeyConfig, LocalImportMode, ShelfSettings } from '../../types/domain';
import { SettingsSwitch } from '../settings/SettingsChrome';

export function OnboardingStudio() {
  const open = useCoordinatorStore((s) => s.onboardingOpen);
  const step = useCoordinatorStore((s) => s.onboardingStep);
  const localImportMode = useCoordinatorStore((s) => s.localImportMode);
  const { setOnboardingStep, completeOnboarding, openSettingsFromOnboarding, setLocalImportMode } = useCoordinatorStore.getState();
  const [location, setLocation] = useState('');
  const [shelf, setShelf] = useState<ShelfSettings>();
  const [hotkeys, setHotkeys] = useState<HotkeyConfig>();
  const [busy, setBusy] = useState(false);
  const [error, setError] = useState('');
  const reduced = useCoordinatorStore((s) => s.surfaceState?.animationsEnabled === false) || isSystemMotionReduced();
  useEffect(() => {
    if (!open) return;
    let active = true;
    setError('');
    const transport = getTransport();
    void Promise.all([
      transport.getSystemDiagnostics().then((info) => { if (active) setLocation(info.dataDir); }),
      transport.getDesktopIntegrationStatus().then((info) => { if (active) setHotkeys(info.hotkeys); }),
      transport.getShelfSettings().then((value) => { if (active) setShelf(value); }),
    ]).catch(() => { if (active) setError('部分设置未能读取，可稍后在设置中查看。'); });
    return () => { active = false; };
  }, [open]);
  const updateShelf = async (enabled: boolean) => {
    if (!shelf || busy) return;
    setBusy(true);
    setError('');
    try { setShelf(await getTransport().saveShelfSettings({ ...shelf, enabled })); }
    catch { setError('未能保存悬浮托盘设置，请重试。'); }
    finally { setBusy(false); }
  };
  const library = step === 0;
  return (
    <ModalShell open={open} onClose={completeOnboarding} width="md" closeOnBackdrop={false}
      title={library ? '欢迎使用 Charkle' : '悬浮托盘'}
      footer={<div className="flex w-full gap-2 items-center">
        <Button variant="subtle" onClick={completeOnboarding}>跳过引导</Button>
        <span className="flex-1 text-center text-xs text-[var(--text-secondary)]">{library ? 1 : 2} / 2</span>
        {!library && <Button variant="standard" onClick={() => setOnboardingStep(0)}>上一步</Button>}
        <Button variant="accent" onClick={() => library ? setOnboardingStep(1) : completeOnboarding()}>
          {library ? '下一步' : '开始使用'}
        </Button>
      </div>}>
      <div data-testid="onboarding-studio" className="min-h-[220px] overflow-hidden">
        <AnimatePresence initial={false} mode="popLayout">
          <m.div key={step} initial={{ opacity: 0, x: reduced ? 0 : library ? -8 : 8 }}
            animate={{ opacity: 1, x: 0 }} exit={{ opacity: 0 }}
            transition={{ duration: reduced ? 0.08 : 0.16, ease: WIN_EASE_OUT }} className="space-y-4">
            {library ? <>
              <p>把图片、视频和网页放进素材库，随时预览、整理和制作情绪板。</p>
              <div className="rounded-[var(--win-radius-card)] bg-[var(--settings-card)] border border-[var(--win-stroke-card)] p-3">
                <h3 className="font-semibold mb-1">素材库位置</h3>
                <p className="select-text text-xs text-[var(--text-secondary)] [overflow-wrap:anywhere]">{location}</p>
                <Button variant="subtle" size="sm" onClick={() => openSettingsFromOnboarding('sync')}>查看存储与同步设置</Button>
              </div>
            <div className="px-3.5 py-2.5 flex items-center justify-between gap-3">
              <div className="min-w-0">
                <div className="text-[13px] font-medium text-[var(--text-primary)]">
                  拖入本地文件时
                </div>
                <div className="text-[11.5px] text-[var(--text-secondary)] mt-0.5">
                  移动会在核对文件后将原件放入系统回收站。连接会保留原件，仅在云同步时上传。
                </div>
              </div>
              <SegmentedControl<LocalImportMode>
                value={localImportMode}
                onChange={(mode) => void setLocalImportMode(mode)}
                ariaLabel="拖入本地文件时"
                options={[
                  { value: 'ask', label: '每次询问' },
                  { value: 'copy', label: '复制' },
                  { value: 'move', label: '移动' },
                  { value: 'link', label: '连接' },
                ]}
              />
            </div>
            </> : <>
              <p>在其他应用里看到喜欢的素材，可以把文件或链接拖到屏幕边缘，松手就能收进素材库。</p>
              <div className="rounded-[var(--win-radius-card)] bg-[var(--settings-card)] border border-[var(--win-stroke-card)] p-4 space-y-4">
                <div className="flex items-center justify-between">
                  <span>启用悬浮托盘</span>
                  <SettingsSwitch ariaLabel="启用悬浮托盘" checked={!!shelf?.enabled} disabled={!shelf || busy} onChange={(enabled) => void updateShelf(enabled)} />
                </div>
                <p className="text-[var(--text-secondary)]">{hotkeys?.enabled && hotkeys.toggleShelf
                  ? <>随时按 <kbd>{hotkeys.toggleShelf}</kbd> 唤出托盘，查看最近收纳的素材。</>
                  : '可从窗口标题栏打开托盘。快捷键已暂停。'}</p>
                <Button variant="standard" disabled={!shelf?.enabled} onClick={() => void getTransport().showShelf().catch(() => setError('未能打开悬浮托盘。'))}>预览悬浮托盘</Button>
              </div>
            </>}
          </m.div>
        </AnimatePresence>
        {error && <p role="status" className="text-[var(--settings-warning)]">{error}</p>}
      </div>
    </ModalShell>
  );
}
