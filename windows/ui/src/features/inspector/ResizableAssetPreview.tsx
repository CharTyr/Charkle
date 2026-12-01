import React, { useCallback, useEffect, useRef, useState } from 'react';
import {
  ArrowReset20Regular,
  ImageOff20Regular,
  Open16Regular,
  Share16Regular,
} from '@fluentui/react-icons';
import { Tooltip } from '../../design-system';
import { useCoordinatorStore } from '../../stores';
import type { AssetRecord } from '../../types/domain';
import {
  MAX_CARD_COL_SPAN,
  MIN_PREVIEW_WIDTH,
  clampCardColSpan,
  clampCardHeightUnits,
  defaultCardHeightUnits,
  resolveInspectorPreviewFrame,
  type AssetCardFrameOverride,
  type CardColumnSpan,
} from '../gallery/cardFrameOverrides';

export type PreviewResizeDirection = 'n' | 's' | 'e' | 'w' | 'ne' | 'nw' | 'se' | 'sw';

const SPAN_STEP_DELTA_W = 40;

const HANDLE_CURSORS: Record<PreviewResizeDirection, string> = {
  n: 'ns-resize',
  s: 'ns-resize',
  e: 'ew-resize',
  w: 'ew-resize',
  ne: 'nesw-resize',
  sw: 'nesw-resize',
  nw: 'nwse-resize',
  se: 'nwse-resize',
};

const HANDLE_LABELS: Record<PreviewResizeDirection, string> = {
  n: '拖动上边框调整卡片高度',
  s: '拖动下边框调整卡片高度',
  e: '拖动右边框调整卡片宽度与跨列',
  w: '拖动左边框调整卡片宽度与跨列',
  ne: '拖动右上角调整卡片宽高',
  nw: '拖动左上角调整卡片宽高',
  se: '拖动右下角调整卡片宽高',
  sw: '拖动左下角调整卡片宽高',
};

export interface DragResizeCalculationInput {
  direction: PreviewResizeDirection;
  dx: number;
  dy: number;
  startWidth: number;
  startHeight: number;
  startColSpan: CardColumnSpan;
  startHeightUnits: number;
  stageMaxWidth: number;
  maxReachableSpan: CardColumnSpan;
}

/**
 * Maps a pointer drag delta on any of the 8 preview-box borders/corners into a deterministic
 * `{ colSpan, heightUnits }` override for the selected gallery card:
 * - Vertical edges (`n`/`s`) continuously scale `heightUnits` with 0px jump at `dy = 0`.
 * - Horizontal edges (`e`/`w`) smoothly narrow/widen within `1 列` and promote/demote across
 *   `1 → 2 → 3 列` once dragged past the preview stage width.
 * - Corner handles (`ne`/`nw`/`se`/`sw`) adjust both column span and height simultaneously.
 */
