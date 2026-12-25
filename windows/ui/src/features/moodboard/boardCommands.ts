//! Pure TypeScript mirror of macOS/Rust `BoardGeometry` and `BoardCommands`
//! (`306e964`, `7cec785`, `c7453a1`): rotated AABB, group membership, cluster placement
//! (`dealFrames`), align, distribute (strict weak ordering), layer ordering, similarity scale,
//! group/ungroup, delete, nudge, full-node `BoardFragment` clipboard, and `exportSubset`.

import type {
  BoardConnector,
  BoardNode,
  BoardPoint,
  BoardRect,
  GroupTint,
  InkStroke,
  MoodboardDocument,
} from '../../types/domain';
import { msToCocoaSeconds } from '../../types/domain';

export const BOARD_FRAGMENT_CLIPBOARD_FORMAT = 'com.charkle.board-fragment';
export const MOODBOARD_MIN_ZOOM = 0.05;
export const MOODBOARD_MAX_ZOOM = 8.0;

export interface BoardFragment {
  nodes: BoardNode[];
  connectors: BoardConnector[];
}

export type BoardAlignEdge = 'left' | 'centerX' | 'right' | 'top' | 'centerY' | 'bottom';
export type BoardDistributeAxis = 'horizontal' | 'vertical';
export type BoardLayerAction = 'front' | 'forward' | 'backward' | 'back';

function makeUpperUuid(): string {
  if (typeof crypto !== 'undefined' && typeof crypto.randomUUID === 'function') {
    return crypto.randomUUID().toUpperCase();
  }
  return 'XXXXXXXX-XXXX-4XXX-8XXX-XXXXXXXXXXXX'.replace(/X/g, () =>
    Math.floor(Math.random() * 16)
      .toString(16)
      .toUpperCase(),
  );
}

export function clampMoodboardZoom(raw: number): number {
  if (Number.isFinite(raw) && raw > 0) {
    return Math.max(MOODBOARD_MIN_ZOOM, Math.min(MOODBOARD_MAX_ZOOM, raw));
  }
  return 1;
}

export function isFiniteRect(rect: BoardRect | null | undefined): rect is BoardRect {
  return Boolean(
    rect &&
      Number.isFinite(rect.x) &&
      Number.isFinite(rect.y) &&
      Number.isFinite(rect.width) &&
      Number.isFinite(rect.height) &&
      rect.width > 0 &&
      rect.height > 0,
  );
}

export function rotatedPoint(point: BoardPoint, center: BoardPoint, degrees: number): BoardPoint {
  if (!Number.isFinite(degrees) || Math.abs(degrees) <= 0.0001) return point;
  const rad = (degrees * Math.PI) / 180;
  const sinA = Math.sin(rad);
  const cosA = Math.cos(rad);
  const dx = point.x - center.x;
  const dy = point.y - center.y;
  return {
    x: center.x + dx * cosA - dy * sinA,
    y: center.y + dx * sinA + dy * cosA,
  };
}

export function rotatedCorners(frame: BoardRect, rotationDegrees: number): BoardPoint[] {
  const center = { x: frame.x + frame.width * 0.5, y: frame.y + frame.height * 0.5 };
  const raw: BoardPoint[] = [
    { x: frame.x, y: frame.y },
    { x: frame.x + frame.width, y: frame.y },
    { x: frame.x + frame.width, y: frame.y + frame.height },
    { x: frame.x, y: frame.y + frame.height },
  ];
  if (!Number.isFinite(rotationDegrees) || Math.abs(rotationDegrees) <= 0.0001) {
    return raw;
  }
  return raw.map((pt) => rotatedPoint(pt, center, rotationDegrees));
}

export function rotatedBoundingBox(frame: BoardRect, rotationDegrees: number): BoardRect {
  if (!Number.isFinite(rotationDegrees) || Math.abs(rotationDegrees) <= 0.0001) {
    return frame;
  }
  const corners = rotatedCorners(frame, rotationDegrees);
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;
  for (const pt of corners) {
    if (pt.x < minX) minX = pt.x;
    if (pt.y < minY) minY = pt.y;
    if (pt.x > maxX) maxX = pt.x;
    if (pt.y > maxY) maxY = pt.y;
  }
  return {
    x: minX,
    y: minY,
    width: Math.max(0, maxX - minX),
    height: Math.max(0, maxY - minY),
  };
}

export function nodeBoundingBox(node: BoardNode): BoardRect {
  return rotatedBoundingBox(node.frame, node.rotationDegrees);
}

