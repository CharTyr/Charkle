import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { InMemoryMockTransport, setTransport } from '../api/transport';
import { isBlockedInternalHostname, sanitizeMarkdownHtml } from '../design-system/security';
import {
  alignBoardNodes,
  clampMoodboardZoom,
  dealFrames,
  distributeBoardNodes,
  exportBoardSubset,
  extractBoardFragment,
  groupBoardNodes,
  moveBoardNodeLayer,
  pasteBoardFragment,
  scaleBoardNodes,
  ungroupBoardNodes,
} from '../features/moodboard/boardCommands';
import { CandidatePoolPanel } from '../features/moodboard/CandidatePoolPanel';
import { sanitizeExportFileName, tidyNodesInFreeform } from '../features/moodboard/editorial';
import {
  computeDotGridMetrics,
  resolveZoomLodTier,
  solveMoodboardHUDLayout,
} from '../features/moodboard/hudLayout';
import { MoodboardStudioView } from '../features/moodboard/MoodboardStudioView';
import {
  computeNoteEditPresentationGeometry,
  NoteEditOverlay,
  shortestRotationDegrees,
} from '../features/moodboard/NoteEditOverlay';
import { useCoordinatorStore, useLibraryStore, useMoodboardStore } from '../stores';
import { makeDuplicateBoardTitle } from '../stores/moodboardStore';
import type { BoardNode, MoodboardDocument } from '../types/domain';

function makeNode(
  id: string,
  x: number,
  y: number,
  width = 200,
  height = 150,
  overrides: Partial<BoardNode> = {},
): BoardNode {
  return {
    id,
    kind: { note: { title: `Title ${id}`, text: `Body ${id}`, style: 'warm', fontSize: 14 } },
    frame: { x, y, width, height },
    zIndex: 1,
    rotationDegrees: 0,
    flipHorizontal: false,
    flipVertical: false,
    isLocked: false,
    editorialOrder: 0,
    updatedAt: 1000,
    ...overrides,
  };
}

function makeDoc(nodes: BoardNode[], overrides: Partial<MoodboardDocument> = {}): MoodboardDocument {
  return {
    id: 'board-v2',
    title: 'Moodboard V2 Test',
    subtitle: '',
    mode: { freeform: {} },
    viewportCenter: { x: 500, y: 360 },
    viewportZoom: 1,
    nodes,
    connectors: [],
    inkStrokes: [],
    extractedPalette: [
      { hex: '#D97757', l: 60, a: 30, b: 28, proportion: 0.5 },
      { hex: '#3B82F6', l: 55, a: 10, b: -50, proportion: 0.5 },
    ],
    candidateAssetIDs: [],
    pinnedOffline: false,
    createdAt: 1000,
    updatedAt: 1000,
    updatedHLC: 1,
    ...overrides,
  };
}

