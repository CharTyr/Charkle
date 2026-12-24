import React, { useEffect, useState } from 'react';
import { Copy16Regular, Warning24Regular } from '@fluentui/react-icons';
import { getTransport, type StartupMode } from './api/transport';
import { Button, CharkleDisclosureGroup } from './design-system';
import { WindowCaptionControls } from './features/chrome/WindowCaptionControls';

export function LibraryRecoveryView({ children }: { children: React.ReactNode }) {
  const [status, setStatus] = useState<StartupMode | null>(null);
  const [busy, setBusy] = useState(false);
  const [message, setMessage] = useState('');
  const transport = getTransport();
  useEffect(() => {
    let disposed = false;
    void transport.getStartupState().then((mode) => {
      if (!disposed) setStatus(mode);
    }).catch((error) => { if (!disposed) setMessage(String(error)); });
    return () => { disposed = true; };
  }, [transport]);
  if (status?.mode === 'ready') return <>{children}</>;
  if (!message && !status && !busy) return null;
  const failure = status?.failure;
  const run = async (action: () => Promise<void>) => {
    setBusy(true);
    setMessage('');
    try { await action(); } catch (err) { setMessage(String(err)); } finally { setBusy(false); }
  };
  return (
    <div className="flex h-screen flex-col bg-[var(--win-workspace-canvas)] text-[var(--text-primary)]">
      <header className="h-10 flex justify-end" data-tauri-drag-region><WindowCaptionControls /></header>
      <main className="flex-1 overflow-auto p-6 flex">
        <section className="m-auto max-w-[520px] w-full bg-[var(--bg-elevated)] border border-[var(--win-stroke-divider)] rounded-[var(--win-radius-dialog)] p-6 space-y-4">
          <Warning24Regular className="text-[var(--settings-warning)]" />
          <h1 className="text-xl font-semibold">无法打开素材库</h1>
          <p>{failure?.summary ?? '无法读取启动状态，请重试。'}</p>
          {failure && <>
            {failure.databasePath && (
              <div className="flex gap-2 items-center bg-[var(--bg-subtle)] rounded-[var(--win-radius-control)] p-2">
                <code className="flex-1 min-w-0 select-text [overflow-wrap:anywhere]">{failure.databasePath}</code>
                <Button variant="subtle" aria-label="复制路径" onClick={() => void run(async () => {
                  await navigator.clipboard.writeText(failure.databasePath);
                  setMessage('已复制素材库路径');
                })}><Copy16Regular /></Button>
              </div>
            )}
            <CharkleDisclosureGroup label="技术详情">
              <p className="select-text [overflow-wrap:anywhere] text-[var(--text-secondary)]">{failure.technicalDetail}</p>
            </CharkleDisclosureGroup>
          </>}
          {message && <p role="status" className="text-[var(--text-secondary)]">{message}</p>}
          <div className="flex gap-2 justify-end">
            <Button variant="subtle" onClick={() => void run(() => transport.quitFromRecovery())}>退出</Button>
            <Button variant="standard" disabled={busy || !failure?.libraryDir} onClick={() => void run(() => transport.openLibraryLocation())}>打开所在位置</Button>
            <Button variant="accent" disabled={busy} onClick={() => void run(async () => {
              setStatus(await transport.retryOpenLibrary());
            })}>{busy ? '请稍候…' : '重试'}</Button>
          </div>
        </section>
      </main>
    </div>
  );
}