export function unionRects(rects: Iterable<BoardRect>): BoardRect | null {
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;
  let any = false;
  for (const r of rects) {
    if (
      !Number.isFinite(r.x) ||
      !Number.isFinite(r.y) ||
      !Number.isFinite(r.width) ||
      !Number.isFinite(r.height)
    ) {
      continue;
    }
    any = true;
    minX = Math.min(minX, r.x);
    minY = Math.min(minY, r.y);
    maxX = Math.max(maxX, r.x + r.width);
    maxY = Math.max(maxY, r.y + r.height);
  }
  return any ? { x: minX, y: minY, width: Math.max(0, maxX - minX), height: Math.max(0, maxY - minY) } : null;
}

export function unionNodeBoundingBox(nodes: BoardNode[]): BoardRect | null {
  return unionRects(nodes.filter((n) => isFiniteRect(n.frame)).map(nodeBoundingBox));
}

export function strokeBoundingBox(stroke: InkStroke): BoardRect | null {
  const pad = Number.isFinite(stroke.lineWidth) ? Math.max(2, stroke.lineWidth * 0.5) : 2;
  let minX = Infinity;
  let minY = Infinity;
  let maxX = -Infinity;
  let maxY = -Infinity;
  let any = false;
  for (const pt of stroke.points) {
    if (!Number.isFinite(pt.x) || !Number.isFinite(pt.y)) continue;
    any = true;
    minX = Math.min(minX, pt.x - pad);
    minY = Math.min(minY, pt.y - pad);
    maxX = Math.max(maxX, pt.x + pad);
    maxY = Math.max(maxY, pt.y + pad);
  }
  return any ? { x: minX, y: minY, width: Math.max(0, maxX - minX), height: Math.max(0, maxY - minY) } : null;
}

export function contentBoundingBox(doc: MoodboardDocument): BoardRect | null {
  const rects: BoardRect[] = doc.nodes.filter((n) => isFiniteRect(n.frame)).map(nodeBoundingBox);
  for (const s of doc.inkStrokes) {
    const b = strokeBoundingBox(s);
    if (b) rects.push(b);
  }
  return unionRects(rects);
}

export function groupMembers(
  group: BoardNode,
  nodes: BoardNode[],
  includeLocked = false,
): BoardNode[] {
  if (!('groupFrame' in group.kind)) return [];
  const center = {
    x: group.frame.x + group.frame.width * 0.5,
    y: group.frame.y + group.frame.height * 0.5,
  };
  const hasRot = Number.isFinite(group.rotationDegrees) && Math.abs(group.rotationDegrees) > 0.0001;
  return nodes.filter((other) => {
    if (other.id === group.id || 'groupFrame' in other.kind) return false;
    if (!includeLocked && other.isLocked) return false;
    if (!isFiniteRect(other.frame)) return false;
    const pt = {
      x: other.frame.x + other.frame.width * 0.5,
      y: other.frame.y + other.frame.height * 0.5,
    };
    const local = hasRot ? rotatedPoint(pt, center, -group.rotationDegrees) : pt;
    return (
      local.x >= group.frame.x &&
      local.x <= group.frame.x + group.frame.width &&
      local.y >= group.frame.y &&
      local.y <= group.frame.y + group.frame.height
    );
  });
}

export function rectsIntersect(a: BoardRect, b: BoardRect, margin = 0): boolean {
  const m = Number.isFinite(margin) ? margin : 0;
  return !(
    a.x + a.width + m <= b.x ||
    b.x + b.width + m <= a.x ||
    a.y + a.height + m <= b.y ||
    b.y + b.height + m <= a.y
  );
}

/**
 * Cluster placement (`BoardGeometry.dealFrames`): arranges incoming items into a balanced centered
 * cluster around `center` and shifts away from `occupied` rects via blocker cardinal edges, a
 * 6-ring outward spiral sorted by distance squared, and a below-all fallback.
 */