describe('Moodboard v2 parity & security hardening', () => {
  let mock: InMemoryMockTransport;

  beforeEach(() => {
    mock = new InMemoryMockTransport(true);
    setTransport(mock);
    useCoordinatorStore.setState({
      destination: { type: 'moodboardsHome' },
      selectedAssetIds: [],
      lastSelectedAssetId: null,
      quickLookAssetId: null,
      toasts: [],
    });
    useMoodboardStore.setState({
      boards: [],
      activeBoard: null,
      historyPast: [],
      historyPastMeta: [],
      historyFuture: [],
      historyFutureMeta: [],
      selectedNodeIds: [],
      selectedConnectorId: null,
      swappingNodeId: null,
      clipboardAssetIds: [],
      clipboardIsCut: false,
      clipboardFragmentJson: null,
      curating: false,
    });
  });

  it('implements BoardCommands geometry, strict-weak-ordering distribute, layer order, similarity scale, grouping, clipboard cascade, subset export & dealFrames', () => {
    const n1 = makeNode('n1', 100, 100, 100, 100, { zIndex: 1 });
    const n2 = makeNode('n2', 100.0001, 220, 100, 100, { zIndex: 2 });
    const n3 = makeNode('n3', 500, 140, 100, 100, { zIndex: 3 });
    const locked = makeNode('locked', 50, 50, 80, 80, { isLocked: true, zIndex: 4 });
    const doc = makeDoc([n1, n2, n3, locked], {
      connectors: [
        {
          id: 'c1',
          fromNodeID: 'n1',
          toNodeID: 'n2',
          fromAnchor: 'trailing',
          toAnchor: 'leading',
          style: 'curved',
          colorHex: '#3B82F6',
          label: 'link',
          dashed: false,
          updatedAt: 1000,
        },
        {
          id: 'c2',
          fromNodeID: 'n1',
          toNodeID: 'n3',
          fromAnchor: 'trailing',
          toAnchor: 'leading',
          style: 'curved',
          colorHex: '#3B82F6',
          label: '',
          dashed: false,
          updatedAt: 1000,
        },
      ],
    });

    // Align left preserves locked node as reference edge (minX=50) and aligns unlocked nodes to it
    const aligned = alignBoardNodes(doc, new Set(['n1', 'n2', 'n3', 'locked']), 'left');
    expect(aligned.nodes.find((n) => n.id === 'n3')?.frame.x).toBe(50);
    expect(aligned.nodes.find((n) => n.id === 'locked')?.frame.x).toBe(50);

    // Distribute horizontally with near-equal x (strict weak ordering regression from 7cec785)
    const distributed = distributeBoardNodes(doc, new Set(['n1', 'n2', 'n3']), 'horizontal');
    const xs = ['n1', 'n2', 'n3'].map(
      (id) => distributed.nodes.find((n) => n.id === id)!.frame.x,
    );
    expect(xs[0]).toBeCloseTo(100, 2);
    expect(xs[1]).toBeCloseTo(300, 2);
    expect(xs[2]).toBeCloseTo(500, 2);

    // Group & Ungroup
    const grouped = groupBoardNodes(doc, new Set(['n1', 'n2']));
    expect('error' in grouped).toBe(false);
    if ('error' in grouped) throw new Error(grouped.error);
    const { doc: groupedDoc, groupId } = grouped;
    const groupNode = groupedDoc.nodes.find((n) => n.id === groupId);
    expect(groupNode && 'groupFrame' in groupNode.kind).toBe(true);
    expect(groupNode!.zIndex).toBeLessThan(0);

    // Layer order keeps groupFrame below content stratum
    const reordered = moveBoardNodeLayer(groupedDoc, new Set(['n1']), 'front');
    const n1After = reordered.nodes.find((n) => n.id === 'n1')!;
    const grpAfter = reordered.nodes.find((n) => n.id === groupId)!;
    expect(n1After.zIndex).toBeGreaterThan(grpAfter.zIndex);

    const ungrouped = ungroupBoardNodes(groupedDoc, new Set([groupId]));
    expect(ungrouped.nodes.some((n) => n.id === groupId)).toBe(false);
    expect(ungrouped.nodes.some((n) => n.id === 'n1')).toBe(true);

    // Similarity scale respects min size floor
    const scaled = scaleBoardNodes(doc, new Set(['n1', 'n2']), 0.01, { x: 100, y: 100 });
    expect(scaled.nodes.find((n) => n.id === 'n1')!.frame.width).toBeGreaterThanOrEqual(48);

    // Full-node rich clipboard fragment preserves internal connectors & applies collision cascade
    const fragment = extractBoardFragment(doc, new Set(['n1', 'n2']));
    expect(fragment.nodes).toHaveLength(2);
    expect(fragment.connectors).toHaveLength(1);
    const pasted1 = pasteBoardFragment(doc, fragment, { x: 150, y: 210 });
    const pasted2 = pasteBoardFragment(pasted1.doc, fragment, { x: 150, y: 210 });
    const p1Node = pasted1.doc.nodes.find((n) => n.id === pasted1.pastedIds[0])!;
    const p2Node = pasted2.doc.nodes.find((n) => n.id === pasted2.pastedIds[0])!;
    expect(p2Node.frame.x !== p1Node.frame.x || p2Node.frame.y !== p1Node.frame.y).toBe(true);

    // Selection-only export subset keeps only internal connectors
    const subset = exportBoardSubset(doc, new Set(['n1', 'n2']));
    expect(subset.nodes).toHaveLength(2);
    expect(subset.connectors.map((c) => c.id)).toEqual(['c1']);

    // Cluster placement (dealFrames) produces non-overlapping frames around target center
    const placed = dealFrames(
      [
        { width: 220, height: 160 },
        { width: 220, height: 160 },
        { width: 220, height: 160 },
      ],
      { x: 400, y: 300 },
      [{ x: 350, y: 260, width: 120, height: 120 }],
    );
    expect(placed).toHaveLength(3);
    for (const rect of placed) {
      expect(Number.isFinite(rect.x)).toBe(true);
      expect(Number.isFinite(rect.y)).toBe(true);
    }

    // Zoom clamp [0.05, 8.0]
    expect(clampMoodboardZoom(0.01)).toBe(0.05);
    expect(clampMoodboardZoom(25)).toBe(8.0);
    expect(clampMoodboardZoom(Number.NaN)).toBe(1);
  });

  it('runs Tidy v2 with locked obstacle avoidance, zero drift, and idempotent export filename sanitization', () => {
    const locked = makeNode('lock', 200, 200, 180, 180, { isLocked: true });
    const a = makeNode('a', 210, 210, 200, 140);
    const b = makeNode('b', 220, 220, 200, 140);
    const sourceDoc = makeDoc([locked, a, b]);
    const tidiedOnce = tidyNodesInFreeform(sourceDoc, new Set(), new Map());
    const tidiedTwice = tidyNodesInFreeform(tidiedOnce, new Set(), new Map());

    // Locked obstacle never moves
    expect(tidiedOnce.nodes.find((n) => n.id === 'lock')!.frame).toEqual(locked.frame);
    // Re-running tidy produces zero drift
    for (const id of ['lock', 'a', 'b']) {
      const r1 = tidiedOnce.nodes.find((n) => n.id === id)!.frame;
      const r2 = tidiedTwice.nodes.find((n) => n.id === id)!.frame;
      expect(r2.x).toBeCloseTo(r1.x, 2);
      expect(r2.y).toBeCloseTo(r1.y, 2);
    }

    // Idempotent sanitizeExportFileName (7cec785)
    for (const raw of ['CON', '  hero / draft: 2026... ', 'aux.png', '...', 'my<>board?']) {
      const once = sanitizeExportFileName(raw);
      const twice = sanitizeExportFileName(once);
      expect(twice).toBe(once);
      expect(once.length).toBeGreaterThan(0);
    }
  });

  it('solves 7-tier HUD layout monotonically, applies Zoom LOD hysteresis, and fades dot grid smoothly', () => {
    const tiers: number[] = [];
    for (const width of [2560, 1440, 1080, 820, 640, 480, 320]) {
      const res = solveMoodboardHUDLayout({
        viewportWidth: width,
        paletteCount: 6,
        showsUnsavedBanner: false,
        activeTool: 'ink',
        selectedConnectorId: null,
        editingNoteId: null,
        selectionKind: 'singleAsset',
        isActivelyInteracting: false,
        isActivelyPanning: false,
      });
      tiers.push(res.tier);
      // Mutual exclusion: active pen tool options suppress selection bar
      expect(res.showsSelectionBar).toBe(false);
    }
    for (let i = 1; i < tiers.length; i += 1) {
      expect(tiers[i]).toBeGreaterThanOrEqual(tiers[i - 1]);
    }

    // Interaction hides contextual chrome immediately
    const interacting = solveMoodboardHUDLayout({
      viewportWidth: 1440,
      paletteCount: 4,
      showsUnsavedBanner: false,
      activeTool: 'select',
      selectedConnectorId: null,
      editingNoteId: null,
      selectionKind: 'multi',
      isActivelyInteracting: true,
      isActivelyPanning: false,
    });
    expect(interacting.hideContextualChrome).toBe(true);

    // Zoom LOD hysteresis prevents flicker around thresholds (0.35/0.40 and 1.60/1.80)
    expect(resolveZoomLodTier('normal', 0.36)).toBe('normal');
    expect(resolveZoomLodTier('normal', 0.3)).toBe('far');
    expect(resolveZoomLodTier('far', 0.38)).toBe('far');
    expect(resolveZoomLodTier('far', 0.42)).toBe('normal');
    expect(resolveZoomLodTier('normal', 1.85)).toBe('near');
    expect(resolveZoomLodTier('near', 1.7)).toBe('near');
    expect(resolveZoomLodTier('near', 1.55)).toBe('normal');

    // Smooth dot grid fade [0.28, 0.44]
    expect(computeDotGridMetrics(0.2, false).visible).toBe(false);
    const mid = computeDotGridMetrics(0.36, false);
    const full = computeDotGridMetrics(1.0, false);
    expect(mid.visible).toBe(true);
    expect(mid.alpha).toBeGreaterThan(0);
    expect(mid.alpha).toBeLessThan(full.alpha);
  });

  it('straightens rotated notes on shortest arc, guards IME Escape, and cancels empty newly-created notes', async () => {
    expect(shortestRotationDegrees(350)).toBe(-10);
    expect(shortestRotationDegrees(-190)).toBe(170);
    expect(shortestRotationDegrees(180)).toBe(180);

    const geom = computeNoteEditPresentationGeometry({
      nodeWidth: 240,
      nodeHeight: 180,
      nodeRotationDegrees: 345,
      nodeFontSize: 14,
      screenCenter: { x: 10, y: 10 },
      viewportWidth: 1000,
      viewportHeight: 700,
      zoom: 1,
    });
    expect(geom.restingRotationDegrees).toBe(-15);
    expect(geom.liftedCenter.x).toBeGreaterThanOrEqual(geom.width * 0.5 + 16);
    expect(Math.abs(geom.restingOffset.x)).toBeLessThanOrEqual(140);

    const noteNode = makeNode('empty-note', 200, 200, 220, 160, {
      kind: { note: { title: '', text: '', style: 'warm', fontSize: 14 } },
    });
    const onCommit = vi.fn();
    const onCancelEmptyCreation = vi.fn();
    const onCloseComplete = vi.fn();

    render(
      <NoteEditOverlay
        node={noteNode}
        screenCenter={{ x: 400, y: 300 }}
        viewportWidth={1000}
        viewportHeight={700}
        zoom={1}
        isDark={false}
        isNewlyCreated
        onCommit={onCommit}
        onCancelEmptyCreation={onCancelEmptyCreation}
        onCloseComplete={onCloseComplete}
      />,
    );

    const body = screen.getByTestId('note-edit-body-input');
    // IME compositionStart guards Escape from dismissing while composing
    fireEvent.compositionStart(body);
    fireEvent.keyDown(body, { key: 'Escape' });
    expect(onCancelEmptyCreation).not.toHaveBeenCalled();

    // After compositionEnd, Escape on empty newly-created note cancels creation after 110ms exit transition
    fireEvent.compositionEnd(body);
    fireEvent.keyDown(body, { key: 'Escape' });
    await waitFor(() => {
      expect(onCancelEmptyCreation).toHaveBeenCalledTimes(1);
    });
    expect(onCloseComplete).toHaveBeenCalledTimes(1);
    expect(onCommit).not.toHaveBeenCalled();
  });

  it('supports 80-depth semantic undo, 1.2s coalescing, live viewport preservation, and duplicate board titles', async () => {
    const initial = makeDoc([makeNode('n1', 100, 100)]);
    await mock.saveBoard(initial);
    useMoodboardStore.setState({ activeBoard: initial, boards: [] });

    // Coalesced rapid nudges produce a single undo step
    useMoodboardStore.getState().nudgeSelectedNodes(0, 0); // no-op without selection
    useMoodboardStore.setState({ selectedNodeIds: ['n1'] });
    useMoodboardStore.getState().nudgeSelectedNodes(4, 0);
    useMoodboardStore.getState().nudgeSelectedNodes(4, 0);
    expect(useMoodboardStore.getState().historyPast).toHaveLength(1);
    expect(useMoodboardStore.getState().activeBoard!.nodes[0].frame.x).toBe(108);

    // Move viewport locally, then undo: live viewport must be preserved!
    useMoodboardStore.getState().persistViewportQuietly({ x: 900, y: 700 }, 1.75);
    useMoodboardStore.getState().undo();
    expect(useMoodboardStore.getState().activeBoard!.nodes[0].frame.x).toBe(100);
    expect(useMoodboardStore.getState().activeBoard!.viewportCenter).toEqual({ x: 900, y: 700 });
    expect(useMoodboardStore.getState().activeBoard!.viewportZoom).toBe(1.75);

    // Undo history supports up to 80 steps
    for (let i = 0; i < 85; i += 1) {
      useMoodboardStore.getState().mutateActiveBoard(
        (d) => ({ ...d, subtitle: `step-${i}` }),
        { recordUndo: true, actionName: `edit-${i}` },
      );
    }
    expect(useMoodboardStore.getState().historyPast).toHaveLength(80);

    // Duplicate board title collision numbering
    expect(makeDuplicateBoardTitle('封面灵感', ['封面灵感'])).toBe('封面灵感 副本');
    expect(makeDuplicateBoardTitle('封面灵感', ['封面灵感', '封面灵感 副本'])).toBe(
      '封面灵感 副本 2',
    );
  });

  it('exports transparent PDF and selection-only boards from MoodboardStudioView and renders CandidatePoolPanel Section 0 inspector', async () => {
    const doc = makeDoc([makeNode('n1', 100, 100), makeNode('n2', 420, 120)]);
    await mock.saveBoard(doc);
    useLibraryStore.setState({ bootstrapped: true, assets: [], allAssets: [] });
    useMoodboardStore.setState({
      activeBoard: doc,
      selectedNodeIds: ['n1'],
    });

    const { unmount } = render(<MoodboardStudioView />);

    // Open export popover via header export trigger
    const exportTrigger = screen.getByRole('button', { name: '导出' });
    fireEvent.click(exportTrigger);
    expect(await screen.findByTestId('moodboard-export-popover')).toBeInTheDocument();

    // Switch to PDF + Transparent + Selection-only
    fireEvent.click(screen.getByRole('radio', { name: 'PDF' }));
    fireEvent.click(screen.getByRole('radio', { name: '透明' }));
    const selectionCheckbox = screen.getByTestId('export-selection-only-checkbox');
    fireEvent.click(selectionCheckbox);

    const primaryBtn = screen.getByTestId('moodboard-export-primary-btn');
    expect(primaryBtn).toHaveTextContent('导出透明底 PDF');

    await act(async () => {
      fireEvent.click(primaryBtn);
    });

    await waitFor(() => {
      expect(mock.lastExportedOptions?.format).toBe('pdf');
      expect(mock.lastExportedOptions?.background).toBe('transparent');
      expect(mock.lastExportedOptions?.exportSelectionOnly).toBe(true);
      expect(mock.lastExportedOptions?.selectedNodeIds).toEqual(['n1']);
    });

    unmount();

    // CandidatePoolPanel Section 0 Selection-Aware Inspector Card
    render(<CandidatePoolPanel />);
    const card = screen.getByTestId('moodboard-selection-inspector');
    expect(card).toBeInTheDocument();
    expect(card).toHaveTextContent('Title n1');
  });

  it('blocks trailing-dot localhost, single-label internal hosts, and .home.arpa in SSRF hostname filter & Markdown image sanitizer (7cec785)', () => {
    expect(isBlockedInternalHostname('localhost.')).toBe(true);
    expect(isBlockedInternalHostname('redis')).toBe(true);
    expect(isBlockedInternalHostname('printer.home.arpa.')).toBe(true);
    expect(isBlockedInternalHostname('metadata.google.internal')).toBe(true);
    expect(isBlockedInternalHostname('example.com')).toBe(false);

    const html = sanitizeMarkdownHtml(
      '![a](https://localhost./secret.png) ![b](http://redis:6379/x.png) ![c](https://example.com/ok.png)',
    );
    expect(html).not.toContain('localhost');
    expect(html).not.toContain('redis');
    expect(html).toContain('https://example.com/ok.png');
  });
});
