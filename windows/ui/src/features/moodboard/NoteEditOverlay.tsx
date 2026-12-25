//! Screen-space Note Editor Overlay with 140ms enter / 110ms exit lift-and-straighten
//! transition, shortest-arc rotation straightening, IME composition guard, 450ms debounced
//! auto-save, and empty newly-created note cancellation — mirroring macOS `NoteEditOverlay.swift`
//! (`752041d`, `c7453a1`, `cd6a985`).

import React, { useCallback, useEffect, useLayoutEffect, useMemo, useRef, useState } from 'react';
import { Checkmark16Regular } from '@fluentui/react-icons';
import { isSystemMotionReduced } from '../../design-system';
import type { BoardNode, BoardPoint, NoteStyle } from '../../types/domain';
import { NOTE_STYLE_PALETTE, getNoteStylePalette } from './editorial';

export const NOTE_LIFT_ENTER_MS = 140;
export const NOTE_LIFT_EXIT_MS = 110;
export const NOTE_REDUCED_FADE_MS = 150;
export const NOTE_RESTING_SCALE = 0.97;
export const NOTE_MAX_RESTING_OFFSET = 140;
const NOTE_EASE = 'cubic-bezier(0.23, 1, 0.32, 1)';

/** Maps raw degrees into (-180, 180] so straightening always takes the shortest angular arc. */
export function shortestRotationDegrees(raw: number): number {
  if (!Number.isFinite(raw)) return 0;
  let d = raw % 360;
  if (d > 180) d -= 360;
  if (d <= -180) d += 360;
  if (Math.abs(d) < 0.0001) return 0;
  return d;
}

export interface NoteEditPresentationGeometry {
  width: number;
  height: number;
  liftedCenter: BoardPoint;
  restingOffset: BoardPoint;
  restingRotationDegrees: number;
  scaledTitleFont: number;
  scaledBodyFont: number;
  padding: number;
}

export function computeNoteEditPresentationGeometry(params: {
  nodeWidth: number;
  nodeHeight: number;
  nodeRotationDegrees: number;
  nodeFontSize: number;
  screenCenter: BoardPoint;
  viewportWidth: number;
  viewportHeight: number;
  zoom: number;
}): NoteEditPresentationGeometry {
  const safeZoom = Math.max(0.05, Number.isFinite(params.zoom) ? params.zoom : 1);
  const vw = Math.max(320, Number.isFinite(params.viewportWidth) ? params.viewportWidth : 1080);
  const vh = Math.max(260, Number.isFinite(params.viewportHeight) ? params.viewportHeight : 720);
  const width = Math.max(210, Math.min(Math.max(210, vw - 32), params.nodeWidth * safeZoom));
  const height = Math.max(148, Math.min(Math.max(148, vh - 96), params.nodeHeight * safeZoom));

  const minX = width * 0.5 + 16;
  const maxX = Math.max(minX, vw - width * 0.5 - 16);
  const minY = height * 0.5 + 56;
  const maxY = Math.max(minY, vh - height * 0.5 - 76);

  const rawX = Number.isFinite(params.screenCenter.x) ? params.screenCenter.x : vw * 0.5;
  const rawY = Number.isFinite(params.screenCenter.y) ? params.screenCenter.y : vh * 0.5;
  const liftedCenter = {
    x: Math.max(minX, Math.min(maxX, rawX)),
    y: Math.max(minY, Math.min(maxY, rawY)),
  };

  const restingOffset = {
    x: Math.max(
      -NOTE_MAX_RESTING_OFFSET,
      Math.min(NOTE_MAX_RESTING_OFFSET, rawX - liftedCenter.x),
    ),
    y: Math.max(
      -NOTE_MAX_RESTING_OFFSET,
      Math.min(NOTE_MAX_RESTING_OFFSET, rawY - liftedCenter.y),
    ),
  };

  const baseFont = Number.isFinite(params.nodeFontSize)
    ? Math.max(12, Math.min(96, params.nodeFontSize))
    : 14;
  return {
    width,
    height,
    liftedCenter,
    restingOffset,
    restingRotationDegrees: shortestRotationDegrees(params.nodeRotationDegrees),
    scaledTitleFont: Math.max(13, Math.min(96, Math.max(13, baseFont) * safeZoom)),
    scaledBodyFont: Math.max(12, Math.min(96, Math.max(12, baseFont) * safeZoom)),
    padding: Math.max(12, Math.min(20, 12 * safeZoom)),
  };
}