export function dealFrames(
  sizes: Array<{ width: number; height: number }>,
  center: BoardPoint,
  occupied: BoardRect[],
  gap = 20,
): BoardRect[] {
  if (sizes.length === 0) return [];
  const safeGap = Number.isFinite(gap) ? Math.max(4, Math.min(120, gap)) : 20;
  const safeCenter = {
    x: Number.isFinite(center.x) ? center.x : 540,
    y: Number.isFinite(center.y) ? center.y : 360,
  };
  const safeSizes = sizes.map((s) => ({
    width: Number.isFinite(s.width) && s.width > 16 ? s.width : 240,
    height: Number.isFinite(s.height) && s.height > 16 ? s.height : 180,
  }));

  let localRects: BoardRect[];
  if (safeSizes.length === 1) {
    const { width, height } = safeSizes[0];
    localRects = [{ x: -width * 0.5, y: -height * 0.5, width, height }];
  } else {
    const totalArea = safeSizes.reduce((acc, s) => acc + s.width * s.height, 0);
    const maxItemW = Math.max(...safeSizes.map((s) => s.width));
    const targetRowW = Math.max(maxItemW, Math.min(1080, Math.max(540, Math.sqrt(totalArea) * 1.42)));

    const rows: Array<Array<{ idx: number; width: number; height: number }>> = [];
    let currentRow: Array<{ idx: number; width: number; height: number }> = [];
    let currentW = 0;
    safeSizes.forEach((s, idx) => {
      if (currentRow.length > 0 && currentW + safeGap + s.width > targetRowW) {
        rows.push(currentRow);
        currentRow = [];
        currentW = 0;
      }
      if (currentRow.length > 0) currentW += safeGap;
      currentRow.push({ idx, width: s.width, height: s.height });
      currentW += s.width;
    });
    if (currentRow.length > 0) rows.push(currentRow);

    const rawRects = new Array<BoardRect>(safeSizes.length);
    let cursorY = 0;
    for (const row of rows) {
      const rowW =
        row.reduce((sum, item) => sum + item.width, 0) + safeGap * Math.max(0, row.length - 1);
      const rowH = Math.max(...row.map((item) => item.height));
      let cursorX = -rowW * 0.5;
      for (const item of row) {
        const yOffset = (rowH - item.height) * 0.5;
        rawRects[item.idx] = {
          x: cursorX,
          y: cursorY + yOffset,
          width: item.width,
          height: item.height,
        };
        cursorX += item.width + safeGap;
      }
      cursorY += rowH + safeGap;
    }
    const union = unionRects(rawRects);
    if (union) {
      const sx = -(union.x + union.width * 0.5);
      const sy = -(union.y + union.height * 0.5);
      localRects = rawRects.map((r) => ({ ...r, x: r.x + sx, y: r.y + sy }));
    } else {
      localRects = rawRects;
    }
  }

  const baseRects = localRects.map((r) => ({
    x: r.x + safeCenter.x,
    y: r.y + safeCenter.y,
    width: r.width,
    height: r.height,
  }));

  const validOccupied = occupied.filter((r) => isFiniteRect(r));
  if (validOccupied.length === 0) return baseRects;

  const clusterBox = unionRects(baseRects);
  if (!clusterBox) return baseRects;
  const clearMargin = Math.max(8, safeGap * 0.5);

  const isClear = (dx: number, dy: number) => {
    const shifted: BoardRect = {
      x: clusterBox.x + dx,
      y: clusterBox.y + dy,
      width: clusterBox.width,
      height: clusterBox.height,
    };
    return !validOccupied.some((occ) => rectsIntersect(shifted, occ, clearMargin));
  };

  if (isClear(0, 0)) return baseRects;

  const candidates: Array<{ dx: number; dy: number }> = [];
  const blockers = validOccupied.filter((occ) => rectsIntersect(clusterBox, occ, safeGap));
  const blocker = unionRects(blockers);
  if (blocker) {
    candidates.push({ dx: blocker.x + blocker.width + safeGap - clusterBox.x, dy: 0 });
    candidates.push({ dx: 0, dy: blocker.y + blocker.height + safeGap - clusterBox.y });
    candidates.push({ dx: blocker.x - safeGap - (clusterBox.x + clusterBox.width), dy: 0 });
    candidates.push({ dx: 0, dy: blocker.y - safeGap - (clusterBox.y + clusterBox.height) });
  }

  const stepX = Math.max(120, clusterBox.width * 0.6 + safeGap);
  const stepY = Math.max(120, clusterBox.height * 0.6 + safeGap);
  for (let ring = 1; ring <= 6; ring += 1) {
    const dx = ring * stepX;
    const dy = ring * stepY;
    candidates.push(
      { dx, dy: 0 },
      { dx: -dx, dy: 0 },
      { dx: 0, dy },
      { dx: 0, dy: -dy },
      { dx, dy },
      { dx: -dx, dy },
      { dx, dy: -dy },
      { dx: -dx, dy: -dy },
    );
  }

  candidates.sort((a, b) => a.dx * a.dx + a.dy * a.dy - (b.dx * b.dx + b.dy * b.dy));
  for (const c of candidates) {
    if (isClear(c.dx, c.dy)) {
      return baseRects.map((r) => ({ ...r, x: r.x + c.dx, y: r.y + c.dy }));
    }
  }

  const allBounds = unionRects(validOccupied);
  if (allBounds) {
    const dy = allBounds.y + allBounds.height + safeGap - clusterBox.y;
    return baseRects.map((r) => ({ ...r, y: r.y + dy }));
  }
  return baseRects;
}

interface SelectionUnit {
  rootId: string;
  isLocked: boolean;
  box: BoardRect;
  memberIds: string[];
}

