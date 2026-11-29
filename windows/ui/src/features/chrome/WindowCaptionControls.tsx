import React, { useCallback, useEffect, useRef } from 'react';
import {
  Dismiss16Regular,
  Maximize16Regular,
  SquareMultiple16Regular,
  Subtract16Regular,
} from '@fluentui/react-icons';
import { getTransport } from '../../api/transport';
import { useCoordinatorStore } from '../../stores';

type MaximizeRectReporter = () => void;

/**
 * Active-owner stack for Win32 `HTMAXBUTTON` Snap Layouts hit-test rect reporting.
 * When a full-window overlay (e.g. Quick Look) mounts its own caption controls above
 * the main `Titlebar`, it becomes the sole active reporter; on unmount, ownership
 * returns cleanly to the underlying `Titlebar` instead of clearing the rect to `null`.
 */
const activeMaximizeReporters: MaximizeRectReporter[] = [];

export function reportActiveMaximizeButtonRect(): void {
  const top = activeMaximizeReporters[activeMaximizeReporters.length - 1];
  top?.();
}

/**
 * Shared window maximize/restore helper used by titlebar double-click handlers
 * and the Maximize/Restore caption button.
 */
export async function toggleWindowMaximizeWithSync(): Promise<boolean | null> {
  try {
    const next = await getTransport().windowToggleMaximize();
    useCoordinatorStore.getState().setWindowMaximized(next);
    requestAnimationFrame(reportActiveMaximizeButtonRect);
    return next;
  } catch {
    // Ignored outside desktop window host
    return null;
  }
}

export interface WindowCaptionControlsProps {
  /** Optional parent titlebar element whose resizes should re-report the maximize rect. */
  observeRef?: React.RefObject<HTMLElement | null>;
  /** Serialized layout key that triggers an immediate maximize-button rect sync on change. */
  syncKey?: string;
  /** Optional `data-testid` prefix for deterministic test targeting. */
  testIdPrefix?: string;
}

/**
 * Native 46×40px × 3 Windows 11 Caption Controls (Minimize / Maximize-Restore / Close)
 * with coordinated `HTMAXBUTTON` Snap Layouts rect reporting.
 */
export const WindowCaptionControls: React.FC<WindowCaptionControlsProps> = ({
  observeRef,
  syncKey = '',
  testIdPrefix,
}) => {
  const isMaximized = useCoordinatorStore((s) => s.windowMaximized);
  const setIsMaximized = useCoordinatorStore((s) => s.setWindowMaximized);
  const maxBtnRef = useRef<HTMLButtonElement | null>(null);

  const reportMaximizeRect = useCallback(() => {
    const el = maxBtnRef.current;
    if (!el) return;
    const rect = el.getBoundingClientRect();
    const dpr = window.devicePixelRatio || 1;
    void getTransport().setMaximizeButtonRect({
      x: Math.round(rect.left * dpr),
      y: Math.round(rect.top * dpr),
      width: Math.round(rect.width * dpr),
      height: Math.round(rect.height * dpr),
    });
  }, []);

  useEffect(() => {
    const guardedReport = () => {
      if (activeMaximizeReporters[activeMaximizeReporters.length - 1] !== guardedReport) {
        return;
      }
      reportMaximizeRect();
    };

    activeMaximizeReporters.push(guardedReport);

    void getTransport()
      .windowIsMaximized()
      .then((val) => setIsMaximized(val))
      .catch(() => {});

    guardedReport();

    const headerEl = observeRef?.current ?? null;
    const maxEl = maxBtnRef.current;
    let observer: ResizeObserver | null = null;
    if (typeof ResizeObserver !== 'undefined') {
      observer = new ResizeObserver(guardedReport);
      if (headerEl) observer.observe(headerEl);
      if (maxEl) observer.observe(maxEl);
    }

    let resizeTimer: number | null = null;
    const handleResize = () => {
      guardedReport();
      if (resizeTimer !== null) {
        window.clearTimeout(resizeTimer);
      }
      resizeTimer = window.setTimeout(() => {
        resizeTimer = null;
        void getTransport()
          .windowIsMaximized()
          .then((val) => setIsMaximized(val))
          .catch(() => {});
      }, 120);
    };
    window.addEventListener('resize', handleResize);

    return () => {
      if (resizeTimer !== null) {
        window.clearTimeout(resizeTimer);
      }
      observer?.disconnect();
      window.removeEventListener('resize', handleResize);

      const idx = activeMaximizeReporters.lastIndexOf(guardedReport);
      if (idx >= 0) {
        activeMaximizeReporters.splice(idx, 1);
      }
      const nextOwner = activeMaximizeReporters[activeMaximizeReporters.length - 1];
      if (nextOwner) {
        nextOwner();
      } else {
        void getTransport().setMaximizeButtonRect(null);
      }
    };
  }, [observeRef, reportMaximizeRect, setIsMaximized]);

  useEffect(() => {
    const raf = requestAnimationFrame(reportActiveMaximizeButtonRect);
    return () => cancelAnimationFrame(raf);
  }, [syncKey]);

  return (
    <div data-tauri-drag-region="false" className="flex items-stretch h-full shrink-0">
      <button
        type="button"
        data-tauri-drag-region="false"
        data-testid={testIdPrefix ? `${testIdPrefix}-minimize-btn` : undefined}
        aria-label="最小化"
        onClick={() => void getTransport().windowMinimize()}
        className="w-[46px] h-[40px] inline-flex items-center justify-center text-[var(--text-secondary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] hover:text-[var(--text-primary)] cursor-pointer transition-colors duration-[83ms]"
      >
        <Subtract16Regular className="w-3.5 h-3.5" />
      </button>

      <button
        ref={maxBtnRef}
        type="button"
        data-tauri-drag-region="false"
        data-testid={testIdPrefix ? `${testIdPrefix}-maximize-btn` : undefined}
        aria-label={isMaximized ? '还原窗口' : '最大化'}
        onClick={() => void toggleWindowMaximizeWithSync()}
        className="w-[46px] h-[40px] inline-flex items-center justify-center text-[var(--text-secondary)] hover:bg-[var(--win-subtle-hover)] active:bg-[var(--win-subtle-active)] hover:text-[var(--text-primary)] cursor-pointer transition-colors duration-[83ms]"
      >
        {isMaximized ? (
          <SquareMultiple16Regular className="w-3.5 h-3.5" />
        ) : (
          <Maximize16Regular className="w-3.5 h-3.5" />
        )}
      </button>

      <button
        type="button"
        data-tauri-drag-region="false"
        data-testid={testIdPrefix ? `${testIdPrefix}-close-window-btn` : undefined}
        aria-label="关闭窗口"
        onClick={() => void getTransport().windowClose()}
        className="w-[46px] h-[40px] inline-flex items-center justify-center text-[var(--text-secondary)] hover:bg-[#C42B1C] active:bg-[#B22719] hover:text-white cursor-pointer transition-colors duration-[83ms]"
      >
        <Dismiss16Regular className="w-3.5 h-3.5" />
      </button>
    </div>
  );
};
