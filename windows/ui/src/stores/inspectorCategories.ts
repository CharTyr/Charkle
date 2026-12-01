export type InspectorCardId =
  | 'previewIdentity'
  | 'quickActions'
  | 'versionHistory'
  | 'colorsAndTags'
  | 'notesAndOCR'
  | 'aiGeneration'
  | 'photoExif'
  | 'mediaSpecs'
  | 'githubRepo'
  | 'socialMediaExtract';

export const DEFAULT_INSPECTOR_CARD_ORDER: InspectorCardId[] = [
  'previewIdentity',
  'quickActions',
  'colorsAndTags',
  'notesAndOCR',
  'aiGeneration',
  'photoExif',
  'mediaSpecs',
  'githubRepo',
  'socialMediaExtract',
  'versionHistory',
];

export type InspectorGroupId =
  | 'overview'
  | 'versionHistory'
  | 'colorsAndTags'
  | 'sourceMedia'
  | 'notesAndText'
  | 'specsAndParams'
  | 'similar';

export interface InspectorGroupDefinition {
  id: InspectorGroupId;
  title: string;
  description: string;
  defaultExpanded: boolean;
  cards: readonly InspectorCardId[];
  /** True when this category renders the merged Similar Assets grid. */
  isSimilarGroup?: boolean;
  /** True when this category only renders for assets with matching metadata. */
  conditional?: boolean;
}

/**
 * Single declarative source of truth for Windows Inspector major categories.
 * Re-assigning cards, tweaking default expansion, or reordering defaults only
 * requires editing this table.
 */
export const INSPECTOR_GROUP_DEFINITIONS: readonly InspectorGroupDefinition[] = [
  {
    id: 'overview',
    title: '概览与操作',
    description: '素材预览、标题评分、文件夹归属与常用快捷操作',
    defaultExpanded: true,
    cards: ['previewIdentity', 'quickActions'],
  },
  {
    id: 'versionHistory',
    title: '历史版本',
    description: '文件与文档的历次修订版本、主版本锁定、差异对比与双向合并',
    defaultExpanded: false,
    cards: ['versionHistory'],
    conditional: true,
  },
  {
    id: 'colorsAndTags',
    title: '色板与标签',
    description: '主色板取色筛选、标签管理与 AI 打标',
    defaultExpanded: true,
    cards: ['colorsAndTags'],
  },
  {
    id: 'sourceMedia',
    title: '来源与提取',
    description: '视频书签下载、网页摘要、社交平台媒体提取与 GitHub 仓库',
    defaultExpanded: false,
    cards: ['socialMediaExtract', 'githubRepo'],
    conditional: true,
  },
  {
    id: 'notesAndText',
    title: '备注与文字',
    description: '灵感备注、OCR 识别文字、文档文本与 AI 描述',
    defaultExpanded: false,
    cards: ['notesAndOCR'],
  },
  {
    id: 'specsAndParams',
    title: '属性与参数',
    description: '媒体文件规格、本地存储策略、相机 EXIF 与 AI 生图参数',
    defaultExpanded: false,
    cards: ['mediaSpecs', 'photoExif', 'aiGeneration'],
  },
  {
    id: 'similar',
    title: '类似项目',
    description: '视觉与色彩风格相近的关联素材',
    defaultExpanded: false,
    cards: [],
    isSimilarGroup: true,
  },
] as const;

export const INSPECTOR_GROUP_MAP: Record<InspectorGroupId, InspectorGroupDefinition> =
  INSPECTOR_GROUP_DEFINITIONS.reduce(
    (acc, group) => {
      acc[group.id] = group;
      return acc;
    },
    {} as Record<InspectorGroupId, InspectorGroupDefinition>,
  );

export const DEFAULT_INSPECTOR_GROUP_ORDER: InspectorGroupId[] = INSPECTOR_GROUP_DEFINITIONS.map(
  (g) => g.id,
);

export const DEFAULT_INSPECTOR_EXPANDED_GROUPS: InspectorGroupId[] = INSPECTOR_GROUP_DEFINITIONS
  .filter((g) => g.defaultExpanded)
  .map((g) => g.id);

export const DEFAULT_INSPECTOR_HIDDEN_GROUPS: InspectorGroupId[] = [];

export const INSPECTOR_OPEN_STORAGE_KEY = 'charkle.win.inspectorOpen.v1';
export const INSPECTOR_GROUP_ORDER_STORAGE_KEY = 'charkle.win.inspectorGroupOrder.v1';
export const INSPECTOR_EXPANDED_GROUPS_STORAGE_KEY = 'charkle.win.inspectorExpandedGroups.v1';
export const INSPECTOR_HIDDEN_GROUPS_STORAGE_KEY = 'charkle.win.inspectorHiddenGroups.v1';

const VALID_GROUP_ID_SET = new Set<string>(DEFAULT_INSPECTOR_GROUP_ORDER);

export function isInspectorGroupId(value: unknown): value is InspectorGroupId {
  return typeof value === 'string' && VALID_GROUP_ID_SET.has(value);
}

export function normalizeInspectorGroupOrder(raw: unknown): InspectorGroupId[] {
  const result: InspectorGroupId[] = [];
  const seen = new Set<InspectorGroupId>();
  if (Array.isArray(raw)) {
    for (const entry of raw) {
      if (isInspectorGroupId(entry) && !seen.has(entry)) {
        seen.add(entry);
        result.push(entry);
      }
    }
  }
  for (const fallback of DEFAULT_INSPECTOR_GROUP_ORDER) {
    if (!seen.has(fallback)) {
      seen.add(fallback);
      result.push(fallback);
    }
  }
  return result;
}

