import { act, fireEvent, render, screen, waitFor } from '@testing-library/react';
import { beforeEach, describe, expect, it, vi } from 'vitest';
import { App } from '../App';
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
import {
  makeDuplicateBoardTitle,
  normalizeMoodboardDocument,
  pasteMoodboardFromClipboard,
  registerBoardDrafts,
} from '../stores/moodboardStore';
import { createDefaultFilterCriteria, type BoardNode, type MoodboardDocument, type MoodboardProposal } from '../types/domain';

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

  it('blocks IPv6 normalization bypasses ([::7f00:1], ::127.0.0.1, ::ffff:127.0.0.1, fec0::/10, ff00::/8, 2001:db8::/32) and 192.0.0.0/24', () => {
    expect(isBlockedInternalHostname('[::7f00:1]')).toBe(true);
    expect(isBlockedInternalHostname('[::127.0.0.1]')).toBe(true);
    expect(isBlockedInternalHostname('[::ffff:7f00:1]')).toBe(true);
    expect(isBlockedInternalHostname('[::ffff:192.168.1.5]')).toBe(true);
    expect(isBlockedInternalHostname('[fec0::1]')).toBe(true);
    expect(isBlockedInternalHostname('[ff02::1]')).toBe(true);
    expect(isBlockedInternalHostname('[2001:db8::1]')).toBe(true);
    expect(isBlockedInternalHostname('192.0.0.1')).toBe(true);
    expect(isBlockedInternalHostname('[2606:4700:4700::1111]')).toBe(false);

    const html = sanitizeMarkdownHtml(
      '<img src="http://[::127.0.0.1]/leak.png"><img src="https://[fec0::1]/a.png"><img src="https://[2001:db8::1]/b.png"><img src="https://example.com/safe.png">',
    );
    expect(html).not.toContain('7f00');
    expect(html).not.toContain('127.0.0.1');
    expect(html).not.toContain('fec0');
    expect(html).not.toContain('2001:db8');
    expect(html).toContain('https://example.com/safe.png');
  });

  it('protects locked nodes in removeNodes, cuts group members atomically, raises note font size cap to 96, and sanitizes DOS reserved names with extensions & emoji', async () => {
    const group = makeNode('grp-1', 100, 100, 400, 300, {
      kind: { groupFrame: { title: 'G', tint: 'sand' } },
      zIndex: -5,
    });
    const childUnlocked = makeNode('child-u', 140, 150, 120, 90, { zIndex: 1 });
    const childLocked = makeNode('child-l', 280, 150, 120, 90, { zIndex: 2, isLocked: true });
    const doc = makeDoc([group, childUnlocked, childLocked]);
    await mock.saveBoard(doc);
    useMoodboardStore.setState({
      activeBoard: doc,
      selectedNodeIds: ['grp-1'],
    });

    // removeNodes skips locked nodes unless forceLocked: true
    expect(useMoodboardStore.getState().removeNodes(['child-l'])).toBe(0);
    expect(useMoodboardStore.getState().activeBoard!.nodes.some((n) => n.id === 'child-l')).toBe(true);
    expect(useMoodboardStore.getState().removeNodes(['child-l'], { forceLocked: true })).toBe(1);
    expect(useMoodboardStore.getState().activeBoard!.nodes.some((n) => n.id === 'child-l')).toBe(false);

    // Restore doc and test Ctrl+X group atomic cut (unlocked group + unlocked member removed; locked member stays)
    useMoodboardStore.setState({
      activeBoard: doc,
      selectedNodeIds: ['grp-1'],
    });
    const { unmount } = render(<MoodboardStudioView />);
    await act(async () => {
      fireEvent.keyDown(window, { key: 'x', ctrlKey: true });
    });
    const remainingIds = useMoodboardStore.getState().activeBoard!.nodes.map((n) => n.id);
    expect(remainingIds).toEqual(['child-l']);
    unmount();

    // Note font size ceiling 96 across normalizeMoodboardDocument & NoteEditOverlay geometry
    const bigNoteDoc = normalizeMoodboardDocument(
      makeDoc([
        makeNode('big', 0, 0, 260, 180, {
          kind: { note: { title: 'Big', text: 'Hi', style: 'paper', fontSize: 80 } },
        }),
        makeNode('huge', 0, 0, 260, 180, {
          kind: { note: { title: 'Huge', text: 'Hi', style: 'paper', fontSize: 160 } },
        }),
      ]),
    );
    expect('note' in bigNoteDoc.nodes[0].kind && bigNoteDoc.nodes[0].kind.note.fontSize).toBe(80);
    expect('note' in bigNoteDoc.nodes[1].kind && bigNoteDoc.nodes[1].kind.note.fontSize).toBe(96);
    const bigGeom = computeNoteEditPresentationGeometry({
      nodeWidth: 260,
      nodeHeight: 180,
      nodeRotationDegrees: 0,
      nodeFontSize: 80,
      screenCenter: { x: 400, y: 300 },
      viewportWidth: 1000,
      viewportHeight: 700,
      zoom: 1,
    });
    expect(bigGeom.scaledBodyFont).toBe(80);

    // DOS reserved basenames with extensions & UTF-16 surrogate pair truncation
    expect(sanitizeExportFileName('CON.v2')).toBe('CON_board.v2');
    expect(sanitizeExportFileName('aux.png')).toBe('aux_board.png');
    expect(sanitizeExportFileName('NUL .final')).toBe('NUL_board.final');
    const emojiName = sanitizeExportFileName('🎨'.repeat(130));
    expect(Array.from(emojiName)).toHaveLength(120);
    expect(/[\uD800-\uDFFF]/.test(emojiName.replace(/[\uD800-\uDBFF][\uDC00-\uDFFF]/g, ''))).toBe(
      false,
    );
  });

  it('uses OS clipboard as single source of truth in Tauri moodboard paste, avoids Inbox leaks, and places external pastes onto board with one toast', async () => {
    const note = makeNode('n1', 100, 100, 200, 140);
    const doc = makeDoc([note]);
    await mock.saveBoard(doc);
    useMoodboardStore.setState({
      activeBoard: doc,
      clipboardFragmentJson: JSON.stringify(extractBoardFragment(doc, new Set(['n1']))),
      clipboardAssetIds: [],
    });
    useCoordinatorStore.setState({
      destination: { type: 'moodboard', id: doc.id },
      appPreferencesLoaded: true,
      localImportMode: 'copy',
      toasts: [],
    });

    // 1. Simulate Tauri desktop: external app copied a file (OS board-fragment is now null)
    (window as unknown as Record<string, unknown>).__TAURI_INTERNALS__ = {};
    try {
      mock.mockClipboardFilePaths = ['C:\\External\\shot.png'];
      vi.spyOn(mock, 'readBoardFragmentClipboard').mockResolvedValueOnce(null);

      const handled = await pasteMoodboardFromClipboard();
      expect(handled).toBe(true);
      // Stale in-memory fragment must be cleared instead of hijacking paste
      expect(useMoodboardStore.getState().clipboardFragmentJson).toBeNull();
      // External file must land directly on the active moodboard as a new AssetRef node
      const boardNodes = useMoodboardStore.getState().activeBoard!.nodes;
      expect(boardNodes.some((n) => 'assetRef' in n.kind)).toBe(true);
      expect(useCoordinatorStore.getState().toasts).toHaveLength(1);

      // 2. Reverse cross-restart case: clipboardFragmentJson === null, OS has rich board fragment + CF_HDROP
      useMoodboardStore.setState({ clipboardFragmentJson: null });
      const richFragmentJson = JSON.stringify(extractBoardFragment(doc, new Set(['n1'])));
      vi.spyOn(mock, 'readBoardFragmentClipboard').mockResolvedValueOnce(richFragmentJson);
      mock.mockClipboardFilePaths = ['C:\\ShouldNotReimport\\x.png'];
      const ingestSpy = vi.spyOn(mock, 'ingestFiles');
      const beforeCount = useMoodboardStore.getState().activeBoard!.nodes.length;

      const handledFrag = await pasteMoodboardFromClipboard();
      expect(handledFrag).toBe(true);
      expect(useMoodboardStore.getState().activeBoard!.nodes.length).toBe(beforeCount + 1);
      expect(ingestSpy).not.toHaveBeenCalled();
    } finally {
      delete (window as unknown as Record<string, unknown>).__TAURI_INTERNALS__;
    }
  });

  it('cleans up empty note creation undo history after style switches, preserves in-flight viewport edits, guards refineActiveBoard on inlineDirty, and supports Ctrl+]/[ layer shortcuts', async () => {
    const base = makeDoc([
      makeNode('a', 100, 100, 160, 120, { zIndex: 1 }),
      makeNode('b', 180, 120, 160, 120, { zIndex: 2 }),
    ]);
    await mock.saveBoard(base);
    useMoodboardStore.setState({
      activeBoard: base,
      historyPast: [],
      historyPastMeta: [],
      historyFuture: [],
      historyFutureMeta: [],
      selectedNodeIds: ['a'],
    });

    // Empty note created -> user switches style -> auto-save pushes edit -> Esc cancels -> zero ghost undo entries
    const newNoteId = useMoodboardStore
      .getState()
      .addNoteNode('warm', { x: 300, y: 300 }, { empty: true, actionName: '新增便签' });
    useMoodboardStore.getState().mutateActiveBoard(
      (d) => ({
        ...d,
        nodes: d.nodes.map((n) =>
          n.id === newNoteId && 'note' in n.kind
            ? { ...n, kind: { note: { ...n.kind.note, style: 'sage' } } }
            : n,
        ),
      }),
      { actionName: '编辑便签', coalescingKey: `note-${newNoteId}` },
    );
    expect(useMoodboardStore.getState().historyPast.length).toBe(2);
    useMoodboardStore.getState().cancelEmptyNodeCreation(newNoteId, '新增便签');
    expect(useMoodboardStore.getState().historyPast).toHaveLength(0);
    expect(useMoodboardStore.getState().activeBoard!.nodes.some((n) => n.id === newNoteId)).toBe(
      false,
    );

    // refineActiveBoard skips overwrite if inlineDirty is set while request is in flight
    let resolveCurate!: (val: MoodboardProposal) => void;
    vi.spyOn(mock, 'curateMoodboard').mockImplementationOnce(
      () => new Promise<MoodboardProposal>((resolve) => { resolveCurate = resolve; }),
    );
    const refinePromise = useMoodboardStore.getState().refineActiveBoard('更温暖');
    const unregister = registerBoardDrafts(() => {}, true);
    resolveCurate({
      draftDocument: makeDoc([makeNode('replaced', 0, 0)]),
      primaryMatches: [],
      candidatePool: [],
      extractedPalette: [],
      usedCloudAi: false,
      curatedSummary: 'ok',
      agentTrace: [],
      sections: [],
      rejectedSummary: null,
      cachedVisualInsightsCount: 0,
    });
    const refineResult = await refinePromise;
    unregister();
    expect(refineResult).toBeNull();
    expect(useMoodboardStore.getState().activeBoard!.nodes.map((n) => n.id)).toEqual(['a', 'b']);

    // Ctrl+] / Ctrl+Shift+] layer shortcuts + 7-tier HUD data attributes in MoodboardStudioView
    useMoodboardStore.setState({ selectedNodeIds: ['a'] });
    const { unmount } = render(<MoodboardStudioView />);
    const hud = screen.getByTestId('moodboard-bottom-hud');
    expect(hud).toHaveAttribute('data-hud-tier');
    expect(hud).toHaveAttribute('data-dock-mode');
    expect(screen.getByTestId('freeform-zoom-controls')).toHaveAttribute('data-zoom-compact');

    fireEvent.keyDown(window, { key: ']', code: 'BracketRight', ctrlKey: true, shiftKey: true });
    const aAfter = useMoodboardStore.getState().activeBoard!.nodes.find((n) => n.id === 'a')!;
    const bAfter = useMoodboardStore.getState().activeBoard!.nodes.find((n) => n.id === 'b')!;
    expect(aAfter.zIndex).toBeGreaterThan(bAfter.zIndex);
    unmount();

    // Tidy v2 avoids rotated locked obstacle bounding box and stamps updatedAt on moved nodes
    const rotatedLocked = makeNode('rot-lock', 100, 100, 240, 60, {
      isLocked: true,
      rotationDegrees: 90,
      updatedAt: 500,
    });
    const movable = makeNode('mv', 180, 150, 140, 100, { updatedAt: 500 });
    const tidyRes = tidyNodesInFreeform(makeDoc([rotatedLocked, movable]), new Set(), new Map());
    const movedNode = tidyRes.nodes.find((n) => n.id === 'mv')!;
    expect(movedNode.updatedAt).not.toBe(500);
    // Rotated 90deg obstacle occupies y in [10..250], x in [190..250]; moved node must not overlap it
    const obsAabb = { x: 190, y: 10, width: 60, height: 240 };
    const overlaps = !(
      movedNode.frame.x + movedNode.frame.width <= obsAabb.x ||
      obsAabb.x + obsAabb.width <= movedNode.frame.x ||
      movedNode.frame.y + movedNode.frame.height <= obsAabb.y ||
      obsAabb.y + obsAabb.height <= movedNode.frame.y
    );
    expect(overlaps).toBe(false);
  });

  it('guards NoteEditOverlay IME keyCode 229, prevents double-commit on flush during dismiss, preserves import banner prefix on recycle failure, and renders unified clipboard collected banner', async () => {
    const noteNode = makeNode('edit-note', 100, 100, 240, 160, {
      kind: { note: { title: 'Hello', text: 'World', style: 'warm', fontSize: 16 } },
    });
    const onCommit = vi.fn();
    const onClose = vi.fn();
    const flusher: { fn: (() => void) | null } = { fn: null };
    const { unmount } = render(
      <NoteEditOverlay
        node={noteNode}
        screenCenter={{ x: 400, y: 300 }}
        viewportWidth={1000}
        viewportHeight={700}
        zoom={1}
        isDark={false}
        isNewlyCreated={false}
        onCommit={onCommit}
        onCancelEmptyCreation={() => {}}
        onCloseComplete={onClose}
        registerFlush={(fn) => {
          flusher.fn = fn;
        }}
      />,
    );

    const titleInput = screen.getByTestId('note-edit-title-input');
    const bodyInput = screen.getByTestId('note-edit-body-input');
    titleInput.focus();
    fireEvent.keyDown(titleInput, { key: 'Enter', keyCode: 229 });
    expect(document.activeElement).not.toBe(bodyInput);

    // Trigger dismiss then immediately flush -> onCommit must still fire strictly ONCE
    fireEvent.click(screen.getByTestId('note-edit-done-btn'));
    flusher.fn?.();
    expect(onCommit).toHaveBeenCalledTimes(1);
    expect(onClose).toHaveBeenCalledTimes(1);
    unmount();

    // drainSaves preserves latest local viewport when viewportDirty is set mid-flight
    const vpBoard = makeDoc([makeNode('vp-n1', 100, 100)], {
      id: 'board-vp-race',
      viewportCenter: { x: 100, y: 100 },
      viewportZoom: 1,
    });
    useMoodboardStore.setState({
      activeBoard: vpBoard,
      lastPersistedDoc: vpBoard,
      editRevision: 0,
      persistedRevision: 0,
      saveStatus: 'saved',
      boards: [],
      historyPast: [],
      historyFuture: [],
      historyPastMeta: [],
      historyFutureMeta: [],
    });
    let resolveFirstSave!: (doc: MoodboardDocument) => void;
    const saveSpy = vi
      .spyOn(mock, 'saveBoard')
      .mockImplementationOnce(
        () =>
          new Promise<MoodboardDocument>((resolve) => {
            resolveFirstSave = resolve;
          }),
      )
      .mockImplementationOnce(async (doc) => doc);
    useMoodboardStore.getState().mutateActiveBoard(
      (d) => ({ ...d, title: 'Updated Viewport Race' }),
      { immediateSave: true },
    );
    // While first save is in flight, user zooms/pans locally
    useMoodboardStore.getState().persistViewportQuietly({ x: 640, y: 420 }, 2.1);
    // First save resolves with stale viewport (100, 100, zoom 1)
    resolveFirstSave({
      ...vpBoard,
      title: 'Updated Viewport Race',
      viewportCenter: { x: 100, y: 100 },
      viewportZoom: 1,
    });
    await waitFor(() => {
      expect(saveSpy).toHaveBeenCalledTimes(2);
    });
    expect(useMoodboardStore.getState().activeBoard?.viewportCenter).toEqual({ x: 640, y: 420 });
    expect(useMoodboardStore.getState().activeBoard?.viewportZoom).toBeCloseTo(2.1, 4);
    saveSpy.mockRestore();

    // Trash error preserves importedSummary prefix
    useCoordinatorStore.setState({
      appPreferencesLoaded: true,
      localImportMode: 'move',
      toasts: [],
    });
    vi.spyOn(mock, 'inspectLocalImportSources').mockResolvedValueOnce({
      movable: ['C:\\Temp\\x.png'],
      linkable: ['C:\\Temp\\x.png'],
    });
    vi.spyOn(mock, 'trashVerifiedImportSources').mockRejectedValueOnce(new Error('文件被占用'));
    await useLibraryStore.getState().importLocalFilesWithMode(['C:\\Temp\\x.png'], {
      targetFolderId: null,
      overrideMode: 'move',
    });
    const warnToast = useCoordinatorStore.getState().toasts.at(-1);
    expect(warnToast?.tone).toBe('warning');
    expect(warnToast?.message).toContain('已导入「收件箱」');
    expect(warnToast?.message).toContain('无法将原文件移至系统回收站，已保留原文件（文件被占用）');

    // Unified clipboard:collected structured notification in App.tsx
    const { unmount: unmountApp } = render(<App />);
    act(() => {
      mock.emitClipboardCollected({
        count: 2,
        message: '已收入「灵感参考」(2 项)，1 项原文件已移至系统回收站，1 项无法移至系统回收站，已保留原文件',
        tone: 'warning',
      });
    });
    await waitFor(() => {
      const t = useCoordinatorStore.getState().toasts.at(-1);
      expect(t?.tone).toBe('warning');
      expect(t?.message).toContain('已收入「灵感参考」(2 项)');
    });
    unmountApp();
  });

  it('blocks global App paste when NoteEditOverlay style swatch button is focused and refreshes freshAssetsMap + target board guard on dropPt clipboard file paste', async () => {
    const noteNode = makeNode('overlay-note', 120, 120, 240, 160, {
      kind: { note: { title: 'Draft', text: 'Body', style: 'warm', fontSize: 16 } },
    });
    const paletteNode = makeNode('pal-auto', 40, 340, 420, 64, {
      kind: { paletteStrip: { colors: [], autoSyncWithBoard: true } },
    });
    const boardA = makeDoc([noteNode, paletteNode], { id: 'board-paste-a', title: 'Board A' });
    const boardB = makeDoc([makeNode('b-only', 80, 80, 180, 120)], {
      id: 'board-paste-b',
      title: 'Board B',
    });
    await mock.saveBoard(boardA);
    await mock.saveBoard(boardB);

    useCoordinatorStore.setState({
      destination: { type: 'moodboard', id: boardA.id },
      activeMoodboardId: boardA.id,
      appPreferencesLoaded: true,
      localImportMode: 'copy',
      toasts: [],
    });
    useMoodboardStore.setState({
      activeBoard: boardA,
      boards: [
        {
          id: boardA.id,
          title: boardA.title,
          subtitle: boardA.subtitle,
          mode: { freeform: {} },
          itemCount: boardA.nodes.length,
          paletteHexes: [],
          previewAssetIDs: [],
          pinnedOffline: false,
          updatedAt: boardA.updatedAt,
        },
      ],
      selectedNodeIds: [],
    });

    // 1. P2-3: With NoteEditOverlay mounted and focus on a style swatch <button>, global window
    //    paste MUST NOT penetrate to App.tsx (no ingestUrl / no board mutation).
    const ingestUrlSpy = vi.spyOn(mock, 'ingestUrl');
    const readFragSpy = vi.spyOn(mock, 'readBoardFragmentClipboard');
    const { unmount } = render(
      <>
        <App />
        <NoteEditOverlay
          node={noteNode}
          screenCenter={{ x: 400, y: 300 }}
          viewportWidth={1000}
          viewportHeight={700}
          zoom={1}
          isDark={false}
          isNewlyCreated={false}
          onCommit={() => {}}
          onCancelEmptyCreation={() => {}}
          onCloseComplete={() => {}}
        />
      </>,
    );

    const swatchBtn = screen.getAllByRole('button', { name: /便签风格/ })[0];
    swatchBtn.focus();
    expect(document.activeElement).toBe(swatchBtn);

    const pasteEvent = new Event('paste', { bubbles: true, cancelable: true }) as ClipboardEvent;
    Object.defineProperty(pasteEvent, 'clipboardData', {
      value: {
        items: [],
        getData: (type: string) => (type === 'text/plain' ? 'https://example.com/ref.png' : ''),
      },
    });
    window.dispatchEvent(pasteEvent);
    await new Promise((r) => setTimeout(r, 20));
    expect(ingestUrlSpy).not.toHaveBeenCalled();
    expect(readFragSpy).not.toHaveBeenCalled();
    expect(useMoodboardStore.getState().activeBoard?.nodes).toHaveLength(2);
    unmount();
    ingestUrlSpy.mockRestore();
    readFragSpy.mockRestore();

    // 2. P3: dropPt external file paste rebuilds freshAssetsMap after async import so
    //    autoSyncWithBoard PaletteStrip picks up newly imported asset dominantColors.
    useCoordinatorStore.setState({
      destination: { type: 'moodboard', id: boardA.id },
      activeMoodboardId: boardA.id,
      appPreferencesLoaded: true,
      localImportMode: 'copy',
      localImportPrompt: null,
      toasts: [],
    });
    useMoodboardStore.setState({ activeBoard: boardA });
    const vividHex = '#E84A5F';
    const ingestFilesSpy = vi.spyOn(mock, 'ingestFiles').mockImplementationOnce(async () => {
      const createdAsset = {
        ...(await mock.fetchAssets(createDefaultFilterCriteria()))[0],
        id: 'asset-fresh-color',
        title: 'Fresh Vivid Shot',
        dominantColors: [{ hex: vividHex, l: 58, a: 62, b: 18, proportion: 0.9 }],
      };
      useLibraryStore.setState((s) => ({
        assets: [createdAsset, ...s.assets],
        allAssets: [createdAsset, ...s.allAssets],
      }));
      return [createdAsset];
    });
    mock.mockClipboardFilePaths = ['C:\\External\\vivid.png'];
    vi.spyOn(mock, 'readBoardFragmentClipboard').mockResolvedValueOnce(null);

    const handled = await pasteMoodboardFromClipboard({
      dropPt: { x: 420, y: 260 },
      assetsById: new Map(), // intentionally stale/empty before import!
    });
    expect(handled).toBe(true);
    const updatedA = useMoodboardStore.getState().activeBoard!;
    const syncedPalette = updatedA.nodes.find((n) => n.id === 'pal-auto');
    expect(syncedPalette && 'paletteStrip' in syncedPalette.kind).toBe(true);
    if (syncedPalette && 'paletteStrip' in syncedPalette.kind) {
      expect(syncedPalette.kind.paletteStrip.colors.map((c) => c.hex)).toContain(vividHex);
    }
    ingestFilesSpy.mockRestore();

    // 3. P3: If user switches activeBoard while importLocalFilesWithMode is in flight,
    //    dropPt paste must NOT mutate the newly active Board B.
    let resolveDelayedIngest!: () => void;
    const delayedPromise = new Promise<void>((resolve) => {
      resolveDelayedIngest = resolve;
    });
    const delayedSpy = vi.spyOn(mock, 'ingestFiles').mockImplementationOnce(async () => {
      await delayedPromise;
      const createdAsset = {
        ...(await mock.fetchAssets(createDefaultFilterCriteria()))[0],
        id: 'asset-race-switch',
        title: 'Delayed Shot',
      };
      return [createdAsset];
    });
    mock.mockClipboardFilePaths = ['C:\\External\\delayed.png'];
    vi.spyOn(mock, 'readBoardFragmentClipboard').mockResolvedValueOnce(null);

    const pendingPaste = pasteMoodboardFromClipboard({
      dropPt: { x: 200, y: 200 },
      assetsById: new Map(),
    });
    await new Promise((r) => setTimeout(r, 10));
    // User switches to Board B before import finishes
    useMoodboardStore.setState({ activeBoard: boardB });
    resolveDelayedIngest();
    await pendingPaste;

    // Board B must remain completely untouched
    expect(useMoodboardStore.getState().activeBoard?.id).toBe(boardB.id);
    expect(useMoodboardStore.getState().activeBoard?.nodes.map((n) => n.id)).toEqual(['b-only']);
    delayedSpy.mockRestore();
  });
});