export interface NoteEditOverlayProps {
  node: BoardNode;
  screenCenter: BoardPoint;
  viewportWidth: number;
  viewportHeight: number;
  zoom: number;
  isDark: boolean;
  isNewlyCreated: boolean;
  onCommit: (draft: { title: string; text: string; style: NoteStyle }, finalCommit: boolean) => void;
  onCancelEmptyCreation: () => void;
  onCloseComplete: () => void;
  registerFlush?: (flusher: (() => void) | null) => void;
}

export const NoteEditOverlay: React.FC<NoteEditOverlayProps> = ({
  node,
  screenCenter,
  viewportWidth,
  viewportHeight,
  zoom,
  isDark,
  isNewlyCreated,
  onCommit,
  onCancelEmptyCreation,
  onCloseComplete,
  registerFlush,
}) => {
  const noteKind = 'note' in node.kind ? node.kind.note : null;
  const initialTitle = noteKind?.title ?? '';
  const initialText = noteKind?.text ?? '';
  const initialStyle: NoteStyle = noteKind?.style ?? 'paper';
  const fontSize = noteKind?.fontSize ?? 14;

  const [title, setTitle] = useState(initialTitle);
  const [text, setText] = useState(initialText);
  const [style, setStyle] = useState<NoteStyle>(initialStyle);
  const [isPresented, setIsPresented] = useState(false);
  const [isDismissing, setIsDismissing] = useState(false);
  const [isDismissingEmpty, setIsDismissingEmpty] = useState(false);

  const reduceMotion = useMemo(() => isSystemMotionReduced(), []);
  const isComposingRef = useRef(false);
  const finishedRef = useRef(false);
  const closedRef = useRef(false);
  const dismissTimerRef = useRef<number | null>(null);
  const titleRef = useRef<HTMLInputElement | null>(null);
  const bodyRef = useRef<HTMLTextAreaElement | null>(null);
  const draftRef = useRef({ title: initialTitle, text: initialText, style: initialStyle });
  draftRef.current = { title, text, style };

  const clearDismissTimer = useCallback(() => {
    if (dismissTimerRef.current !== null) {
      window.clearTimeout(dismissTimerRef.current);
      dismissTimerRef.current = null;
    }
  }, []);

  const closeOnce = useCallback(() => {
    if (closedRef.current) return;
    closedRef.current = true;
    onCloseComplete();
  }, [onCloseComplete]);

  useEffect(() => () => clearDismissTimer(), [clearDismissTimer]);

  const geom = useMemo(
    () =>
      computeNoteEditPresentationGeometry({
        nodeWidth: node.frame.width,
        nodeHeight: node.frame.height,
        nodeRotationDegrees: node.rotationDegrees,
        nodeFontSize: fontSize,
        screenCenter,
        viewportWidth,
        viewportHeight,
        zoom,
      }),
    [
      node.frame.width,
      node.frame.height,
      node.rotationDegrees,
      fontSize,
      screenCenter,
      viewportWidth,
      viewportHeight,
      zoom,
    ],
  );

  // Mount in resting pose -> yield 1 frame -> animate to lifted pose (140ms)
  useLayoutEffect(() => {
    bodyRef.current?.focus();
    const raf = window.requestAnimationFrame(() => {
      setIsPresented(true);
    });
    return () => window.cancelAnimationFrame(raf);
  }, []);

  // 450ms debounced auto-save (skipped while IME composition is active)
  useEffect(() => {
    if (isDismissing || finishedRef.current) return;
    if (title === initialTitle && text === initialText && style === initialStyle) return;
    const timer = window.setTimeout(() => {
      if (isComposingRef.current || finishedRef.current) return;
      onCommit(draftRef.current, false);
    }, 450);
    return () => window.clearTimeout(timer);
  }, [title, text, style, initialTitle, initialText, initialStyle, isDismissing, onCommit]);

  const finishImmediately = useCallback(
    (skipCancelCheck = false) => {
      clearDismissTimer();
      if (!finishedRef.current) {
        finishedRef.current = true;
        const cur = draftRef.current;
        const isEmpty = cur.title.trim().length === 0 && cur.text.trim().length === 0;
        if (!skipCancelCheck && isNewlyCreated && isEmpty) {
          onCancelEmptyCreation();
        } else {
          onCommit(cur, true);
        }
      }
      closeOnce();
    },
    [clearDismissTimer, closeOnce, isNewlyCreated, onCancelEmptyCreation, onCommit],
  );

  useEffect(() => {
    registerFlush?.(() => finishImmediately(false));
    return () => registerFlush?.(null);
  }, [finishImmediately, registerFlush]);

  const beginAnimatedDismiss = useCallback(() => {
    if (isDismissing || finishedRef.current) return;
    const cur = draftRef.current;
    const isEmpty = cur.title.trim().length === 0 && cur.text.trim().length === 0;

    setIsDismissing(true);
    if (isNewlyCreated && isEmpty) {
      setIsDismissingEmpty(true);
      if (reduceMotion) {
        finishImmediately(false);
        return;
      }
      setIsPresented(false);
      clearDismissTimer();
      dismissTimerRef.current = window.setTimeout(() => {
        dismissTimerRef.current = null;
        finishImmediately(false);
      }, NOTE_LIFT_EXIT_MS);
      return;
    }

    // Commit synchronously BEFORE exit animation so world-space handoff never flickers,
    // and mark finishedRef immediately so concurrent flush/unmount cannot double-commit.
    finishedRef.current = true;
    onCommit(cur, true);
    if (reduceMotion) {
      closeOnce();
      return;
    }
    setIsPresented(false);
    clearDismissTimer();
    dismissTimerRef.current = window.setTimeout(() => {
      dismissTimerRef.current = null;
      closeOnce();
    }, NOTE_LIFT_EXIT_MS);
  }, [
    clearDismissTimer,
    closeOnce,
    finishImmediately,
    isDismissing,
    isNewlyCreated,
    onCommit,
    reduceMotion,
  ]);

  const handleKeyDown = (e: React.KeyboardEvent) => {
    if (isComposingRef.current || e.nativeEvent.isComposing || e.keyCode === 229) {
      return;
    }
    if (e.key === 'Escape') {
      e.preventDefault();
      e.stopPropagation();
      beginAnimatedDismiss();
    } else if (e.key === 'Enter' && (e.ctrlKey || e.metaKey)) {
      e.preventDefault();
      e.stopPropagation();
      beginAnimatedDismiss();
    }
  };

  const palette = getNoteStylePalette(style);
  const lifted = isPresented && !isDismissing;
  const scale = reduceMotion ? 1 : lifted ? 1 : NOTE_RESTING_SCALE;
  const rot = reduceMotion ? 0 : lifted ? 0 : geom.restingRotationDegrees;
  const tx = reduceMotion ? 0 : lifted ? 0 : geom.restingOffset.x;
  const ty = reduceMotion ? 0 : lifted ? 0 : geom.restingOffset.y;
  const opacity = isDismissingEmpty ? 0 : reduceMotion ? (lifted ? 1 : 0.88) : 1;
  const transitionMs = reduceMotion
    ? NOTE_REDUCED_FADE_MS
    : isDismissing
      ? NOTE_LIFT_EXIT_MS
      : NOTE_LIFT_ENTER_MS;

  const shadow = lifted || reduceMotion
    ? isDark
      ? '0 8px 18px rgba(0,0,0,0.36)'
      : '0 8px 18px rgba(0,0,0,0.18)'
    : isDark
      ? '0 3px 8px rgba(0,0,0,0.28)'
      : '0 3px 8px rgba(0,0,0,0.08)';

  return (
    <div
      data-testid="note-edit-overlay"
      className="absolute inset-0 z-[45]"
      style={{ pointerEvents: isDismissing ? 'none' : 'auto' }}
      onMouseDown={(e) => {
        if (e.target === e.currentTarget) {
          e.preventDefault();
          beginAnimatedDismiss();
        }
      }}
      onWheel={(e) => {
        // Yield scroll to editor textarea; never let wheel leak to canvas zoom while editing note
        e.stopPropagation();
      }}
    >
      <div
        data-testid="note-edit-overlay-card"
        data-lifted={lifted ? 'true' : 'false'}
        data-transition-ms={String(transitionMs)}
        className="absolute flex flex-col rounded-[12px] overflow-hidden"
        style={{
          left: geom.liftedCenter.x - geom.width * 0.5,
          top: geom.liftedCenter.y - geom.height * 0.5,
          width: geom.width,
          height: geom.height,
          padding: geom.padding,
          backgroundColor: palette.bg,
          color: palette.fg,
          border: lifted ? '2px solid var(--accent)' : `1px solid ${palette.border}`,
          boxShadow: shadow,
          opacity,
          transform: `translate3d(${tx}px, ${ty}px, 0) scale(${scale}) rotate(${rot}deg)`,
          transition: reduceMotion
            ? `opacity ${transitionMs}ms ease-out`
            : `transform ${transitionMs}ms ${NOTE_EASE}, opacity ${transitionMs}ms ${NOTE_EASE}, box-shadow ${transitionMs}ms ${NOTE_EASE}, border-color ${transitionMs}ms ${NOTE_EASE}`,
        }}
        onKeyDown={handleKeyDown}
        onMouseDown={(e) => e.stopPropagation()}
      >
        <div className="flex items-center justify-between gap-2 pb-1.5 border-b border-current/10">
          <input
            ref={titleRef}
            data-testid="note-edit-title-input"
            type="text"
            value={title}
            placeholder="便签标题（可选）"
            onChange={(e) => setTitle(e.target.value)}
            onCompositionStart={() => {
              isComposingRef.current = true;
            }}
            onCompositionEnd={() => {
              isComposingRef.current = false;
            }}
            onKeyDown={(e) => {
              if (
                e.key === 'Enter' &&
                !e.ctrlKey &&
                !e.metaKey &&
                !isComposingRef.current &&
                !e.nativeEvent.isComposing &&
                e.keyCode !== 229
              ) {
                e.preventDefault();
                bodyRef.current?.focus();
              }
            }}
            className="flex-1 min-w-0 bg-transparent border-0 outline-none font-semibold placeholder:opacity-45"
            style={{ fontSize: `${geom.scaledTitleFont}px`, color: palette.fg }}
          />
          <div className="flex items-center gap-1 shrink-0">
            {(Object.keys(NOTE_STYLE_PALETTE) as NoteStyle[]).map((st) => {
              const p = NOTE_STYLE_PALETTE[st];
              const active = style === st;
              return (
                <button
                  key={st}
                  type="button"
                  aria-label={`便签风格 ${p.label}`}
                  onClick={() => {
                    setStyle(st);
                    onCommit({ ...draftRef.current, style: st }, false);
                  }}
                  className="w-3.5 h-3.5 rounded-full border cursor-pointer"
                  style={{
                    backgroundColor: p.bg,
                    borderColor: active ? 'var(--accent)' : 'rgba(128,128,128,0.45)',
                    boxShadow: active ? '0 0 0 1.5px var(--accent)' : 'none',
                  }}
                />
              );
            })}
            <button
              type="button"
              data-testid="note-edit-done-btn"
              aria-label="完成便签编辑"
              onClick={beginAnimatedDismiss}
              className="ml-1 w-6 h-6 rounded-md flex items-center justify-center hover:bg-black/10 dark:hover:bg-white/10 cursor-pointer"
              style={{ color: palette.fg }}
            >
              <Checkmark16Regular className="w-3.5 h-3.5" />
            </button>
          </div>
        </div>

        <textarea
          ref={bodyRef}
          data-testid="note-edit-body-input"
          value={text}
          placeholder="记录灵感、光线与构图要点…"
          onChange={(e) => setText(e.target.value)}
          onCompositionStart={() => {
            isComposingRef.current = true;
          }}
          onCompositionEnd={() => {
            isComposingRef.current = false;
          }}
          className="flex-1 w-full mt-2 bg-transparent border-0 outline-none resize-none leading-relaxed placeholder:opacity-45 overflow-y-auto"
          style={{ fontSize: `${geom.scaledBodyFont}px`, color: palette.fg }}
        />
      </div>
    </div>
  );
};
