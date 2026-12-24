import { Warning16Regular } from '@fluentui/react-icons';
import { Button, ModalShell, Tooltip } from '../../design-system';
import { useMoodboardStore } from '../../stores/moodboardStore';

export function MoodboardUnsavedIndicator() {
  const error = useMoodboardStore((s) => s.saveError);
  const saving = useMoodboardStore((s) => s.saveStatus === 'saving');
  const retry = useMoodboardStore((s) => s.retrySaveNow);
  if (!error) return null;
  return (
    <Tooltip content={error + '。将自动重试保存。'} side="bottom">
      <div role="status" aria-live="polite" data-testid="moodboard-unsaved-indicator"
        className="flex items-center gap-1 px-1.5 rounded-[var(--win-radius-control)] border border-[var(--warning)] bg-[var(--warning-soft)] text-[var(--settings-warning)] text-xs font-medium">
        <Warning16Regular />{saving ? '正在重试保存…' : '未保存'}
        <Button variant="subtle" size="xs" disabled={saving} onClick={() => void retry()}>重试</Button>
      </div>
    </Tooltip>
  );
}

export function MoodboardUnsavedGuardModal() {
  const open = useMoodboardStore((s) => s.showUnsavedGuard);
  const title = useMoodboardStore((s) => s.activeBoard?.title);
  const error = useMoodboardStore((s) => s.saveError);
  const saving = useMoodboardStore((s) => s.saveStatus === 'saving');
  const { retrySaveNow, discardUnsavedChanges, cancelLeave } = useMoodboardStore.getState();
  return (
    <ModalShell open={open} width="sm" title="当前情绪板尚未保存" closeOnBackdrop={false}
      zIndexBase={220} onClose={cancelLeave} footer={
        <div className="w-full flex gap-2">
          <Button variant="danger" disabled={saving} onClick={discardUnsavedChanges}>放弃修改</Button>
          <div className="flex-1" />
          <Button variant="standard" onClick={cancelLeave}>留在此处</Button>
          <Button variant="accent" disabled={saving} onClick={() => void retrySaveNow()}>{saving ? '正在重试保存…' : '重试保存'}</Button>
        </div>
      }>
      <p>「{title}」的最新修改未能写入素材库。离开后将丢失这些未保存的修改。</p>
      <p className="mt-2 break-words text-xs text-[var(--text-secondary)]">{error}</p>
    </ModalShell>
  );
}