function topLevelSelectionUnits(doc: MoodboardDocument, ids: Set<string>): SelectionUnit[] {
  const groupMemberMap = new Map<string, string[]>();
  const ownedBySelectedGroup = new Set<string>();
  for (const node of doc.nodes) {
    if (ids.has(node.id) && 'groupFrame' in node.kind && !node.isLocked) {
      const members = groupMembers(node, doc.nodes, false).map((m) => m.id);
      for (const mid of members) ownedBySelectedGroup.add(mid);
      groupMemberMap.set(node.id, members);
    }
  }
  const units: SelectionUnit[] = [];
  for (const node of doc.nodes) {
    if (!ids.has(node.id) || ownedBySelectedGroup.has(node.id) || !isFiniteRect(node.frame)) {
      continue;
    }
    units.push({
      rootId: node.id,
      isLocked: node.isLocked,
      box: nodeBoundingBox(node),
      memberIds: groupMemberMap.get(node.id) ?? [],
    });
  }
  return units;
}

function expandedMovableIds(doc: MoodboardDocument, ids: Set<string>): Set<string> {
  const movable = new Set<string>();
  for (const node of doc.nodes) {
    if (!ids.has(node.id) || node.isLocked) continue;
    movable.add(node.id);
    if ('groupFrame' in node.kind) {
      for (const m of groupMembers(node, doc.nodes, false)) {
        movable.add(m.id);
      }
    }
  }
  return movable;
}

export function alignBoardNodes(
  doc: MoodboardDocument,
  ids: Set<string>,
  edge: BoardAlignEdge,
): MoodboardDocument {
  const units = topLevelSelectionUnits(doc, ids);
  if (units.length < 2) return doc;
  const refBounds = unionRects(units.map((u) => u.box));
  if (!refBounds) return doc;

  const shifts = new Map<string, { dx: number; dy: number }>();
  for (const unit of units) {
    if (unit.isLocked) continue;
    let dx = 0;
    let dy = 0;
    switch (edge) {
      case 'left':
        dx = refBounds.x - unit.box.x;
        break;
      case 'centerX':
        dx = refBounds.x + refBounds.width * 0.5 - (unit.box.x + unit.box.width * 0.5);
        break;
      case 'right':
        dx = refBounds.x + refBounds.width - (unit.box.x + unit.box.width);
        break;
      case 'top':
        dy = refBounds.y - unit.box.y;
        break;
      case 'centerY':
        dy = refBounds.y + refBounds.height * 0.5 - (unit.box.y + unit.box.height * 0.5);
        break;
      case 'bottom':
        dy = refBounds.y + refBounds.height - (unit.box.y + unit.box.height);
        break;
    }
    if (Math.abs(dx) <= 1e-6 && Math.abs(dy) <= 1e-6) continue;
    shifts.set(unit.rootId, { dx, dy });
    for (const mid of unit.memberIds) {
      if (!shifts.has(mid)) shifts.set(mid, { dx, dy });
    }
  }
  if (shifts.size === 0) return doc;
  const now = msToCocoaSeconds(Date.now());
  return {
    ...doc,
    nodes: doc.nodes.map((node) => {
      const s = shifts.get(node.id);
      if (!s || node.isLocked) return node;
      return {
        ...node,
        frame: { ...node.frame, x: node.frame.x + s.dx, y: node.frame.y + s.dy },
        updatedAt: now,
      };
    }),
    updatedAt: now,
  };
}

/**
 * Evenly distributes `>= 3` top-level units along `axis`.
 * Uses strict weak ordering (`la !== ra ? la - ra : id compare`, matching macOS `7cec785`).
 */