export function computeDragResizeOverride(
  input: DragResizeCalculationInput,
): AssetCardFrameOverride {
  const {
    direction,
    dx,
    dy,
    startWidth,
    startHeight,
    startColSpan,
    startHeightUnits,
    stageMaxWidth,
    maxReachableSpan,
  } = input;

  const hasHorizontal = direction.includes('e') || direction.includes('w');
  const hasVertical = direction.includes('n') || direction.includes('s');
  const signedDx = direction.includes('e') ? dx : direction.includes('w') ? -dx : 0;
  const signedDy = direction.includes('s') ? dy : direction.includes('n') ? -dy : 0;

  let nextColSpan: CardColumnSpan = startColSpan;
  let horizontalTargetW: number | null = null;

  if (hasHorizontal) {
    // Preview box is centered horizontally, so doubling signedDx keeps the dragged edge 1:1 under the cursor
    const deltaW = signedDx * 2;
    if (startColSpan === 1) {
      const roomToStageEdge = Math.max(0, stageMaxWidth - startWidth);
      if (deltaW > roomToStageEdge) {
        const overshoot = deltaW - roomToStageEdge;
        const spanSteps = Math.floor(overshoot / SPAN_STEP_DELTA_W);
        nextColSpan = clampCardColSpan(1 + spanSteps, maxReachableSpan);
        if (nextColSpan === 1 && roomToStageEdge > 0) {
          horizontalTargetW = stageMaxWidth;
        }
      } else {
        nextColSpan = 1;
        horizontalTargetW = Math.max(
          MIN_PREVIEW_WIDTH,
          Math.min(stageMaxWidth, startWidth + deltaW),
        );
      }
    } else if (deltaW >= 0) {
      const spanSteps = Math.floor(deltaW / SPAN_STEP_DELTA_W);
      nextColSpan = clampCardColSpan(startColSpan + spanSteps, maxReachableSpan);
    } else {
      const inward = -deltaW;
      const demoteSteps = Math.floor(inward / SPAN_STEP_DELTA_W);
      const remaining = startColSpan - demoteSteps;
      if (remaining >= 1) {
        nextColSpan = clampCardColSpan(remaining, maxReachableSpan);
      } else {
        nextColSpan = 1;
        const excessInward = inward - (startColSpan - 1) * SPAN_STEP_DELTA_W;
        horizontalTargetW = Math.max(MIN_PREVIEW_WIDTH, stageMaxWidth - excessInward);
      }
    }
  }

  let nextHeightUnits = startHeightUnits;
  if (hasVertical) {
    const rawVisualH = Math.max(24, startHeight + signedDy);
    const heightScale = rawVisualH / Math.max(48, startHeight);
    nextHeightUnits = clampCardHeightUnits(startHeightUnits * heightScale);
  } else if (
    hasHorizontal &&
    startColSpan === 1 &&
    nextColSpan === 1 &&
    horizontalTargetW !== null
  ) {
    nextHeightUnits = clampCardHeightUnits(
      startHeightUnits * (startWidth / Math.max(MIN_PREVIEW_WIDTH, horizontalTargetW)),
    );
  }

  return {
    colSpan: nextColSpan,
    heightUnits: nextHeightUnits,
  };
}

export interface ResizableAssetPreviewProps {
  asset: AssetRecord;
  stageMaxWidth: number;
  isInlineDocPreview: boolean;
  isAlphaPreview: boolean;
  plainBookmark: boolean;
  previewSrc: string;
  previewLoadFailed: boolean;
  onPreviewImageError: () => void;
  onClickPreview: () => void;
  onPointerDownPreview: (e: React.PointerEvent<HTMLButtonElement>) => void;
  renderDocumentPreview: (previewHeight: number) => React.ReactNode;
}

interface ResizeDragSession {
  assetId: string;
  direction: PreviewResizeDirection;
  pointerId: number;
  startX: number;
  startY: number;
  startWidth: number;
  startHeight: number;
  startColSpan: CardColumnSpan;
  startHeightUnits: number;
  moved: boolean;
  latestOverride: AssetCardFrameOverride | null;
}

