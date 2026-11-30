import React, { useEffect } from 'react';
import { createPortal } from 'react-dom';
import {
  Folder16Regular,
  Image16Regular,
  ReOrderDotsVertical16Regular,
} from '@fluentui/react-icons';
import { getTransport, isTauriRuntime } from '../../api/transport';
import { useCoordinatorStore } from '../../stores';
import {
  resolveAssetReorderZone,
  type AssetReorderAxis,
  type AssetReorderZone,
} from '../gallery/customAssetOrder';
import { useDndStore, type ActivePointerDrag, type DragDropTarget } from './dndStore';

const DRAG_THRESHOLD_PX = 6;

const CHROME_DROP_BLOCKER_TESTIDS = new Set([
  'gallery-sticky-header',
  'visual-filter-bar',
  'batch-action-pill',
  'inbox-triage-bar',
  'trash-action-bar',
  'folder-subfolders-bar',
  'titlebar',
  'workspace-status-bar',
]);

let lastDragEndedAt = 0;
let activeDragCleanup: (() => void) | null = null;

/** Returns true immediately after a pointer drag ends so click handlers ignore the trailing mouseup. */
export function wasRecentPointerDrag(): boolean {
  return Date.now() - lastDragEndedAt < 220;
}

export interface PointerDragCommitHandlers {
  onDropAssetsToFolder?: (folderId: string, assetIds: string[]) => void;
  onDropAssetsToInbox?: (assetIds: string[]) => void;
  onDropAssetsToTrash?: (assetIds: string[]) => void;
  onDropAssetsToBoard?: (boardId: string, assetIds: string[]) => void;
  onReorderAssets?: (
    assetIds: string[],
    targetAssetId: string,
    zone: AssetReorderZone,
  ) => void;
  onMoveFolder?: (
    folderId: string,
    targetFolderId: string | null,
    zone: 'before' | 'inside' | 'after' | 'root',
  ) => void;
  onReorderInspectorCard?: (sourceCardId: string, targetCardId: string) => void;
  onDropCandidateToCanvas?: (assetId: string, clientX: number, clientY: number) => void;
  onReorderEditorialNode?: (sourceNodeId: string, targetNodeId: string) => void;
}

const registeredHandlers: PointerDragCommitHandlers = {};

export function registerPointerDragHandlers(handlers: Partial<PointerDragCommitHandlers>): () => void {
  const keys = Object.keys(handlers) as Array<keyof PointerDragCommitHandlers>;
  for (const k of keys) {
    (registeredHandlers as Record<string, unknown>)[k] = handlers[k];
  }
  return () => {
    for (const k of keys) {
      if (registeredHandlers[k] === handlers[k]) {
        delete registeredHandlers[k];
      }
    }
  };
}

function resolveAssetReorderFromElements(
  drag: Extract<ActivePointerDrag, { kind: 'assets' }>,
  els: readonly Element[],
  clientX: number,
  clientY: number,
): DragDropTarget {
  for (const rawEl of els) {
    const el = rawEl as HTMLElement;
    const testId = el.dataset?.testid ?? '';
    if (
      CHROME_DROP_BLOCKER_TESTIDS.has(testId) ||
      el.getAttribute?.('role') === 'dialog' ||
      el.dataset?.charklePopoverOpen === 'true'
    ) {
      return null;
    }
    const targetAssetId = el.dataset?.reorderAssetId;
    if (targetAssetId) {
      if (drag.assetIds.includes(targetAssetId)) return null;
      const rect = el.getBoundingClientRect();
      const axis: AssetReorderAxis =
        el.dataset?.reorderAxis === 'horizontal' ? 'horizontal' : 'masonry';
      const parsedTargetIdx = Number(el.dataset?.reorderIndex ?? '-1');
      const targetIndex = Number.isFinite(parsedTargetIdx) ? parsedTargetIdx : -1;
      const zone = resolveAssetReorderZone({
        clientX,
        clientY,
        rect,
        axis,
        sourceIndex: drag.sourceIndex ?? -1,
        targetIndex,
        isSingleDrag: drag.assetIds.length === 1,
      });
      return {
        kind: 'assetReorder',
        assetId: targetAssetId,
        zone,
        label: el.dataset?.reorderLabel,
      };
    }
  }
  return null;
}

