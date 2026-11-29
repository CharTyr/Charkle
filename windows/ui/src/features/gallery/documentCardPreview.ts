import { documentFormatLabel, isPdfDocument, type AssetRecord } from '../../types/domain';

const WORD_DOCUMENT_EXT_RE = /\.(docx|docm|doc|odt|wps|rtf)$/i;
const SPREADSHEET_EXT_RE = /\.(xlsx|xlsm|xls|xlsb|ods|et|csv|tsv)$/i;
const PRESENTATION_EXT_RE = /\.(pptx|pptm|ppsx|ppt|pps|odp|dps)$/i;
const ALPHA_CAPABLE_EXT_RE = /\.(png|svg|webp|gif|apng|ico|tif|tiff|psd|ai|sketch|fig|eps)$/i;

export interface DocumentFormatVisual {
  ext: string;
  isWord: boolean;
  accentColor: string;
  accentSoft: string;
}

export interface DocumentPreviewSummary {
  articleHeading: string | null;
  paragraphs: string[];
}

export function isWordDocumentAsset(
  asset: Pick<AssetRecord, 'mediaKind' | 'fileName' | 'mimeType'>,
): boolean {
  if (asset.mediaKind !== 'document') return false;
  if (WORD_DOCUMENT_EXT_RE.test(asset.fileName)) return true;
  const mime = asset.mimeType.toLowerCase();
  return (
    mime.includes('wordprocessingml') ||
    mime === 'application/msword' ||
    mime === 'application/vnd.oasis.opendocument.text' ||
    mime === 'application/rtf'
  );
}

/**
 * True for documents that should render directly as theme-aware editorial text/paragraph cards
 * in gallery grids (DOCX, DOC, ODT, WPS, RTF, Markdown, TXT, XLSX, PPTX, etc.) instead of
 * relying on opaque Windows shell file-type icons.
 */
export function isInlineDocumentCardAsset(
  asset: Pick<AssetRecord, 'mediaKind' | 'fileName' | 'mimeType'>,
): boolean {
  if (asset.mediaKind !== 'document') return false;
  if (asset.fileName.toLowerCase().endsWith('.swatch')) return false;
  return !isPdfDocument(asset);
}

/**
 * True for raster or vector media formats that can contain an alpha channel and should sit on
 * the neutral dark/light studio alpha stage rather than tinted or white-baked fills.
 */
export function isAlphaCapableMediaAsset(
  asset: Pick<AssetRecord, 'mediaKind' | 'fileName' | 'mimeType'>,
): boolean {
  if (
    asset.mediaKind !== 'image' &&
    asset.mediaKind !== 'animatedImage' &&
    asset.mediaKind !== 'designFile'
  ) {
    return false;
  }
  if (ALPHA_CAPABLE_EXT_RE.test(asset.fileName)) return true;
  const mime = asset.mimeType.toLowerCase();
  return (
    mime === 'image/png' ||
    mime === 'image/svg+xml' ||
    mime === 'image/webp' ||
    mime === 'image/gif' ||
    mime === 'image/x-icon' ||
    mime === 'image/vnd.microsoft.icon'
  );
}

export function resolveDocumentFormatVisual(
  asset: Pick<AssetRecord, 'mediaKind' | 'fileName' | 'mimeType' | 'richMetadata'>,
): DocumentFormatVisual {
  const isWord = isWordDocumentAsset(asset);
  const ext = asset.richMetadata?.isMarkdown
    ? 'MD'
    : (documentFormatLabel(asset) || 'DOC').slice(0, 6);

  if (isWord) {
    return {
      ext,
      isWord: true,
      accentColor: 'var(--win-doc-word-accent)',
      accentSoft: 'var(--win-doc-word-accent-soft)',
    };
  }
  if (SPREADSHEET_EXT_RE.test(asset.fileName)) {
    return {
      ext,
      isWord: false,
      accentColor: '#23985B',
      accentSoft: 'rgba(35, 152, 91, 0.14)',
    };
  }
  if (PRESENTATION_EXT_RE.test(asset.fileName)) {
    return {
      ext,
      isWord: false,
      accentColor: '#D67B2B',
      accentSoft: 'rgba(214, 123, 43, 0.14)',
    };
  }
  if (isPdfDocument(asset)) {
    return {
      ext: 'PDF',
      isWord: false,
      accentColor: '#D44840',
      accentSoft: 'rgba(212, 72, 64, 0.14)',
    };
  }
  return {
    ext,
    isWord: false,
    accentColor: 'var(--accent)',
    accentSoft: 'var(--accent-soft)',
  };
}

