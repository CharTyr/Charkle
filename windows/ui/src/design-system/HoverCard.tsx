import React, { useCallback, useEffect, useId, useState } from 'react';
import { PreviewCard as BasePreviewCard } from '@base-ui/react/preview-card';
import {
  HOVER_TIMINGS,
  sharedHoverCardCoordinator,
  type HoverCardCoordinator,
} from './hoverIntent';

export interface HoverCardProps {
  /** Rich card body rendered inside the `.win-acrylic` hover card surface. */
  content: React.ReactNode;
  side?: 'top' | 'bottom' | 'left' | 'right';
  align?: 'start' | 'center' | 'end';
  sideOffset?: number;
  /** Override cold open dwell (defaults to locked 700ms). */
  openDelay?: number;
  /** Override leave close grace (defaults to locked 300ms). */
  closeDelay?: number;
  disabled?: boolean;
  className?: string;
  /** Optional coordinator injection for isolated unit tests. */
  coordinator?: HoverCardCoordinator;
  children: React.ReactElement;
}

/**
 * Tier-2 Fluent 2 Hover Card built on `@base-ui/react/preview-card`:
 * - 700ms cold open dwell + 90ms pointer velocity gate (`<= 0.1 px/ms`, fast sweeps ignored)
 * - 300ms leave close grace with full-width invisible pointer bridge across `sideOffset`
 * - 60ms slow-rest sibling swap when warm
 * - 200ms fade + 4px drop in / 120ms fade out (opacity-only under reduced motion)
 * - Instant close on Escape or outside press; never triggers on coarse touch pointers
 */
export const HoverCard: React.FC<HoverCardProps> = ({
  content,
  side = 'bottom',
  align = 'center',
  sideOffset = 8,
  openDelay = HOVER_TIMINGS.hoverCardOpenMs,
  closeDelay = HOVER_TIMINGS.hoverCardCloseGraceMs,
  disabled = false,
  className = '',
  coordinator = sharedHoverCardCoordinator,
  children,
}) => {
  const cardId = useId();
  const [open, setOpen] = useState(false);

  useEffect(() => {
    if (disabled && open) {
      coordinator.closeImmediate(cardId);
    }
  }, [disabled, open, coordinator, cardId]);

  useEffect(() => {
    return () => {
      coordinator.closeImmediate(cardId);
    };
  }, [coordinator, cardId]);

  useEffect(() => {
    if (!open) return;
    const handleKeyDown = (e: KeyboardEvent) => {
      if (e.key === 'Escape') {
        coordinator.closeImmediate(cardId);
      }
    };
    window.addEventListener('keydown', handleKeyDown, true);
    return () => window.removeEventListener('keydown', handleKeyDown, true);
  }, [open, coordinator, cardId]);

  const handleOpenChange = useCallback(
    (next: boolean, details?: { reason?: string }) => {
      if (!next) {
        if (
          details?.reason === 'escape-key' ||
          details?.reason === 'outside-press' ||
          details?.reason === 'trigger-press'
        ) {
          coordinator.closeImmediate(cardId);
          return;
        }
        setOpen(false);
      } else if (!disabled) {
        setOpen(true);
      }
    },
    [coordinator, cardId, disabled],
  );

  if (disabled || content === null || content === undefined) {
    return children;
  }

  type TriggerElementProps = {
    onPointerEnter?: React.PointerEventHandler<HTMLElement>;
    onPointerMove?: React.PointerEventHandler<HTMLElement>;
    onPointerLeave?: React.PointerEventHandler<HTMLElement>;
    onPointerDown?: React.PointerEventHandler<HTMLElement>;
  };

  const childProps = (children.props ?? {}) as TriggerElementProps;
  const triggerElement = React.cloneElement(children as React.ReactElement<TriggerElementProps>, {
    onPointerEnter: (e: React.PointerEvent<HTMLElement>) => {
      childProps.onPointerEnter?.(e);
      if (e.pointerType === 'touch') return;
      coordinator.enterTrigger(cardId, e.clientX, e.clientY, setOpen, openDelay);
    },
    onPointerMove: (e: React.PointerEvent<HTMLElement>) => {
      childProps.onPointerMove?.(e);
      if (e.pointerType === 'touch') return;
      coordinator.moveTrigger(cardId, e.clientX, e.clientY, openDelay);
    },
    onPointerLeave: (e: React.PointerEvent<HTMLElement>) => {
      childProps.onPointerLeave?.(e);
      if (e.pointerType === 'touch') return;
      coordinator.leave(cardId, closeDelay);
    },
    onPointerDown: (e: React.PointerEvent<HTMLElement>) => {
      childProps.onPointerDown?.(e);
      coordinator.closeImmediate(cardId);
    },
  });

  return (
    <BasePreviewCard.Root open={open} onOpenChange={handleOpenChange}>
      <BasePreviewCard.Trigger
        delay={openDelay}
        closeDelay={closeDelay}
        render={triggerElement}
      />
      <BasePreviewCard.Portal>
        <BasePreviewCard.Positioner
          side={side}
          align={align}
          sideOffset={sideOffset}
          collisionPadding={10}
          positionMethod="fixed"
          className="z-[205] outline-none"
        >
          <BasePreviewCard.Popup
            style={
              {
                '--win-hovercard-offset': `${sideOffset}px`,
              } as React.CSSProperties
            }
            onPointerEnter={(e) => {
              if (e.pointerType === 'touch') return;
              coordinator.enterPopup(cardId);
            }}
            onPointerLeave={(e) => {
              if (e.pointerType === 'touch') return;
              coordinator.leave(cardId, closeDelay);
            }}
            onMouseDown={(e) => e.stopPropagation()}
            className={[
              'win-acrylic win-hovercard-popup relative p-3 max-w-[320px]',
              'rounded-[var(--win-radius-overlay)] text-[var(--text-primary)] outline-none',
              className,
            ]
              .filter(Boolean)
              .join(' ')}
          >
            {content}
          </BasePreviewCard.Popup>
        </BasePreviewCard.Positioner>
      </BasePreviewCard.Portal>
    </BasePreviewCard.Root>
  );
};
