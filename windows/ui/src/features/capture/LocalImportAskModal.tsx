import React, { useEffect, useState } from 'react';
import { Button, ModalShell } from '../../design-system';
import { useCoordinatorStore } from '../../stores';

/**
 * Fluent 2 confirmation dialog shown on Main Window local-file imports when
 * `localImportMode === 'ask'` and at least one source file is eligible to move or link.
 * Exact canonical copy from `docs/ORIGINALS_AND_IMPORT_SYNC_SPEC.md` §6.3.
 */
export const LocalImportAskModal: React.FC = () => {
  const prompt = useCoordinatorStore((s) => s.localImportPrompt);
  const resolvePrompt = useCoordinatorStore((s) => s.resolveLocalImportPrompt);
  const [remember, setRemember] = useState(false);

  useEffect(() => {
    if (prompt) {
      setRemember(false);
    }
  }, [prompt]);

  const handleCancel = () => {
    resolvePrompt({ action: 'cancel', remember: false });
  };

  return (
    <ModalShell
      open={Boolean(prompt)}
      onClose={handleCancel}
      title={prompt ? `要如何导入这 ${prompt.count} 项本地素材？` : ''}
      width="sm"
      zIndexBase={130}
      footer={
        <>
          <Button variant="standard" onClick={handleCancel}>
            取消
          </Button>
          <Button
            variant="standard"
            onClick={() => resolvePrompt({ action: 'copy', remember })}
          >
            复制
          </Button>
          <Button
            variant="standard"
            disabled={!prompt?.movableCount}
            onClick={() => resolvePrompt({ action: 'move', remember })}
          >
            移动
          </Button>
          <Button
            variant="accent"
            disabled={!prompt?.linkableCount}
            onClick={() => resolvePrompt({ action: 'link', remember })}
          >
            连接
          </Button>
        </>
      }
    >
      <div className="flex flex-col gap-3">
        <p className="text-[13px] text-[var(--text-secondary)] leading-relaxed charkle-prose">
          移动会在导入并核对一致后把原文件移到系统回收站；连接会将原文件保留在原目录，仅在云同步时上传原件。
        </p>
        <label className="inline-flex items-center gap-2 text-[13px] text-[var(--text-primary)] select-none cursor-pointer w-fit">
          <input
            type="checkbox"
            checked={remember}
            onChange={(e) => setRemember(e.target.checked)}
            className="w-4 h-4 rounded-[4px] accent-[var(--accent)] cursor-pointer"
          />
          <span>记住我的选择</span>
        </label>
      </div>
    </ModalShell>
  );
};