export function distributeBoardNodes(
  doc: MoodboardDocument,
  ids: Set<string>,
  axis: BoardDistributeAxis,
): MoodboardDocument {
  const units = topLevelSelectionUnits(doc, ids);
  if (units.length < 3) return doc;

  units.sort((a, b) => {
    const la = axis === 'horizontal' ? a.box.x : a.box.y;
    const ra = axis === 'horizontal' ? b.box.x : b.box.y;
    if (la !== ra) return la < ra ? -1 : 1;
    return a.rootId < b.rootId ? -1 : a.rootId > b.rootId ? 1 : 0;
  });

  const first = units[0];
  const last = units[units.length - 1];
  const totalSpan =
    axis === 'horizontal'
      ? last.box.x + last.box.width - first.box.x
      : last.box.y + last.box.height - first.box.y;
  const totalSize = units.reduce(
    (sum, u) => sum + (axis === 'horizontal' ? u.box.width : u.box.height),
    0,
  );
  const gap = (totalSpan - totalSize) / (units.length - 1);

  let cursor =
    axis === 'horizontal'
      ? first.box.x + first.box.width + gap
      : first.box.y + first.box.height + gap;

  const shifts = new Map<string, { dx: number; dy: number }>();
  for (let i = 1; i < units.length - 1; i += 1) {
    const unit = units[i];
    const currentStart = axis === 'horizontal' ? unit.box.x : unit.box.y;
    const unitSize = axis === 'horizontal' ? unit.box.width : unit.box.height;
    const delta = cursor - currentStart;
    if (!unit.isLocked && Math.abs(delta) > 1e-6) {
      const shift = axis === 'horizontal' ? { dx: delta, dy: 0 } : { dx: 0, dy: delta };
      shifts.set(unit.rootId, shift);
      for (const mid of unit.memberIds) {
        if (!shifts.has(mid)) shifts.set(mid, shift);
      }
    }
    cursor += unitSize + gap;
  }

  if (shifts.size === 0) return doc;
  const now = msToCocoaSeconds(Date.now());
  return {
    ...doc,
    nodes: doc.nodes.map((node) => {
      const s = shifts.get(node.id);
      if (!s || node.isLocked) return node;
      return {
        ...node,
        frame: { ...node.frame, x: node.frame.x + s.dx, y: node.frame.y + s.dy },
        updatedAt: now,
      };
    }),
    updatedAt: now,
  };
}

export function moveBoardNodeLayer(
  doc: MoodboardDocument,
  ids: Set<string>,
  action: BoardLayerAction,
): MoodboardDocument {
  const nextNodes = doc.nodes.map((n) => ({ ...n }));
  const now = msToCocoaSeconds(Date.now());
  let changed = false;

  for (const isGroupStratum of [false, true]) {
    const indices = nextNodes
      .map((n, i) => ({ n, i }))
      .filter(({ n }) => 'groupFrame' in n.kind === isGroupStratum)
      .sort((a, b) => {
        if (a.n.zIndex !== b.n.zIndex) return a.n.zIndex - b.n.zIndex;
        return a.n.id < b.n.id ? -1 : a.n.id > b.n.id ? 1 : 0;
      })
      .map(({ i }) => i);

    const targetIndices = indices.filter((i) => ids.has(nextNodes[i].id) && !nextNodes[i].isLocked);
    if (targetIndices.length === 0) continue;
    const targetSet = new Set(targetIndices);
    const nonTargets = indices.filter((i) => !targetSet.has(i));
    if (nonTargets.length === 0) continue;

    if (action === 'front') {
      const maxNon = Math.max(...nonTargets.map((i) => nextNodes[i].zIndex));
      const alreadyAbove = targetIndices.every((i) => nextNodes[i].zIndex > maxNon);
      if (!alreadyAbove) {
        let z = maxNon + 1;
        for (const i of targetIndices) {
          if (nextNodes[i].zIndex !== z) {
            nextNodes[i].zIndex = z;
            nextNodes[i].updatedAt = now;
            changed = true;
          }
          z += 1;
        }
      }
    } else if (action === 'back') {
      const minNon = Math.min(...nonTargets.map((i) => nextNodes[i].zIndex));
      const alreadyBelow = targetIndices.every((i) => nextNodes[i].zIndex < minNon);
      if (!alreadyBelow) {
        let z = minNon - targetIndices.length;
        for (const i of targetIndices) {
          if (nextNodes[i].zIndex !== z) {
            nextNodes[i].zIndex = z;
            nextNodes[i].updatedAt = now;
            changed = true;
          }
          z += 1;
        }
      }
    } else if (action === 'forward') {
      for (let pos = indices.length - 2; pos >= 0; pos -= 1) {
        const cur = indices[pos];
        const above = indices[pos + 1];
        if (targetSet.has(cur) && !targetSet.has(above)) {
          const cz = nextNodes[cur].zIndex;
          const az = nextNodes[above].zIndex;
          if (cz === az) {
            nextNodes[cur].zIndex = az + 1;
            nextNodes[cur].updatedAt = now;
          } else {
            nextNodes[cur].zIndex = az;
            nextNodes[above].zIndex = cz;
            nextNodes[cur].updatedAt = now;
            nextNodes[above].updatedAt = now;
          }
          [indices[pos], indices[pos + 1]] = [indices[pos + 1], indices[pos]];
          changed = true;
        }
      }
    } else if (action === 'backward') {
      for (let pos = 1; pos < indices.length; pos += 1) {
        const cur = indices[pos];
        const below = indices[pos - 1];
        if (targetSet.has(cur) && !targetSet.has(below)) {
          const cz = nextNodes[cur].zIndex;
          const bz = nextNodes[below].zIndex;
          if (cz === bz) {
            nextNodes[cur].zIndex = bz - 1;
            nextNodes[cur].updatedAt = now;
          } else {
            nextNodes[cur].zIndex = bz;
            nextNodes[below].zIndex = cz;
            nextNodes[cur].updatedAt = now;
            nextNodes[below].updatedAt = now;
          }
          [indices[pos], indices[pos - 1]] = [indices[pos - 1], indices[pos]];
          changed = true;
        }
      }
    }
  }

  return changed ? { ...doc, nodes: nextNodes, updatedAt: now } : doc;
}