function hitTestPointerTarget(
  drag: ActivePointerDrag,
  clientX: number,
  clientY: number,
): DragDropTarget {
  if (typeof document === 'undefined' || !document.elementsFromPoint) return null;
  const els = document.elementsFromPoint(clientX, clientY);

  if (drag.kind === 'assets') {
    let blockedByChrome = false;
    let onReorderSurface = false;

    for (const rawEl of els) {
      const el = rawEl as HTMLElement;
      const folderId = el.dataset?.dropFolderId;
      if (folderId) {
        return { kind: 'folder', id: folderId, zone: 'inside', label: el.dataset?.dropLabel };
      }
      if (el.dataset?.dropInbox === 'true') return { kind: 'inbox' };
      if (el.dataset?.dropTrash === 'true') return { kind: 'trash' };
      const boardId = el.dataset?.dropBoardId;
      if (boardId) {
        return { kind: 'board', id: boardId, label: el.dataset?.dropLabel };
      }
      const testId = el.dataset?.testid ?? '';
      if (
        CHROME_DROP_BLOCKER_TESTIDS.has(testId) ||
        el.getAttribute?.('role') === 'dialog' ||
        el.dataset?.charklePopoverOpen === 'true'
      ) {
        blockedByChrome = true;
      }
      if (el.dataset?.galleryReorderSurface === 'true') {
        onReorderSurface = true;
      }
    }

    if (blockedByChrome) return null;

    const directReorder = resolveAssetReorderFromElements(drag, els, clientX, clientY);
    if (directReorder) return directReorder;

    // Smoothly bridge the 12px gutter between adjacent cards inside the gallery reorder surface
    if (onReorderSurface) {
      const gutterOffsets: ReadonlyArray<readonly [number, number]> = [
        [-10, 0],
        [10, 0],
        [0, -10],
        [0, 10],
      ];
      for (const [ox, oy] of gutterOffsets) {
        const probeEls = document.elementsFromPoint(clientX + ox, clientY + oy);
        const probeTarget = resolveAssetReorderFromElements(
          drag,
          probeEls,
          clientX,
          clientY,
        );
        if (probeTarget) return probeTarget;
      }
    }

    return null;
  }

  for (const rawEl of els) {
    const el = rawEl as HTMLElement;

    if (drag.kind === 'folder') {
      const folderId = el.dataset?.dropFolderId;
      if (folderId && folderId !== drag.folderId) {
        const rect = el.getBoundingClientRect();
        const relY = (clientY - rect.top) / Math.max(1, rect.height);
        const zone: 'before' | 'inside' | 'after' =
          relY < 0.25 ? 'before' : relY > 0.75 ? 'after' : 'inside';
        return { kind: 'folder', id: folderId, zone, label: el.dataset?.dropLabel };
      }
      if (el.dataset?.dropFolderRoot === 'true') {
        return { kind: 'folderRoot' };
      }
    }

    if (drag.kind === 'inspectorCard') {
      const cardId = el.dataset?.inspectorCard;
      if (cardId && cardId !== drag.cardId) {
        return { kind: 'inspectorCard', cardId };
      }
    }

    if (drag.kind === 'candidate') {
      if (el.dataset?.testid === 'moodboard-canvas-stage') {
        return { kind: 'moodboardCanvas', clientX, clientY };
      }
    }

    if (drag.kind === 'editorialNode') {
      const nodeId = el.dataset?.boardNodeId;
      if (nodeId && nodeId !== drag.nodeId) {
        const orderIndex = Number(el.dataset?.editorialOrderIndex ?? '0');
        return { kind: 'editorialNode', nodeId, orderIndex };
      }
    }
  }

  return null;
}

export function isPastOutboundBoundary(
  clientX: number,
  clientY: number,
  viewportW: number,
  viewportH: number,
  hasInternalTarget: boolean,
): boolean {
  // Strictly outside viewport bounds ALWAYS hands off to native Win32 OLE DoDragDrop.
  if (clientX < 0 || clientY < 0 || clientX >= viewportW || clientY >= viewportH) {
    return true;
  }
  // When NOT hovering an internal sidebar drop target, also hand off within the 8px outer rim
  // (safely inside the 6px Win32 frameless resize edge so normal drag speeds never slip past).
  if (hasInternalTarget) {
    return false;
  }
  const margin = 8;
  return (
    clientX <= margin ||
    clientY <= margin ||
    clientX >= viewportW - margin ||
    clientY >= viewportH - margin
  );
}

/**
 * Initiates a Pointer-Event managed drag gesture with a 6px movement hysteresis threshold.
 * Works 100% reliably inside Tauri v2 WebView2 (unlike HTML5 `draggable`), tracks 1:1 with
 * a Fluent 2 Acrylic floating ghost, and seamlessly hands off to native Win32 OLE `DoDragDrop`
 * if an asset drag crosses outside the Charkle window bounds.
 */