function cleanLineForCard(line: string, isMarkdown: boolean): string {
  let cleaned = line.replace(/\t+/g, ' ').replace(/\s+/g, ' ').trim();
  if (!cleaned) return '';
  if (isMarkdown) {
    cleaned = cleaned
      .replace(/^#{1,6}\s+/, '')
      .replace(/^>\s+/, '')
      .replace(/^[-*+]\s+/, '• ')
      .replace(/\*\*([^*]+)\*\*/g, '$1')
      .replace(/__([^_]+)__/g, '$1')
      .replace(/`([^`]+)`/g, '$1')
      .trim();
  }
  return cleaned;
}

function normalizeComparableTitle(value: string): string {
  return value
    .replace(/\.[a-z0-9]{1,8}$/i, '')
    .replace(/[\s\-_]+/g, '')
    .toLowerCase();
}

/**
 * Extracts a structured article heading (when distinct from the file title) and clean main
 * paragraphs from raw document text for concise rendering on gallery document cards.
 */
export function extractDocumentPreviewSummary(
  rawText: string,
  assetTitle: string,
  isMarkdown = false,
): DocumentPreviewSummary {
  const lines = rawText
    .replace(/\r\n?/g, '\n')
    .split('\n')
    .map((line) => cleanLineForCard(line, isMarkdown))
    .filter(Boolean);

  if (lines.length === 0) {
    return { articleHeading: null, paragraphs: [] };
  }

  const normalizedTitle = normalizeComparableTitle(assetTitle);
  let startIndex = 0;
  let articleHeading: string | null = null;

  const first = lines[0];
  const firstNorm = normalizeComparableTitle(first);
  if (normalizedTitle && firstNorm === normalizedTitle && lines.length > 1) {
    // Avoid echoing the filename title verbatim as paragraph 1.
    startIndex = 1;
  } else if (
    lines.length > 1 &&
    first.length <= 44 &&
    !/[。！？.!?；;]$/.test(first)
  ) {
    articleHeading = first;
    startIndex = 1;
  }

  const paragraphs = lines.slice(startIndex, startIndex + 6);
  if (paragraphs.length === 0 && articleHeading) {
    return { articleHeading: null, paragraphs: [articleHeading] };
  }
  return { articleHeading, paragraphs };
}

const MAX_EXCERPT_CACHE_ENTRIES = 400;
const MAX_CONCURRENT_EXCERPT_FETCHES = 3;

interface TransportExcerptStore {
  cache: Map<string, string | null>;
  inflight: Map<string, Promise<string | null>>;
}

const transportStores = new WeakMap<object, TransportExcerptStore>();
const fallbackStore: TransportExcerptStore = {
  cache: new Map(),
  inflight: new Map(),
};
let activeFetches = 0;
const pendingQueue: Array<() => void> = [];

function storeForScope(scope?: object | null): TransportExcerptStore {
  if (!scope) return fallbackStore;
  let store = transportStores.get(scope);
  if (!store) {
    store = { cache: new Map(), inflight: new Map() };
    transportStores.set(scope, store);
  }
  return store;
}

function runNextQueuedFetch(): void {
  while (activeFetches < MAX_CONCURRENT_EXCERPT_FETCHES && pendingQueue.length > 0) {
    const next = pendingQueue.shift();
    if (next) next();
  }
}

function setBoundedCacheEntry(
  cache: Map<string, string | null>,
  key: string,
  value: string | null,
): void {
  if (cache.has(key)) {
    cache.delete(key);
  } else if (cache.size >= MAX_EXCERPT_CACHE_ENTRIES) {
    const oldest = cache.keys().next().value;
    if (oldest !== undefined) cache.delete(oldest);
  }
  cache.set(key, value);
}

export function getCachedDocumentExcerpt(
  cacheKey: string,
  scope?: object | null,
): string | null | undefined {
  return storeForScope(scope).cache.get(cacheKey);
}

export function loadDocumentExcerpt(
  cacheKey: string,
  fetcher: () => Promise<string | null>,
  scope?: object | null,
): Promise<string | null> {
  const store = storeForScope(scope);
  if (store.cache.has(cacheKey)) {
    return Promise.resolve(store.cache.get(cacheKey) ?? null);
  }
  const existing = store.inflight.get(cacheKey);
  if (existing) return existing;

  const promise = new Promise<string | null>((resolve) => {
    const execute = () => {
      activeFetches += 1;
      void fetcher()
        .then((raw) => {
          const cleaned = raw?.trim() ? raw.trim().slice(0, 1400) : null;
          setBoundedCacheEntry(store.cache, cacheKey, cleaned);
          resolve(cleaned);
        })
        .catch(() => {
          setBoundedCacheEntry(store.cache, cacheKey, null);
          resolve(null);
        })
        .finally(() => {
          activeFetches = Math.max(0, activeFetches - 1);
          store.inflight.delete(cacheKey);
          runNextQueuedFetch();
        });
    };

    if (activeFetches < MAX_CONCURRENT_EXCERPT_FETCHES) {
      execute();
    } else {
      pendingQueue.push(execute);
    }
  });

  store.inflight.set(cacheKey, promise);
  return promise;
}

export function clearDocumentExcerptCache(scope?: object | null): void {
  const store = storeForScope(scope);
  store.cache.clear();
  store.inflight.clear();
  if (!scope) {
    pendingQueue.length = 0;
    activeFetches = 0;
  }
}