export function scaleBoardNodes(
  doc: MoodboardDocument,
  ids: Set<string>,
  factor: number,
  anchor: BoardPoint,
  minSide = 24,
): MoodboardDocument {
  if (!Number.isFinite(factor) || factor <= 0 || !Number.isFinite(anchor.x) || !Number.isFinite(anchor.y)) {
    return doc;
  }
  const movable = expandedMovableIds(doc, ids);
  if (movable.size === 0) return doc;

  const baseMin = Math.max(16, Number.isFinite(minSide) ? minSide : 24);
  let minFactor = 0.05;
  for (const node of doc.nodes) {
    if (!movable.has(node.id) || !isFiniteRect(node.frame)) continue;
    let kw = Math.max(baseMin, 64);
    let kh = Math.max(baseMin, 48);
    if ('note' in node.kind) {
      kw = Math.max(baseMin, 140);
      kh = Math.max(baseMin, 96);
    } else if ('groupFrame' in node.kind) {
      kw = Math.max(baseMin, 180);
      kh = Math.max(baseMin, 120);
    } else if ('paletteStrip' in node.kind) {
      kw = Math.max(baseMin, 160);
      kh = Math.max(baseMin, 48);
    }
    // Cap needed at 1.0 so shrinking legacy small cards never forces upscaling (c7453a1)
    const needed = Math.min(1.0, Math.max(kw / Math.max(1, node.frame.width), kh / Math.max(1, node.frame.height)));
    minFactor = Math.max(minFactor, needed);
  }

  const effective = Math.min(12.0, Math.max(minFactor, factor));
  if (Math.abs(effective - 1.0) <= 1e-6) return doc;
  const now = msToCocoaSeconds(Date.now());
  return {
    ...doc,
    nodes: doc.nodes.map((node) => {
      if (!movable.has(node.id) || !isFiniteRect(node.frame)) return node;
      const oldMidX = node.frame.x + node.frame.width * 0.5;
      const oldMidY = node.frame.y + node.frame.height * 0.5;
      const newW = node.frame.width * effective;
      const newH = node.frame.height * effective;
      const newMidX = anchor.x + (oldMidX - anchor.x) * effective;
      const newMidY = anchor.y + (oldMidY - anchor.y) * effective;
      const nextKind =
        'note' in node.kind
          ? {
              note: {
                ...node.kind.note,
                fontSize: Math.max(
                  12,
                  Math.min(96, Math.round(node.kind.note.fontSize * effective * 2) / 2),
                ),
              },
            }
          : node.kind;
      return {
        ...node,
        kind: nextKind,
        frame: {
          x: newMidX - newW * 0.5,
          y: newMidY - newH * 0.5,
          width: newW,
          height: newH,
        },
        updatedAt: now,
      };
    }),
    updatedAt: now,
  };
}

export function groupBoardNodes(
  doc: MoodboardDocument,
  ids: Set<string>,
  title = '新建分组',
  tint: GroupTint = 'neutral',
): { doc: MoodboardDocument; groupId: string } | { error: 'nested-group' | 'empty' } {
  const targets = doc.nodes.filter((n) => ids.has(n.id));
  if (targets.length === 0) return { error: 'empty' };
  if (targets.some((n) => 'groupFrame' in n.kind)) {
    return { error: 'nested-group' };
  }
  const bounds = unionNodeBoundingBox(targets);
  if (!bounds) return { error: 'empty' };
  const padding = 24;
  const headerH = 36;
  const frame: BoardRect = {
    x: bounds.x - padding,
    y: bounds.y - headerH - padding,
    width: Math.max(220, bounds.width + padding * 2),
    height: Math.max(140, bounds.height + headerH + padding * 2),
  };
  const minTargetZ = Math.min(...targets.map((n) => n.zIndex));
  const groupZs = doc.nodes.filter((n) => 'groupFrame' in n.kind).map((n) => n.zIndex);
  const maxExistingGroupZ = groupZs.length > 0 ? Math.max(...groupZs) : -11;
  const groupZ = Math.min(minTargetZ - 1, Math.min(maxExistingGroupZ + 1, -1));
  const nextOrder =
    doc.nodes.length > 0 ? Math.max(...doc.nodes.map((n) => n.editorialOrder)) + 1 : 0;
  const now = msToCocoaSeconds(Date.now());
  const groupId = makeUpperUuid();
  const groupNode: BoardNode = {
    id: groupId,
    kind: { groupFrame: { title, tint } },
    frame,
    zIndex: groupZ,
    rotationDegrees: 0,
    flipHorizontal: false,
    flipVertical: false,
    isLocked: false,
    editorialOrder: nextOrder,
    updatedAt: now,
  };
  return {
    doc: { ...doc, nodes: [...doc.nodes, groupNode], updatedAt: now },
    groupId,
  };
}

