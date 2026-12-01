import React, { useEffect, useMemo, useRef, useState } from 'react';
import {
  Add16Regular,
  ArrowDownload16Regular,
  ArrowReset20Regular,
  ArrowSort16Regular,
  ChevronDown12Regular,
  Dismiss16Regular,
  Grid16Regular,
  Star16Filled,
  Star16Regular,
  Subtract16Regular,
  TextBulletList16Regular,
} from '@fluentui/react-icons';
import { useMotionValue, type MotionValue } from 'motion/react';
import {
  Button,
  CharkleIcon,
  CharkleSlider,
  CustomSelect,
  FILTER_PRESET_COLORS,
  Popover,
  SegmentedControl,
  Tooltip,
  m,
  useMotionValueEvent,
  useScroll,
  useTransform,
  type SelectOption,
} from '../../design-system';
import { useCoordinatorStore, useLibraryStore } from '../../stores';
import {
  mediaKindLabel,
  type AspectShape,
  type FilterCriteria,
  type GalleryLayoutMode,
  type MediaKind,
  type SortOrder,
} from '../../types/domain';
import { steppedColumnWidth } from './masonryLayout';

const ALL_MEDIA_KINDS: MediaKind[] = [
  'image',
  'animatedImage',
  'video',
  'audio',
  'document',
  'webBookmark',
  'designFile',
  'model3D',
];

const ASPECT_SHAPES: ReadonlyArray<{ value: AspectShape; label: string }> = [
  { value: 'landscape', label: '横图' },
  { value: 'portrait', label: '竖图' },
  { value: 'square', label: '方图' },
  { value: 'ultrawide', label: '超宽' },
];

const SORT_OPTIONS: ReadonlyArray<SelectOption<SortOrder>> = [
  { value: 'newest', label: '最新导入' },
  { value: 'custom', label: '自定义' },
  { value: 'oldest', label: '最早导入' },
  { value: 'nameAsc', label: '名称排序' },
  { value: 'ratingDesc', label: '评分优先' },
  { value: 'fileSizeDesc', label: '文件大小' },
  { value: 'relevance', label: '相关度优先' },
];

const COLLAPSE_DISTANCE_PX = 48;

function toleranceLabel(val: number): string {
  if (val <= 18) return '精确';
  if (val <= 34) return '适中';
  return '宽松';
}

function countVisualFiltersOnly(criteria: FilterCriteria): number {
  let count = 0;
  if (criteria.kinds.length > 0) count += 1;
  if (criteria.selectedColorHex) count += 1;
  if (criteria.shape) count += 1;
  if (criteria.minRating > 0) count += 1;
  if (criteria.tags.length > 0) count += 1;
  if (criteria.onlyPinnedOffline) count += 1;
  return count;
}

const ScrollProgressBinder: React.FC<{
  container: HTMLDivElement;
  scrollProgress: MotionValue<number>;
}> = ({ container, scrollProgress }) => {
  const containerRef = useRef<HTMLDivElement>(container);
  containerRef.current = container;
  const { scrollY } = useScroll({ container: containerRef });

  useMotionValueEvent(scrollY, 'change', (latest) => {
    const next = Math.max(0, Math.min(1, latest / COLLAPSE_DISTANCE_PX));
    scrollProgress.set(next);
  });

  useEffect(() => {
    const sync = () => {
      const next = Math.max(0, Math.min(1, container.scrollTop / COLLAPSE_DISTANCE_PX));
      scrollProgress.set(next);
    };
    sync();
    container.addEventListener('scroll', sync, { passive: true });
    return () => {
      container.removeEventListener('scroll', sync);
      scrollProgress.set(0);
    };
  }, [container, scrollProgress]);

  return null;
};

export interface TopFilterCapsuleProps {
  /** Measured gallery viewport width for exact 1-column / 1-stop +/- zoom stepping. */
  galleryViewportWidth?: number;
  /** Section heading displayed on the left side of the collapsible Fluent 2 gallery header. */
  sectionTitle?: string;
  /** Live vertical scroll container driving zero-rerender scroll-linked sticky collapse (0px -> 48px). */
  scrollContainer?: HTMLDivElement | null;
}

/**
 * Windows 11 Fluent 2 Collapsible Sticky Gallery Header (`fluent2-design-system.md` §3.2 & §6.2):
 * - Expanded (`scrollTop = 0`): large section heading and aligned Fluent filter, sort and view controls.
 * - Scrolled (`0px -> 48px`): zero-rerender `useScroll` + `useTransform` glides out display heading,
 *   fades in compact sticky title, and reveals `.win-acrylic-header` + 1px bottom divider.
 * - Expandable Visual Filter card (`data-testid="visual-filter-bar"`) with 4px/8px Fluent geometry.
 */