export function normalizeInspectorExpandedGroups(raw: unknown): InspectorGroupId[] {
  if (!Array.isArray(raw)) {
    return [...DEFAULT_INSPECTOR_EXPANDED_GROUPS];
  }
  const result: InspectorGroupId[] = [];
  const seen = new Set<InspectorGroupId>();
  for (const entry of raw) {
    if (isInspectorGroupId(entry) && !seen.has(entry)) {
      seen.add(entry);
      result.push(entry);
    }
  }
  return result;
}

export function isInspectorGroupOrderCustomized(order: readonly InspectorGroupId[]): boolean {
  if (order.length !== DEFAULT_INSPECTOR_GROUP_ORDER.length) return true;
  return order.some((id, idx) => DEFAULT_INSPECTOR_GROUP_ORDER[idx] !== id);
}

export function isInspectorExpandedGroupsCustomized(expanded: readonly InspectorGroupId[]): boolean {
  if (expanded.length !== DEFAULT_INSPECTOR_EXPANDED_GROUPS.length) return true;
  const set = new Set(expanded);
  return DEFAULT_INSPECTOR_EXPANDED_GROUPS.some((id) => !set.has(id));
}

export function normalizeInspectorHiddenGroups(raw: unknown): InspectorGroupId[] {
  if (!Array.isArray(raw)) {
    return [...DEFAULT_INSPECTOR_HIDDEN_GROUPS];
  }
  const result: InspectorGroupId[] = [];
  const seen = new Set<InspectorGroupId>();
  for (const entry of raw) {
    if (isInspectorGroupId(entry) && !seen.has(entry)) {
      seen.add(entry);
      result.push(entry);
    }
  }
  return result;
}

export function isInspectorHiddenGroupsCustomized(hidden: readonly InspectorGroupId[]): boolean {
  return hidden.length > 0;
}

export function readStoredInspectorOpen(): boolean {
  if (typeof localStorage === 'undefined') return true;
  const raw = localStorage.getItem(INSPECTOR_OPEN_STORAGE_KEY);
  if (raw === '0') return false;
  return true;
}

export function persistInspectorOpen(open: boolean): void {
  if (typeof localStorage === 'undefined') return;
  try {
    localStorage.setItem(INSPECTOR_OPEN_STORAGE_KEY, open ? '1' : '0');
  } catch {
    // Ignore quota errors
  }
}

export function readStoredInspectorGroupOrder(): InspectorGroupId[] {
  if (typeof localStorage === 'undefined') return [...DEFAULT_INSPECTOR_GROUP_ORDER];
  try {
    const raw = localStorage.getItem(INSPECTOR_GROUP_ORDER_STORAGE_KEY);
    if (raw) {
      return normalizeInspectorGroupOrder(JSON.parse(raw));
    }
  } catch {
    // Ignore malformed localStorage
  }
  return [...DEFAULT_INSPECTOR_GROUP_ORDER];
}

export function persistInspectorGroupOrder(order: readonly InspectorGroupId[]): void {
  if (typeof localStorage === 'undefined') return;
  try {
    localStorage.setItem(INSPECTOR_GROUP_ORDER_STORAGE_KEY, JSON.stringify(order));
  } catch {
    // Ignore quota errors
  }
}

export function readStoredInspectorExpandedGroups(): InspectorGroupId[] {
  if (typeof localStorage === 'undefined') return [...DEFAULT_INSPECTOR_EXPANDED_GROUPS];
  try {
    const raw = localStorage.getItem(INSPECTOR_EXPANDED_GROUPS_STORAGE_KEY);
    if (raw !== null) {
      return normalizeInspectorExpandedGroups(JSON.parse(raw));
    }
  } catch {
    // Ignore malformed localStorage
  }
  return [...DEFAULT_INSPECTOR_EXPANDED_GROUPS];
}

export function persistInspectorExpandedGroups(expanded: readonly InspectorGroupId[]): void {
  if (typeof localStorage === 'undefined') return;
  try {
    localStorage.setItem(INSPECTOR_EXPANDED_GROUPS_STORAGE_KEY, JSON.stringify(expanded));
  } catch {
    // Ignore quota errors
  }
}

export function readStoredInspectorHiddenGroups(): InspectorGroupId[] {
  if (typeof localStorage === 'undefined') return [...DEFAULT_INSPECTOR_HIDDEN_GROUPS];
  try {
    const raw = localStorage.getItem(INSPECTOR_HIDDEN_GROUPS_STORAGE_KEY);
    if (raw !== null) {
      return normalizeInspectorHiddenGroups(JSON.parse(raw));
    }
  } catch {
    // Ignore malformed localStorage
  }
  return [...DEFAULT_INSPECTOR_HIDDEN_GROUPS];
}

export function persistInspectorHiddenGroups(hidden: readonly InspectorGroupId[]): void {
  if (typeof localStorage === 'undefined') return;
  try {
    localStorage.setItem(INSPECTOR_HIDDEN_GROUPS_STORAGE_KEY, JSON.stringify(hidden));
  } catch {
    // Ignore quota errors
  }
}
