export type SidebarSectionId = 'library' | 'exploration' | 'smartFolders' | 'folders' | 'tags';

export interface SidebarSectionDefinition {
  id: SidebarSectionId;
  label: string;
  iconName: string;
}

/**
 * Single declarative source of truth for the five major Windows sidebar sections.
 */
export const SIDEBAR_SECTION_DEFINITIONS: readonly SidebarSectionDefinition[] = [
  { id: 'library', label: '素材库', iconName: 'library' },
  { id: 'exploration', label: '探索与情绪板', iconName: 'moodboard' },
  { id: 'smartFolders', label: '智能文件夹', iconName: 'smart-folder' },
  { id: 'folders', label: '文件夹', iconName: 'folder' },
  { id: 'tags', label: '标签', iconName: 'tag' },
] as const;

export const SIDEBAR_SECTION_MAP: Record<SidebarSectionId, SidebarSectionDefinition> =
  SIDEBAR_SECTION_DEFINITIONS.reduce(
    (acc, section) => {
      acc[section.id] = section;
      return acc;
    },
    {} as Record<SidebarSectionId, SidebarSectionDefinition>,
  );

export const DEFAULT_SIDEBAR_SECTION_ORDER: SidebarSectionId[] = SIDEBAR_SECTION_DEFINITIONS.map(
  (s) => s.id,
);

export const SIDEBAR_SECTION_ORDER_STORAGE_KEY = 'charkle.win.sidebarSectionOrder.v1';

const VALID_SECTION_ID_SET = new Set<string>(DEFAULT_SIDEBAR_SECTION_ORDER);

export function isSidebarSectionId(value: unknown): value is SidebarSectionId {
  return typeof value === 'string' && VALID_SECTION_ID_SET.has(value);
}

export function normalizeSidebarSectionOrder(raw: unknown): SidebarSectionId[] {
  const result: SidebarSectionId[] = [];
  const seen = new Set<SidebarSectionId>();
  if (Array.isArray(raw)) {
    for (const entry of raw) {
      if (isSidebarSectionId(entry) && !seen.has(entry)) {
        seen.add(entry);
        result.push(entry);
      }
    }
  }
  for (const fallback of DEFAULT_SIDEBAR_SECTION_ORDER) {
    if (!seen.has(fallback)) {
      seen.add(fallback);
      result.push(fallback);
    }
  }
  return result;
}

export function isSidebarSectionOrderCustomized(order: readonly SidebarSectionId[]): boolean {
  if (order.length !== DEFAULT_SIDEBAR_SECTION_ORDER.length) return true;
  return order.some((id, idx) => DEFAULT_SIDEBAR_SECTION_ORDER[idx] !== id);
}

export function reorderSidebarSectionList(
  current: readonly SidebarSectionId[],
  dragged: SidebarSectionId,
  target: SidebarSectionId,
): SidebarSectionId[] {
  if (dragged === target) return [...current];
  const fromIdx = current.indexOf(dragged);
  const toIdx = current.indexOf(target);
  if (fromIdx === -1 || toIdx === -1) return [...current];
  const next = [...current];
  const [item] = next.splice(fromIdx, 1);
  next.splice(toIdx, 0, item);
  return next;
}

export function readStoredSidebarSectionOrder(): SidebarSectionId[] {
  if (typeof localStorage === 'undefined') return [...DEFAULT_SIDEBAR_SECTION_ORDER];
  try {
    const raw = localStorage.getItem(SIDEBAR_SECTION_ORDER_STORAGE_KEY);
    if (raw) {
      return normalizeSidebarSectionOrder(JSON.parse(raw));
    }
  } catch {
    // Ignore malformed localStorage
  }
  return [...DEFAULT_SIDEBAR_SECTION_ORDER];
}

export function persistSidebarSectionOrder(order: readonly SidebarSectionId[]): void {
  if (typeof localStorage === 'undefined') return;
  try {
    localStorage.setItem(SIDEBAR_SECTION_ORDER_STORAGE_KEY, JSON.stringify(order));
  } catch {
    // Ignore quota errors
  }
}