export const TopFilterCapsule: React.FC<TopFilterCapsuleProps> = ({
  galleryViewportWidth = 960,
  sectionTitle,
  scrollContainer = null,
}) => {
  const destination = useCoordinatorStore((s) => s.destination);
  const layoutMode = useCoordinatorStore((s) => s.layoutMode);
  const setLayoutMode = useCoordinatorStore((s) => s.setLayoutMode);
  const compactListColumns = useCoordinatorStore((s) => s.compactListColumns);
  const setCompactListColumns = useCoordinatorStore((s) => s.setCompactListColumns);
  const cardScale = useCoordinatorStore((s) => s.cardScale);
  const setCardScale = useCoordinatorStore((s) => s.setCardScale);
  const customCardFrameCount = useCoordinatorStore(
    (s) => Object.keys(s.assetCardFrameOverrides).length,
  );
  const resetAllAssetCardFrameOverrides = useCoordinatorStore(
    (s) => s.resetAllAssetCardFrameOverrides,
  );
  const pushToast = useCoordinatorStore((s) => s.pushToast);
  const filterOpen = useCoordinatorStore((s) => s.visualFilterBarOpen);
  const toggleFilterOpen = useCoordinatorStore((s) => s.toggleVisualFilterBar);

  const [viewMenuOpen, setViewMenuOpen] = useState(false);
  const viewBtnRef = useRef<HTMLButtonElement | null>(null);

  const folders = useLibraryStore((s) => s.folders);
  const smartFolders = useLibraryStore((s) => s.smartFolders);
  const criteria = useLibraryStore((s) => s.criteria);
  const tagCounts = useLibraryStore((s) => s.tagCounts);
  const setCriteria = useLibraryStore((s) => s.setCriteria);
  const clearVisualFilters = useLibraryStore((s) => s.clearVisualFilters);

  const resolvedTitle = useMemo(() => {
    if (sectionTitle) return sectionTitle;
    switch (destination.type) {
      case 'allItems':
        return '全部素材';
      case 'inbox':
        return '收件箱';
      case 'untagged':
        return '未打标签';
      case 'recent':
        return '最近浏览';
      case 'trash':
        return '回收站';
      case 'folder':
        return folders.find((f) => f.id === destination.id)?.name ?? '文件夹';
      case 'smartFolder':
        return smartFolders.find((sf) => sf.id === destination.id)?.name ?? '智能文件夹';
      case 'tag':
        return `#${destination.name}`;
      default:
        return '全部素材';
    }
  }, [sectionTitle, destination, folders, smartFolders]);

  const visualFilterCount = countVisualFiltersOnly(criteria);
  const scrollClientWidth =
    scrollContainer && scrollContainer.clientWidth > 120
      ? Math.floor(scrollContainer.clientWidth)
      : 0;
  const usableWidth = Math.max(
    240,
    (scrollClientWidth > 0 ? scrollClientWidth : galleryViewportWidth) - 32,
  );

  // Zero-rerender scroll progress (0 at top -> 1 at >= 48px scrolled)
  const scrollProgress = useMotionValue(0);
  const acrylicOpacity = useTransform(scrollProgress, [0, 0.25, 1], [0, 0.35, 1]);
  const rowY = useTransform(scrollProgress, [0, 1], [4, 0]);
  const displayOpacity = useTransform(scrollProgress, [0, 0.62], [1, 0]);
  const displayY = useTransform(scrollProgress, [0, 0.62], [0, -12]);
  const compactOpacity = useTransform(scrollProgress, [0.38, 1], [0, 1]);
  const compactY = useTransform(scrollProgress, [0.38, 1], [10, 0]);

  useEffect(() => {
    if (!scrollContainer) {
      scrollProgress.set(0);
    }
  }, [scrollContainer, scrollProgress]);

  const barRef = useRef<HTMLDivElement | null>(null);
  const [measuredWidth, setMeasuredWidth] = useState(0);

  useEffect(() => {
    const el = barRef.current;
    if (!el || typeof ResizeObserver === 'undefined') return;
    const sync = () => {
      const w = Math.round(el.getBoundingClientRect().width);
      if (w > 0) setMeasuredWidth(w);
    };
    sync();
    const ro = new ResizeObserver(sync);
    ro.observe(el);
    return () => ro.disconnect();
  }, []);

  const effectiveWidth = measuredWidth > 0 ? measuredWidth : galleryViewportWidth;

  const toggleKind = (kind: MediaKind) => {
    const next = criteria.kinds.includes(kind)
      ? criteria.kinds.filter((k) => k !== kind)
      : [...criteria.kinds, kind];
    void setCriteria({ kinds: next }, destination);
  };

  const toggleTag = (tag: string) => {
    const next = criteria.tags.includes(tag)
      ? criteria.tags.filter((t) => t !== tag)
      : [...criteria.tags, tag];
    void setCriteria({ tags: next }, destination);
  };

  const handleResetAllCustomCardSizes = () => {
    const snapshot = { ...useCoordinatorStore.getState().assetCardFrameOverrides };
    const count = Object.keys(snapshot).length;
    if (count === 0) return;
    resetAllAssetCardFrameOverrides();
    setViewMenuOpen(false);
    pushToast({
      message: `已恢复 ${count} 项卡片的默认大小`,
      tone: 'info',
      actionLabel: '撤销',
      durationMs: 5500,
      onAction: () => {
        useCoordinatorStore.getState().restoreAssetCardFrameOverrides(snapshot);
      },
    });
  };

  const layoutModes: ReadonlyArray<{
    mode: GalleryLayoutMode;
    icon: string;
    tooltip: string;
    shortcut: string;
    ariaLabel: string;
  }> = [
    {
      mode: 'verticalMasonry',
      icon: 'masonry-vertical',
      tooltip: '纵向瀑布流',
      shortcut: 'Ctrl+1',
      ariaLabel: '纵向瀑布流',
    },
    {
      mode: 'horizontalJustified',
      icon: 'masonry-horizontal',
      tooltip: '横向等高瀑布流',
      shortcut: 'Ctrl+2',
      ariaLabel: '横向等高瀑布流',
    },
    {
      mode: 'galleryFilmstrip',
      icon: 'gallery-filmstrip',
      tooltip: '画廊视图',
      shortcut: 'Ctrl+3',
      ariaLabel: '画廊视图',
    },
    {
      mode: 'ringGallery',
      icon: 'gallery-ring',
      tooltip: '环形画廊',
      shortcut: 'Ctrl+4',
      ariaLabel: '环形画廊',
    },
    {
      mode: 'compactList',
      icon: 'gallery-compact',
      tooltip: '紧凑索引',
      shortcut: 'Ctrl+5',
      ariaLabel: '紧凑索引',
    },
  ];

  // Progressive responsive widths so 251px ultra-narrow -> 800px -> 2560px wide never overflows or clips
  const supportsDensity =
    layoutMode === 'verticalMasonry' || layoutMode === 'horizontalJustified';
  const activeLayoutMeta =
    layoutModes.find((item) => item.mode === layoutMode) ?? layoutModes[0];
  const showHeading = effectiveWidth <= 0 || effectiveWidth >= 420;
  const isTightHeader = !showHeading;
  const showSortInRow = effectiveWidth <= 0 || effectiveWidth >= 320;
  const compactSort = effectiveWidth > 0 && effectiveWidth < 400;
  const showFilterLabel = effectiveWidth <= 0 || effectiveWidth >= 460;
  const showViewLabel = effectiveWidth <= 0 || effectiveWidth >= 460;

  const scrollBinderKey = useMemo(() => {
    const destId =
      'id' in destination ? destination.id : 'name' in destination ? destination.name : '';
    return `${layoutMode}:${destination.type}:${destId}`;
  }, [layoutMode, destination]);

  return (
    <div ref={barRef} className="pointer-events-none flex flex-col">
      {scrollContainer && (
        <ScrollProgressBinder
          key={scrollBinderKey}
          container={scrollContainer}
          scrollProgress={scrollProgress}
        />
      )}

      {/* Primary Collapsible Sticky Gallery Header (Expanded 56px -> Sticky Acrylic 48px) */}
      <header
        data-testid="gallery-sticky-header"
        className="pointer-events-auto relative h-[56px] w-full shrink-0 select-none overflow-hidden"
      >
        {/* Scroll-revealed Acrylic backdrop + 1px bottom divider (opacity 0 -> 1 over 0..48px) */}
        <m.div
          aria-hidden="true"
          data-testid="gallery-header-acrylic"
          style={{ opacity: acrylicOpacity }}
          className="win-acrylic-header pointer-events-none absolute inset-x-0 top-0 h-[48px]"
        />

        {/* Symmetrically aligned header row (px-4 aligns flush with gallery card edges) */}
        <m.div
          style={{ y: rowY }}
          className={[
            'relative z-[1] h-[48px] flex items-center min-w-0',
            isTightHeader ? 'px-2.5 justify-between gap-1.5' : 'px-4 justify-between gap-3',
          ].join(' ')}
        >
          {/* Left: Morphing Section Heading */}
          {showHeading ? (
            <div className="relative flex-1 min-w-0 h-full flex items-center overflow-hidden">
              <m.div
                style={{ opacity: displayOpacity, y: displayY }}
                className="flex items-baseline min-w-0 max-w-full"
              >
                <h1 className="win-display-title text-[28px] whitespace-nowrap text-[var(--text-primary)] truncate">
                  {resolvedTitle}
                </h1>
              </m.div>

              <m.div
                aria-hidden="true"
                style={{ opacity: compactOpacity, y: compactY }}
                className="pointer-events-none absolute inset-y-0 left-0 right-0 flex items-center gap-2 min-w-0"
              >
                <span className="text-[14px] font-semibold leading-[20px] whitespace-nowrap text-[var(--text-primary)] truncate">
                  {resolvedTitle}
                </span>
              </m.div>
            </div>
          ) : (
            <h1 className="sr-only">{resolvedTitle}</h1>
          )}

          {/* Right: Crisp 32px-tall Aligned Fluent 2 Control Strip */}
          <div
            className={[
              'flex items-center shrink-0 flex-nowrap min-w-0',
              isTightHeader ? 'gap-1 w-full justify-between' : 'gap-1.5',
            ].join(' ')}
          >
            {/* 1. Visual Filter Toggle Button */}
            <Tooltip content="视觉与色彩筛选" shortcut="Ctrl+Shift+S">
              <Button
                variant="standard"
                size={showFilterLabel ? 'sm' : 'icon'}
                active={filterOpen || visualFilterCount > 0}
                aria-expanded={filterOpen}
                aria-label="筛选"
                onClick={toggleFilterOpen}
                className="relative shrink-0"
              >
                <CharkleIcon
                  name="filter"
                  style="duotone"
                  size={16}
                  isActive={filterOpen || visualFilterCount > 0}
                />
                {showFilterLabel && <span>筛选</span>}
                {visualFilterCount > 0 && (
                  <span
                    aria-label={`已启用 ${visualFilterCount} 项筛选`}
                    className={
                      showFilterLabel
                        ? 'inline-flex items-center justify-center min-w-[16px] h-4 px-1 rounded-full bg-[var(--accent)] text-[var(--accent-text)] text-[10px] font-semibold charkle-tabular shrink-0'
                        : 'absolute top-1 right-1 h-1.5 w-1.5 rounded-full bg-[var(--accent)]'
                    }
                  >
                    {showFilterLabel ? visualFilterCount : null}
                  </span>
                )}
              </Button>
            </Tooltip>

            {/* 2. Sort ComboBox (folds into filter panel below 340px to prevent clipping) */}
            {showSortInRow && (
              <div className="shrink-0">
                <CustomSelect<SortOrder>
                  value={criteria.sortBy}
                  options={SORT_OPTIONS}
                  onChange={(sortBy) => void setCriteria({ sortBy }, destination)}
                  ariaLabel="排序方式"
                  size="sm"
                  hideChevron={compactSort}
                  leadingIcon={
                    compactSort ? undefined : (
                      <ArrowSort16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)] shrink-0" />
                    )
                  }
                  className={compactSort ? 'px-2 max-w-[82px] text-[12px]' : undefined}
                />
              </div>
            )}

            {/* 3. Consolidated "视图 ▾" Popover (5-Mode Layout Switcher + Density / Compact Columns) */}
            <Tooltip content="切换布局模式与卡片密度" shortcut="Ctrl+1~5">
              <Button
                ref={viewBtnRef}
                variant="standard"
                size={showViewLabel ? 'sm' : 'icon'}
                active={viewMenuOpen}
                aria-expanded={viewMenuOpen}
                aria-label="视图"
                data-testid="gallery-view-menu-btn"
                onClick={() => setViewMenuOpen((v) => !v)}
                className="shrink-0"
              >
                <CharkleIcon
                  name={activeLayoutMeta.icon}
                  style="duotone"
                  size={16}
                  isActive={viewMenuOpen}
                />
                {showViewLabel && <span>视图</span>}
                {showViewLabel && (
                  <ChevronDown12Regular className="w-3 h-3 text-[var(--text-tertiary)] shrink-0" />
                )}
              </Button>
            </Tooltip>
          </div>
        </m.div>
      </header>

      <Popover
        open={viewMenuOpen}
        onOpenChange={setViewMenuOpen}
        anchorEl={viewBtnRef.current}
        placement="bottom-end"
        className="w-[272px] p-3"
      >
        <div className="flex flex-col gap-3">
          <div className="flex flex-col gap-1.5">
            <div className="flex items-center justify-between gap-2">
              <span className="text-[11px] font-semibold text-[var(--text-secondary)]">
                布局模式
              </span>
              <span className="text-[11px] text-[var(--text-tertiary)]">
                {activeLayoutMeta.ariaLabel}
              </span>
            </div>
            <SegmentedControl<GalleryLayoutMode>
              value={layoutMode}
              onChange={setLayoutMode}
              size="xs"
              ariaLabel="画廊布局模式"
              layoutId="win-gallery-layout-mode"
              className="w-full grid grid-cols-5 h-8"
              options={layoutModes.map((item) => ({
                value: item.mode,
                label: '',
                tooltip: item.tooltip,
                shortcut: item.shortcut,
                ariaLabel: item.ariaLabel,
                icon: (
                  <>
                    <CharkleIcon
                      name={item.icon}
                      style="duotone"
                      size={16}
                      isActive={layoutMode === item.mode}
                    />
                    <span className="sr-only">{item.ariaLabel}</span>
                  </>
                ),
              }))}
            />
          </div>

          {layoutMode === 'compactList' && (
            <>
              <div className="h-px bg-[var(--win-stroke-divider)]" />
              <div className="flex flex-col gap-1.5">
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[11px] font-semibold text-[var(--text-secondary)]">
                    索引排布
                  </span>
                  <span className="text-[11px] text-[var(--text-tertiary)]">
                    {compactListColumns === 1 ? '单列列表' : '双列卡片'}
                  </span>
                </div>
                <SegmentedControl<'1' | '2'>
                  value={String(compactListColumns) as '1' | '2'}
                  onChange={(val) => setCompactListColumns(val === '1' ? 1 : 2)}
                  size="xs"
                  ariaLabel="紧凑索引排布列数"
                  layoutId="win-view-popover-compact-cols"
                  className="w-full grid grid-cols-2 h-8"
                  options={[
                    {
                      value: '1',
                      label: '单列列表',
                      icon: <TextBulletList16Regular className="w-3.5 h-3.5" />,
                    },
                    {
                      value: '2',
                      label: '双列卡片',
                      icon: <Grid16Regular className="w-3.5 h-3.5" />,
                    },
                  ]}
                />
              </div>
            </>
          )}

          {supportsDensity && (
            <>
              <div className="h-px bg-[var(--win-stroke-divider)]" />
              <div className="flex flex-col gap-1.5">
                <div className="flex items-center justify-between gap-2">
                  <span className="text-[11px] font-semibold text-[var(--text-secondary)]">
                    卡片大小
                  </span>
                  <span className="text-[10.5px] charkle-mono text-[var(--text-tertiary)]">
                    Ctrl + 滚轮
                  </span>
                </div>
                <div className="flex items-center gap-1.5">
                  <button
                    type="button"
                    aria-label="缩小卡片"
                    onClick={() =>
                      setCardScale(steppedColumnWidth(cardScale, -1, layoutMode, usableWidth, 12))
                    }
                    className="charkle-pressable h-6 w-6 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] cursor-pointer shrink-0"
                  >
                    <Subtract16Regular className="w-3.5 h-3.5" />
                  </button>
                  <CharkleSlider
                    min={130}
                    max={420}
                    step={1}
                    value={cardScale}
                    onChange={(val) => setCardScale(val)}
                    ariaLabel="卡片缩放尺寸"
                    variant="standard"
                    size="sm"
                    className="flex-1 min-w-0"
                  />
                  <button
                    type="button"
                    aria-label="放大卡片"
                    onClick={() =>
                      setCardScale(steppedColumnWidth(cardScale, 1, layoutMode, usableWidth, 12))
                    }
                    className="charkle-pressable h-6 w-6 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] cursor-pointer shrink-0"
                  >
                    <Add16Regular className="w-3.5 h-3.5" />
                  </button>
                </div>
              </div>
            </>
          )}

          <div className="h-px bg-[var(--win-stroke-divider)]" />
          <Tooltip
            content={
              customCardFrameCount > 0
                ? `将已自定义大小的 ${customCardFrameCount} 张卡片恢复为默认大小`
                : '当前没有自定义大小的卡片'
            }
            side="left"
          >
            <button
              type="button"
              data-testid="view-reset-all-card-sizes"
              disabled={customCardFrameCount === 0}
              onClick={handleResetAllCustomCardSizes}
              className="charkle-pressable w-full min-h-[32px] px-2 py-1.5 rounded-[var(--win-radius-control)] flex items-center justify-between gap-2 text-left text-[12.5px] leading-[18px] text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] disabled:opacity-45 disabled:cursor-not-allowed disabled:hover:bg-transparent transition-colors duration-[83ms] ease-[var(--win-ease-out)] cursor-pointer focus-visible:outline-2 focus-visible:outline-[var(--accent)]"
            >
            <span className="inline-flex items-center gap-2 min-w-0">
              <ArrowReset20Regular className="w-3.5 h-3.5 text-[var(--text-secondary)] shrink-0" />
              <span className="truncate">恢复所有卡片自定义大小</span>
            </span>
            {customCardFrameCount > 0 && (
              <span
                data-testid="view-custom-card-size-count"
                className="inline-flex items-center justify-center min-w-[18px] h-[18px] px-1.5 rounded-full bg-[var(--accent-soft)] text-[var(--accent)] text-[10.5px] font-semibold charkle-tabular shrink-0"
              >
                {customCardFrameCount}
              </span>
            )}
          </button>
          </Tooltip>
        </div>
      </Popover>

      {/* Expandable Fluent 2 Visual Filter Card (matching Sticky Header Acrylic glass) */}
      {filterOpen && (
        <div className="pointer-events-none px-4 pb-2">
          <div
            data-testid="visual-filter-bar"
            className="pointer-events-auto charkle-reveal-top win-acrylic-bar rounded-[var(--win-radius-card)] px-3.5 py-2.5 flex flex-col gap-2.5"
          >
            {!showSortInRow && (
              <div className="flex items-center gap-2 flex-wrap">
                <span className="text-[11.5px] font-semibold text-[var(--text-secondary)] w-7 shrink-0">
                  排序
                </span>
                <CustomSelect<SortOrder>
                  value={criteria.sortBy}
                  options={SORT_OPTIONS}
                  onChange={(sortBy) => void setCriteria({ sortBy }, destination)}
                  ariaLabel="排序方式"
                  size="xs"
                  leadingIcon={
                    <ArrowSort16Regular className="w-3.5 h-3.5 text-[var(--text-secondary)] shrink-0" />
                  }
                />
              </div>
            )}
            {/* Row 1: MediaKind Chips + Aspect Shape + Clear */}
            <div className="flex items-center gap-2 flex-wrap">
              <span className="text-[11.5px] font-semibold text-[var(--text-secondary)] w-7 shrink-0">
                媒体
              </span>
              <div className="flex items-center gap-1 flex-wrap flex-1 min-w-0">
                {ALL_MEDIA_KINDS.map((kind) => {
                  const active = criteria.kinds.includes(kind);
                  return (
                    <button
                      key={kind}
                      type="button"
                      onClick={() => toggleKind(kind)}
                      className={[
                        'charkle-pressable h-[26px] px-2.5 text-[12px] leading-[16px] rounded-[var(--win-radius-control)] cursor-pointer',
                        'focus-visible:outline-2 focus-visible:outline-[var(--accent)]',
                        active
                          ? 'bg-[var(--accent)] text-[var(--accent-text)] font-medium'
                          : 'bg-[var(--win-subtle-hover)] text-[var(--text-primary)] hover:bg-[var(--win-subtle-active)]',
                      ].join(' ')}
                    >
                      {mediaKindLabel(kind)}
                    </button>
                  );
                })}
              </div>

              <div className="flex items-center gap-1 shrink-0">
                {ASPECT_SHAPES.map((item) => {
                  const active = criteria.shape === item.value;
                  return (
                    <button
                      key={item.value}
                      type="button"
                      onClick={() =>
                        void setCriteria({ shape: active ? null : item.value }, destination)
                      }
                      className={[
                        'charkle-pressable h-[26px] px-2 text-[12px] leading-[16px] rounded-[var(--win-radius-control)] cursor-pointer',
                        'focus-visible:outline-2 focus-visible:outline-[var(--accent)]',
                        active
                          ? 'bg-[var(--accent)] text-[var(--accent-text)] font-medium'
                          : 'bg-[var(--win-subtle-hover)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-active)]',
                      ].join(' ')}
                    >
                      {item.label}
                    </button>
                  );
                })}
              </div>

              {visualFilterCount > 0 && (
                <button
                  type="button"
                  onClick={() => void clearVisualFilters(destination)}
                  className="text-[12px] font-medium text-[var(--accent)] hover:underline cursor-pointer shrink-0"
                >
                  清除筛选
                </button>
              )}
            </div>

            {/* Row 2: Color Swatches + Custom Color Picker + Tolerance + Rating + Kept Locally */}
            <div className="flex items-center gap-3 flex-wrap">
              <div className="flex items-center gap-1.5 flex-wrap">
                <span className="text-[11.5px] font-semibold text-[var(--text-secondary)] w-7 shrink-0">
                  色彩
                </span>
                {FILTER_PRESET_COLORS.map((hex) => {
                  const selected = criteria.selectedColorHex?.toUpperCase() === hex.toUpperCase();
                  return (
                    <Tooltip key={hex} content={`按主色调筛选 ${hex}`} side="bottom">
                      <button
                        type="button"
                        aria-label={`按颜色 ${hex} 筛选`}
                        onClick={() =>
                          void setCriteria(
                            { selectedColorHex: selected ? null : hex },
                            destination,
                          )
                        }
                        className={[
                          'charkle-pressable h-[18px] w-[18px] rounded-full border border-black/18 dark:border-white/20 cursor-pointer',
                          selected ? 'ring-2 ring-offset-1 ring-[var(--accent)]' : '',
                        ].join(' ')}
                        style={{ backgroundColor: hex }}
                      />
                    </Tooltip>
                  );
                })}

                <Tooltip content="自定义颜色筛选" side="bottom">
                  <label
                    className="relative h-[19px] w-[19px] rounded-full overflow-hidden border border-[var(--border-strong)] cursor-pointer ml-0.5 inline-flex items-center justify-center"
                    style={{
                      background:
                        'conic-gradient(#EF4444, #F59E0B, #10B981, #3B82F6, #EC4899, #EF4444)',
                    }}
                  >
                    <input
                      type="color"
                      aria-label="自定义筛选颜色"
                      value={criteria.selectedColorHex ?? '#3D5A80'}
                      onChange={(e) =>
                        void setCriteria(
                          { selectedColorHex: e.target.value.toUpperCase() },
                          destination,
                        )
                      }
                      className="opacity-0 absolute inset-0 cursor-pointer"
                    />
                  </label>
                </Tooltip>

                {criteria.selectedColorHex && (
                  <div className="flex items-center gap-1.5 ml-1">
                    <span className="text-[11px] text-[var(--text-secondary)]">精确</span>
                    <Tooltip content="色彩匹配容差" side="bottom">
                      <CharkleSlider
                        min={10}
                        max={55}
                        step={1}
                        value={criteria.colorTolerance}
                        onChange={(val) => void setCriteria({ colorTolerance: val }, destination)}
                        ariaLabel="色彩匹配范围"
                        variant="standard"
                        size="sm"
                        className="w-[82px]"
                      />
                    </Tooltip>
                    <span className="text-[11px] text-[var(--text-secondary)]">宽松</span>
                    <span className="px-1.5 py-0.5 rounded-[var(--win-radius-control)] bg-[var(--accent-soft)] text-[var(--accent)] text-[10.5px] font-medium">
                      {toleranceLabel(criteria.colorTolerance)}
                    </span>
                    <button
                      type="button"
                      aria-label="清除颜色筛选"
                      onClick={() => void setCriteria({ selectedColorHex: null }, destination)}
                      className="h-5 w-5 rounded-[var(--win-radius-control)] inline-flex items-center justify-center text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
                    >
                      <Dismiss16Regular className="w-3 h-3" />
                    </button>
                  </div>
                )}
              </div>

              <div className="h-4 w-px bg-[var(--win-stroke-divider)] hidden sm:block" />

              {/* Minimum Rating Stars (#E5B243 gold) */}
              <div className="flex items-center gap-0.5">
                <span className="text-[11.5px] font-semibold text-[var(--text-secondary)] mr-1">
                  评分
                </span>
                {[1, 2, 3, 4, 5].map((star) => {
                  const filled = star <= criteria.minRating;
                  return (
                    <button
                      key={star}
                      type="button"
                      aria-label={`最低 ${star} 星`}
                      onClick={() =>
                        void setCriteria(
                          { minRating: criteria.minRating === star ? 0 : star },
                          destination,
                        )
                      }
                      className={[
                        'charkle-pressable h-6 w-6 rounded-[var(--win-radius-control)] inline-flex items-center justify-center hover:bg-[var(--win-subtle-hover)] cursor-pointer',
                        filled
                          ? 'text-[#E5B243] charkle-micro-pop'
                          : 'text-[var(--text-tertiary)]/65',
                      ].join(' ')}
                    >
                      {filled ? (
                        <Star16Filled className="w-3.5 h-3.5" />
                      ) : (
                        <Star16Regular className="w-3.5 h-3.5" />
                      )}
                    </button>
                  );
                })}
              </div>

              <div className="h-4 w-px bg-[var(--win-stroke-divider)] hidden sm:block" />

              {/* Kept Locally Filter Toggle */}
              <button
                type="button"
                aria-pressed={criteria.onlyPinnedOffline}
                onClick={() =>
                  void setCriteria({ onlyPinnedOffline: !criteria.onlyPinnedOffline }, destination)
                }
                className={[
                  'charkle-pressable h-[26px] px-2.5 rounded-[var(--win-radius-control)] inline-flex items-center gap-1.5 text-[12px] font-medium cursor-pointer',
                  criteria.onlyPinnedOffline
                    ? 'bg-[var(--accent-soft)] text-[var(--accent)]'
                    : 'bg-[var(--win-subtle-hover)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-active)]',
                ].join(' ')}
              >
                <ArrowDownload16Regular className="w-3.5 h-3.5" />
                <span>已保留在本地</span>
              </button>
            </div>

            {/* Optional Top Tags Row */}
            {tagCounts.length > 0 && (
              <div className="flex items-center gap-1.5 flex-wrap">
                <span className="text-[11.5px] font-semibold text-[var(--text-secondary)] w-7 shrink-0">
                  标签
                </span>
                {tagCounts.slice(0, 12).map((t) => {
                  const active = criteria.tags.includes(t.name);
                  return (
                    <button
                      key={t.name}
                      type="button"
                      onClick={() => toggleTag(t.name)}
                      className={[
                        'charkle-pressable h-6 px-2 rounded-[var(--win-radius-control)] text-[11.5px] cursor-pointer',
                        active
                          ? 'bg-[var(--accent)] text-[var(--accent-text)] font-medium'
                          : 'bg-[var(--win-subtle-hover)] text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-active)]',
                      ].join(' ')}
                    >
                      #{t.name}
                    </button>
                  );
                })}
              </div>
            )}
          </div>
        </div>
      )}

      {/* Compact Active Visual Filter Chips when filter card is collapsed */}
      {!filterOpen && visualFilterCount > 0 && (
        <div className="pointer-events-none px-4 pb-2 flex items-center gap-1.5 flex-wrap">
          {criteria.kinds.map((kind) => (
            <button
              key={kind}
              type="button"
              onClick={() => toggleKind(kind)}
              className="pointer-events-auto charkle-pressable win-acrylic-bar inline-flex items-center gap-1 h-[26px] px-2.5 rounded-[var(--win-radius-control)] text-[var(--accent)] text-[12px] font-medium cursor-pointer"
            >
              <span>{mediaKindLabel(kind)}</span>
              <Dismiss16Regular className="w-3 h-3" />
            </button>
          ))}

          {criteria.selectedColorHex && (
            <button
              type="button"
              onClick={() => void setCriteria({ selectedColorHex: null }, destination)}
              className="pointer-events-auto charkle-pressable win-acrylic-bar inline-flex items-center gap-1.5 h-[26px] px-2.5 rounded-[var(--win-radius-control)] text-[var(--accent)] text-[12px] font-medium cursor-pointer"
            >
              <span
                className="h-3 w-3 rounded-full border border-black/15"
                style={{ backgroundColor: criteria.selectedColorHex }}
              />
              <span className="charkle-mono text-[11px]">{criteria.selectedColorHex}</span>
              <Dismiss16Regular className="w-3 h-3" />
            </button>
          )}

          {criteria.shape && (
            <button
              type="button"
              onClick={() => void setCriteria({ shape: null }, destination)}
              className="pointer-events-auto charkle-pressable win-acrylic-bar inline-flex items-center gap-1 h-[26px] px-2.5 rounded-[var(--win-radius-control)] text-[var(--accent)] text-[12px] font-medium cursor-pointer"
            >
              <span>
                画幅：
                {ASPECT_SHAPES.find((s) => s.value === criteria.shape)?.label ?? criteria.shape}
              </span>
              <Dismiss16Regular className="w-3 h-3" />
            </button>
          )}

          {criteria.minRating > 0 && (
            <button
              type="button"
              onClick={() => void setCriteria({ minRating: 0 }, destination)}
              className="pointer-events-auto charkle-pressable win-acrylic-bar inline-flex items-center gap-1 h-[26px] px-2.5 rounded-[var(--win-radius-control)] text-[var(--accent)] text-[12px] font-medium cursor-pointer"
            >
              <span>评分 {criteria.minRating}+</span>
              <Dismiss16Regular className="w-3 h-3" />
            </button>
          )}

          {criteria.tags.map((tag) => (
            <button
              key={tag}
              type="button"
              onClick={() => toggleTag(tag)}
              className="pointer-events-auto charkle-pressable win-acrylic-bar inline-flex items-center gap-1 h-[26px] px-2.5 rounded-[var(--win-radius-control)] text-[var(--accent)] text-[12px] font-medium cursor-pointer"
            >
              <span>#{tag}</span>
              <Dismiss16Regular className="w-3 h-3" />
            </button>
          ))}

          {criteria.onlyPinnedOffline && (
            <button
              type="button"
              onClick={() => void setCriteria({ onlyPinnedOffline: false }, destination)}
              className="pointer-events-auto charkle-pressable win-acrylic-bar inline-flex items-center gap-1 h-[26px] px-2.5 rounded-[var(--win-radius-control)] text-[var(--accent)] text-[12px] font-medium cursor-pointer"
            >
              <span>已保留在本地</span>
              <Dismiss16Regular className="w-3 h-3" />
            </button>
          )}

          <button
            type="button"
            onClick={() => void clearVisualFilters(destination)}
            className="pointer-events-auto charkle-pressable h-[26px] px-2 rounded-[var(--win-radius-control)] text-[12px] font-medium text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)] cursor-pointer"
          >
            清除筛选
          </button>
        </div>
      )}
    </div>
  );
};