export function ungroupBoardNodes(doc: MoodboardDocument, ids: Set<string>): MoodboardDocument {
  const removed = new Set(
    doc.nodes
      .filter((n) => ids.has(n.id) && !n.isLocked && 'groupFrame' in n.kind)
      .map((n) => n.id),
  );
  if (removed.size === 0) return doc;
  const now = msToCocoaSeconds(Date.now());
  return {
    ...doc,
    nodes: doc.nodes.filter((n) => !removed.has(n.id)),
    connectors: doc.connectors.filter(
      (c) => !removed.has(c.fromNodeID) && !removed.has(c.toNodeID),
    ),
    updatedAt: now,
  };
}

export function nudgeBoardNodes(
  doc: MoodboardDocument,
  ids: Set<string>,
  dx: number,
  dy: number,
): MoodboardDocument {
  if (!Number.isFinite(dx) || !Number.isFinite(dy) || (Math.abs(dx) <= 1e-9 && Math.abs(dy) <= 1e-9)) {
    return doc;
  }
  const movable = expandedMovableIds(doc, ids);
  if (movable.size === 0) return doc;
  const now = msToCocoaSeconds(Date.now());
  return {
    ...doc,
    nodes: doc.nodes.map((n) =>
      movable.has(n.id)
        ? { ...n, frame: { ...n.frame, x: n.frame.x + dx, y: n.frame.y + dy }, updatedAt: now }
        : n,
    ),
    updatedAt: now,
  };
}

export function extractBoardFragment(doc: MoodboardDocument, ids: Set<string>): BoardFragment {
  const included = new Set<string>();
  for (const node of doc.nodes) {
    if (!ids.has(node.id)) continue;
    included.add(node.id);
    if ('groupFrame' in node.kind) {
      for (const m of groupMembers(node, doc.nodes, true)) {
        included.add(m.id);
      }
    }
  }
  const nodes = doc.nodes
    .filter((n) => included.has(n.id))
    .sort((a, b) => {
      if (a.zIndex !== b.zIndex) return a.zIndex - b.zIndex;
      return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
    });
  const connectors = doc.connectors.filter(
    (c) => included.has(c.fromNodeID) && included.has(c.toNodeID),
  );
  return { nodes, connectors };
}

export function parseBoardFragmentJson(raw: string | null | undefined): BoardFragment | null {
  if (!raw?.trim()) return null;
  try {
    const parsed = JSON.parse(raw) as Partial<BoardFragment>;
    if (!Array.isArray(parsed.nodes) || parsed.nodes.length === 0) return null;
    const nodes = parsed.nodes.filter((n): n is BoardNode => Boolean(n && n.id && n.kind && n.frame));
    if (nodes.length === 0) return null;
    const connectors = Array.isArray(parsed.connectors)
      ? parsed.connectors.filter((c): c is BoardConnector => Boolean(c && c.id && c.fromNodeID && c.toNodeID))
      : [];
    return { nodes, connectors };
  } catch {
    return null;
  }
}