export function beginPointerDrag(
  e: React.PointerEvent,
  payload: ActivePointerDrag,
  opts?: { allowOutboundOle?: boolean; forceOutboundOleOnDrag?: boolean },
): void {
  if (e.button !== 0) return;

  activeDragCleanup?.();

  const pointerId = e.pointerId;
  const captureRoot = typeof document !== 'undefined' ? document.documentElement : null;
  const startX = e.clientX;
  const startY = e.clientY;
  let active = false;
  let pointerCaptured = false;
  let oleLaunched = false;

  const acquirePointerCapture = () => {
    if (pointerCaptured || !captureRoot) return;
    try {
      captureRoot.setPointerCapture?.(pointerId);
      pointerCaptured = true;
    } catch {
      // Synthetic test events / non-primary pointers may not support pointer capture
    }
  };

  const releasePointerCaptureSafe = () => {
    if (!pointerCaptured || !captureRoot) return;
    pointerCaptured = false;
    try {
      if (captureRoot.hasPointerCapture?.(pointerId)) {
        captureRoot.releasePointerCapture?.(pointerId);
      }
    } catch {
      // Ignored
    }
  };

  const cleanup = () => {
    active = false;
    releasePointerCaptureSafe();
    window.removeEventListener('pointermove', onMove, true);
    window.removeEventListener('pointerup', onUp, true);
    window.removeEventListener('pointercancel', onCancel, true);
    window.removeEventListener('keydown', onKeyDown, true);
    window.removeEventListener('blur', onWindowBlur);
    window.removeEventListener('contextmenu', onCancel, true);
    captureRoot?.removeEventListener('pointerleave', onLeaveViewport);
    captureRoot?.removeEventListener('mouseleave', onLeaveViewport);
    if (activeDragCleanup === cleanup) {
      activeDragCleanup = null;
    }
    useDndStore.getState().setPointerDrag(null);
  };
  activeDragCleanup = cleanup;

  const launchOleDragOut = () => {
    if (oleLaunched || payload.kind !== 'assets') return;
    oleLaunched = true;
    lastDragEndedAt = Date.now();
    cleanup();
    void getTransport()
      .startOutboundDrag(payload.assetIds)
      .catch((err) => {
        const msg = err instanceof Error && err.message ? err.message : '无法拖出到外部应用';
        useCoordinatorStore.getState().pushToast({ message: msg, tone: 'info' });
      });
  };

  const onLeaveViewport = (ev: MouseEvent | PointerEvent) => {
    if (
      active &&
      opts?.allowOutboundOle !== false &&
      payload.kind === 'assets' &&
      isTauriRuntime() &&
      (ev.buttons & 1) !== 0
    ) {
      launchOleDragOut();
    }
  };

  const onMove = (ev: PointerEvent) => {
    const dx = ev.clientX - startX;
    const dy = ev.clientY - startY;

    if (!active) {
      if (Math.hypot(dx, dy) < DRAG_THRESHOLD_PX) return;
      active = true;
      const allowOle = opts?.allowOutboundOle !== false && payload.kind === 'assets';
      if (
        allowOle &&
        (opts?.forceOutboundOleOnDrag || (isTauriRuntime() && (ev.altKey || ev.metaKey)))
      ) {
        launchOleDragOut();
        return;
      }
      // Capture on documentElement once the drag gesture starts so fast mouse movement across
      // window edges still delivers out-of-bounds pointermove coordinates instead of dropping.
      acquirePointerCapture();
      const target = hitTestPointerTarget(payload, ev.clientX, ev.clientY);
      useDndStore.getState().setPointerDrag(payload, { x: ev.clientX, y: ev.clientY }, target);
      return;
    }

    const target = hitTestPointerTarget(payload, ev.clientX, ev.clientY);

    // If dragging assets out past the window edge while LBUTTON is still held,
    // seamlessly hand off to native Win32 OLE DoDragDrop!
    if (
      opts?.allowOutboundOle !== false &&
      payload.kind === 'assets' &&
      isTauriRuntime() &&
      (ev.buttons & 1) !== 0 &&
      isPastOutboundBoundary(
        ev.clientX,
        ev.clientY,
        window.innerWidth,
        window.innerHeight,
        target !== null && target.kind !== 'assetReorder',
      )
    ) {
      launchOleDragOut();
      return;
    }

    useDndStore.getState().updatePointerDrag({ x: ev.clientX, y: ev.clientY }, target);
  };

  const onUp = (ev: PointerEvent) => {
    const wasActive = active;
    const finalTarget = wasActive ? hitTestPointerTarget(payload, ev.clientX, ev.clientY) : null;
    cleanup();
    if (!wasActive) return;

    lastDragEndedAt = Date.now();

    if (!finalTarget) return;

    if (payload.kind === 'assets') {
      if (finalTarget.kind === 'folder') {
        registeredHandlers.onDropAssetsToFolder?.(finalTarget.id, payload.assetIds);
      } else if (finalTarget.kind === 'inbox') {
        registeredHandlers.onDropAssetsToInbox?.(payload.assetIds);
      } else if (finalTarget.kind === 'trash') {
        registeredHandlers.onDropAssetsToTrash?.(payload.assetIds);
      } else if (finalTarget.kind === 'board') {
        registeredHandlers.onDropAssetsToBoard?.(finalTarget.id, payload.assetIds);
      } else if (finalTarget.kind === 'assetReorder') {
        registeredHandlers.onReorderAssets?.(
          payload.assetIds,
          finalTarget.assetId,
          finalTarget.zone,
        );
      }
    } else if (payload.kind === 'folder') {
      if (finalTarget.kind === 'folder') {
        registeredHandlers.onMoveFolder?.(payload.folderId, finalTarget.id, finalTarget.zone);
      } else if (finalTarget.kind === 'folderRoot') {
        registeredHandlers.onMoveFolder?.(payload.folderId, null, 'root');
      }
    } else if (payload.kind === 'inspectorCard' && finalTarget.kind === 'inspectorCard') {
      registeredHandlers.onReorderInspectorCard?.(payload.cardId, finalTarget.cardId);
    } else if (payload.kind === 'candidate' && finalTarget.kind === 'moodboardCanvas') {
      registeredHandlers.onDropCandidateToCanvas?.(
        payload.assetId,
        finalTarget.clientX,
        finalTarget.clientY,
      );
    } else if (payload.kind === 'editorialNode' && finalTarget.kind === 'editorialNode') {
      registeredHandlers.onReorderEditorialNode?.(payload.nodeId, finalTarget.nodeId);
    }
  };

  const onCancel = () => {
    if (active) lastDragEndedAt = Date.now();
    cleanup();
  };

  const onWindowBlur = () => {
    // Switching windows via Alt+Tab / Win+Tab / Win+D while holding a dragged asset blurs the
    // WebView before pointer coordinates reach the window edge: hand off to native Win32 OLE
    // DoDragDrop instead of cancelling (drag_out.rs verifies physical LBUTTON via GetAsyncKeyState).
    if (
      active &&
      opts?.allowOutboundOle !== false &&
      payload.kind === 'assets' &&
      isTauriRuntime()
    ) {
      launchOleDragOut();
      return;
    }
    onCancel();
  };

  const onKeyDown = (ev: KeyboardEvent) => {
    if (ev.key === 'Escape') {
      ev.preventDefault();
      if (active) lastDragEndedAt = Date.now();
      cleanup();
      return;
    }
    // Pressing Alt (before Alt+Tab) or Meta (before Win+Tab / Win+D) while dragging an asset
    // hands off immediately to native Win32 OLE DoDragDrop so the OS task switcher carries the
    // dragged file cleanly into the destination window.
    if (
      active &&
      opts?.allowOutboundOle !== false &&
      payload.kind === 'assets' &&
      isTauriRuntime() &&
      (ev.key === 'Alt' || ev.key === 'Meta' || (ev.altKey && ev.key === 'Tab'))
    ) {
      launchOleDragOut();
    }
  };

  window.addEventListener('pointermove', onMove, true);
  window.addEventListener('pointerup', onUp, true);
  window.addEventListener('pointercancel', onCancel, true);
  window.addEventListener('keydown', onKeyDown, true);
  window.addEventListener('blur', onWindowBlur);
  window.addEventListener('contextmenu', onCancel, true);
  captureRoot?.addEventListener('pointerleave', onLeaveViewport);
  captureRoot?.addEventListener('mouseleave', onLeaveViewport);
}

