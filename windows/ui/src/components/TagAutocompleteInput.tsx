import React, { useEffect, useId, useMemo, useRef, useState } from 'react';
import {
  Add16Regular,
  CheckmarkCircle16Regular,
  NumberSymbol16Regular,
  Sparkle16Regular,
} from '@fluentui/react-icons';
import { useLibraryStore } from '../stores';
import type { TagCount } from '../types/domain';
import { findTagMatchHighlight } from '../utils/pinyinSearch';
import {
  commitAutocompleteTags,
  suggestTags,
  tabCompleteTagDraft,
  type TagAutocompleteOption,
} from '../utils/tagAutocomplete';

export interface TagAutocompleteInputProps {
  value: string;
  onChange: (value: string) => void;
  onCommitTags: (tags: string[]) => void;
  /** Override library tag counts (defaults to `useLibraryStore.tagCounts`). */
  libraryTags?: readonly TagCount[];
  /** Asset-specific AI suggested tags to surface and boost in rankings. */
  suggestedAssetTags?: readonly string[];
  /** Tags already applied to the target asset (or every selected asset in batch mode). */
  excludedTags?: readonly string[];
  allowCreateNew?: boolean;
  placeholder?: string;
  ariaLabel?: string;
  autoFocus?: boolean;
  disabled?: boolean;
  /** `'compact'` matches 29px Inspector/Popover inputs; `'standard'` matches 32px modal inputs. */
  density?: 'compact' | 'standard';
  /** Keep focus inside the input after committing tags (ideal for continuous tagging). */
  keepFocusAfterCommit?: boolean;
  className?: string;
  'data-testid'?: string;
}

function renderHighlightedTagName(name: string, activeToken: string): React.ReactNode {
  if (!activeToken) return name;
  const range = findTagMatchHighlight(name, activeToken);
  if (!range || range.end <= range.start) return name;
  return (
    <>
      {name.slice(0, range.start)}
      <span className="font-semibold text-[var(--accent)]">
        {name.slice(range.start, range.end)}
      </span>
      {name.slice(range.end)}
    </>
  );
}

/**
 * Fluent 2 manual tag input with live Chinese, English, full Mandarin Pinyin, and Pinyin initials
 * autocomplete (`AutoSuggestBox` idiom).
 *
 * - Inline-attached elevated suggestion tray (never clipped by scroll containers or modals)
 * - Full IME composition guard (`compositionStart`/`compositionEnd` + `isComposing`/`keyCode 229`)
 * - Keyboard navigation: `ArrowUp`/`ArrowDown` move, `Tab` completes active token, `Enter` commits,
 *   `Escape` dismisses tray without closing parent overlays
 */