export function pasteBoardFragment(
  doc: MoodboardDocument,
  fragment: BoardFragment,
  targetCenter?: BoardPoint | null,
): { doc: MoodboardDocument; pastedIds: string[] } {
  if (fragment.nodes.length === 0) return { doc, pastedIds: [] };
  const fragBounds = unionNodeBoundingBox(fragment.nodes);
  if (!fragBounds) return { doc, pastedIds: [] };

  const anchor = targetCenter ?? {
    x: fragBounds.x + fragBounds.width * 0.5 + 24,
    y: fragBounds.y + fragBounds.height * 0.5 + 24,
  };
  let dx = anchor.x - (fragBounds.x + fragBounds.width * 0.5);
  let dy = anchor.y - (fragBounds.y + fragBounds.height * 0.5);

  // Up to 8 exact-collision cascade steps (+24, +24)
  const firstFrame = fragment.nodes[0].frame;
  for (let i = 0; i < 8; i += 1) {
    const cx = firstFrame.x + dx;
    const cy = firstFrame.y + dy;
    const collides = doc.nodes.some(
      (ex) =>
        Math.abs(ex.frame.x - cx) < 4 &&
        Math.abs(ex.frame.y - cy) < 4 &&
        Math.abs(ex.frame.width - firstFrame.width) < 4 &&
        Math.abs(ex.frame.height - firstFrame.height) < 4,
    );
    if (!collides) break;
    dx += 24;
    dy += 24;
  }

  const sorted = [...fragment.nodes].sort((a, b) => {
    if (a.zIndex !== b.zIndex) return a.zIndex - b.zIndex;
    return a.id < b.id ? -1 : a.id > b.id ? 1 : 0;
  });

  const cardZs = doc.nodes.filter((n) => !('groupFrame' in n.kind)).map((n) => n.zIndex);
  let nextCardZ = (cardZs.length > 0 ? Math.max(...cardZs) : 0) + 1;
  const groupZs = doc.nodes.filter((n) => 'groupFrame' in n.kind).map((n) => n.zIndex);
  let nextGroupZ = Math.min((groupZs.length > 0 ? Math.max(...groupZs) : -11) + 1, -1);
  let nextOrder =
    doc.nodes.length > 0 ? Math.max(...doc.nodes.map((n) => n.editorialOrder)) + 1 : 0;

  const now = msToCocoaSeconds(Date.now());
  const idMap = new Map<string, string>();
  const pastedIds: string[] = [];
  const addedNodes: BoardNode[] = [];

  for (const node of sorted) {
    const newId = makeUpperUuid();
    idMap.set(node.id, newId);
    pastedIds.push(newId);
    const isGroup = 'groupFrame' in node.kind;
    const zIndex = isGroup ? nextGroupZ : nextCardZ;
    if (isGroup) nextGroupZ = Math.min(nextGroupZ + 1, -1);
    else nextCardZ += 1;
    addedNodes.push({
      ...node,
      id: newId,
      frame: { ...node.frame, x: node.frame.x + dx, y: node.frame.y + dy },
      zIndex,
      isLocked: false,
      editorialOrder: nextOrder++,
      updatedAt: now,
    });
  }

  const addedConnectors: BoardConnector[] = [];
  for (const conn of fragment.connectors) {
    const newFrom = idMap.get(conn.fromNodeID);
    const newTo = idMap.get(conn.toNodeID);
    if (!newFrom || !newTo) continue;
    addedConnectors.push({
      ...conn,
      id: makeUpperUuid(),
      fromNodeID: newFrom,
      toNodeID: newTo,
      updatedAt: now,
    });
  }

  return {
    doc: {
      ...doc,
      nodes: [...doc.nodes, ...addedNodes],
      connectors: [...doc.connectors, ...addedConnectors],
      updatedAt: now,
    },
    pastedIds,
  };
}

export function duplicateBoardNodes(
  doc: MoodboardDocument,
  ids: Set<string>,
  offset: BoardPoint = { x: 24, y: 24 },
): { doc: MoodboardDocument; pastedIds: string[] } {
  const fragment = extractBoardFragment(doc, ids);
  const fragBounds = unionNodeBoundingBox(fragment.nodes);
  if (!fragBounds) return { doc, pastedIds: [] };
  return pasteBoardFragment(doc, fragment, {
    x: fragBounds.x + fragBounds.width * 0.5 + offset.x,
    y: fragBounds.y + fragBounds.height * 0.5 + offset.y,
  });
}

export function reverseBoardConnector(
  doc: MoodboardDocument,
  connectorId: string,
): MoodboardDocument {
  let changed = false;
  const now = msToCocoaSeconds(Date.now());
  const connectors = doc.connectors.map((c) => {
    if (c.id !== connectorId) return c;
    changed = true;
    return {
      ...c,
      fromNodeID: c.toNodeID,
      toNodeID: c.fromNodeID,
      fromAnchor: c.toAnchor,
      toAnchor: c.fromAnchor,
      fromNormalizedPoint: c.toNormalizedPoint,
      toNormalizedPoint: c.fromNormalizedPoint,
      updatedAt: now,
    };
  });
  return changed ? { ...doc, connectors, updatedAt: now } : doc;
}

export function exportBoardSubset(
  doc: MoodboardDocument,
  ids: Set<string>,
): MoodboardDocument {
  if (ids.size === 0) return doc;
  const fragment = extractBoardFragment(doc, ids);
  if (fragment.nodes.length === 0) return doc;
  const subsetBounds = unionNodeBoundingBox(fragment.nodes);
  const inkStrokes = subsetBounds
    ? doc.inkStrokes.filter((s) => {
        const sb = strokeBoundingBox(s);
        return sb ? rectsIntersect(sb, subsetBounds, 4) : false;
      })
    : [];
  return {
    ...doc,
    nodes: fragment.nodes,
    connectors: fragment.connectors,
    inkStrokes,
  };
}