/**
 * Floating GPU-composited Fluent 2 Acrylic drag preview overlay rendered at the root of the window.
 */
export const PointerDragGhostLayer: React.FC = () => {
  const drag = useDndStore((s) => s.pointerDrag);
  const pos = useDndStore((s) => s.pointerPos);
  const target = useDndStore((s) => s.pointerTarget);
  const destinationType = useCoordinatorStore((s) => s.destination.type);

  useEffect(() => {
    if (!drag) return;
    const prevUserSelect = document.body.style.userSelect;
    const prevCursor = document.body.style.cursor;
    document.body.style.userSelect = 'none';
    document.body.style.cursor = 'grabbing';
    return () => {
      document.body.style.userSelect = prevUserSelect;
      document.body.style.cursor = prevCursor;
    };
  }, [drag]);

  if (!drag || typeof document === 'undefined') return null;

  const transport = getTransport();
  const targetHint =
    target?.kind === 'folder'
      ? target.zone === 'inside'
        ? `放入「${target.label ?? '文件夹'}」`
        : target.zone === 'before'
          ? `移至「${target.label ?? '文件夹'}」上方`
          : `移至「${target.label ?? '文件夹'}」下方`
      : target?.kind === 'folderRoot'
        ? '移至顶层文件夹'
        : target?.kind === 'inbox'
          ? '移至收件箱'
          : target?.kind === 'trash'
            ? '移入回收站'
            : target?.kind === 'board'
              ? `加入情绪板「${target.label ?? '情绪板'}」`
              : target?.kind === 'assetReorder'
                ? target.zone === 'before'
                  ? `移至「${target.label ?? '此素材'}」之前`
                  : `移至「${target.label ?? '此素材'}」之后`
                : target?.kind === 'moodboardCanvas'
                  ? '放入画布'
                  : null;

  return createPortal(
    <div
      aria-hidden="true"
      style={{
        transform: `translate3d(${Math.round(pos.x + 14)}px, ${Math.round(pos.y + 14)}px, 0)`,
      }}
      className="pointer-events-none fixed top-0 left-0 z-[260] flex flex-col items-start gap-1.5"
    >
      {drag.kind === 'assets' && (
        <div className="win-acrylic rounded-[var(--win-radius-overlay)] p-1.5 flex items-center gap-2 max-w-[240px]">
          <div className="relative h-10 w-10 rounded-[var(--win-radius-control)] overflow-hidden bg-[var(--bg-subtle)] shrink-0">
            <img
              src={transport.thumbnailUrl(drag.previewAssetId, 'grid520')}
              alt=""
              className="w-full h-full object-cover"
            />
            {drag.assetIds.length > 1 && (
              <span className="absolute -top-0.5 -right-0.5 min-w-[18px] h-[18px] px-1 rounded-full bg-[var(--accent)] text-[var(--accent-text)] text-[10px] font-bold inline-flex items-center justify-center charkle-tabular">
                {drag.assetIds.length}
              </span>
            )}
          </div>
          <div className="min-w-0 pr-1.5">
            <div className="text-[12px] font-semibold text-[var(--text-primary)] truncate">
              {drag.assetIds.length > 1 ? `${drag.assetIds.length} 项素材` : drag.title}
            </div>
            <div className="text-[10.5px] text-[var(--text-secondary)] truncate">
              {targetHint ??
                (destinationType === 'allItems'
                  ? '拖至其他素材排序，或拖至文件夹、窗口外'
                  : '拖至文件夹、情绪板或窗口外')}
            </div>
          </div>
        </div>
      )}

      {drag.kind === 'folder' && (
        <div className="win-acrylic rounded-[var(--win-radius-overlay)] px-2.5 py-1.5 flex items-center gap-2 text-[12px] font-medium text-[var(--text-primary)]">
          <Folder16Regular className="w-4 h-4 text-[var(--accent)] shrink-0" />
          <span className="truncate max-w-[160px]">{drag.name}</span>
          {targetHint && (
            <span className="text-[10.5px] text-[var(--accent)] shrink-0">· {targetHint}</span>
          )}
        </div>
      )}

      {drag.kind === 'inspectorCard' && (
        <div className="win-acrylic rounded-[var(--win-radius-overlay)] px-2.5 py-1.5 flex items-center gap-1.5 text-[12px] font-medium text-[var(--text-primary)]">
          <ReOrderDotsVertical16Regular className="w-3.5 h-3.5 text-[var(--text-tertiary)]" />
          <span>{drag.title}</span>
        </div>
      )}

      {(drag.kind === 'candidate' || drag.kind === 'editorialNode') && (
        <div className="win-acrylic rounded-[var(--win-radius-overlay)] px-2.5 py-1.5 flex items-center gap-2 text-[12px] font-medium text-[var(--text-primary)]">
          <Image16Regular className="w-4 h-4 text-[var(--accent)]" />
          <span className="truncate max-w-[180px]">{drag.title}</span>
          {targetHint && <span className="text-[10.5px] text-[var(--accent)]">· {targetHint}</span>}
        </div>
      )}
    </div>,
    document.body,
  );
};