export const ResizableAssetPreview: React.FC<ResizableAssetPreviewProps> = ({
  asset,
  stageMaxWidth,
  isInlineDocPreview,
  isAlphaPreview,
  plainBookmark,
  previewSrc,
  previewLoadFailed,
  onPreviewImageError,
  onClickPreview,
  onPointerDownPreview,
  renderDocumentPreview,
}) => {
  const override = useCoordinatorStore((s) => s.assetCardFrameOverrides[asset.id] ?? null);
  const galleryLayoutMetrics = useCoordinatorStore((s) => s.galleryLayoutMetrics);
  const setAssetCardFrameOverride = useCoordinatorStore((s) => s.setAssetCardFrameOverride);
  const commitAssetCardFrameOverride = useCoordinatorStore((s) => s.commitAssetCardFrameOverride);
  const resetAssetCardFrameOverride = useCoordinatorStore((s) => s.resetAssetCardFrameOverride);
  const setResizingAssetCardId = useCoordinatorStore((s) => s.setResizingAssetCardId);

  const [activeHandle, setActiveHandle] = useState<PreviewResizeDirection | null>(null);
  const [hoveredHandle, setHoveredHandle] = useState<PreviewResizeDirection | null>(null);

  const dragSessionRef = useRef<ResizeDragSession | null>(null);
  const commitRef = useRef(commitAssetCardFrameOverride);
  commitRef.current = commitAssetCardFrameOverride;
  const setResizingRef = useRef(setResizingAssetCardId);
  setResizingRef.current = setResizingAssetCardId;

  const maxReachableSpan = clampCardColSpan(
    Math.min(MAX_CARD_COL_SPAN, Math.max(1, galleryLayoutMetrics.columnCount)),
  );
  const previewFrame = resolveInspectorPreviewFrame(
    asset,
    override,
    stageMaxWidth,
    galleryLayoutMetrics,
  );

  const restoreBodyCursor = useCallback(() => {
    if (typeof document !== 'undefined') {
      document.body.style.cursor = '';
      document.body.style.userSelect = '';
    }
  }, []);

  // Ensure pointer state & persistence tear down cleanly if asset switches or component unmounts mid-drag
  useEffect(() => {
    return () => {
      const session = dragSessionRef.current;
      if (session) {
        dragSessionRef.current = null;
        restoreBodyCursor();
        setResizingRef.current(null);
        if (session.moved && session.latestOverride) {
          commitRef.current(session.assetId, session.latestOverride);
        }
      }
    };
  }, [asset.id, restoreBodyCursor]);

  const finishResize = useCallback(
    (el: HTMLElement | null) => {
      const session = dragSessionRef.current;
      if (!session) return;
      dragSessionRef.current = null;
      setActiveHandle(null);
      restoreBodyCursor();
      setResizingAssetCardId(null);

      if (el) {
        try {
          if (el.hasPointerCapture?.(session.pointerId)) {
            el.releasePointerCapture?.(session.pointerId);
          }
        } catch {
          // Ignore synthetic jsdom pointer capture release errors
        }
      }

      if (session.moved && session.latestOverride) {
        commitAssetCardFrameOverride(session.assetId, session.latestOverride);
      }
    },
    [commitAssetCardFrameOverride, restoreBodyCursor, setResizingAssetCardId],
  );

  const handleResizePointerDown = (
    e: React.PointerEvent<HTMLDivElement>,
    direction: PreviewResizeDirection,
  ) => {
    if (e.button !== 0) return;
    e.preventDefault();
    e.stopPropagation();

    const el = e.currentTarget;
    try {
      el.setPointerCapture?.(e.pointerId);
    } catch {
      // Ignore synthetic jsdom unsupported pointer capture
    }

    if (typeof document !== 'undefined') {
      document.body.style.cursor = HANDLE_CURSORS[direction];
      document.body.style.userSelect = 'none';
    }

    dragSessionRef.current = {
      assetId: asset.id,
      direction,
      pointerId: e.pointerId,
      startX: e.clientX,
      startY: e.clientY,
      startWidth: previewFrame.width,
      startHeight: previewFrame.height,
      startColSpan: override?.colSpan ?? 1,
      startHeightUnits: override?.heightUnits ?? defaultCardHeightUnits(asset),
      moved: false,
      latestOverride: override,
    };

    setActiveHandle(direction);
    setResizingAssetCardId(asset.id);
  };

  const handleResizePointerMove = (e: React.PointerEvent<HTMLDivElement>) => {
    const session = dragSessionRef.current;
    if (!session) return;
    e.preventDefault();
    e.stopPropagation();

    const dx = e.clientX - session.startX;
    const dy = e.clientY - session.startY;
    if (!session.moved && Math.hypot(dx, dy) < 2) {
      return;
    }

    session.moved = true;
    const nextOverride = computeDragResizeOverride({
      direction: session.direction,
      dx,
      dy,
      startWidth: session.startWidth,
      startHeight: session.startHeight,
      startColSpan: session.startColSpan,
      startHeightUnits: session.startHeightUnits,
      stageMaxWidth,
      maxReachableSpan,
    });
    session.latestOverride = nextOverride;
    setAssetCardFrameOverride(session.assetId, nextOverride);
  };

  const handleResizePointerUp = (e: React.PointerEvent<HTMLDivElement>) => {
    if (!dragSessionRef.current) return;
    e.preventDefault();
    e.stopPropagation();
    finishResize(e.currentTarget);
  };

  const handleReset = () => {
    resetAssetCardFrameOverride(asset.id);
  };

  const handleSelectSpan = (span: CardColumnSpan) => {
    const currentHeight = override?.heightUnits ?? defaultCardHeightUnits(asset);
    commitAssetCardFrameOverride(asset.id, {
      colSpan: clampCardColSpan(span, maxReachableSpan),
      heightUnits: currentHeight,
    });
  };

  const handleHandleKeyDown = (
    e: React.KeyboardEvent<HTMLDivElement>,
    direction: PreviewResizeDirection,
  ) => {
    if (e.key === 'Home' || e.key === 'Escape') {
      e.preventDefault();
      e.stopPropagation();
      handleReset();
      return;
    }

    const currentSpan = override?.colSpan ?? 1;
    const currentHeight = override?.heightUnits ?? defaultCardHeightUnits(asset);
    const heightStep = e.shiftKey ? 0.2 : 0.1;

    if (e.key === 'ArrowDown' || e.key === 'ArrowUp') {
      if (direction === 'e' || direction === 'w') return;
      e.preventDefault();
      e.stopPropagation();
      const delta = e.key === 'ArrowDown' ? heightStep : -heightStep;
      commitAssetCardFrameOverride(asset.id, {
        colSpan: currentSpan,
        heightUnits: clampCardHeightUnits(currentHeight + delta),
      });
      return;
    }

    if (e.key === 'ArrowRight' || e.key === 'ArrowLeft') {
      if (direction === 'n' || direction === 's') return;
      e.preventDefault();
      e.stopPropagation();
      const delta = e.key === 'ArrowRight' ? 1 : -1;
      const nextSpan = clampCardColSpan(currentSpan + delta, maxReachableSpan);
      commitAssetCardFrameOverride(asset.id, {
        colSpan: nextSpan,
        heightUnits: currentHeight,
      });
    }
  };

  const isDragging = activeHandle !== null;
  const spanChoices: CardColumnSpan[] =
    maxReachableSpan >= 3 ? [1, 2, 3] : maxReachableSpan === 2 ? [1, 2] : [1];

  const isHandleHighlighted = (dir: PreviewResizeDirection): boolean =>
    activeHandle === dir || (!isDragging && hoveredHandle === dir);

  const edgeVisualClass = (active: boolean) =>
    active
      ? 'bg-[var(--accent)] opacity-100'
      : 'bg-[var(--accent)]/60 opacity-0 group-hover/preview:opacity-45';

  return (
    <div className="w-full flex flex-col items-center gap-2">
      <div
        data-testid="inspector-preview-resizable-frame"
        data-custom-frame={previewFrame.isCustom ? 'true' : 'false'}
        data-resizing={isDragging ? 'true' : 'false'}
        className="group/preview relative inline-flex items-center justify-center"
      >
        <Tooltip
          content={
            plainBookmark
              ? '点击在浏览器中打开，按住可拖出，拖边框可调大小'
              : '点击全屏预览，按住可拖出，拖边框可调大小'
          }
          side="left"
        >
          <button
            type="button"
            data-testid="inspector-preview-button"
            onPointerDown={onPointerDownPreview}
            onClick={onClickPreview}
            style={{ width: previewFrame.width, height: previewFrame.height }}
            className={[
              'group relative rounded-[var(--win-radius-card)] overflow-hidden flex items-center justify-center cursor-pointer charkle-pressable border',
              isDragging
                ? 'border-[var(--accent)] ring-2 ring-[var(--accent)]/35'
                : isInlineDocPreview
                  ? 'border-[var(--win-doc-border)] bg-[var(--win-doc-surface)]'
                  : isAlphaPreview
                    ? 'border-[var(--win-card-frame-stroke)] charkle-alpha-stage'
                    : 'border-[var(--win-card-frame-stroke)] bg-[var(--bg-subtle)]/40',
            ].join(' ')}
          >
            {isInlineDocPreview ? (
              renderDocumentPreview(previewFrame.height)
            ) : previewLoadFailed ? (
              <div className="w-full h-full flex flex-col items-center justify-center gap-1.5 text-[var(--text-tertiary)]">
                <ImageOff20Regular className="w-5 h-5" />
                <span className="text-[10.5px]">预览暂不可用</span>
              </div>
            ) : (
              <img
                src={previewSrc}
                alt={asset.title}
                draggable={false}
                onError={onPreviewImageError}
                className={[
                  'w-full h-full',
                  previewFrame.isCustom ? 'object-cover' : 'object-contain',
                ].join(' ')}
              />
            )}

            {!isDragging && (
              <span className="pointer-events-none absolute bottom-1.5 right-1.5 h-6 w-6 rounded-full bg-black/60 text-white inline-flex items-center justify-center opacity-0 group-hover:opacity-100 transition-opacity duration-150">
                {plainBookmark ? (
                  <Open16Regular className="w-3.5 h-3.5" />
                ) : (
                  <Share16Regular className="w-3 h-3" />
                )}
              </span>
            )}
          </button>
        </Tooltip>

        {/* Live floating dimension HUD pill during active border drag */}
        {isDragging && (
          <div
            data-testid="preview-resize-hud"
            className="pointer-events-none absolute top-1.5 left-1/2 -translate-x-1/2 z-30 win-acrylic-dark px-2 py-0.5 rounded-[var(--win-radius-control)] text-[10.5px] font-semibold text-white charkle-tabular whitespace-nowrap shadow-[0_4px_12px_rgba(0,0,0,0.35)]"
          >
            {previewFrame.effectiveColSpan}列 · {previewFrame.estimatedCardWidth}×
            {previewFrame.estimatedCardHeight}
          </div>
        )}

        {/* Top edge resize handle (N) */}
        <div
          role="slider"
          tabIndex={-1}
          aria-label={`${HANDLE_LABELS.n}（双击恢复默认）`}
          aria-valuenow={previewFrame.estimatedCardHeight}
          data-testid="preview-resize-handle-n"
          onPointerEnter={() => setHoveredHandle('n')}
          onPointerLeave={() => setHoveredHandle((cur) => (cur === 'n' ? null : cur))}
          onPointerDown={(e) => handleResizePointerDown(e, 'n')}
          onPointerMove={handleResizePointerMove}
          onPointerUp={handleResizePointerUp}
          onPointerCancel={handleResizePointerUp}
          onLostPointerCapture={handleResizePointerUp}
          onDoubleClick={(e) => {
            e.preventDefault();
            e.stopPropagation();
            handleReset();
          }}
          className="absolute -top-[5px] left-[10px] right-[10px] h-[10px] z-20 flex items-center justify-center cursor-ns-resize touch-none select-none"
        >
          <span
            aria-hidden="true"
            className={[
              'h-[2px] w-7 rounded-full transition-opacity duration-120',
              edgeVisualClass(isHandleHighlighted('n')),
            ].join(' ')}
          />
        </div>

        {/* Bottom edge resize handle (S) */}
        <div
          role="slider"
          tabIndex={0}
          aria-label={`${HANDLE_LABELS.s}（双击恢复默认）`}
          aria-valuenow={previewFrame.estimatedCardHeight}
          data-testid="preview-resize-handle-s"
          onPointerEnter={() => setHoveredHandle('s')}
          onPointerLeave={() => setHoveredHandle((cur) => (cur === 's' ? null : cur))}
          onPointerDown={(e) => handleResizePointerDown(e, 's')}
          onPointerMove={handleResizePointerMove}
          onPointerUp={handleResizePointerUp}
          onPointerCancel={handleResizePointerUp}
          onLostPointerCapture={handleResizePointerUp}
          onDoubleClick={(e) => {
            e.preventDefault();
            e.stopPropagation();
            handleReset();
          }}
          onKeyDown={(e) => handleHandleKeyDown(e, 's')}
          className="absolute -bottom-[5px] left-[10px] right-[10px] h-[10px] z-20 flex items-center justify-center cursor-ns-resize touch-none select-none outline-none focus-visible:ring-1 focus-visible:ring-[var(--accent)] rounded-full"
        >
          <span
            aria-hidden="true"
            className={[
              'h-[2.5px] w-8 rounded-full transition-opacity duration-120',
              edgeVisualClass(isHandleHighlighted('s')),
            ].join(' ')}
          />
        </div>

        {/* Left edge resize handle (W) */}
        <div
          role="slider"
          tabIndex={-1}
          aria-label={`${HANDLE_LABELS.w}（双击恢复默认）`}
          aria-valuenow={previewFrame.effectiveColSpan}
          data-testid="preview-resize-handle-w"
          onPointerEnter={() => setHoveredHandle('w')}
          onPointerLeave={() => setHoveredHandle((cur) => (cur === 'w' ? null : cur))}
          onPointerDown={(e) => handleResizePointerDown(e, 'w')}
          onPointerMove={handleResizePointerMove}
          onPointerUp={handleResizePointerUp}
          onPointerCancel={handleResizePointerUp}
          onLostPointerCapture={handleResizePointerUp}
          onDoubleClick={(e) => {
            e.preventDefault();
            e.stopPropagation();
            handleReset();
          }}
          className="absolute -left-[5px] top-[10px] bottom-[10px] w-[10px] z-20 flex items-center justify-center cursor-ew-resize touch-none select-none"
        >
          <span
            aria-hidden="true"
            className={[
              'w-[2.5px] h-7 rounded-full transition-opacity duration-120',
              edgeVisualClass(isHandleHighlighted('w')),
            ].join(' ')}
          />
        </div>

        {/* Right edge resize handle (E) */}
        <div
          role="slider"
          tabIndex={0}
          aria-label={`${HANDLE_LABELS.e}（双击恢复默认）`}
          aria-valuenow={previewFrame.effectiveColSpan}
          data-testid="preview-resize-handle-e"
          onPointerEnter={() => setHoveredHandle('e')}
          onPointerLeave={() => setHoveredHandle((cur) => (cur === 'e' ? null : cur))}
          onPointerDown={(e) => handleResizePointerDown(e, 'e')}
          onPointerMove={handleResizePointerMove}
          onPointerUp={handleResizePointerUp}
          onPointerCancel={handleResizePointerUp}
          onLostPointerCapture={handleResizePointerUp}
          onDoubleClick={(e) => {
            e.preventDefault();
            e.stopPropagation();
            handleReset();
          }}
          onKeyDown={(e) => handleHandleKeyDown(e, 'e')}
          className="absolute -right-[5px] top-[10px] bottom-[10px] w-[10px] z-20 flex items-center justify-center cursor-ew-resize touch-none select-none outline-none focus-visible:ring-1 focus-visible:ring-[var(--accent)] rounded-full"
        >
          <span
            aria-hidden="true"
            className={[
              'w-[2.5px] h-7 rounded-full transition-opacity duration-120',
              edgeVisualClass(isHandleHighlighted('e')),
            ].join(' ')}
          />
        </div>

        {/* Top-left corner handle (NW) */}
        <div
          aria-label={`${HANDLE_LABELS.nw}（双击恢复默认）`}
          data-testid="preview-resize-handle-nw"
          onPointerEnter={() => setHoveredHandle('nw')}
          onPointerLeave={() => setHoveredHandle((cur) => (cur === 'nw' ? null : cur))}
          onPointerDown={(e) => handleResizePointerDown(e, 'nw')}
          onPointerMove={handleResizePointerMove}
          onPointerUp={handleResizePointerUp}
          onPointerCancel={handleResizePointerUp}
          onLostPointerCapture={handleResizePointerUp}
          onDoubleClick={(e) => {
            e.preventDefault();
            e.stopPropagation();
            handleReset();
          }}
          className="absolute -top-[5px] -left-[5px] w-[12px] h-[12px] z-25 cursor-nwse-resize touch-none select-none"
        />

        {/* Top-right corner handle (NE) */}
        <div
          aria-label={`${HANDLE_LABELS.ne}（双击恢复默认）`}
          data-testid="preview-resize-handle-ne"
          onPointerEnter={() => setHoveredHandle('ne')}
          onPointerLeave={() => setHoveredHandle((cur) => (cur === 'ne' ? null : cur))}
          onPointerDown={(e) => handleResizePointerDown(e, 'ne')}
          onPointerMove={handleResizePointerMove}
          onPointerUp={handleResizePointerUp}
          onPointerCancel={handleResizePointerUp}
          onLostPointerCapture={handleResizePointerUp}
          onDoubleClick={(e) => {
            e.preventDefault();
            e.stopPropagation();
            handleReset();
          }}
          className="absolute -top-[5px] -right-[5px] w-[12px] h-[12px] z-25 cursor-nesw-resize touch-none select-none"
        />

        {/* Bottom-left corner handle (SW) */}
        <div
          aria-label={`${HANDLE_LABELS.sw}（双击恢复默认）`}
          data-testid="preview-resize-handle-sw"
          onPointerEnter={() => setHoveredHandle('sw')}
          onPointerLeave={() => setHoveredHandle((cur) => (cur === 'sw' ? null : cur))}
          onPointerDown={(e) => handleResizePointerDown(e, 'sw')}
          onPointerMove={handleResizePointerMove}
          onPointerUp={handleResizePointerUp}
          onPointerCancel={handleResizePointerUp}
          onLostPointerCapture={handleResizePointerUp}
          onDoubleClick={(e) => {
            e.preventDefault();
            e.stopPropagation();
            handleReset();
          }}
          className="absolute -bottom-[5px] -left-[5px] w-[14px] h-[14px] z-25 flex items-end justify-start p-[3px] cursor-nesw-resize touch-none select-none"
        >
          <span
            aria-hidden="true"
            className={[
              'w-[7px] h-[7px] border-b-[2px] border-l-[2px] rounded-bl-[3px] transition-opacity duration-120',
              isHandleHighlighted('sw')
                ? 'border-[var(--accent)] opacity-100'
                : 'border-[var(--text-tertiary)] opacity-0 group-hover/preview:opacity-65',
            ].join(' ')}
          />
        </div>

        {/* Bottom-right corner handle (SE) */}
        <div
          role="slider"
          tabIndex={0}
          aria-label={`${HANDLE_LABELS.se}（双击恢复默认）`}
          aria-valuenow={previewFrame.estimatedCardWidth}
          data-testid="preview-resize-handle-se"
          onPointerEnter={() => setHoveredHandle('se')}
          onPointerLeave={() => setHoveredHandle((cur) => (cur === 'se' ? null : cur))}
          onPointerDown={(e) => handleResizePointerDown(e, 'se')}
          onPointerMove={handleResizePointerMove}
          onPointerUp={handleResizePointerUp}
          onPointerCancel={handleResizePointerUp}
          onLostPointerCapture={handleResizePointerUp}
          onDoubleClick={(e) => {
            e.preventDefault();
            e.stopPropagation();
            handleReset();
          }}
          onKeyDown={(e) => handleHandleKeyDown(e, 'se')}
          className="absolute -bottom-[5px] -right-[5px] w-[14px] h-[14px] z-25 flex items-end justify-end p-[3px] cursor-nwse-resize touch-none select-none outline-none focus-visible:ring-1 focus-visible:ring-[var(--accent)] rounded-sm"
        >
          <span
            aria-hidden="true"
            className={[
              'w-[7px] h-[7px] border-b-[2px] border-r-[2px] rounded-br-[3px] transition-opacity duration-120',
              isHandleHighlighted('se')
                ? 'border-[var(--accent)] opacity-100'
                : 'border-[var(--text-tertiary)] opacity-45 group-hover/preview:opacity-85',
            ].join(' ')}
          />
        </div>
      </div>

      {/* Compact column-span selector + live card size summary & 1-click reset */}
      <div
        data-testid="preview-card-size-controls"
        style={{ maxWidth: stageMaxWidth }}
        className="w-full flex items-center justify-between gap-1.5 text-[10.5px]"
      >
        <div
          role="group"
          aria-label="列表卡片列宽"
          className="inline-flex items-center p-[2px] rounded-[var(--win-radius-control)] bg-[var(--bg-subtle)] border border-[var(--win-stroke-control)]"
        >
          {spanChoices.map((span) => {
            const active = previewFrame.effectiveColSpan === span;
            return (
              <button
                key={span}
                type="button"
                data-testid={`preview-span-${span}`}
                aria-pressed={active}
                onClick={() => handleSelectSpan(span)}
                className={[
                  'px-1.5 h-[18px] rounded-[3px] text-[10px] leading-none cursor-pointer transition-colors duration-[100ms]',
                  active
                    ? 'bg-[var(--accent-soft)] text-[var(--accent)] font-semibold'
                    : 'text-[var(--text-secondary)] hover:text-[var(--text-primary)] hover:bg-[var(--win-subtle-hover)]',
                ].join(' ')}
              >
                {span}列
              </button>
            );
          })}
        </div>

        <div className="inline-flex items-center gap-1 min-w-0">
          <Tooltip content="拖动预览框四边或四角可自由调整卡片宽高" side="top">
            <span
              data-testid="preview-card-size-readout"
              className="text-[10px] text-[var(--text-tertiary)] charkle-tabular truncate"
            >
              {previewFrame.estimatedCardWidth}×{previewFrame.estimatedCardHeight}
            </span>
          </Tooltip>
          {previewFrame.isCustom && (
            <Tooltip content="恢复默认卡片大小" side="top">
              <button
                type="button"
                data-testid="preview-resize-reset"
                aria-label="恢复默认卡片大小"
                onClick={handleReset}
                className="charkle-pressable inline-flex items-center gap-0.5 px-1.5 h-[20px] rounded-[var(--win-radius-control)] text-[10px] font-medium text-[var(--accent)] hover:bg-[var(--accent-soft)] cursor-pointer shrink-0"
              >
                <ArrowReset20Regular className="w-3 h-3" />
                <span>重置</span>
              </button>
            </Tooltip>
          )}
        </div>
      </div>
    </div>
  );
};
