import React, { useCallback, useEffect, useRef, useState } from 'react';
import { Dismiss12Regular, Search16Regular } from '@fluentui/react-icons';
import { Tooltip } from '../../design-system';
import { useCoordinatorStore, useLibraryStore } from '../../stores';

export const WorkspaceSearch: React.FC = () => {
  const destination = useCoordinatorStore((state) => state.destination);
  const setDestination = useCoordinatorStore((state) => state.setDestination);
  const requestNonce = useCoordinatorStore((state) => state.searchFocusNonce);
  const setJumpOpen = useCoordinatorStore((state) => state.setJumpOpen);
  const searchQuery = useLibraryStore((state) => state.criteria.searchQuery);
  const setCriteria = useLibraryStore((state) => state.setCriteria);
  const [draft, setDraft] = useState(searchQuery);
  const inputRef = useRef<HTMLInputElement>(null);

  const search = useCallback(
    (query: string) => {
      if (destination.type === 'moodboard' || destination.type === 'moodboardsHome') {
        const library = { type: 'allItems' } as const;
        if (query.trim()) setDestination(library, { preserveSearch: true });
        void setCriteria({ searchQuery: query }, library);
        return;
      }
      void setCriteria({ searchQuery: query }, destination);
    },
    [destination, setCriteria, setDestination],
  );

  useEffect(() => {
    setDraft(searchQuery);
  }, [searchQuery]);

  useEffect(() => {
    if (draft === searchQuery) return;
    const timer = window.setTimeout(() => search(draft), 120);
    return () => window.clearTimeout(timer);
  }, [draft, searchQuery, search]);

  useEffect(() => {
    if (requestNonce === 0) return;
    inputRef.current?.focus();
    inputRef.current?.select();
  }, [requestNonce]);

  const clearSearch = () => {
    setDraft('');
    search('');
  };

  return (
    <div
      data-tauri-drag-region="false"
      className="win-workspace-search h-8 w-[252px] min-w-[132px] max-w-full shrink flex items-center gap-1.5 rounded-[var(--win-radius-search)] pl-2.5 pr-1.5"
    >
      <Search16Regular aria-hidden="true" className="w-3.5 h-3.5 shrink-0 text-[var(--text-secondary)]" />
      <input
        ref={inputRef}
        type="text"
        value={draft}
        onChange={(event) => setDraft(event.target.value)}
        onKeyDown={(event) => {
          if (event.nativeEvent.isComposing || event.keyCode === 229) return;
          if (event.key === 'Enter') {
            event.preventDefault();
            search(draft);
          } else if (event.key === 'Escape') {
            event.preventDefault();
            if (draft) clearSearch();
            else inputRef.current?.blur();
          }
        }}
        placeholder="搜索素材或内容…"
        aria-label="搜索素材"
        aria-keyshortcuts="Control+F"
        className="flex-1 min-w-0 bg-transparent text-[13px] leading-[18px] text-[var(--text-primary)] placeholder:text-[var(--text-secondary)] outline-none"
      />
      {draft ? (
        <button
          type="button"
          aria-label="清空搜索"
          onClick={() => {
            clearSearch();
            inputRef.current?.focus();
          }}
          className="h-5 w-5 inline-flex items-center justify-center rounded-[var(--win-radius-control)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer shrink-0"
        >
          <Dismiss12Regular className="w-3 h-3" />
        </button>
      ) : (
        <Tooltip content="快速跳转与命令面板" shortcut="Ctrl+J" side="bottom">
          <button
            type="button"
            aria-label="打开命令面板"
            onClick={() => setJumpOpen(true)}
            className="charkle-pressable px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--win-subtle-hover)] hover:bg-[var(--win-subtle-active)] text-[10.5px] font-medium charkle-mono text-[var(--text-secondary)] hover:text-[var(--text-primary)] shrink-0 cursor-pointer"
          >
            Ctrl+J
          </button>
        </Tooltip>
      )}
    </div>
  );
};
