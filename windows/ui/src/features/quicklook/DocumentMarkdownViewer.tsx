import React, { useEffect, useMemo, useState } from 'react';
import { Copy16Regular, FolderOpen16Regular } from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import {
  Button,
  copyTextToClipboard,
  openSafeExternalUrl,
  sanitizeMarkdownHtml,
} from '../../design-system';
import { useCoordinatorStore } from '../../stores';
import { documentFormatLabel, type AssetRecord, type QuickLookPreviewMode } from '../../types/domain';

export interface DocumentMarkdownViewerProps {
  asset: AssetRecord;
  previewMode?: QuickLookPreviewMode;
}

export const DocumentMarkdownViewer: React.FC<DocumentMarkdownViewerProps> = ({
  asset,
  previewMode = 'fillLeft',
}) => {
  const pushToast = useCoordinatorStore((s) => s.pushToast);
  const [loadedText, setLoadedText] = useState<string | null | undefined>(undefined);
  const [showRawSource, setShowRawSource] = useState(false);
  const format = documentFormatLabel(asset);
  const excerpt = format === 'RTF' ? '' : asset.richMetadata?.textExcerpt ?? '';
  const rawText = loadedText || excerpt;

  useEffect(() => {
    let cancelled = false;
    setShowRawSource(false);
    setLoadedText(undefined);
    void getTransport()
      .readAssetTextContent(asset.id)
      .then((loaded) => {
        if (!cancelled) setLoadedText(loaded?.trim() ? loaded : null);
      })
      .catch(() => {
        if (!cancelled) setLoadedText(null);
      });
    return () => {
      cancelled = true;
    };
  }, [asset.id, asset.contentHash, asset.isLocalOriginalCached]);

  const isMarkdown =
    Boolean(asset.richMetadata?.isMarkdown) ||
    asset.mimeType === 'text/markdown' ||
    /\.(md|markdown|mdx)$/i.test(asset.fileName);

  const sanitizedHtml = useMemo(() => {
    if (!isMarkdown || !rawText) return '';
    return sanitizeMarkdownHtml(rawText, { allowImages: true });
  }, [isMarkdown, rawText]);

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

  return (
    <div
      data-testid="quicklook-document-viewer"
      onClick={(e) => e.stopPropagation()}
      className={[
        'w-full max-h-full mx-auto rounded-[var(--win-radius-dialog)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-flyout)] shadow-[0_24px_60px_rgba(0,0,0,0.40)] flex flex-col overflow-hidden',
        previewMode === 'cinema' ? 'max-w-[1320px]' : 'max-w-[1080px]',
      ].join(' ')}
    >
      <div className="px-6 py-4 border-b border-[var(--win-stroke-divider)] flex items-center justify-between gap-3 shrink-0">
        <div className="flex items-center gap-2.5 min-w-0">
          {format && (
            <span className="px-2 py-1 rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] text-[11px] font-bold charkle-mono text-[var(--text-primary)] shrink-0">
              {format}
            </span>
          )}
          <span className="text-[16px] font-semibold text-[var(--text-primary)] truncate">
            {asset.title}
          </span>
        </div>

        <div className="flex items-center gap-2 shrink-0">
          {isMarkdown && rawText && (
            <Button
              variant="standard"
              size="xs"
              onClick={() => setShowRawSource((v) => !v)}
            >
              {showRawSource ? '渲染视图' : '查看原文'}
            </Button>
          )}
          {rawText.trim() && (
            <Button
              variant="standard"
              size="xs"
              onClick={() => {
                void copyTextToClipboard(rawText)
                  .then(() => {
                    pushToast({ message: '已复制预览文本', tone: 'success', durationMs: 2200 });
                  })
                  .catch((err) => {
                    pushToast({
                      message: err instanceof Error ? err.message : '无法写入系统剪贴板',
                      tone: 'error',
                    });
                  });
              }}
            >
              <Copy16Regular className="w-3.5 h-3.5" />
              复制预览文本
            </Button>
          )}
        </div>
      </div>

      <div className="flex-1 min-h-0 overflow-y-auto charkle-scroll p-6">
        {!rawText.trim() ? (
          <div className="flex flex-col items-center gap-3 py-4 text-[13px] text-[var(--text-secondary)]">
            <p role="status">{loadedText === undefined ? '正在读取文档…' : '暂无可预览正文'}</p>
            {loadedText === null && (
              <Button
                variant="standard"
                size="sm"
                onClick={() => {
                  void getTransport().revealInExplorer(asset.id).catch(() => {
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
            className="text-[14px] leading-[1.7] text-[var(--text-primary)] select-text space-y-3 [&_h1]:text-[22px] [&_h1]:font-bold [&_h1]:pb-1.5 [&_h1]:border-b [&_h1]:border-[var(--border-hairline)] [&_h2]:text-[17.5px] [&_h2]:font-bold [&_h2]:pb-1 [&_h2]:border-b [&_h2]:border-[var(--border-hairline)] [&_h3]:text-[15px] [&_h3]:font-semibold [&_ul]:list-disc [&_ul]:pl-5 [&_ol]:list-decimal [&_ol]:pl-5 [&_blockquote]:border-l-[3px] [&_blockquote]:border-[var(--accent)]/60 [&_blockquote]:pl-3 [&_blockquote]:text-[var(--text-secondary)] [&_code]:px-1.5 [&_code]:py-0.5 [&_code]:rounded [&_code]:bg-[var(--bg-subtle)] [&_pre]:p-3.5 [&_pre]:rounded-[10px] [&_pre]:bg-[var(--bg-subtle)] [&_pre]:overflow-x-auto [&_pre_code]:bg-transparent [&_pre_code]:p-0 [&_table]:w-full [&_table]:border-collapse [&_th]:text-left [&_th]:px-2.5 [&_th]:py-1.5 [&_th]:bg-[var(--bg-subtle)] [&_th]:border [&_th]:border-[var(--border-hairline)] [&_td]:px-2.5 [&_td]:py-1.5 [&_td]:border [&_td]:border-[var(--border-hairline)] [&_a]:text-[var(--accent)] [&_a]:underline"
            dangerouslySetInnerHTML={{ __html: sanitizedHtml }}
          />
        ) : (
          <pre
            className={[
              'text-[var(--text-primary)] whitespace-pre-wrap break-words select-text',
              showRawSource || /^(XLSX|XLSM|CSV|TSV)$/.test(format)
                ? 'text-[12.5px] leading-[1.6] charkle-mono'
                : 'text-[14px] leading-[1.65]',
            ].join(' ')}
          >
            {rawText}
          </pre>
        )}
      </div>
    </div>
  );
};
