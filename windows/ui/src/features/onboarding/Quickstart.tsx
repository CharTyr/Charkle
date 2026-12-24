import { useEffect, useState } from 'react';
import { AnimatePresence } from 'motion/react';
import { getTransport, isTauriRuntime } from '../../api/transport';
import { Button, EmptyStateVignette, m, WIN_EASE_OUT, isSystemMotionReduced } from '../../design-system';
import { useCoordinatorStore, useLibraryStore } from '../../stores';

// These are the workspace shortcuts handled directly by App, independent of global capture hotkeys.
const hints = {
  preview: '按 空格 快速预览',
  organize: '右键素材可以移到文件夹、加标签',
  jump: '按 Ctrl+J 快速跳转到任何文件夹、标签和情绪板',
};
type Hint = keyof typeof hints;
const key = 'charkle.quickstart.seen.v1';
const all = Object.keys(hints) as Hint[];
function saveSeen(seen: Hint[]) {
  try { localStorage.setItem(key, JSON.stringify(seen)); } catch { /* Session only. */ }
}

export function QuickstartHints() {
  const ready = useLibraryStore((s) => s.bootstrapped && !s.error);
  const total = useLibraryStore((s) => s.allAssets.length);
  const selected = useCoordinatorStore((s) => s.selectedAssetIds.length);
  const preview = useCoordinatorStore((s) => !!s.quickLookAssetId);
  const jump = useCoordinatorStore((s) => s.jumpOpen);
  const blocked = useCoordinatorStore((s) => s.onboardingOpen || s.settingsOpen || s.resumeOnboardingOnSettingsClose || s.destination.type === 'moodboard');
  const [seen, setSeen] = useState<Hint[] | null>(null);
  const reduced = useCoordinatorStore((s) => s.surfaceState?.animationsEnabled === false) || isSystemMotionReduced();
  useEffect(() => {
    if (!ready || seen !== null || !isTauriRuntime()) return;
    const coord = useCoordinatorStore.getState();
    let stored: unknown;
    try { stored = JSON.parse(localStorage.getItem(key) || 'null'); } catch { stored = null; }
    const legacy = coord.onboardingDone || total > 0;
    const initial = Array.isArray(stored) ? all.filter((id) => stored.includes(id)) : legacy ? all : [];
    saveSeen(initial);
    setSeen(initial);
    if (!coord.onboardingDone && total === 0 && !coord.onboardingOpen) coord.openOnboarding();
    if (!coord.onboardingDone && total > 0 && !coord.onboardingOpen) coord.completeOnboarding();
  }, [ready, total, seen]);
  const dismiss = (id: Hint) => setSeen((current) => {
    if (!current || current.includes(id)) return current;
    const updated = [...current, id];
    saveSeen(updated);
    return updated;
  });
  useEffect(() => {
    if (!seen || seen.length === all.length) return;
    if (preview) dismiss('preview');
    if (jump) dismiss('jump');
    const organized = (event: MouseEvent) => {
      if (event.target instanceof Element && event.target.closest('[data-asset-id]')) dismiss('organize');
    };
    document.addEventListener('contextmenu', organized, true);
    return () => document.removeEventListener('contextmenu', organized, true);
  }, [preview, jump, seen]);
  const [active, setActive] = useState<Hint | null>(null);
  useEffect(() => {
    if (!seen || blocked || preview || jump || total === 0) { setActive(null); return; }
    if (active && !seen.includes(active)) return;
    if (selected === 1 && !seen.includes('preview')) setActive('preview');
    else if (!seen.includes('organize')) setActive('organize');
    else if (total >= 20 && !seen.includes('jump')) setActive('jump');
    else setActive(null);
  }, [seen, selected, total, blocked, preview, jump, active]);
  useEffect(() => {
    if (!active) return;
    const timer = window.setTimeout(() => dismiss(active), 5500);
    return () => window.clearTimeout(timer);
  }, [active]);
  return <AnimatePresence mode="wait">{active && (
    <m.div key={active} role="status" className="fixed bottom-12 inset-x-0 z-40 mx-auto w-fit flex items-center gap-2 px-3 py-1 rounded-[var(--win-radius-card)] border border-[var(--win-stroke-card)] bg-[var(--bg-elevated)] text-xs text-[var(--text-primary)] shadow-md"
      initial={{ opacity: 0, y: reduced ? 0 : 5 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0 }} transition={{ duration: reduced ? 0.08 : 0.16, ease: WIN_EASE_OUT }}>
      {hints[active]}<Button variant="subtle" size="xs" onClick={() => dismiss(active)}>知道了</Button>
    </m.div>
  )}</AnimatePresence>;
}

export function EmptyLibraryGuide({ visible, top, collect }: { visible: boolean; top: number; collect: () => Promise<void> }) {
  const reduced = useCoordinatorStore((s) => s.surfaceState?.animationsEnabled === false) || isSystemMotionReduced();
  const run = (action: () => Promise<unknown>) => void action().catch((err) => {
    useCoordinatorStore.getState().pushToast({ tone: 'error', message: err?.message ?? '操作失败，请重试。' });
  });
  const choose = async () => {
    const paths = await getTransport().pickFilesDialog();
    if (paths.length) await useLibraryStore.getState().importLocalFilesWithMode(paths, { destination: { type: 'allItems' } });
  };
  return <AnimatePresence>{visible && (
    <m.section style={{ top }} className="absolute inset-x-0 bottom-0 overflow-auto flex p-5 text-center pointer-events-none"
      initial={{ opacity: 0, y: reduced ? 0 : 6 }} animate={{ opacity: 1, y: 0 }} exit={{ opacity: 0 }} transition={{ duration: reduced ? 0.08 : 0.16, ease: WIN_EASE_OUT }}>
      <div className="m-auto flex flex-col items-center gap-3 pointer-events-auto">
        <EmptyStateVignette kind="emptyLibrary" />
        <h2 className="text-lg font-semibold text-[var(--text-primary)]">拖入你的第一件素材</h2>
        <p className="text-[var(--text-secondary)]">收藏图片、视频、文档和网页，按文件夹和标签整理，随时找回。</p>
        <div className="flex justify-center gap-2 flex-wrap">
          <Button variant="accent" onClick={() => run(choose)}>选择文件</Button>
          <Button variant="standard" onClick={() => run(collect)}>采集剪贴板</Button>
          <Button variant="standard" onClick={() => run(() => getTransport().showShelf())}>悬浮托盘</Button>
          <Button variant="standard" onClick={() => run(() => getTransport().revealBundledBrowserExtension())}>浏览器扩展</Button>
        </div>
        <div className="flex flex-wrap items-center justify-center gap-x-4 gap-y-1 text-xs text-[var(--text-secondary)]">
          <span>空格预览</span>
          <span>Ctrl+J 快速跳转</span>
          <span>多选生成情绪板</span>
        </div>
      </div>
    </m.section>
  )}</AnimatePresence>;
}