export const TagAutocompleteInput: React.FC<TagAutocompleteInputProps> = ({
  value,
  onChange,
  onCommitTags,
  libraryTags: libraryTagsProp,
  suggestedAssetTags = [],
  excludedTags = [],
  allowCreateNew = true,
  placeholder = '添加标签（支持中文、英文、拼音或首字母）…',
  ariaLabel = '添加标签',
  autoFocus = false,
  disabled = false,
  density = 'compact',
  keepFocusAfterCommit = true,
  className = '',
  'data-testid': dataTestId,
}) => {
  const storeTagCounts = useLibraryStore((s) => s.tagCounts);
  const recentTagNames = useLibraryStore((s) => s.recentlyTouchedTags);
  const tagUsageFrequency = useLibraryStore((s) => s.tagUsageFrequency);
  const libraryTags = libraryTagsProp ?? storeTagCounts;

  const containerRef = useRef<HTMLDivElement | null>(null);
  const inputRef = useRef<HTMLInputElement | null>(null);
  const composingRef = useRef(false);
  const listboxId = useId();

  const [focused, setFocused] = useState(false);
  const [trayDismissed, setTrayDismissed] = useState(false);
  const [activeIndex, setActiveIndex] = useState(0);

  const result = useMemo(
    () =>
      suggestTags({
        input: value,
        libraryTags,
        recentTagNames,
        tagUsageFrequency,
        suggestedAssetTags,
        excludedTags,
        allowCreateNew,
      }),
    [
      value,
      libraryTags,
      recentTagNames,
      tagUsageFrequency,
      suggestedAssetTags,
      excludedTags,
      allowCreateNew,
    ],
  );

  // Reset highlight index when active token or option count changes.
  useEffect(() => {
    setActiveIndex(0);
  }, [result.activeToken, result.options.length]);

  // Dismiss tray on outside pointerdown without swallowing the user's click.
  useEffect(() => {
    if (!focused) return;
    const onPointerDown = (e: PointerEvent) => {
      if (containerRef.current && !containerRef.current.contains(e.target as Node)) {
        setFocused(false);
      }
    };
    window.addEventListener('pointerdown', onPointerDown, true);
    return () => window.removeEventListener('pointerdown', onPointerDown, true);
  }, [focused]);

  const showTray =
    focused &&
    !disabled &&
    !trayDismissed &&
    (result.options.length > 0 || result.alreadyAppliedExactMatch !== null);

  const commitOption = (option: TagAutocompleteOption | null) => {
    const tags = commitAutocompleteTags(option, value, libraryTags);
    if (tags.length === 0) return;
    onChange('');
    onCommitTags(tags);
    setActiveIndex(0);
    if (keepFocusAfterCommit) {
      setTrayDismissed(false);
      inputRef.current?.focus();
    } else {
      setFocused(false);
    }
  };

  const handleKeyDown = (e: React.KeyboardEvent<HTMLInputElement>) => {
    if (composingRef.current || e.nativeEvent.isComposing || e.keyCode === 229) {
      return;
    }

    if (e.key === 'ArrowDown') {
      if (result.options.length === 0) return;
      e.preventDefault();
      setTrayDismissed(false);
      setActiveIndex((prev) => (prev + 1) % result.options.length);
      return;
    }

    if (e.key === 'ArrowUp') {
      if (result.options.length === 0) return;
      e.preventDefault();
      setTrayDismissed(false);
      setActiveIndex((prev) => (prev - 1 + result.options.length) % result.options.length);
      return;
    }

    if (e.key === 'Tab') {
      if (showTray && result.options.length > 0) {
        const current = result.options[Math.min(activeIndex, result.options.length - 1)];
        if (current && current.kind === 'existing') {
          e.preventDefault();
          const completed = tabCompleteTagDraft(current, value);
          onChange(completed);
          setActiveIndex(0);
          return;
        }
      }
      return;
    }

    if (e.key === 'Escape') {
      if (showTray) {
        e.preventDefault();
        e.stopPropagation();
        setTrayDismissed(true);
      }
      return;
    }

    if (e.key === 'Enter') {
      e.preventDefault();
      if (showTray && !result.isEmptyQuery && result.options.length > 0) {
        const chosen = result.options[Math.min(activeIndex, result.options.length - 1)] ?? null;
        commitOption(chosen);
      } else {
        commitOption(null);
      }
    }
  };

  const isCompact = density === 'compact';

  return (
    <div ref={containerRef} className={`flex flex-col ${className}`}>
      <div
        className={[
          'win-input-elevation flex items-center gap-1.5 rounded-[var(--win-radius-control)]',
          isCompact
            ? 'px-2 h-[29px] bg-[var(--win-workspace-field)]'
            : 'px-2.5 h-8 bg-[var(--bg-inspector-field)]',
        ].join(' ')}
      >
        <NumberSymbol16Regular className="w-3 h-3 text-[var(--text-tertiary)] shrink-0" />
        <input
          ref={inputRef}
          type="text"
          role="combobox"
          aria-autocomplete="list"
          aria-expanded={showTray}
          aria-controls={showTray ? listboxId : undefined}
          aria-activedescendant={
            showTray && result.options[activeIndex]
              ? `${listboxId}-opt-${activeIndex}`
              : undefined
          }
          aria-label={ariaLabel}
          data-testid={dataTestId}
          value={value}
          disabled={disabled}
          autoFocus={autoFocus}
          onFocus={() => {
            setFocused(true);
            setTrayDismissed(false);
          }}
          onCompositionStart={() => {
            composingRef.current = true;
          }}
          onCompositionEnd={() => {
            composingRef.current = false;
          }}
          onChange={(e) => {
            onChange(e.target.value);
            setTrayDismissed(false);
          }}
          onKeyDown={handleKeyDown}
          placeholder={placeholder}
          className={[
            'flex-1 min-w-0 bg-transparent text-[var(--text-primary)] placeholder:text-[var(--text-tertiary)] outline-none',
            isCompact ? 'text-[11.5px]' : 'text-[12.5px]',
          ].join(' ')}
        />
      </div>

      {showTray && (
        <div
          id={listboxId}
          role="listbox"
          data-testid={dataTestId ? `${dataTestId}-tray` : 'tag-autocomplete-tray'}
          className="mt-1.5 rounded-[var(--win-radius-card)] bg-[var(--bg-elevated)] border border-[var(--win-stroke-card)] shadow-[0_6px_18px_rgba(0,0,0,0.09)] dark:shadow-[0_6px_22px_rgba(0,0,0,0.36)] overflow-hidden"
        >
          {result.isEmptyQuery && result.options.length > 0 && (
            <div className="px-2.5 pt-1.5 pb-0.5 text-[10px] font-semibold tracking-[0.02em] text-[var(--text-tertiary)] select-none">
              最近与常用标签
            </div>
          )}

          {result.alreadyAppliedExactMatch && (
            <div
              data-testid="tag-autocomplete-already-applied"
              className="px-2.5 py-1.5 flex items-center gap-1.5 text-[11px] text-[var(--text-secondary)] border-b border-[var(--win-stroke-divider)] bg-[var(--bg-subtle)]/40"
            >
              <CheckmarkCircle16Regular className="w-3.5 h-3.5 text-[var(--success)] shrink-0" />
              <span className="truncate">已添加 #{result.alreadyAppliedExactMatch}</span>
            </div>
          )}

          {result.options.length > 0 && (
            <div className="p-1 flex flex-col gap-0.5 max-h-[208px] overflow-y-auto charkle-scroll">
              {result.options.map((opt, idx) => {
                const isActive = idx === Math.min(activeIndex, result.options.length - 1);
                return (
                  <button
                    key={opt.id}
                    id={`${listboxId}-opt-${idx}`}
                    type="button"
                    role="option"
                    aria-selected={isActive}
                    data-testid={
                      opt.kind === 'createNew'
                        ? 'tag-autocomplete-create-option'
                        : `tag-autocomplete-option-${opt.name}`
                    }
                    onMouseEnter={() => setActiveIndex(idx)}
                    onMouseDown={(e) => {
                      e.preventDefault();
                    }}
                    onClick={() => commitOption(opt)}
                    className={[
                      'w-full min-h-[28px] px-2 py-1 rounded-[var(--win-radius-control)] flex items-center gap-1.5 text-left text-[11.5px] cursor-pointer transition-colors duration-[83ms] ease-[var(--win-ease-out)]',
                      isActive
                        ? 'bg-[var(--accent-soft)] text-[var(--text-primary)]'
                        : 'text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)]',
                    ].join(' ')}
                  >
                    {opt.kind === 'createNew' ? (
                      <>
                        <Add16Regular className="w-3.5 h-3.5 text-[var(--accent)] shrink-0" />
                        <span className="flex-1 min-w-0 truncate font-medium text-[var(--accent)]">
                          新建标签「{opt.name}」
                        </span>
                      </>
                    ) : (
                      <>
                        <span className="text-[var(--text-tertiary)] shrink-0">#</span>
                        <span className="flex-1 min-w-0 truncate">
                          {renderHighlightedTagName(opt.name, result.activeToken)}
                        </span>
                        {opt.isAISuggested && (
                          <span className="inline-flex items-center gap-0.5 px-1.5 py-[1px] rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[9.5px] font-semibold shrink-0">
                            <Sparkle16Regular className="w-2.5 h-2.5" />
                            <span>AI</span>
                          </span>
                        )}
                        {opt.count > 0 && (
                          <span className="text-[10.5px] text-[var(--text-tertiary)] charkle-tabular shrink-0">
                            {opt.count}
                          </span>
                        )}
                      </>
                    )}
                  </button>
                );
              })}
            </div>
          )}

          {result.options.length > 0 && (
            <div className="px-2.5 py-1 border-t border-[var(--win-stroke-divider)] bg-[var(--bg-subtle)]/30 flex items-center justify-between gap-2 text-[10px] text-[var(--text-tertiary)] select-none">
              <span>↑↓ 选择</span>
              <span>Tab 补全</span>
              <span>Enter 确认</span>
            </div>
          )}
        </div>
      )}
    </div>
  );
};
