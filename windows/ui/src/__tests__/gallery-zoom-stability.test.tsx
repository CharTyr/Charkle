import { act, cleanup, render } from '@testing-library/react';
import { afterEach, beforeEach, describe, expect, it, vi } from 'vitest';
import { HorizontalJustifiedView } from '../features/gallery/HorizontalJustifiedView';
import { VerticalMasonryView } from '../features/gallery/VerticalMasonryView';
import {
  MAX_COLUMN_WIDTH,
  MIN_COLUMN_WIDTH,
  canonicalTargetWidth,
  computeVerticalMasonry,
  maxReachableVerticalColumns,
  minReachableVerticalColumns,
  resolveStableScrollViewportWidth,
  verticalColumnCount,
  verticalColumnWidth,
} from '../features/gallery/masonryLayout';
import { useCoordinatorStore } from '../stores';
import type { AssetRecord } from '../types/domain';

async function loadTokensCss(): Promise<string> {
  const fsSpec = 'node:fs';
  const pathSpec = 'node:path';
  const fs = (await import(/* @vite-ignore */ fsSpec)) as {
    readFileSync: (filePath: string, encoding: 'utf8') => string;
  };
  const path = (await import(/* @vite-ignore */ pathSpec)) as {
    resolve: (...segments: string[]) => string;
  };
  const cwd = (globalThis as { process?: { cwd: () => string } }).process?.cwd() ?? '.';
  return fs.readFileSync(path.resolve(cwd, 'src/design-system/tokens.css'), 'utf8');
}

const SAMPLE_RATIOS = [
  0.75, 1.33, 1.77, 0.84, 1.0, 0.625, 1.5, 1.25, 0.8, 1.6, 0.7, 1.4, 1.0, 0.66, 1.77, 1.2, 0.9,
  1.33, 0.75, 1.5,
];

function makeAssets(count: number): AssetRecord[] {
  return Array.from({ length: count }, (_, i) => {
    const ratio = SAMPLE_RATIOS[i % SAMPLE_RATIOS.length];
    const width = 1000;
    const height = Math.round(width / ratio);
    return {
      id: `stab-${i}`,
      contentHash: `hash-stab-${i}`,
      mediaKind: 'image',
      mimeType: 'image/png',
      title: `Asset ${i}`,
      fileName: `asset-${i}.png`,
      notes: '',
      tags: [],
      suggestedTags: [],
      rating: 0,
      pixelWidth: width,
      pixelHeight: height,
      fileSizeBytes: 2048,
      dominantColors: [],
      waveformPeaks: [],
      pinnedOffline: false,
      isLocalOriginalCached: true,
      isTrashed: false,
      createdAt: i,
      updatedAt: i,
      updatedHLC: i,
    };
  });
}

