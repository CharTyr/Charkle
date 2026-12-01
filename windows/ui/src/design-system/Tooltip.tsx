import React, { useCallback, useRef, useState } from 'react';
import { Tooltip as BaseTooltip } from '@base-ui/react/tooltip';
import { HOVER_TIMINGS } from './hoverIntent';

export interface TooltipProviderProps {
  /** Initial hover delay in ms (Win11 / macOS standard: 500ms). */
  delay?: number;
  /** Delay before closing after pointer leaves in ms (0ms immediate). */
  closeDelay?: number;
  /** Window in ms during which adjacent tooltips open instantaneously (400ms). */
  timeout?: number;
  children: React.ReactNode;
}

export const TooltipProvider: React.FC<TooltipProviderProps> = ({
  delay = HOVER_TIMINGS.tooltipOpenMs,
  closeDelay = HOVER_TIMINGS.tooltipCloseMs,
  timeout = HOVER_TIMINGS.tooltipWarmWindowMs,
  children,
}) => (
  <BaseTooltip.Provider delay={delay} closeDelay={closeDelay} timeout={timeout}>
    {children}
  </BaseTooltip.Provider>
);

export interface TooltipProps {
  content: React.ReactNode;
  shortcut?: string;
  side?: 'top' | 'bottom' | 'left' | 'right';
  align?: 'start' | 'center' | 'end';
  sideOffset?: number;
  delay?: number;
  disabled?: boolean;
  className?: string;
  children: React.ReactElement;
}

/**
 * Tier-1 Fluent 2 Desktop Label Tooltip built on `@base-ui/react/tooltip`:
 * - Single timer authority via `TooltipProvider` (`500ms` open / `0ms` close / `400ms` warm swap)
 * - Press hides immediately and suppresses re-opening until pointer leaves
 * - Guards coarse touch inputs so taps never leave sticky tooltips
 * - Pure opacity 140ms fade-in / 60ms fade-out / 0ms instant neighbor switch (`[data-instant]`)
 */
export const Tooltip: React.FC<TooltipProps> = ({
  content,
  shortcut,
  side = 'bottom',
  align = 'center',
  sideOffset = 6,
  delay,
  disabled = false,
  className = '',
  children,
}) => {
  const [open, setOpen] = useState(false);
  const suppressedUntilLeaveRef = useRef(false);
  const lastPointerTypeRef = useRef<string>('mouse');

  const handleOpenChange = useCallback(
    (next: boolean, details?: { reason?: string }) => {
      if (!next) {
        if (details?.reason === 'trigger-press') {
          suppressedUntilLeaveRef.current = true;
        }
        setOpen(false);
        return;
      }
      if (disabled) return;
      if (details?.reason === 'trigger-hover') {
        if (lastPointerTypeRef.current === 'touch') return;
        if (suppressedUntilLeaveRef.current) return;
      }
      setOpen(true);
    },
    [disabled],
  );

  if (disabled || content === null || content === undefined || content === '') {
    return children;
  }

  type TriggerElementProps = {
    onPointerEnter?: React.PointerEventHandler<HTMLElement>;
    onPointerDown?: React.PointerEventHandler<HTMLElement>;
    onPointerLeave?: React.PointerEventHandler<HTMLElement>;
    onBlur?: React.FocusEventHandler<HTMLElement>;
  };

  const childProps = (children.props ?? {}) as TriggerElementProps;
  const triggerElement = React.cloneElement(children as React.ReactElement<TriggerElementProps>, {
    onPointerEnter: (e: React.PointerEvent<HTMLElement>) => {
      lastPointerTypeRef.current = e.pointerType || 'mouse';
      childProps.onPointerEnter?.(e);
    },
    onPointerDown: (e: React.PointerEvent<HTMLElement>) => {
      lastPointerTypeRef.current = e.pointerType || 'mouse';
      suppressedUntilLeaveRef.current = true;
      setOpen(false);
      childProps.onPointerDown?.(e);
    },
    onPointerLeave: (e: React.PointerEvent<HTMLElement>) => {
      suppressedUntilLeaveRef.current = false;
      childProps.onPointerLeave?.(e);
    },
    onBlur: (e: React.FocusEvent<HTMLElement>) => {
      suppressedUntilLeaveRef.current = false;
      childProps.onBlur?.(e);
    },
  });

  return (
    <BaseTooltip.Root
      open={open}
      onOpenChange={handleOpenChange}
      disableHoverablePopup
    >
      <BaseTooltip.Trigger delay={delay} render={triggerElement} />
      <BaseTooltip.Portal>
        <BaseTooltip.Positioner
          side={side}
          align={align}
          sideOffset={sideOffset}
          collisionPadding={8}
          positionMethod="fixed"
          className="z-[220] pointer-events-none"
        >
          <BaseTooltip.Popup
            className={[
              'win-tooltip-popup inline-flex items-center gap-2 px-2.5 py-1 max-w-[280px]',
              'rounded-[var(--win-radius-control)] bg-[var(--bg-elevated)] text-[var(--text-primary)]',
              'border border-[var(--win-stroke-flyout)] shadow-[0_4px_14px_rgba(0,0,0,0.16)]',
              'text-[12px] leading-[16px] font-normal select-none',
              className,
            ]
              .filter(Boolean)
              .join(' ')}
          >
            <span className="truncate">{content}</span>
            {shortcut && (
              <kbd className="px-1 py-[1px] rounded-[3px] bg-[var(--bg-subtle)] text-[10.5px] leading-[14px] text-[var(--text-tertiary)] charkle-mono shrink-0">
                {shortcut}
              </kbd>
            )}
          </BaseTooltip.Popup>
        </BaseTooltip.Positioner>
      </BaseTooltip.Portal>
    </BaseTooltip.Root>
  );
};