describe('Gallery zoom & scrollbar layout stability (Windows WebView2 anti-oscillation)', () => {
  const originalResizeObserver = globalThis.ResizeObserver;

  beforeEach(() => {
    localStorage.clear();
    useCoordinatorStore.setState({
      destination: { type: 'allItems' },
      layoutMode: 'verticalMasonry',
      cardScale: 236,
      selectedAssetIds: [],
      lastSelectedAssetId: null,
      assetCardFrameOverrides: {},
      resizingAssetCardId: null,
      pendingGalleryReveal: null,
    });
  });

  afterEach(() => {
    cleanup();
    globalThis.ResizeObserver = originalResizeObserver;
    vi.restoreAllMocks();
  });

  it('defines .charkle-scroll-stable with scrollbar-gutter: stable and applies it to both masonry and justified scroll containers', async () => {
    const css = await loadTokensCss();
    expect(css).toMatch(/\.charkle-scroll-stable\s*\{[^}]*scrollbar-gutter:\s*stable/);

    const assets = makeAssets(8);
    const masonry = render(<VerticalMasonryView assets={assets} cardScale={236} topInset={64} />);
    expect(masonry.getByTestId('gallery-masonry-scroll').className).toContain(
      'charkle-scroll-stable',
    );
    masonry.unmount();

    const justified = render(
      <HorizontalJustifiedView assets={assets} cardScale={236} topInset={64} />,
    );
    expect(justified.getByTestId('gallery-justified-scroll').className).toContain(
      'charkle-scroll-stable',
    );
  });

  it('never drops a column from IEEE-754 division rounding across all reachable widths and canonical zoom stops', () => {
    // Specific widths that previously suffered 2.9999999999999996 / 6.999999999999999 floor drops
    // or MAX_VERTICAL_COLUMNS canonical overshoot
    expect(verticalColumnCount(757, verticalColumnWidth(757, 3, 12), 12)).toBe(3);
    expect(verticalColumnCount(1168, verticalColumnWidth(1168, 7, 12), 12)).toBe(7);
    expect(verticalColumnCount(1526, verticalColumnWidth(1526, 6, 12), 12)).toBe(6);
    expect(verticalColumnCount(1413, canonicalTargetWidth(10, 1413, 12), 12)).toBe(10);

    for (let w = 240; w <= 2600; w += 3) {
      const minCols = minReachableVerticalColumns(w, 12);
      const maxCols = maxReachableVerticalColumns(w, 12);
      for (let cols = minCols; cols <= maxCols; cols++) {
        const exactWidth = verticalColumnWidth(w, cols, 12);
        expect(verticalColumnCount(w, exactWidth, 12)).toBe(cols);
        const canonical = canonicalTargetWidth(cols, w, 12);
        expect(canonical).toBeGreaterThanOrEqual(MIN_COLUMN_WIDTH);
        expect(canonical).toBeLessThanOrEqual(MAX_COLUMN_WIDTH);
        expect(verticalColumnCount(w, canonical, 12)).toBe(cols);
      }
    }

    // Forced column count keeps computeVerticalMasonry strictly aligned with discreteColumns
    const assets = makeAssets(15);
    const forced = computeVerticalMasonry(assets, 1168, 156, 12, 64, 44, undefined, 7);
    expect(forced.columnCount).toBe(7);
  });

  it('latches classic scrollbar width so clientWidth cannot rebound upward when scrollbar hides', () => {
    // Initial: no scrollbar (outer=1000, client=1000)
    const step0 = resolveStableScrollViewportWidth({
      clientWidth: 1000,
      offsetWidth: 1000,
      prevReservedScrollbarWidth: 0,
    });
    expect(step0).toEqual({ stableClientWidth: 1000, reservedScrollbarWidth: 0 });

    // Scrollbar appears (outer=1000, client=989 -> 11px classic thin scrollbar)
    const step1 = resolveStableScrollViewportWidth({
      clientWidth: 989,
      offsetWidth: 1000,
      prevReservedScrollbarWidth: step0.reservedScrollbarWidth,
    });
    expect(step1).toEqual({ stableClientWidth: 989, reservedScrollbarWidth: 11 });

    // Scrollbar disappears because narrower cards became slightly shorter (outer=1000, client=1000):
    // latched gutter keeps stableClientWidth at 989 so overflow is never re-triggered!
    const step2 = resolveStableScrollViewportWidth({
      clientWidth: 1000,
      offsetWidth: 1000,
      prevReservedScrollbarWidth: step1.reservedScrollbarWidth,
    });
    expect(step2).toEqual({ stableClientWidth: 989, reservedScrollbarWidth: 11 });

    // Window grows to 1200 -> still cleanly reserves 11px gutter
    const step3 = resolveStableScrollViewportWidth({
      clientWidth: 1200,
      offsetWidth: 1200,
      prevReservedScrollbarWidth: step2.reservedScrollbarWidth,
    });
    expect(step3).toEqual({ stableClientWidth: 1189, reservedScrollbarWidth: 11 });

    // jsdom fallback where offsetWidth is unmocked (0) keeps clientWidth intact
    const jsdomFallback = resolveStableScrollViewportWidth({
      clientWidth: 800,
      offsetWidth: 0,
      prevReservedScrollbarWidth: 0,
    });
    expect(jsdomFallback).toEqual({ stableClientWidth: 800, reservedScrollbarWidth: 0 });
  });

  it.each([
    {
      label: 'VerticalMasonryView column-flip boundary (1200x650, 15 items, scale=140)',
      mode: 'vertical' as const,
      outerW: 1200,
      viewH: 650,
      count: 15,
      cardScale: 140,
      scrollbarWidth: 11,
    },
    {
      label: 'VerticalMasonryView same-column threshold (780x760, 20 items, scale=130)',
      mode: 'vertical' as const,
      outerW: 780,
      viewH: 760,
      count: 20,
      cardScale: 130,
      scrollbarWidth: 11,
    },
    {
      label: 'HorizontalJustifiedView row-height threshold (780x900, 18 items, scale=145)',
      mode: 'justified' as const,
      outerW: 780,
      viewH: 900,
      count: 18,
      cardScale: 145,
      scrollbarWidth: 11,
    },
  ])(
    'converges without oscillating when simulating Chromium classic scrollbar toggle: $label',
    ({ mode, outerW, viewH, count, cardScale, scrollbarWidth }) => {
      const observers: Array<{ target: Element; cb: ResizeObserverCallback }> = [];
      globalThis.ResizeObserver = class MockResizeObserver {
        private cb: ResizeObserverCallback;
        constructor(cb: ResizeObserverCallback) {
          this.cb = cb;
        }
        observe(target: Element) {
          observers.push({ target, cb: this.cb });
        }
        unobserve() {}
        disconnect() {}
      } as unknown as typeof ResizeObserver;

      const assets = makeAssets(count);
      const { getByTestId } = render(
        mode === 'vertical' ? (
          <VerticalMasonryView assets={assets} cardScale={cardScale} topInset={64} bottomInset={44} />
        ) : (
          <HorizontalJustifiedView
            assets={assets}
            cardScale={cardScale}
            topInset={64}
            bottomInset={44}
          />
        ),
      );

      const scrollEl = getByTestId(
        mode === 'vertical' ? 'gallery-masonry-scroll' : 'gallery-justified-scroll',
      ) as HTMLDivElement;
      const contentEl = scrollEl.firstElementChild as HTMLDivElement;

      let currentClientW = outerW;
      Object.defineProperty(scrollEl, 'offsetWidth', {
        configurable: true,
        get: () => outerW,
      });
      Object.defineProperty(scrollEl, 'clientWidth', {
        configurable: true,
        get: () => currentClientW,
      });
      Object.defineProperty(scrollEl, 'clientHeight', {
        configurable: true,
        get: () => viewH,
      });

      const triggerResize = () => {
        act(() => {
          for (const entry of observers) {
            if (entry.target === scrollEl) {
              entry.cb([], {} as ResizeObserver);
            }
          }
        });
      };

      // Initial measurement at outerW (no scrollbar yet)
      triggerResize();

      // Simulate up to 16 frames of Chromium classic scrollbar toggling:
      // if contentHeight > viewH -> scrollbar consumes scrollbarWidth; else -> disappears.
      const heightHistory: number[] = [];
      let transitions = 0;
      let prevHeight = Number.parseFloat(contentEl.style.height);
      heightHistory.push(prevHeight);

      for (let frame = 0; frame < 16; frame++) {
        const overflows = prevHeight > viewH;
        const nextClientW = overflows ? outerW - scrollbarWidth : outerW;
        if (nextClientW !== currentClientW) {
          currentClientW = nextClientW;
          triggerResize();
        }
        const nextHeight = Number.parseFloat(contentEl.style.height);
        if (nextHeight !== prevHeight) {
          transitions += 1;
        }
        heightHistory.push(nextHeight);
        prevHeight = nextHeight;
      }

      // Must settle permanently within <= 2 transitions (never oscillating across frames)
      expect(transitions).toBeLessThanOrEqual(2);
      const tail = heightHistory.slice(-6);
      expect(new Set(tail).size).toBe(1);
    },
  );

  it('does not trigger spurious zoom FLIP animations on container width resize, while preserving zoom FLIP on cardScale changes', () => {
    const observers: Array<{ target: Element; cb: ResizeObserverCallback }> = [];
    globalThis.ResizeObserver = class MockResizeObserver {
      private cb: ResizeObserverCallback;
      constructor(cb: ResizeObserverCallback) {
        this.cb = cb;
      }
      observe(target: Element) {
        observers.push({ target, cb: this.cb });
      }
      unobserve() {}
      disconnect() {}
    } as unknown as typeof ResizeObserver;

    const animateSpy = vi.fn(() => ({ cancel: vi.fn() }) as unknown as Animation);
    const originalAnimate = HTMLElement.prototype.animate;
    HTMLElement.prototype.animate = animateSpy;

    try {
      const assets = makeAssets(12);
      const { getByTestId, rerender } = render(
        <VerticalMasonryView assets={assets} cardScale={220} topInset={64} bottomInset={44} />,
      );

      const scrollEl = getByTestId('gallery-masonry-scroll') as HTMLDivElement;
      let width = 1100;
      Object.defineProperty(scrollEl, 'offsetWidth', { configurable: true, get: () => width });
      Object.defineProperty(scrollEl, 'clientWidth', { configurable: true, get: () => width });
      Object.defineProperty(scrollEl, 'clientHeight', { configurable: true, get: () => 800 });

      const triggerResize = () => {
        act(() => {
          for (const entry of observers) {
            if (entry.target === scrollEl) entry.cb([], {} as ResizeObserver);
          }
        });
      };

      triggerResize();
      animateSpy.mockClear();

      // Container width resize crosses column count (4 -> 3) -> must NOT fire zoom FLIP
      width = 760;
      triggerResize();
      expect(animateSpy).not.toHaveBeenCalled();

      // Explicit zoom scale change (3 -> 2) at steady width -> MUST fire Photos-style zoom FLIP
      rerender(
        <VerticalMasonryView assets={assets} cardScale={360} topInset={64} bottomInset={44} />,
      );
      expect(animateSpy).toHaveBeenCalled();
    } finally {
      HTMLElement.prototype.animate = originalAnimate;
    }
  });
});
